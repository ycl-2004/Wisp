import Foundation

/// 流式回答的字一片一片到，快的接口每秒上百片。每片都交给界面，整条回答就要重新排一次版；
/// 这里把它们攒到一个间隔再交出去。间隔内最后到的那几片由一个定时任务补交，不会被落下。
@MainActor
final class StreamCoalescer {
    /// 约 25 次每秒：眼睛看着仍是连续出字，排版次数降到原来的几分之一。
    nonisolated static let defaultInterval: TimeInterval = 0.04

    private(set) var text = ""
    private let interval: TimeInterval
    private let publish: (String) -> Void
    private var lastPublish: TimeInterval = -.infinity
    private var hasUnpublished = false
    private var trailing: Task<Void, Never>?

    init(interval: TimeInterval = StreamCoalescer.defaultInterval, publish: @escaping (String) -> Void) {
        self.interval = interval
        self.publish = publish
    }

    func append(_ chunk: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        text += chunk
        hasUnpublished = true
        let wait = lastPublish + interval - now
        if wait <= 0 {
            flush(now: now)
        } else if trailing == nil {
            trailing = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.trailing = nil
                self.flush()
            }
        }
    }

    /// 把还没交出去的字现在交出去。
    func flush(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        trailing?.cancel()
        trailing = nil
        guard hasUnpublished else { return }
        hasUnpublished = false
        lastPublish = now
        publish(text)
    }

    /// 回答收尾了：攒着的字由调用方连同收尾一起写，这里不再交。
    func stop() {
        trailing?.cancel()
        trailing = nil
        hasUnpublished = false
    }
}
