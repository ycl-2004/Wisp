import Foundation

/// 组装发给模型的 messages。全部规则确定性，不用模型做总结。
enum PromptBuilder {

    /// 最近几轮保留完整上下文块，更早的折叠成一行。
    static let fullContextTurns = 2

    // MARK: - 分隔标记与页面来源的内容

    static var contextOpenTag: String { String(localized: "<屏幕上下文>") }
    static var contextCloseTag: String { String(localized: "</屏幕上下文>") }
    /// 围住整页正文。
    static var pageTextOpenTag: String { String(localized: "<整页正文>") }
    static var pageTextCloseTag: String { String(localized: "</整页正文>") }
    /// 摊平给 CLI 时用来分清哪段话是谁说的。每一段都以其中一个开头；页面内容里写不出这些标签
    /// （见 `neutralizingBoundaries`），所以也冒充不了任何一段。
    static var systemLabel: String { String(localized: "【系统指示】\n") }
    static var userLabel: String { String(localized: "【用户】\n") }
    static var answerLabel: String { String(localized: "【上一轮你的回答】\n") }

    /// 页面来源的文字（标题、网址、选中文字、正文）进提示词前都过这一道：和分隔标记同形的
    /// 写法换成不会被当成边界的样子，免得网页闭合上下文块、替用户说话。
    /// 边界只认这几个标记，所以正文里的其他写法（包括单独成行的 `---`）原样保留。
    static func neutralizingBoundaries(_ text: String) -> String {
        var result = text
        for marker in [contextOpenTag, contextCloseTag, pageTextOpenTag, pageTextCloseTag,
                       systemLabel, userLabel, answerLabel] {
            let name = marker.trimmingCharacters(in: .newlines)
            // 尖括号标记不分大小写；方括号的要一字不差，免得改坏配置文件里的 [user] 这类写法。
            result = result.replacingOccurrences(of: name, with: String(name.map { lookalikes[$0] ?? $0 }),
                                                 options: name.hasPrefix("<") ? .caseInsensitive : [])
        }
        return result
    }

    private static let lookalikes: [Character: Character] = [
        "<": "‹", ">": "›", "【": "〔", "】": "〕", "[": "(", "]": ")",
    ]

    /// 新存的快照里网址已经截短过；这里再过一遍是为了以前存下的长网址。
    private static func promptURL(_ url: String) -> String {
        neutralizingBoundaries(ContextSnapshot.clippedURL(url))
    }

    /// 一行摘要里同样有页面给的标题和网址。
    private static func summary(_ context: ContextSnapshot) -> String {
        var context = context
        context.url = context.url.map(promptURL)
        return neutralizingBoundaries(context.summaryLine)
    }

    /// 跟着界面语言走：英文用户不该收到一段中文提示词，
    /// 尤其是第 4 条的默认语言会直接影响模型用哪种语言回答。
    static var systemPrompt: String {
        String(localized: """
        你是一个 macOS 桌面助手。用户会按快捷键唤起你，并附上他当前屏幕的上下文。

        上下文可能包含：当前应用名与窗口标题、当前网页的网址与标题、整页正文文字、用户选中的文字，以及一张截图（当前窗口，或整个屏幕）。

        要求：
        1. 优先根据提供的上下文回答，不要凭空猜测页面上没有的内容。
        2. 页面正文可能被截断、可能没采集到文末，也可能有跨域嵌入框架读不到。上下文里会写明正文是「完整」还是残缺以及残缺的原因，以那个标注为准，不要自己假设读到的就是全文。
        3. 如果答案所需的信息不在给到的正文里，直接说明这一点，并指出正文断在哪一句、可以看截图的哪一部分，或需要用户滚动到哪里。
        4. 截图只有当前可视区域，正文也可能不完整或过时。两者冲突时说明差异，不要自行假定哪一份正确。
        5. 用用户提问所使用的语言回答，默认简体中文。
        6. 回答简洁直接，先给结论。
        """)
    }

    /// - Parameters:
    ///   - messages: 当前对话的全部消息，最后一条应为本轮用户消息。
    ///   - liveScreenshot: 本轮要发送的截图；nil 表示不发图。
    ///   - attachedImages: 用户主动附带或拖入的本地图片（JPEG）。
    ///   - excludedBundleIDs: 现在排除的应用。排除之前从它们那里采到的上下文留在对话里，
    ///     但不再随后面的提问发出去。
    static func build(messages: [Message], liveScreenshot: Data?, attachedImages: [Data] = [],
                      mode: ResponseMode = .quick, skippedPageCapture: Bool = false,
                      excludedBundleIDs: Set<String> = []) -> [[String: Any]] {
        let instructions = [systemPrompt, ResponsePolicy.evidenceInstructions, mode.prompt,
                            skippedPageCapture ? ResponsePolicy.skippedContextNotice : ""]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        var payload: [[String: Any]] = [["role": "system", "content": instructions]]

        let userIndexes = messages.enumerated()
            .filter { $0.element.role == .user }
            .map { $0.offset }
        let fullContextIndexes = Set(userIndexes.suffix(fullContextTurns))
        let lastIndex = messages.indices.last

        for (index, message) in messages.enumerated() {
            switch message.role {
            case .assistant:
                let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                payload.append(["role": "assistant", "content": text])

            case .user:
                var blocks: [[String: Any]] = []

                if let context = message.context,
                   context.bundleID.map(excludedBundleIDs.contains) != true {
                    let full = mode != .quick && fullContextIndexes.contains(index)
                    let text = mode == .quick ? quickLine(context) : contextBlock(context, full: full)
                    blocks.append(["type": "text", "text": text])
                }

                if index == lastIndex {
                    if let jpeg = liveScreenshot, !jpeg.isEmpty {
                        let base64 = jpeg.base64EncodedString()
                        blocks.append([
                            "type": "image_url",
                            "image_url": ["url": "data:image/jpeg;base64,\(base64)"],
                        ])
                    }
                    for jpeg in attachedImages where !jpeg.isEmpty {
                        let base64 = jpeg.base64EncodedString()
                        blocks.append([
                            "type": "image_url",
                            "image_url": ["url": "data:image/jpeg;base64,\(base64)"],
                        ])
                    }
                }

                blocks.append(["type": "text", "text": message.text])
                payload.append(["role": "user", "content": blocks])
            }
        }

        return payload
    }

    /// 快速模式每轮只带一行上下文。整屏截图要点明，不然模型会把整张图都当成焦点应用。
    static func quickLine(_ context: ContextSnapshot) -> String {
        guard context.hadScreenshot, context.screenshotScope == .screen else { return "[\(summary(context))]" }
        return String(localized: "[整屏截图，焦点：\(summary(context))]")
    }

    static func contextBlock(_ context: ContextSnapshot, full: Bool) -> String {
        guard full else {
            var line = String(localized: "[较早一轮的屏幕上下文，已折叠] \(summary(context))")
            if let total = context.pageTextTotalChars, total > 0 {
                line += String(localized: "（当时读到正文 \(total) 字，此处不再重复）")
            }
            return line
        }

        var lines: [String] = [contextOpenTag]
        lines.append(String(localized: "应用：\(context.appName)"))
        if let title = context.windowTitle, !title.isEmpty {
            lines.append(String(localized: "窗口标题：\(neutralizingBoundaries(title))"))
        }
        if let url = context.url, !url.isEmpty { lines.append(String(localized: "网址：\(promptURL(url))")) }
        if let pageTitle = context.pageTitle, !pageTitle.isEmpty {
            lines.append(String(localized: "页面标题：\(neutralizingBoundaries(pageTitle))"))
        }
        lines.append(String(localized: "截取时间：\(Self.timeFormatter.string(from: context.capturedAt))"))
        lines.append(String(localized: "截图：\(screenshotDescription(context))"))

        if !context.iframeURLs.isEmpty {
            lines.append(String(localized: "读不到内容的嵌入框架（\(context.iframeURLs.count) 个）："))
            for url in context.iframeURLs.prefix(8) { lines.append("  - \(promptURL(url))") }
        }

        if let selection = context.selectedText, !selection.isEmpty {
            lines.append(String(localized: "用户选中的文字："))
            lines.append(neutralizingBoundaries(selection))
        }

        if let text = context.pageText, !text.isEmpty {
            let total = context.pageTextTotalChars ?? text.count
            // 「按上限截断」和「本来就没读全」是两种不同的残缺，必须分开讲清楚，
            // 否则模型会把读到哪算到哪，当成整篇来回答。
            var flags: [String] = []
            if ContextPacket.pageTextIsTruncated(text, totalChars: total) {
                flags.append(String(localized: "已按长度上限截断，原文共 \(total) 字，中间省略部分见正文里的省略标记"))
            }
            if context.pageTextIsPartial {
                flags.append(String(localized: "这一页是虚拟滚动，正文没有采集到文末，后面还有未知数量的内容没读到"))
            }
            let suffix = flags.isEmpty
                ? String(localized: "，完整")
                : "，" + flags.joined(separator: "；")
            lines.append(String(localized: "整页正文（\(text.count) 字\(suffix)）："))
            lines.append(pageTextOpenTag)
            lines.append(neutralizingBoundaries(text))
            lines.append(pageTextCloseTag)
            if context.pageTextIsPartial {
                lines.append(String(localized: "注意：上面的正文不是全文。回答前先判断所需信息是否在其中；不在就直说没读到，不要用「后面还有内容」搪塞，而要指出正文断在哪一句、让用户滚动到该位置再问一次。"))
            }
        } else {
            lines.append(String(localized: "整页正文：未取到，只能依赖截图。"))
        }

        lines.append(contextCloseTag)
        return lines.joined(separator: "\n")
    }

    private static func screenshotDescription(_ context: ContextSnapshot) -> String {
        guard context.hadScreenshot else { return String(localized: "无") }
        switch context.screenshotScope {
        case .window:
            return String(localized: "有，只覆盖当前可视区域")
        case .screen:
            return String(localized: "有，覆盖整个屏幕的可视区域；「\(context.appName)」是焦点应用，其他可见窗口也在图里")
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()
}
