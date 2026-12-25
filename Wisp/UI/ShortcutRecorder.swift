import KeyboardShortcuts
import SwiftUI

extension KeyboardShortcuts.Recorder {
    /// 不让 Wisp 的两个快捷键录成同一组键：全局热键按名字各自登记，同一组键会让两件事一起发生。
    /// 系统和菜单的冲突由库自己查，这里只补 Wisp 自己的。
    func rejectingKeysWispUses(except name: KeyboardShortcuts.Name) -> Self {
        shortcutValidation { shortcut in
            // 录制控件在主线程上收按键。
            let taken = MainActor.assumeIsolated {
                KeyboardShortcuts.Name.inUse.contains {
                    $0 != name && KeyboardShortcuts.getShortcut(for: $0) == shortcut
                }
            }
            return taken
                ? .disallow(reason: String(localized: "这组键已经分给了 Wisp 的另一个快捷键，换一组再录。"))
                : .allow
        }
    }
}
