import Foundation

enum ResearchAgentStoreError: LocalizedError, Equatable {
    case threadNotFound(UUID)
    case unsupportedFutureVersion(Int)

    var errorDescription: String? {
        switch self {
        case .threadNotFound:
            return AppLocalization.localized("The agent conversation could not be found.")
        case .unsupportedFutureVersion:
            return AppLocalization.localized("This conversation was saved by a newer version of Freddie and cannot be modified.")
        }
    }
}

/// Persists all Research Agent threads as standalone JSON files under
/// `Application Support/ReadPaper/Agent/threads/{UUID}.json` with a cached `index.json`.
/// Never touches SwiftData so older app builds remain 100% store-compatible, and never
/// writes model prose into `LearningEventLog`.
final class ResearchAgentStore: @unchecked Sendable {
    private struct IndexPayload: Codable {
        /// 2: summaries carry the paper or writing a conversation started from. An index
        /// of another version is rebuilt from the thread files.
        static let currentVersion = 2
        var version: Int = Self.currentVersion
        var threads: [ResearchAgentThreadSummary]
    }

    let rootDirectoryURL: URL
    private let fileManager: FileManager
    private let lock = NSLock()

    init(rootDirectoryURL: URL? = nil, fileStore: PaperFileStore = PaperFileStore(), fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let rootDirectoryURL {
            self.rootDirectoryURL = rootDirectoryURL
        } else if let supportDir = try? fileStore.applicationSupportDirectory {
            self.rootDirectoryURL = supportDir.appendingPathComponent("Agent", isDirectory: true)
        } else {
            self.rootDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("ReadPaper-Agent", isDirectory: true)
        }
    }

    var threadsDirectoryURL: URL {
        rootDirectoryURL.appendingPathComponent("threads", isDirectory: true)
    }

    private var indexFileURL: URL {
        rootDirectoryURL.appendingPathComponent("index.json", isDirectory: false)
    }

    func threadFileURL(for id: UUID) -> URL {
        threadsDirectoryURL.appendingPathComponent("\(id.uuidString).json", isDirectory: false)
    }

    func listThreads() -> [ResearchAgentThreadSummary] {
        lock.lock()
        defer { lock.unlock() }

        let threadFiles = existingThreadFileURLs()
        if threadFiles.isEmpty {
            return []
        }

        if let indexData = try? Data(contentsOf: indexFileURL),
           let index = try? makeDecoder().decode(IndexPayload.self, from: indexData),
           index.version == IndexPayload.currentVersion,
           index.threads.count == threadFiles.count,
           !isIndexStale(indexURL: indexFileURL, threadFiles: threadFiles) {
            return Self.sorted(index.threads)
        }

        let rebuilt = rebuildIndexUnlocked(from: threadFiles)
        return rebuilt
    }

    func loadThread(id: UUID) throws -> ResearchAgentThread {
        lock.lock()
        defer { lock.unlock() }

        let url = threadFileURL(for: id)
        guard fileManager.fileExists(atPath: url.path) else {
            throw ResearchAgentStoreError.threadNotFound(id)
        }
        let data = try Data(contentsOf: url)
        return try makeDecoder().decode(ResearchAgentThread.self, from: data)
    }

    @discardableResult
    func createThread(
        title: String = "",
        seedContext: ResearchAgentSeedContext? = nil,
        now: Date = Date()
    ) throws -> ResearchAgentThread {
        let thread = ResearchAgentThread(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            isTitleEditedByUser: false,
            seedContext: seedContext,
            turns: [],
            createdAt: now,
            updatedAt: now
        )
        _ = try saveThread(thread)
        return thread
    }

    @discardableResult
    func saveThread(_ thread: ResearchAgentThread) throws -> ResearchAgentThreadSummary {
        lock.lock()
        defer { lock.unlock() }

        try ensureDirectories()
        let url = threadFileURL(for: thread.id)

        // Never overwrite a thread created by a newer schema version.
        if fileManager.fileExists(atPath: url.path),
           let existingData = try? Data(contentsOf: url),
           let existing = try? makeDecoder().decode(ResearchAgentThread.self, from: existingData),
           existing.version > ResearchAgentThread.currentVersion {
            throw ResearchAgentStoreError.unsupportedFutureVersion(existing.version)
        }

        let encoded = try makeEncoder().encode(thread)
        try encoded.write(to: url, options: .atomic)

        let summary = thread.summary
        var summaries = loadOrRebuildIndexUnlocked().filter { $0.id != thread.id }
        summaries.append(summary)
        summaries = Self.sorted(summaries)
        writeIndexUnlocked(summaries)
        return summary
    }

    @discardableResult
    func renameThread(id: UUID, title: String) throws -> ResearchAgentThreadSummary {
        var thread = try loadThread(id: id)
        guard thread.version <= ResearchAgentThread.currentVersion else {
            throw ResearchAgentStoreError.unsupportedFutureVersion(thread.version)
        }
        thread.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        thread.isTitleEditedByUser = !thread.title.isEmpty
        return try saveThread(thread)
    }

    func deleteThread(id: UUID) throws {
        lock.lock()
        defer { lock.unlock() }

        let url = threadFileURL(for: id)
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
        let remaining = loadOrRebuildIndexUnlocked().filter { $0.id != id }
        writeIndexUnlocked(remaining)
    }

    // MARK: - Private Helpers

    private func ensureDirectories() throws {
        try fileManager.createDirectory(at: threadsDirectoryURL, withIntermediateDirectories: true)
    }

    private func existingThreadFileURLs() -> [URL] {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: threadsDirectoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls.filter { $0.pathExtension.lowercased() == "json" }
    }

    private func isIndexStale(indexURL: URL, threadFiles: [URL]) -> Bool {
        guard let indexMod = (try? indexURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else {
            return true
        }
        for file in threadFiles {
            if let fileMod = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               fileMod > indexMod {
                return true
            }
        }
        return false
    }

    private func loadOrRebuildIndexUnlocked() -> [ResearchAgentThreadSummary] {
        let files = existingThreadFileURLs()
        if let indexData = try? Data(contentsOf: indexFileURL),
           let index = try? makeDecoder().decode(IndexPayload.self, from: indexData),
           index.version == IndexPayload.currentVersion,
           index.threads.count == files.count {
            return Self.sorted(index.threads)
        }
        return rebuildIndexUnlocked(from: files)
    }

    private func rebuildIndexUnlocked(from files: [URL]) -> [ResearchAgentThreadSummary] {
        let decoder = makeDecoder()
        var summaries: [ResearchAgentThreadSummary] = []
        for url in files {
            guard let data = try? Data(contentsOf: url),
                  let thread = try? decoder.decode(ResearchAgentThread.self, from: data) else {
                continue
            }
            summaries.append(thread.summary)
        }
        let sorted = Self.sorted(summaries)
        writeIndexUnlocked(sorted)
        return sorted
    }

    private func writeIndexUnlocked(_ summaries: [ResearchAgentThreadSummary]) {
        try? ensureDirectories()
        let payload = IndexPayload(threads: summaries)
        if let data = try? makeEncoder().encode(payload) {
            try? data.write(to: indexFileURL, options: .atomic)
        }
    }

    private static func sorted(_ summaries: [ResearchAgentThreadSummary]) -> [ResearchAgentThreadSummary] {
        summaries.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
