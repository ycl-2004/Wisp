import KeyboardShortcuts
import SwiftUI

/// 不让 Wisp 的两个快捷键录成同一组键：全局热键按名字各自登记，同一组键会让两件事一起发生。
/// 系统和菜单的冲突由库自己查，这里只补 Wisp 自己的。
enum ShortcutConflict {
    static var message: String { String(localized: "这组键已经分给了 Wisp 的另一个快捷键，换一组再录。") }

    /// 录 `name` 时，这组键是不是已经分给了 Wisp 的另一个快捷键。标准和增强两种唤起键算同一个
    /// 快捷键（不会同时生效），所以录唤起键时不拿另一种写法来比。
    @MainActor
    static func isTaken(_ shortcut: KeyboardShortcuts.Shortcut, recording name: KeyboardShortcuts.Name) -> Bool {
        let settings = AppSettings.shared
        let enhancedSummon = name == .toggleAssistant || settings.shortcutTrigger == .standard
            ? nil : settings.advancedShortcut
        return isTaken(shortcut,
                       others: KeyboardShortcuts.Name.inUse.filter { $0 != name }
                           .compactMap { KeyboardShortcuts.getShortcut(for: $0) },
                       enhancedSummon: enhancedSummon)
    }

    static func isTaken(_ shortcut: KeyboardShortcuts.Shortcut,
                        others: [KeyboardShortcuts.Shortcut],
                        enhancedSummon: AdvancedShortcut?) -> Bool {
        others.contains(shortcut) || enhancedSummon?.standardEquivalent == shortcut
    }
}

extension AdvancedShortcut {
    /// 同一组键写成标准快捷键的样子。单独轻点的修饰键和带 Fn 的组合，系统级热键表达不了，没有对应写法。
    var standardEquivalent: KeyboardShortcuts.Shortcut? {
        guard kind == .key else { return nil }
        var modifiers = eventModifiers
        // F 键、方向键这类键的事件自带 Fn 标志，不是人按的；标准快捷键存的时候不带它。
        if ShortcutKeyInfo.keysCarryingFunctionFlag.contains(Int(keyCode)) { modifiers.remove(.function) }
        guard !modifiers.contains(.function) else { return nil }
        return KeyboardShortcuts.Shortcut(KeyboardShortcuts.Key(rawValue: Int(keyCode)), modifiers: modifiers)
    }
}

extension KeyboardShortcuts.Recorder {
    func rejectingKeysWispUses(except name: KeyboardShortcuts.Name) -> Self {
        shortcutValidation { shortcut in
            // 录制控件在主线程上收按键。
            MainActor.assumeIsolated { ShortcutConflict.isTaken(shortcut, recording: name) }
                ? .disallow(reason: ShortcutConflict.message)
                : .allow
        }
    }
}
