import AppKit
import SwiftUI

/// Python syntax colors for practice cells. Applied to the whole cell on every edit:
/// cells are short, so this stays well under a millisecond.
enum PracticeSyntaxHighlighter {
    private static let keywords = [
        "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class",
        "continue", "def", "del", "elif", "else", "except", "finally", "for", "from", "global",
        "if", "import", "in", "is", "lambda", "nonlocal", "not", "or", "pass", "raise",
        "return", "try", "while", "with", "yield", "match", "case",
    ]
    private static let builtins = [
        "print", "len", "range", "enumerate", "zip", "map", "filter", "sum", "min", "max",
        "abs", "round", "list", "dict", "set", "tuple", "int", "float", "str", "bool",
        "isinstance", "sorted", "reversed", "any", "all", "open", "type", "super", "self",
    ]

    private static let keywordPattern = try! NSRegularExpression(
        pattern: "\\b(" + keywords.joined(separator: "|") + ")\\b"
    )
    private static let builtinPattern = try! NSRegularExpression(
        pattern: "\\b(" + builtins.joined(separator: "|") + ")\\b"
    )
    private static let numberPattern = try! NSRegularExpression(
        pattern: "\\b(0[xob][0-9a-fA-F_]+|\\d[\\d_]*(\\.\\d*)?([eE][+-]?\\d+)?j?)\\b"
    )
    private static let decoratorPattern = try! NSRegularExpression(pattern: "^\\s*@[\\w.]+", options: .anchorsMatchLines)
    private static let magicPattern = try! NSRegularExpression(pattern: "^\\s*[%!].*$", options: .anchorsMatchLines)
    /// Strings and comments in one pass so a `#` inside a string is not a comment.
    private static let stringOrComment = try! NSRegularExpression(
        pattern: "(\"\"\"[\\s\\S]*?(\"\"\"|$(?![\\s\\S]))|'''[\\s\\S]*?('''|$(?![\\s\\S]))|[rbfuRBFU]{0,2}\"(\\\\.|[^\"\\\\\\n])*\"?|[rbfuRBFU]{0,2}'(\\\\.|[^'\\\\\\n])*'?|#[^\\n]*)"
    )

    static func highlight(_ storage: NSTextStorage, font: NSFont) {
        let text = storage.string
        let full = NSRange(location: 0, length: (text as NSString).length)
        storage.beginEditing()
        storage.setAttributes([.font: font, .foregroundColor: NSColor.labelColor], range: full)
        applyHangingIndents(storage, font: font)
        for (pattern, color) in [
            (keywordPattern, NSColor.systemPink),
            (builtinPattern, NSColor.systemTeal),
            (numberPattern, NSColor.systemOrange),
            (decoratorPattern, NSColor.systemPurple),
            (magicPattern, NSColor.systemPurple),
        ] {
            for match in pattern.matches(in: text, range: full) {
                storage.addAttribute(.foregroundColor, value: color, range: match.range)
            }
        }
        for match in stringOrComment.matches(in: text, range: full) {
            let isComment = (text as NSString).substring(with: match.range).hasPrefix("#")
            storage.addAttribute(
                .foregroundColor,
                value: isComment ? NSColor.secondaryLabelColor : NSColor.systemRed,
                range: match.range
            )
        }
        storage.endEditing()
    }

    /// A wrapped line continues under its own indentation plus one level, so a long
    /// line never looks like a new statement at the left margin.
    static func applyHangingIndents(_ storage: NSTextStorage, font: NSFont) {
        let text = storage.string as NSString
        let space = (" " as NSString).size(withAttributes: [.font: font]).width
        var location = 0
        while location < text.length {
            let lineRange = text.lineRange(for: NSRange(location: location, length: 0))
            var leading = 0
            while leading < lineRange.length, text.character(at: lineRange.location + leading) == 32 {
                leading += 1
            }
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byWordWrapping
            style.headIndent = CGFloat(leading + 4) * space
            style.lineSpacing = 1.5
            storage.addAttribute(.paragraphStyle, value: style, range: lineRange)
            location = NSMaxRange(lineRange)
        }
    }
}

final class PracticeCodeTextView: NSTextView {
    var onRun: (() -> Void)?
    var onRunAndAdvance: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var highlightsPython = true

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocusChange?(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocusChange?(false) }
        return resigned
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 36 || event.keyCode == 76 {
            if modifiers == .shift {
                onRunAndAdvance?()
                return
            }
            if modifiers == .command {
                onRun?()
                return
            }
        }
        super.keyDown(with: event)
    }

    override func insertTab(_ sender: Any?) {
        guard highlightsPython else { return super.insertTab(sender) }
        insertText("    ", replacementRange: selectedRange())
    }

    override func insertNewline(_ sender: Any?) {
        guard highlightsPython else { return super.insertNewline(sender) }
        let text = string as NSString
        let location = selectedRange().location
        let lineRange = text.lineRange(for: NSRange(location: min(location, text.length), length: 0))
        let line = text.substring(with: NSRange(location: lineRange.location, length: location - lineRange.location))
        var indent = String(line.prefix { $0 == " " || $0 == "\t" })
        if line.trimmingCharacters(in: .whitespaces).hasSuffix(":") {
            indent += "    "
        }
        insertText("\n" + indent, replacementRange: selectedRange())
    }

    /// Backspace in leading spaces removes one indent level.
    override func deleteBackward(_ sender: Any?) {
        let range = selectedRange()
        guard highlightsPython, range.length == 0, range.location >= 4 else { return super.deleteBackward(sender) }
        let text = string as NSString
        let lineStart = text.lineRange(for: NSRange(location: range.location, length: 0)).location
        let before = text.substring(with: NSRange(location: lineStart, length: range.location - lineStart))
        if !before.isEmpty, before.allSatisfy({ $0 == " " }), before.count % 4 == 0 {
            insertText("", replacementRange: NSRange(location: range.location - 4, length: 4))
            return
        }
        super.deleteBackward(sender)
    }
}

/// A growing code editor for one cell: monospaced, no smart quotes or autocorrect.
struct PracticeCodeEditor: NSViewRepresentable {
    @Binding var text: String
    var isEditable = true
    var highlightsPython = true
    var focusToken: Int = 0
    var onRun: () -> Void = {}
    var onRunAndAdvance: () -> Void = {}
    var onFocusChange: (Bool) -> Void = { _ in }

    static let font = NSFont.monospacedSystemFont(ofSize: ReadPaperFontSize.caption, weight: .regular)
    static let proseFont = NSFont.systemFont(ofSize: ReadPaperFontSize.footnote)

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> PracticeCodeTextView {
        let view = PracticeCodeTextView()
        view.delegate = context.coordinator
        view.font = Self.font
        view.drawsBackground = false
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.smartInsertDeleteEnabled = false
        if #available(macOS 15.0, *) {
            view.writingToolsBehavior = .none
        }
        view.textContainerInset = NSSize(width: 0, height: 2)
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        // Nothing may draw outside the size SwiftUI laid out.
        view.clipsToBounds = true
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        configure(view)
        view.string = text
        highlight(view)
        return view
    }

    func updateNSView(_ view: PracticeCodeTextView, context: Context) {
        context.coordinator.parent = self
        configure(view)
        if view.string != text, !context.coordinator.isEditing {
            view.string = text
            highlight(view)
            view.invalidateIntrinsicContentSize()
        }
        if focusToken != context.coordinator.lastFocusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                view.window?.makeFirstResponder(view)
            }
        }
    }

    /// Measures with a separate text system: changing the view's own container here
    /// would leave it at whatever width SwiftUI proposed last, cutting lines off.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: PracticeCodeTextView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? max(view.bounds.width, 200)
        let font = highlightsPython ? Self.font : Self.proseFont
        let height = Self.height(of: view.textStorage ?? NSTextStorage(), width: width, font: font)
        return CGSize(width: width, height: height + view.textContainerInset.height * 2)
    }

    static func height(of text: NSAttributedString, width: CGFloat, font: NSFont) -> CGFloat {
        let storage = NSTextStorage(attributedString: text)
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        let layoutManager = NSLayoutManager()
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        let used = layoutManager.usedRect(for: container).height
        return ceil(max(used, layoutManager.defaultLineHeight(for: font)))
    }

    private func configure(_ view: PracticeCodeTextView) {
        view.isEditable = isEditable
        view.isSelectable = true
        view.highlightsPython = highlightsPython
        view.onRun = onRun
        view.onRunAndAdvance = onRunAndAdvance
        view.onFocusChange = onFocusChange
    }

    private func highlight(_ view: PracticeCodeTextView) {
        guard let storage = view.textStorage else { return }
        if highlightsPython {
            PracticeSyntaxHighlighter.highlight(storage, font: Self.font)
        } else {
            let range = NSRange(location: 0, length: storage.length)
            storage.setAttributes([.font: Self.proseFont, .foregroundColor: NSColor.labelColor], range: range)
        }
        view.typingAttributes = [
            .font: highlightsPython ? Self.font : Self.proseFont,
            .foregroundColor: NSColor.labelColor,
        ]
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PracticeCodeEditor
        var isEditing = false
        var lastFocusToken = 0

        init(_ parent: PracticeCodeEditor) {
            self.parent = parent
            lastFocusToken = parent.focusToken
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? PracticeCodeTextView else { return }
            // Do not recolor while an input method is composing.
            if !view.hasMarkedText() {
                let selection = view.selectedRanges
                parent.highlight(view)
                view.selectedRanges = selection
            }
            isEditing = true
            parent.text = view.string
            isEditing = false
            view.invalidateIntrinsicContentSize()
        }
    }
}
