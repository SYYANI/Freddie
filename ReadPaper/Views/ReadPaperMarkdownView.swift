#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI
import SwiftStreamingMarkdown

enum ReadPaperMarkdownStyle {
    static let config: MarkdownRenderConfig = makeConfig()
    /// Smaller, muted text for notes shown in the reader's margin.
    static let compactConfig = makeConfig(bodySize: 12, textColor: .secondary)

    private static func makeConfig(
        bodySize: CGFloat = 14,
        textColor: Color = .primary
    ) -> MarkdownRenderConfig {
        let body = textFonts(size: bodySize)
        let paragraph = MarkdownRenderConfig.MarkdownTextStyle(
            textFonts: body,
            textColor: textColor
        )
        let blockQuote = MarkdownRenderConfig.MarkdownTextStyle(
            textFonts: body,
            textColor: .secondary
        )
        let heading = MarkdownRenderConfig.MarkdownHeadingTextStyle(
            h1Font: textFonts(size: bodySize + 4, weight: .semibold),
            h2Font: textFonts(size: bodySize + 2, weight: .semibold),
            h3Font: textFonts(size: bodySize + 1, weight: .semibold),
            h4Font: textFonts(size: bodySize, weight: .semibold),
            h5Font: textFonts(size: bodySize, weight: .semibold),
            h6Font: textFonts(size: bodySize, weight: .semibold),
            textColor: textColor
        )

        // The package sets inline code at 15 pt whatever the body size; in compact text that
        // towers over the words around it and spreads the lines apart.
        let defaultInline = MarkdownRenderConfig.default.inlineStyle
        let inline = MarkdownRenderConfig.MarkdownInlineTextStyle(
            boldTextColor: defaultInline.boldTextColor,
            linkTextFont: defaultInline.linkTextFont,
            linkTextColor: defaultInline.linkTextColor,
            linkUnderlineStyle: defaultInline.linkUnderlineStyle,
            codeTextFont: MDFont.monospacedSystemFont(ofSize: bodySize - 1, weight: .regular),
            codeTextColor: defaultInline.codeTextColor,
            codeBackgroundColor: defaultInline.codeBackgroundColor,
            codeUnderlineColor: defaultInline.codeUnderlineColor
        )

        // The package's `with…` builders drop the citation config, so everything goes
        // through the initializer.
        return MarkdownRenderConfig(
            shouldAnimateText: false,
            blockQuoteStyle: blockQuote,
            headingStyle: heading,
            orderedListStyle: paragraph,
            paragraphStyle: paragraph,
            inlineStyle: bodySize < 14 ? inline : defaultInline,
            citationConfig: citationChips,
            blockSpacing: bodySize < 14 ? 6 : 12
        )
    }

    /// Research Agent citations (`ResearchAgentCitationChips`): a small numbered chip in
    /// the quiet secondary fill, instead of the author and page label as link text.
    private static let citationChips = MarkdownRenderConfig.CitationConfig(
        coder: CitationCoder(
            citationMarker: ResearchAgentCitationChips.marker,
            citationMarkerQueryParam: ResearchAgentCitationChips.markerQueryItem,
            citationTextQueryParam: ResearchAgentCitationChips.numberQueryItem,
            citationA11yTextQueryParam: ResearchAgentCitationChips.labelQueryItem
        ),
        font: MDFont.monospacedDigitSystemFont(ofSize: ReadPaperFontSize.caption, weight: .medium),
        textColor: chipTextColor,
        backgroundColor: chipBackgroundColor
    )

    #if os(macOS)
    private static let chipTextColor = Color(nsColor: .secondaryLabelColor)
    private static let chipBackgroundColor = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.718, green: 0.749, blue: 0.851, alpha: 0.16)
            : NSColor(red: 0.36, green: 0.40, blue: 0.53, alpha: 0.11)
    })
    #else
    private static let chipTextColor = Color(uiColor: .secondaryLabel)
    private static let chipBackgroundColor = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.718, green: 0.749, blue: 0.851, alpha: 0.16)
            : UIColor(red: 0.36, green: 0.40, blue: 0.53, alpha: 0.11)
    })
    #endif

    private static func textFonts(
        size: CGFloat,
        weight: MDFont.Weight = .regular,
        boldWeight: MDFont.Weight = .semibold
    ) -> TextFonts {
        let normal = MDFont.systemFont(ofSize: size, weight: weight)
        let bold = MDFont.systemFont(ofSize: size, weight: boldWeight)
        return TextFonts(
            normal: normal,
            italic: italicFont(from: normal),
            bold: bold,
            boldItalic: italicFont(from: bold),
            preferredLetterSpacing: nil,
            preferredLineHeight: nil
        )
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

    var body: some View {
        let config = isCompact ? ReadPaperMarkdownStyle.compactConfig : ReadPaperMarkdownStyle.config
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
