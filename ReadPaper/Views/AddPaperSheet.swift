import AppKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct AddPaperSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.localizationBundle) private var bundle
    @Binding var isPresented: Bool
    @Binding var selectedPaperID: UUID?

    @State private var arxivInput = ""
    @State private var includeArxivHTML = false
    @State private var webPageInput = ""
    @State private var isImporting = false
    @State private var arxivImportProgress: ArxivImportProgress?
    @State private var webPageImportProgress: WebPageImportProgress?
    @State private var errorMessage: String?
    @State private var importTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Add a paper", bundle: bundle)
                .font(.title2.weight(.semibold))

            VStack(alignment: .leading, spacing: 8) {
                Text("arXiv ID or URL", bundle: bundle)
                    .font(.headline)
                HStack(spacing: 8) {
                    TextField(
                        String(localized: "arXiv ID or URL", bundle: bundle),
                        text: $arxivInput,
                        prompt: Text("2303.08774 or https://arxiv.org/abs/2303.08774", bundle: bundle)
                    )
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(importArxiv)

                    Button(String(localized: "Import", bundle: bundle)) {
                        importArxiv()
                    }
                    .disabled(!canImportArxiv)
                    .accessibilityLabel(String(localized: "Import from arXiv", bundle: bundle))
                }
                HStack(spacing: 4) {
                    Toggle(String(localized: "Download HTML version", bundle: bundle), isOn: $includeArxivHTML)
                        .toggleStyle(.checkbox)
                        .disabled(isImporting)
                    ReadPaperInfoButton(
                        String(localized: "Download HTML version", bundle: bundle),
                        message: String(localized: "Adds a localized HTML copy for HTML reading and translation. Import may take longer.", bundle: bundle)
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Web page URL", bundle: bundle)
                    .font(.headline)
                HStack(spacing: 8) {
                    TextField(
                        String(localized: "Web page URL", bundle: bundle),
                        text: $webPageInput,
                        prompt: Text("https://example.com/paper.html", bundle: bundle)
                    )
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(importWebPage)

                    Button(String(localized: "Import", bundle: bundle)) {
                        importWebPage()
                    }
                    .disabled(!canImportWebPage)
                    .accessibilityLabel(String(localized: "Import web page", bundle: bundle))
                }
            }

            Divider()

            Button {
                importLocalPDF()
            } label: {
                Label(String(localized: "Choose PDF...", bundle: bundle), systemImage: "doc.badge.plus")
            }
            .disabled(isImporting)

            if isImporting {
                if let arxivImportProgress {
                    importProgressView(arxivImportProgress)
                } else if let webPageImportProgress {
                    importProgressView(webPageImportProgress)
                } else {
                    ProgressView()
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack {
                Spacer()
                // Stays enabled while importing so Esc cancels the import task
                // instead of falling through to the sheet's default dismissal.
                Button(
                    isImporting
                        ? String(localized: "Cancel", bundle: bundle)
                        : String(localized: "Close", bundle: bundle)
                ) {
                    importTask?.cancel()
                    isPresented = false
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .onDisappear {
            importTask?.cancel()
        }
    }

    private var canImportArxiv: Bool {
        !isImporting && !arxivInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canImportWebPage: Bool {
        !isImporting && !webPageInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func importArxiv() {
        guard canImportArxiv else { return }
        isImporting = true
        arxivImportProgress = .resolvingInput(includesHTML: includeArxivHTML)
        webPageImportProgress = nil
        errorMessage = nil
        let input = arxivInput
        let includeHTML = includeArxivHTML
        importTask = Task {
            do {
                let paper = try await PaperImporter().importArxiv(
                    input,
                    modelContext: modelContext,
                    includeHTML: includeHTML
                ) { progress in
                    arxivImportProgress = progress
                }
                if !Task.isCancelled {
                    selectedPaperID = paper.id
                    isPresented = false
                }
            } catch {
                if !Task.isCancelled {
                    errorMessage = error.localizedDescription
                }
            }
            isImporting = false
            arxivImportProgress = nil
            importTask = nil
        }
    }

    private func importWebPage() {
        guard canImportWebPage else { return }
        isImporting = true
        arxivImportProgress = nil
        webPageImportProgress = .validatingURL()
        errorMessage = nil
        let input = webPageInput
        importTask = Task {
            do {
                let paper = try await PaperImporter().importWebPage(
                    input,
                    modelContext: modelContext
                ) { progress in
                    webPageImportProgress = progress
                }
                if !Task.isCancelled {
                    selectedPaperID = paper.id
                    isPresented = false
                }
            } catch {
                if !Task.isCancelled {
                    errorMessage = error.localizedDescription
                }
            }
            isImporting = false
            webPageImportProgress = nil
            importTask = nil
        }
    }

    private func importLocalPDF() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose PDF...", bundle: bundle)
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isImporting = true
        arxivImportProgress = nil
        webPageImportProgress = nil
        errorMessage = nil
        do {
            let paper = try PaperImporter().importLocalPDF(url, modelContext: modelContext)
            selectedPaperID = paper.id
            isPresented = false
        } catch {
            errorMessage = error.localizedDescription
        }
        isImporting = false
    }

    private func importProgressView(_ progress: ArxivImportProgress) -> some View {
        importProgressView(
            stepLabel: progress.stepLabel,
            fractionCompleted: progress.fractionCompleted,
            title: progress.title,
            detail: progress.detail
        )
    }

    private func importProgressView(_ progress: WebPageImportProgress) -> some View {
        importProgressView(
            stepLabel: progress.stepLabel,
            fractionCompleted: progress.fractionCompleted,
            title: progress.title,
            detail: progress.detail
        )
    }

    private func importProgressView(
        stepLabel: String,
        fractionCompleted: Double,
        title: String,
        detail: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(stepLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(Int(round(fractionCompleted * 100)))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            ProgressView(value: fractionCompleted)
                .progressViewStyle(.linear)

            Text(title)
                .font(.subheadline.weight(.semibold))

            if let detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.quaternary.opacity(0.35))
        }
    }
}
