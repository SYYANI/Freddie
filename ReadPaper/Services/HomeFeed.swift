import CoreGraphics
import Foundation

enum HomeInputIntent: Equatable, Sendable {
    case empty
    case arxiv(ArxivIdentifier, rawInput: String)
    case webPage(URL, rawInput: String)
    case search(String)

    static func classify(_ input: String) -> HomeInputIntent {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .empty
        }

        if !trimmed.contains("://"),
           let identifier = try? ArxivClient.normalizeIdentifier(trimmed) {
            return .arxiv(identifier, rawInput: trimmed)
        }

        if let url = explicitWebURL(from: trimmed),
           let host = url.host?.lowercased() {
            if (host == "arxiv.org" || host.hasSuffix(".arxiv.org")),
               let identifier = try? ArxivClient.normalizeIdentifier(trimmed) {
                return .arxiv(identifier, rawInput: trimmed)
            }
            return .webPage(url, rawInput: trimmed)
        }

        return .search(trimmed)
    }

    /// Detects whether a search-classified omnibar input reads as a natural-language
    /// research question for the Agent rather than a bare title/keyword filter.
    static func looksLikeAgentQuestion(_ rawQuery: String) -> Bool {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return false }
        if trimmed.contains("?") || trimmed.contains("？") {
            return true
        }
        let lower = trimmed.lowercased()
        let questionCueTerms = [
            "如何", "怎么", "为什么", "为何", "哪些", "哪篇", "区别", "对比", "比较", "总结", "关系", "冲突", "假设", "反例",
            "how ", "why ", "what ", "which ", "compare ", "difference ", "summarize ", "across ", "papers "
        ]
        return questionCueTerms.contains(where: { lower.contains($0) })
    }

    /// Whether pressing Return in the omnibar should start an Agent run (a paid request)
    /// rather than just filter the library: only for question-like input that is not part of
    /// a paper title already in the library, so pasting a title never starts a run.
    static func submitsToAgent<Titles: Sequence<String>>(_ rawQuery: String, libraryTitles: Titles) -> Bool {
        guard looksLikeAgentQuestion(rawQuery) else { return false }
        let core = rawQuery
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "?？.。!！"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty else { return false }
        return !libraryTitles.contains { $0.localizedCaseInsensitiveContains(core) }
    }

    private static func explicitWebURL(from trimmed: String) -> URL? {
        let lowercased = trimmed.lowercased()
        guard lowercased.hasPrefix("http://") || lowercased.hasPrefix("https://"),
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host,
              !host.isEmpty,
              host != "." else {
            return nil
        }

        components.scheme = scheme
        components.fragment = nil
        return components.url
    }
}

enum HomePaperSourceKind: Equatable, Sendable {
    case arxiv
    case webPage
    case pdf
}

struct HomeContinueReadingItem: Identifiable, Equatable {
    var id: UUID { paper.id }
    var paper: Paper
    var readerMode: ReaderMode
    var pageIndex: Int
    var scrollRatio: Double = 0
    var pdfFileURL: URL? = nil
    var translatedLastPage: Int?
    var hasTranslatedPDF: Bool
    var canContinuePDFTranslation: Bool = false
    var hasHTMLTranslation: Bool
    var lastReadAt: Date

    var readsHTML: Bool {
        readerMode == .html
    }

    /// How far into the paper the reader is (`0...1`), or `nil` while the PDF page count is unknown.
    func readFraction(pageCount: Int?) -> Double? {
        if readsHTML {
            return min(max(scrollRatio, 0), 1)
        }
        guard let pageCount, pageCount > 0 else { return nil }
        return min(Double(pageIndex + 1) / Double(pageCount), 1)
    }

    /// How much of the paper is translated (`0...1`), or `nil` while a partial PDF's page count is unknown.
    func translatedFraction(pageCount: Int?) -> Double? {
        if readsHTML {
            return hasHTMLTranslation ? 1 : 0
        }
        guard hasTranslatedPDF else { return 0 }
        guard let translatedLastPage else { return 1 }
        guard let pageCount, pageCount > 0 else { return nil }
        return min(Double(translatedLastPage) / Double(pageCount), 1)
    }

    func canContinueTranslation(pageCount: Int?) -> Bool {
        guard hasTranslatedPDF, canContinuePDFTranslation, let pageCount else { return false }
        return PDFTranslationCoverage.isPartial(
            translatedLastPage: translatedLastPage,
            originalPageCount: pageCount
        )
    }

    static func == (lhs: HomeContinueReadingItem, rhs: HomeContinueReadingItem) -> Bool {
        lhs.paper === rhs.paper
            && lhs.readerMode == rhs.readerMode
            && lhs.pageIndex == rhs.pageIndex
            && lhs.scrollRatio == rhs.scrollRatio
            && lhs.pdfFileURL == rhs.pdfFileURL
            && lhs.translatedLastPage == rhs.translatedLastPage
            && lhs.hasTranslatedPDF == rhs.hasTranslatedPDF
            && lhs.canContinuePDFTranslation == rhs.canContinuePDFTranslation
            && lhs.hasHTMLTranslation == rhs.hasHTMLTranslation
            && lhs.lastReadAt == rhs.lastReadAt
    }
}

struct HomeRecentPaperItem: Identifiable, Equatable {
    var id: UUID { paper.id }
    var paper: Paper
    var sourceKind: HomePaperSourceKind

    static func == (lhs: HomeRecentPaperItem, rhs: HomeRecentPaperItem) -> Bool {
        lhs.paper === rhs.paper && lhs.sourceKind == rhs.sourceKind
    }
}

struct HomeSearchResults: Equatable {
    var papers: [Paper]
    var writings: [WritingMetadata]
    var matchedCitations: [UUID: String] = [:]

    var isEmpty: Bool {
        papers.isEmpty && writings.isEmpty
    }

    func index(afterMoving delta: Int, from index: Int) -> Int {
        let last = max(0, papers.count + writings.count - 1)
        return min(last, max(0, min(index, last) + delta))
    }

    static func == (lhs: HomeSearchResults, rhs: HomeSearchResults) -> Bool {
        lhs.papers.elementsEqual(rhs.papers, by: ===) && lhs.writings == rhs.writings && lhs.matchedCitations == rhs.matchedCitations
    }
}

struct HomeOpenQuestion: Identifiable, Equatable, Sendable {
    var id: String
    var paperID: UUID
    var itemID: String
    var question: String
    var citation: PaperCitation
    var quote: String?
    var pageNumber: Int?
    var updatedAt: Date

    init(
        id: String? = nil,
        paperID: UUID,
        itemID: String,
        question: String,
        citation: PaperCitation,
        quote: String? = nil,
        pageNumber: Int? = nil,
        updatedAt: Date
    ) {
        self.id = id ?? "\(paperID.uuidString):\(itemID)"
        self.paperID = paperID
        self.itemID = itemID
        self.question = question
        self.citation = citation
        self.quote = quote
        self.pageNumber = pageNumber
        self.updatedAt = updatedAt
    }
}

struct HomeEchoSource: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case paper(id: UUID, title: String, pageIndex: Int?)
        case writing(id: UUID, title: String, fullText: String)
    }

    var kind: Kind
    var queryText: String
    var dismissalContext: String

    var anchor: HomeEchoItem.Anchor {
        switch kind {
        case .paper(let id, let title, _):
            return .paper(id: id, title: title)
        case .writing(let id, let title, _):
            return .writing(id: id, title: title)
        }
    }
}

struct HomeEchoItem: Identifiable, Equatable, Sendable {
    enum Anchor: Hashable, Sendable {
        case paper(id: UUID, title: String)
        case writing(id: UUID, title: String)

        var title: String {
            switch self {
            case .paper(_, let title), .writing(_, let title):
                return title
            }
        }
    }

    var echo: LearningEcho
    var anchor: Anchor
    var dismissalContext: String

    var id: String { echo.id }
}

enum HomeSetupNoticePreference: Sendable {
    static let dismissedUserDefaultsKey = "ReadPaper.Home.DidDismissTranslationSetupNotice"
}

enum HomeFeedBuilder {
    /// More cards than this no longer read as a hand at the home page's width.
    static let handLimit = 6
    static let homeEchoLimit = 3
    static let homeEchoPerAnchorLimit = 2
    private static let candidateQuestionPaperLimit = 10

    private static let markdownImageExpression = try! NSRegularExpression(
        pattern: #"!\[(?:[^\[\]\\]|\\.)*\]\((?:[^()\s]+|\([^()]*\))*(?:\s+(?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'))?\)"#
    )

    private static let markdownLinkExpression = try! NSRegularExpression(
        pattern: #"\[((?:[^\[\]\\]|\\.)*)\]\((?:[^()\s]+|\([^()]*\))*(?:\s+(?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'))?\)"#
    )

    private static let inlineCodeExpression = try! NSRegularExpression(
        pattern: #"`([^`]+)`"#
    )

    private static let boldAsteriskExpression = try! NSRegularExpression(
        pattern: #"\*\*([^*]+)\*\*"#
    )

    private static let boldUnderscoreExpression = try! NSRegularExpression(
        pattern: #"__([^_]+)__"#
    )

    private static let italicAsteriskExpression = try! NSRegularExpression(
        pattern: #"\*([^*]+)\*"#
    )

    static func continueReading(
        papers: [Paper],
        readingStates: [ReadingState],
        attachments: [PaperAttachment],
        htmlTranslatedPaperIDs: Set<UUID>,
        lastOpenedPaperID: UUID?,
        openedAt: [UUID: Date] = [:],
        limit: Int = 3
    ) -> [HomeContinueReadingItem] {
        guard limit > 0, !papers.isEmpty else { return [] }

        let papersByID = Dictionary(papers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let attachmentsByPaperID = Dictionary(grouping: attachments, by: \.paperID)

        var latestStateByPaperID: [UUID: ReadingState] = [:]
        for state in readingStates where papersByID[state.paperID] != nil {
            if let existing = latestStateByPaperID[state.paperID] {
                if state.modifiedAt > existing.modifiedAt
                    || (state.modifiedAt == existing.modifiedAt && state.id.uuidString < existing.id.uuidString) {
                    latestStateByPaperID[state.paperID] = state
                }
            } else {
                latestStateByPaperID[state.paperID] = state
            }
        }

        struct Candidate {
            var paperID: UUID
            var state: ReadingState?
            var lastReadAt: Date
        }

        var candidatesByPaperID: [UUID: Candidate] = [:]
        for (paperID, state) in latestStateByPaperID {
            let effectiveDate = max(state.modifiedAt, openedAt[paperID] ?? state.modifiedAt)
            candidatesByPaperID[paperID] = Candidate(paperID: paperID, state: state, lastReadAt: effectiveDate)
        }
        for (paperID, openedDate) in openedAt where papersByID[paperID] != nil && candidatesByPaperID[paperID] == nil {
            candidatesByPaperID[paperID] = Candidate(paperID: paperID, state: nil, lastReadAt: openedDate)
        }

        let orderedCandidates = candidatesByPaperID.values.sorted { lhs, rhs in
            if lhs.lastReadAt != rhs.lastReadAt {
                return lhs.lastReadAt > rhs.lastReadAt
            }
            return lhs.paperID.uuidString < rhs.paperID.uuidString
        }

        var items: [HomeContinueReadingItem] = []
        items.reserveCapacity(min(limit, papers.count))
        var includedPaperIDs = Set<UUID>()

        func makeItem(paper: Paper, state: ReadingState?, lastReadAt: Date) -> HomeContinueReadingItem {
            let paperAttachments = attachmentsByPaperID[paper.id] ?? []
            let translationInfo = translatedPDFInfo(for: paperAttachments)
            let pdfFileURL = paperAttachments.first { $0.kind == .pdf }?.fileURL
            let mode: ReaderMode
            if let state {
                mode = state.readerMode
            } else if translationInfo.hasTranslatedPDF {
                mode = .bilingualPDF
            } else if paperAttachments.contains(where: { $0.kind == .html }) {
                mode = .html
            } else {
                mode = .pdf
            }
            return HomeContinueReadingItem(
                paper: paper,
                readerMode: mode,
                pageIndex: max(0, state?.pageIndex ?? 0),
                scrollRatio: state?.scrollRatio ?? 0,
                pdfFileURL: pdfFileURL,
                translatedLastPage: translationInfo.translatedLastPage,
                hasTranslatedPDF: translationInfo.hasTranslatedPDF,
                canContinuePDFTranslation: translationInfo.canContinuePDFTranslation,
                hasHTMLTranslation: htmlTranslatedPaperIDs.contains(paper.id),
                lastReadAt: lastReadAt
            )
        }

        for candidate in orderedCandidates.prefix(limit) {
            guard let paper = papersByID[candidate.paperID] else { continue }
            items.append(makeItem(paper: paper, state: candidate.state, lastReadAt: candidate.lastReadAt))
            includedPaperIDs.insert(paper.id)
        }

        if items.count < limit,
           let lastOpenedPaperID,
           !includedPaperIDs.contains(lastOpenedPaperID),
           let paper = papersByID[lastOpenedPaperID] {
            items.append(makeItem(paper: paper, state: nil, lastReadAt: paper.modifiedAt))
        }

        return items
    }

    static func recentlyAdded(
        papers: [Paper],
        attachments: [PaperAttachment],
        excluding excludedPaperIDs: Set<UUID>,
        limit: Int = 3
    ) -> [HomeRecentPaperItem] {
        guard limit > 0, !papers.isEmpty else { return [] }

        let attachmentsByPaperID = Dictionary(grouping: attachments, by: \.paperID)
        let sortedPapers = papers
            .filter { !excludedPaperIDs.contains($0.id) }
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                if lhs.modifiedAt != rhs.modifiedAt {
                    return lhs.modifiedAt > rhs.modifiedAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        return sortedPapers.prefix(limit).map { paper in
            let paperAttachments = attachmentsByPaperID[paper.id] ?? []
            return HomeRecentPaperItem(
                paper: paper,
                sourceKind: inferredSourceKind(for: paper, attachments: paperAttachments)
            )
        }
    }

    static func paperMatcher(_ query: String) -> (Paper) -> Bool {
        let tokens = query.split(whereSeparator: \.isWhitespace).map { foldSearchText(String($0)) }
        return { paper in
            let fields = searchableFields(for: paper)
            return tokens.allSatisfy { token in fields.contains { $0.contains(token) } }
        }
    }

    static func search(
        query: String,
        papers: [Paper],
        writings: [WritingMetadata],
        paperLimit: Int = 6,
        writingLimit: Int = 4
    ) -> HomeSearchResults {
        let tokens = query
            .split(whereSeparator: \.isWhitespace)
            .map { foldSearchText(String($0)) }
            .filter { !$0.isEmpty }

        guard !tokens.isEmpty else {
            return HomeSearchResults(papers: [], writings: [])
        }

        let paperTitlesByID = Dictionary(
            papers.map { ($0.id, foldSearchText($0.title)) },
            uniquingKeysWith: { first, _ in first }
        )

        let matchedPapers: [Paper]
        if paperLimit > 0 {
            matchedPapers = Array(
                papers.lazy.filter(paperMatcher(query))
                .prefix(paperLimit)
            )
        } else {
            matchedPapers = []
        }

        let matchedWritings: [WritingMetadata]
        if writingLimit > 0 {
            matchedWritings = Array(
                writings.lazy.filter { writing in
                    var fields = [foldSearchText(writing.title)]
                    fields.append(contentsOf: writing.citedPaperIDs.compactMap { paperTitlesByID[$0] })
                    return tokens.allSatisfy { token in
                        fields.contains { $0.contains(token) }
                    }
                }
                .prefix(writingLimit)
            )
        } else {
            matchedWritings = []
        }

        var matches = HomeSearchResults(papers: matchedPapers, writings: matchedWritings)
        for writing in matchedWritings {
            let title = foldSearchText(writing.title)
            if let token = tokens.first(where: { !title.contains($0) }),
               let id = writing.citedPaperIDs.first(where: { paperTitlesByID[$0]?.contains(token) == true }) {
                matches.matchedCitations[writing.id] = papers.first { $0.id == id }?.title
            }
        }
        return matches
    }

    static func writingExcerpt(from markdown: String, maxLength: Int = 96) -> String? {
        guard maxLength > 0 else { return nil }

        var activeFenceMarker: Character?
        var activeFenceLength = 0
        var didDropTitleLine = false

        for rawLine in markdown.components(separatedBy: .newlines) {
            let leadingTrimmed = rawLine.drop(while: { $0 == " " || $0 == "\t" })

            if let fenceMarker = activeFenceMarker {
                if let closingLength = fenceRunLength(in: leadingTrimmed, marker: fenceMarker),
                   closingLength >= activeFenceLength,
                   leadingTrimmed.dropFirst(closingLength).trimmingCharacters(in: .whitespaces).isEmpty {
                    activeFenceMarker = nil
                    activeFenceLength = 0
                }
                continue
            }

            if let backtickCount = fenceRunLength(in: leadingTrimmed, marker: "`"), backtickCount >= 3 {
                activeFenceMarker = "`"
                activeFenceLength = backtickCount
                continue
            }
            if let tildeCount = fenceRunLength(in: leadingTrimmed, marker: "~"), tildeCount >= 3 {
                activeFenceMarker = "~"
                activeFenceLength = tildeCount
                continue
            }

            let trimmedLine = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty else { continue }

            if !didDropTitleLine {
                didDropTitleLine = true
                continue
            }

            if isHorizontalRule(trimmedLine) {
                continue
            }

            let snippet = cleanedProseLine(trimmedLine)
            guard !snippet.isEmpty else { continue }
            return truncateExcerpt(snippet, maxLength: maxLength)
        }

        return nil
    }

    static func loadLatestOpenQuestion(
        for paperIDs: [UUID],
        learningDirectoryURL: URL? = nil
    ) async -> HomeOpenQuestion? {
        var seen = Set<UUID>()
        let candidatePaperIDs = Array(
            paperIDs.filter { seen.insert($0).inserted }.prefix(candidateQuestionPaperLimit)
        )
        guard !candidatePaperIDs.isEmpty else { return nil }

        guard let learningRoot = resolvedLearningDirectoryURL(override: learningDirectoryURL) else {
            return nil
        }

        let fileManager = FileManager()
        let papersDirectory = learningRoot.appendingPathComponent("papers", isDirectory: true)
        let eventsDirectory = learningRoot.appendingPathComponent("events", isDirectory: true)
        guard fileManager.fileExists(atPath: papersDirectory.path) else {
            return nil
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var newestQuestion: HomeOpenQuestion?

        for paperID in candidatePaperIDs {
            if Task.isCancelled { return nil }

            let recordURL = papersDirectory.appendingPathComponent("\(paperID.uuidString).json", isDirectory: false)
            guard fileManager.fileExists(atPath: recordURL.path),
                  let recordData = try? Data(contentsOf: recordURL),
                  let record = try? decoder.decode(PaperLearningRecord.self, from: recordData),
                  record.version <= PaperLearningRecord.currentVersion else {
                continue
            }

            let openQuestions = record.items.filter { $0.kind == .question && !$0.isResolved }
            guard !openQuestions.isEmpty else { continue }

            let eventsURL = eventsDirectory.appendingPathComponent("\(paperID.uuidString).jsonl", isDirectory: false)
            let rawEvents = readExistingEvents(at: eventsURL, fileManager: fileManager, decoder: decoder)
            guard !rawEvents.isEmpty else { continue }

            let latestRevisions = LearningEvent.latestRevisions(of: rawEvents)
            let latestByID = Dictionary(
                latestRevisions.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let latestBySubject = Dictionary(
                latestRevisions.map { ($0.subject, $0) },
                uniquingKeysWith: { _, latest in latest }
            )
            let rawByID = Dictionary(
                rawEvents.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )

            for item in openQuestions {
                guard let evidenceEvent = latestEvidenceEvent(
                    for: item,
                    latestByID: latestByID,
                    latestBySubject: latestBySubject,
                    rawByID: rawByID
                ) else {
                    continue
                }

                let questionText = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !questionText.isEmpty else { continue }

                let citation = evidenceEvent.citation
                let pageNumber = (citation.pageIndex ?? evidenceEvent.pageIndex).map { max(0, $0) + 1 }
                let candidate = HomeOpenQuestion(
                    paperID: paperID,
                    itemID: item.id,
                    question: questionText,
                    citation: citation,
                    quote: evidenceEvent.quote,
                    pageNumber: pageNumber,
                    updatedAt: item.updatedAt
                )

                if let current = newestQuestion {
                    if candidate.updatedAt > current.updatedAt {
                        newestQuestion = candidate
                    }
                } else {
                    newestQuestion = candidate
                }
            }
        }

        return newestQuestion
    }

    /// Extracts the trailing prose paragraph(s) of a writing to use as an echo query,
    /// stripping code fences, horizontal rules, and Markdown link targets.
    static func writingEchoQueryText(from markdown: String) -> String? {
        var activeFenceMarker: Character?
        var activeFenceLength = 0
        var paragraphs: [String] = []
        var currentLines: [String] = []

        func flushParagraph() {
            guard !currentLines.isEmpty else { return }
            let joined = currentLines.joined(separator: " ")
            currentLines.removeAll(keepingCapacity: true)
            let withoutTargets = WritingEchoFocus.withoutLinkTargets(joined)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !withoutTargets.isEmpty {
                paragraphs.append(withoutTargets)
            }
        }

        for rawLine in markdown.components(separatedBy: .newlines) {
            let leadingTrimmed = rawLine.drop(while: { $0 == " " || $0 == "\t" })

            if let fenceMarker = activeFenceMarker {
                if let closingLength = fenceRunLength(in: leadingTrimmed, marker: fenceMarker),
                   closingLength >= activeFenceLength,
                   leadingTrimmed.dropFirst(closingLength).trimmingCharacters(in: .whitespaces).isEmpty {
                    activeFenceMarker = nil
                    activeFenceLength = 0
                }
                continue
            }

            if let backtickCount = fenceRunLength(in: leadingTrimmed, marker: "`"), backtickCount >= 3 {
                flushParagraph()
                activeFenceMarker = "`"
                activeFenceLength = backtickCount
                continue
            }
            if let tildeCount = fenceRunLength(in: leadingTrimmed, marker: "~"), tildeCount >= 3 {
                flushParagraph()
                activeFenceMarker = "~"
                activeFenceLength = tildeCount
                continue
            }

            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || isHorizontalRule(trimmed) {
                flushParagraph()
                continue
            }

            currentLines.append(trimmed)
        }
        flushParagraph()

        guard let last = paragraphs.last else { return nil }
        var focus = last
        if focus.count < WritingEchoFocus.shortParagraph, paragraphs.count >= 2 {
            focus = paragraphs[paragraphs.count - 2] + "\n" + focus
        }
        let result = focus.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.count >= 12 ? result : nil
    }

    /// Aggregates echoes across multiple active home sources (recent papers and writings),
    /// preferring cross-paper connections, deduplicating by subject/passage, and capping
    /// how many cards any single source can occupy.
    static func aggregateHomeEchoes(
        from sources: [HomeEchoSource],
        index: LearningEchoIndex,
        dismissedByContext: [String: Set<String>] = [:],
        openedSubjects: Set<String> = [],
        similarity: LearningEchoSimilarity? = nil,
        limit: Int = homeEchoLimit,
        perAnchorLimit: Int = homeEchoPerAnchorLimit
    ) -> [HomeEchoItem] {
        guard !sources.isEmpty, limit > 0, perAnchorLimit > 0, !index.isEmpty else {
            return []
        }

        struct Candidate {
            var item: HomeEchoItem
            var sourceOrder: Int
        }

        var bestBySubject: [String: Candidate] = [:]

        for (sourceOrder, source) in sources.enumerated() {
            let trimmedText = source.queryText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmedText.count >= 12 else { continue }

            let excluded = dismissedByContext[source.dismissalContext] ?? []
            let query: LearningEchoIndex.Query
            let compactWriting: String?

            switch source.kind {
            case .paper(let paperID, _, let pageIndex):
                query = LearningEchoIndex.Query(text: trimmedText, paperID: paperID, pageIndex: pageIndex)
                compactWriting = nil
            case .writing(let writingID, _, let fullText):
                query = LearningEchoIndex.Query(text: trimmedText, writingID: writingID)
                compactWriting = LearningEchoIndex.compact(fullText)
            }

            let matches = index.echoes(
                for: query,
                excludingSubjects: excluded,
                similarity: similarity,
                limit: 8
            )

            for echo in matches {
                switch source.kind {
                case .paper(let paperID, _, _):
                    // Home echoes highlight cross-paper connections; same-paper echoes live in the reader.
                    if echo.event.paperID == paperID { continue }
                case .writing:
                    if let compactWriting, let quote = echo.event.quote {
                        let compactQuote = LearningEchoIndex.compact(quote)
                        if compactQuote.count >= 12, compactWriting.contains(compactQuote) {
                            continue
                        }
                    }
                }

                let candidate = Candidate(
                    item: HomeEchoItem(
                        echo: echo,
                        anchor: source.anchor,
                        dismissalContext: source.dismissalContext
                    ),
                    sourceOrder: sourceOrder
                )

                if let existing = bestBySubject[echo.id] {
                    if candidate.item.echo.score > existing.item.echo.score {
                        bestBySubject[echo.id] = candidate
                    }
                } else {
                    bestBySubject[echo.id] = candidate
                }
            }
        }

        // One card per source passage across all anchors.
        var bestByPassage: [String: Candidate] = [:]
        for candidate in bestBySubject.values {
            let event = candidate.item.echo.event
            let passageKey = event.quote.map { event.paperID.uuidString + "\n" + LearningEchoIndex.compact($0) } ?? event.subject
            if let existing = bestByPassage[passageKey] {
                if candidate.item.echo.score > existing.item.echo.score
                    || (candidate.item.echo.score == existing.item.echo.score && candidate.sourceOrder < existing.sourceOrder) {
                    bestByPassage[passageKey] = candidate
                }
            } else {
                bestByPassage[passageKey] = candidate
            }
        }

        let sorted = bestByPassage.values.sorted { lhs, rhs in
            let lhsUnopened = !openedSubjects.contains(lhs.item.id)
            let rhsUnopened = !openedSubjects.contains(rhs.item.id)
            if lhsUnopened != rhsUnopened {
                return lhsUnopened
            }
            if lhs.item.echo.score != rhs.item.echo.score {
                return lhs.item.echo.score > rhs.item.echo.score
            }
            if lhs.item.echo.event.occurredAt != rhs.item.echo.event.occurredAt {
                return lhs.item.echo.event.occurredAt > rhs.item.echo.event.occurredAt
            }
            if lhs.sourceOrder != rhs.sourceOrder {
                return lhs.sourceOrder < rhs.sourceOrder
            }
            return lhs.item.id < rhs.item.id
        }

        var selected: [HomeEchoItem] = []
        var countsByAnchor: [HomeEchoItem.Anchor: Int] = [:]
        selected.reserveCapacity(min(limit, sorted.count))

        for candidate in sorted {
            guard selected.count < limit else { break }
            let count = countsByAnchor[candidate.item.anchor, default: 0]
            guard count < perAnchorLimit else { continue }
            countsByAnchor[candidate.item.anchor] = count + 1
            selected.append(candidate.item)
        }

        return selected
    }

    // MARK: - Private Helpers

    private static func translatedPDFInfo(
        for attachments: [PaperAttachment]
    ) -> (hasTranslatedPDF: Bool, translatedLastPage: Int?, canContinuePDFTranslation: Bool) {
        let latestTranslated = attachments
            .filter { $0.kind == .translatedPDF }
            .max { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.id.uuidString > rhs.id.uuidString
            }
        let canContinue = latestTranslated.map { $0.source != .latexTrans } ?? false
        return (latestTranslated != nil, latestTranslated?.translatedLastPage, canContinue)
    }

    private static func inferredSourceKind(
        for paper: Paper,
        attachments: [PaperAttachment]
    ) -> HomePaperSourceKind {
        if let arxivID = paper.arxivID, !arxivID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .arxiv
        }
        if attachments.contains(where: { $0.source == .webPage }) {
            return .webPage
        }
        return .pdf
    }

    private static func searchableFields(for paper: Paper) -> [String] {
        var fields: [String] = [foldSearchText(paper.title)]
        fields.append(contentsOf: paper.authors.map(foldSearchText))
        if let arxivID = paper.arxivID {
            fields.append(foldSearchText(arxivID))
        }
        if let doi = paper.doi {
            fields.append(foldSearchText(doi))
        }
        fields.append(contentsOf: paper.tags.map(foldSearchText))
        return fields
    }

    private static func foldSearchText(_ value: String) -> String {
        value.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: nil
        )
    }

    private static func fenceRunLength(in text: Substring, marker: Character) -> Int? {
        let count = text.prefix(while: { $0 == marker }).count
        return count > 0 ? count : nil
    }

    private static func isHorizontalRule(_ line: String) -> Bool {
        let nonWhitespace = line.filter { !$0.isWhitespace }
        guard nonWhitespace.count >= 3, let first = nonWhitespace.first,
              first == "-" || first == "*" || first == "_" else {
            return false
        }
        return nonWhitespace.allSatisfy { $0 == first }
    }

    private static func cleanedProseLine(_ line: String) -> String {
        var text = replacing(markdownImageExpression, in: line, with: "")
        text = replacing(markdownLinkExpression, in: text, with: "$1")
        text = replacing(inlineCodeExpression, in: text, with: "$1")
        text = replacing(boldAsteriskExpression, in: text, with: "$1")
        text = replacing(boldUnderscoreExpression, in: text, with: "$1")
        text = replacing(italicAsteriskExpression, in: text, with: "$1")

        let leadingMarkers: Set<Character> = ["#", ">", "-", "*"]
        var slice = Substring(text)
        while let first = slice.first, first.isWhitespace || leadingMarkers.contains(first) {
            slice.removeFirst()
        }

        let unescaped = unescapeMarkdownInline(String(slice))
        return unescaped
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func replacing(
        _ expression: NSRegularExpression,
        in text: String,
        with template: String
    ) -> String {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return expression.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func unescapeMarkdownInline(_ text: String) -> String {
        guard text.contains("\\") else { return text }
        var result = ""
        result.reserveCapacity(text.count)
        var isEscaping = false
        for character in text {
            if isEscaping {
                if character.isASCII, character.isPunctuation || character.isSymbol {
                    result.append(character)
                } else {
                    result.append("\\")
                    result.append(character)
                }
                isEscaping = false
            } else if character == "\\" {
                isEscaping = true
            } else {
                result.append(character)
            }
        }
        if isEscaping {
            result.append("\\")
        }
        return result
    }

    private static func truncateExcerpt(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        guard maxLength > 1 else { return "…" }

        let limit = maxLength - 1
        let prefix = String(text.prefix(limit))
        let nextIndex = text.index(text.startIndex, offsetBy: limit)

        if !text[nextIndex].isWhitespace,
           let lastSpace = prefix.lastIndex(where: \.isWhitespace) {
            let wordAlignedCount = prefix.distance(from: prefix.startIndex, to: lastSpace)
            if wordAlignedCount >= max(1, limit - 16), wordAlignedCount >= limit / 2 {
                let aligned = prefix[..<lastSpace].trimmingCharacters(in: .whitespacesAndNewlines)
                if !aligned.isEmpty {
                    return aligned + "…"
                }
            }
        }

        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.isEmpty ? prefix : trimmed) + "…"
    }

    private static func resolvedLearningDirectoryURL(override: URL?) -> URL? {
        if let override {
            return override
        }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return nil
        }
        guard let appSupport = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else {
            return nil
        }
        return appSupport
            .appendingPathComponent("ReadPaper", isDirectory: true)
            .appendingPathComponent("Learning", isDirectory: true)
    }

    private struct EventDeletionLine: Decodable {
        var deletedSubjects: [String]
        var deletedAt: Date
    }

    private static func readExistingEvents(
        at url: URL,
        fileManager: FileManager,
        decoder: JSONDecoder
    ) -> [LearningEvent] {
        guard fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              !data.isEmpty else {
            return []
        }

        var seenIDs = Set<String>()
        var events: [LearningEvent] = []

        for rawSlice in data.split(separator: 0x0A) {
            let line = rawSlice.last == 0x0D ? rawSlice.dropLast() : rawSlice
            guard !line.isEmpty else { continue }

            if let event = try? decoder.decode(LearningEvent.self, from: Data(line)) {
                if seenIDs.insert(event.id).inserted {
                    events.append(event.withoutInstruction)
                }
            } else if let deletion = try? decoder.decode(EventDeletionLine.self, from: Data(line)) {
                let deleted = Set(deletion.deletedSubjects)
                events.removeAll { deleted.contains($0.subject) }
            }
        }

        return events
    }

    private static func latestEvidenceEvent(
        for item: LearningRecordItem,
        latestByID: [String: LearningEvent],
        latestBySubject: [String: LearningEvent],
        rawByID: [String: LearningEvent]
    ) -> LearningEvent? {
        var seenIDs = Set<String>()
        var resolved: [(index: Int, event: LearningEvent)] = []

        for (index, evidenceID) in item.evidence.enumerated() {
            let candidate = latestByID[evidenceID]
                ?? rawByID[evidenceID].flatMap { latestBySubject[$0.subject] }
            guard let candidate, seenIDs.insert(candidate.id).inserted else { continue }
            resolved.append((index, candidate))
        }

        return resolved.max { lhs, rhs in
            if lhs.event.occurredAt != rhs.event.occurredAt {
                return lhs.event.occurredAt < rhs.event.occurredAt
            }
            return lhs.index < rhs.index
        }?.event
    }
}

/// When each paper was last opened and the opening of the paragraph on screen when the
/// reader left it, so the home page can order the papers being read and show where they
/// stopped. Kept in memory while reading and written to the window-state defaults suite
/// when the reader leaves a paper or the app, never to SwiftData or the standard defaults
/// (see `PaperSelectionStore`).
@MainActor
final class ReadingResumeStore {
    static let shared = ReadingResumeStore()
    static let userDefaultsKey = "ReadPaper.Home.ResumeSnippets"
    static let entryLimit = 40
    static let snippetLimit = 280

    struct Entry: Codable, Equatable {
        var text: String?
        /// When the paper was last opened or read.
        var date: Date
    }

    private let defaults: UserDefaults
    private var entries: [UUID: Entry]
    private var isDirty = false

    init(defaults: UserDefaults = PaperSelectionStore.windowStateDefaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.userDefaultsKey),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = Dictionary(uniqueKeysWithValues: decoded.compactMap { key, value in
                UUID(uuidString: key).map { ($0, value) }
            })
        } else {
            entries = [:]
        }
    }

    func note(_ focus: ReadingFocus, now: Date = Date()) {
        guard let text = Self.snippet(from: focus), entries[focus.paperID]?.text != text else { return }
        entries[focus.paperID] = Entry(text: text, date: now)
        isDirty = true
    }

    func noteOpened(_ paperID: UUID, now: Date = Date()) {
        entries[paperID, default: Entry(text: nil, date: now)].date = now
        isDirty = true
    }

    /// Also cleans passages saved before they were cut at a sentence.
    func text(for paperID: UUID) -> String? {
        entries[paperID]?.text.map(Self.fromSentenceStart)
    }

    var openedAt: [UUID: Date] {
        entries.mapValues(\.date)
    }

    func flush() {
        guard isDirty else { return }
        isDirty = false
        let kept = entries.sorted { $0.value.date > $1.value.date }.prefix(Self.entryLimit)
        entries = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        let encoded = Dictionary(uniqueKeysWithValues: kept.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(encoded) {
            defaults.set(data, forKey: Self.userDefaultsKey)
        }
    }

    /// The first paragraph on screen long enough to recognize, shortened at a word.
    static func snippet(from focus: ReadingFocus) -> String? {
        let candidates = (focus.blocks.isEmpty ? [focus.text] : focus.blocks.map(\.text))
            .map(collapsedWhitespace)
            .filter { !$0.isEmpty }
        guard let paragraph = candidates.first(where: { $0.count >= 40 }) ?? candidates.first else { return nil }
        let text = fromSentenceStart(paragraph)
        guard text.count > snippetLimit else { return text }
        let cut = text.prefix(snippetLimit)
        let end = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return end.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) + "…"
    }

    /// A paragraph continued from the previous page starts mid-sentence ("on AdamW, where…"):
    /// start at its next sentence instead, or mark the cut when there is no other.
    static func fromSentenceStart(_ text: String) -> String {
        guard let first = text.first, first.isLowercase || ",;:)]".contains(first) else { return text }
        var next: String.Index?
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { _, range, _, stop in
            if range.lowerBound > text.startIndex {
                next = range.lowerBound
                stop = true
            }
        }
        if let next, text.distance(from: next, to: text.endIndex) >= 40 {
            return String(text[next...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return "…" + text
    }

    private static func collapsedWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// Where each card of a fanned hand sits: rotated about its bottom edge, later cards over
/// earlier ones, the chosen card raised out of the hand. Shared by the echo hand and the
/// home page's hand of papers.
struct CardHandPlacement: Equatable, Sendable {
    var rotationDegrees: Double
    var offset: CGSize
    var zIndex: Double

    static func placement(
        index: Int,
        count: Int,
        spacing: CGFloat,
        degreesPerCard: Double,
        arc: CGFloat,
        lift: CGFloat,
        hoverLift: CGFloat,
        isSelected: Bool,
        isHovered: Bool
    ) -> CardHandPlacement {
        let position = Double(index) - Double(count - 1) / 2
        let raise = isSelected ? lift : isHovered ? hoverLift : 0
        return CardHandPlacement(
            rotationDegrees: position * degreesPerCard,
            offset: CGSize(
                width: CGFloat(position) * spacing,
                height: CGFloat(position * position) * arc - raise
            ),
            zIndex: isSelected ? 100 : isHovered ? 50 : Double(index)
        )
    }

    /// Whether `point`, in the coordinates of a hand of `handSize` whose cards are centered
    /// in it before being placed, falls on this card when drawn turned by `rotationDegrees`
    /// (clockwise) about `anchor` (a fraction of the card's size) and then offset.
    func contains(
        _ point: CGPoint,
        cardSize: CGSize,
        in handSize: CGSize,
        rotationDegrees: Double,
        anchor: CGPoint
    ) -> Bool {
        let origin = CGPoint(
            x: (handSize.width - cardSize.width) / 2,
            y: (handSize.height - cardSize.height) / 2
        )
        let pivot = CGPoint(
            x: origin.x + anchor.x * cardSize.width,
            y: origin.y + anchor.y * cardSize.height
        )
        let dx = Double(point.x - offset.width - pivot.x)
        let dy = Double(point.y - offset.height - pivot.y)
        let angle = -rotationDegrees * .pi / 180
        let x = CGFloat(dx * cos(angle) - dy * sin(angle)) + pivot.x
        let y = CGFloat(dx * sin(angle) + dy * cos(angle)) + pivot.y
        return CGRect(origin: origin, size: cardSize).contains(CGPoint(x: x, y: y))
    }
}

/// Page counts and page images of PDFs for the home page, drawn with Core Graphics off the
/// main thread.
enum HomePDFThumbnail {
    static func pageCount(of url: URL) -> Int? {
        CGPDFDocument(url as CFURL).map(\.numberOfPages)
    }

    /// The page at `pageIndex` (zero-based), `width` pixels wide on white.
    static func thumbnail(of url: URL, pageIndex: Int, width: Int) -> CGImage? {
        guard let document = CGPDFDocument(url as CFURL), document.numberOfPages > 0,
              let page = document.page(at: min(max(pageIndex, 0), document.numberOfPages - 1) + 1)
        else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let height = Int((CGFloat(width) * box.height / box.width).rounded())
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.concatenate(page.getDrawingTransform(
            .cropBox,
            rect: CGRect(x: 0, y: 0, width: width, height: height),
            rotate: 0,
            preserveAspectRatio: true
        ))
        context.drawPDFPage(page)
        return context.makeImage()
    }
}
