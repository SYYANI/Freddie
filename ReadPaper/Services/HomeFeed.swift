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
    var translatedLastPage: Int?
    var hasTranslatedPDF: Bool
    var hasHTMLTranslation: Bool
    var lastReadAt: Date

    static func == (lhs: HomeContinueReadingItem, rhs: HomeContinueReadingItem) -> Bool {
        lhs.paper === rhs.paper
            && lhs.readerMode == rhs.readerMode
            && lhs.pageIndex == rhs.pageIndex
            && lhs.translatedLastPage == rhs.translatedLastPage
            && lhs.hasTranslatedPDF == rhs.hasTranslatedPDF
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

    var isEmpty: Bool {
        papers.isEmpty && writings.isEmpty
    }

    static func == (lhs: HomeSearchResults, rhs: HomeSearchResults) -> Bool {
        lhs.papers.elementsEqual(rhs.papers, by: ===) && lhs.writings == rhs.writings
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

enum HomeSetupNoticePreference: Sendable {
    static let dismissedUserDefaultsKey = "ReadPaper.Home.DidDismissTranslationSetupNotice"
}

enum HomeFeedBuilder {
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

        let orderedStates = latestStateByPaperID.values.sorted { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            return lhs.paperID.uuidString < rhs.paperID.uuidString
        }

        var items: [HomeContinueReadingItem] = []
        items.reserveCapacity(min(limit, papers.count))
        var includedPaperIDs = Set<UUID>()

        for state in orderedStates.prefix(limit) {
            guard let paper = papersByID[state.paperID] else { continue }
            let translationInfo = translatedPDFInfo(for: attachmentsByPaperID[paper.id] ?? [])
            items.append(HomeContinueReadingItem(
                paper: paper,
                readerMode: state.readerMode,
                pageIndex: max(0, state.pageIndex),
                translatedLastPage: translationInfo.translatedLastPage,
                hasTranslatedPDF: translationInfo.hasTranslatedPDF,
                hasHTMLTranslation: htmlTranslatedPaperIDs.contains(paper.id),
                lastReadAt: state.modifiedAt
            ))
            includedPaperIDs.insert(paper.id)
        }

        if items.count < limit,
           let lastOpenedPaperID,
           !includedPaperIDs.contains(lastOpenedPaperID),
           let paper = papersByID[lastOpenedPaperID] {
            let paperAttachments = attachmentsByPaperID[paper.id] ?? []
            let translationInfo = translatedPDFInfo(for: paperAttachments)
            let hasHTML = paperAttachments.contains { $0.kind == .html }
            let inferredReaderMode: ReaderMode
            if translationInfo.hasTranslatedPDF {
                inferredReaderMode = .bilingualPDF
            } else if hasHTML {
                inferredReaderMode = .html
            } else {
                inferredReaderMode = .pdf
            }

            items.append(HomeContinueReadingItem(
                paper: paper,
                readerMode: inferredReaderMode,
                pageIndex: 0,
                translatedLastPage: translationInfo.translatedLastPage,
                hasTranslatedPDF: translationInfo.hasTranslatedPDF,
                hasHTMLTranslation: htmlTranslatedPaperIDs.contains(paper.id),
                lastReadAt: paper.modifiedAt
            ))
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
                papers.lazy.filter { paper in
                    let fields = searchableFields(for: paper)
                    return tokens.allSatisfy { token in
                        fields.contains { $0.contains(token) }
                    }
                }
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

        return HomeSearchResults(papers: matchedPapers, writings: matchedWritings)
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

    // MARK: - Private Helpers

    private static func translatedPDFInfo(
        for attachments: [PaperAttachment]
    ) -> (hasTranslatedPDF: Bool, translatedLastPage: Int?) {
        let latestTranslated = attachments
            .filter { $0.kind == .translatedPDF }
            .max { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.id.uuidString > rhs.id.uuidString
            }
        return (latestTranslated != nil, latestTranslated?.translatedLastPage)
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
