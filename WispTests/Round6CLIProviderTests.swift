import XCTest
@testable import Wisp

/// Audit round 6, part A.3: executable Python fakes standing in for the
/// real `claude` / `codex` / `agy` binaries, emitting each tool's real
/// wire format, driven through the REAL provider code (path resolution,
/// process spawn, NDJSON / JSON-RPC parsing, exit-status mapping).
/// Scripts are written to a temp dir with the exec bit set; the
/// providers find them through the configured cliPath, exactly like a
/// user-installed CLI.
///
/// Covered per provider where the format allows: success, crash after
/// partial output, stderr floods, a grandchild holding the pipes (the
/// #36 repro as a provider-level regression), and a missing binary.
/// Platform caveat asserted in-test where it bites: swift-corelibs'
/// Process.isRunning can latch, so the grandchild bounds are generous
/// and the strict semantics remain named macOS-CI checks (see doc).
final class Round6CLIProviderTests: XCTestCase {

    // MARK: - Scaffold

    private final class ChunkBox: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var chunks: [String] = []
        private(set) var error: Error?
        private(set) var done = false
        func add(_ chunk: String) { lock.lock(); chunks.append(chunk); lock.unlock() }
        func finish(_ error: Error?) { lock.lock(); self.error = error; done = true; lock.unlock() }
    }

    private func collect(_ stream: AsyncThrowingStream<String, Error>,
                         timeout: TimeInterval) async -> (chunks: [String], error: Error?, timedOut: Bool) {
        let box = ChunkBox()
        let work = Task {
            do {
                for try await chunk in stream { box.add(chunk) }
                box.finish(nil)
            } catch {
                box.finish(error)
            }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while !box.done && Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard box.done else {
            work.cancel()
            try? await Task.sleep(nanoseconds: 200_000_000)
            return (box.chunks, box.error, true)
        }
        return (box.chunks, box.error, false)
    }

    private func writeFake(_ name: String, _ source: String) throws -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("wisp-round6-cli-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        try source.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    private func messages() -> [[String: Any]] { [["role": "user", "content": "ping"]] }

    // MARK: - Claude Code (stream-json NDJSON)

    private let claudeOK = """
    #!/usr/bin/env python3
    import sys
    print('{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hello "}}}', flush=True)
    print('{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"from fake claude"}}}', flush=True)
    print('{"type":"result","subtype":"success","is_error":false,"result":"Hello from fake claude"}', flush=True)
    """

    func testClaudeFakeSuccessAssemblesAnswer() async throws {
        let path = try writeFake("fake-claude", claudeOK)
        let provider = ClaudeCodeCLIProvider()
        let config = ProviderConfig(cliPath: path)
        let (chunks, error, timedOut) = await collect(provider.stream(messages: messages(), config: config), timeout: 20)
        XCTAssertFalse(timedOut)
        XCTAssertNil(error)
        XCTAssertEqual(chunks.joined(), "Hello from fake claude")
    }

    func testClaudeFakeCrashAfterPartialIsFailureNotPartialSuccess() async throws {
        let path = try writeFake("fake-claude", """
        #!/usr/bin/env python3
        import sys
        print('{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"half an answer"}}}', flush=True)
        print("boom: the fake exploded", file=sys.stderr, flush=True)
        sys.exit(3)
        """)
        let provider = ClaudeCodeCLIProvider()
        let (chunks, error, timedOut) = await collect(provider.stream(messages: messages(), config: ProviderConfig(cliPath: path)), timeout: 20)
        XCTAssertFalse(timedOut)
        XCTAssertEqual(chunks, ["half an answer"], "the partial delta was streamed before the crash")
        guard case ProviderError.claudeCodeFailed(let detail, let status)? = error as? ProviderError else {
            return XCTFail("expected .claudeCodeFailed, got \(String(describing: error))")
        }
        XCTAssertEqual(status, 3)
        XCTAssertTrue(detail.contains("boom"), detail)
    }

    func testClaudeFakeStderrFloodDoesNotWedgeStdout() async throws {
        let path = try writeFake("fake-claude", """
        #!/usr/bin/env python3
        import sys
        block = "e" * 65536
        for _ in range(24):  # 1.5 MiB of stderr — far beyond the pipe buffer and the DrainBuffer tail
            sys.stderr.write(block)
            sys.stderr.flush()
        print('{"type":"result","subtype":"success","is_error":false,"result":"survived the flood"}', flush=True)
        """)
        let provider = ClaudeCodeCLIProvider()
        let (chunks, error, timedOut) = await collect(provider.stream(messages: messages(), config: ProviderConfig(cliPath: path)), timeout: 30)
        XCTAssertFalse(timedOut, "stderr must be drained concurrently or the child blocks on a full pipe")
        XCTAssertNil(error)
        XCTAssertEqual(chunks.joined(), "survived the flood")
    }

    func testClaudeFakeGrandchildHoldingPipesStillCompletes() async throws {
        // The #36 repro at provider level: the fake answers, forks a
        // 12 s grandchild that inherits BOTH pipes, and exits 0. True
        // EOF never arrives inside the window; the provider must treat
        // "process gone + drained" as the end.
        let path = try writeFake("fake-claude", """
        #!/usr/bin/env python3
        import subprocess, sys
        subprocess.Popen(["sleep", "12"], stdout=sys.stdout, stderr=sys.stderr)
        print('{"type":"result","subtype":"success","is_error":false,"result":"answered before the fork"}', flush=True)
        sys.exit(0)
        """)
        let provider = ClaudeCodeCLIProvider()
        let started = Date()
        let (chunks, error, timedOut) = await collect(provider.stream(messages: messages(), config: ProviderConfig(cliPath: path)), timeout: 25)
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertFalse(timedOut, "the stream must not wait for the grandchild's EOF")
        XCTAssertNil(error)
        XCTAssertEqual(chunks.joined(), "answered before the fork")
        XCTAssertLessThan(elapsed, 11, "completion must beat the grandchild's 12 s hold; took \(elapsed)s")
    }

    func testClaudeMissingBinaryIsNotFound() async throws {
        // Automatic detection is replaced, so this runs on machines with a real `claude`
        // installed without ever reaching it.
        var provider = ClaudeCodeCLIProvider()
        provider.detected = { nil }
        let path = "/nonexistent/definitely-not-claude"
        guard ClaudeCodeCLIProvider.resolvePath(path, detected: { nil }) == nil else {
            return XCTFail("streaming now would run a real claude")
        }
        let (_, error, timedOut) = await collect(provider.stream(messages: messages(), config: ProviderConfig(cliPath: path)), timeout: 10)
        XCTAssertFalse(timedOut)
        guard case ProviderError.claudeCodeNotFound? = error as? ProviderError else {
            return XCTFail("expected .claudeCodeNotFound, got \(String(describing: error))")
        }
    }

    // MARK: - Codex (app-server JSON-RPC over stdio)

    private let codexServerPrelude = """
    #!/usr/bin/env python3
    import json, sys

    def send(obj):
        sys.stdout.write(json.dumps(obj) + "\\n")
        sys.stdout.flush()

    def read():
        line = sys.stdin.readline()
        return json.loads(line) if line.strip() else None
    """

    func testCodexFakeAppServerCompletesTurn() async throws {
        let path = try writeFake("fake-codex", codexServerPrelude + """

        while True:
            request = read()
            if request is None:
                break
            method = request.get("method")
            if method == "initialize":
                send({"id": 0, "result": {}})
            elif method == "model/list":
                send({"id": 3, "result": {"data": [
                    {"id": "fake-1", "model": "fake-model", "isDefault": True,
                     "supportedReasoningEfforts": [], "serviceTiers": []}]}})
            elif method == "thread/start":
                send({"id": 1, "result": {"thread": {"id": "thread-1"}}})
            elif method == "turn/start":
                send({"method": "item/agentMessage/delta",
                      "params": {"threadId": "thread-1", "itemId": "item-1", "delta": "Hello "}})
                send({"method": "item/agentMessage/delta",
                      "params": {"threadId": "thread-1", "itemId": "item-1", "delta": "from fake codex"}})
                send({"method": "item/completed",
                      "params": {"threadId": "thread-1",
                                 "item": {"type": "agentMessage", "id": "item-1",
                                          "text": "Hello from fake codex"}}})
                send({"method": "turn/completed",
                      "params": {"threadId": "thread-1", "turn": {"status": "completed"}}})
                break
        """)
        let provider = CodexCLIProvider()
        let config = ProviderConfig(kind: .codexCLI, cliPath: path)
        let (chunks, error, timedOut) = await collect(provider.stream(messages: messages(), config: config), timeout: 25)
        XCTAssertFalse(timedOut)
        XCTAssertNil(error)
        XCTAssertEqual(chunks.joined(), "Hello from fake codex")
    }

    func testCodexFakeCrashMidTurnIsFailure() async throws {
        let path = try writeFake("fake-codex", codexServerPrelude + """

        while True:
            request = read()
            if request is None:
                break
            method = request.get("method")
            if method == "initialize":
                send({"id": 0, "result": {}})
            elif method == "model/list":
                send({"id": 3, "result": {"data": [
                    {"id": "fake-1", "model": "fake-model", "isDefault": True,
                     "supportedReasoningEfforts": [], "serviceTiers": []}]}})
            elif method == "thread/start":
                send({"id": 1, "result": {"thread": {"id": "thread-1"}}})
            elif method == "turn/start":
                send({"method": "item/agentMessage/delta",
                      "params": {"threadId": "thread-1", "itemId": "item-1", "delta": "partial"}})
                sys.stderr.write("codex fake died here\\n")
                sys.stderr.flush()
                sys.exit(3)
        """)
        let provider = CodexCLIProvider()
        let config = ProviderConfig(kind: .codexCLI, cliPath: path)
        let (_, error, timedOut) = await collect(provider.stream(messages: messages(), config: config), timeout: 25)
        XCTAssertFalse(timedOut)
        guard case ProviderError.codexFailed? = error as? ProviderError else {
            return XCTFail("expected .codexFailed, got \(String(describing: error))")
        }
    }

    func testCodexMissingBinaryIsNotFound() async throws {
        var provider = CodexCLIProvider()
        provider.detected = { nil }
        let path = "/nonexistent/definitely-not-codex"
        guard CodexCLIProvider.resolvePath(path, detected: { nil }) == nil else {
            return XCTFail("streaming now would run a real codex")
        }
        let config = ProviderConfig(kind: .codexCLI, cliPath: path)
        let (_, error, timedOut) = await collect(provider.stream(messages: messages(), config: config), timeout: 10)
        XCTAssertFalse(timedOut)
        guard case ProviderError.codexNotFound? = error as? ProviderError else {
            return XCTFail("expected .codexNotFound, got \(String(describing: error))")
        }
    }

    // MARK: - AGY (stream-json, step_update + result)

    func testAgyFakeSuccessAssemblesAnswer() async throws {
        let path = try writeFake("fake-agy", """
        #!/usr/bin/env python3
        import sys
        if len(sys.argv) > 1 and sys.argv[1] == "--version":
            print("1.1.27")
            sys.exit(0)
        print('{"event":"step_update","step_update":{"step_type":"agent_response","step_index":0,"text_delta":"Hello "}}', flush=True)
        print('{"event":"step_update","step_update":{"step_type":"agent_response","step_index":0,"text_delta":"from fake agy"}}', flush=True)
        print('{"event":"result","result":{"status":"SUCCESS","response":"Hello from fake agy"}}', flush=True)
        """)
        let provider = AgyCLIProvider()
        let config = ProviderConfig(cliPath: path)
        let (chunks, error, timedOut) = await collect(provider.stream(messages: messages(), config: config), timeout: 20)
        XCTAssertFalse(timedOut)
        XCTAssertNil(error)
        XCTAssertEqual(chunks.joined(), "Hello from fake agy")
    }

    func testAgyFakeFailureResultIsFailure() async throws {
        let path = try writeFake("fake-agy", """
        #!/usr/bin/env python3
        import sys
        print('{"event":"result","result":{"status":"FAILURE","error":"agy fake quota exhausted"}}', flush=True)
        """)
        let provider = AgyCLIProvider()
        let (chunks, error, timedOut) = await collect(provider.stream(messages: messages(), config: ProviderConfig(cliPath: path)), timeout: 20)
        XCTAssertFalse(timedOut)
        XCTAssertEqual(chunks, [])
        guard case ProviderError.agyFailed(let detail, _)? = error as? ProviderError else {
            return XCTFail("expected .agyFailed, got \(String(describing: error))")
        }
        XCTAssertTrue(detail.contains("quota exhausted"), detail)
    }

    func testAgyMissingBinaryIsNotFound() async throws {
        var provider = AgyCLIProvider()
        provider.detected = { nil }
        let path = "/nonexistent/definitely-not-agy"
        let resolved = await AgyCLIProvider.pathForUse(path, detected: { nil })
        guard resolved == nil else { return XCTFail("streaming now would run a real agy") }
        let (_, error, timedOut) = await collect(provider.stream(messages: messages(), config: ProviderConfig(cliPath: path)), timeout: 15)
        XCTAssertFalse(timedOut)
        guard case ProviderError.agyNotFound? = error as? ProviderError else {
            return XCTFail("expected .agyNotFound, got \(String(describing: error))")
        }
    }

    // MARK: - Watchdog

    /// A CLI stuck on an interactive login: it says why on stderr, then waits forever.
    private let stuckAtLogin = """
    #!/usr/bin/env python3
    import sys, time
    print("Please run the login command first", file=sys.stderr, flush=True)
    time.sleep(30)
    """

    private func fake(_ kind: CLIProvider, _ source: String, timeout: TimeInterval? = nil,
                      exitGrace: TimeInterval? = nil) throws -> (ChatProvider, ProviderConfig) {
        let path = try writeFake("fake-\(kind.rawValue)", source)
        let config = ProviderConfig(kind: .codexCLI, cliProvider: kind, cliPath: path)
        switch kind {
        case .claudeCode:
            var provider = ClaudeCodeCLIProvider()
            if let timeout { provider.timeout = timeout }
            if let exitGrace { provider.exitGrace = exitGrace }
            return (provider, config)
        case .codex:
            var provider = CodexCLIProvider()
            if let timeout { provider.timeout = timeout }
            return (provider, config)
        case .agy:
            var provider = AgyCLIProvider()
            if let timeout { provider.timeout = timeout }
            if let exitGrace { provider.exitGrace = exitGrace }
            return (provider, config)
        }
    }

    private func run(_ kind: CLIProvider, _ source: String, timeout: TimeInterval? = nil,
                     exitGrace: TimeInterval? = nil) async throws
        -> (chunks: [String], error: Error?, elapsed: TimeInterval) {
        let (provider, config) = try fake(kind, source, timeout: timeout, exitGrace: exitGrace)
        let started = Date()
        let (chunks, error, hung) = await collect(provider.stream(messages: messages(), config: config), timeout: 20)
        XCTAssertFalse(hung, "\(kind): the stream never ended")
        return (chunks, error, Date().timeIntervalSince(started))
    }

    /// The pieces of a CLI failure, whichever CLI reported it.
    private func failure(_ error: Error?) -> (kind: String, detail: String, number: Int) {
        switch error as? ProviderError {
        case .claudeCodeFailed(let detail, let status): return ("claude failed", detail, Int(status))
        case .codexFailed(let detail, let status): return ("codex failed", detail, Int(status))
        case .agyFailed(let detail, let status): return ("agy failed", detail, Int(status))
        case .claudeCodeTimedOut(let seconds, let detail): return ("claude timed out", detail, seconds)
        case .codexTimedOut(let seconds, let detail): return ("codex timed out", detail, seconds)
        case .agyTimedOut(let seconds, let detail): return ("agy timed out", detail, seconds)
        default: return (String(describing: error), "", 0)
        }
    }

    func testClaudeWatchdogReportsTheTimeoutWithTheStderrTail() async throws {
        let result = try await run(.claudeCode, stuckAtLogin, timeout: 3)
        let failure = failure(result.error)
        XCTAssertEqual(failure.kind, "claude timed out")
        XCTAssertEqual(failure.number, 3)
        XCTAssertTrue(failure.detail.contains("login command"), failure.detail)
        XCTAssertTrue(result.error?.localizedDescription.contains("login command") == true)
    }

    func testCodexWatchdogReportsTheTimeoutWithTheStderrTail() async throws {
        let result = try await run(.codex, stuckAtLogin, timeout: 3)
        let failure = failure(result.error)
        XCTAssertEqual(failure.kind, "codex timed out")
        XCTAssertEqual(failure.number, 3)
        XCTAssertTrue(failure.detail.contains("login command"), failure.detail)
    }

    func testAgyWatchdogReportsTheTimeoutWithTheStderrTail() async throws {
        // Killed with half a line on stdout: still a timeout, not a parse or network error.
        let result = try await run(.agy, """
        #!/usr/bin/env python3
        import sys, time
        print("Please run the login command first", file=sys.stderr, flush=True)
        sys.stdout.write('{"event":"step_up')
        sys.stdout.flush()
        time.sleep(30)
        """, timeout: 3)
        let failure = failure(result.error)
        XCTAssertEqual(failure.kind, "agy timed out")
        XCTAssertEqual(failure.number, 3)
        XCTAssertTrue(failure.detail.contains("login command"), failure.detail)
    }

    // MARK: - A CLI that answers and then does not exit

    private let claudeAnswersThenHangs = """
    #!/usr/bin/env python3
    import signal, sys, time
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    print('{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"done"}}}', flush=True)
    print('{"type":"result","subtype":"success","is_error":false,"result":"done"}', flush=True)
    time.sleep(30)
    """

    func testClaudeThatDoesNotExitAfterItsResultStillSucceeds() async throws {
        let result = try await run(.claudeCode, claudeAnswersThenHangs, exitGrace: 0.5)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.chunks, ["done"])
        XCTAssertLessThan(result.elapsed, 10)
    }

    func testAgyThatDoesNotExitAfterItsResultStillSucceeds() async throws {
        let result = try await run(.agy, """
        #!/usr/bin/env python3
        import time
        print('{"event":"result","result":{"status":"SUCCESS","response":"done"}}', flush=True)
        time.sleep(30)
        """, exitGrace: 0.5)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.chunks, ["done"])
        XCTAssertLessThan(result.elapsed, 10)
    }

    func testWatchdogFiringAfterTheResultKeepsTheAnswer() async throws {
        let result = try await run(.claudeCode, claudeAnswersThenHangs, timeout: 3, exitGrace: 15)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.chunks, ["done"])
        XCTAssertLessThan(result.elapsed, 10)
    }

    func testClaudeNonzeroExitAfterItsResultIsStillAFailure() async throws {
        let result = try await run(.claudeCode, """
        #!/usr/bin/env python3
        import sys
        print('{"type":"result","subtype":"success","is_error":false,"result":"done"}', flush=True)
        sys.exit(3)
        """)
        XCTAssertEqual(failure(result.error).kind, "claude failed")
        XCTAssertEqual(failure(result.error).number, 3)
    }

    // MARK: - Lines on stdout that are not events

    func testCodexSkipsNoiseAndBrokenLinesOnStdout() async throws {
        let result = try await run(.codex, codexServerPrelude + """

        def noise():
            sys.stdout.write("warning: config key is deprecated\\n{half a line\\n")
        noise(); read(); send({"id": 0, "result": {}})
        read(); read(); noise(); send({"id": 3, "result": {"data": []}})
        read(); send({"id": 1, "result": {"thread": {"id": "t"}}})
        read(); noise()
        send({"method": "item/agentMessage/delta", "params": {"threadId": "t", "itemId": "a", "delta": "ok"}})
        send({"method": "turn/completed", "params": {"threadId": "t", "turn": {"status": "completed"}}})
        """)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.chunks, ["ok"])
    }

    func testAgySkipsNoiseOnStdout() async throws {
        let result = try await run(.agy, """
        #!/usr/bin/env python3
        print('Update available: run agy update', flush=True)
        print('{broken', flush=True)
        print('{"event":"result","result":{"status":"SUCCESS","response":"ok"}}', flush=True)
        """)
        XCTAssertNil(result.error)
        XCTAssertEqual(result.chunks, ["ok"])
    }

    func testCrashInTheMiddleOfALineReportsTheExitStatusAndStderr() async throws {
        let crash = """
        sys.stdout.write('{"method":"item/agentMess')
        sys.stdout.flush()
        print("panic: the fake crashed", file=sys.stderr, flush=True)
        sys.exit(7)
        """
        let codex = try await run(.codex, codexServerPrelude + """

        read(); send({"id": 0, "result": {}})
        read(); read(); send({"id": 3, "result": {"data": []}})
        read(); send({"id": 1, "result": {"thread": {"id": "t"}}})
        read()

        """ + crash)
        let agy = try await run(.agy, "#!/usr/bin/env python3\nimport sys\n" + crash)
        for (result, kind) in [(codex, "codex failed"), (agy, "agy failed")] {
            let failure = failure(result.error)
            XCTAssertEqual(failure.kind, kind)
            XCTAssertEqual(failure.number, 7)
            XCTAssertTrue(failure.detail.contains("panic"), failure.detail)
        }
    }

    func testCodexDyingAtStartupIsReportedAsACodexFailure() async throws {
        // Writing the first request can hit a closed pipe; that is not a network error.
        let result = try await run(.codex, """
        #!/usr/bin/env python3
        import os, sys
        os.close(0)
        print("panic: cannot load config", file=sys.stderr, flush=True)
        sys.exit(2)
        """)
        XCTAssertEqual(failure(result.error).kind, "codex failed")
        XCTAssertTrue(failure(result.error).detail.contains("cannot load config"), failure(result.error).detail)
    }

    func testAnErrorPrintedOnlyOnStdoutReachesTheUser() async throws {
        let script = """
        #!/usr/bin/env python3
        import sys
        print("Invalid API key. Please log in again", flush=True)
        sys.exit(1)
        """
        for (cli, kind) in [(CLIProvider.claudeCode, "claude failed"), (.codex, "codex failed"), (.agy, "agy failed")] {
            let result = try await run(cli, script)
            let failure = failure(result.error)
            XCTAssertEqual(failure.kind, kind)
            XCTAssertTrue(failure.detail.contains("Please log in again"), "\(cli): \(failure.detail)")
        }
    }

    // MARK: - Cancel and quit

    /// A CLI that records its pid and working directory, says one thing and ignores SIGTERM.
    private func hanging(_ kind: CLIProvider, marker: URL) -> String {
        """
        #!/usr/bin/env python3
        import os, signal, time
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        open('\(marker.path).tmp', 'w').write(str(os.getpid()) + "\\n" + os.getcwd())
        os.rename('\(marker.path).tmp', '\(marker.path)')
        if '\(kind.rawValue)' == 'claudeCode':
            print('{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"first"}}}', flush=True)
        time.sleep(30)
        """
    }

    private func markerURL() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wisp-marker-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func waitUntil(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(10)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
        return condition()
    }

    private func pidAndDirectory(_ marker: URL) throws -> (pid: pid_t, directory: String) {
        let lines = try String(contentsOf: marker, encoding: .utf8).split(separator: "\n")
        return (try XCTUnwrap(pid_t(lines[0])), String(lines[1]))
    }

    func testClaudeCancellationStopsTheCLIAndRemovesItsWorkspace() async throws {
        let marker = markerURL()
        let (provider, config) = try fake(.claudeCode, hanging(.claudeCode, marker: marker))
        let answered = expectation(description: "first chunk")
        let reader = Task {
            do {
                for try await _ in provider.stream(messages: messages(), config: config) { answered.fulfill() }
            } catch {}
        }
        await fulfillment(of: [answered], timeout: 10)
        let (pid, directory) = try pidAndDirectory(marker)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory))
        reader.cancel()
        await reader.value
        let stopped = await waitUntil { kill(pid, 0) != 0 && !FileManager.default.fileExists(atPath: directory) }
        XCTAssertTrue(stopped, "the CLI and its screenshot folder must not outlive a cancelled question")
    }

    func testTerminateAllStopsEveryCLIAndRemovesTheirWorkspacesBeforeReturning() async throws {
        var markers: [URL] = []
        var readers: [Task<Void, Never>] = []
        for kind in CLIProvider.allCases {
            let marker = markerURL()
            markers.append(marker)
            let (provider, config) = try fake(kind, hanging(kind, marker: marker))
            readers.append(Task {
                do { for try await _ in provider.stream(messages: [], config: config) {} } catch {}
            })
        }
        let allRunning = await waitUntil { markers.allSatisfy { FileManager.default.fileExists(atPath: $0.path) } }
        XCTAssertTrue(allRunning)
        let runs = try markers.map { try pidAndDirectory($0) }

        let started = Date()
        CLIRuns.terminateAll()
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "quitting must not hang on a stubborn CLI")
        for run in runs {
            XCTAssertFalse(FileManager.default.fileExists(atPath: run.directory), run.directory)
        }
        let allGone = await waitUntil { runs.allSatisfy { kill($0.pid, 0) != 0 } }
        XCTAssertTrue(allGone)
        for reader in readers { await reader.value }
    }

    #if canImport(Darwin)
    /// A CLI starts processes of its own (the real ones start a wrapper script and a row of MCP
    /// servers, each in its own process group). Stopping the CLI must stop those too: once the CLI
    /// is gone they are nobody's children and would run on unseen.
    private func hangingWithHelper(marker: URL) -> String {
        """
        #!/usr/bin/env python3
        import os, subprocess, sys, time
        helper = subprocess.Popen(
            [sys.executable, '-c', 'import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(30)'],
            start_new_session=True)
        open('\(marker.path).tmp', 'w').write(str(os.getpid()) + "\\n" + os.getcwd() + "\\n" + str(helper.pid))
        os.rename('\(marker.path).tmp', '\(marker.path)')
        time.sleep(30)
        """
    }

    private func helperPID(_ marker: URL) throws -> pid_t {
        let lines = try String(contentsOf: marker, encoding: .utf8).split(separator: "\n")
        return try XCTUnwrap(pid_t(lines[2]))
    }

    func testTerminateAllAlsoStopsWhatTheCLIStarted() async throws {
        let marker = markerURL()
        let (provider, config) = try fake(.agy, hangingWithHelper(marker: marker))
        let reader = Task {
            do { for try await _ in provider.stream(messages: [], config: config) {} } catch {}
        }
        let running = await waitUntil { FileManager.default.fileExists(atPath: marker.path) }
        XCTAssertTrue(running)
        let cli = try pidAndDirectory(marker).pid
        let helper = try helperPID(marker)
        XCTAssertEqual(ProcessTree.descendants(of: cli), [helper])

        CLIRuns.terminateAll()
        let allGone = await waitUntil { kill(cli, 0) != 0 && kill(helper, 0) != 0 }
        XCTAssertTrue(allGone, "the helper ignores SIGTERM and lives in its own session; it must still go")
        await reader.value
    }

    func testCancellingAQuestionAlsoStopsWhatTheCLIStarted() async throws {
        let marker = markerURL()
        let (provider, config) = try fake(.agy, hangingWithHelper(marker: marker))
        let reader = Task {
            do { for try await _ in provider.stream(messages: messages(), config: config) {} } catch {}
        }
        let running = await waitUntil { FileManager.default.fileExists(atPath: marker.path) }
        XCTAssertTrue(running)
        let cli = try pidAndDirectory(marker).pid
        let helper = try helperPID(marker)
        reader.cancel()
        await reader.value
        let allGone = await waitUntil { kill(cli, 0) != 0 && kill(helper, 0) != 0 }
        XCTAssertTrue(allGone)
    }
    #endif

    func testARunAbandonedByTerminateAllCannotStartAProcess() throws {
        let box = CLIRunBox()
        let directory = try box.makeWorkDirectory(prefix: "Wisp-claude")
        defer { CLITemporaryDirectory.remove(directory) }
        CLIRuns.terminateAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["0"]
        XCTAssertThrowsError(try box.start(process))
    }
}
