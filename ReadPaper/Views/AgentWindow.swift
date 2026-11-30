import AppKit
import SwiftData
import SwiftUI

enum AgentWindowScene {
    static let id = "research-agent"
    static let defaultWidth: CGFloat = 920
    static let defaultHeight: CGFloat = 760
    static let minWidth: CGFloat = 460
    static let minHeight: CGFloat = 420
}

struct OpenAgentWindowAction {
    let perform: @MainActor () -> Void
}

private struct OpenAgentWindowActionKey: FocusedValueKey {
    typealias Value = OpenAgentWindowAction
}

extension FocusedValues {
    var openAgentAction: OpenAgentWindowAction? {
        get { self[OpenAgentWindowActionKey.self] }
        set { self[OpenAgentWindowActionKey.self] = newValue }
    }
}

struct AgentWindowView: View {
    @Environment(\.localizationBundle) private var bundle
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.pdfDisplayAppearance) private var displayAppearance
    @Environment(\.openWindow) private var openWindow
    var center: ResearchAgentCenter = .shared
    var state: AgentWindowState = .shared

    @State private var quoteErrorMessage: String?

    private var title: String {
        if let thread = center.currentThread, !thread.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return thread.title
        }
        return String(localized: "Research Agent", bundle: bundle)
    }

    var body: some View {
        ResearchAgentPaneView(
            center: center,
            presentation: .window,
            onOpenCitation: { citation, quote in
                PaperLinkRouter.shared.openCitation(citation, quote: quote, origin: .writingWindow)
            },
            onQuoteCitationInWriting: { item in
                do {
                    _ = try WritingDocumentCenter.shared.insertCitation(
                        item.citation,
                        label: item.label,
                        quote: item.quote
                    )
                    if WritingWindowState.shared.isOpen {
                        WritingWindowState.shared.focusEditorWhenShown()
                        openWindow(id: WritingWindowScene.id)
                    }
                } catch {
                    quoteErrorMessage = error.localizedDescription
                }
            }
        )
        .frame(minWidth: AgentWindowScene.minWidth, minHeight: AgentWindowScene.minHeight)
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
        .fontDesign(displayAppearance == .paper ? .serif : .default)
        .navigationTitle(title)
        .modifier(AgentWindowTitleBarStyle())
        .onAppear {
            state.windowDidAppear()
            PaperLinkRouter.shared.openMainWindow = { [openWindow] in
                openWindow(id: MainWindowScene.id)
            }
        }
        .onChange(of: state.focusRequest) { _, _ in
            center.requestInputFocus()
        }
        .onDisappear {
            state.windowDidDisappear()
        }
        .alert(
            String(localized: "Unable to Update Writing", bundle: bundle),
            isPresented: Binding(
                get: { quoteErrorMessage != nil },
                set: { if !$0 { quoteErrorMessage = nil } }
            )
        ) {
            Button(String(localized: "OK", bundle: bundle), role: .cancel) {}
        } message: {
            Text(quoteErrorMessage ?? "")
        }
    }
}

private struct AgentWindowTitleBarStyle: ViewModifier {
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
