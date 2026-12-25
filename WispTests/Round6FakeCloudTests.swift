import XCTest
@testable import Wisp

/// Audit round 6, part A.1: the REAL `OpenAICompatibleProvider` driven
/// end-to-end against a scripted in-process endpoint (URLProtocol — the
/// seam the harness already uses, e.g. ResponseModeTests). No external
/// services, no keys: the provider's request construction, status/error
/// mapping, SSE assembly, and the round 2/4/5 caps (#10 line + error
/// body, #52 cumulative) are all exercised through its public stream API.
///
/// Fidelity notes (also in docs/records/AUDIT-ROUND5.md): on Linux the provider
/// reads through the harness's whole-response `bytes(for:)` shim, so
/// bytes arrive buffered rather than incrementally. Everything except
/// *timing* (time-to-first-token, mid-stream partial delivery before a
/// disconnect) is proven here; those two are macOS-only by
/// construction. Separately, swift-corelibs' URLProtocol delivers only
/// the LAST didLoad chunk (measured: 3 chunks of 7+15+4 bytes arrived
/// as 4), so the stub sends each scripted body as one didLoad —
/// transport-split invariance is already covered at the pipeline level
/// by SSEFuzzTests.
private final class Round6StubProtocol: URLProtocol {
    struct Script {
        var status: Int = 200
        var chunks: [Data] = []
        var failure: Error?
    }

    static var script = Script()
    static var requestBodies: [[String: Any]] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
        }
        if let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            Self.requestBodies.append(body)
        }
        let script = Self.script
        let response = HTTPURLResponse(url: request.url!, statusCode: script.status,
                                       httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // One didLoad for the whole body: corelibs drops all but the
        // last chunk (see the class doc).
        let body = script.chunks.reduce(Data()) { $0 + $1 }
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        if let failure = script.failure {
            client?.urlProtocol(self, didFailWithError: failure)
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

final class Round6FakeCloudTests: XCTestCase {

    private func provider() -> OpenAICompatibleProvider {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Round6StubProtocol.self]
        return OpenAICompatibleProvider(configuration: configuration)
    }

    private func config() -> ProviderConfig {
        ProviderConfig(baseURL: "https://fake.invalid/v1", apiKey: "round6-key", model: "fake-model")
    }

    private func collect(_ provider: OpenAICompatibleProvider,
                         _ config: ProviderConfig) async -> (chunks: [String], error: Error?) {
        var chunks: [String] = []
        do {
            for try await chunk in provider.stream(messages: [["role": "user", "content": "q"]],
                                                   config: config) {
                chunks.append(chunk)
            }
            return (chunks, nil)
        } catch {
            return (chunks, error)
        }
    }

    private func sse(_ content: String) -> String {
        "data: {\"choices\":[{\"delta\":{\"content\":\(jsonString(content))}}]}\n\n"
    }

    private func jsonString(_ value: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [value])
        let text = String(decoding: data, as: UTF8.self)
        return String(text.dropFirst().dropLast()) // strip the [ ]
    }

    // MARK: - Happy path

    func testNormalSSEAssemblesDeltasInOrderAndStopsAtDone() async {
        // A delta AFTER [DONE] must never reach the user. (Byte-level
        // transport splits are covered by SSEFuzzTests; corelibs
        // URLProtocol cannot deliver them — see the class doc.)
        let body = sse("Hello, ") + sse("wisp") + sse("!") + "data: [DONE]\n\n" + sse("LATE")
        Round6StubProtocol.script = .init(chunks: [Data(body.utf8)])
        Round6StubProtocol.requestBodies = []
        let (chunks, error) = await collect(provider(), config())
        XCTAssertNil(error)
        XCTAssertEqual(chunks, ["Hello, ", "wisp", "!"])
        // The request the provider actually built:
        let sent = Round6StubProtocol.requestBodies.first
        XCTAssertEqual(sent?["model"] as? String, "fake-model")
        XCTAssertEqual(sent?["stream"] as? Bool, true)
        XCTAssertNotNil(sent?["messages"])
    }

    func testMalformedLinesMidStreamAreSkipped() async {
        let body = sse("A")
            + "data: {not json at all\n\n"
            + "garbage line without prefix\n\n"
            + sse("B") + "data: [DONE]\n\n"
        Round6StubProtocol.script = .init(chunks: [Data(body.utf8)])
        let (chunks, error) = await collect(provider(), config())
        XCTAssertNil(error)
        XCTAssertEqual(chunks, ["A", "B"])
    }

    func testInStreamErrorEndsTheAnswerWithAnErrorNotText() async {
        // HTTP 200, then the gateway reports a failure inside the stream. The
        // text so far is kept; the error is an error, never part of the answer.
        let body = sse("A")
            + "data: {\"error\":{\"message\":\"Provider returned error\"}}\n\n"
            + sse("never shown") + "data: [DONE]\n\n"
        Round6StubProtocol.script = .init(chunks: [Data(body.utf8)])
        let (chunks, error) = await collect(provider(), config())
        XCTAssertEqual(chunks, ["A"])
        guard case ProviderError.upstream(let message)? = error as? ProviderError else {
            return XCTFail("expected .upstream, got \(String(describing: error))")
        }
        XCTAssertEqual(message, "Provider returned error")
    }

    func testStreamThatEndsWithoutDoneOrFinishReasonIsIncomplete() async {
        // A proxy closing the connection cleanly mid-answer used to be saved as a
        // complete answer.
        Round6StubProtocol.script = .init(chunks: [Data((sse("half an ") + sse("answer")).utf8)])
        let (chunks, error) = await collect(provider(), config())
        XCTAssertEqual(chunks, ["half an ", "answer"])
        guard case ProviderError.incompleteStream? = error as? ProviderError else {
            return XCTFail("expected .incompleteStream, got \(String(describing: error))")
        }
    }

    func testFinishReasonWithoutDoneStillCompletes() async {
        // Some gateways close after the finish_reason chunk without sending [DONE].
        let finish = "data: {\"choices\":[{\"delta\":{\"content\":\".\"},\"finish_reason\":\"stop\"}]}\n\n"
        Round6StubProtocol.script = .init(chunks: [Data((sse("done") + finish).utf8)])
        let (chunks, error) = await collect(provider(), config())
        XCTAssertNil(error)
        XCTAssertEqual(chunks, ["done", "."])
    }

    func testOutputLimitKeepsPartialTextButNeverCompletesSuccessfully() async {
        let finish = #"data: {"choices":[{"delta":{"content":"last words"},"finish_reason":"length"}]}"#
        for ending in ["", "\n\ndata: [DONE]\n\n"] {
            let body = sse("partial ") + finish + ending
            Round6StubProtocol.script = .init(chunks: [Data(body.utf8)])
            let (chunks, error) = await collect(provider(), config())
            XCTAssertEqual(chunks, ["partial ", "last words"])
            guard case ProviderError.outputLimitReached? = error as? ProviderError else {
                XCTFail("expected .outputLimitReached, got \(String(describing: error))")
                continue
            }
        }
    }

    // MARK: - Error mapping

    func testNon2xxJSONErrorBodyMapsServerMessage() async {
        Round6StubProtocol.script = .init(
            status: 400,
            chunks: [Data(#"{"error":{"message":"model fake-model does not exist"}}"#.utf8)])
        let (_, error) = await collect(provider(), config())
        guard case ProviderError.http(let code, let message)? = error as? ProviderError else {
            return XCTFail("expected .http, got \(String(describing: error))")
        }
        XCTAssertEqual(code, 400)
        XCTAssertTrue(message.contains("does not exist"), message)
    }

    func testErrorBodyIsCappedAt64KiBAndMappedFromTheHead() async {
        // The stream path caps the error body with CappedDataBuffer
        // (#10): only the first 64 KiB is kept, and mapError works from
        // the head — where the error JSON lives. A 400 with a 200 KiB
        // body (JSON head + junk tail) still maps precisely, and a 401
        // still maps to .unauthorized; memory stays bounded either way.
        var body = Data(#"{"error":{"message":"head message survives"}}"#.utf8)
        body.append(Data(repeating: 0x61, count: 200_000))
        Round6StubProtocol.script = .init(status: 400, chunks: [body])
        let (_, error400) = await collect(provider(), config())
        guard case ProviderError.http(let code, let message)? = error400 as? ProviderError else {
            return XCTFail("expected .http, got \(String(describing: error400))")
        }
        XCTAssertEqual(code, 400)
        XCTAssertTrue(message.contains("head message survives"), message)

        Round6StubProtocol.script = .init(status: 401, chunks: [body])
        let (_, error401) = await collect(provider(), config())
        guard case ProviderError.unauthorized? = error401 as? ProviderError else {
            return XCTFail("expected .unauthorized, got \(String(describing: error401))")
        }
    }

    func testAbruptDisconnectThrowsInsteadOfHangingOrFakingSuccess() async {
        Round6StubProtocol.script = .init(
            chunks: [Data(sse("partial").utf8)],
            failure: URLError(.networkConnectionLost))
        let (chunks, error) = await collect(provider(), config())
        XCTAssertNotNil(error)
        // Whole-response shim fidelity: on Linux no partial delta is
        // delivered before the failure (macOS bytes would deliver it).
        XCTAssertEqual(chunks, [])
    }

    // MARK: - 2xx that is not a chat answer (usually a Base URL missing /v1)

    func testHTMLPageWith200IsReportedAsNotStreaming() async {
        let page = "<!DOCTYPE html>\n<html><head><title>gateway console</title></head></html>\n"
        Round6StubProtocol.script = .init(chunks: [Data(page.utf8)])
        let (chunks, error) = await collect(provider(), config())
        XCTAssertEqual(chunks, [])
        guard case ProviderError.notStreaming(let head)? = error as? ProviderError else {
            return XCTFail("expected .notStreaming, got \(String(describing: error))")
        }
        XCTAssertTrue(head.hasPrefix("<!DOCTYPE html>"), head)
        XCTAssertTrue(error?.localizedDescription.contains("/v1") == true)
    }

    func testEmptyBodyWith200IsReportedAsNotStreaming() async {
        Round6StubProtocol.script = .init(chunks: [])
        let (_, error) = await collect(provider(), config())
        guard case ProviderError.notStreaming? = error as? ProviderError else {
            return XCTFail("expected .notStreaming, got \(String(describing: error))")
        }
    }

    func testErrorObjectWith200CarriesTheServerMessage() async {
        Round6StubProtocol.script = .init(chunks: [Data(#"{"error":{"message":"unknown route"}}"#.utf8)])
        let (_, error) = await collect(provider(), config())
        guard case ProviderError.http(let code, let message)? = error as? ProviderError else {
            return XCTFail("expected .http, got \(String(describing: error))")
        }
        XCTAssertEqual(code, 200)
        XCTAssertEqual(message, "unknown route")
    }

    func testStreamOfOnlyKeepAliveCommentsIsInterruptedNotMisconfigured() async {
        Round6StubProtocol.script = .init(chunks: [Data(": keep-alive\n\n: keep-alive\n\n".utf8)])
        let (_, error) = await collect(provider(), config())
        guard case ProviderError.incompleteStream? = error as? ProviderError else {
            return XCTFail("expected .incompleteStream, got \(String(describing: error))")
        }
    }

    private func validationError() async -> Error? {
        do {
            try await provider().validate(config: config())
            return nil
        } catch {
            return error
        }
    }

    func testValidateRejectsA2xxThatIsNotAChatAnswer() async {
        for body in ["<!DOCTYPE html><html>console</html>", "", "{}", #"{"choices":[]}"#, #"{"data":[]}"#] {
            Round6StubProtocol.script = .init(chunks: [Data(body.utf8)])
            let error = await validationError()
            guard case ProviderError.notChatResponse? = error as? ProviderError else {
                XCTFail("body \(body): expected .notChatResponse, got \(String(describing: error))")
                continue
            }
        }
        Round6StubProtocol.script = .init(chunks: [Data(#"{"error":{"message":"no such model"}}"#.utf8)])
        let error = await validationError()
        guard case ProviderError.http(let code, let message)? = error as? ProviderError else {
            return XCTFail("expected .http, got \(String(describing: error))")
        }
        XCTAssertEqual(code, 200)
        XCTAssertEqual(message, "no such model")
    }

    func testValidateAcceptsAChatAnswerCutShortByTheProbeLimit() async {
        let body = #"{"choices":[{"index":0,"message":{"role":"assistant","content":""},"finish_reason":"length"}]}"#
        Round6StubProtocol.script = .init(chunks: [Data(body.utf8)])
        let error = await validationError()
        XCTAssertNil(error)
    }

    func testValidateAcceptsAGatewayThatStreamsAnyway() async {
        let body = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"OK\"}}]}\n\ndata: [DONE]\n\n"
        Round6StubProtocol.script = .init(chunks: [Data(body.utf8)])
        let error = await validationError()
        XCTAssertNil(error)
    }

    func testValidateStillRejectsAStreamWithoutAnAnswer() async {
        Round6StubProtocol.script = .init(chunks: [Data(": keep-alive\n\ndata: {\"object\":\"ping\"}\n\n".utf8)])
        guard case ProviderError.notChatResponse? = await validationError() as? ProviderError else {
            return XCTFail("expected .notChatResponse")
        }
    }

    func testForbiddenKeepsTheStatusAndTheServerMessage() async {
        Round6StubProtocol.script = .init(
            status: 403,
            chunks: [Data(#"{"error":{"message":"Country, region, or territory not supported"}}"#.utf8)])
        let (_, streamError) = await collect(provider(), config())
        for error in [streamError, await validationError()] {
            guard case ProviderError.http(let code, let message)? = error as? ProviderError else {
                XCTFail("expected .http, got \(String(describing: error))")
                continue
            }
            XCTAssertEqual(code, 403)
            XCTAssertEqual(message, "Country, region, or territory not supported")
        }
    }

    func testNotFoundAndRedirectsPointAtTheBaseURL() {
        for status in [301, 302, 307, 404] {
            guard case .http(let code, let message) = OpenAICompatibleProvider.mapError(
                status: status, data: Data(#"{"error":{"message":"nope"}}"#.utf8)) else {
                XCTFail("HTTP \(status) should map to .http")
                continue
            }
            XCTAssertEqual(code, status)
            XCTAssertTrue(message.hasPrefix("nope"), message)
            XCTAssertTrue(message.contains("/v1"), message)
        }
        guard case .http(_, let message) = OpenAICompatibleProvider.mapError(
            status: 500, data: Data(#"{"error":{"message":"nope"}}"#.utf8)) else {
            return XCTFail("HTTP 500 should map to .http")
        }
        XCTAssertEqual(message, "nope")
    }

    // MARK: - Transport errors

    private func mapped(_ code: URLError.Code, _ kind: ProviderKind = .openAICompatible,
                        receivedText: Bool = false, elapsed: TimeInterval = 0) -> ProviderError {
        OpenAICompatibleProvider.mapTransport(URLError(code), kind: kind,
                                              receivedText: receivedText, elapsed: elapsed)
    }

    func testTransportErrorsBeforeAnyText() {
        guard case .ollamaNotRunning = mapped(.cannotConnectToHost, .ollama) else {
            return XCTFail("a refused connection means Ollama is not running")
        }
        guard case .ollamaTimedOut(60) = mapped(.timedOut, .ollama, elapsed: 60) else {
            return XCTFail("a slow Ollama is running: \(mapped(.timedOut, .ollama, elapsed: 60))")
        }
        for kind in [ProviderKind.openAICompatible, .ollama] {
            guard case .network = mapped(.networkConnectionLost, kind) else {
                XCTFail("a dropped connection is neither offline nor a stopped service: \(mapped(.networkConnectionLost, kind))")
                continue
            }
            guard case .totalTimeout(300) = mapped(.timedOut, kind, elapsed: 300) else {
                XCTFail("300 s is the total limit, not 60 s of silence: \(mapped(.timedOut, kind, elapsed: 300))")
                continue
            }
        }
        guard case .timedOut(60) = mapped(.timedOut, elapsed: 61) else { return XCTFail("idle timeout") }
        guard case .offline = mapped(.notConnectedToInternet) else { return XCTFail("offline") }
        guard case .network = mapped(.cannotFindHost) else { return XCTFail("unknown host") }
        guard case .network = mapped(.cannotConnectToHost) else { return XCTFail("refused") }
        guard case .network = mapped(.secureConnectionFailed) else { return XCTFail("TLS") }
        guard case .cancelled = mapped(.cancelled, receivedText: true) else { return XCTFail("cancelled") }
    }

    func testTransportErrorsAfterTextSayTheAnswerWasCut() {
        for code in [URLError.Code.networkConnectionLost, .timedOut, .badServerResponse] {
            for kind in [ProviderKind.openAICompatible, .ollama] {
                let error = mapped(code, kind, receivedText: true, elapsed: 90)
                guard case .incompleteStream = error else {
                    XCTFail("\(code) after text on \(kind): \(error)")
                    continue
                }
            }
        }
        guard case .totalTimeout(300) = mapped(.timedOut, receivedText: true, elapsed: 300) else {
            return XCTFail("an answer cut at 300 s must say so")
        }
        guard case .offline = mapped(.notConnectedToInternet, receivedText: true) else {
            return XCTFail("really offline")
        }
    }

    /// The reading loop with a transport that fails mid-answer. Driven with a byte stream because the
    /// Linux harness shim hands the provider whole responses only.
    private func readBrokenStream(_ code: URLError.Code, startedAt: Date = Date()) async
        -> (chunks: [String], error: Error?) {
        let bytes = AsyncThrowingStream<UInt8, Error> { continuation in
            for byte in sse("half an answer").utf8 { continuation.yield(byte) }
            continuation.finish(throwing: URLError(code))
        }
        var chunks: [String] = []
        do {
            try await OpenAICompatibleProvider.readAnswer(from: bytes, kind: .openAICompatible, status: 200,
                                                          startedAt: startedAt) { chunks.append($0) }
            return (chunks, nil)
        } catch {
            return (chunks, error)
        }
    }

    func testDisconnectAfterTextKeepsTheTextAndReportsTheInterruption() async {
        let (chunks, error) = await readBrokenStream(.networkConnectionLost)
        XCTAssertEqual(chunks, ["half an answer"])
        guard case ProviderError.incompleteStream? = error as? ProviderError else {
            return XCTFail("expected .incompleteStream, got \(String(describing: error))")
        }
    }

    func testResourceTimeoutAfterTextReportsTheTotalLimit() async {
        let (chunks, error) = await readBrokenStream(.timedOut, startedAt: Date(timeIntervalSinceNow: -300))
        XCTAssertEqual(chunks, ["half an answer"])
        guard case ProviderError.totalTimeout(300)? = error as? ProviderError else {
            return XCTFail("expected .totalTimeout(300), got \(String(describing: error))")
        }
    }

    func testSlowOllamaIsNotReportedAsNotRunning() async {
        Round6StubProtocol.script = .init(failure: URLError(.timedOut))
        let ollama = ProviderConfig(kind: .ollama, baseURL: "http://localhost:11434/v1",
                                    apiKey: "ollama", model: "fake-model")
        let (_, streamError) = await collect(provider(), ollama)
        var validateError: Error?
        do { try await provider().validate(config: ollama) } catch { validateError = error }
        for error in [streamError, validateError] {
            guard case ProviderError.ollamaTimedOut? = error as? ProviderError else {
                XCTFail("expected .ollamaTimedOut, got \(String(describing: error))")
                continue
            }
        }
    }

    // MARK: - Hostile streams (#10 line cap, #52 cumulative cap)

    func testSingleLineOverOneMiBTripsLineCap() async {
        let content = String(repeating: "x", count: 1_100_000)
        Round6StubProtocol.script = .init(chunks: [Data(sse(content).utf8)])
        let (_, error) = await collect(provider(), config())
        guard case ProviderError.streamLineTooLong? = error as? ProviderError else {
            return XCTFail("expected .streamLineTooLong, got \(String(describing: error))")
        }
    }

    func testEndlessStreamIsTerminatedByCumulativeCap() async {
        // ~36 MB of perfectly valid small SSE lines and NO [DONE]: only
        // the #52 cumulative cap can end this. The assembled text must
        // stop at the cap, not at the end of the body.
        let line = sse(String(repeating: "y", count: 4096))
        let lineCount = 8_800 // ≈ 36 MB on the wire
        var chunks: [Data] = []
        var batch = ""
        for index in 0..<lineCount {
            batch += line
            if index % 200 == 199 { chunks.append(Data(batch.utf8)); batch = "" }
        }
        if !batch.isEmpty { chunks.append(Data(batch.utf8)) }
        Round6StubProtocol.script = .init(chunks: chunks)
        let (received, error) = await collect(provider(), config())
        guard case ProviderError.streamTooLarge? = error as? ProviderError else {
            return XCTFail("expected .streamTooLarge, got \(String(describing: error))")
        }
        let assembled = received.joined().count
        XCTAssertLessThanOrEqual(assembled, StreamByteBudget.maxTotalBytes,
                                 "assembly must stop at the cap, got \(assembled)")
        XCTAssertLessThan(assembled, lineCount * 4096,
                          "the cap, not the end of the body, terminated the stream")
    }

    // MARK: - Soak (smoke-level stability, not a leak profile)

    func testSoak200SequentialRequestsAllComplete() async {
        Round6StubProtocol.script = .init(chunks: [Data((sse("ok") + "data: [DONE]\n\n").utf8)])
        let provider = provider()
        let config = config()
        let started = Date()
        for iteration in 0..<200 {
            let (chunks, error) = await collect(provider, config)
            XCTAssertNil(error, "iteration \(iteration)")
            XCTAssertEqual(chunks, ["ok"], "iteration \(iteration)")
            if error != nil { return }
        }
        let elapsed = Date().timeIntervalSince(started)
        print("Round6 soak: 200 requests in \(String(format: "%.2f", elapsed))s")
        XCTAssertLessThan(elapsed, 120, "soak must stay comfortably bounded")
    }
}
