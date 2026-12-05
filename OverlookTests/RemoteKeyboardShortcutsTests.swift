import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
@testable import Overlook

/// Settings › Input › Keyboard actions: the operator's own shortcuts for Insert, Ctrl+Alt+Delete
/// and paste, how they are stored and checked, and what the target receives.
@MainActor
@Suite("Remote keyboard shortcuts")
struct RemoteKeyboardShortcutsTests {
    private static let controlOptionCommand: NSEvent.ModifierFlags = [.control, .option, .command]

    private func shortcut(_ keyCode: Int, _ modifiers: NSEvent.ModifierFlags) -> RemoteKeyboardShortcut {
        RemoteKeyboardShortcut(keyCode: UInt16(keyCode), modifiers: modifiers)
    }

    @Test func noActionHasAShortcutUntilOneIsRecorded() {
        let shortcuts = RemoteKeyboardShortcuts()
        #expect(RemoteKeyboardAction.allCases.allSatisfy { shortcuts[$0] == nil })
        #expect(shortcuts.action(forKeyCode: UInt16(kVK_ANSI_V), modifiers: [.command]) == nil)
        #expect(shortcuts.storedString.isEmpty)
    }

    @Test func aShortcutMatchesOnlyItsExactModifiers() {
        var shortcuts = RemoteKeyboardShortcuts()
        shortcuts.set(shortcut(kVK_ANSI_I, Self.controlOptionCommand), for: .insert)
        #expect(shortcuts.action(forKeyCode: UInt16(kVK_ANSI_I), modifiers: Self.controlOptionCommand) == .insert)
        // Caps Lock and Fn don't count; a missing or extra modifier does.
        #expect(shortcuts.action(forKeyCode: UInt16(kVK_ANSI_I), modifiers: Self.controlOptionCommand.union([.capsLock, .function])) == .insert)
        #expect(shortcuts.action(forKeyCode: UInt16(kVK_ANSI_I), modifiers: [.control, .option]) == nil)
        #expect(shortcuts.action(forKeyCode: UInt16(kVK_ANSI_I), modifiers: Self.controlOptionCommand.union(.shift)) == nil)
        #expect(shortcuts.action(forKeyCode: UInt16(kVK_ANSI_J), modifiers: Self.controlOptionCommand) == nil)
    }

    @Test func theStoredFormReadsBack() {
        var shortcuts = RemoteKeyboardShortcuts()
        shortcuts.set(shortcut(kVK_ANSI_I, Self.controlOptionCommand), for: .insert)
        shortcuts.set(shortcut(kVK_ForwardDelete, [.control, .option]), for: .ctrlAltDelete)
        let read = RemoteKeyboardShortcuts(storedString: shortcuts.storedString)
        #expect(read == shortcuts)
        #expect(read[.paste] == nil)
    }

    @Test func unreadableOrUnknownStoredValuesAreLeftOut() {
        #expect(RemoteKeyboardShortcuts(storedString: nil).isEmpty)
        #expect(RemoteKeyboardShortcuts(storedString: "not json").isEmpty)
        let insert = shortcut(kVK_ANSI_I, Self.controlOptionCommand)
        let json = String(decoding: try! JSONEncoder().encode(["insert": insert, "launchMissiles": insert]), as: UTF8.self)
        let read = RemoteKeyboardShortcuts(storedString: json)
        #expect(read[.insert] == insert)
        #expect(read.action(forKeyCode: insert.keyCode, modifiers: insert.modifiers) == .insert)
    }

    @Test func aShortcutNeedsCommandControlOrOption() {
        let shortcuts = RemoteKeyboardShortcuts()
        #expect(shortcuts.validationError(for: shortcut(kVK_ANSI_I, [.shift]), action: .insert, layouts: FakeShortcutLayouts.us) != nil)
        #expect(shortcuts.validationError(for: shortcut(kVK_F5, []), action: .insert, layouts: FakeShortcutLayouts.us) != nil)
        #expect(shortcuts.validationError(for: shortcut(kVK_ANSI_I, Self.controlOptionCommand), action: .insert, layouts: FakeShortcutLayouts.us) == nil)
        #expect(shortcuts.validationError(for: shortcut(kVK_Help, [.control]), action: .insert, layouts: FakeShortcutLayouts.us) == nil)
    }

    /// Overlook's own chords stay Overlook's: ⇧⌘V, ⌃⌘C, ⌘Q and the rest can't be recorded.
    @Test func overlooksOwnChordsCantBeTaken() {
        let shortcuts = RemoteKeyboardShortcuts()
        let error = shortcuts.validationError(for: shortcut(kVK_ANSI_V, [.shift, .command]), action: .paste, layouts: FakeShortcutLayouts.us)
        #expect(error == "⇧⌘V is Overlook's shortcut to paste the Mac clipboard to the target.")
        #expect(shortcuts.validationError(for: shortcut(kVK_ANSI_C, [.control, .command]), action: .insert, layouts: FakeShortcutLayouts.us) != nil)
        #expect(shortcuts.validationError(for: shortcut(kVK_ANSI_Q, [.command]), action: .insert, layouts: FakeShortcutLayouts.us) != nil)
        // Plain ⌘V is the target's paste, not one of Overlook's chords, so it may be taken.
        #expect(shortcuts.validationError(for: shortcut(kVK_ANSI_V, [.command]), action: .paste, layouts: FakeShortcutLayouts.us) == nil)
    }

    @Test func twoActionsCantShareAShortcut() {
        var shortcuts = RemoteKeyboardShortcuts()
        let chord = shortcut(kVK_ANSI_I, Self.controlOptionCommand)
        shortcuts.set(chord, for: .insert)
        #expect(shortcuts.validationError(for: chord, action: .ctrlAltDelete, layouts: FakeShortcutLayouts.us) == "⌃⌥⌘I is already used to send Insert.")
        // Recording the same shortcut again for its own action is fine.
        #expect(shortcuts.validationError(for: chord, action: .insert, layouts: FakeShortcutLayouts.us) == nil)
    }

    @Test func theDisplayStringListsModifiersInMenuOrder() {
        #expect(shortcut(kVK_F5, [.command, .shift, .option, .control]).displayString == "⌃⌥⇧⌘F5")
        #expect(shortcut(kVK_ForwardDelete, [.control, .option]).displayString == "⌃⌥⌦")
    }

    @Test func thePreferenceIsSavedAndReadBack() {
        let scratch = ScratchDefaults()
        let preferences = InputPreferences(defaults: scratch.defaults)
        var shortcuts = RemoteKeyboardShortcuts()
        shortcuts.set(shortcut(kVK_ANSI_I, Self.controlOptionCommand), for: .insert)
        preferences.remoteKeyboardShortcuts = shortcuts

        #expect(InputPreferences(defaults: scratch.defaults).remoteKeyboardShortcuts == shortcuts)

        // Clearing every shortcut stores an empty value, so the clearing syncs too.
        preferences.remoteKeyboardShortcuts = RemoteKeyboardShortcuts()
        #expect(scratch.defaults.string(forKey: InputPreferences.Keys.remoteKeyboardShortcuts) == "")
        #expect(InputPreferences(defaults: scratch.defaults).remoteKeyboardShortcuts.isEmpty)
    }

    @Test func theSettingIsListedUnderInput() {
        #expect(SettingsTab.input.storedKeys.contains(InputPreferences.Keys.remoteKeyboardShortcuts))
    }

    @Test func theShortcutsSyncBetweenMacs() {
        let keys = SyncedSetting.macSettings(defaults: ScratchDefaults().defaults).map(\.key)
        #expect(keys.contains(InputPreferences.Keys.remoteKeyboardShortcuts))
    }
}

// MARK: - On the HID socket

/// The shortcuts as the device sees them, with real modifier presses: ⌃ and ⌥ go out as they are
/// pressed and ⌘ is held back until the next key decides whose it is.
@MainActor
@Suite("Remote keyboard shortcuts on the HID socket")
struct RemoteKeyboardShortcutSocketTests {
    private static let window = 9_131
    private static let leftControl = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.control.rawValue | 0x0001)
    private static let leftOption = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x0020)
    private static let leftCommand = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | 0x0008)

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
        input.readClipboardText = { "echo hello" }
        input.ctrlAltDeleteHold = .zero
        input.startKeyboardCapture()
        input.windowDidBecomeKey(windowNumber: Self.window)

        let client = try device.makeClient()
        client.hidSocketTiming = .testing()
        client.makeHIDSocket = { _ in sockets.make() }
        input.setGLKVMClient(client)
    }

    private func assign(_ action: RemoteKeyboardAction, _ keyCode: Int, _ modifiers: NSEvent.ModifierFlags) {
        var shortcuts = input.inputPreferences.remoteKeyboardShortcuts
        shortcuts.set(RemoteKeyboardShortcut(keyCode: UInt16(keyCode), modifiers: modifiers), for: action)
        input.inputPreferences.remoteKeyboardShortcuts = shortcuts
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

    /// Presses ⌃⌥⌘ and the key, repeats it, and lets everything go.
    private func pressControlOptionCommand(_ keyCode: Int) {
        let control = Self.leftControl
        let controlOption = control.union(Self.leftOption)
        let all = controlOption.union(Self.leftCommand)
        route(.flagsChanged, 59, control)
        route(.flagsChanged, 58, controlOption)
        route(.flagsChanged, 55, all)
        route(.keyDown, UInt16(keyCode), all)
        route(.keyDown, UInt16(keyCode), all, isRepeat: true)
        route(.keyUp, UInt16(keyCode), all)
        route(.flagsChanged, 55, controlOption)
        route(.flagsChanged, 58, control)
        route(.flagsChanged, 59, [])
    }

    /// ⌃ and ⌥ are let go on the target before Insert goes down and up once; neither ⌘ nor I
    /// reaches it.
    @Test func insertLetsGoOfTheModifiersThenTapsInsertOnce() async throws {
        assign(.insert, kVK_ANSI_I, [.control, .option, .command])
        let socket = try await openedSocket()
        let before = keys(on: socket).count

        pressControlOptionCommand(kVK_ANSI_I)

        #expect(await waitUntil { keys(on: socket).dropFirst(before).contains("Insert up") })
        let sent = Array(keys(on: socket).dropFirst(before))
        let insertDown = try #require(sent.firstIndex(of: "Insert down"))
        #expect(Array(sent.prefix(insertDown)) == ["ControlLeft down", "AltLeft down", "AltLeft up", "ControlLeft up"])
        #expect(sent[insertDown + 1] == "Insert up")
        #expect(sent.filter { $0 == "Insert down" }.count == 1)
        #expect(!sent.contains { $0.hasPrefix("Meta") || $0.hasPrefix("KeyI") })
        await input.shutdown()
    }

    @Test func ctrlAltDeleteSendsTheThreeKeys() async throws {
        assign(.ctrlAltDelete, kVK_ANSI_K, [.control, .option, .command])
        let socket = try await openedSocket()
        let before = keys(on: socket).count

        pressControlOptionCommand(kVK_ANSI_K)

        let combo = ["ControlLeft down", "AltLeft down", "Delete down", "Delete up", "AltLeft up", "ControlLeft up"]
        #expect(await waitUntil {
            let sent = Array(keys(on: socket).dropFirst(before + 4))
            return Array(sent.prefix(combo.count)) == combo
        })
        let sent = keys(on: socket).dropFirst(before)
        #expect(sent.filter { $0 == "Delete down" }.count == 1)
        #expect(!sent.contains { $0.hasPrefix("Meta") || $0.hasPrefix("KeyK") })
        await input.shutdown()
    }

    /// With ⌘V taken for paste, ⌘V types the clipboard instead of reaching the target as Meta+V.
    @Test func commandVCanBeMadeToPaste() async throws {
        assign(.paste, kVK_ANSI_V, [.command])
        let socket = try await openedSocket()
        let before = keys(on: socket).count

        route(.flagsChanged, 55, Self.leftCommand)
        route(.keyDown, 9, Self.leftCommand)
        route(.keyUp, 9, Self.leftCommand)
        route(.flagsChanged, 55, [])

        #expect(await waitUntil { device.requests(to: "/api/hid/print").count == 1 })
        #expect(device.requests(to: "/api/hid/print").first?.bodyText == "echo hello")
        let sent = keys(on: socket).dropFirst(before)
        #expect(!sent.contains { $0.hasPrefix("KeyV") })
        await input.shutdown()
    }

    /// With no shortcut recorded, the same keys go to the target as they always did.
    @Test func withoutAShortcutTheKeysGoToTheTarget() async throws {
        let socket = try await openedSocket()
        let before = keys(on: socket).count

        pressControlOptionCommand(kVK_ANSI_I)

        #expect(await waitUntil { keys(on: socket).dropFirst(before).contains("KeyI up") })
        #expect(!keys(on: socket).dropFirst(before).contains("Insert down"))
        await input.shutdown()
    }

    @Test func nothingIsSentWhileViewOnly() async throws {
        assign(.insert, kVK_ANSI_I, [.control, .option, .command])
        _ = try await openedSocket()
        input.setViewOnly(true)
        #expect(input.performRemoteKeyboardAction(.insert) == nil)
        await input.shutdown()
    }
}
