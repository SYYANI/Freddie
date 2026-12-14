import Foundation

/// A highlight, underline or strikethrough on a saved web page. Like notes it is anchored
/// by the `rp-anchor:` path of the element where the marked text starts plus the text
/// itself, so it is drawn with a CSS highlight and `paper.html` is never changed.
struct HTMLAnnotationRecord: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var kind: PDFTextMarkupKind
    var color: PDFAnnotationColorPreset
    /// The element where the marked text starts, as a note anchor.
    var htmlSelector: String
    /// The marked text, whitespace collapsed as the page script reads it.
    var quote: String
    /// Up to `HTMLAnnotationRecord.affixLength` characters before and after the quote,
    /// which pick the right occurrence of a phrase repeated in the same element.
    var prefix: String
    var suffix: String
    var createdAt: Date
    var modifiedAt: Date

    static let affixLength = 32

    init(
        id: UUID = UUID(),
        kind: PDFTextMarkupKind,
        color: PDFAnnotationColorPreset,
        anchor: HTMLAnnotationAnchor,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.color = color
        htmlSelector = anchor.selector
        quote = anchor.quote
        prefix = anchor.prefix
        suffix = anchor.suffix
        self.createdAt = createdAt
        modifiedAt = createdAt
    }
}

/// What the page script reports for the current selection.
struct HTMLAnnotationAnchor: Codable, Equatable, Sendable {
    var selector: String
    var quote: String
    var prefix: String
    var suffix: String
}

struct HTMLAnnotationSidecar: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int
    var paperID: UUID
    var attachmentID: UUID
    var annotations: [HTMLAnnotationRecord]
    var modifiedAt: Date
}

/// Kept beside the page in `notes/html-annotations-{ATTACHMENT}.json`, next to the PDF
/// annotation sidecars. Not synced yet: sync only carries PDF annotations.
struct HTMLAnnotationStore {
    static let fileNamePrefix = "html-annotations-"

    var fileStore: PaperFileStore = PaperFileStore()

    static func fileName(_ attachmentID: UUID) -> String {
        "\(fileNamePrefix)\(attachmentID.uuidString).json"
    }

    func load(paperID: UUID, attachmentID: UUID) throws -> [HTMLAnnotationRecord] {
        let url = try fileStore.notesDirectoryForReading(for: paperID)
            .appendingPathComponent(Self.fileName(attachmentID))
        guard fileStore.fileManager.fileExists(atPath: url.path) else { return [] }
        let sidecar = try Self.decoder.decode(HTMLAnnotationSidecar.self, from: Data(contentsOf: url))
        guard sidecar.version <= HTMLAnnotationSidecar.currentVersion else {
            throw PDFAnnotationStoreError.unsupportedVersion(sidecar.version)
        }
        guard sidecar.paperID == paperID, sidecar.attachmentID == attachmentID else {
            throw PDFAnnotationStoreError.mismatchedScope
        }
        return sidecar.annotations
    }

    func save(_ annotations: [HTMLAnnotationRecord], paperID: UUID, attachmentID: UUID) throws {
        let url = try fileStore.notesDirectory(for: paperID).appendingPathComponent(Self.fileName(attachmentID))
        let sidecar = HTMLAnnotationSidecar(
            version: HTMLAnnotationSidecar.currentVersion,
            paperID: paperID,
            attachmentID: attachmentID,
            annotations: annotations,
            modifiedAt: Date()
        )
        try Self.encoder.encode(sidecar).write(to: url, options: .atomic)
    }

    /// A sidecar read without knowing its attachment, or nil when it cannot be used.
    static func sidecar(at url: URL) -> HTMLAnnotationSidecar? {
        guard let data = try? Data(contentsOf: url),
              let sidecar = try? decoder.decode(HTMLAnnotationSidecar.self, from: data),
              sidecar.version <= HTMLAnnotationSidecar.currentVersion else {
            return nil
        }
        return sidecar
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
