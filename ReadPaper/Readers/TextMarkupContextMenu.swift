#if os(macOS)
import AppKit

/// Puts text markup at the top of a reader's context menu: highlight, underline and
/// strikethrough for the selection, and "Remove Annotation" over existing marks.
@MainActor
enum TextMarkupContextMenu {
    static let itemIdentifier = NSUserInterfaceItemIdentifier("ReadPaper.TextMarkup")

    /// PDFKit's zoom, page-layout and page-turning items. They are on the toolbar and in
    /// the View menu, and with a selection they pushed the markup far from the pointer.
    static let pdfViewLayoutActions: Set<String> = [
        "_setAutoSize:", "zoomIn:", "zoomOut:", "_setActualSize:",
        "_setSinglePage:", "_setSinglePageScrolling:", "_setDoublePage:", "_setDoublePageScrolling:",
        "goToNextPage:", "goToPreviousPage:", "goToFirstPage:", "goToLastPage:"
    ]

    /// WebKit's "Copy Link with Highlight": a saved page's link is a local file, and the
    /// item read like the reader's own highlight.
    static let webKitLinkHighlightIdentifiers: Set<String> = ["WKMenuItemIdentifierCopyLinkWithHighlight"]

    /// - Parameters:
    ///   - preset: The color new markup uses; nil offers no markup (no usable selection).
    ///   - remove: Removes the annotations under the pointer; nil when there are none.
    static func decorate(
        _ menu: NSMenu,
        preset: PDFAnnotationColorPreset?,
        removingActions: Set<String> = [],
        removingIdentifiers: Set<String> = [],
        apply: @escaping (PDFTextMarkupKind, PDFAnnotationColorPreset) -> Void,
        remove: (() -> Void)? = nil
    ) {
        guard preset != nil || remove != nil,
              menu.items.contains(where: { $0.identifier == itemIdentifier }) == false else {
            return
        }
        for item in menu.items.reversed() {
            if let action = item.action, removingActions.contains(NSStringFromSelector(action)) {
                menu.removeItem(item)
            } else if let identifier = item.identifier?.rawValue, removingIdentifiers.contains(identifier) {
                menu.removeItem(item)
            }
        }
        collapseSeparators(in: menu)

        let bundle = AppLocalization.currentBundle()
        var items: [NSMenuItem] = []
        if let preset {
            items.append(markupItem(String(localized: "Highlight", bundle: bundle), symbol: "highlighter", kind: .highlight, preset: preset, apply: apply))
            items.append(markupItem(String(localized: "Underline", bundle: bundle), symbol: "underline", kind: .underline, preset: preset, apply: apply))
            items.append(markupItem(String(localized: "Strikethrough", bundle: bundle), symbol: "strikethrough", kind: .strikeOut, preset: preset, apply: apply))

            let colors = NSMenu()
            for candidate in PDFAnnotationColorPreset.allCases {
                let item = ClosureMenuItem(title: colorName(candidate, bundle: bundle)) {
                    apply(.highlight, candidate)
                }
                item.image = swatch(candidate)
                item.state = candidate == preset ? .on : .off
                colors.addItem(item)
            }
            let colorsItem = NSMenuItem(
                title: String(localized: "Highlight With Color", bundle: bundle),
                action: nil,
                keyEquivalent: ""
            )
            colorsItem.identifier = itemIdentifier
            colorsItem.image = swatch(preset)
            colorsItem.submenu = colors
            items.append(colorsItem)
        }
        if let remove {
            let item = ClosureMenuItem(title: String(localized: "Remove Annotation", bundle: bundle), handler: remove)
            item.identifier = itemIdentifier
            item.image = NSImage(systemSymbolName: "eraser", accessibilityDescription: nil)
            items.append(item)
        }
        if menu.items.isEmpty == false {
            items.append(.separator())
        }
        for (index, item) in items.enumerated() {
            menu.insertItem(item, at: index)
        }
    }

    private static func markupItem(
        _ title: String,
        symbol: String,
        kind: PDFTextMarkupKind,
        preset: PDFAnnotationColorPreset,
        apply: @escaping (PDFTextMarkupKind, PDFAnnotationColorPreset) -> Void
    ) -> NSMenuItem {
        let item = ClosureMenuItem(title: title) { apply(kind, preset) }
        item.identifier = itemIdentifier
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [color(preset)]))
        return item
    }

    private static func color(_ preset: PDFAnnotationColorPreset) -> NSColor {
        preset.color(for: .underline).platformColor(inverted: false)
    }

    private static func colorName(_ preset: PDFAnnotationColorPreset, bundle: Bundle) -> String {
        switch preset {
        case .yellow: String(localized: "Yellow", bundle: bundle)
        case .green: String(localized: "Green", bundle: bundle)
        case .blue: String(localized: "Blue", bundle: bundle)
        case .red: String(localized: "Red", bundle: bundle)
        case .purple: String(localized: "Purple", bundle: bundle)
        }
    }

    private static func swatch(_ preset: PDFAnnotationColorPreset) -> NSImage {
        let fill = color(preset)
        return NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            fill.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
    }

    /// Removes leading, trailing and repeated separators left behind by removed items.
    private static func collapseSeparators(in menu: NSMenu) {
        var previousWasSeparator = true
        for item in menu.items {
            if item.isSeparatorItem {
                if previousWasSeparator { menu.removeItem(item) }
                previousWasSeparator = true
            } else {
                previousWasSeparator = false
            }
        }
        if let last = menu.items.last, last.isSeparatorItem {
            menu.removeItem(last)
        }
    }
}

private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(runHandler), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func runHandler() {
        handler()
    }
}
#endif
