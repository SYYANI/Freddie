import Foundation
import XCTest
#if os(iOS)
@testable import ReadPaperiPad
#else
@testable import ReadPaper
#endif

final class HomeFeedTests: XCTestCase {
    // MARK: - HomeInputIntent

    func testClassifyEmptyAndWhitespaceReturnsEmpty() {
        XCTAssertEqual(HomeInputIntent.classify(""), .empty)
        XCTAssertEqual(HomeInputIntent.classify("   \n\t "), .empty)
    }

    func testClassifyArxivIdentifiersAndURLs() {
        XCTAssertEqual(
            HomeInputIntent.classify("2303.08774"),
            .arxiv(ArxivIdentifier(baseID: "2303.08774", version: nil), rawInput: "2303.08774")
        )
        XCTAssertEqual(
            HomeInputIntent.classify("  2303.08774v2 \n"),
            .arxiv(ArxivIdentifier(baseID: "2303.08774", version: "v2"), rawInput: "2303.08774v2")
        )
        XCTAssertEqual(
            HomeInputIntent.classify("arXiv:2303.08774"),
            .arxiv(ArxivIdentifier(baseID: "2303.08774", version: nil), rawInput: "arXiv:2303.08774")
        )
        XCTAssertEqual(
            HomeInputIntent.classify("cs/0601001"),
            .arxiv(ArxivIdentifier(baseID: "cs/0601001", version: nil), rawInput: "cs/0601001")
        )
        XCTAssertEqual(
            HomeInputIntent.classify("math.GT/0309136v2"),
            .arxiv(ArxivIdentifier(baseID: "math.GT/0309136", version: "v2"), rawInput: "math.GT/0309136v2")
        )
        XCTAssertEqual(
            HomeInputIntent.classify("https://arxiv.org/abs/2303.08774v1"),
            .arxiv(
                ArxivIdentifier(baseID: "2303.08774", version: "v1"),
                rawInput: "https://arxiv.org/abs/2303.08774v1"
            )
        )
        XCTAssertEqual(
            HomeInputIntent.classify("https://arxiv.org/pdf/2303.08774.pdf"),
            .arxiv(
                ArxivIdentifier(baseID: "2303.08774", version: nil),
                rawInput: "https://arxiv.org/pdf/2303.08774.pdf"
            )
        )
        XCTAssertEqual(
            HomeInputIntent.classify("https://ar5iv.labs.arxiv.org/html/2303.08774v2"),
            .arxiv(
                ArxivIdentifier(baseID: "2303.08774", version: "v2"),
                rawInput: "https://ar5iv.labs.arxiv.org/html/2303.08774v2"
            )
        )
    }

    func testClassifyExplicitWebPageURLs() throws {
        let articleURL = try XCTUnwrap(URL(string: "https://distill.pub/2021/multimodal-neurons/"))
        XCTAssertEqual(
            HomeInputIntent.classify("https://distill.pub/2021/multimodal-neurons/"),
            .webPage(articleURL, rawInput: "https://distill.pub/2021/multimodal-neurons/")
        )

        let fragmentNormalized = try XCTUnwrap(URL(string: "http://example.com/posts/1?lang=en"))
        XCTAssertEqual(
            HomeInputIntent.classify("  HTTP://example.com/posts/1?lang=en#section-2 "),
            .webPage(fragmentNormalized, rawInput: "HTTP://example.com/posts/1?lang=en#section-2")
        )

        let arxivListingURL = try XCTUnwrap(URL(string: "https://arxiv.org/list/cs.AI/recent"))
        XCTAssertEqual(
            HomeInputIntent.classify("https://arxiv.org/list/cs.AI/recent"),
            .webPage(arxivListingURL, rawInput: "https://arxiv.org/list/cs.AI/recent")
        )

        let spoofedArxivURL = try XCTUnwrap(URL(string: "https://not-arxiv.org/abs/2303.08774"))
        XCTAssertEqual(
            HomeInputIntent.classify("https://not-arxiv.org/abs/2303.08774"),
            .webPage(spoofedArxivURL, rawInput: "https://not-arxiv.org/abs/2303.08774")
        )
    }

    func testClassifyBareWordsFilenamesAndUnsupportedURLsAsSearch() {
        XCTAssertEqual(HomeInputIntent.classify("transformer"), .search("transformer"))
        XCTAssertEqual(HomeInputIntent.classify("attention.pdf"), .search("attention.pdf"))
        XCTAssertEqual(HomeInputIntent.classify("openai.com/index/gpt-4"), .search("openai.com/index/gpt-4"))
        XCTAssertEqual(HomeInputIntent.classify("10.1145/3292500.3330701"), .search("10.1145/3292500.3330701"))
        XCTAssertEqual(HomeInputIntent.classify("https://"), .search("https://"))
        XCTAssertEqual(HomeInputIntent.classify("ftp://example.com/paper.pdf"), .search("ftp://example.com/paper.pdf"))
    }

    // MARK: - Continue Reading

    func testContinueReadingUsesLatestReadingStateOrdersDescendingAndResolvesTranslations() {
        let olderPaper = Paper(title: "Older Read")
        let newerPaper = Paper(title: "Newer Read")
        let deletedPaperID = UUID()

        let states = [
            ReadingState(
                paperID: newerPaper.id,
                readerMode: .pdf,
                pageIndex: 1,
                modifiedAt: Date(timeIntervalSince1970: 100)
            ),
            ReadingState(
                paperID: newerPaper.id,
                readerMode: .bilingualPDF,
                pageIndex: 7,
                modifiedAt: Date(timeIntervalSince1970: 500)
            ),
            ReadingState(
                paperID: olderPaper.id,
                readerMode: .html,
                pageIndex: 0,
                modifiedAt: Date(timeIntervalSince1970: 300)
            ),
            ReadingState(
                paperID: deletedPaperID,
                readerMode: .pdf,
                pageIndex: 4,
                modifiedAt: Date(timeIntervalSince1970: 900)
            )
        ]

        let attachments = [
            PaperAttachment(
                paperID: newerPaper.id,
                kind: .translatedPDF,
                source: .babeldoc,
                filename: "partial.pdf",
                filePath: "translations/partial.pdf",
                translatedLastPage: 5,
                createdAt: Date(timeIntervalSince1970: 200)
            ),
            PaperAttachment(
                paperID: newerPaper.id,
                kind: .translatedPDF,
                source: .babeldoc,
                filename: "latest.pdf",
                filePath: "translations/latest.pdf",
                translatedLastPage: 12,
                createdAt: Date(timeIntervalSince1970: 400)
            )
        ]

        let items = HomeFeedBuilder.continueReading(
            papers: [olderPaper, newerPaper],
            readingStates: states,
            attachments: attachments,
            htmlTranslatedPaperIDs: [olderPaper.id],
            lastOpenedPaperID: nil,
            limit: 3
        )

        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].id, newerPaper.id)
        XCTAssertEqual(items[0].readerMode, .bilingualPDF)
        XCTAssertEqual(items[0].pageIndex, 7)
        XCTAssertEqual(items[0].hasTranslatedPDF, true)
        XCTAssertEqual(items[0].translatedLastPage, 12)
        XCTAssertEqual(items[0].hasHTMLTranslation, false)
        XCTAssertEqual(items[0].lastReadAt, Date(timeIntervalSince1970: 500))

        XCTAssertEqual(items[1].id, olderPaper.id)
        XCTAssertEqual(items[1].readerMode, .html)
        XCTAssertEqual(items[1].hasTranslatedPDF, false)
        XCTAssertNil(items[1].translatedLastPage)
        XCTAssertEqual(items[1].hasHTMLTranslation, true)
    }

    func testContinueReadingAppendsLastOpenedPaperWithInferredReaderModeWhenBelowLimit() {
        let htmlPaper = Paper(title: "HTML Paper", modifiedAt: Date(timeIntervalSince1970: 120))
        let translatedPaper = Paper(title: "Translated Paper", modifiedAt: Date(timeIntervalSince1970: 130))
        let pdfPaper = Paper(title: "PDF Paper", modifiedAt: Date(timeIntervalSince1970: 140))

        let attachments = [
            PaperAttachment(
                paperID: htmlPaper.id,
                kind: .html,
                source: .webPage,
                filename: "paper.html",
                filePath: "paper.html"
            ),
            PaperAttachment(
                paperID: translatedPaper.id,
                kind: .html,
                source: .arxivHTML,
                filename: "paper.html",
                filePath: "paper.html"
            ),
            PaperAttachment(
                paperID: translatedPaper.id,
                kind: .translatedPDF,
                source: .babeldoc,
                filename: "translated.pdf",
                filePath: "translations/translated.pdf",
                translatedLastPage: 9
            ),
            PaperAttachment(
                paperID: pdfPaper.id,
                kind: .pdf,
                source: .localImport,
                filename: "paper.pdf",
                filePath: "paper.pdf"
            )
        ]

        let htmlFallback = HomeFeedBuilder.continueReading(
            papers: [htmlPaper, translatedPaper, pdfPaper],
            readingStates: [],
            attachments: attachments,
            htmlTranslatedPaperIDs: [],
            lastOpenedPaperID: htmlPaper.id,
            limit: 3
        )
        XCTAssertEqual(htmlFallback.map(\.id), [htmlPaper.id])
        XCTAssertEqual(htmlFallback.first?.readerMode, .html)
        XCTAssertEqual(htmlFallback.first?.pageIndex, 0)
        XCTAssertEqual(htmlFallback.first?.lastReadAt, Date(timeIntervalSince1970: 120))

        let bilingualFallback = HomeFeedBuilder.continueReading(
            papers: [htmlPaper, translatedPaper, pdfPaper],
            readingStates: [],
            attachments: attachments,
            htmlTranslatedPaperIDs: [],
            lastOpenedPaperID: translatedPaper.id,
            limit: 3
        )
        XCTAssertEqual(bilingualFallback.first?.readerMode, .bilingualPDF)
        XCTAssertEqual(bilingualFallback.first?.translatedLastPage, 9)

        let pdfFallback = HomeFeedBuilder.continueReading(
            papers: [htmlPaper, translatedPaper, pdfPaper],
            readingStates: [],
            attachments: attachments,
            htmlTranslatedPaperIDs: [],
            lastOpenedPaperID: pdfPaper.id,
            limit: 3
        )
        XCTAssertEqual(pdfFallback.first?.readerMode, .pdf)

        // Does not duplicate lastOpenedPaperID if already present via ReadingState.
        let state = ReadingState(
            paperID: pdfPaper.id,
            readerMode: .pdf,
            pageIndex: 3,
            modifiedAt: Date(timeIntervalSince1970: 250)
        )
        let deduped = HomeFeedBuilder.continueReading(
            papers: [pdfPaper],
            readingStates: [state],
            attachments: attachments,
            htmlTranslatedPaperIDs: [],
            lastOpenedPaperID: pdfPaper.id,
            limit: 3
        )
        XCTAssertEqual(deduped.count, 1)
        XCTAssertEqual(deduped.first?.pageIndex, 3)
    }

    // MARK: - Recently Added

    func testRecentlyAddedExcludesGivenIDsSortsByCreatedAtDescendingAndInfersSourceKind() {
        let excludedPaper = Paper(title: "Already In Continue Reading", createdAt: Date(timeIntervalSince1970: 500))
        let arxivPaper = Paper(arxivID: "2303.08774", title: "arXiv Paper", createdAt: Date(timeIntervalSince1970: 400))
        let webPaper = Paper(title: "Web Article", createdAt: Date(timeIntervalSince1970: 300))
        let localPDFPaper = Paper(title: "Local PDF", createdAt: Date(timeIntervalSince1970: 200))
        let oldestPaper = Paper(title: "Oldest PDF", createdAt: Date(timeIntervalSince1970: 100))

        let attachments = [
            PaperAttachment(
                paperID: webPaper.id,
                kind: .html,
                source: .webPage,
                filename: "paper.html",
                filePath: "paper.html"
            ),
            PaperAttachment(
                paperID: localPDFPaper.id,
                kind: .pdf,
                source: .localImport,
                filename: "paper.pdf",
                filePath: "paper.pdf"
            )
        ]

        let items = HomeFeedBuilder.recentlyAdded(
            papers: [oldestPaper, localPDFPaper, excludedPaper, webPaper, arxivPaper],
            attachments: attachments,
            excluding: [excludedPaper.id],
            limit: 3
        )

        XCTAssertEqual(items.map(\.id), [arxivPaper.id, webPaper.id, localPDFPaper.id])
        XCTAssertEqual(items.map(\.sourceKind), [.arxiv, .webPage, .pdf])
    }

    // MARK: - Search

    func testSearchMatchesAllTokensAcrossPaperAndWritingFields() {
        let attentionPaper = Paper(
            arxivID: "1706.03762",
            doi: "10.5555/3295222.3295349",
            title: "Attention Is All You Need",
            authors: ["Ashish Vaswani", "Noam Shazeer"],
            tags: ["sequence-modeling", "classic"]
        )
        let fidPaper = Paper(
            arxivID: "1706.08500",
            title: "GANs Trained by a Two Time-Scale Update Rule Converge to a Local Nash Equilibrium (Fréchet)",
            authors: ["Martin Heusel"],
            tags: ["generative"]
        )

        let synthesisWriting = WritingMetadata(
            id: UUID(),
            title: "Transformer Architecture Notes",
            createdAt: Date(timeIntervalSince1970: 100),
            modifiedAt: Date(timeIntervalSince1970: 200),
            citedPaperIDs: [attentionPaper.id],
            wordCount: 420
        )
        let unrelatedWriting = WritingMetadata(
            id: UUID(),
            title: "Diffusion Reading Log",
            createdAt: Date(timeIntervalSince1970: 150),
            modifiedAt: Date(timeIntervalSince1970: 250),
            citedPaperIDs: [fidPaper.id],
            wordCount: 180
        )

        XCTAssertTrue(
            HomeFeedBuilder.search(query: "   ", papers: [attentionPaper], writings: [synthesisWriting]).isEmpty
        )

        // Multi-token match spanning author + title on paper, and cited paper title + writing title on writing.
        let combined = HomeFeedBuilder.search(
            query: "attention notes",
            papers: [attentionPaper, fidPaper],
            writings: [synthesisWriting, unrelatedWriting]
        )
        XCTAssertTrue(combined.papers.isEmpty)
        XCTAssertEqual(combined.writings, [synthesisWriting])

        let authorAndTag = HomeFeedBuilder.search(
            query: "vaswani classic",
            papers: [attentionPaper, fidPaper],
            writings: [synthesisWriting]
        )
        XCTAssertEqual(authorAndTag.papers.map(\.id), [attentionPaper.id])

        // Diacritic-insensitive match ("frechet" matches "Fréchet").
        let diacriticMatch = HomeFeedBuilder.search(
            query: "frechet heusel",
            papers: [attentionPaper, fidPaper],
            writings: [synthesisWriting, unrelatedWriting]
        )
        XCTAssertEqual(diacriticMatch.papers.map(\.id), [fidPaper.id])

        // DOI & arXiv ID lookup.
        let doiMatch = HomeFeedBuilder.search(
            query: "3295349 1706.03762",
            papers: [attentionPaper, fidPaper],
            writings: []
        )
        XCTAssertEqual(doiMatch.papers.map(\.id), [attentionPaper.id])
    }

    // MARK: - Writing Excerpt

    func testWritingExcerptDropsTitleSkipsCodeFencesStripsMarkdownAndTruncates() {
        XCTAssertNil(HomeFeedBuilder.writingExcerpt(from: ""))
        XCTAssertNil(HomeFeedBuilder.writingExcerpt(from: "# Only A Title\n\n```swift\nlet x = 1\n```\n"))

        let markdown = """
        # Attention Reading Notes

        ```python
        scores = q @ k.T
        ```

        ---

        > - Scaling dot products according to [Vaswani et al., 2017, p. 4](readpaper://paper/11111111-2222-3333-4444-555555555555?p=4 "We suspect that for large values") keeps **gradients** stable in [practice](https://example.com/post).
        """

        let fullExcerpt = HomeFeedBuilder.writingExcerpt(from: markdown, maxLength: 200)
        XCTAssertEqual(
            fullExcerpt,
            "Scaling dot products according to Vaswani et al., 2017, p. 4 keeps gradients stable in practice."
        )

        let truncated = try? XCTUnwrap(HomeFeedBuilder.writingExcerpt(from: markdown, maxLength: 48))
        XCTAssertNotNil(truncated)
        if let truncated {
            XCTAssertLessThanOrEqual(truncated.count, 48)
            XCTAssertTrue(truncated.hasSuffix("…"))
            XCTAssertTrue(truncated.hasPrefix("Scaling dot products"))
        }
    }

    // MARK: - Open Question Lookup & Setup Preference

    func testSetupNoticePreferenceKeyIsStable() {
        XCTAssertEqual(
            HomeSetupNoticePreference.dismissedUserDefaultsKey,
            "ReadPaper.Home.DidDismissTranslationSetupNotice"
        )
    }

    func testLoadLatestOpenQuestionFindsNewestUnresolvedQuestionWithoutSideEffects() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HomeFeedTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let papersDir = tempRoot.appendingPathComponent("papers", isDirectory: true)
        let eventsDir = tempRoot.appendingPathComponent("events", isDirectory: true)
        try FileManager.default.createDirectory(at: papersDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: eventsDir, withIntermediateDirectories: true)

        let missingFilesPaperID = UUID()
        let olderQuestionPaperID = UUID()
        let newerQuestionPaperID = UUID()
        let AttachmentA = UUID()
        let AttachmentB = UUID()

        // Paper 2: has a newer RESOLVED question and an older UNRESOLVED question.
        let olderEvent = LearningEvent(
            id: "assistant/a/0/h1",
            subject: "assistant/a/0",
            paperID: olderQuestionPaperID,
            kind: .question,
            occurredAt: Date(timeIntervalSince1970: 1_000),
            isBackfilled: false,
            attachmentID: AttachmentA,
            pageIndex: 4,
            quote: "Multi-head attention allows the model to jointly attend.",
            text: "Why project keys and queries separately?"
        )
        let olderRecord = PaperLearningRecord(
            paperID: olderQuestionPaperID,
            items: [
                LearningRecordItem(
                    id: "i1",
                    kind: .question,
                    title: "Why project keys and queries separately?",
                    detail: nil,
                    isResolved: false,
                    isResolvedByUser: false,
                    evidence: [olderEvent.id],
                    createdAt: Date(timeIntervalSince1970: 1_000),
                    updatedAt: Date(timeIntervalSince1970: 1_100)
                ),
                LearningRecordItem(
                    id: "i2",
                    kind: .question,
                    title: "Already settled question",
                    detail: nil,
                    isResolved: true,
                    isResolvedByUser: true,
                    evidence: [olderEvent.id],
                    createdAt: Date(timeIntervalSince1970: 1_200),
                    updatedAt: Date(timeIntervalSince1970: 5_000)
                )
            ]
        )
        try writeRecord(olderRecord, in: papersDir)
        try writeEvents([olderEvent], paperID: olderQuestionPaperID, in: eventsDir)

        // Paper 3: has a newer UNRESOLVED question whose evidence subject has a newer revision in JSONL.
        let initialRevision = LearningEvent(
            id: "note/n1/rev1",
            subject: "note/n1",
            paperID: newerQuestionPaperID,
            kind: .note,
            occurredAt: Date(timeIntervalSince1970: 2_000),
            isBackfilled: false,
            attachmentID: AttachmentB,
            pageIndex: 7,
            quote: "Initial quote text",
            text: "Does label smoothing hurt perplexity?"
        )
        let latestRevision = LearningEvent(
            id: "note/n1/rev2",
            subject: "note/n1",
            paperID: newerQuestionPaperID,
            kind: .note,
            occurredAt: Date(timeIntervalSince1970: 2_500),
            isBackfilled: false,
            attachmentID: AttachmentB,
            pageIndex: 8,
            quote: "Label smoothing hurts perplexity, as the model learns to be more unsure.",
            text: "Does label smoothing hurt calibration too?"
        )
        let newerRecord = PaperLearningRecord(
            paperID: newerQuestionPaperID,
            items: [
                LearningRecordItem(
                    id: "i3",
                    kind: .question,
                    title: "How does label smoothing trade off perplexity against accuracy?",
                    detail: nil,
                    isResolved: false,
                    isResolvedByUser: false,
                    evidence: [initialRevision.id],
                    createdAt: Date(timeIntervalSince1970: 2_000),
                    updatedAt: Date(timeIntervalSince1970: 3_000)
                )
            ]
        )
        try writeRecord(newerRecord, in: papersDir)
        try writeEvents([initialRevision, latestRevision], paperID: newerQuestionPaperID, in: eventsDir)

        let result = await HomeFeedBuilder.loadLatestOpenQuestion(
            for: [missingFilesPaperID, olderQuestionPaperID, newerQuestionPaperID],
            learningDirectoryURL: tempRoot
        )

        // Verify read-only lookup never created empty JSONL or JSON files for missingFilesPaperID.
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: eventsDir.appendingPathComponent("\(missingFilesPaperID.uuidString).jsonl").path
            )
        )
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: papersDir.appendingPathComponent("\(missingFilesPaperID.uuidString).json").path
            )
        )

        let openQuestion = try XCTUnwrap(result)
        XCTAssertEqual(openQuestion.id, "\(newerQuestionPaperID.uuidString):i3")
        XCTAssertEqual(openQuestion.paperID, newerQuestionPaperID)
        XCTAssertEqual(openQuestion.itemID, "i3")
        XCTAssertEqual(openQuestion.question, "How does label smoothing trade off perplexity against accuracy?")
        XCTAssertEqual(openQuestion.pageNumber, 9)
        XCTAssertEqual(openQuestion.citation, latestRevision.citation)
        XCTAssertEqual(
            openQuestion.quote,
            "Label smoothing hurts perplexity, as the model learns to be more unsure."
        )
        XCTAssertEqual(openQuestion.updatedAt, Date(timeIntervalSince1970: 3_000))
    }

    func testLoadLatestOpenQuestionSkipsDeletedEvidenceAndCapsCandidatePapersAtTen() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("HomeFeedTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let papersDir = tempRoot.appendingPathComponent("papers", isDirectory: true)
        let eventsDir = tempRoot.appendingPathComponent("events", isDirectory: true)
        try FileManager.default.createDirectory(at: papersDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: eventsDir, withIntermediateDirectories: true)

        let deletedEvidencePaperID = UUID()
        let deletedEvent = LearningEvent(
            id: "note/del/1",
            subject: "note/del",
            paperID: deletedEvidencePaperID,
            kind: .note,
            occurredAt: Date(timeIntervalSince1970: 1_000),
            isBackfilled: false,
            pageIndex: 1,
            quote: "Deleted passage",
            text: "Deleted question?"
        )
        let deletedRecord = PaperLearningRecord(
            paperID: deletedEvidencePaperID,
            items: [
                LearningRecordItem(
                    id: "i1",
                    kind: .question,
                    title: "Question backed by deleted event",
                    detail: nil,
                    isResolved: false,
                    isResolvedByUser: false,
                    evidence: [deletedEvent.id],
                    createdAt: Date(timeIntervalSince1970: 1_000),
                    updatedAt: Date(timeIntervalSince1970: 9_000)
                )
            ]
        )
        try writeRecord(deletedRecord, in: papersDir)
        try writeEvents(
            [deletedEvent],
            deletedSubjects: [deletedEvent.subject],
            paperID: deletedEvidencePaperID,
            in: eventsDir
        )

        let eleventhPaperID = UUID()
        let eleventhEvent = LearningEvent(
            id: "note/eleventh/1",
            subject: "note/eleventh",
            paperID: eleventhPaperID,
            kind: .note,
            occurredAt: Date(timeIntervalSince1970: 2_000),
            isBackfilled: false,
            pageIndex: 0,
            quote: "Page 1 quote",
            text: "Question on eleventh paper?"
        )
        let eleventhRecord = PaperLearningRecord(
            paperID: eleventhPaperID,
            items: [
                LearningRecordItem(
                    id: "i1",
                    kind: .question,
                    title: "Question on eleventh paper?",
                    detail: nil,
                    isResolved: false,
                    isResolvedByUser: false,
                    evidence: [eleventhEvent.id],
                    createdAt: Date(timeIntervalSince1970: 2_000),
                    updatedAt: Date(timeIntervalSince1970: 8_000)
                )
            ]
        )
        try writeRecord(eleventhRecord, in: papersDir)
        try writeEvents([eleventhEvent], paperID: eleventhPaperID, in: eventsDir)

        var candidateIDs = [deletedEvidencePaperID]
        candidateIDs.append(contentsOf: (0..<9).map { _ in UUID() })
        candidateIDs.append(eleventhPaperID)

        let cappedResult = await HomeFeedBuilder.loadLatestOpenQuestion(
            for: candidateIDs,
            learningDirectoryURL: tempRoot
        )
        XCTAssertNil(cappedResult)

        let includedResult = await HomeFeedBuilder.loadLatestOpenQuestion(
            for: [eleventhPaperID],
            learningDirectoryURL: tempRoot
        )
        XCTAssertEqual(includedResult?.paperID, eleventhPaperID)
        XCTAssertEqual(includedResult?.pageNumber, 1)
    }

    // MARK: - Helpers

    private func writeRecord(_ record: PaperLearningRecord, in directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(record)
        try data.write(
            to: directory.appendingPathComponent("\(record.paperID.uuidString).json"),
            options: .atomic
        )
    }

    private func writeEvents(
        _ events: [LearningEvent],
        deletedSubjects: [String] = [],
        paperID: UUID,
        in directory: URL
    ) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var lines = Data()
        for event in events {
            lines.append(try encoder.encode(event))
            lines.append(0x0A)
        }
        if !deletedSubjects.isEmpty {
            struct DeletionPayload: Encodable {
                var deletedSubjects: [String]
                var deletedAt: Date
            }
            let payload = DeletionPayload(
                deletedSubjects: deletedSubjects,
                deletedAt: Date(timeIntervalSince1970: 10_000)
            )
            lines.append(try encoder.encode(payload))
            lines.append(0x0A)
        }
        try lines.write(
            to: directory.appendingPathComponent("\(paperID.uuidString).jsonl"),
            options: .atomic
        )
    }
}
