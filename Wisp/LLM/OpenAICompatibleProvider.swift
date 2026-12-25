import Foundation

/// Keep captured content at the exact configured API destination. A redirect must
/// be configured explicitly by the user, rather than forwarding a private POST.
final class PrivateAPIRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// 只用 OpenAI-compatible 接口最通用的子集：chat/completions + stream + image_url(data URL)。
/// 不发 tools、不发 detail，最大化各家网关的兼容性。
struct OpenAICompatibleProvider: ChatProvider {

    private let session: URLSession

    /// 多久没有任何新数据就判定这条流断了。流式回答里它是「静默上限」，不是总时长上限。
    static let idleTimeout: TimeInterval = 60

    /// 一次请求的总时长上限，回答还在流也到点掐断。
    static let totalTimeout: TimeInterval = 300

    /// 非 2xx 时最多读多少错误响应体。真正的错误 JSON 只有几百字节，
    /// `mapError` 用到的信息都在开头；上限之外读进来也只是白占内存。
    static let maxErrorBodyBytes = 64 * 1024

    /// validate 与 Ollama 探测的响应体上限（#38）。这两处的合法响应都很小，
    /// 没有理由像 data(for:) 那样把服务端给的字节照单全收进内存。
    static let maxSmallResponseBytes = 256 * 1024

    /// 默认路径全进程共用一个 session（#46）：以前每次提问都新建 provider、
    /// 每个 provider 配一个 session 且从不 invalidate，delegate 与连接池
    /// 随提问次数只涨不落。URLSession 本来就是设计给共享的。
    private static let sharedSession: URLSession = {
        let config = privateSessionConfiguration()
        config.timeoutIntervalForRequest = idleTimeout
        config.timeoutIntervalForResource = totalTimeout
        // 关掉它。开着的话断网不会报错，而是最多干等 timeoutIntervalForResource（5 分钟），
        // 期间界面一直显示「生成中」且没有任何提示。宁可立刻失败。
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: PrivateAPIRedirectPolicy(), delegateQueue: nil)
    }()

    /// 注入 configuration 的构造只供测试替身（protocolClasses）使用，
    /// 那种情况仍是一实例一个 session，生命周期由测试自己管。
    init(configuration: URLSessionConfiguration? = nil) {
        if let configuration {
            let config = configuration
            config.timeoutIntervalForRequest = Self.idleTimeout
            config.timeoutIntervalForResource = Self.totalTimeout
            config.waitsForConnectivity = false
            session = URLSession(configuration: config, delegate: PrivateAPIRedirectPolicy(), delegateQueue: nil)
        } else {
            session = Self.sharedSession
        }
    }

    // No disk cache, cookie jar, or stored HTTP credentials for captured content.
    // https://developer.apple.com/documentation/foundation/urlsessionconfiguration/ephemeral
    static func privateSessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return config
    }

    /// 把字节流收成 Data，超过上限立刻按 dataLengthExceedsMaximum 抛错（#38）。
    static func accumulate<S: AsyncSequence>(_ bytes: S, limit: Int) async throws -> Data
        where S.Element == UInt8 {
        var buffer = CappedDataBuffer(limit: limit)
        for try await byte in bytes {
            guard buffer.append(byte) else { throw URLError(.dataLengthExceedsMaximum) }
        }
        return buffer.data
    }

    /// 有上限地读完整响应体，代替 data(for:)（#38）。三个小响应调用点共用：
    /// validate、Ollama 探测、更新检查 — 合法响应都不大。
    static func cappedData(for request: URLRequest, session: URLSession,
                           limit: Int) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        return (try await accumulate(bytes, limit: limit), response)
    }

    // MARK: - 请求构造

    static func endpoint(_ baseURL: String, path: String = "chat/completions") -> URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty, let url = URL(string: trimmed + "/" + path),
              url.scheme == "https" || url.scheme == "http" else { return nil }
        guard let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        // Local Ollama remains usable; remote prompts and keys require TLS.
        if url.scheme == "http", !["localhost", "127.0.0.1", "[::1]", "::1"].contains(host) {
            return nil
        }
        return url
    }

    private func request(config: ProviderConfig, body: [String: Any], allowPriority: Bool = true) throws -> URLRequest {
        guard let url = Self.endpoint(config.baseURL) else { throw ProviderError.badBaseURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue(UpdateChecker.userAgent, forHTTPHeaderField: "User-Agent")
        var payload = ResponsePolicy.applying(config.responseMode, to: Self.speedPreferredBody(body, endpoint: url), endpoint: url)
        if !allowPriority { payload.removeValue(forKey: "service_tier") }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return request
    }

    /// Apply only documented first-party API options; custom gateways stay compatible.
    /// https://openrouter.ai/docs/guides/features/service-tiers
    /// https://openrouter.ai/docs/guides/routing/provider-selection
    /// https://developers.openai.com/api/docs/guides/fast-mode
    /// https://ai.google.dev/gemini-api/docs/openai#flex-and-priority-inference
    static func speedPreferredBody(_ body: [String: Any], endpoint: URL) -> [String: Any] {
        var result = body
        switch (endpoint.host?.lowercased(), endpoint.path) {
        case ("openrouter.ai", "/api/v1/chat/completions"):
            result["provider"] = ["sort": "throughput", "allow_fallbacks": true] as [String: Any]
            // Keep free model IDs and their free-only routing. Never switch models for speed.
            let model = body["model"] as? String ?? ""
            if !model.split(separator: ":").contains("free") {
                result["service_tier"] = "priority"
            }
        case ("api.openai.com", "/v1/chat/completions"),
             ("generativelanguage.googleapis.com", "/v1beta/openai/chat/completions"):
            result["service_tier"] = "priority"
        default:
            break
        }
        return result
    }

    /// Retry only explicit tier rejection before receiving any answer, never auth,
    /// rate limits, transport failures or unrelated model/capability errors.
    static func rejectsPriority(status: Int, data: Data, request: URLRequest) -> Bool {
        guard [400, 403, 422].contains(status),
              let body = request.httpBody,
              let payload = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              payload["service_tier"] as? String == "priority" else { return false }
        let message = SSEParser.errorMessage(from: data).lowercased()
        let identifiesTier = message.contains("service_tier") || message.contains("service tier")
            || message.contains("priority tier") || message.contains("priority processing")
            || message.contains("priority inference")
        let rejectsTier = ["not supported", "unsupported", "not available", "unavailable",
                           "not allowed", "not enabled", "not eligible", "invalid", "not permitted",
                           "only available", "requires", "paid"]
            .contains { message.contains($0) }
        return identifiesTier && rejectsTier
    }

    // MARK: - 流式

    func stream(messages: [[String: Any]], config: ProviderConfig) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let body: [String: Any] = [
                        "model": config.model,
                        "messages": messages,
                        "stream": true,
                    ]
                    var allowPriority = true
                    while true {
                        try Task.checkCancellation()
                        let urlRequest = try request(config: config, body: body, allowPriority: allowPriority)
                        let startedAt = Date()
                        let (bytes, response) = try await session.bytes(for: urlRequest)

                        guard let http = response as? HTTPURLResponse else {
                            throw ProviderError.network(String(localized: "没有收到 HTTP 响应。"))
                        }
                        guard (200..<300).contains(http.statusCode) else {
                            // 错误体只收前 64 KiB：抽风的服务端可以无限吐，
                            // 但状态码和错误 JSON 的开头已经足够 mapError 判断了。
                            var errorBody = CappedDataBuffer(limit: Self.maxErrorBodyBytes)
                            for try await byte in bytes {
                                if !errorBody.append(byte) { break }
                            }
                            let data = errorBody.data
                            if Self.rejectsPriority(status: http.statusCode, data: data, request: urlRequest) {
                                allowPriority = false
                                continue
                            }
                            throw Self.mapError(status: http.statusCode, data: data, response: http)
                        }

                        try await Self.readAnswer(from: bytes, kind: config.kind, status: http.statusCode,
                                                  startedAt: startedAt) { continuation.yield($0) }
                        continuation.finish()
                        return
                    }
                } catch is CancellationError {
                    continuation.finish(throwing: ProviderError.cancelled)
                } catch is SSELineSplitter.Failure {
                    continuation.finish(throwing: ProviderError.streamLineTooLong)
                } catch is StreamByteBudget.Failure {
                    continuation.finish(throwing: ProviderError.streamTooLarge)
                } catch let error as ProviderError {
                    continuation.finish(throwing: error)
                } catch let error as URLError {
                    continuation.finish(throwing: Self.mapTransport(error, kind: config.kind))
                } catch {
                    continuation.finish(throwing: ProviderError.network(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// 把一次 2xx 回答按 SSE 读完，文字逐段交给 `emit`。传输中途的错误在这里翻译：
    /// 只有这里知道有没有交出过文字、请求已经跑了多久。
    static func readAnswer<S: AsyncSequence>(from bytes: S, kind: ProviderKind, status: Int, startedAt: Date,
                                             emit: (String) -> Void) async throws where S.Element == UInt8 {
        // 不用 `bytes.lines`：它把整行攒齐才交出来，单行没有
        // 上限。改走有上限的 SSELineSplitter，超长行直接报错。
        // 整条流另有累计上限（#52）：无数条合法短行同样能把
        // 一次回答喂到失控，按原始字节计数，超限同样中断。
        var splitter = SSELineSplitter()
        var byteBudget = StreamByteBudget()
        // 有的网关正常收尾时只发 finish_reason，不发 [DONE]。
        // 输出上限和服务端错误由对应事件报告，没等到结束信号则视为断流。
        var sawDone = false
        var sawFinish = false
        var receivedText = false
        // 一行 SSE 都没出现过，多半是 Base URL 指错了地方：留着响应开头给报错用。
        var sawSSE = false
        var head = CappedDataBuffer(limit: maxErrorBodyBytes)
        func deliver(_ text: String) {
            guard !text.isEmpty else { return }
            receivedText = true
            emit(text)
        }
        func handle(_ line: String) throws {
            // 冒号开头的是保活注释，同样说明对面在按 SSE 回。
            if line.hasPrefix("data:") || line.hasPrefix(":") { sawSSE = true }
            switch SSEParser.parse(line: line) {
            case .delta(let text): deliver(text)
            case .finished(let text):
                deliver(text)
                sawFinish = true
            case .outputLimitReached(let text):
                deliver(text)
                throw ProviderError.outputLimitReached
            case .done: sawDone = true
            case .failure(let message): throw ProviderError.upstream(message)
            case .ignored: break
            }
        }
        do {
            for try await byte in bytes {
                if Task.isCancelled { break }
                try byteBudget.add()
                if !sawSSE { head.append(byte) }
                guard let line = try splitter.feed(byte) else { continue }
                try handle(line)
                if sawDone { break }
            }
        } catch let error as URLError {
            throw mapTransport(error, kind: kind, receivedText: receivedText,
                               elapsed: Date().timeIntervalSince(startedAt))
        }
        // 没等到 [DONE] 就断流时，最后一行往往没有换行结尾，
        // 和 `bytes.lines` 一样把残行也交出去，别丢掉收尾的增量。
        if !sawDone, !Task.isCancelled, let line = splitter.finish() {
            try handle(line)
        }
        try Task.checkCancellation()
        guard sawSSE else {
            if let message = errorObjectMessage(in: head.data) { throw ProviderError.http(status, message) }
            throw ProviderError.notStreaming(responseHead(head.data))
        }
        guard sawDone || sawFinish else { throw ProviderError.incompleteStream }
    }

    // MARK: - 2xx 但内容不对

    /// 是不是聊天接口的回答。有的网关不理会 `stream: false`、照样按 SSE 回，那也算通了。
    private static func hasChoices(_ data: Data) -> Bool {
        func isAnswer(_ data: Data) -> Bool {
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            return (object?["choices"] as? [Any])?.isEmpty == false
        }
        if isAnswer(data) { return true }
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).contains {
            $0.hasPrefix("data:") && isAnswer(Data($0.dropFirst(5).utf8))
        }
    }

    /// 响应体是 `{"error":…}` 时返回服务端原话。
    private static func errorObjectMessage(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = object["error"], !(error is NSNull) else { return nil }
        return (error as? String) ?? SSEParser.errorMessage(from: data)
    }

    /// 报错里带的响应开头：压成一行，够看出是网页还是别的接口。
    private static func responseHead(_ data: Data) -> String {
        let text = String(decoding: data.prefix(400), as: UTF8.self)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.isEmpty ? String(localized: "（空）") : String(text.prefix(120))
    }

    // MARK: - 测试连接

    func validate(config: ProviderConfig) async throws {
        if config.kind.needsAPIKey, config.apiKey.isEmpty { throw ProviderError.missingKey }
        guard let jpeg = ScreenCapturer.tinyTestJPEG() else {
            throw ProviderError.network(String(localized: "无法生成测试图片。"))
        }
        let base64 = jpeg.base64EncodedString()
        let host = Self.endpoint(config.baseURL)?.host?.lowercased()
        var body: [String: Any] = [
            "model": config.model,
            "stream": false,
            "messages": [[
                "role": "user",
                "content": [
                    ["type": "text", "text": "Reply with OK."],
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(base64)"]],
                ],
            ]],
        ]
        // OpenAI 推理模型拒绝 max_tokens，必须传 max_completion_tokens 且留够基础推理预算。
        if host == "api.openai.com" {
            body["max_completion_tokens"] = 64
        } else {
            body["max_tokens"] = 32
        }
        var probeConfig = config
        probeConfig.responseMode = .standard
        var allowPriority = true
        while true {
            try Task.checkCancellation()
            let urlRequest = try request(config: probeConfig, body: body, allowPriority: allowPriority)
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await Self.cappedData(for: urlRequest, session: session,
                                                             limit: Self.maxSmallResponseBytes)
            } catch let error as URLError {
                throw Self.mapTransport(error, kind: config.kind)
            }
            guard let http = response as? HTTPURLResponse else {
                throw ProviderError.network(String(localized: "没有收到 HTTP 响应。"))
            }
            guard (200..<300).contains(http.statusCode) else {
                if Self.rejectsPriority(status: http.statusCode, data: data, request: urlRequest) {
                    allowPriority = false
                    continue
                }
                throw Self.mapError(status: http.statusCode, data: data, response: http)
            }
            // 2xx 不等于通了：自建网关漏掉 /v1 时常回一页网页或一个错误对象。
            guard Self.hasChoices(data) else {
                if let message = Self.errorObjectMessage(in: data) {
                    throw ProviderError.http(http.statusCode, message)
                }
                throw ProviderError.notChatResponse(Self.responseHead(data))
            }
            return
        }
    }

    // MARK: - 错误映射

    /// 传输层错误统一在这里翻译，省得每个 catch 各写一套。
    /// - Parameters:
    ///   - receivedText: 这次请求是否已经交出过回答文字。
    ///   - elapsed: 请求发出多久了。静默超时和总时长超时是同一个错误码，只能靠它区分。
    static func mapTransport(_ error: URLError, kind: ProviderKind,
                             receivedText: Bool = false, elapsed: TimeInterval = 0) -> ProviderError {
        switch error.code {
        case .cancelled:
            return .cancelled
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return .offline
        case .timedOut where elapsed >= totalTimeout - 1:
            return .totalTimeout(Int(totalTimeout))
        // 回答已经开始显示：不管底层报什么，都是半路断了。
        case _ where receivedText:
            return .incompleteStream
        // 本地 Ollama 拒绝连接就是服务没起来；超时说明它在，只是慢。
        case .cannotConnectToHost where kind == .ollama:
            return .ollamaNotRunning
        case .timedOut where kind == .ollama:
            return .ollamaTimedOut(Int(idleTimeout))
        case .timedOut:
            return .timedOut(Int(idleTimeout))
        case .networkConnectionLost:
            return .network(String(localized: "还没收到回答，连接就被中断了。可以重新发送一次；一直这样的话，检查对方服务和网关。"))
        case .cannotFindHost, .dnsLookupFailed:
            return .network(String(localized: "找不到这个域名。检查 Base URL 拼写是否正确。"))
        case .cannotConnectToHost:
            return .network(String(localized: "连不上这个地址。检查 Base URL 和端口，以及对方服务是否在运行。"))
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate:
            return .network(String(localized: "TLS 握手失败。如果是自建网关，检查它的证书。"))
        default:
            return .network(error.localizedDescription)
        }
    }

    static func mapError(status: Int, data: Data, response: HTTPURLResponse? = nil) -> ProviderError {
        let message = SSEParser.errorMessage(from: data)
        // 403 多半是地区或模型权限，换 Key 没用：和其它状态码一样把服务端原话交出去。
        if status == 401 { return .unauthorized }
        if status == 429 {
            let raw = (String(data: data, encoding: .utf8) ?? "") + " " + message
            // OpenRouter 用这句话表示是上游供应商拒绝，不是你的账号额度。
            let upstream = raw.lowercased().contains("provider returned error")
                || raw.lowercased().contains("upstream")
            var hint: String?
            if let response {
                let remaining = response.value(forHTTPHeaderField: "X-RateLimit-Remaining")
                let reset = response.value(forHTTPHeaderField: "X-RateLimit-Reset")
                var parts: [String] = []
                if let remaining { parts.append(String(localized: "剩余额度 \(remaining)")) }
                if let reset, let seconds = Double(reset) {
                    let date = seconds > 1_000_000_000_000
                        ? Date(timeIntervalSince1970: seconds / 1000)
                        : Date(timeIntervalSince1970: seconds)
                    let formatter = DateFormatter()
                    formatter.dateFormat = "HH:mm"
                    parts.append(String(localized: "恢复时间 \(formatter.string(from: date))"))
                }
                if !parts.isEmpty { hint = parts.joined(separator: " · ") }
            }
            return .rateLimited(detail: message, upstream: upstream, resetHint: hint)
        }
        let lowered = message.lowercased()
        let imageHints = ["image", "vision", "multimodal", "image_url"]
        if (status == 400 || status == 415 || status == 422),
           imageHints.contains(where: { lowered.contains($0) }) {
            return .imageUnsupported(String(localized: "服务端说明：\(message)"))
        }
        // 自建网关漏掉 /v1 时常见的两种表现：404，或跳到别处（这里不跟随重定向）。
        if status == 404 || (300..<400).contains(status) {
            return .http(status, message + "\n" + ProviderError.baseURLHint)
        }
        return .http(status, message)
    }
}

/// 有上限的字节累积：喂多少都只留最前面的 `limit` 字节。
///
/// 给「读多少都行、但不能无限读」的数据用（目前是非 2xx 的错误响应体）。
/// 到上限后多余的字节直接丢弃，`append` 返回 false 让调用方停止读取。
struct CappedDataBuffer {
    let limit: Int
    private(set) var data = Data()
    private(set) var truncated = false

    init(limit: Int) {
        self.limit = max(0, limit)
    }

    /// 喂一个字节。返回 false 表示上限已满（本次字节被丢弃），调用方应停止读取。
    @discardableResult
    mutating func append(_ byte: UInt8) -> Bool {
        guard !truncated else { return false }
        guard data.count < limit else {
            truncated = true
            return false
        }
        data.append(byte)
        return true
    }

    /// 喂一整块。返回 false 表示中途到顶（块的尾巴被丢弃）。
    @discardableResult
    mutating func append(contentsOf chunk: Data) -> Bool {
        for byte in chunk {
            guard append(byte) else { return false }
        }
        return true
    }
}
