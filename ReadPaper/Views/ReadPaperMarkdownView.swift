#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI
import SwiftStreamingMarkdown

enum ReadPaperMarkdownStyle {
    static let config: MarkdownRenderConfig = makeConfig(design: .default)
    private static let compactConfig = makeConfig(design: .default, bodySize: 12, textColor: .secondary)
    private static let compactPaperConfig = makeConfig(design: .serif, bodySize: 12, textColor: .secondary)

    static func config(for displayAppearance: PDFDisplayAppearance) -> MarkdownRenderConfig {
        displayAppearance == .paper ? makeConfig(design: .serif) : config
    }

    /// Smaller, muted text for notes shown in the reader's margin.
    static func compactConfig(for displayAppearance: PDFDisplayAppearance) -> MarkdownRenderConfig {
        displayAppearance == .paper ? compactPaperConfig : compactConfig
    }

    private static func makeConfig(
        design: Font.Design,
        bodySize: CGFloat = 14,
        textColor: Color = .primary
    ) -> MarkdownRenderConfig {
        let body = textFonts(size: bodySize, design: design)
        let paragraph = MarkdownRenderConfig.MarkdownTextStyle(
            textFonts: body,
            textColor: textColor
        )
        let blockQuote = MarkdownRenderConfig.MarkdownTextStyle(
            textFonts: body,
            textColor: .secondary
        )
        let heading = MarkdownRenderConfig.MarkdownHeadingTextStyle(
            h1Font: textFonts(size: bodySize + 4, weight: .semibold, design: design),
            h2Font: textFonts(size: bodySize + 2, weight: .semibold, design: design),
            h3Font: textFonts(size: bodySize + 1, weight: .semibold, design: design),
            h4Font: textFonts(size: bodySize, weight: .semibold, design: design),
            h5Font: textFonts(size: bodySize, weight: .semibold, design: design),
            h6Font: textFonts(size: bodySize, weight: .semibold, design: design),
            textColor: textColor
        )

        return MarkdownRenderConfig.default
            .withShouldAnimateText(value: false)
            .withBlockQuoteStyle(value: blockQuote)
            .withHeadingStyle(value: heading)
            .withOrderedListStyle(value: paragraph)
            .withParagraphStyle(value: paragraph)
            .withBlockSpacing(value: bodySize < 14 ? 6 : 12)
    }

    private static func textFonts(
        size: CGFloat,
        weight: MDFont.Weight = .regular,
        boldWeight: MDFont.Weight = .semibold,
        design: Font.Design = .default
    ) -> TextFonts {
        let normal = makeFont(size: size, weight: weight, design: design)
        let bold = makeFont(size: size, weight: boldWeight, design: design)
        return TextFonts(
            normal: normal,
            italic: italicFont(from: normal),
            bold: bold,
            boldItalic: italicFont(from: bold),
            preferredLetterSpacing: nil,
            preferredLineHeight: nil
        )
    }

    private static func makeFont(
        size: CGFloat,
        weight: MDFont.Weight,
        design: Font.Design
    ) -> MDFont {
        guard design == .serif,
              let paperFont = MDFont(name: "New York", size: size) else {
            return MDFont.systemFont(ofSize: size, weight: weight)
        }

        guard weight != .regular else {
            return paperFont
        }
        #if os(macOS)
        let descriptor = paperFont.fontDescriptor.withSymbolicTraits(.bold)
        return MDFont(descriptor: descriptor, size: size) ?? paperFont
        #else
        let descriptor = paperFont.fontDescriptor.withSymbolicTraits(.traitBold) ?? paperFont.fontDescriptor
        return MDFont(descriptor: descriptor, size: size)
        #endif
    }

    private static func italicFont(from font: MDFont) -> MDFont? {
        #if os(macOS)
        let descriptor = font.fontDescriptor.withSymbolicTraits(.italic)
        return MDFont(descriptor: descriptor, size: font.pointSize)
        #else
        guard let descriptor = font.fontDescriptor.withSymbolicTraits(.traitItalic) else { return font }
        return MDFont(descriptor: descriptor, size: font.pointSize)
        #endif
    }
}

struct ReadPaperMarkdownView: View {
    let markdown: String
    var isCompact = false
    /// Extra items in the menu for selected text, reported to `listener`.
    var textContextMenu: TextContextMenu? = nil
    var listener: MarkdownListener? = nil
    @Environment(\.pdfDisplayAppearance) private var displayAppearance

    var body: some View {
        let config = isCompact
            ? ReadPaperMarkdownStyle.compactConfig(for: displayAppearance)
            : ReadPaperMarkdownStyle.config(for: displayAppearance)
        MarkdownView(
            text: markdown,
            config: textContextMenu.map { config.withTextContextMenu(value: $0) } ?? config,
            listener: listener
        )
    }
}

/// Reports the selected-text menu items of a `ReadPaperMarkdownView` to one handler.
final class ReadPaperMarkdownMenuListener: MarkdownListener, @unchecked Sendable {
    private let onItem: @MainActor @Sendable (_ id: String, _ selectedText: String) -> Void

    init(onItem: @escaping @MainActor @Sendable (_ id: String, _ selectedText: String) -> Void) {
        self.onItem = onItem
    }

    func onContextMenuTap(id: String, selectedContent: String) async {
        let onItem = onItem
        await MainActor.run {
            onItem(id, selectedContent)
        }
    }

    func onRender(markdown: RenderableDocument) async {}
    func onTableCopyTap(content: String) async {}
    func onTableDownloadTap(content: String) async {}
    func onContextMenuAppear(id: String, selectedContent: String) async {}
    func onImageTap(image: MarkdownImage) async {}
}
