import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Wisp

final class AdvancedShortcutTests: XCTestCase {
    func testAdvancedShortcutRoundTripsFunctionAndShiftModifiers() throws {
        let shortcut = AdvancedShortcut(
            keyCode: UInt16(kVK_Space),
            kind: .key,
            modifiers: [.function, .shift]
        )

        let data = try JSONEncoder().encode(shortcut)
        let restored = try JSONDecoder().decode(AdvancedShortcut.self, from: data)

        XCTAssertEqual(restored, shortcut)
        XCTAssertTrue(restored.eventModifiers.contains(.function))
        XCTAssertTrue(restored.eventModifiers.contains(.shift))
    }

    func testShortcutModesExposeExpectedTapCounts() {
        XCTAssertNil(ShortcutTriggerMode.standard.tapCount)
        XCTAssertEqual(ShortcutTriggerMode.enhancedSingle.tapCount, 1)
        XCTAssertEqual(ShortcutTriggerMode.doubleTap.tapCount, 2)
        XCTAssertEqual(ShortcutTriggerMode.tripleTap.tapCount, 3)
    }

    func testFunctionKeyNamesUseCarbonKeyMapInsteadOfNumericOffsets() {
        let cases: [(Int, String)] = [
            (kVK_F1, "F1"), (kVK_F2, "F2"), (kVK_F5, "F5"),
            (kVK_F12, "F12"), (kVK_F13, "F13"), (kVK_F20, "F20"),
        ]

        for (keyCode, expected) in cases {
            XCTAssertEqual(ShortcutKeyInfo.name(for: UInt16(keyCode), kind: .key), expected)
        }
    }

    // MARK: - Recognising taps and chords (synthetic event objects; nothing is posted)

    @MainActor
    func testClickingOrScrollingWithAModifierHeldIsNotATap() throws {
        let monitor = AdvancedShortcutMonitor()
        let down = try keyEvent(.flagsChanged, kVK_Command, [.command], at: 1)
        let up = try keyEvent(.flagsChanged, kVK_Command, at: 1.2)
        let tap = candidate(kVK_Command, .modifier)
        let pointerEvents = [
            try click(.leftMouseDown, [.command]), try click(.rightMouseDown, [.command]),
            try click(.otherMouseDown, [.command]), try scroll(),
        ]

        for pointer in pointerEvents {
            XCTAssertNil(monitor.candidate(for: down))
            XCTAssertNil(monitor.candidate(for: pointer))
            XCTAssertNil(monitor.candidate(for: up), "\(pointer.type) used the modifier, so it was not tapped")
            XCTAssertNil(monitor.candidate(for: down))
            XCTAssertEqual(monitor.candidate(for: up), tap, "the next clean tap still counts")
        }
    }

    @MainActor
    func testAModifierHeldTooLongIsNotATap() throws {
        let monitor = AdvancedShortcutMonitor()
        XCTAssertNil(monitor.candidate(for: try keyEvent(.flagsChanged, kVK_Control, [.control], at: 1)))
        XCTAssertNil(monitor.candidate(for: try keyEvent(.flagsChanged, kVK_Control, at: 1.8)))
        XCTAssertNil(monitor.candidate(for: try keyEvent(.flagsChanged, kVK_Control, [.control], at: 2)))
        XCTAssertEqual(monitor.candidate(for: try keyEvent(.flagsChanged, kVK_Control, at: 2.3)),
                       candidate(kVK_Control, .modifier))
    }

    /// Caps Lock is a toggle: the event that looks like its release is the next press, however
    /// much later it comes and whatever was clicked in between.
    @MainActor
    func testCapsLockTapIgnoresTheTimeAndClicksBetweenToggles() throws {
        let monitor = AdvancedShortcutMonitor()
        XCTAssertNil(monitor.candidate(for: try keyEvent(.flagsChanged, kVK_CapsLock, [.capsLock], at: 1)))
        XCTAssertNil(monitor.candidate(for: try click(.leftMouseDown, [.capsLock])))
        XCTAssertEqual(monitor.candidate(for: try keyEvent(.flagsChanged, kVK_CapsLock, at: 30)),
                       candidate(kVK_CapsLock, .modifier))
    }

    @MainActor
    func testKeyChordKeepsTheModifiersHeldAtKeyDownWhateverIsReleasedFirst() throws {
        let monitor = AdvancedShortcutMonitor()
        let shiftDown = try keyEvent(.flagsChanged, kVK_Shift, [.shift])
        let shiftUp = try keyEvent(.flagsChanged, kVK_Shift)
        let shiftSpaceDown = try keyEvent(.keyDown, kVK_Space, [.shift])
        let shiftSpace = candidate(kVK_Space, .key, [.shift])

        // Shift released first.
        XCTAssertNil(monitor.candidate(for: shiftDown))
        XCTAssertNil(monitor.candidate(for: shiftSpaceDown))
        XCTAssertNil(monitor.candidate(for: shiftUp))
        XCTAssertEqual(monitor.candidate(for: try keyEvent(.keyUp, kVK_Space)), shiftSpace)

        // Space released first.
        XCTAssertNil(monitor.candidate(for: shiftDown))
        XCTAssertNil(monitor.candidate(for: shiftSpaceDown))
        XCTAssertEqual(monitor.candidate(for: try keyEvent(.keyUp, kVK_Space, [.shift])), shiftSpace)
        XCTAssertNil(monitor.candidate(for: shiftUp))

        // Auto-repeat after Shift is let go does not rewrite what was pressed.
        XCTAssertNil(monitor.candidate(for: shiftDown))
        XCTAssertNil(monitor.candidate(for: shiftSpaceDown))
        XCTAssertNil(monitor.candidate(for: shiftUp))
        XCTAssertNil(monitor.candidate(for: try keyEvent(.keyDown, kVK_Space, isRepeat: true)))
        XCTAssertEqual(monitor.candidate(for: try keyEvent(.keyUp, kVK_Space)), shiftSpace)

        // The next plain Space carries nothing over.
        XCTAssertNil(monitor.candidate(for: try keyEvent(.keyDown, kVK_Space)))
        XCTAssertEqual(monitor.candidate(for: try keyEvent(.keyUp, kVK_Space)), candidate(kVK_Space, .key))
    }

    // MARK: - When the enhanced shortcut takes over

    func testStandardShortcutStaysUntilTheEnhancedOneCanWork() {
        let standard = ShortcutTriggerMode.standard, double = ShortcutTriggerMode.doubleTap
        XCTAssertFalse(standard.replacesStandardShortcut(hasShortcut: true, accessibility: true))
        XCTAssertFalse(double.replacesStandardShortcut(hasShortcut: false, accessibility: true))
        XCTAssertFalse(double.replacesStandardShortcut(hasShortcut: true, accessibility: false))
        XCTAssertTrue(double.replacesStandardShortcut(hasShortcut: true, accessibility: true))
    }

    @MainActor
    func testListensOnlyInEnhancedModeOrWhileRecording() {
        var mode = ShortcutTriggerMode.standard
        let monitor = AdvancedShortcutMonitor(triggerMode: { mode })
        monitor.configure {}
        XCTAssertFalse(monitor.isListening, "standard mode must not watch the keyboard")

        monitor.beginRecording(tapCount: 1, onProgress: { _ in }, onComplete: { _ in })
        XCTAssertTrue(monitor.isListening)
        monitor.cancelRecording()
        XCTAssertFalse(monitor.isListening)

        mode = .doubleTap
        monitor.refreshGlobalMonitorIfNeeded()
        XCTAssertTrue(monitor.isListening)
        mode = .standard
        monitor.refreshGlobalMonitorIfNeeded()
        XCTAssertFalse(monitor.isListening)
    }

    // MARK: - Event fixtures

    private func candidate(_ keyCode: Int, _ kind: AdvancedShortcut.KeyKind,
                           _ modifiers: NSEvent.ModifierFlags = []) -> AdvancedShortcutMonitor.Candidate {
        .init(AdvancedShortcut(keyCode: UInt16(keyCode), kind: kind, modifiers: modifiers))
    }

    private func keyEvent(_ type: NSEvent.EventType, _ keyCode: Int, _ flags: NSEvent.ModifierFlags = [],
                          at time: TimeInterval = 1, isRepeat: Bool = false) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: flags, timestamp: time,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: isRepeat, keyCode: UInt16(keyCode)))
    }

    private func click(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: .zero, modifierFlags: flags, timestamp: 1.1,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private func scroll() throws -> NSEvent {
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line,
                                          wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
        return try XCTUnwrap(NSEvent(cgEvent: wheel))
    }
}
