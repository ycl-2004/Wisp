import XCTest
@testable import Wisp

/// Audit round 6, part A.1/A.2 (real-socket leg): a throwaway Python
/// HTTP server on 127.0.0.1 serving scripted responses, driven through
/// the app's REAL provider + Ollama probe code over a real TCP
/// connection — no URLProtocol, no shimmed transport (the provider's
/// loopback HTTP exception is the designed seam: endpoint() allows
/// http only for loopback hosts). The server script is written to a
/// temp directory by the test; nothing here touches app sources.
///
/// Modes: cloud-ok (SSE in flushed pieces), cloud-400 (JSON error),
/// chat-400 (the model list answers, every chat request is a 400),
/// models-ok / models-wrongshape (the Ollama /v1/models probe shapes —
/// the wrong shape is exactly what a native /api/tags-style payload
/// looks like, the #50 regression), models-empty (data: [] is a REAL
/// zero-model answer and must read as running, not failed).
final class Round6RealServerTests: XCTestCase {

    private static let serverSource = """
    import json, sys, time
    from http.server import BaseHTTPRequestHandler, HTTPServer

    mode = sys.argv[1]

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def reply(self, status, body, content_type="application/json"):
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if self.path.endswith("/models"):
                if mode in ("models-ok", "caption-echo", "chat-400", "chat-400-slow"):
                    self.reply(200, b'{"data":[{"id":"fake-b"},{"id":"fake-a"}]}')
                elif mode == "models-empty":
                    self.reply(200, b'{"data":[]}')
                elif mode == "models-wrongshape":
                    self.reply(200, b'{"models":[{"name":"fake-a","size":1}]}')
                elif mode == "models-slow":
                    time.sleep(3)
                    self.reply(200, b'{"data":[]}')
                else:
                    self.reply(404, b'{}')
            else:
                self.reply(404, b'{}')

        def do_POST(self):
            length = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(length) if length else b""
            if mode == "chat-400-slow":
                time.sleep(0.6)
            if mode in ("cloud-400", "chat-400", "chat-400-slow"):
                self.reply(400, b'{"error":{"message":"real-server says no"}}')
                return
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            pieces = [
                b'data: {"choices":[{"delta":{"content":"real "}}]}\\n\\n',
                b'data: {"choices":[{"delta":{"content":"socket "}}]}\\n\\n',
                b'data: {"choices":[{"delta":{"content":"answer"}}]}\\n\\n',
                b'data: [DONE]\\n\\n',
            ]
            if mode == "caption-echo":
                messages = json.dumps(json.loads(body)["messages"], ensure_ascii=False)
                payload = json.dumps({"choices": [{"delta": {"content": messages}}]}).encode()
                pieces = [b'data: ' + payload + b'\\n\\n', b'data: [DONE]\\n\\n']
            for piece in pieces:
                self.wfile.write(piece)
                self.wfile.flush()
                time.sleep(0.01)

    server = HTTPServer(("127.0.0.1", 0), Handler)
    print(server.server_address[1], flush=True)
    server.serve_forever()
    """

    private var serverProcess: Process?
    private var serverPort: Int?

    override func tearDown() {
        serverProcess?.terminate()
        serverProcess = nil
        serverPort = nil
        super.tearDown()
    }

    private func startServer(mode: String) throws -> Int {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("wisp-round6-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let script = directory.appendingPathComponent("server.py")
        try Self.serverSource.write(to: script, atomically: true, encoding: .utf8)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path, mode]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = Pipe()
        try process.run()
        serverProcess = process

        // The server prints its ephemeral port as its first line.
        var buffer = Data()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let chunk = stdout.fileHandleForReading.availableData
            if !chunk.isEmpty {
                buffer.append(chunk)
                if let text = String(data: buffer, encoding: .utf8),
                   let line = text.split(separator: "\n").first,
                   let port = Int(line) {
                    serverPort = port
                    return port
                }
            }
            if !process.isRunning { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        throw NSError(domain: "Round6RealServer", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "server did not report a port"])
    }

    private func baseURL(_ port: Int) -> String { "http://127.0.0.1:\(port)/v1" }

    // MARK: - Cloud provider over a real socket

    func testCloudSSEOverRealSocket() async throws {
        let port = try startServer(mode: "cloud-ok")
        let provider = OpenAICompatibleProvider()
        let config = ProviderConfig(baseURL: baseURL(port), apiKey: "placeholder", model: "fake")
        var chunks: [String] = []
        for try await chunk in provider.stream(messages: [["role": "user", "content": "q"]],
                                               config: config) {
            chunks.append(chunk)
        }
        XCTAssertEqual(chunks, ["real ", "socket ", "answer"])
    }

    func testCloud400OverRealSocketMapsMessage() async throws {
        let port = try startServer(mode: "cloud-400")
        let provider = OpenAICompatibleProvider()
        let config = ProviderConfig(baseURL: baseURL(port), apiKey: "placeholder", model: "fake")
        do {
            for try await _ in provider.stream(messages: [["role": "user", "content": "q"]],
                                               config: config) {}
            XCTFail("a 400 must throw")
        } catch let error as ProviderError {
            guard case .http(let code, let message) = error else {
                return XCTFail("expected .http, got \(error)")
            }
            XCTAssertEqual(code, 400)
            XCTAssertTrue(message.contains("real-server says no"), message)
        }
    }

    #if os(macOS) && !SWIFT_PACKAGE
    @MainActor
    func testAutomaticCaptionAnswerPreservesDraftAndExcludesItFromRequest() async throws {
        let port = try startServer(mode: "caption-echo")
        let model = AssistantModel.shared
        let settings = model.settings
        let captions = LiveCaptions.shared
        let saved = (settings.providerKind, settings.ollamaBaseURL, settings.ollamaModel,
                     captions.asksThroughAPI, model.input, model.errorText, model.isCollapsed, model.store.activeID)
        defer {
            model.stopStreaming()
            model.store.discardEphemeral()
            model.store.activeID = saved.7
            settings.providerKind = saved.0
            settings.ollamaBaseURL = saved.1
            settings.ollamaModel = saved.2
            captions.asksThroughAPI = saved.3
            model.input = saved.4
            model.errorText = saved.5
            model.setCollapsedSilently(saved.6)
        }
        settings.providerKind = ProviderKind.ollama.rawValue
        settings.ollamaBaseURL = baseURL(port)
        settings.ollamaModel = "fake-a"
        captions.asksThroughAPI = false
        let draft = "Private unsent draft"
        let words = "Where does the test file go?"
        model.input = draft
        await model.refreshOnboardingReadiness()

        model.runAutomaticCaptionCommand(QuickCommand.captionDefaults[0], words: words)
        let deadline = Date().addingTimeInterval(5)
        while (model.isPreparingResponse || model.isStreaming) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertEqual(model.lastResponseTiming?.outcome, "completed")
        XCTAssertEqual(model.input, draft)
        let messages = try XCTUnwrap(model.store.active?.messages)
        XCTAssertEqual(messages.count, 2)
        let echoedRequest = try XCTUnwrap(messages.last?.text)
        XCTAssertTrue(echoedRequest.contains(words))
        XCTAssertFalse(echoedRequest.contains(draft))
    }

    /// Points the panel at a scripted server that refuses every chat request, with a conversation
    /// that lives in memory only (nothing reaches the saved ones), and puts everything back.
    @MainActor
    private func withRefusedQuestions(mode: String,
                                      _ body: (AssistantModel, Conversation) async throws -> Void) async throws {
        let port = try startServer(mode: mode)
        let model = AssistantModel.shared
        let settings = model.settings
        let saved = (settings.providerKind, settings.ollamaBaseURL, settings.ollamaModel,
                     model.input, model.errorText, model.isCollapsed, model.store.activeID)
        defer {
            model.stopStreaming()
            model.store.discardEphemeral()
            model.store.activeID = saved.6
            settings.providerKind = saved.0
            settings.ollamaBaseURL = saved.1
            settings.ollamaModel = saved.2
            model.input = saved.3
            model.errorText = saved.4
            model.setCollapsedSilently(saved.5)
        }
        settings.providerKind = ProviderKind.ollama.rawValue
        settings.ollamaBaseURL = baseURL(port)
        settings.ollamaModel = "fake-a"
        model.input = ""
        await model.refreshOnboardingReadiness()
        try await body(model, model.store.activateEphemeral(title: "kept title"))
    }

    @MainActor
    private func wait(for model: AssistantModel, until done: @MainActor (AssistantModel) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !done(model) && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done(model), "timed out")
    }

    @MainActor private static func isIdle(_ model: AssistantModel) -> Bool { !model.isPreparingResponse && !model.isStreaming }
    @MainActor private static func isStreaming(_ model: AssistantModel) -> Bool { model.isStreaming }

    /// A question that got no answer at all must not stay in the conversation: the next one would
    /// follow it with nothing in between. It goes back to the input box so Return sends it again.
    @MainActor
    func testQuestionThatGetsNoAnswerIsWithdrawnAndReturnedToTheInput() async throws {
        try await withRefusedQuestions(mode: "chat-400") { model, conversation in
            XCTAssertTrue(model.send(question: "first question", mode: .quick, screenshot: false))
            try await wait(for: model, until: Self.isIdle)
            XCTAssertEqual(model.lastResponseTiming?.outcome, "failed")
            XCTAssertNotNil(model.errorText)
            XCTAssertEqual(model.store.active?.messages.count, 0)
            XCTAssertEqual(model.input, "first question")

            // Asking again after a failure leaves no unanswered question behind either.
            XCTAssertTrue(model.send(question: "second question", mode: .quick, screenshot: false))
            try await wait(for: model, until: Self.isIdle)
            XCTAssertEqual(model.store.active?.messages.count, 0)
            XCTAssertEqual(model.input, "second question")
            XCTAssertEqual(model.store.active?.title, conversation.title,
                           "a title that did not come from the question stays")
        }
    }

    /// Withdrawing must never lose words: with something new in the input box there is nowhere to
    /// put the question back, so it stays in the conversation.
    @MainActor
    func testQuestionStaysWhenTheInputHoldsSomethingElse() async throws {
        try await withRefusedQuestions(mode: "chat-400-slow") { model, _ in
            XCTAssertTrue(model.send(question: "first question", mode: .quick, screenshot: false))
            try await wait(for: model, until: Self.isStreaming)
            model.input = "next thought"
            try await wait(for: model, until: Self.isIdle)
            XCTAssertEqual(model.store.active?.messages.map(\.text), ["first question"])
            XCTAssertEqual(model.input, "next thought")
        }
    }

    /// Nor does it land in the input box of a conversation it was not asked in.
    @MainActor
    func testQuestionStaysWhenAnotherConversationIsOpen() async throws {
        try await withRefusedQuestions(mode: "chat-400-slow") { model, conversation in
            XCTAssertTrue(model.send(question: "first question", mode: .quick, screenshot: false))
            try await wait(for: model, until: Self.isStreaming)
            model.store.activeID = nil
            try await wait(for: model, until: Self.isIdle)
            XCTAssertEqual(model.store.conversations.first { $0.id == conversation.id }?.messages.map(\.text),
                           ["first question"])
            XCTAssertEqual(model.input, "")
        }
    }

    /// A command gives back the draft it took, not its own prompt: running it again would
    /// otherwise send the prompt twice, and Return would send it without the command's settings.
    @MainActor
    func testFailedCommandReturnsOnlyTheDraft() async throws {
        try await withRefusedQuestions(mode: "chat-400") { model, _ in
            let command = QuickCommand(title: "Translate", prompt: "Translate this.", mode: .quick,
                                       includesScreenshot: false)
            model.input = "some material"
            model.run(command)
            try await wait(for: model, until: Self.isIdle)
            XCTAssertEqual(model.lastResponseTiming?.outcome, "failed")
            XCTAssertEqual(model.store.active?.messages.count, 0)
            XCTAssertEqual(model.input, "some material")

            model.input = ""
            model.run(command)
            try await wait(for: model, until: Self.isIdle)
            XCTAssertEqual(model.store.active?.messages.count, 0)
            XCTAssertEqual(model.input, "", "a command with no draft has nothing to give back")
        }
    }

    /// The input box is not saved, so a question withdrawn while quitting would be gone for good.
    @MainActor
    func testQuittingBeforeTheFirstWordKeepsTheQuestion() async throws {
        try await withRefusedQuestions(mode: "chat-400-slow") { model, _ in
            XCTAssertTrue(model.send(question: "first question", mode: .quick, screenshot: false))
            try await wait(for: model, until: Self.isStreaming)
            model.settleBeforeTermination()
            XCTAssertEqual(model.store.active?.messages.map(\.text), ["first question"])
            XCTAssertEqual(model.input, "")
            XCTAssertFalse(model.isStreaming)
        }
    }
    #endif

    // MARK: - Ollama probe against scripted /v1/models shapes

    func testOllamaProbeRunningSortsModelIDs() async throws {
        let port = try startServer(mode: "models-ok")
        let status = await OllamaSupport.probe(baseURL: baseURL(port))
        guard case .running(let models) = status else {
            return XCTFail("expected .running, got \(status)")
        }
        XCTAssertEqual(models, ["fake-a", "fake-b"])
    }

    func testOllamaProbeEmptyDataIsRunningWithZeroModels() async throws {
        let port = try startServer(mode: "models-empty")
        let status = await OllamaSupport.probe(baseURL: baseURL(port))
        guard case .running(let models) = status else {
            return XCTFail("expected .running([]), got \(status)")
        }
        XCTAssertEqual(models, [])
    }

    func testOllamaProbeWrongShapeIsFailedNotRunning() async throws {
        // The #50 regression: an unrecognized shape must never read as
        // "running with zero models".
        let port = try startServer(mode: "models-wrongshape")
        let status = await OllamaSupport.probe(baseURL: baseURL(port))
        guard case .failed = status else {
            return XCTFail("expected .failed for a wrong-shape body, got \(status)")
        }
    }

    func testOllamaProbeTimeoutIsNotReportedAsNotRunning() async throws {
        // A server that accepts the connection but is slow to answer (busy loading a
        // model) is running: "not running" would offer to start a second one.
        let port = try startServer(mode: "models-slow")
        let status = await OllamaSupport.probe(baseURL: baseURL(port), timeout: 0.5)
        guard case .failed = status else {
            return XCTFail("expected .failed for a slow server, got \(status)")
        }
    }

    func testOllamaProbeConnectionRefusedIsNotRunning() async throws {
        // Reserve an ephemeral port and release it, so nothing listens:
        // bind via a one-shot python, read the port, let it exit.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", """
        import socket
        sock = socket.socket()
        sock.bind(("127.0.0.1", 0))
        print(sock.getsockname()[1], flush=True)
        """]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        let text = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let port = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        XCTAssertGreaterThan(port, 0)
        let status = await OllamaSupport.probe(baseURL: baseURL(port))
        guard case .notRunning = status else {
            return XCTFail("expected .notRunning, got \(status)")
        }
    }
}
