import Foundation
import Observation

/// The text on the original side of the reader right now, as the readers last reported it
/// (HTML, original PDF or corrected transcription; never a translated PDF). Updated on every
/// report, unlike the echoes, which wait and search first. Only the views offering the
/// screen to a model observe it, so scrolling redraws nothing else.
@MainActor
@Observable
final class ReadingScreenModel {
    static let shared = ReadingScreenModel()

    private(set) var focus: ReadingFocus?

    func update(_ focus: ReadingFocus) {
        guard self.focus != focus else { return }
        self.focus = focus
    }

    /// The screen of this paper, if the reader is showing it.
    func focus(for paperID: UUID?) -> ReadingFocus? {
        guard let focus, let paperID, focus.paperID == paperID,
              !focus.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return focus
    }
}
