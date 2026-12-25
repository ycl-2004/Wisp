import AppKit

/// The user has left this Mac: it is going to sleep, its screens turned off, the screen locked, or
/// another account took over the display. Nothing keeps listening after that.
final class AwayObserver {
    /// Posted by loginwindow when the screen locks. It is not in the SDK headers, and AppKit has no
    /// notification for a lock that leaves the session active (Control-Command-Q, a hot corner).
    static let screenLocked = Notification.Name("com.apple.screenIsLocked")
    static let workspaceNames: [Notification.Name] = [
        NSWorkspace.willSleepNotification,
        NSWorkspace.screensDidSleepNotification,
        NSWorkspace.sessionDidResignActiveNotification,
    ]

    private var tokens: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    /// The centers are injectable so a test can post to private ones.
    init(workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
         distributed: NotificationCenter = DistributedNotificationCenter.default(),
         onAway: @escaping @MainActor () -> Void) {
        let names = Self.workspaceNames.map { (workspace, $0) } + [(distributed, Self.screenLocked)]
        tokens = names.map { center, name in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { onAway() }
            })
        }
    }

    deinit {
        for (center, token) in tokens { center.removeObserver(token) }
    }
}
