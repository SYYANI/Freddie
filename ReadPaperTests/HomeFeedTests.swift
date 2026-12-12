import CoreGraphics
import Foundation
import XCTest
#if os(iOS)
@testable import ReadPaperiPad
#else
import AppKit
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

    func testReadingColumnsKeepRoomForText() {
        XCTAssertFalse(ReadingColumns.hidesLibrary(window: 1040, reading: false, bilingual: false))
        XCTAssertTrue(ReadingColumns.hidesLibrary(window: 1040, reading: true, bilingual: false))
        XCTAssertFalse(ReadingColumns.hidesLibrary(window: 1220, reading: true, bilingual: false))
        XCTAssertTrue(ReadingColumns.hidesLibrary(window: 1600, reading: true, bilingual: true))
        XCTAssertEqual(ReadingColumns.inspectorLimit(window: 1040, sidebar: 240), 280)
        XCTAssertEqual(ReadingColumns.inspectorLimit(window: 1220, sidebar: 340), 360)
        XCTAssertEqual(ReadingColumns.inspectorLimit(window: 1600, sidebar: 0), 640)
    }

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
        XCTAssertEqual(combined.matchedCitations[synthesisWriting.id], attentionPaper.title)

        let matches = HomeFeedBuilder.search(query: "attention", papers: [attentionPaper], writings: [synthesisWriting])
        XCTAssertEqual(matches.index(afterMoving: 1, from: 0), 1)
        XCTAssertEqual(matches.index(afterMoving: 1, from: 1), 1)
        XCTAssertEqual(matches.index(afterMoving: -1, from: 1), 0)
        XCTAssertEqual(combined.index(afterMoving: 0, from: 5), 0)
        XCTAssertTrue(HomeFeedBuilder.paperMatcher("frechet heusel")(fidPaper))
        XCTAssertFalse(HomeFeedBuilder.paperMatcher("frechet heusel")(attentionPaper))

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

    // MARK: - Reading Hand, Resume Snippets, and Thumbnails

    func testContinueReadingRespectsOpenedAtAndComputesProgressAndContinuation() {
        let olderPaper = Paper(title: "Older State Reopened")
        let newerPaper = Paper(title: "Newer State")
        let latexPaper = Paper(title: "LaTeX Partial")

        let states = [
            ReadingState(
                paperID: olderPaper.id,
                readerMode: .pdf,
                pageIndex: 2,
                modifiedAt: Date(timeIntervalSince1970: 100)
            ),
            ReadingState(
                paperID: newerPaper.id,
                readerMode: .html,
                pageIndex: 0,
                scrollRatio: 0.45,
                modifiedAt: Date(timeIntervalSince1970: 400)
            ),
            ReadingState(
                paperID: latexPaper.id,
                readerMode: .bilingualPDF,
                pageIndex: 1,
                modifiedAt: Date(timeIntervalSince1970: 300)
            )
        ]

        let attachments = [
            PaperAttachment(
                paperID: olderPaper.id,
                kind: .translatedPDF,
                source: .babeldoc,
                filename: "translated.pdf",
                filePath: "translations/translated.pdf",
                translatedLastPage: 5
            ),
            PaperAttachment(
                paperID: latexPaper.id,
                kind: .translatedPDF,
                source: .latexTrans,
                filename: "latex.pdf",
                filePath: "translations/latex.pdf",
                translatedLastPage: 5
            )
        ]

        let items = HomeFeedBuilder.continueReading(
            papers: [olderPaper, newerPaper, latexPaper],
            readingStates: states,
            attachments: attachments,
            htmlTranslatedPaperIDs: [newerPaper.id],
            lastOpenedPaperID: nil,
            openedAt: [olderPaper.id: Date(timeIntervalSince1970: 900)],
            limit: HomeFeedBuilder.handLimit
        )

        XCTAssertEqual(items.map(\.id), [olderPaper.id, newerPaper.id, latexPaper.id])
        XCTAssertEqual(items[0].lastReadAt, Date(timeIntervalSince1970: 900))
        XCTAssertEqual(items[0].readFraction(pageCount: 10) ?? -1, 0.3, accuracy: 0.001)
        XCTAssertEqual(items[0].translatedFraction(pageCount: 10) ?? -1, 0.5, accuracy: 0.001)
        XCTAssertTrue(items[0].canContinueTranslation(pageCount: 10))
        XCTAssertFalse(items[0].canContinueTranslation(pageCount: 5))

        XCTAssertEqual(items[1].readFraction(pageCount: nil) ?? -1, 0.45, accuracy: 0.001)
        XCTAssertEqual(items[1].translatedFraction(pageCount: nil) ?? -1, 1.0, accuracy: 0.001)

        XCTAssertFalse(items[2].canContinueTranslation(pageCount: 10))
    }

    @MainActor
    func testReadingResumeStoreExtractsCleanSentenceStartAndCapsSavedEntries() throws {
        let suiteName = "ReadPaperTests.Resume.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let cutFocus = ReadingFocus(
            paperID: UUID(),
            text: "on AdamW, where weight decay is decoupled. Next we evaluate scaling behavior across model sizes from 125M to 13B parameters."
        )
        XCTAssertEqual(
            ReadingResumeStore.snippet(from: cutFocus),
            "Next we evaluate scaling behavior across model sizes from 125M to 13B parameters."
        )
        XCTAssertEqual(ReadingResumeStore.fromSentenceStart("on AdamW alone."), "…on AdamW alone.")

        let store = ReadingResumeStore(defaults: defaults)
        var paperIDs: [UUID] = []
        for index in 0..<(ReadingResumeStore.entryLimit + 4) {
            let id = UUID()
            paperIDs.append(id)
            store.note(
                ReadingFocus(paperID: id, text: "Paragraph number \(index) of a paper read on the train with enough characters."),
                now: Date(timeIntervalSince1970: TimeInterval(index))
            )
        }
        XCTAssertNil(defaults.data(forKey: ReadingResumeStore.userDefaultsKey))

        store.flush()
        let reloaded = ReadingResumeStore(defaults: defaults)
        XCTAssertNil(reloaded.text(for: paperIDs[0]))
        XCTAssertEqual(
            reloaded.text(for: paperIDs.last!),
            "Paragraph number \(ReadingResumeStore.entryLimit + 3) of a paper read on the train with enough characters."
        )

        let reopenedDate = Date(timeIntervalSince1970: 10_000)
        reloaded.noteOpened(paperIDs.last!, now: reopenedDate)
        XCTAssertEqual(reloaded.openedAt[paperIDs.last!], reopenedDate)
        XCTAssertNotNil(reloaded.text(for: paperIDs.last!))
    }

    func testCardHandPlacementFansSymmetricallyAndHitTestsTurnedCards() {
        func place(_ index: Int, selected: Bool = false, hovered: Bool = false) -> CardHandPlacement {
            CardHandPlacement.placement(
                index: index,
                count: 5,
                spacing: 40,
                degreesPerCard: 8,
                arc: 7,
                lift: 30,
                hoverLift: 12,
                isSelected: selected,
                isHovered: hovered
            )
        }
        XCTAssertEqual(place(2).rotationDegrees, 0)
        XCTAssertEqual(place(0).rotationDegrees, -place(4).rotationDegrees)
        XCTAssertEqual(place(0).offset.width, -80)
        XCTAssertEqual(place(0).offset.height, place(4).offset.height)
        XCTAssertLessThan(place(1).zIndex, place(3).zIndex)
        XCTAssertEqual(place(1, selected: true).offset.height, place(1).offset.height - 30)
        XCTAssertGreaterThan(place(1, selected: true).zIndex, place(4, hovered: true).zIndex)

        let card = CGSize(width: 100, height: 140)
        let hand = CGSize(width: 300, height: 200)
        let anchor = CGPoint(x: 0.5, y: 1.3)
        let upright = CardHandPlacement(rotationDegrees: 0, offset: CGSize(width: 40, height: -10), zIndex: 0)
        XCTAssertTrue(upright.contains(CGPoint(x: 145, y: 25), cardSize: card, in: hand, rotationDegrees: 0, anchor: anchor))
        XCTAssertFalse(upright.contains(CGPoint(x: 135, y: 25), cardSize: card, in: hand, rotationDegrees: 0, anchor: anchor))

        let pivot = CGPoint(x: 150, y: 30 + 1.3 * 140)
        let angle = 15.0 * .pi / 180
        let dx = Double(195 - pivot.x)
        let dy = Double(35 - pivot.y)
        let turnedTopRight = CGPoint(
            x: CGFloat(dx * cos(angle) - dy * sin(angle)) + pivot.x,
            y: CGFloat(dx * sin(angle) + dy * cos(angle)) + pivot.y
        )
        let rotated = CardHandPlacement(rotationDegrees: 15, offset: .zero, zIndex: 0)
        XCTAssertGreaterThan(turnedTopRight.x, 200)
        XCTAssertTrue(rotated.contains(turnedTopRight, cardSize: card, in: hand, rotationDegrees: 15, anchor: anchor))
        XCTAssertFalse(rotated.contains(CGPoint(x: 102, y: 33), cardSize: card, in: hand, rotationDegrees: 15, anchor: anchor))
    }

    func testHomePDFThumbnailRendersPageAndCountsPages() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("HomePDFThumbnail-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        for _ in 0..<3 {
            context.beginPDFPage(nil)
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 50, y: 700, width: 300, height: 20))
            context.endPDFPage()
        }
        context.closePDF()

        XCTAssertEqual(HomePDFThumbnail.pageCount(of: url), 3)
        let image = try XCTUnwrap(HomePDFThumbnail.thumbnail(of: url, pageIndex: 7, width: 220))
        XCTAssertEqual(image.width, 220)
        XCTAssertEqual(image.height, 285)
        XCTAssertNil(HomePDFThumbnail.thumbnail(of: url.deletingLastPathComponent().appendingPathComponent("missing.pdf"), pageIndex: 0, width: 220))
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

// MARK: - HomeImportModel

@MainActor
final class HomeImportModelTests: XCTestCase {
    private struct ImportFailure: LocalizedError {
        var errorDescription: String? { "Server unavailable" }
    }

    /// An import whose result the test hands over when it is ready.
    @MainActor
    private final class PendingImport {
        private var continuation: CheckedContinuation<Paper, Error>?
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func operation() async throws -> Paper {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    self.continuation = continuation
                    waiters.forEach { $0.resume() }
                    waiters = []
                }
            } onCancel: {
                Task { @MainActor in self.resume(with: .failure(CancellationError())) }
            }
        }

        func waitUntilStarted() async {
            if continuation != nil { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func resume(with result: sending Result<Paper, Error>) {
            continuation?.resume(with: result)
            continuation = nil
        }
    }

    private func waitUntilFinished(_ model: HomeImportModel) async {
        for _ in 0..<200 where model.isImporting {
            await Task.yield()
        }
        XCTAssertFalse(model.isImporting)
    }

    func testImportKeepsRunningAfterHomeDisappearsAndShowsNoticeInsteadOfSwitching() async {
        let model = HomeImportModel()
        let pending = PendingImport()
        var openedPaperIDs: [UUID] = []
        let paper = Paper(title: "Attention Is All You Need")

        model.homeDidAppear()
        model.start(onOpenPaper: { openedPaperIDs.append($0) }, operation: { try await pending.operation() })
        await pending.waitUntilStarted()
        model.homeDidDisappear()
        XCTAssertTrue(model.isImporting)

        pending.resume(with: .success(paper))
        await waitUntilFinished(model)

        XCTAssertEqual(openedPaperIDs, [])
        XCTAssertEqual(model.notice, .added(paperID: paper.id, title: "Attention Is All You Need"))

        model.homeDidAppear()
        XCTAssertNil(model.notice)
    }

    func testImportFinishedOnHomeOpensThePaper() async {
        let model = HomeImportModel()
        let pending = PendingImport()
        var openedPaperIDs: [UUID] = []
        let paper = Paper(title: "Paper")

        model.homeDidAppear()
        model.start(onOpenPaper: { openedPaperIDs.append($0) }, operation: { try await pending.operation() })
        await pending.waitUntilStarted()
        pending.resume(with: .success(paper))
        await waitUntilFinished(model)

        XCTAssertEqual(openedPaperIDs, [paper.id])
        XCTAssertNil(model.notice)
    }

    func testFailureAwayFromHomeShowsNoticeAndClosingItClearsHomeError() async {
        let model = HomeImportModel()
        let pending = PendingImport()

        model.homeDidAppear()
        model.start(onOpenPaper: { _ in XCTFail("Nothing should open") }, operation: { try await pending.operation() })
        await pending.waitUntilStarted()
        model.homeDidDisappear()
        pending.resume(with: .failure(ImportFailure()))
        await waitUntilFinished(model)

        XCTAssertEqual(model.notice, .failed(message: "Server unavailable"))
        XCTAssertEqual(model.errorMessage, "Server unavailable")

        model.dismissNotice()
        XCTAssertNil(model.notice)
        XCTAssertNil(model.errorMessage)
    }

    func testFailureNoticeMovesToHomeWhenHomeReturns() async {
        let model = HomeImportModel()
        let pending = PendingImport()

        model.start(onOpenPaper: { _ in }, operation: { try await pending.operation() })
        await pending.waitUntilStarted()
        pending.resume(with: .failure(ImportFailure()))
        await waitUntilFinished(model)
        XCTAssertNotNil(model.notice)

        model.homeDidAppear()
        XCTAssertNil(model.notice)
        XCTAssertEqual(model.errorMessage, "Server unavailable")
    }

    func testCancelStopsImportWithoutNoticeOrError() async {
        let model = HomeImportModel()
        let pending = PendingImport()

        model.homeDidAppear()
        model.start(onOpenPaper: { _ in XCTFail("Nothing should open") }, operation: { try await pending.operation() })
        await pending.waitUntilStarted()
        model.homeDidDisappear()
        model.cancel()
        await waitUntilFinished(model)

        XCTAssertNil(model.notice)
        XCTAssertNil(model.errorMessage)
    }

    func testAddedNoticeDismissesItself() async throws {
        let model = HomeImportModel(addedNoticeDuration: .milliseconds(20))
        let pending = PendingImport()

        model.start(onOpenPaper: { _ in }, operation: { try await pending.operation() })
        await pending.waitUntilStarted()
        pending.resume(with: .success(Paper(title: "Paper")))
        await waitUntilFinished(model)
        XCTAssertNotNil(model.notice)

        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(model.notice)
    }

    // MARK: - Home Aggregated Echoes

    func testWritingEchoQueryTextExtractsTrailingParagraphAndStripsLinksAndFences() {
        let markdown = """
        # Long Context Notes

        PagedAttention partitions KV cache blocks into virtual memory pages for efficient serving.

        ```python
        block_table = allocate_blocks()
        ```

        See [Kwon et al., 2023](readpaper://paper/11111111-1111-1111-1111-111111111111 "KV cache") for details.
        """

        let query = HomeFeedBuilder.writingEchoQueryText(from: markdown)
        XCTAssertNotNil(query)
        XCTAssertTrue(query?.contains("PagedAttention partitions KV cache blocks") == true)
        XCTAssertTrue(query?.contains("See [Kwon et al., 2023] for details.") == true)
        XCTAssertFalse(query?.contains("readpaper://") == true)
        XCTAssertFalse(query?.contains("allocate_blocks") == true)

        XCTAssertNil(HomeFeedBuilder.writingEchoQueryText(from: "# Short"))
    }

    func testAggregateHomeEchoesCombinesPapersAndWritingsAndFiltersSamePaperAndQuotedPassages() {
        let activePaperID = UUID()
        let otherPaperA = UUID()
        let otherPaperB = UUID()
        let writingID = UUID()

        let samePaperEvent = LearningEvent(
            id: "evt-same-paper",
            subject: "note:same",
            paperID: activePaperID,
            kind: .note,
            occurredAt: Date(timeIntervalSince1970: 1_000),
            isBackfilled: false,
            pageIndex: 1,
            quote: "Scaled dot-product softmax saturation vanishes gradients when dimension grows.",
            text: "Same paper note should stay in reader echoes, not home echoes."
        )
        let crossPaperEvent = LearningEvent(
            id: "evt-cross-paper",
            subject: "note:cross",
            paperID: otherPaperA,
            kind: .note,
            occurredAt: Date(timeIntervalSince1970: 2_000),
            isBackfilled: false,
            pageIndex: 6,
            quote: "Scaled dot-product softmax saturation causes vanishing gradients at large dimensions.",
            text: "Dividing by sqrt(dk) prevents softmax saturation and vanishing gradients."
        )
        let alreadyQuotedEvent = LearningEvent(
            id: "evt-quoted-in-writing",
            subject: "hl:quoted",
            paperID: otherPaperB,
            kind: .highlight,
            occurredAt: Date(timeIntervalSince1970: 2_500),
            isBackfilled: false,
            pageIndex: 3,
            quote: "PagedAttention partitions each sequence KV cache into fixed-size virtual blocks."
        )
        let writingEchoEvent = LearningEvent(
            id: "evt-writing-match",
            subject: "q:kvcache",
            paperID: otherPaperB,
            kind: .question,
            occurredAt: Date(timeIntervalSince1970: 3_000),
            isBackfilled: false,
            pageIndex: 4,
            quote: "Non-contiguous KV cache blocks are fetched directly by the custom attention kernel.",
            text: "Why does the attention kernel avoid copying non-contiguous KV cache blocks?"
        )

        let index = LearningEchoIndex(
            events: [samePaperEvent, crossPaperEvent, alreadyQuotedEvent, writingEchoEvent],
            records: []
        )

        let writingFullText = """
        # Serving Notes

        > PagedAttention partitions each sequence KV cache into fixed-size virtual blocks.

        Custom attention kernels fetch non-contiguous KV cache blocks directly without copying memory.
        """

        let sources: [HomeEchoSource] = [
            HomeEchoSource(
                kind: .paper(id: activePaperID, title: "Attention Is All You Need", pageIndex: 3),
                queryText: "For large values of dk, scaled dot-product pushes softmax saturation into regions with vanishing gradients.",
                dismissalContext: LearningEchoModel.readingContext(activePaperID)
            ),
            HomeEchoSource(
                kind: .writing(id: writingID, title: "Serving Notes", fullText: writingFullText),
                queryText: "Custom attention kernels fetch non-contiguous KV cache blocks directly without copying memory.",
                dismissalContext: LearningEchoModel.writingContext(writingID)
            )
        ]

        let results = HomeFeedBuilder.aggregateHomeEchoes(
            from: sources,
            index: index,
            openedSubjects: [crossPaperEvent.subject]
        )

        XCTAssertEqual(results.map(\.id), [writingEchoEvent.subject, crossPaperEvent.subject])
        XCTAssertEqual(results.first?.anchor, .writing(id: writingID, title: "Serving Notes"))
        XCTAssertEqual(results.last?.anchor, .paper(id: activePaperID, title: "Attention Is All You Need"))

        let filtered = HomeFeedBuilder.aggregateHomeEchoes(
            from: sources,
            index: index,
            dismissedByContext: [LearningEchoModel.writingContext(writingID): [writingEchoEvent.subject]]
        )
        XCTAssertEqual(filtered.map(\.id), [crossPaperEvent.subject])
    }

    func testAggregateHomeEchoesCapsPerAnchorAndTotalLimit() {
        let activePaperA = UUID()
        let activePaperB = UUID()
        let sourcePaper1 = UUID()
        let sourcePaper2 = UUID()
        let sourcePaper3 = UUID()
        let sourcePaper4 = UUID()

        let events = [
            LearningEvent(
                id: "e1",
                subject: "s1",
                paperID: sourcePaper1,
                kind: .note,
                occurredAt: Date(timeIntervalSince1970: 1_000),
                isBackfilled: false,
                pageIndex: 1,
                quote: "Rotary position embedding applies orthogonal rotation matrices to query vectors.",
                text: "Orthogonal rotation matrices preserve relative inner product."
            ),
            LearningEvent(
                id: "e2",
                subject: "s2",
                paperID: sourcePaper2,
                kind: .note,
                occurredAt: Date(timeIntervalSince1970: 2_000),
                isBackfilled: false,
                pageIndex: 2,
                quote: "Rotary position embedding uses orthogonal rotation matrices for relative token shifts.",
                text: "Rotation matrices keep relative position invariance."
            ),
            LearningEvent(
                id: "e3",
                subject: "s3",
                paperID: sourcePaper3,
                kind: .note,
                occurredAt: Date(timeIntervalSince1970: 3_000),
                isBackfilled: false,
                pageIndex: 3,
                quote: "Orthogonal rotation matrices in rotary position embedding help extrapolation.",
                text: "Rotary position embedding extrapolation with rotation matrices."
            ),
            LearningEvent(
                id: "e4",
                subject: "s4",
                paperID: sourcePaper4,
                kind: .note,
                occurredAt: Date(timeIntervalSince1970: 4_000),
                isBackfilled: false,
                pageIndex: 4,
                quote: "Speculative decoding verifies draft tokens in parallel using the target verifier.",
                text: "Draft tokens verified in parallel accelerate speculative decoding."
            )
        ]

        let index = LearningEchoIndex(events: events, records: [])
        let sources: [HomeEchoSource] = [
            HomeEchoSource(
                kind: .paper(id: activePaperA, title: "RoFormer", pageIndex: 0),
                queryText: "Rotary position embedding encodes relative token shifts via orthogonal rotation matrices on query vectors.",
                dismissalContext: LearningEchoModel.readingContext(activePaperA)
            ),
            HomeEchoSource(
                kind: .paper(id: activePaperB, title: "Speculative Decoding", pageIndex: 0),
                queryText: "Speculative decoding verifies draft tokens in parallel with the target verifier.",
                dismissalContext: LearningEchoModel.readingContext(activePaperB)
            )
        ]

        let results = HomeFeedBuilder.aggregateHomeEchoes(
            from: sources,
            index: index,
            limit: 3,
            perAnchorLimit: 2
        )

        XCTAssertEqual(results.count, 3)
        let paperACount = results.filter { $0.anchor == .paper(id: activePaperA, title: "RoFormer") }.count
        let paperBCount = results.filter { $0.anchor == .paper(id: activePaperB, title: "Speculative Decoding") }.count
        XCTAssertEqual(paperACount, 2)
        XCTAssertEqual(paperBCount, 1)
    }

    func testLearningEchoModelHomeEchoesRespectsDismissal() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HomeEchoModelTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let activePaperID = UUID()
        let pastPaperID = UUID()
        let event = LearningEvent(
            id: "evt-model-1",
            subject: "note:model-1",
            paperID: pastPaperID,
            kind: .note,
            occurredAt: Date(timeIntervalSince1970: 5_000),
            isBackfilled: false,
            pageIndex: 2,
            quote: "Sparse mixture of experts routes each token to top-k specialized feedforward networks.",
            text: "Load balancing auxiliary loss prevents router collapse in sparse mixture of experts."
        )

        let model = LearningEchoModel(
            load: { ([], [event]) },
            revision: { 1 },
            similarity: nil,
            dismissals: LearningEchoDismissalStore(rootDirectory: tempDir),
            delay: .zero
        )

        let source = HomeEchoSource(
            kind: .paper(id: activePaperID, title: "DeepSeek-V3", pageIndex: 1),
            queryText: "Sparse mixture of experts uses auxiliary loss to prevent router collapse when routing each token.",
            dismissalContext: LearningEchoModel.readingContext(activePaperID)
        )

        let initial = await model.homeEchoes(for: [source])
        XCTAssertEqual(initial.map(\.id), [event.subject])

        let first = try XCTUnwrap(initial.first)
        await model.dismiss(first.echo, context: first.dismissalContext)

        let afterDismiss = await model.homeEchoes(for: [source])
        XCTAssertTrue(afterDismiss.isEmpty)
    }

    #if os(macOS)
    func testHomeOmnibarRefusesUnsolicitedInitialFocusAndAcceptsExplicitFocus() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 120),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        var isFocused = false
        let textField = HomeOmnibarAppKitTextField(frame: NSRect(x: 24, y: 40, width: 520, height: 28))
        textField.isEditable = true
        textField.isSelectable = true
        textField.onFocusChange = { isFocused = $0 }
        window.contentView?.addSubview(textField)

        // AppKit's automatic initial focus / key-view pass must leave the window as first responder
        // and never install the field editor or light up the omnibar focus ring on open.
        window.recalculateKeyViewLoop()
        window.selectNextKeyView(nil)
        _ = window.makeFirstResponder(textField)
        XCTAssertTrue(window.firstResponder === window)
        XCTAssertNil(textField.currentEditor())
        XCTAssertFalse(isFocused)

        // Explicit user/programmatic focus request focuses the omnibar normally.
        textField.focusProgrammatically()
        XCTAssertNotNil(textField.currentEditor())
        XCTAssertTrue(window.firstResponder === textField.currentEditor())
        XCTAssertTrue(isFocused)
    }
    #endif
}
