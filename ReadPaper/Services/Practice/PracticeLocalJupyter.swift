#if os(macOS)
import AppKit
import Darwin
import Foundation
import Observation

/// The Python environment and Jupyter server for running practice code on this Mac.
/// The environment is a uv-managed venv under `Tools/Practice`, separate from the
/// reader's own Python; the server listens on `127.0.0.1` with a random token.
@MainActor
@Observable
final class PracticeLocalJupyter {
    enum State: Equatable {
        case stopped
        case preparing(String)
        case running
        case failed(String)
    }

    /// Packages every practice environment gets. `%pip install` in a cell adds more.
    static let basePackages = ["jupyter_server", "ipykernel", "numpy", "matplotlib", "pandas"]
    static let pythonVersion = "3.12"

    static let shared = PracticeLocalJupyter()

    private(set) var state: State = .stopped

    @ObservationIgnored private let fileStore: PaperFileStore
    @ObservationIgnored private let runner: ProcessRunner
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var endpoint: JupyterServerEndpoint?
    @ObservationIgnored private var startTask: Task<JupyterServerEndpoint, Error>?
    @ObservationIgnored private var outputTail = PracticeOutputTail()
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?

    init(
        fileStore: PaperFileStore = PaperFileStore(),
        runner: ProcessRunner = ProcessRunner(),
        defaults: UserDefaults = .standard
    ) {
        self.fileStore = fileStore
        self.runner = runner
        self.defaults = defaults
    }

    var toolRoot: URL {
        get throws { try fileStore.toolDirectory.appendingPathComponent("Practice", isDirectory: true) }
    }

    var venvDirectory: URL {
        get throws { try toolRoot.appendingPathComponent("venv", isDirectory: true) }
    }

    var pythonURL: URL {
        get throws { try venvDirectory.appendingPathComponent("bin/python") }
    }

    private var markerURL: URL {
        get throws { try toolRoot.appendingPathComponent("environment.json") }
    }

    /// Packages already installed into the environment, from its marker file.
    var installedPackages: Set<String> {
        guard let url = try? markerURL,
              let data = try? Data(contentsOf: url),
              let json = try? JSONDecoder().decode(PracticeJSON.self, from: data),
              case .array(let items) = json["packages"] else { return [] }
        return Set(items.compactMap(\.stringValue))
    }

    var isEnvironmentInstalled: Bool {
        guard let python = try? pythonURL else { return false }
        return FileManager.default.isExecutableFile(atPath: python.path)
            && installedPackages.isSuperset(of: Self.basePackages)
    }

    /// A running server's endpoint, starting the environment and server if needed.
    func start(notebookRoot: URL) async throws -> JupyterServerEndpoint {
        if let endpoint, process?.isRunning == true { return endpoint }
        if let startTask { return try await startTask.value }
        let task = Task { try await self.launch(notebookRoot: notebookRoot) }
        startTask = task
        defer { startTask = nil }
        do {
            let endpoint = try await task.value
            self.endpoint = endpoint
            state = .running
            return endpoint
        } catch is CancellationError {
            state = .stopped
            throw CancellationError()
        } catch {
            state = .failed(error.localizedDescription)
            throw error
        }
    }

    func stop() {
        startTask?.cancel()
        process?.terminate()
        process = nil
        endpoint = nil
        state = .stopped
    }

    /// Installs or updates the environment without starting the server.
    func prepareEnvironment() async {
        guard startTask == nil else { return }
        do {
            try await ensureEnvironment()
            state = process?.isRunning == true ? .running : .stopped
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Removes the environment; the next run installs it again.
    func removeEnvironment() throws {
        stop()
        let root = try toolRoot
        for name in ["venv", "environment.json"] {
            let url = root.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    // MARK: - Environment

    func environmentVariables() throws -> [String: String] {
        let root = try toolRoot
        let venvBin = try venvDirectory.appendingPathComponent("bin", isDirectory: true)
        let jupyter = root.appendingPathComponent("jupyter", isDirectory: true)
        return [
            "UV_PYTHON_INSTALL_DIR": root.appendingPathComponent("python", isDirectory: true).path,
            "UV_CACHE_DIR": root.appendingPathComponent("cache", isDirectory: true).path,
            // `!pip` and `%pip` in a cell install into the practice environment.
            "PATH": "\(venvBin.path):/usr/bin:/bin:/usr/sbin:/sbin",
            "VIRTUAL_ENV": try venvDirectory.path,
            "JUPYTER_CONFIG_DIR": jupyter.appendingPathComponent("config").path,
            "JUPYTER_DATA_DIR": jupyter.appendingPathComponent("data").path,
            "JUPYTER_RUNTIME_DIR": jupyter.appendingPathComponent("runtime").path,
            "IPYTHONDIR": jupyter.appendingPathComponent("ipython").path,
            "MPLCONFIGDIR": jupyter.appendingPathComponent("matplotlib").path,
            "PYTHONUNBUFFERED": "1",
            "PYTHONNOUSERSITE": "1",
        ]
    }

    private func ensureEnvironment() async throws {
        let root = try toolRoot
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let wanted = Self.basePackages + PracticePreferences.extraPackages(defaults)
        let python = try pythonURL
        let hasVenv = FileManager.default.isExecutableFile(atPath: python.path)
        let missing = wanted.filter { !installedPackages.contains($0) }
        guard !hasVenv || !missing.isEmpty else { return }

        let uv = try await locateOrInstallUV()
        let environment = try environmentVariables()
        if !hasVenv {
            state = .preparing(AppLocalization.format("Creating a Python %@ environment…", Self.pythonVersion))
            try await run(uv, ["venv", "--seed", "--python", Self.pythonVersion, try venvDirectory.path], environment)
        }
        let toInstall = hasVenv ? missing : wanted
        state = .preparing(AppLocalization.format("Installing %@…", toInstall.joined(separator: ", ")))
        try await run(uv, ["pip", "install", "--python", python.path] + toInstall, environment)

        let packages = Array(installedPackages.union(toInstall)).sorted()
        let marker = PracticeJSON.object([
            "python": .string(Self.pythonVersion),
            "packages": .array(packages.map(PracticeJSON.string)),
        ])
        try JSONEncoder().encode(marker).write(to: try markerURL, options: .atomic)
    }

    private func run(_ executable: URL, _ arguments: [String], _ environment: [String: String]) async throws {
        let result = try await runner.run(
            executableURL: executable,
            arguments: arguments,
            environment: environment,
            currentDirectoryURL: try toolRoot
        )
        guard result.exitCode == 0 else {
            throw PracticeRuntimeError.setupFailed(String(result.combinedOutput.suffix(1200)))
        }
    }

    /// The uv already used for BabelDOC, one on the system, or a fresh install.
    private func locateOrInstallUV() async throws -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            try toolRoot.appendingPathComponent("bin/uv"),
            try fileStore.toolDirectory.appendingPathComponent("BabelDOC/bin/uv"),
            home.appendingPathComponent(".local/bin/uv"),
            home.appendingPathComponent(".cargo/bin/uv"),
            URL(fileURLWithPath: "/opt/homebrew/bin/uv"),
            URL(fileURLWithPath: "/usr/local/bin/uv"),
        ]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
            return found
        }
        state = .preparing(AppLocalization.localized("Installing uv…"))
        let bin = try toolRoot.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = "curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR='\(bin.path)' INSTALLER_NO_MODIFY_PATH=1 sh"
        try await run(URL(fileURLWithPath: "/bin/sh"), ["-c", script], ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"])
        let uv = bin.appendingPathComponent("uv")
        guard FileManager.default.isExecutableFile(atPath: uv.path) else {
            throw PracticeRuntimeError.setupFailed(AppLocalization.localized("uv was not installed."))
        }
        return uv
    }

    // MARK: - Server

    /// Runs `jupyter_server` from the practice environment. The launcher exits when
    /// Freddie does, even after a crash, so no server is left behind; kernels follow
    /// their server through `JPY_PARENT_PID`.
    nonisolated static let launcherScript = """
    import os, sys, threading, time
    parent = os.getppid()
    def watch():
        while True:
            time.sleep(2)
            if os.getppid() != parent:
                os._exit(0)
    threading.Thread(target=watch, daemon=True).start()
    from jupyter_server.serverapp import main
    sys.exit(main())
    """

    /// The token goes in `JUPYTER_TOKEN`, not the arguments, so it does not show in `ps`.
    nonisolated static func serverArguments(port: UInt16, rootDirectory: URL) -> [String] {
        [
            "-c", launcherScript,
            "--ServerApp.ip=127.0.0.1",
            "--ServerApp.port=\(port)",
            "--ServerApp.port_retries=0",
            "--ServerApp.open_browser=False",
            "--ServerApp.allow_remote_access=False",
            "--ServerApp.root_dir=\(rootDirectory.path)",
        ]
    }

    private func launch(notebookRoot: URL) async throws -> JupyterServerEndpoint {
        try await ensureEnvironment()
        try Task.checkCancellation()
        state = .preparing(AppLocalization.localized("Starting the local Jupyter server…"))
        try FileManager.default.createDirectory(at: notebookRoot, withIntermediateDirectories: true)

        let port = try Self.freeLoopbackPort()
        let token = (0..<4).map { _ in String(UInt64.random(in: .min ... .max), radix: 16) }.joined()
        let process = Process()
        process.executableURL = try pythonURL
        process.arguments = Self.serverArguments(port: port, rootDirectory: notebookRoot)
        var environment = ProcessInfo.processInfo.environment.merging(try environmentVariables()) { _, new in new }
        environment["JUPYTER_TOKEN"] = token
        process.environment = environment
        process.currentDirectoryURL = notebookRoot
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let tail = outputTail
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                tail.append(String(decoding: data, as: UTF8.self))
            }
        }
        try process.run()
        self.process = process
        observeTermination()

        let endpoint = JupyterServerEndpoint.token(token, baseURL: URL(string: "http://127.0.0.1:\(port)/")!)
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            try Task.checkCancellation()
            guard process.isRunning else {
                throw PracticeRuntimeError.serverExited(tail.text)
            }
            if await Self.isReady(endpoint) { return endpoint }
            try await Task.sleep(for: .milliseconds(300))
        }
        process.terminate()
        throw PracticeRuntimeError.serverExited(tail.text)
    }

    private static func isReady(_ endpoint: JupyterServerEndpoint) async -> Bool {
        var request = URLRequest(url: endpoint.url("api/status"))
        request.timeoutInterval = 2
        for (name, value) in (try? await endpoint.headers()) ?? [:] {
            request.setValue(value, forHTTPHeaderField: name)
        }
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return http.statusCode == 200
    }

    private func observeTermination() {
        guard terminationObserver == nil else { return }
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.process?.terminate()
            }
        }
    }

    /// Asks the system for an unused port on the loopback interface.
    nonisolated static func freeLoopbackPort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw PracticeRuntimeError.noFreePort }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { throw PracticeRuntimeError.noFreePort }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &length)
            }
        }
        guard named == 0 else { throw PracticeRuntimeError.noFreePort }
        return UInt16(bigEndian: address.sin_port)
    }
}

/// The last lines a process printed, for error messages.
final class PracticeOutputTail: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""

    func append(_ text: String) {
        lock.lock()
        buffer += text
        if buffer.count > 6000 { buffer = String(buffer.suffix(4000)) }
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(buffer.suffix(1500))
    }
}

enum PracticeRuntimeError: LocalizedError, Equatable {
    case setupFailed(String)
    case serverExited(String)
    case noFreePort
    case remoteNotConfigured
    case colabNotSignedIn

    var errorDescription: String? {
        switch self {
        case .setupFailed(let output):
            return AppLocalization.format("Setting up the Python environment failed:\n%@", output)
        case .serverExited(let output):
            return AppLocalization.format("The local Jupyter server did not start:\n%@", output)
        case .noFreePort:
            return AppLocalization.localized("No free local port was found for the Jupyter server.")
        case .remoteNotConfigured:
            return AppLocalization.localized("Enter the address of your Jupyter server in Settings › Artifacts.")
        case .colabNotSignedIn:
            return AppLocalization.localized("Sign in with Google in Settings › Artifacts to run code on Colab.")
        }
    }
}
#endif
