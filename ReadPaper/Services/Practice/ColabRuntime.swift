import Foundation

/// `RuntimeSpec.Key` of the Colab API: which machine to assign.
struct ColabRuntimeSpec: Codable, Hashable, Sendable {
    var variant: String
    var accelerator: String
    var shape: String

    static let cpu = ColabRuntimeSpec(variant: "VARIANT_CPU", accelerator: "NONE", shape: "SHAPE_STANDARD")

    /// "CPU", "T4 GPU", "v5e-1 TPU · High RAM".
    var displayName: String {
        let kind: String
        switch variant {
        case "VARIANT_GPU": kind = accelerator == "NONE" ? "GPU" : "\(accelerator) GPU"
        case "VARIANT_TPU": kind = accelerator == "NONE" ? "TPU" : "\(accelerator) TPU"
        default: kind = "CPU"
        }
        return shape == "SHAPE_HIGHMEM"
            ? "\(kind) · \(AppLocalization.localized("High RAM"))"
            : kind
    }

    var storageValue: String {
        [variant, accelerator, shape].joined(separator: "|")
    }

    init(variant: String, accelerator: String, shape: String) {
        self.variant = variant
        self.accelerator = accelerator
        self.shape = shape
    }

    init?(storageValue: String) {
        let parts = storageValue.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0].hasPrefix("VARIANT_") else { return nil }
        self.init(variant: parts[0], accelerator: parts[1], shape: parts[2])
    }
}

struct ColabRuntimeSpecOption: Hashable, Sendable {
    var spec: ColabRuntimeSpec
    /// Whether this account may assign it now (subscription tier, quota).
    var isEligible: Bool
}

/// `Runtime.connectionInfo`: a Jupyter server behind Colab's proxy. The token is
/// short-lived and is sent as `X-Colab-Runtime-Proxy-Token`.
struct ColabConnectionInfo: Equatable, Sendable {
    var url: URL
    var token: String
    var expireTime: Date?

    func needsRefresh(at date: Date = Date(), margin: TimeInterval = 300) -> Bool {
        guard let expireTime else { return false }
        return expireTime.timeIntervalSince(date) < margin
    }
}

struct ColabRuntimeRecord: Equatable, Sendable {
    var name: String
    var spec: ColabRuntimeSpec?
    var connection: ColabConnectionInfo?
}

enum ColabAPIError: LocalizedError, Equatable {
    case http(status: Int, code: String?, reason: String?, message: String)
    case operationFailed(code: Int, reason: String?, message: String)
    case operationTimedOut
    case missingConnectionInfo
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .http(let status, let code, let reason, let message):
            let tag = [code, reason].compactMap { $0 }.joined(separator: " · ")
            return AppLocalization.format("Colab API error (HTTP %lld%@): %@", status, tag.isEmpty ? "" : ", \(tag)", message)
        case .operationFailed(_, let reason, let message):
            let tag = reason.map { " (\($0))" } ?? ""
            return AppLocalization.format("Colab could not assign a runtime%@: %@", tag, message)
        case .operationTimedOut:
            return AppLocalization.localized("Colab did not finish assigning a runtime in time. Try again in a moment.")
        case .missingConnectionInfo:
            return AppLocalization.localized("The Colab runtime has no connection information yet.")
        case .invalidResponse:
            return AppLocalization.localized("The Colab API sent a response Freddie cannot read.")
        }
    }

    /// Google's `FAILED_PRECONDITION` and `RESOURCE_EXHAUSTED`: no machine of this kind now.
    var isCapacityRefusal: Bool {
        switch self {
        case .operationFailed(let code, _, _): return code == 9 || code == 8
        case .http(_, let code, _, _): return code == "FAILED_PRECONDITION" || code == "RESOURCE_EXHAUSTED"
        default: return false
        }
    }
}

/// The Colab REST API (`colaboratory.googleapis.com`). It assigns and releases
/// runtimes; code runs over the standard Jupyter API at the runtime's `connectionInfo`.
struct ColabAPIClient: Sendable {
    static let baseURL = URL(string: "https://colaboratory.googleapis.com")!

    var accessToken: @Sendable () async throws -> String
    /// Optional Google Cloud project billed for quota (`x-goog-user-project`).
    var quotaProject: String?
    var perform: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse) = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ColabAPIError.invalidResponse }
        return (data, http)
    }
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var now: @Sendable () -> Date = { Date() }

    func listRuntimeSpecs() async throws -> [ColabRuntimeSpecOption] {
        let json = try await send("GET", "v1beta/runtimespecs")
        guard case .array(let items) = json["runtimeSpecs"] else { return [] }
        return items.compactMap { item in
            guard let key = item["key"], let spec = Self.spec(from: key) else { return nil }
            if case .bool(let eligible) = item["eligible"] {
                return ColabRuntimeSpecOption(spec: spec, isEligible: eligible)
            }
            return ColabRuntimeSpecOption(spec: spec, isEligible: false)
        }
    }

    /// `SUBSCRIPTION_TIER_FREE`, `…_PRO` or `…_PRO_PLUS`.
    func subscriptionTier() async throws -> String? {
        try await send("GET", "v1beta/subscription")["tier"]?.stringValue
    }

    func listRuntimes() async throws -> [ColabRuntimeRecord] {
        let json = try await send("GET", "v1beta/runtimes")
        guard case .array(let items) = json["runtimes"] else { return [] }
        return items.compactMap { Self.runtime(from: $0, dateParser: Self.parseDate) }
    }

    /// Nil when the runtime no longer exists (released or timed out).
    func getRuntime(name: String) async throws -> ColabRuntimeRecord? {
        do {
            let json = try await send("GET", "v1beta/\(name)")
            return Self.runtime(from: json, dateParser: Self.parseDate)
        } catch ColabAPIError.http(let status, _, _, _) where status == 404 {
            return nil
        }
    }

    /// Assigns a runtime and waits until it is ready. Returns its resource name.
    func createRuntime(spec: ColabRuntimeSpec, runtimeID: String, timeout: Duration = .seconds(300)) async throws -> String {
        let name = "runtimes/\(runtimeID)"
        let body: PracticeJSON = .object([
            "runtimeSpec": .object([
                "variant": .string(spec.variant),
                "accelerator": .string(spec.accelerator),
                "shape": .string(spec.shape),
            ]),
        ])
        var operation = try await send(
            "POST",
            "v1beta/runtimes",
            query: [
                URLQueryItem(name: "runtimeId", value: runtimeID),
                URLQueryItem(name: "requestId", value: UUID().uuidString.lowercased()),
            ],
            body: body
        )
        let deadline = now().addingTimeInterval(TimeInterval(timeout.components.seconds))
        while true {
            if case .bool(true) = operation["done"] {
                if let error = operation["error"] {
                    let code = error["code"]?.intValue ?? 2
                    // A runtime with this id already exists: it is ours to use.
                    if code == 6 { return name }
                    throw ColabAPIError.operationFailed(
                        code: code,
                        reason: Self.errorInfoReason(error["details"]),
                        message: error["message"]?.stringValue ?? ""
                    )
                }
                return operation["response"]?["name"]?.stringValue ?? name
            }
            guard let operationName = operation["name"]?.stringValue,
                  !operationName.hasPrefix("runtimes/") else {
                // The runtime itself rather than an operation: it is ready.
                return operation["name"]?.stringValue ?? name
            }
            guard now() < deadline else { throw ColabAPIError.operationTimedOut }
            try await sleep(.seconds(2))
            operation = try await send("GET", "v1/\(operationName)")
        }
    }

    func deleteRuntime(name: String) async throws {
        _ = try await send("DELETE", "v1beta/\(name)", query: [URLQueryItem(name: "allowMissing", value: "true")])
    }

    static func makeRuntimeID() -> String {
        // 1–63 characters: starts with a letter, lower-case letters, digits and hyphens.
        "freddie-" + String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(12))
    }

    // MARK: - Requests

    @discardableResult
    func send(
        _ method: String,
        _ path: String,
        query: [URLQueryItem] = [],
        body: PracticeJSON? = nil
    ) async throws -> PracticeJSON {
        var components = URLComponents(
            url: path.split(separator: "/").reduce(Self.baseURL) { $0.appendingPathComponent(String($1)) },
            resolvingAgainstBaseURL: false
        )!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.timeoutInterval = 60
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        if let quotaProject, !quotaProject.isEmpty {
            request.setValue(quotaProject, forHTTPHeaderField: "x-goog-user-project")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await perform(request)
        let json = data.isEmpty ? PracticeJSON.object([:]) : (try? JSONDecoder().decode(PracticeJSON.self, from: data))
        guard (200..<300).contains(response.statusCode) else {
            let error = json?["error"]
            throw ColabAPIError.http(
                status: response.statusCode,
                code: error?["status"]?.stringValue,
                reason: Self.errorInfoReason(error?["details"]),
                message: error?["message"]?.stringValue ?? String(decoding: data.prefix(300), as: UTF8.self)
            )
        }
        guard let json else { throw ColabAPIError.invalidResponse }
        return json
    }

    static func errorInfoReason(_ details: PracticeJSON?) -> String? {
        guard case .array(let items) = details else { return nil }
        return items.lazy.compactMap { $0["reason"]?.stringValue }.first
    }

    static func spec(from json: PracticeJSON) -> ColabRuntimeSpec? {
        guard let variant = json["variant"]?.stringValue else { return nil }
        return ColabRuntimeSpec(
            variant: variant,
            accelerator: json["accelerator"]?.stringValue ?? "NONE",
            shape: json["shape"]?.stringValue ?? "SHAPE_STANDARD"
        )
    }

    static func runtime(from json: PracticeJSON, dateParser: (String) -> Date?) -> ColabRuntimeRecord? {
        guard let name = json["name"]?.stringValue else { return nil }
        var connection: ColabConnectionInfo?
        if let info = json["connectionInfo"],
           let urlString = info["url"]?.stringValue, let url = URL(string: urlString),
           let token = info["token"]?.stringValue {
            connection = ColabConnectionInfo(
                url: url,
                token: token,
                expireTime: info["expireTime"]?.stringValue.flatMap(dateParser)
            )
        }
        return ColabRuntimeRecord(
            name: name,
            spec: json["runtimeSpec"].flatMap(spec(from:)),
            connection: connection
        )
    }

    /// RFC 3339 with or without fractional seconds (Google writes up to nanoseconds).
    static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) { return date }
        // Trim nanoseconds to milliseconds, which the formatter accepts.
        let trimmed = text.replacingOccurrences(
            of: "(\\.\\d{3})\\d+",
            with: "$1",
            options: .regularExpression
        )
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: trimmed)
    }
}

/// Keeps the Colab proxy token fresh for one runtime. Requests ask it for headers;
/// it calls `runtimes.get` when the token is about to expire.
actor ColabConnectionKeeper {
    private let client: ColabAPIClient
    let runtimeName: String
    private var connection: ColabConnectionInfo

    init(client: ColabAPIClient, runtimeName: String, connection: ColabConnectionInfo) {
        self.client = client
        self.runtimeName = runtimeName
        self.connection = connection
    }

    func headers() async throws -> [String: String] {
        if connection.needsRefresh(at: client.now()) {
            guard let refreshed = try await client.getRuntime(name: runtimeName)?.connection else {
                throw ColabAPIError.missingConnectionInfo
            }
            connection = refreshed
        }
        return ["X-Colab-Runtime-Proxy-Token": connection.token]
    }

    nonisolated func endpoint(baseURL: URL) -> JupyterServerEndpoint {
        JupyterServerEndpoint(baseURL: baseURL) { [self] in
            try await self.headers()
        }
    }
}
