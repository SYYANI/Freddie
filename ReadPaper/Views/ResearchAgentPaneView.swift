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

    @Query(sort: \Paper.modifiedAt, order: .reverse) private var papers: [Paper]
    @Query(sort: \PaperAttachment.createdAt) private var attachments: [PaperAttachment]
    @Query(sort: \Note.modifiedAt, order: .reverse) private var notes: [Note]
    @Query private var settingsRows: [AppSettings]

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

    private var settings: AppSettings? {
        settingsRows.first
    }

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
                conversationColumn(showsInlineHeader: presentation == .inspector || !showsWindowSidebar)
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
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Conversations", bundle: bundle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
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
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            if center.threads.isEmpty {
                VStack(spacing: 8) {
                    Text("No Conversations Yet", bundle: bundle)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(12)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(center.threads) { summary in
                            sidebarThreadRow(summary)
                        }
                    }
                    .padding(8)
                }
            }
        }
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
                HStack(spacing: 6) {
                    Text(summary.updatedAt.formatted(date: .abbreviated, time: .shortened))
                    if summary.turnCount > 0 {
                        Text(verbatim: "·")
                        Text(AppLocalization.format("%lld turns", bundle: bundle, summary.turnCount))
                    }
                }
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
                threadSwitcherMenu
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
                Button(String(localized: "Move Back Here", bundle: bundle)) {
                    dismissWindow(id: AgentWindowScene.id)
                }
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
                    .padding(16)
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
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                Text("Research Companion", bundle: bundle)
                    .font(.headline)
            }

            Text("Investigates across your papers, echoes, outlines, open questions, and writings. Every claim cites verified library passages.", bundle: bundle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 8) {
                if let paper = activePaper {
                    starterPromptButton(
                        AppLocalization.format(
                            "How does “%@” relate to my earlier notes and highlights in other papers?",
                            bundle: bundle,
                            paper.title
                        ),
                        seed: ResearchAgentSeedContext(
                            entryPoint: .agentPane,
                            paperID: paper.id,
                            paperTitle: paper.title
                        )
                    )
                }
                starterPromptButton(
                    String(localized: "Check my open questions and see whether any newer papers in my library address them.", bundle: bundle),
                    seed: ResearchAgentSeedContext(entryPoint: .agentPane)
                )
                starterPromptButton(
                    String(localized: "Compare the main assumptions and trade-offs across the papers I read recently.", bundle: bundle),
                    seed: ResearchAgentSeedContext(entryPoint: .agentPane)
                )
            }
        }
        .padding(.vertical, 12)
    }

    private func starterPromptButton(_ prompt: String, seed: ResearchAgentSeedContext) -> some View {
        Button {
            center.launch(
                prompt: prompt,
                seed: seed,
                startsNewThread: center.currentThread == nil || !(center.currentThread?.turns.isEmpty ?? true),
                papers: papers,
                attachments: attachments,
                notes: notes,
                settings: settings,
                modelContext: modelContext
            )
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(prompt)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.quaternary.opacity(0.32))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pendingSeedCard(_ seed: ResearchAgentSeedContext) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(seedBadgeTitle(seed.entryPoint), systemImage: "link")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Spacer()
                Button {
                    center.clearPendingSeed()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if let quote = seed.selectionQuote, !quote.isEmpty {
                Text(quote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            } else if !seed.echoes.isEmpty {
                Text(AppLocalization.format("%lld echoes attached as context", bundle: bundle, seed.echoes.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let oq = seed.openQuestion {
                Text(oq.question)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            } else if let para = seed.writingParagraph, !para.isEmpty {
                Text(para)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accentColor.opacity(0.08))
        }
    }

    // MARK: - Completed Turn View

    private func turnView(_ turn: ResearchAgentTurn) -> some View {
        let quotesByDestination = Dictionary(
            turn.citations.map { ($0.citation.linkDestination, $0.quote) },
            uniquingKeysWith: { first, _ in first }
        )

        return VStack(alignment: .leading, spacing: 10) {
            // Reader prompt
            VStack(alignment: .leading, spacing: 4) {
                if let seed = turn.seed, seed.entryPoint != .agentPane {
                    Text(seedBadgeTitle(seed.entryPoint))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Text(turn.prompt)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.quaternary.opacity(0.35))
            }

            // Bounded tool trace disclosure
            if !turn.steps.isEmpty {
                stepsDisclosure(turnID: turn.id, steps: turn.steps, citationCount: turn.citations.count)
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

    private func stepsDisclosure(turnID: UUID, steps: [ResearchAgentStep], citationCount: Int) -> some View {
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
                    Text(AppLocalization.format(
                        "%1$lld search steps · %2$lld verified sources",
                        bundle: bundle,
                        steps.count,
                        citationCount
                    ))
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
        let displayed = turn.citedHandles.isEmpty
            ? Array(turn.citations.prefix(4))
            : turn.citations.filter { citedSet.contains($0.handle) }

        return VStack(alignment: .leading, spacing: 6) {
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
            Text("External Web Sources", bundle: bundle)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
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
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(.quaternary.opacity(0.35))
                    }
            }

            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(progressLabel(center.liveProgress))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
            }

            if !center.liveSteps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(center.liveSteps) { step in
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.green)
                            Text("\(step.title): \(step.querySummary)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }

            if !center.livePartialMarkdown.isEmpty {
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
            Button(String(localized: "Settings…", bundle: bundle)) {
                TranslationSetupNavigation.showQuickSetup(using: openSettings)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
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
                String(localized: "Ask across your papers, echoes, and writings…", bundle: bundle),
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
                                ? Color.secondary.opacity(0.4)
                                : Color.accentColor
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
        center.send(
            prompt: prompt,
            papers: papers,
            attachments: attachments,
            notes: notes,
            settings: settings,
            modelContext: modelContext
        )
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

    private func seedBadgeTitle(_ entryPoint: ResearchAgentEntryPoint) -> String {
        switch entryPoint {
        case .agentPane:
            return String(localized: "Agent", bundle: bundle)
        case .homeOmnibar:
            return String(localized: "From Home", bundle: bundle)
        case .homeOpenQuestion:
            return String(localized: "Open Question", bundle: bundle)
        case .readerEchoes:
            return String(localized: "From Echoes", bundle: bundle)
        case .readerSelection:
            return String(localized: "From Selection", bundle: bundle)
        case .writingCompanion:
            return String(localized: "From Writing", bundle: bundle)
        }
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

    private func progressLabel(_ progress: ResearchAgentProgress?) -> String {
        switch progress {
        case .none, .preparingContext:
            return String(localized: "Preparing context…", bundle: bundle)
        case .planning(let step, let maxSteps):
            return AppLocalization.format("Planning search (%1$lld/%2$lld)…", bundle: bundle, step, maxSteps)
        case .runningTool(_, _, let tool, _):
            switch tool {
            case .recallMemory:
                return String(localized: "Searching echoes & learning records…", bundle: bundle)
            case .findPapers:
                return String(localized: "Finding relevant papers in library…", bundle: bundle)
            case .readOutline:
                return String(localized: "Reading paper outline…", bundle: bundle)
            case .searchPassages:
                return String(localized: "Reading & verifying source passages…", bundle: bundle)
            case .readWriting:
                return String(localized: "Reading writing draft…", bundle: bundle)
            }
        case .synthesizing(let count, let webSearch):
            if webSearch {
                return String(localized: "Searching web & synthesizing answer…", bundle: bundle)
            }
            return AppLocalization.format("Synthesizing from %lld verified sources…", bundle: bundle, count)
        }
    }
}
