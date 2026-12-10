#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftData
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
    @State private var resolvedQuestionKeys: Set<String> = []
    @State private var threadPendingDeletion: ResearchAgentThreadSummary?
    @State private var threadBeingRenamed: ResearchAgentThreadSummary?
    @State private var renameDraft = ""
    @State private var showsHistoryPopover = false
    @State private var paneWidth: CGFloat = 420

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
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(center.threads) { summary in
                    sidebarThreadRow(summary)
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
                    .font(.callout.weight(isSelected ? .semibold : .regular))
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
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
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
                ForEach(center.threads) { summary in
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
                Divider()
            }
            Button(String(localized: "New Conversation", bundle: bundle)) {
                _ = center.startNewThread()
                isComposerFocused = true
            }
        } label: {
            HStack(spacing: 5) {
                Text(currentHeaderTitle)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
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
                            .font(.headline)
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
        ContentUnavailableView {
            Image(systemName: "sparkles.rectangle.stack")
                .font(.system(size: 32, weight: .regular))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 4)
                .accessibilityLabel(String(localized: "Agent in a Separate Window", bundle: bundle))
        } actions: {
            HStack(spacing: 8) {
                Button(String(localized: "Show Window", bundle: bundle)) {
                    openWindow(id: AgentWindowScene.id)
                }
                .readPaperPillButtonStyle(prominent: true)
                Button(String(localized: "Move Back Here", bundle: bundle)) {
                    dismissWindow(id: AgentWindowScene.id)
                }
                .readPaperPillButtonStyle()
            }
            .fixedSize()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

                        if let seed = center.pendingSeed, !center.isRunning {
                            pendingSeedCard(seed)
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
            composerBar
        }
    }

    private var emptyThreadWelcome: some View {
        let isWindow = presentation == .window
        return VStack(alignment: isWindow ? .center : .leading, spacing: 14) {
            VStack(alignment: isWindow ? .center : .leading, spacing: 6) {
                Text("Research Agent", bundle: bundle)
                    .font(.system(size: isWindow ? 28 : 20, weight: .medium, design: displayAppearance == .paper ? .serif : .default))
                    .tracking(isWindow ? -0.4 : -0.2)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(isWindow ? .center : .leading)

                Text("Ask across your papers, notes, and writings, with cited sources.", bundle: bundle)
                    .font(.system(size: isWindow ? 15 : 13))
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

    private func pendingSeedCard(_ seed: ResearchAgentSeedContext) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(seedPreviewLines(seed).enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                center.clearPendingSeed()
            } label: {
                Label(String(localized: "Remove", bundle: bundle), systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            #if os(macOS)
            .help(String(localized: "Remove", bundle: bundle))
            #endif
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accentColor.opacity(0.08))
        }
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

        return VStack(alignment: .leading, spacing: 10) {
            // Reader prompt
            Text(turn.prompt)
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                }

            // Bounded tool trace disclosure
            if !turn.steps.isEmpty {
                stepsDisclosure(turnID: turn.id, steps: turn.steps)
            }

            // Grounded Markdown answer with live `readpaper://` link handler
            if !turn.answerMarkdown.isEmpty {
                ReadPaperMarkdownView(markdown: turn.answerMarkdown)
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
                citationsSection(for: turn)
            }

            // External Web Sources (if any)
            if !turn.externalSources.isEmpty {
                externalSourcesSection(turn.externalSources)
            }
        }
    }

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
                        .font(.system(size: 9, weight: .bold))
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

    private func citationsSection(for turn: ResearchAgentTurn) -> some View {
        let citedSet = Set(turn.citedHandles)
        // Sources the answer does not cite are only what the agent looked at; say so rather
        // than presenting them as support for the answer.
        let showsConsultedOnly = turn.citedHandles.isEmpty
        let displayed = showsConsultedOnly
            ? Array(turn.citations.prefix(4))
            : turn.citations.filter { citedSet.contains($0.handle) }

        return VStack(alignment: .leading, spacing: 6) {
            if showsConsultedOnly {
                Text("Consulted, not cited in the answer", bundle: bundle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            ForEach(displayed) { item in
                HStack(alignment: .top, spacing: 8) {
                    Button {
                        onOpenCitation(item.citation, item.quote)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(item.label)
                                    .font(.caption.weight(.semibold))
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
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1)
                }
            }
        }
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
            if !center.pendingPrompt.isEmpty {
                Text(center.pendingPrompt)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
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
                ReadPaperMarkdownView(markdown: center.livePartialMarkdown)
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
            RoundedRectangle(cornerRadius: 8, style: .continuous)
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
                        .font(.system(size: 20))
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
                        .font(.system(size: 22))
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

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                Text(prompt)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background {
                Capsule()
                    .fill(Color.primary.opacity(isHovered ? 0.075 : 0.032))
            }
            .overlay {
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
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
