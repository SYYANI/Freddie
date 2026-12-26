import SwiftData
import XCTest
@testable import ReadPaper

// MARK: - Helpers

final class PracticeLocked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withValue<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }

    var current: Value { withValue { $0 } }
}

/// A WebSocket the test feeds by hand.
final class FakeJupyterSocket: JupyterSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [Result<String, Error>] = []
    private var waiter: CheckedContinuation<String, Error>?
    private(set) var sent: [String] = []
    var onSend: (@Sendable (String) -> Void)?

    func send(_ text: String) async throws {
        record(text)?(text)
    }

    private func record(_ text: String) -> (@Sendable (String) -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        sent.append(text)
        return onSend
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if !queue.isEmpty {
                let next = queue.removeFirst()
                lock.unlock()
                continuation.resume(with: next)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    func push(_ text: String) { deliver(.success(text)) }

    func sendPing() async throws {}

    func close() { deliver(.failure(URLError(.networkConnectionLost))) }

    private func deliver(_ result: Result<String, Error>) {
        lock.lock()
        if let waiter {
            self.waiter = nil
            lock.unlock()
            waiter.resume(with: result)
        } else {
            queue.append(result)
            lock.unlock()
        }
    }
}

@MainActor
final class InMemoryPracticeSecrets: PracticeSecretStorage {
    var values: [String: String] = [:]
    func save(_ value: String, account: String) throws { values[account] = value }
    func load(account: String) throws -> String? { values[account] }
    func delete(account: String) throws { values[account] = nil }
}

private func kernelMessage(
    _ type: String,
    channel: String = "iopub",
    parent: String,
    content: [String: PracticeJSON]
) -> String {
    var message = JupyterWire.message(type: type, channel: channel, content: content, sessionID: "kernel")
    message["parent_header"] = .object(["msg_id": .string(parent)])
    return try! JupyterWire.encode(message)
}

private func response(_ request: URLRequest, status: Int = 200, json: String) -> (Data, HTTPURLResponse) {
    (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
}

// MARK: - Notebook

final class PracticeNotebookTests: XCTestCase {
    private let sample = """
    {
     "cells": [
      {"cell_type": "markdown", "id": "a1", "metadata": {"tags": ["intro"]}, "source": ["# Title\\n", "Text"]},
      {"cell_type": "code", "id": "b2", "metadata": {"collapsed": false}, "execution_count": 4,
       "source": "x = 1\\nprint(x)",
       "outputs": [
        {"output_type": "stream", "name": "stdout", "text": ["1\\n"]},
        {"output_type": "execute_result", "execution_count": 4, "metadata": {}, "data": {"text/plain": ["2"]}},
        {"output_type": "display_data", "metadata": {}, "data": {"image/png": "iVBORw0KGgo=", "text/plain": "<Figure>"}},
        {"output_type": "error", "ename": "ValueError", "evalue": "bad", "traceback": ["\\u001b[0;31mValueError\\u001b[0m: bad"]}
       ]}
     ],
     "metadata": {"kernelspec": {"name": "python3"}, "colab": {"provenance": []}},
     "nbformat": 4,
     "nbformat_minor": 4,
     "x-extra": true
    }
    """

    func testReadsCellsOutputsAndKeepsOtherToolsFields() throws {
        let notebook = try PracticeNotebook(data: Data(sample.utf8))
        XCTAssertEqual(notebook.cells.count, 2)
        XCTAssertEqual(notebook.cells[0].source, "# Title\nText")
        XCTAssertEqual(notebook.cells[1].source, "x = 1\nprint(x)")
        XCTAssertEqual(notebook.cells[1].executionCount, 4)
        let outputs = notebook.cells[1].outputs
        XCTAssertEqual(outputs.count, 4)
        XCTAssertEqual(outputs[0].kind, .stream(name: "stdout", text: "1\n"))
        XCTAssertEqual(outputs[1].plainText, "2")
        XCTAssertEqual(outputs[3].plainText, "ValueError: bad")
        XCTAssertTrue(notebook.cells[1].hasError)

        let reread = try PracticeNotebook(data: notebook.encoded())
        XCTAssertEqual(reread.cells, notebook.cells)
        XCTAssertEqual(reread.metadata, notebook.metadata)
        XCTAssertEqual(reread.extraFields, notebook.extraFields)
        let json = try JSONDecoder().decode(PracticeJSON.self, from: notebook.encoded())
        XCTAssertEqual(json["x-extra"], .bool(true))
        XCTAssertNotNil(json["metadata"]?["colab"])
        XCTAssertEqual(json["nbformat_minor"]?.intValue, 5, "Cell ids need nbformat 4.5")
        guard case .array(let cells) = json["cells"] else { return XCTFail("No cells") }
        XCTAssertEqual(cells[0]["source"], PracticeJSON.array([.string("# Title\n"), .string("Text")]))
    }

    func testCellKeepsCitationQuoteAndSolutionInFreddieMetadata() throws {
        var notebook = PracticeNotebook(paperID: UUID(), paperTitle: "Deep Learning")
        let citation = PaperCitation(paperID: UUID(), attachmentID: UUID(), pageIndex: 11, htmlSelector: nil, quotePrefix: "The gradient")
        var cell = PracticeCell(kind: .code, source: "pass")
        cell.citation = citation
        cell.quote = "The gradient points uphill."
        cell.origin = .exercise
        cell.solution = "print(1)"
        cell.metadata["other"] = .string("kept")
        notebook.cells = [cell]

        let reread = try PracticeNotebook(data: notebook.encoded())
        let readCell = try XCTUnwrap(reread.cells.first)
        XCTAssertEqual(readCell.citation?.paperID, citation.paperID)
        XCTAssertEqual(readCell.citation?.pageIndex, 11)
        XCTAssertEqual(readCell.quote, "The gradient points uphill.")
        XCTAssertEqual(readCell.origin, .exercise)
        XCTAssertEqual(readCell.solution, "print(1)")
        XCTAssertEqual(readCell.metadata["other"], .string("kept"))
        XCTAssertEqual(reread.paperTitle, "Deep Learning")
    }

    func testNewerNotebookIsReadOnlyAndNotOverwritten() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PracticeNotebookStore(rootDirectory: directory)
        let paperID = UUID()
        var notebook = PracticeNotebook(paperID: paperID, paperTitle: "Book")
        notebook.metadata["freddie"] = .object(["version": .number(99)])
        XCTAssertTrue(notebook.isReadOnly)
        XCTAssertThrowsError(try store.save(notebook, paperID: paperID))
        XCTAssertNil(try store.load(paperID: paperID))

        let current = PracticeNotebook(paperID: paperID, paperTitle: "Book")
        try store.save(current, paperID: paperID)
        XCTAssertEqual(try store.load(paperID: paperID)?.paperTitle, "Book")
        XCTAssertEqual(store.notebookURL(for: paperID).lastPathComponent, "practice.ipynb")
    }

    func testSplitLinesKeepsNewlines() {
        XCTAssertEqual(PracticeNotebook.splitLines("a\nb\n"), ["a\n", "b\n"])
        XCTAssertEqual(PracticeNotebook.splitLines("a\nb"), ["a\n", "b"])
        XCTAssertEqual(PracticeNotebook.splitLines(""), [])
    }

    func testANSIStripping() {
        XCTAssertEqual(PracticeANSI.strip("\u{1B}[0;31mError\u{1B}[0m here"), "Error here")
    }

    func testCarriageReturnsKeepLastVersionOfLine() {
        XCTAssertEqual(PracticeCenter.applyingCarriageReturns("10%\r50%\r100%\ndone"), "100%\ndone")
        XCTAssertEqual(PracticeCenter.applyingCarriageReturns("plain\n"), "plain\n")
    }
}

// MARK: - Jupyter

final class JupyterKernelClientTests: XCTestCase {
    func testExecuteRequestFollowsMessagingProtocol() throws {
        let message = JupyterWire.executeRequest(code: "1+1", storeHistory: false, sessionID: "s", messageID: "m")
        XCTAssertEqual(message["channel"], .string("shell"))
        XCTAssertEqual(message["header"]?["msg_type"], .string("execute_request"))
        XCTAssertEqual(message["header"]?["msg_id"], .string("m"))
        XCTAssertEqual(message["header"]?["session"], .string("s"))
        XCTAssertEqual(message["header"]?["version"], .string("5.3"))
        XCTAssertEqual(message["content"]?["code"], .string("1+1"))
        XCTAssertEqual(message["content"]?["store_history"], .bool(false))
        XCTAssertEqual(message["content"]?["allow_stdin"], .bool(false))
    }

    func testIOPubMessagesBecomeEvents() throws {
        func event(_ type: String, _ content: [String: PracticeJSON]) -> JupyterExecutionEvent? {
            JupyterWire.decode(kernelMessage(type, parent: "p", content: content)).flatMap(JupyterWire.event(for:))
        }
        XCTAssertEqual(event("execute_input", ["execution_count": .number(7)]), .started(executionCount: 7))
        XCTAssertEqual(event("stream", ["name": .string("stderr"), "text": .string("warn")]),
                       .output(PracticeCellOutput(.stream(name: "stderr", text: "warn"))))
        XCTAssertEqual(event("clear_output", ["wait": .bool(true)]), .clear(wait: true))
        XCTAssertEqual(
            event("update_display_data", ["data": .object(["text/plain": .string("2")]), "metadata": .object([:]),
                                          "transient": .object(["display_id": .string("d")])]),
            .updateDisplay(PracticeCellOutput(.display(data: ["text/plain": .string("2")], metadata: [:], executionCount: nil), displayID: "d"))
        )
        XCTAssertEqual(
            event("error", ["ename": .string("NameError"), "evalue": .string("x"), "traceback": .array([.string("tb")])]),
            .output(PracticeCellOutput(.error(name: "NameError", value: "x", traceback: ["tb"])))
        )
        XCTAssertNil(event("status", ["execution_state": .string("busy")]))
    }

    func testChannelsURLKeepsPathPrefixAndSwitchesScheme() {
        let local = JupyterServerEndpoint.token("t", baseURL: URL(string: "http://127.0.0.1:8888/")!)
        XCTAssertEqual(local.channelsURL(kernelID: "k", sessionID: "s")?.absoluteString,
                       "ws://127.0.0.1:8888/api/kernels/k/channels?session_id=s")
        let hub = JupyterServerEndpoint.token(nil, baseURL: URL(string: "https://hub.example.org/user/me/")!)
        XCTAssertEqual(hub.channelsURL(kernelID: "k", sessionID: "s")?.absoluteString,
                       "wss://hub.example.org/user/me/api/kernels/k/channels?session_id=s")
    }

    func testStartExecuteAndWaitForIdle() async throws {
        let socket = FakeJupyterSocket()
        let requests = PracticeLocked<[URLRequest]>([])
        let transport = JupyterTransport(
            perform: { request in
                requests.withValue { $0.append(request) }
                return response(request, status: 201, json: #"{"id":"k1","name":"python3"}"#)
            },
            openSocket: { request in
                requests.withValue { $0.append(request) }
                return socket
            }
        )
        let endpoint = JupyterServerEndpoint.token("secret", baseURL: URL(string: "http://127.0.0.1:9999/")!, kernelPath: "book")
        let client = JupyterKernelClient(endpoint: endpoint, transport: transport)
        try await client.start()

        let sentRequests = requests.current
        XCTAssertEqual(sentRequests.count, 2)
        XCTAssertEqual(sentRequests[0].httpMethod, "POST")
        XCTAssertEqual(sentRequests[0].url?.path, "/api/kernels")
        XCTAssertEqual(sentRequests[0].value(forHTTPHeaderField: "Authorization"), "token secret")
        let body = try JSONDecoder().decode(PracticeJSON.self, from: XCTUnwrap(sentRequests[0].httpBody))
        XCTAssertEqual(body["name"], .string("python3"))
        XCTAssertEqual(body["path"], .string("book"))
        XCTAssertEqual(sentRequests[1].url?.scheme, "ws")
        XCTAssertEqual(sentRequests[1].url?.path, "/api/kernels/k1/channels")
        XCTAssertEqual(sentRequests[1].value(forHTTPHeaderField: "Authorization"), "token secret")

        socket.onSend = { text in
            guard let request = try? JSONDecoder().decode(PracticeJSON.self, from: Data(text.utf8)),
                  let id = request["header"]?["msg_id"]?.stringValue else { return }
            // Someone else's message is ignored.
            socket.push(kernelMessage("stream", parent: "other", content: ["name": .string("stdout"), "text": .string("nope")]))
            socket.push(kernelMessage("status", parent: id, content: ["execution_state": .string("busy")]))
            socket.push(kernelMessage("execute_input", parent: id, content: ["execution_count": .number(3)]))
            socket.push(kernelMessage("stream", parent: id, content: ["name": .string("stdout"), "text": .string("hi\n")]))
            socket.push(kernelMessage("execute_reply", channel: "shell", parent: id,
                                      content: ["status": .string("ok"), "execution_count": .number(3)]))
            // Output may still arrive between the reply and idle.
            socket.push(kernelMessage("display_data", parent: id, content: ["data": .object(["text/plain": .string("late")]), "metadata": .object([:])]))
            socket.push(kernelMessage("status", parent: id, content: ["execution_state": .string("idle")]))
        }
        let events = PracticeLocked<[JupyterExecutionEvent]>([])
        let reply = try await client.execute("print('hi')") { event in
            events.withValue { $0.append(event) }
        }
        XCTAssertEqual(reply, JupyterExecutionReply(status: .ok, executionCount: 3))
        XCTAssertEqual(events.current, [
            .started(executionCount: 3),
            .output(PracticeCellOutput(.stream(name: "stdout", text: "hi\n"))),
            .output(PracticeCellOutput(.display(data: ["text/plain": .string("late")], metadata: [:], executionCount: nil))),
        ])
    }

    func testClosedSocketFailsRunningExecution() async throws {
        let socket = FakeJupyterSocket()
        let transport = JupyterTransport(
            perform: { response($0, status: 201, json: #"{"id":"k"}"#) },
            openSocket: { _ in socket }
        )
        let client = JupyterKernelClient(endpoint: .token(nil, baseURL: URL(string: "http://127.0.0.1:1/")!), transport: transport)
        try await client.start()
        socket.onSend = { _ in socket.close() }
        do {
            _ = try await client.execute("while True: pass") { _ in }
            XCTFail("Expected the execution to fail")
        } catch {
            XCTAssertEqual(error as? JupyterClientError, .connectionClosed)
        }
        let connected = await client.isConnected
        XCTAssertFalse(connected)
    }

    func testReattachesToARunningKernel() async throws {
        let socket = FakeJupyterSocket()
        let methods = PracticeLocked<[String]>([])
        let transport = JupyterTransport(
            perform: { request in
                methods.withValue { $0.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")") }
                return response(request, json: #"{"id":"existing"}"#)
            },
            openSocket: { _ in socket }
        )
        let client = JupyterKernelClient(endpoint: .token(nil, baseURL: URL(string: "http://127.0.0.1:1/")!), transport: transport)
        try await client.start(existingKernelID: "existing")
        XCTAssertEqual(methods.current, ["GET /api/kernels/existing"])
        let kernelID = await client.kernelID
        XCTAssertEqual(kernelID, "existing")
    }

    func testHTTPErrorsCarryServerMessage() async throws {
        let transport = JupyterTransport(
            perform: { response($0, status: 403, json: #"{"message":"Forbidden"}"#) },
            openSocket: { _ in FakeJupyterSocket() }
        )
        let client = JupyterKernelClient(endpoint: .token("bad", baseURL: URL(string: "http://127.0.0.1:1/")!), transport: transport)
        do {
            try await client.start()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? JupyterClientError, .http(status: 403, message: "Forbidden"))
        }
    }
}

// MARK: - Google OAuth

final class GoogleOAuthTests: XCTestCase {
    func testPKCEChallengeIsUnpaddedBase64URLOfSHA256() {
        // python3: base64.urlsafe_b64encode(hashlib.sha256(verifier).digest()).rstrip(b"=")
        let pkce = GoogleOAuthPKCE(verifier: "dBjftJeZ4CVP-mJ92IZ62QkhnyW4z1xzJ8ExtLu9Vj4")
        XCTAssertEqual(pkce.challenge, "yFHeSQy5b4ls5x7jhfrhOidHC_lYungSTOGvPkteswg")
        let random = GoogleOAuthPKCE.random()
        XCTAssertEqual(random.verifier.count, 43)
        XCTAssertFalse(random.verifier.contains("="))
    }

    func testAuthorizationURLAsksForOfflineColabAccessWithPKCE() throws {
        let client = GoogleOAuthClient(configuration: GoogleOAuthClientConfiguration(clientID: "id.apps", clientSecret: "s"))
        let pkce = GoogleOAuthPKCE(verifier: "v")
        let url = client.authorizationURL(redirectURI: "http://127.0.0.1:5000", pkce: pkce, state: "st")
        let items = Dictionary(uniqueKeysWithValues: try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            .map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(url.host(), "accounts.google.com")
        XCTAssertEqual(items["client_id"], "id.apps")
        XCTAssertEqual(items["redirect_uri"], "http://127.0.0.1:5000")
        XCTAssertEqual(items["response_type"], "code")
        XCTAssertEqual(items["code_challenge"], pkce.challenge)
        XCTAssertEqual(items["code_challenge_method"], "S256")
        XCTAssertEqual(items["access_type"], "offline")
        XCTAssertEqual(items["state"], "st")
        XCTAssertTrue(items["scope"]?.contains("https://www.googleapis.com/auth/colaboratory") == true)
    }

    func testCallbackParsing() throws {
        let ok = try XCTUnwrap(GoogleOAuthCallback(requestHead: "GET /?state=abc&code=4%2F0Ab&scope=x HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"))
        XCTAssertEqual(try ok.authorizationCode(expectedState: "abc"), "4/0Ab")
        XCTAssertThrowsError(try ok.authorizationCode(expectedState: "other")) {
            XCTAssertEqual($0 as? GoogleOAuthError, .stateMismatch)
        }
        let denied = try XCTUnwrap(GoogleOAuthCallback(requestHead: "GET /?error=access_denied&state=abc HTTP/1.1\r\n\r\n"))
        XCTAssertThrowsError(try denied.authorizationCode(expectedState: "abc")) {
            XCTAssertEqual($0 as? GoogleOAuthError, .denied("access_denied"))
        }
        XCTAssertNil(GoogleOAuthCallback(requestHead: "GET /favicon.ico HTTP/1.1\r\n\r\n"))
        XCTAssertNil(GoogleOAuthCallback(requestHead: "POST /?code=x HTTP/1.1\r\n\r\n"))
    }

    func testExchangeAndRefreshRequests() async throws {
        let requests = PracticeLocked<[URLRequest]>([])
        // Payload {"email":"reader@example.com"}
        let idToken = "eyJhbGciOiJub25lIn0.eyJlbWFpbCI6InJlYWRlckBleGFtcGxlLmNvbSJ9.sig"
        var client = GoogleOAuthClient(configuration: GoogleOAuthClientConfiguration(clientID: "cid", clientSecret: "cs"))
        client.perform = { request in
            requests.withValue { $0.append(request) }
            let isRefresh = String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("grant_type=refresh_token")
            return response(request, json: isRefresh
                ? #"{"access_token":"a2","expires_in":3599,"token_type":"Bearer"}"#
                : #"{"access_token":"a1","expires_in":3599,"refresh_token":"r1","id_token":"\#(idToken)"}"#)
        }
        let now = Date(timeIntervalSince1970: 1000)
        let tokens = try await client.exchange(code: "c/1", redirectURI: "http://127.0.0.1:1", pkce: GoogleOAuthPKCE(verifier: "v"), now: now)
        XCTAssertEqual(tokens.accessToken, "a1")
        XCTAssertEqual(tokens.refreshToken, "r1")
        XCTAssertEqual(tokens.email, "reader@example.com")
        XCTAssertEqual(tokens.expiresAt, now.addingTimeInterval(3599))

        let refreshed = try await client.refresh(refreshToken: "r1", now: now)
        XCTAssertEqual(refreshed.accessToken, "a2")
        XCTAssertEqual(refreshed.refreshToken, "r1", "Google does not always rotate the refresh token")

        let first = try XCTUnwrap(requests.current.first)
        XCTAssertEqual(first.url, GoogleOAuthClient.tokenEndpoint)
        XCTAssertEqual(first.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        let body = String(decoding: try XCTUnwrap(first.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("code=c%2F1"))
        XCTAssertTrue(body.contains("code_verifier=v"))
        XCTAssertTrue(body.contains("grant_type=authorization_code"))
        XCTAssertTrue(body.contains("client_secret=cs"))
    }

    func testTokenErrorsCarryGoogleDescription() async {
        var client = GoogleOAuthClient(configuration: GoogleOAuthClientConfiguration(clientID: "cid", clientSecret: "cs"))
        client.perform = { response($0, status: 400, json: #"{"error":"invalid_grant","error_description":"Token has been expired or revoked."}"#) }
        do {
            _ = try await client.refresh(refreshToken: "old")
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? GoogleOAuthError, .tokenRequestFailed(status: 400, message: "Token has been expired or revoked."))
        }
    }

    func testLoopbackReceiverReceivesRedirect() async throws {
        let receiver = GoogleOAuthLoopbackReceiver()
        try await receiver.start()
        XCTAssertGreaterThan(receiver.port, 0)
        XCTAssertTrue(receiver.redirectURI.hasPrefix("http://127.0.0.1:"))

        let waiting = Task { try await receiver.callback(timeout: .seconds(10)) }
        // The browser often asks for a favicon too; it must not end the wait.
        _ = try? await URLSession.shared.data(from: URL(string: "\(receiver.redirectURI)/favicon.ico")!)
        let (data, _) = try await URLSession.shared.data(from: URL(string: "\(receiver.redirectURI)/?code=abc&state=xyz")!)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("Freddie"))
        let callback = try await waiting.value
        XCTAssertEqual(try callback.authorizationCode(expectedState: "xyz"), "abc")
    }

    @MainActor
    func testAccountRefreshesAndForgetsRevokedGrant() async throws {
        let defaults = UserDefaults(suiteName: "PracticeAccountTests-\(UUID())")!
        let secrets = InMemoryPracticeSecrets()
        secrets.values[PracticeSecretStore.googleRefreshTokenAccount] = "r1"
        secrets.values[PracticeSecretStore.googleClientSecretAccount] = "cs"
        defaults.set("cid", forKey: PracticePreferences.colabClientIDKey)
        let calls = PracticeLocked(0)
        let revoked = PracticeLocked(false)
        let account = PracticeGoogleAccount(defaults: defaults, secrets: secrets, openURL: { _ in }, perform: { request in
            calls.withValue { $0 += 1 }
            if revoked.current {
                return response(request, status: 400, json: #"{"error":"invalid_grant"}"#)
            }
            return response(request, json: #"{"access_token":"fresh","expires_in":3600}"#)
        })
        XCTAssertTrue(account.isSignedIn)
        let first = try await account.accessToken()
        let second = try await account.accessToken()
        XCTAssertEqual(first, "fresh")
        XCTAssertEqual(second, "fresh")
        XCTAssertEqual(calls.current, 1, "A fresh token is reused")

        let expired = PracticeGoogleAccount(defaults: defaults, secrets: secrets, openURL: { _ in }, perform: { request in
            response(request, status: 400, json: #"{"error":"invalid_grant"}"#)
        })
        do {
            _ = try await expired.accessToken()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? GoogleOAuthError, .notSignedIn)
        }
        XCTAssertFalse(expired.isSignedIn)
        XCTAssertNil(secrets.values[PracticeSecretStore.googleRefreshTokenAccount])
    }
}

// MARK: - Colab

final class ColabAPIClientTests: XCTestCase {
    private func client(
        _ handler: @escaping @Sendable (URLRequest) -> (Int, String)
    ) -> (ColabAPIClient, PracticeLocked<[URLRequest]>) {
        let requests = PracticeLocked<[URLRequest]>([])
        var client = ColabAPIClient(accessToken: { "access" }, quotaProject: "my-project")
        client.perform = { request in
            requests.withValue { $0.append(request) }
            let (status, json) = handler(request)
            return response(request, status: status, json: json)
        }
        client.sleep = { _ in }
        return (client, requests)
    }

    func testCreateRuntimeWaitsForOperation() async throws {
        let (client, requests) = client { request in
            switch (request.httpMethod ?? "", request.url?.path ?? "") {
            case ("POST", "/v1beta/runtimes"):
                return (200, #"{"name":"operations/op1","done":false}"#)
            case ("GET", "/v1/operations/op1"):
                return (200, #"{"name":"operations/op1","done":true,"response":{"name":"runtimes/freddie-1"}}"#)
            default:
                return (404, "{}")
            }
        }
        let spec = ColabRuntimeSpec(variant: "VARIANT_GPU", accelerator: "T4", shape: "SHAPE_STANDARD")
        let name = try await client.createRuntime(spec: spec, runtimeID: "freddie-1")
        XCTAssertEqual(name, "runtimes/freddie-1")

        let create = try XCTUnwrap(requests.current.first)
        XCTAssertEqual(create.value(forHTTPHeaderField: "Authorization"), "Bearer access")
        XCTAssertEqual(create.value(forHTTPHeaderField: "x-goog-user-project"), "my-project")
        let query = try XCTUnwrap(URLComponents(url: create.url!, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(query.first { $0.name == "runtimeId" }?.value, "freddie-1")
        let requestID = try XCTUnwrap(query.first { $0.name == "requestId" }?.value)
        XCTAssertNotNil(UUID(uuidString: requestID))
        let body = try JSONDecoder().decode(PracticeJSON.self, from: XCTUnwrap(create.httpBody))
        XCTAssertEqual(body["runtimeSpec"]?["accelerator"], .string("T4"))
        XCTAssertEqual(body["runtimeSpec"]?["variant"], .string("VARIANT_GPU"))
    }

    func testCreateRuntimeTreatsAlreadyExistsAsSuccessAndReportsRefusals() async throws {
        let (existing, _) = client { _ in
            (200, #"{"name":"operations/x","done":true,"error":{"code":6,"message":"exists"}}"#)
        }
        let name = try await existing.createRuntime(spec: .cpu, runtimeID: "freddie-a")
        XCTAssertEqual(name, "runtimes/freddie-a")

        let (refused, _) = client { _ in
            (200, #"{"name":"operations/x","done":true,"error":{"code":9,"message":"No GPU available","details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"ACCELERATOR_UNAVAILABLE"}]}}"#)
        }
        do {
            _ = try await refused.createRuntime(spec: .cpu, runtimeID: "freddie-b")
            XCTFail("Expected an error")
        } catch let error as ColabAPIError {
            XCTAssertEqual(error, .operationFailed(code: 9, reason: "ACCELERATOR_UNAVAILABLE", message: "No GPU available"))
            XCTAssertTrue(error.isCapacityRefusal)
        }
    }

    func testRuntimeConnectionInfoAndSpecs() async throws {
        let (client, _) = client { request in
            switch request.url?.path ?? "" {
            case "/v1beta/runtimes/freddie-1":
                return (200, #"{"name":"runtimes/freddie-1","runtimeSpec":{"variant":"VARIANT_CPU","accelerator":"NONE","shape":"SHAPE_STANDARD"},"connectionInfo":{"url":"https://proxy.example/r1","token":"t1","expireTime":"2026-12-15T10:00:00.123456789Z"}}"#)
            case "/v1beta/runtimes/gone":
                return (404, #"{"error":{"code":404,"status":"NOT_FOUND","message":"no"}}"#)
            case "/v1beta/runtimespecs":
                return (200, #"{"runtimeSpecs":[{"eligible":true,"key":{"variant":"VARIANT_CPU","accelerator":"NONE","shape":"SHAPE_STANDARD"}},{"key":{"variant":"VARIANT_GPU","accelerator":"A100","shape":"SHAPE_HIGHMEM"}}]}"#)
            default:
                return (500, "{}")
            }
        }
        let record = try await client.getRuntime(name: "runtimes/freddie-1")
        XCTAssertEqual(record?.spec, .cpu)
        XCTAssertEqual(record?.connection?.url.absoluteString, "https://proxy.example/r1")
        XCTAssertEqual(record?.connection?.token, "t1")
        XCTAssertNotNil(record?.connection?.expireTime)
        let gone = try await client.getRuntime(name: "runtimes/gone")
        XCTAssertNil(gone)

        let specs = try await client.listRuntimeSpecs()
        XCTAssertEqual(specs.count, 2)
        XCTAssertTrue(specs[0].isEligible)
        XCTAssertFalse(specs[1].isEligible)
        XCTAssertEqual(specs[1].spec.accelerator, "A100")
    }

    func testRuntimeIDFollowsTheAPIRules() {
        let id = ColabAPIClient.makeRuntimeID()
        XCTAssertNotNil(id.range(of: "^[a-z][a-z0-9-]{0,61}[a-z0-9]$", options: .regularExpression))
    }

    func testSpecStorageRoundTrip() {
        let spec = ColabRuntimeSpec(variant: "VARIANT_TPU", accelerator: "V5E1", shape: "SHAPE_HIGHMEM")
        XCTAssertEqual(ColabRuntimeSpec(storageValue: spec.storageValue), spec)
        XCTAssertNil(ColabRuntimeSpec(storageValue: "garbage"))
    }

    func testKeeperRefreshesTokenBeforeItExpires() async throws {
        let now = Date(timeIntervalSince1970: 10_000)
        let (base, requests) = client { _ in
            (200, #"{"name":"runtimes/r","connectionInfo":{"url":"https://proxy.example/r","token":"new","expireTime":"2030-01-01T00:00:00Z"}}"#)
        }
        var client = base
        client.now = { now }
        let fresh = ColabConnectionKeeper(
            client: client,
            runtimeName: "runtimes/r",
            connection: ColabConnectionInfo(url: URL(string: "https://proxy.example/r")!, token: "old", expireTime: now.addingTimeInterval(3600))
        )
        let freshHeaders = try await fresh.headers()
        XCTAssertEqual(freshHeaders, ["X-Colab-Runtime-Proxy-Token": "old"])
        XCTAssertTrue(requests.current.isEmpty)

        let expiring = ColabConnectionKeeper(
            client: client,
            runtimeName: "runtimes/r",
            connection: ColabConnectionInfo(url: URL(string: "https://proxy.example/r")!, token: "old", expireTime: now.addingTimeInterval(60))
        )
        let refreshedHeaders = try await expiring.headers()
        XCTAssertEqual(refreshedHeaders, ["X-Colab-Runtime-Proxy-Token": "new"])
        XCTAssertEqual(requests.current.count, 1)
    }
}

// MARK: - Prompts

final class PracticePromptTests: XCTestCase {
    private func seed(exercise: Bool = false) -> PracticeSelectionSeed {
        let paperID = UUID()
        return PracticeSelectionSeed(
            paperID: paperID,
            paperTitle: "Deep Learning",
            quote: "Gradient descent moves against the gradient.",
            localContext: "Section 4.3. Gradient descent moves against the gradient. The step size is ε.",
            citation: PaperCitation(paperID: paperID, attachmentID: nil, pageIndex: 81, htmlSelector: nil, quotePrefix: "Gradient descent"),
            isExercise: exercise,
            citationLabel: "Goodfellow et al., 2016, p. 82"
        )
    }

    func testParsesExplanationCodeAndSolution() throws {
        let answer = """
        这段代码在二次函数上演示梯度下降。

        ```python
        def step(x):
            # TODO
            raise NotImplementedError
        assert step(1.0) < 1.0
        ```

        ```python
        def step(x):
            return x - 0.1 * 2 * x
        assert step(1.0) < 1.0
        ```
        """
        let parsed = try XCTUnwrap(PracticePrompt.parse(answer))
        XCTAssertEqual(parsed.explanation, "这段代码在二次函数上演示梯度下降。")
        XCTAssertTrue(parsed.code.hasPrefix("def step(x):\n    # TODO"))
        XCTAssertTrue(parsed.code.hasSuffix("assert step(1.0) < 1.0"))
        XCTAssertEqual(parsed.solution?.contains("return x - 0.1"), true)
        XCTAssertNil(PracticePrompt.parse("No code here."))
    }

    func testIgnoresNonPythonBlocksAndAcceptsCutOffBlock() throws {
        let answer = "Run this:\n```bash\npip install x\n```\n```python\nprint(1)\nprint(2"
        let parsed = try XCTUnwrap(PracticePrompt.parse(answer))
        XCTAssertEqual(parsed.code, "print(1)\nprint(2")
        XCTAssertNil(parsed.solution)
    }

    func testPartialCodeWhileStreaming() {
        XCTAssertNil(PracticePrompt.partialCode("Explaining first"))
        XCTAssertEqual(PracticePrompt.partialCode("Text\n```py"), "")
        XCTAssertEqual(PracticePrompt.partialCode("Text\n```python\nimport numpy as np\nx ="), "import numpy as np\nx =")
        XCTAssertEqual(PracticePrompt.partialCode("```python\nprint(1)\n```\nmore"), "print(1)")
    }

    func testPromptCarriesPassageKernelStateAndEarlierCells() {
        let state = PracticeKernelState(pythonVersion: "3.12.4", variables: [
            .init(name: "np", type: "module", shape: nil, module: "numpy"),
            .init(name: "X", type: "ndarray", shape: "(100, 2)", module: nil),
        ])
        let messages = PracticePrompt.messages(
            for: .passage(seed(exercise: true)),
            bookTitle: "Deep Learning",
            previousCells: [PracticeCell(kind: .code, source: "import numpy as np")],
            kernelState: state,
            languageName: "简体中文"
        )
        XCTAssertEqual(messages.count, 2)
        XCTAssertTrue(messages[0].content.contains("exercise"))
        XCTAssertTrue(messages[0].content.contains("简体中文"))
        let user = messages[1].content
        XCTAssertTrue(user.contains("Gradient descent moves against the gradient."))
        XCTAssertTrue(user.contains("The step size is ε."))
        XCTAssertTrue(user.contains("- X: ndarray, shape (100, 2)"))
        XCTAssertTrue(user.contains("- np: module numpy"))
        XCTAssertTrue(user.contains("import numpy as np"))

        let fix = PracticePrompt.messages(
            for: .fix(code: "print(y)", error: "NameError: name 'y' is not defined"),
            bookTitle: "B",
            previousCells: [],
            kernelState: nil,
            languageName: "English"
        )
        XCTAssertTrue(fix[1].content.contains("NameError"))
        XCTAssertTrue(fix[1].content.contains("not connected"))
    }

    func testPreviousCodeKeepsTheMostRecentCellsWithinBudget() {
        let big = String(repeating: "x = 1\n", count: 400)
        let cells = (0..<12).map { PracticeCell(kind: .code, source: "# cell \($0)\n" + big) }
            + [PracticeCell(kind: .markdown, source: "notes")]
        let text = PracticePrompt.previousCode(cells)
        XCTAssertLessThanOrEqual(text.count, PracticePrompt.maxPreviousCodeCharacters + 200)
        XCTAssertTrue(text.contains("# cell 11"))
        XCTAssertFalse(text.contains("# cell 0\n"))
        XCTAssertFalse(text.contains("notes"))
    }

    func testKernelStateProbeOutputParsing() throws {
        let output = "noise\n__FREDDIE_STATE__{\"py\": \"3.12.1\", \"vars\": [{\"n\": \"w\", \"t\": \"ndarray\", \"s\": \"(3,)\"}, {\"n\": \"np\", \"t\": \"module\", \"m\": \"numpy\"}]}\n"
        let state = try XCTUnwrap(PracticeKernelState(probeOutput: output))
        XCTAssertEqual(state.pythonVersion, "3.12.1")
        XCTAssertEqual(state.variables.map(\.name), ["w", "np"])
        XCTAssertEqual(state.variables[0].shape, "(3,)")
        XCTAssertNil(PracticeKernelState(probeOutput: "nothing"))
    }

    func testPassageMarkdownQuotesAndCites() {
        let markdown = PracticePrompt.passageMarkdown(seed: seed(), explanation: "Shows a step.")
        XCTAssertTrue(markdown.hasPrefix("> Gradient descent moves against the gradient."))
        XCTAssertTrue(markdown.contains("readpaper://paper/"))
        XCTAssertTrue(markdown.contains("Goodfellow et al., 2016, p. 82"))
        XCTAssertTrue(markdown.hasSuffix("Shows a step."))
    }
}

// MARK: - Local server

final class PracticeLocalJupyterTests: XCTestCase {
    func testServerListensOnLoopbackWithToken() {
        let arguments = PracticeLocalJupyter.serverArguments(port: 4321, rootDirectory: URL(fileURLWithPath: "/tmp/practice"))
        XCTAssertEqual(arguments.first, "-c")
        XCTAssertTrue(arguments.contains("--ServerApp.ip=127.0.0.1"))
        XCTAssertTrue(arguments.contains("--ServerApp.port=4321"))
        XCTAssertFalse(arguments.contains { $0.contains("token") }, "The token travels in JUPYTER_TOKEN")
        XCTAssertTrue(arguments.contains("--ServerApp.allow_remote_access=False"))
        XCTAssertTrue(arguments.contains("--ServerApp.root_dir=/tmp/practice"))
        XCTAssertTrue(arguments[1].contains("os.getppid()"), "The server must exit with Freddie")
    }

    func testFreeLoopbackPort() throws {
        XCTAssertGreaterThan(try PracticeLocalJupyter.freeLoopbackPort(), 1023)
    }

    func testExtraPackagesSplitOnSpacesAndCommas() {
        let defaults = UserDefaults(suiteName: "PracticePackages-\(UUID())")!
        defaults.set("scipy, torch  sympy,", forKey: PracticePreferences.localExtraPackagesKey)
        XCTAssertEqual(PracticePreferences.extraPackages(defaults), ["scipy", "torch", "sympy"])
    }
}

// MARK: - Center

@MainActor
final class PracticeCenterTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("PracticeCenter-\(UUID())")
        defaults = UserDefaults(suiteName: "PracticeCenterTests-\(UUID())")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeContext() throws -> (ModelContext, AppSettings) {
        let schema = Schema([AppSettings.self, LLMProviderProfile.self, LLMModelProfile.self])
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let settings = AppSettings()
        context.insert(settings)
        return (context, settings)
    }

    private func makeCenter(
        trashFile: @escaping @MainActor (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) },
        answer: @escaping @Sendable (LLMCompletionRequest) throws -> String
    ) -> (PracticeCenter, PracticeNotebookStore) {
        let store = PracticeNotebookStore(rootDirectory: directory.appendingPathComponent("Artifacts"))
        let secrets = InMemoryPracticeSecrets()
        let center = PracticeCenter(
            store: store,
            defaults: defaults,
            account: PracticeGoogleAccount(defaults: defaults, secrets: secrets, openURL: { _ in }),
            localServer: PracticeLocalJupyter(fileStore: PaperFileStore(applicationSupportDirectory: directory), defaults: defaults),
            secrets: secrets,
            resolveRoute: { _, _ in
                LLMModelRouteSnapshot(
                    providerProfileID: UUID(), providerName: "P", modelProfileID: UUID(),
                    modelProfileName: "M", baseURL: "https://example.com/v1", apiKeyRef: "ref", modelName: "m"
                )
            },
            loadAPIKey: { _ in "key" },
            complete: { request, onPartial in
                let text = try answer(request)
                await onPartial(String(text.prefix(text.count / 2)))
                return LLMCompletionResponse(text: text, resolvedEndpoint: nil)
            },
            trashFile: trashFile
        )
        return (center, store)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func seed(paperID: UUID, exercise: Bool) -> PracticeSelectionSeed {
        PracticeSelectionSeed(
            paperID: paperID,
            paperTitle: "Book",
            quote: "Softmax turns scores into probabilities.",
            localContext: nil,
            citation: PaperCitation(paperID: paperID, attachmentID: nil, pageIndex: 3, htmlSelector: nil, quotePrefix: "Softmax"),
            isExercise: exercise,
            citationLabel: "Book, p. 4"
        )
    }

    func testGeneratingFromPassageAddsQuoteAndCodeCellsAndSaves() async throws {
        let prompts = PracticeLocked<[String]>([])
        let (center, store) = makeCenter { request in
            prompts.withValue { $0.append(request.messages.map(\.content).joined(separator: "\n")) }
            return "Shows softmax.\n```python\nimport numpy as np\nprint(np.exp(1))\n```\n```python\nsolution()\n```"
        }
        let (context, settings) = try makeContext()
        let paperID = UUID()
        center.generate(from: seed(paperID: paperID, exercise: true), settings: settings, modelContext: context)
        XCTAssertEqual(center.notebook?.cells.count, 2)
        XCTAssertEqual(center.generatingCellIDs.count, 1)
        await waitUntil { center.generatingCellIDs.isEmpty }

        let cells = try XCTUnwrap(center.notebook?.cells)
        XCTAssertEqual(cells.map(\.kind), [.markdown, .code])
        XCTAssertTrue(cells[0].source.hasPrefix("> Softmax turns scores into probabilities."))
        XCTAssertTrue(cells[0].source.hasSuffix("Shows softmax."))
        XCTAssertEqual(cells[1].source, "import numpy as np\nprint(np.exp(1))")
        XCTAssertEqual(cells[1].origin, .exercise)
        XCTAssertEqual(cells[1].solution, "solution()")
        XCTAssertEqual(cells[1].citation?.pageIndex, 3)
        XCTAssertTrue(prompts.current.first?.contains("Softmax turns scores") == true)
        XCTAssertTrue(prompts.current.first?.contains("not connected") == true, "No kernel is started just to describe it")

        center.saveNow(paperID)
        let saved = try XCTUnwrap(store.load(paperID: paperID))
        XCTAssertEqual(saved.cells.count, 2)
        XCTAssertEqual(saved.paperTitle, "Book")
    }

    func testTypedRequestSendsTheScreenItWasGiven() async throws {
        let prompts = PracticeLocked<[String]>([])
        let (center, _) = makeCenter { request in
            prompts.withValue { $0.append(request.messages[1].content) }
            return "```python\nprint(1)\n```"
        }
        let (context, settings) = try makeContext()
        center.open(paperID: UUID(), title: "Book")
        center.generate(
            instruction: "Plot the curve on screen",
            screen: PracticeScreenContext(pageNumber: 12, text: "Figure 3.2 shows y = x squared."),
            settings: settings,
            modelContext: context
        )
        await waitUntil { center.generatingCellIDs.isEmpty }
        XCTAssertTrue(prompts.current.first?.contains("Figure 3.2 shows y = x squared.") == true)
        XCTAssertTrue(prompts.current.first?.contains("page 12") == true)
        XCTAssertEqual(center.notebook?.cells.last?.source, "print(1)")
    }

    func testFailedGenerationLeavesNoEmptyCells() async throws {
        let (center, _) = makeCenter { _ in "I cannot help with that." }
        let (context, settings) = try makeContext()
        center.generate(from: seed(paperID: UUID(), exercise: false), settings: settings, modelContext: context)
        await waitUntil { center.generatingCellIDs.isEmpty }
        XCTAssertEqual(center.notebook?.cells.count, 0)
        XCTAssertEqual(center.errorMessage, PracticeAgentError.noCode.localizedDescription)
    }

    func testFixIsOnlyAProposalUntilAccepted() async throws {
        let (center, _) = makeCenter { request in
            XCTAssertTrue(request.messages[1].content.contains("NameError"))
            return "`y` was never defined.\n```python\ny = 2\nprint(y)\n```"
        }
        let (context, settings) = try makeContext()
        let paperID = UUID()
        center.open(paperID: paperID, title: "Book")
        let cellID = try XCTUnwrap(center.addCell(.code, source: "print(y)"))
        // Pretend the cell ran and failed.
        var notebook = try XCTUnwrap(center.notebook)
        notebook.cells[0].outputs = [PracticeCellOutput(.error(name: "NameError", value: "name 'y' is not defined", traceback: []))]
        center.updateSource(cellID, "print(y)")
        center.injectForTesting(notebook, paperID: paperID)

        center.proposeFix(for: cellID, settings: settings, modelContext: context)
        await waitUntil { center.fixingCellIDs.isEmpty }
        XCTAssertEqual(center.proposals[cellID]?.code, "y = 2\nprint(y)")
        XCTAssertEqual(center.notebook?.cells.first?.source, "print(y)", "The fix waits for the reader")

        center.acceptProposal(for: cellID, run: false)
        XCTAssertEqual(center.notebook?.cells.first?.source, "y = 2\nprint(y)")
        XCTAssertNil(center.proposals[cellID])
    }

    func testCellEditing() throws {
        let (center, _) = makeCenter { _ in "" }
        center.open(paperID: UUID(), title: "Book")
        let first = try XCTUnwrap(center.addCell(.code, source: "a"))
        let second = try XCTUnwrap(center.addCell(.code, source: "b"))
        let middle = try XCTUnwrap(center.addCell(.markdown, source: "m", after: first))
        XCTAssertEqual(center.notebook?.cells.map(\.id), [first, middle, second])
        center.moveCell(second, by: -1)
        XCTAssertEqual(center.notebook?.cells.map(\.id), [first, second, middle])
        center.setKind(.markdown, for: first)
        XCTAssertEqual(center.notebook?.cells.first?.kind, .markdown)
        center.deleteCell(middle)
        XCTAssertEqual(center.notebook?.cells.count, 2)
    }

    func testRemoveAllCellsTrashesTheNotebookFileFirst() throws {
        var trashed: [URL] = []
        let (center, store) = makeCenter(trashFile: { url in
            trashed.append(url)
            try FileManager.default.removeItem(at: url)
        }) { _ in "" }
        let paperID = UUID()
        center.open(paperID: paperID, title: "Book")
        let cellID = try XCTUnwrap(center.addCell(.code, source: "a = 1"))
        center.addCell(.markdown, source: "note")
        center.revealedSolutionIDs.insert(cellID)
        center.saveNow(paperID)
        let url = store.notebookURL(for: paperID)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        center.removeAllCells()
        XCTAssertEqual(center.notebook?.cells, [])
        XCTAssertEqual(trashed, [url], "The old notebook goes to the Trash so it can be recovered")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(center.revealedSolutionIDs.isEmpty)

        // The emptied notebook stays empty when reopened, and new cells start a new file.
        center.saveAll()
        XCTAssertNil(try store.load(paperID: paperID))
        center.addCell(.code, source: "b = 2")
        center.saveNow(paperID)
        XCTAssertEqual(try store.load(paperID: paperID)?.cells.map(\.source), ["b = 2"])
    }

    func testRemoveAllCellsKeepsCellsWhenTheFileCannotBeTrashed() throws {
        struct TrashFailure: Error {}
        let (center, store) = makeCenter(trashFile: { _ in throw TrashFailure() }) { _ in "" }
        let paperID = UUID()
        center.open(paperID: paperID, title: "Book")
        center.addCell(.code, source: "a = 1")
        center.saveNow(paperID)
        center.removeAllCells()
        XCTAssertEqual(center.notebook?.cells.count, 1)
        XCTAssertNotNil(center.errorMessage)
        XCTAssertEqual(try store.load(paperID: paperID)?.cells.count, 1)
    }

    func testRemoteRuntimeWithoutAddressReportsSetup() async throws {
        let (center, _) = makeCenter { _ in "" }
        defaults.set(PracticeRuntimeKind.remote.rawValue, forKey: PracticePreferences.runtimeKindKey)
        do {
            _ = try await center.kernel(for: UUID())
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? PracticeRuntimeError, .remoteNotConfigured)
        }
        XCTAssertEqual(center.connection, .failed(PracticeRuntimeError.remoteNotConfigured.localizedDescription))

        defaults.set(PracticeRuntimeKind.colab.rawValue, forKey: PracticePreferences.runtimeKindKey)
        do {
            _ = try await center.kernel(for: UUID())
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? PracticeRuntimeError, .colabNotSignedIn)
        }
    }
}

// MARK: - Live

/// Runs against a real Jupyter server when one is given, e.g.
/// `TEST_RUNNER_FREDDIE_JUPYTER_URL=http://127.0.0.1:8888/ TEST_RUNNER_FREDDIE_JUPYTER_TOKEN=… xcodebuild … test`.
final class PracticeLiveJupyterTests: XCTestCase {
    func testRunsCodeAndPlotOnARealServer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let urlString = environment["FREDDIE_JUPYTER_URL"], let url = URL(string: urlString) else {
            throw XCTSkip("Set FREDDIE_JUPYTER_URL to run against a real Jupyter server.")
        }
        let client = JupyterKernelClient(endpoint: .token(environment["FREDDIE_JUPYTER_TOKEN"], baseURL: url))
        try await client.start()
        let events = PracticeLocked<[JupyterExecutionEvent]>([])
        let reply = try await client.execute("""
        import numpy as np, matplotlib.pyplot as plt
        x = np.linspace(0, 1, 5)
        print(x.sum())
        plt.plot(x, x**2); plt.show()
        x.shape
        """) { event in events.withValue { $0.append(event) } }
        XCTAssertEqual(reply.status, .ok)
        let outputs = events.current.compactMap { event -> PracticeCellOutput? in
            if case .output(let output) = event { return output }
            return nil
        }
        XCTAssertTrue(outputs.contains { $0.plainText.contains("2.5") })
        XCTAssertTrue(outputs.contains { if case .display(let data, _, _) = $0.kind { return data["image/png"] != nil } else { return false } })
        XCTAssertTrue(outputs.contains { $0.plainText == "(5,)" })

        let probe = PracticeTextCollector()
        _ = try await client.execute(PracticeKernelState.probeCode, storeHistory: false) { event in
            if case .output(let output) = event, case .stream(_, let text) = output.kind { probe.append(text) }
        }
        let state = try XCTUnwrap(PracticeKernelState(probeOutput: probe.text))
        XCTAssertTrue(state.variables.contains { $0.name == "x" && $0.shape == "(5,)" })
        XCTAssertFalse(state.variables.contains { $0.name.hasPrefix("__freddie") })

        let failing = try await client.execute("1/0") { _ in }
        XCTAssertEqual(failing.status, .error)
        await client.shutdown()
    }
}

// MARK: - Display

final class PracticeDisplayTests: XCTestCase {
    func testLineDiffKeepsChangesWithOneLineOfContext() {
        let old = (1...12).map { "line \($0)" }.joined(separator: "\n")
        let new = old.replacingOccurrences(of: "line 6", with: "line six")
        XCTAssertEqual(PracticeLineDiff.hunks(from: old, to: new), [
            .skipped(4),
            .context("line 5"),
            .removed("line 6"),
            .added("line six"),
            .context("line 7"),
            .skipped(5),
        ])
        XCTAssertEqual(PracticeLineDiff.hunks(from: old, to: old), [])
        XCTAssertEqual(PracticeLineDiff.hunks(from: "a", to: "a\nb"), [.context("a"), .added("b")])
    }

    func testPassageMarkdownIsReadBack() throws {
        let paperID = UUID()
        let seed = PracticeSelectionSeed(
            paperID: paperID,
            paperTitle: "Book",
            quote: "1. Encode text (with <|endoftext|>) into IDs.",
            localContext: nil,
            citation: PaperCitation(paperID: paperID, attachmentID: nil, pageIndex: 43, htmlSelector: nil, quotePrefix: "Encode text"),
            isExercise: false,
            citationLabel: "Raschka, 2024, p. 44"
        )
        let markdown = PracticePrompt.passageMarkdown(seed: seed, explanation: "Checks `<|endoftext|>`.\n\nSecond paragraph.")
        let passage = try XCTUnwrap(PracticePassageMarkdown(markdown))
        XCTAssertEqual(passage.quote, "1. Encode text (with <|endoftext|>) into IDs.")
        XCTAssertEqual(passage.label, "Raschka, 2024, p. 44")
        XCTAssertEqual(passage.citation.paperID, paperID)
        XCTAssertEqual(passage.citation.pageIndex, 43)
        XCTAssertEqual(passage.note, "Checks `<|endoftext|>`.\n\nSecond paragraph.")

        XCTAssertNil(PracticePassageMarkdown("> Just a quote someone typed.\n\nNo citation."))
        XCTAssertNil(PracticePassageMarkdown("# Heading"))
    }
}

// MARK: - Current screen

@MainActor
final class PracticeScreenContextTests: XCTestCase {
    func testTypedRequestCarriesTheScreenOrSaysItIsMissing() {
        let screen = PracticeScreenContext(pageNumber: 44, text: "  softmax(x)_i = exp(x_i) / sum_j exp(x_j)  ")
        let withScreen = PracticePrompt.messages(
            for: .instruction("Implement this formula", screen: screen),
            bookTitle: "Book",
            previousCells: [],
            kernelState: nil,
            languageName: "English"
        )[1].content
        XCTAssertTrue(withScreen.contains("page 44"))
        XCTAssertTrue(withScreen.contains("\"\"\"\nsoftmax(x)_i = exp(x_i) / sum_j exp(x_j)\n\"\"\""))
        XCTAssertTrue(withScreen.contains("Implement this formula"))
        XCTAssertLessThan(withScreen.range(of: "softmax")!.lowerBound, withScreen.range(of: "Implement this")!.lowerBound)

        let without = PracticePrompt.messages(
            for: .instruction("Implement this formula", screen: nil),
            bookTitle: "Book",
            previousCells: [],
            kernelState: nil,
            languageName: "English"
        )[1].content
        XCTAssertTrue(without.contains("screen is not included"))
        XCTAssertEqual(PracticeScreenContext(pageNumber: nil, text: String(repeating: "x", count: 9000)).text.count, PracticeScreenContext.maxCharacters)
    }

    func testOnlyTheOriginalSideReachesTheScreenModel() {
        let paperID = UUID()
        let original = UUID()
        let translated = UUID()
        let model = ReadingScreenModel.shared
        let sink = ReadingFocusSink(paperID: paperID, attachmentIDs: [original], model: LearningEchoModel(load: { ([], []) }, similarity: nil))
        sink.report(attachmentID: translated, pageIndex: 3, text: "Translated text")
        XCTAssertNotEqual(model.focus?.text, "Translated text")
        sink.report(attachmentID: original, pageIndex: 3, text: "Original text")
        XCTAssertEqual(model.focus(for: paperID)?.text, "Original text")
        XCTAssertEqual(model.focus(for: paperID)?.pageIndex, 3)
        XCTAssertNil(model.focus(for: UUID()), "Another book's screen is not offered")
        sink.report(attachmentID: original, pageIndex: 4, text: "   ")
        XCTAssertNil(model.focus(for: paperID), "A blank screen is not offered")
    }
}
