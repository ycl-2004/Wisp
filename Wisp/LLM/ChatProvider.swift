import Foundation

enum ProviderError: LocalizedError {
    /// 在设置「模型」页里就能修好的那些：面板的错误行旁边会给一颗「打开设置」。
    static let fixableInModelSettings: [ProviderError] = [
        .missingKey, .badBaseURL, .unauthorized,
        .codexNotFound, .agyNotFound, .claudeCodeNotFound, .ollamaNotRunning,
    ]

    /// 报错里指向 Base URL 的那一句。带着它的报错同样能在「模型」页修好，面板靠它认出来。
    static var baseURLHint: String { String(localized: "检查 Base URL 是否带 /v1。") }

    case missingKey
    case badBaseURL
    case unauthorized
    case rateLimited(detail: String, upstream: Bool, resetHint: String?)
    case imageUnsupported(String)
    case http(Int, String)
    case network(String)
    case streamLineTooLong
    case streamTooLarge
    /// HTTP 200 之后，网关在流里报了错。
    case upstream(String)
    /// 流在模型说完之前就结束了：没有 `[DONE]`，也没有 `finish_reason`。
    case incompleteStream
    /// 回答跑满了整个请求的时长上限。
    case totalTimeout(Int)
    /// 2xx，但返回的东西一行 SSE 都没有。带响应开头的一小段。
    case notStreaming(String)
    /// 测试连接拿到 2xx，但不是聊天接口的回答。带响应开头的一小段。
    case notChatResponse(String)
    case outputLimitReached
    case cancelled
    case codexNotFound
    case codexFailed(String, status: Int32)
    case codexTimedOut(Int, detail: String = "")
    case agyNotFound
    case agyFailed(String, status: Int32)
    case agyTimedOut(Int, detail: String = "")
    case claudeCodeNotFound
    case claudeCodeSignedOut
    case claudeCodeFailed(String, status: Int32)
    case claudeCodeTimedOut(Int, detail: String = "")
    case ollamaNotRunning
    /// Ollama 在运行，只是迟迟没有返回内容（多半在加载模型）。
    case ollamaTimedOut(Int)
    case offline
    case timedOut(Int)

    var errorDescription: String? {
        switch self {
        case .missingKey:
            return String(localized: "还没有填 API Key。请在设置里填写后再提问。")
        case .badBaseURL:
            return String(localized: "Base URL 格式不对，请填写形如 https://api.openai.com/v1 的地址。") + " "
                + String(localized: "远端接口必须使用 HTTPS；HTTP 仅允许 localhost、127.0.0.1 或 ::1。")
        case .unauthorized:
            return String(localized: "API Key 被拒绝（401）。请检查 Key 是否正确、是否有该模型的权限。")
        case .rateLimited(let detail, let upstream, let resetHint):
            var text = upstream
                ? String(localized: "被限流（429）。这次是上游供应商满了，不是你的额度用光。免费模型经常这样，等几分钟再试，或换一个付费模型。")
                : String(localized: "被限流（429）。已经碰到这家服务商的速率上限，等一会儿再试，或换一个模型。免费额度一般按每分钟和每天分开计。")
            if let resetHint, !resetHint.isEmpty { text += "\n\(resetHint)" }
            if !detail.isEmpty { text += String(localized: "\n服务端说明：\(detail)") }
            return text
        case .imageUnsupported(let detail):
            return String(localized: "这个模型或网关不接受图片输入。\(detail)")
        case .http(let code, let message):
            return String(localized: "请求失败（HTTP \(code)）：\(message)")
        case .network(let message):
            return String(localized: "网络错误：\(message)")
        case .streamLineTooLong:
            return String(localized: "服务端返回的单行数据过长，已中断。")
        case .streamTooLarge:
            return String(localized: "服务端返回的数据总量过大，已中断。")
        case .upstream(let message):
            return String(localized: "服务端在回答途中报错：\(message)")
        case .incompleteStream:
            return String(localized: "连接在回答说完之前就断开了，已收到的部分保留在上面。可以重新发送一次。")
        case .totalTimeout(let seconds):
            return String(localized: "请求超过了 \(seconds) 秒的总时长上限，已经中断，回答没有说完。可以把问题拆小，或换一个更快的模型。")
        case .notStreaming(let head):
            return String(localized: "返回的不是流式数据。") + Self.baseURLHint + String(localized: "响应开头：\(head)")
        case .notChatResponse(let head):
            return String(localized: "返回的不是聊天接口的回答。") + Self.baseURLHint + String(localized: "响应开头：\(head)")
        case .outputLimitReached:
            return String(localized: "模型已达到输出上限，回答未完成。")
        case .cancelled:
            return String(localized: "已取消。")
        case .codexNotFound:
            return String(localized: "找不到 codex 可执行文件。请在设置里填它的完整路径，或先装好 Codex CLI。")
        case .codexFailed(let detail, let status):
            return String(localized: "codex 执行失败（退出码 \(status)）：\(detail)")
        case .codexTimedOut(let seconds, let detail):
            return String(localized: "codex 超过 \(seconds) 秒没有返回，已经把它停掉了。可以换个更小的模型，或者先在终端直接跑一次 codex 确认它是通的。") + Self.lastOutput(detail)
        case .agyNotFound:
            return String(localized: "找不到 agy 可执行文件。请先安装并登录 Antigravity CLI，或在设置里填它的完整路径。")
        case .agyFailed(let detail, let status):
            return String(localized: "agy 执行失败（退出码 \(status)）：\(detail)")
        case .agyTimedOut(let seconds, let detail):
            return String(localized: "agy 超过 \(seconds) 秒没有返回，已经把它停掉了。可以换个更小的模型，或先在终端直接跑一次 agy 确认它是通的。") + Self.lastOutput(detail)
        case .claudeCodeNotFound:
            return String(localized: "找不到 claude 可执行文件。请先安装 Claude Code，或在设置里填它的完整路径。")
        case .claudeCodeSignedOut:
            return String(localized: "Claude Code 还没有登录。在终端跑一次 `claude auth login`，之后回到这里再测一次。")
        case .claudeCodeFailed(let detail, let status):
            return String(localized: "claude 执行失败（退出码 \(status)）：\(detail)")
        case .claudeCodeTimedOut(let seconds, let detail):
            return String(localized: "claude 超过 \(seconds) 秒没有返回，已经把它停掉了。可以换个更小的模型，或先在终端直接跑一次 claude 确认它是通的。") + Self.lastOutput(detail)
        case .ollamaNotRunning:
            return String(localized: "Ollama 没在运行。在设置里点「启动 Ollama」，或在终端跑 `ollama serve`。")
        case .ollamaTimedOut(let seconds):
            return String(localized: "Ollama 超过 \(seconds) 秒没有返回内容，已经中断。大模型第一次加载会很慢：换一个小一点的模型，或先在终端用 `ollama run` 把它加载好再问。")
        case .offline:
            return String(localized: "现在连不上网。检查一下网络，或者改用 Ollama / Agent CLI 这种本地接法。")
        case .timedOut(let seconds):
            return String(localized: "等了 \(seconds) 秒还没有任何响应，已经中断。可能是网络不稳，或者这个接口太慢。")
        }
    }

    /// CLI 超时时附上它最后说了什么：卡在登录这类交互上时，原因就在这几行里。
    private static func lastOutput(_ detail: String) -> String {
        detail.isEmpty ? "" : String(localized: "\n它最后输出的内容：\(detail)")
    }
}

/// Which connection answers a question: the one the panel shows, or the API connection set up in
/// Settings → Model even while the panel uses a CLI or Ollama.
enum QuestionConnection { case current, api }

struct ProviderConfig: Sendable {
    var kind: ProviderKind = .openAICompatible
    var baseURL: String = ""
    var apiKey: String = ""
    var model: String = ""
    var cliProvider: CLIProvider = .codex
    var cliPath: String = ""

    var responseMode: ResponseMode = .standard

    var responseConnectionKey: String {
        if kind == .codexCLI {
            // The path is part of the identity: two locally installed CLIs can
            // expose different accounts and model namespaces.
            return "cli|" + cliProvider.rawValue + "|" + normalizedPath(cliPath)
        }
        // Include the complete endpoint path: gateways may use distinct model
        // namespaces on one host. Normalize cosmetic URL differences so adding
        // a trailing slash does not create a second profile.
        return kind.rawValue + "|" + normalizedEndpoint(baseURL)
    }

    private func normalizedPath(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path
    }

    private func normalizedEndpoint(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme,
              let host = url.host else {
            return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        let port = url.port.map { ":\($0)" } ?? ""
        return "\(scheme.lowercased())://\(host.lowercased())\(port)\(path)"
    }

    func selecting(_ mode: ResponseMode, model override: String) -> ProviderConfig {
        var result = self
        result.responseMode = mode
        if mode != .standard, !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.model = override.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    /// Adds the stored API key to a config that already carries its mode and model
    /// (`ActiveModels.config(for:)` decides those, so the UI and the request agree).
    static func authorized(_ config: ProviderConfig, settings: AppSettings = .shared) throws -> ProviderConfig {
        guard config.kind == .openAICompatible else { return config }
        guard let key = KeychainStore.load(for: settings.cloudProvider) else { throw ProviderError.missingKey }
        var config = config
        config.apiKey = key
        return config
    }

    /// The API connection with this mode's model choice for it (blank follows its default model).
    static func api(settings: AppSettings = .shared, mode: ResponseMode) -> ProviderConfig {
        let baseline = ProviderConfig(kind: .openAICompatible, baseURL: settings.baseURL, model: settings.model)
        return baseline.selecting(mode, model: settings.responseModel(for: mode, connection: baseline.responseConnectionKey))
    }

    static func selection(settings: AppSettings = .shared) -> ProviderConfig {
        switch ProviderKind(rawValue: settings.providerKind) ?? .openAICompatible {
        case .openAICompatible:
            return ProviderConfig(kind: .openAICompatible,
                                  baseURL: settings.baseURL,
                                  model: settings.model)
        case .ollama:
            return ProviderConfig(kind: .ollama,
                                  baseURL: settings.ollamaBaseURL,
                                  apiKey: "ollama",
                                  model: settings.ollamaModel)
        case .codexCLI:
            switch settings.cliProvider {
            case .codex:
                return ProviderConfig(kind: .codexCLI, model: settings.codexModel,
                                      cliProvider: .codex, cliPath: settings.codexPath)
            case .agy:
                return ProviderConfig(kind: .codexCLI, model: settings.agyModel,
                                      cliProvider: .agy, cliPath: settings.agyPath)
            case .claudeCode:
                return ProviderConfig(kind: .codexCLI, model: settings.claudeCodeModel,
                                      cliProvider: .claudeCode, cliPath: settings.claudeCodePath)
            }
        }
    }

    static func provider(for config: ProviderConfig) -> ChatProvider {
        guard config.kind == .codexCLI else { return OpenAICompatibleProvider() }
        switch config.cliProvider {
        case .codex:      return CodexCLIProvider()
        case .agy:        return AgyCLIProvider()
        case .claudeCode: return ClaudeCodeCLIProvider()
        }
    }
}

/// 在管道上等「可读」，每次最多等一个短切片（#36）。
///
/// 三个 CLI 读循环原本都无条件阻塞在 availableData 上，靠子进程退出后的
/// EOF 退场。但子进程 fork 出的后代占着管道写端时，EOF 永远不来：主进程
/// 早已退出，看门狗的 stop(onlyIfRunning:) 因「没在跑」空转，取消也叫
/// 不醒阻塞中的读。改成 poll 切片后，读循环每片都能重新判断：进程还在
/// 就继续等，进程不在且管道读干，就按流结束收尾。
enum PipePoll {
    static func waitReadable(_ handle: FileHandle, slice: TimeInterval = 0.25) -> Bool {
        var descriptor = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let result = poll(&descriptor, 1, Int32(max(0, slice) * 1000))
        // POLLIN / POLLHUP / POLLERR 都意味着该去读一次：
        // availableData 会给出数据、或空数据（真 EOF），由读循环定夺。
        return result > 0 && descriptor.revents != 0
    }

    /// 三个 CLI provider 读循环的唯一等待入口：true = 该读一次 availableData，
    /// false = 进程已退出且管道里没剩东西，按 EOF 收尾。不无条件阻塞在
    /// availableData 上（#36）：管道被子进程的后代占着时，真 EOF 永远不会来。
    ///
    /// 进程退出那一刻再不等待地看一眼管道：切片刚超时、进程紧接着写出最后
    /// 一行（Claude 的 result、Codex 的 turn/completed）再退出时，只看
    /// isRunning 会把这最后一个事件丢掉，整次回答被判成失败。
    static func awaitData(_ handle: FileHandle, slice: TimeInterval = 0.25,
                          isRunning: () -> Bool) -> Bool {
        while true {
            if waitReadable(handle, slice: slice) { return true }
            guard isRunning() else { return waitReadable(handle, slice: 0) }
        }
    }
}

/// 读线程往里灌、调用方在锁下取快照的管道汇合点（#36）。CLICommand 用它
/// 代替 readDataToEndOfFile：管道被后代进程占着时 EOF 不来，快照至少能
/// 把已经到的部分交出去，而不是无限等。
final class PipeSnapshotBox: @unchecked Sendable {
    static let maxBytes = 4 * 1024 * 1024

    private let lock = NSLock()
    private var storedOut = Data()
    private var storedErr = Data()
    private var outReachedEOF = false
    private var errReachedEOF = false

    func appendOut(_ chunk: Data) {
        lock.lock()
        let remaining = Self.maxBytes - storedOut.count
        if remaining > 0 { storedOut.append(chunk.prefix(remaining)) }
        lock.unlock()
    }

    func appendErr(_ chunk: Data) {
        lock.lock()
        let remaining = Self.maxBytes - storedErr.count
        if remaining > 0 { storedErr.append(chunk.prefix(remaining)) }
        lock.unlock()
    }
    func markOutEOF() { lock.lock(); outReachedEOF = true; lock.unlock() }
    func markErrEOF() { lock.lock(); errReachedEOF = true; lock.unlock() }

    var out: Data { lock.lock(); defer { lock.unlock() }; return storedOut }
    var err: Data { lock.lock(); defer { lock.unlock() }; return storedErr }
    var bothReachedEOF: Bool {
        lock.lock(); defer { lock.unlock() }
        return outReachedEOF && errReachedEOF
    }
}

/// 跑一条短命令并把输出收全。两个本地 CLI provider 的辅助调用
/// （`--version`、列模型）都走这里，别再各写一份。
enum CLICommand {
    struct Result {
        let status: Int32
        let stdout: String
        let stderr: String
        /// 到点还没退出，是被我们杀掉的。`status` 这时没有参考价值。
        let timedOut: Bool
    }

    /// stdout 和 stderr 同时抽干，谁都堵不死谁。
    ///
    /// 只挂一个从不读的 `Pipe`、或者等进程退出再读，都会在输出撑满管道缓冲区
    /// （64 KB）时死锁——codex 启动时刷的那批 skill 扫描告警就是往 stderr 写的。
    ///
    /// 返回 nil 表示进程根本没起来，调用方按「找不到可执行文件」处理。
    static func run(_ binary: String,
                    _ arguments: [String],
                    timeout: TimeInterval) async -> Result? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        do {
            try process.run()
        } catch {
            return nil
        }

        // 两条管道各由一个线程用 availableData 抽到 EOF、边读边存快照。
        // 不能 await 读完才返回：进程退出后管道可能被它的后代占着，EOF
        // 永远不来（#36）— 那时拿快照走人，迟到的字节不是这条命令自己的
        // 输出。readabilityHandler 在 Linux 语义不靠谱，这里用的是三个
        // provider 读循环同款的阻塞读，两个平台都验证过。
        let box = PipeSnapshotBox()
        let outHandle = stdout.fileHandleForReading
        let errHandle = stderr.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            while true {
                let chunk = outHandle.availableData
                if chunk.isEmpty { box.markOutEOF(); return }
                box.appendOut(chunk)
            }
        }
        DispatchQueue.global(qos: .utility).async {
            while true {
                let chunk = errHandle.availableData
                if chunk.isEmpty { box.markErrEOF(); return }
                box.appendErr(chunk)
            }
        }

        var timedOut = false
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if process.isRunning {
            timedOut = !Task.isCancelled
            // 连同它起的进程一起停：包装脚本后面卡住的才是真正的 CLI。
            process.terminateThenKill()
            // SIGTERM 不一定收得住，而收不住就是死局：管道一直开着，这个
            // 调用再也不返回，设置页会一直停在「测试中…」。取消时 Task.sleep
            // 会立即抛错返回、退化成 100% CPU 空转，收尾用不受取消影响的短等待。
            let killDeadline = Date().addingTimeInterval(1)
            while process.isRunning && Date() < killDeadline {
                await uncancellablePause(seconds: 0.05)
            }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }

        // 进程已经不在了：再给管道一个短暂的收尾窗口把存量读干。窗口过了
        // 还没 EOF（后代占着管道）就拿快照返回 — 迟到的字节不是这条命令
        // 自己的输出，等它没有意义。
        let drainDeadline = Date().addingTimeInterval(2)
        while !box.bothReachedEOF && Date() < drainDeadline {
            await uncancellablePause(seconds: 0.05)
        }
        // 杀到这一步还活着的进程，status 本来就没有参考价值（见 Result 的
        // timedOut 说明）。已经退出的进程，退出码此刻就能读。这里不调 waitUntilExit：
        // 它在当前线程上转 run loop 等结束通知，而几次 await 之后这里多半不是启动
        // 进程的那个线程，通知不来就永远不返回（进程早已退出，测试里实测卡住十几分钟）。
        let status: Int32 = process.isRunning ? -1 : process.terminationStatus
        return Result(status: status,
                      stdout: String(data: box.out, encoding: .utf8) ?? "",
                      stderr: String(data: box.err, encoding: .utf8) ?? "",
                      timedOut: timedOut)
    }

    private static func uncancellablePause(seconds: TimeInterval) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
                continuation.resume()
            }
        }
    }
}

/// CLI 图片输入的短生命周期工作目录。目录权限固定为 0700，命令结束后删掉；
/// 应用正常退出时由 `CLIRuns.terminateAll` 删，被强制终止留下的孤儿目录由下次
/// 启动时的 `sweepOrphans` 清理，再往后系统临时目录仍会负责回收。
enum CLITemporaryDirectory {
    static func create(prefix: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        return directory
    }

    @discardableResult
    static func remove(_ directory: URL) -> Bool {
        do {
            try FileManager.default.removeItem(at: directory)
            return !FileManager.default.fileExists(atPath: directory.path)
        } catch {
            return false
        }
    }


    /// Directory-name prefixes of every per-request scratch directory the
    /// CLI providers create (their `create(prefix:)` call sites).
    static let orphanPrefixes = ["Wisp-claude-", "Wisp-codex-", "Wisp-agy-"]

    /// Removes per-request directories orphaned by a force-quit or crash;
    /// their contents can include captured screenshots the user asked
    /// about, so they should not linger until the OS gets around to
    /// reclaiming the temp area. Only directories older than `age` are
    /// touched — a single request is capped at 300s, so a live directory
    /// can never be old enough to qualify. Fail-silent per item by
    /// design: this is hygiene, never worth an error surface. Returns
    /// how many directories were removed.
    @discardableResult
    static func sweepOrphans(olderThan age: TimeInterval = 24 * 60 * 60,
                             now: Date = Date(),
                             in directory: URL = FileManager.default.temporaryDirectory) -> Int {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey]) else { return 0 }
        let cutoff = now.addingTimeInterval(-age)
        var removed = 0
        for entry in entries
        where orphanPrefixes.contains(where: entry.lastPathComponent.hasPrefix) {
            let values = try? entry.resourceValues(
                forKeys: [.contentModificationDateKey, .isDirectoryKey])
            guard values?.isDirectory == true,
                  let modified = values?.contentModificationDate,
                  modified < cutoff else { continue }
            if remove(entry) { removed += 1 }
        }
        return removed
    }
}

/// 截图靠文件路径交给 CLI 时，摊平后的正文要补的收尾说明和长度控制。
/// Codex 走 `--image` 附件，不用这里；AGY 和 Claude Code 都用。
enum CLIPrompt {
    /// 正文末尾再补两段：截图在哪、以及这一轮的行为约束。
    ///
    /// 约束必须跟着截图一起变。Codex 那份写的是「不要读写文件」，而这两个 CLI 的
    /// 截图正是靠读文件拿到的，照搬会让它拒绝打开自己的输入。
    ///
    /// - Parameter budget: 按估算 token 记的上限，超了就自己截并标注省略。
    ///   各家的输入上限差得很远，所以由调用方给。
    static func compose(sections: [String], imagePaths: [String], budget: Int) -> String {
        var sections = fit(sections, budget: budget)
        let system = CodexCLIProvider.systemSection
        if imagePaths.isEmpty {
            sections.append(system(String(localized: "只回答问题本身，不要执行任何命令，不要读写文件。")))
        } else {
            let list = imagePaths.map { "- \($0)" }.joined(separator: "\n")
            sections.append(system(String(localized: "下面这些文件是当前屏幕的截图，请先读取它们，再结合看到的内容回答：\n\(list)")))
            sections.append(system(String(localized: "只回答问题本身。除了上面列出的截图文件，不要读写任何其它文件，也不要执行别的命令。")))
        }
        return sections.joined(separator: CodexCLIProvider.sectionSeparator)
    }

    /// 把正文压进预算：每轮砍当前最长的那一段，直到进预算。
    ///
    /// 砍的是摊平后的整段，而每段里用户那句问题在末尾、上下文标注在开头，
    /// `ContextCapture.truncate` 的头 75% + 尾 25% 正好把这两头都保住，
    /// 省略标记落在中间。一轮下来长度没减少就收手，避免在截不动的内容上空转。
    static func fit(_ sections: [String], budget: Int) -> [String] {
        var sections = sections
        var total = sections.reduce(0) { $0 + estimatedTokens($1) }
        guard total > budget else { return sections }

        for _ in sections.indices {
            guard total > budget,
                  let index = sections.indices
                    .max(by: { estimatedTokens(sections[$0]) < estimatedTokens(sections[$1]) })
            else { break }

            let section = sections[index]
            let tokens = estimatedTokens(section)
            guard tokens > 0 else { break }
            // 要砍掉的 token 数按字符等比折算回字符数。除了超出预算的部分，
            // 还要算上截断标记自己：truncate 会在正文中间插一段标记，它不在
            // 账上时，砍完的总量会被标记顶回预算之上（#32——标记按当前语言
            // 解析，英文约 93 token、中文约 107，此前正好卡在测试 slack 两边）。
            let excess = total - budget + truncationMarkerReserve(for: section)
            let keep = Double(max(tokens - excess, 1)) / Double(tokens)
            let allowance = max(2_000, Int(Double(section.count) * keep))
            guard allowance < section.count else { break }

            sections[index] = ContextCapture.truncate(section, limit: allowance)
            let updated = sections.reduce(0) { $0 + estimatedTokens($1) }
            if updated >= total { break }
            total = updated
        }
        return sections
    }

    /// 截断标记自己的估算 token 成本，fit 砍之前先预留出来（#32）。
    ///
    /// 按最坏情况取：真实标记里的两个样本是断点前后各 24 个字符的原文，
    /// 这里按每侧 32 个宽字计，覆盖常见文字与多标量字素；省略字数的位数
    /// 取正文总字数，真实值不会更大。用当前语言的那份标记文本算——fit 砍
    /// 的和 truncate 插的是同一次本地化解析，英文环境预留英文的成本、
    /// 中文环境预留中文的，两个语言下结果都不会被标记顶出预算。
    /// （估算器本身是粗算，这里保证的是在估算器自己的账上不超。）
    static func truncationMarkerReserve(for section: String) -> Int {
        let sample = String(repeating: "字", count: 32)
        let marker = ContextCapture.omissionMarker(omitted: section.count,
                                                   previousEnd: sample,
                                                   nextStart: sample)
        return estimatedTokens(marker)
    }

    /// 粗算 token：中日韩按一字一 token，其余按四字符一 token。
    /// 只用来判断要不要截，所以宁可高估，也别让内容被 CLI 悄悄丢掉。
    static func estimatedTokens(_ text: String) -> Int {
        var wide = 0
        var narrow = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x1100...0x11FF, 0x2E80...0x303F, 0x3040...0x33FF,
                 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA960...0xA97F,
                 0xAC00...0xD7FF, 0xF900...0xFAFF, 0xFE30...0xFE4F,
                 0xFF00...0xFF60, 0x20000...0x3FFFF:
                wide += 1
            default:
                narrow += 1
            }
        }
        return wide + narrow / 4
    }
}

/// 三个 CLI provider 共用的墙钟上限。
/// 以前 Claude/AGY 是 300 秒、Codex 单独 240 秒，没有任何理由：慢但能跑完的
/// Codex 调用会被提前 60 秒掐掉，用户还看不出为什么独独这家先超时。
enum CLIWallClock {
    static let timeout: TimeInterval = 300
    /// CLI 给出最终结果后，留给它自己退出的时间。
    static let exitGrace: TimeInterval = 3
}

/// CLI 子进程的 stderr 累积。三个 CLI provider 共用这一份，别再各抄一份。
///
/// 只留尾巴：报错信息都在最后，各 provider 的 `condense` 也只读最后几行。
/// 以前是无限累积——CLI 卡在报错循环里刷 stderr 的话，内存会一直涨到
/// 300 秒看门狗动手为止。
final class DrainBuffer: @unchecked Sendable {
    /// 只留最后 256 KiB。
    static let maxBytes = 256 * 1024

    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        if data.count > Self.maxBytes {
            data.removeFirst(data.count - Self.maxBytes)
            // 裁剪点可能落在一个多字节字符中间。开头的续接字节（10xxxxxx）
            // 留着会让整个 text 解码失败、变成空串，把报错信息全丢掉，必须跳过。
            while let first = data.first, (first & 0xC0) == 0x80 {
                data.removeFirst()
            }
        }
        lock.unlock()
    }

    var text: String {
        lock.lock(); defer { lock.unlock() }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// 进程退出后，把管道里已经到了、readabilityHandler 还没读走的尾巴收进来。
    /// 只读此刻可读的部分、不等 EOF：后代进程占着写端时 EOF 永远不来（#36）。
    func appendRemaining(from handle: FileHandle) {
        handle.readabilityHandler = nil
        while PipePoll.waitReadable(handle, slice: 0) {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            append(chunk)
        }
    }
}

protocol ChatProvider {
    /// 流式回答，逐段吐出增量文本。
    func stream(messages: [[String: Any]], config: ProviderConfig) -> AsyncThrowingStream<String, Error>
    /// 用一张小图验证 Key、模型与图片支持。
    func validate(config: ProviderConfig) async throws
}
