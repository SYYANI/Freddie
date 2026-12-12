import SwiftData
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct GoHomeAction {
    let perform: @MainActor () -> Void
}

private struct GoHomeActionKey: FocusedValueKey {
    typealias Value = GoHomeAction
}

extension FocusedValues {
    var goHomeAction: GoHomeAction? {
        get { self[GoHomeActionKey.self] }
        set { self[GoHomeActionKey.self] = newValue }
    }
}

struct HomeView: View {
    private struct TranslationSetupCheckKey: Equatable {
        let settingsID: UUID?
        let htmlModelID: UUID?
        let pdfModelID: UUID?
        let modifiedAt: Date?
        let didDismiss: Bool

        @MainActor
        init(settings: AppSettings?, didDismiss: Bool) {
            settingsID = settings?.id
            htmlModelID = settings?.selectedHTMLModelProfileID
            pdfModelID = settings?.selectedPDFModelProfileID
            modifiedAt = settings?.modifiedAt
            self.didDismiss = didDismiss
        }
    }

    private struct WritingExcerptCacheKey: Hashable, Sendable {
        let id: UUID
        let modifiedAt: Date
    }

    private struct CachedExcerpt: Equatable {
        let text: String?
    }

    private struct PaperEchoSnapshot: Equatable {
        let id: UUID
        let title: String
        let pageIndex: Int
        let snippet: String?
    }

    private struct HomeEchoLookupKey: Equatable {
        let papers: [PaperEchoSnapshot]
        let writings: [WritingExcerptCacheKey]
        let recorderRevision: Int
        let organizerRevision: Int
    }

    private enum LayoutMetrics {
        static let maxContentWidth: CGFloat = 860
        static let omnibarMaxWidth: CGFloat = 580
        static let horizontalPaddingWide: CGFloat = 48
        static let horizontalPaddingCompact: CGFloat = 24
        static let topPadding: CGFloat = 44
        static let bottomPadding: CGFloat = 56
        static let twoColumnBreakpoint: CGFloat = 620
        static let echoGridBreakpoint: CGFloat = 680
        static let sectionSpacing: CGFloat = 32
        static let columnSpacing: CGFloat = 40
        static let leftColumnRatio: CGFloat = 0.58
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.localizationBundle) private var bundle
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.pdfDisplayAppearance) private var displayAppearance
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    @Query(sort: \Paper.modifiedAt, order: .reverse) private var papers: [Paper]
    @Query(sort: \PaperAttachment.createdAt) private var attachments: [PaperAttachment]
    @Query(sort: \ReadingState.modifiedAt, order: .reverse) private var readingStates: [ReadingState]

    @AppStorage(HomeSetupNoticePreference.dismissedUserDefaultsKey)
    private var didDismissSetupNotice = false

    var settings: AppSettings?
    var writingLibrary: WritingLibrary = .shared
    var echoModel: LearningEchoModel = .shared
    var recorder: LearningRecorder = .shared
    var organizer: LearningOrganizer = .shared
    /// Owned by the reader pane so an import outlives Home leaving the screen.
    var importModel: HomeImportModel
    var onSelectPaper: (UUID) -> Void
    var onContinueTranslation: (UUID) -> Void = { _ in }
    var onOpenWriting: (UUID) -> Void
    var onCreateWriting: () -> Void
    var onOpenCitation: (PaperCitation, String?) -> Void
    var onOpenSettings: (() -> Void)? = nil
    var onAskAgent: ((String, ResearchAgentSeedContext) -> Void)? = nil

    @Binding var query: String
    @Binding var searchIndex: Int

    private var emptyLibrary: Bool { papers.isEmpty && writingLibrary.writings.isEmpty }

    private var results: HomeSearchResults {
        HomeFeedBuilder.search(query: query, papers: papers, writings: writingLibrary.writings)
    }

    #if os(macOS)
    @State private var isOmnibarFocused = false
    @State private var omnibarFocusRequestID = 0
    #else
    @FocusState private var isOmnibarFocused: Bool
    #endif
    @State private var includeArxivHTML = false
    #if os(iOS)
    @State private var isPickingPDF = false
    #endif

    @State private var hasUsableTranslationRoute = true
    @State private var htmlTranslatedPaperIDs: Set<UUID> = []
    @State private var writingExcerpts: [WritingExcerptCacheKey: CachedExcerpt] = [:]
    @State private var homeEchoes: [HomeEchoItem] = []
    @State private var homeOpenQuestion: HomeOpenQuestion?
    @State private var echoPendingDeletion: HomeEchoItem?
    @State private var contentWidth: CGFloat = 760

    private var isPaperAppearance: Bool {
        displayAppearance == .paper
    }

    private var isImporting: Bool {
        importModel.isImporting
    }

    private var displayLocale: Locale {
        if let override = AppLocalization.currentLanguageOverride() {
            return Locale(identifier: override)
        }
        if let preferred = bundle.preferredLocalizations.first {
            return Locale(identifier: preferred)
        }
        return .current
    }

    private var lastOpenedPaperID: UUID? {
        PaperSelectionStore.savedPaperID(settingsPaperID: settings?.lastOpenedPaperID)
    }

    private var continueItems: [HomeContinueReadingItem] {
        HomeFeedBuilder.continueReading(
            papers: papers,
            readingStates: readingStates,
            attachments: attachments,
            htmlTranslatedPaperIDs: htmlTranslatedPaperIDs,
            lastOpenedPaperID: lastOpenedPaperID,
            openedAt: ReadingResumeStore.shared.openedAt,
            limit: HomeFeedBuilder.handLimit
        )
    }

    private var recentWritings: [WritingMetadata] {
        Array(writingLibrary.writings.prefix(3))
    }

    private var recentWritingCacheKeys: [WritingExcerptCacheKey] {
        recentWritings.map { WritingExcerptCacheKey(id: $0.id, modifiedAt: $0.modifiedAt) }
    }

    private var homeEchoLookupKey: HomeEchoLookupKey {
        let resumeStore = ReadingResumeStore.shared
        let paperSnapshots = continueItems.prefix(3).map { item in
            PaperEchoSnapshot(
                id: item.paper.id,
                title: item.paper.title,
                pageIndex: item.pageIndex,
                snippet: resumeStore.text(for: item.paper.id)
            )
        }
        return HomeEchoLookupKey(
            papers: paperSnapshots,
            writings: Array(recentWritingCacheKeys.prefix(2)),
            recorderRevision: recorder.revision,
            organizerRevision: organizer.revision
        )
    }

    var body: some View {
        let intent = HomeInputIntent.classify(query)

        ScrollViewReader { proxy in
            homeScroll(intent: intent)
                .onChange(of: searchIndex, initial: true) { _, index in
                    if case .search = intent { proxy.scrollTo(index) }
                }
        }
    }

    private func homeScroll(intent: HomeInputIntent) -> some View {
        let matches: HomeSearchResults? = if case .search = intent { results } else { nil }
        return ScrollView {
            VStack(alignment: .leading, spacing: LayoutMetrics.sectionSpacing) {
                omnibarSection(intent: intent, matches: matches)
                    .frame(maxWidth: emptyLibrary && intent == .empty ? 460 : LayoutMetrics.omnibarMaxWidth, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)

                if let matches, !isImporting {
                    searchResultsSection(matches)
                        .frame(maxWidth: LayoutMetrics.omnibarMaxWidth, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                } else {
                    workspaceSection
                }
            }
            .frame(maxWidth: LayoutMetrics.maxContentWidth, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
                if width > 0 {
                    contentWidth = width
                }
            }
            .padding(
                .horizontal,
                contentWidth >= LayoutMetrics.twoColumnBreakpoint
                    ? LayoutMetrics.horizontalPaddingWide
                    : LayoutMetrics.horizontalPaddingCompact
            )
            .padding(.top, LayoutMetrics.topPadding)
            .padding(.bottom, LayoutMetrics.bottomPadding)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            homeBackground
                .ignoresSafeArea()
        }
        .onAppear {
            writingLibrary.loadIfNeeded()
            importModel.homeDidAppear()
        }
        .onDisappear {
            importModel.homeDidDisappear()
            if case .search = HomeInputIntent.classify(query) { return }
            query = ""
            searchIndex = 0
        }
        .onChange(of: query) { _, _ in
            searchIndex = 0
            if importModel.errorMessage != nil {
                importModel.errorMessage = nil
            }
        }
        .task(id: TranslationSetupCheckKey(settings: settings, didDismiss: didDismissSetupNotice)) {
            refreshTranslationSetupNeed()
        }
        .task(id: papers.count) {
            refreshHTMLTranslatedPaperIDs()
        }
        .task(id: recentWritingCacheKeys) {
            loadWritingExcerpts(for: recentWritings)
        }
        .task(id: homeEchoLookupKey) {
            await refreshHomeEchoes(for: homeEchoLookupKey)
            let orderedPaperIDs = continueItems.map(\.id) + papers.map(\.id)
            homeOpenQuestion = await HomeFeedBuilder.loadLatestOpenQuestion(for: orderedPaperIDs)
        }
        .confirmationDialog(
            String(localized: "Delete Record?", bundle: bundle),
            isPresented: Binding(
                get: { echoPendingDeletion != nil },
                set: { if !$0 { echoPendingDeletion = nil } }
            ),
            presenting: echoPendingDeletion
        ) { item in
            Button(String(localized: "Delete Record", bundle: bundle), role: .destructive) {
                echoPendingDeletion = nil
                deleteEcho(item)
            }
            Button(String(localized: "Cancel", bundle: bundle), role: .cancel) {}
        } message: { _ in
            Text("This record will no longer appear in Echoes across any paper and won’t be collected again. To hide it only in this paper, choose Not Related.", bundle: bundle)
        }
        #if os(iOS)
        .fileImporter(
            isPresented: $isPickingPDF,
            allowedContentTypes: [.pdf],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    importLocalPDF(url)
                }
            case .failure(let error):
                importModel.errorMessage = error.localizedDescription
            }
        }
        #endif
    }

    @ViewBuilder
    private var homeBackground: some View {
        if isPaperAppearance {
            ReadPaperSurface(role: .reader)
        } else {
            #if os(macOS)
            Color.clear
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            #else
            Color(uiColor: .systemGroupedBackground)
            #endif
        }
    }

    private func omnibarSection(intent: HomeInputIntent, matches: HomeSearchResults?) -> some View {
        let placeholder = emptyLibrary ? String(localized: "Paper link, web address or arXiv ID", bundle: bundle) : String(
            localized: "Search papers and writings, or paste a link to add…",
            bundle: bundle
        )

        return VStack(alignment: .leading, spacing: 10) {
            if emptyLibrary && intent == .empty {
                ReadPaperEmptyState(
                    String(localized: "Add Your First Paper", bundle: bundle),
                    message: String(localized: "Paste a link, enter an arXiv ID, or drop a PDF anywhere.", bundle: bundle)
                )
                .padding(.bottom, -20)
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: ReadPaperFontSize.body, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                #if os(macOS)
                HomeOmnibarTextField(
                    placeholder: placeholder,
                    text: $query,
                    isFocused: $isOmnibarFocused,
                    focusRequestID: omnibarFocusRequestID,
                    isDisabled: isImporting,
                    moveSelection: { delta in
                        guard let matches, !matches.isEmpty else { return false }
                        searchIndex = matches.index(afterMoving: delta, from: searchIndex)
                        return true
                    },
                    askAgent: {
                        guard case .search(let prompt) = intent, let onAskAgent else { return false }
                        query = ""
                        onAskAgent(prompt, ResearchAgentSeedContext(entryPoint: .homeOmnibar))
                        return true
                    },
                    onSubmit: {
                        submitOmnibar(intent: intent)
                    },
                    onEscape: {
                        if !query.isEmpty && !isImporting {
                            query = ""
                            importModel.errorMessage = nil
                            return true
                        }
                        return false
                    }
                )
                #else
                TextField(placeholder, text: $query)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($isOmnibarFocused)
                    .disabled(isImporting)
                    .onSubmit {
                        submitOmnibar(intent: intent)
                    }
                #endif

                if !query.isEmpty && !isImporting {
                    Button {
                        query = ""
                        importModel.errorMessage = nil
                        #if os(macOS)
                        omnibarFocusRequestID &+= 1
                        #else
                        isOmnibarFocused = true
                        #endif
                    } label: {
                        Label(String(localized: "Clear Search", bundle: bundle), systemImage: "xmark.circle.fill")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tertiary)
                    #if os(macOS)
                    .help(String(localized: "Clear Search", bundle: bundle))
                    #endif
                }

                if !emptyLibrary || intent != .empty { omnibarTrailingControls(for: intent, hasMatches: matches?.isEmpty == false) }
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 5)
            #if os(macOS)
            .frame(minHeight: 38)
            #else
            .frame(minHeight: 42)
            #endif
            .contentShape(RoundedRectangle(cornerRadius: ReadPaperRadius.card, style: .continuous))
            #if os(macOS)
            .onTapGesture {
                if !isImporting && !isOmnibarFocused {
                    omnibarFocusRequestID &+= 1
                }
            }
            #endif
            .readPaperEntryWell(isFocused: isOmnibarFocused)
            if emptyLibrary && intent == .empty {
                emptyLibraryActions
            }

            if isImporting {
                if let arxivImportProgress = importModel.arxivProgress {
                    importProgressCard(
                        stepLabel: arxivImportProgress.stepLabel,
                        fractionCompleted: arxivImportProgress.fractionCompleted,
                        title: arxivImportProgress.title,
                        detail: arxivImportProgress.detail
                    )
                } else if let webPageImportProgress = importModel.webPageProgress {
                    importProgressCard(
                        stepLabel: webPageImportProgress.stepLabel,
                        fractionCompleted: webPageImportProgress.fractionCompleted,
                        title: webPageImportProgress.title,
                        detail: webPageImportProgress.detail
                    )
                }
            }

            if let importErrorMessage = importModel.errorMessage {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(importErrorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 8)

                    Button {
                        importModel.errorMessage = nil
                    } label: {
                        Label(String(localized: "Close", bundle: bundle), systemImage: "xmark")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .modifier(HomeCardModifier(isPaperAppearance: isPaperAppearance, colorScheme: colorScheme))
            }

            if !didDismissSetupNotice && !hasUsableTranslationRoute {
                if case .search = intent, !isImporting {
                    EmptyView()
                } else {
                    translationSetupBanner
                }
            }
        }
    }

    @ViewBuilder
    private func omnibarTrailingControls(for intent: HomeInputIntent, hasMatches: Bool) -> some View {
        switch intent {
        case .empty:
            HStack(spacing: 6) {
                Rectangle()
                    .fill(Color.primary.opacity(0.11))
                    .frame(width: 0.75, height: 14)
                    .accessibilityHidden(true)

                HomeOmnibarInlineAction(
                    title: String(localized: "Choose PDF…", bundle: bundle),
                    isDisabled: isImporting,
                    action: chooseLocalPDF
                )
            }

        case .arxiv(_, let rawInput):
            HStack(spacing: 8) {
                #if os(macOS)
                Toggle(String(localized: "Include HTML", bundle: bundle), isOn: $includeArxivHTML)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .disabled(isImporting)
                #else
                Toggle(String(localized: "Include HTML", bundle: bundle), isOn: $includeArxivHTML)
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .font(.caption)
                    .fixedSize()
                    .disabled(isImporting)
                #endif

                Button(String(localized: "Add Paper", bundle: bundle)) {
                    startArxivImport(rawInput)
                }
                .readPaperPillButtonStyle(prominent: true)
                .controlSize(.small)
                .fixedSize()
                .disabled(isImporting)
            }
            .environment(\.readPaperButtonShape, .formRounded)

        case .webPage(_, let rawInput):
            Button(String(localized: "Save Page", bundle: bundle)) {
                startWebPageImport(rawInput)
            }
            .readPaperPillButtonStyle(prominent: true)
            .controlSize(.small)
            .fixedSize()
            .disabled(isImporting)
            .environment(\.readPaperButtonShape, .formRounded)

        case .search(let searchQuery):
            if let onAskAgent, !searchQuery.isEmpty {
                Button {
                    let submitted = searchQuery
                    query = ""
                    onAskAgent(submitted, ResearchAgentSeedContext(entryPoint: .homeOmnibar))
                } label: {
                    HStack(spacing: 5) {
                        Text("Ask Agent", bundle: bundle)
                        #if os(macOS)
                        Text(verbatim: "⌘↵").accessibilityHidden(true)
                        #endif
                    }
                }
                .readPaperPillButtonStyle(prominent: !hasMatches)
                .controlSize(.small)
                .fixedSize()
                .disabled(isImporting)
                .environment(\.readPaperButtonShape, .formRounded)
            }
        }
    }

    private func importProgressCard(
        stepLabel: String,
        fractionCompleted: Double,
        title: String,
        detail: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(stepLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                Text("\(Int(round(fractionCompleted * 100)))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Button(String(localized: "Cancel", bundle: bundle)) {
                    importModel.cancel()
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .font(.caption)
            }

            ProgressView(value: fractionCompleted)
                .progressViewStyle(.linear)

            Text(title)
                .font(.subheadline.weight(.medium))

            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .modifier(HomeCardModifier(isPaperAppearance: isPaperAppearance, colorScheme: colorScheme))
    }

    private var translationSetupBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "translate")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Text("When you are ready to translate, connect a model in Settings.", bundle: bundle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            Button(String(localized: "Set Up Translation…", bundle: bundle)) {
                openTranslationSetup()
            }
            .readPaperPillButtonStyle()
            .controlSize(.small)
            .fixedSize()

            Button {
                didDismissSetupNotice = true
            } label: {
                Label(String(localized: "Close", bundle: bundle), systemImage: "xmark")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .foregroundStyle(.tertiary)
            #if os(macOS)
            .help(String(localized: "Close", bundle: bundle))
            #endif
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .modifier(HomeCardModifier(isPaperAppearance: isPaperAppearance, colorScheme: colorScheme))
    }

    @ViewBuilder
    private var workspaceSection: some View {
        if !emptyLibrary {
            let activeContinueItems = continueItems
            let recentItems = HomeFeedBuilder.recentlyAdded(
                papers: papers,
                attachments: attachments,
                excluding: Set(activeContinueItems.map(\.id)),
                limit: 4
            )

            VStack(alignment: .leading, spacing: LayoutMetrics.sectionSpacing) {
                if !activeContinueItems.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        sectionHeader(Text("Continue Reading", bundle: bundle))

                        HomeReadingHand(
                            items: activeContinueItems,
                            isPaperAppearance: isPaperAppearance,
                            displayLocale: displayLocale,
                            onOpenPaper: onSelectPaper,
                            onContinueTranslation: onContinueTranslation
                        )
                    }
                }

                if !homeEchoes.isEmpty {
                    echoesSection
                }

                if let openQuestion = homeOpenQuestion {
                    openQuestionSection(openQuestion)
                }

                lowerWorkspaceSection(
                    hasContinueItems: !activeContinueItems.isEmpty,
                    recentItems: recentItems
                )
            }
        }
    }

    @ViewBuilder
    private func lowerWorkspaceSection(
        hasContinueItems: Bool,
        recentItems: [HomeRecentPaperItem]
    ) -> some View {
        let showsLeftPaperColumn = !recentItems.isEmpty || !hasContinueItems

        if showsLeftPaperColumn {
            if contentWidth >= LayoutMetrics.twoColumnBreakpoint {
                let leftWidth = floor((contentWidth - LayoutMetrics.columnSpacing) * LayoutMetrics.leftColumnRatio)
                let rightWidth = max(0, contentWidth - LayoutMetrics.columnSpacing - leftWidth)

                HStack(alignment: .top, spacing: LayoutMetrics.columnSpacing) {
                    leftPaperColumn(recentItems: recentItems)
                        .frame(width: leftWidth, alignment: .topLeading)

                    writingSection
                        .frame(width: rightWidth, alignment: .topLeading)
                }
            } else {
                VStack(alignment: .leading, spacing: LayoutMetrics.columnSpacing) {
                    leftPaperColumn(recentItems: recentItems)
                    writingSection
                }
            }
        } else {
            writingSection
        }
    }

    private var emptyLibraryActions: some View {
        HStack(spacing: 8) {
            Button(String(localized: "New Writing", bundle: bundle)) {
                onCreateWriting()
            }
            .readPaperPillButtonStyle()
            .controlSize(.large)

            Button(String(localized: "Choose PDF…", bundle: bundle)) {
                chooseLocalPDF()
            }
            .readPaperPillButtonStyle(prominent: true)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .disabled(isImporting)
    }

    @ViewBuilder
    private func leftPaperColumn(recentItems: [HomeRecentPaperItem]) -> some View {
        if !recentItems.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                sectionHeader(Text("Recently Added", bundle: bundle))

                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(recentItems.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            homeRowDivider
                        }
                        recentPaperRow(item)
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader(Text("Continue Reading", bundle: bundle))

                Text("Paste an arXiv link or web address above, drop a PDF anywhere, or start a new writing.", bundle: bundle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button(String(localized: "Choose PDF…", bundle: bundle)) {
                    chooseLocalPDF()
                }
                .readPaperPillButtonStyle()
                .controlSize(.small)
                .fixedSize()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var writingSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                sectionHeader(Text("Writing", bundle: bundle))

                Spacer(minLength: 8)

                HomeHeaderInlineAction(
                    title: String(localized: "New Writing", bundle: bundle),
                    systemImage: "square.and.pencil",
                    action: onCreateWriting
                )
            }

            if recentWritings.isEmpty {
                Text("No Writings Yet", bundle: bundle)
                    .font(.system(.callout, design: isPaperAppearance ? .serif : .default))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(recentWritings.enumerated()), id: \.element.id) { index, writing in
                        if index > 0 {
                            homeRowDivider
                        }
                        writingRow(writing)
                    }
                }
            }
        }
    }

    private var homeRowDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(isPaperAppearance ? 0.09 : 0.07))
            .frame(height: 0.5)
            .accessibilityHidden(true)
    }

    private func sectionHeader(_ title: Text) -> some View {
        title
            .font(.system(size: ReadPaperFontSize.body, weight: .medium, design: isPaperAppearance ? .serif : .default))
            .foregroundStyle(.secondary)
    }

    private func recentPaperRow(_ item: HomeRecentPaperItem) -> some View {
        HomePlainRow(isPaperAppearance: isPaperAppearance, action: { onSelectPaper(item.paper.id) }) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(item.paper.title)
                    .font(.system(.callout, design: isPaperAppearance ? .serif : .default))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                Text(sourceKindLabel(item.sourceKind))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }
        }
    }

    private func sourceKindLabel(_ kind: HomePaperSourceKind) -> String {
        switch kind {
        case .arxiv:
            return "arXiv"
        case .webPage:
            return String(localized: "Web page", bundle: bundle)
        case .pdf:
            return String(localized: "PDF", bundle: bundle)
        }
    }

    private func writingRow(_ writing: WritingMetadata) -> some View {
        let key = WritingExcerptCacheKey(id: writing.id, modifiedAt: writing.modifiedAt)
        let excerpt = writingExcerpts[key]?.text
        let title = writing.title.isEmpty
            ? String(localized: "Untitled Writing", bundle: bundle)
            : writing.title

        return HomePlainRow(isPaperAppearance: isPaperAppearance, action: { onOpenWriting(writing.id) }) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(.callout, design: isPaperAppearance ? .serif : .default).weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let excerpt, !excerpt.isEmpty {
                    Text(excerpt)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Text(writingMetadataLabel(for: writing))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }

    private func writingMetadataLabel(for writing: WritingMetadata) -> String {
        let citationsCount = writing.citedPaperIDs.count
        if citationsCount > 0 {
            return AppLocalization.format(
                "%1$lld words · %2$lld citations",
                bundle: bundle,
                writing.wordCount,
                citationsCount
            )
        }
        return AppLocalization.format(
            "%lld words",
            bundle: bundle,
            writing.wordCount
        )
    }

    private var echoesSection: some View {
        let paperTitlesByID = Dictionary(
            papers.map { ($0.id, $0.title) },
            uniquingKeysWith: { first, _ in first }
        )

        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader(Text("Echoes", bundle: bundle))

            if contentWidth >= LayoutMetrics.echoGridBreakpoint {
                let columns = Array(
                    repeating: GridItem(.flexible(minimum: 0), spacing: 12, alignment: .top),
                    count: max(1, min(homeEchoes.count, HomeFeedBuilder.homeEchoLimit))
                )
                LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                    ForEach(homeEchoes) { item in
                        homeEchoCard(item, paperTitlesByID: paperTitlesByID)
                    }
                }
                .frame(
                    maxWidth: homeEchoes.count == 1 ? 440 : .infinity,
                    alignment: .leading
                )
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(homeEchoes) { item in
                        homeEchoCard(item, paperTitlesByID: paperTitlesByID)
                    }
                }
            }
        }
    }

    private func homeEchoCard(_ item: HomeEchoItem, paperTitlesByID: [UUID: String]) -> some View {
        let sourceTitle = paperTitlesByID[item.echo.event.paperID]
            ?? String(localized: "Deleted Paper", bundle: bundle)
        let isOpened = echoModel.openedSubjects.contains(item.id)

        return HomeEchoCard(
            item: item,
            sourcePaperTitle: sourceTitle,
            isPaperAppearance: isPaperAppearance,
            colorScheme: colorScheme,
            displayLocale: displayLocale,
            isOpened: isOpened,
            onOpen: { openEcho(item) },
            onDismiss: { dismissEcho(item) },
            onRequestDelete: { echoPendingDeletion = item }
        )
    }

    private func openEcho(_ item: HomeEchoItem) {
        echoModel.markOpened(item.echo)
        onOpenCitation(item.echo.event.citation, item.echo.event.quote)
    }

    private func openQuestionSection(_ item: HomeOpenQuestion) -> some View {
        let paperTitle = papers.first(where: { $0.id == item.paperID })?.title
            ?? String(localized: "Deleted Paper", bundle: bundle)
        let pageLabel = item.pageNumber.map { AppLocalization.format("p. %lld", bundle: bundle, $0) }
        let subtitle = [paperTitle, pageLabel].compactMap { $0 }.joined(separator: " · ")

        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader(Text("Open Question", bundle: bundle))

            VStack(alignment: .leading, spacing: 10) {
                Text(item.question)
                    .font(.system(.callout, design: isPaperAppearance ? .serif : .default).weight(.medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                if let quote = item.quote, !quote.isEmpty {
                    Text(quote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.leading, 8)
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(Color.accentColor.opacity(0.45))
                                .frame(width: 2)
                        }
                }

                HStack(spacing: 10) {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    Button(String(localized: "Open in Paper", bundle: bundle)) {
                        onOpenCitation(item.citation, item.quote)
                    }
                    .readPaperPillButtonStyle()
                    .controlSize(.small)

                    if let onAskAgent {
                        Button(String(localized: "Ask Agent", bundle: bundle)) {
                            let ref = ResearchAgentOpenQuestionRef(
                                paperID: item.paperID,
                                paperTitle: paperTitle,
                                itemID: item.itemID,
                                question: item.question,
                                citation: item.citation,
                                quote: item.quote
                            )
                            let prompt = AppLocalization.format(
                                "Search my library and notes for evidence addressing my open question: %@",
                                bundle: bundle,
                                item.question
                            )
                            onAskAgent(
                                prompt,
                                ResearchAgentSeedContext(
                                    entryPoint: .homeOpenQuestion,
                                    paperID: item.paperID,
                                    paperTitle: paperTitle,
                                    openQuestion: ref
                                )
                            )
                        }
                        .readPaperPillButtonStyle(prominent: true)
                        .controlSize(.small)
                    }
                }
            }
            .padding(14)
            .modifier(HomeCardModifier(isPaperAppearance: isPaperAppearance, colorScheme: colorScheme))
        }
    }

    private func dismissEcho(_ item: HomeEchoItem) {
        withAnimation(.easeOut(duration: 0.2)) {
            homeEchoes.removeAll { $0.id == item.id }
        }
        Task {
            await echoModel.dismiss(item.echo, context: item.dismissalContext)
        }
    }

    private func deleteEcho(_ item: HomeEchoItem) {
        withAnimation(.easeOut(duration: 0.2)) {
            homeEchoes.removeAll { $0.id == item.id }
        }
        Task {
            await recorder.delete(item.echo.event)
            echoModel.forget(item.echo)
        }
    }

    private func searchResultsSection(_ results: HomeSearchResults) -> some View {
        let active = results.index(afterMoving: 0, from: searchIndex)
        return Group {
            if results.isEmpty {
                Text("No matching papers or writings", bundle: bundle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                VStack(alignment: .leading, spacing: 22) {
                    if !results.papers.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            sectionHeader(Text("Papers", bundle: bundle))

                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(results.papers.enumerated()), id: \.element.id) { index, paper in
                                    if index > 0 {
                                        homeRowDivider
                                    }
                                    searchPaperRow(paper, index: index)
                                        .modifier(SearchHighlight(selected: index == active))
                                        .id(index)
                                }
                            }
                        }
                    }

                    if !results.writings.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            sectionHeader(Text("Writings", bundle: bundle))

                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(results.writings.enumerated()), id: \.element.id) { index, writing in
                                    if index > 0 {
                                        homeRowDivider
                                    }
                                    searchWritingRow(writing, citation: results.matchedCitations[writing.id])
                                        .modifier(SearchHighlight(selected: index + results.papers.count == active))
                                        .id(index + results.papers.count)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func searchPaperRow(_ paper: Paper, index: Int) -> some View {
        let subtitleParts: [String] = [
            paper.authors.isEmpty ? nil : paper.authors.prefix(2).joined(separator: ", "),
            paper.arxivID.map { "arXiv:\($0)" } ?? paper.doi
        ].compactMap { $0 }

        return HomePlainRow(isPaperAppearance: isPaperAppearance, action: {
            searchIndex = index
            onSelectPaper(paper.id)
        }) {
            VStack(alignment: .leading, spacing: 3) {
                Text(paper.title)
                    .font(.system(.callout, design: isPaperAppearance ? .serif : .default).weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if !subtitleParts.isEmpty {
                    Text(subtitleParts.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func searchWritingRow(_ writing: WritingMetadata, citation: String?) -> some View {
        let title = writing.title.isEmpty
            ? String(localized: "Untitled Writing", bundle: bundle)
            : writing.title

        return HomePlainRow(isPaperAppearance: isPaperAppearance, action: { onOpenWriting(writing.id) }) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(.callout, design: isPaperAppearance ? .serif : .default).weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(citation.map { AppLocalization.format("Cites “%@”", bundle: bundle, $0) } ?? writingMetadataLabel(for: writing))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Actions & Async Loaders

    private func submitOmnibar(intent: HomeInputIntent) {
        switch intent {
        case .arxiv(_, let rawInput):
            startArxivImport(rawInput)
        case .webPage(_, let rawInput):
            startWebPageImport(rawInput)
        case .search:
            let matches = results
            guard !matches.isEmpty else { return }
            searchIndex = matches.index(afterMoving: 0, from: searchIndex)
            if searchIndex < matches.papers.count {
                onSelectPaper(matches.papers[searchIndex].id)
            } else {
                onOpenWriting(matches.writings[searchIndex - matches.papers.count].id)
            }
        case .empty:
            break
        }
    }

    private func startArxivImport(_ rawInput: String) {
        let identifier: String? = if case .arxiv(let parsed, _) = HomeInputIntent.classify(rawInput) {
            parsed.queryID
        } else {
            nil
        }
        importModel.startArxivImport(
            rawInput,
            identifier: identifier,
            includeHTML: includeArxivHTML,
            modelContext: modelContext,
            onOpenPaper: onSelectPaper
        )
    }

    private func startWebPageImport(_ rawInput: String) {
        importModel.startWebPageImport(
            rawInput,
            modelContext: modelContext,
            onOpenPaper: onSelectPaper
        )
    }

    private func chooseLocalPDF() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose PDF…", bundle: bundle)
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importLocalPDF(url)
        #else
        isPickingPDF = true
        #endif
    }

    private func importLocalPDF(_ url: URL) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        do {
            let paper = try PaperImporter().importLocalPDF(url, modelContext: modelContext)
            importModel.errorMessage = nil
            onSelectPaper(paper.id)
        } catch {
            modelContext.rollback()
            importModel.errorMessage = error.localizedDescription
        }
    }

    private func openTranslationSetup() {
        #if os(macOS)
        TranslationSetupNavigation.showQuickSetup(using: openSettings)
        #else
        UserDefaults.standard.set("general", forKey: "ReadPaper.Settings.SelectedTab")
        onOpenSettings?()
        #endif
    }

    private func refreshTranslationSetupNeed() {
        guard !didDismissSetupNotice else {
            hasUsableTranslationRoute = true
            return
        }
        guard let settings else {
            hasUsableTranslationRoute = false
            return
        }
        let keychainStore = KeychainStore()
        hasUsableTranslationRoute = LLMTranslationSetupStatus.hasUsableRoute(
            settings: settings,
            modelContext: modelContext,
            hasStoredAPIKey: { (try? keychainStore.contains(account: $0)) == true }
        )
    }

    private func refreshHTMLTranslatedPaperIDs() {
        if let ids = try? PaperLibraryFilter.htmlTranslatedPaperIDs(modelContext: modelContext) {
            htmlTranslatedPaperIDs = ids
        }
    }

    private func loadWritingExcerpts(for writings: [WritingMetadata]) {
        for writing in writings {
            let key = WritingExcerptCacheKey(id: writing.id, modifiedAt: writing.modifiedAt)
            guard writingExcerpts[key] == nil else { continue }
            let markdown = try? writingLibrary.markdown(for: writing.id)
            let excerpt = markdown.flatMap { HomeFeedBuilder.writingExcerpt(from: $0) }
            writingExcerpts[key] = CachedExcerpt(text: excerpt)
        }
    }

    private func refreshHomeEchoes(for key: HomeEchoLookupKey) async {
        var sources: [HomeEchoSource] = []

        for snapshot in key.papers {
            guard let snippet = snapshot.snippet,
                  snippet.trimmingCharacters(in: .whitespacesAndNewlines).count >= 12 else {
                continue
            }
            sources.append(
                HomeEchoSource(
                    kind: .paper(id: snapshot.id, title: snapshot.title, pageIndex: snapshot.pageIndex),
                    queryText: snippet,
                    dismissalContext: LearningEchoModel.readingContext(snapshot.id)
                )
            )
        }

        for writing in recentWritings.prefix(2) {
            guard let markdown = try? writingLibrary.markdown(for: writing.id),
                  let queryText = HomeFeedBuilder.writingEchoQueryText(from: markdown) else {
                continue
            }
            let title = writing.title.isEmpty
                ? String(localized: "Untitled Writing", bundle: bundle)
                : writing.title
            sources.append(
                HomeEchoSource(
                    kind: .writing(id: writing.id, title: title, fullText: markdown),
                    queryText: queryText,
                    dismissalContext: LearningEchoModel.writingContext(writing.id)
                )
            )
        }

        guard !sources.isEmpty else {
            homeEchoes = []
            return
        }

        let loaded = await echoModel.homeEchoes(for: sources, limit: HomeFeedBuilder.homeEchoLimit)
        guard !Task.isCancelled else { return }
        homeEchoes = loaded
    }
}

private struct HomeCardModifier: ViewModifier {
    let isPaperAppearance: Bool
    let colorScheme: ColorScheme

    private var fillColor: Color {
        if isPaperAppearance {
            return ReadPaperTheme.cardColor(scheme: colorScheme)
        }
        return Color.primary.opacity(0.032)
    }

    private var borderColor: Color {
        if isPaperAppearance {
            return ReadPaperTheme.cardBorderColor(scheme: colorScheme)
        }
        return Color.primary.opacity(0.05)
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ReadPaperRadius.card, style: .continuous)
        content
            .background {
                shape.fill(fillColor)
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(borderColor, lineWidth: 0.5)
            }
    }
}

private struct SearchHighlight: ViewModifier {
    @Environment(\.localizationBundle) private var bundle
    let selected: Bool

    func body(content: Content) -> some View {
        content
            .padding(.trailing, 60)
            .overlay(alignment: .trailing) {
                if selected {
                    HStack(spacing: 4) {
                        Text("Open", bundle: bundle)
                        Image(systemName: "return")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
                }
            }
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: ReadPaperRadius.control)
                        .fill(Color.accentColor.opacity(0.11))
                        .padding(.horizontal, -8)
                }
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Frameless list row whose text sits flush with its section header at rest and gains a soft
/// rounded hover cushion without shifting layout bounds.
private struct HomePlainRow<Content: View>: View {
    let isPaperAppearance: Bool
    let action: () -> Void
    @ViewBuilder let content: Content

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            content
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background {
            if isHovered {
                RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous)
                    .fill(Color.primary.opacity(isPaperAppearance ? 0.032 : 0.042))
                    .padding(.horizontal, -8)
            }
        }
        #if os(macOS)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        #endif
    }
}

/// Quiet inline action in a Home section header that stays flush at rest and gains a subtle
/// hover fill without shifting the header baseline.
private struct HomeHeaderInlineAction: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: ReadPaperFontSize.caption, weight: .medium))
                Text(title)
                    .font(.system(size: ReadPaperFontSize.footnote, weight: .medium))
            }
            .foregroundStyle(isHovered ? .primary : .secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background {
                if isHovered {
                    RoundedRectangle(cornerRadius: ReadPaperRadius.small, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: ReadPaperRadius.small, style: .continuous))
            .padding(.horizontal, -7)
            .padding(.vertical, -3)
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        #endif
    }
}

/// Quiet inline trailing action inside the empty omnibar, avoiding a nested pill-in-field box.
private struct HomeOmnibarInlineAction: View {
    let title: String
    let isDisabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: ReadPaperFontSize.footnote, weight: .medium))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background {
                    if isHovered {
                        RoundedRectangle(cornerRadius: ReadPaperRadius.small, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: ReadPaperRadius.small, style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.42 : 1)
        #if os(macOS)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        #endif
    }
}

#if os(macOS)
/// Single-line AppKit text field for the Home omnibar that refuses unsolicited initial
/// first-responder assignment when Home opens or replaces the reader, while still focusing
/// normally on direct pointer clicks, Tab navigation, and explicit focus requests.
final class HomeOmnibarAppKitTextField: NSTextField {
    var allowProgrammaticFocus = false
    var onFocusChange: ((Bool) -> Void)?
    var askAgent: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.keyCode == 36, event.modifierFlags.contains(.command),
           let editor = currentEditor() as? NSTextView, !editor.hasMarkedText(),
           askAgent?() == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override var acceptsFirstResponder: Bool {
        guard isEnabled else { return false }
        return shouldAcceptFirstResponder()
    }

    override var canBecomeKeyView: Bool {
        guard isEnabled else { return false }
        if allowProgrammaticFocus {
            return true
        }
        guard let event = NSApp.currentEvent else { return false }
        return event.type == .keyDown && event.keyCode == 48
    }

    override func becomeFirstResponder() -> Bool {
        guard shouldAcceptFirstResponder() else { return false }
        let didBecome = super.becomeFirstResponder()
        if didBecome {
            onFocusChange?(true)
        }
        return didBecome
    }

    override func mouseDown(with event: NSEvent) {
        if isEnabled, currentEditor() == nil {
            focusProgrammatically()
        }
        super.mouseDown(with: event)
    }

    func focusProgrammatically() {
        guard isEnabled, let window else { return }
        allowProgrammaticFocus = true
        defer { allowProgrammaticFocus = false }
        _ = window.makeFirstResponder(self)
    }

    private func shouldAcceptFirstResponder() -> Bool {
        if allowProgrammaticFocus {
            return true
        }
        guard let event = NSApp.currentEvent else {
            return false
        }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            guard event.window === window else { return false }
            let point = convert(event.locationInWindow, from: nil)
            return bounds.insetBy(dx: -36, dy: -12).contains(point)
        case .keyDown:
            // Tab / Shift-Tab key code on macOS.
            return event.keyCode == 48
        default:
            return false
        }
    }
}

/// Also used by the library sidebar's search field: it takes focus only on click or Tab,
/// never automatically when the window opens.
struct HomeOmnibarTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    @Binding var isFocused: Bool
    let focusRequestID: Int
    let isDisabled: Bool
    let moveSelection: (Int) -> Bool
    let askAgent: () -> Bool
    let onSubmit: () -> Void
    /// Returns `true` if Escape handled clearing state and should keep focus, `false` to resign focus.
    let onEscape: () -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            isFocused: $isFocused,
            lastFocusRequestID: focusRequestID,
            onSubmit: onSubmit,
            onEscape: onEscape
        )
    }

    func makeNSView(context: Context) -> HomeOmnibarAppKitTextField {
        let textField = HomeOmnibarAppKitTextField()
        textField.delegate = context.coordinator
        textField.onFocusChange = { [coordinator = context.coordinator] focused in
            coordinator.setFocused(focused)
        }
        textField.placeholderString = placeholder
        textField.setAccessibilityLabel(placeholder)
        textField.stringValue = text
        textField.font = .systemFont(ofSize: ReadPaperFontSize.body)
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.isEditable = true
        textField.isSelectable = true
        textField.usesSingleLineMode = true
        textField.cell?.wraps = false
        textField.cell?.isScrollable = true
        textField.lineBreakMode = .byTruncatingTail
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        textField.isAutomaticTextCompletionEnabled = false
        textField.allowsCharacterPickerTouchBarItem = false
        if #available(macOS 15.2, *) {
            textField.allowsWritingTools = false
        }
        if #available(macOS 15.4, *) {
            textField.allowsWritingToolsAffordance = false
        }
        textField.isEnabled = !isDisabled
        return textField
    }

    func updateNSView(_ nsView: HomeOmnibarAppKitTextField, context: Context) {
        nsView.askAgent = askAgent
        context.coordinator.moveSelection = moveSelection
        context.coordinator.askAgent = askAgent
        context.coordinator.onSubmit = onSubmit
        context.coordinator.onEscape = onEscape
        nsView.placeholderString = placeholder
        nsView.setAccessibilityLabel(placeholder)
        nsView.isEnabled = !isDisabled

        let hasMarkedText = (nsView.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
        if !hasMarkedText && nsView.stringValue != text {
            nsView.stringValue = text
        }

        context.coordinator.configureEditorIfNeeded(for: nsView)

        if context.coordinator.lastFocusRequestID != focusRequestID {
            context.coordinator.lastFocusRequestID = focusRequestID
            nsView.focusProgrammatically()
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        @Binding private var text: String
        @Binding private var isFocused: Bool
        var lastFocusRequestID: Int
        var moveSelection: (Int) -> Bool = { _ in false }
        var askAgent: () -> Bool = { false }
        var onSubmit: () -> Void
        var onEscape: () -> Bool

        init(
            text: Binding<String>,
            isFocused: Binding<Bool>,
            lastFocusRequestID: Int,
            onSubmit: @escaping () -> Void,
            onEscape: @escaping () -> Bool
        ) {
            _text = text
            _isFocused = isFocused
            self.lastFocusRequestID = lastFocusRequestID
            self.onSubmit = onSubmit
            self.onEscape = onEscape
        }

        func setFocused(_ focused: Bool) {
            guard isFocused != focused else { return }
            isFocused = focused
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            setFocused(true)
            if let textField = notification.object as? NSTextField {
                configureEditorIfNeeded(for: textField)
            }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            setFocused(false)
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let textField = notification.object as? NSTextField else { return }
            text = textField.stringValue
        }

        func control(_ control: NSControl, textShouldEndEditing fieldEditor: NSText) -> Bool {
            if let textView = fieldEditor as? NSTextView {
                textView.unmarkText()
                textView.inputContext?.discardMarkedText()
            }
            return true
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            if commandSelector == #selector(NSResponder.moveDown(_:)) { return moveSelection(1) }
            if commandSelector == #selector(NSResponder.moveUp(_:)) { return moveSelection(-1) }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                if NSApp.currentEvent?.modifierFlags.contains(.command) == true && askAgent() { return true }
                onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                guard !textView.hasMarkedText() else { return false }
                if !onEscape() {
                    control.window?.makeFirstResponder(nil)
                    setFocused(false)
                }
                return true
            }
            return false
        }

        @MainActor
        func configureEditorIfNeeded(for textField: NSTextField) {
            guard let editor = textField.currentEditor() as? NSTextView else { return }
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isContinuousSpellCheckingEnabled = false
            editor.isGrammarCheckingEnabled = false
            editor.isAutomaticTextCompletionEnabled = false
            editor.smartInsertDeleteEnabled = false
            if #available(macOS 15.0, *) {
                editor.writingToolsBehavior = .none
            }
        }
    }
}
#endif

private struct HomeEchoCard: View {
    @Environment(\.localizationBundle) private var bundle
    @State private var isHovered = false

    let item: HomeEchoItem
    let sourcePaperTitle: String
    let isPaperAppearance: Bool
    let colorScheme: ColorScheme
    let displayLocale: Locale
    let isOpened: Bool
    let onOpen: () -> Void
    let onDismiss: () -> Void
    let onRequestDelete: () -> Void

    private var event: LearningEvent { item.echo.event }

    private var showsAccessory: Bool {
        #if os(macOS)
        isHovered
        #else
        true
        #endif
    }

    private var anchorLabel: String {
        AppLocalization.format("Related to “%@”", bundle: bundle, item.anchor.title)
    }

    private var locationLabel: String {
        var parts: [String] = []
        if let pageIndex = event.pageIndex {
            parts.append(String(format: String(localized: "p. %lld", bundle: bundle), pageIndex + 1))
        }
        parts.append(
            event.occurredAt.formatted(
                Date.RelativeFormatStyle(presentation: .named).locale(displayLocale)
            )
        )
        return "· " + parts.joined(separator: " · ")
    }

    private var reasonText: String? {
        if let concept = item.echo.conceptName {
            return AppLocalization.format("Concept: %@", bundle: bundle, concept)
        }
        guard item.echo.sharedTerms.isEmpty == false else { return nil }
        return AppLocalization.format(
            "Both mention %@",
            bundle: bundle,
            item.echo.sharedTerms.joined(separator: ", ")
        )
    }

    private var tooltipText: String {
        [event.kind.echoTitle(bundle: bundle), reasonText, anchorLabel].compactMap { $0 }.joined(separator: "\n")
    }

    private var accessibilityLabelText: String {
        [event.kind.echoTitle(bundle: bundle), event.text, event.quote, sourcePaperTitle, locationLabel, anchorLabel]
            .compactMap { $0 }
            .joined(separator: ". ")
    }

    var body: some View {
        cardContent
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                if isHovered {
                    Color.primary.opacity(isPaperAppearance ? 0.025 : 0.035)
                }
            }
            .modifier(HomeCardModifier(isPaperAppearance: isPaperAppearance, colorScheme: colorScheme))
            .opacity(isOpened ? 0.78 : 1)
            .contentShape(RoundedRectangle(cornerRadius: ReadPaperRadius.card, style: .continuous))
            .onTapGesture(perform: onOpen)
            .contextMenu {
                menuActions
            }
            #if os(macOS)
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.14), value: isHovered)
            .help(tooltipText)
            #endif
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityLabelText)
            .accessibilityHint(reasonText ?? "")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onOpen() }
            .accessibilityAction(named: Text("Not Related", bundle: bundle), onDismiss)
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            bodySnippet
            Spacer(minLength: 0)
            footerSection
        }
    }

    @ViewBuilder
    private var bodySnippet: some View {
        if let words = event.text {
            Text(NoteMarkdownRenderer.preview(words))
                .font(.callout)
                .foregroundStyle(.primary)
                .lineLimit(3)
        }

        if let quote = event.quote {
            Text(quote)
                .font(.caption)
                .foregroundStyle(event.text == nil ? .primary : .secondary)
                .lineLimit(event.text == nil ? 3 : 2)
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 2)
                }
        }

        if event.text == nil, event.quote == nil, let response = event.response {
            Text(NoteMarkdownRenderer.preview(response))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    private var footerSection: some View {
        HStack(spacing: 5) {
            Image(systemName: event.kind.systemImage)
                .accessibilityHidden(true)

            Text(sourcePaperTitle)
                .lineLimit(1)
                .truncationMode(.tail)

            Text(locationLabel)
                .lineLimit(1)
                .fixedSize()

            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .overlay(alignment: .trailing) {
            moreMenuButton
        }
    }

    private var moreMenuButton: some View {
        Menu {
            menuActions
        } label: {
            Image(systemName: "ellipsis")
                .frame(width: 20, height: 16)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.leading, 6)
        .background(accessoryBackdrop)
        .opacity(showsAccessory ? 1 : 0)
        .accessibilityLabel(String(localized: "More", bundle: bundle))
    }

    @ViewBuilder
    private var menuActions: some View {
        Button(String(localized: "Open in Paper", bundle: bundle), action: onOpen)
        Divider()
        Button(String(localized: "Not Related", bundle: bundle), action: onDismiss)
        Button(String(localized: "Delete Record…", bundle: bundle), role: .destructive, action: onRequestDelete)
    }

    private var accessoryBackdrop: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(
                isPaperAppearance
                    ? ReadPaperTheme.cardColor(scheme: colorScheme)
                    : Color.clear
            )
            .background(.background, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

/// The papers being read, fanned like a hand of cards, the most recent on the right and on
/// top. The chosen card rises out of the hand and its paper is shown beside it: where the
/// reader stopped and how far it is read and translated. Clicking another card chooses
/// it; clicking the chosen one, or its title, opens the paper.
private struct HomeReadingHand: View {
    static let cardSize = CGSize(width: 112, height: 146)
    static let handSize = CGSize(width: 356, height: 216)
    static let detailWidth: CGFloat = 368
    /// Cards turn about a point below them, as a hand of cards does.
    static let rotationAnchor = CGPoint(x: 0.5, y: 1.3)
    /// Translation is drawn in the accent hue, lighter, like the buffered part of a player's
    /// bar: reading runs over it. A second hue beside the accent clashes on every card.
    static let translatedOpacity = 0.28

    private struct ThumbnailKey: Hashable {
        var url: URL
        var pageIndex: Int
    }

    private struct PlacedCard {
        var item: HomeContinueReadingItem
        var index: Int
        var isSelected: Bool
        var placement: CardHandPlacement
        var rotationDegrees: Double
        var zIndex: Double
    }

    @Environment(\.localizationBundle) private var bundle

    let items: [HomeContinueReadingItem]
    let isPaperAppearance: Bool
    let displayLocale: Locale
    var resumeStore: ReadingResumeStore = .shared
    var onOpenPaper: (UUID) -> Void
    var onContinueTranslation: (UUID) -> Void

    @State private var selectedID: UUID?
    @State private var hoveredID: UUID?
    @State private var pageCounts: [URL: Int] = [:]
    @State private var thumbnails: [ThumbnailKey: CGImage] = [:]

    private var selected: HomeContinueReadingItem? {
        items.first { $0.id == selectedID } ?? items.first
    }

    private func pageCount(_ item: HomeContinueReadingItem) -> Int? {
        item.pdfFileURL.flatMap { pageCounts[$0] }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 36) {
                hand
                detail
                    .frame(width: Self.detailWidth, alignment: .leading)
            }
            VStack(alignment: .center, spacing: 22) {
                hand
                detail
                    .frame(maxWidth: Self.detailWidth, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .readPaperAnimation(.spring(response: 0.35, dampingFraction: 0.82), value: selected?.id)
        .task(id: items.map { "\($0.id.uuidString):\($0.pageIndex)" }) {
            await loadPages()
        }
    }

    private func placedCards(hoveredID: UUID?) -> [PlacedCard] {
        let ordered = Array(items.reversed())
        return ordered.enumerated().map { index, item in
            let isSelected = item.id == selected?.id
            let placement = CardHandPlacement.placement(
                index: index,
                count: ordered.count,
                spacing: ordered.count > 1 ? min(36, 170 / CGFloat(ordered.count - 1)) : 0,
                degreesPerCard: 5,
                arc: 3,
                lift: 30,
                hoverLift: 12,
                isSelected: isSelected,
                isHovered: item.id == hoveredID
            )
            return PlacedCard(
                item: item,
                index: index,
                isSelected: isSelected,
                placement: placement,
                rotationDegrees: isSelected ? placement.rotationDegrees * 0.4 : placement.rotationDegrees,
                // Hovering only lifts a card: bringing it forward would cover the next one.
                zIndex: isSelected ? placement.zIndex : Double(index)
            )
        }
    }

    /// Hit-tests against drawn geometry without hover lift, so lifting a card cannot move it
    /// out from under the pointer and upright bounds of rotated views do not mask neighbors.
    private func card(at point: CGPoint) -> HomeContinueReadingItem? {
        placedCards(hoveredID: nil)
            .sorted { $0.zIndex > $1.zIndex }
            .first {
                $0.placement.contains(
                    point,
                    cardSize: Self.cardSize,
                    in: Self.handSize,
                    rotationDegrees: $0.rotationDegrees,
                    anchor: Self.rotationAnchor
                )
            }?
            .item
    }

    private func moveSelection(by step: Int) -> KeyPress.Result {
        let ordered = Array(items.reversed())
        guard let current = selected, let index = ordered.firstIndex(where: { $0.id == current.id }) else {
            return .ignored
        }
        let next = min(max(index + step, 0), ordered.count - 1)
        selectedID = ordered[next].id
        return .handled
    }

    private func activate(_ item: HomeContinueReadingItem) {
        if item.id == selected?.id {
            onOpenPaper(item.id)
        } else {
            selectedID = item.id
        }
    }

    private var hand: some View {
        ZStack {
            ForEach(placedCards(hoveredID: hoveredID), id: \.item.id) { placed in
                card(placed.item, isSelected: placed.isSelected)
                    .rotationEffect(
                        .degrees(placed.rotationDegrees),
                        anchor: UnitPoint(x: Self.rotationAnchor.x, y: Self.rotationAnchor.y)
                    )
                    .offset(placed.placement.offset)
                    .offset(y: placed.isSelected && placed.item.id == hoveredID ? -5 : 0)
                    .zIndex(placed.zIndex)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(placed.item.paper.title)
                    .accessibilityAddTraits(placed.isSelected ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { activate(placed.item) }
            }
        }
        .frame(width: Self.handSize.width, height: Self.handSize.height)
        .contentShape(Rectangle())
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { moveSelection(by: -1) }
        .onKeyPress(.rightArrow) { moveSelection(by: 1) }
        .onKeyPress(.return) {
            guard let selected else { return .ignored }
            onOpenPaper(selected.id)
            return .handled
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let location):
                let id = card(at: location)?.id
                if id != hoveredID {
                    hoveredID = id
                }
            case .ended:
                hoveredID = nil
            }
        }
        .gesture(SpatialTapGesture().onEnded { value in
            if let item = card(at: value.location) {
                activate(item)
            }
        })
        .readPaperAnimation(.spring(response: 0.28, dampingFraction: 0.8), value: hoveredID)
    }

    private func card(_ item: HomeContinueReadingItem, isSelected: Bool) -> some View {
        let count = pageCount(item)
        let thumbnail = item.pdfFileURL.flatMap { thumbnails[ThumbnailKey(url: $0, pageIndex: item.pageIndex)] }
        let sheetFill = isPaperAppearance
            ? Color(red: 0.985, green: 0.973, blue: 0.945)
            : Color.white

        return VStack(alignment: .leading, spacing: 6) {
            Text(item.paper.title)
                .font(.system(size: ReadPaperFontSize.glyph, weight: .semibold, design: isPaperAppearance ? .serif : .default))
                .foregroundStyle(Color.black.opacity(0.85))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            if let thumbnail {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        Image(decorative: thumbnail, scale: 2)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .blendMode(isPaperAppearance ? .multiply : .normal)
                    }
                    .clipped()
                    .opacity(0.72)
            } else {
                HomeCardPlaceholderLines()
            }

            progressBar(
                read: item.readFraction(pageCount: count) ?? 0,
                translated: item.translatedFraction(pageCount: count) ?? 0
            )
        }
        .padding(EdgeInsets(top: 10, leading: 9, bottom: 8, trailing: 9))
        .frame(width: Self.cardSize.width, height: Self.cardSize.height, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous)
                .fill(sheetFill)
                .shadow(color: .black.opacity(isSelected ? 0.2 : 0.1), radius: isSelected ? 10 : 4, y: isSelected ? 6 : 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : Color.black.opacity(0.08), lineWidth: isSelected ? 2 : 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous))
    }

    private func progressBar(read: Double, translated: Double) -> some View {
        let read = min(max(read, 0), 1)
        let translated = min(max(translated, 0), 1)
        return GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.black.opacity(0.06))
                Capsule()
                    .fill(Color.accentColor.opacity(Self.translatedOpacity))
                    .frame(width: geometry.size.width * translated)
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: geometry.size.width * read)
            }
        }
        .frame(height: 3)
    }

    @ViewBuilder
    private var detail: some View {
        if let item = selected {
            let count = pageCount(item)
            let summary = statusSummary(for: item, pageCount: count)

            VStack(alignment: .leading, spacing: 11) {
                Button {
                    onOpenPaper(item.id)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.paper.title)
                            .font(.system(.title3, design: isPaperAppearance ? .serif : .default).weight(.medium))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)

                        if !item.paper.authors.isEmpty {
                            Text(item.paper.displayAuthors)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if let snippet = resumeStore.text(for: item.id) {
                    Text(snippet)
                        .font(.system(size: ReadPaperFontSize.body, design: .serif))
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 14) {
                        HomePageStrip(item: item, pageCount: count, summaryLabel: summary)
                            .frame(height: 26)

                        if item.canContinueTranslation(pageCount: count) {
                            Button {
                                onContinueTranslation(item.id)
                            } label: {
                                Label(String(localized: "Continue Translation", bundle: bundle), systemImage: "translate")
                            }
                            .readPaperPillButtonStyle()
                            .controlSize(.small)
                            .fixedSize()
                        }
                    }

                    Text(summary)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .id(item.id)
            .transition(.opacity)
        }
    }

    private func statusSummary(for item: HomeContinueReadingItem, pageCount: Int?) -> String {
        var parts: [String] = []
        if item.readsHTML {
            let percent = Int(((item.readFraction(pageCount: nil) ?? 0) * 100).rounded())
            if percent > 0 {
                parts.append(AppLocalization.format("%lld%% read", bundle: bundle, percent))
            } else {
                parts.append(
                    item.hasHTMLTranslation
                        ? String(localized: "Bilingual HTML", bundle: bundle)
                        : String(localized: "HTML", bundle: bundle)
                )
            }
            if item.hasHTMLTranslation && percent > 0 {
                parts.append(String(localized: "Bilingual HTML", bundle: bundle))
            }
        } else if let pageCount {
            parts.append(AppLocalization.format("Page %1$lld of %2$lld", bundle: bundle, item.pageIndex + 1, pageCount))
            if let fraction = item.readFraction(pageCount: pageCount) {
                let percent = Int((fraction * 100).rounded())
                parts.append(AppLocalization.format("%lld%% read", bundle: bundle, percent))
            }
        } else {
            parts.append(AppLocalization.format("Page %lld", bundle: bundle, item.pageIndex + 1))
        }

        if !item.readsHTML, item.hasTranslatedPDF {
            if let last = item.translatedLastPage {
                parts.append(AppLocalization.format("%lld pages translated", bundle: bundle, last))
            } else {
                parts.append(String(localized: "Fully translated", bundle: bundle))
            }
        } else {
            parts.append(
                item.lastReadAt.formatted(
                    Date.RelativeFormatStyle(presentation: .named).locale(displayLocale)
                )
            )
        }
        return parts.joined(separator: " · ")
    }

    private func loadPages() async {
        for item in items {
            guard let url = item.pdfFileURL else { continue }
            let key = ThumbnailKey(url: url, pageIndex: item.pageIndex)
            guard pageCounts[url] == nil || thumbnails[key] == nil else { continue }
            let pageIndex = item.pageIndex
            let result = await Task.detached(priority: .utility) {
                (HomePDFThumbnail.pageCount(of: url), HomePDFThumbnail.thumbnail(of: url, pageIndex: pageIndex, width: 220))
            }.value
            guard !Task.isCancelled else { return }
            if let count = result.0 {
                pageCounts[url] = count
            }
            if let image = result.1 {
                thumbnails[key] = image
            }
        }
    }
}

/// Text lines standing in for a page that has no image (web pages or pending thumbnails).
private struct HomeCardPlaceholderLines: View {
    private static let widths: [CGFloat] = [1, 0.95, 1, 0.9, 1, 0.62, 1, 0.97, 1, 0.86]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(Self.widths.enumerated()), id: \.offset) { _, width in
                GeometryReader { geometry in
                    Capsule()
                        .fill(Color.black.opacity(0.1))
                        .frame(width: geometry.size.width * width)
                }
                .frame(height: 2)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityHidden(true)
    }
}

/// A tick per page: the page left at tall and solid, read pages in the accent, unread
/// translated pages a light tint of it, the rest grey. Web pages, and PDFs too long for
/// ticks, get one bar with reading drawn over translation.
private struct HomePageStrip: View {
    let item: HomeContinueReadingItem
    let pageCount: Int?
    let summaryLabel: String

    private static let maxTicks = 80

    var body: some View {
        Canvas { context, size in
            if let pageCount, !item.readsHTML, pageCount > 0, pageCount <= Self.maxTicks {
                drawTicks(in: &context, size: size, pageCount: pageCount)
            } else {
                drawBar(in: &context, size: size)
            }
        }
        .frame(minWidth: 120, maxWidth: .infinity)
        #if os(macOS)
        .help(summaryLabel)
        #endif
        .accessibilityElement()
        .accessibilityLabel(summaryLabel)
    }

    private func drawTicks(in context: inout GraphicsContext, size: CGSize, pageCount: Int) {
        let gap: CGFloat = 3
        let tickWidth = min(8, max(1.5, (size.width - gap * CGFloat(pageCount - 1)) / CGFloat(pageCount)))
        let translatedPages = item.hasTranslatedPDF ? (item.translatedLastPage ?? pageCount) : 0
        let current = min(max(item.pageIndex + 1, 1), pageCount)
        for page in 1...pageCount {
            let x = CGFloat(page - 1) * (tickWidth + gap)
            let isCurrent = page == current
            let height: CGFloat = isCurrent ? size.height : 12
            let color: Color = isCurrent
                ? .accentColor
                : page < current
                    ? Color.accentColor.opacity(0.55)
                    : page <= translatedPages
                        ? Color.accentColor.opacity(HomeReadingHand.translatedOpacity)
                        : Color.primary.opacity(0.1)
            context.fill(
                Path(roundedRect: CGRect(x: x, y: size.height - height, width: tickWidth, height: height), cornerRadius: 1),
                with: .color(color)
            )
        }
    }

    private func drawBar(in context: inout GraphicsContext, size: CGSize) {
        let read = min(max(item.readFraction(pageCount: pageCount) ?? 0, 0), 1)
        let translated = min(max(item.translatedFraction(pageCount: pageCount) ?? 0, 0), 1)
        let track = CGRect(x: 0, y: size.height - 5, width: size.width, height: 5)
        context.fill(Path(roundedRect: track, cornerRadius: 2.5), with: .color(Color.primary.opacity(0.08)))
        if translated > 0 {
            context.fill(
                Path(roundedRect: CGRect(x: 0, y: track.minY, width: size.width * translated, height: 5), cornerRadius: 2.5),
                with: .color(Color.accentColor.opacity(HomeReadingHand.translatedOpacity))
            )
        }
        context.fill(
            Path(roundedRect: CGRect(x: 0, y: track.minY, width: size.width * read, height: 5), cornerRadius: 2.5),
            with: .color(.accentColor)
        )
    }
}

/// The reader's notice for a Home import that finished after the reader left Home.
struct HomeImportNoticeView: View {
    let notice: HomeImportModel.Notice
    var onOpenPaper: (UUID) -> Void
    var onDismiss: () -> Void

    @Environment(\.localizationBundle) private var bundle

    var body: some View {
        HStack(spacing: 10) {
            switch notice {
            case .added(let paperID, let title):
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                Text(AppLocalization.format("Added “%@”", bundle: bundle, title))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button(String(localized: "Open", bundle: bundle)) {
                    onDismiss()
                    onOpenPaper(paperID)
                }
                .readPaperGlassButtonStyle(prominent: true)
                .controlSize(.small)
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(AppLocalization.format("Couldn’t add the paper: %@", bundle: bundle, message))
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                onDismiss()
            } label: {
                Label(String(localized: "Close", bundle: bundle), systemImage: "xmark")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .controlSize(.small)
            #if os(macOS)
            .help(String(localized: "Close", bundle: bundle))
            #endif
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: 520)
        .readPaperFloatingSurface(in: Capsule())
    }
}
