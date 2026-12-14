import AppKit
import WebKit
import XCTest
@testable import ReadPaper

final class HTMLAnnotationStoreTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("HTMLAnnotationStoreTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    func testRecordsRoundTripAndNewerFilesAreRefused() throws {
        let store = HTMLAnnotationStore(fileStore: PaperFileStore(applicationSupportDirectory: directory))
        let paperID = UUID()
        let attachmentID = UUID()
        XCTAssertEqual(try store.load(paperID: paperID, attachmentID: attachmentID), [])

        let record = HTMLAnnotationRecord(
            kind: .underline,
            color: .blue,
            anchor: HTMLAnnotationAnchor(selector: "rp-anchor:2/0", quote: "the model", prefix: "Later ", suffix: " converges"),
            createdAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        try store.save([record], paperID: paperID, attachmentID: attachmentID)
        XCTAssertEqual(try store.load(paperID: paperID, attachmentID: attachmentID), [record])

        let url = try PaperFileStore(applicationSupportDirectory: directory).notesDirectory(for: paperID)
            .appendingPathComponent(HTMLAnnotationStore.fileName(attachmentID))
        XCTAssertEqual(HTMLAnnotationStore.sidecar(at: url)?.annotations, [record])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["version"] = HTMLAnnotationSidecar.currentVersion + 1
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        XCTAssertThrowsError(try store.load(paperID: paperID, attachmentID: attachmentID))
        XCTAssertNil(HTMLAnnotationStore.sidecar(at: url))
    }

    func testWebPageHighlightsBecomeLearningEvents() {
        let paperID = UUID()
        let attachmentID = UUID()
        let record = HTMLAnnotationRecord(
            kind: .highlight,
            color: .yellow,
            anchor: HTMLAnnotationAnchor(selector: "rp-anchor:1", quote: "attention  is all", prefix: "", suffix: "")
        )
        var sources = LearningEventSources()
        sources.htmlAnnotations = [.init(attachmentID: attachmentID, record: record)]
        let events = LearningEventCollector.events(paperID: paperID, sources: sources)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.kind, .highlight)
        XCTAssertEqual(events.first?.quote, "attention is all")
        XCTAssertEqual(events.first?.htmlSelector, "rp-anchor:1")
        XCTAssertEqual(events.first?.attachmentID, attachmentID)
        XCTAssertEqual(events.first?.subject, "html-annotation/\(record.id.uuidString)")
    }
}

@MainActor
final class HTMLAnnotationPageTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("HTMLAnnotationPageTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let page = """
    <!doctype html><html><head><meta charset="UTF-8"></head><body>
    <h1>Title</h1>
    <p id="first">Early on the model is unstable. Later the model converges quickly.</p>
    <p class="rp-translation-block" data-rp-translation="true">早期模型不稳定。</p>
    <p id="second">A second <em>paragraph</em> follows.</p>
    </body></html>
    """

    private func load(_ coordinator: HTMLReaderView.Coordinator) async throws -> HTMLReaderWebView {
        let fileURL = directory.appendingPathComponent("paper.html")
        try page.write(to: fileURL, atomically: true, encoding: .utf8)
        let configuration = HTMLReaderView.makeConfiguration(coordinator: coordinator)
        configuration.websiteDataStore = .nonPersistent()
        let webView = HTMLReaderWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        let loaded = expectation(description: "Reader page loaded")
        let observer = AnnotationPageNavigationObserver(loaded: loaded)
        webView.navigationDelegate = observer
        webView.loadFileURL(fileURL, allowingReadAccessTo: directory)
        await fulfillment(of: [loaded], timeout: 15)
        withExtendedLifetime(observer) {}
        coordinator.webView(webView, didFinish: nil)
        coordinator.attachContextMenu(to: webView)
        return webView
    }

    private func select(_ script: String, in webView: WKWebView) async throws {
        _ = try await webView.evaluateJavaScript("""
        (() => {
            const range = document.createRange();
            \(script)
            const selection = window.getSelection();
            selection.removeAllRanges();
            selection.addRange(range);
            return true;
        })()
        """)
    }

    private func paintedText(_ name: String, in webView: WKWebView) async throws -> [String] {
        let json = try await webView.evaluateJavaScript("""
        JSON.stringify(Array.from(CSS.highlights.get('\(name)') || []).map(range => range.toString()))
        """) as? String
        return try JSONDecoder().decode([String].self, from: Data(XCTUnwrap(json).utf8))
    }

    func testRepeatedPhraseAndCrossParagraphSelectionsAnchorAndRepaint() async throws {
        let coordinator = HTMLReaderView.Coordinator(scrollRatio: .constant(0), onNoteSelectionChanged: { _ in }, onSelectionAssistantDismissed: nil)
        let webView = try await load(coordinator)

        // The second "the model" in the paragraph.
        try await select("""
            const text = document.getElementById('first').firstChild;
            const start = text.nodeValue.lastIndexOf('the model');
            range.setStart(text, start);
            range.setEnd(text, start + 'the model'.length);
        """, in: webView)
        let json = try await webView.evaluateJavaScript("JSON.stringify(window.__rpAnnotationAnchorForSelection())") as? String
        let anchor = try JSONDecoder().decode(HTMLAnnotationAnchor.self, from: Data(XCTUnwrap(json).utf8))
        XCTAssertEqual(anchor.selector, "rp-anchor:1")
        XCTAssertEqual(anchor.quote, "the model")
        XCTAssertEqual(anchor.prefix, String("Early on the model is unstable. Later ".suffix(HTMLAnnotationRecord.affixLength)))

        // From the first paragraph across the translation into the next one.
        try await select("""
            range.setStart(document.getElementById('first').firstChild, 'Early on the model is unstable. Later the model '.length);
            range.setEnd(document.querySelector('#second em').firstChild, 4);
        """, in: webView)
        let crossJSON = try await webView.evaluateJavaScript("JSON.stringify(window.__rpAnnotationAnchorForSelection())") as? String
        let cross = try JSONDecoder().decode(HTMLAnnotationAnchor.self, from: Data(XCTUnwrap(crossJSON).utf8))
        XCTAssertEqual(cross.quote, "converges quickly. A second para")

        // Selections inside a translation are not annotated.
        try await select("range.selectNodeContents(document.querySelector('.rp-translation-block'));", in: webView)
        let translated = try await webView.evaluateJavaScript("JSON.stringify(window.__rpAnnotationAnchorForSelection())") as? String
        XCTAssertEqual(translated, "null")

        let entries: [[String: String]] = [
            ["id": UUID().uuidString, "kind": "highlight", "color": "green", "htmlSelector": anchor.selector,
             "quote": anchor.quote, "prefix": anchor.prefix, "suffix": anchor.suffix],
            ["id": UUID().uuidString, "kind": "underline", "color": "red", "htmlSelector": cross.selector,
             "quote": cross.quote, "prefix": cross.prefix, "suffix": cross.suffix],
        ]
        let entriesJSON = String(data: try JSONSerialization.data(withJSONObject: entries), encoding: .utf8)!
        let count = try await webView.evaluateJavaScript("window.__rpSetAnnotations(\(entriesJSON))") as? Int
        XCTAssertEqual(count, 2)
        let green = try await paintedText("rp-annotation-highlight-green", in: webView)
        XCTAssertEqual(green, ["the model"])
        let greenStart = try await webView.evaluateJavaScript("""
        Array.from(CSS.highlights.get('rp-annotation-highlight-green'))[0].startOffset
        """) as? Int
        XCTAssertEqual(greenStart, "Early on the model is unstable. Later ".count)
        // One range per text node; the translation between the paragraphs is not painted.
        let red = try await paintedText("rp-annotation-underline-red", in: webView)
        XCTAssertEqual(red.joined().filter { !$0.isWhitespace }, "convergesquickly.Asecondpara")
        XCTAssertFalse(red.joined().contains("早期"))

        // Clearing keeps the registered highlights and empties them.
        _ = try await webView.evaluateJavaScript("window.__rpSetAnnotations([])")
        let cleared = try await paintedText("rp-annotation-highlight-green", in: webView)
        XCTAssertEqual(cleared, [])
    }

    func testContextMenuHighlightsTheSelectionAndRemovesIt() async throws {
        let store = HTMLAnnotationStore(fileStore: PaperFileStore(applicationSupportDirectory: directory))
        let paperID = UUID()
        let attachmentID = UUID()
        let coordinator = HTMLReaderView.Coordinator(scrollRatio: .constant(0), onNoteSelectionChanged: { _ in }, onSelectionAssistantDismissed: nil)
        coordinator.annotationStore = store
        coordinator.attachmentID = attachmentID
        coordinator.loadAnnotationsIfNeeded(paperID: paperID)
        let webView = try await load(coordinator)

        try await select("range.selectNodeContents(document.querySelector('#second em'));", in: webView)
        let markup = try await openMenu(in: webView, at: "#second em")
        XCTAssertEqual(markup.items.prefix(3).map(\.title), [
            String(localized: "Highlight", bundle: AppLocalization.currentBundle()),
            String(localized: "Underline", bundle: AppLocalization.currentBundle()),
            String(localized: "Strikethrough", bundle: AppLocalization.currentBundle()),
        ])
        let underline = markup.items[1]
        _ = (underline.target as? NSObject)?.perform(underline.action)

        let deadline = Date().addingTimeInterval(5)
        while coordinator.annotations.isEmpty, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let saved = try store.load(paperID: paperID, attachmentID: attachmentID)
        XCTAssertEqual(saved.map(\.quote), ["paragraph"])
        XCTAssertEqual(saved.first?.kind, .underline)
        XCTAssertEqual(saved.first?.htmlSelector, "rp-anchor:2/0")
        let painted = try await paintedText("rp-annotation-underline-yellow", in: webView)
        XCTAssertEqual(painted, ["paragraph"])
        let selection = try await webView.evaluateJavaScript("window.getSelection().toString()") as? String
        XCTAssertEqual(selection, "")

        // Over the mark without a selection: only removal is offered.
        let removal = try await openMenu(in: webView, at: "#second em", hasSelection: false)
        let remove = try XCTUnwrap(removal.items.first)
        XCTAssertEqual(remove.title, String(localized: "Remove Annotation", bundle: AppLocalization.currentBundle()))
        XCTAssertFalse(removal.items.contains { $0.title == String(localized: "Highlight", bundle: AppLocalization.currentBundle()) })
        _ = (remove.target as? NSObject)?.perform(remove.action)
        XCTAssertEqual(try store.load(paperID: paperID, attachmentID: attachmentID), [])
        let afterRemoval = try await paintedText("rp-annotation-underline-yellow", in: webView)
        XCTAssertEqual(afterRemoval, [])
    }

    /// Fires the page's `contextmenu` listener at the element, waits for its message, then
    /// lets the web view decorate a menu shaped like WebKit's.
    private func openMenu(in webView: HTMLReaderWebView, at selector: String, hasSelection: Bool = true) async throws -> NSMenu {
        _ = try await webView.evaluateJavaScript("""
        (() => {
            const rect = document.querySelector('\(selector)').getBoundingClientRect();
            document.querySelector('\(selector)').dispatchEvent(new MouseEvent('contextmenu', {
                bubbles: true, cancelable: true, clientX: rect.left + 2, clientY: rect.top + rect.height / 2
            }));
            return true;
        })()
        """)
        // Let the script message arrive, as it does before WebKit's menu.
        try await Task.sleep(for: .milliseconds(100))
        let menu = NSMenu()
        if hasSelection {
            let copy = NSMenuItem(title: "Copy", action: NSSelectorFromString("copy:"), keyEquivalent: "")
            copy.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierCopy")
            menu.addItem(copy)
        } else {
            menu.addItem(NSMenuItem(title: "Reload", action: NSSelectorFromString("reload:"), keyEquivalent: ""))
        }
        webView.onWillOpenMenu?(menu)
        return menu
    }
}

private final class AnnotationPageNavigationObserver: NSObject, WKNavigationDelegate {
    let loaded: XCTestExpectation

    init(loaded: XCTestExpectation) {
        self.loaded = loaded
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded.fulfill()
    }
}
