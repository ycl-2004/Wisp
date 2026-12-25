import Foundation

/// 采集过程中的一条说明。是不是「要用户自己去动手」由采集方直接标出来，
/// 不能靠在界面上匹配文案关键词——那样每加一种语言都会悄悄失灵。
struct CaptureNote: Hashable {
    var text: String
    /// 权限没给、浏览器开关没开这类，用户不动手就一直读不到，界面要显眼提示。
    var needsUserAction: Bool = false

    static func info(_ text: String) -> CaptureNote { CaptureNote(text: text) }
    static func blocking(_ text: String) -> CaptureNote { CaptureNote(text: text, needsUserAction: true) }
}

/// 一次「按快捷键」采集到的屏幕上下文。截图只存在内存，不落盘。
struct ContextPacket: Identifiable {
    let id = UUID()

    var appName: String
    var bundleID: String?
    var windowTitle: String?

    var url: String?
    var pageTitle: String?
    /// 已按上限截断的页面正文。
    var pageText: String?
    /// 截断前的总字数，UI 用来显示「N 字 / 已截断」。
    var pageTextTotalChars: Int?
    var selectedText: String?
    /// 页面内 iframe 的 src。跨域 iframe 的正文读不到，只能靠截图。
    var iframeURLs: [String] = []

    /// JPEG 数据，仅内存。
    var screenshotJPEG: Data?
    var screenshotPixelSize: CGSize?
    /// 截图实际覆盖的范围。找不到窗口时会退回整屏，所以以这里为准，不看设置。
    var screenshotScope: CaptureScope = .window

    var capturedAt: Date = Date()
    /// 采集过程中的说明与失败原因，会显示在浮窗头部。
    var notes: [CaptureNote] = []
    /// 该应用被用户排除，本次不采集任何内容。
    var isExcluded: Bool = false

    var isTruncated: Bool {
        guard let total = pageTextTotalChars, let text = pageText else { return false }
        return Self.pageTextIsTruncated(text, totalChars: total)
    }

    /// 省略标记的固定开头（见 `ContextCapture.omissionMarker`）。放在本地化文案之外，
    /// 换语言、改译文都不影响靠它认出截断。
    static let omissionMarkerLead = "\n\n[…… "

    /// 正文是否按上限截断过。只比长度不够：原文只比上限多几十字时，插进去的省略标记
    /// 会让截断后的长度等于甚至超过原文。
    static func pageTextIsTruncated(_ text: String, totalChars: Int) -> Bool {
        totalChars != text.count || text.contains(omissionMarkerLead)
    }

    var hasPageText: Bool {
        !(pageText ?? "").isEmpty
    }

    var hasScreenshot: Bool {
        (screenshotJPEG?.isEmpty == false)
    }

    static func excluded(appName: String, bundleID: String?) -> ContextPacket {
        var p = ContextPacket(appName: appName, bundleID: bundleID)
        p.isExcluded = true
        p.notes = [.info(String(localized: "「\(appName)」在排除列表中，本次不读取截图与页面文字。"))]
        return p
    }

    /// 存入对话记录的文字快照（不含图片）。网址按 `ContextSnapshot.clippedURL` 截短再存。
    func snapshot() -> ContextSnapshot {
        ContextSnapshot(
            appName: appName,
            bundleID: bundleID,
            windowTitle: windowTitle,
            url: url.map(ContextSnapshot.clippedURL),
            pageTitle: pageTitle,
            pageText: pageText,
            pageTextTotalChars: pageTextTotalChars,
            selectedText: selectedText,
            iframeURLs: iframeURLs.map(ContextSnapshot.clippedURL),
            hadScreenshot: hasScreenshot,
            screenshotScope: screenshotScope,
            capturedAt: capturedAt
        )
    }
}

/// 页面提取脚本 `readJS` 的返回结构。
struct PageExtraction: Decodable {
    var title: String?
    var href: String?
    var text: String?
    var selection: String?
    var iframes: [String]?
    var error: String?
}
