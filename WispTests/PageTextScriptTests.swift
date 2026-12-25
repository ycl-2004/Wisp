import JavaScriptCore
import XCTest
@testable import Wisp

/// Runs the injected page scripts in JavaScriptCore against a stub DOM, so the
/// extraction rules are checked as JavaScript, not as strings.
final class PageTextScriptTests: XCTestCase {
    /// A page whose body text the test sets; the scroller never moves.
    private func page() -> JSContext {
        let context = JSContext()!
        context.exceptionHandler = { _, exception in XCTFail("JS: \(exception?.toString() ?? "?")") }
        context.evaluateScript("""
        var window = this;
        var scroller = { scrollTop: 0, scrollHeight: 2000, clientHeight: 600 };
        var document = {
          title: "Fixture", body: { innerText: "" },
          scrollingElement: scroller, documentElement: scroller,
          querySelectorAll: function () { return []; }
        };
        var location = { href: "https://example.com/" };
        window.getSelection = function () { return { toString: function () { return ""; } }; };
        function getComputedStyle() { return { overflowY: "visible" }; }
        """)
        return context
    }

    private func run(_ script: String, in context: JSContext) throws -> [String: Any] {
        let json = try XCTUnwrap(context.evaluateScript(script)?.toString())
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    /// A code page used to lose every repeated `}` and `return`: reading deduplicated lines.
    func testFirstReadKeepsRepeatedLines() throws {
        let context = page()
        context.evaluateScript(#"document.body.innerText = "func a() {\n  return 1\n}\nfunc b() {\n  return 1\n}\nOK\nOK";"#)
        let result = try run(PageTextScript.readJS, in: context)
        XCTAssertEqual(result["text"] as? String,
                       "func a() {\nreturn 1\n}\nfunc b() {\nreturn 1\n}\nOK\nOK")
    }

    /// Reopening Wisp from Finder puts Wisp itself in front. The app to read is the one whose
    /// window is right behind it, not a menu bar tool's or a widget's.
    func testTheAppBehindWispIsTheFrontmostRegularWindowOwner() {
        func window(_ pid: pid_t, layer: Int = 0, alpha: Double = 1, size: Double = 600) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer,
             kCGWindowAlpha as String: alpha,
             kCGWindowBounds as String: ["X": 0.0, "Y": 0.0, "Width": size, "Height": size]]
        }
        let own: pid_t = 1, widget: pid_t = 2, browser: pid_t = 3, editor: pid_t = 4
        let regular: (pid_t) -> Bool = { $0 != widget }
        func owner(_ windows: [[String: Any]]) -> pid_t? {
            ContextCapture.topmostOwner(in: windows, excluding: own, isRegularApp: regular)
        }
        XCTAssertEqual(owner([window(own), window(browser), window(editor)]), browser)
        XCTAssertEqual(owner([window(widget), window(editor)]), editor, "accessory apps are skipped")
        XCTAssertEqual(owner([window(browser, layer: 25), window(editor)]), editor, "only normal windows count")
        XCTAssertEqual(owner([window(browser, alpha: 0), window(editor)]), editor, "invisible windows are skipped")
        XCTAssertEqual(owner([window(browser, size: 1), window(editor)]), editor, "helper windows are skipped")
        XCTAssertNil(owner([window(own), window(widget)]))
    }

    /// A browser whose data the system will not let Wisp read is not the same as no browser.
    func testUnreadableBrowserDataIsToldApartFromMissingData() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("wisp-chrome-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        XCTAssertFalse(ChromeProfileInspector.isBlocked(userData: base), "nothing there")

        let state = base.appendingPathComponent("Local State")
        try Data("{}".utf8).write(to: state)
        XCTAssertFalse(ChromeProfileInspector.isBlocked(userData: base), "readable")

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: state.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: state.path) }
        XCTAssertTrue(ChromeProfileInspector.isBlocked(userData: base), "there, but not ours to read")
    }
}
