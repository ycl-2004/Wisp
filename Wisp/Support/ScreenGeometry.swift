import AppKit

/// 刘海与屏幕几何。没有刘海的机器（或外接显示器）退回居中胶囊。
enum ScreenGeometry {

    struct Notch {
        var screen: NSScreen
        /// 刘海本身的矩形，屏幕坐标。没有刘海时为 nil。
        var rect: CGRect?
        var hasNotch: Bool { rect != nil }
        var width: CGFloat { rect?.width ?? 0 }
        var height: CGFloat { rect?.height ?? screen.frame.maxY - screen.visibleFrame.maxY }
    }

    /// 鼠标所在的屏幕，找不到就用主屏。演示屏整块盖着黑色输出层，落在上面的窗口看不见，所以不算。
    static var activeScreen: NSScreen? {
        let screens = NSScreen.screens
        return activeDisplayIndex(mouse: NSEvent.mouseLocation,
                                  displays: screens.map { (displayID(of: $0), $0.frame) },
                                  mainID: NSScreen.main.map(displayID(of:)),
                                  hiddenID: PresentationDisplay.activeVirtualDisplayID)
            .map { screens[$0] }
    }

    /// `activeScreen` 的判定：指针所在的，其次系统主屏，再次第一块；`hiddenID` 一概不选。
    static func activeDisplayIndex(mouse: CGPoint, displays: [(id: CGDirectDisplayID, frame: CGRect)],
                                   mainID: CGDirectDisplayID?, hiddenID: CGDirectDisplayID?) -> Int? {
        let usable = displays.indices.filter { displays[$0].id != hiddenID }
        return usable.first { displays[$0].frame.contains(mouse) }
            ?? usable.first { displays[$0].id == mainID }
            ?? usable.first
    }

    /// 能放 Wisp 窗口的屏幕：不含演示屏。
    static var usableScreens: [NSScreen] {
        NSScreen.screens.filter { displayID(of: $0) != PresentationDisplay.activeVirtualDisplayID }
    }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            ?? kCGNullDirectDisplay
    }

    static func notch(on screen: NSScreen) -> Notch {
        guard screen.safeAreaInsets.top > 0,
              let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea,
              right.minX > left.maxX else {
            return Notch(screen: screen, rect: nil)
        }
        let rect = CGRect(x: left.maxX,
                          y: screen.frame.maxY - screen.safeAreaInsets.top,
                          width: right.minX - left.maxX,
                          height: screen.safeAreaInsets.top)
        return Notch(screen: screen, rect: rect)
    }

    enum IslandPosition: String {
        case bottom
        case notch
    }

    /// 灵动岛窗口应该放的位置。
    /// - bottom：底部居中，压在 Dock 上方一点，Vida 用的就是这种。
    /// - notch：贴住屏幕最上沿，横向以刘海为中心。
    static func islandFrame(width: CGFloat,
                            height: CGFloat,
                            on screen: NSScreen,
                            position: IslandPosition) -> NSRect {
        switch position {
        case .bottom:
            let x = screen.frame.midX - width / 2
            let y = screen.visibleFrame.minY + 12
            return NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height)

        case .notch:
            let info = notch(on: screen)
            let x = (info.rect?.midX ?? screen.frame.midX) - width / 2
            let y = info.hasNotch
                ? screen.frame.maxY - height
                : screen.visibleFrame.maxY - height - 6
            return NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
        }
    }

    /// Restore the bottom-left anchor on its own display. An unplugged display falls back to
    /// the default position on the active display.
    static func panelFrame(size: NSSize, savedOrigin: NSPoint?,
                           displays: [(frame: NSRect, visibleFrame: NSRect)], fallback: NSRect) -> NSRect {
        if let savedOrigin, let display = displays.first(where: { $0.frame.contains(savedOrigin) }) {
            return clamp(NSRect(origin: savedOrigin, size: size), within: display.visibleFrame)
        }
        let origin = NSPoint(x: (fallback.midX - size.width / 2).rounded(), y: (fallback.minY + 16).rounded())
        return clamp(NSRect(origin: origin, size: size), within: fallback)
    }

    /// 把窗口夹回屏幕可见区域内，别让向上展开时顶出屏幕。
    static func clamp(_ frame: NSRect, on screen: NSScreen) -> NSRect {
        clamp(frame, within: screen.visibleFrame)
    }

    private static func clamp(_ frame: NSRect, within visible: NSRect) -> NSRect {
        var result = frame
        result.size.height = min(result.height, visible.height - 8)
        result.size.width = min(result.width, visible.width - 8)
        if result.maxY > visible.maxY { result.origin.y = visible.maxY - result.height }
        if result.minY < visible.minY { result.origin.y = visible.minY }
        if result.maxX > visible.maxX { result.origin.x = visible.maxX - result.width }
        if result.minX < visible.minX { result.origin.x = visible.minX }
        return result
    }
}
