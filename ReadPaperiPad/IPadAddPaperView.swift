import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct IPadAddPaperView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.localizationBundle) private var bundle
    @Binding var isPresented: Bool
    @Binding var selectedPaperID: UUID?

    @State private var input = ""
    @State private var includeArxivHTML = false
    @State private var isImporting = false
    @State private var isPickingPDF = false
    @State private var progressTitle: String?
    @State private var progressDetail: String?
    @State private var progressFraction = 0.0
    @State private var errorMessage: String?

    private var trimmedInput: String {
        input.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var classifiedIntent: HomeInputIntent {
        HomeInputIntent.classify(trimmedInput)
    }

    private var isArxivCandidate: Bool {
        if case .arxiv = classifiedIntent {
            return true
        }
        return trimmedInput.lowercased().hasPrefix("arxiv")
    }

    private var isWebURLCandidate: Bool {
        if case .webPage = classifiedIntent {
            return true
        }
        return !isArxivCandidate && trimmedInput.contains(".") && !trimmedInput.contains(" ")
    }

    private var primaryButtonTitle: String {
        if case .arxiv = classifiedIntent {
            return String(localized: "Add Paper", bundle: bundle)
        }
        if isWebURLCandidate {
            return String(localized: "Save Page", bundle: bundle)
        }
        return String(localized: "Import", bundle: bundle)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(
                        String(localized: "arXiv ID or URL", bundle: bundle),
                        text: $input,
                        prompt: Text("2303.08774 or https://example.com/paper", bundle: bundle)
                    )
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(isImporting)
                    .onSubmit(submitInput)

                    if isArxivCandidate {
                        Toggle(String(localized: "Download HTML version", bundle: bundle), isOn: $includeArxivHTML)
                            .disabled(isImporting)
                    }

                    Button(primaryButtonTitle) {
                        submitInput()
                    }
                    .disabled(trimmedInput.isEmpty || isImporting)
                } footer: {
                    Text("Add an arXiv ID, arXiv URL, web page URL, or a local PDF.", bundle: bundle)
                }

                Section {
                    Button {
                        isPickingPDF = true
                    } label: {
                        Label(String(localized: "Choose PDF…", bundle: bundle), systemImage: "doc.badge.plus")
                    }
                    .disabled(isImporting)
                }

                if isImporting {
                    Section {
                        ProgressView(value: progressFraction)
                        if let progressTitle {
                            Text(progressTitle).font(.subheadline.weight(.medium))
                        }
                        if let progressDetail {
                            Text(progressDetail).foregroundStyle(.secondary)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(String(localized: "Add a paper", bundle: bundle))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Close", bundle: bundle)) { isPresented = false }
                        .disabled(isImporting)
                }
            }
        }
        .fileImporter(
            isPresented: $isPickingPDF,
            allowedContentTypes: [.pdf],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { importLocalPDF(url) }
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }

    private func submitInput() {
        guard !trimmedInput.isEmpty, !isImporting else { return }
        if isWebURLCandidate {
            importWebPage(trimmedInput)
        } else {
            importArxiv(trimmedInput)
        }
    }

    private func importArxiv(_ rawInput: String) {
        beginImport()
        let includeHTML = includeArxivHTML
        Task {
            do {
                let paper = try await PaperImporter().importArxiv(
                    rawInput,
                    modelContext: modelContext,
                    includeHTML: includeHTML
                ) { progress in
                    progressTitle = progress.title
                    progressDetail = progress.detail
                    progressFraction = progress.fractionCompleted
                }
                finishImport(with: paper)
            } catch { failImport(error) }
        }
    }

    private func importWebPage(_ rawInput: String) {
        beginImport()
        Task {
            do {
                let paper = try await PaperImporter().importWebPage(rawInput, modelContext: modelContext) { progress in
                    progressTitle = progress.title
                    progressDetail = progress.detail
                    progressFraction = progress.fractionCompleted
                }
                finishImport(with: paper)
            } catch { failImport(error) }
        }
    }

    private func importLocalPDF(_ url: URL) {
        beginImport()
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            finishImport(with: try PaperImporter().importLocalPDF(url, modelContext: modelContext))
        } catch {
            failImport(error)
        }
    }

    private func beginImport() {
        isImporting = true
        errorMessage = nil
        progressFraction = 0
        progressTitle = String(localized: "Preparing import...", bundle: bundle)
        progressDetail = nil
    }

    private func finishImport(with paper: Paper) {
        selectedPaperID = paper.id
        isImporting = false
        isPresented = false
    }

    private func failImport(_ error: Error) {
        errorMessage = AppLocalization.errorMessage(error, bundle: bundle)
        isImporting = false
    }
}
