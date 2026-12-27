import AppKit
import PDFKit
import SwiftUI
import WebKit
import XCTest
@testable import ReadPaper

/// Resting the pointer on a passage anchor marks the passage in the reader without moving
/// it, and says where the passage is when it is off screen.
@MainActor
final class PassagePreviewTests: XCTestCase {
    private var root: URL!
    private let paperID = UUID()
    private let model = PassagePreviewModel.shared

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        PassagePreviewModel.shared.hide()
        try? FileManager.default.removeItem(at: root)
    }

    private func request(
        paperID: UUID? = nil,
        attachmentID: UUID?,
        pageIndex: Int? = nil,
        htmlSelector: String? = nil,
        quote: String
    ) -> PassagePreviewRequest {
        PassagePreviewRequest(
            paperID: paperID ?? self.paperID,
            attachmentID: attachmentID,
            pageIndex: pageIndex,
            htmlSelector: htmlSelector,
            quote: quote
        )
    }

    func testHTMLReaderMarksPassageInPlaceAndSaysWhereItIs() async throws {
        let attachmentID = UUID()
        let page = try writeHTML(paragraphs: 40)
        let harness = HTMLPreviewHarness(fileURL: page, paperID: paperID, attachmentID: attachmentID)
        let (window, webView) = try host(harness)
        defer { window.close() }
        try await waitForJavaScript(in: webView, "typeof window.__rpPreviewPassage === 'function'")
        try await Task.sleep(for: .milliseconds(200))

        model.show(request(attachmentID: attachmentID, htmlSelector: "rp-anchor:3", quote: "Paragraph 3 has a sentence"), after: .zero)
        try await waitForJavaScript(in: webView, "CSS.highlights.get('rp-passage-preview')?.size === 1")
        try await waitUntil { self.model.placement == .visible }
        let marked = try await webView.evaluateJavaScript(
            "Array.from(CSS.highlights.get('rp-passage-preview'))[0].toString()"
        ) as? String
        XCTAssertEqual(marked, "Paragraph 3 has a sentence")
        let scrollY = try await webView.evaluateJavaScript("window.scrollY") as? Double
        XCTAssertEqual(scrollY, 0, "Previewing does not scroll")

        model.show(request(attachmentID: attachmentID, htmlSelector: "rp-anchor:38", quote: "Paragraph 38 has a sentence"), after: .zero)
        try await waitUntil { self.model.placement == .below(page: nil) }

        model.hide()
        try await waitForJavaScript(in: webView, "CSS.highlights.get('rp-passage-preview')?.size === 0")
        XCTAssertNil(model.placement)

        // A passage in another attachment is not marked here; the notice says to click.
        model.show(request(attachmentID: UUID(), pageIndex: 43, quote: "Paragraph 3"), after: .zero)
        try await waitUntil { self.model.placement == .elsewhere(page: 44) }
        let size = try await webView.evaluateJavaScript("CSS.highlights.get('rp-passage-preview')?.size ?? 0") as? Int
        XCTAssertEqual(size, 0)
    }

    func testPDFReaderHighlightsPassageAndPointsToOtherPages() async throws {
        let attachmentID = UUID()
        let url = try writePDF(pageCount: 6, passages: [0: "A passage on the first page", 5: "A passage far away"])
        let (window, pdfView) = try hostPDF(PDFPreviewHarness(fileURL: url, paperID: paperID, attachmentID: attachmentID))
        defer { window.close() }
        try await waitUntil { pdfView.document != nil }
        try await Task.sleep(for: .milliseconds(200))
        let firstPage = try XCTUnwrap(pdfView.document?.page(at: 0))
        let lastPage = try XCTUnwrap(pdfView.document?.page(at: 5))

        model.show(request(attachmentID: attachmentID, pageIndex: 0, quote: "passage on the first page"), after: .zero)
        try await waitUntil { self.model.placement == .visible }
        XCTAssertEqual(previewHighlights(on: firstPage).count, 1)
        XCTAssertTrue(pdfView.currentPage === firstPage, "Previewing does not move the view")

        model.show(request(attachmentID: attachmentID, pageIndex: 5, quote: "passage far away"), after: .zero)
        try await waitUntil { self.model.placement == .below(page: 6) }
        XCTAssertTrue(previewHighlights(on: firstPage).isEmpty)
        XCTAssertEqual(previewHighlights(on: lastPage).count, 1)

        model.hide()
        XCTAssertTrue(previewHighlights(on: lastPage).isEmpty)

        model.show(request(paperID: UUID(), attachmentID: attachmentID, pageIndex: 0, quote: "passage"), after: .zero)
        try await waitUntil { self.model.placement == .elsewhere(page: 1) }
        XCTAssertTrue(previewHighlights(on: firstPage).isEmpty)
    }

    // MARK: - Helpers

    private func previewHighlights(on page: PDFPage) -> [PDFAnnotation] {
        page.annotations.filter { $0.type == "Highlight" }
    }

    private func host<Content: View>(_ content: Content) throws -> (NSWindow, WKWebView) {
        let window = makeWindow(content)
        return (window, try XCTUnwrap(find(WKWebView.self, in: try XCTUnwrap(window.contentView))))
    }

    private func hostPDF<Content: View>(_ content: Content) throws -> (NSWindow, PDFView) {
        let window = makeWindow(content)
        return (window, try XCTUnwrap(find(PDFView.self, in: try XCTUnwrap(window.contentView))))
    }

    private func makeWindow<Content: View>(_ content: Content) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: content.frame(width: 600, height: 500))
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private func find<View: NSView>(_ type: View.Type, in view: NSView) -> View? {
        if let match = view as? View { return match }
        for subview in view.subviews {
            if let match = find(type, in: subview) { return match }
        }
        return nil
    }

    private func writeHTML(paragraphs: Int) throws -> URL {
        let body = (0..<paragraphs)
            .map { "<p>Paragraph \($0) has a sentence, and this is the end of paragraph \($0).</p>" }
            .joined()
        let url = root.appendingPathComponent("paper.html")
        try "<!doctype html><html><head><meta charset=\"UTF-8\"></head><body>\(body)</body></html>"
            .write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func writePDF(pageCount: Int, passages: [Int: String]) throws -> URL {
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 400, height: 600)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        for pageIndex in 0..<pageCount {
            context.beginPDFPage(nil)
            var lines = [("Page \(pageIndex + 1) heading", CGFloat(540))]
            if let passage = passages[pageIndex] { lines.append((passage, 300)) }
            for (line, y) in lines {
                let text = NSAttributedString(string: line, attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black])
                context.textPosition = CGPoint(x: 40, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(text as CFAttributedString), context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        let url = root.appendingPathComponent("paper.pdf")
        try (data as Data).write(to: url)
        return url
    }

    private func waitForJavaScript(in webView: WKWebView, _ condition: String) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if (try? await webView.evaluateJavaScript("Boolean(\(condition))")) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out waiting for: \(condition)")
    }

    private func waitUntil(timeout: Duration = .seconds(5), _ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while condition() == false {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

private struct HTMLPreviewHarness: View {
    let fileURL: URL
    let paperID: UUID
    let attachmentID: UUID
    @State private var scrollRatio = 0.0

    var body: some View {
        HTMLReaderView(
            fileURL: fileURL,
            attachmentID: attachmentID,
            paperID: paperID,
            displayMode: .original,
            reloadToken: 0,
            initialScrollRatio: 0,
            scrollRatio: $scrollRatio,
            segmentUpdate: nil
        )
    }
}

private struct PDFPreviewHarness: View {
    let fileURL: URL
    let paperID: UUID
    let attachmentID: UUID
    @State private var pageIndex = 0

    var body: some View {
        PDFReaderView(
            fileURL: fileURL,
            paperID: paperID,
            attachmentID: attachmentID,
            pageIndex: $pageIndex
        )
    }
}
