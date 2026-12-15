import Observation
import SwiftUI

/// A passage to show in the reader while the pointer rests on an anchor to it (a practice
/// cell's passage). The reader marks it in place without scrolling; clicking the anchor
/// is what navigates.
struct PassagePreviewRequest: Equatable, Sendable {
    var id = UUID()
    var paperID: UUID
    var attachmentID: UUID?
    var pageIndex: Int?
    var htmlSelector: String?
    var quote: String
}

/// Where the previewed passage is relative to what the reader shows.
enum PassagePreviewPlacement: Equatable, Sendable {
    case visible
    case above(page: Int?)
    case below(page: Int?)
    /// Not in the document on screen (another format, or the reader could not find it).
    case elsewhere(page: Int?)
}

/// Readers subscribe with a callback instead of observing, so a preview never redraws
/// the reader views; only the small indicator layer observes `placement`.
@MainActor
@Observable
final class PassagePreviewModel {
    static let shared = PassagePreviewModel()

    private(set) var request: PassagePreviewRequest?
    private(set) var placement: PassagePreviewPlacement?

    @ObservationIgnored private var observers: [ObjectIdentifier: (owner: Weak, handler: (PassagePreviewRequest?) -> Void)] = [:]
    @ObservationIgnored private var showTask: Task<Void, Never>?
    @ObservationIgnored private var fallbackTask: Task<Void, Never>?

    final class Weak {
        weak var object: AnyObject?
        init(_ object: AnyObject) { self.object = object }
    }

    /// Shows the passage after a short rest, so sweeping the pointer across anchors does
    /// not flash every passage it crosses.
    func show(_ request: PassagePreviewRequest, after delay: Duration = .milliseconds(120)) {
        showTask?.cancel()
        showTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.publish(request)
        }
    }

    func hide() {
        showTask?.cancel()
        showTask = nil
        guard request != nil else { return }
        publish(nil)
    }

    private func publish(_ request: PassagePreviewRequest?) {
        self.request = request
        placement = nil
        fallbackTask?.cancel()
        for (key, entry) in observers {
            guard entry.owner.object != nil else {
                observers[key] = nil
                continue
            }
            entry.handler(request)
        }
        guard let request else { return }
        // No reader showing this passage answered: say where it is instead.
        fallbackTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, self.request?.id == request.id, self.placement == nil else { return }
            self.placement = .elsewhere(page: request.pageIndex.map { $0 + 1 })
        }
    }

    /// A reader that shows the passage's document says where it is.
    func report(_ placement: PassagePreviewPlacement, for requestID: UUID) {
        guard request?.id == requestID else { return }
        if self.placement == .visible { return }
        self.placement = placement
    }

    /// Registers a reader. The handler runs at once if a preview is showing.
    func observe(owner: AnyObject, handler: @escaping (PassagePreviewRequest?) -> Void) {
        let key = ObjectIdentifier(owner)
        let isNew = observers[key] == nil
        observers[key] = (Weak(owner), handler)
        if isNew, let request { handler(request) }
    }

    func stopObserving(owner: AnyObject) {
        observers[ObjectIdentifier(owner)] = nil
    }
}

/// A small notice at the reader's edge when the previewed passage is off screen.
struct PassagePreviewIndicatorLayer: View {
    @Environment(\.localizationBundle) private var bundle
    var model: PassagePreviewModel = .shared

    var body: some View {
        ZStack(alignment: alignment) {
            Color.clear
            if let placement = model.placement, placement != .visible {
                Label(title(for: placement), systemImage: symbol(for: placement))
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .readPaperFloatingSurface(in: Capsule())
                    .padding(alignment == .top ? .top : .bottom, 14)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.placement)
        .allowsHitTesting(false)
        .accessibilityHidden(model.placement == nil || model.placement == .visible)
    }

    private var alignment: Alignment {
        if case .below = model.placement { return .bottom }
        return .top
    }

    private func symbol(for placement: PassagePreviewPlacement) -> String {
        switch placement {
        case .above: return "arrow.up"
        case .below: return "arrow.down"
        default: return "text.quote"
        }
    }

    private func title(for placement: PassagePreviewPlacement) -> String {
        switch placement {
        case .visible:
            return ""
        case .above(let page):
            return page.map { AppLocalization.format("The passage is above, on page %lld", bundle: bundle, $0) }
                ?? String(localized: "The passage is above", bundle: bundle)
        case .below(let page):
            return page.map { AppLocalization.format("The passage is below, on page %lld", bundle: bundle, $0) }
                ?? String(localized: "The passage is below", bundle: bundle)
        case .elsewhere(let page):
            return page.map { AppLocalization.format("The passage is on page %lld · click to go there", bundle: bundle, $0) }
                ?? String(localized: "The passage is not on screen · click to go there", bundle: bundle)
        }
    }
}
