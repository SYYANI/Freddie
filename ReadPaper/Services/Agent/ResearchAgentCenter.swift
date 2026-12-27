import Foundation
import Observation
import SwiftData

/// Session-wide coordinator for the Research Agent.
/// Owns thread history (`ResearchAgentStore`), active thread selection, live streaming state,
/// and cross-surface launch requests (from Echoes, Selection Assistant, Home Omnibar, Open Questions, and Writing).
@MainActor
@Observable
final class ResearchAgentCenter {
    static let shared = ResearchAgentCenter()

    private(set) var threads: [ResearchAgentThreadSummary] = []
    private(set) var currentThread: ResearchAgentThread?
    private(set) var isRunning = false
    private(set) var liveProgress: ResearchAgentProgress?
    private(set) var liveSteps: [ResearchAgentStep] = []
    private(set) var livePartialMarkdown = ""
    private(set) var pendingPrompt = ""
    private(set) var pendingSeed: ResearchAgentSeedContext?
    /// The context sent with the running prompt (collected passages, follow-up excerpt), so
    /// the live turn shows it before the answer arrives.
    private(set) var runningSeed: ResearchAgentSeedContext?
    var draftInput = ""
    private(set) var errorMessage: String?
    /// Whether the current error is fixed in Settings (no usable route, bad key), so the
    /// error banner offers Settings only when it would help.
    private(set) var errorSuggestsSetup = false
    /// Incremented when a caller wants the Agent input field focused.
    private(set) var focusRequest = 0

    @ObservationIgnored private let store: ResearchAgentStore
    @ObservationIgnored private let orchestrator: ResearchAgentOrchestrator
    @ObservationIgnored private let routeResolver: LLMRouteResolver
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let makeToolkit: @MainActor ([Paper], [PaperAttachment], [Note]) -> any ResearchAgentToolExecuting
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    /// The run whose results may still change this center's state. A cancelled run keeps
    /// unwinding after a new one starts; it checks this before touching anything.
    @ObservationIgnored private var activeRunID: UUID?
    @ObservationIgnored private var didLoadInitialThreads = false

    init(
        store: ResearchAgentStore = ResearchAgentStore(),
        orchestrator: ResearchAgentOrchestrator = ResearchAgentOrchestrator(),
        routeResolver: LLMRouteResolver? = nil,
        userDefaults: UserDefaults = .standard,
        makeToolkit: @escaping @MainActor ([Paper], [PaperAttachment], [Note]) -> any ResearchAgentToolExecuting = {
            DefaultResearchAgentToolkit(papers: $0, attachments: $1, notes: $2)
        }
    ) {
        self.store = store
        self.orchestrator = orchestrator
        self.routeResolver = routeResolver ?? LLMRouteResolver(userDefaults: userDefaults)
        self.userDefaults = userDefaults
        self.makeToolkit = makeToolkit
    }

    func loadIfNeeded() {
        guard !didLoadInitialThreads else { return }
        didLoadInitialThreads = true
        reloadThreads()
    }

    func reloadThreads() {
        let summaries = store.listThreads()
        threads = summaries

        if let currentID = currentThread?.id,
           let refreshed = try? store.loadThread(id: currentID) {
            currentThread = refreshed
            return
        }

        if let savedIDString = userDefaults.string(forKey: ResearchAgentPreferences.selectedThreadIDKey),
           let savedID = UUID(uuidString: savedIDString),
           let restored = try? store.loadThread(id: savedID) {
            currentThread = restored
            return
        }

        if let first = summaries.first,
           let loaded = try? store.loadThread(id: first.id) {
            currentThread = loaded
            userDefaults.set(loaded.id.uuidString, forKey: ResearchAgentPreferences.selectedThreadIDKey)
        } else {
            currentThread = nil
        }
    }

    private func reportError(_ error: Error) {
        errorMessage = error.localizedDescription
        errorSuggestsSetup = Self.errorSuggestsSetup(error)
    }

    private func clearError() {
        errorMessage = nil
        errorSuggestsSetup = false
    }

    static func errorSuggestsSetup(_ error: Error) -> Bool {
        if error is LLMRouteError {
            return true
        }
        switch error as? LLMProviderError {
        case .unauthorized, .invalidConfiguration:
            return true
        default:
            return false
        }
    }

    func selectThread(_ id: UUID) {
        guard currentThread?.id != id else { return }
        if isRunning {
            cancelRun()
        }
        clearError()
        pendingSeed = carriedOverCollection()
        if let loaded = try? store.loadThread(id: id) {
            currentThread = loaded
            userDefaults.set(id.uuidString, forKey: ResearchAgentPreferences.selectedThreadIDKey)
        }
    }

    @discardableResult
    func startNewThread(seed: ResearchAgentSeedContext? = nil, initialDraft: String = "") -> ResearchAgentThread? {
        if isRunning {
            cancelRun()
        }
        clearError()
        pendingSeed = seed ?? carriedOverCollection()
        draftInput = initialDraft
        do {
            let thread = try store.createThread(seedContext: seed)
            threads = store.listThreads()
            currentThread = thread
            userDefaults.set(thread.id.uuidString, forKey: ResearchAgentPreferences.selectedThreadIDKey)
            requestInputFocus()
            return thread
        } catch {
            reportError(error)
            return nil
        }
    }

    func renameThread(_ id: UUID, to newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            _ = try store.renameThread(id: id, title: trimmed)
            threads = store.listThreads()
            if currentThread?.id == id {
                currentThread = try? store.loadThread(id: id)
            }
        } catch {
            reportError(error)
        }
    }

    func deleteThread(_ id: UUID) {
        if isRunning, currentThread?.id == id {
            cancelRun()
        }
        do {
            try store.deleteThread(id: id)
            threads = store.listThreads()
            if currentThread?.id == id {
                if let next = threads.first, let loaded = try? store.loadThread(id: next.id) {
                    currentThread = loaded
                    userDefaults.set(loaded.id.uuidString, forKey: ResearchAgentPreferences.selectedThreadIDKey)
                } else {
                    currentThread = nil
                    userDefaults.removeObject(forKey: ResearchAgentPreferences.selectedThreadIDKey)
                }
            }
        } catch {
            reportError(error)
        }
    }

    func requestInputFocus() {
        focusRequest &+= 1
    }

    func clearPendingSeed() {
        pendingSeed = nil
    }

    /// Sets a passage aside for the next question instead of asking right away. Collected
    /// passages go with the next message in the current conversation, each as a citable
    /// passage; collecting the same passage twice keeps one.
    func collect(_ selection: ResearchAgentSelectionSeed) {
        loadIfNeeded()
        let quote = selection.quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty else { return }
        var seed = pendingSeed ?? ResearchAgentSeedContext(entryPoint: .readerSelection)
        var collected = seed.selections
        let isDuplicate = collected.contains {
            $0.paperID == selection.paperID
                && $0.quote.trimmingCharacters(in: .whitespacesAndNewlines) == quote
        }
        guard !isDuplicate, collected.count < DefaultResearchAgentToolkit.maxCollectedSelections else { return }
        collected.append(selection)
        seed.collectedSelections = collected
        pendingSeed = seed
    }

    func removeCollectedSelection(_ id: UUID) {
        guard var seed = pendingSeed else { return }
        let remaining = seed.selections.filter { $0.id != id }
        seed.collectedSelections = remaining.isEmpty ? nil : remaining
        pendingSeed = Self.isEmptySeed(seed) ? nil : seed
    }

    /// Anchors the next message to part of an earlier answer.
    func followUp(onExcerpt excerpt: String) {
        let trimmed = excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var seed = pendingSeed ?? ResearchAgentSeedContext(entryPoint: .agentPane)
        seed.followUpExcerpt = String(trimmed.prefix(Self.followUpExcerptLimit))
        pendingSeed = seed
        requestInputFocus()
    }

    func clearFollowUp() {
        guard var seed = pendingSeed else { return }
        seed.followUpExcerpt = nil
        pendingSeed = Self.isEmptySeed(seed) ? nil : seed
    }

    /// Drops the context of the entry the conversation was launched from, keeping the
    /// passages the reader collected and the follow-up.
    func clearLaunchContext() {
        guard let seed = pendingSeed else { return }
        let kept = ResearchAgentSeedContext(
            entryPoint: seed.entryPoint,
            collectedSelections: seed.collectedSelections,
            followUpExcerpt: seed.followUpExcerpt
        )
        pendingSeed = Self.isEmptySeed(kept) ? nil : kept
    }

    static let followUpExcerptLimit = 600

    /// Collected passages are the reader's own gathering, so they survive switching or
    /// starting a conversation; the rest of a pending seed belongs to where it was launched.
    private func carriedOverCollection() -> ResearchAgentSeedContext? {
        guard let pendingSeed, !pendingSeed.selections.isEmpty else { return nil }
        return ResearchAgentSeedContext(
            entryPoint: .readerSelection,
            collectedSelections: pendingSeed.selections
        )
    }

    /// A seed with nothing left to hand over: no paper, selection, echoes, question,
    /// writing, collected passages or follow-up.
    static func isEmptySeed(_ seed: ResearchAgentSeedContext) -> Bool {
        seed.paperID == nil
            && (seed.selectionQuote?.isEmpty ?? true)
            && (seed.readingFocusText?.isEmpty ?? true)
            && seed.echoes.isEmpty
            && seed.openQuestion == nil
            && seed.writingID == nil
            && seed.selections.isEmpty
            && (seed.followUpExcerpt?.isEmpty ?? true)
    }

    func cancelRun() {
        activeTask?.cancel()
        activeTask = nil
        activeRunID = nil
        isRunning = false
        liveProgress = nil
        liveSteps = []
        livePartialMarkdown = ""
        pendingPrompt = ""
        runningSeed = nil
    }

    /// Starts a new thread from an entry point (or continues the active thread when `startsNewThread == false`)
    /// and immediately runs `prompt` if non-empty.
    func launch(
        prompt: String,
        seed launchedSeed: ResearchAgentSeedContext,
        startsNewThread: Bool = true,
        settings: AppSettings? = nil,
        modelContext: ModelContext
    ) {
        loadIfNeeded()
        // Passages the reader collected go with the next question, wherever it is asked.
        var seed = launchedSeed
        if let collected = pendingSeed?.selections, !collected.isEmpty {
            let launched = seed.selections
            seed.collectedSelections = launched + collected.filter { candidate in
                !launched.contains { $0.paperID == candidate.paperID && $0.quote == candidate.quote }
            }
        }
        // A launch from another surface replaces the running turn instead of being dropped.
        if isRunning {
            cancelRun()
        }
        clearError()
        if startsNewThread || currentThread == nil {
            let initialTitle = prompt.isEmpty ? "" : ResearchAgentThread.defaultTitle(from: prompt)
            if let created = try? store.createThread(title: initialTitle, seedContext: seed) {
                threads = store.listThreads()
                currentThread = created
                userDefaults.set(created.id.uuidString, forKey: ResearchAgentPreferences.selectedThreadIDKey)
            }
        }

        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            pendingSeed = seed
            requestInputFocus()
            return
        }

        pendingSeed = seed
        send(prompt: trimmed, settings: settings, modelContext: modelContext)
    }

    /// Runs `prompt` in the current thread. The library is fetched here, once per run, so the
    /// views that start runs do not need `@Query` for it (each `@Query` refetches and redraws
    /// on every save).
    func send(
        prompt: String,
        settings: AppSettings? = nil,
        modelContext: ModelContext
    ) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isRunning else { return }

        loadIfNeeded()
        clearError()

        let ensuredSettings: AppSettings
        if let settings {
            ensuredSettings = settings
        } else if let bootstrapped = try? LLMConfigurationBootstrapper().ensureBootstrap(modelContext: modelContext) {
            ensuredSettings = bootstrapped
        } else {
            reportError(LLMRouteError.agentModelNotSelected)
            return
        }

        let resolvedRoute: ResolvedLLMModelRoute
        do {
            resolvedRoute = try routeResolver.resolveAgentRoute(
                settings: ensuredSettings,
                modelContext: modelContext
            )
        } catch {
            reportError(error)
            return
        }

        var thread: ResearchAgentThread
        if let existing = currentThread {
            thread = existing
        } else {
            do {
                thread = try store.createThread(
                    title: ResearchAgentThread.defaultTitle(from: trimmed),
                    seedContext: pendingSeed
                )
                currentThread = thread
                threads = store.listThreads()
                userDefaults.set(thread.id.uuidString, forKey: ResearchAgentPreferences.selectedThreadIDKey)
            } catch {
                reportError(error)
                return
            }
        }

        if thread.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !thread.isTitleEditedByUser {
            thread.title = ResearchAgentThread.defaultTitle(from: trimmed)
            _ = try? store.saveThread(thread)
            currentThread = thread
            threads = store.listThreads()
        }

        let turnSeed = pendingSeed ?? (thread.turns.isEmpty ? thread.seedContext : nil)
        pendingSeed = nil
        draftInput = ""
        isRunning = true
        pendingPrompt = trimmed
        runningSeed = turnSeed
        liveProgress = .preparingContext
        liveSteps = []
        livePartialMarkdown = ""

        let toolkit = makeToolkit(
            (try? modelContext.fetch(FetchDescriptor<Paper>(sortBy: [SortDescriptor(\.modifiedAt, order: .reverse)]))) ?? [],
            (try? modelContext.fetch(FetchDescriptor<PaperAttachment>(sortBy: [SortDescriptor(\.createdAt)]))) ?? [],
            (try? modelContext.fetch(FetchDescriptor<Note>(sortBy: [SortDescriptor(\.modifiedAt, order: .reverse)]))) ?? []
        )
        let targetLanguage = TranslationTargetLanguage.supported
            .first(where: { $0.code.caseInsensitiveCompare(ensuredSettings.targetLanguage) == .orderedSame })?
            .nativeName ?? ensuredSettings.targetLanguage
        let externalAllowed = ResearchAgentPreferences.isExternalSearchEnabled(userDefaults)
        let priorTurns = thread.turns
        let threadID = thread.id
        let runID = UUID()
        activeRunID = runID

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let completedTurn = try await self.orchestrator.runTurn(
                    prompt: trimmed,
                    seed: turnSeed,
                    priorTurns: priorTurns,
                    toolkit: toolkit,
                    route: resolvedRoute,
                    targetLanguage: targetLanguage,
                    externalSearchAllowed: externalAllowed,
                    onProgress: { [weak self] progress in
                        self?.liveProgress = progress
                    },
                    onStepCompleted: { [weak self] step in
                        self?.liveSteps.append(step)
                    },
                    onPartialMarkdown: { [weak self] markdown in
                        // The throttler flushes from its own task, which can outlive a
                        // cancelled run; a stale preview must not land in the next run.
                        guard let self, self.activeRunID == runID else { return }
                        self.livePartialMarkdown = markdown
                    }
                )

                // A cancelled or replaced run leaves the thread and the live state alone.
                guard !Task.isCancelled, self.activeRunID == runID else { return }

                var latestThread = (try? self.store.loadThread(id: threadID)) ?? thread
                latestThread.turns.append(completedTurn)
                latestThread.updatedAt = Date()
                if latestThread.title.isEmpty, !latestThread.isTitleEditedByUser {
                    latestThread.title = ResearchAgentThread.defaultTitle(from: trimmed)
                }
                do {
                    _ = try self.store.saveThread(latestThread)
                } catch {
                    self.reportError(error)
                }
                if self.currentThread?.id == threadID {
                    self.currentThread = latestThread
                }
                self.threads = self.store.listThreads()
            } catch {
                guard self.activeRunID == runID else { return }
                if !ResearchAgentOrchestrator.isCancellation(error) {
                    self.reportError(error)
                }
            }

            self.activeRunID = nil
            self.isRunning = false
            self.liveProgress = nil
            self.liveSteps = []
            self.livePartialMarkdown = ""
            self.pendingPrompt = ""
            self.runningSeed = nil
            self.activeTask = nil
        }
    }
}
