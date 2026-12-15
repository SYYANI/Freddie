import SwiftData
import SwiftUI
import XCTest
@testable import ReadPaper

/// Sets up the local practice environment for real (uv, Python, Jupyter) in a temporary
/// Application Support folder, runs a plotting cell and renders the Practice pane.
/// Downloads Python and packages, so it only runs when asked:
/// `TEST_RUNNER_FREDDIE_PRACTICE_LIVE_LOCAL=1 [TEST_RUNNER_FREDDIE_PRACTICE_CAPTURE=/path.png] xcodebuild … test`.
@MainActor
final class PracticeLiveLocalTests: XCTestCase {
    func testLocalEnvironmentRunsCellsAndRendersPane() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["FREDDIE_PRACTICE_LIVE_LOCAL"] == "1" else {
            throw XCTSkip("Set FREDDIE_PRACTICE_LIVE_LOCAL=1 to install and run the local practice environment.")
        }
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("PracticeLive-\(UUID())")
        defer { try? FileManager.default.removeItem(at: support) }
        let defaults = UserDefaults(suiteName: "PracticeLiveLocal-\(UUID())")!
        let secrets = InMemoryPracticeSecrets()
        let fileStore = PaperFileStore(applicationSupportDirectory: support)
        let local = PracticeLocalJupyter(fileStore: fileStore, defaults: defaults)
        let store = try PracticeNotebookStore.standard(fileStore: fileStore)
        let center = PracticeCenter(
            store: store,
            defaults: defaults,
            account: PracticeGoogleAccount(defaults: defaults, secrets: secrets, openURL: { _ in }),
            localServer: local,
            secrets: secrets
        )

        let paper = Paper(title: "Deep Learning")
        center.open(paperID: paper.id, title: paper.title)
        _ = center.addCell(.markdown, source: "> Gradient descent moves against the gradient.\n\nA quick check.")
        let code = try XCTUnwrap(center.addCell(.code, source: """
        import os
        import numpy as np
        import matplotlib.pyplot as plt
        x = np.linspace(-2, 2, 50)
        plt.figure(figsize=(4, 2.4))
        plt.plot(x, x**2)
        plt.title("f(x) = x²")
        plt.show()
        print(os.path.basename(os.getcwd()))
        x.shape
        """))
        let failing = try XCTUnwrap(center.addCell(.code, source: "w = undefined_name + 1"))

        center.run(code)
        center.run(failing)
        let deadline = Date().addingTimeInterval(600)
        while center.isBusy || center.queuedCellIDs.count > 0, Date() < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertNil(center.errorMessage)
        XCTAssertEqual(center.connection, .connected)
        let cells = try XCTUnwrap(center.notebook?.cells)
        let outputs = try XCTUnwrap(cells.first { $0.id == code }?.outputs)
        XCTAssertTrue(outputs.contains { if case .display(let data, _, _) = $0.kind { data["image/png"] != nil } else { false } })
        XCTAssertTrue(outputs.contains { $0.plainText.contains(paper.id.uuidString) }, "The kernel runs in the book's folder")
        XCTAssertTrue(outputs.contains { $0.plainText == "(50,)" })
        XCTAssertTrue(cells.first { $0.id == failing }?.hasError == true)

        if let path = environment["FREDDIE_PRACTICE_CAPTURE"] {
            try capture(PracticePaneView(book: PracticeBook(id: paper.id, title: paper.title), center: center, onOpenCitation: { _, _ in }), to: URL(fileURLWithPath: path))
        }

        await center.disconnect()
        local.stop()
        center.saveNow(paper.id)
        let saved = try XCTUnwrap(store.load(paperID: paper.id))
        XCTAssertEqual(saved.cells.count, 3)
    }

    private func capture(_ view: some View, to url: URL) throws {
        let window = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 420, height: 760),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 420, height: 760))
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return }
        let create = unsafeBitCast(symbol, to: Create.self)
        guard let image = create(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0 | 1 << 3)?.takeRetainedValue() else { return }
        let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        try data?.write(to: url)
        window.close()
    }
}
