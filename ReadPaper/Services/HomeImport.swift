import Foundation
import Observation
import SwiftData

/// An arXiv or web page import started from Home's input field.
///
/// The reader pane owns it rather than Home: Home leaves the screen as soon as the reader picks
/// a paper in the sidebar, and an import kept in Home's own state was cancelled with it, without
/// a word. Now the import keeps going. When it finishes while Home is still showing, the new
/// paper opens as before; otherwise the reader shows a notice instead of switching papers under
/// the reader. Only Home's Cancel button stops it.
@MainActor
@Observable
final class HomeImportModel {
    enum Notice: Equatable {
        case added(paperID: UUID, title: String)
        case failed(message: String)
    }

    private(set) var isImporting = false
    private(set) var arxivProgress: ArxivImportProgress?
    private(set) var webPageProgress: WebPageImportProgress?
    /// Shown under Home's input field until the reader closes it or edits the input.
    var errorMessage: String?
    /// Shown in the reader for an import that finished while Home was not on screen.
    private(set) var notice: Notice?

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var noticeDismissTask: Task<Void, Never>?
    @ObservationIgnored private var isHomeVisible = false
    @ObservationIgnored private let addedNoticeDuration: Duration

    init(addedNoticeDuration: Duration = .seconds(8)) {
        self.addedNoticeDuration = addedNoticeDuration
    }

    func homeDidAppear() {
        isHomeVisible = true
        // Home shows the outcome itself: a failure stays under the input field, and an added
        // paper is in the library.
        clearNotice()
    }

    func homeDidDisappear() {
        isHomeVisible = false
    }

    func startArxivImport(
        _ rawInput: String,
        identifier: String?,
        includeHTML: Bool,
        modelContext: ModelContext,
        onOpenPaper: @escaping (UUID) -> Void
    ) {
        guard !isImporting else { return }
        webPageProgress = nil
        arxivProgress = .resolvingInput(identifier: identifier, includesHTML: includeHTML)
        start(onOpenPaper: onOpenPaper) { [weak self] in
            try await PaperImporter().importArxiv(
                rawInput,
                modelContext: modelContext,
                includeHTML: includeHTML
            ) { progress in
                self?.arxivProgress = progress
            }
        }
    }

    func startWebPageImport(
        _ rawInput: String,
        modelContext: ModelContext,
        onOpenPaper: @escaping (UUID) -> Void
    ) {
        guard !isImporting else { return }
        arxivProgress = nil
        webPageProgress = .validatingURL()
        start(onOpenPaper: onOpenPaper) { [weak self] in
            try await PaperImporter().importWebPage(
                rawInput,
                modelContext: modelContext
            ) { progress in
                self?.webPageProgress = progress
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    /// The reader closed the notice.
    func dismissNotice() {
        if case .failed = notice {
            // The reader has seen the failure, so Home does not repeat it.
            errorMessage = nil
        }
        clearNotice()
    }

    private func clearNotice() {
        noticeDismissTask?.cancel()
        noticeDismissTask = nil
        notice = nil
    }

    /// Runs `operation` as the current import; the entry points above pass the real importer.
    func start(
        onOpenPaper: @escaping (UUID) -> Void,
        operation: @escaping @MainActor () async throws -> Paper
    ) {
        guard !isImporting else { return }
        isImporting = true
        errorMessage = nil
        clearNotice()
        task = Task { @MainActor [weak self] in
            let result: Result<Paper, Error>
            do {
                result = .success(try await operation())
            } catch {
                result = .failure(error)
            }
            self?.finish(result, isCancelled: Task.isCancelled, onOpenPaper: onOpenPaper)
        }
    }

    private func finish(
        _ result: Result<Paper, Error>,
        isCancelled: Bool,
        onOpenPaper: (UUID) -> Void
    ) {
        task = nil
        isImporting = false
        arxivProgress = nil
        webPageProgress = nil
        guard !isCancelled else { return }

        switch result {
        case .success(let paper):
            if isHomeVisible {
                onOpenPaper(paper.id)
            } else {
                notice = .added(paperID: paper.id, title: paper.title)
                scheduleAddedNoticeDismissal()
            }
        case .failure(let error):
            if error is CancellationError { return }
            errorMessage = error.localizedDescription
            if !isHomeVisible {
                notice = .failed(message: error.localizedDescription)
            }
        }
    }

    private func scheduleAddedNoticeDismissal() {
        noticeDismissTask?.cancel()
        let duration = addedNoticeDuration
        noticeDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self, case .added = self.notice else { return }
            self.notice = nil
            self.noticeDismissTask = nil
        }
    }
}
