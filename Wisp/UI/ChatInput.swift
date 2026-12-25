import AppKit
import SwiftUI

/// 聊天输入框。SwiftUI 的 TextField 在垂直模式下会把 Return 当换行，拿不到「回车即发送」，
/// 所以这里直接包一层 NSTextView，自己接管按键：
/// Return 发送，Shift+Return 或 Option+Return 换行，Esc 收起面板。
/// 占位符由同一个 NSTextView 画，和插入点用的是同一套内边距，不会错位。
struct ChatInput: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var isEnabled: Bool
    var onSubmit: () -> Void
    var onEscape: () -> Void
    @Binding var focusRequest: Int
    @Binding var measuredHeight: CGFloat

    static let minHeight: CGFloat = 18
    static let defaultHeight: CGFloat = minHeight + 2
    static let maxLines = 6

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = PlaceholderTextView()
        textView.delegate = context.coordinator
        textView.placeholder = placeholder
        textView.font = .systemFont(ofSize: 13)
        textView.textContainerInset = NSSize(width: 2, height: 1)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.drawsBackground = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.onSubmit = onSubmit
        textView.onEscape = onEscape

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.verticalScrollElasticity = .none
        context.coordinator.textView = textView
        context.coordinator.scrollView = scrollView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? PlaceholderTextView else { return }
        context.coordinator.parent = self
        textView.onSubmit = onSubmit
        textView.onEscape = onEscape
        textView.placeholder = placeholder
        textView.isEditable = isEnabled
        textView.isSelectable = isEnabled

        // 输入法组字中的字母只在输入框里，还没进 `text`。组字时面板重绘（比如回答正在流式输出）
        // 不能拿旧文字盖掉它；`text` 本身变了（发送后清空、填入草稿）才照写。
        let composing = textView.hasMarkedText() && text == context.coordinator.lastText
        if textView.string != text, !composing {
            textView.string = text
            textView.needsDisplay = true
        }
        context.coordinator.lastText = text
        context.coordinator.scheduleMeasurement()
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
            }
        }
    }

    /// 让 SwiftUI 知道该给多高：跟着内容长，最多 maxLines 行。
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let textView = nsView.documentView as? PlaceholderTextView else { return nil }
        let width = proposal.width ?? nsView.bounds.width
        return CGSize(width: width, height: Self.measuredHeight(for: textView, width: width))
    }

    private static func measuredHeight(for textView: PlaceholderTextView, width: CGFloat) -> CGFloat {
        // 回答流式输出时面板每秒重排二十多次，每次都会问一遍高度。字和宽度都没变就
        // 直接给上次的结果，不重排输入框，也不让它跟着重画。
        let string = textView.string
        if let last = textView.lastMeasurement, last.width == width, last.string == string {
            return last.height
        }
        let height = computeHeight(for: textView, width: width)
        textView.lastMeasurement = (string, width, height)
        return height
    }

    private static func computeHeight(for textView: PlaceholderTextView, width: CGFloat) -> CGFloat {
        guard let layoutManager = textView.layoutManager,
              let container = textView.textContainer else { return defaultHeight }

        let contentWidth = max(1, width - textView.textContainerInset.width * 2)
        container.widthTracksTextView = false
        container.containerSize = NSSize(width: contentWidth, height: .greatestFiniteMagnitude)

        // NSTextView can keep the old usedRect after a newline is removed. Rebuild the
        // current layout before reading it, and account for explicit blank lines too.
        let range = NSRange(location: 0, length: textView.textStorage?.length ?? 0)
        layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        layoutManager.ensureLayout(for: container)

        let lineHeight = layoutManager.defaultLineHeight(for: textView.font ?? .systemFont(ofSize: 13))
        let usedHeight = layoutManager.usedRect(for: container).height
        let explicitLineCount = max(1, textView.string.reduce(into: 1) { count, character in
            if character == "\n" { count += 1 }
        })
        let contentHeight = max(usedHeight, lineHeight * CGFloat(explicitLineCount))
        let maxHeight = lineHeight * CGFloat(Self.maxLines)
        return ceil(min(max(contentHeight, Self.minHeight), maxHeight)
                    + textView.textContainerInset.height * 2)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatInput
        weak var textView: PlaceholderTextView?
        weak var scrollView: NSScrollView?
        var lastFocusRequest = -1
        /// 上一次两边对上的文字。
        var lastText = ""

        init(_ parent: ChatInput) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            lastText = textView.string
            parent.text = textView.string
            textView.needsDisplay = true
            scheduleMeasurement()
        }

        func scheduleMeasurement() {
            guard let textView else { return }
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView else { return }
                let width = max(textView.bounds.width, self.scrollView?.bounds.width ?? 0)
                guard width > 0 else { return }
                let height = ChatInput.measuredHeight(for: textView, width: width)
                guard abs(self.parent.measuredHeight - height) > 0.5 else { return }
                self.parent.measuredHeight = height
            }
        }
    }
}

/// 自己画占位符，并接管 Return / Esc。
final class PlaceholderTextView: NSTextView {
    var placeholder: String = ""
    /// 上一次量高度时的字、宽度和结果，见 `ChatInput.measuredHeight`。
    var lastMeasurement: (string: String, width: CGFloat, height: CGFloat)?
    var onSubmit: () -> Void = {}
    var onEscape: () -> Void = {}

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let font = font ?? NSFont.systemFont(ofSize: 13)
        // 面板窄的时候（英文尤其长）占位符要截断，不能画出输入框外面。
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.tertiaryLabelColor,
            .paragraphStyle: paragraph,
        ]
        // 和正文用同一套内边距，占位符和插入点才对得齐。
        let inset = textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0)
        let rect = NSRect(x: inset, y: textContainerInset.height,
                          width: max(0, bounds.width - inset * 2),
                          height: ceil(font.ascender - font.descender + font.leading))
        NSString(string: placeholder).draw(in: rect, withAttributes: attributes)
    }

    override func resetCursorRects() {
        discardCursorRects()
        addCursorRect(visibleRect, cursor: .arrow)
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        NSCursor.arrow.set()
    }

    override func doCommand(by selector: Selector) {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            let modifiers = NSApp.currentEvent?.modifierFlags ?? []
            // Shift+Return / Option+Return 换行，单独 Return 发送。
            if modifiers.contains(.shift) || modifiers.contains(.option) {
                insertNewlineIgnoringFieldEditor(nil)
            } else {
                onSubmit()
            }
            return
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            onEscape()
            return
        }
        super.doCommand(by: selector)
    }
}
