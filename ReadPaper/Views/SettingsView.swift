import AppKit
import SwiftData
import SwiftUI

private enum SettingsTab: String, Hashable {
    case general
    case reader
    case sync
    case latex
    case digest
    case providers
    case models
    case practice
}

/// Opens Settings on the quick setup card from elsewhere in the app. A guide the
/// person skipped is shown again, since they are asking to set translation up.
enum TranslationSetupNavigation {
    static let selectedTabKey = "ReadPaper.Settings.SelectedTab"
    static let didDismissGettingStartedKey = "ReadPaper.Settings.DidDismissGettingStarted"
    /// Set once the reader's first-run notice was acted on or closed.
    static let didHandleReaderNoticeKey = "ReadPaper.TranslationSetupNotice.Handled"

    @MainActor
    static func showQuickSetup(
        using openSettings: OpenSettingsAction,
        defaults: UserDefaults = .standard
    ) {
        prepareQuickSetup(defaults: defaults)
        openSettings()
    }

    static func prepareQuickSetup(defaults: UserDefaults = .standard) {
        defaults.set(SettingsTab.general.rawValue, forKey: selectedTabKey)
        defaults.set(false, forKey: didDismissGettingStartedKey)
    }

    /// The model whose Advanced Parameters (where Max tokens lives) Settings should show next.
    static let modelToRevealKey = "ReadPaper.Settings.ModelToReveal"

    @MainActor
    static func showModelParameters(
        modelProfileID: UUID?,
        using openSettings: OpenSettingsAction,
        defaults: UserDefaults = .standard
    ) {
        prepareModelParameters(modelProfileID: modelProfileID, defaults: defaults)
        openSettings()
    }

    static func prepareModelParameters(modelProfileID: UUID?, defaults: UserDefaults = .standard) {
        defaults.set(SettingsTab.models.rawValue, forKey: selectedTabKey)
        if let modelProfileID {
            defaults.set(modelProfileID.uuidString, forKey: modelToRevealKey)
        } else {
            defaults.removeObject(forKey: modelToRevealKey)
        }
    }
}

private struct NativeBabelDocSettingsProbe: Sendable {
    let isAvailable: Bool
    let installedVersion: String?
}

enum SettingsGeneralStatusSource: Equatable {
    case generic
    case babelDocReady
}

struct SettingsGeneralStatus: Equatable {
    var message: String?
    var source: SettingsGeneralStatusSource?

    static func generic(_ message: String?) -> Self {
        Self(message: message, source: message == nil ? nil : .generic)
    }

    static func babelDocReady(installedVersion: String?, bundle: Bundle) -> Self {
        guard let installedVersion else {
            return Self()
        }

        return Self(
            message: String(
                format: String(localized: "BabelDOC is ready. Installed version: %@.", bundle: bundle),
                installedVersion
            ),
            source: .babelDocReady
        )
    }

    mutating func syncInstalledBabelDocVersion(_ installedVersion: String?, bundle: Bundle) {
        guard source == .babelDocReady else { return }

        guard let installedVersion else {
            self = Self()
            return
        }

        self = .babelDocReady(installedVersion: installedVersion, bundle: bundle)
    }
}

struct SettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.localizationBundle) private var bundle
    @Query private var settingsRows: [AppSettings]
    @Query(sort: [SortDescriptor(\LLMProviderProfile.modifiedAt, order: .reverse)]) private var providers: [LLMProviderProfile]
    @Query(sort: [SortDescriptor(\LLMModelProfile.modifiedAt, order: .reverse)]) private var models: [LLMModelProfile]

    var body: some View {
        Group {
            if let settings = settingsRows.first {
                SettingsForm(
                    settings: settings,
                    providers: providers,
                    models: models
                )
            } else {
                ProgressView()
                    .task {
                        _ = try? LLMConfigurationBootstrapper().ensureBootstrap(modelContext: modelContext)
                        try? LLMDefaultProfileSeeder().ensureDefaults(modelContext: modelContext)
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            AppWindowBackdrop(role: .settings)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }
}

private struct SettingsForm: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.localizationBundle) private var bundle

    @Bindable var settings: AppSettings
    let providers: [LLMProviderProfile]
    let models: [LLMModelProfile]

    @AppStorage(TranslationSetupNavigation.selectedTabKey) private var selectedTabRawValue = SettingsTab.general.rawValue
    @AppStorage(LaunchDestination.userDefaultsKey) private var launchDestinationRawValue = LaunchDestination.defaultValue.rawValue
    @AppStorage(TranslationSetupNavigation.didDismissGettingStartedKey) private var didDismissGettingStarted = false
    @AppStorage(TranslationSetupNavigation.modelToRevealKey) private var modelToRevealRawValue = ""
    @AppStorage(BabelDocInstallSource.userDefaultsKey) private var babelDocInstallSourceRawValue = BabelDocInstallSource.official.rawValue
    @AppStorage(PDFDisplayAppearance.userDefaultsKey)
    private var pdfDisplayAppearanceRawValue = PDFDisplayAppearance.defaultValue.rawValue
    @AppStorage(PDFReaderControlPreferences.handToolEnabledKey)
    private var pdfHandToolEnabled = PDFReaderControlPreferences.defaultHandToolEnabled
    @AppStorage(PDFReaderControlPreferences.showZoomButtonsKey)
    private var showPDFZoomButtons = PDFReaderControlPreferences.defaultShowZoomButtons
    @AppStorage(PDFTranslationBatchPreference.userDefaultsKey)
    private var pdfTranslationBatchSizeRawValue = PDFTranslationBatchPreference.defaultValue
    @AppStorage(HTMLReaderTypography.fontSizeUserDefaultsKey)
    private var htmlReaderFontSize = HTMLReaderTypography.defaultFontSize
    @AppStorage(TranslationGlossaryPreference.userDefaultsKey)
    private var translationGlossary = ""
    @AppStorage(BabelDocSemanticHintPreference.userDefaultsKey)
    private var babelDocSemanticHintsEnabled = BabelDocSemanticHintPreference.defaultValue
    @AppStorage(PDFFigureTextTranslationPreference.userDefaultsKey)
    private var translatesPDFFigureText = PDFFigureTextTranslationPreference.defaultValue
    @AppStorage(LaTeXIntegrationPreferences.translationEnabledKey)
    private var latexTranslationEnabled = false
    @AppStorage(LaTeXIntegrationPreferences.toolchainDirectoryKey)
    private var latexToolchainDirectoryPath = ""
    @AppStorage(PaperDigestExportConfiguration.templateKey) private var digestExportTemplate = PaperDigestExportPolicy.defaultMarkdownTemplate
    @AppStorage(PaperDigestExportConfiguration.directoryDisplayPathKey) private var digestExportDirectoryPath = ""
    @AppStorage(SelectionAssistantPreferences.selectedModelProfileIDKey)
    private var selectedAssistantModelProfileIDRawValue = ""
    @AppStorage(ResearchAgentPreferences.modelProfileIDKey)
    private var selectedAgentModelProfileIDRawValue = ""
    @AppStorage(ResearchAgentPreferences.externalSearchEnabledKey)
    private var externalAgentSearchEnabled = false
    @AppStorage(SelectionAssistantPreferences.externalSearchEnabledKey)
    private var externalAssistantSearchEnabled = false
    @AppStorage(SelectionAssistantPreferences.quickGlossOnSelectionEnabledKey)
    private var quickGlossOnSelectionEnabled = false
    @AppStorage(SelectionAssistantPreferences.quickTranslateOnSelectionEnabledKey)
    private var quickTranslateOnSelectionEnabled = false
    @AppStorage(LearningPreferences.modelProfileIDKey)
    private var selectedLearningModelProfileIDRawValue = ""
    @AppStorage(LearningPreferences.automaticOrganizingKey)
    private var automaticLearningOrganizingEnabled = true

    @State private var selectedProviderID: UUID?
    @State private var providerName = ""
    @State private var providerBaseURL = "https://api.openai.com/v1"
    @State private var providerAPIKey = ""
    @State private var providerTestModel = ""
    @State private var providerAPIStyle: LLMAPIStyle = .chatCompletions
    @State private var providerEnabled = true
    @State private var providerHasStoredAPIKey = false
    @State private var providerStatusMessage: String?
    @State private var providerOutputPreview: String?
    @State private var isTestingProvider = false
    @State private var providerWebSearchStatusMessage: String?
    @State private var providerWebSearchOutputPreview: String?
    @State private var providerWebSearchSources: [LLMWebSearchSource] = []
    @State private var webSearchTrace = WebSearchTraceStore()
    @State private var showsProviderWebSearchTrace = false
    @State private var isTestingProviderWebSearch = false

    @State private var selectedModelID: UUID?
    @State private var modelProviderID: UUID?
    @State private var modelName = ""
    @State private var modelIdentifier = ""
    @State private var modelTemperature = ""
    @State private var modelTopP = ""
    @State private var modelMaxTokens = ""
    @State private var modelThinkingMode: LLMThinkingMode?
    @State private var modelReasoningEffort: LLMReasoningEffort?
    @State private var modelEnabled = true
    @State private var modelTranslationKind: LLMTranslationModelKind = .automatic
    @State private var isDetectingModelKind = false
    @State private var modelAcceptsImages = false
    @State private var isDetectingImageInput = false
    @State private var modelStatusMessage: String?
    @State private var modelOutputPreview: String?
    @State private var isTestingModel = false
    @State private var showsModelAdvancedOptions = false
    /// Keeps Advanced Parameters open for a model the reader sent the person to.
    @State private var revealedModelID: UUID?

    @State private var quickSetupProviderID: UUID?
    @State private var quickSetupAPIKey = ""
    @State private var quickSetupStatusMessage: String?
    /// The local provider's quick setup edits its address and model instead of a key.
    @State private var quickSetupBaseURL = ""
    @State private var quickSetupModelName = ""
    @State private var quickSetupDetectedModels: [String] = []
    @State private var quickSetupDetectionMessage: String?
    @State private var isDetectingQuickSetupModels = false
    @State private var isRunningQuickSetup = false
    @State private var showsQuickSetupForm = false
    @State private var showsTranslationPerformanceOptions = false
    @State private var showsDiagnostics = false
    @State private var showsProviderDeleteConfirmation = false
    @State private var showsModelDeleteConfirmation = false
    @State private var showsGlossaryClearConfirmation = false

    @State private var generalStatus = SettingsGeneralStatus()
    @State private var isInstallingBabelDOC = false
    @State private var isRemovingBabelDOC = false
    @State private var hasManagedBabelDOCFiles = false
    @State private var babelDocInstallTask: Task<Void, Never>?
    @State private var installedBabelDocVersion: String?
    @State private var isLoadingInstalledBabelDocVersion = false
    @State private var latestBabelDocVersion: String?
    @State private var isLoadingLatestBabelDocVersion = false
    @State private var digestTemplateInsertion: String?
    @State private var digestStatusMessage: String?
    @State private var glossaryInsertion: String?
    @State private var detectedLaTeXInstallations: [ReadPaperLaTeXInstallation] = []
    @State private var providerIDsWithStoredAPIKeys: Set<UUID> = []

    private let keychainStore = KeychainStore()
    private let apiStyleStore = LLMProviderAPIStyleStore()
    private let translationModelKindStore = LLMTranslationModelKindStore()
    private let imageInputStore = LLMImageInputStore()
    private let defaultProfileDeletionStore = LLMDefaultProfileDeletionStore()
    private let validator = LLMProviderValidationUseCase()

    private var sortedProviders: [LLMProviderProfile] {
        providers.sorted { lhs, rhs in
            if lhs.isEnabled != rhs.isEnabled {
                return lhs.isEnabled
            }
            let comparison = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if comparison != .orderedSame {
                return comparison == .orderedAscending
            }
            return lhs.modifiedAt > rhs.modifiedAt
        }
    }

    private var sortedModels: [LLMModelProfile] {
        models.sorted { lhs, rhs in
            if lhs.isEnabled != rhs.isEnabled {
                return lhs.isEnabled
            }
            let comparison = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if comparison != .orderedSame {
                return comparison == .orderedAscending
            }
            return lhs.modifiedAt > rhs.modifiedAt
        }
    }

    private var selectedProvider: LLMProviderProfile? {
        sortedProviders.first(where: { $0.id == selectedProviderID })
    }

    private var selectedModel: LLMModelProfile? {
        sortedModels.first(where: { $0.id == selectedModelID })
    }

    private var selectedModelLastTestedAt: Date? {
        selectedModel?.lastTestedAt
    }

    private var readyProviders: [LLMProviderProfile] {
        sortedProviders.filter { provider in
            provider.isEnabled && providerHasUsableAPIKey(provider)
        }
    }

    /// A saved key, or a local server that needs none (`LLMLocalEndpoint`).
    private func providerHasUsableAPIKey(_ provider: LLMProviderProfile) -> Bool {
        providerIDsWithStoredAPIKeys.contains(provider.id) || LLMLocalEndpoint.isLocal(provider.baseURL)
    }

    private var readyProviderIDs: Set<UUID> {
        Set(readyProviders.map(\.id))
    }

    private var readyModels: [LLMModelProfile] {
        sortedModels.filter { model in
            model.isEnabled && readyProviderIDs.contains(model.providerID)
        }
    }

    private var readyModelIDs: Set<UUID> {
        Set(readyModels.map(\.id))
    }

    private var hasHTMLRouteSelection: Bool {
        guard let modelID = settings.selectedHTMLModelProfileID else { return false }
        return readyModelIDs.contains(modelID)
    }

    private var hasPDFRouteSelection: Bool {
        guard let modelID = settings.selectedPDFModelProfileID else { return false }
        return readyModelIDs.contains(modelID)
    }

    private var providerAPIKeyPrompt: String {
        if providerAPIKey.isEmpty, providerHasStoredAPIKey {
            return String(repeating: "•", count: 12)
        }
        if LLMLocalEndpoint.isLocal(providerBaseURL) {
            return String(localized: "Optional for local servers", bundle: bundle)
        }
        return ""
    }

    private var targetLanguageBinding: Binding<String> {
        Binding(
            get: { settings.targetLanguage },
            set: { newValue in
                guard settings.targetLanguage != newValue else { return }
                settings.targetLanguage = newValue
                settings.modifiedAt = Date()
            }
        )
    }

    private var selectedAssistantModelProfileIDBinding: Binding<UUID?> {
        Binding(
            get: { UUID(uuidString: selectedAssistantModelProfileIDRawValue) },
            set: { selectedAssistantModelProfileIDRawValue = $0?.uuidString ?? "" }
        )
    }

    private var selectedAgentModelProfileIDBinding: Binding<UUID?> {
        Binding(
            get: { UUID(uuidString: selectedAgentModelProfileIDRawValue) },
            set: { selectedAgentModelProfileIDRawValue = $0?.uuidString ?? "" }
        )
    }

    private var selectedLearningModelProfileIDBinding: Binding<UUID?> {
        Binding(
            get: { UUID(uuidString: selectedLearningModelProfileIDRawValue) },
            set: { selectedLearningModelProfileIDRawValue = $0?.uuidString ?? "" }
        )
    }

    private var appLanguageBinding: Binding<String?> {
        Binding(
            get: { LanguageManager.shared.languageOverride },
            set: { LanguageManager.shared.setLanguage($0) }
        )
    }

    private var launchDestinationBinding: Binding<LaunchDestination> {
        Binding(
            get: { LaunchDestination.resolve(rawValue: launchDestinationRawValue) },
            set: { launchDestinationRawValue = $0.rawValue }
        )
    }

    private var babelDocInstallSourceBinding: Binding<BabelDocInstallSource> {
        Binding(
            get: { BabelDocInstallSource(rawValue: babelDocInstallSourceRawValue) ?? .official },
            set: { babelDocInstallSourceRawValue = $0.rawValue }
        )
    }

    private var pdfDisplayAppearanceBinding: Binding<PDFDisplayAppearance> {
        Binding(
            get: { PDFDisplayAppearance.resolve(rawValue: pdfDisplayAppearanceRawValue) },
            set: { pdfDisplayAppearanceRawValue = $0.rawValue }
        )
    }

    private var pdfTranslationBatchSizeBinding: Binding<Int> {
        Binding(
            get: { PDFTranslationBatchPreference.normalized(pdfTranslationBatchSizeRawValue) },
            set: { pdfTranslationBatchSizeRawValue = PDFTranslationBatchPreference.normalized($0) }
        )
    }

    private var htmlReaderFontSizeBinding: Binding<Double> {
        Binding(
            get: { HTMLReaderTypography.clampFontSize(htmlReaderFontSize) },
            set: { htmlReaderFontSize = HTMLReaderTypography.clampFontSize($0) }
        )
    }

    private var htmlReaderFontSizeValue: Int {
        Int(HTMLReaderTypography.clampFontSize(htmlReaderFontSize).rounded())
    }

    private var selectedLaTeXDirectoryURL: URL? {
        guard !latexToolchainDirectoryPath.isEmpty else { return nil }
        return URL(fileURLWithPath: latexToolchainDirectoryPath, isDirectory: true).standardizedFileURL
    }

    private var activeLaTeXInstallation: ReadPaperLaTeXInstallation? {
        if let selectedLaTeXDirectoryURL {
            return ReadPaperLaTeXToolchain.installation(at: selectedLaTeXDirectoryURL)
        }
        guard let toolchain = ReadPaperLaTeXToolchain.detect() else { return nil }
        return ReadPaperLaTeXToolchain.installation(
            at: toolchain.latexmkURL.deletingLastPathComponent()
        )
    }

    private var automaticLaTeXLocation: String? {
        ReadPaperLaTeXToolchain.detect()?.latexmkURL.deletingLastPathComponent().path
    }

    var body: some View {
        TabView(selection: selectedTabBinding) {
            tabContent(for: .general) {
                generalTab
            }
                .tag(SettingsTab.general)
                .tabItem {
                    Label(settingsTabTitle(.general), systemImage: "gearshape")
                }

            tabContent(for: .reader) {
                readerTab
            }
                .tag(SettingsTab.reader)
                .tabItem {
                    Label(settingsTabTitle(.reader), systemImage: "book.closed")
                }

            tabContent(for: .sync) {
                LibrarySyncSettingsView()
            }
                .tag(SettingsTab.sync)
                .tabItem {
                    Label(settingsTabTitle(.sync), systemImage: "arrow.triangle.2.circlepath")
                }

            tabContent(for: .latex) {
                latexTab
            }
                .tag(SettingsTab.latex)
                .tabItem {
                    Label(settingsTabTitle(.latex), systemImage: "text.document")
                }

            tabContent(for: .digest) {
                digestTab
            }
                .tag(SettingsTab.digest)
                .tabItem {
                    Label(settingsTabTitle(.digest), systemImage: "doc.plaintext")
                }

            tabContent(for: .providers) {
                providerTab
            }
                .tag(SettingsTab.providers)
                .tabItem {
                    Label(settingsTabTitle(.providers), systemImage: "network")
                }

            tabContent(for: .models) {
                modelTab
            }
                .tag(SettingsTab.models)
                .tabItem {
                    Label(settingsTabTitle(.models), systemImage: "sparkles.rectangle.stack")
                }

            tabContent(for: .practice) {
                PracticeSettingsView(models: sortedModels, modelDisplayName: modelDisplayName)
            }
                .tag(SettingsTab.practice)
                .tabItem {
                    Label(settingsTabTitle(.practice), systemImage: "chevron.left.forwardslash.chevron.right")
                }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .environment(\.readPaperButtonShape, .formRounded)
        .task {
            loadInitialSelectionIfNeeded()
            revealRequestedModelIfNeeded()
            await Task.yield()
            refreshStoredAPIKeyAvailability()
            chooseQuickSetupProviderIfNeeded()
            async let latexRefresh: Void = refreshLaTeXInstallations()
            async let babelDocRefresh: Void = refreshInstalledBabelDOCVersion()
            _ = await (latexRefresh, babelDocRefresh)
        }
        .onChange(of: selectedProviderID) { _, _ in
            applySelectedProvider()
        }
        .onChange(of: selectedModelID) { _, _ in
            applySelectedModel()
        }
        .onChange(of: modelToRevealRawValue) { _, _ in
            revealRequestedModelIfNeeded()
        }
        .onChange(of: providers.map(\.id)) { _, _ in
            refreshStoredAPIKeyAvailability()
            loadInitialSelectionIfNeeded()
        }
        .onChange(of: models.map(\.id)) { _, _ in
            loadInitialSelectionIfNeeded()
        }
        .onChange(of: latexToolchainDirectoryPath) { _, _ in
            Task {
                await refreshLaTeXInstallations()
            }
        }
        .confirmationDialog(
            String(localized: "Delete Provider?", bundle: bundle),
            isPresented: $showsProviderDeleteConfirmation,
            presenting: selectedProvider
        ) { _ in
            Button(String(localized: "Delete", bundle: bundle), role: .destructive) {
                deleteSelectedProvider()
            }
            Button(String(localized: "Cancel", bundle: bundle), role: .cancel) {}
        } message: { provider in
            Text(AppLocalization.format(
                "The models that use “%@” and its saved API key will also be deleted. Translation routes that use them will be cleared.",
                bundle: bundle,
                provider.name
            ))
        }
        .confirmationDialog(
            String(localized: "Delete Model?", bundle: bundle),
            isPresented: $showsModelDeleteConfirmation,
            presenting: selectedModel
        ) { _ in
            Button(String(localized: "Delete", bundle: bundle), role: .destructive) {
                deleteSelectedModel()
            }
            Button(String(localized: "Cancel", bundle: bundle), role: .cancel) {}
        } message: { model in
            Text(AppLocalization.format(
                "Translation routes that use “%@” will be cleared.",
                bundle: bundle,
                model.name
            ))
        }
        .confirmationDialog(
            String(localized: "Clear Glossary?", bundle: bundle),
            isPresented: $showsGlossaryClearConfirmation
        ) {
            Button(String(localized: "Clear glossary", bundle: bundle), role: .destructive) {
                translationGlossary = ""
            }
            Button(String(localized: "Cancel", bundle: bundle), role: .cancel) {}
        } message: {
            Text("All terms will be removed. This can’t be undone.", bundle: bundle)
        }
    }

    @ViewBuilder
    private func tabContent<Content: View>(
        for tab: SettingsTab,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if selectedTab == tab {
            content()
        } else {
            Color.clear
        }
    }

    private func settingsTabTitle(_ tab: SettingsTab) -> String {
        switch tab {
        case .general:
            return String(localized: "General", bundle: bundle)
        case .reader:
            return String(localized: "Reader", bundle: bundle)
        case .sync:
            return String(localized: "Sync", bundle: bundle)
        case .latex:
            return String(localized: "LaTeX", bundle: bundle)
        case .digest:
            return String(localized: "Digest", bundle: bundle)
        case .providers:
            return String(localized: "Providers", bundle: bundle)
        case .models:
            return String(localized: "Models", bundle: bundle)
        case .practice:
            return String(localized: "Artifacts", bundle: bundle)
        }
    }

    private var selectedTab: SettingsTab {
        SettingsTab(rawValue: selectedTabRawValue) ?? .general
    }

    private var selectedTabBinding: Binding<SettingsTab> {
        Binding(
            get: { selectedTab },
            set: { selectedTabRawValue = $0.rawValue }
        )
    }

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                if didDismissGettingStarted {
                    Section {
                        EmptyView()
                    } header: {
                        Text("Getting Started", bundle: bundle)
                    } footer: {
                        dismissedGettingStartedPanel
                            .controlSize(.regular)
                            .padding(.top, 2)
                    }
                } else {
                    Section(String(localized: "Getting Started", bundle: bundle)) {
                        gettingStartedPanel
                    }
                }

                Section(String(localized: "Language", bundle: bundle)) {
                    Picker(String(localized: "App language", bundle: bundle), selection: appLanguageBinding) {
                        Text("Follow System", bundle: bundle).tag(Optional<String>.none)
                        ForEach(AppLocalization.supportedLanguages) { option in
                            Text(verbatim: option.displayName).tag(Optional(option.code))
                        }
                    }
                    .pickerStyle(.menu)

                    Picker(String(localized: "Open at Launch", bundle: bundle), selection: launchDestinationBinding) {
                        Text("Home", bundle: bundle).tag(LaunchDestination.home)
                        Text("Last Opened Paper", bundle: bundle).tag(LaunchDestination.lastOpenedPaper)
                    }
                    .pickerStyle(.menu)
                }

                Section(String(localized: "Translation", bundle: bundle)) {
                    Picker(String(localized: "Target language", bundle: bundle), selection: targetLanguageBinding) {
                        ForEach(TranslationTargetLanguage.supported) { option in
                            Text(option.nativeName).tag(option.code)
                        }
                    }
                    .pickerStyle(.menu)

                    infoRow(
                        String(localized: "Use arXiv LaTeX structure for PDF translation", bundle: bundle),
                        message: String(localized: "When enabled, ReadPaper uses available arXiv source to improve BabelDOC structure and translation context. No TeX installation is required, and failures fall back to PDF-only analysis.", bundle: bundle)
                    ) {
                        Toggle(
                            String(localized: "Use arXiv LaTeX structure for PDF translation", bundle: bundle),
                            isOn: $babelDocSemanticHintsEnabled
                        )
                    }

                    infoRow(
                        String(localized: "Translate text inside figures", bundle: bundle),
                        message: String(localized: "When off, PDF translation leaves chart labels, legends and tick values in figures exactly as they are. When on, figure titles and legends are translated too.", bundle: bundle)
                    ) {
                        Toggle(
                            String(localized: "Translate text inside figures", bundle: bundle),
                            isOn: $translatesPDFFigureText
                        )
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        ReadPaperInfoLabel(
                            String(localized: "Optional glossary", bundle: bundle),
                            message: String(localized: "One term per line, for example “large language model = 大语言模型”.", bundle: bundle)
                        )
                        SettingsTemplateTextEditor(
                            text: $translationGlossary,
                            pendingInsertion: $glossaryInsertion,
                            accessibilityLabel: String(localized: "Optional glossary", bundle: bundle)
                        )
                        .frame(minHeight: 110)
                        .accessibilityLabel(String(localized: "Optional glossary", bundle: bundle))
                    }

                    Button(String(localized: "Clear glossary", bundle: bundle), role: .destructive) {
                        showsGlossaryClearConfirmation = true
                    }
                    .disabled(translationGlossary.isEmpty)
                }

                Section(String(localized: "Advanced", bundle: bundle)) {
                    DisclosureGroup(isExpanded: $showsTranslationPerformanceOptions) {
                        VStack(alignment: .leading, spacing: 10) {
                            Stepper(
                                String(
                                    format: String(localized: "HTML concurrency: %d", bundle: bundle),
                                    settings.htmlTranslationConcurrency
                                ),
                                value: $settings.htmlTranslationConcurrency,
                                in: 1...12
                            )
                            Stepper(
                                String(
                                    format: String(localized: "BabelDOC QPS: %d", bundle: bundle),
                                    settings.babelDocQPS
                                ),
                                value: $settings.babelDocQPS,
                                in: 1...50
                            )
                            Stepper(
                                String(
                                    format: String(localized: "PDF pages per batch: %d", bundle: bundle),
                                    PDFTranslationBatchPreference.normalized(pdfTranslationBatchSizeRawValue)
                                ),
                                value: pdfTranslationBatchSizeBinding,
                                in: PDFTranslationBatchPreference.allowedRange
                            )

                        }
                        .padding(.top, 8)
                    } label: {
                        Text("Translation Performance", bundle: bundle)
                    }

                    DisclosureGroup(isExpanded: $showsDiagnostics) {
                        VStack(alignment: .leading, spacing: 10) {
                            LabeledContent(String(localized: "BabelDOC native runtime", bundle: bundle)) {
                                if isLoadingInstalledBabelDocVersion {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Text(installedBabelDocVersion ?? String(localized: "Not installed", bundle: bundle))
                                        .foregroundStyle(installedBabelDocVersion == nil ? .secondary : .primary)
                                        .textSelection(.enabled)
                                }
                            }

                            if let generalStatusMessage = generalStatus.message {
                                statusLabel(generalStatusMessage)
                            }
                        }
                        .padding(.top, 8)
                    } label: {
                        Text("Diagnostics", bundle: bundle)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(20)
    }

    private var readerTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                Section(String(localized: "HTML Typography", bundle: bundle)) {
                    Stepper(value: htmlReaderFontSizeBinding, in: HTMLReaderTypography.fontSizeRange, step: 1) {
                        HStack {
                            Text("HTML Font Size", bundle: bundle)
                            Spacer()
                            Text("\(htmlReaderFontSizeValue)")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button(String(localized: "Reset Font Size", bundle: bundle)) {
                        htmlReaderFontSize = HTMLReaderTypography.defaultFontSize
                    }
                    .disabled(htmlReaderFontSizeValue == Int(HTMLReaderTypography.defaultFontSize))
                }

                Section {
                    infoRow(
                        String(localized: "Reader Appearance", bundle: bundle),
                        message: String(localized: "System appearance changes automatically select Default for Light Mode and Paper Tone for Dark Mode. You can switch either option manually afterward.", bundle: bundle)
                    ) {
                        Picker(
                            String(localized: "Reader Appearance", bundle: bundle),
                            selection: pdfDisplayAppearanceBinding
                        ) {
                            Text("Default", bundle: bundle).tag(PDFDisplayAppearance.defaultMode)
                            Text("Paper Tone", bundle: bundle).tag(PDFDisplayAppearance.paper)
                        }
                        .pickerStyle(.segmented)
                    }
                }

                Section(String(localized: "Reader Controls", bundle: bundle)) {
                    infoRow(
                        String(localized: "Enable PDF Hand Tool", bundle: bundle),
                        message: String(localized: "Drag to pan over images and blank areas; selectable text keeps the text-selection cursor. When disabled, non-text areas use the standard arrow cursor.", bundle: bundle)
                    ) {
                        Toggle(
                            String(localized: "Enable PDF Hand Tool", bundle: bundle),
                            isOn: $pdfHandToolEnabled
                        )
                    }

                    infoRow(
                        String(localized: "Show PDF Zoom Buttons", bundle: bundle),
                        message: String(localized: "Adds zoom-out and zoom-in buttons to the reader toolbar. In HTML they change the font size.", bundle: bundle)
                    ) {
                        Toggle(
                            String(localized: "Show PDF Zoom Buttons", bundle: bundle),
                            isOn: $showPDFZoomButtons
                        )
                    }
                }

                Section(String(localized: "Translation Routes", bundle: bundle)) {
                    Picker(String(localized: "HTML Model", bundle: bundle), selection: $settings.selectedHTMLModelProfileID) {
                        Text("Not Selected", bundle: bundle).tag(Optional<UUID>.none)
                        ForEach(sortedModels, id: \.id) { model in
                            Text(modelDisplayName(model)).tag(Optional(model.id))
                        }
                    }

                    Picker(String(localized: "PDF/BabelDOC Model", bundle: bundle), selection: $settings.selectedPDFModelProfileID) {
                        Text("Not Selected", bundle: bundle).tag(Optional<UUID>.none)
                        ForEach(sortedModels, id: \.id) { model in
                            Text(modelDisplayName(model)).tag(Optional(model.id))
                        }
                    }

                    infoRow(
                        String(localized: "Scanned Pages", bundle: bundle),
                        message: String(localized: "Translating a scanned PDF sends each page image to the first model marked “Accepts images” in Models, starting with the PDF/BabelDOC model; the PDF/BabelDOC model then translates the transcribed text.", bundle: bundle)
                    ) {
                        if let model = scannedPageModel {
                            Text(modelDisplayName(model))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("No model accepts images", bundle: bundle)
                                .foregroundStyle(.secondary)
                        }
                    }

                }

                Section(String(localized: "Reading Assistant", bundle: bundle)) {
                    Picker(
                        String(localized: "Model", bundle: bundle),
                        selection: selectedAssistantModelProfileIDBinding
                    ) {
                        Text("Use HTML Model", bundle: bundle).tag(Optional<UUID>.none)
                        ForEach(sortedModels, id: \.id) { model in
                            Text(modelDisplayName(model)).tag(Optional(model.id))
                        }
                    }

                    infoRow(
                        String(localized: "Web Search", bundle: bundle),
                        message: String(localized: "Uses the selected model's server-side web search (Responses API or Anthropic Messages API).", bundle: bundle)
                    ) {
                        Toggle(
                            String(localized: "Web Search", bundle: bundle),
                            isOn: $externalAssistantSearchEnabled
                        )
                    }

                    // The two switches exclude each other: both answer the same selection.
                    infoRow(
                        String(localized: "Show a translation next to text when I select it", bundle: bundle),
                        message: String(localized: "Shortly after you select text, show its translation next to it. Nothing is saved.", bundle: bundle)
                    ) {
                        Toggle(
                            String(localized: "Show a translation next to text when I select it", bundle: bundle),
                            isOn: Binding(
                                get: { quickTranslateOnSelectionEnabled },
                                set: { isOn in
                                    quickTranslateOnSelectionEnabled = isOn
                                    if isOn {
                                        quickGlossOnSelectionEnabled = false
                                    }
                                }
                            )
                        )
                    }

                    infoRow(
                        String(localized: "Translate and explain text when I select it in a PDF", bundle: bundle),
                        message: String(localized: "Shortly after you select a passage in the source PDF, show its translation and a plain-language explanation.", bundle: bundle)
                    ) {
                        Toggle(
                            String(localized: "Translate and explain text when I select it in a PDF", bundle: bundle),
                            isOn: Binding(
                                get: { quickGlossOnSelectionEnabled },
                                set: { isOn in
                                    quickGlossOnSelectionEnabled = isOn
                                    if isOn {
                                        quickTranslateOnSelectionEnabled = false
                                    }
                                }
                            )
                        )
                    }

                }

                Section(String(localized: "Research Agent", bundle: bundle)) {
                    Picker(
                        String(localized: "Model", bundle: bundle),
                        selection: selectedAgentModelProfileIDBinding
                    ) {
                        Text("Use Reading Assistant Model", bundle: bundle).tag(Optional<UUID>.none)
                        ForEach(sortedModels, id: \.id) { model in
                            Text(modelDisplayName(model)).tag(Optional(model.id))
                        }
                    }

                    infoRow(
                        String(localized: "Web Search", bundle: bundle),
                        message: String(localized: "The model may use your notes and draft excerpts in its search queries.", bundle: bundle)
                    ) {
                        Toggle(
                            String(localized: "Web Search", bundle: bundle),
                            isOn: $externalAgentSearchEnabled
                        )
                    }
                }

                Section(String(localized: "Learning Records", bundle: bundle)) {
                    infoRow(
                        String(localized: "Model", bundle: bundle),
                        message: String(localized: "Organizing a learning record sends the passages you highlighted, your notes, and your questions with their answers to this model. The paper's full text is not sent.", bundle: bundle)
                    ) {
                        Picker(
                            String(localized: "Model", bundle: bundle),
                            selection: selectedLearningModelProfileIDBinding
                        ) {
                            Text("Use Reading Assistant Model", bundle: bundle).tag(Optional<UUID>.none)
                            ForEach(sortedModels, id: \.id) { model in
                                Text(modelDisplayName(model)).tag(Optional(model.id))
                            }
                        }
                    }

                    infoRow(
                        String(localized: "Organize Automatically", bundle: bundle),
                        message: String(localized: "Learning records are organized after you leave a paper, switch away from Freddie or open Echoes, once there are a few new events.", bundle: bundle)
                    ) {
                        Toggle(
                            String(localized: "Organize Automatically", bundle: bundle),
                            isOn: $automaticLearningOrganizingEnabled
                        )
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(20)
    }

    private var latexTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                Section(String(localized: "LaTeX Translation", bundle: bundle)) {
                    infoRow(
                        String(localized: "Enable arXiv LaTeX translation", bundle: bundle),
                        message: String(localized: "When enabled, Translate arXiv LaTeX appears in the reader's Translate menu. It downloads the paper source, translates its semantic units, and uses the selected external TeX distribution to compile the translated PDF.", bundle: bundle)
                    ) {
                        Toggle(
                            String(localized: "Enable arXiv LaTeX translation", bundle: bundle),
                            isOn: $latexTranslationEnabled
                        )
                    }

                    if latexTranslationEnabled, activeLaTeXInstallation?.isHealthy != true {
                        Label {
                            Text(
                                "LaTeX translation is enabled, but the selected toolchain is not ready. Install MacTeX or choose a directory that contains latexmk and a PDF engine.",
                                bundle: bundle
                            )
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                        }
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Section(String(localized: "LaTeX Installation", bundle: bundle)) {
                    infoRow(
                        String(localized: "Toolchain directory", bundle: bundle),
                        message: String(localized: "Automatic detection checks the app's PATH and common MacTeX, Homebrew, and /usr/local locations. A manually selected directory takes precedence and must contain an executable latexmk.", bundle: bundle)
                    ) {
                        Picker(
                            String(localized: "Toolchain directory", bundle: bundle),
                            selection: $latexToolchainDirectoryPath
                        ) {
                            if let automaticLaTeXLocation {
                                Text(
                                    String(
                                        format: String(localized: "Automatic (%@)", bundle: bundle),
                                        automaticLaTeXLocation
                                    )
                                )
                                .tag("")
                            } else {
                                Text("Automatic (not found)", bundle: bundle)
                                    .tag("")
                            }

                            ForEach(detectedLaTeXInstallations) { installation in
                                Text(verbatim: installation.directoryURL.path)
                                    .tag(installation.directoryURL.path)
                            }
                        }
                        .pickerStyle(.menu)
                    }

                    HStack(spacing: 10) {
                        Button(String(localized: "Refresh", bundle: bundle)) {
                            Task {
                                await refreshLaTeXInstallations()
                            }
                        }

                        Button(String(localized: "Choose Folder", bundle: bundle)) {
                            chooseLaTeXToolchainDirectory()
                        }

                        Button(String(localized: "Use Automatic Detection", bundle: bundle)) {
                            latexToolchainDirectoryPath = ""
                        }
                        .disabled(latexToolchainDirectoryPath.isEmpty)
                    }
                }

                Section(String(localized: "Current LaTeX Toolchain", bundle: bundle)) {
                    LabeledContent(String(localized: "Location on Disk", bundle: bundle)) {
                        Text(
                            activeLaTeXInstallation?.directoryURL.path
                                ?? String(localized: "Not found", bundle: bundle)
                        )
                        .foregroundStyle(activeLaTeXInstallation == nil ? .secondary : .primary)
                        .textSelection(.enabled)
                    }

                    if let installation = activeLaTeXInstallation {
                        Label {
                            Text(
                                installation.isHealthy
                                    ? String(localized: "Basic health check passed", bundle: bundle)
                                    : String(localized: "Basic health check failed", bundle: bundle)
                            )
                        } icon: {
                            Image(systemName: installation.isHealthy ? "checkmark.circle.fill" : "xmark.circle.fill")
                        }
                        .foregroundStyle(installation.isHealthy ? .green : .red)

                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)],
                            alignment: .leading,
                            spacing: 10
                        ) {
                            ForEach(installation.executables) { executable in
                                Label(
                                    executable.name,
                                    systemImage: executable.isAvailable
                                        ? "checkmark.circle.fill"
                                        : "xmark.circle"
                                )
                                .foregroundStyle(executable.isAvailable ? .green : .secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    } else {
                        Link(
                            String(localized: "Download MacTeX", bundle: bundle),
                            destination: URL(string: "https://tug.org/mactex/mactex-download.html")!
                        )
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(20)
    }

    private var digestTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                Section(String(localized: "Digest Export", bundle: bundle)) {
                    LabeledContent {
                        Text(
                            digestExportDirectoryPath.isEmpty
                                ? String(localized: "Not configured", bundle: bundle)
                                : digestExportDirectoryPath
                        )
                        .foregroundStyle(digestExportDirectoryPath.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    } label: {
                        Text("Export directory", bundle: bundle)
                    }

                    HStack(spacing: 10) {
                        Button(String(localized: "Clear", bundle: bundle)) {
                            clearDigestExportDirectory()
                        }
                        .readPaperPillButtonStyle()
                        .disabled(digestExportDirectoryPath.isEmpty)

                        Button(String(localized: "Choose Folder", bundle: bundle)) {
                            chooseDigestExportDirectory()
                        }
                        .readPaperPillButtonStyle(prominent: true)
                    }

                }

                Section(String(localized: "Markdown Template", bundle: bundle)) {
                    SettingsTemplateTextEditor(
                        text: $digestExportTemplate,
                        pendingInsertion: $digestTemplateInsertion,
                        accessibilityLabel: String(localized: "Markdown Template", bundle: bundle)
                    )
                    .frame(minHeight: 280)
                    .accessibilityLabel(String(localized: "Markdown Template", bundle: bundle))

                    HStack(spacing: 10) {
                        Menu {
                            ForEach(PaperDigestExportPolicy.templatePlaceholderTokens, id: \.self) { token in
                                Button(token) {
                                    digestTemplateInsertion = token
                                }
                            }
                        } label: {
                            Label(String(localized: "Insert Placeholder", bundle: bundle), systemImage: "text.badge.plus")
                        }

                        Button(String(localized: "Reset Default Template", bundle: bundle)) {
                            digestExportTemplate = PaperDigestExportPolicy.defaultMarkdownTemplate
                            digestStatusMessage = String(localized: "Default digest template restored.", bundle: bundle)
                        }
                    }

                    if let digestStatusMessage {
                        statusLabel(digestStatusMessage)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(20)
    }

    private var providerTab: some View {
        llmWorkspace(
            leftPanel: providerListPanel,
            rightPanel: providerDetailPanel
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(20)
    }

    private var modelTab: some View {
        llmWorkspace(
            leftPanel: modelListPanel,
            rightPanel: modelDetailPanel
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(20)
    }

    private var providerListPanel: some View {
        entityListPanel(
            title: String(localized: "Providers", bundle: bundle),
            count: sortedProviders.count
        ) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(sortedProviders, id: \.id) { provider in
                        Button {
                            selectedProviderID = provider.id
                        } label: {
                            entityListRow(isSelected: selectedProviderID == provider.id) {
                                providerListRow(provider)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(selectedProviderID == provider.id ? .isSelected : [])

                        if provider.id != sortedProviders.last?.id {
                            Divider()
                                .padding(.leading, 12)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
            }
            .background(Color.clear)
        } toolbar: {
            Button {
                resetProviderForm()
            } label: {
                Image(systemName: "plus")
            }
            .help(String(localized: "New Provider", bundle: bundle))
            .accessibilityLabel(String(localized: "New Provider", bundle: bundle))

            Button(role: .destructive) {
                showsProviderDeleteConfirmation = true
            } label: {
                Image(systemName: "trash")
            }
            .disabled(selectedProvider == nil)
            .help(String(localized: "Delete", bundle: bundle))
            .accessibilityLabel(String(localized: "Delete", bundle: bundle))
        }
    }

    private var providerDetailPanel: some View {
        llmDetailPanel {
            llmDetailSection {
                SettingsFieldRow(String(localized: "Display name", bundle: bundle)) {
                    SettingsPlainTextField(
                        text: $providerName,
                        accessibilityLabel: String(localized: "Display name", bundle: bundle)
                    )
                }
                SettingsFieldRow(String(localized: "Base URL", bundle: bundle)) {
                    SettingsPlainTextField(
                        text: $providerBaseURL,
                        accessibilityLabel: String(localized: "Base URL", bundle: bundle)
                    )
                }
                SettingsFieldRow(String(localized: "API protocol", bundle: bundle)) {
                    Picker(String(localized: "API protocol", bundle: bundle), selection: $providerAPIStyle) {
                        ForEach(LLMAPIStyle.allCases, id: \.self) { style in
                            Text(apiStyleLabel(style)).tag(style)
                        }
                    }
                    .labelsHidden()
                }
                SettingsFieldRow(
                    String(localized: "API key", bundle: bundle),
                    help: String(localized: "API keys are protected with Touch ID or your device password. After the first approval, this Freddie installation stays authorized until the app is updated or the key changes. Leaving the API key field blank while editing keeps the saved key. Servers on this Mac or your local network, such as http://127.0.0.1:18000/v1, work without a key.", bundle: bundle)
                ) {
                    SettingsSecureTextField(
                        text: $providerAPIKey,
                        placeholder: providerAPIKeyPrompt,
                        accessibilityLabel: String(localized: "API key", bundle: bundle)
                    )
                }
                SettingsFieldRow(String(localized: "Test model", bundle: bundle)) {
                    SettingsPlainTextField(
                        text: $providerTestModel,
                        accessibilityLabel: String(localized: "Test model", bundle: bundle)
                    )
                }
                SettingsFieldRow(String(localized: "Enabled", bundle: bundle)) {
                    Toggle("", isOn: $providerEnabled)
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                }
            }

            llmDetailActions {
                HStack(spacing: 10) {
                    Button(String(localized: "Reset", bundle: bundle)) {
                        if selectedProvider == nil {
                            resetProviderForm()
                        } else {
                            applySelectedProvider()
                        }
                    }
                    .readPaperPillButtonStyle()

                    Button(
                        isTestingProvider
                            ? String(localized: "Testing...", bundle: bundle)
                            : String(localized: "Test", bundle: bundle)
                    ) {
                        testProvider()
                    }
                    .readPaperPillButtonStyle()
                    .disabled(isTestingProvider || isTestingProviderWebSearch)

                    Button(
                        isTestingProviderWebSearch
                            ? String(localized: "Testing web search...", bundle: bundle)
                            : String(localized: "Test Web Search", bundle: bundle)
                    ) {
                        testProviderWebSearch()
                    }
                    .readPaperPillButtonStyle()
                    .disabled(
                        isTestingProvider
                            || isTestingProviderWebSearch
                            || providerAPIStyle.supportsServerWebSearch == false
                    )
                    .help(
                        providerAPIStyle.supportsServerWebSearch
                            ? String(localized: "Test server-side web search and capture its complete trace.", bundle: bundle)
                            : String(localized: "Web search testing requires the Responses API or the Anthropic Messages API.", bundle: bundle)
                    )

                    Button(String(localized: "Save", bundle: bundle)) {
                        saveProvider()
                    }
                    .readPaperPillButtonStyle(prominent: true)
                }

                if let providerStatusMessage {
                    statusLabel(providerStatusMessage)
                }

                if let providerOutputPreview, providerOutputPreview.isEmpty == false {
                    Text(providerOutputPreview)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }

                if let providerWebSearchStatusMessage {
                    statusLabel(providerWebSearchStatusMessage)
                }

                if let providerWebSearchOutputPreview,
                   providerWebSearchOutputPreview.isEmpty == false {
                    Text(providerWebSearchOutputPreview)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }

                if providerWebSearchSources.isEmpty == false {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(providerWebSearchSources, id: \.urlString) { source in
                                Button {
                                    guard let url = URL(string: source.urlString) else { return }
                                    NSWorkspace.shared.open(url)
                                } label: {
                                    Label(
                                        URL(string: source.urlString)?.host ?? source.urlString,
                                        systemImage: "network"
                                    )
                                    .font(.caption)
                                    .lineLimit(1)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(Color.primary.opacity(0.06), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .help(source.title ?? source.urlString)
                            }
                        }
                    }
                }

                WebSearchTracePanel(
                    store: webSearchTrace,
                    isExpanded: $showsProviderWebSearchTrace
                )
            }
        }
    }

    private var modelListPanel: some View {
        entityListPanel(
            title: String(localized: "Models", bundle: bundle),
            count: sortedModels.count
        ) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(sortedModels, id: \.id) { model in
                        Button {
                            selectedModelID = model.id
                        } label: {
                            entityListRow(isSelected: selectedModelID == model.id) {
                                modelListRow(model)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(selectedModelID == model.id ? .isSelected : [])

                        if model.id != sortedModels.last?.id {
                            Divider()
                                .padding(.leading, 12)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
            }
            .background(Color.clear)
        } toolbar: {
            Button {
                resetModelForm()
            } label: {
                Image(systemName: "plus")
            }
            .help(String(localized: "New Model", bundle: bundle))
            .accessibilityLabel(String(localized: "New Model", bundle: bundle))

            Button(role: .destructive) {
                showsModelDeleteConfirmation = true
            } label: {
                Image(systemName: "trash")
            }
            .disabled(selectedModel == nil)
            .help(String(localized: "Delete", bundle: bundle))
            .accessibilityLabel(String(localized: "Delete", bundle: bundle))
        }
    }

    private var modelDetailPanel: some View {
        llmDetailPanel {
            llmDetailSection {
                SettingsFieldRow(String(localized: "Provider", bundle: bundle)) {
                    Picker(String(localized: "Provider", bundle: bundle), selection: $modelProviderID) {
                        Text("Select Provider", bundle: bundle).tag(Optional<UUID>.none)
                        ForEach(sortedProviders, id: \.id) { provider in
                            Text(provider.name).tag(Optional(provider.id))
                        }
                    }
                    .labelsHidden()
                }
                SettingsFieldRow(String(localized: "Profile name", bundle: bundle)) {
                    SettingsPlainTextField(
                        text: $modelName,
                        accessibilityLabel: String(localized: "Profile name", bundle: bundle)
                    )
                }
                SettingsFieldRow(
                    String(localized: "Model name", bundle: bundle),
                    help: String(localized: "Profile name is only for display inside ReadPaper. Model name must match the real model identifier accepted by your provider.", bundle: bundle)
                ) {
                    SettingsPlainTextField(
                        text: $modelIdentifier,
                        accessibilityLabel: String(localized: "Model name", bundle: bundle)
                    )
                }
                SettingsFieldRow(
                    String(localized: "Model type", bundle: bundle),
                    help: String(localized: "Translation-only models such as HY-MT or NLLB translate everything they receive instead of following instructions. For them, web page and abstract translation send only the text to translate, without the system prompt, titles or neighboring paragraphs. Detect sends one test translation with the full prompt and sets the type from the answer. Automatic starts with the full prompt and switches during a translation when the model keeps repeating it. PDF translation is not affected.", bundle: bundle)
                ) {
                    HStack(spacing: 8) {
                        Picker(String(localized: "Model type", bundle: bundle), selection: $modelTranslationKind) {
                            Text("Automatic", bundle: bundle)
                                .tag(LLMTranslationModelKind.automatic)
                            Text("Translation-only model", bundle: bundle)
                                .tag(LLMTranslationModelKind.translationOnly)
                            Text("General model", bundle: bundle)
                                .tag(LLMTranslationModelKind.general)
                        }
                        .labelsHidden()

                        Button(
                            isDetectingModelKind
                                ? String(localized: "Detecting...", bundle: bundle)
                                : String(localized: "Detect", bundle: bundle)
                        ) {
                            detectModelKind()
                        }
                        .disabled(isDetectingModelKind || isTestingModel)
                        .help(String(localized: "Send one test translation to find out whether this model follows instructions.", bundle: bundle))
                    }
                }
                SettingsFieldRow(
                    String(localized: "Accepts images", bundle: bundle),
                    help: String(localized: "Turn this on for a model that reads images. Scanned PDFs are translated by reading each page image, so they need one such model; the first one in your routes is used. Detect sends one small image with a number and checks that the model reads it back.", bundle: bundle)
                ) {
                    HStack(spacing: 8) {
                        Toggle("", isOn: $modelAcceptsImages)
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            .accessibilityLabel(String(localized: "Accepts images", bundle: bundle))

                        Button(
                            isDetectingImageInput
                                ? String(localized: "Detecting...", bundle: bundle)
                                : String(localized: "Detect", bundle: bundle)
                        ) {
                            detectImageInput()
                        }
                        .disabled(isDetectingImageInput || isDetectingModelKind || isTestingModel)
                        .help(String(localized: "Send one small image to find out whether this model reads images.", bundle: bundle))
                    }
                }
                SettingsFieldRow(String(localized: "Enabled", bundle: bundle)) {
                    Toggle("", isOn: $modelEnabled)
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                }

                DisclosureGroup(isExpanded: $showsModelAdvancedOptions) {
                    VStack(alignment: .leading, spacing: 12) {
                        SettingsFieldRow(
                            String(localized: "Thinking Mode", bundle: bundle),
                            help: String(localized: "Thinking mode controls whether the model outputs a chain of thought before answering (for example DeepSeek V4). Reasoning effort is omitted while thinking is disabled.", bundle: bundle)
                        ) {
                            Picker(String(localized: "Thinking Mode", bundle: bundle), selection: $modelThinkingMode) {
                                Text(String(localized: "Default", bundle: bundle))
                                    .tag(Optional<LLMThinkingMode>.none)
                                ForEach(LLMThinkingMode.allCases, id: \.self) { mode in
                                    Text(thinkingModeLabel(mode))
                                        .tag(Optional(mode))
                                }
                            }
                            .labelsHidden()
                        }
                        SettingsFieldRow(String(localized: "Reasoning Effort", bundle: bundle)) {
                            Picker(String(localized: "Reasoning Effort", bundle: bundle), selection: $modelReasoningEffort) {
                                Text(String(localized: "Default", bundle: bundle))
                                    .tag(Optional<LLMReasoningEffort>.none)
                                ForEach(LLMReasoningEffort.allCases, id: \.self) { effort in
                                    Text(reasoningEffortLabel(effort))
                                        .tag(Optional(effort))
                                }
                            }
                            .labelsHidden()
                            .disabled(modelThinkingMode == .disabled)
                        }
                        SettingsFieldRow(String(localized: "Temperature", bundle: bundle)) {
                            SettingsPlainTextField(
                                text: $modelTemperature,
                                accessibilityLabel: String(localized: "Temperature", bundle: bundle)
                            )
                        }
                        SettingsFieldRow(String(localized: "Top-P", bundle: bundle)) {
                            SettingsPlainTextField(
                                text: $modelTopP,
                                accessibilityLabel: String(localized: "Top-P", bundle: bundle)
                            )
                        }
                        SettingsFieldRow(
                            String(localized: "Max tokens", bundle: bundle),
                            help: String(localized: "Limits output tokens, including reasoning tokens. Leave blank to use the default limit. If a response is cut off, increase this value or lower Reasoning Effort.", bundle: bundle)
                        ) {
                            SettingsPlainTextField(
                                text: $modelMaxTokens,
                                accessibilityLabel: String(localized: "Max tokens", bundle: bundle)
                            )
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    Text("Advanced Parameters", bundle: bundle)
                        .font(.subheadline.weight(.medium))
                }
            }

            llmDetailActions {
                HStack(spacing: 10) {
                    Button(String(localized: "Reset", bundle: bundle)) {
                        if selectedModel == nil {
                            resetModelForm()
                        } else {
                            applySelectedModel()
                        }
                    }
                    .readPaperPillButtonStyle()

                    Button(
                        isTestingModel
                            ? String(localized: "Testing...", bundle: bundle)
                            : String(localized: "Test", bundle: bundle)
                    ) {
                        testModel()
                    }
                    .readPaperPillButtonStyle()
                    .disabled(isTestingModel)

                    Button(String(localized: "Save", bundle: bundle)) {
                        saveModel()
                    }
                    .readPaperPillButtonStyle(prominent: true)
                }

                if let selectedModelLastTestedAt {
                    Text(
                        String(
                            format: String(localized: "Last tested: %@", bundle: bundle),
                            selectedModelLastTestedAt.formatted(date: .abbreviated, time: .shortened)
                        )
                    )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if let modelStatusMessage {
                    statusLabel(modelStatusMessage)
                }

                if let modelOutputPreview, modelOutputPreview.isEmpty == false {
                    Text(modelOutputPreview)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder
    private func statusLabel(_ message: String) -> some View {
        Text(message)
            .font(.footnote)
            .foregroundStyle(AppLocalization.isErrorMessage(message, bundle: bundle) ? .red : .secondary)
            .textSelection(.enabled)
    }

    private func llmWorkspace<LeftPanel: View, RightPanel: View>(
        leftPanel: LeftPanel,
        rightPanel: RightPanel
    ) -> some View {
        HStack(alignment: .top, spacing: 16) {
            leftPanel
                .frame(width: 310)
                .frame(maxHeight: .infinity)

            rightPanel
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func infoRow<Control: View>(
        _ title: String,
        message: String,
        @ViewBuilder control: () -> Control
    ) -> some View {
        LabeledContent {
            control()
                .labelsHidden()
        } label: {
            ReadPaperInfoLabel(title, message: message)
        }
    }

    // Both columns use explicit card insets, so the detail pane has no additional Form margins.
    private func llmDetailPanel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Keep the sections' outer stroke inside the scroll view's clip bounds.
                .padding(1)
        }
    }

    private func llmDetailSection<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16, content: content)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(panelBackground)
            .overlay {
                RoundedRectangle(cornerRadius: ReadPaperRadius.card, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
            }
    }

    private func llmDetailActions<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func entityListPanel<ListContent: View, ToolbarContent: View>(
        title: String,
        count: Int,
        @ViewBuilder content: () -> ListContent,
        @ViewBuilder toolbar: () -> ToolbarContent
    ) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                Text(title)
                    .font(.headline.weight(.medium))

                Text("\(count)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.16))
                    )

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider()

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            HStack(spacing: 8) {
                toolbar()
                Spacer(minLength: 0)
            }
            .buttonStyle(.borderless)
            .frame(height: 28)
            .padding(.horizontal, 8)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.28))
        }
        .background(panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: ReadPaperRadius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: ReadPaperRadius.card, style: .continuous)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 0.5)
        }
    }

    private var panelBackground: some View {
        RoundedRectangle(cornerRadius: ReadPaperRadius.card, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.3))
    }

    private func entityListRow<RowContent: View>(
        isSelected: Bool,
        @ViewBuilder content: () -> RowContent
    ) -> some View {
        content()
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous))
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous)
                        .fill(Color(nsColor: .selectedContentBackgroundColor).opacity(0.18))
                }
            }
    }

    private func providerListRow(_ provider: LLMProviderProfile) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Text(provider.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)

                Spacer(minLength: 0)

                if providerIDsWithStoredAPIKeys.contains(provider.id) {
                    Image(systemName: "key.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(String(localized: "API key saved", bundle: bundle))
                } else if LLMLocalEndpoint.isLocal(provider.baseURL) {
                    Image(systemName: "desktopcomputer")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help(String(localized: "Local server: no API key needed", bundle: bundle))
                        .accessibilityLabel(String(localized: "Local server: no API key needed", bundle: bundle))
                }

                Image(systemName: provider.isEnabled ? "checkmark.circle.fill" : "slash.circle")
                    .font(.caption)
                    .foregroundStyle(provider.isEnabled ? .green : .secondary)
                    .accessibilityLabel(
                        provider.isEnabled
                            ? String(localized: "Enabled", bundle: bundle)
                            : String(localized: "Disabled", bundle: bundle)
                    )
            }

            Text(provider.baseURL)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .textSelection(.enabled)

            Text(apiStyleLabel(apiStyleStore.apiStyle(for: provider.id)))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .opacity(provider.isEnabled ? 1 : 0.68)
    }

    private func modelListRow(_ model: LLMModelProfile) -> some View {
        let providerName = providerDisplayName(for: model)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Text(model.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)

                Spacer(minLength: 0)

                if model.lastTestedAt != nil {
                    Image(systemName: "checkmark.seal")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(String(localized: "Tested", bundle: bundle))
                }

                Image(systemName: model.isEnabled ? "checkmark.circle.fill" : "slash.circle")
                    .font(.caption)
                    .foregroundStyle(model.isEnabled ? .green : .secondary)
                    .accessibilityLabel(
                        model.isEnabled
                            ? String(localized: "Enabled", bundle: bundle)
                            : String(localized: "Disabled", bundle: bundle)
                    )
            }

            Text(providerName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Text(model.modelName)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .textSelection(.enabled)
        }
        .padding(.vertical, 4)
        .opacity(model.isEnabled ? 1 : 0.68)
    }

    private var isTranslationRouteReady: Bool {
        hasHTMLRouteSelection && hasPDFRouteSelection
    }

    private var quickSetupDescriptor: LLMDefaultProfiles.ProviderDescriptor {
        quickSetupProviderID.flatMap(LLMDefaultProfiles.provider(for:))
            ?? LLMDefaultProfiles.providers[0]
    }

    private var quickSetupProviderBinding: Binding<UUID> {
        Binding(
            get: { quickSetupDescriptor.id },
            set: { newValue in
                guard quickSetupProviderID != newValue else { return }
                quickSetupProviderID = newValue
                quickSetupAPIKey = ""
                quickSetupStatusMessage = nil
                if quickSetupDescriptor.isLocal {
                    loadQuickSetupLocalFields()
                }
            }
        )
    }

    private func quickSetupDisplayName(_ descriptor: LLMDefaultProfiles.ProviderDescriptor) -> String {
        descriptor.isLocal ? String(localized: "Local Model", bundle: bundle) : descriptor.name
    }

    private var quickSetupCanRun: Bool {
        if quickSetupDescriptor.isLocal {
            return quickSetupBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                && quickSetupModelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }
        return quickSetupAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            || quickSetupHasStoredAPIKey
    }

    /// Starts from the saved local profile (or the built-in default), like `target(for:)`.
    private func loadQuickSetupLocalFields() {
        let target = LLMQuickSetup(apiStyleStore: apiStyleStore)
            .target(for: quickSetupDescriptor, providers: providers, models: models)
        quickSetupBaseURL = target.baseURL
        quickSetupModelName = target.modelName
        quickSetupDetectedModels = []
        quickSetupDetectionMessage = nil
    }

    /// Lists the server's models shortly after the address stops changing, and picks
    /// the first one when the current name is not among them.
    private func detectQuickSetupModels() async {
        let baseURL = quickSetupBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard baseURL.isEmpty == false else {
            quickSetupDetectedModels = []
            quickSetupDetectionMessage = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(500))
        guard Task.isCancelled == false else { return }

        isDetectingQuickSetupModels = true
        defer { isDetectingQuickSetupModels = false }
        do {
            let modelIDs = try await validator.listModels(baseURL: baseURL)
            guard Task.isCancelled == false else { return }
            quickSetupDetectedModels = modelIDs
            let currentName = quickSetupModelName.trimmingCharacters(in: .whitespacesAndNewlines)
            if let first = modelIDs.first, modelIDs.contains(currentName) == false {
                quickSetupModelName = first
            }
            // Success shows as the model menu; only problems need words.
            quickSetupDetectionMessage = modelIDs.isEmpty
                ? String(localized: "The server is running but lists no models.", bundle: bundle)
                : nil
        } catch {
            guard Task.isCancelled == false else { return }
            quickSetupDetectedModels = []
            quickSetupDetectionMessage = AppLocalization.format(
                "Could not list models: %@",
                bundle: bundle,
                AppLocalization.errorMessage(error, bundle: bundle)
            )
        }
    }

    private var quickSetupHasStoredAPIKey: Bool {
        guard let provider = providers.first(where: { $0.id == quickSetupDescriptor.id }) else { return false }
        return providerIDsWithStoredAPIKeys.contains(provider.id)
    }

    private var translationRouteSummary: String {
        let htmlModel = models.first { $0.id == settings.selectedHTMLModelProfileID }
        let pdfModel = models.first { $0.id == settings.selectedPDFModelProfileID }
        guard let htmlModel, let pdfModel else { return "" }
        if htmlModel.id == pdfModel.id {
            return AppLocalization.format(
                "HTML and PDF translation use %@.",
                bundle: bundle,
                modelDisplayName(htmlModel)
            )
        }
        return AppLocalization.format(
            "HTML translation uses %1$@; PDF translation uses %2$@.",
            bundle: bundle,
            modelDisplayName(htmlModel),
            modelDisplayName(pdfModel)
        )
    }

    @ViewBuilder
    private var gettingStartedPanel: some View {
        quickSetupCard

        Button(String(localized: "Skip", bundle: bundle)) {
            didDismissGettingStarted = true
        }
        .readPaperPillButtonStyle()
    }

    private var quickSetupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isTranslationRouteReady, !showsQuickSetupForm {
                Label(translationRouteSummary, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let quickSetupStatusMessage {
                    statusLabel(quickSetupStatusMessage)
                }

                Button(String(localized: "Use Another Provider", bundle: bundle)) {
                    quickSetupStatusMessage = nil
                    showsQuickSetupForm = true
                }
                .readPaperPillButtonStyle()
            } else {
                quickSetupForm
            }
        }
        .padding(.vertical, 6)
    }

    private var quickSetupForm: some View {
        let descriptor = quickSetupDescriptor

        return VStack(alignment: .leading, spacing: 10) {
            Picker(String(localized: "Provider", bundle: bundle), selection: quickSetupProviderBinding) {
                ForEach(LLMDefaultProfiles.providers, id: \.id) { provider in
                    Text(verbatim: quickSetupDisplayName(provider)).tag(provider.id)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(isRunningQuickSetup)

            if descriptor.isLocal {
                quickSetupLocalFields(descriptor)
            } else {
                SettingsFieldRow(String(localized: "API key", bundle: bundle)) {
                    SettingsSecureTextField(
                        text: $quickSetupAPIKey,
                        placeholder: quickSetupHasStoredAPIKey && quickSetupAPIKey.isEmpty
                            ? String(repeating: "•", count: 12)
                            : "",
                        accessibilityLabel: String(localized: "API key", bundle: bundle)
                    )
                }

                if let apiKeyPageURL = descriptor.apiKeyPageURL {
                    Link(String(localized: "Get an API Key", bundle: bundle), destination: apiKeyPageURL)
                }
            }

            HStack(spacing: 10) {
                if isTranslationRouteReady {
                    Button(String(localized: "Cancel", bundle: bundle)) {
                        quickSetupAPIKey = ""
                        quickSetupStatusMessage = nil
                        showsQuickSetupForm = false
                    }
                    .readPaperPillButtonStyle()
                    .disabled(isRunningQuickSetup)
                }

                Button(
                    isRunningQuickSetup
                        ? String(localized: "Testing connection...", bundle: bundle)
                        : String(localized: "Test and Use for Translation", bundle: bundle)
                ) {
                    runQuickSetup()
                }
                .readPaperPillButtonStyle(prominent: true)
                .disabled(isRunningQuickSetup || !quickSetupCanRun)

                if isRunningQuickSetup {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if let quickSetupStatusMessage {
                statusLabel(quickSetupStatusMessage)
            }
        }
    }

    @ViewBuilder
    private func quickSetupLocalFields(_ descriptor: LLMDefaultProfiles.ProviderDescriptor) -> some View {
        SettingsFieldRow(
            String(localized: "Base URL", bundle: bundle),
            help: String(localized: "No API key needed. Works with OpenAI-compatible servers on this Mac or your network, such as oMLX, LM Studio, Ollama, llama.cpp and vLLM.", bundle: bundle)
        ) {
            SettingsPlainTextField(
                text: $quickSetupBaseURL,
                placeholder: descriptor.baseURL,
                accessibilityLabel: String(localized: "Base URL", bundle: bundle)
            )
        }
        .disabled(isRunningQuickSetup)

        SettingsFieldRow(String(localized: "Model", bundle: bundle)) {
            HStack(spacing: 6) {
                SettingsPlainTextField(
                    text: $quickSetupModelName,
                    placeholder: descriptor.model.modelName,
                    accessibilityLabel: String(localized: "Model", bundle: bundle)
                )
                if quickSetupDetectedModels.isEmpty == false {
                    Menu {
                        ForEach(quickSetupDetectedModels, id: \.self) { modelID in
                            Button(modelID) { quickSetupModelName = modelID }
                        }
                    } label: {
                        Image(systemName: "chevron.up.chevron.down")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(String(localized: "Models on this server", bundle: bundle))
                    .accessibilityLabel(String(localized: "Models on this server", bundle: bundle))
                }
                if isDetectingQuickSetupModels {
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
        .disabled(isRunningQuickSetup)
        .onAppear {
            if quickSetupBaseURL.isEmpty {
                loadQuickSetupLocalFields()
            }
        }
        .task(id: quickSetupBaseURL) {
            await detectQuickSetupModels()
        }

        if let quickSetupDetectionMessage {
            Label(quickSetupDetectionMessage, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var dismissedGettingStartedPanel: some View {
        Button(String(localized: "Show Guide Again", bundle: bundle)) {
            didDismissGettingStarted = false
        }
        .readPaperPillButtonStyle()
    }

    private func loadInitialSelectionIfNeeded() {
        normalizeSelections()
        if selectedProviderID == nil {
            selectedProviderID = sortedProviders.first?.id
        }
        if selectedModelID == nil {
            selectedModelID = sortedModels.first?.id
        }
        if selectedProviderID == nil {
            resetProviderForm()
        } else {
            applySelectedProvider()
        }
        if selectedModelID == nil {
            resetModelForm()
        } else {
            applySelectedModel()
        }
    }

    /// Selects the model the reader asked for and opens its Advanced Parameters. The request
    /// is consumed so reopening Settings later does not jump back to it.
    private func revealRequestedModelIfNeeded() {
        guard let modelID = UUID(uuidString: modelToRevealRawValue) else { return }
        modelToRevealRawValue = ""
        guard models.contains(where: { $0.id == modelID }) else { return }
        revealedModelID = modelID
        if selectedModelID == modelID {
            // Re-applying would discard unsaved edits to the form.
            showsModelAdvancedOptions = true
        } else {
            selectedModelID = modelID
        }
    }

    private func normalizeSelections() {
        if let currentProviderID = selectedProviderID,
           providers.contains(where: { $0.id == currentProviderID }) == false {
            selectedProviderID = nil
        }
        if let currentModelID = selectedModelID,
           models.contains(where: { $0.id == currentModelID }) == false {
            selectedModelID = nil
        }
        if let htmlModelID = settings.selectedHTMLModelProfileID,
           models.contains(where: { $0.id == htmlModelID }) == false {
            settings.selectedHTMLModelProfileID = nil
        }
        if let pdfModelID = settings.selectedPDFModelProfileID,
           models.contains(where: { $0.id == pdfModelID }) == false {
            settings.selectedPDFModelProfileID = nil
        }
        if let assistantModelID = UUID(uuidString: selectedAssistantModelProfileIDRawValue),
           models.contains(where: { $0.id == assistantModelID }) == false {
            selectedAssistantModelProfileIDRawValue = ""
        }
    }

    private func applySelectedProvider() {
        guard let provider = selectedProvider else {
            resetProviderForm()
            return
        }
        providerName = provider.name
        providerBaseURL = provider.baseURL
        providerAPIKey = ""
        providerTestModel = provider.testModel
        providerAPIStyle = apiStyleStore.apiStyle(for: provider.id)
        providerEnabled = provider.isEnabled
        providerHasStoredAPIKey = hasStoredAPIKey(ref: provider.apiKeyRef)
        providerStatusMessage = nil
        providerOutputPreview = nil
        resetProviderWebSearchTestState()
    }

    private func applySelectedModel() {
        guard let model = selectedModel else {
            resetModelForm()
            return
        }
        modelProviderID = model.providerID
        modelName = model.name
        modelIdentifier = model.modelName
        modelTemperature = model.temperature.map { String($0) } ?? ""
        modelTopP = model.topP.map { String($0) } ?? ""
        modelMaxTokens = model.maxTokens.map { String($0) } ?? ""
        modelThinkingMode = model.thinkingModeValue
        modelReasoningEffort = model.reasoningEffortValue
        modelEnabled = model.isEnabled
        modelTranslationKind = translationModelKindStore.kind(for: model.id)
        modelAcceptsImages = imageInputStore.acceptsImages(for: model.id)
        showsModelAdvancedOptions = model.id == revealedModelID
            || model.temperature != nil
            || model.topP != nil
            || model.maxTokens != nil
            || model.thinkingModeValue != nil
            || model.reasoningEffortValue != nil
        modelStatusMessage = nil
        modelOutputPreview = nil
    }

    private func resetProviderForm() {
        selectedProviderID = nil
        providerName = ""
        providerBaseURL = "https://api.openai.com/v1"
        providerAPIKey = ""
        providerTestModel = ""
        providerAPIStyle = .chatCompletions
        providerEnabled = true
        providerHasStoredAPIKey = false
        providerStatusMessage = nil
        providerOutputPreview = nil
        resetProviderWebSearchTestState()
    }

    private func resetModelForm() {
        selectedModelID = nil
        modelProviderID = sortedProviders.first?.id
        modelName = ""
        modelIdentifier = ""
        modelTemperature = ""
        modelTopP = ""
        modelMaxTokens = ""
        modelThinkingMode = nil
        modelReasoningEffort = nil
        modelEnabled = true
        modelTranslationKind = .automatic
        modelAcceptsImages = false
        showsModelAdvancedOptions = false
        modelStatusMessage = nil
        modelOutputPreview = nil
    }

    private func saveProvider() {
        do {
            let normalizedName = providerName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalizedName.isEmpty == false else {
                throw SettingsValidationError.message(String(localized: "Provider name cannot be empty.", bundle: bundle))
            }

            let normalizedBaseURL = try validator.normalizedBaseURL(providerBaseURL)
            let normalizedTestModel = try validator.validateModelName(providerTestModel)
            let normalizedAPIStyle = providerAPIStyle
            let now = Date()

            let provider: LLMProviderProfile
            if let existing = selectedProvider {
                provider = existing
            } else {
                let providerID = UUID()
                provider = LLMProviderProfile(
                    id: providerID,
                    name: normalizedName,
                    baseURL: normalizedBaseURL,
                    apiKeyRef: LLMConfigurationBootstrapper.makeAPIKeyRef(providerID: providerID),
                    testModel: normalizedTestModel,
                    isEnabled: providerEnabled,
                    createdAt: now,
                    modifiedAt: now
                )
                modelContext.insert(provider)
            }

            provider.name = normalizedName
            provider.baseURL = normalizedBaseURL
            provider.testModel = normalizedTestModel
            provider.isEnabled = providerEnabled
            provider.modifiedAt = now
            apiStyleStore.setAPIStyle(normalizedAPIStyle, for: provider.id)

            let trimmedAPIKey = providerAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let savedAPIKey: Bool
            if trimmedAPIKey.isEmpty == false {
                try keychainStore.save(trimmedAPIKey, account: provider.apiKeyRef)
                savedAPIKey = true
            } else {
                savedAPIKey = try keychainStore.migrateToUserPresenceIfNeeded(account: provider.apiKeyRef)
                guard savedAPIKey || LLMLocalEndpoint.isLocal(normalizedBaseURL) else {
                    throw LLMProviderValidationError.emptyAPIKey
                }
            }

            LLMDefaultRouteActivator().selectRoutesIfNeeded(
                for: provider.id,
                settings: settings,
                providers: providers.contains(where: { $0.id == provider.id }) ? providers : providers + [provider],
                models: models,
                hasStoredAPIKey: hasStoredAPIKey
            )
            settings.modifiedAt = now
            try modelContext.save()

            selectedProviderID = provider.id
            providerAPIKey = ""
            providerHasStoredAPIKey = savedAPIKey
            if savedAPIKey {
                providerIDsWithStoredAPIKeys.insert(provider.id)
            } else {
                providerIDsWithStoredAPIKeys.remove(provider.id)
            }
            providerStatusMessage = String(localized: "Provider saved.", bundle: bundle)
            providerOutputPreview = nil
            resetProviderWebSearchTestState()
        } catch {
            providerStatusMessage = AppLocalization.errorMessage(error, bundle: bundle)
        }
    }

    private func deleteSelectedProvider() {
        guard let provider = selectedProvider else { return }
        let providerID = provider.id
        let isBuiltInProvider = LLMDefaultProfiles.isBuiltInProvider(providerID)

        let relatedModelIDs = Set(models.filter { $0.providerID == provider.id }.map(\.id))
        let relatedBuiltInModelIDs = relatedModelIDs.filter(LLMDefaultProfiles.isBuiltInModel)
        for model in models where relatedModelIDs.contains(model.id) {
            modelContext.delete(model)
        }
        if let htmlModelID = settings.selectedHTMLModelProfileID, relatedModelIDs.contains(htmlModelID) {
            settings.selectedHTMLModelProfileID = nil
        }
        if let pdfModelID = settings.selectedPDFModelProfileID, relatedModelIDs.contains(pdfModelID) {
            settings.selectedPDFModelProfileID = nil
        }
        if let assistantModelID = UUID(uuidString: selectedAssistantModelProfileIDRawValue),
           relatedModelIDs.contains(assistantModelID) {
            selectedAssistantModelProfileIDRawValue = ""
        }
        if let agentModelID = UUID(uuidString: selectedAgentModelProfileIDRawValue),
           relatedModelIDs.contains(agentModelID) {
            selectedAgentModelProfileIDRawValue = ""
        }
        for modelID in relatedModelIDs {
            imageInputStore.removeSetting(for: modelID)
        }
        modelContext.delete(provider)
        apiStyleStore.removeAPIStyle(for: provider.id)

        do {
            settings.modifiedAt = Date()
            try modelContext.save()
            try? keychainStore.delete(account: provider.apiKeyRef)
            providerIDsWithStoredAPIKeys.remove(providerID)
            if isBuiltInProvider {
                defaultProfileDeletionStore.markProviderDeleted(providerID)
            }
            for modelID in relatedBuiltInModelIDs {
                defaultProfileDeletionStore.markModelDeleted(modelID)
            }
            resetProviderForm()
            if let selectedModelID, relatedModelIDs.contains(selectedModelID) {
                resetModelForm()
            }
            providerStatusMessage = String(localized: "Provider deleted.", bundle: bundle)
            providerOutputPreview = nil
        } catch {
            providerStatusMessage = AppLocalization.errorMessage(error, bundle: bundle)
        }
    }

    private func testProvider() {
        isTestingProvider = true
        providerStatusMessage = String(localized: "Testing provider...", bundle: bundle)
        providerOutputPreview = nil

        Task { @MainActor in
            defer { isTestingProvider = false }

            do {
                let apiKey = try apiKeyForTest(
                    typed: providerAPIKey,
                    storedRef: selectedProvider?.apiKeyRef
                )

                let result = try await validator.testConnection(
                    baseURL: providerBaseURL,
                    apiStyle: providerAPIStyle,
                    apiKey: apiKey,
                    model: providerTestModel
                )

                providerStatusMessage = String(
                    format: String(localized: "Provider test passed in %d ms.", bundle: bundle),
                    result.latencyMs
                )
                providerOutputPreview = result.outputPreview
            } catch {
                providerStatusMessage = AppLocalization.errorMessage(error, bundle: bundle)
                providerOutputPreview = nil
            }
        }
    }

    private func testProviderWebSearch() {
        isTestingProviderWebSearch = true
        providerWebSearchStatusMessage = String(localized: "Testing web search...", bundle: bundle)
        providerWebSearchOutputPreview = nil
        providerWebSearchSources = []
        webSearchTrace.reset()
        showsProviderWebSearchTrace = true

        Task { @MainActor in
            defer { isTestingProviderWebSearch = false }

            do {
                let apiKey = try apiKeyForTest(
                    typed: providerAPIKey,
                    storedRef: selectedProvider?.apiKeyRef
                )

                let result = try await validator.testWebSearch(
                    baseURL: providerBaseURL,
                    apiStyle: providerAPIStyle,
                    apiKey: apiKey,
                    model: providerTestModel,
                    onTraceUpdated: { appendedEntries in
                        await webSearchTrace.append(appendedEntries)
                    }
                )

                providerWebSearchStatusMessage = AppLocalization.format(
                    "Web search test passed in %d ms with %d source URLs.",
                    bundle: bundle,
                    result.latencyMs,
                    result.sources.count
                )
                providerWebSearchOutputPreview = result.outputPreview
                providerWebSearchSources = result.sources
            } catch {
                providerWebSearchStatusMessage = AppLocalization.errorMessage(error, bundle: bundle)
                providerWebSearchOutputPreview = nil
                providerWebSearchSources = []
            }
        }
    }

    private func resetProviderWebSearchTestState() {
        providerWebSearchStatusMessage = nil
        providerWebSearchOutputPreview = nil
        providerWebSearchSources = []
        webSearchTrace.reset()
        showsProviderWebSearchTrace = false
    }

    private func saveModel() {
        do {
            guard let modelProviderID else {
                throw SettingsValidationError.message(String(localized: "Select a provider for the model.", bundle: bundle))
            }

            let normalizedName = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard normalizedName.isEmpty == false else {
                throw SettingsValidationError.message(String(localized: "Model profile name cannot be empty.", bundle: bundle))
            }

            let validatedIdentifier = try validator.validateModelName(modelIdentifier)
            let temperature = try parseOptionalDouble(modelTemperature, label: String(localized: "Temperature", bundle: bundle))
            let topP = try parseOptionalDouble(modelTopP, label: String(localized: "Top-P", bundle: bundle))
            let maxTokens = try parseOptionalInt(modelMaxTokens, label: String(localized: "Max tokens", bundle: bundle))
            let thinkingMode = modelThinkingMode
            let reasoningEffort = modelReasoningEffort
            let now = Date()

            let model: LLMModelProfile
            if let existing = selectedModel {
                model = existing
            } else {
                model = LLMModelProfile(
                    providerID: modelProviderID,
                    name: normalizedName,
                    modelName: validatedIdentifier,
                    temperature: temperature,
                    topP: topP,
                    maxTokens: maxTokens,
                    thinkingMode: thinkingMode,
                    reasoningEffort: reasoningEffort,
                    isEnabled: modelEnabled,
                    createdAt: now,
                    modifiedAt: now
                )
                modelContext.insert(model)
            }

            model.providerID = modelProviderID
            model.name = normalizedName
            model.modelName = validatedIdentifier
            model.temperature = temperature
            model.topP = topP
            model.maxTokens = maxTokens
            model.thinkingModeValue = thinkingMode
            model.reasoningEffortValue = reasoningEffort
            model.isEnabled = modelEnabled
            model.modifiedAt = now

            settings.modifiedAt = now
            try modelContext.save()
            translationModelKindStore.setKind(modelTranslationKind, for: model.id)
            imageInputStore.setAcceptsImages(modelAcceptsImages, for: model.id)

            selectedModelID = model.id
            modelStatusMessage = String(localized: "Model saved.", bundle: bundle)
            modelOutputPreview = nil
        } catch {
            modelStatusMessage = AppLocalization.errorMessage(error, bundle: bundle)
        }
    }

    private func deleteSelectedModel() {
        guard let model = selectedModel else { return }
        let modelID = model.id
        let isBuiltInModel = LLMDefaultProfiles.isBuiltInModel(modelID)
        if settings.selectedHTMLModelProfileID == model.id {
            settings.selectedHTMLModelProfileID = nil
        }
        if settings.selectedPDFModelProfileID == model.id {
            settings.selectedPDFModelProfileID = nil
        }
        if UUID(uuidString: selectedAssistantModelProfileIDRawValue) == model.id {
            selectedAssistantModelProfileIDRawValue = ""
        }
        if UUID(uuidString: selectedAgentModelProfileIDRawValue) == model.id {
            selectedAgentModelProfileIDRawValue = ""
        }
        modelContext.delete(model)
        translationModelKindStore.setKind(.automatic, for: modelID)
        imageInputStore.removeSetting(for: modelID)

        do {
            settings.modifiedAt = Date()
            try modelContext.save()
            if isBuiltInModel {
                defaultProfileDeletionStore.markModelDeleted(modelID)
            }
            resetModelForm()
            modelStatusMessage = String(localized: "Model deleted.", bundle: bundle)
            modelOutputPreview = nil
        } catch {
            modelStatusMessage = AppLocalization.errorMessage(error, bundle: bundle)
        }
    }

    private func testModel() {
        isTestingModel = true
        modelStatusMessage = String(localized: "Testing model...", bundle: bundle)
        modelOutputPreview = nil

        Task { @MainActor in
            defer { isTestingModel = false }

            do {
                guard let modelProviderID else {
                    throw SettingsValidationError.message(String(localized: "Select a provider for the model.", bundle: bundle))
                }
                guard let provider = providers.first(where: { $0.id == modelProviderID }) else {
                    throw LLMRouteError.providerNotFound
                }

                let apiKey = try apiKeyForTest(typed: "", storedRef: provider.apiKeyRef)
                let result = try await validator.testConnection(
                    baseURL: provider.baseURL,
                    apiStyle: apiStyleStore.apiStyle(for: provider.id),
                    apiKey: apiKey,
                    model: modelIdentifier,
                    temperature: try parseOptionalDouble(modelTemperature, label: String(localized: "Temperature", bundle: bundle)),
                    topP: try parseOptionalDouble(modelTopP, label: String(localized: "Top-P", bundle: bundle)),
                    maxTokens: try parseOptionalInt(modelMaxTokens, label: String(localized: "Max tokens", bundle: bundle)),
                    thinkingMode: modelThinkingMode,
                    reasoningEffort: modelReasoningEffort
                )

                if let selectedModel {
                    selectedModel.lastTestedAt = Date()
                    selectedModel.modifiedAt = Date()
                    try? modelContext.save()
                }

                modelStatusMessage = String(
                    format: String(localized: "Model test passed in %d ms.", bundle: bundle),
                    result.latencyMs
                )
                modelOutputPreview = result.outputPreview
            } catch {
                modelStatusMessage = AppLocalization.errorMessage(error, bundle: bundle)
                modelOutputPreview = nil
            }
        }
    }

    /// Probes the model being edited. A saved model keeps the result right away;
    /// a new one keeps it when it is saved, like the other fields.
    private func detectModelKind() {
        isDetectingModelKind = true
        modelStatusMessage = String(localized: "Sending a test translation...", bundle: bundle)
        modelOutputPreview = nil

        Task { @MainActor in
            defer { isDetectingModelKind = false }

            do {
                guard let modelProviderID else {
                    throw SettingsValidationError.message(String(localized: "Select a provider for the model.", bundle: bundle))
                }
                guard let provider = providers.first(where: { $0.id == modelProviderID }) else {
                    throw LLMRouteError.providerNotFound
                }
                let modelName = try validator.validateModelName(modelIdentifier)
                let storedKey = try apiKeyForTest(typed: "", storedRef: provider.apiKeyRef)
                guard let apiKey = LLMLocalEndpoint.effectiveAPIKey(storedKey, baseURL: provider.baseURL) else {
                    throw LLMRouteError.missingAPIKey(provider.name)
                }
                let apiStyle = apiStyleStore.apiStyle(for: provider.id)
                let route = LLMModelRouteSnapshot(
                    providerProfileID: provider.id,
                    providerName: provider.name,
                    modelProfileID: selectedModel?.id ?? UUID(),
                    modelProfileName: modelName,
                    baseURL: provider.baseURL,
                    apiStyle: apiStyle,
                    apiKeyRef: provider.apiKeyRef,
                    modelName: modelName,
                    temperature: try parseOptionalDouble(modelTemperature, label: String(localized: "Temperature", bundle: bundle)),
                    topP: try parseOptionalDouble(modelTopP, label: String(localized: "Top-P", bundle: bundle)),
                    maxTokens: try parseOptionalInt(modelMaxTokens, label: String(localized: "Max tokens", bundle: bundle)),
                    thinkingMode: modelThinkingMode,
                    reasoningEffort: modelReasoningEffort
                )
                let outcome = try await TranslationModelKindProbe.detect(
                    client: TranslationLLMClient(),
                    route: route,
                    apiKey: apiKey,
                    targetLanguage: settings.targetLanguage
                )
                modelOutputPreview = outcome.contextualOutput

                let detectedKind: LLMTranslationModelKind
                switch outcome.result {
                case .general:
                    detectedKind = .general
                    modelStatusMessage = String(localized: "The model translated only the requested paragraph, so it is a general model.", bundle: bundle)
                case .translationOnly:
                    detectedKind = .translationOnly
                    modelStatusMessage = String(localized: "The model translated the whole prompt instead of following it, so it is a translation-only model. Translations will send only the source text.", bundle: bundle)
                case .inconclusive(let issue):
                    modelStatusMessage = AppLocalization.format(
                        "Could not tell the model type: %@. The setting was not changed.",
                        bundle: bundle,
                        issue.localizedDescription
                    )
                    return
                }
                modelTranslationKind = detectedKind
                if let selectedModel {
                    translationModelKindStore.setKind(detectedKind, for: selectedModel.id)
                } else {
                    modelStatusMessage = (modelStatusMessage ?? "") + " "
                        + String(localized: "Save the model to keep this type.", bundle: bundle)
                }
            } catch {
                modelStatusMessage = AppLocalization.errorMessage(error, bundle: bundle)
                modelOutputPreview = nil
            }
        }
    }

    /// Like `detectModelKind`: a saved model keeps the result right away, a new one when saved.
    private func detectImageInput() {
        isDetectingImageInput = true
        modelStatusMessage = String(localized: "Sending a test image...", bundle: bundle)
        modelOutputPreview = nil

        Task { @MainActor in
            defer { isDetectingImageInput = false }

            do {
                guard let modelProviderID else {
                    throw SettingsValidationError.message(String(localized: "Select a provider for the model.", bundle: bundle))
                }
                guard let provider = providers.first(where: { $0.id == modelProviderID }) else {
                    throw LLMRouteError.providerNotFound
                }
                let modelName = try validator.validateModelName(modelIdentifier)
                let storedKey = try apiKeyForTest(typed: "", storedRef: provider.apiKeyRef)
                guard let apiKey = LLMLocalEndpoint.effectiveAPIKey(storedKey, baseURL: provider.baseURL) else {
                    throw LLMRouteError.missingAPIKey(provider.name)
                }
                let route = LLMModelRouteSnapshot(
                    providerProfileID: provider.id,
                    providerName: provider.name,
                    modelProfileID: selectedModel?.id ?? UUID(),
                    modelProfileName: modelName,
                    baseURL: provider.baseURL,
                    apiStyle: apiStyleStore.apiStyle(for: provider.id),
                    apiKeyRef: provider.apiKeyRef,
                    modelName: modelName,
                    temperature: try parseOptionalDouble(modelTemperature, label: String(localized: "Temperature", bundle: bundle)),
                    topP: try parseOptionalDouble(modelTopP, label: String(localized: "Top-P", bundle: bundle)),
                    maxTokens: try parseOptionalInt(modelMaxTokens, label: String(localized: "Max tokens", bundle: bundle)),
                    thinkingMode: modelThinkingMode,
                    reasoningEffort: modelReasoningEffort
                )
                let result = try await LLMImageInputProbe.detect(
                    provider: OpenAICompatibleLLMProvider(),
                    route: route,
                    apiKey: apiKey
                )

                let acceptsImages: Bool
                switch result {
                case .acceptsImages:
                    acceptsImages = true
                    modelStatusMessage = String(localized: "The model read the number in the test image, so it accepts images.", bundle: bundle)
                case .cannotReadImage(let answer):
                    acceptsImages = false
                    modelOutputPreview = answer
                    modelStatusMessage = String(localized: "The model answered without the number in the test image, so it does not read images.", bundle: bundle)
                case .rejected(let message):
                    acceptsImages = false
                    modelStatusMessage = AppLocalization.format(
                        "The server turned down the test image, so the model does not accept images: %@",
                        bundle: bundle,
                        message
                    )
                }
                modelAcceptsImages = acceptsImages
                if let selectedModel {
                    imageInputStore.setAcceptsImages(acceptsImages, for: selectedModel.id)
                } else {
                    modelStatusMessage = (modelStatusMessage ?? "") + " "
                        + String(localized: "Save the model to keep this setting.", bundle: bundle)
                }
            } catch {
                modelStatusMessage = AppLocalization.errorMessage(error, bundle: bundle)
                modelOutputPreview = nil
            }
        }
    }

    /// The model scanned pages go to, picked as `LLMRouteResolver.resolveScannedPageRoute`
    /// does, from the loaded profiles and the known saved keys, so it never reads a key.
    private var scannedPageModel: LLMModelProfile? {
        let modelsByID = Dictionary(models.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return LLMRouteResolver.scannedPageCandidateIDs(settings: settings, userDefaults: .standard, models: models)
            .compactMap { modelsByID[$0] }
            .first { model in
                guard model.isEnabled,
                      imageInputStore.acceptsImages(for: model.id),
                      let provider = providers.first(where: { $0.id == model.providerID }),
                      provider.isEnabled
                else { return false }
                return LLMLocalEndpoint.isLocal(provider.baseURL) || providerIDsWithStoredAPIKeys.contains(provider.id)
            }
    }

    private func chooseQuickSetupProviderIfNeeded() {
        guard quickSetupProviderID == nil else { return }
        let routedProviderID = models
            .first { $0.id == settings.selectedHTMLModelProfileID }
            .map(\.providerID)
        quickSetupProviderID = LLMDefaultProfiles.providers.first { $0.id == routedProviderID }?.id
            ?? LLMDefaultProfiles.providers.first { providerIDsWithStoredAPIKeys.contains($0.id) }?.id
            ?? LLMDefaultProfiles.providers.first?.id
    }

    private func runQuickSetup() {
        let descriptor = quickSetupDescriptor
        let quickSetup = LLMQuickSetup(apiStyleStore: apiStyleStore)
        let target = quickSetup.target(for: descriptor, providers: providers, models: models)
        let typedAPIKey = descriptor.isLocal ? "" : quickSetupAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let storedAPIKeyRef = providers.first { $0.id == descriptor.id }?.apiKeyRef
        let localBaseURL = descriptor.isLocal ? quickSetupBaseURL : nil
        let localModelName = descriptor.isLocal ? quickSetupModelName : nil
        let displayName = quickSetupDisplayName(descriptor)

        isRunningQuickSetup = true
        quickSetupStatusMessage = AppLocalization.format("Testing connection to %@...", bundle: bundle, displayName)

        Task { @MainActor in
            defer { isRunningQuickSetup = false }

            do {
                let baseURL = try localBaseURL.map(validator.normalizedBaseURL) ?? target.baseURL
                let modelName = try localModelName.map(validator.validateModelName) ?? target.modelName
                let apiKey = try apiKeyForTest(typed: typedAPIKey, storedRef: storedAPIKeyRef)

                let result = try await validator.testConnection(
                    baseURL: baseURL,
                    apiStyle: target.apiStyle,
                    apiKey: apiKey,
                    model: modelName,
                    temperature: target.temperature,
                    topP: target.topP,
                    maxTokens: target.maxTokens,
                    thinkingMode: target.thinkingMode,
                    reasoningEffort: target.reasoningEffort
                )

                try quickSetup.apply(
                    descriptor: descriptor,
                    apiKey: typedAPIKey.isEmpty ? nil : typedAPIKey,
                    baseURL: localBaseURL == nil ? nil : baseURL,
                    modelName: localModelName == nil ? nil : modelName,
                    testedAt: Date(),
                    settings: settings,
                    modelContext: modelContext,
                    saveAPIKey: { value, account in
                        try keychainStore.save(value, account: account)
                    }
                )

                quickSetupAPIKey = ""
                showsQuickSetupForm = false
                if descriptor.isLocal == false {
                    providerIDsWithStoredAPIKeys.insert(descriptor.id)
                }
                if selectedProviderID == descriptor.id {
                    applySelectedProvider()
                }
                if selectedModelID == descriptor.model.id {
                    applySelectedModel()
                }
                quickSetupStatusMessage = AppLocalization.format(
                    "Connected to %1$@ in %2$d ms.",
                    bundle: bundle,
                    displayName,
                    result.latencyMs
                )
            } catch {
                quickSetupStatusMessage = AppLocalization.errorMessage(error, bundle: bundle)
            }
        }
    }

    private func installBabelDOC() {
        guard !isInstallingBabelDOC, !isRemovingBabelDOC else { return }

        isInstallingBabelDOC = true
        generalStatus = .generic(String(localized: "Installing BabelDOC...", bundle: bundle))

        let task = Task { @MainActor in
            defer {
                isInstallingBabelDOC = false
                babelDocInstallTask = nil
            }

            do {
                let result = try await BabelDocToolManager().installOrUpdateBabelDOC(version: settings.babelDocVersion)
                if result.exitCode == 0 {
                    await refreshInstalledBabelDOCVersion()
                    generalStatus = .babelDocReady(installedVersion: installedBabelDocVersion, bundle: bundle)
                } else {
                    generalStatus = .generic(
                        AppLocalization.format("Error: %@", bundle: bundle, result.combinedOutput)
                    )
                }
            } catch is CancellationError {
                await refreshInstalledBabelDOCVersion()
                generalStatus = .generic(
                    String(localized: "Cancelled BabelDOC installation and removed downloaded cache.", bundle: bundle)
                )
            } catch {
                generalStatus = .generic(AppLocalization.errorMessage(error, bundle: bundle))
            }
        }

        babelDocInstallTask = task
    }

    private func cancelBabelDOCInstallation() {
        guard isInstallingBabelDOC else { return }
        generalStatus = .generic(String(localized: "Cancelling BabelDOC installation...", bundle: bundle))
        babelDocInstallTask?.cancel()
    }

    private func removeBabelDOC() {
        guard !isInstallingBabelDOC, !isRemovingBabelDOC else { return }

        isRemovingBabelDOC = true
        generalStatus = .generic(String(localized: "Removing BabelDOC...", bundle: bundle))

        Task { @MainActor in
            defer { isRemovingBabelDOC = false }

            do {
                try BabelDocToolManager().removeBabelDOC()
                await refreshInstalledBabelDOCVersion()
                generalStatus = .generic(String(localized: "Removed BabelDOC.", bundle: bundle))
            } catch {
                generalStatus = .generic(AppLocalization.errorMessage(error, bundle: bundle))
            }
        }
    }

    private func refreshInstalledBabelDOCVersion() async {
        isLoadingInstalledBabelDocVersion = true
        defer { isLoadingInstalledBabelDocVersion = false }

        let probe = await Task.detached(priority: .utility) {
            do {
                let paths = try BabelDocToolManager().nativeToolPaths()
                return NativeBabelDocSettingsProbe(
                    isAvailable: true,
                    installedVersion: paths.runtimeVersion
                )
            } catch {
                return NativeBabelDocSettingsProbe(
                    isAvailable: false,
                    installedVersion: nil
                )
            }
        }.value
        hasManagedBabelDOCFiles = probe.isAvailable
        installedBabelDocVersion = probe.installedVersion

        generalStatus.syncInstalledBabelDocVersion(installedBabelDocVersion, bundle: bundle)
    }

    private func refreshLatestBabelDOCVersion() async {
        isLoadingLatestBabelDocVersion = true
        defer { isLoadingLatestBabelDocVersion = false }

        do {
            latestBabelDocVersion = try await BabelDocToolManager().latestPublishedVersion()
        } catch {
            latestBabelDocVersion = nil
        }
    }

    private func refreshLaTeXInstallations() async {
        let selectedDirectories = selectedLaTeXDirectoryURL.map { [$0] } ?? []
        let selectedDirectory = selectedLaTeXDirectoryURL
        let installations = await Task.detached(priority: .utility) {
            var detected = ReadPaperLaTeXToolchain.installations(
                additionalSearchDirectories: selectedDirectories
            )
            if let selectedDirectory,
               !detected.contains(where: { $0.directoryURL == selectedDirectory }) {
                detected.append(
                    ReadPaperLaTeXToolchain.installation(at: selectedDirectory)
                )
            }
            return detected
        }.value
        detectedLaTeXInstallations = installations.sorted {
            $0.directoryURL.path.localizedStandardCompare($1.directoryURL.path) == .orderedAscending
        }
    }

    private func chooseLaTeXToolchainDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose", bundle: bundle)
        panel.message = String(
            localized: "Choose the directory that contains latexmk and your TeX engines.",
            bundle: bundle
        )
        panel.directoryURL = selectedLaTeXDirectoryURL
            ?? activeLaTeXInstallation?.directoryURL
            ?? URL(fileURLWithPath: "/Library/TeX/texbin", isDirectory: true)

        guard panel.runModal() == .OK, let directoryURL = panel.url else { return }
        latexToolchainDirectoryPath = directoryURL.standardizedFileURL.path
        Task {
            await refreshLaTeXInstallations()
        }
    }

    private func chooseDigestExportDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose", bundle: bundle)
        panel.message = String(localized: "Choose a folder for Markdown digest exports.", bundle: bundle)
        if digestExportDirectoryPath.isEmpty == false {
            panel.directoryURL = URL(fileURLWithPath: digestExportDirectoryPath, isDirectory: true)
        }

        guard panel.runModal() == .OK, let directoryURL = panel.url else { return }

        do {
            try PaperDigestExportConfiguration().saveExportDirectory(directoryURL)
            digestExportDirectoryPath = directoryURL.path
            digestStatusMessage = String(localized: "Export directory saved.", bundle: bundle)
        } catch {
            digestStatusMessage = AppLocalization.errorMessage(error, bundle: bundle)
        }
    }

    private func clearDigestExportDirectory() {
        PaperDigestExportConfiguration().clearExportDirectory()
        digestExportDirectoryPath = ""
        digestStatusMessage = String(localized: "Export directory cleared.", bundle: bundle)
    }

    private func loadStoredAPIKey(ref: String) throws -> String {
        let value = try keychainStore.load(account: ref)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard value.isEmpty == false else {
            throw LLMProviderValidationError.emptyAPIKey
        }
        return value
    }

    /// The typed key, else the saved one, else "" — which the validator accepts only
    /// for a local server (`LLMLocalEndpoint`).
    private func apiKeyForTest(typed: String, storedRef: String?) throws -> String {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty == false { return trimmed }
        guard let storedRef, hasStoredAPIKey(ref: storedRef) else { return "" }
        return try loadStoredAPIKey(ref: storedRef)
    }

    private func hasStoredAPIKey(ref: String) -> Bool {
        (try? keychainStore.contains(account: ref)) == true
    }

    private func refreshStoredAPIKeyAvailability() {
        providerIDsWithStoredAPIKeys = Set(
            providers.compactMap { provider in
                hasStoredAPIKey(ref: provider.apiKeyRef) ? provider.id : nil
            }
        )
    }

    /// The built-in local provider is stored as "Local"; show it in the app language
    /// unless the user renamed it.
    private func providerDisplayName(for model: LLMModelProfile) -> String {
        guard let provider = providers.first(where: { $0.id == model.providerID }) else {
            return String(localized: "Unknown Provider", bundle: bundle)
        }
        if provider.id == LLMDefaultProfiles.localProviderID, provider.name == "Local" {
            return String(localized: "Local", bundle: bundle)
        }
        return provider.name
    }

    private func modelDisplayName(_ model: LLMModelProfile) -> String {
        let providerName = providerDisplayName(for: model)
        return "\(providerName) / \(model.name)"
    }

    private func apiStyleLabel(_ style: LLMAPIStyle) -> String {
        switch style {
        case .responses:
            return String(localized: "Responses API", bundle: bundle)
        case .chatCompletions:
            return String(localized: "Chat Completions", bundle: bundle)
        case .anthropicMessages:
            return String(localized: "Anthropic Messages API", bundle: bundle)
        }
    }

    private func thinkingModeLabel(_ mode: LLMThinkingMode) -> String {
        switch mode {
        case .enabled:
            return String(localized: "Enabled", bundle: bundle)
        case .disabled:
            return String(localized: "Disabled", bundle: bundle)
        }
    }

    private func reasoningEffortLabel(_ effort: LLMReasoningEffort) -> String {
        switch effort {
        case .low:
            return String(localized: "Low", bundle: bundle)
        case .high:
            return String(localized: "High", bundle: bundle)
        case .max:
            return String(localized: "Max", bundle: bundle)
        }
    }

    private func parseOptionalDouble(_ value: String, label: String) throws -> Double? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }
        guard let parsed = Double(trimmed) else {
            throw SettingsValidationError.message(
                String(format: String(localized: "%@ must be a number.", bundle: bundle), label)
            )
        }
        return parsed
    }

    private func parseOptionalInt(_ value: String, label: String) throws -> Int? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }
        guard let parsed = Int(trimmed) else {
            throw SettingsValidationError.message(
                String(format: String(localized: "%@ must be an integer.", bundle: bundle), label)
            )
        }
        return parsed
    }
}

private enum SettingsValidationError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message):
            return message
        }
    }
}

private struct SettingsFieldRow<Content: View>: View {
    let title: String
    let help: String?
    let content: Content

    init(_ title: String, help: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.help = help
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            HStack(spacing: 4) {
                Text(title)
                    .foregroundStyle(.secondary)
                if let help {
                    ReadPaperInfoButton(title, message: help)
                }
            }
            .frame(width: 140, alignment: .leading)

            content
                .frame(minWidth: 260, idealWidth: 320, maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(title)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Settings text fields draw the shared translucent well (`readPaperFieldWell`)
// around a borderless native field, which reports focus so the well can show it.
struct SettingsPlainTextField: View {
    let placeholder: String
    let accessibilityLabel: String
    @Binding var text: String
    @State private var isFocused = false

    init(_ placeholder: String, text: Binding<String>, accessibilityLabel: String = "") {
        self.placeholder = placeholder
        self.accessibilityLabel = accessibilityLabel
        _text = text
    }

    init(text: Binding<String>, placeholder: String = "", accessibilityLabel: String = "") {
        self.placeholder = placeholder
        self.accessibilityLabel = accessibilityLabel
        _text = text
    }

    var body: some View {
        SettingsNativePlainTextField(
            placeholder: placeholder,
            accessibilityLabel: accessibilityLabel,
            text: $text,
            isFocused: $isFocused
        )
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .readPaperFieldWell(isFocused: isFocused)
    }
}

struct SettingsSecureTextField: View {
    let placeholder: String
    let accessibilityLabel: String
    @Binding var text: String
    @State private var isFocused = false

    init(text: Binding<String>, placeholder: String = "", accessibilityLabel: String = "") {
        self.placeholder = placeholder
        self.accessibilityLabel = accessibilityLabel
        _text = text
    }

    var body: some View {
        SettingsNativeSecureTextField(
            placeholder: placeholder,
            accessibilityLabel: accessibilityLabel,
            text: $text,
            isFocused: $isFocused
        )
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .readPaperFieldWell(isFocused: isFocused)
    }
}

private final class SettingsFocusReportingTextField: NSTextField {
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let didBecome = super.becomeFirstResponder()
        if didBecome { onFocus?() }
        return didBecome
    }
}

private final class SettingsFocusReportingSecureTextField: NSSecureTextField {
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let didBecome = super.becomeFirstResponder()
        if didBecome { onFocus?() }
        return didBecome
    }
}

private struct SettingsNativePlainTextField: NSViewRepresentable {
    let placeholder: String
    let accessibilityLabel: String
    @Binding var text: String
    @Binding var isFocused: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, isFocused: $isFocused)
    }

    func makeNSView(context: Context) -> NSTextField {
        let textField = SettingsFocusReportingTextField()
        textField.onFocus = { [coordinator = context.coordinator] in coordinator.setFocused(true) }
        configure(textField, coordinator: context.coordinator)
        return textField
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        nsView.placeholderString = placeholder
        if !accessibilityLabel.isEmpty {
            nsView.setAccessibilityLabel(accessibilityLabel)
        }
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        context.coordinator.configureEditorIfNeeded(for: nsView)
    }

    private func configure(_ textField: NSTextField, coordinator: Coordinator) {
        textField.delegate = coordinator
        textField.placeholderString = placeholder
        if !accessibilityLabel.isEmpty {
            textField.setAccessibilityLabel(accessibilityLabel)
        }
        textField.stringValue = text
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.isEditable = true
        textField.isSelectable = true
        textField.usesSingleLineMode = true
        textField.isAutomaticTextCompletionEnabled = false
        textField.allowsCharacterPickerTouchBarItem = false
        if #available(macOS 15.2, *) {
            textField.allowsWritingTools = false
        }
        if #available(macOS 15.4, *) {
            textField.allowsWritingToolsAffordance = false
        }
        coordinator.configureEditorIfNeeded(for: textField)
    }
}

private struct SettingsNativeSecureTextField: NSViewRepresentable {
    let placeholder: String
    let accessibilityLabel: String
    @Binding var text: String
    @Binding var isFocused: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, isFocused: $isFocused)
    }

    func makeNSView(context: Context) -> NSSecureTextField {
        let textField = SettingsFocusReportingSecureTextField()
        textField.onFocus = { [coordinator = context.coordinator] in coordinator.setFocused(true) }
        configure(textField, coordinator: context.coordinator)
        return textField
    }

    func updateNSView(_ nsView: NSSecureTextField, context: Context) {
        nsView.placeholderString = placeholder
        if !accessibilityLabel.isEmpty {
            nsView.setAccessibilityLabel(accessibilityLabel)
        }
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        context.coordinator.configureEditorIfNeeded(for: nsView)
    }

    private func configure(_ textField: NSSecureTextField, coordinator: Coordinator) {
        textField.delegate = coordinator
        textField.placeholderString = placeholder
        if !accessibilityLabel.isEmpty {
            textField.setAccessibilityLabel(accessibilityLabel)
        }
        textField.stringValue = text
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.isEditable = true
        textField.isSelectable = true
        textField.usesSingleLineMode = true
        textField.isAutomaticTextCompletionEnabled = false
        textField.allowsCharacterPickerTouchBarItem = false
        if #available(macOS 15.2, *) {
            textField.allowsWritingTools = false
        }
        if #available(macOS 15.4, *) {
            textField.allowsWritingToolsAffordance = false
        }
        coordinator.configureEditorIfNeeded(for: textField)
    }
}

/// A multi-line field in the same translucent well as the single-line fields.
private struct SettingsTemplateTextEditor: View {
    @Binding var text: String
    @Binding var pendingInsertion: String?
    var accessibilityLabel: String = ""

    var body: some View {
        SettingsTemplateTextView(
            text: $text,
            pendingInsertion: $pendingInsertion,
            accessibilityLabel: accessibilityLabel
        )
            .readPaperFieldWell()
    }
}

private struct SettingsTemplateTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var pendingInsertion: String?
    var accessibilityLabel: String = ""

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let textView = NSTextView()
        textView.delegate = context.coordinator
        textView.string = text
        if !accessibilityLabel.isEmpty {
            textView.setAccessibilityLabel(accessibilityLabel)
        }
        textView.isRichText = false
        textView.drawsBackground = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        configure(textView)

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? NSTextView else { return }
        configure(textView)
        if !accessibilityLabel.isEmpty {
            textView.setAccessibilityLabel(accessibilityLabel)
        }

        if textView.string != text {
            let selectedRange = textView.selectedRange()
            textView.string = text
            textView.setSelectedRange(NSRange(
                location: min(selectedRange.location, (textView.string as NSString).length),
                length: 0
            ))
        }

        if let pendingInsertion {
            textView.insertText(pendingInsertion, replacementRange: textView.selectedRange())
            text = textView.string
            let insertion = $pendingInsertion
            DispatchQueue.main.async {
                insertion.wrappedValue = nil
            }
        }
    }

    private func configure(_ textView: NSTextView) {
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.smartInsertDeleteEnabled = false
        if #available(macOS 15.0, *) {
            textView.writingToolsBehavior = .none
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding private var text: String

        init(text: Binding<String>) {
            _text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text = textView.string
        }

        func textShouldEndEditing(_ textObject: NSText) -> Bool {
            if let textView = textObject as? NSTextView {
                textView.unmarkText()
                textView.inputContext?.discardMarkedText()
            }
            return true
        }
    }
}

private final class Coordinator: NSObject, NSTextFieldDelegate {
    @Binding private var text: String
    @Binding private var isFocused: Bool

    init(text: Binding<String>, isFocused: Binding<Bool>) {
        _text = text
        _isFocused = isFocused
    }

    func setFocused(_ focused: Bool) {
        guard isFocused != focused else { return }
        isFocused = focused
    }

    /// Sent when the field editor leaves the field, whether or not anything was typed.
    func controlTextDidEndEditing(_ notification: Notification) {
        setFocused(false)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let textField = notification.object as? NSTextField else { return }
        text = textField.stringValue
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        guard let textField = notification.object as? NSTextField else { return }
        configureEditorIfNeeded(for: textField)
    }

    func control(_ control: NSControl, textShouldEndEditing fieldEditor: NSText) -> Bool {
        if let textView = fieldEditor as? NSTextView {
            textView.unmarkText()
            textView.inputContext?.discardMarkedText()
        }
        return true
    }

    @MainActor
    func configureEditorIfNeeded(for textField: NSTextField) {
        guard let editor = textField.currentEditor() as? NSTextView else { return }
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.smartInsertDeleteEnabled = false
        if #available(macOS 15.0, *) {
            editor.writingToolsBehavior = .none
        }
    }
}
