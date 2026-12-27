import Foundation
import SwiftData

enum LLMRouteError: LocalizedError, Equatable {
    case htmlModelNotSelected
    case pdfModelNotSelected
    case assistantModelNotSelected
    case agentModelNotSelected
    /// Scanned pages need a model that reads images, and none is marked as accepting them.
    case noModelAcceptsImages
    case modelNotFound
    case providerNotFound
    case modelDisabled(String)
    case providerDisabled(String)
    case missingAPIKey(String)
    case invalidBaseURL(String)

    var errorDescription: String? {
        switch self {
        case .htmlModelNotSelected:
            return AppLocalization.localized("Choose an HTML translation model in Settings first.")
        case .pdfModelNotSelected:
            return AppLocalization.localized("Choose a PDF translation model in Settings first.")
        case .assistantModelNotSelected:
            return AppLocalization.localized("Choose a reading assistant model in Settings first.")
        case .agentModelNotSelected:
            return AppLocalization.localized("Choose a research agent model in Settings first.")
        case .noModelAcceptsImages:
            return AppLocalization.localized("Scanned pages are read from images, and none of your models is marked as accepting images. Turn on “Accepts images” for a vision model in Settings › Models.")
        case .modelNotFound:
            return AppLocalization.localized("The selected translation model could not be found.")
        case .providerNotFound:
            return AppLocalization.localized("The selected translation provider could not be found.")
        case .modelDisabled(let name):
            return AppLocalization.format("The selected model “%@” is disabled.", name)
        case .providerDisabled(let name):
            return AppLocalization.format("The selected provider “%@” is disabled.", name)
        case .missingAPIKey(let name):
            return AppLocalization.format("No API key is saved for provider “%@”.", name)
        case .invalidBaseURL(let value):
            return AppLocalization.format("The provider Base URL is invalid: %@", value)
        }
    }
}

@MainActor
struct LLMRouteResolver {
    let keychainStore: KeychainStore
    let apiStyleStore: LLMProviderAPIStyleStore
    let translationModelKindStore: LLMTranslationModelKindStore
    let imageInputStore: LLMImageInputStore
    let userDefaults: UserDefaults

    init(
        keychainStore: KeychainStore = KeychainStore(),
        apiStyleStore: LLMProviderAPIStyleStore = LLMProviderAPIStyleStore(),
        translationModelKindStore: LLMTranslationModelKindStore? = nil,
        userDefaults: UserDefaults = .standard
    ) {
        self.keychainStore = keychainStore
        self.apiStyleStore = apiStyleStore
        self.translationModelKindStore = translationModelKindStore
            ?? LLMTranslationModelKindStore(userDefaults: userDefaults)
        imageInputStore = LLMImageInputStore(userDefaults: userDefaults)
        self.userDefaults = userDefaults
    }

    func resolveHTMLRoute(
        settings: AppSettings,
        modelContext: ModelContext
    ) throws -> ResolvedLLMModelRoute {
        try resolve(
            selectedModelID: settings.selectedHTMLModelProfileID,
            missingSelectionError: .htmlModelNotSelected,
            modelContext: modelContext
        )
    }

    func resolvePDFRoute(
        settings: AppSettings,
        modelContext: ModelContext
    ) throws -> ResolvedLLMModelRoute {
        try resolve(
            selectedModelID: settings.selectedPDFModelProfileID,
            missingSelectionError: .pdfModelNotSelected,
            modelContext: modelContext
        )
    }

    /// Summaries use the same text model as abstract translation, with the PDF
    /// model as a fallback for users who only configured PDF translation.
    /// Only checks that a key is saved: the inspector resolves this whenever a
    /// paper is shown, and reading the key could ask for Touch ID or Face ID
    /// even when a cached summary needs no request. Read it with `apiKey(for:)`.
    func resolveSummaryRoute(
        settings: AppSettings,
        modelContext: ModelContext
    ) throws -> LLMModelRouteSnapshot {
        do {
            return try resolveSnapshotWithSavedAPIKey(
                selectedModelID: settings.selectedHTMLModelProfileID,
                missingSelectionError: .htmlModelNotSelected,
                modelContext: modelContext
            )
        } catch is LLMRouteError {
            return try resolveSnapshotWithSavedAPIKey(
                selectedModelID: settings.selectedPDFModelProfileID,
                missingSelectionError: .pdfModelNotSelected,
                modelContext: modelContext
            )
        }
    }

    /// The saved key, or a placeholder for a local server that has none (see
    /// `LLMLocalEndpoint`).
    func apiKey(for snapshot: LLMModelRouteSnapshot) throws -> String {
        let isLocal = LLMLocalEndpoint.isLocal(snapshot.baseURL)
        // `contains` first so a local provider without a key never touches the vault.
        if isLocal, try keychainStore.contains(account: snapshot.apiKeyRef) == false {
            return LLMLocalEndpoint.placeholderAPIKey
        }
        let saved = try keychainStore.load(account: snapshot.apiKeyRef)
        guard let apiKey = LLMLocalEndpoint.effectiveAPIKey(saved, baseURL: snapshot.baseURL) else {
            throw LLMRouteError.missingAPIKey(snapshot.providerName)
        }
        return apiKey
    }

    /// The model that reads scanned pages: the first one marked as accepting images
    /// (`LLMImageInputStore`), trying the models already routed somewhere (PDF first, since
    /// it translates the transcribed text) before any other enabled model. A marked model
    /// that is disabled or has no key is skipped; its error is reported when nothing works.
    func resolveScannedPageRoute(
        settings: AppSettings,
        modelContext: ModelContext
    ) throws -> ResolvedLLMModelRoute {
        let snapshot = try resolveScannedPageSnapshot(settings: settings, modelContext: modelContext)
        return ResolvedLLMModelRoute(snapshot: snapshot, apiKey: try apiKey(for: snapshot))
    }

    /// `resolveScannedPageRoute` without reading the key, for showing which model is used.
    func resolveScannedPageSnapshot(
        settings: AppSettings,
        modelContext: ModelContext
    ) throws -> LLMModelRouteSnapshot {
        let models = try modelContext.fetch(FetchDescriptor<LLMModelProfile>())
        let candidates = Self.scannedPageCandidateIDs(
            settings: settings,
            userDefaults: userDefaults,
            models: models
        )
        .filter(imageInputStore.acceptsImages(for:))
        var firstError: Error?
        for modelID in candidates {
            do {
                return try resolveSnapshotWithSavedAPIKey(
                    selectedModelID: modelID,
                    missingSelectionError: .noModelAcceptsImages,
                    modelContext: modelContext
                )
            } catch {
                firstError = firstError ?? error
            }
        }
        throw firstError ?? LLMRouteError.noModelAcceptsImages
    }

    /// Every model, routed ones first: PDF, HTML, reading assistant, research agent,
    /// practice, learning records; then the rest by name.
    static func scannedPageCandidateIDs(
        settings: AppSettings,
        userDefaults: UserDefaults,
        models: [LLMModelProfile]
    ) -> [UUID] {
        func stored(_ key: String) -> UUID? {
            userDefaults.string(forKey: key).flatMap(UUID.init(uuidString:))
        }
        let routed = [
            settings.selectedPDFModelProfileID,
            settings.selectedHTMLModelProfileID,
            stored(SelectionAssistantPreferences.selectedModelProfileIDKey),
            stored(ResearchAgentPreferences.modelProfileIDKey),
            stored(PracticeModelPreference.modelProfileIDKey),
            stored(LearningPreferences.modelProfileIDKey),
        ].compactMap { $0 }
        let others = models
            .sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
            }
            .map(\.id)
        var seen = Set<UUID>()
        return (routed + others).filter { seen.insert($0).inserted }
    }

    func resolveAssistantRoute(
        settings: AppSettings,
        modelContext: ModelContext
    ) throws -> ResolvedLLMModelRoute {
        let storedValue = userDefaults.string(
            forKey: SelectionAssistantPreferences.selectedModelProfileIDKey
        )
        let selectedModelID = storedValue.flatMap(UUID.init(uuidString:))
            ?? settings.selectedHTMLModelProfileID
        return try resolve(
            selectedModelID: selectedModelID,
            missingSelectionError: .assistantModelNotSelected,
            modelContext: modelContext
        )
    }

    /// The model that organizes learning records: the one chosen for it, otherwise the
    /// reading assistant's. Only checks that a key is saved; read it with `apiKey(for:)`
    /// right before a request, so showing the Learning tab never asks for Touch ID.
    func resolveLearningRoute(
        settings: AppSettings,
        modelContext: ModelContext
    ) throws -> LLMModelRouteSnapshot {
        func stored(_ key: String) -> UUID? {
            userDefaults.string(forKey: key).flatMap(UUID.init(uuidString:))
        }
        // A chosen model that was deleted or disabled falls back instead of stopping the
        // organizer; the first choice's error is the one reported when nothing works.
        let candidates = [
            stored(LearningPreferences.modelProfileIDKey),
            stored(SelectionAssistantPreferences.selectedModelProfileIDKey),
            settings.selectedHTMLModelProfileID,
        ]
        var firstError: Error?
        for modelID in candidates.compactMap({ $0 }) {
            do {
                return try resolveSnapshotWithSavedAPIKey(
                    selectedModelID: modelID,
                    missingSelectionError: .assistantModelNotSelected,
                    modelContext: modelContext
                )
            } catch {
                firstError = firstError ?? error
            }
        }
        throw firstError ?? LLMRouteError.assistantModelNotSelected
    }

    /// Resolves the Research Agent model snapshot without reading Keychain secret bytes
    /// until a run actually starts. Priority: dedicated Agent slot -> Reading Assistant
    /// slot -> HTML model -> PDF model.
    func resolveAgentRouteSnapshot(
        settings: AppSettings,
        modelContext: ModelContext
    ) throws -> LLMModelRouteSnapshot {
        func stored(_ key: String) -> UUID? {
            userDefaults.string(forKey: key).flatMap(UUID.init(uuidString:))
        }
        let candidates = [
            stored(ResearchAgentPreferences.modelProfileIDKey),
            stored(SelectionAssistantPreferences.selectedModelProfileIDKey),
            settings.selectedHTMLModelProfileID,
            settings.selectedPDFModelProfileID,
        ]
        var firstError: Error?
        for modelID in candidates.compactMap({ $0 }) {
            do {
                return try resolveSnapshotWithSavedAPIKey(
                    selectedModelID: modelID,
                    missingSelectionError: .agentModelNotSelected,
                    modelContext: modelContext
                )
            } catch {
                firstError = firstError ?? error
            }
        }
        throw firstError ?? LLMRouteError.agentModelNotSelected
    }

    /// The model that writes practice code. Priority: dedicated Practice slot -> Research
    /// Agent -> Reading Assistant -> HTML -> PDF model. Does not read the API key.
    func resolvePracticeRouteSnapshot(
        settings: AppSettings,
        modelContext: ModelContext
    ) throws -> LLMModelRouteSnapshot {
        func stored(_ key: String) -> UUID? {
            userDefaults.string(forKey: key).flatMap(UUID.init(uuidString:))
        }
        let candidates = [
            stored(PracticeModelPreference.modelProfileIDKey),
            stored(ResearchAgentPreferences.modelProfileIDKey),
            stored(SelectionAssistantPreferences.selectedModelProfileIDKey),
            settings.selectedHTMLModelProfileID,
            settings.selectedPDFModelProfileID,
        ]
        var firstError: Error?
        for modelID in candidates.compactMap({ $0 }) {
            do {
                return try resolveSnapshotWithSavedAPIKey(
                    selectedModelID: modelID,
                    missingSelectionError: .assistantModelNotSelected,
                    modelContext: modelContext
                )
            } catch {
                firstError = firstError ?? error
            }
        }
        throw firstError ?? LLMRouteError.assistantModelNotSelected
    }

    func resolveAgentRoute(
        settings: AppSettings,
        modelContext: ModelContext
    ) throws -> ResolvedLLMModelRoute {
        let snapshot = try resolveAgentRouteSnapshot(settings: settings, modelContext: modelContext)
        return ResolvedLLMModelRoute(snapshot: snapshot, apiKey: try apiKey(for: snapshot))
    }

    private func resolve(
        selectedModelID: UUID?,
        missingSelectionError: LLMRouteError,
        modelContext: ModelContext
    ) throws -> ResolvedLLMModelRoute {
        let snapshot = try resolveSnapshot(
            selectedModelID: selectedModelID,
            missingSelectionError: missingSelectionError,
            modelContext: modelContext
        )
        return ResolvedLLMModelRoute(snapshot: snapshot, apiKey: try apiKey(for: snapshot))
    }

    private func resolveSnapshotWithSavedAPIKey(
        selectedModelID: UUID?,
        missingSelectionError: LLMRouteError,
        modelContext: ModelContext
    ) throws -> LLMModelRouteSnapshot {
        let snapshot = try resolveSnapshot(
            selectedModelID: selectedModelID,
            missingSelectionError: missingSelectionError,
            modelContext: modelContext
        )
        guard try LLMLocalEndpoint.isLocal(snapshot.baseURL)
            || keychainStore.contains(account: snapshot.apiKeyRef)
        else {
            throw LLMRouteError.missingAPIKey(snapshot.providerName)
        }
        return snapshot
    }

    private func resolveSnapshot(
        selectedModelID: UUID?,
        missingSelectionError: LLMRouteError,
        modelContext: ModelContext
    ) throws -> LLMModelRouteSnapshot {
        guard let selectedModelID else {
            throw missingSelectionError
        }

        let models = try modelContext.fetch(FetchDescriptor<LLMModelProfile>())
        guard let model = models.first(where: { $0.id == selectedModelID }) else {
            throw LLMRouteError.modelNotFound
        }
        guard model.isEnabled else {
            throw LLMRouteError.modelDisabled(model.name)
        }

        let providers = try modelContext.fetch(FetchDescriptor<LLMProviderProfile>())
        guard let provider = providers.first(where: { $0.id == model.providerID }) else {
            throw LLMRouteError.providerNotFound
        }
        guard provider.isEnabled else {
            throw LLMRouteError.providerDisabled(provider.name)
        }
        guard URL(string: provider.baseURL) != nil else {
            throw LLMRouteError.invalidBaseURL(provider.baseURL)
        }

        return LLMModelRouteSnapshot(
            providerProfileID: provider.id,
            providerName: provider.name,
            modelProfileID: model.id,
            modelProfileName: model.name,
            baseURL: provider.baseURL,
            apiStyle: apiStyleStore.apiStyle(for: provider.id),
            apiKeyRef: provider.apiKeyRef,
            modelName: model.modelName,
            temperature: model.temperature,
            topP: model.topP,
            maxTokens: model.maxTokens,
            thinkingMode: model.thinkingModeValue,
            reasoningEffort: model.reasoningEffortValue,
            translationModelKind: translationModelKindStore.kind(for: model.id)
        )
    }
}
