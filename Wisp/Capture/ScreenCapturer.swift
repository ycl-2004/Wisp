import AppKit
import CoreGraphics
import ScreenCaptureKit
import UniformTypeIdentifiers

/// 用 ScreenCaptureKit 截取指定进程的前台窗口，或它所在的整块屏幕。
/// Wisp 自己的窗口一律不入镜：整屏时按应用挖一次，再按窗口编号补一次。
enum ScreenCapturer {

    struct Shot {
        var jpeg: Data
        var pixelSize: CGSize
        /// 焦点应用最前面那个窗口的标题。整屏截图也照填，告诉模型焦点在哪。
        var windowTitle: String?
        /// 这张图实际覆盖的范围。找不到窗口时会退回整屏，所以不一定等于设置里选的。
        var scope: CaptureScope
    }

    enum CaptureError: Error {
        case noPermission
        case noWindow
        case failed(String)
    }

    private static let permissionLock = NSLock()
    private nonisolated(unsafe) static var hasRequestedOnce = false

    static let jpegQuality: CGFloat = 0.8

    /// 输出图的长边上限（像素）。截图按每点一像素出图，超过上限才等比缩小。
    /// 整屏里装着好几个窗口，多给一些像素，代价是图更大、图片 token 更多。
    static func maxLongEdge(for scope: CaptureScope) -> CGFloat {
        switch scope {
        case .window: return 1600
        case .screen: return 2048
        }
    }

    /// 截取 pid 对应应用最前面的那个窗口；`scope` 为 `.screen` 时截那个窗口所在的整块屏幕。
    /// `titleHint` 是浏览器 AppleScript 返回的当前分页标题：多窗口、多配置文件时用它锁定同一个窗口，
    /// 否则截图和整页文字可能来自两个不同的窗口。
    /// `hiddenBundleIDs` 只在截整屏时生效：这些应用会从画面里挖掉。
    static func capture(pid: pid_t,
                        excludingWindowIDs: [CGWindowID],
                        titleHint: String? = nil,
                        scope: CaptureScope = .window,
                        hiddenBundleIDs: Set<String> = []) async -> Result<Shot, CaptureError> {
        if !Permissions.hasScreenRecording {
            // 第一次没权限时主动弹一次系统授权框；之后只能去系统设置里勾。
            let shouldRequest = permissionLock.withLock { () -> Bool in
                guard !hasRequestedOnce else { return false }
                hasRequestedOnce = true
                return true
            }
            if shouldRequest {
                _ = Permissions.requestScreenRecording()
            }
            guard Permissions.hasScreenRecording else { return .failure(.noPermission) }
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            return .failure(.failed(error.localizedDescription))
        }

        // SCShareableContent 返回的窗口按从前到后排列，第一个就是该应用最前面的窗口。
        let candidates = content.windows.filter { window in
            window.owningApplication?.processID == pid
                && window.windowLayer == 0
                && window.isOnScreen
                && window.frame.width > 120
                && window.frame.height > 120
                && !excludingWindowIDs.contains(window.windowID)
        }

        var target = candidates.first
        if let hint = titleHint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            // 浏览器窗口标题通常就是当前分页标题，可能再带上配置文件名后缀。
            if let matched = candidates.first(where: { window in
                guard let title = window.title, !title.isEmpty else { return false }
                return title == hint || title.hasPrefix(hint) || title.contains(hint)
            }) {
                target = matched
            }
        }

        let filter: SCContentFilter
        let sourceSize: CGSize
        let shotScope: CaptureScope

        let availableDisplays: [SCDisplay] = {
            guard let virtualID = PresentationDisplay.activeVirtualDisplayID else { return content.displays }
            let physical = content.displays.filter { $0.displayID != virtualID }
            return physical.isEmpty ? content.displays : physical
        }()

        if scope == .window, let target {
            filter = SCContentFilter(desktopIndependentWindow: target)
            sourceSize = target.frame.size
            shotScope = .window
        } else if let index = displayIndex(for: target?.frame,
                                           cursor: CGEvent(source: nil)?.location,
                                           displays: availableDisplays.map(\.frame)) {
            // 选了整屏，或者找不到窗口只能退回整屏。两种情况都要把不该入镜的挖掉。
            // 这个过滤只作用于 Wisp 自己这次截图，不影响浏览器或其他录屏进程的捕获流。
            let display = availableDisplays[index]
            filter = await displayFilter(display, content: content, excludingWindowIDs: excludingWindowIDs,
                                         hiddenBundleIDs: hiddenBundleIDs)
            sourceSize = CGSize(width: display.width, height: display.height)
            shotScope = .screen
        } else {
            return .failure(.noWindow)
        }

        let scale = min(1.0, maxLongEdge(for: shotScope) / max(sourceSize.width, sourceSize.height))
        let config = SCStreamConfiguration()
        config.width = max(1, Int((sourceSize.width * scale).rounded()))
        config.height = max(1, Int((sourceSize.height * scale).rounded()))
        config.showsCursor = false
        config.captureResolution = .best
        config.scalesToFit = true

        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            guard let jpeg = encodeJPEG(image) else {
                return .failure(.failed(String(localized: "JPEG 编码失败")))
            }
            return .success(Shot(jpeg: jpeg,
                                 pixelSize: CGSize(width: image.width, height: image.height),
                                 windowTitle: target?.title,
                                 scope: shotScope))
        } catch {
            return .failure(.failed(error.localizedDescription))
        }
    }

    /// 整屏的过滤按应用挖，不按查到的窗口挖：查询和出图之间，这些应用新弹出的窗口也进不了画面。
    private static func displayFilter(_ display: SCDisplay, content: SCShareableContent,
                                      excludingWindowIDs: [CGWindowID],
                                      hiddenBundleIDs: Set<String>) async -> SCContentFilter {
        // 只查屏上窗口的清单里可能没有此刻一个窗口都没开的应用，另查一份全的；查不到就用手上这份。
        let everything = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let ownBundleID = Bundle.main.bundleIdentifier
        let apps = (everything ?? content).applications.filter {
            isCutOut(bundleID: $0.bundleIdentifier, ownBundleID: ownBundleID, hidden: hiddenBundleIDs)
        }
        let cutPIDs = Set(apps.map(\.processID))
        let windows = content.windows.filter { window in
            isExceptionWindow(ownerPID: window.owningApplication?.processID, cutPIDs: cutPIDs,
                              mustCut: excludingWindowIDs.contains(window.windowID)
                                  || isCutOut(bundleID: window.owningApplication?.bundleIdentifier,
                                              ownBundleID: ownBundleID, hidden: hiddenBundleIDs))
        }
        return SCContentFilter(display: display, excludingApplications: apps, exceptingWindows: windows)
    }

    /// 整屏画面（整屏截图和演示屏）里要不要挖掉这个应用：Wisp 自己，和调用方给的名单。
    static func isCutOut(bundleID: String?, ownBundleID: String?, hidden: Set<String>) -> Bool {
        guard let bundleID else { return false }
        return bundleID == ownBundleID || hidden.contains(bundleID)
    }

    /// 按应用挖掉之后还要单独挖哪些窗口。SCK 的「例外窗口」在这种过滤里是反着算的：
    /// 属于已挖掉应用的会被放回画面，其余的才从画面里拿掉。
    static func isExceptionWindow(ownerPID: pid_t?, cutPIDs: Set<pid_t>, mustCut: Bool) -> Bool {
        if let ownerPID, cutPIDs.contains(ownerPID) { return false }
        return mustCut
    }

    /// 截整屏时截哪一块：焦点窗口占得最多的那块；没有窗口就看指针在哪块；都不行用第一块。
    /// 参数全是 CG 全局坐标（左上角为原点），`SCWindow.frame` 和 `SCDisplay.frame` 用的都是这一套。
    static func displayIndex(for windowFrame: CGRect?, cursor: CGPoint?, displays: [CGRect]) -> Int? {
        guard !displays.isEmpty else { return nil }
        if let windowFrame {
            let areas = displays.map { display -> CGFloat in
                let overlap = display.intersection(windowFrame)
                return overlap.isNull ? 0 : overlap.width * overlap.height
            }
            if let best = areas.indices.max(by: { areas[$0] < areas[$1] }), areas[best] > 0 {
                return best
            }
        }
        if let cursor, let index = displays.firstIndex(where: { $0.contains(cursor) }) {
            return index
        }
        return 0
    }

    static func encodeJPEG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: jpegQuality]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// 用于「测试连接」的一张 64×64 纯色小图。
    static func tinyTestJPEG() -> Data? {
        let size = 64
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        guard let image = ctx.makeImage() else { return nil }
        return encodeJPEG(image)
    }

    private static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "gif", "bmp",
    ]
    private static let maxAttachedImageFileBytes = 20 * 1024 * 1024
    private static let maxAttachedImages = 4

    /// Extracts existing local image file paths pasted or dropped as standalone lines in user input
    /// (for example, screenshot paths dragged in from MacShot or Finder).
    static func extractLocalImagePaths(from text: String, fileManager: FileManager = .default) -> [String] {
        var paths: [String] = []
        var seen = Set<String>()
        for rawLine in text.components(separatedBy: .newlines) {
            guard paths.count < maxAttachedImages else { break }
            guard let path = normalizedLocalImagePath(rawLine),
                  !seen.contains(path),
                  fileManager.isReadableFile(atPath: path) else { continue }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else { continue }
            seen.insert(path)
            paths.append(path)
        }
        return paths
    }

    /// Reads and downscales local image files referenced in a manual user message so the model
    /// receives actual image bytes rather than only a filesystem path.
    static func loadReferencedImages(in text: String) -> [Data] {
        extractLocalImagePaths(from: text).compactMap { loadImageJPEG(atPath: $0) }
    }

    static func loadImageJPEG(atPath path: String, maxLongEdge: CGFloat = 2048) -> Data? {
        let url = URL(fileURLWithPath: path)
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
              size > 0, size <= maxAttachedImageFileBytes,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxLongEdge),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return encodeJPEG(image)
    }

    private static func normalizedLocalImagePath(_ rawLine: String) -> String? {
        var candidate = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return nil }
        if (candidate.hasPrefix("\"") && candidate.hasSuffix("\""))
            || (candidate.hasPrefix("'") && candidate.hasSuffix("'")) {
            candidate = String(candidate.dropFirst().dropLast())
        }
        let path: String
        if candidate.hasPrefix("file://"), let url = URL(string: candidate), url.isFileURL {
            path = url.path
        } else if candidate.hasPrefix("/") {
            path = candidate
        } else {
            return nil
        }
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        guard supportedImageExtensions.contains(ext) else { return nil }
        return path
    }
}
