import XCTest
@testable import Wisp

/// Audit round 4, #39: the debug dump (last-context.json +
/// last-screenshot.jpg at a fixed path) was gated on a single
/// UserDefaults bool in a non-sandboxed app. Any same-user process
/// could `defaults write` it on and turn Wisp — which holds the Screen
/// Recording grant the attacker lacks — into a screenshot oracle.
/// The toggle now also requires an arm file inside the app's private
/// support directory, created only by the in-app setter: a defaults
/// flip alone no longer enables dumping.
final class Round4DebugDumpGateTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    /// 代替应用支持目录：开关文件和转储都落在这里，不碰用户真实的那份。
    private var support: URL!

    override func setUpWithError() throws {
        suite = "wisp-round4-dump-" + UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        support = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try AppSettings.ensurePrivateDirectory(support)
    }

    override func tearDown() {
        if let support { try? FileManager.default.removeItem(at: support) }
        defaults?.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func settings(allowsDebugDump: Bool = true) -> AppSettings {
        AppSettings(defaults: defaults, supportDirectory: support, allowsDebugDump: allowsDebugDump)
    }

    /// 写出和 `dumpForDebug` 同名的两个文件。
    private func writeDump() throws -> URL {
        let directory = AppSettings.debugDumpDirectory(in: support)
        try AppSettings.ensurePrivateDirectory(directory)
        for name in ["last-context.json", "last-screenshot.jpg"] {
            try Data("fixture".utf8).write(to: directory.appendingPathComponent(name))
        }
        return directory
    }

    func testDefaultsFlipAloneDoesNotArmTheDump() throws {
        let settings = settings()

        // The attack: flip the defaults key directly, no app involvement.
        defaults.set(true, forKey: "debugDumpEnabled")
        XCTAssertTrue(defaults.bool(forKey: "debugDumpEnabled"))
        XCTAssertFalse(settings.debugDumpEnabled,
                       "a defaults-only flip must not arm the dump")

        // The legitimate path: the app's own setter arms it.
        settings.debugDumpEnabled = true
        XCTAssertTrue(settings.debugDumpEnabled)

        settings.debugDumpEnabled = false
        XCTAssertFalse(settings.debugDumpEnabled)
    }

    func testTurningTheSwitchOffDeletesTheDumpFiles() throws {
        let settings = settings()
        settings.debugDumpEnabled = true
        let dump = try writeDump()

        settings.debugDumpEnabled = false
        XCTAssertFalse(FileManager.default.fileExists(atPath: dump.path))
    }

    /// Debug and Release share the defaults domain and support directory.
    func testReleaseBuildsIgnoreTheSwitchAndDiscardWhatDebugLeft() throws {
        let debug = settings()
        debug.debugDumpEnabled = true
        let dump = try writeDump()

        debug.discardUnsupportedDebugDump()
        XCTAssertTrue(FileManager.default.fileExists(atPath: dump.path), "a Debug launch keeps its own files")

        let release = settings(allowsDebugDump: false)
        XCTAssertFalse(release.debugDumpEnabled)
        release.discardUnsupportedDebugDump()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dump.path))
        XCTAssertFalse(debug.debugDumpEnabled, "the arm file goes with the files")
    }
}
