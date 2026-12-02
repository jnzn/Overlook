import AppKit
import Foundation
import Testing
@testable import Overlook

/// Which ⌘ chords keyboard capture keeps for Overlook: ⇧⌘C, ⇧⌘V, ⌥⇧⌘V, ⇧⌘S, ⇧⌘R, ⇧⌘T, ⌃⌥⌘B, ⇧⌘M, ⌃⌘C
/// and ⌘Q. Each needs exactly its own modifiers: with ⌥ or ⌃ held too (when they are not the
/// chord's own), or ⇧ added to ⌘Q or ⌃⌥⌘B or missing from a ⇧⌘ chord, the keystroke is the
/// target's, unless those modifiers are exactly another chord's on the same key (⌥ added to ⇧⌘V
/// is ⌥⇧⌘V). Plain ⌘C and ⌘V are the target's. Caps Lock and Fn never count.
@MainActor
@Suite("Intercepted chords")
struct InterceptedChordTests {
    typealias Chord = InputManager.InterceptedChord

    /// Every chord, with its key: ⇧⌘C, ⇧⌘V, ⌥⇧⌘V, ⇧⌘S, ⇧⌘R, ⇧⌘T, ⌃⌥⌘B, ⇧⌘M, ⌃⌘C, ⌘Q.
    static let chords: [Chord] = Chord.allCases

    /// The suite types on a U.S. layout, whatever the Mac is using; `KeyboardLayoutChordTests`
    /// covers the others.
    static let us = FakeShortcutLayouts.us

    /// Modifier combinations to add to a chord's own, and whether the chord should still fire. An
    /// extra that is already one of the chord's own modifiers (⌥ or ⌃ on ⌃⌥⌘B) adds nothing, so
    /// the chord fires; `eachChordFiresOnlyWithExactlyItsModifiers` works that out.
    static let extras: [(NSEvent.ModifierFlags, String, Bool)] = [
        ([], "nothing", true),
        (.capsLock, "Caps Lock", true),
        (.function, "Fn", true),
        ([.capsLock, .function], "Caps Lock and Fn", true),
        (.option, "⌥", false),
        (.control, "⌃", false),
        ([.option, .control], "⌥⌃", false),
        ([.option, .capsLock], "⌥ with Caps Lock", false),
        ([.control, .function], "⌃ with Fn", false),
    ]

    @Test func theChordsAreTheOnesOverlookDocuments() {
        func written(_ modifiers: NSEvent.ModifierFlags) -> String {
            (modifiers.contains(.control) ? "⌃" : "") + (modifiers.contains(.option) ? "⌥" : "")
                + (modifiers.contains(.shift) ? "⇧" : "") + (modifiers.contains(.command) ? "⌘" : "")
        }
        let table = Self.chords.map { "\(written($0.modifiers))\($0.keyCode)" }
        #expect(table == ["⇧⌘8", "⇧⌘9", "⌥⇧⌘9", "⇧⌘1", "⇧⌘15", "⇧⌘17", "⌃⌥⌘11", "⇧⌘46", "⌃⌘8", "⌘12"])
        #expect(Self.chords.map(\.keysText) == ["⇧⌘C", "⇧⌘V", "⌥⇧⌘V", "⇧⌘S", "⇧⌘R", "⇧⌘T", "⌃⌥⌘B", "⇧⌘M", "⌃⌘C", "⌘Q"])
    }

    @Test(arguments: Chord.allCases)
    func eachChordFiresOnlyWithExactlyItsModifiers(chord: Chord) {
        for (extra, label, listedFires) in Self.extras {
            let modifiers = chord.modifiers.union(extra)
            // ⌥ or ⌃ the chord already has is not an extra one.
            let fires = listedFires || extra.intersection(InputManager.chordModifiers).isSubset(of: chord.modifiers)
            // Not this chord, but maybe another on the same key whose modifiers these exactly are
            // (⌥ added to ⇧⌘V is ⌥⇧⌘V).
            let held = modifiers.intersection(InputManager.chordModifiers)
            let other = Chord.allCases.first { $0.keyCode == chord.keyCode && $0.modifiers == held }
            let result = InputManager.interceptedChord(keyCode: chord.keyCode, modifiers: modifiers, layouts: Self.us)
            #expect(result == (fires ? Optional(chord) : other), "\(chord) with \(label)")
        }
    }

    /// ⇧ on a ⌘-only chord (⇧⌘Q) is a different chord, the target's; ⇧ missing from a ⇧⌘ chord
    /// (⌘C, ⌘V, ⌘S, ⌘R) is the target's too.
    @Test(arguments: Chord.allCases)
    func shiftMustMatch(chord: Chord) {
        let toggled = chord.modifiers.symmetricDifference(.shift)
        #expect(InputManager.interceptedChord(keyCode: chord.keyCode, modifiers: toggled, layouts: Self.us) == nil)
        #expect(InputManager.interceptedChord(keyCode: chord.keyCode, modifiers: toggled.union(.capsLock), layouts: Self.us) == nil)
    }

    @Test(arguments: Chord.allCases)
    func withoutCommandNothingIsIntercepted(chord: Chord) {
        let noCommand = chord.modifiers.subtracting(.command)
        #expect(InputManager.interceptedChord(keyCode: chord.keyCode, modifiers: noCommand, layouts: Self.us) == nil)
        #expect(InputManager.interceptedChord(keyCode: chord.keyCode, modifiers: noCommand.union(.option), layouts: Self.us) == nil)
    }

    @Test func otherKeysWithCommandAreNotIntercepted() {
        let chordKeys = Set(Self.chords.map(\.keyCode))
        for code in UInt16(0)...UInt16(127) where !chordKeys.contains(code) {
            #expect(InputManager.interceptedChord(keyCode: code, modifiers: .command, layouts: Self.us) == nil, "⌘ key \(code)")
            #expect(InputManager.interceptedChord(keyCode: code, modifiers: [.command, .shift], layouts: Self.us) == nil, "⇧⌘ key \(code)")
            #expect(InputManager.interceptedChord(keyCode: code, modifiers: [.control, .option, .command], layouts: Self.us) == nil, "⌃⌥⌘ key \(code)")
        }
    }

    /// ⌃⌥⌘B is the full-screen controls'. B with any other mix of modifiers is the target's: ⌘B
    /// (bold), ⌃⌘B, ⌥⌘B, ⌃⌥B, ⌃⌥⇧⌘B.
    @Test func onlyExactlyControlOptionCommandBIsTheControls() {
        #expect(InputManager.interceptedChord(keyCode: 11, modifiers: [.control, .option, .command], layouts: Self.us) == .toggleFullScreenControls)
        for modifiers: NSEvent.ModifierFlags in [.command, [.control, .command], [.option, .command], [.control, .option], [.control, .option, .shift, .command], [.shift, .command]] {
            #expect(InputManager.interceptedChord(keyCode: 11, modifiers: modifiers, layouts: Self.us) == nil, "\(modifiers)")
        }
    }

    /// The device-dependent bits macOS sets (which side a modifier is on) do not disturb the match.
    @Test func sideBitsAreIgnored() {
        let leftCommand = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | 0x0008)
        let leftShift = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.shift.rawValue | 0x0002)
        #expect(InputManager.interceptedChord(keyCode: 9, modifiers: leftCommand.union(leftShift), layouts: Self.us) == .paste)
        #expect(InputManager.interceptedChord(keyCode: 1, modifiers: leftCommand.union(leftShift), layouts: Self.us) == .saveScreenshot)
        #expect(InputManager.interceptedChord(keyCode: 12, modifiers: leftCommand, layouts: Self.us) == .quit)
        #expect(InputManager.interceptedChord(keyCode: 9, modifiers: leftCommand, layouts: Self.us) == nil)
    }

    /// Plain ⌘C and ⌘V are the target's: copy and paste inside the target's own apps.
    @Test func plainCommandCAndCommandVAreNotIntercepted() {
        #expect(InputManager.interceptedChord(keyCode: 8, modifiers: .command, layouts: Self.us) == nil)
        #expect(InputManager.interceptedChord(keyCode: 9, modifiers: .command, layouts: Self.us) == nil)
        #expect(InputManager.interceptedChord(keyCode: 8, modifiers: [.command, .shift], layouts: Self.us) == .copyMode)
        #expect(InputManager.interceptedChord(keyCode: 9, modifiers: [.command, .shift], layouts: Self.us) == .paste)
    }

    // MARK: - Through the input manager

    /// A captured key-down for this window, with no device attached: what would be sent shows up
    /// in `sentInputObserver`, and a chord kept for Overlook in `onLocalShortcut`.
    @MainActor
    private final class Capture {
        static let window = 9_101
        let scratch = ScratchDefaults()
        let input: InputManager
        var sent: [InputManager.SentInput] = []
        var shortcuts: [InputManager.LocalShortcut] = []

        init() {
            input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
            input.shortcutLayouts = InterceptedChordTests.us
            input.sentInputObserver = { [unowned self] in self.sent.append($0) }
            input.onLocalShortcut = { [unowned self] in self.shortcuts.append($0) }
            input.startKeyboardCapture()
            input.windowDidBecomeKey(windowNumber: Self.window)
        }

        func press(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags) {
            hold(keyCode, flags, repeats: 0)
        }

        /// A key-down, `repeats` auto-repeats of it (as macOS sends while the key is held), and
        /// the key-up. Every one of them must be kept from the window.
        func hold(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags, repeats: Int) {
            send(.keyDown, keyCode, flags, isARepeat: false)
            for _ in 0..<repeats {
                send(.keyDown, keyCode, flags, isARepeat: true)
            }
            send(.keyUp, keyCode, flags, isARepeat: false)
        }

        private func send(_ type: NSEvent.EventType, _ keyCode: UInt16, _ flags: NSEvent.ModifierFlags, isARepeat: Bool) {
            let event = NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: Self.window,
                context: nil,
                characters: "x",
                charactersIgnoringModifiers: "x",
                isARepeat: isARepeat,
                keyCode: keyCode
            )!
            #expect(input.routeMonitoredKeyEvent(event) == nil)
        }
    }

    @Test func commandCGoesToTheTarget() {
        let capture = Capture()
        capture.press(8, .command)
        #expect(capture.shortcuts.isEmpty)
        #expect(capture.sent == [.key(8, isDown: true), .key(8, isDown: false)])
    }

    /// ⌘V is a keystroke on the target: the Mac's clipboard is not read and nothing is typed.
    @Test func commandVGoesToTheTargetWithoutPasting() async throws {
        let capture = Capture()
        let device = StubDevice()
        capture.input.opensHIDSocket = false
        capture.input.setGLKVMClient(try device.makeClient())
        var reads = 0
        capture.input.readClipboardText = {
            reads += 1
            return "echo hello"
        }

        capture.press(9, .command)

        #expect(capture.shortcuts.isEmpty)
        #expect(capture.sent == [.key(9, isDown: true), .key(9, isDown: false)])
        #expect(reads == 0)
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(device.requests(to: "/api/hid/print").isEmpty)
    }

    @Test func shiftCommandCIsKeptForCopyMode() {
        let capture = Capture()
        capture.press(8, [.command, .shift])
        #expect(capture.shortcuts == [.toggleCopyMode])
        #expect(capture.sent.isEmpty)
    }

    @Test func controlShiftCommandCGoesToTheTarget() {
        let capture = Capture()
        capture.press(8, [.command, .shift, .control])
        #expect(capture.shortcuts.isEmpty)
        #expect(capture.sent == [.key(8, isDown: true), .key(8, isDown: false)])
    }

    /// ⌥⇧⌘V is Paste Slowly to Target: kept from the target. ⌃⌥⇧⌘V is the target's.
    @Test func optionShiftCommandVIsKeptForPasteSlowly() {
        #expect(InputManager.interceptedChord(keyCode: 9, modifiers: [.command, .shift, .option], layouts: Self.us) == .pasteSlowly)
        #expect(InputManager.interceptedChord(keyCode: 9, modifiers: [.command, .shift, .option, .control], layouts: Self.us) == nil)
        #expect(InputManager.interceptedChord(keyCode: 9, modifiers: [.command, .option], layouts: Self.us) == nil)

        let capture = Capture()
        capture.press(9, [.command, .shift, .option])
        #expect(capture.shortcuts.isEmpty)
        #expect(capture.sent.isEmpty)

        capture.press(9, [.command, .shift, .option, .control])
        #expect(capture.sent == [.key(9, isDown: true), .key(9, isDown: false)])
    }

    @Test func optionCommandCGoesToTheTarget() {
        let capture = Capture()
        capture.press(8, [.command, .option])
        #expect(capture.shortcuts.isEmpty)
        #expect(capture.sent == [.key(8, isDown: true), .key(8, isDown: false)])
    }

    @Test func controlCommandVGoesToTheTarget() {
        let capture = Capture()
        capture.press(9, [.command, .control])
        #expect(capture.shortcuts.isEmpty)
        #expect(capture.sent == [.key(9, isDown: true), .key(9, isDown: false)])
    }

    @Test func shiftCommandSIsKeptEvenWithCapsLock() {
        let capture = Capture()
        capture.press(1, [.command, .shift, .capsLock])
        #expect(capture.shortcuts == [.saveScreenshot])
        #expect(capture.sent.isEmpty)
    }

    @Test func shiftCommandTIsKeptForTheOCRSnippet() {
        let capture = Capture()
        capture.press(17, [.command, .shift])
        #expect(capture.shortcuts == [.copyTextFromArea])
        #expect(capture.sent.isEmpty)
    }

    @Test func controlOptionCommandBIsKeptForTheFullScreenControls() {
        let capture = Capture()
        capture.press(11, [.control, .option, .command])
        #expect(capture.shortcuts == [.toggleFullScreenControls])
        #expect(capture.sent.isEmpty)
    }

    @Test func aHeldControlOptionCommandBTogglesOnce() {
        let capture = Capture()
        capture.hold(11, [.control, .option, .command], repeats: 5)
        #expect(capture.shortcuts == [.toggleFullScreenControls])
        #expect(capture.sent.isEmpty)
    }

    @Test func commandBGoesToTheTarget() {
        let capture = Capture()
        capture.press(11, .command)
        capture.press(11, [.control, .command])
        #expect(capture.shortcuts.isEmpty)
        #expect(capture.sent == [.key(11, isDown: true), .key(11, isDown: false), .key(11, isDown: true), .key(11, isDown: false)])
    }

    // MARK: - Escape and the full-screen controls

    /// With the controls up, Escape takes them down and none of its press reaches the target:
    /// not the key-down, the repeats or the key-up.
    @Test func escapeWithTheControlsUpIsKept() {
        let capture = Capture()
        var asked = 0
        capture.input.onEscape = {
            asked += 1
            return true
        }
        capture.hold(53, [], repeats: 3)
        #expect(asked == 1)
        #expect(capture.sent.isEmpty)
        #expect(capture.shortcuts.isEmpty)
    }

    @Test func escapeWithTheControlsDownGoesToTheTarget() {
        let capture = Capture()
        capture.input.onEscape = { false }
        capture.press(53, [])
        #expect(capture.sent == [.key(53, isDown: true), .key(53, isDown: false)])
    }

    /// Escape with a modifier is not asked about: ⌘⎋ or ⌥⎋ is the target's.
    @Test func escapeWithAModifierIsTheTargets() {
        let capture = Capture()
        var asked = 0
        capture.input.onEscape = {
            asked += 1
            return true
        }
        capture.press(53, .option)
        capture.press(53, .control)
        #expect(asked == 0)
        #expect(capture.sent.count == 4)
    }

    @Test func optionShiftCommandTGoesToTheTarget() {
        let capture = Capture()
        capture.press(17, [.command, .shift, .option])
        #expect(capture.shortcuts.isEmpty)
        #expect(capture.sent == [.key(17, isDown: true), .key(17, isDown: false)])
    }

    @Test func controlShiftCommandTGoesToTheTarget() {
        let capture = Capture()
        capture.press(17, [.command, .shift, .control])
        #expect(capture.shortcuts.isEmpty)
        #expect(capture.sent == [.key(17, isDown: true), .key(17, isDown: false)])
    }

    /// ⌘T (no ⇧) is the target's: a new tab in the target's browser, say.
    @Test func commandTGoesToTheTarget() {
        let capture = Capture()
        capture.press(17, .command)
        #expect(capture.shortcuts.isEmpty)
        #expect(capture.sent == [.key(17, isDown: true), .key(17, isDown: false)])
    }

    @Test func optionShiftCommandRGoesToTheTarget() {
        let capture = Capture()
        capture.press(15, [.command, .shift, .option])
        #expect(capture.shortcuts.isEmpty)
        #expect(capture.sent == [.key(15, isDown: true), .key(15, isDown: false)])
    }

    /// With keyboard capture off, ⌘C, ⌘V and the ⇧⌘ chords are handed back untouched, so the
    /// standard Edit menu copies and pastes in Overlook's own text fields (and the Edit menu's
    /// ⇧⌘C and ⇧⌘V items get theirs).
    @Test func withCaptureOffTheChordsGoToTheMenus() {
        let scratch = ScratchDefaults()
        let input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        input.shortcutLayouts = Self.us
        var sent: [InputManager.SentInput] = []
        var shortcuts: [InputManager.LocalShortcut] = []
        var reads = 0
        input.sentInputObserver = { sent.append($0) }
        input.onLocalShortcut = { shortcuts.append($0) }
        input.readClipboardText = {
            reads += 1
            return "echo hello"
        }
        input.windowDidBecomeKey(windowNumber: Capture.window)

        let chords: [(UInt16, NSEvent.ModifierFlags)] = [(8, .command), (9, .command), (8, [.command, .shift]), (9, [.command, .shift])]
        for (code, flags) in chords {
            let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: Capture.window,
                context: nil,
                characters: "x",
                charactersIgnoringModifiers: "x",
                isARepeat: false,
                keyCode: code
            )!
            #expect(input.routeMonitoredKeyEvent(event) === event, "key \(code)")
        }
        #expect(sent.isEmpty)
        #expect(shortcuts.isEmpty)
        #expect(reads == 0)
    }

    /// The Edit menu's Paste Clipboard to Target: the clipboard is read once and typed once.
    @Test func theMenusPasteTypesTheClipboardOnce() async throws {
        let scratch = ScratchDefaults()
        let input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        let device = StubDevice()
        input.opensHIDSocket = false
        input.setGLKVMClient(try device.makeClient())
        var reads = 0
        input.readClipboardText = {
            reads += 1
            return "echo hello"
        }

        input.pasteClipboardToRemote()

        #expect(reads == 1)
        #expect(await waitUntil { device.requests(to: "/api/hid/print").count == 1 })
        #expect(device.requests(to: "/api/hid/print").first?.bodyText == "echo hello")
    }

    // MARK: - Held chords act once

    @Test func aHeldShiftCommandCTogglesCopyModeOnce() {
        let capture = Capture()
        capture.hold(8, [.command, .shift], repeats: 5)
        #expect(capture.shortcuts == [.toggleCopyMode])
        #expect(capture.sent.isEmpty)
    }

    @Test func aHeldShiftCommandSSavesOneScreenshot() {
        let capture = Capture()
        capture.hold(1, [.command, .shift], repeats: 5)
        #expect(capture.shortcuts == [.saveScreenshot])
        #expect(capture.sent.isEmpty)
    }

    @Test func aHeldShiftCommandRTogglesRecordingOnce() {
        let capture = Capture()
        capture.hold(15, [.command, .shift], repeats: 5)
        #expect(capture.shortcuts == [.toggleRecording])
        #expect(capture.sent.isEmpty)
    }

    @Test func aHeldShiftCommandTStartsOneSnippet() {
        let capture = Capture()
        capture.hold(17, [.command, .shift], repeats: 5)
        #expect(capture.shortcuts == [.copyTextFromArea])
        #expect(capture.sent.isEmpty)
    }

    @Test func aHeldCommandQQuitsOnce() {
        let capture = Capture()
        var quits = 0
        capture.input.terminateApp = { quits += 1 }
        capture.hold(12, .command, repeats: 5)
        #expect(quits == 1)
        #expect(capture.sent.isEmpty)
    }

    /// Two separate presses are two actions: only the repeats in between are dropped.
    @Test func eachPressStillCounts() {
        let capture = Capture()
        capture.hold(8, [.command, .shift], repeats: 3)
        capture.hold(8, [.command, .shift], repeats: 3)
        #expect(capture.shortcuts == [.toggleCopyMode, .toggleCopyMode])
    }

    /// A held key that is not one of Overlook's chords still repeats on the target.
    @Test func aHeldOrdinaryKeyStillRepeatsOnTheTarget() {
        let capture = Capture()
        capture.hold(0, [], repeats: 3)
        #expect(capture.sent == [
            .key(0, isDown: true), .key(0, isDown: true), .key(0, isDown: true), .key(0, isDown: true),
            .key(0, isDown: false),
        ])
        #expect(capture.shortcuts.isEmpty)
    }

    /// ⇧⌘V with a stubbed device and clipboard: one press held through its repeats reads the
    /// clipboard once and types it once.
    @Test func aHeldShiftCommandVPastesOnce() async throws {
        let capture = Capture()
        let device = StubDevice()
        capture.input.opensHIDSocket = false
        capture.input.setGLKVMClient(try device.makeClient())
        var reads = 0
        capture.input.readClipboardText = {
            reads += 1
            return "echo hello"
        }

        capture.hold(9, [.command, .shift], repeats: 6)

        #expect(reads == 1)
        #expect(capture.sent.isEmpty)
        #expect(await waitUntil { device.requests(to: "/api/hid/print").count == 1 })
        try await Task.sleep(nanoseconds: 200_000_000)
        let prints = device.requests(to: "/api/hid/print")
        #expect(prints.count == 1)
        #expect(prints.first?.bodyText == "echo hello")
        #expect(prints.first?.query["slow"] == nil)
    }

    /// ⌥⇧⌘V held through its repeats types the clipboard once, with `slow=true`.
    @Test func aHeldOptionShiftCommandVPastesSlowlyOnce() async throws {
        let capture = Capture()
        let device = StubDevice()
        capture.input.opensHIDSocket = false
        capture.input.setGLKVMClient(try device.makeClient())
        var reads = 0
        capture.input.readClipboardText = {
            reads += 1
            return "boot"
        }

        capture.hold(9, [.command, .shift, .option], repeats: 6)

        #expect(reads == 1)
        #expect(capture.sent.isEmpty)
        #expect(await waitUntil { device.requests(to: "/api/hid/print").count == 1 })
        try await Task.sleep(nanoseconds: 200_000_000)
        let prints = device.requests(to: "/api/hid/print")
        #expect(prints.count == 1)
        #expect(prints.first?.bodyText == "boot")
        #expect(prints.first?.query["slow"] == "true")
    }

    /// The Edit menu's Paste Slowly to Target: the clipboard, typed once with `slow=true`.
    @Test func theMenusPasteSlowlyTypesTheClipboardSlowly() async throws {
        let scratch = ScratchDefaults()
        let input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        let device = StubDevice()
        input.opensHIDSocket = false
        input.setGLKVMClient(try device.makeClient())
        input.readClipboardText = { "echo hello" }

        input.pasteClipboardToRemote(slowly: true)

        #expect(await waitUntil { device.requests(to: "/api/hid/print").count == 1 })
        #expect(device.requests(to: "/api/hid/print").first?.query["slow"] == "true")
    }
}

// MARK: - On the HID socket

/// Records which keys the HID socket had carried when the device was asked to type a paste.
private final class KeysAtPrint: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [[String]] = []

    var all: [[String]] { lock.withLock { seen } }

    func record(_ keys: [String]) {
        lock.withLock { seen.append(keys) }
    }
}

/// The copy and paste chords as the device sees them, with real modifier presses: ⌘ going down
/// is held back until the next key decides whether it is the target's, and ⇧ goes out at once.
@MainActor
@Suite("Copy and paste chords on the HID socket")
struct ClipboardChordSocketTests {
    private static let window = 9_102
    private static let leftCommand = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | 0x0008)
    private static let leftShift = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.shift.rawValue | 0x0002)
    private static let leftOption = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x0020)

    private let scratch = ScratchDefaults()
    private let sockets: FakeHIDSockets
    private let keysAtPrint: KeysAtPrint
    private let device: StubDevice
    private let input: InputManager

    init() throws {
        let sockets = FakeHIDSockets()
        let keysAtPrint = KeysAtPrint()
        self.sockets = sockets
        self.keysAtPrint = keysAtPrint
        device = StubDevice { request in
            if request.path == "/api/hid/print" {
                keysAtPrint.record(sockets.all.first?.keyFrames.compactMap(\.keyText) ?? [])
            }
            return .ok()
        }
        input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        input.shortcutLayouts = FakeShortcutLayouts.us
        input.readClipboardText = { "echo hello" }
        input.startKeyboardCapture()
        input.windowDidBecomeKey(windowNumber: Self.window)

        let client = try device.makeClient()
        client.hidSocketTiming = .testing()
        client.makeHIDSocket = { _ in sockets.make() }
        input.setGLKVMClient(client)
    }

    /// The socket, once it has opened and the keyboard resync after its greeting has gone out.
    private func openedSocket() async throws -> FakeHIDSocket {
        #expect(await waitUntil(timeout: .seconds(5)) {
            sockets.count > 0 && sockets.all[0].frames.contains(where: \.clearsKeyboard)
        })
        return try #require(sockets.all.first)
    }

    private func keys(on socket: FakeHIDSocket) -> [String] {
        socket.keyFrames.compactMap(\.keyText)
    }

    private func modifier(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags) {
        route(.flagsChanged, keyCode, flags)
    }

    private func key(_ keyCode: UInt16, down: Bool, _ flags: NSEvent.ModifierFlags, repeat isRepeat: Bool = false) {
        route(down ? .keyDown : .keyUp, keyCode, flags, isRepeat: isRepeat)
    }

    private func route(_ type: NSEvent.EventType, _ keyCode: UInt16, _ flags: NSEvent.ModifierFlags, isRepeat: Bool = false) {
        let isKey = type != .flagsChanged
        let event = NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: Self.window,
            context: nil,
            characters: isKey ? "x" : "",
            charactersIgnoringModifiers: isKey ? "x" : "",
            isARepeat: isRepeat,
            keyCode: keyCode
        )!
        #expect(input.routeMonitoredKeyEvent(event) == nil)
    }

    /// ⌘C reaches the target as Meta+C, like any other ⌘ keystroke.
    @Test func commandCIsMetaCOnTheTarget() async throws {
        let socket = try await openedSocket()
        let before = keys(on: socket).count

        modifier(55, Self.leftCommand)
        key(8, down: true, Self.leftCommand)
        key(8, down: false, Self.leftCommand)
        modifier(55, [])

        let expected = ["MetaLeft down", "KeyC down", "KeyC up", "MetaLeft up"]
        #expect(await waitUntil { Array(keys(on: socket).dropFirst(before)) == expected })
        await input.shutdown()
    }

    /// ⌘V reaches the target as Meta+V, and nothing is typed from the Mac's clipboard.
    @Test func commandVIsMetaVOnTheTargetAndPastesNothing() async throws {
        let socket = try await openedSocket()
        let before = keys(on: socket).count

        modifier(55, Self.leftCommand)
        key(9, down: true, Self.leftCommand)
        key(9, down: false, Self.leftCommand)
        modifier(55, [])

        let expected = ["MetaLeft down", "KeyV down", "KeyV up", "MetaLeft up"]
        #expect(await waitUntil { Array(keys(on: socket).dropFirst(before)) == expected })
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(device.requests(to: "/api/hid/print").isEmpty)
        await input.shutdown()
    }

    /// ⇧⌘V, held through its repeats, types the clipboard once. ⇧ went to the target when it was
    /// pressed, so it is let go there before the device types, and neither ⌘ nor V reaches it.
    @Test func shiftCommandVLetsGoOfShiftThenPastesOnce() async throws {
        let socket = try await openedSocket()
        let before = keys(on: socket).count
        let both = Self.leftCommand.union(Self.leftShift)

        modifier(56, Self.leftShift)
        modifier(55, both)
        key(9, down: true, both)
        for _ in 0..<4 {
            key(9, down: true, both, repeat: true)
        }

        #expect(await waitUntil { keysAtPrint.all.count == 1 })
        let atPrint = try #require(keysAtPrint.all.first)
        #expect(Array(atPrint.dropFirst(before)) == ["ShiftLeft down", "ShiftLeft up"])

        key(9, down: false, both)
        modifier(55, Self.leftShift)
        modifier(56, [])
        try await Task.sleep(nanoseconds: 200_000_000)

        let prints = device.requests(to: "/api/hid/print")
        #expect(prints.count == 1)
        #expect(prints.first?.bodyText == "echo hello")
        let sent = keys(on: socket).dropFirst(before)
        #expect(!sent.contains { $0.hasPrefix("Meta") || $0.hasPrefix("KeyV") })
        #expect(sent.last == "ShiftLeft up")
        await input.shutdown()
    }

    /// ⌥⇧⌘V: ⇧ and ⌥ went to the target when they were pressed, so both are let go there before
    /// the device types, slowly, and neither ⌘ nor V reaches it.
    @Test func optionShiftCommandVLetsGoOfShiftAndOptionThenPastesSlowly() async throws {
        let socket = try await openedSocket()
        let before = keys(on: socket).count
        let shiftOption = Self.leftShift.union(Self.leftOption)
        let all = shiftOption.union(Self.leftCommand)

        modifier(56, Self.leftShift)
        modifier(58, shiftOption)
        modifier(55, all)
        key(9, down: true, all)

        #expect(await waitUntil { keysAtPrint.all.count == 1 })
        let atPrint = Array(try #require(keysAtPrint.all.first).dropFirst(before))
        #expect(atPrint.prefix(2) == ["ShiftLeft down", "AltLeft down"])
        #expect(Set(atPrint.dropFirst(2)) == ["ShiftLeft up", "AltLeft up"])

        key(9, down: false, all)
        modifier(55, shiftOption)
        modifier(58, Self.leftShift)
        modifier(56, [])
        try await Task.sleep(nanoseconds: 200_000_000)

        let prints = device.requests(to: "/api/hid/print")
        #expect(prints.count == 1)
        #expect(prints.first?.query["slow"] == "true")
        let sent = keys(on: socket).dropFirst(before)
        #expect(!sent.contains { $0.hasPrefix("Meta") || $0.hasPrefix("KeyV") })
        await input.shutdown()
    }

    /// ⇧⌘C toggles copy mode once per press and sends neither ⌘ nor C.
    @Test func shiftCommandCTogglesCopyModeOnceAndSendsNoC() async throws {
        var shortcuts: [InputManager.LocalShortcut] = []
        input.onLocalShortcut = { shortcuts.append($0) }
        let socket = try await openedSocket()
        let before = keys(on: socket).count
        let both = Self.leftCommand.union(Self.leftShift)

        modifier(56, Self.leftShift)
        modifier(55, both)
        key(8, down: true, both)
        key(8, down: true, both, repeat: true)
        key(8, down: false, both)
        modifier(55, Self.leftShift)
        modifier(56, [])

        #expect(shortcuts == [.toggleCopyMode])
        #expect(await waitUntil { keys(on: socket).dropFirst(before).last == "ShiftLeft up" })
        #expect(Array(keys(on: socket).dropFirst(before)) == ["ShiftLeft down", "ShiftLeft up"])
        await input.shutdown()
    }
}

// MARK: - ⌃⌥⌘B, Escape and the ⌃⌥ pointer release

/// When ⌃⌥ releases a captured pointer: pressed with nothing else and let go. A chord that starts
/// with ⌃⌥ (⌃⌥⌘B, ⌃⌥←) never does.
@Suite("The ⌃⌥ pointer release")
struct PointerReleaseChordTests {
    static let control = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.control.rawValue | 0x0001)
    static let option = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x0020)
    static let command = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | 0x0008)
    static let shift = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.shift.rawValue | 0x0002)

    /// Feeds each modifier state in turn and returns which of them completed the chord.
    private func feed(_ states: [NSEvent.ModifierFlags], into chord: inout PointerReleaseChord) -> [Bool] {
        states.map { chord.modifiersChanged($0) }
    }

    @Test func controlOptionPressedAndLetGoReleases() {
        var chord = PointerReleaseChord()
        let both = Self.control.union(Self.option)
        #expect(feed([Self.control, both, Self.control, []], into: &chord) == [false, false, true, false])
    }

    @Test func eitherOrderAndEitherKeyLetGoFirst() {
        var chord = PointerReleaseChord()
        let both = Self.control.union(Self.option)
        #expect(feed([Self.option, both, Self.option, []], into: &chord) == [false, false, true, false])
        #expect(feed([Self.control, both, Self.option, []], into: &chord) == [false, false, true, false])
    }

    @Test func controlOptionCommandBDoesNotRelease() {
        var chord = PointerReleaseChord()
        let both = Self.control.union(Self.option)
        let all = both.union(Self.command)
        #expect(feed([Self.control, both, all], into: &chord) == [false, false, false])
        chord.otherInputPressed()   // B
        // ⌘ up, then ⌥ and ⌃: back through ⌃⌥ on the way, which is not a press of ⌃⌥.
        #expect(feed([both, Self.control, []], into: &chord) == [false, false, false])
    }

    @Test func commandFirstThenControlOptionDoesNotRelease() {
        var chord = PointerReleaseChord()
        let all = Self.command.union(Self.control).union(Self.option)
        #expect(feed([Self.command, Self.command.union(Self.control), all, Self.control.union(Self.option), Self.control, []], into: &chord)
            == [false, false, false, false, false, false])
    }

    @Test func aKeyOrClickWithControlOptionHeldDoesNotRelease() {
        var chord = PointerReleaseChord()
        let both = Self.control.union(Self.option)
        _ = feed([Self.control, both], into: &chord)
        #expect(chord.isArmed)
        chord.otherInputPressed()   // ⌃⌥← for the target, or ⌃⌥-click
        #expect(feed([Self.control, []], into: &chord) == [false, false])
    }

    @Test func shiftOrCommandAddedCallsItOff() {
        var chord = PointerReleaseChord()
        let both = Self.control.union(Self.option)
        #expect(feed([Self.control, both, both.union(Self.shift), both, Self.control], into: &chord) == [false, false, false, false, false])
    }

    /// Both key monitors report the same change; the second report changes nothing.
    @Test func aRepeatedReportIsIgnored() {
        var chord = PointerReleaseChord()
        let both = Self.control.union(Self.option)
        #expect(feed([Self.control, Self.control, both, both, Self.control, Self.control], into: &chord)
            == [false, false, false, false, true, false])
    }

    @Test func capsLockAndFnDoNotCount() {
        var chord = PointerReleaseChord()
        let both = Self.control.union(Self.option)
        #expect(feed([both.union(.capsLock).subtracting(Self.option), both.union(.capsLock), both.union(.function), Self.control.union(.capsLock)], into: &chord)
            == [false, false, false, true])
    }

    @MainActor
    @Test func theInputManagersChordIsControlOption() {
        let chord = InputManager.pointerReleaseChord
        #expect(chord == [.control, .option])
    }
}

/// ⌃⌥⌘B and Escape as the device sees them, with real modifier presses: ⌃ and ⌥ go out when
/// pressed, ⌘ is held back, and B never reaches the target. Neither releases the pointer.
@MainActor
@Suite("Full-screen controls chord on the HID socket")
struct FullScreenControlsChordSocketTests {
    private static let window = 9_103
    private static let control = PointerReleaseChordTests.control
    private static let option = PointerReleaseChordTests.option
    private static let command = PointerReleaseChordTests.command

    private let scratch = ScratchDefaults()
    private let sockets: FakeHIDSockets
    private let device: StubDevice
    private let input: InputManager

    init() throws {
        let sockets = FakeHIDSockets()
        self.sockets = sockets
        device = StubDevice()
        input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        input.shortcutLayouts = FakeShortcutLayouts.us
        input.startKeyboardCapture()
        input.windowDidBecomeKey(windowNumber: Self.window)

        let client = try device.makeClient()
        client.hidSocketTiming = .testing()
        client.makeHIDSocket = { _ in sockets.make() }
        input.setGLKVMClient(client)
    }

    private func openedSocket() async throws -> FakeHIDSocket {
        #expect(await waitUntil(timeout: .seconds(5)) {
            sockets.count > 0 && sockets.all[0].frames.contains(where: \.clearsKeyboard)
        })
        return try #require(sockets.all.first)
    }

    private func keys(on socket: FakeHIDSocket) -> [String] {
        socket.keyFrames.compactMap(\.keyText)
    }

    private func route(_ type: NSEvent.EventType, _ keyCode: UInt16, _ flags: NSEvent.ModifierFlags, isRepeat: Bool = false) {
        let isKey = type != .flagsChanged
        let event = NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: Self.window,
            context: nil,
            characters: isKey ? "x" : "",
            charactersIgnoringModifiers: isKey ? "x" : "",
            isARepeat: isRepeat,
            keyCode: keyCode
        )!
        #expect(input.routeMonitoredKeyEvent(event) == nil)
    }

    /// ⌃, ⌥, ⌘ down, B (held through a repeat), then everything let go in reverse.
    private func pressControlOptionCommandB() {
        let both = Self.control.union(Self.option)
        let all = both.union(Self.command)
        route(.flagsChanged, 59, Self.control)
        route(.flagsChanged, 58, both)
        route(.flagsChanged, 55, all)
        route(.keyDown, 11, all)
        route(.keyDown, 11, all, isRepeat: true)
        route(.keyUp, 11, all)
        route(.flagsChanged, 55, both)
        route(.flagsChanged, 58, Self.control)
        route(.flagsChanged, 59, [])
    }

    @Test func controlOptionCommandBTogglesOnceSendsNoBAndReleasesNothing() async throws {
        var shortcuts: [InputManager.LocalShortcut] = []
        var releases = 0
        input.onLocalShortcut = { shortcuts.append($0) }
        input.pointerReleaseChordObserver = { releases += 1 }
        let socket = try await openedSocket()
        let before = keys(on: socket).count

        pressControlOptionCommandB()

        #expect(shortcuts == [.toggleFullScreenControls])
        #expect(releases == 0)
        let expected = ["ControlLeft down", "AltLeft down", "AltLeft up", "ControlLeft up"]
        #expect(await waitUntil { Array(keys(on: socket).dropFirst(before)) == expected })
        try await Task.sleep(nanoseconds: 100_000_000)
        let sent = Array(keys(on: socket).dropFirst(before))
        #expect(sent == expected)
        #expect(!sent.contains { $0.hasPrefix("KeyB") || $0.hasPrefix("Meta") })
        await input.shutdown()
    }

    /// ⌃⌥ alone still releases: once, as the first of them is let go. The target sees ⌃ and ⌥
    /// pressed and let go, as before.
    @Test func controlOptionAloneStillReleases() async throws {
        var releases = 0
        input.pointerReleaseChordObserver = { releases += 1 }
        let socket = try await openedSocket()
        let before = keys(on: socket).count
        let both = Self.control.union(Self.option)

        route(.flagsChanged, 59, Self.control)
        route(.flagsChanged, 58, both)
        #expect(releases == 0)
        route(.flagsChanged, 58, Self.control)
        #expect(releases == 1)
        route(.flagsChanged, 59, [])
        #expect(releases == 1)

        let expected = ["ControlLeft down", "AltLeft down", "AltLeft up", "ControlLeft up"]
        #expect(await waitUntil { Array(keys(on: socket).dropFirst(before)) == expected })
        await input.shutdown()
    }

    /// Escape with the controls up: taken by Overlook, nothing of it on the socket. With them down
    /// it is an Escape on the target.
    @Test func escapeIsKeptOnlyWhileTheControlsAreUp() async throws {
        var controlsUp = true
        input.onEscape = {
            guard controlsUp else { return false }
            controlsUp = false
            return true
        }
        let socket = try await openedSocket()
        let before = keys(on: socket).count

        route(.keyDown, 53, [])
        route(.keyUp, 53, [])
        #expect(!controlsUp)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(keys(on: socket).count == before)

        route(.keyDown, 53, [])
        route(.keyUp, 53, [])
        #expect(await waitUntil { Array(keys(on: socket).dropFirst(before)) == ["Escape down", "Escape up"] })
        await input.shutdown()
    }
}

/// The session ties the chord and Escape to its window's full-screen controls.
@MainActor
@Suite("Full-screen controls through the session")
struct FullScreenControlsSessionTests {
    private static let window = 9_104

    private func keyEvent(_ type: NSEvent.EventType, _ keyCode: UInt16, _ flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: Self.window,
            context: nil,
            characters: "x",
            charactersIgnoringModifiers: "x",
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    @Test func theChordAndEscapeReachTheWindowsControls() {
        let scratch = ScratchDefaults()
        let catalog = Fixtures.catalog(scratch)
        let session = ControlsTestSession.make(scratch, catalog: catalog)
        let input = session.inputManager
        input.shortcutLayouts = FakeShortcutLayouts.us
        var sent: [InputManager.SentInput] = []
        input.sentInputObserver = { sent.append($0) }
        input.startKeyboardCapture()
        input.windowDidBecomeKey(windowNumber: Self.window)
        defer { input.stopKeyboardCapture() }

        let controls = session.windowState.fullScreenControls
        // Not in full screen: the chord is kept, and does nothing.
        _ = input.routeMonitoredKeyEvent(keyEvent(.keyDown, 11, [.control, .option, .command]))
        _ = input.routeMonitoredKeyEvent(keyEvent(.keyUp, 11, [.control, .option, .command]))
        #expect(!controls.isShown)

        controls.activate()
        defer { controls.deactivate() }
        _ = input.routeMonitoredKeyEvent(keyEvent(.keyDown, 11, [.control, .option, .command]))
        _ = input.routeMonitoredKeyEvent(keyEvent(.keyUp, 11, [.control, .option, .command]))
        #expect(controls.isShown)

        // Escape takes them down and is kept.
        #expect(input.routeMonitoredKeyEvent(keyEvent(.keyDown, 53, [])) == nil)
        #expect(input.routeMonitoredKeyEvent(keyEvent(.keyUp, 53, [])) == nil)
        #expect(!controls.isShown)
        #expect(sent.isEmpty)

        // The chord again, twice: up, then down.
        session.perform(.toggleFullScreenControls)
        #expect(controls.isShown)
        session.perform(.toggleFullScreenControls)
        #expect(!controls.isShown)

        // Escape with them down is the target's.
        _ = input.routeMonitoredKeyEvent(keyEvent(.keyDown, 53, []))
        _ = input.routeMonitoredKeyEvent(keyEvent(.keyUp, 53, []))
        #expect(sent == [.key(53, isDown: true), .key(53, isDown: false)])
    }

    /// A click on the video with the bar up takes it down and is Overlook's: neither the press
    /// nor its release reaches the target. With the bar down a click is the target's as usual.
    @Test func aClickOnTheVideoTakesTheBarDownAndIsNotSent() {
        let scratch = ScratchDefaults()
        let catalog = Fixtures.catalog(scratch)
        let session = ControlsTestSession.make(scratch, catalog: catalog)
        let input = session.inputManager
        var sent: [InputManager.SentInput] = []
        input.sentInputObserver = { sent.append($0) }
        input.startMouseCapture()
        input.windowDidBecomeKey(windowNumber: Self.window)
        defer { input.stopMouseCapture() }
        let point = CGPoint(x: 500, y: 300)
        let view = CGSize(width: 1000, height: 600)
        func click(_ button: MouseButton) {
            input.handleVideoMouseButton(button: button, isDown: true, pointInView: point, viewSize: view, videoSize: nil)
            input.handleVideoMouseButton(button: button, isDown: false, pointInView: point, viewSize: view, videoSize: nil)
        }

        let controls = session.windowState.fullScreenControls
        controls.activate()
        defer { controls.deactivate() }

        session.perform(.toggleFullScreenControls)
        #expect(controls.isShown)
        click(.left)
        #expect(!controls.isShown)
        #expect(sent.isEmpty)

        // Any button: a right-click takes it down too, unsent.
        session.perform(.toggleFullScreenControls)
        click(.right)
        #expect(!controls.isShown)
        #expect(sent.isEmpty)

        // Down, the next click goes to the target, press and release.
        click(.left)
        #expect(sent == [.button(.left, isDown: true), .button(.left, isDown: false)])
    }

    /// A press taken for the bar whose release never comes here (the window lost key between
    /// them) does not keep the next click's release from the target.
    @Test func aTakenPressWithoutItsReleaseLeavesNothingBehind() {
        let scratch = ScratchDefaults()
        let catalog = Fixtures.catalog(scratch)
        let session = ControlsTestSession.make(scratch, catalog: catalog)
        let input = session.inputManager
        var sent: [InputManager.SentInput] = []
        input.sentInputObserver = { sent.append($0) }
        input.startMouseCapture()
        input.windowDidBecomeKey(windowNumber: Self.window)
        defer { input.stopMouseCapture() }
        let point = CGPoint(x: 500, y: 300)
        let view = CGSize(width: 1000, height: 600)

        let controls = session.windowState.fullScreenControls
        controls.activate()
        defer { controls.deactivate() }
        session.perform(.toggleFullScreenControls)

        input.handleVideoMouseButton(button: .left, isDown: true, pointInView: point, viewSize: view, videoSize: nil)
        input.windowDidResignKey()
        input.windowDidBecomeKey(windowNumber: Self.window)
        input.handleVideoMouseButton(button: .left, isDown: true, pointInView: point, viewSize: view, videoSize: nil)
        input.handleVideoMouseButton(button: .left, isDown: false, pointInView: point, viewSize: view, videoSize: nil)
        #expect(sent == [.button(.left, isDown: true), .button(.left, isDown: false)])
    }
}
