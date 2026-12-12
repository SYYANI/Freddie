import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct LibrarySidebarView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.localizationBundle) private var bundle
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.pdfDisplayAppearance) private var displayAppearance
    @AppStorage(LibraryFolderExpansion.userDefaultsKey) private var collapsedFolderIDsStorage = ""
    var papers: [Paper]
    var grouping: PaperLibraryGrouping
    var itemTypes: PaperItemTypeResolution
    @Binding var filter: PaperLibraryFilter
    var selectedPaper: Paper?
    @Binding var selectedPaperID: UUID?
    @Binding var isAddingPaper: Bool
    var onDeletePaper: (Paper) -> Void

    @State private var search = ""
    #if os(macOS)
    @State private var searchFocused = false
    #else
    @FocusState private var searchFocused: Bool
    #endif
    @AppStorage("compactLibrary") private var compact = false

    private var searching: Bool {
        !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @State private var folderNamePrompt: FolderNamePrompt?
    @State private var folderNameDraft = ""
    @State private var folderPendingDeletion: PaperFolder?
    @State private var folderErrorMessage: String?
    @State private var dropTarget: FolderDropTarget?
    @State private var paperUpdateErrorMessage: String?

    private var isPaperAppearance: Bool {
        displayAppearance == .paper
    }

    private var sidebarSelectionBinding: Binding<SidebarSelection?> {
        Binding(
            get: {
                if let selectedPaper {
                    return .paper(selectedPaper.id)
                }
                return .home
            },
            set: { newSelection in
                switch newSelection {
                case .paper(let paperID):
                    selectedPaperID = paperID
                case .home:
                    selectedPaperID = nil
                case nil:
                    // A filtered-out selection must not close the open paper.
                    if !searching { selectedPaperID = nil }
                }
            }
        )
    }

    var body: some View {
        let results = searching ? grouping.filtered(HomeFeedBuilder.paperMatcher(search)) : grouping
        let filtering = searching || filter.isActive
        let matchCount = filtering ? results.orderedPaperIDs.count : papers.count
        let noMatches = filtering && matchCount == 0
        ZStack {
            // The detail column sits underneath the floating sidebar on macOS 26.
            // Keep this in the sidebar's content layer so reader surfaces cannot
            // be composited above it.
            sidebarBackground
                .ignoresSafeArea()

            VStack(spacing: 0) {
                if !papers.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        #if os(macOS)
                        // A SwiftUI TextField here would become first responder when the
                        // window opens and swallow keys meant for the reader.
                        HomeOmnibarTextField(
                            placeholder: String(localized: "Search Library", bundle: bundle),
                            text: $search,
                            isFocused: $searchFocused,
                            focusRequestID: 0,
                            isDisabled: false,
                            moveSelection: { _ in false },
                            askAgent: { false },
                            onSubmit: { if let first = results.orderedPaperIDs.first { selectedPaperID = first } },
                            onEscape: {
                                guard !search.isEmpty else { return false }
                                search = ""
                                return true
                            }
                        )
                        #else
                        TextField(String(localized: "Search Library", bundle: bundle), text: $search)
                            .textFieldStyle(.plain)
                            .autocorrectionDisabled()
                            .focused($searchFocused)
                            .onSubmit { if let first = results.orderedPaperIDs.first { selectedPaperID = first } }
                        #endif
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .readPaperFieldWell(isFocused: searchFocused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                }
                List(selection: sidebarSelectionBinding) {
                    Section {
                        homeNavigationRow
                    }

                    if !papers.isEmpty || grouping.hasFolders {
                        if !noMatches {
                            if grouping.hasFolders {
                                ForEach(results.folderSections.filter { !filtering || !$0.papers.isEmpty }) { section in
                                    folderSection(section)
                                }

                                if !filtering || !results.unfiledPapers.isEmpty {
                                    Section {
                                        paperRows(results.unfiledPapers)
                                    } header: {
                                        unfiledHeader
                                    }
                                }
                            } else {
                                Section {
                                    paperRows(results.unfiledPapers)
                                }
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .modifier(SidebarListBackgroundModifier())
                .overlay {
                    if noMatches {
                        noMatchingPapersState
                    }
                }

                #if os(macOS)
                if !papers.isEmpty || grouping.hasFolders {
                    filterBar(count: matchCount)
                }
                #endif
            }
        }
        // A third toolbar item would overflow the sidebar at its minimum width,
        // so New Folder lives in the File menu and the list's context menus.
        .focusedSceneValue(
            \.newLibraryFolderAction,
            papers.isEmpty ? nil : NewLibraryFolderAction { promptForNewFolder(containing: nil) }
        )
        .onAppear(perform: revealSelectedPaper)
        .onChange(of: selectedPaperID) { _, _ in
            revealSelectedPaper()
        }
        .alert(
            folderNamePrompt?.title(bundle: bundle) ?? "",
            isPresented: Binding(
                get: { folderNamePrompt != nil },
                set: { isPresented in
                    if !isPresented {
                        folderNamePrompt = nil
                    }
                }
            ),
            presenting: folderNamePrompt
        ) { prompt in
            TextField(String(localized: "Folder Name", bundle: bundle), text: $folderNameDraft)
            Button(prompt.confirmTitle(bundle: bundle)) {
                commitFolderName(for: prompt)
            }
            .keyboardShortcut(.defaultAction)
            Button(String(localized: "Cancel", bundle: bundle), role: .cancel) {}
        }
        .confirmationDialog(
            String(localized: "Delete Folder?", bundle: bundle),
            isPresented: Binding(
                get: { folderPendingDeletion != nil },
                set: { isPresented in
                    if !isPresented {
                        folderPendingDeletion = nil
                    }
                }
            ),
            presenting: folderPendingDeletion
        ) { folder in
            Button(String(localized: "Delete", bundle: bundle), role: .destructive) {
                performFolderChange {
                    try PaperFolderService().delete(folder, modelContext: modelContext)
                }
                folderPendingDeletion = nil
            }
            Button(String(localized: "Cancel", bundle: bundle), role: .cancel) {}
        } message: { folder in
            Text(AppLocalization.format(
                "Papers in “%@” will move to Unfiled. No papers are deleted.",
                bundle: bundle,
                folder.name
            ))
        }
        .alert(String(localized: "Unable to Update Paper", bundle: bundle), isPresented: Binding(
            get: { paperUpdateErrorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    paperUpdateErrorMessage = nil
                }
            }
        )) {
            Button(String(localized: "OK", bundle: bundle), role: .cancel) {}
        } message: {
            Text(paperUpdateErrorMessage ?? "")
        }
        .alert(String(localized: "Unable to Update Folder", bundle: bundle), isPresented: Binding(
            get: { folderErrorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    folderErrorMessage = nil
                }
            }
        )) {
            Button(String(localized: "OK", bundle: bundle), role: .cancel) {}
        } message: {
            Text(folderErrorMessage ?? "")
        }
        #if os(macOS)
        .navigationTitle(String(localized: "Freddie", bundle: bundle))
        #else
        .navigationTitle("")
        #endif
        .toolbar {
            #if os(iOS)
            ToolbarItemGroup(placement: .bottomBar) {
                filterMenu

                // The bottom bar has room the macOS sidebar toolbar lacks, so the
                // folder action gets its own button instead of hiding in the filter menu.
                Button {
                    promptForNewFolder(containing: nil)
                } label: {
                    Label(String(localized: "New Folder…", bundle: bundle), systemImage: "folder.badge.plus")
                        .labelStyle(.iconOnly)
                }

                Spacer()

                if filter.isActive {
                    filterResultCount(matchCount)
                }
            }
            #endif

            ToolbarItem {
                Button {
                    isAddingPaper = true
                } label: {
                    Label(String(localized: "Add Paper", bundle: bundle), systemImage: "plus")
                }
            }

            if #available(macOS 26.0, iOS 26.0, *) {
                ToolbarSpacer(.fixed)
            }

            ToolbarItem {
                Button(role: .destructive) {
                    guard let selectedPaper else { return }
                    onDeletePaper(selectedPaper)
                } label: {
                    Label(String(localized: "Delete Paper", bundle: bundle), systemImage: "trash")
                }
                .disabled(selectedPaper == nil)
            }
        }
    }

    private func paperRows(_ rowPapers: [Paper]) -> some View {
        let folderChoices = grouping.folderSections.map { section in
            LibraryPaperRow.FolderChoice(id: section.folder.id, name: section.folder.name)
        }
        return ForEach(rowPapers) { paper in
            LibraryPaperRow(
                paper: paper,
                currentFolderID: grouping.folderID(containing: paper.id),
                folderChoices: folderChoices,
                selectedPaperID: $selectedPaperID,
                onToggleFavorite: toggleFavorite,
                onMove: movePaper,
                onNewFolder: { promptForNewFolder(containing: $0) },
                onDelete: onDeletePaper
            )
            .equatable()
            .tag(SidebarSelection.paper(paper.id))
            #if os(macOS)
            .overlay(alignment: .leading) {
                if paper.id == selectedPaperID {
                    Capsule().fill(Color.accentColor)
                        .frame(width: 3)
                        .offset(x: -7)
                        .allowsHitTesting(false)
                }
            }
            #endif
            #if os(iOS)
            .listRowBackground(SidebarRowSelectionBackground(isSelected: paper.id == selectedPaperID))
            .listRowSeparator(.hidden)
            // The list turns selected text white only while it has focus, so pin the text color.
            .foregroundStyle(Color(uiColor: .label))
            #endif
        }
        .onDelete { offsets in
            guard let offset = offsets.first, rowPapers.indices.contains(offset) else { return }
            onDeletePaper(rowPapers[offset])
        }
    }

    // Folders are collapsible sections rather than disclosure rows so their
    // names line up with the Unfiled header and their papers with unfiled papers.
    private func folderSection(_ section: PaperLibraryGrouping.FolderSection) -> some View {
        Section(isExpanded: expansionBinding(for: section.folder.id)) {
            if section.papers.isEmpty {
                Text("No Papers", bundle: bundle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                paperRows(section.papers)
            }
        } header: {
            sectionHeader(Text(verbatim: section.folder.name), count: section.papers.count)
                .dropTargetHighlight(isActive: dropTarget == .folder(section.folder.id))
                .dropDestination(for: PaperDragItem.self) { items, _ in
                    movePapers(items, to: section.folder.id)
                } isTargeted: { isTargeted in
                    updateDropTarget(.folder(section.folder.id), isTargeted: isTargeted)
                }
                .contextMenu {
                    Button(String(localized: "New Folder…", bundle: bundle)) {
                        promptForNewFolder(containing: nil)
                    }

                    Button(String(localized: "Rename Folder…", bundle: bundle)) {
                        folderNameDraft = section.folder.name
                        folderNamePrompt = .rename(section.folder)
                    }

                    Divider()

                    Button(role: .destructive) {
                        folderPendingDeletion = section.folder
                    } label: {
                        Label(String(localized: "Delete Folder…", bundle: bundle), systemImage: "trash")
                    }
                }
        }
    }

    // The count sits next to the title because the section's collapse chevron
    // takes the trailing edge on hover.
    private func sectionHeader(_ title: Text, count: Int) -> some View {
        HStack(spacing: 6) {
            title
                .lineLimit(1)
                .truncationMode(.tail)
            Text(count, format: .number)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var filterMenu: some View {
        Menu {
            Toggle(String(localized: "Compact List", bundle: bundle), isOn: $compact)
            Divider()
            ForEach(PaperLibraryFilter.Criterion.allCases) { criterion in
                Toggle(isOn: criterionBinding(criterion)) {
                    Label(criterion.title(bundle: bundle), systemImage: criterion.systemImage)
                }
            }

            Section(String(localized: "Item Type", bundle: bundle)) {
                ForEach(filterableItemTypes, id: \.itemType) { entry in
                    Toggle(isOn: itemTypeFilterBinding(entry.itemType)) {
                        Text(AppLocalization.format(
                            "%1$@ (%2$lld)",
                            bundle: bundle,
                            entry.title,
                            entry.count
                        ))
                    }
                }
            }

            if filter.isActive {
                Divider()

                Button(String(localized: "Clear Filter", bundle: bundle)) {
                    filter = PaperLibraryFilter()
                }
            }
        } label: {
            #if os(iOS)
            Label(String(localized: "Filter Library", bundle: bundle), systemImage: "line.3.horizontal.decrease")
                .labelStyle(.iconOnly)
            #else
            Image(systemName: filter.isActive
                ? "line.3.horizontal.decrease.circle.fill"
                : "line.3.horizontal.decrease.circle")
                .font(.system(size: ReadPaperFontSize.emphasis))
                .foregroundStyle(filter.isActive ? Color.accentColor : Color.secondary)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
            #endif
        }
        #if os(macOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        #else
        .tint(filter.isActive ? Color.accentColor : Color.primary)
        #endif
        .help(String(localized: "Filter Library", bundle: bundle))
        .accessibilityLabel(String(localized: "Filter Library", bundle: bundle))
    }

    private func filterResultCount(_ visiblePaperCount: Int) -> some View {
        Text(AppLocalization.format(
            "%1$lld of %2$lld",
            bundle: bundle,
            visiblePaperCount,
            papers.count
        ))
        .font(.caption)
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    #if os(macOS)
    private func filterBar(count: Int) -> some View {
        HStack(spacing: 6) {
            filterMenu
            if filter.isActive {
                filterResultCount(count)

                Spacer(minLength: 0)

                Button {
                    filter = PaperLibraryFilter()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "Clear Filter", bundle: bundle))
                .accessibilityLabel(String(localized: "Clear Filter", bundle: bundle))
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .overlay(alignment: .top) {
            Divider()
        }
    }
    #endif

    private var noMatchingPapersState: some View {
        ReadPaperEmptyState(
            String(localized: "No Matching Papers", bundle: bundle),
            systemImage: "line.3.horizontal.decrease.circle",
            prominence: .pane
        ) {
            Button(String(localized: "Clear Filter", bundle: bundle)) {
                search = ""
                filter = PaperLibraryFilter()
            }
            .readPaperPillButtonStyle()
            .controlSize(.small)
        }
    }

    /// Types present in the library, plus any selected type that no longer has
    /// papers so it can still be turned off.
    private var filterableItemTypes: [(itemType: PaperItemType, title: String, count: Int)] {
        let counts = itemTypes.counts(in: papers)
        return PaperItemType.sortedByTitle(Set(counts.keys).union(filter.itemTypes), bundle: bundle)
            .map { (itemType: $0.itemType, title: $0.title, count: counts[$0.itemType] ?? 0) }
    }

    private func itemTypeFilterBinding(_ itemType: PaperItemType) -> Binding<Bool> {
        Binding(
            get: { filter.itemTypes.contains(itemType) },
            set: { isOn in
                if isOn {
                    filter.itemTypes.insert(itemType)
                } else {
                    filter.itemTypes.remove(itemType)
                }
            }
        )
    }

    private func criterionBinding(_ criterion: PaperLibraryFilter.Criterion) -> Binding<Bool> {
        Binding(
            get: { filter.criteria.contains(criterion) },
            set: { isOn in
                if isOn {
                    filter.criteria.insert(criterion)
                } else {
                    filter.criteria.remove(criterion)
                }
            }
        )
    }

    /// Leaves `modifiedAt` alone so favoriting does not reorder the library.
    private func toggleFavorite(_ paper: Paper) {
        paper.isFavorite.toggle()
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            paperUpdateErrorMessage = error.localizedDescription
        }
    }

    private var unfiledHeader: some View {
        sectionHeader(Text("Unfiled", bundle: bundle), count: grouping.unfiledPapers.count)
            .dropTargetHighlight(isActive: dropTarget == .unfiled)
            .dropDestination(for: PaperDragItem.self) { items, _ in
                movePapers(items, to: nil)
            } isTargeted: { isTargeted in
                updateDropTarget(.unfiled, isTargeted: isTargeted)
            }
    }

    private var collapsedFolderIDs: Set<UUID> {
        LibraryFolderExpansion.decode(collapsedFolderIDsStorage)
    }

    private func expansionBinding(for folderID: UUID) -> Binding<Bool> {
        Binding(
            get: { searching || !collapsedFolderIDs.contains(folderID) },
            set: { isExpanded in
                if !searching { setFolder(folderID, expanded: isExpanded) }
            }
        )
    }

    private func setFolder(_ folderID: UUID, expanded isExpanded: Bool) {
        var collapsed = collapsedFolderIDs
        if isExpanded {
            collapsed.remove(folderID)
        } else {
            collapsed.insert(folderID)
        }
        collapsedFolderIDsStorage = LibraryFolderExpansion.encode(collapsed)
    }

    /// Keeps the selected paper visible when it is selected from outside the
    /// list (restore on launch, import) while its folder is collapsed.
    private func revealSelectedPaper() {
        guard !searching, let selectedPaperID,
              let folderID = grouping.folderID(containing: selectedPaperID),
              collapsedFolderIDs.contains(folderID)
        else {
            return
        }
        setFolder(folderID, expanded: true)
    }

    private func updateDropTarget(_ target: FolderDropTarget, isTargeted: Bool) {
        if isTargeted {
            dropTarget = target
        } else if dropTarget == target {
            dropTarget = nil
        }
    }

    private func promptForNewFolder(containing paperID: UUID?) {
        folderNameDraft = ""
        folderNamePrompt = .create(paperID: paperID)
    }

    private func commitFolderName(for prompt: FolderNamePrompt) {
        let name = folderNameDraft
        folderNamePrompt = nil
        performFolderChange {
            switch prompt {
            case .create(let paperID):
                try PaperFolderService().createFolder(
                    named: name,
                    containing: paperID,
                    modelContext: modelContext
                )
            case .rename(let folder):
                try PaperFolderService().rename(folder, to: name, modelContext: modelContext)
            }
        }
    }

    private func movePaper(_ paperID: UUID, to folderID: UUID?) {
        performFolderChange {
            try PaperFolderService().move(paperID: paperID, to: folderID, modelContext: modelContext)
        }
    }

    private func movePapers(_ items: [PaperDragItem], to folderID: UUID?) -> Bool {
        dropTarget = nil
        guard !items.isEmpty else { return false }
        for item in items {
            movePaper(item.paperID, to: folderID)
        }
        return true
    }

    private func performFolderChange(_ change: () throws -> Void) {
        do {
            try change()
        } catch {
            folderErrorMessage = error.localizedDescription
        }
    }

    private var homeNavigationRow: some View {
        let isSelected = selectedPaper == nil
        return Text("Home", bundle: bundle)
            .font(.body.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(macOS)
            // Sidebar rows sit ~2pt further right than section headers; pull Home flush with the headers below.
            .padding(.leading, -2)
            #endif
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            .onTapGesture {
                selectedPaperID = nil
            }
            .tag(SidebarSelection.home)
            #if os(iOS)
            .listRowBackground(SidebarRowSelectionBackground(isSelected: isSelected))
            .listRowSeparator(.hidden)
            .foregroundStyle(Color(uiColor: .label))
            #endif
    }

    @ViewBuilder
    private var sidebarBackground: some View {
        if isPaperAppearance {
            ReadPaperAppearanceSurface(role: .library, textureOpacity: 0.52)
        } else {
            Color.clear
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
    }
}

private enum SidebarSelection: Hashable {
    case home
    case paper(UUID)
}

private enum FolderNamePrompt {
    case create(paperID: UUID?)
    case rename(PaperFolder)

    func title(bundle: Bundle) -> String {
        switch self {
        case .create:
            return String(localized: "New Folder", bundle: bundle)
        case .rename:
            return String(localized: "Rename Folder", bundle: bundle)
        }
    }

    func confirmTitle(bundle: Bundle) -> String {
        switch self {
        case .create:
            return String(localized: "Create", bundle: bundle)
        case .rename:
            return String(localized: "Rename", bundle: bundle)
        }
    }
}

struct NewLibraryFolderAction {
    let perform: @MainActor () -> Void
}

private struct NewLibraryFolderActionKey: FocusedValueKey {
    typealias Value = NewLibraryFolderAction
}

extension FocusedValues {
    var newLibraryFolderAction: NewLibraryFolderAction? {
        get { self[NewLibraryFolderActionKey.self] }
        set { self[NewLibraryFolderActionKey.self] = newValue }
    }
}

private extension PaperLibraryFilter.Criterion {
    func title(bundle: Bundle) -> String {
        switch self {
        case .favorites:
            return String(localized: "Favorites", bundle: bundle)
        case .translated:
            return String(localized: "Has Translation", bundle: bundle)
        case .notes:
            return String(localized: "Has Notes", bundle: bundle)
        }
    }

    var systemImage: String {
        switch self {
        case .favorites:
            return "star"
        case .translated:
            return "character.book.closed"
        case .notes:
            return "note.text"
        }
    }
}

private enum FolderDropTarget: Equatable {
    case folder(UUID)
    case unfiled
}

/// Collapsed folders, stored as view state in UserDefaults rather than SwiftData.
enum LibraryFolderExpansion {
    static let userDefaultsKey = "ReadPaper.Library.CollapsedFolderIDs"

    static func decode(_ storage: String) -> Set<UUID> {
        Set(storage.split(separator: "\n").compactMap { UUID(uuidString: String($0)) })
    }

    static func encode(_ folderIDs: Set<UUID>) -> String {
        folderIDs.map(\.uuidString).sorted().joined(separator: "\n")
    }
}

extension UTType {
    /// In-app drag of a library paper. Deliberately not a file URL, so the
    /// window-wide PDF drop catcher never claims it.
    static let readPaperPaperReference = UTType(exportedAs: "com.yiyan.ReadPaper.paper-reference")
}

struct PaperDragItem: Codable, Transferable {
    let paperID: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .readPaperPaperReference)
    }
}

private extension View {
    func dropTargetHighlight(isActive: Bool) -> some View {
        padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background {
                RoundedRectangle(cornerRadius: ReadPaperRadius.small, style: .continuous)
                    .fill(Color.accentColor.opacity(isActive ? 0.22 : 0))
            }
            .overlay {
                RoundedRectangle(cornerRadius: ReadPaperRadius.small, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(isActive ? 0.7 : 0), lineWidth: 1.5)
            }
            .padding(.horizontal, -4)
            .padding(.vertical, -2)
    }
}

#if os(iOS)
/// The iPad library is laid out by `IPadSidebarContainer` rather than `NavigationSplitView`,
/// and outside a split view's sidebar column `.sidebar` lists fall back to inset-grouped
/// cards. Rows draw the sidebar's clear background and a light rounded selection instead.
private struct SidebarRowSelectionBackground: View {
    let isSelected: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: ReadPaperRadius.card, style: .continuous)
            .fill(isSelected ? Color.accentColor.opacity(0.16) : .clear)
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
    }
}
#endif

private struct SidebarListBackgroundModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.scrollContentBackground(.hidden)
    }
}

extension LibrarySidebarView: Equatable {
    /// The window redraws for much that the library list does not show, such as SwiftData
    /// refreshing its models after a save; comparing the inputs lets the list skip those
    /// updates. Titles, names and favorites redraw through observation anyway, and the
    /// action closure only reaches state that outlives the view value.
    nonisolated static func == (lhs: LibrarySidebarView, rhs: LibrarySidebarView) -> Bool {
        MainActor.assumeIsolated {
            lhs.selectedPaperID == rhs.selectedPaperID
                && lhs.selectedPaper?.id == rhs.selectedPaper?.id
                && lhs.selectedPaper === rhs.selectedPaper
                && lhs.filter == rhs.filter
                && lhs.papers.elementsEqual(rhs.papers, by: ===)
                && lhs.grouping == rhs.grouping
                && lhs.itemTypes == rhs.itemTypes
        }
    }
}

/// One library row and its context menu. SwiftUI builds the context menus of all visible
/// rows on every update of the list, not on right-click, so rows are compared and only
/// rebuilt when their paper or folder choices change, not when the selection moves.
private struct LibraryPaperRow: View, Equatable {
    struct FolderChoice: Equatable {
        let id: UUID
        let name: String
    }

    @Environment(\.localizationBundle) private var bundle
    let paper: Paper
    let currentFolderID: UUID?
    let folderChoices: [FolderChoice]
    @Binding var selectedPaperID: UUID?
    let onToggleFavorite: (Paper) -> Void
    let onMove: (UUID, UUID?) -> Void
    let onNewFolder: (UUID) -> Void
    let onDelete: (Paper) -> Void

    /// The closures only reach state that outlives the view value, so they are left out.
    nonisolated static func == (lhs: LibraryPaperRow, rhs: LibraryPaperRow) -> Bool {
        MainActor.assumeIsolated {
            lhs.paper === rhs.paper
                && lhs.currentFolderID == rhs.currentFolderID
                && lhs.folderChoices == rhs.folderChoices
        }
    }

    var body: some View {
        PaperRowView(paper: paper)
            .contentShape(Rectangle())
            .onTapGesture {
                selectedPaperID = paper.id
            }
            .draggable(PaperDragItem(paperID: paper.id)) {
                PaperRowView(paper: paper)
                    .frame(width: 240, alignment: .leading)
                    .padding(.horizontal, 10)
            }
            .contextMenu {
                contextMenu
            }
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button {
            onToggleFavorite(paper)
        } label: {
            if paper.isFavorite {
                Label(String(localized: "Remove from Favorites", bundle: bundle), systemImage: "star.slash")
            } else {
                Label(String(localized: "Add to Favorites", bundle: bundle), systemImage: "star")
            }
        }

        Divider()

        Menu {
            ForEach(folderChoices, id: \.id) { folder in
                Toggle(folder.name, isOn: Binding(
                    get: { currentFolderID == folder.id },
                    set: { isOn in
                        if isOn {
                            onMove(paper.id, folder.id)
                        }
                    }
                ))
            }

            if folderChoices.isEmpty == false {
                Divider()
            }

            Button(String(localized: "New Folder…", bundle: bundle)) {
                onNewFolder(paper.id)
            }
        } label: {
            Label(String(localized: "Move to Folder", bundle: bundle), systemImage: "folder")
        }

        if currentFolderID != nil {
            Button {
                onMove(paper.id, nil)
            } label: {
                Label(String(localized: "Remove from Folder", bundle: bundle), systemImage: "folder.badge.minus")
            }
        }

        Divider()

        Button(role: .destructive) {
            onDelete(paper)
        } label: {
            Label(String(localized: "Delete Paper", bundle: bundle), systemImage: "trash")
        }
    }
}

private struct PaperRowView: View {
    @AppStorage("compactLibrary") private var compact = false
    var paper: Paper
    @Environment(\.pdfDisplayAppearance) private var displayAppearance
    @Environment(\.localizationBundle) private var bundle

    private var titleDesign: Font.Design {
        displayAppearance == .paper
            ? .serif
            : .default
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 2 : 4) {
            Text(paper.title)
                .font(.system(.headline, design: titleDesign).weight(.medium))
                .lineLimit(compact ? 1 : 2)
            HStack(spacing: 4) {
                if paper.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(.yellow)
                        .accessibilityLabel(Text("Favorite", bundle: bundle))
                }
                Text(paper.displayAuthors)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if !compact, let identifierText = paper.sidebarIdentifierText {
                Text(identifierText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, compact ? 1 : 4)
        .help(paper.title)
    }
}
