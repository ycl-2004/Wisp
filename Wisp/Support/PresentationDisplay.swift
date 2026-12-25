import AppKit
import CoreImage
import Combine
import ScreenCaptureKit

/// An extended display with an opaque output window. Only the filtered stream
/// enters this window. Its sharing policy stays readable for meeting clients.
private final class PresentationWindow: NSPanel, FixedWindowSharing {
    var fixedSharingType: NSWindow.SharingType { .readOnly }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PresentationDisplay: NSObject, ObservableObject, SCStreamOutput, SCStreamDelegate {
    static let shared = PresentationDisplay()
    @Published private(set) var isOpen = false
    @Published private(set) var isReady = false
    @Published private(set) var message: String?

    private var monitor: PresentationMonitor?
    private var output: NSPanel?
    /// Dedicated off-main serial queue for converting 1920x1080 SCStream frames to CGImage
    /// so the main thread stays responsive during screen sharing.
    private let renderQueue = DispatchQueue(label: "com.yichenlin.Wisp.presentation", qos: .userInteractive)
    private nonisolated let imageContext = CIContext(options: [.cacheIntermediates: false])
    private var imageLayer: CALayer?
    private var stream: SCStream?
    private var session: Task<Void, Never>?
    private var sourceID: CGDirectDisplayID = 0
    private var generation = UUID()
    /// 两轮名单检查之间的那次等待。排除名单一改就提前结束它：刚排除的应用不该在会议画面里多留两秒。
    private var roundPause: Task<Void, Never>?
    private var hiddenAtLastRound: Set<String> = []
    private var settingsObservation: AnyCancellable?
    nonisolated private static let activeIDLock = NSLock()
    private nonisolated(unsafe) static var _activeDisplayID: CGDirectDisplayID?

    nonisolated static var activeVirtualDisplayID: CGDirectDisplayID? {
        activeIDLock.withLock { _activeDisplayID }
    }

    /// Turning hiding off closes any active presentation display. Turning hiding on only
    /// enables window privacy; the virtual extended display starts only when explicitly requested.
    func setHiding(_ enabled: Bool) {
        ScreenPrivacy.setEnabled(enabled)
        if !enabled { stop() }
    }

    func start() {
        guard !isOpen else { return }
        guard Permissions.hasScreenRecording || Permissions.requestScreenRecording() else {
            message = String(localized: "请在系统设置中允许 Wisp 录制屏幕，再启动演示屏。")
            return
        }
        sourceID = CGMainDisplayID()
        guard CGDisplayIsInMirrorSet(sourceID) == 0 else {
            message = String(localized: "请先关闭显示器镜像，再启动独立演示屏。")
            return
        }
        guard let attached = PresentationMonitor(width: 1920, height: 1080) else {
            message = String(localized: "macOS 未能创建演示屏。请勿共享主屏。")
            return
        }
        monitor = attached
        Self.activeIDLock.withLock { Self._activeDisplayID = attached.displayID }
        isOpen = true
        message = nil
        let token = UUID()
        generation = token
        NotificationCenter.default.addObserver(self, selector: #selector(layoutChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        settingsObservation = AppSettings.shared.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, AppSettings.shared.screenCaptureHiddenBundleIDs != self.hiddenAtLastRound else { return }
                self.roundPause?.cancel()
            }
        }
        session = Task {
            do {
                // WindowServer publishes NSScreen after CoreGraphics attaches the monitor.
                for _ in 0..<40 {
                    try Task.checkCancellation()
                    if outputScreen != nil { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard layoutIsValid, let screen = outputScreen else { throw DisplayError.layout }
                showBlackOutput(on: screen)
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                try Task.checkCancellation()
                guard let display = content.displays.first(where: { $0.displayID == sourceID }),
                      layoutIsValid else { throw DisplayError.layout }

                let apps = presentationApps(content)
                var included = Set(apps.map(\.processID))
                let config = SCStreamConfiguration()
                config.width = 1920
                config.height = 1080
                config.scalesToFit = true
                config.preservesAspectRatio = true
                config.backgroundColor = CGColor.black
                config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                config.queueDepth = 3
                config.showsCursor = true
                config.capturesAudio = false
                let capture = SCStream(filter: filter(display, apps), configuration: config, delegate: self)
                try capture.addStreamOutput(self, type: .screen, sampleHandlerQueue: renderQueue)
                stream = capture
                try await capture.startCapture()
                if Task.isCancelled {
                    try? await capture.stopCapture()
                    return
                }
                // An application include-list also excludes Dock's Mission Control composites.
                // Newly launched regular apps join the list without ever including Wisp.
                while true {
                    try await pauseBetweenRounds()
                    let current = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                    try Task.checkCancellation()
                    guard layoutIsValid, let source = current.displays.first(where: { $0.displayID == sourceID })
                        else { throw DisplayError.layout }
                    let apps = presentationApps(current)
                    let pids = Set(apps.map(\.processID))
                    if included != pids {
                        try await capture.updateContentFilter(filter(source, apps))
                        included = pids
                    }
                }
            } catch {
                if !Task.isCancelled, generation == token { fail(error.localizedDescription) }
            }
        }
    }

    /// Explicit disconnection only. A capture error leaves a black, selectable
    /// display so the conference client can keep its chosen source.
    func stop() {
        generation = UUID()
        settingsObservation = nil
        clearStream()
        NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        output?.orderOut(nil)
        output = nil
        imageLayer = nil
        monitor = nil
        Self.activeIDLock.withLock { Self._activeDisplayID = nil }
        isOpen = false
        message = nil
    }

    private enum DisplayError: LocalizedError {
        case layout
        var errorDescription: String? { String(localized: "显示器布局已改变。请先结束会议共享，再重新启动演示屏。") }
    }

    private var outputScreen: NSScreen? {
        guard let id = monitor?.displayID else { return nil }
        return NSScreen.screens.first { ScreenGeometry.displayID(of: $0) == id }
    }

    private var layoutIsValid: Bool {
        guard let id = monitor?.displayID else { return false }
        return id != sourceID && id != CGMainDisplayID() && CGDisplayIsActive(sourceID) > 0
            && CGDisplayIsInMirrorSet(sourceID) == 0 && CGDisplayIsInMirrorSet(id) == 0 && outputScreen != nil
    }

    @objc private func layoutChanged() {
        guard let output else { return }
        guard layoutIsValid, let screen = outputScreen else {
            if let screen = outputScreen, let id = monitor?.displayID,
               id != CGMainDisplayID(), CGDisplayIsInMirrorSet(id) == 0 {
                output.setFrame(screen.frame, display: true)
            } else {
                // Never let WindowServer move the cover onto the user's main display.
                stop()
            }
            fail(DisplayError.layout.localizedDescription)
            return
        }
        output.setFrame(screen.frame, display: true)
    }

    /// 新启动的应用每两秒收进来一次；排除名单变了就不等，马上进下一轮。
    private func pauseBetweenRounds() async throws {
        if AppSettings.shared.screenCaptureHiddenBundleIDs == hiddenAtLastRound {
            let pause = Task<Void, Never> { _ = try? await Task.sleep(for: .seconds(2)) }
            roundPause = pause
            await pause.value
        }
        try Task.checkCancellation()
    }

    /// 进会议画面的应用：和整屏截图同一条规则，排除的应用和整屏隐藏的应用不送上去。
    /// 每一轮都重读设置，演示屏开着时改名单，马上生效（见 `pauseBetweenRounds`）。
    private func presentationApps(_ content: SCShareableContent) -> [SCRunningApplication] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let hidden = AppSettings.shared.screenCaptureHiddenBundleIDs
        hiddenAtLastRound = hidden
        return content.applications.filter { app in
            app.processID != ownPID
                && !ScreenCapturer.isCutOut(bundleID: app.bundleIdentifier,
                                            ownBundleID: Bundle.main.bundleIdentifier, hidden: hidden)
                && NSRunningApplication(processIdentifier: app.processID)?.activationPolicy == .regular
        }
    }

    private func filter(_ source: SCDisplay, _ apps: [SCRunningApplication]) -> SCContentFilter {
        let filter = SCContentFilter(display: source, including: apps, exceptingWindows: [])
        if #available(macOS 14.2, *) { filter.includeMenuBar = false }
        return filter
    }

    private func showBlackOutput(on screen: NSScreen) {
        let window = PresentationWindow(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                        backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isOpaque = true
        window.backgroundColor = .black
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let layer = CALayer()
        layer.actions = ["contents": NSNull()]
        layer.contentsGravity = .resizeAspect
        layer.backgroundColor = CGColor.black
        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.layer = layer
        view.wantsLayer = true
        window.contentView = view
        ScreenPrivacy.apply(to: window)
        window.setFrame(screen.frame, display: true)
        window.orderFrontRegardless()
        output = window
        imageLayer = layer
    }

    private func clearStream() {
        session?.cancel()
        session = nil
        roundPause?.cancel()
        roundPause = nil
        if let old = stream {
            stream = nil
            Task { try? await old.stopCapture() }
        }
        imageLayer?.contents = nil
        isReady = false
    }

    private func fail(_ reason: String) {
        if output == nil { stop() } else { clearStream() }
        message = reason
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            if self.stream === stream { self.fail(error.localizedDescription) }
        }
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else { return }
        guard status != .idle else { return }
        guard status == .complete, let pixels = sample.imageBuffer else {
            Task { @MainActor [weak self] in
                guard let self, self.stream === stream else { return }
                self.imageLayer?.contents = nil
                if self.isReady { self.isReady = false }
            }
            return
        }
        // Convert off the main thread; draw normal window contents because some whole-display
        // recorders omit a nested video presentation layer even when it displays locally.
        let image = CIImage(cvPixelBuffer: pixels)
        let frame = imageContext.createCGImage(image, from: image.extent)
        Task { @MainActor [weak self] in
            guard let self, self.stream === stream, let layer = self.imageLayer else { return }
            guard let frame else {
                self.fail(String(localized: "演示画面绘制失败。请结束共享并重新启动演示屏。"))
                return
            }
            layer.contents = frame
            if !self.isReady { self.isReady = true }
        }
    }
}
