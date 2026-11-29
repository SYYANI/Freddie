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

    private struct OpenQuestionLookupKey: Equatable {
        let paperIDs: [UUID]
        let organizerRevision: Int
    }

    private enum LayoutMetrics {
        static let maxContentWidth: CGFloat = 820
        static let horizontalPadding: CGFloat = 28
        static let verticalPadding: CGFloat = 24
        static let twoColumnBreakpoint: CGFloat = 620
        static let columnSpacing: CGFloat = 20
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
    var onSelectPaper: (UUID) -> Void
    var onOpenWriting: (UUID) -> Void
    var onCreateWriting: () -> Void
    var onOpenCitation: (PaperCitation, String?) -> Void
    var onOpenSettings: (() -> Void)? = nil

    @State private var query = ""
    @FocusState private var isOmnibarFocused: Bool
    @State private var includeArxivHTML = false
    @State private var isImporting = false
    @State private var arxivImportProgress: ArxivImportProgress?
    @State private var webPageImportProgress: WebPageImportProgress?
    @State private var importErrorMessage: String?
    @State private var importTask: Task<Void, Never>?
    #if os(iOS)
    @State private var isPickingPDF = false
    #endif

    @State private var hasUsableTranslationRoute = true
    @State private var htmlTranslatedPaperIDs: Set<UUID> = []
    @State private var writingExcerpts: [WritingExcerptCacheKey: CachedExcerpt] = [:]
    @State private var openQuestion: HomeOpenQuestion?
    @State private var contentWidth: CGFloat = 760

    private var isPaperAppearance: Bool {
        displayAppearance == .paper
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

    private var recentWritings: [WritingMetadata] {
        Array(writingLibrary.writings.prefix(3))
    }

    private var recentWritingCacheKeys: [WritingExcerptCacheKey] {
        recentWritings.map { WritingExcerptCacheKey(id: $0.id, modifiedAt: $0.modifiedAt) }
    }

    private var openQuestionLookupKey: OpenQuestionLookupKey {
        OpenQuestionLookupKey(
            paperIDs: Array(papers.prefix(10).map(\.id)),
            organizerRevision: LearningOrganizer.shared.revision
        )
    }

    var body: some View {
        let intent = HomeInputIntent.classify(query)

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                omnibarSection(intent: intent)

                if case .search(let searchQuery) = intent, !isImporting {
                    searchResultsSection(query: searchQuery)
                } else {
                    if !didDismissSetupNotice && !hasUsableTranslationRoute {
                        translationSetupBanner
                    }

                    workspaceSection
                }
            }
            .frame(maxWidth: LayoutMetrics.maxContentWidth, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
                if width > 0 {
                    contentWidth = width
                }
            }
            .padding(.horizontal, LayoutMetrics.horizontalPadding)
            .padding(.vertical, LayoutMetrics.verticalPadding)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            homeBackground
                .ignoresSafeArea()
        }
        .onAppear {
            writingLibrary.loadIfNeeded()
        }
        .onDisappear {
            importTask?.cancel()
            importTask = nil
        }
        .onChange(of: query) { _, _ in
            if importErrorMessage != nil {
                importErrorMessage = nil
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
        .task(id: openQuestionLookupKey) {
            await refreshOpenQuestion(for: openQuestionLookupKey.paperIDs)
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
                importErrorMessage = error.localizedDescription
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

    private func omnibarSection(intent: HomeInputIntent) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                TextField(
                    String(localized: "Search papers and writings, or paste a link to add…", bundle: bundle),
                    text: $query
                )
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .focused($isOmnibarFocused)
                .disabled(isImporting)
                .onSubmit {
                    submitOmnibar(intent: intent)
                }

                if !query.isEmpty && !isImporting {
                    Button {
                        query = ""
                        importErrorMessage = nil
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

                omnibarTrailingControls(for: intent)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .readPaperFieldWell(isFocused: isOmnibarFocused)

            if isImporting {
                if let arxivImportProgress {
                    importProgressCard(
                        stepLabel: arxivImportProgress.stepLabel,
                        fractionCompleted: arxivImportProgress.fractionCompleted,
                        title: arxivImportProgress.title,
                        detail: arxivImportProgress.detail
                    )
                } else if let webPageImportProgress {
                    importProgressCard(
                        stepLabel: webPageImportProgress.stepLabel,
                        fractionCompleted: webPageImportProgress.fractionCompleted,
                        title: webPageImportProgress.title,
                        detail: webPageImportProgress.detail
                    )
                }
            }

            if let importErrorMessage {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(importErrorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 8)

                    Button {
                        self.importErrorMessage = nil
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
        }
    }

    @ViewBuilder
    private func omnibarTrailingControls(for intent: HomeInputIntent) -> some View {
        switch intent {
        case .empty:
            Button {
                chooseLocalPDF()
            } label: {
                Text("Choose PDF…", bundle: bundle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .fixedSize()
            .disabled(isImporting)

        case .arxiv(_, let rawInput):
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
            .readPaperGlassButtonStyle(prominent: true)
            .controlSize(.small)
            .fixedSize()
            .disabled(isImporting)

        case .webPage(_, let rawInput):
            Button(String(localized: "Save Page", bundle: bundle)) {
                startWebPageImport(rawInput)
            }
            .readPaperGlassButtonStyle(prominent: true)
            .controlSize(.small)
            .fixedSize()
            .disabled(isImporting)

        case .search:
            EmptyView()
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
                    importTask?.cancel()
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
            .readPaperGlassButtonStyle()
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
        if papers.isEmpty && writingLibrary.writings.isEmpty {
            emptyLibraryWelcomeCard
        } else {
            let continueItems = HomeFeedBuilder.continueReading(
                papers: papers,
                readingStates: readingStates,
                attachments: attachments,
                htmlTranslatedPaperIDs: htmlTranslatedPaperIDs,
                lastOpenedPaperID: lastOpenedPaperID,
                limit: 3
            )
            let recentItems = HomeFeedBuilder.recentlyAdded(
                papers: papers,
                attachments: attachments,
                excluding: Set(continueItems.map(\.id)),
                limit: 3
            )

            if contentWidth >= LayoutMetrics.twoColumnBreakpoint {
                let leftWidth = floor((contentWidth - LayoutMetrics.columnSpacing) * LayoutMetrics.leftColumnRatio)
                let rightWidth = max(0, contentWidth - LayoutMetrics.columnSpacing - leftWidth)

                HStack(alignment: .top, spacing: LayoutMetrics.columnSpacing) {
                    leftColumn(continueItems: continueItems, recentItems: recentItems)
                        .frame(width: leftWidth, alignment: .topLeading)

                    rightColumn
                        .frame(width: rightWidth, alignment: .topLeading)
                }
            } else {
                VStack(alignment: .leading, spacing: LayoutMetrics.columnSpacing) {
                    leftColumn(continueItems: continueItems, recentItems: recentItems)
                    rightColumn
                }
            }
        }
    }

    private var emptyLibraryWelcomeCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Paste an arXiv link or web address above, drop a PDF anywhere, or start a new writing.", bundle: bundle)
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button(String(localized: "Choose PDF…", bundle: bundle)) {
                    chooseLocalPDF()
                }
                .readPaperGlassButtonStyle()
                .controlSize(.regular)

                Button(String(localized: "New Writing", bundle: bundle)) {
                    onCreateWriting()
                }
                .readPaperGlassButtonStyle()
                .controlSize(.regular)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(HomeCardModifier(isPaperAppearance: isPaperAppearance, colorScheme: colorScheme))
    }

    private func leftColumn(
        continueItems: [HomeContinueReadingItem],
        recentItems: [HomeRecentPaperItem]
    ) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            if !continueItems.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(Text("Continue Reading", bundle: bundle))

                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(continueItems) { item in
                            continueReadingCard(item)
                        }
                    }
                }
            }

            if !recentItems.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(Text("Recently Added", bundle: bundle))

                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(recentItems.enumerated()), id: \.element.id) { index, item in
                            if index > 0 {
                                Divider()
                                    .padding(.horizontal, 14)
                                    .opacity(0.55)
                            }
                            recentPaperRow(item)
                        }
                    }
                    .modifier(HomeCardModifier(isPaperAppearance: isPaperAppearance, colorScheme: colorScheme))
                }
            }

            if continueItems.isEmpty && recentItems.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    sectionHeader(Text("Continue Reading", bundle: bundle))

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Paste an arXiv link or web address above, drop a PDF anywhere, or start a new writing.", bundle: bundle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Button(String(localized: "Choose PDF…", bundle: bundle)) {
                            chooseLocalPDF()
                        }
                        .buttonStyle(.borderless)
                        .font(.callout)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(HomeCardModifier(isPaperAppearance: isPaperAppearance, colorScheme: colorScheme))
                }
            }
        }
    }

    private var rightColumn: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    sectionHeader(Text("Writing", bundle: bundle))

                    Spacer(minLength: 8)

                    Button {
                        onCreateWriting()
                    } label: {
                        Label(String(localized: "New Writing", bundle: bundle), systemImage: "square.and.pencil")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }

                if recentWritings.isEmpty {
                    HomeInteractiveCard(
                        isPaperAppearance: isPaperAppearance,
                        colorScheme: colorScheme,
                        action: onCreateWriting
                    ) {
                        HStack(spacing: 8) {
                            Image(systemName: "square.and.pencil")
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                            Text("New Writing", bundle: bundle)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(recentWritings) { writing in
                            writingCard(writing)
                        }
                    }
                }
            }

            if let question = openQuestion,
               let paperTitle = papers.first(where: { $0.id == question.paperID })?.title {
                openQuestionCard(question, paperTitle: paperTitle)
            }
        }
    }

    private func sectionHeader(_ title: Text) -> some View {
        title
            .font(.system(.subheadline, design: isPaperAppearance ? .serif : .default).weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private func continueReadingCard(_ item: HomeContinueReadingItem) -> some View {
        HomeInteractiveCard(
            isPaperAppearance: isPaperAppearance,
            colorScheme: colorScheme,
            action: { onSelectPaper(item.paper.id) }
        ) {
            VStack(alignment: .leading, spacing: 6) {
                Text(item.paper.title)
                    .font(.system(.body, design: isPaperAppearance ? .serif : .default).weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(continueReadingLeadingLabel(for: item))
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    Text(continueReadingTrailingLabel(for: item))
                        .lineLimit(1)
                        .fixedSize()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func continueReadingLeadingLabel(for item: HomeContinueReadingItem) -> String {
        switch item.readerMode {
        case .html:
            return item.hasHTMLTranslation
                ? String(localized: "Bilingual HTML", bundle: bundle)
                : String(localized: "HTML", bundle: bundle)
        case .bilingualPDF:
            return AppLocalization.format(
                "Page %1$lld · %2$@",
                bundle: bundle,
                item.pageIndex + 1,
                String(localized: "Bilingual PDF", bundle: bundle)
            )
        case .translatedPDF:
            return AppLocalization.format(
                "Page %1$lld · %2$@",
                bundle: bundle,
                item.pageIndex + 1,
                String(localized: "Translated PDF", bundle: bundle)
            )
        case .pdf:
            return AppLocalization.format(
                "Page %lld",
                bundle: bundle,
                item.pageIndex + 1
            )
        }
    }

    private func continueReadingTrailingLabel(for item: HomeContinueReadingItem) -> String {
        if let translatedLastPage = item.translatedLastPage {
            return AppLocalization.format(
                "Translated through p. %lld",
                bundle: bundle,
                translatedLastPage
            )
        }
        return item.lastReadAt.formatted(
            Date.RelativeFormatStyle(presentation: .named).locale(displayLocale)
        )
    }

    private func recentPaperRow(_ item: HomeRecentPaperItem) -> some View {
        HomeInteractiveRow(action: { onSelectPaper(item.paper.id) }) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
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

    private func writingCard(_ writing: WritingMetadata) -> some View {
        let key = WritingExcerptCacheKey(id: writing.id, modifiedAt: writing.modifiedAt)
        let excerpt = writingExcerpts[key]?.text
        let title = writing.title.isEmpty
            ? String(localized: "Untitled Writing", bundle: bundle)
            : writing.title

        return HomeInteractiveCard(
            isPaperAppearance: isPaperAppearance,
            colorScheme: colorScheme,
            action: { onOpenWriting(writing.id) }
        ) {
            VStack(alignment: .leading, spacing: 5) {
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

    private func openQuestionCard(_ question: HomeOpenQuestion, paperTitle: String) -> some View {
        HomeInteractiveCard(
            isPaperAppearance: isPaperAppearance,
            colorScheme: colorScheme,
            action: { onOpenCitation(question.citation, question.quote) }
        ) {
            VStack(alignment: .leading, spacing: 8) {
                Text(question.question)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.14))
                            .frame(width: 2)
                    }

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(openQuestionSourceLabel(paperTitle: paperTitle, pageNumber: question.pageNumber))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 8)

                    Text("Open in Paper", bundle: bundle)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
            }
        }
    }

    private func openQuestionSourceLabel(paperTitle: String, pageNumber: Int?) -> String {
        if let pageNumber {
            return AppLocalization.format(
                "From “%1$@” · p. %2$lld",
                bundle: bundle,
                paperTitle,
                pageNumber
            )
        }
        return AppLocalization.format(
            "From “%@”",
            bundle: bundle,
            paperTitle
        )
    }

    private func searchResultsSection(query searchQuery: String) -> some View {
        let results = HomeFeedBuilder.search(
            query: searchQuery,
            papers: papers,
            writings: writingLibrary.writings
        )

        return Group {
            if results.isEmpty {
                Text("No matching papers or writings", bundle: bundle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(HomeCardModifier(isPaperAppearance: isPaperAppearance, colorScheme: colorScheme))
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    if !results.papers.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            sectionHeader(Text("Papers", bundle: bundle))

                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(results.papers.enumerated()), id: \.element.id) { index, paper in
                                    if index > 0 {
                                        Divider()
                                            .padding(.horizontal, 14)
                                            .opacity(0.55)
                                    }
                                    searchPaperRow(paper)
                                }
                            }
                            .modifier(HomeCardModifier(isPaperAppearance: isPaperAppearance, colorScheme: colorScheme))
                        }
                    }

                    if !results.writings.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            sectionHeader(Text("Writings", bundle: bundle))

                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(results.writings.enumerated()), id: \.element.id) { index, writing in
                                    if index > 0 {
                                        Divider()
                                            .padding(.horizontal, 14)
                                            .opacity(0.55)
                                    }
                                    searchWritingRow(writing)
                                }
                            }
                            .modifier(HomeCardModifier(isPaperAppearance: isPaperAppearance, colorScheme: colorScheme))
                        }
                    }
                }
            }
        }
    }

    private func searchPaperRow(_ paper: Paper) -> some View {
        let subtitleParts: [String] = [
            paper.authors.isEmpty ? nil : paper.authors.prefix(2).joined(separator: ", "),
            paper.arxivID.map { "arXiv:\($0)" } ?? paper.doi
        ].compactMap { $0 }

        return HomeInteractiveRow(action: { onSelectPaper(paper.id) }) {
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

    private func searchWritingRow(_ writing: WritingMetadata) -> some View {
        let title = writing.title.isEmpty
            ? String(localized: "Untitled Writing", bundle: bundle)
            : writing.title

        return HomeInteractiveRow(action: { onOpenWriting(writing.id) }) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title)
                    .font(.system(.callout, design: isPaperAppearance ? .serif : .default).weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                Text(writingMetadataLabel(for: writing))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize()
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
        case .empty, .search:
            break
        }
    }

    private func startArxivImport(_ rawInput: String) {
        guard !isImporting else { return }
        let identifier: String? = if case .arxiv(let parsed, _) = HomeInputIntent.classify(rawInput) {
            parsed.queryID
        } else {
            nil
        }
        let includeHTML = includeArxivHTML
        isImporting = true
        importErrorMessage = nil
        webPageImportProgress = nil
        arxivImportProgress = .resolvingInput(identifier: identifier, includesHTML: includeHTML)

        importTask = Task { @MainActor in
            do {
                let paper = try await PaperImporter().importArxiv(
                    rawInput,
                    modelContext: modelContext,
                    includeHTML: includeHTML
                ) { progress in
                    arxivImportProgress = progress
                }
                if !Task.isCancelled {
                    query = ""
                    arxivImportProgress = nil
                    isImporting = false
                    importTask = nil
                    onSelectPaper(paper.id)
                    return
                }
            } catch is CancellationError {
                // Handled below.
            } catch {
                if !Task.isCancelled {
                    importErrorMessage = error.localizedDescription
                }
            }
            arxivImportProgress = nil
            isImporting = false
            importTask = nil
        }
    }

    private func startWebPageImport(_ rawInput: String) {
        guard !isImporting else { return }
        isImporting = true
        importErrorMessage = nil
        arxivImportProgress = nil
        webPageImportProgress = .validatingURL()

        importTask = Task { @MainActor in
            do {
                let paper = try await PaperImporter().importWebPage(
                    rawInput,
                    modelContext: modelContext
                ) { progress in
                    webPageImportProgress = progress
                }
                if !Task.isCancelled {
                    query = ""
                    webPageImportProgress = nil
                    isImporting = false
                    importTask = nil
                    onSelectPaper(paper.id)
                    return
                }
            } catch is CancellationError {
                // Handled below.
            } catch {
                if !Task.isCancelled {
                    importErrorMessage = error.localizedDescription
                }
            }
            webPageImportProgress = nil
            isImporting = false
            importTask = nil
        }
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
            importErrorMessage = nil
            onSelectPaper(paper.id)
        } catch {
            modelContext.rollback()
            importErrorMessage = error.localizedDescription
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

    private func refreshOpenQuestion(for paperIDs: [UUID]) async {
        guard !paperIDs.isEmpty else {
            openQuestion = nil
            return
        }
        let loaded = await HomeFeedBuilder.loadLatestOpenQuestion(for: paperIDs)
        guard !Task.isCancelled else { return }
        openQuestion = loaded
    }
}

private struct HomeCardModifier: ViewModifier {
    let isPaperAppearance: Bool
    let colorScheme: ColorScheme

    private var fillColor: Color {
        if isPaperAppearance {
            return ReadPaperTheme.cardColor(scheme: colorScheme)
        }
        #if os(macOS)
        return Color(nsColor: .controlBackgroundColor).opacity(0.65)
        #else
        return Color(uiColor: .secondarySystemGroupedBackground)
        #endif
    }

    private var borderColor: Color {
        if isPaperAppearance {
            return ReadPaperTheme.cardBorderColor(scheme: colorScheme)
        }
        #if os(macOS)
        return Color.primary.opacity(0.08)
        #else
        return Color(uiColor: .separator).opacity(0.32)
        #endif
    }

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(fillColor)
            }
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.75)
            }
    }
}

private struct HomeInteractiveCard<Content: View>: View {
    let isPaperAppearance: Bool
    let colorScheme: ColorScheme
    let action: () -> Void
    @ViewBuilder let content: Content

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            content
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    if isHovered {
                        Color.primary.opacity(isPaperAppearance ? 0.025 : 0.035)
                    }
                }
                .modifier(HomeCardModifier(isPaperAppearance: isPaperAppearance, colorScheme: colorScheme))
                .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.14), value: isHovered)
        #endif
    }
}

private struct HomeInteractiveRow<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: Content

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            content
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isHovered ? Color.primary.opacity(0.035) : .clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        #endif
    }
}
