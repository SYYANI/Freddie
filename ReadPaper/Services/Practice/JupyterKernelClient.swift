import Foundation

/// A Jupyter server Freddie can start kernels on: the local one it launched, a remote
/// server, or a Colab runtime. Headers are fetched per request so a Colab proxy token can
/// be refreshed before it expires.
struct JupyterServerEndpoint: Sendable {
    var baseURL: URL
    var headers: @Sendable () async throws -> [String: String]
    /// The kernel's working directory, relative to the server's root.
    var kernelPath: String?

    init(
        baseURL: URL,
        kernelPath: String? = nil,
        headers: @escaping @Sendable () async throws -> [String: String]
    ) {
        self.baseURL = baseURL
        self.kernelPath = kernelPath
        self.headers = headers
    }

    /// A server that takes a Jupyter token (`Authorization: token …`).
    static func token(_ token: String?, baseURL: URL, kernelPath: String? = nil) -> JupyterServerEndpoint {
        JupyterServerEndpoint(baseURL: baseURL, kernelPath: kernelPath) {
            guard let token, !token.isEmpty else { return [:] }
            return ["Authorization": "token \(token)"]
        }
    }

    func url(_ path: String) -> URL {
        path.split(separator: "/").reduce(baseURL) { $0.appendingPathComponent(String($1)) }
    }

    /// The kernel channels WebSocket (`ws`/`wss` on the same host and path prefix).
    func channelsURL(kernelID: String, sessionID: String) -> URL? {
        guard var components = URLComponents(
            url: url("api/kernels/\(kernelID)/channels"),
            resolvingAgainstBaseURL: false
        ) else { return nil }
        switch components.scheme?.lowercased() {
        case "https": components.scheme = "wss"
        case "http": components.scheme = "ws"
        default: return nil
        }
        components.queryItems = [URLQueryItem(name: "session_id", value: sessionID)]
        return components.url
    }
}

/// What a running execution reports as it goes.
enum JupyterExecutionEvent: Equatable, Sendable {
    case started(executionCount: Int)
    case output(PracticeCellOutput)
    /// `update_display_data`: replace the output with this display id.
    case updateDisplay(PracticeCellOutput)
    /// `clear_output`; with `wait`, clear just before the next output arrives.
    case clear(wait: Bool)
}

struct JupyterExecutionReply: Equatable, Sendable {
    enum Status: String, Sendable {
        case ok
        case error
        case aborted
    }

    var status: Status
    var executionCount: Int?
}

enum JupyterClientError: LocalizedError, Equatable {
    case http(status: Int, message: String)
    case invalidResponse
    case notConnected
    case connectionClosed
    case kernelRestarted
    case invalidServerURL

    var errorDescription: String? {
        switch self {
        case .http(let status, let message):
            let detail = message.isEmpty ? "" : " \(message)"
            return AppLocalization.format("The Jupyter server answered with HTTP %lld.%@", status, detail)
        case .invalidResponse:
            return AppLocalization.localized("The Jupyter server sent a response Freddie cannot read.")
        case .notConnected:
            return AppLocalization.localized("No kernel is running. Connect a runtime first.")
        case .connectionClosed:
            return AppLocalization.localized("The connection to the kernel was closed.")
        case .kernelRestarted:
            return AppLocalization.localized("The kernel restarted before the cell finished.")
        case .invalidServerURL:
            return AppLocalization.localized("The Jupyter server address is not a valid http or https URL.")
        }
    }
}

/// A text WebSocket, behind a protocol so tests can drive the client without a server.
protocol JupyterSocket: AnyObject, Sendable {
    func send(_ text: String) async throws
    /// The next text frame; throws once the socket is closed.
    func receive() async throws -> String
    func sendPing() async throws
    func close()
}

/// Network access for the client. The default uses `URLSession`.
struct JupyterTransport: Sendable {
    var perform: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    var openSocket: @Sendable (URLRequest) -> any JupyterSocket

    static func urlSession(_ session: URLSession = .shared) -> JupyterTransport {
        JupyterTransport(
            perform: { request in
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw JupyterClientError.invalidResponse }
                return (data, http)
            },
            openSocket: { request in
                URLSessionJupyterSocket(task: session.webSocketTask(with: request))
            }
        )
    }
}

final class URLSessionJupyterSocket: JupyterSocket, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    init(task: URLSessionWebSocketTask) {
        self.task = task
        // Plots arrive as base64 PNG inside one message; the 1 MB default is too small.
        task.maximumMessageSize = 64 * 1024 * 1024
        task.resume()
    }

    func send(_ text: String) async throws {
        try await task.send(.string(text))
    }

    func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: throw JupyterClientError.invalidResponse
        }
    }

    func sendPing() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
    }
}

/// Jupyter messaging protocol 5.x over the server's kernel WebSocket, using the JSON
/// text framing every Jupyter server (and the Colab runtime proxy) accepts.
enum JupyterWire {
    static let protocolVersion = "5.3"

    static func message(
        type: String,
        channel: String,
        content: [String: PracticeJSON],
        sessionID: String,
        messageID: String = UUID().uuidString,
        date: Date = Date()
    ) -> [String: PracticeJSON] {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return [
            "header": .object([
                "msg_id": .string(messageID),
                "msg_type": .string(type),
                "username": .string("freddie"),
                "session": .string(sessionID),
                "date": .string(formatter.string(from: date)),
                "version": .string(protocolVersion),
            ]),
            "parent_header": .object([:]),
            "metadata": .object([:]),
            "content": .object(content),
            "channel": .string(channel),
            "buffers": .array([]),
        ]
    }

    static func executeRequest(
        code: String,
        storeHistory: Bool,
        sessionID: String,
        messageID: String
    ) -> [String: PracticeJSON] {
        message(
            type: "execute_request",
            channel: "shell",
            content: [
                "code": .string(code),
                "silent": .bool(false),
                "store_history": .bool(storeHistory),
                "user_expressions": .object([:]),
                "allow_stdin": .bool(false),
                "stop_on_error": .bool(true),
            ],
            sessionID: sessionID,
            messageID: messageID
        )
    }

    static func encode(_ message: [String: PracticeJSON]) throws -> String {
        let data = try JSONEncoder().encode(PracticeJSON.object(message))
        return String(decoding: data, as: UTF8.self)
    }

    /// A message received from the kernel, reduced to what the client routes on.
    struct Incoming: Equatable {
        var channel: String
        var type: String
        var parentID: String?
        var content: [String: PracticeJSON]
    }

    static func decode(_ text: String) -> Incoming? {
        guard let json = try? JSONDecoder().decode(PracticeJSON.self, from: Data(text.utf8)),
              let object = json.objectValue,
              let header = object["header"]?.objectValue,
              let type = header["msg_type"]?.stringValue else { return nil }
        return Incoming(
            channel: object["channel"]?.stringValue ?? "",
            type: type,
            parentID: object["parent_header"]?["msg_id"]?.stringValue,
            content: object["content"]?.objectValue ?? [:]
        )
    }

    /// Turns an IOPub message into an execution event; nil for messages a cell ignores.
    static func event(for message: Incoming) -> JupyterExecutionEvent? {
        let content = message.content
        let displayID = content["transient"]?["display_id"]?.stringValue
        switch message.type {
        case "execute_input":
            return content["execution_count"]?.intValue.map { .started(executionCount: $0) }
        case "stream":
            return .output(PracticeCellOutput(.stream(
                name: content["name"]?.stringValue ?? "stdout",
                text: content["text"]?.multilineText ?? ""
            )))
        case "display_data", "execute_result", "update_display_data":
            let output = PracticeCellOutput(
                .display(
                    data: content["data"]?.objectValue ?? [:],
                    metadata: content["metadata"]?.objectValue ?? [:],
                    executionCount: message.type == "execute_result"
                        ? (content["execution_count"]?.intValue ?? 0) : nil
                ),
                displayID: displayID
            )
            return message.type == "update_display_data" ? .updateDisplay(output) : .output(output)
        case "error":
            var traceback: [String] = []
            if case .array(let lines) = content["traceback"] {
                traceback = lines.compactMap(\.stringValue)
            }
            return .output(PracticeCellOutput(.error(
                name: content["ename"]?.stringValue ?? "Error",
                value: content["evalue"]?.stringValue ?? "",
                traceback: traceback
            )))
        case "clear_output":
            if case .bool(let wait) = content["wait"] { return .clear(wait: wait) }
            return .clear(wait: false)
        default:
            return nil
        }
    }
}

/// One kernel on a Jupyter server: starts it, runs code on it, and interrupts,
/// restarts or shuts it down. Executions are matched to replies by message id, so
/// several can be queued; the kernel runs them in order.
actor JupyterKernelClient {
    private struct PendingExecution {
        var onEvent: @Sendable (JupyterExecutionEvent) async -> Void
        var continuation: CheckedContinuation<JupyterExecutionReply, Error>
        var reply: JupyterExecutionReply?
        var isIdle = false
    }

    let endpoint: JupyterServerEndpoint
    private let transport: JupyterTransport
    private let sessionID = UUID().uuidString
    private(set) var kernelID: String?
    private var socket: (any JupyterSocket)?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var pending: [String: PendingExecution] = [:]

    init(endpoint: JupyterServerEndpoint, transport: JupyterTransport = .urlSession()) {
        self.endpoint = endpoint
        self.transport = transport
    }

    var isConnected: Bool {
        socket != nil
    }

    /// Starts a kernel, or attaches to `existingKernelID` when it is still running.
    func start(kernelName: String = "python3", existingKernelID: String? = nil) async throws {
        if let existingKernelID, try await kernelExists(existingKernelID) {
            kernelID = existingKernelID
        } else {
            var body: [String: PracticeJSON] = ["name": .string(kernelName)]
            if let path = endpoint.kernelPath { body["path"] = .string(path) }
            let data = try await send("POST", "api/kernels", body: .object(body))
            guard let json = try? JSONDecoder().decode(PracticeJSON.self, from: data),
                  let id = json["id"]?.stringValue else { throw JupyterClientError.invalidResponse }
            kernelID = id
        }
        try await openChannels()
    }

    func execute(
        _ code: String,
        storeHistory: Bool = true,
        onEvent: @escaping @Sendable (JupyterExecutionEvent) async -> Void
    ) async throws -> JupyterExecutionReply {
        guard let socket else { throw JupyterClientError.notConnected }
        let messageID = UUID().uuidString
        let text = try JupyterWire.encode(JupyterWire.executeRequest(
            code: code,
            storeHistory: storeHistory,
            sessionID: sessionID,
            messageID: messageID
        ))
        return try await withCheckedThrowingContinuation { continuation in
            pending[messageID] = PendingExecution(onEvent: onEvent, continuation: continuation)
            Task {
                do {
                    try await socket.send(text)
                } catch {
                    self.fail(messageID, with: error)
                }
            }
        }
    }

    func interrupt() async throws {
        guard let kernelID else { throw JupyterClientError.notConnected }
        _ = try await send("POST", "api/kernels/\(kernelID)/interrupt", body: nil)
    }

    /// Restarts the kernel: variables are lost and queued cells are abandoned.
    func restart() async throws {
        guard let kernelID else { throw JupyterClientError.notConnected }
        _ = try await send("POST", "api/kernels/\(kernelID)/restart", body: nil)
        failAll(with: JupyterClientError.kernelRestarted)
        closeChannels()
        try await openChannels()
    }

    /// Closes the connection and, unless `keepsKernel`, shuts the kernel down.
    func shutdown(keepsKernel: Bool = false) async {
        closeChannels()
        failAll(with: CancellationError())
        if !keepsKernel, let kernelID {
            _ = try? await send("DELETE", "api/kernels/\(kernelID)", body: nil)
        }
        kernelID = nil
    }

    // MARK: - REST

    private func kernelExists(_ id: String) async throws -> Bool {
        do {
            _ = try await send("GET", "api/kernels/\(id)", body: nil)
            return true
        } catch JupyterClientError.http(let status, _) where status == 404 {
            return false
        }
    }

    @discardableResult
    private func send(_ method: String, _ path: String, body: PracticeJSON?) async throws -> Data {
        var request = URLRequest(url: endpoint.url(path))
        request.httpMethod = method
        request.timeoutInterval = 60
        for (name, value) in try await endpoint.headers() {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await transport.perform(request)
        guard (200..<300).contains(response.statusCode) else {
            let message = (try? JSONDecoder().decode(PracticeJSON.self, from: data))?["message"]?.stringValue
                ?? String(decoding: data.prefix(300), as: UTF8.self)
            throw JupyterClientError.http(status: response.statusCode, message: message)
        }
        return data
    }

    // MARK: - Channels

    private func openChannels() async throws {
        guard let kernelID, let url = endpoint.channelsURL(kernelID: kernelID, sessionID: sessionID) else {
            throw JupyterClientError.invalidServerURL
        }
        var request = URLRequest(url: url)
        for (name, value) in try await endpoint.headers() {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let socket = transport.openSocket(request)
        self.socket = socket
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let text = try await socket.receive()
                    await self?.handle(text)
                } catch {
                    await self?.socketClosed(socket)
                    return
                }
            }
        }
        // Proxies (Colab's included) drop WebSockets that stay silent for a while.
        pingTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                guard !Task.isCancelled else { return }
                try? await socket.sendPing()
            }
        }
    }

    private func closeChannels() {
        receiveTask?.cancel()
        pingTask?.cancel()
        receiveTask = nil
        pingTask = nil
        socket?.close()
        socket = nil
    }

    private func socketClosed(_ closed: any JupyterSocket) {
        guard socket === closed else { return }
        closeChannels()
        failAll(with: JupyterClientError.connectionClosed)
    }

    private func handle(_ text: String) async {
        guard let message = JupyterWire.decode(text),
              let parentID = message.parentID,
              var execution = pending[parentID] else { return }

        switch (message.channel, message.type) {
        case ("shell", "execute_reply"):
            let status = message.content["status"]?.stringValue.flatMap(JupyterExecutionReply.Status.init) ?? .error
            execution.reply = JupyterExecutionReply(
                status: status,
                executionCount: message.content["execution_count"]?.intValue
            )
        case (_, "status"):
            if message.content["execution_state"]?.stringValue == "idle" {
                execution.isIdle = true
            }
        default:
            if let event = JupyterWire.event(for: message) {
                await execution.onEvent(event)
            }
            // The callback may have suspended; another message could have finished it.
            guard let current = pending[parentID] else { return }
            execution = current
        }

        // Output can still follow the reply, so wait for idle as well.
        if let reply = execution.reply, execution.isIdle {
            pending[parentID] = nil
            execution.continuation.resume(returning: reply)
        } else {
            pending[parentID] = execution
        }
    }

    private func fail(_ messageID: String, with error: Error) {
        guard let execution = pending.removeValue(forKey: messageID) else { return }
        execution.continuation.resume(throwing: error)
    }

    private func failAll(with error: Error) {
        let executions = pending
        pending = [:]
        for execution in executions.values {
            execution.continuation.resume(throwing: error)
        }
    }
}
