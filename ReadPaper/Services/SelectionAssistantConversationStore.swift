import Foundation

@MainActor
struct SelectionAssistantConversationStore {
    private struct Archive: Codable {
        var version: Int
        var conversations: [SelectionAssistantConversationSnapshot]
    }

    private struct FileStamp: Equatable {
        let modificationDate: Date?
        let fileSize: NSNumber?
        let exists: Bool
    }

    private struct CachedArchive {
        var stamp: FileStamp
        var archive: Archive
    }

    private static let cacheLimit = 32
    private static var archiveCache: [URL: CachedArchive] = [:]
    private static var archiveCacheOrder: [URL] = []

    private let fileStore: PaperFileStore

    init(fileStore: PaperFileStore = PaperFileStore()) {
        self.fileStore = fileStore
    }

    func conversation(
        paperID: UUID,
        selectionIdentity: String
    ) throws -> SelectionAssistantConversationSnapshot? {
        try loadArchive(paperID: paperID).conversations.first {
            $0.selectionIdentity == selectionIdentity
        }
    }

    func save(
        _ snapshot: SelectionAssistantConversationSnapshot,
        paperID: UUID
    ) throws {
        var archive = try loadArchive(paperID: paperID)
        let normalized = Self.normalized(snapshot)
        archive.conversations.removeAll { $0.selectionIdentity == normalized.selectionIdentity }
        archive.conversations.append(normalized)
        archive.conversations.sort { $0.modifiedAt > $1.modifiedAt }
        archive.conversations = Array(archive.conversations.prefix(50))
        let url = try archiveURL(paperID: paperID)
        let data = try JSONEncoder().encode(archive)
        try data.write(to: url, options: .atomic)
        Self.storeCachedArchive(archive, for: url, stamp: fileStamp(at: url))
    }

    /// Removes the conversation for one selection, and with it the history underline
    /// drawn from it. Learning events already derived from it stay in the learning log.
    func delete(paperID: UUID, selectionIdentity: String) throws {
        var archive = try loadArchive(paperID: paperID)
        let count = archive.conversations.count
        archive.conversations.removeAll { $0.selectionIdentity == selectionIdentity }
        guard archive.conversations.count != count else { return }
        let url = try archiveURL(paperID: paperID)
        let data = try JSONEncoder().encode(archive)
        try data.write(to: url, options: .atomic)
        Self.storeCachedArchive(archive, for: url, stamp: fileStamp(at: url))
    }

    func historyAnchors(
        paperID: UUID,
        attachmentID: UUID? = nil
    ) throws -> [SelectionAssistantHistoryAnchor] {
        Self.anchors(in: try loadArchive(paperID: paperID).conversations, attachmentID: attachmentID)
    }

    @concurrent
    nonisolated static func readHistory(for paperID: UUID) async -> [SelectionAssistantHistoryAnchor] {
        guard !Task.isCancelled,
              let url = try? PaperFileStore().notesDirectoryForReading(for: paperID)
                .appendingPathComponent(archiveFileName) else { return [] }
        return anchors(in: snapshots(at: url), attachmentID: nil)
    }

    nonisolated private static func anchors(
        in snapshots: [SelectionAssistantConversationSnapshot], attachmentID: UUID?
    ) -> [SelectionAssistantHistoryAnchor] {
        snapshots.compactMap { snapshot in
            let legacyAnchor = Self.legacyAnchor(from: snapshot.selectionIdentity)
            let quote = (snapshot.quote ?? legacyAnchor?.quote)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let quote, quote.isEmpty == false,
                  attachmentID == nil || (snapshot.attachmentID ?? legacyAnchor?.attachmentID) == attachmentID,
                  snapshot.pageIndex != nil || legacyAnchor?.pageIndex != nil ||
                    snapshot.htmlSelector?.isEmpty == false || legacyAnchor?.htmlSelector?.isEmpty == false else {
                return nil
            }
            return SelectionAssistantHistoryAnchor(
                selectionIdentity: snapshot.selectionIdentity,
                attachmentID: snapshot.attachmentID ?? legacyAnchor?.attachmentID,
                quote: quote,
                pageIndex: snapshot.pageIndex ?? legacyAnchor?.pageIndex,
                htmlSelector: snapshot.htmlSelector ?? legacyAnchor?.htmlSelector
            )
        }
    }

    private func loadArchive(paperID: UUID) throws -> Archive {
        let url = try archiveURL(paperID: paperID)
        let stamp = fileStamp(at: url)
        if let cached = Self.archiveCache[url], cached.stamp == stamp {
            return cached.archive
        }
        guard stamp.exists else {
            let empty = Archive(version: 1, conversations: [])
            Self.storeCachedArchive(empty, for: url, stamp: stamp)
            return empty
        }
        let archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: url))
        let resolved = archive.version == 1 ? archive : Archive(version: 1, conversations: [])
        Self.storeCachedArchive(resolved, for: url, stamp: stamp)
        return resolved
    }

    private func fileStamp(at url: URL) -> FileStamp {
        guard let attributes = try? fileStore.fileManager.attributesOfItem(atPath: url.path) else {
            return FileStamp(modificationDate: nil, fileSize: nil, exists: false)
        }
        return FileStamp(
            modificationDate: attributes[.modificationDate] as? Date,
            fileSize: attributes[.size] as? NSNumber,
            exists: true
        )
    }

    private static func storeCachedArchive(_ archive: Archive, for url: URL, stamp: FileStamp) {
        if archiveCache.updateValue(CachedArchive(stamp: stamp, archive: archive), forKey: url) == nil {
            archiveCacheOrder.append(url)
        }
        while archiveCacheOrder.count > cacheLimit {
            archiveCache[archiveCacheOrder.removeFirst()] = nil
        }
    }

    private func archiveURL(paperID: UUID) throws -> URL {
        try fileStore.notesDirectory(for: paperID)
            .appendingPathComponent(Self.archiveFileName)
    }

    nonisolated static let archiveFileName = "assistant-conversations-v1.json"

    /// The conversations in an archive file, for readers that work off the main actor.
    nonisolated static func snapshots(at url: URL) -> [SelectionAssistantConversationSnapshot] {
        guard let data = try? Data(contentsOf: url),
              let archive = try? JSONDecoder().decode(Archive.self, from: data),
              archive.version == 1 else {
            return []
        }
        return archive.conversations
    }

    private static func normalized(
        _ snapshot: SelectionAssistantConversationSnapshot
    ) -> SelectionAssistantConversationSnapshot {
        let turns = snapshot.turns.suffix(12).map { turn in
            SelectionAssistantConversationTurn(
                question: String(turn.question.prefix(1_000)),
                result: SelectionAssistantResult(
                    answer: String(turn.answer.prefix(8_000)),
                    sources: turn.result.sources.prefix(16).map { source in
                        AssistantSource(
                            id: source.id,
                            kind: source.kind,
                            title: source.title,
                            excerpt: String(source.excerpt.prefix(1_500)),
                            sectionPath: source.sectionPath,
                            attachmentID: source.attachmentID,
                            pageIndex: source.pageIndex,
                            htmlSelector: source.htmlSelector,
                            urlString: source.urlString,
                            isLowConfidence: source.isLowConfidence
                        )
                    },
                    scope: turn.result.scope,
                    warnings: Array(turn.result.warnings.prefix(4))
                )
            )
        }
        return SelectionAssistantConversationSnapshot(
            selectionIdentity: snapshot.selectionIdentity,
            attachmentID: snapshot.attachmentID,
            quote: snapshot.quote,
            pageIndex: snapshot.pageIndex,
            htmlSelector: snapshot.htmlSelector,
            action: snapshot.action,
            scope: snapshot.scope,
            turns: turns,
            modifiedAt: snapshot.modifiedAt
        )
    }

    nonisolated private static func legacyAnchor(from selectionIdentity: String) -> SelectionAssistantHistoryAnchor? {
        let fields = selectionIdentity.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
        guard fields.count == 4 else { return nil }
        let attachmentID = fields[0].isEmpty ? nil : UUID(uuidString: String(fields[0]))
        let pageIndex = Int(fields[1])
        let htmlSelector = fields[2].isEmpty ? nil : String(fields[2])
        let quote = String(fields[3])
        guard quote.isEmpty == false, pageIndex != nil || htmlSelector != nil else { return nil }
        return SelectionAssistantHistoryAnchor(
            selectionIdentity: selectionIdentity,
            attachmentID: attachmentID,
            quote: quote,
            pageIndex: pageIndex,
            htmlSelector: htmlSelector
        )
    }
}
