import AppKit
import Combine
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let responseQuick = Self("responseQuick")
    static let responseDeep = Self("responseDeep")
    /// Live captions on and off. The name predates captions: it keeps the key users recorded.
    static let toggleListening = Self("toggleListening", initial: .init(.r, modifiers: [.control, .option]))
    static let toggleAssistant = Self("toggleAssistant",
                                      initial: .init(.space, modifiers: [.control, .option]))
    /// Held, not pressed. Unassigned until the user records one, like the mode shortcuts.
    static let pushToTalk = Self("pushToTalk")

    /// 上面每一个。恢复出厂时一起重置回默认（常用指令的快捷键由 QuickCommandStore 自己管）。
    static let appDefined: [Self] = [
        .responseQuick, .responseDeep, .toggleListening, .toggleAssistant, .pushToTalk,
    ]

    /// Wisp 此刻用着的全部快捷键名字：上面这些，加上每条常用指令的。
    @MainActor
    static var inUse: [Self] { appDefined + QuickCommandStore.shared.commands.map(\.shortcutName) }
}

/// 此刻真正能唤起 Wisp 的全局快捷键。增强键要选了模式、录了键、有辅助功能权限才顶替标准组合，
/// 缺一样就还是标准组合在兜底；菜单、药丸和设置里的提示都问这里，免得各说各的。
@MainActor
enum SummonShortcut {
    static var usesEnhanced: Bool {
        let settings = AppSettings.shared
        return settings.shortcutTrigger.replacesStandardShortcut(
            hasShortcut: settings.advancedShortcut != nil, accessibility: Permissions.hasAccessibility)
    }

    /// 标准组合的写法；用户清掉了就是 nil。
    static var standardLabel: String? {
        KeyboardShortcuts.getShortcut(for: .toggleAssistant)?.description
    }

    /// 给人看的写法；一个能用的都没有时为 nil。
    static var label: String? {
        let settings = AppSettings.shared
        guard usesEnhanced, let shortcut = settings.advancedShortcut else { return standardLabel }
        return shortcut.symbolicName(tapCount: settings.shortcutTrigger.tapCount ?? 1)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var privacyObservation: AnyCancellable?
    private var shortcutObservation: AnyCancellable?

#if DEBUG && WISP_DIAGNOSTICS
    static let remoteShowNotification = Notification.Name("com.yichenlin.Wisp.show")
#endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        AppSettings.shared.discardUnsupportedDebugDump()

        // 诊断入口要求 DEBUG 和显式 WISP_DIAGNOSTICS；普通 Debug 也不开放。
        // 日常版本里留着它们等于把已经拿到的
        // 屏幕录制授权借给任何本地进程：`Wisp --dump-context` 就能把当前屏幕
        // 截图和整页正文写到一个固定路径，`--show` 还能被任意 App 远程触发采集。
#if DEBUG && WISP_DIAGNOSTICS
        // 用法：.../MacOS/Wisp --dump-context
        if CommandLine.arguments.contains("--dump-context") {
            runContextDump()
            return
        }

        // 把药丸的三种状态离线渲染成图片，用来在没有录屏权限时检查排版。
        // 用法：.../MacOS/Wisp --render-island ~/Desktop/island.png
        if let index = CommandLine.arguments.firstIndex(of: "--render-island") {
            let path = CommandLine.arguments.count > index + 1
                ? CommandLine.arguments[index + 1]
                : NSHomeDirectory() + "/Desktop/island.png"
            MainActor.assumeIsolated { IslandRenderer.render(to: path) }
            NSApp.terminate(nil)
            return
        }

        if let index = CommandLine.arguments.firstIndex(of: "--render-header") {
            let path = CommandLine.arguments.count > index + 1
                ? CommandLine.arguments[index + 1]
                : NSHomeDirectory() + "/Desktop/header.png"
            MainActor.assumeIsolated { IslandRenderer.renderHeader(to: path) }
            NSApp.terminate(nil)
            return
        }

        if let index = CommandLine.arguments.firstIndex(of: "--render-onboarding") {
            let path = CommandLine.arguments.count > index + 1
                ? CommandLine.arguments[index + 1]
                : NSHomeDirectory() + "/Desktop/onboarding.png"
            MainActor.assumeIsolated { IslandRenderer.renderOnboarding(to: path) }
            NSApp.terminate(nil)
            return
        }

        if let index = CommandLine.arguments.firstIndex(of: "--render-settings") {
            let path = CommandLine.arguments.count > index + 1
                ? CommandLine.arguments[index + 1]
                : NSHomeDirectory() + "/Desktop/settings.png"
            MainActor.assumeIsolated { IslandRenderer.renderSettings(to: path) }
            NSApp.terminate(nil)
            return
        }

        if let index = CommandLine.arguments.firstIndex(of: "--render-chat") {
            let path = CommandLine.arguments.count > index + 1
                ? CommandLine.arguments[index + 1]
                : NSHomeDirectory() + "/Desktop/chat.png"
            MainActor.assumeIsolated { IslandRenderer.renderChat(to: path) }
            NSApp.terminate(nil)
            return
        }

        if let index = CommandLine.arguments.firstIndex(of: "--render-markdown") {
            let path = CommandLine.arguments.count > index + 1
                ? CommandLine.arguments[index + 1]
                : NSHomeDirectory() + "/Desktop/markdown.png"
            MainActor.assumeIsolated { IslandRenderer.renderMarkdownSample(to: path) }
            NSApp.terminate(nil)
            return
        }

        // 让另一个进程能远程唤起浮窗，方便在没有快捷键的情况下测试。
        // DistributedNotificationCenter 不校验发送方，所以这条通道只在 Debug 存在。
        if CommandLine.arguments.contains("--show") {
            DistributedNotificationCenter.default().postNotificationName(
                Self.remoteShowNotification, object: nil, deliverImmediately: true)
            NSApp.terminate(nil)
            return
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Self.remoteShowNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { PanelController.shared.show() }
        }
#endif

        // 清掉上次被强杀/崩溃时没来得及删的 CLI 临时目录（里面可能有截图）。
        // 只删 24 小时以上的 Wisp-* 目录；单个请求上限 300 秒，碰不到正在用的。
        CLITemporaryDirectory.sweepOrphans()

        // 0.2.x 只存一份 API Key，不分服务商。升上来时把它记到当时实际在用的那家名下，
        // 否则设置页按新账号名去读会读成空，用户会以为 Key 丢了。
        KeychainStore.migrateLegacyKeyIfNeeded {
            AppSettings.shared.adoptLegacyCloudConfig()
        }

        // 首次启动时把屏幕录制授权框弹出来，别等到用户第一次按快捷键才发现没权限。
        if !Permissions.hasScreenRecording {
            DispatchQueue.global(qos: .userInitiated).async {
                _ = Permissions.requestScreenRecording()
            }
        }

        MainActor.assumeIsolated {
            // 先于任何窗口显示：晚一轮 runloop 就够被录进去一帧。
            ScreenPrivacy.start()
            ArrowCursorPolicy.start()
            privacyObservation = AppSettings.shared.objectWillChange.sink { [weak self] _ in
                Task { @MainActor in self?.closePresentationWhenHidingIsOff() }
            }
            PanelController.shared.restoreStoredFrame()
            IslandController.shared.start()
            WindowLevelCoordinator.start()
            // 菜单栏图标关着的时候，启动完成后什么都不显示等于「打开了但找不到」。
            // 这时候先把面板亮出来，设置也能从它的齿轮进。
            if !AppSettings.shared.showsMenuBarIcon { PanelController.shared.show() }
        }

        // 启动更新检查默认关闭，用户可以在设置里主动开启。
        // 只请求一次版本号：User-Agent 是 Wisp/<版本>，不带其他标识信息，也不自动下载。
        if AppSettings.shared.checkForUpdates {
            Task { @MainActor in
                if case .available(let latest) = await UpdateChecker.check() {
                    UpdateNotice.shared.availableVersion = latest
                }
            }
        }

        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleQuitEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEQuitApplication))

        // 什么时候停用只在 applyShortcutTrigger 里定：停用的名字收不到回调。
        KeyboardShortcuts.onKeyUp(for: .toggleAssistant) {
            Task { @MainActor in
                PanelController.shared.toggle()
            }
        }
        Self.applyShortcutTrigger()

        for (name, mode) in [(KeyboardShortcuts.Name.responseQuick, ResponseMode.quick),
                             (.responseDeep, .deep)] {
            KeyboardShortcuts.onKeyUp(for: name) {
                Task { @MainActor in AppSettings.shared.responseMode = mode }
            }
        }

        // The master switch is checked inside `toggleFromUser()`.
        KeyboardShortcuts.onKeyUp(for: .toggleListening) { Task { @MainActor in LiveCaptions.shared.toggleFromUser() } }
        // The master switch is checked inside `begin()`; a key-up must always reach `end()`.
        KeyboardShortcuts.onKeyDown(for: .pushToTalk) { Task { @MainActor in PushToTalk.shared.begin() } }
        KeyboardShortcuts.onKeyUp(for: .pushToTalk) { Task { @MainActor in PushToTalk.shared.end() } }
        MainActor.assumeIsolated { QuickCommandStore.shared.registerShortcuts() }

        AdvancedShortcutMonitor.shared.configure {
            Task { @MainActor in
                PanelController.shared.toggle()
            }
        }
        AdvancedShortcutMonitor.shared.onRecordingChanged = { Self.applyShortcutTrigger() }

        // 换触发方式、录下或清掉增强键之后，重新决定标准组合要不要留着。
        shortcutObservation = AppSettings.shared.objectWillChange.sink { _ in
            Task { @MainActor in Self.applyShortcutTrigger() }
        }
        // 辅助功能权限是在系统设置里给的或收回的，回到 Wisp 时再判断一次。
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { Self.applyShortcutTrigger() }
        }
        // 系统在辅助功能名单变动时发这条通知，不用等回到 Wisp：刚给完权限，增强快捷键马上能用；
        // 刚收回，标准组合马上回来兜底。改权限时人在系统设置里，Wisp 不在前台，而应用不在前台时
        // 跨进程通知默认攒着不送，所以要指明立即送达（带 block 的写法指定不了）。
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(accessibilityAccessChanged),
            name: Self.accessibilityChangedNotification, object: nil,
            suspensionBehavior: .deliverImmediately)

        // SwiftUI 的 Menu 每次打开都重建菜单项，所以每次都要重新贴一遍快捷键提示。
        NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification,
            object: nil,
            queue: .main
        ) { notif in
            guard let menu = notif.object as? NSMenu else { return }
            MainActor.assumeIsolated { Self.annotateSummonItem(menu) }
        }
    }

    private static let accessibilityChangedNotification = Notification.Name("com.apple.accessibility.api")

    /// 通知比权限状态先到，所以晚一秒再读。
    @objc private func accessibilityAccessChanged() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated { Self.applyShortcutTrigger() }
        }
    }

    /// 增强快捷键能用时停用标准组合。Carbon 热键一注册就在全系统吞掉这组键，回调里再判断已经
    /// 晚了：换成双击 Control 之后，⌃⌥Space 不该再被 Wisp 占着。增强键还用不了时保留它兜底。
    /// 按键监听也在这里按当前状态装上或撤掉。
    @MainActor
    static func applyShortcutTrigger() {
        // 录增强快捷键时系统级热键全部停掉：它们会先把按键吃掉，按下现有的组合（想把它改成
        // 连按两次）时录制收不到，面板反而弹出来。
        KeyboardShortcuts.isEnabled = !AdvancedShortcutMonitor.shared.isRecording
        if SummonShortcut.usesEnhanced {
            KeyboardShortcuts.disable(.toggleAssistant)
        } else {
            KeyboardShortcuts.enable(.toggleAssistant)
        }
        AdvancedShortcutMonitor.shared.refreshGlobalMonitorIfNeeded()
    }

    /// 在「唤起助手」那一项右侧补上此刻按得出来的快捷键。
    ///
    /// 只有标准组合能交给 `keyEquivalent`：它一个格子只放得下一个字符，
    /// 表达不了「连按两次 Control」，硬塞进去既会把 F13 显示成 F，
    /// 也会给菜单登记一个用户没设过的按键。所以增强快捷键改走 attributedTitle，
    /// 纯粹当说明文字画上去，不参与按键匹配。
    @MainActor
    private static func annotateSummonItem(_ menu: NSMenu) {
        let title = String(localized: "唤起助手")
        guard let item = menu.items.first(where: { $0.title.hasPrefix(title) }) else { return }

        // 权限可能刚在系统设置里改过。
        applyShortcutTrigger()
        guard SummonShortcut.usesEnhanced, let hint = SummonShortcut.label else {
            item.attributedTitle = nil
            item.title = title
            if let shortcut = KeyboardShortcuts.getShortcut(for: .toggleAssistant) {
                item.setShortcut(shortcut)
            } else {
                item.keyEquivalent = ""
                item.keyEquivalentModifierMask = []
            }
            return
        }

        item.keyEquivalent = ""
        item.keyEquivalentModifierMask = []

        let attributed = NSMutableAttributedString(string: title)
        attributed.append(NSAttributedString(
            string: "   " + hint,
            attributes: [
                .foregroundColor: NSColor.secondaryLabelColor,
                .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
            ]
        ))
        item.attributedTitle = attributed
    }

    /// 菜单栏图标是这个没有 Dock 图标的应用唯一看得见的入口。用户在访达或聚焦里
    /// 再点一次 Wisp（图标被关掉、被菜单栏挤掉、或者只是没找到），至少要有反应。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        MainActor.assumeIsolated { PanelController.shared.show() }
        return true
    }

    /// 系统的退出请求默认直接进 AppKit，挂着表单时会被它拒掉；接过来走 Wisp 自己的退出入口。
    @objc private func handleQuitEvent(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        MainActor.assumeIsolated { AppQuit.now() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 先停 CLI 子进程并删掉它们放截图的临时目录：退出后没有别的机会。
        CLIRuns.terminateAll()
        MainActor.assumeIsolated {
            PresentationDisplay.shared.stop()
            PushToTalk.shared.cancel()
            LiveCaptions.shared.terminate()
            AssistantModel.shared.settleBeforeTermination()
        }
    }

    /// The presentation display exists to keep Wisp out of a share; it closes when hiding is turned off.
    @MainActor private func closePresentationWhenHidingIsOff() {
        if !AppSettings.shared.hideFromScreenCapture && PresentationDisplay.shared.isOpen {
            PresentationDisplay.shared.stop()
        }
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

#if DEBUG && WISP_DIAGNOSTICS
    private func runContextDump() {
        Task { @MainActor in
            let packet = await ContextCapture.capture()
            ContextCapture.dumpForDebug(packet)
            let dir = AppSettings.supportDirectory.appendingPathComponent("debug", isDirectory: true)
            FileHandle.standardOutput.write(Data("""
            应用：\(packet.appName)  (\(packet.bundleID ?? "-"))
            窗口标题：\(packet.windowTitle ?? "-")
            网址：\(packet.url ?? "-")
            页面标题：\(packet.pageTitle ?? "-")
            整页文字：\(packet.pageText?.count ?? 0) 字（原文 \(packet.pageTextTotalChars ?? 0) 字）
            选中文字：\(packet.selectedText ?? "-")
            跨域框架：\(packet.iframeURLs)
            截图：\(packet.hasScreenshot ? "有 \(Int(packet.screenshotPixelSize?.width ?? 0))x\(Int(packet.screenshotPixelSize?.height ?? 0))" : "无")
            说明：
            \(packet.notes.map { "  - " + $0.text }.joined(separator: "\n"))
            写入：\(dir.path)

            """.utf8))
            NSApp.terminate(nil)
        }
    }
#endif
}
