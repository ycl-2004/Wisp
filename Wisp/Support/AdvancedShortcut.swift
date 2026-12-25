import AppKit
import Carbon.HIToolbox
import Foundation

/// The built-in Carbon shortcut is the compatibility path. The other modes use
/// raw keyboard events so modifier-only, Fn/Globe, and repeated-key shortcuts
/// can be represented.
enum ShortcutTriggerMode: String, CaseIterable, Identifiable {
    case standard
    case enhancedSingle
    case doubleTap
    case tripleTap

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return String(localized: "标准组合")
        case .enhancedSingle: return String(localized: "增强单次")
        case .doubleTap: return String(localized: "双击同一键")
        case .tripleTap: return String(localized: "三击同一键")
        }
    }

    var tapCount: Int? {
        switch self {
        case .standard: return nil
        case .enhancedSingle: return 1
        case .doubleTap: return 2
        case .tripleTap: return 3
        }
    }

    /// 增强快捷键能不能顶替标准组合：选了增强模式、录了键、辅助功能权限在。缺一样就让标准组合
    /// 继续兜底，否则可能一个全局快捷键都没有。
    func replacesStandardShortcut(hasShortcut: Bool, accessibility: Bool) -> Bool {
        self != .standard && hasShortcut && accessibility
    }
}

struct AdvancedShortcut: Codable, Equatable {
    enum KeyKind: String, Codable {
        case key
        case modifier
    }

    let keyCode: UInt16
    let kind: KeyKind
    /// Modifier flags that must be held for a normal key, including `.function`.
    /// Modifier-only shortcuts leave this at zero because the key itself is the
    /// modifier being tapped.
    let modifiers: UInt

    init(keyCode: UInt16, kind: KeyKind, modifiers: NSEvent.ModifierFlags = []) {
        self.keyCode = keyCode
        self.kind = kind
        self.modifiers = modifiers.rawValue
    }

    var eventModifiers: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: modifiers)
    }

    @MainActor
    var displayName: String {
        let prefix = ShortcutKeyInfo.symbolicRepresentation(for: eventModifiers)
        return prefix + ShortcutKeyInfo.name(for: keyCode, kind: kind)
    }

    /// 纯符号写法，给药丸和菜单这类窄条用。
    /// 连击的修饰键直接重复（⌃⌃）；带字符的组合重复三遍会长到挤掉旁边的文字，
    /// 所以改用 ⌘K ×3。
    @MainActor
    func symbolicName(tapCount: Int = 1) -> String {
        let base = ShortcutKeyInfo.symbolicRepresentation(for: eventModifiers)
            + ShortcutKeyInfo.symbolicKey(for: keyCode, kind: kind)
        guard tapCount > 1 else { return base }
        return base.count <= 1 ? String(repeating: base, count: tapCount) : "\(base) ×\(tapCount)"
    }
}

enum ShortcutKeyInfo {
    static let supportedModifiers: NSEvent.ModifierFlags = [
        .capsLock, .shift, .control, .option, .command, .function
    ]

    /// 普通按键组合里参与匹配的修饰键：不含 Caps Lock，否则开启大写锁定时 Shift+Space 等全部失效。
    static let keyChordModifiers: NSEvent.ModifierFlags = [
        .shift, .control, .option, .command, .function
    ]

    /// 事件里自带 Fn 标志的键：F 键、方向键、翻页和编辑区那几个，没按 Fn 也带。
    /// KeyboardShortcuts 里有同一张表，但没有公开，所以这里另列一份。
    static let keysCarryingFunctionFlag: Set<Int> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        kVK_Help, kVK_ForwardDelete, kVK_ANSI_KeypadClear, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown,
        kVK_UpArrow, kVK_RightArrow, kVK_DownArrow, kVK_LeftArrow
    ]

    static func modifierFlag(for keyCode: UInt16) -> NSEvent.ModifierFlags? {
        switch Int(keyCode) {
        case kVK_CapsLock: return .capsLock
        case kVK_Shift, kVK_RightShift: return .shift
        case kVK_Control, kVK_RightControl: return .control
        case kVK_Option, kVK_RightOption: return .option
        case kVK_Command, kVK_RightCommand: return .command
        case kVK_Function: return .function
        default: return nil
        }
    }

    static func symbolicKey(for keyCode: UInt16, kind: AdvancedShortcut.KeyKind) -> String {
        if kind == .modifier, let modifier = modifierFlag(for: keyCode) {
            switch modifier {
            case .capsLock: return "⇪"
            case .shift: return "⇧"
            case .control: return "⌃"
            case .option: return "⌥"
            case .command: return "⌘"
            case .function: return "🌐"
            default: break
            }
        }
        return name(for: keyCode, kind: kind)
    }

    static func name(for keyCode: UInt16, kind: AdvancedShortcut.KeyKind) -> String {
        if kind == .modifier, let modifier = modifierFlag(for: keyCode) {
            switch modifier {
            case .capsLock: return "Caps Lock"
            case .shift: return "Shift"
            case .control: return "Control"
            case .option: return "Option"
            case .command: return "Command"
            case .function: return "Globe/Fn"
            default: break
            }
        }

        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_Space: return "Space"
        case kVK_Return: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Delete: return "Delete"
        case kVK_ForwardDelete: return "Forward Delete"
        case kVK_Escape: return "Escape"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        // Carbon 的功能键键码不是连续排列，不能用范围和偏移量推算。
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"
        default: return "Key \(keyCode)"
        }
    }

    static func symbolicRepresentation(for modifiers: NSEvent.ModifierFlags) -> String {
        var value = ""
        if modifiers.contains(.control) { value += "⌃" }
        if modifiers.contains(.option) { value += "⌥" }
        if modifiers.contains(.shift) { value += "⇧" }
        if modifiers.contains(.command) { value += "⌘" }
        if modifiers.contains(.capsLock) { value += "⇪" }
        if modifiers.contains(.function) { value += "🌐︎" }
        return value
    }
}

/// Observes raw key releases in the current app and in other apps. It deliberately
/// does not consume events, so normal text input and the existing Carbon shortcut
/// continue to behave normally. It listens only in an enhanced mode or while recording.
@MainActor
final class AdvancedShortcutMonitor {
    static let shared = AdvancedShortcutMonitor()

    struct Candidate: Equatable {
        let keyCode: UInt16
        let kind: AdvancedShortcut.KeyKind
        let modifiers: UInt

        init(_ shortcut: AdvancedShortcut) {
            kind = shortcut.kind
            // 左右两侧的同一修饰键显示名完全相同（如 Control / ⌃），匹配时归一化到左侧标准键码。
            if shortcut.kind == .modifier, let flag = ShortcutKeyInfo.modifierFlag(for: shortcut.keyCode) {
                keyCode = Self.canonicalModifierKeyCode(for: flag, fallback: shortcut.keyCode)
            } else {
                keyCode = shortcut.keyCode
            }
            modifiers = shortcut.modifiers
        }

        private static func canonicalModifierKeyCode(for flag: NSEvent.ModifierFlags, fallback: UInt16) -> UInt16 {
            switch flag {
            case .capsLock: return UInt16(kVK_CapsLock)
            case .shift: return UInt16(kVK_Shift)
            case .control: return UInt16(kVK_Control)
            case .option: return UInt16(kVK_Option)
            case .command: return UInt16(kVK_Command)
            case .function: return UInt16(kVK_Function)
            default: return fallback
            }
        }
    }

    /// 鼠标和滚轮只用来认出「按着修饰键在点、在滚」。
    private static let eventMask: NSEvent.EventTypeMask = [
        .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
    ]

    private let tapInterval: TimeInterval = 0.45
    /// 按住超过这么久再松开，不算轻点。
    private let maxTapHold: TimeInterval = 0.5
    private let triggerMode: () -> ShortcutTriggerMode
    /// 此刻有没有鼠标键按着。拖东西途中碰一下修饰键（比如按 ⌥ 改成复制）是在用它，不算轻点。
    private let mouseButtonIsDown: () -> Bool
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var lastAccessibilityTrusted = false
    private var onMatch: (() -> Void)?

    private var lastCandidate: Candidate?
    private var lastTapDate: Date?
    private var tapCount = 0
    /// 修饰键按下期间是否按过其它普通键或同时按了多个修饰键；为真时松开该修饰键不算「单独轻点修饰键」。
    private var modifierChordInterrupted = false
    /// 按着的修饰键是什么时候按下的；没按着时为 nil。
    private var modifierPressedAt: TimeInterval?
    /// 普通键按下那一刻的修饰键。松手时哪个先抬起来因人而异，按下时的组合才是用户按的那个。
    private var heldKeyModifiers: [UInt16: NSEvent.ModifierFlags] = [:]

    private var recordingTapCount: Int?
    private var recordingCandidate: Candidate?
    private var recordingProgress: ((Int) -> Void)?
    private var recordingCompletion: ((AdvancedShortcut) -> Void)?
    private var recordingGeneration = 0

    init(triggerMode: @escaping () -> ShortcutTriggerMode = { AppSettings.shared.shortcutTrigger },
         mouseButtonIsDown: @escaping () -> Bool = { NSEvent.pressedMouseButtons != 0 }) {
        self.triggerMode = triggerMode
        self.mouseButtonIsDown = mouseButtonIsDown
    }

    var isListening: Bool { localMonitor != nil }
    var isRecording: Bool { recordingTapCount != nil }
    /// 开始或结束录制时调用。录制期间要停掉系统级热键，由注册它们的那一方来做。
    var onRecordingChanged: (() -> Void)?

    /// 只在增强模式或录制中监听，标准模式下 Wisp 不该收到全系统的按键。触发方式、录制状态或
    /// 辅助功能权限变了都调一次：刚拿到权限时要重新注册全局监听，增强快捷键不用重启就生效。
    func refreshGlobalMonitorIfNeeded() {
        guard recordingTapCount != nil || triggerMode() != .standard else {
            stopListening()
            return
        }
        let trusted = Permissions.hasAccessibility
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.eventMask) { [weak self] event in
                self?.handle(event)
                return event
            }
            installGlobalMonitor()
        } else if trusted && !lastAccessibilityTrusted {
            installGlobalMonitor()
        }
        lastAccessibilityTrusted = trusted
    }

    private func installGlobalMonitor() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: Self.eventMask) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handle(event)
            }
        }
    }

    private func stopListening() {
        [localMonitor, globalMonitor].compactMap { $0 }.forEach(NSEvent.removeMonitor)
        localMonitor = nil
        globalMonitor = nil
        // 没在听的时候看不到松手，半途的状态不能带到下一次。
        modifierChordInterrupted = false
        modifierPressedAt = nil
        heldKeyModifiers = [:]
        resetTapSequence()
    }

    func configure(onMatch: @escaping () -> Void) {
        self.onMatch = onMatch
        refreshGlobalMonitorIfNeeded()
    }

    func beginRecording(
        tapCount: Int,
        onProgress: @escaping (Int) -> Void,
        onComplete: @escaping (AdvancedShortcut) -> Void
    ) {
        cancelRecording()
        recordingTapCount = tapCount
        recordingProgress = onProgress
        recordingCompletion = onComplete
        recordingGeneration += 1
        resetTapSequence()
        refreshGlobalMonitorIfNeeded()
        onRecordingChanged?()
    }

    func cancelRecording() {
        let wasRecording = isRecording
        recordingTapCount = nil
        recordingCandidate = nil
        recordingProgress = nil
        recordingCompletion = nil
        recordingGeneration += 1
        resetTapSequence()
        refreshGlobalMonitorIfNeeded()
        if wasRecording { onRecordingChanged?() }
    }

    private func handle(_ event: NSEvent) {
        guard let candidate = candidate(for: event) else { return }

        if recordingTapCount != nil {
            handleRecording(candidate)
            return
        }

        guard
            let targetTapCount = triggerMode().tapCount,
            let configuredShortcut = AppSettings.shared.advancedShortcut,
            Candidate(configuredShortcut) == candidate
        else {
            resetTapSequence()
            return
        }

        let now = Date()
        if lastCandidate == candidate,
           let lastTapDate,
           now.timeIntervalSince(lastTapDate) <= tapInterval {
            tapCount += 1
        } else {
            tapCount = 1
        }
        lastCandidate = candidate
        lastTapDate = now

        if tapCount >= targetTapCount {
            resetTapSequence()
            onMatch?()
        }
    }

    private func handleRecording(_ candidate: Candidate) {
        guard let targetTapCount = recordingTapCount else { return }

        if recordingCandidate == candidate,
           let lastTapDate,
           Date().timeIntervalSince(lastTapDate) <= tapInterval {
            tapCount += 1
        } else {
            recordingCandidate = candidate
            tapCount = 1
        }
        lastCandidate = candidate
        lastTapDate = Date()
        recordingProgress?(tapCount)

        guard tapCount >= targetTapCount else {
            scheduleRecordingReset()
            return
        }

        let shortcut = AdvancedShortcut(
            keyCode: candidate.keyCode,
            kind: candidate.kind,
            modifiers: NSEvent.ModifierFlags(rawValue: candidate.modifiers)
        )
        let completion = recordingCompletion
        cancelRecording()
        completion?(shortcut)
    }

    private func scheduleRecordingReset() {
        recordingGeneration += 1
        let generation = recordingGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.recordingGeneration == generation else { return }
                self.recordingCandidate = nil
                self.lastCandidate = nil
                self.lastTapDate = nil
                self.tapCount = 0
                self.recordingProgress?(0)
            }
        }
    }

    private func resetTapSequence() {
        lastCandidate = nil
        lastTapDate = nil
        tapCount = 0
        recordingCandidate = nil
    }

    func candidate(for event: NSEvent) -> Candidate? {
        switch event.type {
        case .keyDown:
            if ShortcutKeyInfo.modifierFlag(for: event.keyCode) == nil {
                modifierChordInterrupted = true
                if !event.isARepeat {
                    heldKeyModifiers[event.keyCode] =
                        event.modifierFlags.intersection(ShortcutKeyInfo.keyChordModifiers)
                }
            }
            return nil

        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
            // ⌘点击、⇧点选、⌥滚轮是在用这个修饰键。惯性滚动是手指离开后系统补发的，不算。
            if modifierPressedAt != nil, event.type != .scrollWheel || event.momentumPhase.isEmpty {
                modifierChordInterrupted = true
            }
            return nil

        case .flagsChanged:
            guard let modifier = ShortcutKeyInfo.modifierFlag(for: event.keyCode) else { return nil }
            let activeChordModifiers = event.modifierFlags.intersection(ShortcutKeyInfo.keyChordModifiers)
            if event.modifierFlags.contains(modifier) {
                // 按下修饰键开始一次新的轻点：之前打的字不算打断（否则打完字后的第一下轻点
                // 会被吞掉）；此刻还按着别的修饰键（例如 ⌃+⌥）就不算单独修饰键轻点。
                if modifier != .capsLock {
                    modifierChordInterrupted = activeChordModifiers != modifier || mouseButtonIsDown()
                    modifierPressedAt = event.timestamp
                }
                return nil
            }
            // 松开修饰键：期间按过普通键（如 Shift+A、⌘C）、点过或滚过、正拖着东西、按得太久、
            // 或其它修饰键仍在按着，一律忽略。
            // Caps Lock 是开关：这里的「松开」其实是下一次按下，谈不上按住了多久。
            let heldTooLong = modifier != .capsLock
                && modifierPressedAt.map { event.timestamp - $0 > maxTapHold } == true
            let wasInterrupted = modifierChordInterrupted
            if activeChordModifiers.isEmpty {
                modifierChordInterrupted = false
                modifierPressedAt = nil
            }
            guard !wasInterrupted, !heldTooLong, activeChordModifiers.isEmpty else {
                resetTapSequence()
                return nil
            }
            return Candidate(AdvancedShortcut(keyCode: event.keyCode, kind: .modifier))

        case .keyUp:
            guard ShortcutKeyInfo.modifierFlag(for: event.keyCode) == nil else {
                return nil
            }
            let current = event.modifierFlags.intersection(ShortcutKeyInfo.keyChordModifiers)
            if !current.isEmpty {
                modifierChordInterrupted = true
            }
            let modifiers = heldKeyModifiers.removeValue(forKey: event.keyCode) ?? current
            return Candidate(AdvancedShortcut(keyCode: event.keyCode, kind: .key, modifiers: modifiers))

        default:
            return nil
        }
    }
}

@MainActor
final class AdvancedShortcutRecorderModel: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var progress = 0

    func begin(tapCount: Int, onComplete: @escaping (AdvancedShortcut) -> Void) {
        isRecording = true
        progress = 0
        AdvancedShortcutMonitor.shared.beginRecording(
            tapCount: tapCount,
            onProgress: { [weak self] progress in
                self?.progress = progress
            },
            onComplete: { [weak self] shortcut in
                self?.isRecording = false
                self?.progress = 0
                onComplete(shortcut)
            }
        )
    }

    func cancel() {
        AdvancedShortcutMonitor.shared.cancelRecording()
        isRecording = false
        progress = 0
    }
}
