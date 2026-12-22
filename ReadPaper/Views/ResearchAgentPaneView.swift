#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftData
import SwiftStreamingMarkdown
import SwiftUI

enum ResearchAgentPresentation {
    case inspector
    case window
}

#if os(macOS)
@MainActor
@Observable
final class AgentWindowState {
    static let shared = AgentWindowState()

    private(set) var isOpen = false
    private(set) var focusRequest = 0

    @ObservationIgnored private var focusesComposerOnAppear = false
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var closeObserver: NSObjectProtocol?

    func windowDidAppear() {
        isOpen = true
        if focusesComposerOnAppear {
            focusesComposerOnAppear = false
            requestFocus()
        }
    }

    func windowDidDisappear() {
        if window?.isVisible != true {
            isOpen = false
        }
    }

    func track(_ window: NSWindow?) {
        guard let window, window !== self.window else { return }
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
        self.window = window
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isOpen = false
            }
        }
    }

    func requestFocus() {
        focusRequest &+= 1
    }

    func focusComposerWhenShown() {
        if isOpen {
            requestFocus()
        } else {
            focusesComposerOnAppear = true
        }
    }
}
#endif

/// Full persistent Agent conversation interface, used in both the Inspector's Agent tab
/// and the standalone Agent window on macOS.
struct ResearchAgentPaneView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.localizationBundle) private var bundle
    @Environment(\.pdfDisplayAppearance) private var displayAppearance
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openSettings) private var openSettings
    #endif


    var center: ResearchAgentCenter = .shared
    var presentation: ResearchAgentPresentation = .inspector
    var activePaper: Paper? = nil
    var onOpenCitation: (PaperCitation, String?) -> Void
    var onQuoteCitationInWriting: ((ResearchAgentCitation) -> Void)? = nil

    @FocusState private var isComposerFocused: Bool
    @State private var expandedStepTurnIDs: Set<UUID> = []
    /// Turns whose passage list is in the other state than its default (open for one or two).
    @State private var toggledPassageKeys: Set<String> = []
    @State private var resolvedQuestionKeys: Set<String> = []
    @State private var threadPendingDeletion: ResearchAgentThreadSummary?
    @State private var threadBeingRenamed: ResearchAgentThreadSummary?
    @State private var renameDraft = ""
    @State private var showsHistoryPopover = false
    @State private var paneWidth: CGFloat = 420
    @State private var isCollectedListExpanded = false
    @State private var answerMenuListenerBox = AnswerMenuListenerBox()
    @Environment(\.colorScheme) private var colorScheme

    private var showsWindowPlaceholder: Bool {
        #if os(macOS)
        return presentation == .inspector && AgentWindowState.shared.isOpen
        #else
        return false
        #endif
    }

    private var showsWindowSidebar: Bool {
        presentation == .window && paneWidth >= 640
    }

    var body: some View {
        Group {
            if showsWindowPlaceholder {
                #if os(macOS)
                windowPlaceholder
                #endif
            } else if showsWindowSidebar {
                HStack(spacing: 0) {
                    threadsSidebar
                        .frame(width: 224)
                    Divider()
                    conversationColumn(showsInlineHeader: false)
                }
            } else {
                conversationColumn(showsInlineHeader: presentation == .inspector)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
            if width > 0 {
                paneWidth = width
            }
        }
        #if os(macOS)
        .toolbar {
            windowToolbar
        }
        #endif
        .onAppear {
            center.loadIfNeeded()
        }
        .onChange(of: center.focusRequest) { _, _ in
            isComposerFocused = true
        }
        .confirmationDialog(
            String(localized: "Delete Conversation?", bundle: bundle),
            isPresented: Binding(
                get: { threadPendingDeletion != nil },
                set: { if !$0 { threadPendingDeletion = nil } }
            ),
            presenting: threadPendingDeletion
        ) { summary in
            Button(String(localized: "Delete", bundle: bundle), role: .destructive) {
                threadPendingDeletion = nil
                center.deleteThread(summary.id)
            }
            Button(String(localized: "Cancel", bundle: bundle), role: .cancel) {}
        } message: { summary in
            Text(AppLocalization.format(
                "“%@” will be permanently deleted.",
                bundle: bundle,
                displayTitle(of: summary)
            ))
        }
        .alert(
            String(localized: "Rename Conversation", bundle: bundle),
            isPresented: Binding(
                get: { threadBeingRenamed != nil },
                set: { if !$0 { threadBeingRenamed = nil } }
            ),
            presenting: threadBeingRenamed
        ) { summary in
            TextField(String(localized: "Title", bundle: bundle), text: $renameDraft)
            Button(String(localized: "Rename", bundle: bundle)) {
                center.renameThread(summary.id, to: renameDraft)
                threadBeingRenamed = nil
            }
            .keyboardShortcut(.defaultAction)
            Button(String(localized: "Cancel", bundle: bundle), role: .cancel) {}
        }
    }

    // MARK: - Window Sidebar & Header

    private var threadsSidebar: some View {
        ScrollView {
            let groups = ResearchAgentThreadGroup.groups(from: center.threads)
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(groups) { group in
                    // One group needs no heading: the list is already about it.
                    if groups.count > 1 {
                        Text(groupTitle(group))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 10)
                            .padding(.top, group.id == groups.first?.id ? 4 : 14)
                            .padding(.bottom, 2)
                            .help(groupTitle(group))
                    }
                    ForEach(group.threads) { summary in
                        sidebarThreadRow(summary)
                    }
                }
            }
            .padding(8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sidebarThreadRow(_ summary: ResearchAgentThreadSummary) -> some View {
        let isSelected = center.currentThread?.id == summary.id
        return Button {
            center.selectThread(summary.id)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(displayTitle(of: summary))
                    .font(.callout.weight(isSelected ? .medium : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(summary.updatedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            threadContextMenuItems(summary)
        }
    }

    private func inlineHeader() -> some View {
        HStack(spacing: 8) {
            threadSwitcherMenu

            Spacer(minLength: 6)

            Button {
                _ = center.startNewThread()
                isComposerFocused = true
            } label: {
                Label(String(localized: "New Conversation", bundle: bundle), systemImage: "plus.bubble")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            #if os(macOS)
            .help(String(localized: "New Conversation", bundle: bundle))
            #endif

            #if os(macOS)
            if presentation == .inspector {
                Button {
                    openWindow(id: AgentWindowScene.id)
                } label: {
                    Label(String(localized: "Open in Separate Window", bundle: bundle), systemImage: "macwindow")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help(String(localized: "Open in Separate Window", bundle: bundle))
            }
            #endif

            if let current = center.currentThread?.summary {
                Menu {
                    threadContextMenuItems(current)
                } label: {
                    Label(String(localized: "More", bundle: bundle), systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var threadSwitcherMenu: some View {
        Menu {
            if center.threads.isEmpty {
                Text("No Saved Conversations", bundle: bundle)
            } else {
                let groups = ResearchAgentThreadGroup.groups(from: center.threads)
                ForEach(groups) { group in
                    if groups.count > 1 {
                        Section(groupTitle(group)) {
                            threadMenuItems(group.threads)
                        }
                    } else {
                        threadMenuItems(group.threads)
                    }
                }
                Divider()
            }
            Button(String(localized: "New Conversation", bundle: bundle)) {
                _ = center.startNewThread()
                isComposerFocused = true
            }
        } label: {
            HStack(spacing: 5) {
                Text(currentHeaderTitle)
                    .font(.headline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: ReadPaperFontSize.glyph, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }

    @ViewBuilder
    private func threadContextMenuItems(_ summary: ResearchAgentThreadSummary) -> some View {
        Button(String(localized: "Rename…", bundle: bundle)) {
            renameDraft = summary.title
            threadBeingRenamed = summary
        }
        Divider()
        Button(String(localized: "Delete Conversation…", bundle: bundle), role: .destructive) {
            threadPendingDeletion = summary
        }
    }

    #if os(macOS)
    @ToolbarContentBuilder
    private var windowToolbar: some ToolbarContent {
        if presentation == .window {
            ToolbarItem(placement: .navigation) {
                Group {
                    if showsWindowSidebar {
                        Text(currentHeaderTitle)
                            .font(.headline.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else {
                        threadSwitcherMenu
                    }
                }
                .padding(.horizontal, 6)
            }
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.flexible)
            }
            ToolbarItemGroup {
                Button {
                    _ = center.startNewThread()
                    isComposerFocused = true
                } label: {
                    Label(String(localized: "New Conversation", bundle: bundle), systemImage: "plus.bubble")
                }
                .help(String(localized: "New Conversation", bundle: bundle))

                if let current = center.currentThread?.summary {
                    Menu {
                        threadContextMenuItems(current)
                    } label: {
                        Label(String(localized: "More", bundle: bundle), systemImage: "ellipsis.circle")
                    }
                    .menuIndicator(.hidden)
                }
            }
        }
    }

    private var windowPlaceholder: some View {
        ReadPaperEmptyState(
            "",
            systemImage: "sparkles.rectangle.stack",
            prominence: .pane,
            iconAccessibilityLabel: String(localized: "Agent in a Separate Window", bundle: bundle)
        ) {
            Button(String(localized: "Move Back Here", bundle: bundle)) {
                dismissWindow(id: AgentWindowScene.id)
            }
            .readPaperPillButtonStyle()
            Button(String(localized: "Show Window", bundle: bundle)) {
                openWindow(id: AgentWindowScene.id)
            }
            .readPaperPillButtonStyle(prominent: true)
        }
    }
    #endif

    // MARK: - Conversation Column

    private func conversationColumn(showsInlineHeader: Bool) -> some View {
        VStack(spacing: 0) {
            if showsInlineHeader {
                inlineHeader()
                Divider()
            }

            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let thread = center.currentThread, !thread.turns.isEmpty {
                            ForEach(thread.turns) { turn in
                                turnView(turn)
                                    .id(turn.id)
                            }
                        } else if !center.isRunning {
                            emptyThreadWelcome
                        }

                        if center.isRunning {
                            liveRunningTurnView
                                .id("agent-live-turn")
                        }

                        if let errorMessage = center.errorMessage {
                            errorBanner(errorMessage)
                        }
                    }
                    .padding(.horizontal, presentation == .window ? 32 : 16)
                    .padding(.vertical, presentation == .window ? 24 : 16)
                    .frame(maxWidth: presentation == .window ? 760 : .infinity, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .onChange(of: center.currentThread?.turns.count) { _, _ in
                    if let lastID = center.currentThread?.turns.last?.id {
                        withAnimation(.easeOut(duration: 0.2)) {
                            scrollProxy.scrollTo(lastID, anchor: .bottom)
                        }
                    }
                }
                .onChange(of: center.isRunning) { _, running in
                    if running {
                        withAnimation(.easeOut(duration: 0.2)) {
                            scrollProxy.scrollTo("agent-live-turn", anchor: .bottom)
                        }
                    }
                }
            }

            Divider()
            if let seed = center.pendingSeed {
                composerContext(seed)
            }
            composerBar
        }
    }

    private var emptyThreadWelcome: some View {
        let isWindow = presentation == .window
        return VStack(alignment: isWindow ? .center : .leading, spacing: 14) {
            VStack(alignment: isWindow ? .center : .leading, spacing: 6) {
                Text("Research Agent", bundle: bundle)
                    .font(.system(size: isWindow ? ReadPaperFontSize.hero : ReadPaperFontSize.title, weight: .medium))
                    .tracking(isWindow ? -0.4 : -0.2)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(isWindow ? .center : .leading)

                Text("Ask across your papers, notes, and writings, with cited sources.", bundle: bundle)
                    .font(.system(size: isWindow ? ReadPaperFontSize.emphasis : ReadPaperFontSize.body))
                    .lineSpacing(3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(isWindow ? .center : .leading)
                    .frame(maxWidth: isWindow ? 460 : nil, alignment: isWindow ? .center : .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: isWindow ? .center : .leading, spacing: 8) {
                if let paper = activePaper {
                    starterPromptButton(
                        String(localized: "How does this paper relate to my earlier notes?", bundle: bundle),
                        seed: ResearchAgentSeedContext(
                            entryPoint: .agentPane,
                            paperID: paper.id,
                            paperTitle: paper.title
                        )
                    )
                } else {
                    starterPromptButton(
                        String(localized: "Do newer papers answer my open questions?", bundle: bundle),
                        seed: ResearchAgentSeedContext(entryPoint: .agentPane)
                    )
                    starterPromptButton(
                        String(localized: "Compare the trade-offs in papers I read recently.", bundle: bundle),
                        seed: ResearchAgentSeedContext(entryPoint: .agentPane)
                    )
                }
            }
            .padding(.top, 4)
        }
        .padding(.top, isWindow ? 48 : 16)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: isWindow ? .center : .leading)
        .onAppear {
            if presentation == .window {
                isComposerFocused = true
            }
        }
    }

    private func starterPromptButton(_ prompt: String, seed: ResearchAgentSeedContext) -> some View {
        ResearchAgentStarterChip(prompt: prompt) {
            center.launch(
                prompt: prompt,
                seed: seed,
                startsNewThread: center.currentThread == nil || !(center.currentThread?.turns.isEmpty ?? true),
                modelContext: modelContext
            )
        }
    }

    /// What goes with the next message, just above the input box: the context of the entry
    /// it was launched from, passages the reader collected, and the part of an answer being
    /// followed up. Collected passages fold into one chip that counts them.
    @ViewBuilder
    private func composerContext(_ seed: ResearchAgentSeedContext) -> some View {
        let launchLines = seedPreviewLines(seed)
        let collected = seed.selections
        let excerpt = seed.followUpExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasExcerpt = !(excerpt?.isEmpty ?? true)
        if !launchLines.isEmpty || !collected.isEmpty || hasExcerpt {
            VStack(alignment: .leading, spacing: 8) {
                if !launchLines.isEmpty {
                    launchContextLine(launchLines)
                }

                if !collected.isEmpty || hasExcerpt {
                    HStack(spacing: 6) {
                        if !collected.isEmpty {
                            collectedPassagesChip(count: collected.count)
                        }
                        if let excerpt, hasExcerpt {
                            followUpChip(excerpt)
                        }
                    }
                }

                if isCollectedListExpanded, !collected.isEmpty {
                    collectedPassagesList(collected)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func launchContextLine(_ lines: [String]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(.leading, 8)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.16))
                    .frame(width: 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            removeButton {
                center.clearLaunchContext()
            }
        }
    }

    private func collectedPassagesChip(count: Int) -> some View {
        Button {
            withAnimation(ReadPaperMotion.animation(.easeOut(duration: 0.15))) {
                isCollectedListExpanded.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "text.quote")
                    .font(.system(size: ReadPaperFontSize.caption, weight: .medium))
                Text(AppLocalization.format("%lld passages", bundle: bundle, count))
                    .font(.system(size: ReadPaperFontSize.footnote, weight: .medium))
                    .monospacedDigit()
                Image(systemName: isCollectedListExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: ReadPaperFontSize.glyph, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(composerChipFill))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .help(String(localized: "Passages set aside for the next question. Option-click Ask Agent in the selection bar to add more.", bundle: bundle))
        #endif
        .accessibilityHint(Text("Shows or hides the collected passages", bundle: bundle))
    }

    private func followUpChip(_ excerpt: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "arrowshape.turn.up.left")
                .font(.system(size: ReadPaperFontSize.caption, weight: .medium))
                .foregroundStyle(.secondary)
            Text(verbatim: "“\(excerpt)”")
                .font(.system(size: ReadPaperFontSize.footnote))
                .lineLimit(1)
                .truncationMode(.tail)
            removeButton {
                center.clearFollowUp()
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .background(Capsule().fill(composerChipFill))
        .frame(maxWidth: 360, alignment: .leading)
        #if os(macOS)
        .help(excerpt)
        #endif
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(AppLocalization.format("Following up on “%@”", bundle: bundle, excerpt)))
    }

    /// Up to eight passages; past about four it scrolls instead of pushing the answer away.
    private func collectedPassagesList(_ collected: [ResearchAgentSelectionSeed]) -> some View {
        ViewThatFits(in: .vertical) {
            collectedPassageRows(collected)
            ScrollView {
                collectedPassageRows(collected)
            }
        }
        .frame(maxHeight: 200)
    }

    private func collectedPassageRows(_ collected: [ResearchAgentSelectionSeed]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(collected) { selection in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(selection.quote)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text(selection.paperTitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    removeButton {
                        center.removeCollectedSelection(selection.id)
                        if center.pendingSeed?.selections.isEmpty ?? true {
                            isCollectedListExpanded = false
                        }
                    }
                }
                .padding(.leading, 8)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.16))
                        .frame(width: 2)
                }
            }
        }
        .padding(.top, 2)
    }

    private func removeButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(String(localized: "Remove", bundle: bundle), systemImage: "xmark")
                .labelStyle(.iconOnly)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .help(String(localized: "Remove", bundle: bundle))
        #endif
    }

    private var composerChipFill: Color {
        ReadPaperSecondaryFill.color(colorScheme: colorScheme, displayAppearance: displayAppearance)
    }

    /// The context itself (quote, echoes, question, paragraph) stands in for a label.
    private func seedPreviewLines(_ seed: ResearchAgentSeedContext) -> [String] {
        func nonEmpty(_ text: String?) -> String? {
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        if let quote = nonEmpty(seed.selectionQuote) {
            return [quote]
        }
        if !seed.echoes.isEmpty {
            return seed.echoes.prefix(2).compactMap { nonEmpty($0.userText) ?? nonEmpty($0.quote) ?? nonEmpty($0.conceptName) }
        }
        if let question = nonEmpty(seed.openQuestion?.question) {
            return [question]
        }
        if let paragraph = nonEmpty(seed.writingParagraph) {
            return [paragraph]
        }
        return []
    }

    // MARK: - Completed Turn View

    private func turnView(_ turn: ResearchAgentTurn) -> some View {
        let quotesByDestination = Dictionary(
            turn.citations.map { ($0.citation.linkDestination, $0.quote) },
            uniquingKeysWith: { first, _ in first }
        )
        let rendered = ResearchAgentCitationChips.render(turn.answerMarkdown)

        return VStack(alignment: .leading, spacing: 10) {
            // What the question was attached to: part of an earlier answer, collected passages.
            turnAttachments(turn.seed, key: turn.id.uuidString)

            // Reader prompt
            Text(turn.prompt)
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background {
                    RoundedRectangle(cornerRadius: ReadPaperRadius.panel, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                }

            // Bounded tool trace disclosure
            if !turn.steps.isEmpty {
                stepsDisclosure(turnID: turn.id, steps: turn.steps)
            }

            // Grounded Markdown answer with live `readpaper://` link handler
            if !turn.answerMarkdown.isEmpty {
                ReadPaperMarkdownView(
                    markdown: rendered.markdown,
                    textContextMenu: answerTextMenu,
                    listener: answerMenuListener
                )
                    .environment(\.openURL, OpenURLAction { url in
                        if url.scheme?.lowercased() == PaperCitation.scheme,
                           let parsed = PaperCitation(linkDestination: url.absoluteString) {
                            let fullQuote = quotesByDestination[parsed.linkDestination] ?? parsed.linkTitle
                            onOpenCitation(parsed, fullQuote)
                            return .handled
                        }
                        return .systemAction
                    })
            }

            // Warnings
            ForEach(Array(turn.warnings.enumerated()), id: \.offset) { _, warning in
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            // Open Question Resolution Action
            if let oq = turn.openQuestionRef {
                openQuestionActionRow(oq)
            }

            // Verified Citations Cards
            if !turn.citations.isEmpty {
                citationsSection(for: turn, numbers: rendered.numbers)
            }

            // External Web Sources (if any)
            if !turn.externalSources.isEmpty {
                externalSourcesSection(turn.externalSources)
            }
        }
    }

    /// What the question was sent with: part of an earlier answer, collected passages. The
    /// passages are listed under a header that folds them (open by default for one or two),
    /// and each opens where it was selected.
    @ViewBuilder
    private func turnAttachments(_ seed: ResearchAgentSeedContext?, key: String) -> some View {
        let excerpt = seed?.followUpExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let collected = seed?.selections ?? []
        if !excerpt.isEmpty || !collected.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if !excerpt.isEmpty {
                    Text(verbatim: excerpt)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.leading, 8)
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(Color.primary.opacity(0.16))
                                .frame(width: 2)
                        }
                        .accessibilityLabel(Text(AppLocalization.format("Following up on “%@”", bundle: bundle, excerpt)))
                }
                if !collected.isEmpty {
                    let isExpanded = (collected.count <= 2) != toggledPassageKeys.contains(key)
                    Button {
                        withAnimation(ReadPaperMotion.animation(.easeOut(duration: 0.15))) {
                            if toggledPassageKeys.contains(key) {
                                toggledPassageKeys.remove(key)
                            } else {
                                toggledPassageKeys.insert(key)
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Label(
                                AppLocalization.format("%lld passages", bundle: bundle, collected.count),
                                systemImage: "text.quote"
                            )
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: ReadPaperFontSize.glyph, weight: .bold))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if isExpanded {
                        turnPassageRows(collected)
                    }
                }
            }
        }
    }

    private func turnPassageRows(_ collected: [ResearchAgentSelectionSeed]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(collected) { selection in
                Button {
                    onOpenCitation(selection.citation, selection.quote)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: selection.quote)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                        Text(verbatim: selection.paperTitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.leading, 8)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.16))
                            .frame(width: 2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .help(String(localized: "Open in Paper", bundle: bundle))
                #endif
            }
        }
    }

    /// Right-click on selected answer text: follow up on exactly that part.
    private var answerTextMenu: TextContextMenu {
        TextContextMenu(menuGroups: [
            TextContextMenuGroup(
                title: nil,
                image: nil,
                displayInline: true,
                items: [
                    TextContextMenuItem(
                        id: Self.followUpMenuItemID,
                        title: String(localized: "Follow Up on This", bundle: bundle)
                    )
                ]
            )
        ])
    }

    private var answerMenuListener: ReadPaperMarkdownMenuListener {
        answerMenuListenerBox.listener(for: center, followUpMenuItemID: Self.followUpMenuItemID)
    }

    private final class AnswerMenuListenerBox {
        private weak var boundCenter: ResearchAgentCenter?
        private var cached: ReadPaperMarkdownMenuListener?

        @MainActor
        func listener(for center: ResearchAgentCenter, followUpMenuItemID: String) -> ReadPaperMarkdownMenuListener {
            if let cached, boundCenter === center {
                return cached
            }
            let created = ReadPaperMarkdownMenuListener { [weak center] id, selectedText in
                guard id == followUpMenuItemID else { return }
                center?.followUp(onExcerpt: selectedText)
            }
            boundCenter = center
            cached = created
            return created
        }
    }

    private static let followUpMenuItemID = "readpaper.agent.followUp"

    private func stepsDisclosure(turnID: UUID, steps: [ResearchAgentStep]) -> some View {
        let isExpanded = expandedStepTurnIDs.contains(turnID)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if isExpanded {
                    expandedStepTurnIDs.remove(turnID)
                } else {
                    expandedStepTurnIDs.insert(turnID)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: ReadPaperFontSize.glyph, weight: .bold))
                    Text(AppLocalization.format("%lld steps", bundle: bundle, steps.count))
                        .font(.caption)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(steps) { step in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: iconName(for: step.tool))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .frame(width: 14)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(step.title): \(step.querySummary)")
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                Text(step.resultSummary)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(.leading, 12)
                .padding(.vertical, 4)
            }
        }
    }

    /// `numbers` are the chip numbers in the answer, by citation destination.
    private func citationsSection(for turn: ResearchAgentTurn, numbers: [String: Int]) -> some View {
        let citedSet = Set(turn.citedHandles)
        // Sources the answer does not cite are only what the agent looked at; say so rather
        // than presenting them as support for the answer.
        let showsConsultedOnly = turn.citedHandles.isEmpty
        let displayed = showsConsultedOnly
            ? Array(turn.citations.prefix(4))
            : turn.citations
                .filter { citedSet.contains($0.handle) }
                .enumerated()
                .sorted { lhs, rhs in
                    let left = numbers[lhs.element.citation.linkDestination] ?? Int.max
                    let right = numbers[rhs.element.citation.linkDestination] ?? Int.max
                    return left == right ? lhs.offset < rhs.offset : left < right
                }
                .map(\.element)

        return VStack(alignment: .leading, spacing: 6) {
            if showsConsultedOnly {
                Text("Consulted, not cited in the answer", bundle: bundle)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            ForEach(displayed) { item in
                HStack(alignment: .top, spacing: 8) {
                    Button {
                        onOpenCitation(item.citation, item.quote)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                if !showsConsultedOnly,
                                   let number = numbers[item.citation.linkDestination] {
                                    citationNumberChip(number)
                                }
                                Text(item.label)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Color.accentColor)
                                Text(item.paperTitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if let quote = item.quote, !quote.isEmpty {
                                Text(quote)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    #if os(macOS)
                    .help(String(localized: "Open in Paper", bundle: bundle))
                    #endif

                    if let onQuoteCitationInWriting, item.quote != nil {
                        Button {
                            onQuoteCitationInWriting(item)
                        } label: {
                            Image(systemName: "text.quote")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        #if os(macOS)
                        .help(String(localized: "Quote in Writing", bundle: bundle))
                        #endif
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background {
                    RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1)
                }
            }
        }
    }

    /// Matches the chips in the answer text (`ReadPaperMarkdownStyle`).
    private func citationNumberChip(_ number: Int) -> some View {
        Text(verbatim: "\(number)")
            .font(.system(size: ReadPaperFontSize.caption, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background {
                RoundedRectangle(cornerRadius: ReadPaperRadius.small, style: .continuous)
                    .fill(ReadPaperSecondaryFill.color(colorScheme: colorScheme, displayAppearance: displayAppearance))
            }
            .accessibilityHidden(true)
    }

    private func openQuestionActionRow(_ oq: ResearchAgentOpenQuestionRef) -> some View {
        let key = "\(oq.paperID.uuidString):\(oq.itemID)"
        let isResolved = resolvedQuestionKeys.contains(key)
        return HStack(spacing: 8) {
            Button {
                resolvedQuestionKeys.insert(key)
                Task {
                    await LearningOrganizer.shared.setResolved(true, itemID: oq.itemID, paperID: oq.paperID)
                }
            } label: {
                Label(
                    isResolved
                        ? String(localized: "Marked as Resolved", bundle: bundle)
                        : String(localized: "Mark Question Resolved", bundle: bundle),
                    systemImage: isResolved ? "checkmark.circle.fill" : "checkmark.circle"
                )
                .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderless)
            .disabled(isResolved)
            .foregroundStyle(isResolved ? .green : Color.accentColor)

            Spacer(minLength: 0)
        }
    }

    private func externalSourcesSection(_ sources: [ResearchAgentWebSource]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(sources) { src in
                if let url = URL(string: src.urlString) {
                    Link(destination: url) {
                        HStack(spacing: 5) {
                            Image(systemName: "globe")
                                .font(.caption2)
                            Text(src.title ?? url.host ?? src.urlString)
                                .font(.caption)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Live Running Turn

    private var liveRunningTurnView: some View {
        VStack(alignment: .leading, spacing: 10) {
            turnAttachments(center.runningSeed, key: "agent-live-turn")

            if !center.pendingPrompt.isEmpty {
                Text(center.pendingPrompt)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background {
                        RoundedRectangle(cornerRadius: ReadPaperRadius.panel, style: .continuous)
                            .fill(Color.primary.opacity(0.055))
                    }
            }

            if center.livePartialMarkdown.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    if case .runningTool(_, _, let tool, _) = center.liveProgress {
                        Image(systemName: iconName(for: tool))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(progressLabel(center.liveProgress))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                }
            } else {
                ReadPaperMarkdownView(markdown: ResearchAgentCitationChips.render(center.livePartialMarkdown).markdown)
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            #if os(macOS)
            if center.errorSuggestsSetup {
                Button(String(localized: "Settings…", bundle: bundle)) {
                    TranslationSetupNavigation.showQuickSetup(using: openSettings)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
            #endif
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous)
                .fill(Color.red.opacity(0.08))
        }
    }

    // MARK: - Composer Bar

    private var composerBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(
                String(localized: "Ask…", bundle: bundle),
                text: Binding(
                    get: { center.draftInput },
                    set: { center.draftInput = $0 }
                ),
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .lineLimit(1...5)
            .focused($isComposerFocused)
            .onSubmit {
                submitDraft()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .readPaperFieldWell(isFocused: isComposerFocused)

            if center.isRunning {
                Button {
                    center.cancelRun()
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: ReadPaperFontSize.title))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .help(String(localized: "Stop Generating", bundle: bundle))
                #endif
            } else {
                Button {
                    submitDraft()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: ReadPaperFontSize.title))
                        .foregroundStyle(
                            center.draftInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? Color.secondary.opacity(0.35)
                                : Color.primary
                        )
                }
                .buttonStyle(.plain)
                .disabled(center.draftInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                #if os(macOS)
                .help(String(localized: "Send", bundle: bundle))
                #endif
            }
        }
        .padding(12)
    }

    private func submitDraft() {
        let prompt = center.draftInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !center.isRunning else { return }
        center.send(prompt: prompt, modelContext: modelContext)
    }

    // MARK: - Display Helpers

    @ViewBuilder
    private func threadMenuItems(_ summaries: [ResearchAgentThreadSummary]) -> some View {
        ForEach(summaries) { summary in
            Button {
                center.selectThread(summary.id)
            } label: {
                if center.currentThread?.id == summary.id {
                    Label(displayTitle(of: summary), systemImage: "checkmark")
                } else {
                    Text(displayTitle(of: summary))
                }
            }
        }
    }

    private func groupTitle(_ group: ResearchAgentThreadGroup) -> String {
        switch group.kind {
        case .library:
            return String(localized: "Whole Library", bundle: bundle)
        case .paper:
            return group.title ?? String(localized: "Untitled Paper", bundle: bundle)
        case .writing:
            return group.title ?? String(localized: "Untitled Writing", bundle: bundle)
        }
    }

    private var currentHeaderTitle: String {
        if let thread = center.currentThread {
            let trimmed = thread.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return String(localized: "New Conversation", bundle: bundle)
    }

    private func displayTitle(of summary: ResearchAgentThreadSummary) -> String {
        let trimmed = summary.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "New Conversation", bundle: bundle) : trimmed
    }

    private func iconName(for tool: ResearchAgentToolKind) -> String {
        switch tool {
        case .recallMemory:
            return "dot.radiowaves.left.and.right"
        case .findPapers:
            return "books.vertical"
        case .readOutline:
            return "list.bullet.indent"
        case .searchPassages:
            return "doc.text.magnifyingglass"
        case .readWriting:
            return "square.and.pencil"
        }
    }

    /// What the Agent is doing right now, in the reader's terms: the query being looked up,
    /// not the step counter.
    private func progressLabel(_ progress: ResearchAgentProgress?) -> String {
        switch progress {
        case .none, .preparingContext, .planning:
            return String(localized: "Thinking…", bundle: bundle)
        case .runningTool(_, _, let tool, let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            // Paper and writing lookups carry an ID, which means nothing to the reader.
            if !trimmed.isEmpty, UUID(uuidString: trimmed) == nil {
                return trimmed
            }
            return tool == .readWriting
                ? String(localized: "Reading your writing…", bundle: bundle)
                : String(localized: "Searching your library…", bundle: bundle)
        case .synthesizing:
            return String(localized: "Writing answer…", bundle: bundle)
        }
    }
}

private struct ResearchAgentStarterChip: View {
    let prompt: String
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.pdfDisplayAppearance) private var displayAppearance
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: "sparkles")
                    .font(.system(size: ReadPaperFontSize.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                Text(prompt)
                    .font(.system(size: ReadPaperFontSize.body, weight: .medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background {
                Capsule()
                    .fill(ReadPaperSecondaryFill.color(
                        colorScheme: colorScheme,
                        displayAppearance: displayAppearance,
                        level: isHovered ? 1 : 0
                    ))
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        #endif
    }
}
