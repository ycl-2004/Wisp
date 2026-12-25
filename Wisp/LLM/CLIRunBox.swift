import Foundation

/// 一次 CLI 请求里子进程和临时目录的跨线程句柄，Codex、AGY、Claude Code 三家共用。
///
/// 读循环跑在 detached task 里轮询管道，Task.isCancelled 它看不见。所以取消和
/// 超时都不去「通知」那个循环，而是直接杀进程：管道一 EOF，循环自然退出。
final class CLIRunBox: @unchecked Sendable {
    enum Stop { case cancelled, timedOut }

    private let lock = NSLock()
    private var process: Process?
    private var directory: URL?
    private var stopReason: Stop?
    private var settled = false

    /// 建这一轮的临时工作目录，并登记到 `CLIRuns`：应用退出时 detached task 末尾的
    /// 清理没有机会执行，由那边代劳。
    func makeWorkDirectory(prefix: String) throws -> URL {
        lock.lock(); defer { lock.unlock() }
        guard !settled else { throw ProviderError.cancelled }
        let url = try CLITemporaryDirectory.create(prefix: prefix)
        directory = url
        CLIRuns.add(self)
        return url
    }

    /// 删掉临时目录（里面有这一轮的屏幕截图）并撤销登记。
    func removeWorkDirectory() {
        lock.lock(); let url = directory; directory = nil; lock.unlock()
        if let url { CLITemporaryDirectory.remove(url) }
        CLIRuns.remove(self)
    }

    /// 启动与取消共用同一把锁（#37）：以前登记与 run() 是两步，取消落在中间时
    /// stop() 看到进程还没跑起来就直接返回，随后 run() 却把进程拉起来了——一个
    /// 谁也杀不掉的孤儿进程。现在锁内登记并启动，已被收尾就拒绝。
    func start(_ process: Process) throws {
        lock.lock(); defer { lock.unlock() }
        guard !settled else { throw ProviderError.cancelled }
        self.process = process
        try process.run()
    }

    /// - Parameter onlyIfRunning: 看门狗专用。进程已经自己退出了就什么都不做，
    ///   否则答案明明已经拿到，却还要挨一句「超时」。
    func stop(_ reason: Stop, onlyIfRunning: Bool = false) {
        lock.lock()
        // finish() 之后就不再受理：这一轮已经有结论了。
        guard !settled else { lock.unlock(); return }
        if onlyIfRunning, process?.isRunning != true { lock.unlock(); return }
        stopReason = reason
        let target = process
        settled = true
        lock.unlock()

        target?.terminateThenKill()
    }

    /// 进程自己正常收尾，之后 stop() 就不该再动手。
    func finish() {
        lock.lock(); settled = true; process = nil; lock.unlock()
    }

    /// 应用正在退出：不再放行启动，交出还没收尾的子进程和临时目录。
    func abandon() -> (process: Process?, directory: URL?) {
        lock.lock(); defer { lock.unlock() }
        if !settled { stopReason = .cancelled; settled = true }
        return (process, directory)
    }

    var reason: Stop? {
        lock.lock(); defer { lock.unlock() }
        return stopReason
    }
}

/// 进程内正在跑的 CLI 请求。应用正常退出时用它停掉子进程、删掉含截图的临时目录。
enum CLIRuns {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var active: [ObjectIdentifier: CLIRunBox] = [:]

    static func add(_ box: CLIRunBox) {
        lock.lock(); active[ObjectIdentifier(box)] = box; lock.unlock()
    }

    static func remove(_ box: CLIRunBox) {
        lock.lock(); active[ObjectIdentifier(box)] = nil; lock.unlock()
    }

    /// 应用退出前调用，主线程上可以直接调。同步返回：先发 SIGTERM，最多等 `grace` 秒，
    /// 还在的补 SIGKILL（退出时等不到延时执行的那一刀），然后删目录。
    static func terminateAll(grace: TimeInterval = 0.5) {
        lock.lock()
        let boxes = Array(active.values)
        active = [:]
        lock.unlock()

        let runs = boxes.map { $0.abandon() }
        let processes = runs.compactMap(\.process).filter(\.isRunning)
        let descendants = processes.flatMap { ProcessTree.descendants(of: $0.processIdentifier) }
        processes.forEach { $0.terminate() }
        descendants.forEach { kill($0, SIGTERM) }
        let deadline = Date().addingTimeInterval(grace)
        while (processes.contains(where: \.isRunning) || descendants.contains(where: ProcessTree.isAlive))
                && Date() < deadline { usleep(10_000) }
        for process in processes where process.isRunning { kill(process.processIdentifier, SIGKILL) }
        for pid in descendants where ProcessTree.isAlive(pid) { kill(pid, SIGKILL) }
        runs.compactMap(\.directory).forEach { CLITemporaryDirectory.remove($0) }
    }
}

/// CLI 自己还会起进程：登录用的包装脚本后面才是真正的 CLI，CLI 再拉起一串 MCP 服务。
/// 只停最上面那个，下面的不一定跟着退，会变成没人管的孤儿，所以停的时候连整棵树一起停。
/// 要在停父进程**之前**取：父进程一退，子进程就被过继给 launchd，再也认不出是谁家的。
enum ProcessTree {
    static func descendants(of root: pid_t) -> [pid_t] {
        var found: [pid_t] = []
        var pending = [root]
        while let parent = pending.popLast() {
            let children = children(of: parent)
            found.append(contentsOf: children)
            pending.append(contentsOf: children)
        }
        return found
    }

    /// 进程还在（包括已经退出、父进程还没来收的）。
    static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    private static func children(of parent: pid_t) -> [pid_t] {
        #if canImport(Darwin)
        // 先问有几个，多留几个位置：两次调用之间可能又多出几个。
        let estimate = proc_listchildpids(parent, nil, 0)
        guard estimate > 0 else { return [] }
        var buffer = [pid_t](repeating: 0, count: Int(estimate) + 16)
        let count = proc_listchildpids(parent, &buffer, Int32(buffer.count * MemoryLayout<pid_t>.stride))
        return count > 0 ? Array(buffer.prefix(Int(count))).filter { $0 > 0 } : []
        #else
        // 这份代码在 Linux 上只为跑核心测试而编译，那里不起真正的 CLI。
        return []
        #endif
    }
}

extension Process {
    /// 连同它起的所有进程一起：SIGTERM，一秒后还在就 SIGKILL（SIGTERM 不一定收得住）。不等它们退出。
    func terminateThenKill() {
        guard isRunning else { return }
        let descendants = ProcessTree.descendants(of: processIdentifier)
        terminate()
        descendants.forEach { kill($0, SIGTERM) }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
            if self.isRunning { kill(self.processIdentifier, SIGKILL) }
            for pid in descendants where ProcessTree.isAlive(pid) { kill(pid, SIGKILL) }
        }
    }

    /// 等一个已经启动的进程退出。到 `deadline` 还在就停掉它；没有 `deadline` 就一直等
    /// （卡住的由看门狗收拾）。返回 true 表示是这里停的，这时退出码不算数。
    @discardableResult
    func waitForExit(until deadline: Date?) -> Bool {
        var stopped = false
        if let deadline {
            while isRunning && Date() < deadline { usleep(20_000) }
            if isRunning {
                stopped = true
                terminateThenKill()
            }
        }
        waitUntilExit()
        return stopped
    }
}

/// CLI 的输出里，报错时值得带给用户的部分。
enum CLIDiagnostics {
    /// 原因都在末尾，只留最后几行。codex 启动时的 skill 扫描告警不算。
    static func condense(_ text: String) -> String {
        let meaningful = text.components(separatedBy: "\n")
            .filter { !$0.contains("failed to scan skill path") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return String(meaningful.suffix(4).joined(separator: "\n").prefix(400))
    }

    /// stderr 说不出什么时，退回 stdout 里那些不是事件的行（有的 CLI 把登录提示打在那边）。
    static func tail(stderr: String, stdout: String) -> String {
        let detail = condense(stderr)
        return detail.isEmpty ? condense(stdout) : detail
    }
}

extension CLIProvider {
    /// 一轮没拿到完整回答时该报什么，三家同一套判定：被我们停掉的按停止原因算，
    /// 否则就是 CLI 自己失败了，带上它最后的输出和退出码。
    func failure(stopped reason: CLIRunBox.Stop?, detail: String, status: Int32,
                 timeout: TimeInterval) -> ProviderError {
        switch (self, reason) {
        case (_, .cancelled): return .cancelled
        case (.codex, .timedOut): return .codexTimedOut(Int(timeout), detail: detail)
        case (.agy, .timedOut): return .agyTimedOut(Int(timeout), detail: detail)
        case (.claudeCode, .timedOut): return .claudeCodeTimedOut(Int(timeout), detail: detail)
        case (.codex, nil): return .codexFailed(detail, status: status)
        case (.agy, nil): return .agyFailed(detail, status: status)
        case (.claudeCode, nil): return .claudeCodeFailed(detail, status: status)
        }
    }
}
