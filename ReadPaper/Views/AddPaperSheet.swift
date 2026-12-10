import AppKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct AddPaperSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.localizationBundle) private var bundle
    @Binding var isPresented: Bool
    @Binding var selectedPaperID: UUID?

    @State private var input = ""
    @State private var includeArxivHTML = false
    @State private var isImporting = false
    @State private var arxivImportProgress: ArxivImportProgress?
    @State private var webPageImportProgress: WebPageImportProgress?
    @State private var errorMessage: String?
    @State private var importTask: Task<Void, Never>?
    @FocusState private var isInputFocused: Bool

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

    private var canImport: Bool {
        !isImporting && !trimmedInput.isEmpty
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
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Add a paper", bundle: bundle)
                    .font(.system(size: ReadPaperFontSize.title, weight: .medium))
                    .tracking(-0.3)

                Text("Add an arXiv ID, arXiv URL, web page URL, or a local PDF.", bundle: bundle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "link")
                        .font(.system(size: ReadPaperFontSize.body, weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)

                    TextField(
                        String(localized: "arXiv ID or URL", bundle: bundle),
                        text: $input,
                        prompt: Text("2303.08774 or https://example.com/paper", bundle: bundle)
                    )
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .focused($isInputFocused)
                    .disabled(isImporting)
                    .onSubmit(submitInput)

                    if !input.isEmpty && !isImporting {
                        Button {
                            input = ""
                            errorMessage = nil
                        } label: {
                            Label(String(localized: "Clear", bundle: bundle), systemImage: "xmark.circle.fill")
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                        .help(String(localized: "Clear", bundle: bundle))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .frame(minHeight: 38)
                .readPaperEntryWell(isFocused: isInputFocused)

                if isArxivCandidate {
                    HStack(spacing: 4) {
                        Toggle(String(localized: "Download HTML version", bundle: bundle), isOn: $includeArxivHTML)
                            .toggleStyle(.checkbox)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .disabled(isImporting)
                        ReadPaperInfoButton(
                            String(localized: "Download HTML version", bundle: bundle),
                            message: String(localized: "Adds a localized HTML copy for HTML reading and translation. Import may take longer.", bundle: bundle)
                        )
                    }
                    .padding(.leading, 4)
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.14), value: isArxivCandidate)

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
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button {
                    importLocalPDF()
                } label: {
                    Label(String(localized: "Choose PDF…", bundle: bundle), systemImage: "doc.badge.plus")
                }
                .readPaperPillButtonStyle()
                .disabled(isImporting)

                Spacer(minLength: 12)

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
                .readPaperPillButtonStyle()
                .keyboardShortcut(.cancelAction)

                Button(primaryButtonTitle) {
                    submitInput()
                }
                .readPaperPillButtonStyle(prominent: true)
                .disabled(!canImport)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(28)
        .onAppear {
            isInputFocused = true
        }
        .onChange(of: input) { _, _ in
            if errorMessage != nil {
                errorMessage = nil
            }
        }
        .onDisappear {
            importTask?.cancel()
        }
    }

    private func submitInput() {
        guard canImport else { return }
        if isWebURLCandidate {
            importWebPage(trimmedInput)
        } else {
            importArxiv(trimmedInput)
        }
    }

    private func importArxiv(_ rawInput: String) {
        isImporting = true
        arxivImportProgress = .resolvingInput(includesHTML: includeArxivHTML)
        webPageImportProgress = nil
        errorMessage = nil
        let includeHTML = includeArxivHTML
        importTask = Task {
            do {
                let paper = try await PaperImporter().importArxiv(
                    rawInput,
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

    private func importWebPage(_ rawInput: String) {
        isImporting = true
        arxivImportProgress = nil
        webPageImportProgress = .validatingURL()
        errorMessage = nil
        importTask = Task {
            do {
                let paper = try await PaperImporter().importWebPage(
                    rawInput,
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
        panel.title = String(localized: "Choose PDF…", bundle: bundle)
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
                .font(.subheadline.weight(.medium))

            if let detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: ReadPaperRadius.panel, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        }
    }
}
