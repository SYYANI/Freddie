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
    var draftInput = ""
    var errorMessage: String?
    /// Incremented when a caller wants the Agent input field focused.
    private(set) var focusRequest = 0

    @ObservationIgnored private let store: ResearchAgentStore
    @ObservationIgnored private let orchestrator: ResearchAgentOrchestrator
    @ObservationIgnored private let routeResolver: LLMRouteResolver
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var didLoadInitialThreads = false

    init(
        store: ResearchAgentStore = ResearchAgentStore(),
        orchestrator: ResearchAgentOrchestrator = ResearchAgentOrchestrator(),
        routeResolver: LLMRouteResolver? = nil,
        userDefaults: UserDefaults = .standard
    ) {
        self.store = store
        self.orchestrator = orchestrator
        self.routeResolver = routeResolver ?? LLMRouteResolver(userDefaults: userDefaults)
        self.userDefaults = userDefaults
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

    func selectThread(_ id: UUID) {
        guard currentThread?.id != id else { return }
        if isRunning {
            cancelRun()
        }
        errorMessage = nil
        pendingSeed = nil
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
        errorMessage = nil
        pendingSeed = seed
        draftInput = initialDraft
        do {
            let thread = try store.createThread(seedContext: seed)
            threads = store.listThreads()
            currentThread = thread
            userDefaults.set(thread.id.uuidString, forKey: ResearchAgentPreferences.selectedThreadIDKey)
            requestInputFocus()
            return thread
        } catch {
            errorMessage = error.localizedDescription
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
            errorMessage = error.localizedDescription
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
            errorMessage = error.localizedDescription
        }
    }

    func requestInputFocus() {
        focusRequest &+= 1
    }

    func clearPendingSeed() {
        pendingSeed = nil
    }

    func cancelRun() {
        activeTask?.cancel()
        activeTask = nil
        isRunning = false
        liveProgress = nil
        liveSteps = []
        livePartialMarkdown = ""
        pendingPrompt = ""
    }

    /// Starts a new thread from an entry point (or continues the active thread when `startsNewThread == false`)
    /// and immediately runs `prompt` if non-empty.
    func launch(
        prompt: String,
        seed: ResearchAgentSeedContext,
        startsNewThread: Bool = true,
        papers: [Paper],
        attachments: [PaperAttachment],
        notes: [Note],
        settings: AppSettings?,
        modelContext: ModelContext
    ) {
        loadIfNeeded()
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
        send(
            prompt: trimmed,
            papers: papers,
            attachments: attachments,
            notes: notes,
            settings: settings,
            modelContext: modelContext
        )
    }

    func send(
        prompt: String,
        papers: [Paper],
        attachments: [PaperAttachment],
        notes: [Note],
        settings: AppSettings?,
        modelContext: ModelContext
    ) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isRunning else { return }

        loadIfNeeded()
        errorMessage = nil

        let ensuredSettings: AppSettings
        if let settings {
            ensuredSettings = settings
        } else if let bootstrapped = try? LLMConfigurationBootstrapper().ensureBootstrap(modelContext: modelContext) {
            ensuredSettings = bootstrapped
        } else {
            errorMessage = LLMRouteError.agentModelNotSelected.localizedDescription
            return
        }

        let resolvedRoute: ResolvedLLMModelRoute
        do {
            resolvedRoute = try routeResolver.resolveAgentRoute(
                settings: ensuredSettings,
                modelContext: modelContext
            )
        } catch {
            errorMessage = error.localizedDescription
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
                errorMessage = error.localizedDescription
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
        liveProgress = .preparingContext
        liveSteps = []
        livePartialMarkdown = ""

        let toolkit = DefaultResearchAgentToolkit(
            papers: papers,
            attachments: attachments,
            notes: notes
        )
        let targetLanguage = TranslationTargetLanguage.supported
            .first(where: { $0.code.caseInsensitiveCompare(ensuredSettings.targetLanguage) == .orderedSame })?
            .nativeName ?? ensuredSettings.targetLanguage
        let externalAllowed = ResearchAgentPreferences.isExternalSearchEnabled(userDefaults)
        let priorTurns = thread.turns
        let threadID = thread.id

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
                        self?.livePartialMarkdown = markdown
                    }
                )

                guard !Task.isCancelled else { return }

                var latestThread = (try? self.store.loadThread(id: threadID)) ?? thread
                latestThread.turns.append(completedTurn)
                latestThread.updatedAt = Date()
                if latestThread.title.isEmpty, !latestThread.isTitleEditedByUser {
                    latestThread.title = ResearchAgentThread.defaultTitle(from: trimmed)
                }
                _ = try self.store.saveThread(latestThread)
                self.currentThread = latestThread
                self.threads = self.store.listThreads()
            } catch is CancellationError {
                // Keep thread untouched on user cancellation.
            } catch {
                self.errorMessage = error.localizedDescription
            }

            self.isRunning = false
            self.liveProgress = nil
            self.liveSteps = []
            self.livePartialMarkdown = ""
            self.pendingPrompt = ""
            self.activeTask = nil
        }
    }
}
