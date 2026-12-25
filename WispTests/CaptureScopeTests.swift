import XCTest
@testable import Wisp

final class CaptureScopeTests: XCTestCase {
    func testWholeScreenFollowsTheFocusedWindowThenThePointer() {
        let builtIn = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let external = CGRect(x: 1512, y: -200, width: 2560, height: 1440)
        let displays = [builtIn, external]
        // A window straddling both displays belongs to the one holding most of it.
        let straddling = CGRect(x: 1400, y: 0, width: 800, height: 600)
        XCTAssertEqual(ScreenCapturer.displayIndex(for: straddling, cursor: nil, displays: displays), 1)
        let onBuiltIn = CGRect(x: 100, y: 100, width: 800, height: 600)
        XCTAssertEqual(ScreenCapturer.displayIndex(for: onBuiltIn, cursor: CGPoint(x: 2000, y: 100),
                                                   displays: displays), 0)
        // No window: use the display under the pointer, not merely the first one.
        XCTAssertEqual(ScreenCapturer.displayIndex(for: nil, cursor: CGPoint(x: 2000, y: 100), displays: displays), 1)
        let offscreen = CGRect(x: -5000, y: -5000, width: 10, height: 10)
        XCTAssertEqual(ScreenCapturer.displayIndex(for: offscreen, cursor: CGPoint(x: 2000, y: 100),
                                                   displays: displays), 1)
        XCTAssertEqual(ScreenCapturer.displayIndex(for: nil, cursor: nil, displays: displays), 0)
        XCTAssertNil(ScreenCapturer.displayIndex(for: nil, cursor: nil, displays: []))
    }

    func testWholeScreenGetsALargerImageBudget() {
        XCTAssertGreaterThan(ScreenCapturer.maxLongEdge(for: .screen), ScreenCapturer.maxLongEdge(for: .window))
    }

    func testExcludedAppsAreAlwaysHiddenFromWholeScreenCaptures() throws {
        let suiteName = "WispTests.CaptureScope.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        defaults.removeObject(forKey: "captureScope")
        XCTAssertEqual(settings.captureScope, .window)

        settings.excludedBundleIDs = ["test.password"]
        settings.screenHiddenBundleIDs = ["test.chat"]
        XCTAssertEqual(settings.screenCaptureHiddenBundleIDs, ["test.password", "test.chat"])
        // Hiding an app from whole-screen shots does not stop Wisp reading it when it is in front.
        XCTAssertFalse(settings.isExcluded(bundleID: "test.chat"))
    }

    private func isolatedDefaults() throws -> UserDefaults {
        let suiteName = "WispTests.CaptureScope.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        return defaults
    }

    /// 整屏截图和演示屏共用这一条：Wisp 自己、排除的应用、整屏隐藏的应用都不进画面。
    func testWholeScreenImagesCutOutWispAndBothAppLists() throws {
        let settings = AppSettings(defaults: try isolatedDefaults())
        settings.excludedBundleIDs = ["test.password"]
        settings.screenHiddenBundleIDs = ["test.chat"]
        let shown = ["test.wisp", "test.password", "test.chat", "test.editor"].filter {
            !ScreenCapturer.isCutOut(bundleID: $0, ownBundleID: "test.wisp",
                                     hidden: settings.screenCaptureHiddenBundleIDs)
        }
        XCTAssertEqual(shown, ["test.editor"])
        XCTAssertFalse(ScreenCapturer.isCutOut(bundleID: nil, ownBundleID: nil, hidden: ["test.chat"]))
    }

    /// 按应用挖掉之后的「例外窗口」是反着算的：把已挖掉应用的窗口写进去，等于放回画面。
    func testExceptionWindowsNeverBringBackACutOutApp() {
        let cut: Set<pid_t> = [10]
        XCTAssertFalse(ScreenCapturer.isExceptionWindow(ownerPID: 10, cutPIDs: cut, mustCut: true))
        XCTAssertTrue(ScreenCapturer.isExceptionWindow(ownerPID: 11, cutPIDs: cut, mustCut: true))
        XCTAssertTrue(ScreenCapturer.isExceptionWindow(ownerPID: nil, cutPIDs: cut, mustCut: true))
        XCTAssertFalse(ScreenCapturer.isExceptionWindow(ownerPID: 11, cutPIDs: cut, mustCut: false))
    }

    /// 演示屏盖着黑色输出层，选屏不能落在上面：指针滑进去、它成了系统主屏都一样。
    func testActiveScreenSkipsThePresentationDisplay() {
        let displays = [
            (id: UInt32(1), frame: CGRect(x: 0, y: 0, width: 1512, height: 982)),
            (id: UInt32(2), frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080)),
            (id: UInt32(9), frame: CGRect(x: 3432, y: 0, width: 1920, height: 1080)),
        ]
        func pick(_ x: CGFloat, main: UInt32?, hidden: UInt32?) -> Int? {
            ScreenGeometry.activeDisplayIndex(mouse: CGPoint(x: x, y: 100), displays: displays,
                                              mainID: main, hiddenID: hidden)
        }
        let onExternal: CGFloat = 2000, onPresentation: CGFloat = 4000, offscreen: CGFloat = -500
        XCTAssertEqual(pick(onExternal, main: 1, hidden: 9), 1)
        XCTAssertEqual(pick(onPresentation, main: 2, hidden: 9), 1)
        XCTAssertEqual(pick(onPresentation, main: 9, hidden: 9), 0)
        XCTAssertEqual(pick(onPresentation, main: 1, hidden: nil), 2)
        XCTAssertEqual(pick(offscreen, main: nil, hidden: nil), 0)
        XCTAssertNil(ScreenGeometry.activeDisplayIndex(mouse: .zero, displays: [displays[2]],
                                                       mainID: 9, hiddenID: 9))
    }

    func testPasswordAppsAreExcludedByDefault() throws {
        let settings = AppSettings(defaults: try isolatedDefaults())
        XCTAssertTrue(settings.isExcluded(bundleID: "com.apple.Passwords"))
        XCTAssertTrue(settings.isExcluded(bundleID: "com.bitwarden.desktop"))
    }

    func testAnEditedExclusionListGetsThePasswordAppsExactlyOnce() throws {
        let defaults = try isolatedDefaults()
        // 旧版本里改过名单的用户：register 的默认值够不到。
        defaults.set(["test.bank"], forKey: "excludedBundleIDs")
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.excludedBundleIDs, ["test.bank", "com.apple.Passwords", "com.bitwarden.desktop"])

        settings.excludedBundleIDs = ["test.bank", "com.bitwarden.desktop"]
        XCTAssertEqual(AppSettings(defaults: defaults).excludedBundleIDs, ["test.bank", "com.bitwarden.desktop"])
    }

    func testRemovingAPasswordAppSticksOnAFreshInstallAndAfterAWipe() throws {
        let defaults = try isolatedDefaults()
        let settings = AppSettings(defaults: defaults)
        settings.excludedBundleIDs.removeAll { $0 == "com.apple.Passwords" }
        XCTAssertFalse(AppSettings(defaults: defaults).isExcluded(bundleID: "com.apple.Passwords"))

        try settings.wipeLocalData(in: FileManager.default.temporaryDirectory
            .appendingPathComponent("WispTests.CaptureScope.\(UUID().uuidString)"))
        XCTAssertTrue(settings.isExcluded(bundleID: "com.apple.Passwords"))
        settings.excludedBundleIDs.removeAll { $0 == "com.apple.Passwords" }
        XCTAssertFalse(AppSettings(defaults: defaults).isExcluded(bundleID: "com.apple.Passwords"))
    }

    func testPromptSaysWhenTheScreenshotIsTheWholeScreen() throws {
        var packet = ContextPacket(appName: "FocusApp", bundleID: "test.focus")
        packet.windowTitle = "Notes"
        packet.screenshotJPEG = try XCTUnwrap(ScreenCapturer.tinyTestJPEG())
        let window = packet.snapshot()
        packet.screenshotScope = .screen
        let screen = packet.snapshot()
        XCTAssertEqual(window.screenshotScope, .window)
        XCTAssertEqual(screen.screenshotScope, .screen)

        XCTAssertEqual(PromptBuilder.quickLine(window), "[\(window.summaryLine)]")
        XCTAssertNotEqual(PromptBuilder.quickLine(screen), PromptBuilder.quickLine(window))
        XCTAssertTrue(PromptBuilder.quickLine(screen).contains(screen.summaryLine))

        let windowBlock = PromptBuilder.contextBlock(window, full: true)
        let screenBlock = PromptBuilder.contextBlock(screen, full: true)
        XCTAssertNotEqual(screenBlock, windowBlock)
        // Only the screenshot line differs, and it names the focused app.
        let changed = screenBlock.components(separatedBy: "\n")
            .filter { !windowBlock.components(separatedBy: "\n").contains($0) }
        XCTAssertEqual(changed.count, 1)
        XCTAssertTrue(changed.first?.contains("FocusApp") == true)

        // A turn that did not actually send the image says nothing about its scope.
        var unsent = screen
        unsent.hadScreenshot = false
        var unsentWindow = window
        unsentWindow.hadScreenshot = false
        XCTAssertEqual(PromptBuilder.quickLine(unsent), "[\(unsent.summaryLine)]")
        XCTAssertEqual(PromptBuilder.contextBlock(unsent, full: true),
                       PromptBuilder.contextBlock(unsentWindow, full: true))
    }

    func testSnapshotsKeepTheirScopeAndOlderRecordsReadAsWindow() throws {
        var packet = ContextPacket(appName: "App", bundleID: "test.app")
        packet.screenshotScope = .screen
        let data = try JSONEncoder().encode(packet.snapshot())
        XCTAssertEqual(try JSONDecoder().decode(ContextSnapshot.self, from: data).screenshotScope, .screen)

        let legacy = #"{"appName":"App","iframeURLs":[],"hadScreenshot":true,"capturedAt":0}"#
        let decoded = try JSONDecoder().decode(ContextSnapshot.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.screenshotScope, .window)
    }
}
