import XCTest
#if os(iOS)
@testable import ReadPaperiPad
#else
@testable import ReadPaper
#endif

final class PaperSelectionStoreTests: XCTestCase {
    func testLaunchDestinationResolvesKnownValuesAndDefaultsToHome() {
        XCTAssertEqual(LaunchDestination.defaultValue, .home)
        XCTAssertEqual(LaunchDestination.userDefaultsKey, "ReadPaper.General.LaunchDestination")
        XCTAssertEqual(LaunchDestination.allCases, [.home, .lastOpenedPaper])
        XCTAssertEqual(LaunchDestination.home.id, "home")
        XCTAssertEqual(LaunchDestination.lastOpenedPaper.id, "lastOpenedPaper")

        XCTAssertEqual(LaunchDestination.resolve(rawValue: nil), .home)
        XCTAssertEqual(LaunchDestination.resolve(rawValue: ""), .home)
        XCTAssertEqual(LaunchDestination.resolve(rawValue: "unexpected"), .home)
        XCTAssertEqual(LaunchDestination.resolve(rawValue: "home"), .home)
        XCTAssertEqual(LaunchDestination.resolve(rawValue: "lastOpenedPaper"), .lastOpenedPaper)
    }

    func testInitialSelectionOpensHomeWhenConfiguredForHome() {
        let savedPaperID = UUID()
        let otherPaperID = UUID()

        let selection = PaperSelectionStore.initialSelection(
            launchDestination: .home,
            savedPaperID: savedPaperID,
            availablePaperIDs: [otherPaperID, savedPaperID]
        )

        XCTAssertNil(selection)
    }

    func testInitialSelectionRestoresLastOpenedPaperOrFallsBackWhenConfigured() {
        let firstPaperID = UUID()
        let savedPaperID = UUID()

        XCTAssertEqual(
            PaperSelectionStore.initialSelection(
                launchDestination: .lastOpenedPaper,
                savedPaperID: savedPaperID,
                availablePaperIDs: [firstPaperID, savedPaperID]
            ),
            savedPaperID
        )

        XCTAssertEqual(
            PaperSelectionStore.initialSelection(
                launchDestination: .lastOpenedPaper,
                savedPaperID: UUID(),
                availablePaperIDs: [firstPaperID]
            ),
            firstPaperID
        )

        XCTAssertNil(
            PaperSelectionStore.initialSelection(
                launchDestination: .lastOpenedPaper,
                savedPaperID: savedPaperID,
                availablePaperIDs: []
            )
        )
    }

    func testResolvedSelectionPrefersCurrentSelectionWhenStillAvailable() {
        let currentPaperID = UUID()
        let savedPaperID = UUID()
        let fallbackPaperID = UUID()

        let selection = PaperSelectionStore.resolvedSelection(
            currentPaperID: currentPaperID,
            savedPaperID: savedPaperID,
            availablePaperIDs: [fallbackPaperID, currentPaperID, savedPaperID]
        )

        XCTAssertEqual(selection, currentPaperID)
    }

    func testResolvedSelectionRestoresSavedPaperWhenCurrentSelectionIsMissing() {
        let savedPaperID = UUID()
        let fallbackPaperID = UUID()

        let selection = PaperSelectionStore.resolvedSelection(
            currentPaperID: nil,
            savedPaperID: savedPaperID,
            availablePaperIDs: [fallbackPaperID, savedPaperID]
        )

        XCTAssertEqual(selection, savedPaperID)
    }

    func testResolvedSelectionFallsBackToFirstAvailablePaperWhenNeeded() {
        let fallbackPaperID = UUID()

        let selection = PaperSelectionStore.resolvedSelection(
            currentPaperID: UUID(),
            savedPaperID: UUID(),
            availablePaperIDs: [fallbackPaperID]
        )

        XCTAssertEqual(selection, fallbackPaperID)
    }

    func testResolvedSelectionReturnsNilWhenNoPapersExist() {
        let selection = PaperSelectionStore.resolvedSelection(
            currentPaperID: UUID(),
            savedPaperID: UUID(),
            availablePaperIDs: []
        )

        XCTAssertNil(selection)
    }

    func testSavedSelectionFallsBackToTheSettingsFieldUntilOneIsSaved() throws {
        let suiteName = "ReadPaperTests.PaperSelection.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settingsPaperID = UUID()

        XCTAssertEqual(PaperSelectionStore.savedPaperID(in: defaults, settingsPaperID: settingsPaperID), settingsPaperID)

        let selectedPaperID = UUID()
        PaperSelectionStore.saveSelection(selectedPaperID, in: defaults)
        XCTAssertEqual(PaperSelectionStore.savedPaperID(in: defaults, settingsPaperID: settingsPaperID), selectedPaperID)

        PaperSelectionStore.saveSelection(nil, in: defaults)
        XCTAssertNil(PaperSelectionStore.savedPaperID(in: defaults, settingsPaperID: settingsPaperID))
    }

    /// Any write to the standard defaults updates every `@AppStorage` property in the
    /// window, so the selection, saved on every switch, has to go elsewhere.
    func testSelectionIsNotSavedInTheStandardDefaults() {
        XCTAssertFalse(PaperSelectionStore.windowStateDefaults === UserDefaults.standard)
    }
}
