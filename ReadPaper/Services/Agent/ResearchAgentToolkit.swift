import Foundation
import SwiftData

/// Tracks verified `s1`, `s2`, ... handles allocated during a single Agent turn.
/// Only passages/events registered here can survive `ResearchAgentCitationVerifier`.
struct ResearchAgentCitationRegistry: Sendable {
    private(set) var items: [ResearchAgentCitation] = []
    private var handleByIdentity: [String: String] = [:]

    mutating func register(
        kind: ResearchAgentCitationKind,
        label: String,
        paperTitle: String,
        citation: PaperCitation,
        quote: String?,
        noteText: String? = nil
    ) -> String {
        let normalizedQuote = quote?
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let identity = [
            citation.linkDestination,
            normalizedQuote.map { String($0.prefix(80)) } ?? "",
            noteText.map { String($0.prefix(60)) } ?? ""
        ].joined(separator: "|")

        if let existing = handleByIdentity[identity] {
            return existing
        }

        let handle = "s\(items.count + 1)"
        let trimmedQuote = normalizedQuote.map { String($0.prefix(480)) }
        let trimmedNote = noteText?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(400)
            .description

        let entry = ResearchAgentCitation(
            handle: handle,
            kind: kind,
            label: label,
            paperTitle: paperTitle,
            citation: citation,
            quote: trimmedQuote,
            noteText: (trimmedNote?.isEmpty == false) ? trimmedNote : nil
        )
        items.append(entry)
        handleByIdentity[identity] = handle
        return handle
    }
}

struct ResearchAgentToolCall: Codable, Equatable, Sendable {
    var tool: ResearchAgentToolKind
    var query: String?
    var paperID: String?
    var writingID: String?

    private enum CodingKeys: String, CodingKey {
        case tool
        case query
        case paperID = "paper_id"
        case writingID = "writing_id"
    }
}

struct ResearchAgentToolExecutionOutput: Equatable, Sendable {
    var step: ResearchAgentStep
    var observationText: String
}

@MainActor
protocol ResearchAgentToolExecuting {
    func bootstrapSeedObservations(
        seed: ResearchAgentSeedContext?,
        registry: inout ResearchAgentCitationRegistry
    ) -> String

    func execute(
        _ call: ResearchAgentToolCall,
        registry: inout ResearchAgentCitationRegistry
    ) async -> ResearchAgentToolExecutionOutput
}

struct ResearchAgentPaperSnapshot: Equatable, Sendable {
    var id: UUID
    var title: String
    var authors: [String]
    var abstractText: String
    var publishedYear: Int?
    var arxivID: String?
    var doi: String?
    var isFavorite: Bool
    var modifiedAt: Date
}

/// Read-only toolkit backed by Freddie's native LearningEchoIndex, LearningRecordStore,
/// DocumentOutlineService, PaperFullTextSearchService, and WritingLibrary.
/// Never mutates user notes, writings, SwiftData, or learning logs.
@MainActor
final class DefaultResearchAgentToolkit: ResearchAgentToolExecuting {
    private let papers: [Paper]
    private let attachmentsByPaperID: [UUID: [PaperAttachment]]
    private let notesByPaperID: [UUID: [Note]]
    private let fileStore: PaperFileStore
    private let fullTextSearchService: PaperFullTextSearchService
    private let eventLog: LearningEventLog
    private let recordStore: LearningRecordStore
    private let outlineService: DocumentOutlineService
    private let writingLibrary: WritingLibrary

    private let papersByID: [UUID: Paper]
    private let maxIndexBuildsPerTurn: Int

    private var cachedEvents: [LearningEvent]?
    private var cachedRecords: [PaperLearningRecord]?
    private var cachedEchoIndex: LearningEchoIndex?

    /// Full-text indexes loaded or built during this turn (the toolkit lives for one turn),
    /// so repeated searches do not read and decode them again.
    private var indexByPaperID: [UUID: PaperFullTextIndex] = [:]
    /// Papers without text to index, or whose index could not be built.
    private var unindexablePaperIDs: Set<UUID> = []
    private var didLoadStoredLibraryIndexes = false
    private var indexBuildCount = 0

    init(
        papers: [Paper],
        attachments: [PaperAttachment],
        notes: [Note],
        fileStore: PaperFileStore = PaperFileStore(),
        eventLog: LearningEventLog = .shared,
        recordStore: LearningRecordStore = .shared,
        outlineService: DocumentOutlineService = .shared,
        writingLibrary: WritingLibrary = .shared,
        maxIndexBuildsPerTurn: Int = 12
    ) {
        self.papers = papers
        self.papersByID = Dictionary(papers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.maxIndexBuildsPerTurn = maxIndexBuildsPerTurn
        self.attachmentsByPaperID = Dictionary(grouping: attachments, by: \.paperID)
        self.notesByPaperID = Dictionary(grouping: notes, by: \.paperID)
        self.fileStore = fileStore
        self.fullTextSearchService = PaperFullTextSearchService(fileStore: fileStore)
        self.eventLog = eventLog
        self.recordStore = recordStore
        self.outlineService = outlineService
        self.writingLibrary = writingLibrary
    }

    func bootstrapSeedObservations(
        seed: ResearchAgentSeedContext?,
        registry: inout ResearchAgentCitationRegistry
    ) -> String {
        guard let seed else { return "" }
        var lines: [String] = []
        let lookup = papersByID

        if let paperID = seed.paperID {
            let title = seed.paperTitle ?? lookup[paperID]?.title ?? "Current Paper"
            lines.append("Active paper (\(paperID.uuidString)): \(title)")
        }

        if let quote = seed.selectionQuote?.trimmingCharacters(in: .whitespacesAndNewlines),
           !quote.isEmpty,
           let citation = seed.selectionCitation {
            let paper = lookup[citation.paperID]
            let title = seed.paperTitle ?? paper?.title ?? "Selected Paper"
            let label = Self.citationLabel(paper: paper, fallbackTitle: title, pageIndex: citation.pageIndex)
            let handle = registry.register(
                kind: .passage,
                label: label,
                paperTitle: title,
                citation: citation,
                quote: quote
            )
            lines.append("Reader selection [\(handle)] (\(title)): \"\(Self.clip(quote, limit: 500))\"")
            if let local = seed.selectionLocalContext, !local.isEmpty {
                lines.append("Nearby context: \(Self.clip(local, limit: 700))")
            }
        }

        let collected = seed.selections.filter {
            !$0.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if !collected.isEmpty {
            lines.append("Passages the reader collected for this question (\(collected.count)):")
            for selection in collected.prefix(Self.maxCollectedSelections) {
                let quote = selection.quote.trimmingCharacters(in: .whitespacesAndNewlines)
                let paper = lookup[selection.paperID]
                let title = paper?.title ?? selection.paperTitle
                let label = Self.citationLabel(paper: paper, fallbackTitle: title, pageIndex: selection.citation.pageIndex)
                let handle = registry.register(
                    kind: .passage,
                    label: label,
                    paperTitle: title,
                    citation: selection.citation,
                    quote: quote
                )
                lines.append("Reader selection [\(handle)] (\(title)): \"\(Self.clip(quote, limit: 500))\"")
                if let local = selection.localContext, !local.isEmpty {
                    lines.append("Nearby context: \(Self.clip(local, limit: 400))")
                }
            }
        }

        if let excerpt = seed.followUpExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines), !excerpt.isEmpty {
            lines.append(
                "The reader is following up on this part of your previous answer — context only, not citable: \"\(Self.clip(excerpt, limit: 600))\""
            )
        }

        if let focus = seed.readingFocusText?.trimmingCharacters(in: .whitespacesAndNewlines), !focus.isEmpty {
            let page = seed.readingFocusPageIndex.map { " (p. \($0 + 1))" } ?? ""
            lines.append(
                "On the reader's screen now\(page) — context only, not citable; to cite it, search this paper with search_and_read_passages: \"\(Self.clip(focus, limit: 1_500))\""
            )
        }

        if let oq = seed.openQuestion {
            let paper = lookup[oq.paperID]
            let label = Self.citationLabel(paper: paper, fallbackTitle: oq.paperTitle, pageIndex: oq.citation.pageIndex)
            let handle = registry.register(
                kind: .openQuestion,
                label: label,
                paperTitle: oq.paperTitle,
                citation: oq.citation,
                quote: oq.quote,
                noteText: oq.question
            )
            lines.append("Open question [\(handle)] in \"\(oq.paperTitle)\" (paper_id: \(oq.paperID.uuidString)): \(oq.question)")
            if let quote = oq.quote, !quote.isEmpty {
                lines.append("  Original passage: \"\(Self.clip(quote, limit: 360))\"")
            }
        }

        if !seed.echoes.isEmpty {
            lines.append("Seeded echoes (\(seed.echoes.count)):")
            for echo in seed.echoes.prefix(6) {
                let paper = lookup[echo.paperID]
                let label = Self.citationLabel(
                    paper: paper,
                    fallbackTitle: echo.paperTitle,
                    pageIndex: echo.citation.pageIndex
                )
                let handle = registry.register(
                    kind: .memory,
                    label: label,
                    paperTitle: echo.paperTitle,
                    citation: echo.citation,
                    quote: echo.quote,
                    noteText: echo.userText
                )
                var desc = "- [\(handle)] Paper \"\(echo.paperTitle)\" (paper_id: \(echo.paperID.uuidString))"
                if let concept = echo.conceptName {
                    desc += " [Concept: \(concept)]"
                }
                if let userText = echo.userText, !userText.isEmpty {
                    desc += " Reader's note/question: \"\(Self.clip(userText, limit: 280))\""
                }
                if let quote = echo.quote, !quote.isEmpty {
                    desc += " Quoted passage: \"\(Self.clip(quote, limit: 320))\""
                }
                lines.append(desc)
            }
        }

        if let writingID = seed.writingID {
            let wTitle = seed.writingTitle ?? "Untitled Writing"
            lines.append("Active writing (\(writingID.uuidString)): \"\(wTitle)\"")
            if let para = seed.writingParagraph, !para.isEmpty {
                lines.append("Focused draft paragraph: \"\(Self.clip(para, limit: 500))\"")
            }
        }

        return lines.joined(separator: "\n")
    }

    func execute(
        _ call: ResearchAgentToolCall,
        registry: inout ResearchAgentCitationRegistry
    ) async -> ResearchAgentToolExecutionOutput {
        switch call.tool {
        case .recallMemory:
            return await executeRecallMemory(query: call.query ?? "", registry: &registry)
        case .findPapers:
            return executeFindPapers(query: call.query ?? "")
        case .readOutline:
            return await executeReadOutline(paperIDString: call.paperID ?? call.query ?? "")
        case .searchPassages:
            return await executeSearchPassages(
                query: call.query ?? "",
                paperIDFilter: call.paperID,
                registry: &registry
            )
        case .readWriting:
            return executeReadWriting(
                writingIDString: call.writingID,
                query: call.query,
                registry: &registry
            )
        }
    }

    // MARK: - 1. recall_reader_memory

    private func executeRecallMemory(
        query: String,
        registry: inout ResearchAgentCitationRegistry
    ) async -> ResearchAgentToolExecutionOutput {
        let events: [LearningEvent]
        if let cachedEvents {
            events = cachedEvents
        } else {
            let loaded = await eventLog.allEvents()
            cachedEvents = loaded
            events = loaded
        }

        let records: [PaperLearningRecord]
        if let cachedRecords {
            records = cachedRecords
        } else {
            let loaded = await recordStore.allRecords()
            cachedRecords = loaded
            records = loaded
        }

        let index: LearningEchoIndex
        if let cachedEchoIndex {
            index = cachedEchoIndex
        } else {
            let built = LearningEchoIndex(events: events, records: records)
            cachedEchoIndex = built
            index = built
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let lookup = papersByID
        var handles: [String] = []
        var outputLines: [String] = []

        // 1. Echo matches against past highlights/notes/questions/citations.
        if !trimmed.isEmpty {
            let matchedEchoes = index.echoes(for: .init(text: trimmed), limit: 6)
            for echo in matchedEchoes {
                let paper = lookup[echo.event.paperID]
                let title = paper?.title ?? "Deleted Paper"
                let label = Self.citationLabel(paper: paper, fallbackTitle: title, pageIndex: echo.event.pageIndex)
                let handle = registry.register(
                    kind: .memory,
                    label: label,
                    paperTitle: title,
                    citation: echo.event.citation,
                    quote: echo.event.quote,
                    noteText: echo.event.text
                )
                handles.append(handle)
                var line = "- [\(handle)] (\(echo.event.kind.rawValue)) in \"\(title)\" (paper_id: \(echo.event.paperID.uuidString))"
                if let text = echo.event.text, !text.isEmpty {
                    line += " Reader wrote: \"\(Self.clip(text, limit: 240))\""
                }
                if let quote = echo.event.quote, !quote.isEmpty {
                    line += " Passage: \"\(Self.clip(quote, limit: 260))\""
                }
                outputLines.append(line)
            }
        }

        // 2. Organized record items (open questions, concepts, takeaways) matching the query,
        //    best covered first.
        let latestByID = Dictionary(
            LearningEvent.latestRevisions(of: events).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        // Evidence may name an older revision of an event; fall back to it.
        let eventByID = Dictionary(events.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })

        struct RecordMatch {
            var record: PaperLearningRecord
            var item: LearningRecordItem
            var event: LearningEvent
            var score: Double
        }
        var recordMatches: [RecordMatch] = []
        for record in records {
            for item in record.items {
                let score: Double
                if trimmed.isEmpty {
                    score = item.kind == .question && !item.isResolved ? 1 : 0
                } else {
                    score = Self.memoryMatchScore(text: "\(item.title) \(item.detail ?? "")", query: trimmed)
                }
                guard score > 0,
                      let evidenceID = item.evidence.last,
                      let event = latestByID[evidenceID] ?? eventByID[evidenceID] else { continue }
                recordMatches.append(RecordMatch(record: record, item: item, event: event, score: score))
            }
        }
        for match in recordMatches.sorted(by: { $0.score > $1.score }) {
            guard outputLines.count < 10 else { break }
            let paper = lookup[match.record.paperID]
            let title = paper?.title ?? "Deleted Paper"
            let item = match.item
            let label = Self.citationLabel(paper: paper, fallbackTitle: title, pageIndex: match.event.pageIndex)
            let handle = registry.register(
                kind: item.kind == .question && !item.isResolved ? .openQuestion : .memory,
                label: label,
                paperTitle: title,
                citation: match.event.citation,
                quote: match.event.quote,
                noteText: item.detail ?? item.title
            )
            if !handles.contains(handle) {
                handles.append(handle)
                let status = item.kind == .question ? (item.isResolved ? "resolved question" : "open question") : item.kind.rawValue
                outputLines.append("- [\(handle)] (\(status)) in \"\(title)\" (paper_id: \(match.record.paperID.uuidString)): \(item.title)\(item.detail.map { " — \($0)" } ?? "")")
            }
        }

        // 3. Also check live Note models when event collection has not run for the current session yet.
        if outputLines.count < 8, !trimmed.isEmpty {
            let noteMatches = notesByPaperID.values
                .flatMap { $0 }
                .map { note in (note, Self.memoryMatchScore(text: "\(note.body) \(note.quote)", query: trimmed)) }
                .filter { $0.1 > 0 }
                .sorted { lhs, rhs in
                    if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                    return lhs.0.modifiedAt > rhs.0.modifiedAt
                }
            for (note, _) in noteMatches {
                guard outputLines.count < 10 else { break }
                let paperID = note.paperID
                let paper = lookup[paperID]
                let title = paper?.title ?? "Paper"
                let citation = PaperCitation(
                    paperID: paperID,
                    attachmentID: note.attachmentID,
                    pageIndex: note.pageIndex,
                    htmlSelector: note.htmlSelector,
                    quotePrefix: note.quote
                )
                let label = Self.citationLabel(paper: paper, fallbackTitle: title, pageIndex: note.pageIndex)
                let handle = registry.register(
                    kind: .memory,
                    label: label,
                    paperTitle: title,
                    citation: citation,
                    quote: note.quote.isEmpty ? nil : note.quote,
                    noteText: note.body
                )
                if !handles.contains(handle) {
                    handles.append(handle)
                    outputLines.append("- [\(handle)] (note) in \"\(title)\" (paper_id: \(paperID.uuidString)): \"\(Self.clip(note.body, limit: 240))\"")
                }
            }
        }

        let summary = outputLines.isEmpty
            ? AppLocalization.localized("No matching notes, echoes, or learning records.")
            : AppLocalization.format("Found %lld memory items.", Int64(outputLines.count))
        let observation = outputLines.isEmpty
            ? "No reader memory items matched \"\(trimmed)\"."
            : "Reader memory matches:\n" + outputLines.joined(separator: "\n")

        return ResearchAgentToolExecutionOutput(
            step: ResearchAgentStep(
                tool: .recallMemory,
                title: AppLocalization.localized("Recalled reader memory & echoes"),
                querySummary: trimmed.isEmpty ? AppLocalization.localized("Open questions") : trimmed,
                resultSummary: summary,
                registeredHandles: handles
            ),
            observationText: observation
        )
    }

    // MARK: - 2. find_papers

    private func executeFindPapers(query: String) -> ResearchAgentToolExecutionOutput {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = Array(LearningEchoText.terms(in: trimmed).keys)
        let lowerQuery = trimmed.lowercased()

        let ranked: [(Paper, Double)]
        if trimmed.isEmpty {
            ranked = Array(papers.prefix(8)).map { ($0, 1.0) }
        } else {
            ranked = papers.compactMap { paper -> (Paper, Double)? in
                let titleLower = paper.title.lowercased()
                let authorsLower = paper.authors.joined(separator: " ").lowercased()
                let abstractLower = paper.abstractText.lowercased()
                let idLower = [paper.arxivID, paper.doi].compactMap { $0?.lowercased() }.joined(separator: " ")

                var score = 0.0
                if !lowerQuery.isEmpty {
                    if titleLower.contains(lowerQuery) { score += 10 }
                    if authorsLower.contains(lowerQuery) { score += 6 }
                    if idLower.contains(lowerQuery) { score += 12 }
                    if abstractLower.contains(lowerQuery) { score += 4 }
                }
                for term in terms {
                    if titleLower.contains(term) { score += 3.5 }
                    if authorsLower.contains(term) { score += 2.0 }
                    if abstractLower.contains(term) { score += 1.2 }
                }
                return score > 0 ? (paper, score) : nil
            }
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.0.modifiedAt > rhs.0.modifiedAt
            }
        }

        let topPapers = Array(ranked.prefix(8).map(\.0))
        var lines: [String] = []
        for paper in topPapers {
            let year = paper.publishedAt.map { String(Calendar(identifier: .gregorian).component(.year, from: $0)) } ?? "n.d."
            let authors = paper.authors.prefix(3).joined(separator: ", ")
            let abstractSnippet = Self.clip(paper.abstractText, limit: 240)
            lines.append("- paper_id: \(paper.id.uuidString) | \"\(paper.title)\" (\(authors), \(year))\(abstractSnippet.isEmpty ? "" : " | Abstract: \(abstractSnippet)")")
        }

        let summary = topPapers.isEmpty
            ? AppLocalization.localized("No matching papers in library.")
            : AppLocalization.format("Matched %lld papers in library.", Int64(topPapers.count))
        let observation = topPapers.isEmpty
            ? "No papers in the library matched \"\(trimmed)\". Total papers in library: \(papers.count)."
            : "Library papers (\(topPapers.count) shown of \(papers.count)):\n" + lines.joined(separator: "\n")

        return ResearchAgentToolExecutionOutput(
            step: ResearchAgentStep(
                tool: .findPapers,
                title: AppLocalization.localized("Searched paper library"),
                querySummary: trimmed.isEmpty ? AppLocalization.localized("Recent papers") : trimmed,
                resultSummary: summary
            ),
            observationText: observation
        )
    }

    // MARK: - 3. read_paper_outline

    private func executeReadOutline(paperIDString: String) async -> ResearchAgentToolExecutionOutput {
        let trimmed = paperIDString.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetPaper: Paper? = UUID(uuidString: trimmed).flatMap { papersByID[$0] }
            ?? papers.first { $0.title.localizedCaseInsensitiveContains(trimmed) }

        guard let paper = targetPaper else {
            return ResearchAgentToolExecutionOutput(
                step: ResearchAgentStep(
                    tool: .readOutline,
                    title: AppLocalization.localized("Checked paper outline"),
                    querySummary: trimmed,
                    resultSummary: AppLocalization.localized("Paper not found.")
                ),
                observationText: "No paper found for identifier \"\(trimmed)\"."
            )
        }

        let attachments = attachmentsByPaperID[paper.id] ?? []

        // Prefer HTML headings when an HTML attachment is indexed, otherwise PDF outline.
        if let index = await fullTextIndex(for: paper) {
            let headings = index.blocks.filter { $0.kind == .heading }
            if !headings.isEmpty {
                let lines = headings.prefix(40).map { heading in
                    let depth = max(1, heading.sectionPath.count)
                    let indent = String(repeating: "  ", count: depth - 1)
                    return "\(indent)- \(heading.text)"
                }
                return ResearchAgentToolExecutionOutput(
                    step: ResearchAgentStep(
                        tool: .readOutline,
                        title: AppLocalization.localized("Read paper outline"),
                        querySummary: paper.title,
                        resultSummary: AppLocalization.format("%lld sections", Int64(headings.count))
                    ),
                    observationText: "Outline of \"\(paper.title)\" (paper_id: \(paper.id.uuidString)):\n" + lines.joined(separator: "\n")
                )
            }
        }

        let pdfAttachment = ScannedPDFTranscription.attachment(in: attachments)
            ?? attachments.first(where: { $0.kind == .pdf })
        if let pdfAttachment {
            let pdfURL = pdfAttachment.resolvedFileURL(fileStore: fileStore)
            if fileStore.fileManager.fileExists(atPath: pdfURL.path),
               let cache = try? await outlineService.load(
                .init(paperID: paper.id, pdfURL: pdfURL, arxivID: paper.arxivID)
               ),
               let selectedSource = cache.selectedSource,
               let variant = cache.variants.first(where: { $0.source == selectedSource }),
               !variant.entries.isEmpty {
                let lines = variant.entries.prefix(40).map { entry in
                    let indent = String(repeating: "  ", count: max(0, entry.level - 1))
                    let pagePart = entry.pageIndex.map { " (p. \($0 + 1))" } ?? ""
                    return "\(indent)- \(entry.title)\(pagePart)"
                }
                return ResearchAgentToolExecutionOutput(
                    step: ResearchAgentStep(
                        tool: .readOutline,
                        title: AppLocalization.localized("Read paper outline"),
                        querySummary: paper.title,
                        resultSummary: AppLocalization.format("%lld sections", Int64(variant.entries.count))
                    ),
                    observationText: "Outline of \"\(paper.title)\" (paper_id: \(paper.id.uuidString)):\n" + lines.joined(separator: "\n")
                )
            }
        }

        return ResearchAgentToolExecutionOutput(
            step: ResearchAgentStep(
                tool: .readOutline,
                title: AppLocalization.localized("Checked paper outline"),
                querySummary: paper.title,
                resultSummary: AppLocalization.localized("No structured outline available.")
            ),
            observationText: "No structured outline available for \"\(paper.title)\"; use search_and_read_passages directly."
        )
    }

    // MARK: - 4. search_and_read_passages

    private func executeSearchPassages(
        query: String,
        paperIDFilter: String?,
        registry: inout ResearchAgentCitationRegistry
    ) async -> ResearchAgentToolExecutionOutput {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ResearchAgentToolExecutionOutput(
                step: ResearchAgentStep(
                    tool: .searchPassages,
                    title: AppLocalization.localized("Searched paper passages"),
                    querySummary: "",
                    resultSummary: AppLocalization.localized("Empty search query.")
                ),
                observationText: "Provide a non-empty query to search_and_read_passages."
            )
        }

        var indexes: [PaperFullTextIndex] = []
        var searchedPaperCount = 0
        if let filter = paperIDFilter?.trimmingCharacters(in: .whitespacesAndNewlines), !filter.isEmpty {
            let requestedIDs = filter
                .split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace })
                .compactMap { UUID(uuidString: String($0)) }
            let candidatePapers: [Paper]
            if !requestedIDs.isEmpty {
                candidatePapers = requestedIDs.compactMap { papersByID[$0] }
            } else {
                candidatePapers = papers.filter { $0.title.localizedCaseInsensitiveContains(filter) }
            }
            searchedPaperCount = candidatePapers.count
            for paper in candidatePapers {
                if let index = await fullTextIndex(for: paper) {
                    indexes.append(index)
                }
            }
        } else {
            // The whole library: every paper whose index is already stored, plus indexes
            // built now for the papers whose metadata fits best but were never indexed.
            await loadStoredLibraryIndexes()
            let terms = Array(LearningEchoText.terms(in: trimmed).keys)
            let unindexed = papers
                .filter { indexByPaperID[$0.id] == nil && !unindexablePaperIDs.contains($0.id) }
                .map { ($0, Self.metadataOverlap(paper: $0, terms: terms, rawQuery: trimmed)) }
                .sorted { lhs, rhs in
                    if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                    return lhs.0.modifiedAt > rhs.0.modifiedAt
                }
            for (paper, _) in unindexed where indexBuildCount < maxIndexBuildsPerTurn {
                _ = await fullTextIndex(for: paper)
            }
            indexes = papers.compactMap { indexByPaperID[$0.id] }
            searchedPaperCount = papers.count
        }

        struct RankedPassage {
            var paper: Paper
            var hit: PaperSearchHit
        }

        let searchIndexes = indexes
        let rawHits = await Task.detached(priority: .userInitiated) {
            Self.rankedHits(query: trimmed, in: searchIndexes, limit: 6, perPaperLimit: 3)
        }.value
        let collected = rawHits.compactMap { paperID, hit in
            papersByID[paperID].map { RankedPassage(paper: $0, hit: hit) }
        }

        let topPassages = collected

        var handles: [String] = []
        var lines: [String] = []

        for entry in topPassages {
            let block = entry.hit.block
            let quote = Self.excerptForCitation(from: block.text, query: trimmed)
            let citation = PaperCitation(
                paperID: entry.paper.id,
                attachmentID: block.attachmentID,
                pageIndex: block.pageIndex,
                htmlSelector: block.htmlSelector,
                quotePrefix: quote
            )
            let label = Self.citationLabel(
                paper: entry.paper,
                fallbackTitle: entry.paper.title,
                pageIndex: block.pageIndex
            )
            let handle = registry.register(
                kind: .passage,
                label: label,
                paperTitle: entry.paper.title,
                citation: citation,
                quote: quote
            )
            handles.append(handle)

            let sectionInfo = block.sectionPath.isEmpty ? "" : " (§ \(block.sectionPath.joined(separator: " > ")))"
            let pageInfo = block.pageIndex.map { " p. \($0 + 1)" } ?? ""
            // Only the hit block is behind the handle; its neighbours are shown as context so
            // the model does not cite [sN] for a sentence the link would not lead to.
            var line = "[\(handle)] \"\(entry.paper.title)\"\(pageInfo)\(sectionInfo):\n\"\(Self.clip(block.text, limit: 600))\""
            let neighbours = (entry.hit.previousBlocks + entry.hit.nextBlocks).map(\.text).joined(separator: " … ")
            if !neighbours.isEmpty {
                line += "\n  Surrounding context (not covered by [\(handle)]): \"\(Self.clip(neighbours, limit: 300))\""
            }
            lines.append(line)
        }

        let summary = topPassages.isEmpty
            ? AppLocalization.localized("No matching passages found.")
            : AppLocalization.format("Verified %lld source passages.", Int64(topPassages.count))
        let observation = topPassages.isEmpty
            ? "No passages matched \"\(trimmed)\" across \(indexes.count) indexed of \(searchedPaperCount) papers."
            : "Verified passages (searched \(indexes.count) indexed of \(searchedPaperCount) papers):\n\n" + lines.joined(separator: "\n\n")

        return ResearchAgentToolExecutionOutput(
            step: ResearchAgentStep(
                tool: .searchPassages,
                title: AppLocalization.localized("Read source passages"),
                querySummary: trimmed,
                resultSummary: summary,
                registeredHandles: handles
            ),
            observationText: observation
        )
    }

    // MARK: - 5. read_writing_context

    private func executeReadWriting(
        writingIDString: String?,
        query: String?,
        registry: inout ResearchAgentCitationRegistry
    ) -> ResearchAgentToolExecutionOutput {
        writingLibrary.loadIfNeeded()
        let writings = writingLibrary.writings

        let targetWriting: WritingMetadata?
        if let rawID = writingIDString?.trimmingCharacters(in: .whitespacesAndNewlines),
           let uuid = UUID(uuidString: rawID) {
            targetWriting = writings.first { $0.id == uuid }
        } else if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            targetWriting = writings.first { $0.title.localizedCaseInsensitiveContains(q) }
                ?? writingLibrary.currentWriting
        } else {
            targetWriting = writingLibrary.currentWriting ?? writings.first
        }

        guard let writing = targetWriting,
              let markdown = try? writingLibrary.markdown(for: writing.id) else {
            return ResearchAgentToolExecutionOutput(
                step: ResearchAgentStep(
                    tool: .readWriting,
                    title: AppLocalization.localized("Checked writing draft"),
                    querySummary: query ?? AppLocalization.localized("Current writing"),
                    resultSummary: AppLocalization.localized("No open writing draft.")
                ),
                observationText: "No writing draft found."
            )
        }

        var handles: [String] = []
        let lookup = papersByID
        let writingCitations = writing.citations ?? []
        for cited in writingCitations.prefix(6) {
            let paper = lookup[cited.paperID]
            let title = paper?.title ?? "Cited Paper"
            let label = Self.citationLabel(paper: paper, fallbackTitle: title, pageIndex: cited.pageIndex)
            let targetCitation = PaperCitation(
                paperID: cited.paperID,
                attachmentID: cited.attachmentID,
                pageIndex: cited.pageIndex,
                htmlSelector: cited.htmlSelector,
                quotePrefix: cited.quotePrefix
            )
            let handle = registry.register(
                kind: .writing,
                label: label,
                paperTitle: title,
                citation: targetCitation,
                quote: cited.passage ?? cited.quotePrefix
            )
            handles.append(handle)
        }

        let displayTitle = writing.title.isEmpty ? "Untitled Writing" : writing.title
        let clippedBody = Self.clip(markdown, limit: 2_400)
        return ResearchAgentToolExecutionOutput(
            step: ResearchAgentStep(
                tool: .readWriting,
                title: AppLocalization.localized("Read writing draft"),
                querySummary: displayTitle,
                resultSummary: AppLocalization.format("%lld words · %lld citations", Int64(writing.wordCount), Int64(writingCitations.count)),
                registeredHandles: handles
            ),
            observationText: "Writing \"\(displayTitle)\" (writing_id: \(writing.id.uuidString)):\n\(clippedBody)"
        )
    }

    // MARK: - Full-Text Indexes

    /// Loads every stored, still-current index off the main thread, once per turn.
    private func loadStoredLibraryIndexes() async {
        guard !didLoadStoredLibraryIndexes else { return }
        didLoadStoredLibraryIndexes = true
        let sources = papers.compactMap { paper -> PaperFullTextIndexSource? in
            guard indexByPaperID[paper.id] == nil else { return nil }
            return fullTextSearchService.indexSource(paper: paper, attachments: attachmentsByPaperID[paper.id] ?? [])
        }
        let loaded = await Task.detached(priority: .userInitiated) {
            sources.compactMap { PaperFullTextSearchService.cachedIndex(for: $0) }
        }.value
        for index in loaded {
            indexByPaperID[index.paperID] = index
        }
    }

    /// The paper's index from this turn's cache or disk, otherwise built now; reading,
    /// building and parsing all happen off the main thread. At most `maxIndexBuildsPerTurn`
    /// papers are built per turn, since building parses the whole document.
    private func fullTextIndex(for paper: Paper) async -> PaperFullTextIndex? {
        if let cached = indexByPaperID[paper.id] { return cached }
        guard !unindexablePaperIDs.contains(paper.id) else { return nil }
        guard let source = fullTextSearchService.indexSource(
            paper: paper,
            attachments: attachmentsByPaperID[paper.id] ?? []
        ) else {
            unindexablePaperIDs.insert(paper.id)
            return nil
        }
        if let stored = await Task.detached(priority: .userInitiated, operation: {
            PaperFullTextSearchService.cachedIndex(for: source)
        }).value {
            indexByPaperID[paper.id] = stored
            return stored
        }
        guard indexBuildCount < maxIndexBuildsPerTurn else { return nil }
        indexBuildCount += 1
        if source.kind == .html {
            // Building writes block IDs into paper.html; let queued region edits land first.
            await HTMLRegionWriter.shared.waitForQueuedWrites()
        }
        let built = await Task.detached(priority: .userInitiated) {
            try? PaperFullTextSearchService.buildIndex(for: source)
        }.value
        if let built {
            indexByPaperID[paper.id] = built
        } else {
            unindexablePaperIDs.insert(paper.id)
        }
        return built
    }

    /// How well `text` covers the query, from 0 to 1: 1 when it contains the whole query,
    /// otherwise the share of the query's words it contains. One word in common is not enough
    /// for a query of several words (at least half must match), so a common word such as
    /// "model" does not pull in every note.
    nonisolated static func memoryMatchScore(text: String, query: String) -> Double {
        let haystack = text.lowercased()
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedQuery.isEmpty, !haystack.isEmpty else { return 0 }
        if haystack.contains(normalizedQuery) { return 1 }
        // Single words only; the word pairs `terms(in:)` also returns would double-count.
        let words = LearningEchoText.terms(in: query).keys.filter { !$0.contains(" ") }
        guard !words.isEmpty else { return 0 }
        let matched = words.filter { haystack.contains($0) }.count
        let coverage = Double(matched) / Double(words.count)
        let required = words.count == 1 ? 1.0 : 0.5
        return coverage >= required ? coverage : 0
    }

    /// Searches all indexes as one corpus, so term rarity is judged across the library rather
    /// than inside each paper (a single-paragraph paper would otherwise score every match the
    /// same), then keeps at most `perPaperLimit` passages per paper. Ties keep library order.
    nonisolated static func rankedHits(
        query: String,
        in indexes: [PaperFullTextIndex],
        limit: Int,
        perPaperLimit: Int
    ) -> [(UUID, PaperSearchHit)] {
        var paperByAttachment: [UUID: UUID] = [:]
        var blocks: [PaperSearchBlock] = []
        for index in indexes {
            for block in index.blocks {
                paperByAttachment[block.attachmentID] = index.paperID
                blocks.append(block)
            }
        }
        guard !blocks.isEmpty else { return [] }
        let corpus = PaperFullTextIndex(
            version: PaperFullTextIndex.currentVersion,
            paperID: UUID(),
            sourceFingerprint: "",
            blocks: blocks,
            createdAt: Date()
        )
        // The search caps topK at 12; take the most it gives, then spread across papers.
        let hits = PaperFullTextSearchService.search(query: query, in: corpus, topK: 12, adjacentBlockCount: 1)
        var perPaper: [UUID: Int] = [:]
        var result: [(UUID, PaperSearchHit)] = []
        for hit in hits {
            guard let paperID = paperByAttachment[hit.block.attachmentID] else { continue }
            guard perPaper[paperID, default: 0] < perPaperLimit else { continue }
            perPaper[paperID, default: 0] += 1
            result.append((paperID, hit))
            if result.count == limit { break }
        }
        return result
    }

    // MARK: - Formatting Helpers

    /// Collected passages beyond this many are left out of the prompt; the composer
    /// stops collecting at the same number.
    static let maxCollectedSelections = 8

    static func citationLabel(paper: Paper?, fallbackTitle: String, pageIndex: Int?) -> String {
        let year = paper?.publishedAt.map { Calendar(identifier: .gregorian).component(.year, from: $0) }
        return PaperCitation.label(
            authors: paper?.authors ?? [],
            title: paper?.title ?? fallbackTitle,
            year: year,
            pageIndex: pageIndex
        )
    }

    private static func metadataOverlap(paper: Paper, terms: [String], rawQuery: String) -> Double {
        let lower = "\(paper.title) \(paper.abstractText) \(paper.authors.joined(separator: " "))".lowercased()
        var score = 0.0
        if !rawQuery.isEmpty, lower.contains(rawQuery.lowercased()) {
            score += 5
        }
        for term in terms where lower.contains(term) {
            score += 1
        }
        return score
    }

    private static func excerptForCitation(from text: String, query: String) -> String {
        let cleaned = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard cleaned.count > 260 else { return cleaned }

        let terms = Array(LearningEchoText.terms(in: query).keys)
        let lower = cleaned.lowercased()
        if let firstTerm = terms.first(where: { lower.contains($0) }),
           let range = lower.range(of: firstTerm) {
            let offset = lower.distance(from: lower.startIndex, to: range.lowerBound)
            let startOffset = max(0, offset - 80)
            let startIndex = cleaned.index(cleaned.startIndex, offsetBy: startOffset)
            let endIndex = cleaned.index(startIndex, offsetBy: min(260, cleaned.distance(from: startIndex, to: cleaned.endIndex)))
            return String(cleaned[startIndex..<endIndex])
        }
        return String(cleaned.prefix(260))
    }

    private static func clip(_ text: String, limit: Int) -> String {
        let single = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard single.count > limit else { return single }
        return String(single.prefix(limit)) + "…"
    }
}
