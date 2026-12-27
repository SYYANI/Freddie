#if os(macOS)
import AppKit
import Foundation
import Observation
import SwiftData

/// The book a practice notebook belongs to.
struct PracticeBook: Equatable, Sendable {
    var id: UUID
    var title: String
}

/// A fix the model proposed for a failing cell, waiting for the reader to accept it.
struct PracticeFixProposal: Equatable, Sendable {
    var explanation: String
    var code: String
}

/// The practice notebook of the open book and the kernels that run it. One notebook per
/// book; each book gets its own kernel on the chosen runtime, and its variables survive
/// switching between books until the runtime is disconnected.
///
/// Generated code is never run by itself: the reader runs every cell.
@MainActor
@Observable
final class PracticeCenter {
    enum ConnectionState: Equatable {
        case disconnected
        case connecting(String)
        case connected
        case failed(String)
    }

    typealias Complete = @Sendable (
        LLMCompletionRequest,
        @escaping @Sendable (String) async -> Void
    ) async throws -> LLMCompletionResponse

    static let shared = PracticeCenter()

    private(set) var paperID: UUID?
    /// The book open in the frontmost main window, which the practice window follows.
    private(set) var followedBook: PracticeBook?
    private(set) var notebooks: [UUID: PracticeNotebook] = [:]
    private(set) var loadError: String?
    private(set) var connection: ConnectionState = .disconnected
    /// The runtime the kernels run on, such as "Colab · T4 GPU"; nil when disconnected.
    private(set) var runtimeDescription: String?
    private(set) var runningCellID: String?
    private(set) var queuedCellIDs: [String] = []
    private(set) var generatingCellIDs: Set<String> = []
    private(set) var fixingCellIDs: Set<String> = []
    private(set) var proposals: [String: PracticeFixProposal] = [:]
    var revealedSolutionIDs: Set<String> = []
    var errorMessage: String?
    /// A cell the pane should scroll to and focus, with a token so repeats are noticed.
    private(set) var scrollRequest: (cellID: String, token: Int)?
    private(set) var isGeneratingInstruction = false

    @ObservationIgnored private let store: PracticeNotebookStore?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let account: PracticeGoogleAccount
    @ObservationIgnored private let localServer: PracticeLocalJupyter
    @ObservationIgnored private let secrets: any PracticeSecretStorage
    @ObservationIgnored private let complete: Complete
    @ObservationIgnored private let trashFile: @MainActor (URL) throws -> Void
    @ObservationIgnored private let resolveRoute: (AppSettings, ModelContext) throws -> LLMModelRouteSnapshot
    @ObservationIgnored private let loadAPIKey: (LLMModelRouteSnapshot) throws -> String
    @ObservationIgnored private var kernels: [UUID: JupyterKernelClient] = [:]
    @ObservationIgnored private var connectedKind: PracticeRuntimeKind?
    @ObservationIgnored private var queue: [(paperID: UUID, cellID: String)] = []
    @ObservationIgnored private var queueWorker: Task<Void, Never>?
    @ObservationIgnored private var pendingClear: Set<String> = []
    @ObservationIgnored private var saveTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var generationTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var connectTask: Task<JupyterKernelClient, Error>?
    @ObservationIgnored private var scrollToken = 0
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?

    init(
        store: PracticeNotebookStore? = try? .standard(),
        defaults: UserDefaults = .standard,
        account: PracticeGoogleAccount? = nil,
        localServer: PracticeLocalJupyter? = nil,
        secrets: (any PracticeSecretStorage)? = nil,
        resolveRoute: @escaping (AppSettings, ModelContext) throws -> LLMModelRouteSnapshot = {
            try LLMRouteResolver().resolvePracticeRouteSnapshot(settings: $0, modelContext: $1)
        },
        loadAPIKey: @escaping (LLMModelRouteSnapshot) throws -> String = {
            try LLMRouteResolver().apiKey(for: $0)
        },
        complete: @escaping Complete = { request, onPartial in
            try await OpenAICompatibleLLMProvider().completeStreaming(request: request, onPartialText: onPartial)
        },
        trashFile: @escaping @MainActor (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        }
    ) {
        self.store = store
        self.defaults = defaults
        self.account = account ?? .shared
        self.localServer = localServer ?? .shared
        self.secrets = secrets ?? PracticeSecretStore()
        self.resolveRoute = resolveRoute
        self.loadAPIKey = loadAPIKey
        self.complete = complete
        self.trashFile = trashFile
        // Edits are saved 0.8 s after typing stops; quitting must not lose the last ones.
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveAll() }
        }
    }

    var notebook: PracticeNotebook? {
        paperID.flatMap { notebooks[$0] }
    }

    var isBusy: Bool {
        runningCellID != nil || !queuedCellIDs.isEmpty
    }

    func notebookURL(for paperID: UUID) -> URL? {
        store?.notebookURL(for: paperID)
    }

    // MARK: - Notebooks

    /// Records the book the reader switched to. Reads nothing from disk: switching papers
    /// is a hot path; the notebook loads when a practice view shows it.
    func follow(_ book: PracticeBook?) {
        guard followedBook != book else { return }
        followedBook = book
    }

    /// Shows the notebook of this book, loading it from disk the first time.
    func open(paperID: UUID, title: String) {
        if self.paperID != paperID, let previous = self.paperID {
            saveNow(previous)
        }
        self.paperID = paperID
        guard notebooks[paperID] == nil else {
            if notebooks[paperID]?.paperTitle != title, notebooks[paperID]?.isReadOnly == false {
                notebooks[paperID]?.paperTitle = title
            }
            return
        }
        do {
            notebooks[paperID] = try store?.load(paperID: paperID)
                ?? PracticeNotebook(paperID: paperID, paperTitle: title)
            loadError = nil
        } catch {
            // Do not replace a file that could not be read.
            loadError = error.localizedDescription
        }
    }

    private func mutate(_ paperID: UUID, save: Bool = true, _ change: (inout PracticeNotebook) -> Void) {
        guard var notebook = notebooks[paperID] else { return }
        change(&notebook)
        notebooks[paperID] = notebook
        if save { scheduleSave(paperID) }
    }

    private func mutateCell(_ paperID: UUID, _ cellID: String, save: Bool = true, _ change: (inout PracticeCell) -> Void) {
        mutate(paperID, save: save) { notebook in
            guard let index = notebook.cells.firstIndex(where: { $0.id == cellID }) else { return }
            change(&notebook.cells[index])
        }
    }

    /// Replaces a loaded notebook as it is, for tests that need outputs in it.
    func injectForTesting(_ notebook: PracticeNotebook, paperID: UUID, proposals: [String: PracticeFixProposal] = [:]) {
        notebooks[paperID] = notebook
        self.proposals.merge(proposals) { $1 }
    }

    @discardableResult
    func addCell(_ kind: PracticeCell.Kind, source: String = "", after cellID: String? = nil, focus: Bool = true) -> String? {
        guard let paperID, notebook?.isReadOnly == false else { return nil }
        let cell = PracticeCell(kind: kind, source: source)
        mutate(paperID) { notebook in
            if let cellID, let index = notebook.cells.firstIndex(where: { $0.id == cellID }) {
                notebook.cells.insert(cell, at: index + 1)
            } else {
                notebook.cells.append(cell)
            }
        }
        if focus { requestScroll(to: cell.id) }
        return cell.id
    }

    func updateSource(_ cellID: String, _ source: String) {
        guard let paperID, notebook?.isReadOnly == false else { return }
        mutateCell(paperID, cellID) { $0.source = source }
    }

    func deleteCell(_ cellID: String) {
        guard let paperID, notebook?.isReadOnly == false else { return }
        generationTasks[cellID]?.cancel()
        proposals[cellID] = nil
        mutate(paperID) { $0.cells.removeAll { $0.id == cellID } }
    }

    /// Empties the open book's notebook. The old file goes to the Trash first, so the
    /// cells can still be recovered; the kernel and its variables are left alone.
    func removeAllCells() {
        guard let paperID, let notebook, !notebook.isReadOnly, !notebook.cells.isEmpty else { return }
        let cellIDs = Set(notebook.cells.map(\.id))
        if let store {
            saveTasks[paperID]?.cancel()
            saveTasks[paperID] = nil
            let url = store.notebookURL(for: paperID)
            if FileManager.default.fileExists(atPath: url.path) {
                do {
                    try trashFile(url)
                } catch {
                    errorMessage = error.localizedDescription
                    return
                }
            }
        }
        for cellID in cellIDs {
            generationTasks[cellID]?.cancel()
            proposals[cellID] = nil
            pendingClear.remove(cellID)
        }
        revealedSolutionIDs.subtract(cellIDs)
        queue.removeAll { $0.paperID == paperID && cellIDs.contains($0.cellID) }
        publishQueue()
        mutate(paperID, save: false) { $0.cells = [] }
        saveNow(paperID)
    }

    func moveCell(_ cellID: String, by offset: Int) {
        guard let paperID, notebook?.isReadOnly == false else { return }
        mutate(paperID) { notebook in
            guard let index = notebook.cells.firstIndex(where: { $0.id == cellID }) else { return }
            let target = index + offset
            guard notebook.cells.indices.contains(target) else { return }
            notebook.cells.swapAt(index, target)
        }
    }

    func clearOutputs() {
        guard let paperID, notebook?.isReadOnly == false else { return }
        mutate(paperID) { notebook in
            for index in notebook.cells.indices {
                notebook.cells[index].outputs = []
                notebook.cells[index].executionCount = nil
            }
        }
    }

    func setKind(_ kind: PracticeCell.Kind, for cellID: String) {
        guard let paperID, notebook?.isReadOnly == false else { return }
        mutateCell(paperID, cellID) { cell in
            cell.kind = kind
            if kind != .code {
                cell.outputs = []
                cell.executionCount = nil
            }
        }
    }

    private func requestScroll(to cellID: String) {
        scrollToken &+= 1
        scrollRequest = (cellID, scrollToken)
    }

    func scheduleSave(_ paperID: UUID) {
        saveTasks[paperID]?.cancel()
        saveTasks[paperID] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            self?.saveNow(paperID)
        }
    }

    /// Writes the notebook if it has cells or already has a file.
    func saveNow(_ paperID: UUID) {
        saveTasks[paperID]?.cancel()
        saveTasks[paperID] = nil
        guard let store, let notebook = notebooks[paperID], !notebook.isReadOnly else { return }
        let exists = FileManager.default.fileExists(atPath: store.notebookURL(for: paperID).path)
        guard exists || !notebook.cells.isEmpty else { return }
        do {
            try store.save(notebook, paperID: paperID)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveAll() {
        for paperID in notebooks.keys { saveNow(paperID) }
    }

    // MARK: - Runtime

    var connectedRuntimeKind: PracticeRuntimeKind? {
        connectedKind
    }

    /// The kernel of this book, connecting the runtime and starting the kernel if needed.
    func kernel(for paperID: UUID) async throws -> JupyterKernelClient {
        let kind = PracticePreferences.runtimeKind(defaults)
        if let connectedKind, connectedKind != kind {
            await disconnect()
        }
        if let kernel = kernels[paperID], await kernel.isConnected {
            return kernel
        }
        if let connectTask { _ = try? await connectTask.value }
        if let kernel = kernels[paperID], await kernel.isConnected {
            return kernel
        }
        let task = Task { () -> JupyterKernelClient in
            let endpoint = try await self.endpoint(for: kind, paperID: paperID)
            self.connection = .connecting(AppLocalization.localized("Starting a Python kernel…"))
            let client = JupyterKernelClient(endpoint: endpoint)
            try await client.start()
            return client
        }
        connectTask = task
        defer { connectTask = nil }
        do {
            let client = try await task.value
            kernels[paperID] = client
            connectedKind = kind
            connection = .connected
            return client
        } catch {
            connection = error is CancellationError ? .disconnected : .failed(error.localizedDescription)
            throw error
        }
    }

    private func endpoint(for kind: PracticeRuntimeKind, paperID: UUID) async throws -> JupyterServerEndpoint {
        switch kind {
        case .local:
            connection = .connecting(AppLocalization.localized("Preparing the local Python environment…"))
            guard let store else { throw PracticeRuntimeError.noFreePort }
            try FileManager.default.createDirectory(at: store.directory(for: paperID), withIntermediateDirectories: true)
            let observer = Task { [weak self, localServer] in
                while !Task.isCancelled {
                    if case .preparing(let message) = localServer.state {
                        self?.connection = .connecting(message)
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            defer { observer.cancel() }
            var endpoint = try await localServer.start(notebookRoot: store.rootDirectory)
            endpoint.kernelPath = paperID.uuidString
            runtimeDescription = AppLocalization.localized("This Mac")
            return endpoint

        case .remote:
            connection = .connecting(AppLocalization.localized("Connecting to the Jupyter server…"))
            let text = defaults.string(forKey: PracticePreferences.remoteURLKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { throw PracticeRuntimeError.remoteNotConfigured }
            guard let url = URL(string: text.hasSuffix("/") ? text : text + "/"),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                throw JupyterClientError.invalidServerURL
            }
            let token = (try? secrets.load(account: PracticeSecretStore.remoteJupyterTokenAccount)) ?? nil
            runtimeDescription = url.host() ?? text
            return .token(token, baseURL: url)

        case .colab:
            guard account.isSignedIn else { throw PracticeRuntimeError.colabNotSignedIn }
            let client = account.colabClient()
            let spec = PracticePreferences.colabSpec(defaults)
            connection = .connecting(AppLocalization.localized("Checking your Colab runtime…"))
            var record: ColabRuntimeRecord?
            if let name = defaults.string(forKey: PracticePreferences.colabRuntimeNameKey) {
                record = try await client.getRuntime(name: name)
                if let existing = record, let existingSpec = existing.spec, existingSpec != spec {
                    // A different machine was chosen in Settings: release the old one.
                    try? await client.deleteRuntime(name: existing.name)
                    record = nil
                }
            }
            if record?.connection == nil {
                connection = .connecting(AppLocalization.format("Assigning a Colab runtime (%@)…", spec.displayName))
                let name = try await client.createRuntime(spec: spec, runtimeID: ColabAPIClient.makeRuntimeID())
                defaults.set(name, forKey: PracticePreferences.colabRuntimeNameKey)
                record = try await client.getRuntime(name: name)
            }
            guard let record, let info = record.connection else { throw ColabAPIError.missingConnectionInfo }
            let keeper = ColabConnectionKeeper(client: client, runtimeName: record.name, connection: info)
            runtimeDescription = "Colab · \((record.spec ?? spec).displayName)"
            return keeper.endpoint(baseURL: info.url)
        }
    }

    /// Shuts down every kernel. The local server and any Colab runtime stay assigned.
    func disconnect() async {
        connectTask?.cancel()
        clearQueue()
        let clients = kernels.values
        kernels = [:]
        connectedKind = nil
        connection = .disconnected
        runtimeDescription = nil
        for client in clients {
            await client.shutdown()
        }
    }

    /// Disconnects and hands the Colab runtime back, freeing its quota.
    func releaseColabRuntime() async {
        await disconnect()
        guard let name = defaults.string(forKey: PracticePreferences.colabRuntimeNameKey) else { return }
        do {
            try await account.colabClient().deleteRuntime(name: name)
            defaults.removeObject(forKey: PracticePreferences.colabRuntimeNameKey)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func interrupt() async {
        guard let paperID, let kernel = kernels[paperID] else { return }
        clearQueue(paperID: paperID)
        do { try await kernel.interrupt() } catch { errorMessage = error.localizedDescription }
    }

    func restartKernel() async {
        guard let paperID, let kernel = kernels[paperID] else { return }
        clearQueue(paperID: paperID)
        do {
            try await kernel.restart()
            connection = .connected
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Running

    func run(_ cellID: String) {
        guard let paperID else { return }
        enqueue(paperID: paperID, cellIDs: [cellID])
    }

    func runAll() {
        guard let paperID, let notebook else { return }
        enqueue(paperID: paperID, cellIDs: notebook.cells.filter { $0.kind == .code }.map(\.id))
    }

    /// Runs this cell and every code cell above it, for a fresh kernel.
    func runThrough(_ cellID: String) {
        guard let paperID, let notebook,
              let index = notebook.cells.firstIndex(where: { $0.id == cellID }) else { return }
        enqueue(paperID: paperID, cellIDs: notebook.cells[...index].filter { $0.kind == .code }.map(\.id))
    }

    private func enqueue(paperID: UUID, cellIDs: [String]) {
        for cellID in cellIDs where !queue.contains(where: { $0.paperID == paperID && $0.cellID == cellID }) {
            queue.append((paperID, cellID))
        }
        publishQueue()
        guard queueWorker == nil else { return }
        queueWorker = Task { [weak self] in
            await self?.drainQueue()
        }
    }

    private func publishQueue() {
        queuedCellIDs = queue.map(\.cellID)
    }

    private func clearQueue(paperID: UUID? = nil) {
        queue.removeAll { paperID == nil || $0.paperID == paperID }
        publishQueue()
    }

    private func drainQueue() async {
        defer { queueWorker = nil }
        while !queue.isEmpty {
            let item = queue.removeFirst()
            publishQueue()
            guard let cell = notebooks[item.paperID]?.cells.first(where: { $0.id == item.cellID }),
                  cell.kind == .code else { continue }
            let code = cell.source
            guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            runningCellID = item.cellID
            defer { runningCellID = nil }
            do {
                let kernel = try await kernel(for: item.paperID)
                pendingClear.remove(item.cellID)
                mutateCell(item.paperID, item.cellID, save: false) { cell in
                    cell.outputs = []
                    cell.executionCount = nil
                }
                let paperID = item.paperID
                let cellID = item.cellID
                let reply = try await kernel.execute(code) { [weak self] event in
                    await self?.apply(event, paperID: paperID, cellID: cellID)
                }
                mutateCell(item.paperID, item.cellID) { cell in
                    cell.executionCount = reply.executionCount ?? cell.executionCount
                }
                if reply.status != .ok {
                    // Like Jupyter's "run all": stop at the first failing cell.
                    clearQueue(paperID: item.paperID)
                }
            } catch {
                clearQueue()
                if error is CancellationError { continue }
                if let clientError = error as? JupyterClientError,
                   clientError == .connectionClosed || clientError == .notConnected {
                    kernels[item.paperID] = nil
                    connection = .failed(clientError.localizedDescription)
                } else if (error as? JupyterClientError) != .kernelRestarted {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func apply(_ event: JupyterExecutionEvent, paperID: UUID, cellID: String) {
        mutateCell(paperID, cellID, save: false) { cell in
            switch event {
            case .started(let count):
                cell.executionCount = count
            case .output(let output):
                if pendingClear.remove(cellID) != nil { cell.outputs = [] }
                // Consecutive prints to one stream read as one block.
                if case .stream(let name, let text) = output.kind,
                   let last = cell.outputs.last,
                   case .stream(let lastName, let lastText) = last.kind, lastName == name {
                    cell.outputs[cell.outputs.count - 1].kind = .stream(name: name, text: Self.applyingCarriageReturns(lastText + text))
                } else if case .stream(let name, let text) = output.kind {
                    cell.outputs.append(PracticeCellOutput(.stream(name: name, text: Self.applyingCarriageReturns(text))))
                } else {
                    cell.outputs.append(output)
                }
            case .updateDisplay(let output):
                guard let displayID = output.displayID else { return }
                for index in cell.outputs.indices where cell.outputs[index].displayID == displayID {
                    cell.outputs[index].kind = output.kind
                }
            case .clear(let wait):
                if wait {
                    pendingClear.insert(cellID)
                } else {
                    cell.outputs = []
                }
            }
        }
    }

    /// Progress bars rewrite their line with `\r`; keep only the last version of each line.
    nonisolated static func applyingCarriageReturns(_ text: String) -> String {
        guard text.contains("\r") else { return text }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { line in line.components(separatedBy: "\r").last(where: { !$0.isEmpty }) ?? "" }
            .joined(separator: "\n")
    }

    // MARK: - Agent

    /// Asks the model for code on a passage. The code lands in a new cell under a quote
    /// of the passage; the reader runs it.
    func generate(from seed: PracticeSelectionSeed, settings: AppSettings, modelContext: ModelContext) {
        open(paperID: seed.paperID, title: seed.paperTitle)
        guard notebook?.isReadOnly == false,
              let markdownID = addCell(.markdown, source: PracticePrompt.passageMarkdown(seed: seed, explanation: ""), focus: false),
              let codeID = addCell(.code, after: markdownID, focus: false) else { return }
        mutateCell(seed.paperID, codeID) { cell in
            cell.citation = seed.citation
            cell.quote = seed.quote
            cell.origin = seed.isExercise ? .exercise : .generated
        }
        requestScroll(to: markdownID)
        startGeneration(
            .passage(seed),
            paperID: seed.paperID,
            codeCellID: codeID,
            markdownCellID: markdownID,
            settings: settings,
            modelContext: modelContext
        )
    }

    /// Asks the model for code from a request typed in the pane, with the screen's text
    /// when the reader left it attached.
    func generate(
        instruction: String,
        screen: PracticeScreenContext? = nil,
        settings: AppSettings,
        modelContext: ModelContext
    ) {
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let paperID, !text.isEmpty, notebook?.isReadOnly == false,
              let markdownID = addCell(.markdown, source: "*\(text)*", focus: false),
              let codeID = addCell(.code, after: markdownID, focus: false) else { return }
        mutateCell(paperID, codeID) { $0.origin = .generated }
        requestScroll(to: markdownID)
        isGeneratingInstruction = true
        startGeneration(
            .instruction(text, screen: screen),
            paperID: paperID,
            codeCellID: codeID,
            markdownCellID: markdownID,
            instructionNote: "*\(text)*",
            settings: settings,
            modelContext: modelContext
        )
    }

    /// Asks the model to repair a cell that raised an error. The fix is a proposal.
    func proposeFix(for cellID: String, settings: AppSettings, modelContext: ModelContext) {
        guard let paperID, let cell = notebook?.cells.first(where: { $0.id == cellID }), cell.hasError else { return }
        let error = cell.outputs.filter(\.isError).map(\.plainText).joined(separator: "\n")
        let stderr = cell.outputs.compactMap { output -> String? in
            if case .stream("stderr", let text) = output.kind { return text }
            return nil
        }.joined()
        proposals[cellID] = nil
        fixingCellIDs.insert(cellID)
        let previous = previousCells(before: cellID, paperID: paperID)
        let bookTitle = notebook?.paperTitle ?? ""
        generationTasks[cellID] = Task { [weak self] in
            guard let self else { return }
            defer {
                fixingCellIDs.remove(cellID)
                generationTasks[cellID] = nil
            }
            do {
                let answer = try await ask(
                    .fix(code: cell.source, error: [stderr, error].filter { !$0.isEmpty }.joined(separator: "\n")),
                    paperID: paperID,
                    bookTitle: bookTitle,
                    previousCells: previous,
                    settings: settings,
                    modelContext: modelContext,
                    onPartial: { _ in }
                )
                proposals[cellID] = PracticeFixProposal(explanation: answer.explanation, code: answer.code)
            } catch is CancellationError {
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func acceptProposal(for cellID: String, run: Bool) {
        guard let proposal = proposals.removeValue(forKey: cellID) else { return }
        updateSource(cellID, proposal.code)
        if run { self.run(cellID) }
    }

    func discardProposal(for cellID: String) {
        proposals[cellID] = nil
    }

    /// Replaces an exercise's scaffold with its reference solution.
    func useSolution(for cellID: String) {
        guard let solution = notebook?.cells.first(where: { $0.id == cellID })?.solution else { return }
        updateSource(cellID, solution)
        revealedSolutionIDs.remove(cellID)
    }

    func cancelGeneration(_ cellID: String) {
        generationTasks[cellID]?.cancel()
    }

    private func previousCells(before cellID: String?, paperID: UUID) -> [PracticeCell] {
        guard let cells = notebooks[paperID]?.cells else { return [] }
        guard let cellID, let index = cells.firstIndex(where: { $0.id == cellID }) else { return cells }
        return Array(cells[..<index])
    }

    private func startGeneration(
        _ request: PracticeGenerationRequest,
        paperID: UUID,
        codeCellID: String,
        markdownCellID: String,
        instructionNote: String? = nil,
        settings: AppSettings,
        modelContext: ModelContext
    ) {
        generatingCellIDs.insert(codeCellID)
        let previous = previousCells(before: markdownCellID, paperID: paperID)
        let bookTitle = notebooks[paperID]?.paperTitle ?? ""
        generationTasks[codeCellID] = Task { [weak self] in
            guard let self else { return }
            defer {
                generatingCellIDs.remove(codeCellID)
                generationTasks[codeCellID] = nil
                isGeneratingInstruction = false
            }
            do {
                let answer = try await ask(
                    request,
                    paperID: paperID,
                    bookTitle: bookTitle,
                    previousCells: previous,
                    settings: settings,
                    modelContext: modelContext,
                    onPartial: { [weak self] text in
                        guard let code = PracticePrompt.partialCode(text) else { return }
                        self?.mutateCell(paperID, codeCellID, save: false) { $0.source = code }
                    }
                )
                mutateCell(paperID, codeCellID) { cell in
                    cell.source = answer.code
                    if case .passage(let seed) = request, seed.isExercise {
                        cell.solution = answer.solution
                    }
                }
                mutateCell(paperID, markdownCellID) { cell in
                    switch request {
                    case .passage(let seed):
                        cell.source = PracticePrompt.passageMarkdown(seed: seed, explanation: answer.explanation)
                    default:
                        let note = instructionNote ?? ""
                        cell.source = answer.explanation.isEmpty ? note : note + "\n\n" + answer.explanation
                    }
                }
                requestScroll(to: codeCellID)
            } catch {
                // Leave nothing half-made behind.
                let isEmpty = notebooks[paperID]?.cells.first(where: { $0.id == codeCellID })?.source
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
                if isEmpty {
                    mutate(paperID) { notebook in
                        notebook.cells.removeAll { $0.id == codeCellID || $0.id == markdownCellID }
                    }
                }
                if !(error is CancellationError), !Self.isCancellation(error) {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if case LLMProviderError.cancelled = error { return true }
        return (error as? URLError)?.code == .cancelled
    }

    private func ask(
        _ request: PracticeGenerationRequest,
        paperID: UUID,
        bookTitle: String,
        previousCells: [PracticeCell],
        settings: AppSettings,
        modelContext: ModelContext,
        onPartial: @escaping @MainActor (String) -> Void
    ) async throws -> PracticeGeneratedCode {
        let route = try resolveRoute(settings, modelContext)
        guard let baseURL = URL(string: route.baseURL) else { throw LLMRouteError.invalidBaseURL(route.baseURL) }
        let apiKey = try loadAPIKey(route)
        let languageName = TranslationTargetLanguage.supported
            .first { $0.code == settings.targetLanguage }?.nativeName ?? settings.targetLanguage
        let kernelState = await kernelState(for: paperID)
        let completion = LLMCompletionRequest(
            baseURL: baseURL,
            apiStyle: route.apiStyle,
            apiKey: apiKey,
            model: route.modelName,
            messages: PracticePrompt.messages(
                for: request,
                bookTitle: bookTitle,
                previousCells: previousCells,
                kernelState: kernelState,
                languageName: languageName
            ),
            temperature: route.temperature ?? route.apiStyle.samplingDefault(0.2),
            topP: route.topP,
            maxTokens: route.maxTokens,
            thinkingMode: route.thinkingMode,
            reasoningEffort: route.reasoningEffort,
            timeoutProfile: .translationDefault
        )
        let response = try await complete(completion) { text in
            await MainActor.run { onPartial(text) }
        }
        try Task.checkCancellation()
        guard let answer = PracticePrompt.parse(response.text) else {
            throw PracticeAgentError.noCode
        }
        return answer
    }

    /// The kernel's variables, when a kernel for this book is idle. Never starts one.
    private func kernelState(for paperID: UUID) async -> PracticeKernelState? {
        guard let kernel = kernels[paperID], await kernel.isConnected, runningCellID == nil else { return nil }
        let collected = PracticeTextCollector()
        let probe = Task {
            _ = try await kernel.execute(PracticeKernelState.probeCode, storeHistory: false) { event in
                if case .output(let output) = event, case .stream("stdout", let text) = output.kind {
                    collected.append(text)
                }
            }
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(8))
            try await kernel.interrupt()
        }
        _ = try? await probe.value
        timeout.cancel()
        return PracticeKernelState(probeOutput: collected.text)
    }
}

enum PracticeAgentError: LocalizedError {
    case noCode

    var errorDescription: String? {
        switch self {
        case .noCode:
            return AppLocalization.localized("The model's answer contained no Python code block.")
        }
    }
}

final class PracticeTextCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""

    func append(_ text: String) {
        lock.lock()
        buffer += text
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}
#endif
