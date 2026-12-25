import Foundation

/// 走本地 `claude`。Claude Code 自己负责登录、模型额度和会话；Wisp 只调用它的 CLI，
/// 所以这里和 Codex、AGY 一样归在「Agent CLI」分组下。
///
/// `--output-format stream-json`
/// 配 `--include-partial-messages` 会一段段吐 `text_delta`，答案边生成边显示。
///
/// 截图和纯文本走同一条 headless 通道。Claude Code 的 headless 输入只收文本，
/// 但它会用 Read 工具读 prompt 里点名的图片文件——前提是那个文件在它的
/// workspace 里，见 `stream(messages:config:)` 对工作目录的处理。
struct ClaudeCodeCLIProvider: ChatProvider {
    /// 实测一次带截图的请求要 16–21 秒，比 AGY 慢，所以上限给得和它一样宽。
    static let wallClockTimeout: TimeInterval = CLIWallClock.timeout

    /// 看门狗时长、给出结果后的退出宽限、没填路径时去哪里找。
    /// 默认值就是线上行为；测试换掉它们来缩短等待、避开本机装着的真实 CLI。
    var timeout: TimeInterval = ClaudeCodeCLIProvider.wallClockTimeout
    var exitGrace: TimeInterval = CLIWallClock.exitGrace
    var detected: () -> String? = { ClaudeCodeCLIProvider.detectedPath }

    /// 按估算 token 记的上限。
    ///
    /// Claude Code 的胃口比 AGY 大得多：默认 60,000 字上限的单轮请求实测
    /// 走到约 18 万 token 也没有截断，埋在正文正中间的句子照样读得出来，
    /// 而 AGY 在 71,400 token 处就开始悄悄丢内容。所以这里不必像
    /// `AgyCLIProvider.promptBudget` 那样收得紧，150,000 只是给 20 万上下文
    /// 留出它自身开销的余量，防止把窗口撑爆，正常用不到。
    static let promptBudget = 150_000

    /// GUI 应用拿不到登录 shell 的 PATH，常见安装位置都要主动扫。
    static let searchPaths = [
        "/opt/homebrew/bin/claude",
        NSHomeDirectory() + "/.local/bin/claude",
        "/usr/local/bin/claude",
        NSHomeDirectory() + "/.claude/local/claude",
    ]

    private static var candidatePaths: [String] {
        var paths = searchPaths
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            paths += path.split(separator: ":").map { String($0) + "/claude" }
        }
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    static var detectedPath: String? {
        candidatePaths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func resolvePath(_ configured: String, detected: () -> String? = { detectedPath }) -> String? {
        let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, FileManager.default.isExecutableFile(atPath: trimmed) { return trimmed }
        return detected()
    }

    /// Claude Code 没有列模型的命令，只能给固定几项。
    /// 用别名而不是完整模型名：别名跟着「最新」走，Claude Code 更新后不用改这里。
    static let presets: [ModelCatalog.Preset] = [
        .init(slug: "sonnet", title: "Sonnet",
              note: String(localized: "日常主力，读截图和长正文都够快")),
        .init(slug: "opus", title: "Opus",
              note: String(localized: "最强的一档，慢一些，留给硬问题")),
        .init(slug: "haiku", title: "Haiku",
              note: String(localized: "最快最省，适合看一眼截图就答")),
        .init(slug: "fable", title: "Fable",
              note: String(localized: "偏写作与长文组织")),
    ]

    func stream(messages: [[String: Any]], config: ProviderConfig) -> AsyncThrowingStream<String, Error> {
        let flattened = CodexCLIProvider.flattenBody(messages)

        return AsyncThrowingStream { continuation in
            let box = CLIRunBox()
            let stderrBuffer = DrainBuffer()

            let work = Task.detached(priority: .userInitiated) {
                do {
                    guard let binary = Self.resolvePath(config.cliPath, detected: detected) else {
                        throw ProviderError.claudeCodeNotFound
                    }

                    // 工作目录必须指到截图所在的地方。Claude Code 只允许读
                    // workspace（和 --add-dir）里的文件，落在别处的截图会被
                    // 直接拒掉——它不会报错，而是照常作答并说「读取权限被拒绝」，
                    // 于是这一轮就成了纯文本问答，用户还看不出截图没送到。
                    let directory = try box.makeWorkDirectory(prefix: "Wisp-claude")

                    var imagePaths: [String] = []
                    for (index, data) in flattened.images.enumerated() {
                        let file = directory.appendingPathComponent("screen-\(index).jpg")
                        try data.write(to: file)
                        imagePaths.append(file.path)
                    }

                    let prompt = CLIPrompt.compose(sections: flattened.sections,
                                                   imagePaths: imagePaths,
                                                   budget: Self.promptBudget)

                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: binary)
                    process.currentDirectoryURL = directory
                    process.arguments = Self.commandArguments(prompt: prompt, model: config.model)

                    let stdout = Pipe(), stderr = Pipe()
                    process.standardOutput = stdout
                    process.standardError = stderr

                    let stderrHandle = stderr.fileHandleForReading
                    stderrHandle.readabilityHandler = { handle in
                        let chunk = handle.availableData
                        if chunk.isEmpty {
                            handle.readabilityHandler = nil
                        } else {
                            stderrBuffer.append(chunk)
                        }
                    }

                    defer {
                        if process.isRunning { process.waitForExit(until: Date()) }
                        stderrHandle.readabilityHandler = nil
                        box.finish()
                    }
                    try box.start(process)

                    // NDJSON：一行一个事件，边读边把 text_delta 吐给上层。
                    var streamed = ""
                    var needsSeparator = false
                    var outcome: Outcome?
                    var resultDeadline: Date?
                    var lines = CLIJSONLines()
                    let handle = stdout.fileHandleForReading

                    while Date() < resultDeadline ?? .distantFuture {
                        let chunk = PipePoll.awaitData(handle) {
                            process.isRunning && Date() < resultDeadline ?? .distantFuture
                        } ? handle.availableData : Data()
                        // 读干或进程退出都按 EOF 把残行冲出：最后一行没有换行时，
                        // 不能把一条完整回答当成缺了 result。
                        for object in try lines.append(chunk, endOfFile: chunk.isEmpty) {
                            switch Self.event(in: object) {
                            case .text(let delta):
                                let prefix = (needsSeparator && !streamed.isEmpty && !streamed.hasSuffix("\n")) ? "\n\n" : ""
                                needsSeparator = false
                                streamed += prefix + delta
                                continuation.yield(prefix + delta)
                            case .blockBoundary:
                                if !streamed.isEmpty { needsSeparator = true }
                            case .finished(let result):
                                outcome = result
                                // 打完结果不一定马上退出（后台任务、更新检查），只再等几秒。
                                resultDeadline = Date().addingTimeInterval(exitGrace)
                            case .none:
                                break
                            }
                        }
                        if chunk.isEmpty { break }
                    }

                    let stopped = process.waitForExit(until: resultDeadline)
                    stderrBuffer.appendRemaining(from: stderrHandle)
                    box.finish()

                    // 收尾那条 result 事件和 0 退出码缺一不可。前面流出去的可能
                    // 只是半截，不能因为有 text_delta 就把崩溃误记成成功。给出结果
                    // 之后被停掉的（宽限用完，或看门狗先到），退出码不算数。
                    let status = stopped || box.reason == .timedOut ? 0 : process.terminationStatus
                    guard box.reason != .cancelled,
                          Self.isSuccessfulCompletion(outcome: outcome, status: status) else {
                        let resultText = outcome?.text ?? ""
                        let detail = resultText.isEmpty
                            ? CLIDiagnostics.tail(stderr: stderrBuffer.text, stdout: lines.noise)
                            : CLIDiagnostics.condense(resultText)
                        throw CLIProvider.claudeCode.failure(stopped: box.reason, detail: detail,
                                                             status: stopped ? -1 : process.terminationStatus,
                                                             timeout: timeout)
                    }
                    if streamed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        // 没有增量但有终值：补发一次，别让用户对着空白发呆。
                        if let text = outcome?.text, !text.isEmpty {
                            continuation.yield(text)
                        } else {
                            throw ProviderError.claudeCodeFailed(
                                CLIDiagnostics.tail(stderr: stderrBuffer.text, stdout: lines.noise),
                                status: process.terminationStatus)
                        }
                    }
                    continuation.finish()
                } catch let error as ProviderError {
                    continuation.finish(throwing: error)
                } catch is CancellationError {
                    continuation.finish(throwing: ProviderError.cancelled)
                } catch {
                    // 落盘、启动失败之类：是这次 CLI 调用没成，不是网络错误。
                    continuation.finish(throwing: CLIProvider.claudeCode.failure(
                        stopped: box.reason, detail: error.localizedDescription, status: -1, timeout: timeout))
                }
                // 无论走哪条路都要清掉临时目录，里面有这一轮的屏幕截图。
                box.removeWorkDirectory()
            }

            let watchdog = Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !Task.isCancelled else { return }
                box.stop(.timedOut, onlyIfRunning: true)
            }

            continuation.onTermination = { _ in
                watchdog.cancel()
                box.stop(.cancelled)
                work.cancel()
            }
        }
    }

    /// `claude auth status` 比 `--version` 值钱：它同时回答「装了没」和「登录没」，
    /// 而且不花模型额度、0.2 秒就返回。没登录的话测试连接必须当场说清楚，
    /// 否则用户要等到第一次提问才发现。
    func validate(config: ProviderConfig) async throws {
        guard let binary = Self.resolvePath(config.cliPath, detected: detected) else {
            throw ProviderError.claudeCodeNotFound
        }
        guard let result = await CLICommand.run(binary, ["auth", "status"], timeout: 15) else {
            throw ProviderError.claudeCodeNotFound
        }
        if result.timedOut {
            throw ProviderError.claudeCodeTimedOut(15, detail: CLIDiagnostics.condense(result.stderr))
        }
        switch Self.authenticationState(status: result.status, stdout: result.stdout) {
        case .signedOut:
            throw ProviderError.claudeCodeSignedOut
        case .failed:
            throw ProviderError.claudeCodeFailed(CLIDiagnostics.condense(result.stderr), status: result.status)
        case .signedIn:
            return
        }
    }

    // MARK: - 事件解析

    /// `--allowedTools` 只免去确认，并不会移除其它工具。真正的边界由
    /// `--restricted`（文件仅限工作目录、忽略用户/项目配置）和
    /// `--tools Read`（只暴露 Read）共同建立。会话也不落到 Claude Code 的历史里。
    static func commandArguments(prompt: String, model: String) -> [String] {
        var arguments = [
            "-p", prompt,
            // stream-json 在 --print 下必须配 --verbose，否则直接报错退出。
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose",
            "--restricted",
            "--tools", "Read",
            "--allowedTools", "Read",
            "--no-session-persistence",
        ]
        if !model.trimmingCharacters(in: .whitespaces).isEmpty {
            arguments.append(contentsOf: ["--model", model])
        }
        // --restricted still loads explicit --settings. Keep this local to the Wisp invocation.
        // https://code.claude.com/docs/en/fast-mode (supported models checked 2026-09-07)
        // Enabling Fast on an unsupported model can switch it to Opus, so preserve model choice.
        if supportsFastMode(model: model) {
            arguments.append(contentsOf: ["--settings", #"{"fastMode":true}"#])
        }
        return arguments
    }

    static func supportsFastMode(model: String) -> Bool {
        let name = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "[1m]", with: "")
        return name == "opus" || name == "claude-opus-5" || name.hasPrefix("claude-opus-5-")
            || name == "claude-opus-4-8" || name.hasPrefix("claude-opus-4-8-")
    }

    enum AuthenticationState: Equatable {
        case signedIn
        case signedOut
        case failed
    }

    /// 官方约定未登录时退出码为 1，因此必须先于通用非零错误处理。
    /// 退出码为 0 但 JSON 暂时换格式时仍放行，避免 CLI 升级造成误报。
    static func authenticationState(status: Int32, stdout: String) -> AuthenticationState {
        if status == 1 { return .signedOut }
        guard status == 0 else { return .failed }
        guard let data = stdout.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let loggedIn = object["loggedIn"] as? Bool else {
            return .signedIn
        }
        return loggedIn ? .signedIn : .signedOut
    }

    struct Outcome {
        let isError: Bool
        let text: String
    }

    static func isSuccessfulCompletion(outcome: Outcome?, status: Int32) -> Bool {
        status == 0 && outcome?.isError == false
    }

    enum Event {
        case text(String)
        case blockBoundary
        case finished(Outcome)
        case none
    }

    /// 只认两种事件：正文增量，和收尾的那条 result。
    ///
    /// `content_block_delta` 里除了 `text_delta` 还有 `thinking_delta`、
    /// `signature_delta`、`input_json_delta`——思考过程和工具调用参数都不该
    /// 出现在答案里，全部跳过。
    static func event(in object: [String: Any]) -> Event {
        guard let type = object["type"] as? String else { return .none }

        if type == "stream_event", let event = object["event"] as? [String: Any] {
            let eventType = event["type"] as? String
            if eventType == "message_start" { return .blockBoundary }
            if eventType == "content_block_delta",
               let delta = event["delta"] as? [String: Any],
               (delta["type"] as? String) == "text_delta",
               let text = delta["text"] as? String,
               !text.isEmpty {
                return .text(text)
            }
        }

        if type == "result" {
            let isError = (object["is_error"] as? Bool) ?? false
                || (object["subtype"] as? String) != "success"
            let text = (object["result"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return .finished(Outcome(isError: isError, text: text))
        }

        return .none
    }
}
