import SwiftUI

/// Hover for a tooltip, or activate to keep the explanation open, including on touch devices.
struct ReadPaperInfoButton: View {
    @Environment(\.localizationBundle) private var bundle
    @State private var isPresented = false

    let title: String
    let message: String

    init(_ title: String, message: String) {
        self.title = title
        self.message = message
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "info.circle")
                #if os(macOS)
                .frame(width: 20, height: 20)
                #else
                .frame(width: 44, height: 44)
                #endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(message)
        .accessibilityLabel(AppLocalization.format("About %@", bundle: bundle, title))
        .popover(isPresented: $isPresented) {
            Text(message)
                .font(.callout)
                .textSelection(.enabled)
                .padding(16)
                .frame(idealWidth: 300, maxWidth: 340, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// A row label with its info button, for `LabeledContent` and section headers. Keeping the
/// button out of the control's own label leaves it reachable by VoiceOver and next to the text.
struct ReadPaperInfoLabel: View {
    let title: String
    let message: String

    init(_ title: String, message: String) {
        self.title = title
        self.message = message
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
            ReadPaperInfoButton(title, message: message)
        }
    }
}

/// Corner radii for the app's own surfaces. Glyph-scale shapes (keycaps, progress ticks,
/// icon drawings) keep their own small radii; everything a reader sees as a surface uses one
/// of these, or a capsule.
enum ReadPaperRadius {
    /// Reader labels, chips, compact highlights in lists.
    static let small: CGFloat = 6
    /// Text fields and compact cards (notes, sidenotes, card-hand cards).
    static let control: CGFloat = 8
    /// Cards, list panels, row selection, bubbles, and the Home entry bar and cards.
    static let card: CGFloat = 10
    /// Panels and larger cards (outline panel, chat bubbles).
    static let panel: CGFloat = 14
    /// Large floating cards over the document (drop target, selection assistant).
    static let large: CGFloat = 22
}

/// Point sizes for the app's own text and glyphs, when a system text style (`.callout`,
/// `.caption`…) does not fit. Pick the nearest step instead of a half point, so the scale
/// stays small: the difference between regular and medium weight does most of the work.
enum ReadPaperFontSize {
    /// Disclosure chevrons and badge-scale glyphs only, never running text.
    static let glyph: CGFloat = 9
    static let caption: CGFloat = 11
    static let footnote: CGFloat = 12
    /// macOS control and list text.
    static let body: CGFloat = 13
    /// Longer prose: answers, helper sentences, floating bubbles.
    static let reading: CGFloat = 14
    /// Pane titles and toolbar-sized glyphs.
    static let emphasis: CGFloat = 15
    /// iPad body text and controls; large glyphs in macOS pills.
    static let large: CGFloat = 17
    /// Send and stop glyphs, compact page titles.
    static let title: CGFloat = 20
    /// Page titles and large empty-state glyphs.
    static let display: CGFloat = 24
    /// The one large anchor of a page or window.
    static let hero: CGFloat = 28
}

/// Motion that follows the system's Reduce Motion setting: springs and slides become a quick
/// fade or no animation at all, so the final state shows immediately.
enum ReadPaperMotion {
    /// For `withAnimation` calls outside a view's environment.
    @MainActor
    static var prefersReducedMotion: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }

    /// `animation`, or `reduced` (by default none) when Reduce Motion is on.
    @MainActor
    static func animation(_ animation: Animation, reduced: Animation? = nil) -> Animation? {
        prefersReducedMotion ? reduced : animation
    }
}

extension View {
    /// `.animation(_:value:)` that drops springs and movement under Reduce Motion.
    func readPaperAnimation<V: Equatable>(
        _ animation: Animation,
        reduced: Animation? = nil,
        value: V
    ) -> some View {
        modifier(ReadPaperReducibleAnimation(animation: animation, reduced: reduced, value: value))
    }

    /// `.transition(_:)` that only fades under Reduce Motion.
    func readPaperTransition(_ transition: AnyTransition) -> some View {
        modifier(ReadPaperReducibleTransition(transition: transition))
    }

    /// Slides in from `edge` with a fade; only fades under Reduce Motion.
    func readPaperSlideTransition(edge: Edge) -> some View {
        readPaperTransition(.move(edge: edge).combined(with: .opacity))
    }
}

private struct ReadPaperReducibleAnimation<V: Equatable>: ViewModifier {
    let animation: Animation
    let reduced: Animation?
    let value: V

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? reduced : animation, value: value)
    }
}

private struct ReadPaperReducibleTransition: ViewModifier {
    let transition: AnyTransition

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.transition(reduceMotion ? .opacity : transition)
    }
}

/// The quiet fill of secondary pills and chips: a cool blue-gray tint rather than neutral
/// gray (warm ink on the paper appearance), with no outline, so it stays clearly softer than
/// the solid primary pill. `level` 0 is resting, 1 hovered, 2 pressed.
enum ReadPaperSecondaryFill {
    static func color(colorScheme: ColorScheme, displayAppearance: PDFDisplayAppearance, level: Int = 0) -> Color {
        let step = Double(min(max(level, 0), 2))
        if displayAppearance == .paper {
            return Color(red: 0.42, green: 0.35, blue: 0.26).opacity(0.09 + step * 0.045)
        }
        if colorScheme == .dark {
            return Color(red: 0.718, green: 0.749, blue: 0.851).opacity(0.14 + step * 0.06)
        }
        return Color(red: 0.36, green: 0.40, blue: 0.53).opacity(0.085 + step * 0.045)
    }
}

/// The outline of `readPaperPillButtonStyle`. Capsules everywhere except inside the system's
/// grouped forms (Settings): there the groups have ~10pt corners and the native buttons ~6pt
/// rounded rectangles, and a capsule is rounder than the group around it.
enum ReadPaperButtonShape {
    case capsule
    case formRounded
}

extension EnvironmentValues {
    @Entry var readPaperButtonShape: ReadPaperButtonShape = .capsule
}

/// The one empty or unavailable state used across the app: an optional quiet icon, one
/// medium-weight line, an optional helper sentence and a row of pill actions. `.page` is the
/// large anchor for a whole page (Home's first-paper welcome, the reader); `.pane` fits narrow
/// columns (the library list, Inspector pages).
struct ReadPaperEmptyState<Actions: View>: View {
    enum Prominence {
        case page
        case pane
    }

    @Environment(\.pdfDisplayAppearance) private var displayAppearance

    private let title: String
    private let message: String?
    private let systemImage: String?
    private let prominence: Prominence
    private let iconAccessibilityLabel: String?
    private let actions: Actions

    init(
        _ title: String,
        message: String? = nil,
        systemImage: String? = nil,
        prominence: Prominence = .page,
        iconAccessibilityLabel: String? = nil,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.message = message
        self.systemImage = systemImage
        self.prominence = prominence
        self.iconAccessibilityLabel = iconAccessibilityLabel
        self.actions = actions()
    }

    private var titleSize: CGFloat {
        switch prominence {
        case .page:
            return ReadPaperFontSize.display
        case .pane:
            #if os(macOS)
            return ReadPaperFontSize.emphasis
            #else
            return ReadPaperFontSize.large
            #endif
        }
    }

    private var messageSize: CGFloat {
        #if os(macOS)
        prominence == .page ? ReadPaperFontSize.reading : ReadPaperFontSize.body
        #else
        prominence == .page ? ReadPaperFontSize.large : ReadPaperFontSize.emphasis
        #endif
    }

    var body: some View {
        VStack(spacing: prominence == .page ? 14 : 10) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: prominence == .page ? ReadPaperFontSize.hero : ReadPaperFontSize.display, weight: .regular))
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 2)
                    .accessibilityLabel(iconAccessibilityLabel ?? "")
                    .accessibilityHidden(iconAccessibilityLabel == nil)
            }

            if !title.isEmpty {
                Text(verbatim: title)
                    .font(.system(size: titleSize, weight: .medium))
                    .tracking(prominence == .page ? -0.3 : 0)
                    .foregroundStyle(prominence == .page ? .primary : .secondary)
                    .multilineTextAlignment(.center)
            }

            // No vertical fixedSize on the texts: SwiftUI measures the inspector's minimum
            // size at a tiny width, where a pinned message wraps one character per line and
            // its height becomes the whole window's minimum, pushing every column under the
            // toolbar (the Artifacts tab did that).
            if let message {
                Text(verbatim: message)
                    .font(.system(size: messageSize))
                    .lineSpacing(3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }

            HStack(spacing: 8) {
                actions
            }
            .fixedSize()
            .padding(.top, 4)
        }
        .padding(prominence == .page ? 32 : 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}

extension ReadPaperEmptyState where Actions == EmptyView {
    init(
        _ title: String,
        message: String? = nil,
        systemImage: String? = nil,
        prominence: Prominence = .page,
        iconAccessibilityLabel: String? = nil
    ) {
        self.init(
            title,
            message: message,
            systemImage: systemImage,
            prominence: prominence,
            iconAccessibilityLabel: iconAccessibilityLabel
        ) {
            EmptyView()
        }
    }
}

extension View {
    /// Glass, hairline edge and shadow for UI that floats over the document: notices,
    /// toasts, the outline panel, the selection assistant. Liquid Glass draws its own depth,
    /// so on macOS/iPadOS 26 the added shadow is lighter than on the material fallback.
    func readPaperFloatingSurface<S: InsettableShape>(
        in shape: S,
        interactive: Bool = false,
        outlined: Bool = true
    ) -> some View {
        modifier(ReadPaperFloatingSurface(shape: shape, interactive: interactive, outlined: outlined))
    }

    /// Only the floating shadow, for overlays that build their own glass layers.
    func readPaperFloatingShadow() -> some View {
        modifier(ReadPaperFloatingShadow())
    }
}

private struct ReadPaperFloatingSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let outlined: Bool

    @Environment(\.pdfDisplayAppearance) private var displayAppearance
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .readPaperGlassEffect(in: shape, interactive: interactive)
            .overlay {
                if outlined {
                    shape
                        .strokeBorder(
                            displayAppearance == .paper
                                ? ReadPaperTheme.cardBorderColor(scheme: colorScheme)
                                : Color.primary.opacity(0.1),
                            lineWidth: 0.5
                        )
                        .allowsHitTesting(false)
                }
            }
            .readPaperFloatingShadow()
    }
}

private struct ReadPaperFloatingShadow: ViewModifier {
    private var usesLiquidGlass: Bool {
        if #available(macOS 26.0, iOS 26.0, *) {
            return true
        }
        return false
    }

    func body(content: Content) -> some View {
        content
            .shadow(color: .black.opacity(usesLiquidGlass ? 0.08 : 0.14), radius: usesLiquidGlass ? 10 : 12, y: 4)
            .shadow(color: .black.opacity(usesLiquidGlass ? 0.04 : 0.06), radius: 2, y: 1)
    }
}

extension View {
    /// Uses the native Liquid Glass button artwork when it is available.
    /// Reserve this for controls that genuinely float over document content.
    @ViewBuilder
    func readPaperGlassButtonStyle(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, iOS 26.0, *) {
            if prominent {
                buttonStyle(.glassProminent)
            } else {
                buttonStyle(.glass)
            }
        } else if prominent {
            buttonStyle(.borderedProminent)
        } else {
            buttonStyle(.bordered)
        }
    }

    /// Flat, high-contrast pill action hierarchy for in-flow decisions:
    /// a solid near-black ink pill for the primary path, and a quiet lightly-tinted
    /// pill in the same capsule family for secondary options.
    func readPaperPillButtonStyle(prominent: Bool = false) -> some View {
        buttonStyle(ReadPaperPillButtonStyle(isProminent: prominent))
    }

    /// Rounded entry well for primary single-line bars (Home omnibar, Add Paper sheet).
    func readPaperEntryWell(isFocused: Bool = false) -> some View {
        modifier(ReadPaperEntryWell(isFocused: isFocused))
    }

    func readPaperInspectorBackground() -> some View {
        modifier(ReadPaperInspectorBackgroundModifier())
    }

    /// The well behind the app's own text fields (Settings, the find bar): a soft
    /// translucent fill with a hairline edge, instead of the system's opaque white
    /// field that stands out against translucent surfaces.
    func readPaperFieldWell(isFocused: Bool = false) -> some View {
        modifier(ReadPaperFieldWell(isFocused: isFocused))
    }
}

private struct ReadPaperFieldWell: ViewModifier {
    let isFocused: Bool

    private var fieldBackground: Color {
        #if os(macOS)
        Color(nsColor: .textBackgroundColor)
        #else
        Color(uiColor: .secondarySystemBackground)
        #endif
    }

    private var borderColor: Color {
        #if os(macOS)
        isFocused ? Color(nsColor: .keyboardFocusIndicatorColor) : Color(nsColor: .separatorColor)
        #else
        isFocused ? Color.accentColor : Color(uiColor: .separator)
        #endif
    }

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous)
                    .fill(fieldBackground.opacity(0.55))
            )
            .clipShape(RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: ReadPaperRadius.control, style: .continuous)
                    .strokeBorder(
                        borderColor,
                        lineWidth: isFocused ? 2 : 0.5
                    )
            )
            .animation(.easeOut(duration: 0.12), value: isFocused)
    }
}

private struct ReadPaperEntryWell: ViewModifier {
    let isFocused: Bool

    @Environment(\.pdfDisplayAppearance) private var displayAppearance
    @Environment(\.colorScheme) private var colorScheme

    private var fillColor: Color {
        if displayAppearance == .paper {
            return ReadPaperTheme.cardColor(scheme: colorScheme)
        }
        #if os(macOS)
        return Color(nsColor: .textBackgroundColor).opacity(0.74)
        #else
        return Color(uiColor: .secondarySystemGroupedBackground)
        #endif
    }

    private var borderColor: Color {
        if isFocused {
            #if os(macOS)
            return Color(nsColor: .keyboardFocusIndicatorColor).opacity(0.75)
            #else
            return Color.accentColor.opacity(0.75)
            #endif
        }
        if displayAppearance == .paper {
            return ReadPaperTheme.cardBorderColor(scheme: colorScheme)
        }
        return Color.primary.opacity(0.10)
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: ReadPaperRadius.card, style: .continuous)
        content
            .background(shape.fill(fillColor))
            .clipShape(shape)
            .overlay(
                shape
                    .strokeBorder(borderColor, lineWidth: isFocused ? 1.25 : 0.75)
            )
            .animation(.easeOut(duration: 0.12), value: isFocused)
    }
}

private struct ReadPaperPillButtonStyle: ButtonStyle {
    let isProminent: Bool

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.pdfDisplayAppearance) private var displayAppearance
    @Environment(\.readPaperButtonShape) private var buttonShape
    @State private var isHovered = false

    private var shape: AnyShape {
        switch buttonShape {
        case .capsule:
            AnyShape(Capsule())
        case .formRounded:
            AnyShape(RoundedRectangle(cornerRadius: ReadPaperRadius.small, style: .continuous))
        }
    }

    private var fontSize: CGFloat {
        #if os(macOS)
        switch controlSize {
        case .mini, .small:
            return ReadPaperFontSize.footnote
        case .large, .extraLarge:
            return ReadPaperFontSize.reading
        case .regular:
            return ReadPaperFontSize.body
        @unknown default:
            return ReadPaperFontSize.body
        }
        #else
        switch controlSize {
        case .mini, .small:
            return ReadPaperFontSize.emphasis
        case .large, .extraLarge, .regular:
            return ReadPaperFontSize.large
        @unknown default:
            return ReadPaperFontSize.large
        }
        #endif
    }

    /// Touch needs a taller target than the pointer: on iPad even a small pill is at least
    /// 38pt tall (regular 44pt), so the Home actions shared with macOS stay easy to hit.
    private var minimumHeight: CGFloat {
        #if os(macOS)
        return 0
        #else
        switch controlSize {
        case .mini, .small:
            return 38
        case .large, .extraLarge:
            return 50
        case .regular:
            return 44
        @unknown default:
            return 44
        }
        #endif
    }

    private var horizontalPadding: CGFloat {
        switch controlSize {
        case .mini, .small:
            #if os(macOS)
            return 12
            #else
            return 14
            #endif
        case .large, .extraLarge:
            return 18
        case .regular:
            return 15
        @unknown default:
            return 15
        }
    }

    private var verticalPadding: CGFloat {
        switch controlSize {
        case .mini, .small:
            return 5
        case .large, .extraLarge:
            return 8
        case .regular:
            return 6
        @unknown default:
            return 6
        }
    }

    private func fillColor(isPressed: Bool) -> Color {
        if isProminent {
            let base: Color
            if displayAppearance == .paper {
                base = Color(red: 0.129, green: 0.106, blue: 0.078)
            } else if colorScheme == .dark {
                base = Color(red: 0.949, green: 0.953, blue: 0.969)
            } else {
                base = Color(red: 0.071, green: 0.075, blue: 0.090)
            }
            return base.opacity(isPressed ? 0.78 : (isHovered ? 0.88 : 1.0))
        }
        return ReadPaperSecondaryFill.color(
            colorScheme: colorScheme,
            displayAppearance: displayAppearance,
            level: isPressed ? 2 : (isHovered ? 1 : 0)
        )
    }

    private func foregroundColor(role: ButtonRole?) -> Color {
        if !isProminent, role == .destructive {
            return .red
        }
        if isProminent {
            if displayAppearance == .paper {
                return Color(red: 0.992, green: 0.984, blue: 0.965)
            }
            return colorScheme == .dark
                ? Color(red: 0.071, green: 0.075, blue: 0.090)
                : .white
        }
        return .primary
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(foregroundColor(role: configuration.role))
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .frame(minHeight: minimumHeight)
            .background(
                shape
                    .fill(fillColor(isPressed: configuration.isPressed))
            )
            .contentShape(shape)
            .opacity(isEnabled ? 1.0 : 0.42)
            #if os(macOS)
            .onHover { isHovered = $0 }
            #endif
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

private struct ReadPaperInspectorBackgroundModifier: ViewModifier {
    @Environment(\.pdfDisplayAppearance) private var displayAppearance

    private var isPaperAppearance: Bool {
        displayAppearance == .paper
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if isPaperAppearance {
            content.background {
                ReadPaperSurface(role: .inspector, textureOpacity: 0.62)
                    .ignoresSafeArea()
            }
        } else if #available(macOS 26.0, iOS 26.0, *) {
            content
        } else {
            #if os(macOS)
            content.background(Color(nsColor: .windowBackgroundColor))
            #else
            content.background(.regularMaterial)
            #endif
        }
    }
}
