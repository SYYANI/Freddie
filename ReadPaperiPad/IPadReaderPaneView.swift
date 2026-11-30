import PDFKit
import SwiftData
import SwiftUI
import UIKit

struct IPadReaderPaneView: View {
    private enum PrimaryReaderMode: String, Identifiable {
        case html
        case pdf

        var id: String { rawValue }
    }

    private enum PDFTranslationScope {
        case firstPages(Int)
        case allPages
    }

    private struct TranslationProgressState: Equatable {
        let processed: Int
        let total: Int
    }

    private struct TranslationActivityOutcome: Equatable {
        let phase: TranslationActivityCapsule.Phase
        let message: String?
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.localizationBundle) private var bundle
    @Environment(\.pdfDisplayAppearance) private var appearance
    @AppStorage(HTMLReaderTypography.fontSizeUserDefaultsKey)
    private var htmlFontSize = HTMLReaderTypography.defaultFontSize
    @AppStorage(PDFTranslationBatchPreference.userDefaultsKey)
    private var pdfTranslationBatchSizeRawValue = PDFTranslationBatchPreference.defaultValue
    @AppStorage(BabelDocSemanticHintPreference.userDefaultsKey)
    private var babelDocSemanticHintsEnabled = BabelDocSemanticHintPreference.defaultValue

    let paper: Paper?
    let attachments: [PaperAttachment]
    let settings: AppSettings?
    @Binding var noteSelectionContext: NoteSelectionContext?
    @Binding var noteNavigationRequest: NoteNavigationRequest?
    let onToggleSidebar: () -> Void
    let onToggleInspector: () -> Void
    var onSelectPaper: (UUID) -> Void = { _ in }
    var onOpenWriting: (UUID) -> Void = { _ in }
    var onCreateWriting: () -> Void = {}
    var onOpenCitation: (PaperCitation, String?) -> Void = { _, _ in }
    var onOpenSettings: () -> Void = {}
    var onAskAgent: ((String, ResearchAgentSeedContext) -> Void)? = nil

    @State private var outlineModel = DocumentOutlineModel()
    @State private var outlineNavigationRequest: NoteNavigationRequest?
    @State private var readerMode: ReaderMode = .pdf
    @State private var lastPDFReaderMode: ReaderMode = .pdf
    @State private var displayMode: TranslationDisplayMode = .bilingual
    @State private var pdfPageIndex = 0
    @State private var translatedPageIndex = 0
    @State private var pendingProgrammaticTranslatedPageTargets: Set<Int> = []
    @State private var pdfReloadToken = 0
    @State private var automaticScalingRestoreToken = 0
    @State private var htmlScrollRatio = 0.0
    @State private var htmlReloadToken = 0
    @State private var htmlSegmentUpdate: HTMLTranslationSegmentUpdate?
    @State private var translationProgress: TranslationProgressState?
    @State private var pdfTranslationProgress: BabelDocProgressUpdate?
    @State private var translationStatus: String?
    @State private var translationTask: Task<Void, Never>?
    @State private var isTranslating = false
    @State private var isCancelling = false
    @State private var translationActivityOutcome: TranslationActivityOutcome?
    @State private var translationActivityDismissTask: Task<Void, Never>?
    @State private var copyToastMessage: String?
    @State private var copyToastDismissTask: Task<Void, Never>?
    @State private var showPDFTranslationScopeDialog = false
    @State private var pdfTranslationTotalPages = 0
    @State private var pdfAnnotationNoteText = ""
    /// The toolbar shows the annotation palette in place of the reading-mode control.
    @State private var isAnnotating = false
    @State private var translationContinuationPaperID: UUID?
    @State private var homeImport = HomeImportModel()
    @StateObject private var pdfAnnotationSession = PDFAnnotationSession()

    private var pdfAttachment: PaperAttachment? {
        attachments.first { $0.kind == .pdf }
    }

    private var htmlAttachment: PaperAttachment? {
        attachments.first { $0.kind == .html }
    }

    private var translatedPDFAttachment: PaperAttachment? {
        attachments.first { $0.kind == .translatedPDF }
    }

    private var originalPDFPageCount: Int? {
        guard let pdfAttachment else { return nil }
        return PDFDocument(url: pdfAttachment.fileURL)?.pageCount
    }

    private var translatedPDFPageCount: Int {
        guard let translatedPDFAttachment else { return 0 }
        return PDFDocument(url: translatedPDFAttachment.fileURL)?.pageCount ?? 0
    }

    private var isPartialPDFTranslation: Bool {
        guard let lastPage = translatedPDFAttachment?.translatedLastPage,
              let total = originalPDFPageCount else { return false }
        return lastPage < total
    }

    private var isReadyForRequestedTranslationContinuation: Bool {
        guard let paper, translationContinuationPaperID == paper.id else { return false }
        return originalPDFPageCount != nil && !isTranslating
    }

    private var isFullPDFTranslationComplete: Bool {
        guard let attachment = translatedPDFAttachment else { return false }
        guard let lastPage = attachment.translatedLastPage else { return true }
        guard let total = originalPDFPageCount else { return true }
        return lastPage >= total
    }

    private var isNearTranslationEdge: Bool {
        guard readerMode != .html,
              isPartialPDFTranslation,
              let lastPage = translatedPDFAttachment?.translatedLastPage else { return false }
        return pdfPageIndex >= max(0, lastPage - 2)
    }

    private var pdfTranslationBatchSize: Int {
        PDFTranslationBatchPreference.normalized(pdfTranslationBatchSizeRawValue)
    }

    private var primaryReaderMode: Binding<PrimaryReaderMode> {
        Binding(
            get: { readerMode == .html ? .html : .pdf },
            set: { newValue in
                outlineNavigationRequest = nil
                switch newValue {
                case .html:
                    if readerMode != .html {
                        lastPDFReaderMode = normalizedPDFReaderMode(readerMode)
                    }
                    readerMode = .html
                case .pdf:
                    readerMode = normalizedPDFReaderMode(lastPDFReaderMode)
                }
            }
        )
    }

    private var pdfReaderModeSelection: Binding<ReaderMode> {
        Binding(
            get: { normalizedPDFReaderMode(readerMode == .html ? lastPDFReaderMode : readerMode) },
            set: { newValue in
                outlineNavigationRequest = nil
                let normalizedMode = normalizedPDFReaderMode(newValue)
                lastPDFReaderMode = normalizedMode
                readerMode = normalizedMode
            }
        )
    }

    /// A finished Home import, unless the reader is already on Home or on the added paper.
    private var homeImportNotice: HomeImportModel.Notice? {
        guard let paper, let notice = homeImport.notice else { return nil }
        if case .added(let paperID, _) = notice, paperID == paper.id {
            return nil
        }
        return notice
    }

    private var shouldShowReaderHeader: Bool {
        !isTranslating && translationStatus != nil
    }

    private var readerContent: some View {
        VStack(spacing: 0) {
            if let paper {
                titleRow(paper)
                if shouldShowReaderHeader {
                    readerHeader
                    Divider()
                }
                readerSurface
                    .overlay(alignment: .bottom) {
                        VStack(spacing: 10) {
                            if let homeImportNotice {
                                HomeImportNoticeView(
                                    notice: homeImportNotice,
                                    onOpenPaper: onSelectPaper,
                                    onDismiss: { homeImport.dismissNotice() }
                                )
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                            }
                            if let copyToastMessage {
                                Text(copyToastMessage)
                                    .font(.system(size: 13))
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 12)
                                    .readPaperGlassEffect(in: Capsule())
                                    .transition(.move(edge: .bottom).combined(with: .opacity))
                            }
                            translationActivityCapsule
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 20)
                        .animation(.spring(duration: 0.4, bounce: 0.15), value: translationActivityPhase == nil)
                        .animation(.easeOut(duration: 0.18), value: copyToastMessage != nil)
                        .animation(.easeOut(duration: 0.2), value: homeImportNotice)
                    }
                if isNearTranslationEdge && !isTranslating {
                    Divider()
                    translateMoreBanner
                }
            } else {
                HomeView(
                    settings: settings,
                    importModel: homeImport,
                    onSelectPaper: onSelectPaper,
                    onContinueTranslation: { paperID in
                        translationContinuationPaperID = paperID
                        onSelectPaper(paperID)
                    },
                    onOpenWriting: onOpenWriting,
                    onCreateWriting: onCreateWriting,
                    onOpenCitation: onOpenCitation,
                    onOpenSettings: onOpenSettings,
                    onAskAgent: onAskAgent
                )
                .overlay(alignment: .bottom) {
                    translationActivityCapsule
                        .padding(.horizontal, 16)
                        .padding(.bottom, 20)
                        .animation(.spring(duration: 0.4, bounce: 0.15), value: translationActivityPhase == nil)
                }
            }
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle(paper?.title ?? String(localized: "Home", bundle: bundle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            readerToolbar
        }
    }

    var body: some View {
        readerContent
        .task(id: outlineLoadIdentity) {
            await outlineModel.load(outlineRequest, paperID: paper?.id, fetch: outlineModel.isPresented)
        }
        .onAppear {
            restoreReadingState()
            revealNoteAnchor()
        }
        .modifier(LibrarySyncReaderObserver(activity: LibrarySyncReaderActivity(paperID: paper?.id, isBusy: isTranslating || isAnnotating || pdfAnnotationSession.interactionMode != .browse)) {
            htmlReloadToken += 1
            pdfReloadToken += 1
        })
        .onChange(of: isReadyForRequestedTranslationContinuation, initial: true) { _, isReady in
            guard isReady else { return }
            translationContinuationPaperID = nil
            if isPartialPDFTranslation {
                extendPDFTranslation()
            }
        }
        .onChange(of: paper?.id) { _, newPaperID in
            if let newPaperID, translationContinuationPaperID != newPaperID {
                translationContinuationPaperID = nil
            }
            outlineNavigationRequest = nil
            noteSelectionContext = nil
            pdfAnnotationSession.resetForDocumentChange()
            isAnnotating = false
            restoreReadingState()
            revealNoteAnchor()
        }
        .onChange(of: attachments.map {
            "\($0.id)-\($0.kindRawValue)-\($0.filePath)-\($0.translatedLastPage ?? -1)"
        }) { _, _ in
            normalizeReaderMode()
            syncTranslatedPageFromOriginal(pdfPageIndex)
        }
        .onChange(of: readerMode) { _, newValue in
            if newValue != .html {
                lastPDFReaderMode = normalizedPDFReaderMode(newValue)
            } else if isAnnotating {
                endAnnotating()
            }
            persistReadingState()
        }
        .onChange(of: pdfPageIndex) { _, newValue in
            syncTranslatedPageFromOriginal(newValue)
            persistReadingState()
        }
        .onChange(of: htmlScrollRatio) { _, _ in persistReadingState() }
        .onChange(of: noteNavigationRequest?.id) { _, _ in outlineNavigationRequest = nil; revealNoteAnchor() }
        .onChange(of: pdfAnnotationSession.interactionMode) { _, newValue in
            // A Pencil double tap or squeeze can pick a tool without the toolbar.
            if newValue != .browse, readerMode != .html {
                isAnnotating = true
            }
        }
        .onChange(of: pdfAnnotationSession.pendingTextNote?.id) { _, newValue in
            if newValue != nil {
                pdfAnnotationNoteText = ""
            }
        }
        .onDisappear {
            outlineModel.cancel()
            persistReadingState()
            translationTask?.cancel()
            dismissTranslationActivityOutcome()
            copyToastDismissTask?.cancel()
            copyToastMessage = nil
        }
        .confirmationDialog(
            String(localized: "Choose Translation Scope", bundle: bundle),
            isPresented: $showPDFTranslationScopeDialog,
            titleVisibility: .visible
        ) {
            Button(AppLocalization.format("First %d Pages", bundle: bundle, pdfTranslationBatchSize)) {
                startPDFTranslation(scope: .firstPages(pdfTranslationBatchSize))
            }
            Button(String(localized: "All Pages", bundle: bundle)) {
                startPDFTranslation(scope: .allPages)
            }
            Button(String(localized: "Cancel", bundle: bundle), role: .cancel) {}
        } message: {
            Text(AppLocalization.format(
                "This PDF has %d pages. Translating the first %d pages is faster.",
                bundle: bundle,
                pdfTranslationTotalPages,
                pdfTranslationBatchSize
            ))
        }
        .alert(
            String(localized: "Add PDF Note", bundle: bundle),
            isPresented: pdfTextNoteAlertPresented
        ) {
            TextField(String(localized: "Note", bundle: bundle), text: $pdfAnnotationNoteText)
            Button(String(localized: "Cancel", bundle: bundle), role: .cancel) {
                pdfAnnotationSession.cancelPendingTextNote()
            }
            Button(String(localized: "Save", bundle: bundle)) {
                pdfAnnotationSession.commitPendingTextNote(contents: pdfAnnotationNoteText)
            }
            .disabled(pdfAnnotationNoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert(
            String(localized: "PDF Annotation Error", bundle: bundle),
            isPresented: pdfAnnotationErrorAlertPresented
        ) {
            Button(String(localized: "OK", bundle: bundle), role: .cancel) {}
        } message: {
            Text(pdfAnnotationSession.errorMessage ?? "")
        }
    }

    private var pdfTextNoteAlertPresented: Binding<Bool> {
        Binding(
            get: { pdfAnnotationSession.pendingTextNote != nil },
            set: { isPresented in
                if isPresented == false {
                    pdfAnnotationSession.cancelPendingTextNote()
                }
            }
        )
    }

    private var pdfAnnotationErrorAlertPresented: Binding<Bool> {
        Binding(
            get: { pdfAnnotationSession.errorMessage != nil },
            set: { isPresented in
                if isPresented == false {
                    pdfAnnotationSession.errorMessage = nil
                }
            }
        )
    }

    @ToolbarContentBuilder
    private var readerToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(action: onToggleSidebar) {
                Label(String(localized: "Library", bundle: bundle), systemImage: "sidebar.left")
            }
        }

        if paper != nil {
            if #available(iOS 26.0, *) {
                ToolbarItem(placement: .principal) {
                    centerToolbarControl
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .principal) {
                    centerToolbarControl
                }
            }

            ToolbarItemGroup(placement: .primaryAction) {
                if isAnnotating {
                    Button {
                        pdfAnnotationSession.undo()
                    } label: {
                        Label(String(localized: "Undo PDF Annotation", bundle: bundle), systemImage: "arrow.uturn.backward")
                    }
                    .disabled(pdfAnnotationSession.canUndo == false)

                    Button {
                        pdfAnnotationSession.redo()
                    } label: {
                        Label(String(localized: "Redo PDF Annotation", bundle: bundle), systemImage: "arrow.uturn.forward")
                    }
                    .disabled(pdfAnnotationSession.canRedo == false)

                    Button(action: endAnnotating) {
                        Label(String(localized: "Done", bundle: bundle), systemImage: "checkmark")
                    }
                    .tint(.accentColor)
                } else {
                    Button { outlineModel.isPresented.toggle() } label: {
                        Label(String(localized: "Contents", bundle: bundle), systemImage: "list.bullet.indent")
                    }
                    .popover(isPresented: $outlineModel.isPresented, arrowEdge: .top) {
                        DocumentOutlinePanel(
                            model: outlineModel, isHTML: readerMode == .html,
                            translatedLastPage: translatedPDFAttachment?.translatedLastPage,
                            isTranslatedOnly: readerMode == .translatedPDF, allowsPinning: false,
                            onNavigate: navigateOutline, onOrganize: organizeOutline
                        )
                        .frame(width: 320, height: 500)
                        .presentationCompactAdaptation(.popover)
                    }
                    if readerMode != .html {
                        Button(action: beginAnnotating) {
                            Label(String(localized: "PDF Annotations", bundle: bundle), systemImage: "pencil.tip.crop.circle")
                        }
                    }

                    translationMenu

                    Menu {
                        Button(action: copySourceLink) {
                            Label(String(localized: "Copy Link", bundle: bundle), systemImage: "link")
                        }
                        .disabled(sourceURL == nil)
                    } label: {
                        Label(String(localized: "More", bundle: bundle), systemImage: "ellipsis")
                    }
                    .menuIndicator(.hidden)
                }
            }
        }

        if #available(iOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }

        ToolbarItem(placement: .primaryAction) {
            Button(action: onToggleInspector) {
                Label(String(localized: "Inspector", bundle: bundle), systemImage: "sidebar.right")
            }
        }
    }

    @ViewBuilder
    private var centerToolbarControl: some View {
        if isAnnotating {
            IPadPDFAnnotationPalette(session: pdfAnnotationSession)
        } else if readerMode == .html {
            readerModeControl(display: $displayMode, options: [
                .init(value: .original, title: String(localized: "Original", bundle: bundle)),
                .init(value: .bilingual, title: String(localized: "Bilingual", bundle: bundle)),
                .init(value: .translated, title: String(localized: "Translated", bundle: bundle)),
            ])
        } else {
            readerModeControl(display: pdfReaderModeSelection, options: [
                .init(value: .pdf, title: String(localized: "Original", bundle: bundle)),
                .init(value: .bilingualPDF, title: String(localized: "Bilingual", bundle: bundle)),
                .init(value: .translatedPDF, title: String(localized: "Translated", bundle: bundle)),
            ])
        }
    }

    private func readerModeControl<Display: Hashable>(
        display: Binding<Display>,
        options: [ReadPaperSegmentedPicker<Display>.Option]
    ) -> some View {
        IPadReaderModeControl(
            formatLabel: String(localized: "Reader", bundle: bundle),
            format: primaryReaderMode,
            formats: [
                htmlAttachment == nil ? nil : .init(value: .html, title: String(localized: "HTML", bundle: bundle)),
                pdfAttachment == nil ? nil : .init(value: .pdf, title: String(localized: "PDF", bundle: bundle)),
            ].compactMap { $0 },
            displayLabel: String(localized: "Display", bundle: bundle),
            display: display,
            displays: options
        )
    }

    private func beginAnnotating() {
        if pdfAnnotationSession.interactionMode == .browse {
            pdfAnnotationSession.selectInteractionMode(.ink)
        }
        withAnimation(.snappy(duration: 0.25)) { isAnnotating = true }
    }

    private func endAnnotating() {
        pdfAnnotationSession.selectInteractionMode(.browse)
        withAnimation(.snappy(duration: 0.25)) { isAnnotating = false }
    }

    private func titleRow(_ paper: Paper) -> some View {
        Text(paper.title)
            .font(.system(size: 17))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 2)
            .padding(.bottom, 8)
    }

    private var readerHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let translationStatus {
                HStack(spacing: 8) {
                    Text(translationStatus)
                        .font(.caption)
                        .foregroundStyle(AppLocalization.isErrorMessage(translationStatus, bundle: bundle) ? .red : .secondary)

                    Spacer(minLength: 0)

                    if !isTranslating {
                        Button {
                            dismissTranslationStatus()
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Close", bundle: bundle))
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var translationMenu: some View {
        Menu {
            Button {
                translateHTML()
            } label: {
                Label(String(localized: "Translate HTML", bundle: bundle), systemImage: "globe")
            }
            .disabled(htmlAttachment == nil || settings == nil)

            Button {
                translatePDF()
            } label: {
                Label(
                    isPartialPDFTranslation
                        ? String(localized: "Translate More PDF Pages", bundle: bundle)
                        : String(localized: "Translate PDF", bundle: bundle),
                    systemImage: "doc"
                )
            }
            .disabled(pdfAttachment == nil || settings == nil || isFullPDFTranslationComplete)
        } label: {
            Label(String(localized: "Translate", bundle: bundle), systemImage: "translate")
                .labelStyle(.iconOnly)
        }
        .menuIndicator(.hidden)
        .disabled(isTranslating || (htmlAttachment == nil && pdfAttachment == nil))
    }

    @ViewBuilder
    private var readerSurface: some View {
        switch readerMode {
        case .html:
            if let htmlAttachment {
                HTMLReaderView(
                    fileURL: htmlAttachment.fileURL,
                    attachmentID: htmlAttachment.id,
                    displayMode: displayMode,
                    displayAppearance: appearance,
                    fontSize: htmlFontSize,
                    reloadToken: htmlReloadToken,
                    initialScrollRatio: htmlScrollRatio,
                    scrollRatio: $htmlScrollRatio,
                    segmentUpdate: htmlSegmentUpdate,
                    noteNavigationRequest: outlineNavigationRequest ?? noteNavigationRequest,
                    onNoteSelectionChanged: { noteSelectionContext = $0 },
                    onOutlineChanged: { entries, current in outlineModel.updateHTML(entries, currentID: current) }
                )
            } else {
                unavailable(
                    String(localized: "No HTML available", bundle: bundle),
                    systemImage: "doc.text"
                )
            }
        case .pdf:
            if let pdfAttachment {
                PDFDisplaySurface(appearance: appearance) {
                    PDFReaderView(
                        fileURL: pdfAttachment.fileURL,
                        paperID: paper?.id,
                        attachmentID: pdfAttachment.id,
                        displayAppearance: appearance,
                        pageIndex: $pdfPageIndex,
                        reloadToken: pdfReloadToken,
                        noteNavigationRequest: outlineNavigationRequest ?? noteNavigationRequest,
                        annotationSession: pdfAnnotationSession,
                        onNoteSelectionChanged: { noteSelectionContext = $0 },
                        onOutlineLocationChanged: { page, fraction in outlineModel.updatePDFLocation(page: page, fraction: fraction) }
                    )
                }
            } else {
                unavailable(
                    String(localized: "No PDF available", bundle: bundle),
                    systemImage: "doc.richtext"
                )
            }
        case .bilingualPDF:
            if let pdfAttachment, let translatedPDFAttachment {
                StableHorizontalPDFSplitView(onDividerDragBegan: {
                    automaticScalingRestoreToken &+= 1
                }) {
                    PDFDisplaySurface(appearance: appearance) {
                        PDFReaderView(
                            fileURL: pdfAttachment.fileURL,
                            paperID: paper?.id,
                            attachmentID: pdfAttachment.id,
                            displayAppearance: appearance,
                            usesAutomaticScaling: true,
                            automaticScalingRestoreToken: automaticScalingRestoreToken,
                            pageIndex: $pdfPageIndex,
                            reloadToken: pdfReloadToken,
                            noteNavigationRequest: outlineNavigationRequest ?? noteNavigationRequest,
                            annotationSession: pdfAnnotationSession,
                            onNoteSelectionChanged: { noteSelectionContext = $0 },
                            onOutlineLocationChanged: { page, fraction in outlineModel.updatePDFLocation(page: page, fraction: fraction) }
                        )
                    }
                } trailing: {
                    PDFDisplaySurface(appearance: appearance) {
                        PDFReaderView(
                            fileURL: translatedPDFAttachment.fileURL,
                            paperID: paper?.id,
                            attachmentID: translatedPDFAttachment.id,
                            displayAppearance: appearance,
                            usesAutomaticScaling: true,
                            automaticScalingRestoreToken: automaticScalingRestoreToken,
                            pageIndex: translatedPageBinding,
                            reloadToken: pdfReloadToken,
                            noteNavigationRequest: outlineNavigationRequest ?? noteNavigationRequest,
                            annotationSession: pdfAnnotationSession,
                            onNoteSelectionChanged: { noteSelectionContext = $0 }
                        )
                    }
                }
            } else {
                missingTranslatedPDFView(systemImage: "character.book.closed")
            }
        case .translatedPDF:
            if let translatedPDFAttachment {
                PDFDisplaySurface(appearance: appearance) {
                    PDFReaderView(
                        fileURL: translatedPDFAttachment.fileURL,
                        paperID: paper?.id,
                        attachmentID: translatedPDFAttachment.id,
                        displayAppearance: appearance,
                        pageIndex: translatedPageBinding,
                        reloadToken: pdfReloadToken,
                        noteNavigationRequest: outlineNavigationRequest ?? noteNavigationRequest,
                        annotationSession: pdfAnnotationSession,
                        onNoteSelectionChanged: { noteSelectionContext = $0 },
                        onOutlineLocationChanged: { page, fraction in outlineModel.updatePDFLocation(page: page, fraction: fraction) }
                    )
                }
            } else {
                missingTranslatedPDFView(systemImage: "doc.richtext")
            }
        }
    }

    private var outlineRequest: DocumentOutlineRequest? {
        guard let paper, let pdfAttachment else { return nil }
        return .init(paperID: paper.id, pdfURL: pdfAttachment.fileURL, arxivID: paper.arxivID, revision: pdfReloadToken)
    }
    private var outlineLoadIdentity: String {
        "\(paper?.id.uuidString ?? "")|\(pdfAttachment?.filePath ?? "")|\(paper?.arxivID ?? "")|\(pdfReloadToken)|\(isTranslating)|\(outlineModel.isPresented)"
    }
    private func navigateOutline(_ entry: DocumentOutlineEntry) {
        if readerMode == .html {
            outlineNavigationRequest = .init(attachmentID: htmlAttachment?.id, htmlSelector: entry.anchor)
            return
        }
        guard let page = entry.pageIndex else { return }
        let target = DocumentOutlineNavigation.pdfDestination(entry: entry, translatedOnly: readerMode == .translatedPDF,
                                                              translatedLastPage: translatedPDFAttachment?.translatedLastPage)
        if target.opensOriginal { readerMode = .pdf }
        let attachment = readerMode == .translatedPDF ? translatedPDFAttachment : pdfAttachment
        pdfPageIndex = page
        syncTranslatedPageFromOriginal(page)
        // No quote: the title text may also appear in the body; the page top is the fallback.
        outlineNavigationRequest = .init(attachmentID: attachment?.id, pageIndex: page, outlineFraction: entry.fraction ?? 0)
    }
    private func organizeOutline() {
        do {
            guard let settings else { throw LLMRouteError.pdfModelNotSelected }
            outlineModel.organize(route: try LLMRouteResolver().resolvePDFRoute(settings: settings, modelContext: modelContext))
        } catch { outlineModel.errorMessage = error.localizedDescription }
    }

    private var translatedPageBinding: Binding<Int> {
        Binding(
            get: { translatedPageIndex },
            set: { newValue in
                let clamped = DualPDFPageIndexSync.translatedPageIndex(
                    forOriginalPageIndex: newValue,
                    translatedPageCount: translatedPDFPageCount
                )
                translatedPageIndex = clamped
                let originalTarget = DualPDFPageIndexSync.originalPageIndex(
                    forTranslatedPageIndex: clamped,
                    translatedPageCount: translatedPDFPageCount,
                    pendingProgrammaticTargets: &pendingProgrammaticTranslatedPageTargets
                )
                if let originalTarget, pdfPageIndex != originalTarget {
                    pdfPageIndex = originalTarget
                }
            }
        )
    }

    private func syncTranslatedPageFromOriginal(_ originalPageIndex: Int) {
        guard translatedPDFPageCount > 0 else {
            pendingProgrammaticTranslatedPageTargets.removeAll()
            translatedPageIndex = 0
            return
        }
        let target = DualPDFPageIndexSync.translatedPageIndex(
            forOriginalPageIndex: originalPageIndex,
            translatedPageCount: translatedPDFPageCount
        )
        guard translatedPageIndex != target else { return }
        pendingProgrammaticTranslatedPageTargets.insert(target)
        translatedPageIndex = target
    }

    private func unavailable(
        _ title: String,
        systemImage: String
    ) -> some View {
        ContentUnavailableView {
            Label {
                Text(verbatim: title)
            } icon: {
                Image(systemName: systemImage)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private func missingTranslatedPDFView(systemImage: String) -> some View {
        ContentUnavailableView {
            Label {
                Text("No translated PDF", bundle: bundle)
            } icon: {
                Image(systemName: systemImage)
            }
        } actions: {
            if pdfAttachment != nil, settings != nil {
                Button(String(localized: "Translate PDF", bundle: bundle)) {
                    translatePDF()
                }
                .readPaperGlassButtonStyle(prominent: true)
                .disabled(isTranslating)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private var sourceURL: URL? {
        guard let paper else { return nil }
        if let arxivID = paper.arxivID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !arxivID.isEmpty {
            return URL(string: "https://arxiv.org/abs/\(arxivID)")
        }
        if let doi = paper.doi?.trimmingCharacters(in: .whitespacesAndNewlines),
           !doi.isEmpty {
            return URL(string: "https://doi.org/\(doi)")
        }
        if let htmlURL = paper.htmlURLString.flatMap(URL.init(string:)) {
            return htmlURL
        }
        return paper.pdfURLString.flatMap(URL.init(string:))
    }

    private func copySourceLink() {
        guard let sourceURL else { return }
        UIPasteboard.general.string = sourceURL.absoluteString
        copyToastMessage = String(localized: "Link copied to the clipboard.", bundle: bundle)
        copyToastDismissTask?.cancel()
        copyToastDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copyToastMessage = nil
            copyToastDismissTask = nil
        }
    }

    private var translationActivityPhase: TranslationActivityCapsule.Phase? {
        isTranslating ? .running(isCancelling: isCancelling) : translationActivityOutcome?.phase
    }

    @ViewBuilder
    private var translationActivityCapsule: some View {
        if let phase = translationActivityPhase {
            TranslationActivityCapsule(
                phase: phase,
                detail: isTranslating ? translationStatus : translationActivityOutcome?.message,
                fraction: translationActivityFraction,
                summary: translationActivitySummary,
                onCancel: cancelTranslation
            )
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var translationActivityFraction: Double? {
        if let progress = pdfTranslationProgress, progress.total > 0 {
            return progress.completed / progress.total
        }
        if let progress = translationProgress, progress.total > 0 {
            return Double(progress.processed) / Double(progress.total)
        }
        return nil
    }

    private var translationActivitySummary: String? {
        if let progress = pdfTranslationProgress { return progress.summary }
        if let progress = translationProgress, progress.total > 0 {
            return "\(progress.processed)/\(progress.total)"
        }
        return nil
    }

    private func beginTranslationRun(message: String) {
        dismissTranslationActivityOutcome()
        isTranslating = true
        isCancelling = false
        translationProgress = nil
        pdfTranslationProgress = nil
        translationStatus = message
    }

    private func cancelTranslation() {
        guard isTranslating, !isCancelling else { return }
        isCancelling = true
        translationTask?.cancel()
    }

    /// Set the outcome before clearing the running flag so the capsule morphs in place.
    /// Errors and warnings stay in the header until the user closes them.
    private func endTranslationRun(_ outcome: TranslationActivityCapsule.Phase?, keepStatus: Bool = false) {
        if let outcome {
            translationActivityOutcome = .init(phase: outcome, message: translationStatus)
            if !keepStatus { translationStatus = nil }
            translationActivityDismissTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(outcome == .completed ? 2 : 1.4))
                guard !Task.isCancelled else { return }
                withAnimation(.easeIn(duration: 0.25)) {
                    translationActivityOutcome = nil
                }
                translationActivityDismissTask = nil
            }
        }
        translationProgress = nil
        pdfTranslationProgress = nil
        isTranslating = false
        isCancelling = false
        translationTask = nil
    }

    private func dismissTranslationActivityOutcome() {
        translationActivityDismissTask?.cancel()
        translationActivityDismissTask = nil
        translationActivityOutcome = nil
    }

    private func translateHTML() {
        guard !isTranslating, let paper, let htmlAttachment, let settings else { return }
        beginTranslationRun(message: String(localized: "Translating HTML...", bundle: bundle))
        htmlSegmentUpdate = nil

        let syncWork = LibrarySyncActivity.shared.beginWork(paperID: paper.id)
        translationTask = Task { @MainActor in
            defer { LibrarySyncActivity.shared.endWork(syncWork) }
            var runOutcome: TranslationActivityCapsule.Phase?
            var keepStatus = false
            do {
                let route = try LLMRouteResolver().resolveHTMLRoute(
                    settings: settings,
                    modelContext: modelContext
                )
                let outcome = try await HTMLTranslationPipeline().translateHTML(
                    attachment: htmlAttachment,
                    paper: paper,
                    preferences: TranslationPreferencesSnapshot(settings),
                    route: route.snapshot,
                    apiKey: route.apiKey,
                    modelContext: modelContext,
                    onDocumentPrepared: {
                        displayMode = .bilingual
                        htmlReloadToken += 1
                    },
                    onProgressUpdated: { processed, total in
                        guard !isCancelling else { return }
                        translationProgress = .init(processed: processed, total: total)
                    },
                    onSegmentTranslated: { update in
                        displayMode = .bilingual
                        htmlSegmentUpdate = update
                    }
                )
                try Task.checkCancellation()
                keepStatus = outcome.failedSegments > 0
                translationStatus = keepStatus
                    ? HTMLTranslationPipeline.skippedSegmentsMessage(count: outcome.failedSegments, bundle: bundle)
                    : String(localized: "HTML translation completed.", bundle: bundle)
                runOutcome = .completed
            } catch is CancellationError {
                translationStatus = String(localized: "Translation cancelled.", bundle: bundle)
                runOutcome = .cancelled
            } catch {
                translationStatus = AppLocalization.errorMessage(error, bundle: bundle)
            }
            endTranslationRun(runOutcome, keepStatus: keepStatus)
        }
    }

    private func translatePDF() {
        guard let pdfAttachment,
              let document = PDFDocument(url: pdfAttachment.fileURL),
              document.pageCount > 0,
              !isFullPDFTranslationComplete else { return }
        do {
            try PDFTextLayerInspector().requireExtractableText(at: pdfAttachment.fileURL)
        } catch {
            translationStatus = AppLocalization.errorMessage(error, bundle: bundle)
            return
        }
        if isPartialPDFTranslation {
            extendPDFTranslation()
        } else if document.pageCount > pdfTranslationBatchSize {
            pdfTranslationTotalPages = document.pageCount
            showPDFTranslationScopeDialog = true
        } else {
            startPDFTranslation(scope: .allPages)
        }
    }

    private func startPDFTranslation(scope: PDFTranslationScope) {
        guard !isTranslating, let paper, let pdfAttachment, let settings else { return }
        let pageRange: ClosedRange<Int>? = {
            switch scope {
            case .firstPages(let count):
                1...min(count, originalPDFPageCount ?? count)
            case .allPages:
                nil
            }
        }()

        beginPDFTranslation()
        let syncWork = LibrarySyncActivity.shared.beginWork(paperID: paper.id)
        translationTask = Task { @MainActor in
            defer { LibrarySyncActivity.shared.endWork(syncWork) }
            do {
                let resolvedRoute = try LLMRouteResolver().resolvePDFRoute(
                    settings: settings,
                    modelContext: modelContext
                )
                let outputDirectory = try PaperFileStore().translationsDirectory(for: paper)
                let arxivIdentifier = paper.arxivID.map {
                    ReadPaperArXivIdentifier.resolving(id: $0, version: paper.arxivVersion)
                }
                let semanticHints = try await BabelDocSemanticHintService().prepareIfAvailable(
                    isEnabled: babelDocSemanticHintsEnabled,
                    paperID: paper.id,
                    arxivIdentifier: arxivIdentifier
                ) { update in
                    Task { @MainActor in
                        guard isTranslating, !isCancelling else { return }
                        translationStatus = update.localizedMessage
                    }
                }
                let translated = try await InProcessBabelDocRunner().translatePDF(
                    inputPDF: pdfAttachment.fileURL,
                    outputDirectory: outputDirectory,
                    preferences: TranslationPreferencesSnapshot(settings),
                    route: resolvedRoute.snapshot,
                    apiKey: resolvedRoute.apiKey,
                    documentTitle: paper.title,
                    semanticHints: semanticHints?.document,
                    pageRange: pageRange,
                    onProgressUpdate: { progress in
                        Task { @MainActor in handlePDFProgress(progress) }
                    }
                )
                try Task.checkCancellation()
                let lastPage: Int? = pageRange?.upperBound
                modelContext.insert(PaperAttachment(
                    paperID: paper.id,
                    kind: .translatedPDF,
                    source: .babeldoc,
                    filename: translated.lastPathComponent,
                    filePath: translated.path,
                    translatedLastPage: lastPage
                ))
                try modelContext.save()
                syncTranslatedPageFromOriginal(pdfPageIndex)
                readerMode = .bilingualPDF
                finishPDFTranslation(message: String(localized: "PDF translation completed.", bundle: bundle), outcome: .completed)
            } catch is CancellationError {
                finishPDFTranslation(message: String(localized: "Translation cancelled.", bundle: bundle), outcome: .cancelled)
            } catch {
                finishPDFTranslation(message: AppLocalization.errorMessage(error, bundle: bundle))
            }
        }
    }

    private func extendPDFTranslation(to requestedLastPage: Int? = nil) {
        guard !isTranslating, let paper, let pdfAttachment, let settings,
              let existingAttachment = translatedPDFAttachment,
              let currentLastPage = existingAttachment.translatedLastPage,
              let totalPages = originalPDFPageCount,
              currentLastPage < totalPages else { return }

        let nextLastPage = min(requestedLastPage ?? currentLastPage + pdfTranslationBatchSize, totalPages)
        guard nextLastPage > currentLastPage else { return }
        let pageRange = (currentLastPage + 1)...nextLastPage
        beginPDFTranslation()
        let syncWork = LibrarySyncActivity.shared.beginWork(paperID: paper.id)
        translationTask = Task { @MainActor in
            defer { LibrarySyncActivity.shared.endWork(syncWork) }
            do {
                let resolvedRoute = try LLMRouteResolver().resolvePDFRoute(
                    settings: settings,
                    modelContext: modelContext
                )
                let outputDirectory = try PaperFileStore().translationsDirectory(for: paper)
                let arxivIdentifier = paper.arxivID.map {
                    ReadPaperArXivIdentifier.resolving(id: $0, version: paper.arxivVersion)
                }
                let semanticHints = try await BabelDocSemanticHintService().prepareIfAvailable(
                    isEnabled: babelDocSemanticHintsEnabled,
                    paperID: paper.id,
                    arxivIdentifier: arxivIdentifier
                ) { update in
                    Task { @MainActor in
                        guard isTranslating, !isCancelling else { return }
                        translationStatus = update.localizedMessage
                    }
                }
                let increment = try await InProcessBabelDocRunner().translatePDF(
                    inputPDF: pdfAttachment.fileURL,
                    outputDirectory: outputDirectory,
                    preferences: TranslationPreferencesSnapshot(settings),
                    route: resolvedRoute.snapshot,
                    apiKey: resolvedRoute.apiKey,
                    documentTitle: paper.title,
                    semanticHints: semanticHints?.document,
                    pageRange: pageRange,
                    onProgressUpdate: { progress in
                        Task { @MainActor in handlePDFProgress(progress) }
                    }
                )
                try Task.checkCancellation()
                let oldURL = existingAttachment.fileURL
                try TranslatedPDFPageBoundsNormalizer.normalize(at: oldURL)
                let mergedURL = outputDirectory.appendingPathComponent(
                    "merged-\(nextLastPage)-\(UUID().uuidString.prefix(8)).pdf"
                )
                _ = try await PDFMerger.mergeInBackground(
                    existing: oldURL,
                    increment: increment,
                    output: mergedURL
                )
                try? FileManager.default.removeItem(at: increment)
                existingAttachment.filePath = mergedURL.path
                existingAttachment.filename = mergedURL.lastPathComponent
                existingAttachment.translatedLastPage = nextLastPage
                try modelContext.save()
                if oldURL != mergedURL { try? FileManager.default.removeItem(at: oldURL) }
                pdfReloadToken += 1
                syncTranslatedPageFromOriginal(pdfPageIndex)
                finishPDFTranslation(message: String(localized: "PDF translation completed.", bundle: bundle), outcome: .completed)
            } catch is CancellationError {
                finishPDFTranslation(message: String(localized: "Translation cancelled.", bundle: bundle), outcome: .cancelled)
            } catch {
                finishPDFTranslation(message: AppLocalization.errorMessage(error, bundle: bundle))
            }
        }
    }

    private func beginPDFTranslation() {
        beginTranslationRun(message: String(localized: "Translating PDF with BabelDOC...", bundle: bundle))
    }

    private func handlePDFProgress(_ progress: BabelDocProgressUpdate) {
        guard isTranslating, !isCancelling else { return }
        pdfTranslationProgress = progress
        translationStatus = progress.statusMessage
    }

    private func finishPDFTranslation(message: String, outcome: TranslationActivityCapsule.Phase? = nil) {
        translationStatus = message
        endTranslationRun(outcome)
    }

    private func dismissTranslationStatus() {
        guard !isTranslating else { return }
        translationStatus = nil
        translationProgress = nil
        pdfTranslationProgress = nil
    }

    private var nextPDFTranslationBatchLabel: String {
        guard let lastPage = translatedPDFAttachment?.translatedLastPage,
              let totalPages = originalPDFPageCount else {
            return String(localized: "Translate More PDF Pages", bundle: bundle)
        }
        let nextLastPage = min(lastPage + pdfTranslationBatchSize, totalPages)
        return AppLocalization.format(
            "Translate pages %@–%@",
            bundle: bundle,
            "\(lastPage + 1)",
            "\(nextLastPage)"
        )
    }

    private var shouldOfferTranslateAllPDFPages: Bool {
        guard let lastPage = translatedPDFAttachment?.translatedLastPage,
              let totalPages = originalPDFPageCount else { return false }
        return lastPage + pdfTranslationBatchSize < totalPages
    }

    private var translateMoreBanner: some View {
        let lastPage = translatedPDFAttachment?.translatedLastPage ?? 0
        let totalPages = originalPDFPageCount ?? 0

        return HStack(spacing: 8) {
            Text(AppLocalization.format(
                "Translated pages 1–%@ of %@.",
                bundle: bundle,
                "\(lastPage)",
                "\(totalPages)"
            ))
            .font(.caption)
            .foregroundStyle(.secondary)

            Spacer(minLength: 0)

            Button {
                extendPDFTranslation()
            } label: {
                Text(nextPDFTranslationBatchLabel)
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if shouldOfferTranslateAllPDFPages {
                Button {
                    extendPDFTranslation(to: totalPages)
                } label: {
                    Text("Translate All", bundle: bundle)
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(uiColor: .systemBackground))
    }

    private func restoreReadingState() {
        guard let paper else { return }
        let state = try? ReadingStateStore().state(for: paper.id, in: modelContext)
        pdfPageIndex = max(0, state?.pageIndex ?? 0)
        htmlScrollRatio = ReadingStateStore.clampedScrollRatio(state?.scrollRatio ?? 0)
        readerMode = ReadingStateStore.resolvedReaderMode(
            preferredMode: state?.readerMode,
            hasHTML: htmlAttachment != nil,
            hasPDF: pdfAttachment != nil,
            hasTranslatedPDF: translatedPDFAttachment != nil
        )
        syncTranslatedPageFromOriginal(pdfPageIndex)
        normalizeReaderMode()
        if readerMode != .html {
            lastPDFReaderMode = normalizedPDFReaderMode(readerMode)
        }
    }

    private func normalizedPDFReaderMode(_ mode: ReaderMode) -> ReaderMode {
        switch mode {
        case .html:
            return .pdf
        case .pdf, .bilingualPDF, .translatedPDF:
            return mode
        }
    }

    private func normalizeReaderMode() {
        if readerMode == .html, htmlAttachment != nil { return }
        if readerMode == .pdf, pdfAttachment != nil { return }
        if readerMode == .bilingualPDF, pdfAttachment != nil, translatedPDFAttachment != nil { return }
        if readerMode == .translatedPDF, translatedPDFAttachment != nil { return }
        readerMode = pdfAttachment != nil ? .pdf : .html
    }

    private func persistReadingState() {
        guard let paper else { return }
        let attachmentID: UUID? = switch readerMode {
        case .html: htmlAttachment?.id
        case .pdf, .bilingualPDF: pdfAttachment?.id
        case .translatedPDF: translatedPDFAttachment?.id
        }
        try? ReadingStateStore().upsertState(
            for: paper.id,
            attachmentID: attachmentID,
            readerMode: readerMode,
            pageIndex: pdfPageIndex,
            scrollRatio: htmlScrollRatio,
            in: modelContext
        )
    }

    private func revealNoteAnchor() {
        guard let request = noteNavigationRequest else { return }
        guard request.paperID == nil || request.paperID == paper?.id else { return }
        if (request.attachmentID != nil && request.attachmentID == htmlAttachment?.id) || request.htmlSelector != nil {
            readerMode = .html
        } else if request.attachmentID != nil && request.attachmentID == translatedPDFAttachment?.id {
            readerMode = .translatedPDF
            if let pageIndex = request.pageIndex {
                pdfPageIndex = max(0, pageIndex)
                syncTranslatedPageFromOriginal(pdfPageIndex)
            }
        } else if request.attachmentID == pdfAttachment?.id || request.pageIndex != nil {
            readerMode = translatedPDFAttachment == nil ? .pdf : .bilingualPDF
            if let pageIndex = request.pageIndex { pdfPageIndex = max(0, pageIndex) }
        }
    }
}
