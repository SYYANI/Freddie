import AppKit
import SwiftUI

/// Settings › Practice: where practice code runs, and the model that writes it.
struct PracticeSettingsView: View {
    @Environment(\.localizationBundle) private var bundle
    @AppStorage(PracticePreferences.runtimeKindKey) private var runtimeKindRawValue = PracticeRuntimeKind.local.rawValue
    @AppStorage(PracticeModelPreference.modelProfileIDKey) private var modelProfileIDRawValue = ""
    @AppStorage(PracticePreferences.localExtraPackagesKey) private var extraPackages = ""
    @AppStorage(PracticePreferences.remoteURLKey) private var remoteURL = ""
    @AppStorage(PracticePreferences.colabQuotaProjectKey) private var quotaProject = ""
    @AppStorage(PracticePreferences.colabSpecKey) private var colabSpecRawValue = ColabRuntimeSpec.cpu.storageValue

    @State private var localServer = PracticeLocalJupyter.shared
    @State private var account = PracticeGoogleAccount.shared
    @State private var remoteToken = ""
    @State private var hasRemoteToken = false
    @State private var remoteTestResult: String?
    @State private var isTestingRemote = false
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var clientSaveMessage: String?
    @State private var specOptions: [ColabRuntimeSpecOption] = []
    @State private var subscriptionTier: String?
    @State private var colabMessage: String?
    @State private var isLoadingSpecs = false

    var models: [LLMModelProfile]
    var modelDisplayName: (LLMModelProfile) -> String

    private let secrets = PracticeSecretStore()

    var body: some View {
        Form {
            Section(String(localized: "Artifacts", bundle: bundle)) {
                Picker(String(localized: "Run Code On", bundle: bundle), selection: $runtimeKindRawValue) {
                    Text("This Mac", bundle: bundle).tag(PracticeRuntimeKind.local.rawValue)
                    Text("Jupyter Server", bundle: bundle).tag(PracticeRuntimeKind.remote.rawValue)
                    Text("Google Colab", bundle: bundle).tag(PracticeRuntimeKind.colab.rawValue)
                }
                LabeledContent {
                    Picker(String(localized: "Model", bundle: bundle), selection: modelBinding) {
                        Text("Use Research Agent Model", bundle: bundle).tag(Optional<UUID>.none)
                        ForEach(models, id: \.id) { model in
                            Text(modelDisplayName(model)).tag(Optional(model.id))
                        }
                    }
                    .labelsHidden()
                } label: {
                    ReadPaperInfoLabel(
                        String(localized: "Model", bundle: bundle),
                        message: String(localized: "Writing code sends the selected passage, the text around it, the notebook's earlier cells and the names of variables in the kernel to this model. Typed requests also send the text on the original side of the reader's screen unless you remove the Current Screen chip. Generated code only runs when you run it.", bundle: bundle)
                    )
                }
            }

            switch PracticeRuntimeKind(rawValue: runtimeKindRawValue) ?? .local {
            case .local: localSection
            case .remote: remoteSection
            case .colab: colabSections
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task {
            clientID = account.clientID
            hasRemoteToken = ((try? secrets.load(account: PracticeSecretStore.remoteJupyterTokenAccount)) ?? nil) != nil
        }
    }

    private var modelBinding: Binding<UUID?> {
        Binding(
            get: { UUID(uuidString: modelProfileIDRawValue) },
            set: { modelProfileIDRawValue = $0?.uuidString ?? "" }
        )
    }

    // MARK: - This Mac

    private var localSection: some View {
        Section {
            LabeledContent(String(localized: "Python Environment", bundle: bundle)) {
                HStack(spacing: 6) {
                    switch localServer.state {
                    case .preparing(let message):
                        ProgressView().controlSize(.small)
                        Text(message).lineLimit(2)
                    case .failed(let message):
                        Text(message).foregroundStyle(.red).lineLimit(4).textSelection(.enabled)
                    case .running:
                        Text("Running", bundle: bundle)
                    case .stopped:
                        Text(localServer.isEnvironmentInstalled
                             ? AppLocalization.format("Python %@, installed", bundle: bundle, PracticeLocalJupyter.pythonVersion)
                             : String(localized: "Not installed yet", bundle: bundle))
                    }
                }
                .foregroundStyle(.secondary)
            }
            LabeledContent {
                SettingsPlainTextField("scipy, torch", text: $extraPackages, accessibilityLabel: String(localized: "Extra Packages", bundle: bundle))
            } label: {
                ReadPaperInfoLabel(
                    String(localized: "Extra Packages", bundle: bundle),
                    message: String(localized: "Installed with numpy, matplotlib and pandas the next time the environment is prepared. A cell can also run %pip install.", bundle: bundle)
                )
            }
            HStack {
                Button(String(localized: "Remove Environment", bundle: bundle), role: .destructive) {
                    try? localServer.removeEnvironment()
                }
                .readPaperPillButtonStyle()
                .disabled(!localServer.isEnvironmentInstalled)
                Spacer()
                Button(localServer.isEnvironmentInstalled
                       ? String(localized: "Install Packages", bundle: bundle)
                       : String(localized: "Set Up Now", bundle: bundle)) {
                    Task { await localServer.prepareEnvironment() }
                }
                .readPaperPillButtonStyle(prominent: true)
                .disabled(isPreparing)
            }
        } header: {
            Text("This Mac", bundle: bundle)
        } footer: {
            Text("Freddie keeps its own Python environment for Artifacts code, managed with uv. The first run downloads Python and the packages (about 300 MB).", bundle: bundle)
                .foregroundStyle(.secondary)
        }
    }

    private var isPreparing: Bool {
        if case .preparing = localServer.state { return true }
        return false
    }

    // MARK: - Remote Jupyter

    private var remoteSection: some View {
        Section {
            LabeledContent(String(localized: "Server URL", bundle: bundle)) {
                SettingsPlainTextField("http://127.0.0.1:8888/", text: $remoteURL, accessibilityLabel: String(localized: "Server URL", bundle: bundle))
            }
            LabeledContent(String(localized: "Token", bundle: bundle)) {
                SettingsSecureTextField(
                    text: $remoteToken,
                    placeholder: hasRemoteToken ? String(localized: "Saved", bundle: bundle) : "",
                    accessibilityLabel: String(localized: "Token", bundle: bundle)
                )
            }
            if let remoteTestResult {
                Text(remoteTestResult)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button(String(localized: "Test Connection", bundle: bundle)) {
                    Task { await testRemote() }
                }
                .readPaperPillButtonStyle()
                .disabled(isTestingRemote || remoteURL.isEmpty)
                Button(String(localized: "Save Token", bundle: bundle)) {
                    saveRemoteToken()
                }
                .readPaperPillButtonStyle(prominent: true)
                .disabled(remoteToken.isEmpty)
            }
        } header: {
            Text("Jupyter Server", bundle: bundle)
        } footer: {
            Text("Any Jupyter Server or JupyterLab you can reach, for example a GPU machine through an SSH tunnel (ssh -L 8888:localhost:8888 host). Code runs there with that server's permissions.", bundle: bundle)
                .foregroundStyle(.secondary)
        }
    }

    private func saveRemoteToken() {
        do {
            try secrets.save(remoteToken, account: PracticeSecretStore.remoteJupyterTokenAccount)
            remoteToken = ""
            hasRemoteToken = true
            remoteTestResult = String(localized: "Token saved.", bundle: bundle)
        } catch {
            remoteTestResult = error.localizedDescription
        }
    }

    private func testRemote() async {
        if !remoteToken.isEmpty { saveRemoteToken() }
        isTestingRemote = true
        defer { isTestingRemote = false }
        let text = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text.hasSuffix("/") ? text : text + "/"),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            remoteTestResult = JupyterClientError.invalidServerURL.localizedDescription
            return
        }
        let token = (try? secrets.load(account: PracticeSecretStore.remoteJupyterTokenAccount)) ?? nil
        let endpoint = JupyterServerEndpoint.token(token, baseURL: url)
        var request = URLRequest(url: endpoint.url("api/kernelspecs"))
        request.timeoutInterval = 10
        for (name, value) in (try? await endpoint.headers()) ?? [:] {
            request.setValue(value, forHTTPHeaderField: name)
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                remoteTestResult = JupyterClientError.http(status: status, message: "").localizedDescription
                return
            }
            let json = try? JSONDecoder().decode(PracticeJSON.self, from: data)
            let kernels = json?["kernelspecs"]?.objectValue?.keys.sorted().joined(separator: ", ") ?? ""
            remoteTestResult = AppLocalization.format("Connected. Kernels: %@", bundle: bundle, kernels)
        } catch {
            remoteTestResult = error.localizedDescription
        }
    }

    // MARK: - Colab

    @ViewBuilder
    private var colabSections: some View {
        Section {
            LabeledContent(String(localized: "Client ID", bundle: bundle)) {
                SettingsPlainTextField("…apps.googleusercontent.com", text: $clientID, accessibilityLabel: String(localized: "Client ID", bundle: bundle))
            }
            LabeledContent(String(localized: "Client Secret", bundle: bundle)) {
                SettingsSecureTextField(
                    text: $clientSecret,
                    placeholder: account.hasClientSecret ? String(localized: "Saved", bundle: bundle) : "",
                    accessibilityLabel: String(localized: "Client Secret", bundle: bundle)
                )
            }
            LabeledContent {
                SettingsPlainTextField(String(localized: "Optional", bundle: bundle), text: $quotaProject, accessibilityLabel: String(localized: "Quota Project", bundle: bundle))
            } label: {
                ReadPaperInfoLabel(
                    String(localized: "Quota Project", bundle: bundle),
                    message: String(localized: "The Google Cloud project ID billed for Colab API quota (sent as x-goog-user-project). Leave empty to use the OAuth client's project.", bundle: bundle)
                )
            }
            if let clientSaveMessage {
                Text(clientSaveMessage).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button(String(localized: "Open Google Cloud Console", bundle: bundle)) {
                    NSWorkspace.shared.open(URL(string: "https://console.cloud.google.com/apis/credentials")!)
                }
                .readPaperPillButtonStyle()
                Spacer()
                Button(String(localized: "Save Client", bundle: bundle)) {
                    saveClient()
                }
                .readPaperPillButtonStyle(prominent: true)
                .disabled(clientID.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text("Google OAuth Client", bundle: bundle)
        } footer: {
            Text("Colab runs under your own Google Cloud project: enable the Colab API there, set up the OAuth consent screen (add yourself as a test user), and create an OAuth client of type Desktop app. Paste its client ID and secret here.", bundle: bundle)
                .foregroundStyle(.secondary)
        }

        Section {
            if account.isSignedIn {
                LabeledContent(String(localized: "Account", bundle: bundle)) {
                    Text(account.email ?? String(localized: "Signed in", bundle: bundle))
                        .textSelection(.enabled)
                }
                if let subscriptionTier {
                    LabeledContent(String(localized: "Subscription", bundle: bundle), value: tierName(subscriptionTier))
                }
                Picker(String(localized: "Machine", bundle: bundle), selection: $colabSpecRawValue) {
                    let options = specOptions.isEmpty ? [ColabRuntimeSpecOption(spec: .cpu, isEligible: true)] : specOptions
                    ForEach(options, id: \.spec) { option in
                        Text(option.isEligible
                             ? option.spec.displayName
                             : AppLocalization.format("%@ (not available)", bundle: bundle, option.spec.displayName))
                            .tag(option.spec.storageValue)
                    }
                    if !options.contains(where: { $0.spec.storageValue == colabSpecRawValue }),
                       let current = ColabRuntimeSpec(storageValue: colabSpecRawValue) {
                        Text(current.displayName).tag(colabSpecRawValue)
                    }
                }
                if let colabMessage {
                    Text(colabMessage).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                HStack {
                    Button(String(localized: "Sign Out", bundle: bundle), role: .destructive) {
                        Task {
                            await PracticeCenter.shared.disconnect()
                            await account.signOut()
                        }
                    }
                    .readPaperPillButtonStyle()
                    Spacer()
                    Button(String(localized: "Release Runtime", bundle: bundle)) {
                        Task {
                            await PracticeCenter.shared.releaseColabRuntime()
                            colabMessage = String(localized: "The Colab runtime was released.", bundle: bundle)
                        }
                    }
                    .readPaperPillButtonStyle()
                    Button(String(localized: "Refresh", bundle: bundle)) {
                        Task { await loadColabInfo() }
                    }
                    .readPaperPillButtonStyle()
                    .disabled(isLoadingSpecs)
                }
            } else {
                switch account.signInState {
                case .waitingForBrowser, .finishing:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(account.signInState == .finishing
                             ? String(localized: "Finishing sign-in…", bundle: bundle)
                             : String(localized: "Continue in your browser…", bundle: bundle))
                        Spacer()
                        Button(String(localized: "Cancel", bundle: bundle)) { account.cancelSignIn() }
                            .readPaperPillButtonStyle()
                    }
                case .idle:
                    HStack {
                        Spacer()
                        Button(String(localized: "Sign In with Google…", bundle: bundle)) {
                            saveClient()
                            account.signIn()
                        }
                        .readPaperPillButtonStyle(prominent: true)
                        .disabled(account.clientID.isEmpty && clientID.isEmpty)
                    }
                }
            }
            if let error = account.lastError {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
        } header: {
            Text("Google Colab", bundle: bundle)
        } footer: {
            Text("Freddie asks Colab for a runtime when you first run a cell and keeps it until you release it or Colab reclaims it after a while without use. Free accounts get CPU and, when available, T4 GPUs.", bundle: bundle)
                .foregroundStyle(.secondary)
        }
        .task(id: account.isSignedIn) {
            if account.isSignedIn { await loadColabInfo() }
        }
    }

    private func saveClient() {
        do {
            try account.saveClient(clientID: clientID, clientSecret: clientSecret)
            clientSecret = ""
            clientSaveMessage = String(localized: "OAuth client saved.", bundle: bundle)
        } catch {
            clientSaveMessage = error.localizedDescription
        }
    }

    private func loadColabInfo() async {
        isLoadingSpecs = true
        defer { isLoadingSpecs = false }
        let client = account.colabClient()
        do {
            async let specs = client.listRuntimeSpecs()
            async let tier = client.subscriptionTier()
            specOptions = try await specs.sorted { lhs, rhs in
                if lhs.isEligible != rhs.isEligible { return lhs.isEligible }
                return lhs.spec.displayName < rhs.spec.displayName
            }
            subscriptionTier = try? await tier
            colabMessage = nil
        } catch {
            colabMessage = error.localizedDescription
        }
    }

    private func tierName(_ tier: String) -> String {
        switch tier {
        case "SUBSCRIPTION_TIER_FREE": return String(localized: "Free", bundle: bundle)
        case "SUBSCRIPTION_TIER_PRO": return "Colab Pro"
        case "SUBSCRIPTION_TIER_PRO_PLUS": return "Colab Pro+"
        default: return tier
        }
    }
}
