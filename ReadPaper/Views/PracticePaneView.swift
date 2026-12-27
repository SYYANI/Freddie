import AppKit
import SwiftData
import SwiftUI

enum PracticePresentation {
    case inspector
    case window
}

/// The book's practice notebook: its cells and outputs, and the runtime they run on. Shown
/// in the inspector's Practice tab and in the practice window.
struct PracticePaneView: View {
    @Environment(\.localizationBundle) private var bundle
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var instruction = ""
    @State private var isInstructionFocused = false
    @State private var focusTokens: [String: Int] = [:]
    @State private var editingMarkdownIDs: Set<String> = []
    /// Whether typed requests carry the current screen; on until the reader takes it off.
    @State private var includesScreen = true
    @State private var isConfirmingRemoveAll = false
    @AppStorage(PracticePreferences.runtimeKindKey) private var runtimeKindRawValue = PracticeRuntimeKind.local.rawValue

    var book: PracticeBook?
    var center: PracticeCenter = .shared
    var presentation: PracticePresentation = .inspector
    var windowState: PracticeWindowState = .shared
    var onOpenCitation: (PaperCitation, String?) -> Void

    /// One editor per notebook: while the window is open the inspector steps aside.
    private var showsWindowPlaceholder: Bool {
        presentation == .inspector && windowState.isOpen
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsWindowPlaceholder {
                windowPlaceholder
            } else if let book {
                header
                Divider().opacity(0.55)
                if let message = center.loadError ?? center.errorMessage {
                    errorBanner(message)
                }
                notebookContent
                Divider().opacity(0.55)
                composer
                    .frame(maxWidth: contentMaxWidth)
                    .padding(12)
                    .frame(maxWidth: .infinity)
                    .task(id: book) {
                        center.open(paperID: book.id, title: book.title)
                    }
            } else {
                ReadPaperEmptyState(
                    String(localized: "Open a book to use Artifacts", bundle: bundle),
                    systemImage: "chevron.left.forwardslash.chevron.right",
                    prominence: .pane
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onDisappear { center.saveAll() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            center.saveAll()
        }
    }

    private var contentMaxWidth: CGFloat {
        presentation == .window ? PracticeWindowScene.contentMaxWidth : .infinity
    }

    private var windowPlaceholder: some View {
        // Only the icon: the buttons say what the placeholder is for.
        ReadPaperEmptyState(
            "",
            systemImage: "chevron.left.forwardslash.chevron.right",
            prominence: .pane,
            iconAccessibilityLabel: String(localized: "Artifacts in a Separate Window", bundle: bundle)
        ) {
            Button(String(localized: "Move Back Here", bundle: bundle)) {
                dismissWindow(id: PracticeWindowScene.id)
            }
            .readPaperPillButtonStyle()
            Button(String(localized: "Show Window", bundle: bundle)) {
                openWindow(id: PracticeWindowScene.id)
            }
            .readPaperPillButtonStyle(prominent: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Header

    private var runtimeKind: PracticeRuntimeKind {
        PracticeRuntimeKind(rawValue: runtimeKindRawValue) ?? .local
    }

    private func runtimeTitle(_ kind: PracticeRuntimeKind) -> String {
        switch kind {
        case .local: return String(localized: "This Mac", bundle: bundle)
        case .remote: return String(localized: "Jupyter Server", bundle: bundle)
        case .colab: return String(localized: "Google Colab", bundle: bundle)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            // Menu labels on macOS keep only text and images, so the dot sits outside.
            statusDot
            Menu {
                Picker(String(localized: "Run Code On", bundle: bundle), selection: $runtimeKindRawValue) {
                    ForEach(PracticeRuntimeKind.allCases) { kind in
                        Text(runtimeTitle(kind)).tag(kind.rawValue)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Button(String(localized: "Artifacts Settings…", bundle: bundle)) {
                    UserDefaults.standard.set("practice", forKey: TranslationSetupNavigation.selectedTabKey)
                    openSettings()
                }
            } label: {
                Text(statusTitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(statusHelp)

            if case .connecting = center.connection {
                ProgressView().controlSize(.small)
            }

            Spacer(minLength: 0)

            if center.isBusy {
                Button {
                    Task { await center.interrupt() }
                } label: {
                    Image(systemName: "stop.fill")
                }
                .buttonStyle(.borderless)
                .help(String(localized: "Interrupt", bundle: bundle))
            }

            Button {
                center.runAll()
            } label: {
                Image(systemName: "forward.end.fill")
            }
            .buttonStyle(.borderless)
            .disabled(center.notebook?.cells.contains { $0.kind == .code } != true)
            .help(String(localized: "Run All", bundle: bundle))

            if presentation == .inspector {
                Button {
                    openWindow(id: PracticeWindowScene.id)
                } label: {
                    Image(systemName: "macwindow")
                }
                .buttonStyle(.borderless)
                .help(String(localized: "Open in Separate Window", bundle: bundle))
                .accessibilityLabel(String(localized: "Open in Separate Window", bundle: bundle))
            }

            actionsMenu
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .frame(minHeight: 38)
    }

    private var statusDot: some View {
        Circle()
            .fill(statusColor)
            .frame(width: 7, height: 7)
    }

    private var statusColor: Color {
        switch center.connection {
        case .connected: return center.connectedRuntimeKind == runtimeKind ? .green : .orange
        case .connecting: return .orange
        case .failed: return .red
        case .disconnected: return .secondary.opacity(0.5)
        }
    }

    private var statusTitle: String {
        switch center.connection {
        case .connected where center.connectedRuntimeKind == runtimeKind:
            return center.runtimeDescription ?? runtimeTitle(runtimeKind)
        case .connecting(let message):
            return message
        case .failed:
            return AppLocalization.format("%@ · not connected", bundle: bundle, runtimeTitle(runtimeKind))
        default:
            return runtimeTitle(runtimeKind)
        }
    }

    private var statusHelp: String {
        switch center.connection {
        case .failed(let message): return message
        case .connected where center.connectedRuntimeKind != runtimeKind:
            return String(localized: "The next run switches to the runtime chosen here.", bundle: bundle)
        default: return String(localized: "Where Artifacts code runs", bundle: bundle)
        }
    }

    private var actionsMenu: some View {
        Menu {
            Button(String(localized: "Restart Kernel", bundle: bundle)) {
                Task { await center.restartKernel() }
            }
            .disabled(center.connection != .connected)
            Button(String(localized: "Clear All Outputs", bundle: bundle)) {
                center.clearOutputs()
            }
            Divider()
            Button(String(localized: "Disconnect", bundle: bundle)) {
                Task { await center.disconnect() }
            }
            .disabled(center.connection == .disconnected)
            if runtimeKind == .colab {
                Button(String(localized: "Release Colab Runtime", bundle: bundle)) {
                    Task { await center.releaseColabRuntime() }
                }
            }
            Divider()
            if let book, let url = center.notebookURL(for: book.id) {
                Button(String(localized: "Show Notebook in Finder", bundle: bundle)) {
                    center.saveNow(book.id)
                    if FileManager.default.fileExists(atPath: url.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } else {
                        NSWorkspace.shared.open(url.deletingLastPathComponent())
                    }
                }
                Button(String(localized: "Open Notebook in Default App", bundle: bundle)) {
                    center.saveNow(book.id)
                    NSWorkspace.shared.open(url)
                }
                .disabled(center.notebook?.cells.isEmpty != false)
            }
            Divider()
            Button(String(localized: "Remove All Cells…", bundle: bundle), role: .destructive) {
                isConfirmingRemoveAll = true
            }
            .disabled(center.notebook.map { $0.isReadOnly || $0.cells.isEmpty } ?? true)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(String(localized: "More", bundle: bundle))
        .confirmationDialog(
            String(localized: "Remove all cells from this Artifacts notebook?", bundle: bundle),
            isPresented: $isConfirmingRemoveAll
        ) {
            Button(String(localized: "Remove All", bundle: bundle), role: .destructive) {
                center.removeAllCells()
            }
        } message: {
            Text("The notebook file is moved to the Trash. Variables in the running kernel are kept.", bundle: bundle)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(8)
            Button {
                center.errorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: ReadPaperFontSize.caption, weight: .medium))
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(String(localized: "Dismiss", bundle: bundle))
        }
        .padding(10)
        .background(Color.orange.opacity(0.08))
    }

    // MARK: - Cells

    @ViewBuilder
    private var notebookContent: some View {
        if let notebook = center.notebook {
            if notebook.cells.isEmpty {
                ReadPaperEmptyState(
                    String(localized: "No artifacts yet", bundle: bundle),
                    message: String(localized: "Select a passage and choose Write Code, or describe what to try below.", bundle: bundle),
                    systemImage: "chevron.left.forwardslash.chevron.right",
                    prominence: .pane
                ) {
                    Button(String(localized: "New Code Cell", bundle: bundle)) {
                        addCell(.code, after: nil)
                    }
                    .readPaperPillButtonStyle()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            if notebook.isReadOnly {
                                Text("This notebook was saved by a newer version of Freddie. It is read-only here.", bundle: bundle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(notebook.cells) { cell in
                                cellView(cell, notebook: notebook)
                                    .id(cell.id)
                            }
                        }
                        .frame(maxWidth: contentMaxWidth)
                        .padding(presentation == .window ? 20 : 12)
                        .frame(maxWidth: .infinity)
                    }
                    .onChange(of: center.scrollRequest?.token) {
                        guard let request = center.scrollRequest else { return }
                        withAnimation(ReadPaperMotion.animation(.easeInOut(duration: 0.2))) {
                            proxy.scrollTo(request.cellID, anchor: .top)
                        }
                    }
                }
            }
        } else {
            Color.clear.frame(maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func cellView(_ cell: PracticeCell, notebook: PracticeNotebook) -> some View {
        switch cell.kind {
        case .code:
            PracticeCodeCellView(
                cell: cell,
                isReadOnly: notebook.isReadOnly,
                isRunning: center.runningCellID == cell.id,
                isQueued: center.queuedCellIDs.contains(cell.id),
                isGenerating: center.generatingCellIDs.contains(cell.id),
                isFixing: center.fixingCellIDs.contains(cell.id),
                proposal: center.proposals[cell.id],
                isSolutionRevealed: Binding(
                    get: { center.revealedSolutionIDs.contains(cell.id) },
                    set: { revealed in
                        if revealed { center.revealedSolutionIDs.insert(cell.id) } else { center.revealedSolutionIDs.remove(cell.id) }
                    }
                ),
                focusToken: focusTokens[cell.id] ?? 0,
                source: sourceBinding(cell.id),
                onRun: { center.run(cell.id) },
                onRunAndAdvance: { runAndAdvance(cell.id, in: notebook) },
                onRunThrough: { center.runThrough(cell.id) },
                onFix: { withSettings { center.proposeFix(for: cell.id, settings: $0, modelContext: modelContext) } },
                onAcceptProposal: { center.acceptProposal(for: cell.id, run: $0) },
                onDiscardProposal: { center.discardProposal(for: cell.id) },
                onUseSolution: { center.useSolution(for: cell.id) },
                onStopGenerating: { center.cancelGeneration(cell.id) },
                onMove: { center.moveCell(cell.id, by: $0) },
                onConvert: { center.setKind(.markdown, for: cell.id) },
                onInsertBelow: { addCell($0, after: cell.id) },
                onDelete: { center.deleteCell(cell.id) },
                // The passage cell right above already carries the anchor.
                onOpenCitation: isUnderItsPassage(cell, in: notebook)
                    ? nil
                    : cell.citation.map { citation in { onOpenCitation(citation, cell.quote) } }
            )
        case .markdown, .raw:
            PracticeMarkdownCellView(
                source: sourceBinding(cell.id),
                isEditing: Binding(
                    get: { editingMarkdownIDs.contains(cell.id) || cell.source.isEmpty },
                    set: { editing in
                        if editing { editingMarkdownIDs.insert(cell.id) } else { editingMarkdownIDs.remove(cell.id) }
                    }
                ),
                isReadOnly: notebook.isReadOnly,
                focusToken: focusTokens[cell.id] ?? 0,
                onMove: { center.moveCell(cell.id, by: $0) },
                onConvert: { center.setKind(.code, for: cell.id) },
                onInsertBelow: { addCell($0, after: cell.id) },
                onDelete: { center.deleteCell(cell.id) },
                onOpenCitation: onOpenCitation
            )
        }
    }

    private func isUnderItsPassage(_ cell: PracticeCell, in notebook: PracticeNotebook) -> Bool {
        guard let citation = cell.citation,
              let index = notebook.cells.firstIndex(where: { $0.id == cell.id }), index > 0,
              let passage = PracticePassageMarkdown(notebook.cells[index - 1].source) else { return false }
        return passage.citation.linkDestination == citation.linkDestination
    }

    private func sourceBinding(_ cellID: String) -> Binding<String> {
        Binding(
            get: { center.notebook?.cells.first { $0.id == cellID }?.source ?? "" },
            set: { center.updateSource(cellID, $0) }
        )
    }

    private func addCell(_ kind: PracticeCell.Kind, after cellID: String?) {
        guard let id = center.addCell(kind, after: cellID) else { return }
        if kind == .markdown { editingMarkdownIDs.insert(id) }
        focus(id)
    }

    private func focus(_ cellID: String) {
        focusTokens[cellID, default: 0] += 1
    }

    /// Shift-Return: run, then move to the next cell, adding one at the end like Jupyter.
    private func runAndAdvance(_ cellID: String, in notebook: PracticeNotebook) {
        center.run(cellID)
        guard let index = notebook.cells.firstIndex(where: { $0.id == cellID }) else { return }
        if let next = notebook.cells[(index + 1)...].first(where: { $0.kind == .code }) {
            focus(next.id)
        } else {
            addCell(.code, after: cellID)
        }
    }

    private func withSettings(_ action: (AppSettings) -> Void) {
        guard let settings = try? modelContext.fetch(FetchDescriptor<AppSettings>()).first else { return }
        action(settings)
    }

    // MARK: - Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            PracticeScreenChip(paperID: book?.id, isIncluded: $includesScreen)
            composerRow
        }
    }

    private var composerRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.secondary)
                TextField(
                    String(localized: "Describe code to try…", bundle: bundle),
                    text: $instruction,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .onSubmit(submitInstruction)
                .disabled(center.notebook?.isReadOnly != false)
                if center.isGeneratingInstruction {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .readPaperFieldWell()

            Menu {
                Button(String(localized: "Code Cell", bundle: bundle)) { addCell(.code, after: nil) }
                Button(String(localized: "Text Cell", bundle: bundle)) { addCell(.markdown, after: nil) }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(center.notebook?.isReadOnly != false)
            .help(String(localized: "Add Cell", bundle: bundle))
        }
    }

    private func submitInstruction() {
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // Read at send time: the chip may show a screen the reader has since scrolled past.
        let screen = includesScreen
            ? ReadingScreenModel.shared.focus(for: book?.id).map(PracticeScreenContext.init)
            : nil
        withSettings { settings in
            center.generate(instruction: text, screen: screen, settings: settings, modelContext: modelContext)
            instruction = ""
        }
    }
}

/// "Current screen · p. 44" above the composer, as an on/off pill: when on, the
/// original-side text on the reader's screen goes with the request.
private struct PracticeScreenChip: View {
    @Environment(\.localizationBundle) private var bundle
    var model: ReadingScreenModel = .shared
    let paperID: UUID?
    @Binding var isIncluded: Bool

    var body: some View {
        if let focus = model.focus(for: paperID) {
            Toggle(isOn: $isIncluded) {
                Label(title(for: focus), systemImage: "text.viewfinder")
            }
            .toggleStyle(PracticePillToggleStyle())
            .help(isIncluded
                  ? String(localized: "The text on the original side of the reader is sent with your request. Click to leave it out.", bundle: bundle)
                  : String(localized: "Click to send the text on the original side of the reader with your request.", bundle: bundle))
            .transition(.opacity)
        }
    }

    /// Just the page; the icon and the tooltip say it is the screen. HTML has no pages.
    private func title(for focus: ReadingFocus) -> String {
        focus.pageIndex.map { AppLocalization.format("p. %lld", bundle: bundle, $0 + 1) }
            ?? String(localized: "Current Screen", bundle: bundle)
    }
}

/// A pill with a small switch at its leading end. The knob springs across like the
/// system switch (and stretches while pressed); the track and pill tint fade with it.
/// Off, the pill rests on the quiet secondary fill (Antigravity's pale blue-gray), so on
/// reads as the stronger state. Under Reduce Motion the knob jumps and only colors fade.
private struct PracticePillToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        PracticePillToggle(configuration: configuration)
    }
}

private struct PracticePillToggle: View {
    let configuration: ToggleStyleConfiguration

    var body: some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            configuration.label
        }
        .buttonStyle(PracticePillToggleButtonStyle(isOn: configuration.isOn))
        // VoiceOver reads it as the switch it is, with its on/off state.
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

private struct PracticePillToggleButtonStyle: ButtonStyle {
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        PracticePillToggleBody(label: configuration.label, isOn: isOn, isPressed: configuration.isPressed)
    }
}

private struct PracticePillToggleBody<Label: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.pdfDisplayAppearance) private var displayAppearance
    @State private var isHovering = false

    let label: Label
    let isOn: Bool
    let isPressed: Bool

    private static var trackSize: CGSize { CGSize(width: 22, height: 13) }
    private static var knobDiameter: CGFloat { 9 }

    var body: some View {
        HStack(spacing: 7) {
            knobTrack
            label
                .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
        }
        .font(.system(size: ReadPaperFontSize.caption, weight: .medium))
        .padding(.leading, 5)
        .padding(.trailing, 10)
        .padding(.vertical, 4)
        .background(Capsule().fill(pillFill))
        .contentShape(Capsule())
        .onHover { isHovering = $0 }
        // Color only: these fade even under Reduce Motion.
        .animation(.easeOut(duration: 0.14), value: isOn)
        .animation(.easeOut(duration: 0.14), value: isHovering)
    }

    private var knobTrack: some View {
        let inset = (Self.trackSize.height - Self.knobDiameter) / 2
        // The knob stretches toward the side it is about to travel to while pressed.
        let knobWidth = Self.knobDiameter + (isPressed ? 3 : 0)
        let travel = Self.trackSize.width - knobWidth - inset * 2
        return Capsule()
            .fill(isOn ? Color.accentColor : Color.primary.opacity(0.2))
            .frame(width: Self.trackSize.width, height: Self.trackSize.height)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Color.white)
                    .frame(width: knobWidth, height: Self.knobDiameter)
                    .shadow(color: .black.opacity(0.18), radius: 0.6, y: 0.4)
                    .offset(x: inset + (isOn ? travel : 0))
                    // Movement: a spring, dropped under Reduce Motion.
                    .readPaperAnimation(.spring(response: 0.28, dampingFraction: 0.72), value: isOn)
                    .readPaperAnimation(.easeOut(duration: 0.12), value: isPressed)
            }
            .accessibilityHidden(true)
    }

    private var pillFill: Color {
        if isOn {
            return Color.accentColor.opacity(isPressed ? 0.2 : (isHovering ? 0.16 : 0.11))
        }
        return ReadPaperSecondaryFill.color(
            colorScheme: colorScheme,
            displayAppearance: displayAppearance,
            level: isPressed ? 2 : (isHovering ? 1 : 0)
        )
    }
}

// MARK: - Code cell

private struct PracticeCodeCellView: View {
    @Environment(\.localizationBundle) private var bundle
    @State private var isHovering = false
    @State private var isFocused = false

    let cell: PracticeCell
    let isReadOnly: Bool
    let isRunning: Bool
    let isQueued: Bool
    let isGenerating: Bool
    let isFixing: Bool
    let proposal: PracticeFixProposal?
    @Binding var isSolutionRevealed: Bool
    let focusToken: Int
    @Binding var source: String
    let onRun: () -> Void
    let onRunAndAdvance: () -> Void
    let onRunThrough: () -> Void
    let onFix: () -> Void
    let onAcceptProposal: (Bool) -> Void
    let onDiscardProposal: () -> Void
    let onUseSolution: () -> Void
    let onStopGenerating: () -> Void
    let onMove: (Int) -> Void
    let onConvert: () -> Void
    let onInsertBelow: (PracticeCell.Kind) -> Void
    let onDelete: () -> Void
    let onOpenCitation: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            editor
            if let solution = cell.solution {
                solutionView(solution)
            }
            if !cell.outputs.isEmpty {
                PracticeOutputsView(outputs: cell.outputs)
                    .padding(.horizontal, PracticeCellMetrics.textInset)
            }
            if cell.hasError, !isReadOnly, proposal == nil {
                fixRow
                    .padding(.horizontal, PracticeCellMetrics.textInset)
            }
            if let proposal {
                PracticeProposalView(original: cell.source, proposal: proposal, onAccept: onAcceptProposal, onDiscard: onDiscardProposal)
            }
        }
        .onHover { isHovering = $0 }
    }

    /// Execution count, origin and actions on one quiet line above the code, so nothing
    /// covers the first line of code.
    private var header: some View {
        HStack(spacing: 6) {
            status
            if let label = originLabel {
                Text(label)
            }
            if let onOpenCitation, let citation = cell.citation {
                PracticePassageAnchor(citation: citation, quote: cell.quote ?? citation.quotePrefix ?? "", isCompact: true, onOpen: onOpenCitation)
            }
            Spacer(minLength: 4)
            if isGenerating {
                Button(String(localized: "Stop", bundle: bundle), action: onStopGenerating)
                    .buttonStyle(.link)
            } else {
                Button(action: onRun) {
                    Image(systemName: "play.fill")
                }
                .buttonStyle(.borderless)
                .disabled(isRunning || isQueued)
                .help(String(localized: "Run Cell (⌘↩)", bundle: bundle))
                cellMenu
                    .opacity(isHovering || isFocused ? 1 : 0)
            }
        }
        .font(.system(size: ReadPaperFontSize.caption))
        .foregroundStyle(.secondary)
        .frame(height: 18)
        .padding(.horizontal, 2)
    }

    @ViewBuilder
    private var status: some View {
        if isGenerating {
            ProgressView().controlSize(.mini)
            Text("Writing code…", bundle: bundle)
        } else if isRunning {
            ProgressView().controlSize(.mini)
        } else {
            Text(verbatim: isQueued ? "[*]" : cell.executionCount.map { "[\($0)]" } ?? "[ ]")
                .font(.system(size: ReadPaperFontSize.caption, design: .monospaced))
                .foregroundStyle(.tertiary)
        }
    }

    private var originLabel: String? {
        guard !isGenerating else { return nil }
        switch cell.origin {
        case .exercise: return String(localized: "Exercise", bundle: bundle)
        case .generated: return String(localized: "Generated", bundle: bundle)
        case .written: return nil
        }
    }

    private var cellMenu: some View {
        Menu {
            Button(String(localized: "Run Cells Up to Here", bundle: bundle), action: onRunThrough)
            Divider()
            Button(String(localized: "Insert Code Cell Below", bundle: bundle)) { onInsertBelow(.code) }
            Button(String(localized: "Insert Text Cell Below", bundle: bundle)) { onInsertBelow(.markdown) }
            Divider()
            Button(String(localized: "Move Up", bundle: bundle)) { onMove(-1) }
            Button(String(localized: "Move Down", bundle: bundle)) { onMove(1) }
            Button(String(localized: "Convert to Text Cell", bundle: bundle), action: onConvert)
            Divider()
            Button(String(localized: "Delete Cell", bundle: bundle), role: .destructive, action: onDelete)
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(isReadOnly)
        .help(String(localized: "More", bundle: bundle))
    }

    private var editor: some View {
        PracticeCodeEditor(
            text: $source,
            isEditable: !isReadOnly && !isGenerating,
            focusToken: focusToken,
            onRun: onRun,
            onRunAndAdvance: onRunAndAdvance,
            onFocusChange: { isFocused = $0 }
        )
        .padding(.horizontal, PracticeCellMetrics.textInset)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous)
                .strokeBorder(
                    isFocused ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.06),
                    lineWidth: isFocused ? 1.5 : 0.5
                )
        )
    }

    private func solutionView(_ solution: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Button(isSolutionRevealed
                       ? String(localized: "Hide Solution", bundle: bundle)
                       : String(localized: "Show Solution", bundle: bundle)) {
                    isSolutionRevealed.toggle()
                }
                if isSolutionRevealed, !isReadOnly {
                    Button(String(localized: "Use Solution", bundle: bundle), action: onUseSolution)
                }
            }
            .buttonStyle(.link)
            .font(.caption)
            .padding(.horizontal, PracticeCellMetrics.textInset)
            if isSolutionRevealed {
                PracticeCodeEditor(text: .constant(solution), isEditable: false)
                    .padding(.horizontal, PracticeCellMetrics.textInset)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous)
                            .fill(Color.green.opacity(0.07))
                    )
            }
        }
    }

    private var fixRow: some View {
        HStack(spacing: 8) {
            if isFixing {
                ProgressView().controlSize(.small)
                Text("Looking for a fix…", bundle: bundle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button(String(localized: "Fix with Agent", bundle: bundle), action: onFix)
                    .readPaperPillButtonStyle()
                    .controlSize(.small)
            }
        }
    }
}

enum PracticeCellMetrics {
    /// Code, outputs and quotes share one left edge.
    static let textInset: CGFloat = 10
}

// MARK: - Fix proposal

/// A proposed fix shown as the lines it changes, not as the whole cell again.
private struct PracticeProposalView: View {
    @Environment(\.localizationBundle) private var bundle
    @State private var showsWholeCell = false

    let original: String
    let proposal: PracticeFixProposal
    let onAccept: (Bool) -> Void
    let onDiscard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !proposal.explanation.isEmpty {
                Text(proposal.explanation)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let lines = PracticeLineDiff.hunks(from: original, to: proposal.code)
            VStack(alignment: .leading, spacing: 0) {
                if showsWholeCell || lines.isEmpty {
                    PracticeCodeEditor(text: .constant(proposal.code), isEditable: false)
                        .padding(.horizontal, PracticeCellMetrics.textInset)
                        .padding(.vertical, 8)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            diffLine(line)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous)
                    .fill(Color.primary.opacity(0.035))
            )
            .clipShape(RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous))
            if !lines.isEmpty {
                Button(showsWholeCell
                       ? String(localized: "Show Changes Only", bundle: bundle)
                       : String(localized: "Show Whole Cell", bundle: bundle)) {
                    showsWholeCell.toggle()
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            HStack(spacing: 8) {
                Button(String(localized: "Discard", bundle: bundle), action: onDiscard)
                    .readPaperPillButtonStyle()
                Spacer(minLength: 0)
                Button(String(localized: "Replace", bundle: bundle)) { onAccept(false) }
                    .readPaperPillButtonStyle()
                Button(String(localized: "Replace and Run", bundle: bundle)) { onAccept(true) }
                    .readPaperPillButtonStyle(prominent: true)
            }
            .controlSize(.small)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: ReadPaperRadius.card, style: .continuous)
                .fill(Color.accentColor.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ReadPaperRadius.card, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func diffLine(_ line: PracticeLineDiff.Line) -> some View {
        switch line {
        case .context(let text), .added(let text), .removed(let text):
            let marker: String = switch line {
            case .added: "+"
            case .removed: "−"
            default: " "
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: marker)
                    .foregroundStyle(.secondary)
                Text(verbatim: text.isEmpty ? " " : text)
                    .foregroundStyle(line.isRemoved ? .secondary : .primary)
                    .strikethrough(line.isRemoved, color: .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: ReadPaperFontSize.caption, design: .monospaced))
            .padding(.horizontal, PracticeCellMetrics.textInset)
            .padding(.vertical, 1)
            .background(line.background)
        case .skipped(let count):
            Text(AppLocalization.format("⋯ %lld unchanged lines", bundle: bundle, count))
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, PracticeCellMetrics.textInset)
                .padding(.vertical, 3)
        }
    }
}

/// A line diff between a cell and a proposed fix, trimmed to the changes and one line
/// of context around them.
enum PracticeLineDiff {
    enum Line: Equatable {
        case context(String)
        case added(String)
        case removed(String)
        case skipped(Int)

        var isRemoved: Bool {
            if case .removed = self { return true }
            return false
        }

        var background: Color {
            switch self {
            case .added: return Color.green.opacity(0.12)
            case .removed: return Color.red.opacity(0.08)
            default: return .clear
            }
        }
    }

    /// Empty when nothing changed.
    static func hunks(from old: String, to new: String, context: Int = 1) -> [Line] {
        let oldLines = old.components(separatedBy: "\n")
        let newLines = new.components(separatedBy: "\n")
        let difference = newLines.difference(from: oldLines)
        guard !difference.isEmpty else { return [] }
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        // Walk both sides in order, emitting removals before the insertions that replace them.
        var all: [Line] = []
        var oldIndex = 0
        var newIndex = 0
        while oldIndex < oldLines.count || newIndex < newLines.count {
            if oldIndex < oldLines.count, removed.contains(oldIndex) {
                all.append(.removed(oldLines[oldIndex]))
                oldIndex += 1
            } else if newIndex < newLines.count, inserted.contains(newIndex) {
                all.append(.added(newLines[newIndex]))
                newIndex += 1
            } else {
                if newIndex < newLines.count { all.append(.context(newLines[newIndex])) }
                oldIndex += 1
                newIndex += 1
            }
        }
        // Keep `context` lines around each change; fold the rest.
        let changed = all.indices.filter { if case .context = all[$0] { return false } else { return true } }
        var keep = Set<Int>()
        for index in changed {
            for near in max(0, index - context)...min(all.count - 1, index + context) { keep.insert(near) }
        }
        var result: [Line] = []
        var skipped = 0
        for (index, line) in all.enumerated() {
            if keep.contains(index) {
                if skipped > 0 { result.append(.skipped(skipped)); skipped = 0 }
                result.append(line)
            } else {
                skipped += 1
            }
        }
        if skipped > 0 { result.append(.skipped(skipped)) }
        return result
    }
}

// MARK: - Text cell

private struct PracticeMarkdownCellView: View {
    @Environment(\.localizationBundle) private var bundle
    @State private var isHovering = false

    @Binding var source: String
    @Binding var isEditing: Bool
    let isReadOnly: Bool
    let focusToken: Int
    let onMove: (Int) -> Void
    let onConvert: () -> Void
    let onInsertBelow: (PracticeCell.Kind) -> Void
    let onDelete: () -> Void
    let onOpenCitation: (PaperCitation, String?) -> Void

    var body: some View {
        Group {
            if isEditing, !isReadOnly {
                VStack(alignment: .trailing, spacing: 4) {
                    PracticeCodeEditor(
                        text: $source,
                        highlightsPython: false,
                        focusToken: focusToken,
                        onRun: { isEditing = false },
                        onRunAndAdvance: { isEditing = false }
                    )
                    .padding(8)
                    .readPaperFieldWell(isFocused: true)
                    Button(String(localized: "Done", bundle: bundle)) { isEditing = false }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            } else {
                rendered
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        if !isReadOnly { isEditing = true }
                    }
                    .overlay(alignment: .topTrailing) {
                        if isHovering, !isReadOnly {
                            menu
                        }
                    }
            }
        }
        .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private var rendered: some View {
        if let passage = PracticePassageMarkdown(source) {
            VStack(alignment: .leading, spacing: 6) {
                PracticePassageAnchor(citation: passage.citation, quote: passage.quote) {
                    onOpenCitation(passage.citation, passage.quote)
                }
                if !passage.note.isEmpty {
                    markdown(passage.note)
                        .padding(.horizontal, 2)
                }
            }
        } else {
            markdown(source)
                .padding(.horizontal, 2)
        }
    }

    private func markdown(_ text: String) -> some View {
        ReadPaperMarkdownView(markdown: text, isCompact: true)
            .environment(\.openURL, OpenURLAction { url in
                if url.scheme?.lowercased() == PaperCitation.scheme,
                   let citation = PaperCitation(linkDestination: url.absoluteString) {
                    onOpenCitation(citation, PracticePassageMarkdown(source)?.quote)
                    return .handled
                }
                return .systemAction
            })
    }

    private var menu: some View {
        Menu {
            Button(String(localized: "Edit", bundle: bundle)) { isEditing = true }
            Button(String(localized: "Insert Code Cell Below", bundle: bundle)) { onInsertBelow(.code) }
            Divider()
            Button(String(localized: "Move Up", bundle: bundle)) { onMove(-1) }
            Button(String(localized: "Move Down", bundle: bundle)) { onMove(1) }
            Button(String(localized: "Convert to Code Cell", bundle: bundle), action: onConvert)
            Divider()
            Button(String(localized: "Delete Cell", bundle: bundle), role: .destructive, action: onDelete)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: ReadPaperFontSize.caption))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(4)
        .readPaperFloatingSurface(in: Capsule())
    }
}

/// A passage cell as Freddie writes it: a block quote of the passage, its citation line,
/// then the model's note. Other Markdown is shown as it is.
struct PracticePassageMarkdown: Equatable {
    var quote: String
    var label: String
    var citation: PaperCitation
    var note: String

    init?(_ markdown: String) {
        var lines = markdown.components(separatedBy: "\n")[...]
        var quoteLines: [String] = []
        var citationLine: String?
        while let line = lines.first, line.hasPrefix(">") {
            lines = lines.dropFirst()
            let body = line.dropFirst().trimmingCharacters(in: .whitespaces)
            if body.hasPrefix("— [") || body.hasPrefix("-- [") {
                citationLine = body
                break
            }
            if !body.isEmpty { quoteLines.append(body) }
        }
        guard let citationLine, !quoteLines.isEmpty,
              let match = citationLine.firstMatch(of: /\[(?<label>.+)\]\((?<target>readpaper:\/\/[^ )]+)(?: "(?<title>.*)")?\)/),
              let citation = PaperCitation(linkDestination: String(match.target), title: match.title.map(String.init))
        else { return nil }
        quote = Self.unescaped(quoteLines.joined(separator: " "))
        label = Self.unescaped(String(match.label))
        self.citation = citation
        note = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Undoes the backslash escapes `MarkdownEscaping` adds.
    static func unescaped(_ text: String) -> String {
        text.replacingOccurrences(of: #"\\([\\`*_{}\[\]()#+\-.!>|<~])"#, with: "$1", options: .regularExpression)
    }
}

/// A passage as a small anchor instead of its text: resting the pointer on it marks the
/// passage in the reader, clicking goes there.
struct PracticePassageAnchor: View {
    @Environment(\.localizationBundle) private var bundle
    @State private var isHovering = false

    let citation: PaperCitation
    let quote: String
    /// Only the icon, for a cell's header line.
    var isCompact = false
    let onOpen: () -> Void

    var body: some View {
        Button {
            PassagePreviewModel.shared.hide()
            onOpen()
        } label: {
            if isCompact {
                Image(systemName: "text.quote")
            } else {
                Label(title, systemImage: "text.quote")
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(isHovering ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.055))
                    )
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: ReadPaperFontSize.caption))
        .foregroundStyle(isHovering ? Color.accentColor : Color.secondary)
        .contentShape(Capsule())
        .onHover { inside in
            isHovering = inside
            if inside {
                PassagePreviewModel.shared.show(PassagePreviewRequest(
                    paperID: citation.paperID,
                    attachmentID: citation.attachmentID,
                    pageIndex: citation.pageIndex,
                    htmlSelector: citation.htmlSelector,
                    quote: quote
                ))
            } else {
                PassagePreviewModel.shared.hide()
            }
        }
        .onDisappear {
            if isHovering { PassagePreviewModel.shared.hide() }
        }
        .accessibilityLabel(title)
        .accessibilityHint(String(localized: "Shows the passage in the reader", bundle: bundle))
    }

    private var title: String {
        citation.pageIndex.map { AppLocalization.format("Passage · p. %lld", bundle: bundle, $0 + 1) }
            ?? String(localized: "Passage", bundle: bundle)
    }
}

// MARK: - Outputs

struct PracticeOutputsView: View {
    let outputs: [PracticeCellOutput]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(outputs) { output in
                PracticeOutputView(output: output)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PracticeOutputView: View {
    @Environment(\.localizationBundle) private var bundle
    @State private var showsTraceback = false
    let output: PracticeCellOutput

    static let maxCharacters = 20_000

    var body: some View {
        switch output.kind {
        case .stream(let name, let text):
            monospaced(text, color: name == "stderr" ? Color.orange : .primary)
        case .display(let data, _, _):
            if let image = PracticeImageCache.image(for: data) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: min(image.size.width, 600), alignment: .leading)
                    .contextMenu {
                        Button(String(localized: "Copy Image", bundle: bundle)) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.writeObjects([image])
                        }
                    }
            } else if let text = data["text/plain"]?.multilineText {
                monospaced(text, color: .primary)
            } else if let markdown = data["text/markdown"]?.multilineText {
                ReadPaperMarkdownView(markdown: markdown, isCompact: true)
            }
        case .error(let name, let value, let traceback):
            VStack(alignment: .leading, spacing: 4) {
                Text(value.isEmpty ? name : "\(name): \(value)")
                    .font(.system(size: ReadPaperFontSize.caption, design: .monospaced))
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                if !traceback.isEmpty {
                    DisclosureGroup(isExpanded: $showsTraceback) {
                        monospaced(traceback.map(PracticeANSI.strip).joined(separator: "\n"), color: .secondary)
                    } label: {
                        Text("Traceback", bundle: bundle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func monospaced(_ text: String, color: Color) -> some View {
        let shown = text.count > Self.maxCharacters
            ? String(text.suffix(Self.maxCharacters))
            : text
        return Text(shown.hasSuffix("\n") ? String(shown.dropLast()) : shown)
            .font(.system(size: ReadPaperFontSize.caption, design: .monospaced))
            .foregroundStyle(color)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Decoded plot images, so redrawing a cell does not decode its PNG again.
@MainActor
enum PracticeImageCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 60
        return cache
    }()

    static func image(for data: [String: PracticeJSON]) -> NSImage? {
        guard let encoded = (data["image/png"] ?? data["image/jpeg"])?.multilineText else { return nil }
        let key = "\(encoded.count)-\(encoded.prefix(48))-\(encoded.suffix(48))" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let bytes = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
              let image = NSImage(data: bytes) else { return nil }
        // Retina plots carry their logical size in the output metadata; halve otherwise-huge images.
        if image.size.width > 900 {
            image.size = NSSize(width: image.size.width / 2, height: image.size.height / 2)
        }
        cache.setObject(image, forKey: key)
        return image
    }
}
