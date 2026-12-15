import AppKit
import SwiftData
import SwiftUI

private enum InspectorColumnMetrics {
    static let minWidth: CGFloat = 280
    static let idealWidth: CGFloat = 340
    /// Wide enough for the Writing tab; the Paper tab opens at the ideal width.
    static let maxWidth: CGFloat = 640
}

enum ReadingColumns {
    static func inspectorLimit(window: CGFloat, sidebar: CGFloat) -> CGFloat {
        min(InspectorColumnMetrics.maxWidth, max(InspectorColumnMetrics.minWidth, window - sidebar - 520))
    }
}

struct ContentView: View {
    @Query(sort: \Paper.modifiedAt, order: .reverse) private var papers: [Paper]
    @Query(sort: \PaperAttachment.createdAt) private var attachments: [PaperAttachment]
    @Query(sort: \Note.modifiedAt, order: .reverse) private var notes: [Note]
    @Query private var folders: [PaperFolder]
    @Query private var folderMemberships: [PaperFolderMembership]
    @Query private var itemTypeAssignments: [PaperItemTypeAssignment]

    // Observe the library above the window's selection, geometry and toolbar state.
    // Moving the selection only updates LibraryWindow, never these groupings.
    var body: some View {
        LibraryWindow(index: PaperLibraryIndex(
            papers: papers, attachments: attachments, notes: notes, folders: folders,
            memberships: folderMemberships, assignments: itemTypeAssignments
        ))
    }
}

@MainActor
struct PaperLibraryIndex {
    let papers: [Paper]
    let ids: [UUID]
    let byID: [UUID: Paper]
    let attachments: [UUID: [PaperAttachment]]
    let notes: [UUID: [Note]]
    let translatedPDFs: Set<UUID>
    let noted: Set<UUID>
    let grouping: PaperLibraryGrouping
    let types: PaperItemTypeResolution

    init(papers: [Paper], attachments: [PaperAttachment], notes: [Note], folders: [PaperFolder],
         memberships: [PaperFolderMembership], assignments: [PaperItemTypeAssignment]) {
        self.papers = papers
        ids = papers.map(\.id)
        byID = Dictionary(papers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.attachments = Dictionary(grouping: attachments, by: \.paperID)
        self.notes = Dictionary(grouping: notes, by: \.paperID)
        noted = Set(self.notes.keys)
        translatedPDFs = PaperLibraryFilter.translatedPaperIDs(attachments: attachments, htmlTranslatedPaperIDs: [])
        grouping = PaperLibraryGrouping(papers: papers, folders: folders, memberships: memberships)
        types = PaperItemTypeResolution(papers: papers, attachments: attachments, assignments: assignments)
    }
}

private struct LibraryWindow: View {
    let index: PaperLibraryIndex
    private var papers: [Paper] { index.papers }
    private var itemTypeResolution: PaperItemTypeResolution { index.types }
    @Environment(\.modelContext) private var modelContext
    @Environment(\.localizationBundle) private var bundle
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.pdfDisplayAppearance) private var displayAppearance
    @Environment(\.openWindow) private var openWindow
    @Query private var settingsRows: [AppSettings]
    @AppStorage(InspectorMode.userDefaultsKey) private var inspectorModeRawValue = InspectorMode.paper.rawValue

    @State private var selectedPaperID: UUID?
    @State private var surfacePool = ReaderSurfacePool()
    @State private var windowWidth = MainWindowMetrics.defaultWidth
    @State private var sidebarWidth: CGFloat = 260
    @State private var focusReading = false
    @State private var sidebarVisible = true
    @State private var storedInspectorCollapsed: Bool?
    @State private var inspectorOverride: Bool?
    @State private var translatedHTMLPaperID: UUID?
    @State private var resolvedHTMLPaperID: UUID?
    @State private var previousHTMLBilingual = false
    @State private var readerMode: ReaderMode = .pdf
    @State private var displayMode: TranslationDisplayMode = .bilingual
    @State private var noteSelectionContext: NoteSelectionContext?
    @State private var focusedNoteID: UUID?
    @State private var noteNavigationRequest: NoteNavigationRequest?
    @State private var sidenoteFocusRequest: SidenoteFocusRequest?
    @State private var isPDFSidenoteRailAvailable = false
    @State private var isPreparingInspectorReveal = false
    @State private var isAddingPaper = false
    @State private var paperPendingDeletion: Paper?
    @State private var deletionErrorMessage: String?
    @State private var pendingArxivLinkImport: ArxivLinkImportRequest?
    @State private var isShowingArxivLinkImport = false
    @State private var isImportingArxivLink = false
    @State private var arxivLinkImportProgress: ArxivImportProgress?
    @State private var arxivLinkImportErrorMessage: String?
    @State private var arxivLinkImportIdentifier = ""
    @State private var isPDFDropTargeted = false
    @State private var isImportingDroppedPDFs = false
    @State private var droppedPDFImportErrorMessage: String?
    @State private var libraryFilter = PaperLibraryFilter()
    @State private var htmlTranslatedPaperIDs: Set<UUID> = []
    @State private var writingErrorMessage: String?
    @State private var citationErrorMessage: String?
    @State private var didRestoreInitialSelection = false
    /// Identifies this window to `PaperLinkRouter`.
    @State private var linkRouterWindowID = UUID()

    private var settings: AppSettings? {
        settingsRows.first
    }

    private var isPaperAppearance: Bool {
        displayAppearance == .paper
    }

    /// The grouping the sidebar shows. The open paper stays listed even when it
    /// stops matching, so unfavoriting it does not pull the row out from under
    /// the pointer.
    private func visibleLibraryGrouping(
        itemTypes: PaperItemTypeResolution,
        pinnedPaperID: UUID?
    ) -> PaperLibraryGrouping {
        let grouping = index.grouping
        guard libraryFilter.isActive else { return grouping }

        let facts = PaperLibraryFilter.Facts(
            translatedPaperIDs: index.translatedPDFs.union(htmlTranslatedPaperIDs),
            notedPaperIDs: index.noted,
            itemTypes: itemTypes
        )
        return grouping.filtered { paper in
            paper.id == pinnedPaperID || libraryFilter.matches(paper, facts: facts)
        }
    }

    private var selectedPaper: Paper? {
        guard let selectedPaperID else { return nil }
        return index.byID[selectedPaperID]
    }

    private var bilingual: Bool {
        guard let id = selectedPaperID else { return false }
        guard readerMode == .html, displayMode == .bilingual else { return readerMode == .bilingualPDF }
        // Keep the current width until we know whether the next HTML has translations.
        if translatedHTMLPaperID == id { return true }
        return resolvedHTMLPaperID != id && previousHTMLBilingual
    }

    /// The library opens and closes only when the reader toggles it (or focus reading):
    /// choosing a paper or switching to bilingual leaves it as it was.
    private var showsSidebar: Bool {
        !focusReading && sidebarVisible
    }

    /// In a two-column split view `.doubleColumn` means sidebar *and* detail, so the
    /// hidden state there is `.detailOnly`; in the three-column layout `.doubleColumn`
    /// hides only the sidebar (`.detailOnly` would also hide the reader).
    private func columnVisibility(twoColumn: Bool) -> Binding<NavigationSplitViewVisibility> {
        let hidden: NavigationSplitViewVisibility = twoColumn ? .detailOnly : .doubleColumn
        return Binding {
            showsSidebar ? .all : hidden
        } set: { visibility in
            let show = visibility != hidden
            guard show != showsSidebar else { return }
            focusReading = false
            sidebarVisible = show
        }
    }

    private var maxInspectorWidth: CGFloat {
        ReadingColumns.inspectorLimit(window: windowWidth, sidebar: showsSidebar ? sidebarWidth : 0)
    }

    private var isInspectorCollapsed: Bool {
        let preferred = storedInspectorCollapsed ?? PaperSelectionStore.savedInspectorCollapsed(
            settingsCollapsed: settings?.resolvedInspectorCollapsed ?? false
        )
        return focusReading || (inspectorOverride ?? (bilingual || preferred))
    }

    private var inspectorModeBinding: Binding<InspectorMode> {
        Binding(
            get: { InspectorMode(rawValue: inspectorModeRawValue) ?? .paper },
            set: { inspectorModeRawValue = $0.rawValue }
        )
    }

    private var inspectorCollapsedBinding: Binding<Bool> {
        Binding(
            get: { isInspectorCollapsed },
            set: { newValue, transaction in
                guard selectedPaper != nil else { return }
                updateInspectorCollapsed(newValue, transaction: transaction)
            }
        )
    }

    private var inspectorPresentedBinding: Binding<Bool> {
        Binding(
            get: { !isInspectorCollapsed },
            set: { newValue, transaction in
                guard selectedPaper != nil else { return }
                updateInspectorCollapsed(!newValue, transaction: transaction)
            }
        )
    }

    private var mainWindowMinWidth: CGFloat {
        isPreparingInspectorReveal
            ? MainWindowMetrics.minWidth - InspectorColumnMetrics.maxWidth
            : MainWindowMetrics.minWidth
    }

    private func updateInspectorCollapsed(_ isCollapsed: Bool, transaction: Transaction) {
        guard isCollapsed != isInspectorCollapsed else { return }
        focusReading = false
        if bilingual {
            inspectorOverride = isCollapsed
            return
        }
        if #available(macOS 26.0, *), isCollapsed == false, isInspectorCollapsed {
            revealInspectorWithRelaxedWindowMinimum(transaction: transaction)
        } else {
            persistInspectorCollapsed(isCollapsed)
        }
    }

    /// On macOS 26 the `.inspector` reveal only shrinks the reader when the window is at
    /// least the root minimum width plus the inspector width. In narrower windows AppKit
    /// instead grows the split view past the window edge for the whole reveal animation and
    /// snaps back at the end, which shows up as a hitch. Lowering the minimum by the widest
    /// inspector for the run-loop turn in which the reveal starts keeps it on the shrinking
    /// path; the minimum is restored right after, so the window still cannot get narrower
    /// than `MainWindowMetrics.minWidth`.
    private func revealInspectorWithRelaxedWindowMinimum(transaction: Transaction) {
        guard isPreparingInspectorReveal == false else { return }
        isPreparingInspectorReveal = true

        // The reveal reads the minimum from the last layout pass, so present the inspector
        // only after the relaxed minimum has been applied.
        DispatchQueue.main.async {
            withTransaction(transaction) {
                persistInspectorCollapsed(false)
            }
            DispatchQueue.main.async {
                isPreparingInspectorReveal = false
            }
        }
    }

    private func persistInspectorCollapsed(_ isCollapsed: Bool) {
        // Keep inspector toggles off SwiftData and UserDefaults.standard so toggling
        // doesn't trigger a full @Query refetch mid-animation; sync back on quit.
        storedInspectorCollapsed = isCollapsed
        PaperSelectionStore.saveInspectorCollapsed(isCollapsed)
    }

    private func sidebarColumn(itemTypes: PaperItemTypeResolution, selectedPaper: Paper?) -> some View {
        LibrarySidebarView(
            papers: papers,
            grouping: visibleLibraryGrouping(itemTypes: itemTypes, pinnedPaperID: selectedPaper?.id),
            itemTypes: itemTypes,
            filter: $libraryFilter,
            selectedPaper: selectedPaper,
            selectedPaperID: $selectedPaperID,
            isAddingPaper: $isAddingPaper,
            onDeletePaper: requestDeletion(of:)
        )
        .equatable()
        .task(id: HTMLTranslationLookupKey(
            isNeeded: libraryFilter.criteria.contains(.translated),
            selectedPaperID: libraryFilter.criteria.contains(.translated) ? selectedPaperID : nil,
            paperCount: papers.count
        )) {
            guard libraryFilter.criteria.contains(.translated) else { return }
            // Only refresh the optional filter after keyboard navigation settles.
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            refreshHTMLTranslatedPaperIDs()
        }
        // Observe the width inside the column-width modifier: a modifier applied after it
        // hides the width from the split view, which then shrinks the sidebar to ~140pt
        // and pushes its toolbar buttons into the overflow menu.
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
            if width >= 240 { sidebarWidth = width }
        }
        .navigationSplitViewColumnWidth(min: 240, ideal: min(260, windowWidth - 800), max: min(340, windowWidth - 800))
        .overlay(alignment: .trailing) {
            if #unavailable(macOS 26.0) {
                StableNavigationSplitDividerHandle()
                    .frame(width: 8)
                    .accessibilityHidden(true)
            }
        }
    }

    // HTML defaults to bilingual even on an untranslated page. Look up only
    // this paper and stop at one segment, leaving ordinary web reading alone.
    private func refreshBilingualHTML() {
        guard readerMode == .html, let id = selectedPaperID else { return }
        var request = FetchDescriptor<TranslationSegment>(predicate: #Predicate {
            $0.paperID == id && $0.sourceType == "html"
        })
        request.fetchLimit = 1
        request.propertiesToFetch = [\.paperID]
        let translated = try? modelContext.fetch(request).first?.paperID
        resolvedHTMLPaperID = id
        translatedHTMLPaperID = translated
        previousHTMLBilingual = translated != nil
    }

    private func readerColumn(paper: Paper?, notes paperNotes: [Note]) -> some View {
        let paperID = paper?.id
        return ReaderPaneView(
            paper: paper,
            surfacePool: surfacePool,
            attachments: paperID.flatMap { index.attachments[$0] } ?? [],
            notes: paperNotes,
            settings: settings,
            storedReaderMode: $readerMode,
            displayMode: $displayMode,
            isInspectorCollapsed: inspectorCollapsedBinding,
            focusReading: $focusReading,
            translatedHTMLPaperID: $translatedHTMLPaperID,
            noteSelectionContext: $noteSelectionContext,
            noteNavigationRequest: $noteNavigationRequest,
            sidenoteFocusRequest: $sidenoteFocusRequest,
            isPDFSidenoteRailAvailable: $isPDFSidenoteRailAvailable,
            onCreateAnchoredNote: createNoteFromCurrentSelection,
            onSaveSelectionAssistantNote: saveSelectionAssistantResultAsNote,
            onArxivLinkActivated: handleArxivLinkActivation,
            onRevealCitation: revealCitation,
            onOpenCitation: openCitation,
            onSelectPaper: { selectedPaperID = $0 },
            onOpenWriting: openWritingFromHome,
            onCreateWriting: { createWriting() },
            onLaunchAgent: launchAgent,
            onCollectForAgent: collectForAgent,
            onAskAgentWithEchoes: { echoes in
                askAgentFromEchoes(echoes, activePaper: paper)
            },
            onWriteCode: writePracticeCode,
            isLibraryEmpty: papers.isEmpty,
            onAddPaper: { isAddingPaper = true }
        )
        .equatable()
        .task(id: readerMode == .html ? paperID : nil) { refreshBilingualHTML() }
        .task(id: paperID, priority: .utility) {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            let recent = ReadingResumeStore.shared.openedAt.sorted { $0.value > $1.value }
            let resources = recent.lazy.filter { $0.key != paperID }.compactMap { item -> ReaderResource? in
                guard let attachment = index.attachments[item.key]?.first(where: { $0.kind == .pdf }) else {
                    return nil
                }
                return ReaderResource(url: attachment.fileURL, attachment: attachment.id, revision: 0)
            }
            await surfacePool.prewarm(Array(resources.prefix(2)))
        }
        .navigationSplitViewColumnWidth(min: 520, ideal: 760)
        .background {
            if !isPaperAppearance {
                ReadPaperReaderMaterialSurface()
                    .ignoresSafeArea()
            }
        }
    }

    private func inspectorColumn(
        isCollapsed: Bool,
        itemTypes: PaperItemTypeResolution,
        paper: Paper?,
        notes paperNotes: [Note]
    ) -> some View {
        InspectorPaneView(
            paper: paper,
            itemType: paper.map { itemTypes.selection(for: $0.id) },
            notes: paperNotes,
            isCollapsed: isCollapsed,
            currentSelectionContext: noteSelectionContext,
            focusedNoteID: $focusedNoteID,
            mode: inspectorModeBinding,
            onCreateNote: createNoteFromCurrentSelection,
            onOpenNoteAnchor: openNoteAnchor,
            onOpenCitation: openCitation,
            onOpenWriting: openWriting,
            onCreateWritingAboutPaper: createWriting(about:),
            onWriteAboutConcept: writeAboutConcept,
            onQuoteEchoInWriting: quoteEchoInWriting,
            onQuoteAgentCitationInWriting: quoteAgentCitationInWriting,
            onAskAgentFromEchoes: askAgentFromEchoes
        )
    }

    @ViewBuilder
    private var mainNavigation: some View {
        let itemTypes = itemTypeResolution
        let paper = selectedPaper
        let paperID = paper?.id
        let paperNotes = paperID.flatMap { index.notes[$0] } ?? []

        if #available(macOS 26.0, *) {
            NavigationSplitView(columnVisibility: columnVisibility(twoColumn: true)) {
                sidebarColumn(itemTypes: itemTypes, selectedPaper: paper)
            } detail: {
                readerColumn(paper: paper, notes: paperNotes)
                    .inspector(isPresented: paper == nil ? .constant(false) : inspectorPresentedBinding) {
                        inspectorColumn(isCollapsed: false, itemTypes: itemTypes, paper: paper, notes: paperNotes)
                            .inspectorColumnWidth(
                                min: InspectorColumnMetrics.minWidth,
                                ideal: min(InspectorColumnMetrics.idealWidth, maxInspectorWidth),
                                max: maxInspectorWidth
                            )
                    }
            }
        } else {
            let effectiveInspectorCollapsed = paper == nil || isInspectorCollapsed
            NavigationSplitView(columnVisibility: columnVisibility(twoColumn: false)) {
                sidebarColumn(itemTypes: itemTypes, selectedPaper: paper)
            } content: {
                readerColumn(paper: paper, notes: paperNotes)
            } detail: {
                inspectorColumn(isCollapsed: effectiveInspectorCollapsed, itemTypes: itemTypes, paper: paper, notes: paperNotes)
                    .navigationSplitViewColumnWidth(
                        min: effectiveInspectorCollapsed ? 0 : InspectorColumnMetrics.minWidth,
                        ideal: effectiveInspectorCollapsed ? 0 : min(InspectorColumnMetrics.idealWidth, maxInspectorWidth),
                        max: effectiveInspectorCollapsed ? 0 : maxInspectorWidth
                    )
            }
        }
    }

    var body: some View {
        mainNavigation
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
            if width >= MainWindowMetrics.minWidth { windowWidth = width }
        }
        .onChange(of: bilingual) {
            inspectorOverride = nil
        }
        .frame(minWidth: mainWindowMinWidth, minHeight: MainWindowMetrics.minHeight)
        .background {
            ZStack {
                if isPaperAppearance {
                    ReadPaperSurface(role: .reader)
                } else {
                    Color.clear
                }
                ReadPaperWindowChrome(
                    colorScheme: colorScheme,
                    isPaperEnabled: isPaperAppearance
                )
                    .frame(width: 0, height: 0)
                HostingWindowReader { window in
                    PaperLinkRouter.shared.register(windowID: linkRouterWindowID, window: window)
                }
                .frame(width: 0, height: 0)
            }
            .ignoresSafeArea()
        }
        .pdfFileDropTarget(
            isTargeted: $isPDFDropTargeted,
            isImporting: isImportingDroppedPDFs,
            perform: importDroppedPDFs
        )
        .focusedSceneValue(
            \.goHomeAction,
            selectedPaperID != nil ? GoHomeAction { selectedPaperID = nil } : nil
        )
        .focusedSceneValue(\.newWritingAction, NewWritingAction { createWriting() })
        .focusedSceneValue(\.openAgentAction, OpenAgentWindowAction { showAgentPane() })
        .alert(String(localized: "Unable to Update Writing", bundle: bundle), isPresented: Binding(
            get: { writingErrorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    writingErrorMessage = nil
                }
            }
        )) {
            Button(String(localized: "OK", bundle: bundle), role: .cancel) {}
        } message: {
            Text(writingErrorMessage ?? "")
        }
        .alert(String(localized: "Unable to Open Citation", bundle: bundle), isPresented: Binding(
            get: { citationErrorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    citationErrorMessage = nil
                }
            }
        )) {
            Button(String(localized: "OK", bundle: bundle), role: .cancel) {}
        } message: {
            Text(citationErrorMessage ?? "")
        }
        // .tint(isPaperAppearance ? ReadPaperTheme.accentColor : nil)
        .sheet(isPresented: $isAddingPaper) {
            AddPaperSheet(isPresented: $isAddingPaper, selectedPaperID: $selectedPaperID)
                .frame(width: 520)
        }
        .sheet(isPresented: $isShowingArxivLinkImport) {
            ArxivLinkImportStatusSheet(
                identifier: arxivLinkImportIdentifier,
                progress: arxivLinkImportProgress,
                isImporting: isImportingArxivLink,
                errorMessage: arxivLinkImportErrorMessage,
                onClose: { isShowingArxivLinkImport = false }
            )
            .frame(width: 460)
            .interactiveDismissDisabled(isImportingArxivLink)
        }
        .alert(
            String(localized: "Import arXiv Paper?", bundle: bundle),
            isPresented: Binding(
                get: { pendingArxivLinkImport != nil },
                set: { isPresented in
                    if !isPresented {
                        pendingArxivLinkImport = nil
                    }
                }
            ),
            presenting: pendingArxivLinkImport
        ) { request in
            Button(String(localized: "Import", bundle: bundle)) {
                startArxivLinkImport(request)
            }
            Button(String(localized: "Open in Browser", bundle: bundle)) {
                NSWorkspace.shared.open(request.url)
            }
            Button(String(localized: "Cancel", bundle: bundle), role: .cancel) {}
        } message: { request in
            Text(AppLocalization.format(
                "This PDF links to arXiv %@. Would you like to import it into your library?",
                bundle: bundle,
                request.identifier.queryID
            ))
        }
        .confirmationDialog(
            String(localized: "Delete Paper?", bundle: bundle),
            isPresented: Binding(
                get: { paperPendingDeletion != nil },
                set: { isPresented in
                    if !isPresented {
                        paperPendingDeletion = nil
                    }
                }
            ),
            presenting: paperPendingDeletion
        ) { paper in
            Button(String(localized: "Delete", bundle: bundle), role: .destructive) {
                deletePaper(paper)
            }
            Button(String(localized: "Cancel", bundle: bundle), role: .cancel) {}
        } message: { paper in
            Text(deletionMessage(for: paper))
        }
        .alert(String(localized: "Unable to Delete Paper", bundle: bundle), isPresented: Binding(
            get: { deletionErrorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    deletionErrorMessage = nil
                }
            }
        )) {
            Button(String(localized: "OK", bundle: bundle), role: .cancel) {}
        } message: {
            Text(deletionErrorMessage ?? "")
        }
        .alert(String(localized: "Unable to Import Paper", bundle: bundle), isPresented: Binding(
            get: { droppedPDFImportErrorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    droppedPDFImportErrorMessage = nil
                }
            }
        )) {
            Button(String(localized: "OK", bundle: bundle), role: .cancel) {}
        } message: {
            Text(droppedPDFImportErrorMessage ?? "")
        }
        .onChange(of: PaperLinkRouter.shared.delivery, initial: true) { _, delivery in
            guard let delivery, delivery.windowID == linkRouterWindowID else { return }
            PaperLinkRouter.shared.finish(delivery)
            openCitation(delivery.citation, quote: delivery.quote)
        }
        .onDisappear {
            PaperLinkRouter.shared.unregister(windowID: linkRouterWindowID)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            ReadingResumeStore.shared.flush()
            let availableSet = Set(papers.map(\.id))
            let savedID = PaperSelectionStore.savedPaperID(settingsPaperID: settings?.lastOpenedPaperID)
            let persistedID = selectedPaperID ?? savedID.flatMap { availableSet.contains($0) ? $0 : nil }
            persistSelectedPaperIDIfNeeded(persistedID)
        }
        .onAppear {
            PaperLinkRouter.shared.openMainWindow = { [openWindow] in
                openWindow(id: MainWindowScene.id)
            }
            WritingLibrary.shared.loadIfNeeded()
            PracticeCenter.shared.follow(selectedPaper.map { PracticeBook(id: $0.id, title: $0.title) })
            let restoredSettings = ensureSettings()
            if !didRestoreInitialSelection {
                didRestoreInitialSelection = true
                if selectedPaperID == nil, PaperLinkRouter.shared.delivery == nil {
                    restoreInitialSelection(
                        preferredPaperID: PaperSelectionStore.savedPaperID(
                            settingsPaperID: restoredSettings?.lastOpenedPaperID
                        )
                    )
                }
            }
        }
        .onChange(of: index.ids) { _, _ in
            syncSelectionWithAvailablePapers()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            collectLearningEvents(for: selectedPaperID)
            ReadingResumeStore.shared.flush()
        }
        .onChange(of: selectedPaperID) { oldValue, newValue in
            inspectorOverride = nil
            if newValue == nil { focusReading = false }
            collectLearningEvents(for: oldValue)
            noteSelectionContext = nil
            focusedNoteID = nil
            // A citation opened from a writing switches papers and navigates in one step.
            let isOpeningCitation = noteNavigationRequest?.paperID != nil
                && noteNavigationRequest?.paperID == newValue
            if isOpeningCitation == false {
                noteNavigationRequest = nil
            }
            sidenoteFocusRequest = nil
            if let newValue {
                PaperSelectionStore.saveSelection(newValue)
                ReadingResumeStore.shared.noteOpened(newValue)
            }
            ReadingResumeStore.shared.flush()
            PracticeCenter.shared.follow(selectedPaper.map { PracticeBook(id: $0.id, title: $0.title) })
        }
    }

    private func ensureSettings() -> AppSettings? {
        do {
            let settings = try LLMConfigurationBootstrapper().ensureBootstrap(modelContext: modelContext)
            try LLMDefaultProfileSeeder().ensureDefaults(modelContext: modelContext)
            return settings
        } catch {
            return nil
        }
    }

    private func requestDeletion(of paper: Paper) {
        paperPendingDeletion = paper
    }

    private func deletePaper(_ paper: Paper) {
        let wasSelected = selectedPaperID == paper.id
        let nextSelection = wasSelected
            ? nextSelectionAfterDeletingPaper(withID: paper.id)
            : selectedPaperID
        let savedPaperID = PaperSelectionStore.savedPaperID(settingsPaperID: settings?.lastOpenedPaperID)

        do {
            try PaperDeletionService().delete(paper, modelContext: modelContext)
            surfacePool.purge()
            selectedPaperID = nextSelection
            if savedPaperID == paper.id {
                PaperSelectionStore.saveSelection(nextSelection)
            }
            paperPendingDeletion = nil
        } catch {
            paperPendingDeletion = nil
            deletionErrorMessage = error.localizedDescription
        }
    }

    /// Only needed while the Translated filter is on. Re-read when it turns on and
    /// whenever the selection changes, which covers translating a paper and then
    /// moving on to another one.
    private func refreshHTMLTranslatedPaperIDs() {
        guard libraryFilter.criteria.contains(.translated) else { return }
        do {
            htmlTranslatedPaperIDs = try PaperLibraryFilter.htmlTranslatedPaperIDs(modelContext: modelContext)
        } catch {
            assertionFailure("Failed to load HTML translation state: \(error.localizedDescription)")
        }
    }

    /// Follows the sidebar's display order, which groups papers by folder and
    /// leaves out papers hidden by the filter.
    private func nextSelectionAfterDeletingPaper(withID paperID: UUID) -> UUID? {
        let orderedPaperIDs = visibleLibraryGrouping(
            itemTypes: itemTypeResolution,
            pinnedPaperID: selectedPaper?.id
        ).orderedPaperIDs
        let remainingPaperIDs = orderedPaperIDs.filter { $0 != paperID }
        guard !remainingPaperIDs.isEmpty else { return nil }

        guard let deletedIndex = orderedPaperIDs.firstIndex(of: paperID) else {
            return remainingPaperIDs.first
        }

        let nextIndex = min(deletedIndex, remainingPaperIDs.count - 1)
        return remainingPaperIDs[nextIndex]
    }

    private func restoreInitialSelection(preferredPaperID: UUID?) {
        let availablePaperIDs = papers.map(\.id)
        if let preferredPaperID, !availablePaperIDs.contains(preferredPaperID) {
            PaperSelectionStore.saveSelection(nil)
        }
        let launchDestination = LaunchDestination.resolve(
            rawValue: UserDefaults.standard.string(forKey: LaunchDestination.userDefaultsKey)
        )
        selectedPaperID = PaperSelectionStore.initialSelection(
            launchDestination: launchDestination,
            savedPaperID: preferredPaperID,
            availablePaperIDs: availablePaperIDs
        )
        if let selectedPaperID {
            PaperSelectionStore.saveSelection(selectedPaperID)
        }
    }

    private func syncSelectionWithAvailablePapers() {
        let availablePaperIDs = papers.map(\.id)
        let availableSet = Set(availablePaperIDs)
        let savedPaperID = PaperSelectionStore.savedPaperID(settingsPaperID: settings?.lastOpenedPaperID)

        if let savedPaperID, !availableSet.contains(savedPaperID) {
            let replacement = selectedPaperID.flatMap { availableSet.contains($0) ? $0 : nil }
            PaperSelectionStore.saveSelection(replacement)
        }

        guard let currentID = selectedPaperID, !availableSet.contains(currentID) else {
            return
        }

        let resolvedSelection = PaperSelectionStore.resolvedSelection(
            currentPaperID: nil,
            savedPaperID: PaperSelectionStore.savedPaperID(settingsPaperID: settings?.lastOpenedPaperID),
            availablePaperIDs: availablePaperIDs
        )
        selectedPaperID = resolvedSelection
        if resolvedSelection == nil {
            PaperSelectionStore.saveSelection(nil)
        }
    }

    /// The selection and inspector collapse state are saved in `PaperSelectionStore` as they
    /// change; the settings fields are brought up to date when the app quits.
    private func persistSelectedPaperIDIfNeeded(_ paperID: UUID?) {
        guard let settings else { return }
        var changed = false
        if settings.lastOpenedPaperID != paperID {
            settings.lastOpenedPaperID = paperID
            changed = true
        }
        let collapsed = storedInspectorCollapsed ?? PaperSelectionStore.savedInspectorCollapsed(
            settingsCollapsed: settings.resolvedInspectorCollapsed
        )
        if settings.inspectorCollapsed != collapsed {
            settings.inspectorCollapsed = collapsed
            changed = true
        }
        guard changed else { return }

        settings.modifiedAt = Date()

        do {
            try modelContext.save()
        } catch {
            assertionFailure("Failed to save window state: \(error.localizedDescription)")
        }
    }

    /// Appends what the reader did in the paper to its learning log, then lets the organizer
    /// update the paper's record when enough is new. File work happens off the main thread
    /// and nothing is saved to SwiftData or UserDefaults.
    private func collectLearningEvents(for paperID: UUID?) {
        guard let paperID, let paper = index.byID[paperID] else { return }
        let context = LearningOrganizer.PaperContext(id: paperID, title: paper.title, abstract: paper.abstractText)
        let values = (index.notes[paperID] ?? []).map(LearningEventSources.NoteValue.init)
        Task {
            await LearningRecorder.shared.collect(paperID: paperID, notes: values)
            await LearningOrganizer.shared.organize(context, trigger: .automatic, modelContext: modelContext)
        }
    }

    private func createNoteFromCurrentSelection() {
        guard let paper = selectedPaper else { return }

        let note = Note(
            paperID: paper.id,
            attachmentID: noteSelectionContext?.attachmentID,
            quote: noteSelectionContext?.trimmedQuote ?? "",
            body: "",
            pageIndex: noteSelectionContext?.pageIndex,
            htmlSelector: noteSelectionContext?.htmlSelector
        )
        modelContext.insert(note)

        do {
            try modelContext.save()
            if isShownAsSidenote(note) {
                sidenoteFocusRequest = SidenoteFocusRequest(noteID: note.id)
            } else {
                revealInInspector(note)
            }
        } catch {
            modelContext.rollback()
            assertionFailure("Failed to save note: \(error.localizedDescription)")
        }
    }

    /// Anchored notes appear in the reader's margin, so they are edited there
    /// instead of opening the inspector.
    private func isShownAsSidenote(_ note: Note) -> Bool {
        switch readerMode {
        case .html:
            return note.normalizedHTMLSelector != nil
        case .pdf, .translatedPDF:
            return note.pageIndex != nil && isPDFSidenoteRailAvailable
        case .bilingualPDF:
            return false
        }
    }

    private func revealInInspector(_ note: Note) {
        if isInspectorCollapsed {
            inspectorCollapsedBinding.wrappedValue = false
        }
        focusedNoteID = note.id
    }

    private func saveSelectionAssistantResultAsNote(
        selection: NoteSelectionContext,
        result: String,
        existingNoteID: UUID?
    ) throws -> UUID {
        guard let paper = selectedPaper else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        do {
            let note: Note
            if let existingNoteID,
               let existingNote = try modelContext.fetch(FetchDescriptor<Note>())
                .first(where: { $0.id == existingNoteID }) {
                existingNote.body = result
                existingNote.modifiedAt = Date()
                note = existingNote
            } else {
                let newNote = Note.selectionAssistantNote(
                    paperID: paper.id,
                    selection: selection,
                    result: result
                )
                modelContext.insert(newNote)
                note = newNote
            }

            try modelContext.save()
            if !isShownAsSidenote(note) {
                revealInInspector(note)
            }
            return note.id
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    private func openNoteAnchor(_ note: Note) {
        noteNavigationRequest = note.navigationRequest
    }

    private func deletionMessage(for paper: Paper) -> String {
        let message = String(
            format: String(localized: "“%@” and all of its local files, notes, reading state, and translation cache will be removed.", bundle: bundle),
            paper.title
        )
        let citingWritings = WritingLibrary.shared.writings(citing: paper.id).count
        guard citingWritings > 0 else { return message }
        return message + "\n\n" + AppLocalization.format(
            "Writings citing this paper: %lld. Their text stays, but its citations will no longer open the paper.",
            bundle: bundle,
            citingWritings
        )
    }

    /// Opens the cited paper at the cited passage. Switching papers and navigating
    /// happen together: the request carries the paper, so the switch keeps it.
    private func openCitation(_ citation: PaperCitation, quote: String?) {
        guard papers.contains(where: { $0.id == citation.paperID }) else {
            citationErrorMessage = String(localized: "The cited paper is no longer in your library.", bundle: bundle)
            return
        }
        noteNavigationRequest = citation.hasDestination || quote != nil
            ? citation.navigationRequest(quote: quote)
            : nil
        if selectedPaperID != citation.paperID {
            selectedPaperID = citation.paperID
        }
    }

    /// Shows the writing: in its window when that is open, otherwise in the inspector.
    private func showWritingPane() {
        if WritingWindowState.shared.isOpen {
            openWindow(id: WritingWindowScene.id)
            return
        }
        inspectorModeRawValue = InspectorMode.writing.rawValue
        if isInspectorCollapsed {
            inspectorCollapsedBinding.wrappedValue = false
        }
    }

    private func showAgentPane() {
        if selectedPaperID == nil || AgentWindowState.shared.isOpen {
            AgentWindowState.shared.focusComposerWhenShown()
            openWindow(id: AgentWindowScene.id)
            return
        }
        inspectorModeRawValue = InspectorMode.agent.rawValue
        if isInspectorCollapsed {
            inspectorCollapsedBinding.wrappedValue = false
        }
        ResearchAgentCenter.shared.requestInputFocus()
    }

    /// Sets a passage aside for the Agent. The reader keeps reading and selecting, so the
    /// Agent tab shows the collection without taking the keyboard, and an open Agent window
    /// is left where it is.
    private func collectForAgent(_ selection: ResearchAgentSelectionSeed) {
        ResearchAgentCenter.shared.collect(selection)
        guard !AgentWindowState.shared.isOpen else { return }
        inspectorModeRawValue = InspectorMode.agent.rawValue
        if isInspectorCollapsed {
            inspectorCollapsedBinding.wrappedValue = false
        }
    }

    /// Writes code for a passage into the book's practice notebook and shows it: in the
    /// practice window when it is open, otherwise in the inspector.
    private func writePracticeCode(_ seed: PracticeSelectionSeed) {
        guard let settings else { return }
        PracticeCenter.shared.generate(from: seed, settings: settings, modelContext: modelContext)
        if PracticeWindowState.shared.isOpen {
            openWindow(id: PracticeWindowScene.id)
            return
        }
        inspectorModeRawValue = InspectorMode.practice.rawValue
        if isInspectorCollapsed {
            inspectorCollapsedBinding.wrappedValue = false
        }
    }

    private func launchAgent(_ prompt: String, seed: ResearchAgentSeedContext) {
        ResearchAgentCenter.shared.launch(
            prompt: prompt,
            seed: seed,
            startsNewThread: true,
            settings: settings,
            modelContext: modelContext
        )
        showAgentPane()
    }

    private func askAgentFromEchoes(_ echoes: [LearningEcho], activePaper: Paper?) {
        guard !echoes.isEmpty else { return }
        let titlesByID = Dictionary(papers.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        let echoSeeds = echoes.map { echo in
            ResearchAgentEchoSeed(
                eventID: echo.event.id,
                paperID: echo.event.paperID,
                paperTitle: titlesByID[echo.event.paperID] ?? String(localized: "Deleted Paper", bundle: bundle),
                quote: echo.event.quote,
                userText: echo.event.text,
                conceptName: echo.conceptName,
                citation: echo.event.citation
            )
        }
        // The prompt compares the echoes "with what I am reading now", so hand over the screen.
        let focus = LearningEchoModel.shared.reading?.focus
        let onScreen = focus.flatMap { $0.paperID == activePaper?.id ? $0 : nil }
        let seed = ResearchAgentSeedContext(
            entryPoint: .readerEchoes,
            paperID: activePaper?.id,
            paperTitle: activePaper?.title,
            readingFocusText: onScreen?.text,
            readingFocusPageIndex: onScreen?.pageIndex,
            echoes: echoSeeds
        )
        let prompt: String
        if echoes.count == 1 {
            prompt = String(
                localized: "Compare this echo with what I am reading now—do they share the same assumptions or diverge?",
                bundle: bundle
            )
        } else {
            prompt = AppLocalization.format(
                "Compare these %lld echoes with what I am reading now, and highlight agreements, tensions, or answered questions.",
                bundle: bundle,
                echoes.count
            )
        }
        launchAgent(prompt, seed: seed)
    }

    private func quoteAgentCitationInWriting(_ item: ResearchAgentCitation) {
        guard papers.contains(where: { $0.id == item.citation.paperID }) else {
            citationErrorMessage = String(localized: "The cited paper is no longer in your library.", bundle: bundle)
            return
        }
        do {
            _ = try WritingDocumentCenter.shared.insertCitation(
                item.citation,
                label: item.label,
                quote: item.quote
            )
            if WritingWindowState.shared.isOpen {
                WritingWindowState.shared.focusEditorWhenShown()
            }
            showWritingPane()
        } catch {
            writingErrorMessage = error.localizedDescription
        }
    }

    private func openWriting(_ id: UUID) {
        WritingLibrary.shared.selectWriting(id)
        showWritingPane()
    }

    /// On Home the inspector steps aside, so writings open directly in the writing window.
    private func openWritingFromHome(_ id: UUID) {
        WritingDocumentCenter.shared.saveAll()
        WritingLibrary.shared.selectWriting(id)
        WritingWindowState.shared.focusEditorWhenShown()
        openWindow(id: WritingWindowScene.id)
    }

    /// Opens the writing that cites a passage marked in the reader, at the citation.
    private func revealCitation(_ mark: WritingCitationMark) {
        do {
            try WritingDocumentCenter.shared.revealCitation(mark.record, inWriting: mark.writingID)
            showWritingPane()
        } catch {
            writingErrorMessage = error.localizedDescription
        }
    }

    /// Creates a writing, optionally starting with markdown, and opens it in the writing
    /// window with the keyboard focus in the editor.
    private func createWriting(markdown: String = "") {
        do {
            WritingDocumentCenter.shared.saveAll()
            try WritingLibrary.shared.createWriting(markdown: markdown)
            WritingWindowState.shared.focusEditorWhenShown()
            openWindow(id: WritingWindowScene.id)
        } catch {
            writingErrorMessage = error.localizedDescription
        }
    }

    /// Quotes a passage the reader marked or asked about before, offered as an echo, in
    /// the open writing, then shows the writing.
    private func quoteEchoInWriting(_ event: LearningEvent) {
        guard let paper = papers.first(where: { $0.id == event.paperID }) else {
            citationErrorMessage = String(localized: "The cited paper is no longer in your library.", bundle: bundle)
            return
        }
        let label = PaperCitation.label(
            authors: paper.authors,
            title: paper.title,
            year: paper.publishedAt.map { Calendar(identifier: .gregorian).component(.year, from: $0) },
            pageIndex: event.pageIndex
        )
        do {
            _ = try WritingDocumentCenter.shared.insertCitation(event.citation, label: label, quote: event.quote)
            if WritingWindowState.shared.isOpen {
                WritingWindowState.shared.focusEditorWhenShown()
            }
            showWritingPane()
        } catch {
            writingErrorMessage = error.localizedDescription
        }
    }

    /// Puts a concept from the learning record into the open writing, with the passage it
    /// was looked up in, and shows the writing so the reader can go on in their own words.
    private func writeAboutConcept(_ name: String, citation: PaperCitation, quote: String?) {
        let source = papers.first { $0.id == citation.paperID }.map { paper in
            (
                label: PaperCitation.label(
                    authors: paper.authors,
                    title: paper.title,
                    year: paper.publishedAt.map { Calendar(identifier: .gregorian).component(.year, from: $0) },
                    pageIndex: citation.pageIndex
                ),
                citation: citation
            )
        }
        do {
            try WritingDocumentCenter.shared.insertConcept(name: name, quote: quote, source: source)
            if WritingWindowState.shared.isOpen {
                WritingWindowState.shared.focusEditorWhenShown()
            }
            showWritingPane()
        } catch {
            writingErrorMessage = error.localizedDescription
        }
    }

    /// A writing about one paper: its title as the heading and a citation of the paper.
    private func createWriting(about paper: Paper) {
        let citation = PaperCitation(paperID: paper.id)
        let label = PaperCitation.label(
            authors: paper.authors,
            title: paper.title,
            year: paper.publishedAt.map { Calendar(identifier: .gregorian).component(.year, from: $0) },
            pageIndex: nil
        )
        let heading = paper.title
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { $0.isEmpty == false }
            .joined(separator: " ")
        let markdown = "# \(MarkdownEscaping.escapedInlineText(heading))\n\n"
            + PaperCitation.inlineMarkdown(label: label, citation: citation)
            + "\n\n"
        createWriting(markdown: markdown)
    }

    private func handleArxivLinkActivation(_ url: URL) {
        guard !isImportingArxivLink,
              let request = ArxivLinkImportRequest(url: url)
        else {
            return
        }
        pendingArxivLinkImport = request
    }

    private func startArxivLinkImport(_ request: ArxivLinkImportRequest) {
        pendingArxivLinkImport = nil
        arxivLinkImportIdentifier = request.identifier.queryID
        arxivLinkImportProgress = .resolvingInput(identifier: request.identifier.queryID)
        arxivLinkImportErrorMessage = nil
        isImportingArxivLink = true
        isShowingArxivLinkImport = true

        Task {
            do {
                let importedPaper = try await PaperImporter().importArxiv(
                    request.importValue,
                    modelContext: modelContext
                ) { progress in
                    arxivLinkImportProgress = progress
                }
                selectedPaperID = importedPaper.id
                isShowingArxivLinkImport = false
            } catch {
                arxivLinkImportErrorMessage = error.localizedDescription
            }
            isImportingArxivLink = false
        }
    }

    private func importDroppedPDFs(_ urls: [URL]) -> Bool {
        guard !isImportingDroppedPDFs else { return false }

        let pdfURLs = PaperImporter.supportedLocalPDFs(from: urls)
        guard !pdfURLs.isEmpty else { return false }

        let scopedURLs = pdfURLs.map { url in
            (url: url, isSecurityScoped: url.startAccessingSecurityScopedResource())
        }
        isPDFDropTargeted = false
        isImportingDroppedPDFs = true
        droppedPDFImportErrorMessage = nil

        Task { @MainActor in
            await Task.yield()

            defer {
                for scopedURL in scopedURLs where scopedURL.isSecurityScoped {
                    scopedURL.url.stopAccessingSecurityScopedResource()
                }
                isImportingDroppedPDFs = false
            }

            var lastImportedPaperID: UUID?
            var failures: [String] = []

            let importer = PaperImporter()
            for scopedURL in scopedURLs {
                do {
                    let paper = try importer.importLocalPDF(
                        scopedURL.url,
                        modelContext: modelContext
                    )
                    lastImportedPaperID = paper.id
                } catch {
                    modelContext.rollback()
                    failures.append("\(scopedURL.url.lastPathComponent): \(error.localizedDescription)")
                }
            }

            if let lastImportedPaperID {
                selectedPaperID = lastImportedPaperID
            }
            if !failures.isEmpty {
                droppedPDFImportErrorMessage = failures.joined(separator: "\n")
            }
        }

        return true
    }

}

private struct ArxivLinkImportStatusSheet: View {
    @Environment(\.localizationBundle) private var bundle

    let identifier: String
    let progress: ArxivImportProgress?
    let isImporting: Bool
    let errorMessage: String?
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Importing from arXiv", bundle: bundle)
                .font(.title2.weight(.medium))

            Text(AppLocalization.format("arXiv %@", bundle: bundle, identifier))
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if let progress {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(progress.stepLabel)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int(round(progress.fractionCompleted * 100)))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    ProgressView(value: progress.fractionCompleted)
                        .progressViewStyle(.linear)

                    Text(progress.title)
                        .font(.subheadline.weight(.medium))

                    if let detail = progress.detail {
                        Text(detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
                .background {
                    RoundedRectangle(cornerRadius: ReadPaperRadius.card, style: .continuous)
                        .fill(.quaternary.opacity(0.35))
                }
            } else if isImporting {
                ProgressView()
            }

            if let errorMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Unable to Import Paper", bundle: bundle)
                        .font(.headline.weight(.medium))
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }

            HStack {
                Spacer()
                Button(String(localized: "Close", bundle: bundle), action: onClose)
                    .disabled(isImporting)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
    }
}

private struct HTMLTranslationLookupKey: Equatable {
    var isNeeded: Bool
    var selectedPaperID: UUID?
    var paperCount: Int
}
