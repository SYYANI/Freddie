import Foundation
import SwiftData
import XCTest
@testable import ReadPaper

private actor MockAgentLLMProvider: SelectionAssistantLLMCompleting {
    private var completeResponses: [String]
    private let streamingResponse: String
    private(set) var recordedRequests: [LLMCompletionRequest] = []

    init(completeResponses: [String], streamingResponse: String) {
        self.completeResponses = completeResponses
        self.streamingResponse = streamingResponse
    }

    func complete(request: LLMCompletionRequest) async throws -> LLMCompletionResponse {
        recordedRequests.append(request)
        let text = completeResponses.isEmpty ? "{\"done\":true,\"calls\":[]}" : completeResponses.removeFirst()
        return LLMCompletionResponse(text: text, resolvedEndpoint: nil)
    }

    func completeStreaming(
        request: LLMCompletionRequest,
        onPartialText: @escaping @Sendable (String) async -> Void
    ) async throws -> LLMCompletionResponse {
        recordedRequests.append(request)
        let text = streamingResponse
        await onPartialText(text)
        return LLMCompletionResponse(text: text, resolvedEndpoint: nil)
    }
}

@MainActor
final class ResearchAgentTests: XCTestCase {
    private var temporaryDirectoryURL: URL!
    private var userDefaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ResearchAgentTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
        suiteName = "ResearchAgentTests.\(UUID().uuidString)"
        userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        if let suiteName {
            userDefaults?.removePersistentDomain(forName: suiteName)
        }
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        try super.tearDownWithError()
    }

    // MARK: - Citation Verifier & Anti-Hallucination

    func testCitationVerifierRewritesRegisteredHandlesAndStripsHallucinatedHandles() {
        let paperA = UUID()
        let paperB = UUID()
        let attA = UUID()

        let registry = [
            ResearchAgentCitation(
                handle: "s1",
                kind: .passage,
                label: "Zhang et al., 2023, p. 5",
                paperTitle: "H2O: Heavy-Hitter Oracle",
                citation: PaperCitation(paperID: paperA, attachmentID: attA, pageIndex: 4, quotePrefix: "We dynamically evict tokens"),
                quote: "We dynamically evict tokens with the lowest accumulated attention scores."
            ),
            ResearchAgentCitation(
                handle: "s2",
                kind: .passage,
                label: "Shah et al., 2024, p. 6",
                paperTitle: "FlashAttention-3",
                citation: PaperCitation(paperID: paperB, pageIndex: 5, quotePrefix: "Hadamard rotation"),
                quote: "Hadamard rotation spreads activation outliers across channels."
            )
        ]

        let raw = "Eviction drops low-score tokens permanently [s1], whereas FP8 incoherent processing keeps the full KV history [s2, s99]. Fabricated claim [s42]."
        let verified = ResearchAgentCitationVerifier.verify(rawText: raw, registry: registry)

        XCTAssertEqual(verified.citedHandles, ["s1", "s2"])
        XCTAssertEqual(Set(verified.strippedHandles), Set(["s99", "s42"]))
        XCTAssertFalse(verified.markdown.contains("s99"))
        XCTAssertFalse(verified.markdown.contains("s42"))
        XCTAssertTrue(verified.markdown.contains("[Zhang et al., 2023, p. 5](readpaper://paper/\(paperA.uuidString)"))
        XCTAssertTrue(verified.markdown.contains("[Shah et al., 2024, p. 6](readpaper://paper/\(paperB.uuidString)"))
        XCTAssertTrue(verified.markdown.hasSuffix("Fabricated claim."))
    }

    // MARK: - Persistent Store & Schema Guard

    func testStorePersistsListsRenamesDeletesAndRebuildsStaleIndex() throws {
        let store = ResearchAgentStore(rootDirectoryURL: temporaryDirectoryURL.appendingPathComponent("Agent"))

        var first = try store.createThread(
            title: "Initial Title",
            seedContext: ResearchAgentSeedContext(entryPoint: .homeOmnibar),
            now: Date(timeIntervalSince1970: 1_000)
        )
        first.turns.append(
            ResearchAgentTurn(
                prompt: "Compare KV cache compression",
                rawAnswer: "Answer [s1]",
                answerMarkdown: "Answer",
                createdAt: Date(timeIntervalSince1970: 1_010)
            )
        )
        first.updatedAt = Date(timeIntervalSince1970: 1_010)
        try store.saveThread(first)

        let second = try store.createThread(
            title: "Newer Thread",
            seedContext: ResearchAgentSeedContext(entryPoint: .writingCompanion),
            now: Date(timeIntervalSince1970: 2_000)
        )

        let listed = store.listThreads()
        XCTAssertEqual(listed.map(\.id), [second.id, first.id])

        // Delete index.json to verify automatic index self-healing from threads/*.json.
        let indexURL = store.rootDirectoryURL.appendingPathComponent("index.json")
        try? FileManager.default.removeItem(at: indexURL)
        let rebuilt = store.listThreads()
        XCTAssertEqual(rebuilt.map(\.id), [second.id, first.id])

        let renamed = try store.renameThread(id: first.id, title: "Custom User Title")
        XCTAssertEqual(renamed.title, "Custom User Title")
        XCTAssertTrue(renamed.isTitleEditedByUser)

        try store.deleteThread(id: second.id)
        XCTAssertEqual(store.listThreads().map(\.id), [first.id])
    }

    func testStoreRefusesToOverwriteFutureVersionThread() throws {
        let store = ResearchAgentStore(rootDirectoryURL: temporaryDirectoryURL.appendingPathComponent("Agent"))
        let futureID = UUID()
        let futureThread = ResearchAgentThread(
            version: ResearchAgentThread.currentVersion + 1,
            id: futureID,
            title: "Future Schema Thread"
        )
        try FileManager.default.createDirectory(at: store.threadsDirectoryURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(futureThread).write(to: store.threadFileURL(for: futureID))

        var attemptedOverwrite = futureThread
        attemptedOverwrite.version = ResearchAgentThread.currentVersion
        attemptedOverwrite.title = "Clobbered"

        XCTAssertThrowsError(try store.saveThread(attemptedOverwrite)) { error in
            XCTAssertEqual(error as? ResearchAgentStoreError, .unsupportedFutureVersion(ResearchAgentThread.currentVersion + 1))
        }
    }

    // MARK: - Dedicated Agent Model Slot & Fallback Chain

    func testAgentRoutePrefersDedicatedSlotAndFallsBackGracefully() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: AppSettings.self, LLMProviderProfile.self, LLMModelProfile.self,
            configurations: config
        )
        let context = container.mainContext

        let localProvider = LLMProviderProfile(
            name: "Local Test",
            baseURL: "http://127.0.0.1:18000/v1",
            apiKeyRef: "local-test-ref",
            testModel: "local-m",
            isEnabled: true
        )
        let htmlModel = LLMModelProfile(
            providerID: localProvider.id,
            name: "HTML Model",
            modelName: "html-v1",
            isEnabled: true
        )
        let assistantModel = LLMModelProfile(
            providerID: localProvider.id,
            name: "Assistant Model",
            modelName: "assist-v1",
            isEnabled: true
        )
        let agentModel = LLMModelProfile(
            providerID: localProvider.id,
            name: "Agent Model",
            modelName: "agent-pro-v1",
            isEnabled: true
        )

        let settings = AppSettings(selectedHTMLModelProfileID: htmlModel.id)
        context.insert(localProvider)
        context.insert(htmlModel)
        context.insert(assistantModel)
        context.insert(agentModel)
        context.insert(settings)
        try context.save()

        userDefaults.set(assistantModel.id.uuidString, forKey: SelectionAssistantPreferences.selectedModelProfileIDKey)
        userDefaults.set(agentModel.id.uuidString, forKey: ResearchAgentPreferences.modelProfileIDKey)

        let resolver = LLMRouteResolver(userDefaults: userDefaults)

        // 1. Dedicated Agent slot wins when enabled.
        let primary = try resolver.resolveAgentRoute(settings: settings, modelContext: context)
        XCTAssertEqual(primary.snapshot.modelName, "agent-pro-v1")

        // 2. Disabling Agent model falls back to Reading Assistant model.
        agentModel.isEnabled = false
        try context.save()
        let fallbackToAssistant = try resolver.resolveAgentRoute(settings: settings, modelContext: context)
        XCTAssertEqual(fallbackToAssistant.snapshot.modelName, "assist-v1")

        // 3. Clearing Assistant model falls back to HTML model.
        userDefaults.removeObject(forKey: SelectionAssistantPreferences.selectedModelProfileIDKey)
        let fallbackToHTML = try resolver.resolveAgentRoute(settings: settings, modelContext: context)
        XCTAssertEqual(fallbackToHTML.snapshot.modelName, "html-v1")
    }

    // MARK: - Bounded Orchestrator, Local Fallback & EventLog Anti-Pollution

    func testOrchestratorRunsBoundedToolsVerifiesHandlesAndLeavesLearningLogUntouched() async throws {
        let fileStore = PaperFileStore(applicationSupportDirectory: temporaryDirectoryURL)
        let eventLog = LearningEventLog(rootDirectory: temporaryDirectoryURL)
        let recordStore = LearningRecordStore(rootDirectory: temporaryDirectoryURL)

        let paper = Paper(
            title: "FlashAttention-3",
            abstractText: "Incoherent processing with Hadamard rotation for FP8 KV cache.",
            authors: ["Jay Shah", "Tri Dao"],
            publishedAt: Date(timeIntervalSince1970: 1_715_000_000)
        )
        let paperDir = try fileStore.directory(for: paper.id)
        let htmlURL = paperDir.appendingPathComponent("paper.html")
        try """
        <!DOCTYPE html><html><head><meta charset="UTF-8"></head><body>
        <h2>3.2 Incoherent Processing</h2>
        <p>We multiply queries and keys by a random orthogonal Hadamard matrix before FP8 quantization to preserve multi-hop recall.</p>
        </body></html>
        """.write(to: htmlURL, atomically: true, encoding: .utf8)

        let attachment = PaperAttachment(
            paperID: paper.id,
            kind: .html,
            source: .arxivHTML,
            filename: "paper.html",
            filePath: htmlURL.path
        )

        let toolkit = DefaultResearchAgentToolkit(
            papers: [paper],
            attachments: [attachment],
            notes: [],
            fileStore: fileStore,
            eventLog: eventLog,
            recordStore: recordStore
        )

        let mockProvider = MockAgentLLMProvider(
            completeResponses: [
                #"{"done":false,"calls":[{"tool":"search_and_read_passages","query":"Hadamard FP8 quantization"}]}"#,
                #"{"done":true,"calls":[]}"#
            ],
            streamingResponse: "FlashAttention-3 uses random orthogonal Hadamard rotation before FP8 quantization [s1], avoiding hallucinated references [s99]."
        )

        let orchestrator = ResearchAgentOrchestrator(provider: mockProvider)
        let route = ResolvedLLMModelRoute(
            snapshot: LLMModelRouteSnapshot(
                providerProfileID: UUID(),
                providerName: "Local",
                modelProfileID: UUID(),
                modelProfileName: "Test Agent",
                baseURL: "http://127.0.0.1:18000/v1",
                apiStyle: .chatCompletions,
                apiKeyRef: "ref",
                modelName: "test-agent",
                temperature: 0.2,
                topP: nil,
                maxTokens: 1_000,
                thinkingMode: nil,
                reasoningEffort: nil
            ),
            apiKey: "test-key"
        )

        var recordedProgress: [ResearchAgentProgress] = []
        let turn = try await orchestrator.runTurn(
            prompt: "How does FlashAttention-3 handle outliers in FP8?",
            seed: nil,
            priorTurns: [],
            toolkit: toolkit,
            route: route,
            targetLanguage: "English",
            externalSearchAllowed: false,
            onProgress: { recordedProgress.append($0) },
            onStepCompleted: { _ in },
            onPartialMarkdown: { _ in }
        )

        let executedTools = turn.steps.map { $0.tool }
        XCTAssertEqual(executedTools, [ResearchAgentToolKind.searchPassages])
        XCTAssertEqual(turn.citedHandles, ["s1"])
        XCTAssertFalse(turn.answerMarkdown.contains("s99"))
        XCTAssertTrue(turn.answerMarkdown.contains("Shah & Dao, 2024"))
        XCTAssertFalse(recordedProgress.isEmpty)

        // Anti-pollution check: Agent runs never write AI prose into LearningEventLog.
        let loggedEvents = await eventLog.allEvents()
        XCTAssertTrue(loggedEvents.isEmpty)
    }

    func testOrchestratorFallsBackDeterministicallyWhenLocalModelSkipsJSONPlan() async throws {
        let fileStore = PaperFileStore(applicationSupportDirectory: temporaryDirectoryURL)
        let eventLog = LearningEventLog(rootDirectory: temporaryDirectoryURL)
        let recordStore = LearningRecordStore(rootDirectory: temporaryDirectoryURL)

        let paper = Paper(title: "PagedAttention", authors: ["Woosuk Kwon"])
        let paperDir = try fileStore.directory(for: paper.id)
        let htmlURL = paperDir.appendingPathComponent("paper.html")
        try "<html><head><meta charset=\"UTF-8\"></head><body><p>PagedAttention partitions KV cache into non-contiguous blocks to eliminate fragmentation.</p></body></html>"
            .write(to: htmlURL, atomically: true, encoding: .utf8)
        let attachment = PaperAttachment(
            paperID: paper.id,
            kind: .html,
            source: .arxivHTML,
            filename: "paper.html",
            filePath: htmlURL.path
        )

        let toolkit = DefaultResearchAgentToolkit(
            papers: [paper],
            attachments: [attachment],
            notes: [],
            fileStore: fileStore,
            eventLog: eventLog,
            recordStore: recordStore
        )

        // Step 1 returns plain prose instead of JSON — orchestrator should run fallback tools cleanly.
        let mockProvider = MockAgentLLMProvider(
            completeResponses: ["Let me search the library for PagedAttention."],
            streamingResponse: "PagedAttention eliminates memory fragmentation via block tables [s1]."
        )
        let orchestrator = ResearchAgentOrchestrator(provider: mockProvider)
        let route = ResolvedLLMModelRoute(
            snapshot: LLMModelRouteSnapshot(
                providerProfileID: UUID(),
                providerName: "Local",
                modelProfileID: UUID(),
                modelProfileName: "Small Local",
                baseURL: "http://127.0.0.1:18000/v1",
                apiStyle: .chatCompletions,
                apiKeyRef: "ref",
                modelName: "small-local",
                temperature: nil,
                topP: nil,
                maxTokens: nil,
                thinkingMode: nil,
                reasoningEffort: nil
            ),
            apiKey: "placeholder"
        )

        let turn = try await orchestrator.runTurn(
            prompt: "PagedAttention fragmentation",
            seed: nil,
            priorTurns: [],
            toolkit: toolkit,
            route: route,
            targetLanguage: "English",
            externalSearchAllowed: false,
            onProgress: { _ in },
            onStepCompleted: { _ in },
            onPartialMarkdown: { _ in }
        )

        let fallbackTools = turn.steps.map { $0.tool }
        XCTAssertEqual(fallbackTools, [ResearchAgentToolKind.recallMemory, ResearchAgentToolKind.searchPassages])
        XCTAssertEqual(turn.citedHandles, ["s1"])
        XCTAssertTrue(turn.answerMarkdown.contains("readpaper://paper/\(paper.id.uuidString)"))
    }

    // MARK: - Home Omnibar Question Detection

    func testHomeOmnibarLooksLikeAgentQuestionDistinguishesQuestionsFromKeywords() {
        XCTAssertFalse(HomeInputIntent.looksLikeAgentQuestion("transformer"))
        XCTAssertFalse(HomeInputIntent.looksLikeAgentQuestion("attention.pdf"))
        XCTAssertTrue(HomeInputIntent.looksLikeAgentQuestion("我读过的论文里如何处理 KV 压缩？"))
        XCTAssertTrue(HomeInputIntent.looksLikeAgentQuestion("对比 H2O 和 FlashAttention 的假设"))
        XCTAssertTrue(HomeInputIntent.looksLikeAgentQuestion("How do these papers compare on long context recall"))
    }
}
