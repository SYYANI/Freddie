import SwiftData
import XCTest
@testable import ReadPaper

final class ReadingStateStoreTests: XCTestCase {
    @MainActor
    func testUpsertStateCreatesSingleNormalizedReadingStatePerPaper() throws {
        let container = try makeContainer()
        let modelContext = ModelContext(container)
        let paperID = UUID()

        let olderState = ReadingState(
            paperID: paperID,
            attachmentID: UUID(),
            readerMode: .html,
            pageIndex: 1,
            scrollRatio: 0.15,
            modifiedAt: Date.distantPast
        )
        let newerState = ReadingState(
            paperID: paperID,
            attachmentID: UUID(),
            readerMode: .pdf,
            pageIndex: 3,
            scrollRatio: 0.35,
            modifiedAt: Date()
        )

        modelContext.insert(olderState)
        modelContext.insert(newerState)
        try modelContext.save()

        let attachmentID = UUID()
        try ReadingStateStore().upsertState(
            for: paperID,
            attachmentID: attachmentID,
            readerMode: .bilingualPDF,
            pageIndex: -7,
            scrollRatio: 1.234,
            in: modelContext
        )

        let states = try modelContext.fetch(FetchDescriptor<ReadingState>())
        XCTAssertEqual(states.count, 1)
        XCTAssertEqual(states.first?.paperID, paperID)
        XCTAssertEqual(states.first?.attachmentID, attachmentID)
        XCTAssertEqual(states.first?.readerMode, .bilingualPDF)
        XCTAssertEqual(states.first?.pageIndex, 0)
        XCTAssertEqual(states.first?.scrollRatio, 1)
    }

    @MainActor
    func testUpsertStateReusesKnownStatesAlreadyLoadedByReaderQuery() throws {
        let container = try makeContainer()
        let modelContext = ModelContext(container)
        let paperID = UUID()
        let existingState = ReadingState(
            paperID: paperID,
            readerMode: .pdf,
            pageIndex: 2
        )
        modelContext.insert(existingState)
        try modelContext.save()

        try ReadingStateStore().upsertState(
            for: paperID,
            attachmentID: nil,
            readerMode: .bilingualPDF,
            pageIndex: 7,
            scrollRatio: 0,
            knownStatesByDescendingModificationDate: [existingState],
            in: modelContext
        )

        let states = try modelContext.fetch(FetchDescriptor<ReadingState>())
        XCTAssertEqual(states.count, 1)
        XCTAssertTrue(states.first === existingState)
        XCTAssertEqual(existingState.readerMode, .bilingualPDF)
        XCTAssertEqual(existingState.pageIndex, 7)
    }

    /// Switching papers leaves an update unsaved (a save makes every @Query refetch), but a
    /// new state is saved at once so that a query lists it when the paper is opened again.
    @MainActor
    func testUpsertStateCanLeaveAnUpdateUnsavedButAlwaysSavesANewState() throws {
        let container = try makeContainer()
        let modelContext = ModelContext(container)
        let paperID = UUID()

        let inserted = try ReadingStateStore().upsertState(
            for: paperID,
            attachmentID: nil,
            readerMode: .pdf,
            pageIndex: 2,
            scrollRatio: 0,
            savesImmediately: false,
            in: modelContext
        )
        XCTAssertFalse(inserted)
        XCTAssertFalse(modelContext.hasChanges)

        let updated = try ReadingStateStore().upsertState(
            for: paperID,
            attachmentID: nil,
            readerMode: .pdf,
            pageIndex: 5,
            scrollRatio: 0,
            savesImmediately: false,
            in: modelContext
        )
        XCTAssertTrue(updated)
        XCTAssertTrue(modelContext.hasChanges)
        XCTAssertEqual(try ReadingStateStore().state(for: paperID, in: modelContext)?.pageIndex, 5)

        let unchanged = try ReadingStateStore().upsertState(
            for: paperID,
            attachmentID: nil,
            readerMode: .pdf,
            pageIndex: 5,
            scrollRatio: 0,
            savesImmediately: false,
            in: modelContext
        )
        XCTAssertFalse(unchanged)

        try modelContext.save()
        let freshContext = ModelContext(container)
        XCTAssertEqual(try ReadingStateStore().state(for: paperID, in: freshContext)?.pageIndex, 5)
    }

    func testResolvedReaderModeDefaultsToPDFWhenNoSavedStateExists() {
        let mode = ReadingStateStore.resolvedReaderMode(
            preferredMode: nil,
            hasHTML: true,
            hasPDF: true,
            hasTranslatedPDF: false
        )

        XCTAssertEqual(mode, .pdf)
    }

    func testResolvedReaderModeFallsBackWhenSavedModeIsUnavailable() {
        let missingTranslatedMode = ReadingStateStore.resolvedReaderMode(
            preferredMode: .bilingualPDF,
            hasHTML: true,
            hasPDF: true,
            hasTranslatedPDF: false
        )
        let missingHTMLMode = ReadingStateStore.resolvedReaderMode(
            preferredMode: .html,
            hasHTML: false,
            hasPDF: true,
            hasTranslatedPDF: false
        )

        XCTAssertEqual(missingTranslatedMode, .pdf)
        XCTAssertEqual(missingHTMLMode, .pdf)
    }

    @MainActor
    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            ReadingState.self
        ])
        return try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
    }
}
