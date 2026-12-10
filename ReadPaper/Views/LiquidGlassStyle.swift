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

    /// Capsule input well for primary entry bars (Home omnibar, Add Paper sheet).
    func readPaperCapsuleWell(isFocused: Bool = false) -> some View {
        modifier(ReadPaperCapsuleWell(isFocused: isFocused))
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
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(fieldBackground.opacity(0.55))
            )
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        borderColor,
                        lineWidth: isFocused ? 2 : 0.5
                    )
            )
            .animation(.easeOut(duration: 0.12), value: isFocused)
    }
}

private struct ReadPaperCapsuleWell: ViewModifier {
    let isFocused: Bool

    @Environment(\.pdfDisplayAppearance) private var displayAppearance
    @Environment(\.colorScheme) private var colorScheme

    private var fillColor: Color {
        if displayAppearance == .paper {
            return ReadPaperTheme.cardColor(scheme: colorScheme)
        }
        #if os(macOS)
        return Color(nsColor: .textBackgroundColor).opacity(0.78)
        #else
        return Color(uiColor: .secondarySystemGroupedBackground)
        #endif
    }

    private var borderColor: Color {
        if isFocused {
            #if os(macOS)
            return Color(nsColor: .keyboardFocusIndicatorColor)
            #else
            return Color.accentColor
            #endif
        }
        if displayAppearance == .paper {
            return ReadPaperTheme.cardBorderColor(scheme: colorScheme)
        }
        return Color.primary.opacity(0.10)
    }

    func body(content: Content) -> some View {
        content
            .background(Capsule().fill(fillColor))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(borderColor, lineWidth: isFocused ? 1.75 : 0.75)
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
    @State private var isHovered = false

    private var fontSize: CGFloat {
        switch controlSize {
        case .mini, .small:
            return 12
        case .large, .extraLarge:
            return 14
        case .regular:
            return 13
        @unknown default:
            return 13
        }
    }

    private var horizontalPadding: CGFloat {
        switch controlSize {
        case .mini, .small:
            return 12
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
        return Color.primary.opacity(isPressed ? 0.11 : (isHovered ? 0.08 : 0.048))
    }

    private var foregroundColor: Color {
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
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                Capsule()
                    .fill(fillColor(isPressed: configuration.isPressed))
            )
            .overlay {
                if !isProminent {
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
                }
            }
            .contentShape(Capsule())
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
