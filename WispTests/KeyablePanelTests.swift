import AppKit
import SwiftUI
import XCTest
@testable import Wisp

/// The main panel and the recording-notes panel are borderless, and AppKit
/// will not make a borderless window key — its text fields then take no
/// typing. Both panels are KeyablePanel for that reason.
@MainActor
final class KeyablePanelTests: XCTestCase {
    private let frame = NSRect(x: 0, y: 0, width: 320, height: 200)

    func testABorderlessPanelCannotTakeTypingWithoutKeyablePanel() {
        let plain = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        XCTAssertFalse(plain.canBecomeKey, "the reason KeyablePanel exists")

        let keyable = KeyablePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: true)
        XCTAssertTrue(keyable.canBecomeKey)
        XCTAssertFalse(keyable.canBecomeMain)
    }

    func testEscapeRunsThePanelsOwnCancel() {
        let panel = KeyablePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: true)
        var cancelled = 0
        panel.onCancel = { cancelled += 1 }
        panel.cancelOperation(nil)
        XCTAssertEqual(cancelled, 1)
    }

    /// 回答流式输出时面板不断重绘。输入法组字中的字母还不在模型里，重绘不能拿模型的旧文字盖掉它；
    /// 程序自己改输入框（发送后清空）照常生效。
    func testRedrawingLeavesInputMethodCompositionAlone() throws {
        let draft = ComposerDraft()
        let host = NSHostingView(rootView: ComposerHarness(draft: draft))
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.isReleasedWhenClosed = false
        defer { window.close() }
        func settle() {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        func textView(in view: NSView) -> PlaceholderTextView? {
            view as? PlaceholderTextView ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
        }
        draft.text = "abc "
        settle()
        let input = try XCTUnwrap(textView(in: host))
        input.setSelectedRange(NSRange(location: 4, length: 0))
        input.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))

        draft.redraws += 1
        settle()
        XCTAssertTrue(input.hasMarkedText())
        XCTAssertEqual(input.string, "abc zhong")

        draft.text = ""
        settle()
        XCTAssertEqual(input.string, "")
    }
}

private final class ComposerDraft: ObservableObject {
    @Published var text = ""
    @Published var redraws = 0
}

private struct ComposerHarness: View {
    @ObservedObject var draft: ComposerDraft

    var body: some View {
        ChatInput(text: $draft.text, placeholder: "\(draft.redraws)", isEnabled: true, onSubmit: {}, onEscape: {},
                  focusRequest: .constant(0), measuredHeight: .constant(ChatInput.defaultHeight))
    }
}
