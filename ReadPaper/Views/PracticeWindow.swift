import AppKit
import Observation
import SwiftUI

enum PracticeWindowScene {
    static let id = "practice"
    static let defaultWidth: CGFloat = 820
    static let defaultHeight: CGFloat = 860
    static let minWidth: CGFloat = 420
    static let minHeight: CGFloat = 420
    /// Cells stay readable on a wide screen instead of stretching across it.
    static let contentMaxWidth: CGFloat = 900
}

/// Whether the practice window is on screen. While it is, the inspector's Practice tab
/// steps aside so the notebook has one editor.
@MainActor
@Observable
final class PracticeWindowState {
    static let shared = PracticeWindowState()

    private(set) var isOpen = false

    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var closeObserver: NSObjectProtocol?

    func windowDidAppear() {
        isOpen = true
    }

    /// `onDisappear` also fires when the window is only hidden from view; trust it only
    /// when the window really is gone.
    func windowDidDisappear() {
        if window?.isVisible != true {
            isOpen = false
        }
    }

    func track(_ window: NSWindow?) {
        guard let window, window !== self.window else { return }
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
        self.window = window
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isOpen = false
            }
        }
    }
}

/// The practice notebook in its own window, for a big screen: it shows the book open in
/// the main window and follows it when the reader switches books.
struct PracticeWindowView: View {
    @Environment(\.localizationBundle) private var bundle
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.pdfDisplayAppearance) private var displayAppearance
    @Environment(\.openWindow) private var openWindow
    var center: PracticeCenter = .shared
    var state: PracticeWindowState = .shared

    var body: some View {
        PracticePaneView(
            book: center.followedBook,
            center: center,
            presentation: .window,
            onOpenCitation: { citation, quote in
                PaperLinkRouter.shared.openCitation(citation, quote: quote, origin: .writingWindow)
            }
        )
        .frame(minWidth: PracticeWindowScene.minWidth, minHeight: PracticeWindowScene.minHeight)
        .background {
            ZStack {
                if displayAppearance == .paper {
                    ReadPaperSurface(role: .reader)
                } else {
                    ReadPaperReaderMaterialSurface()
                }
                ReadPaperWindowChrome(
                    colorScheme: colorScheme,
                    isPaperEnabled: displayAppearance == .paper
                )
                .frame(width: 0, height: 0)
                HostingWindowReader { window in
                    state.track(window)
                }
                .frame(width: 0, height: 0)
            }
            .ignoresSafeArea()
        }
        .navigationTitle(center.followedBook?.title ?? String(localized: "Artifacts", bundle: bundle))
        .modifier(PracticeWindowTitleBarStyle())
        .onAppear {
            state.windowDidAppear()
            PaperLinkRouter.shared.openMainWindow = { [openWindow] in
                openWindow(id: MainWindowScene.id)
            }
        }
        .onDisappear {
            state.windowDidDisappear()
            center.saveAll()
        }
    }
}

/// The same title bar as the Agent window: transparent over the window's material, with
/// the title kept for the Window menu but not drawn.
private struct PracticeWindowTitleBarStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .toolbar(removing: .title)
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            content
        }
    }
}

/// Window › Practice (⌥⌘P).
struct PracticeCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Button(String(localized: "Open Artifacts in Separate Window", bundle: LanguageManager.shared.bundle)) {
                openWindow(id: PracticeWindowScene.id)
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
        }
    }
}
