import AppKit
import SwiftUI

private enum SelectionAssistantLayout {
    static let resultCardMaximumWidth: CGFloat = 600
    static let resultCardMinimumWidth: CGFloat = 340
    static let resultCardMinimumHeight: CGFloat = 160
    static let resultCardAvailableWidthInset: CGFloat = 36
    static let resultCardAvailableHeightInset: CGFloat = 100
    static let resizedCardChromeHeight: CGFloat = 128
    static let questionFieldWidth: CGFloat = 360
    static let singleTurnConversationMaximumHeight: CGFloat = 360
    static let multiTurnConversationMaximumHeight: CGFloat = 600
}

enum SelectionAssistantResizeCorner: CaseIterable {
    case topLeading
    case topTrailing
    case bottomLeading
    case bottomTrailing

    fileprivate var horizontalMultiplier: CGFloat {
        switch self {
        case .topLeading, .bottomLeading: -2
        case .topTrailing, .bottomTrailing: 2
        }
    }

    fileprivate var verticalMultiplier: CGFloat {
        switch self {
        case .topLeading, .topTrailing: -1
        case .bottomLeading, .bottomTrailing: 1
        }
    }
}

enum SelectionAssistantResizeGeometry {
    static func proposedCardSize(
        startingSize: CGSize,
        dragTranslation: CGSize,
        corner: SelectionAssistantResizeCorner
    ) -> CGSize {
        CGSize(
            width: startingSize.width + dragTranslation.width * corner.horizontalMultiplier,
            height: startingSize.height + dragTranslation.height * corner.verticalMultiplier
        )
    }

    static func clampedCardSize(
        _ proposedSize: CGSize,
        availableSize: CGSize,
        minimumSize: CGSize
    ) -> CGSize {
        let maximumWidth = max(0, availableSize.width - SelectionAssistantLayout.resultCardAvailableWidthInset)
        let maximumHeight = max(0, availableSize.height - SelectionAssistantLayout.resultCardAvailableHeightInset)
        let effectiveMinimumWidth = min(minimumSize.width, maximumWidth)
        let effectiveMinimumHeight = min(minimumSize.height, maximumHeight)
        return CGSize(
            width: min(max(proposedSize.width, effectiveMinimumWidth), maximumWidth),
            height: min(max(proposedSize.height, effectiveMinimumHeight), maximumHeight)
        )
    }
}

private struct SelectionAssistantResultCardSizePreferenceKey: PreferenceKey {
    static var defaultValue: CGSize { .zero }

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next.width > 0, next.height > 0 {
            value = next
        }
    }
}

struct SelectionAssistantOverlay: View {
    @Environment(\.localizationBundle) private var bundle

    let selection: NoteSelectionContext
    let progress: SelectionAssistantProgress?
    let initialConversation: SelectionAssistantConversationSnapshot?
    let perform: @MainActor (
        SelectionAssistantRequest,
        @escaping @MainActor (String) -> Void
    ) async throws -> SelectionAssistantResult
    let saveAsNote: @MainActor (NoteSelectionContext, String, UUID?) throws -> UUID
    let onSourceActivated: @MainActor (AssistantSource) -> Void
    let onConversationChanged: @MainActor (SelectionAssistantConversationSnapshot) -> Void
    let onInteractionBegan: @MainActor @Sendable () -> Void
    let onDismiss: @MainActor @Sendable () -> Void
    /// Adds the selection to the open writing; `true` adds only a citation (Option-click).
    var quoteInWriting: (@MainActor (NoteSelectionContext, Bool) -> Void)? = nil
    /// What the reader's learning records already say about the terms in the selection.
    var recall = LearningRecall()
    var recallPaperTitles: [UUID: String] = [:]
    var onOpenRecallEntry: (@MainActor (LearningConcept.Entry) -> Void)? = nil
    /// Renames a recalled concept in every paper's record; the reader's name sticks.
    var onRenameRecallConcept: (@MainActor (LearningConcept, String) -> Void)? = nil
    /// Starts the quick translation and explanation for this selection without a click.
    var autoRun: SelectionAssistantAutoRun? = nil
    /// Deletes the saved conversation for this selection (and its history underline).
    var deleteConversation: (@MainActor (NoteSelectionContext) -> Void)? = nil
    /// Escalates the selection (and optional question) into the persistent Research Agent.
    var onAskAgent: (@MainActor (NoteSelectionContext, String?) -> Void)? = nil
    /// Option-click on Ask Agent sets the passage aside instead of asking right away.
    var onCollectForAgent: (@MainActor (NoteSelectionContext) -> Void)? = nil
    /// Turns the selection into practice code; `true` asks for an exercise (Option-click).
    var onWriteCode: (@MainActor (NoteSelectionContext, Bool) -> Void)? = nil

    @State private var question = ""
    @State private var isQuickGloss = false
    @State private var isEnteringQuestion = false
    @State private var isWorking = false
    @State private var activeAction: SelectionAssistantAction?
    @State private var conversation: [SelectionAssistantConversationTurn] = []
    @State private var pendingQuestion: String?
    @State private var followUpQuestion = ""
    @State private var errorText: String?
    @State private var saveErrorText: String?
    @State private var isSavedAsNote = false
    @State private var savedNoteID: UUID?
    @State private var conversationScrollRequest: SelectionAssistantConversationScrollRequest?
    @State private var task: Task<Void, Never>?
    @State private var completedRequests: [SelectionAssistantRequest] = []
    @State private var partialAnswer = ""
    @State private var userResultCardSize: CGSize?
    @State private var measuredResultCardSize: CGSize = .zero
    @State private var resizeStartSize: CGSize?
    @State private var expandedRecallConceptID: String?
    /// The name being typed while renaming the expanded concept.
    @State private var recallRenameDraft: String?
    @FocusState private var isRecallRenameFieldFocused: Bool
    @State private var isConfirmingDelete = false
    @FocusState private var isQuestionFieldFocused: Bool
    @FocusState private var isFollowUpFieldFocused: Bool

    private var layoutAnimation: Animation {
        .smooth(duration: 0.34, extraBounce: 0)
    }

    var body: some View {
        GeometryReader { geometry in
            let availableSize = geometry.size
            let cardSize = resolvedResultCardSize(in: availableSize)

            VStack(spacing: 10) {
                if activeAction != nil {
                    resultCard
                        .frame(
                            width: cardSize.width,
                            height: userResultCardSize == nil ? nil : cardSize.height,
                            alignment: .topLeading
                        )
                        .selectionAssistantMaterial(cornerRadius: ReadPaperRadius.panel)
                        .measureSelectionAssistantResultCardSize()
                        .overlay {
                            resizeCornerHitAreas(cardSize: cardSize, availableSize: availableSize)
                        }
                        .readPaperTransition(.opacity.combined(with: .scale(scale: 0.98, anchor: .bottom)))
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { _ in
                                    onInteractionBegan()
                                }
                        )
                }

                if activeAction == nil, isEnteringQuestion == false, recall.isEmpty == false {
                    recallArea
                        .readPaperSlideTransition(edge: .bottom)
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { _ in
                                    onInteractionBegan()
                                }
                        )
                }

                actionCapsule
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { _ in
                                onInteractionBegan()
                            }
                    )
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 18)
            .frame(width: availableSize.width, height: availableSize.height, alignment: .bottom)
            .onPreferenceChange(SelectionAssistantResultCardSizePreferenceKey.self) { size in
                guard size.width > 0, size.height > 0, measuredResultCardSize != size else { return }
                measuredResultCardSize = size
            }
        }
        .animation(layoutAnimation, value: activeAction)
        .animation(layoutAnimation, value: isEnteringQuestion)
        .animation(layoutAnimation, value: recall)
        .animation(layoutAnimation, value: expandedRecallConceptID)
        .onAppear {
            restoreInitialConversation()
            runAutoRunIfNeeded()
        }
        .onChange(of: selection.selectionAssistantIdentity) { _, _ in
            resetForNewSelection()
            restoreInitialConversation()
            // The reset above cancels a run started by the `autoRun` change below when
            // both arrive in the same update.
            runAutoRunIfNeeded()
        }
        .onChange(of: autoRun) { _, _ in
            runAutoRunIfNeeded()
        }
        .onChange(of: initialConversation?.modifiedAt) { _, _ in
            restoreInitialConversation()
        }
        .onDisappear {
            task?.cancel()
        }
    }

    /// One chip per concept the reader already has a record of; a chip opens what the
    /// record says, without asking a model.
    private var recallArea: some View {
        VStack(spacing: 8) {
            if let concept = recall.concepts.first(where: { $0.id == expandedRecallConceptID }) {
                recallCard(concept)
                    .frame(width: SelectionAssistantLayout.questionFieldWidth + 40, alignment: .leading)
                    .selectionAssistantMaterial(cornerRadius: ReadPaperRadius.panel)
                    .readPaperTransition(.opacity.combined(with: .scale(scale: 0.98, anchor: .bottom)))
            }
            HStack(spacing: 6) {
                ForEach(recall.concepts) { concept in
                    let isExpanded = expandedRecallConceptID == concept.id
                    Button {
                        expandedRecallConceptID = isExpanded ? nil : concept.id
                        recallRenameDraft = nil
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "text.book.closed")
                                .foregroundStyle(isExpanded ? Color.accentColor : Color.secondary)
                            Text(concept.name)
                                .fontWeight(.medium)
                                .lineLimit(1)
                            Text(recallCaption(concept))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .layoutPriority(1)
                        }
                        .font(.system(size: ReadPaperFontSize.footnote))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .selectionAssistantMaterial(cornerRadius: ReadPaperRadius.panel)
                    .help(String(localized: "Show what your learning record says about this", bundle: bundle))
                    .accessibilityLabel(
                        AppLocalization.format("In your learning record: %@", bundle: bundle, concept.name)
                    )
                }
            }
        }
    }

    private func recallCaption(_ concept: LearningConcept) -> String {
        var parts: [String] = []
        if concept.lookupCount > 0 {
            parts.append(AppLocalization.format("looked up %lld×", bundle: bundle, concept.lookupCount))
        } else {
            parts.append(String(localized: "in your record", bundle: bundle))
        }
        if concept.paperIDs.count > 1 {
            parts.append(AppLocalization.format("%lld papers", bundle: bundle, concept.paperIDs.count))
        }
        return parts.joined(separator: " · ")
    }

    private func recallCard(_ concept: LearningConcept) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let draft = recallRenameDraft {
                recallRenamer(concept, name: draft)
            } else {
                HStack(spacing: 7) {
                    Image(systemName: "text.book.closed")
                    Text(concept.name)
                        .fontWeight(.medium)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    if onRenameRecallConcept != nil {
                        Button {
                            recallRenameDraft = concept.name
                            isRecallRenameFieldFocused = true
                        } label: {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "Rename…", bundle: bundle))
                        .accessibilityLabel(String(localized: "Rename…", bundle: bundle))
                    }
                    Button {
                        expandedRecallConceptID = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Close", bundle: bundle))
                    .accessibilityLabel(String(localized: "Close", bundle: bundle))
                }
                .foregroundStyle(Color.accentColor)
            }

            ForEach(Array(concept.entries.prefix(3).enumerated()), id: \.offset) { _, entry in
                Button {
                    onOpenRecallEntry?(entry)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.item.detail ?? entry.item.title)
                            .lineLimit(5)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(recallEntryCaption(entry))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(onOpenRecallEntry == nil)
                .help(String(localized: "Go to where this came from", bundle: bundle))
            }
        }
        .font(.system(size: ReadPaperFontSize.body))
        .lineSpacing(2)
        .padding(14)
    }

    private func recallRenamer(_ concept: LearningConcept, name: String) -> some View {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let mergesIntoExisting = trimmed.isEmpty == false && recall.concepts.contains {
            $0.id != concept.id && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }
        return VStack(alignment: .leading, spacing: 8) {
            TextField(
                String(localized: "Name", bundle: bundle),
                text: Binding(get: { recallRenameDraft ?? "" }, set: { recallRenameDraft = $0 })
            )
            .textFieldStyle(.plain)
            .focused($isRecallRenameFieldFocused)
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .readPaperFieldWell(isFocused: isRecallRenameFieldFocused)
            .accessibilityLabel(String(localized: "Concept Name", bundle: bundle))
            .onSubmit { commitRecallRename(of: concept, to: name) }
            .onExitCommand { recallRenameDraft = nil }
            HStack(spacing: 8) {
                ReadPaperInfoButton(
                    String(localized: "Rename", bundle: bundle),
                    message: String(localized: "Renames it in every paper. Give it the name of another concept to merge the two.", bundle: bundle)
                )
                Spacer(minLength: 0)
                Button(String(localized: "Cancel", bundle: bundle)) {
                    recallRenameDraft = nil
                }
                Button(
                    mergesIntoExisting
                        ? String(localized: "Merge", bundle: bundle)
                        : String(localized: "Rename", bundle: bundle)
                ) {
                    commitRecallRename(of: concept, to: name)
                }
                .disabled(trimmed.isEmpty)
            }
            .controlSize(.small)
        }
    }

    private func commitRecallRename(of concept: LearningConcept, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        recallRenameDraft = nil
        guard name.isEmpty == false, name != concept.name else { return }
        onRenameRecallConcept?(concept, name)
    }

    private func recallEntryCaption(_ entry: LearningConcept.Entry) -> String {
        let title = recallPaperTitles[entry.paperID] ?? String(localized: "Deleted Paper", bundle: bundle)
        return [title, entry.item.updatedAt.formatted(date: .abbreviated, time: .omitted)].joined(separator: " · ")
    }

    @ViewBuilder
    private var actionCapsule: some View {
        if isEnteringQuestion {
            HStack(spacing: 6) {
                TextField(
                    String(localized: "Ask about the selected text...", bundle: bundle),
                    text: $question
                )
                .textFieldStyle(.plain)
                .font(.system(size: ReadPaperFontSize.body))
                .focused($isQuestionFieldFocused)
                .onSubmit(submitQuestion)
                .onExitCommand {
                    isEnteringQuestion = false
                }

                Button(action: submitQuestion) {
                    Image(systemName: "bubble.left")
                        .font(.system(size: ReadPaperFontSize.emphasis, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
                .help(String(localized: "Send Question", bundle: bundle))
                .accessibilityLabel(String(localized: "Send Question", bundle: bundle))
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .frame(width: SelectionAssistantLayout.questionFieldWidth)
            .selectionAssistantMaterial(cornerRadius: ReadPaperRadius.large)
        } else {
            selectionActions
                .padding(6)
                .selectionAssistantMaterial(cornerRadius: ReadPaperRadius.large)
                .overlayPreferenceValue(SelectionHintKey.self) { hint in
                    if let hint {
                        SelectionHintView(hint: hint)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        }
    }

    private var selectionActions: some View {
        HStack(spacing: 0) {
            actionButton(
                .explain,
                label: String(localized: "Explain", bundle: bundle),
                title: String(localized: "Explain Selected Text", bundle: bundle),
                systemImage: "sparkles"
            )
            actionButton(
                .ask,
                label: String(localized: "Ask AI", bundle: bundle),
                title: String(localized: "Ask AI About Selected Text", bundle: bundle),
                systemImage: "bubble.left"
            )
            actionButton(
                .translate,
                label: String(localized: "Translate", bundle: bundle),
                title: String(localized: "Translate Selected Text", bundle: bundle),
                systemImage: "translate"
            )
            if let onAskAgent {
                Button {
                    if let onCollectForAgent, NSEvent.modifierFlags.contains(.option) {
                        onCollectForAgent(selection)
                        return
                    }
                    onInteractionBegan()
                    onAskAgent(selection, nil)
                } label: {
                    selectionLabel("sparkles.rectangle.stack")
                }
                .buttonStyle(SelectionAssistantCircleButtonStyle(label: String(localized: "Ask Agent", bundle: bundle)))
                .accessibilityHint(
                    onCollectForAgent == nil
                        ? String(localized: "Ask Agent", bundle: bundle)
                        : String(localized: "Ask Agent (Option-click to set the passage aside for your next question)", bundle: bundle)
                )
                .accessibilityLabel(String(localized: "Ask Agent", bundle: bundle))
                .accessibilityAction(named: Text("Set Aside for Agent", bundle: bundle)) {
                    onCollectForAgent?(selection)
                }
            }
            if let onCollectForAgent {
                let title = String(localized: "Add to Context", bundle: bundle)
                Button { onCollectForAgent(selection) } label: {
                    selectionLabel("plus")
                }
                .buttonStyle(SelectionAssistantCircleButtonStyle(label: title))
                .accessibilityLabel(title)
            }
            if let onWriteCode {
                Button {
                    onInteractionBegan()
                    onWriteCode(selection, NSEvent.modifierFlags.contains(.option))
                } label: {
                    selectionLabel("chevron.left.forwardslash.chevron.right")
                }
                .buttonStyle(SelectionAssistantCircleButtonStyle(label: String(localized: "Write Code", bundle: bundle)))
                .accessibilityLabel(String(localized: "Write Code", bundle: bundle))
                .accessibilityHint(String(localized: "Write Code (Option-click for an exercise)", bundle: bundle))
                .accessibilityAction(named: Text("Write an Exercise", bundle: bundle)) {
                    onWriteCode(selection, true)
                }
            }
            if let quoteInWriting {
                Divider()
                    .frame(height: 18)
                    .padding(.horizontal, 2)
                Button {
                    onInteractionBegan()
                    quoteInWriting(selection, NSEvent.modifierFlags.contains(.option))
                } label: {
                    selectionLabel("text.quote")
                }
                .buttonStyle(SelectionAssistantCircleButtonStyle(label: String(localized: "Quote in Writing", bundle: bundle)))
                .accessibilityHint(String(localized: "Quote in Writing (Option-click to add only the citation)", bundle: bundle))
                .accessibilityLabel(String(localized: "Quote in Writing", bundle: bundle))
            }
        }
        .fixedSize()
    }

    private func selectionLabel(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: ReadPaperFontSize.large, weight: .medium))
            .frame(width: 40, height: 36)
            .contentShape(Rectangle())
    }

    private var resultCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: activeAction == .translate ? "translate" : "sparkles")
                    .foregroundStyle(.secondary)
                Text(resultTitle)
                    .fontWeight(.medium)
                    .foregroundStyle(.primary)

                Spacer(minLength: 8)

                if let onAskAgent, activeAction != .translate {
                    Button {
                        let latestQ = conversation.last?.question ?? (question.isEmpty ? nil : question)
                        onAskAgent(selection, latestQ)
                    } label: {
                        Label(
                            String(localized: "Ask Agent", bundle: bundle),
                            systemImage: "sparkles.rectangle.stack"
                        )
                        .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help(String(localized: "Ask Agent", bundle: bundle))
                }

                if conversation.isEmpty == false {
                    Button {
                        saveConversationAsNote()
                    } label: {
                        Label(
                            isSavedAsNote
                                ? String(localized: "Saved to Notes", bundle: bundle)
                                : String(localized: "Save as Note", bundle: bundle),
                            systemImage: isSavedAsNote ? "checkmark.circle.fill" : "note.text.badge.plus"
                        )
                        .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .disabled(isSavedAsNote)

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(conversationMarkdown, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Copy", bundle: bundle))
                    .accessibilityLabel(String(localized: "Copy", bundle: bundle))
                }

                if deleteConversation != nil, conversation.isEmpty == false, isWorking == false {
                    Button {
                        onInteractionBegan()
                        isConfirmingDelete = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Delete This Conversation", bundle: bundle))
                    .accessibilityLabel(String(localized: "Delete This Conversation", bundle: bundle))
                    .confirmationDialog(
                        String(localized: "Delete this conversation?", bundle: bundle),
                        isPresented: $isConfirmingDelete
                    ) {
                        Button(String(localized: "Delete", bundle: bundle), role: .destructive) {
                            deleteCurrentConversation()
                        }
                    } message: {
                        Text("The answer and its underline in the paper are removed. This cannot be undone.", bundle: bundle)
                    }
                }

                if isWorking {
                    Button(action: stopGeneration) {
                        Image(systemName: "stop.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Stop Generating", bundle: bundle))
                    .accessibilityLabel(String(localized: "Stop Generating", bundle: bundle))
                }

                Button {
                    closeResultCard()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .help(String(localized: "Close", bundle: bundle))
                .accessibilityLabel(String(localized: "Close", bundle: bundle))
            }
            .foregroundStyle(.secondary)

            conversationArea

            if conversation.isEmpty == false {
                Divider()

                HStack(spacing: 6) {
                    TextField(
                        String(localized: "Ask a follow-up...", bundle: bundle),
                        text: $followUpQuestion
                    )
                    .textFieldStyle(.plain)
                    .focused($isFollowUpFieldFocused)
                    .onSubmit(submitFollowUp)

                    Button(action: submitFollowUp) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: ReadPaperFontSize.large))
                            .foregroundStyle(
                                followUpQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking
                                    ? Color.secondary.opacity(0.35)
                                    : Color.primary
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(
                        followUpQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking
                    )
                    .help(String(localized: "Send Follow-up", bundle: bundle))
                    .accessibilityLabel(String(localized: "Send Follow-up", bundle: bundle))

                    Menu {
                        Button(String(localized: "Regenerate", bundle: bundle)) {
                            regenerateLastAnswer()
                        }
                        .disabled(completedRequests.isEmpty)
                        Button(String(localized: "Shorten the answer", bundle: bundle)) {
                            submitPresetFollowUp("Make the preceding answer shorter while preserving its evidence and caveats.")
                        }
                        Button(String(localized: "Expand the background", bundle: bundle)) {
                            submitPresetFollowUp("Expand the essential background, keeping paper claims distinct from general knowledge.")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(String(localized: "More", bundle: bundle))
                    .accessibilityLabel(String(localized: "More", bundle: bundle))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.055), in: Capsule())
                .transition(.opacity)
            }

            if let saveErrorText {
                Text(saveErrorText)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .readPaperSlideTransition(edge: .bottom)
            }
        }
        .font(.system(size: ReadPaperFontSize.reading))
        .lineSpacing(3)
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func resizeCornerHitAreas(cardSize: CGSize, availableSize: CGSize) -> some View {
        ZStack {
            resizeCornerHitArea(.topLeading, cardSize: cardSize, availableSize: availableSize)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            resizeCornerHitArea(.topTrailing, cardSize: cardSize, availableSize: availableSize)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            resizeCornerHitArea(.bottomLeading, cardSize: cardSize, availableSize: availableSize)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            resizeCornerHitArea(.bottomTrailing, cardSize: cardSize, availableSize: availableSize)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
    }

    private func resizeCornerHitArea(
        _ corner: SelectionAssistantResizeCorner,
        cardSize: CGSize,
        availableSize: CGSize
    ) -> some View {
        Color.clear
            .frame(width: 16, height: 16)
            .contentShape(Rectangle())
            .help(String(localized: "Resize AI window", bundle: bundle))
            .accessibilityLabel(String(localized: "Resize AI window", bundle: bundle))
            .highPriorityGesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        onInteractionBegan()
                        let startingSize = resizeStartSize ?? CGSize(
                            width: cardSize.width,
                            height: max(measuredResultCardSize.height, SelectionAssistantLayout.resultCardMinimumHeight)
                        )
                        if resizeStartSize == nil {
                            resizeStartSize = startingSize
                        }
                        let proposedSize = SelectionAssistantResizeGeometry.proposedCardSize(
                            startingSize: startingSize,
                            dragTranslation: value.translation,
                            corner: corner
                        )
                        userResultCardSize = clampedResultCardSize(proposedSize, in: availableSize)
                    }
                    .onEnded { _ in
                        resizeStartSize = nil
                    }
            )
    }

    private var conversationArea: some View {
        SelectionAssistantConversationView(
            conversation: conversation,
            pendingQuestion: pendingQuestion,
            isWorking: isWorking,
            errorText: errorText,
            loadingText: loadingText,
            partialAnswer: partialAnswer,
            showsInitialQuestion: activeAction == .ask,
            conversationMaximumHeight: conversationMaximumHeight,
            conversationScrollRequest: conversationScrollRequest,
            onSourceActivated: onSourceActivated
        )
    }

    private func actionButton(
        _ action: SelectionAssistantAction,
        label: String,
        title: String,
        systemImage: String
    ) -> some View {
        Button {
            onInteractionBegan()
            if action == .ask {
                isEnteringQuestion = true
                Task { @MainActor in
                    isQuestionFieldFocused = true
                }
            } else {
                runInitialAction(action, question: nil)
            }
        } label: {
            selectionLabel(systemImage)
        }
        .buttonStyle(SelectionAssistantCircleButtonStyle(label: label))
        .disabled(isWorking)
        .accessibilityLabel(title)
    }

    private func submitQuestion() {
        onInteractionBegan()
        let normalized = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.isEmpty == false else { return }
        isEnteringQuestion = false
        runInitialAction(.ask, question: normalized)
    }

    /// Runs the quick gloss once for the selection it was requested for. A conversation
    /// already on screen for that selection (restored or in progress) is left alone, so
    /// selecting the same passage again does not pay for a second answer.
    private func runAutoRunIfNeeded() {
        guard let autoRun,
              autoRun.selectionIdentity == selection.selectionAssistantIdentity,
              activeAction == nil,
              isWorking == false else { return }
        isEnteringQuestion = false
        runInitialAction(.explain, question: nil, isQuickGloss: true)
    }

    private func runInitialAction(
        _ action: SelectionAssistantAction,
        question: String?,
        isQuickGloss: Bool = false
    ) {
        task?.cancel()
        let instruction = isQuickGloss
            ? "Translate the selected text and explain it in plain words."
            : initialInstruction(for: action)
        withAnimation(layoutAnimation) {
            self.isQuickGloss = isQuickGloss
            activeAction = action
            conversation = []
            completedRequests = []
            pendingQuestion = question ?? instruction
            conversationScrollRequest = .init(turnIndex: 0)
            followUpQuestion = ""
            errorText = nil
            saveErrorText = nil
            isSavedAsNote = false
            savedNoteID = nil
            partialAnswer = ""
            isWorking = true
        }

        let request = SelectionAssistantRequest(
            action: action,
            selection: selection.quote,
            localContext: selection.localContext,
            question: question,
            scope: .automatic,
            isQuickGloss: isQuickGloss
        )
        task = Task { @MainActor in
            do {
                let result = try await perform(request) { partialAnswer in
                    self.partialAnswer = partialAnswer
                }
                guard Task.isCancelled == false else { return }
                withAnimation(layoutAnimation) {
                    conversation = [SelectionAssistantConversationTurn(
                        question: pendingQuestion ?? instruction,
                        result: result
                    )]
                    completedRequests = [request]
                    pendingQuestion = nil
                    conversationScrollRequest = .init(turnIndex: 0)
                    isWorking = false
                }
                persistConversation()
            } catch is CancellationError {
                return
            } catch {
                guard Task.isCancelled == false else { return }
                withAnimation(layoutAnimation) {
                    errorText = error.localizedDescription
                    conversationScrollRequest = .init(turnIndex: 0)
                    isWorking = false
                }
                persistConversation()
            }
        }
    }

    private func submitFollowUp() {
        onInteractionBegan()
        let normalized = followUpQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.isEmpty == false, isWorking == false else { return }

        task?.cancel()
        let pendingTurnIndex = conversation.count
        withAnimation(layoutAnimation) {
            followUpQuestion = ""
            pendingQuestion = normalized
            conversationScrollRequest = .init(turnIndex: pendingTurnIndex)
            errorText = nil
            saveErrorText = nil
            isSavedAsNote = false
            partialAnswer = ""
            isWorking = true
        }

        let priorConversation = conversation
        let request = SelectionAssistantRequest(
            action: .ask,
            selection: selection.quote,
            localContext: selection.localContext,
            question: normalized,
            conversation: priorConversation,
            scope: .automatic
        )
        task = Task { @MainActor in
            do {
                let result = try await perform(request) { partialAnswer in
                    self.partialAnswer = partialAnswer
                }
                guard Task.isCancelled == false else { return }
                withAnimation(layoutAnimation) {
                    conversation.append(SelectionAssistantConversationTurn(
                        question: normalized,
                        result: result
                    ))
                    completedRequests.append(request)
                    pendingQuestion = nil
                    conversationScrollRequest = .init(turnIndex: pendingTurnIndex)
                    isWorking = false
                }
                persistConversation()
            } catch is CancellationError {
                return
            } catch {
                guard Task.isCancelled == false else { return }
                withAnimation(layoutAnimation) {
                    errorText = error.localizedDescription
                    conversationScrollRequest = .init(turnIndex: pendingTurnIndex)
                    isWorking = false
                }
            }
        }
    }

    private func resetForNewSelection() {
        task?.cancel()
        task = nil
        withAnimation(layoutAnimation) {
            expandedRecallConceptID = nil
            question = ""
            followUpQuestion = ""
            conversation = []
            completedRequests = []
            pendingQuestion = nil
            conversationScrollRequest = nil
            isQuestionFieldFocused = false
            isFollowUpFieldFocused = false
            isEnteringQuestion = false
            isWorking = false
            activeAction = nil
            isQuickGloss = false
            errorText = nil
            saveErrorText = nil
            isSavedAsNote = false
            savedNoteID = nil
            partialAnswer = ""
            userResultCardSize = nil
            measuredResultCardSize = .zero
            resizeStartSize = nil
        }
    }

    private func deleteCurrentConversation() {
        let selection = selection
        resetForNewSelection()
        deleteConversation?(selection)
    }

    private func closeResultCard() {
        resetForNewSelection()
        onDismiss()
    }

    private func stopGeneration() {
        task?.cancel()
        task = nil
        withAnimation(layoutAnimation) {
            pendingQuestion = nil
            isWorking = false
            errorText = String(localized: "Generation stopped.", bundle: bundle)
            partialAnswer = ""
        }
    }

    private func submitPresetFollowUp(_ instruction: String) {
        guard isWorking == false else { return }
        followUpQuestion = instruction
        submitFollowUp()
    }

    private func regenerateLastAnswer() {
        onInteractionBegan()
        guard isWorking == false,
              let request = completedRequests.last,
              let lastTurn = conversation.last else { return }

        task?.cancel()
        let turnIndex = max(0, conversation.count - 1)
        withAnimation(layoutAnimation) {
            conversation.removeLast()
            completedRequests.removeLast()
            pendingQuestion = lastTurn.question
            conversationScrollRequest = .init(turnIndex: turnIndex)
            errorText = nil
            saveErrorText = nil
            isSavedAsNote = false
            partialAnswer = ""
            isWorking = true
        }

        task = Task { @MainActor in
            do {
                let result = try await perform(request) { partialAnswer in
                    self.partialAnswer = partialAnswer
                }
                guard Task.isCancelled == false else { return }
                withAnimation(layoutAnimation) {
                    conversation.append(SelectionAssistantConversationTurn(
                        question: lastTurn.question,
                        result: result
                    ))
                    completedRequests.append(request)
                    pendingQuestion = nil
                    conversationScrollRequest = .init(turnIndex: turnIndex)
                    isWorking = false
                }
                persistConversation()
            } catch is CancellationError {
                return
            } catch {
                guard Task.isCancelled == false else { return }
                withAnimation(layoutAnimation) {
                    errorText = error.localizedDescription
                    conversationScrollRequest = .init(turnIndex: turnIndex)
                    isWorking = false
                }
            }
        }
    }

    private func restoreInitialConversation() {
        guard let initialConversation,
              initialConversation.selectionIdentity == selection.selectionAssistantIdentity,
              initialConversation.turns.isEmpty == false,
              isWorking == false else { return }
        activeAction = initialConversation.action
        isQuickGloss = false
        conversation = initialConversation.turns
        completedRequests = []
        pendingQuestion = nil
        errorText = nil
        partialAnswer = ""
        conversationScrollRequest = .init(turnIndex: max(0, conversation.count - 1))
    }

    private func persistConversation() {
        guard let activeAction, conversation.isEmpty == false else { return }
        onConversationChanged(SelectionAssistantConversationSnapshot(
            selectionIdentity: selection.selectionAssistantIdentity,
            attachmentID: selection.attachmentID,
            quote: selection.trimmedQuote,
            pageIndex: selection.pageIndex,
            htmlSelector: selection.htmlSelector,
            action: activeAction,
            scope: conversation.last?.result.scope ?? .nearby,
            turns: conversation
        ))
    }

    private func saveConversationAsNote() {
        onInteractionBegan()
        guard isSavedAsNote == false else { return }
        do {
            savedNoteID = try saveAsNote(selection, conversationMarkdown, savedNoteID)
            saveErrorText = nil
            isSavedAsNote = true
        } catch {
            withAnimation(layoutAnimation) {
                saveErrorText = AppLocalization.format(
                    "Unable to save note: %@",
                    bundle: bundle,
                    error.localizedDescription
                )
            }
        }
    }

    private func shouldShowQuestion(at index: Int) -> Bool {
        index > 0 || activeAction == .ask
    }

    private var isMultiTurnConversation: Bool {
        conversation.count > 1
            || (conversation.isEmpty == false && (pendingQuestion != nil || errorText != nil))
    }

    private var conversationMaximumHeight: CGFloat {
        if let userResultCardSize {
            return max(0, userResultCardSize.height - SelectionAssistantLayout.resizedCardChromeHeight)
        }
        return isMultiTurnConversation
            ? SelectionAssistantLayout.multiTurnConversationMaximumHeight
            : SelectionAssistantLayout.singleTurnConversationMaximumHeight
    }

    private func resolvedResultCardSize(in availableSize: CGSize) -> CGSize {
        let defaultHeight = max(measuredResultCardSize.height, SelectionAssistantLayout.resultCardMinimumHeight)
        let proposedSize = userResultCardSize ?? CGSize(
            width: SelectionAssistantLayout.resultCardMaximumWidth,
            height: defaultHeight
        )
        return clampedResultCardSize(proposedSize, in: availableSize)
    }

    private func clampedResultCardSize(_ proposedSize: CGSize, in availableSize: CGSize) -> CGSize {
        SelectionAssistantResizeGeometry.clampedCardSize(
            proposedSize,
            availableSize: availableSize,
            minimumSize: CGSize(
                width: SelectionAssistantLayout.resultCardMinimumWidth,
                height: SelectionAssistantLayout.resultCardMinimumHeight
            )
        )
    }

    private func initialInstruction(for action: SelectionAssistantAction) -> String {
        switch action {
        case .translate:
            return "Translate the selected text."
        case .explain:
            return "Explain the selected text."
        case .ask:
            return question
        }
    }

    private var conversationMarkdown: String {
        var sections = ["## \(resultTitle)"]
        for (index, turn) in conversation.enumerated() {
            if shouldShowQuestion(at: index) {
                sections.append("**\(AppLocalization.format("Question: %@", bundle: bundle, turn.question))**")
            }
            sections.append(turn.answer)
            if turn.result.sources.isEmpty == false {
                let sourceLines: [String] = turn.result.citationSources.enumerated().map {
                    sourceIndex, source in
                    var location = source.title
                    if let pageIndex = source.pageIndex {
                        location += " (\(AppLocalization.format("Page %d", bundle: bundle, pageIndex + 1)))"
                    }
                    let citationLabel = "S\(sourceIndex + 1)"
                    if let urlString = source.urlString, urlString.isEmpty == false {
                        return "- [\(citationLabel)] [\(location)](\(urlString))"
                    }
                    return "- [\(citationLabel)] \(location)"
                }
                sections.append("### \(String(localized: "Sources", bundle: bundle))\n\(sourceLines.joined(separator: "\n"))")
            }
            if turn.result.warnings.isEmpty == false {
                sections.append(turn.result.warnings.map { "> ⚠️ \($0)" }.joined(separator: "\n"))
            }
        }
        return sections.joined(separator: "\n\n")
    }

    private var resultTitle: String {
        switch activeAction {
        case .translate:
            return String(localized: "Translation", bundle: bundle)
        case .explain:
            return isQuickGloss
                ? String(localized: "Translation & Explanation", bundle: bundle)
                : String(localized: "AI Explanation", bundle: bundle)
        case .ask:
            return String(localized: "Ask AI", bundle: bundle)
        case nil:
            return ""
        }
    }

    private var loadingText: String {
        switch progress {
        case .collectingPaperContext:
            return String(localized: "Collecting paper context...", bundle: bundle)
        case .searchingFullText:
            return String(localized: "Searching the full paper...", bundle: bundle)
        case .foundPaperSources(let count):
            return AppLocalization.format("Found %d relevant passages.", bundle: bundle, count)
        case .searchingExternalSources:
            return String(localized: "Searching the web...", bundle: bundle)
        case .generatingAnswer, nil:
            break
        }
        if conversation.isEmpty == false || activeAction == .ask {
            return String(localized: "Generating an answer...", bundle: bundle)
        }
        switch activeAction {
        case .translate:
            return String(localized: "Translating...", bundle: bundle)
        case .explain:
            return String(localized: "Understanding the selected text in context...", bundle: bundle)
        case .ask:
            return String(localized: "Generating an answer...", bundle: bundle)
        case nil:
            return String(localized: "Working...", bundle: bundle)
        }
    }

}

struct SelectionAssistantConversationView: View {
    @Environment(\.localizationBundle) private var bundle

    let conversation: [SelectionAssistantConversationTurn]
    let pendingQuestion: String?
    let isWorking: Bool
    let errorText: String?
    let loadingText: String
    let partialAnswer: String
    let showsInitialQuestion: Bool
    let conversationMaximumHeight: CGFloat
    let conversationScrollRequest: SelectionAssistantConversationScrollRequest?
    var onSourceActivated: (AssistantSource) -> Void

    @State private var conversationHeights: [SelectionAssistantConversationGeometry: CGFloat] = [:]
    @State private var streamingAnswerRequestID: UUID?

    init(
        conversation: [SelectionAssistantConversationTurn],
        pendingQuestion: String?,
        isWorking: Bool,
        errorText: String?,
        loadingText: String,
        partialAnswer: String = "",
        showsInitialQuestion: Bool,
        conversationMaximumHeight: CGFloat,
        conversationScrollRequest: SelectionAssistantConversationScrollRequest?,
        onSourceActivated: @escaping (AssistantSource) -> Void = { _ in }
    ) {
        self.conversation = conversation
        self.pendingQuestion = pendingQuestion
        self.isWorking = isWorking
        self.errorText = errorText
        self.loadingText = loadingText
        self.partialAnswer = partialAnswer
        self.showsInitialQuestion = showsInitialQuestion
        self.conversationMaximumHeight = conversationMaximumHeight
        self.conversationScrollRequest = conversationScrollRequest
        self.onSourceActivated = onSourceActivated
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 12) {
                        // Keep a turn's identity when its loading status becomes
                        // an answer, so scrollTo never sees two copies of its ID.
                        ForEach(0..<conversationTurnCount, id: \.self) { index in
                            VStack(alignment: .leading, spacing: 10) {
                                if index < conversation.count {
                                    conversationTurn(conversation[index], index: index)
                                } else if let pendingQuestion {
                                    if shouldShowQuestion(at: index) {
                                        Text(AppLocalization.format("Question: %@", bundle: bundle, pendingQuestion))
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.secondary)
                                    }

                                    conversationStatus
                                }
                            }
                            .id(SelectionAssistantConversationScrollTarget.turn(index))
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { recordConversationHeight($0, for: .turn(index)) }
                        }
                    }

                    Color.clear
                        .frame(height: SelectionAssistantConversationScrollTarget.bottomInset)
                        .id(SelectionAssistantConversationScrollTarget.bottom)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { recordConversationHeight($0, for: .content) }
            }
            // Keep the viewport tied to the measured content height. Streaming
            // still follows the bottom, but a short first answer must not reserve
            // the entire maximum height and leave a large empty card behind.
            .frame(minHeight: 0, idealHeight: conversationViewportHeight, maxHeight: conversationViewportHeight)
            .clipped()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { recordConversationHeight($0, for: .viewport) }
            .opacity(hasConversationAreaContent ? 1 : 0)
            .task(id: conversationScrollUpdate) {
                let update = conversationScrollUpdate
                guard let target = update.target else { return }
                // Geometry changes restart this task. Scroll after the measured
                // layout is installed, including loading -> answer and resizing.
                await Task.yield()
                guard Task.isCancelled == false else { return }

                if update.followsStreamingBottom {
                    // Do not stack an animation for every streamed token. Immediate
                    // scrolling keeps the newest text attached to the bottom edge.
                    var transaction = Transaction()
                    transaction.animation = nil
                    withTransaction(transaction) {
                        proxy.scrollTo(target, anchor: .bottom)
                    }
                } else {
                    // Static Markdown rendering updates asynchronously and can
                    // produce a few sequential geometry changes. Wait for those
                    // updates to settle. Finish immediately so the animation
                    // cannot snap a subsequent manual scroll back to the question.
                    try? await Task.sleep(for: .milliseconds(50))
                    guard Task.isCancelled == false else { return }
                    withTransaction(Transaction(animation: nil)) {
                        proxy.scrollTo(target, anchor: target == .bottom ? .bottom : .top)
                    }
                }
            }
        }
        .allowsHitTesting(hasConversationAreaContent)
        .onChange(of: partialAnswer.isEmpty) { _, isEmpty in
            guard isEmpty == false else { return }
            streamingAnswerRequestID = conversationScrollRequest?.id
        }
    }

    /// Heights come from `onGeometryChange` rather than a preference key: a preference
    /// read across the scroll view sometimes missed the answer's Markdown growing after
    /// its asynchronous parse, leaving a restored answer clipped to a sources-only viewport.
    private func recordConversationHeight(
        _ height: CGFloat,
        for element: SelectionAssistantConversationGeometry
    ) {
        var normalizedHeight = ceil(max(0, height))
        if element == .content {
            // Finalization replaces the streamed Markdown node and can report a shorter
            // content height after trimming/citation normalization. Retain the largest
            // content measurement already presented so the card never collapses at the
            // end of generation.
            normalizedHeight = max(normalizedHeight, conversationHeights[.content] ?? 0)
        }
        guard conversationHeights[element] != normalizedHeight else { return }

        // Streaming updates arrive much faster than a layout animation can finish. Keep
        // geometry bookkeeping out of the surrounding card's animation transaction so
        // successive tokens cannot make it pulse.
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            conversationHeights[element] = normalizedHeight
        }
    }

    @ViewBuilder
    private var conversationStatus: some View {
        if isWorking {
            if partialAnswer.isEmpty {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(loadingText)
                        .foregroundStyle(.secondary)
                }
                .transition(.opacity)
            } else {
                ReadPaperMarkdownView(markdown: partialAnswer)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if let errorText {
            Text(errorText)
                .foregroundStyle(.red)
                .textSelection(.enabled)
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private func conversationTurn(
        _ turn: SelectionAssistantConversationTurn,
        index: Int
    ) -> some View {
        if shouldShowQuestion(at: index) {
            Text(AppLocalization.format("Question: %@", bundle: bundle, turn.question))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }

        ReadPaperMarkdownView(markdown: turn.answer)
            .frame(maxWidth: .infinity, alignment: .leading)

        if turn.result.sources.isEmpty == false {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(turn.result.citationSources.enumerated()), id: \.element.id) { sourceIndex, source in
                        Button {
                            onSourceActivated(source)
                        } label: {
                            Label(
                                "S\(sourceIndex + 1) · \(source.title)",
                                systemImage: sourceIcon(source)
                            )
                                .font(.caption)
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(source.excerpt)
                    }
                }
            }
        }

        ForEach(Array(turn.result.warnings.enumerated()), id: \.offset) { _, warning in
            Label(warning, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }

        if index < conversation.count - 1 {
            Divider()
        }
    }

    private func shouldShowQuestion(at index: Int) -> Bool {
        index > 0 || showsInitialQuestion
    }

    private func sourceIcon(_ source: AssistantSource) -> String {
        switch source.kind {
        case .currentSelection: return "text.quote"
        case .paperHTML: return "doc.richtext"
        case .paperPDF: return "doc.text"
        case .userNote:
            return source.id.hasPrefix(LearningAssistantContext.sourceIDPrefix) ? "text.book.closed" : "note.text"
        case .paperMetadata: return "info.circle"
        case .external: return "network"
        }
    }

    private var conversationTurnCount: Int {
        conversation.count + (pendingQuestion == nil ? 0 : 1)
    }

    private var conversationViewportHeight: CGFloat {
        return min(ceil(conversationHeights[.content] ?? 0), conversationMaximumHeight)
    }

    private var conversationScrollUpdate: SelectionAssistantConversationScrollUpdate {
        SelectionAssistantConversationScrollUpdate(
            request: conversationScrollRequest,
            heights: conversationHeights,
            followsStreamingBottom: followsStreamingBottom
        )
    }

    private var followsStreamingBottom: Bool {
        guard isWorking else { return false }
        guard let requestID = conversationScrollRequest?.id else {
            return partialAnswer.isEmpty == false
        }
        return partialAnswer.isEmpty == false || streamingAnswerRequestID == requestID
    }

    private var hasConversationAreaContent: Bool {
        conversation.isEmpty == false
            || pendingQuestion != nil
            || isWorking
            || errorText != nil
    }
}

enum SelectionAssistantConversationScrollTarget: Hashable {
    case bottom
    case turn(Int)

    static let bottomInset: CGFloat = 10

    static func resolve(
        turnIndex: Int,
        turnHeight: CGFloat,
        viewportHeight: CGFloat,
        followsStreamingBottom: Bool = false
    ) -> Self {
        if followsStreamingBottom {
            return .bottom
        }
        // Never advance past the latest question just to reveal the answer's tail.
        return turnHeight + bottomInset <= viewportHeight ? .bottom : .turn(turnIndex)
    }
}

private enum SelectionAssistantConversationGeometry: Hashable {
    case content
    case viewport
    case turn(Int)
}

struct SelectionAssistantConversationScrollRequest: Equatable {
    let id = UUID()
    let turnIndex: Int
}

private struct SelectionAssistantConversationScrollUpdate: Equatable {
    let request: SelectionAssistantConversationScrollRequest?
    let heights: [SelectionAssistantConversationGeometry: CGFloat]
    let followsStreamingBottom: Bool

    var target: SelectionAssistantConversationScrollTarget? {
        guard let request,
              let turnHeight = heights[.turn(request.turnIndex)],
              let viewportHeight = heights[.viewport], viewportHeight > 0 else { return nil }
        return .resolve(
            turnIndex: request.turnIndex,
            turnHeight: turnHeight,
            viewportHeight: viewportHeight,
            followsStreamingBottom: followsStreamingBottom
        )
    }
}

// Resolve a single hint outside the glass so it can move between buttons without resizing the bar.
private struct SelectionHintKey: PreferenceKey {
    struct Hint {
        let label: String
        let bounds: Anchor<CGRect>
        let hovered: Bool
    }

    static var defaultValue: Hint? { nil }

    static func reduce(value: inout Hint?, nextValue: () -> Hint?) {
        if let next = nextValue(), next.hovered || value == nil { value = next }
    }
}

private struct SelectionHintView: View {
    let hint: SelectionHintKey.Hint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let center = proxy[hint.bounds].midX
            let barWidth = proxy.size.width
            Color.clear
                .overlay(alignment: .topLeading) {
                    Text(verbatim: hint.label)
                        .font(.system(size: ReadPaperFontSize.footnote, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.9), in: RoundedRectangle(cornerRadius: ReadPaperRadius.control))
                        .fixedSize()
                        .alignmentGuide(.leading) { size in
                            -max(0, min(center - size.width / 2, barWidth - size.width))
                        }
                        .alignmentGuide(.top) { $0.height + 10 }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: center)
        }
    }
}

private struct SelectionAssistantCircleButtonStyle: ButtonStyle {
    let label: String

    func makeBody(configuration: Configuration) -> some View {
        SelectionAssistantCircleButtonBody(configuration: configuration, label: label)
    }
}

/// Hover state must live in a view: `@State` on a `ButtonStyle` is never installed
/// and keeps its initial value.
private struct SelectionAssistantCircleButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let label: String
    @Environment(\.isFocused) private var isFocused
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        configuration.label
            .foregroundStyle(Color.primary)
            .background {
                Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.13 : hovered && isEnabled ? 0.07 : 0))
            }
            .onHover { hovered = $0 }
            .anchorPreference(key: SelectionHintKey.self, value: .bounds) { bounds in
                guard isEnabled && (hovered || isFocused) else { return nil }
                return SelectionHintKey.Hint(label: label, bounds: bounds, hovered: hovered)
            }
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .opacity(isEnabled ? 1 : 0.5)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private extension View {
    func measureSelectionAssistantResultCardSize() -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(
                    key: SelectionAssistantResultCardSizePreferenceKey.self,
                    value: geometry.size
                )
            }
        }
    }

    func selectionAssistantMaterial(cornerRadius: CGFloat) -> some View {
        readPaperFloatingSurface(
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            interactive: true
        )
    }
}
