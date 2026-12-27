import Foundation

/// Any JSON value. Notebook files keep fields Freddie does not use (cell and notebook
/// metadata written by Jupyter, VS Code or Colab) so saving does not drop them.
enum PracticeJSON: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([PracticeJSON])
    case object([String: PracticeJSON])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([PracticeJSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: PracticeJSON].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            // Whole numbers (execution counts, image sizes) stay integers in the file.
            if value.rounded() == value, abs(value) < 1e15 {
                try container.encode(Int64(value))
            } else {
                try container.encode(value)
            }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var intValue: Int? {
        if case .number(let value) = self { return Int(value) }
        return nil
    }

    var objectValue: [String: PracticeJSON]? {
        if case .object(let value) = self { return value }
        return nil
    }

    subscript(key: String) -> PracticeJSON? {
        objectValue?[key]
    }

    /// Text that nbformat may store as one string or as a list of lines.
    var multilineText: String? {
        switch self {
        case .string(let value): return value
        case .array(let items):
            let lines = items.compactMap(\.stringValue)
            return lines.count == items.count ? lines.joined() : nil
        default: return nil
        }
    }

    static func multiline(_ text: String) -> PracticeJSON {
        .array(PracticeNotebook.splitLines(text).map(PracticeJSON.string))
    }
}

/// One output of a code cell, in nbformat 4 terms. Jupyter's IOPub messages carry the
/// same fields, so a kernel message becomes an output without translation.
struct PracticeCellOutput: Equatable, Sendable, Identifiable {
    enum Kind: Equatable, Sendable {
        case stream(name: String, text: String)
        /// `display_data` or, with an execution count, `execute_result`.
        case display(data: [String: PracticeJSON], metadata: [String: PracticeJSON], executionCount: Int?)
        case error(name: String, value: String, traceback: [String])
    }

    var id = UUID()
    var kind: Kind
    /// Set on outputs a later `update_display_data` may replace.
    var displayID: String?

    init(_ kind: Kind, displayID: String? = nil) {
        self.kind = kind
        self.displayID = displayID
    }

    static func == (lhs: PracticeCellOutput, rhs: PracticeCellOutput) -> Bool {
        lhs.kind == rhs.kind && lhs.displayID == rhs.displayID
    }

    var isError: Bool {
        if case .error = kind { return true }
        return false
    }

    /// Plain text of the output, for the model and for copying.
    var plainText: String {
        switch kind {
        case .stream(_, let text):
            return text
        case .display(let data, _, _):
            if let text = data["text/plain"]?.multilineText { return text }
            if data["image/png"] != nil || data["image/jpeg"] != nil { return "[image]" }
            return data["text/markdown"]?.multilineText ?? ""
        case .error(let name, let value, let traceback):
            let stripped = traceback.map(PracticeANSI.strip).joined(separator: "\n")
            return stripped.isEmpty ? "\(name): \(value)" : stripped
        }
    }

    init?(json: PracticeJSON) {
        guard let object = json.objectValue, let type = object["output_type"]?.stringValue else { return nil }
        switch type {
        case "stream":
            kind = .stream(
                name: object["name"]?.stringValue ?? "stdout",
                text: object["text"]?.multilineText ?? ""
            )
        case "display_data", "execute_result":
            kind = .display(
                data: object["data"]?.objectValue ?? [:],
                metadata: object["metadata"]?.objectValue ?? [:],
                executionCount: type == "execute_result" ? (object["execution_count"]?.intValue ?? 0) : nil
            )
        case "error":
            let traceback: [String]
            if case .array(let lines) = object["traceback"] {
                traceback = lines.compactMap(\.stringValue)
            } else {
                traceback = []
            }
            kind = .error(
                name: object["ename"]?.stringValue ?? "Error",
                value: object["evalue"]?.stringValue ?? "",
                traceback: traceback
            )
        default:
            return nil
        }
        displayID = nil
    }

    var json: PracticeJSON {
        switch kind {
        case .stream(let name, let text):
            return .object([
                "output_type": .string("stream"),
                "name": .string(name),
                "text": .multiline(text),
            ])
        case .display(let data, let metadata, let executionCount):
            var object: [String: PracticeJSON] = [
                "output_type": .string(executionCount == nil ? "display_data" : "execute_result"),
                "data": .object(data.mapValues(Self.storedMIMEValue)),
                "metadata": .object(metadata),
            ]
            if let executionCount {
                object["execution_count"] = .number(Double(executionCount))
            }
            return .object(object)
        case .error(let name, let value, let traceback):
            return .object([
                "output_type": .string("error"),
                "ename": .string(name),
                "evalue": .string(value),
                "traceback": .array(traceback.map(PracticeJSON.string)),
            ])
        }
    }

    /// nbformat stores text MIME values as line lists; base64 images and JSON stay as they are.
    private static func storedMIMEValue(_ value: PracticeJSON) -> PracticeJSON {
        if case .string(let text) = value, text.contains("\n") {
            return .multiline(text)
        }
        return value
    }
}

/// How a cell came to be, kept in its `metadata.freddie`.
enum PracticeCellOrigin: String, Codable, Sendable {
    case written
    case generated
    case exercise
}

struct PracticeCell: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case code
        case markdown
        case raw
    }

    var id: String
    var kind: Kind
    var source: String
    var outputs: [PracticeCellOutput]
    var executionCount: Int?
    /// Everything in the cell's metadata, including fields of other tools.
    var metadata: [String: PracticeJSON]

    init(
        id: String = PracticeCell.makeID(),
        kind: Kind,
        source: String,
        outputs: [PracticeCellOutput] = [],
        executionCount: Int? = nil,
        metadata: [String: PracticeJSON] = [:]
    ) {
        self.id = id
        self.kind = kind
        self.source = source
        self.outputs = outputs
        self.executionCount = executionCount
        self.metadata = metadata
    }

    /// nbformat 4.5 cell ids: 1–64 characters of letters, digits, `-` and `_`.
    static func makeID() -> String {
        String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12))
    }

    private var freddie: [String: PracticeJSON] {
        metadata["freddie"]?.objectValue ?? [:]
    }

    private mutating func setFreddie(_ key: String, _ value: PracticeJSON?) {
        var object = freddie
        object[key] = value
        metadata["freddie"] = object.isEmpty ? nil : .object(object)
    }

    /// The passage the cell was written for, as a `readpaper://` link.
    var citation: PaperCitation? {
        get {
            guard let link = freddie["citation"]?.stringValue else { return nil }
            return PaperCitation(linkDestination: link, title: freddie["quote"]?.stringValue)
        }
        set {
            setFreddie("citation", newValue.map { .string($0.linkDestination) })
        }
    }

    /// The selected passage, whole. The citation link only keeps its opening words.
    var quote: String? {
        get { freddie["quote"]?.stringValue }
        set { setFreddie("quote", newValue.map(PracticeJSON.string)) }
    }

    var origin: PracticeCellOrigin {
        get { freddie["origin"]?.stringValue.flatMap(PracticeCellOrigin.init(rawValue:)) ?? .written }
        set { setFreddie("origin", newValue == .written ? nil : .string(newValue.rawValue)) }
    }

    /// A reference solution for an exercise cell, hidden until the reader asks for it.
    var solution: String? {
        get { freddie["solution"]?.stringValue }
        set { setFreddie("solution", newValue.map(PracticeJSON.string)) }
    }

    var hasError: Bool {
        outputs.contains(where: \.isError)
    }

    init?(json: PracticeJSON) {
        guard let object = json.objectValue,
              let type = object["cell_type"]?.stringValue,
              let kind = Kind(rawValue: type) else { return nil }
        self.kind = kind
        id = object["id"]?.stringValue ?? Self.makeID()
        source = object["source"]?.multilineText ?? ""
        metadata = object["metadata"]?.objectValue ?? [:]
        if case .array(let items) = object["outputs"] {
            outputs = items.compactMap(PracticeCellOutput.init(json:))
        } else {
            outputs = []
        }
        executionCount = object["execution_count"]?.intValue
    }

    var json: PracticeJSON {
        var object: [String: PracticeJSON] = [
            "cell_type": .string(kind.rawValue),
            "id": .string(id),
            "metadata": .object(metadata),
            "source": .multiline(source),
        ]
        if kind == .code {
            object["outputs"] = .array(outputs.map(\.json))
            object["execution_count"] = executionCount.map { .number(Double($0)) } ?? .null
        }
        return .object(object)
    }
}

/// A practice notebook: one per book, stored as a standard `.ipynb` so Jupyter,
/// VS Code and Colab open it as it is.
struct PracticeNotebook: Equatable, Sendable {
    /// Freddie's own notebook metadata version (`metadata.freddie.version`).
    static let currentVersion = 1

    var cells: [PracticeCell]
    var metadata: [String: PracticeJSON]
    var nbformatMinor: Int
    /// Top-level fields this version does not use.
    var extraFields: [String: PracticeJSON]

    init(paperID: UUID, paperTitle: String) {
        cells = []
        nbformatMinor = 5
        extraFields = [:]
        metadata = [
            "kernelspec": .object([
                "name": .string("python3"),
                "display_name": .string("Python 3"),
                "language": .string("python"),
            ]),
            "language_info": .object(["name": .string("python")]),
            "freddie": .object([
                "version": .number(Double(Self.currentVersion)),
                "paperID": .string(paperID.uuidString),
                "paperTitle": .string(paperTitle),
            ]),
        ]
    }

    var version: Int {
        metadata["freddie"]?["version"]?.intValue ?? Self.currentVersion
    }

    /// A newer Freddie wrote this file: show it, but do not save over it.
    var isReadOnly: Bool {
        version > Self.currentVersion
    }

    var paperTitle: String? {
        get { metadata["freddie"]?["paperTitle"]?.stringValue }
        set {
            var freddie = metadata["freddie"]?.objectValue ?? [:]
            freddie["paperTitle"] = newValue.map(PracticeJSON.string)
            metadata["freddie"] = .object(freddie)
        }
    }

    init(data: Data) throws {
        let json = try JSONDecoder().decode(PracticeJSON.self, from: data)
        guard var object = json.objectValue else { throw PracticeNotebookError.notANotebook }
        guard object["nbformat"]?.intValue == 4 else { throw PracticeNotebookError.unsupportedFormat }
        nbformatMinor = object["nbformat_minor"]?.intValue ?? 5
        metadata = object["metadata"]?.objectValue ?? [:]
        if case .array(let items) = object["cells"] {
            cells = items.compactMap(PracticeCell.init(json:))
        } else {
            cells = []
        }
        for key in ["nbformat", "nbformat_minor", "metadata", "cells"] {
            object[key] = nil
        }
        extraFields = object
    }

    func encoded() throws -> Data {
        var object = extraFields
        object["nbformat"] = .number(4)
        // Cell ids need nbformat 4.5.
        object["nbformat_minor"] = .number(Double(max(nbformatMinor, 5)))
        object["metadata"] = .object(metadata)
        object["cells"] = .array(cells.map(\.json))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(PracticeJSON.object(object))
        data.append(0x0A)
        return data
    }

    /// Splits text the way nbformat stores it: every line keeps its newline but the last.
    static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if character == "\n" {
                lines.append(current)
                current = ""
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }
}

enum PracticeNotebookError: LocalizedError {
    case notANotebook
    case unsupportedFormat
    case readOnly

    var errorDescription: String? {
        switch self {
        case .notANotebook:
            return AppLocalization.localized("The Artifacts notebook file is not a Jupyter notebook.")
        case .unsupportedFormat:
            return AppLocalization.localized("Only Jupyter notebook format 4 is supported.")
        case .readOnly:
            return AppLocalization.localized("This Artifacts notebook was saved by a newer version of Freddie and is read-only.")
        }
    }
}

enum PracticeANSI {
    /// Removes terminal color codes from IPython tracebacks.
    static func strip(_ text: String) -> String {
        text.replacingOccurrences(
            of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]",
            with: "",
            options: .regularExpression
        )
    }
}

/// Reads and writes practice notebooks under `Application Support/ReadPaper/Artifacts/{paper UUID}/`.
/// Not in the paper's library folder: deleting a book keeps the code written for it,
/// just as writings survive their cited papers.
struct PracticeNotebookStore: Sendable {
    static let directoryName = "Artifacts"
    static let fileName = "practice.ipynb"

    let rootDirectory: URL

    init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
    }

    static func standard(fileStore: PaperFileStore = PaperFileStore()) throws -> PracticeNotebookStore {
        PracticeNotebookStore(
            rootDirectory: try fileStore.applicationSupportDirectory
                .appendingPathComponent(directoryName, isDirectory: true)
        )
    }

    func directory(for paperID: UUID) -> URL {
        rootDirectory.appendingPathComponent(paperID.uuidString, isDirectory: true)
    }

    func notebookURL(for paperID: UUID) -> URL {
        directory(for: paperID).appendingPathComponent(Self.fileName)
    }

    /// Nil when the book has no notebook yet.
    func load(paperID: UUID) throws -> PracticeNotebook? {
        let url = notebookURL(for: paperID)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try PracticeNotebook(data: Data(contentsOf: url))
    }

    func save(_ notebook: PracticeNotebook, paperID: UUID) throws {
        guard !notebook.isReadOnly else { throw PracticeNotebookError.readOnly }
        let directory = directory(for: paperID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try notebook.encoded().write(to: notebookURL(for: paperID), options: .atomic)
    }
}
