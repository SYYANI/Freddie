import AppKit
import Foundation
import SwiftData
import SwiftStreamingMarkdown
import SwiftUI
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

/// Answers every plan with "done". Requests from a prompt containing "FIRST" wait until
/// cancelled and then fail the way the real provider does (`LLMProviderError.cancelled`);
/// the others take a moment, so a replacement run is still in flight while the first unwinds.
private actor ScriptedAgentLLMProvider: SelectionAssistantLLMCompleting {
    private(set) var startedRequestCount = 0

    func complete(request: LLMCompletionRequest) async throws -> LLMCompletionResponse {
        try await gate(request)
        return LLMCompletionResponse(text: #"{"done":true,"calls":[]}"#, resolvedEndpoint: nil)
    }

    func completeStreaming(
        request: LLMCompletionRequest,
        onPartialText: @escaping @Sendable (String) async -> Void
    ) async throws -> LLMCompletionResponse {
        try await gate(request)
        return LLMCompletionResponse(text: "Answer.", resolvedEndpoint: nil)
    }

    private func gate(_ request: LLMCompletionRequest) async throws {
        startedRequestCount += 1
        if request.messages.contains(where: { $0.content.contains("FIRST") }) {
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                throw LLMProviderError.cancelled
            }
        } else {
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}

@MainActor
private final class StubAgentToolkit: ResearchAgentToolExecuting {
    func bootstrapSeedObservations(
        seed: ResearchAgentSeedContext?,
        registry: inout ResearchAgentCitationRegistry
    ) -> String {
        ""
    }

    func execute(
        _ call: ResearchAgentToolCall,
        registry: inout ResearchAgentCitationRegistry
    ) async -> ResearchAgentToolExecutionOutput {
        ResearchAgentToolExecutionOutput(
            step: ResearchAgentStep(tool: call.tool, title: "Stub", querySummary: "", resultSummary: ""),
            observationText: "Nothing found."
        )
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

    @MainActor
    func testOnlyConfigurationErrorsOfferSettings() {
        XCTAssertTrue(ResearchAgentCenter.errorSuggestsSetup(LLMRouteError.agentModelNotSelected))
        XCTAssertTrue(ResearchAgentCenter.errorSuggestsSetup(LLMProviderError.unauthorized))
        XCTAssertTrue(ResearchAgentCenter.errorSuggestsSetup(LLMProviderError.invalidConfiguration("bad")))
        XCTAssertFalse(ResearchAgentCenter.errorSuggestsSetup(LLMProviderError.network("offline")))
        XCTAssertFalse(ResearchAgentCenter.errorSuggestsSetup(LLMProviderError.timedOut(kind: .request, message: nil)))
        XCTAssertFalse(ResearchAgentCenter.errorSuggestsSetup(CocoaError(.fileWriteUnknown)))
    }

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

    func testCitationChipsNumberLinksByPlaceAndCollapseRepeats() {
        let paper = UUID()
        let other = UUID()
        let page47 = PaperCitation(paperID: paper, pageIndex: 46, quotePrefix: "x is shifted")
        let page47Again = PaperCitation(paperID: paper, pageIndex: 46, quotePrefix: "another passage")
        let page48 = PaperCitation(paperID: paper, pageIndex: 47, quotePrefix: "two tensors")
        let otherPaper = PaperCitation(paperID: other, quotePrefix: "whole paper")
        let label = "Raschka\\, p. 47"
        let markdown = "Targets shift right "
            + PaperCitation.inlineMarkdown(label: "塞巴斯蒂安·拉施卡, p. 47", citation: page47) + " "
            + PaperCitation.inlineMarkdown(label: "塞巴斯蒂安·拉施卡, p. 47", citation: page47Again)
            + ". Two tensors " + PaperCitation.inlineMarkdown(label: "Raschka, p. 48", citation: page48)
            + " " + PaperCitation.inlineMarkdown(label: "Other", citation: otherPaper)
            + "; again " + PaperCitation.inlineMarkdown(label: label, citation: page47) + "."

        let rendered = ResearchAgentCitationChips.render(markdown)

        XCTAssertEqual(rendered.numbers[page47.linkDestination], 1)
        XCTAssertEqual(rendered.numbers[page48.linkDestination], 2)
        XCTAssertEqual(rendered.numbers[otherPaper.linkDestination], 3)
        XCTAssertFalse(rendered.markdown.contains("塞巴斯蒂安"))
        // Two links to the same page side by side become one chip.
        let chips = rendered.markdown.components(separatedBy: "[rp-cite](").count - 1
        XCTAssertEqual(chips, 4)
        XCTAssertTrue(rendered.markdown.hasPrefix("Targets shift right [rp-cite](readpaper://paper/\(paper.uuidString)?p=47&rpCite=rp-cite&rpCiteNumber=1&rpCiteLabel="))
        XCTAssertTrue(rendered.markdown.contains(". Two tensors [rp-cite]("))
        XCTAssertTrue(rendered.markdown.contains("readpaper://paper/\(other.uuidString)?rpCite=rp-cite&rpCiteNumber=3"))
        XCTAssertTrue(rendered.markdown.hasSuffix("rpCiteNumber=1&rpCiteLabel=Raschka%5C,%20p.%2047)."))

        // A chip still opens the cited place.
        let chipURL = rendered.markdown.components(separatedBy: "[rp-cite](")[1].components(separatedBy: ")")[0]
        XCTAssertEqual(PaperCitation(linkDestination: chipURL)?.linkDestination, page47.linkDestination)
        XCTAssertEqual(ResearchAgentCitationChips.render("No citations here.").markdown, "No citations here.")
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
        // A long title is not a question just because it has many words.
        XCTAssertFalse(HomeInputIntent.looksLikeAgentQuestion(
            "BERT: Pre-training of Deep Bidirectional Transformers for Language Understanding"
        ))
    }

    func testOmnibarReturnNeverStartsAnAgentRunForATitleInTheLibrary() {
        let titles = [
            "What Does BERT Look At? An Analysis of BERT's Attention",
            "Efficient Memory Management for Large Language Model Serving with PagedAttention"
        ]
        XCTAssertFalse(HomeInputIntent.submitsToAgent("What Does BERT Look At?", libraryTitles: titles))
        XCTAssertFalse(HomeInputIntent.submitsToAgent(
            "Efficient Memory Management for Large Language Model Serving with PagedAttention",
            libraryTitles: titles
        ))
        XCTAssertFalse(HomeInputIntent.submitsToAgent("PagedAttention", libraryTitles: titles))
        XCTAssertTrue(HomeInputIntent.submitsToAgent("How does PagedAttention avoid fragmentation?", libraryTitles: titles))
        XCTAssertTrue(HomeInputIntent.submitsToAgent("对比 H2O 和 FlashAttention 的假设", libraryTitles: titles))
    }

    // MARK: - Citation Grounding Across Turns and Links

    func testVerifierKeepsOnlyPaperLinksMadeFromRegisteredHandles() {
        let paper = UUID()
        let fabricated = UUID()
        let registry = [
            ResearchAgentCitation(
                handle: "s1",
                kind: .passage,
                label: "Zhang et al., 2023, p. 5",
                paperTitle: "H2O",
                citation: PaperCitation(paperID: paper, pageIndex: 4, quotePrefix: "We dynamically evict tokens"),
                quote: "We dynamically evict tokens"
            )
        ]
        let raw = """
        Eviction is permanent [s1]. Attention needs no recurrence \
        [Vaswani et al., 2017, p. 9](readpaper://paper/\(fabricated.uuidString)?p=9 "Attention is all"). \
        See <readpaper://paper/\(fabricated.uuidString)> and readpaper://paper/\(fabricated.uuidString)?p=2 too.

        [ref]: readpaper://paper/\(fabricated.uuidString)
        """

        let verified = ResearchAgentCitationVerifier.verify(rawText: raw, registry: registry)

        XCTAssertEqual(verified.citedHandles, ["s1"])
        XCTAssertEqual(verified.strippedLinkCount, 4)
        XCTAssertFalse(verified.markdown.contains(fabricated.uuidString))
        XCTAssertTrue(verified.markdown.contains("Vaswani et al., 2017, p. 9"))
        XCTAssertTrue(verified.markdown.contains("[Zhang et al., 2023, p. 5](readpaper://paper/\(paper.uuidString)"))
        XCTAssertEqual(verified.markdown.components(separatedBy: "readpaper://").count - 1, 1)
    }

    func testPriorTurnHandlesReachTheModelAsLabelsNotAsHandles() async throws {
        let oldPaper = UUID()
        let fabricated = UUID()
        let prior = ResearchAgentTurn(
            prompt: "Earlier question",
            rawAnswer: "Eviction is permanent [s1]. See [Fake](readpaper://paper/\(fabricated.uuidString)?p=9).",
            answerMarkdown: "",
            citations: [
                ResearchAgentCitation(
                    handle: "s1",
                    kind: .passage,
                    label: "Zhang et al., 2023, p. 5",
                    paperTitle: "H2O",
                    citation: PaperCitation(paperID: oldPaper, pageIndex: 4, quotePrefix: "We evict"),
                    quote: "We evict"
                )
            ],
            citedHandles: ["s1"]
        )
        let provider = MockAgentLLMProvider(
            completeResponses: [#"{"done":true,"calls":[]}"#],
            streamingResponse: "Follow-up."
        )

        _ = try await ResearchAgentOrchestrator(provider: provider).runTurn(
            prompt: "And what about recall?",
            seed: nil,
            priorTurns: [prior],
            toolkit: StubAgentToolkit(),
            route: makeLocalRoute(),
            targetLanguage: "English",
            externalSearchAllowed: false,
            onProgress: { _ in },
            onStepCompleted: { _ in },
            onPartialMarkdown: { _ in }
        )

        let requests = await provider.recordedRequests
        XCTAssertEqual(requests.count, 2)
        let planUser = try XCTUnwrap(requests.first?.messages.last?.content)
        XCTAssertTrue(planUser.contains("Eviction is permanent (Zhang et al., 2023, p. 5)."))
        let priorAssistant = try XCTUnwrap(requests.last?.messages.first(where: { $0.role == "assistant" })?.content)
        XCTAssertEqual(priorAssistant, "Eviction is permanent (Zhang et al., 2023, p. 5). See Fake.")
        for message in requests.flatMap(\.messages) where message.role != "system" {
            XCTAssertFalse(message.content.contains("[s1]"))
            XCTAssertFalse(message.content.contains("readpaper://"))
        }
    }

    // MARK: - Runs Started While Another Is Running

    func testLaunchWhileRunningReplacesTheRunWithoutStaleStateOrCancellationError() async throws {
        let (container, settings) = try makeLocalAgentModelStore()
        let context = container.mainContext
        let provider = ScriptedAgentLLMProvider()
        let store = ResearchAgentStore(rootDirectoryURL: temporaryDirectoryURL.appendingPathComponent("Agent"))
        let center = ResearchAgentCenter(
            store: store,
            orchestrator: ResearchAgentOrchestrator(provider: provider),
            routeResolver: LLMRouteResolver(userDefaults: userDefaults),
            userDefaults: userDefaults,
            makeToolkit: { _, _, _ in StubAgentToolkit() }
        )

        center.send(prompt: "FIRST question", settings: settings, modelContext: context)
        XCTAssertTrue(center.isRunning)
        XCTAssertNil(center.errorMessage)
        let firstThreadID = try XCTUnwrap(center.currentThread?.id)
        try await waitUntil { await provider.startedRequestCount >= 1 }

        center.launch(
            prompt: "Second question",
            seed: ResearchAgentSeedContext(entryPoint: .writingCompanion),
            settings: settings,
            modelContext: context
        )
        XCTAssertTrue(center.isRunning)
        let secondThreadID = try XCTUnwrap(center.currentThread?.id)
        XCTAssertNotEqual(secondThreadID, firstThreadID)

        // The first run unwinds now; it must leave the second run's state alone.
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(center.isRunning)
        XCTAssertNil(center.errorMessage)

        try await waitUntil { !center.isRunning }
        XCTAssertNil(center.errorMessage)
        XCTAssertEqual(center.currentThread?.id, secondThreadID)
        XCTAssertEqual(center.currentThread?.turns.map(\.prompt), ["Second question"])
        XCTAssertEqual(try store.loadThread(id: firstThreadID).turns.count, 0)
    }

    func testRunningTurnShowsTheCollectedPassagesUntilTheAnswerKeepsThem() async throws {
        let (container, settings) = try makeLocalAgentModelStore()
        let center = ResearchAgentCenter(
            store: ResearchAgentStore(rootDirectoryURL: temporaryDirectoryURL.appendingPathComponent("Agent")),
            orchestrator: ResearchAgentOrchestrator(provider: ScriptedAgentLLMProvider()),
            routeResolver: LLMRouteResolver(userDefaults: userDefaults),
            userDefaults: userDefaults,
            makeToolkit: { _, _, _ in StubAgentToolkit() }
        )
        let paperID = UUID()
        center.collect(ResearchAgentSelectionSeed(
            paperID: paperID,
            paperTitle: "Paper",
            quote: "Dimension is defined in chapter two.",
            citation: PaperCitation(paperID: paperID, pageIndex: 3)
        ))

        center.send(prompt: "Where else is dimension introduced?", settings: settings, modelContext: container.mainContext)
        XCTAssertTrue(center.isRunning)
        XCTAssertNil(center.pendingSeed)
        XCTAssertEqual(center.runningSeed?.selections.map(\.quote), ["Dimension is defined in chapter two."])

        try await waitUntil { !center.isRunning }
        XCTAssertNil(center.runningSeed)
        XCTAssertEqual(
            center.currentThread?.turns.last?.seed?.selections.map(\.citation.pageIndex),
            [3]
        )
    }

    func testCancelledRunShowsNoError() async throws {
        let (container, settings) = try makeLocalAgentModelStore()
        let provider = ScriptedAgentLLMProvider()
        let center = ResearchAgentCenter(
            store: ResearchAgentStore(rootDirectoryURL: temporaryDirectoryURL.appendingPathComponent("Agent")),
            orchestrator: ResearchAgentOrchestrator(provider: provider),
            routeResolver: LLMRouteResolver(userDefaults: userDefaults),
            userDefaults: userDefaults,
            makeToolkit: { _, _, _ in StubAgentToolkit() }
        )

        center.send(prompt: "FIRST question", settings: settings, modelContext: container.mainContext)
        try await waitUntil { await provider.startedRequestCount >= 1 }
        center.cancelRun()
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertFalse(center.isRunning)
        XCTAssertNil(center.errorMessage)
        XCTAssertTrue(ResearchAgentOrchestrator.isCancellation(LLMProviderError.cancelled))
        XCTAssertTrue(ResearchAgentOrchestrator.isCancellation(URLError(.cancelled)))
        XCTAssertFalse(ResearchAgentOrchestrator.isCancellation(LLMProviderError.unauthorized))
    }

    // MARK: - Library-Wide Passage Search

    func testPassageSearchReachesPapersOutsideTheMetadataMatchesAndReusesStoredIndexes() async throws {
        let fileStore = PaperFileStore(applicationSupportDirectory: temporaryDirectoryURL)
        var papers: [Paper] = []
        var attachments: [PaperAttachment] = []
        func addPaper(title: String, abstract: String, body: String, modifiedAt: TimeInterval) throws -> Paper {
            let paper = Paper(title: title, abstractText: abstract, modifiedAt: Date(timeIntervalSince1970: modifiedAt))
            let htmlURL = try fileStore.directory(for: paper.id).appendingPathComponent("paper.html")
            try "<html><head><meta charset=\"UTF-8\"></head><body><p>\(body)</p></body></html>"
                .write(to: htmlURL, atomically: true, encoding: .utf8)
            papers.append(paper)
            attachments.append(PaperAttachment(
                paperID: paper.id,
                kind: .html,
                source: .arxivHTML,
                filename: "paper.html",
                filePath: htmlURL.path
            ))
            return paper
        }
        // Nine newer papers come before the one that answers the query; no metadata matches it,
        // so ranking papers by metadata and searching only the first eight would skip it.
        for index in 0..<9 {
            _ = try addPaper(
                title: "Rotation decoy \(index)",
                abstract: "Rotation invariance for image features.",
                body: "Convolutional features become invariant to image rotation, case \(index).",
                modifiedAt: 2_000 + Double(index)
            )
        }
        let target = try addPaper(
            title: "Untitled Notes",
            abstract: "",
            body: "Incoherent processing multiplies keys by a Hadamard matrix before FP8 quantization.",
            modifiedAt: 1_000
        )

        func search(_ toolkit: DefaultResearchAgentToolkit) async -> ResearchAgentCitationRegistry {
            var registry = ResearchAgentCitationRegistry()
            _ = await toolkit.execute(
                ResearchAgentToolCall(tool: .searchPassages, query: "Hadamard quantization"),
                registry: &registry
            )
            return registry
        }

        let firstTurn = DefaultResearchAgentToolkit(papers: papers, attachments: attachments, notes: [], fileStore: fileStore)
        let firstRegistry = await search(firstTurn)
        XCTAssertTrue(firstRegistry.items.contains { $0.citation.paperID == target.id })

        // A later turn that may build nothing still searches every stored index…
        let late = try addPaper(
            title: "Later import",
            abstract: "",
            body: "A Hadamard transform spreads outliers before quantization.",
            modifiedAt: 500
        )
        let noBuilds = DefaultResearchAgentToolkit(
            papers: papers,
            attachments: attachments,
            notes: [],
            fileStore: fileStore,
            maxIndexBuildsPerTurn: 0
        )
        let secondRegistry = await search(noBuilds)
        XCTAssertTrue(secondRegistry.items.contains { $0.citation.paperID == target.id })
        // …and does not build the index of a paper that was never indexed.
        XCTAssertFalse(secondRegistry.items.contains { $0.citation.paperID == late.id })
    }

    // MARK: - Search Ranking, Memory Matching and Seeds

    func testLibraryRankingJudgesTermRarityAcrossPapersAndSpreadsHits() {
        func index(_ texts: [String]) -> PaperFullTextIndex {
            let paperID = UUID()
            let attachmentID = UUID()
            return PaperFullTextIndex(
                version: PaperFullTextIndex.currentVersion,
                paperID: paperID,
                sourceFingerprint: "",
                blocks: texts.enumerated().map { offset, text in
                    PaperSearchBlock(
                        id: "\(paperID)-\(offset)",
                        kind: .paragraph,
                        text: text,
                        sectionPath: [],
                        attachmentID: attachmentID,
                        pageIndex: nil,
                        htmlSelector: nil,
                        ordinal: offset
                    )
                },
                createdAt: Date()
            )
        }
        // "rotation" is everywhere, "hadamard" in one paper: judged per paper, every match ties.
        let decoys = (0..<6).map { index(["Image rotation invariance, case \($0)."]) }
        let target = index(["A Hadamard matrix spreads outliers."])
        let hits = DefaultResearchAgentToolkit.rankedHits(
            query: "hadamard rotation",
            in: decoys + [target],
            limit: 6,
            perPaperLimit: 3
        )
        XCTAssertEqual(hits.first?.0, target.paperID)

        // One paper cannot take every slot.
        let crowded = index((0..<8).map { "Hadamard rotation, paragraph \($0)." })
        let other = index(["Hadamard transforms in another paper."])
        let spread = DefaultResearchAgentToolkit.rankedHits(
            query: "hadamard",
            in: [crowded, other],
            limit: 6,
            perPaperLimit: 3
        )
        XCTAssertEqual(spread.filter { $0.0 == crowded.paperID }.count, 3)
        XCTAssertTrue(spread.contains { $0.0 == other.paperID })
    }

    func testPassageObservationSeparatesTheCitedBlockFromItsContext() async throws {
        let fileStore = PaperFileStore(applicationSupportDirectory: temporaryDirectoryURL)
        let paper = Paper(title: "FlashAttention-3")
        let htmlURL = try fileStore.directory(for: paper.id).appendingPathComponent("paper.html")
        try """
        <html><head><meta charset="UTF-8"></head><body>
        <p>Low-precision formats lose accuracy on outlier channels.</p>
        <p>We multiply keys by a Hadamard matrix before FP8 quantization.</p>
        <p>This keeps multi-hop recall intact on long contexts.</p>
        </body></html>
        """.write(to: htmlURL, atomically: true, encoding: .utf8)
        let attachment = PaperAttachment(
            paperID: paper.id, kind: .html, source: .arxivHTML, filename: "paper.html", filePath: htmlURL.path
        )
        let toolkit = DefaultResearchAgentToolkit(papers: [paper], attachments: [attachment], notes: [], fileStore: fileStore)
        var registry = ResearchAgentCitationRegistry()
        let output = await toolkit.execute(
            ResearchAgentToolCall(tool: .searchPassages, query: "Hadamard FP8"),
            registry: &registry
        )

        XCTAssertEqual(registry.items.count, 1)
        XCTAssertEqual(registry.items.first?.quote, "We multiply keys by a Hadamard matrix before FP8 quantization.")
        XCTAssertTrue(output.observationText.contains(
            "[s1] \"FlashAttention-3\":\n\"We multiply keys by a Hadamard matrix before FP8 quantization.\""
        ))
        XCTAssertTrue(output.observationText.contains("Surrounding context (not covered by [s1])"))
    }

    func testMemoryMatchingNeedsMoreThanOneCommonWord() {
        let query = "attention model compression"
        XCTAssertEqual(DefaultResearchAgentToolkit.memoryMatchScore(text: "This model is large.", query: query), 0)
        XCTAssertGreaterThan(
            DefaultResearchAgentToolkit.memoryMatchScore(text: "A compression trick for attention.", query: query),
            0
        )
        XCTAssertEqual(
            DefaultResearchAgentToolkit.memoryMatchScore(text: "Notes on attention model compression here.", query: query),
            1
        )
        XCTAssertEqual(DefaultResearchAgentToolkit.memoryMatchScore(text: "KV cache eviction", query: "KV"), 1)
        XCTAssertEqual(DefaultResearchAgentToolkit.memoryMatchScore(text: "Image features", query: "KV"), 0)
    }

    func testOnScreenTextReachesTheModelAsContextNotAsACitation() {
        let toolkit = DefaultResearchAgentToolkit(papers: [], attachments: [], notes: [])
        var registry = ResearchAgentCitationRegistry()
        let observation = toolkit.bootstrapSeedObservations(
            seed: ResearchAgentSeedContext(
                entryPoint: .readerEchoes,
                readingFocusText: "Eviction keeps only heavy-hitter tokens.",
                readingFocusPageIndex: 2
            ),
            registry: &registry
        )
        XCTAssertTrue(observation.contains("On the reader's screen now (p. 3)"))
        XCTAssertTrue(observation.contains("Eviction keeps only heavy-hitter tokens."))
        XCTAssertTrue(registry.items.isEmpty)
    }

    // MARK: - Collected Passages, Follow-Ups and Grouping

    func testCollectedPassagesBecomeCitableHandlesAndFollowUpIsContextOnly() {
        let paperA = UUID()
        let paperB = UUID()
        let toolkit = DefaultResearchAgentToolkit(papers: [], attachments: [], notes: [])
        var registry = ResearchAgentCitationRegistry()
        let observation = toolkit.bootstrapSeedObservations(
            seed: ResearchAgentSeedContext(
                entryPoint: .readerSelection,
                collectedSelections: [
                    ResearchAgentSelectionSeed(
                        paperID: paperA,
                        paperTitle: "Paper A",
                        quote: "Heavy hitters dominate attention mass.",
                        localContext: "Section 3 explains why.",
                        citation: PaperCitation(paperID: paperA, pageIndex: 2)
                    ),
                    ResearchAgentSelectionSeed(
                        paperID: paperB,
                        paperTitle: "Paper B",
                        quote: "Quantized caches lose recall on long inputs.",
                        citation: PaperCitation(paperID: paperB, pageIndex: 0)
                    )
                ],
                followUpExcerpt: "the second trade-off you listed"
            ),
            registry: &registry
        )

        XCTAssertEqual(registry.items.map(\.handle), ["s1", "s2"])
        XCTAssertEqual(registry.items.map(\.citation.paperID), [paperA, paperB])
        XCTAssertTrue(observation.contains("Passages the reader collected for this question (2):"))
        XCTAssertTrue(observation.contains("Reader selection [s1] (Paper A): \"Heavy hitters dominate attention mass.\""))
        XCTAssertTrue(observation.contains("Nearby context: Section 3 explains why."))
        XCTAssertTrue(observation.contains("Reader selection [s2] (Paper B)"))
        // The follow-up names part of an earlier answer: context, never a source.
        XCTAssertTrue(observation.contains("following up on this part of your previous answer"))
        XCTAssertTrue(observation.contains("the second trade-off you listed"))
        XCTAssertEqual(registry.items.count, 2)
    }

    func testCollectingKeepsOnePerPassageAndGoesWithTheNextQuestion() throws {
        let (container, _) = try makeLocalAgentModelStore()
        let store = ResearchAgentStore(rootDirectoryURL: temporaryDirectoryURL.appendingPathComponent("Agent"))
        let center = ResearchAgentCenter(
            store: store,
            routeResolver: LLMRouteResolver(userDefaults: userDefaults),
            userDefaults: userDefaults,
            makeToolkit: { _, _, _ in StubAgentToolkit() }
        )
        let paperID = UUID()
        func passage(_ quote: String) -> ResearchAgentSelectionSeed {
            ResearchAgentSelectionSeed(
                paperID: paperID,
                paperTitle: "Paper",
                quote: quote,
                citation: PaperCitation(paperID: paperID, pageIndex: 1)
            )
        }

        center.collect(passage("First passage."))
        center.collect(passage("  First passage.  "))
        center.collect(passage("Second passage."))
        center.collect(passage("   "))
        XCTAssertEqual(center.pendingSeed?.selections.map(\.quote), ["First passage.", "Second passage."])

        // Starting or switching conversations keeps what the reader gathered.
        let first = try XCTUnwrap(center.startNewThread())
        XCTAssertEqual(center.pendingSeed?.selections.count, 2)
        _ = center.startNewThread()
        center.selectThread(first.id)
        XCTAssertEqual(center.pendingSeed?.selections.count, 2)

        // A launch from another surface takes the collection along.
        center.launch(
            prompt: "",
            seed: ResearchAgentSeedContext(entryPoint: .readerEchoes, paperID: paperID, paperTitle: "Paper"),
            modelContext: container.mainContext
        )
        XCTAssertEqual(center.pendingSeed?.entryPoint, .readerEchoes)
        XCTAssertEqual(center.pendingSeed?.selections.count, 2)

        // Removing the launch context leaves the collection and the follow-up.
        center.followUp(onExcerpt: "  the last point  ")
        XCTAssertEqual(center.pendingSeed?.followUpExcerpt, "the last point")
        center.clearLaunchContext()
        XCTAssertNil(center.pendingSeed?.paperID)
        XCTAssertEqual(center.pendingSeed?.selections.count, 2)
        XCTAssertEqual(center.pendingSeed?.followUpExcerpt, "the last point")

        center.clearFollowUp()
        let ids = try XCTUnwrap(center.pendingSeed?.selections.map(\.id))
        ids.forEach(center.removeCollectedSelection)
        XCTAssertNil(center.pendingSeed, "an empty seed is dropped")
    }

    func testCollectionStopsAtThePromptLimit() {
        let center = ResearchAgentCenter(
            store: ResearchAgentStore(rootDirectoryURL: temporaryDirectoryURL.appendingPathComponent("Agent")),
            userDefaults: userDefaults,
            makeToolkit: { _, _, _ in StubAgentToolkit() }
        )
        let paperID = UUID()
        for index in 0..<(DefaultResearchAgentToolkit.maxCollectedSelections + 3) {
            center.collect(ResearchAgentSelectionSeed(
                paperID: paperID,
                paperTitle: "Paper",
                quote: "Passage \(index)",
                citation: PaperCitation(paperID: paperID)
            ))
        }
        XCTAssertEqual(center.pendingSeed?.selections.count, DefaultResearchAgentToolkit.maxCollectedSelections)
    }

    func testConversationsGroupByWhatTheyStartedFrom() {
        let paper = UUID()
        let writing = UUID()
        func summary(_ seconds: TimeInterval, paperID: UUID? = nil, paperTitle: String? = nil, writingID: UUID? = nil) -> ResearchAgentThreadSummary {
            ResearchAgentThreadSummary(
                id: UUID(),
                title: "T\(Int(seconds))",
                isTitleEditedByUser: false,
                preview: "",
                turnCount: 1,
                entryPoint: .agentPane,
                createdAt: Date(timeIntervalSince1970: seconds),
                updatedAt: Date(timeIntervalSince1970: seconds),
                paperID: paperID,
                paperTitle: paperTitle,
                writingID: writingID,
                writingTitle: writingID == nil ? nil : "Draft"
            )
        }
        // Newest first, as the store lists them.
        let summaries = [
            summary(50, paperID: paper, paperTitle: "Renamed Later"),
            summary(40),
            summary(30, writingID: writing),
            summary(20, paperID: paper, paperTitle: "Original Title"),
            summary(10)
        ]
        let groups = ResearchAgentThreadGroup.groups(from: summaries)

        XCTAssertEqual(groups.map(\.kind), [.paper(paper), .library, .writing(writing)])
        XCTAssertEqual(groups[0].title, "Renamed Later")
        XCTAssertEqual(groups[0].threads.map(\.title), ["T50", "T20"])
        XCTAssertEqual(groups[1].threads.map(\.title), ["T40", "T10"])
        XCTAssertNil(groups[1].title)
        XCTAssertEqual(groups[2].title, "Draft")
    }

    func testOlderIndexIsRebuiltWithTheStartingPaper() throws {
        let store = ResearchAgentStore(rootDirectoryURL: temporaryDirectoryURL.appendingPathComponent("Agent"))
        let paperID = UUID()
        let thread = try store.createThread(
            title: "About a paper",
            seedContext: ResearchAgentSeedContext(entryPoint: .readerSelection, paperID: paperID, paperTitle: "Paper")
        )
        // An index written by a build whose summaries had no paper.
        let indexURL = store.rootDirectoryURL.appendingPathComponent("index.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var legacy = thread.summary
        legacy.paperID = nil
        legacy.paperTitle = nil
        struct LegacyIndex: Encodable {
            var version = 1
            var threads: [ResearchAgentThreadSummary]
        }
        try encoder.encode(LegacyIndex(threads: [legacy])).write(to: indexURL)

        let listed = store.listThreads()
        XCTAssertEqual(listed.map(\.paperID), [paperID])
        XCTAssertEqual(listed.map(\.paperTitle), ["Paper"])
    }

    func testSeedsSavedBeforeCollectingStillDecode() throws {
        let json = #"{"entryPoint":"readerSelection","echoes":[],"selectionQuote":"Old quote"}"#
        let seed = try JSONDecoder().decode(ResearchAgentSeedContext.self, from: Data(json.utf8))
        XCTAssertEqual(seed.selectionQuote, "Old quote")
        XCTAssertTrue(seed.selections.isEmpty)
        XCTAssertNil(seed.followUpExcerpt)
    }

    // MARK: - Planning and External Search

    func testPlanningThatStopsEarlyIsReportedAsAWarning() async throws {
        let provider = MockAgentLLMProvider(
            completeResponses: [
                #"{"done":false,"calls":[{"tool":"recall_reader_memory","query":"eviction"}]}"#,
                "I think I have enough now."
            ],
            streamingResponse: "Answer."
        )
        let turn = try await ResearchAgentOrchestrator(provider: provider).runTurn(
            prompt: "What did I note about eviction?",
            seed: nil,
            priorTurns: [],
            toolkit: StubAgentToolkit(),
            route: makeLocalRoute(),
            targetLanguage: "English",
            externalSearchAllowed: false,
            onProgress: { _ in },
            onStepCompleted: { _ in },
            onPartialMarkdown: { _ in }
        )
        XCTAssertEqual(turn.steps.map(\.tool), [.recallMemory])
        XCTAssertEqual(turn.warnings, [ResearchAgentOrchestrator.planningStoppedWarning])
    }

    func testPlannerBudgetLeavesRoomForReasoningModels() {
        var snapshot = makeLocalRoute().snapshot
        snapshot.maxTokens = nil
        XCTAssertEqual(ResearchAgentOrchestrator.plannerMaxTokens(for: snapshot), 1_200)
        snapshot.maxTokens = 32_000
        XCTAssertEqual(ResearchAgentOrchestrator.plannerMaxTokens(for: snapshot), 2_000)
        snapshot.reasoningEffort = .high
        XCTAssertEqual(ResearchAgentOrchestrator.plannerMaxTokens(for: snapshot), 32_000)
        snapshot.reasoningEffort = nil
        snapshot.thinkingMode = .enabled
        snapshot.maxTokens = nil
        XCTAssertNil(ResearchAgentOrchestrator.plannerMaxTokens(for: snapshot))
        snapshot.thinkingMode = .disabled
        XCTAssertEqual(ResearchAgentOrchestrator.plannerMaxTokens(for: snapshot), 1_200)
    }

    func testExternalSearchIsOffUnlessTurnedOnForTheAgent() {
        userDefaults.set(true, forKey: SelectionAssistantPreferences.externalSearchEnabledKey)
        XCTAssertFalse(ResearchAgentPreferences.isExternalSearchEnabled(userDefaults))
        userDefaults.set(true, forKey: ResearchAgentPreferences.externalSearchEnabledKey)
        XCTAssertTrue(ResearchAgentPreferences.isExternalSearchEnabled(userDefaults))
    }

    func testOnlyRequestsToSearchTheWebCountAsExternalIntent() {
        XCTAssertFalse(ResearchAgentOrchestrator.hasExplicitExternalIntent("这些论文怎么讨论外部效度？"))
        XCTAssertFalse(ResearchAgentOrchestrator.hasExplicitExternalIntent("How do they handle external memory?"))
        XCTAssertTrue(ResearchAgentOrchestrator.hasExplicitExternalIntent("联网查一下有没有更新的工作"))
        XCTAssertTrue(ResearchAgentOrchestrator.hasExplicitExternalIntent("Search the web for follow-ups outside my library"))
    }

    // MARK: - Helpers

    private func makeLocalRoute() -> ResolvedLLMModelRoute {
        ResolvedLLMModelRoute(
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
    }

    /// An in-memory store whose agent model is a local provider, so no API key is needed.
    private func makeLocalAgentModelStore() throws -> (ModelContainer, AppSettings) {
        let container = try ModelContainer(
            for: AppSettings.self, LLMProviderProfile.self, LLMModelProfile.self,
            Paper.self, PaperAttachment.self, Note.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let provider = LLMProviderProfile(
            name: "Local Test",
            baseURL: "http://127.0.0.1:18000/v1",
            apiKeyRef: "research-agent-tests-\(UUID().uuidString)",
            testModel: "agent",
            isEnabled: true
        )
        let model = LLMModelProfile(providerID: provider.id, name: "Agent", modelName: "agent", isEnabled: true)
        let settings = AppSettings()
        container.mainContext.insert(provider)
        container.mainContext.insert(model)
        container.mainContext.insert(settings)
        try container.mainContext.save()
        userDefaults.set(model.id.uuidString, forKey: ResearchAgentPreferences.modelProfileIDKey)
        return (container, settings)
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        _ condition: @MainActor () async -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !(await condition()) {
            guard clock.now < deadline else {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

/// Citation chips are text attachments; copying or following up on a selection must carry
/// their labels, not U+FFFC.
@MainActor
final class ResearchAgentCitationChipSelectionTests: XCTestCase {
    func testCopyAndFollowUpWriteChipsAsLabels() async throws {
        let citation = PaperCitation(paperID: UUID(), pageIndex: 46, quotePrefix: "a")
        let markdown = ResearchAgentCitationChips.render(
            "右移的词 " + PaperCitation.inlineMarkdown(label: "Raschka, p. 47", citation: citation) + "。"
        ).markdown
        var received: [String] = []
        let listener = ReadPaperMarkdownMenuListener { _, text in received.append(text) }
        let menu = TextContextMenu(menuGroups: [
            TextContextMenuGroup(title: nil, image: nil, displayInline: true, items: [TextContextMenuItem(id: "follow", title: "Follow")])
        ])
        let host = NSHostingView(rootView: ReadPaperMarkdownView(markdown: markdown, textContextMenu: menu, listener: listener)
            .frame(width: 420, alignment: .topLeading))
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }

        var textView: NSTextView?
        for _ in 0..<40 where textView?.textStorage?.length ?? 0 == 0 {
            try await Task.sleep(for: .milliseconds(100))
            textView = Self.firstTextView(in: host)
        }
        let view = try XCTUnwrap(textView)
        view.setSelectedRange(NSRange(location: 0, length: view.textStorage!.length))

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("ReadPaperTests.citationChips"))
        pasteboard.clearContents()
        XCTAssertTrue(view.writeSelection(to: pasteboard, type: .string))
        XCTAssertEqual(pasteboard.string(forType: .string), "右移的词 (Raschka, p. 47)。")

        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: view.convert(NSPoint(x: 10, y: 8), to: nil), modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let item = try XCTUnwrap(view.menu(for: event)?.items.first { $0.title == "Follow" })
        NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item)
        for _ in 0..<20 where received.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(received, ["右移的词 (Raschka, p. 47)。"])
    }

    private static func firstTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        for subview in view.subviews {
            if let found = firstTextView(in: subview) { return found }
        }
        return nil
    }
}
