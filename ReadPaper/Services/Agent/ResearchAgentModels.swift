import Foundation

extension PaperCitation: Codable {
    private enum CodingKeys: String, CodingKey {
        case paperID
        case attachmentID
        case pageIndex
        case htmlSelector
        case quotePrefix
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let paperID = try container.decode(UUID.self, forKey: .paperID)
        let attachmentID = try container.decodeIfPresent(UUID.self, forKey: .attachmentID)
        let pageIndex = try container.decodeIfPresent(Int.self, forKey: .pageIndex)
        let htmlSelector = try container.decodeIfPresent(String.self, forKey: .htmlSelector)
        let quotePrefix = try container.decodeIfPresent(String.self, forKey: .quotePrefix)
        self.init(
            paperID: paperID,
            attachmentID: attachmentID,
            pageIndex: pageIndex,
            htmlSelector: htmlSelector,
            quotePrefix: quotePrefix
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(paperID, forKey: .paperID)
        try container.encodeIfPresent(attachmentID, forKey: .attachmentID)
        try container.encodeIfPresent(pageIndex, forKey: .pageIndex)
        try container.encodeIfPresent(htmlSelector, forKey: .htmlSelector)
        try container.encodeIfPresent(quotePrefix, forKey: .quotePrefix)
    }
}

enum ResearchAgentEntryPoint: String, Codable, Sendable {
    case agentPane
    case homeOmnibar
    case homeOpenQuestion
    case readerEchoes
    case readerSelection
    case writingCompanion
}

struct ResearchAgentEchoSeed: Codable, Equatable, Sendable, Identifiable {
    var id: String { eventID }
    var eventID: String
    var paperID: UUID
    var paperTitle: String
    var quote: String?
    var userText: String?
    var conceptName: String?
    var citation: PaperCitation
}

struct ResearchAgentOpenQuestionRef: Codable, Equatable, Sendable {
    var paperID: UUID
    var paperTitle: String
    var itemID: String
    var question: String
    var citation: PaperCitation
    var quote: String?
}

/// A passage the reader set aside for the Agent (Option-click Ask Agent in the selection
/// bar). Several can be collected, from different papers, before asking one question.
struct ResearchAgentSelectionSeed: Codable, Equatable, Sendable, Identifiable {
    var id: UUID
    var paperID: UUID
    var paperTitle: String
    var quote: String
    var localContext: String?
    var citation: PaperCitation

    init(
        id: UUID = UUID(),
        paperID: UUID,
        paperTitle: String,
        quote: String,
        localContext: String? = nil,
        citation: PaperCitation
    ) {
        self.id = id
        self.paperID = paperID
        self.paperTitle = paperTitle
        self.quote = quote
        self.localContext = localContext
        self.citation = citation
    }
}

struct ResearchAgentSeedContext: Codable, Equatable, Sendable {
    var entryPoint: ResearchAgentEntryPoint
    var paperID: UUID?
    var paperTitle: String?
    var selectionQuote: String?
    var selectionLocalContext: String?
    var selectionCitation: PaperCitation?
    /// The text on screen in the reader when the run was started (e.g. comparing echoes with
    /// "what I am reading now"); context only, never a citable handle.
    var readingFocusText: String?
    /// Zero-based page of `readingFocusText`; nil for HTML.
    var readingFocusPageIndex: Int?
    var echoes: [ResearchAgentEchoSeed]
    var openQuestion: ResearchAgentOpenQuestionRef?
    var writingID: UUID?
    var writingTitle: String?
    var writingParagraph: String?
    /// Passages collected from the reader before asking; each becomes a citable passage.
    /// Optional so conversations saved before it existed still decode.
    var collectedSelections: [ResearchAgentSelectionSeed]?
    /// The part of an earlier answer the reader is following up on (right-click
    /// "Follow Up on This"); context only, never a citable handle.
    var followUpExcerpt: String?

    var selections: [ResearchAgentSelectionSeed] {
        collectedSelections ?? []
    }

    init(
        entryPoint: ResearchAgentEntryPoint,
        paperID: UUID? = nil,
        paperTitle: String? = nil,
        selectionQuote: String? = nil,
        selectionLocalContext: String? = nil,
        selectionCitation: PaperCitation? = nil,
        readingFocusText: String? = nil,
        readingFocusPageIndex: Int? = nil,
        echoes: [ResearchAgentEchoSeed] = [],
        openQuestion: ResearchAgentOpenQuestionRef? = nil,
        writingID: UUID? = nil,
        writingTitle: String? = nil,
        writingParagraph: String? = nil,
        collectedSelections: [ResearchAgentSelectionSeed]? = nil,
        followUpExcerpt: String? = nil
    ) {
        self.entryPoint = entryPoint
        self.paperID = paperID
        self.paperTitle = paperTitle
        self.selectionQuote = selectionQuote
        self.selectionLocalContext = selectionLocalContext
        self.selectionCitation = selectionCitation
        self.readingFocusText = readingFocusText
        self.readingFocusPageIndex = readingFocusPageIndex
        self.echoes = echoes
        self.openQuestion = openQuestion
        self.writingID = writingID
        self.writingTitle = writingTitle
        self.writingParagraph = writingParagraph
        self.collectedSelections = collectedSelections
        self.followUpExcerpt = followUpExcerpt
    }
}

enum ResearchAgentToolKind: String, Codable, Sendable {
    case recallMemory = "recall_reader_memory"
    case findPapers = "find_papers"
    case readOutline = "read_paper_outline"
    case searchPassages = "search_and_read_passages"
    case readWriting = "read_writing_context"
}

struct ResearchAgentStep: Codable, Equatable, Sendable, Identifiable {
    var id: UUID
    var tool: ResearchAgentToolKind
    var title: String
    var querySummary: String
    var resultSummary: String
    var registeredHandles: [String]
    var createdAt: Date

    init(
        id: UUID = UUID(),
        tool: ResearchAgentToolKind,
        title: String,
        querySummary: String,
        resultSummary: String,
        registeredHandles: [String] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.tool = tool
        self.title = title
        self.querySummary = querySummary
        self.resultSummary = resultSummary
        self.registeredHandles = registeredHandles
        self.createdAt = createdAt
    }
}

enum ResearchAgentCitationKind: String, Codable, Sendable {
    case passage
    case memory
    case openQuestion
    case writing
}

struct ResearchAgentCitation: Codable, Equatable, Sendable, Identifiable {
    var id: String { handle }
    var handle: String
    var kind: ResearchAgentCitationKind
    var label: String
    var paperTitle: String
    var citation: PaperCitation
    var quote: String?
    var noteText: String?

    init(
        handle: String,
        kind: ResearchAgentCitationKind,
        label: String,
        paperTitle: String,
        citation: PaperCitation,
        quote: String? = nil,
        noteText: String? = nil
    ) {
        self.handle = handle
        self.kind = kind
        self.label = label
        self.paperTitle = paperTitle
        self.citation = citation
        self.quote = quote
        self.noteText = noteText
    }
}

struct ResearchAgentWebSource: Codable, Equatable, Sendable, Identifiable {
    var id: String { urlString }
    var urlString: String
    var title: String?

    init(urlString: String, title: String? = nil) {
        self.urlString = urlString
        self.title = title
    }

    init(_ source: LLMWebSearchSource) {
        self.urlString = source.urlString
        self.title = source.title
    }
}

struct ResearchAgentTurn: Codable, Equatable, Sendable, Identifiable {
    var id: UUID
    var prompt: String
    var seed: ResearchAgentSeedContext?
    var steps: [ResearchAgentStep]
    var rawAnswer: String
    var answerMarkdown: String
    /// Verified citations explicitly referenced in the answer (in appearance order),
    /// followed by any supporting citations gathered in this turn.
    var citations: [ResearchAgentCitation]
    var citedHandles: [String]
    var externalSources: [ResearchAgentWebSource]
    var warnings: [String]
    var openQuestionRef: ResearchAgentOpenQuestionRef?
    var createdAt: Date

    init(
        id: UUID = UUID(),
        prompt: String,
        seed: ResearchAgentSeedContext? = nil,
        steps: [ResearchAgentStep] = [],
        rawAnswer: String,
        answerMarkdown: String,
        citations: [ResearchAgentCitation] = [],
        citedHandles: [String] = [],
        externalSources: [ResearchAgentWebSource] = [],
        warnings: [String] = [],
        openQuestionRef: ResearchAgentOpenQuestionRef? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.prompt = prompt
        self.seed = seed
        self.steps = steps
        self.rawAnswer = rawAnswer
        self.answerMarkdown = answerMarkdown
        self.citations = citations
        self.citedHandles = citedHandles
        self.externalSources = externalSources
        self.warnings = warnings
        self.openQuestionRef = openQuestionRef
        self.createdAt = createdAt
    }
}

struct ResearchAgentThreadSummary: Codable, Equatable, Sendable, Identifiable {
    var id: UUID
    var title: String
    var isTitleEditedByUser: Bool
    var preview: String
    var turnCount: Int
    var entryPoint: ResearchAgentEntryPoint
    var createdAt: Date
    var updatedAt: Date
    /// The paper or writing the conversation started from, for grouping the list.
    var paperID: UUID? = nil
    var paperTitle: String? = nil
    var writingID: UUID? = nil
    var writingTitle: String? = nil
}

/// Conversations grouped by what they started from, like projects: one group per paper,
/// one per writing, and one for questions about the whole library. Groups are ordered by
/// their most recent conversation; conversations keep the list's order.
struct ResearchAgentThreadGroup: Equatable, Identifiable {
    enum Kind: Hashable {
        case library
        case paper(UUID)
        case writing(UUID)
    }

    var kind: Kind
    /// The stored title of the paper or writing; nil for the library group.
    var title: String?
    var threads: [ResearchAgentThreadSummary]

    var id: Kind { kind }

    static func groups(from summaries: [ResearchAgentThreadSummary]) -> [ResearchAgentThreadGroup] {
        var order: [Kind] = []
        var byKind: [Kind: ResearchAgentThreadGroup] = [:]
        for summary in summaries {
            let kind: Kind
            let title: String?
            if let paperID = summary.paperID {
                kind = .paper(paperID)
                title = summary.paperTitle
            } else if let writingID = summary.writingID {
                kind = .writing(writingID)
                title = summary.writingTitle
            } else {
                kind = .library
                title = nil
            }
            if byKind[kind] == nil {
                order.append(kind)
                byKind[kind] = ResearchAgentThreadGroup(kind: kind, title: nil, threads: [])
            }
            byKind[kind]?.threads.append(summary)
            // The first non-empty title wins: the list is newest first.
            if byKind[kind]?.title == nil, let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                byKind[kind]?.title = title
            }
        }
        let groups = order.compactMap { byKind[$0] }
        return groups.sorted { lhs, rhs in
            let left = lhs.threads.map(\.updatedAt).max() ?? .distantPast
            let right = rhs.threads.map(\.updatedAt).max() ?? .distantPast
            return left > right
        }
    }
}

struct ResearchAgentThread: Codable, Equatable, Sendable, Identifiable {
    static let currentVersion = 1

    var version: Int
    var id: UUID
    var title: String
    var isTitleEditedByUser: Bool
    var seedContext: ResearchAgentSeedContext?
    var turns: [ResearchAgentTurn]
    var createdAt: Date
    var updatedAt: Date

    init(
        version: Int = Self.currentVersion,
        id: UUID = UUID(),
        title: String = "",
        isTitleEditedByUser: Bool = false,
        seedContext: ResearchAgentSeedContext? = nil,
        turns: [ResearchAgentTurn] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.version = version
        self.id = id
        self.title = title
        self.isTitleEditedByUser = isTitleEditedByUser
        self.seedContext = seedContext
        self.turns = turns
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var summary: ResearchAgentThreadSummary {
        let latestAnswer = turns.last?.answerMarkdown
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ") ?? ""
        let preview = String(latestAnswer.prefix(120))
        return ResearchAgentThreadSummary(
            id: id,
            title: title,
            isTitleEditedByUser: isTitleEditedByUser,
            preview: preview,
            turnCount: turns.count,
            entryPoint: seedContext?.entryPoint ?? .agentPane,
            createdAt: createdAt,
            updatedAt: updatedAt,
            paperID: seedContext?.paperID,
            paperTitle: seedContext?.paperTitle,
            writingID: seedContext?.writingID,
            writingTitle: seedContext?.writingTitle
        )
    }

    static func defaultTitle(from prompt: String) -> String {
        let singleLine = prompt
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !singleLine.isEmpty else { return "" }
        if singleLine.count <= 48 {
            return singleLine
        }
        return String(singleLine.prefix(48)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

enum ResearchAgentProgress: Equatable, Sendable {
    case preparingContext
    case planning(step: Int, maxSteps: Int)
    case runningTool(step: Int, maxSteps: Int, tool: ResearchAgentToolKind, detail: String)
    case synthesizing(verifiedCitationCount: Int, webSearchEnabled: Bool)
}

/// Enforces citation grounding on model output:
/// - Known handles (`[s1]`, `[s1, s2]`, `[s1; s3]`) are rewritten to verified `[Label](readpaper://...)` links.
/// - Unknown/hallucinated handles (`[s99]`) are stripped so fabricated references never reach the UI.
/// - `readpaper://` links the model wrote itself are reduced to their text: the only clickable
///   paper links in an answer are the ones made here from registered handles.
enum ResearchAgentCitationVerifier {
    struct VerifiedOutput: Equatable, Sendable {
        var markdown: String
        var citedHandles: [String]
        var strippedHandles: [String]
        var orderedCitations: [ResearchAgentCitation]
        /// `readpaper://` links in the raw text that did not come from a handle.
        var strippedLinkCount: Int = 0
    }

    /// `[text](readpaper://…)`, optionally with a link title, case-insensitive.
    private static let paperInlineLinkExpression = try! NSRegularExpression(
        pattern: #"\[((?:[^\[\]\\]|\\.)*)\]\(\s*<?\s*readpaper://[^\s)>]*\s*>?(?:\s+(?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|\((?:[^()\\]|\\.)*\)))?\s*\)"#,
        options: [.caseInsensitive]
    )

    /// Reference definitions such as `[1]: readpaper://…`, on their own line.
    private static let paperReferenceDefinitionExpression = try! NSRegularExpression(
        pattern: #"^[ \t]{0,3}\[[^\]]+\]:[ \t]*<?readpaper://.*$\n?"#,
        options: [.caseInsensitive, .anchorsMatchLines]
    )

    /// Autolinks `<readpaper://…>` and bare `readpaper://…` URLs.
    private static let paperBareLinkExpression = try! NSRegularExpression(
        pattern: #"<readpaper://[^>\s]*>|readpaper://[^\s)\]>]*"#,
        options: [.caseInsensitive]
    )

    /// Removes every `readpaper://` link from `text`, keeping inline links' text.
    static func strippingPaperLinks(from text: String) -> (text: String, count: Int) {
        var result = text
        var count = 0
        for (expression, template) in [
            (paperInlineLinkExpression, "$1"),
            (paperReferenceDefinitionExpression, ""),
            (paperBareLinkExpression, "")
        ] {
            let range = NSRange(location: 0, length: (result as NSString).length)
            count += expression.numberOfMatches(in: result, range: range)
            result = expression.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }
        return (result, count)
    }

    /// An earlier turn's raw answer, safe to show the model again: its handles belonged to that
    /// turn's registry and would point at different passages in this one, so each becomes the
    /// citation's label in parentheses, and unknown handles and paper links are removed.
    static func neutralizingHandles(in rawAnswer: String, citations: [ResearchAgentCitation]) -> String {
        let verified = verify(rawText: rawAnswer, registry: citations)
        let labelLinkExpression = paperInlineLinkExpression
        let range = NSRange(location: 0, length: (verified.markdown as NSString).length)
        let parenthesized = labelLinkExpression.stringByReplacingMatches(
            in: verified.markdown,
            range: range,
            withTemplate: "($1)"
        )
        return strippingPaperLinks(from: parenthesized).text
    }

    /// Matches bracketed handle lists such as `[s1]`, `[s1, s2]`, `[s1; s2]`, or `[s1, s99]`.
    private static let bracketGroupExpression = try! NSRegularExpression(
        pattern: #"\[(\s*s\d+(?:\s*[,;，、]\s*s\d+)*\s*)\]"#,
        options: [.caseInsensitive]
    )

    private static let singleHandleExpression = try! NSRegularExpression(
        pattern: #"s\d+"#,
        options: [.caseInsensitive]
    )

    static func verify(
        rawText: String,
        registry: [ResearchAgentCitation]
    ) -> VerifiedOutput {
        let byHandle = Dictionary(
            registry.map { ($0.handle.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // Before handles become links, so only links made from handles survive.
        let (sanitizedText, strippedLinkCount) = strippingPaperLinks(from: rawText)
        let nsText = sanitizedText as NSString
        let matches = bracketGroupExpression.matches(
            in: sanitizedText,
            range: NSRange(location: 0, length: nsText.length)
        )

        guard !matches.isEmpty else {
            return VerifiedOutput(
                markdown: sanitizedText.trimmingCharacters(in: .whitespacesAndNewlines),
                citedHandles: [],
                strippedHandles: [],
                orderedCitations: registry,
                strippedLinkCount: strippedLinkCount
            )
        }

        var result = ""
        var cursor = 0
        var citedHandles: [String] = []
        var citedSet = Set<String>()
        var strippedHandles: [String] = []
        var strippedSet = Set<String>()

        for match in matches {
            let fullRange = match.range(at: 0)
            let innerRange = match.range(at: 1)
            if fullRange.location > cursor {
                result += nsText.substring(with: NSRange(location: cursor, length: fullRange.location - cursor))
            }

            // Do not rewrite `[s1](...)` if it is already followed by a Markdown link destination.
            let afterIndex = fullRange.location + fullRange.length
            if afterIndex < nsText.length, nsText.substring(with: NSRange(location: afterIndex, length: 1)) == "(" {
                result += nsText.substring(with: fullRange)
                cursor = afterIndex
                continue
            }

            let inner = nsText.substring(with: innerRange)
            let innerNS = inner as NSString
            let handleMatches = singleHandleExpression.matches(
                in: inner,
                range: NSRange(location: 0, length: innerNS.length)
            )

            var renderedLinks: [String] = []
            for hm in handleMatches {
                let rawHandle = innerNS.substring(with: hm.range).lowercased()
                if let entry = byHandle[rawHandle] {
                    if citedSet.insert(entry.handle).inserted {
                        citedHandles.append(entry.handle)
                    }
                    renderedLinks.append(
                        PaperCitation.inlineMarkdown(
                            label: "\(entry.label)",
                            citation: entry.citation
                        )
                    )
                } else {
                    if strippedSet.insert(rawHandle).inserted {
                        strippedHandles.append(rawHandle)
                    }
                }
            }

            if !renderedLinks.isEmpty {
                result += renderedLinks.joined(separator: " ")
            } else {
                // Trim a single trailing space before a stripped hallucinated handle so `foo [s99].` -> `foo.`
                if result.hasSuffix(" "),
                   afterIndex < nsText.length {
                    let nextChar = nsText.substring(with: NSRange(location: afterIndex, length: 1))
                    if [".", ",", ";", ":", "!", "?", "。", "，", "；", "：", "！", "？"].contains(nextChar) {
                        result.removeLast()
                    }
                }
            }

            cursor = afterIndex
        }

        if cursor < nsText.length {
            result += nsText.substring(with: NSRange(location: cursor, length: nsText.length - cursor))
        }

        let citedEntries = citedHandles.compactMap { byHandle[$0.lowercased()] }
        let uncitedEntries = registry.filter { !citedSet.contains($0.handle) }

        return VerifiedOutput(
            markdown: result.trimmingCharacters(in: .whitespacesAndNewlines),
            citedHandles: citedHandles,
            strippedHandles: strippedHandles,
            orderedCitations: citedEntries + uncitedEntries,
            strippedLinkCount: strippedLinkCount
        )
    }
}

/// How an answer's citations are shown: each `[Author, p. 4](readpaper://…)` link the verifier
/// made becomes a small numbered chip, so a sentence carries "[1]" instead of a full author and
/// page label that wraps across lines. The stored answer keeps the label links (they read well
/// when copied, exported or shown to the model again); this runs only for display.
///
/// Numbers go by place in the library, not by handle: links to the same paper, attachment, page
/// and anchor share a number, and repeats of one number with only spaces between them collapse
/// to one chip. The source cards under the answer use the same numbers.
enum ResearchAgentCitationChips {
    /// Link text and query items that `ReadPaperMarkdownStyle` turns into a chip.
    static let marker = "rp-cite"
    static let markerQueryItem = "rpCite"
    static let numberQueryItem = "rpCiteNumber"
    static let labelQueryItem = "rpCiteLabel"

    struct Rendered: Equatable, Sendable {
        var markdown: String
        /// Chip number by `PaperCitation.linkDestination`.
        var numbers: [String: Int]
    }

    /// `[label](readpaper://… "title")`: group 1 is the label, group 2 the destination.
    private static let paperLinkExpression = try! NSRegularExpression(
        pattern: #"\[((?:[^\[\]\\]|\\.)*)\]\(\s*<?(readpaper://[^\s)>]*)>?(?:\s+"(?:[^"\\]|\\.)*")?\s*\)"#,
        options: [.caseInsensitive]
    )

    private static let escapeExpression = try! NSRegularExpression(pattern: #"\\(.)"#)

    static func render(_ markdown: String) -> Rendered {
        let text = markdown as NSString
        let matches = paperLinkExpression.matches(in: markdown, range: NSRange(location: 0, length: text.length))
        guard !matches.isEmpty else { return Rendered(markdown: markdown, numbers: [:]) }

        var result = ""
        var numbers: [String: Int] = [:]
        var cursor = 0
        var previousChip: Int?
        for match in matches {
            let between = text.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let destination = text.substring(with: match.range(at: 2))
            guard let citation = PaperCitation(linkDestination: destination) else {
                result += between + text.substring(with: match.range)
                previousChip = nil
                cursor = match.range.location + match.range.length
                continue
            }
            let key = citation.linkDestination
            let number: Int
            if let existing = numbers[key] {
                number = existing
            } else {
                number = numbers.count + 1
                numbers[key] = number
            }
            cursor = match.range.location + match.range.length
            if previousChip == number,
               between.trimmingCharacters(in: .whitespaces).isEmpty,
               !between.contains("\n") {
                continue
            }
            let rawLabel = text.substring(with: match.range(at: 1))
            let label = escapeExpression.stringByReplacingMatches(
                in: rawLabel,
                range: NSRange(location: 0, length: (rawLabel as NSString).length),
                withTemplate: "$1"
            )
            result += between + chipMarkdown(number: number, label: label, destination: key)
            previousChip = number
        }
        result += text.substring(from: cursor)
        return Rendered(markdown: result, numbers: numbers)
    }

    private static let queryValueAllowed: CharacterSet = {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        return allowed
    }()

    private static func chipMarkdown(number: Int, label: String, destination: String) -> String {
        let separator = destination.contains("?") ? "&" : "?"
        let encodedLabel = label.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? ""
        let url = destination + separator
            + "\(markerQueryItem)=\(marker)&\(numberQueryItem)=\(number)&\(labelQueryItem)=\(encodedLabel)"
        return "[\(marker)](\(url))"
    }
}
