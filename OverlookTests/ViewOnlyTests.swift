import AppKit
import Foundation
import Testing
@testable import Overlook

/// View only (⇧⌘M, View › View Only, the toolbar's eye): a window that shows the target and sends
/// it nothing. Capture stops through its normal stop paths and cannot start again; every new
/// connection starts with input on.
@MainActor
@Suite("View only")
struct ViewOnlyTests {
    static let window = 9_301
    let scratch = ScratchDefaults()

    private func makeInput() -> InputManager {
        let input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        input.shortcutLayouts = FakeShortcutLayouts.us
        input.opensHIDSocket = false
        return input
    }

    private func makeSession() -> (ConsoleSession, RecordingSessionLink) {
        let catalog = Fixtures.catalog(scratch)
        let link = RecordingSessionLink(catalog: catalog)
        let session = ConsoleSession(catalog: catalog, defaults: scratch.defaults, link: link, connectionLog: .inMemory())
        return (session, link)
    }

    private static func key(_ type: NSEvent.EventType, _ keyCode: UInt16, _ flags: NSEvent.ModifierFlags, isARepeat: Bool = false) -> NSEvent {
        let isKey = type != .flagsChanged
        return NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: Self.window,
            context: nil,
            characters: isKey ? "m" : "",
            charactersIgnoringModifiers: isKey ? "m" : "",
            isARepeat: isARepeat,
            keyCode: keyCode
        )!
    }

    // MARK: - The chord

    @Test func shiftCommandMIsTheViewOnlyChord() {
        let us = FakeShortcutLayouts.us
        #expect(InputManager.interceptedChord(keyCode: 46, modifiers: [.command, .shift], layouts: us) == .toggleViewOnly)
        // ⌘M (Minimize on a Mac target) and ⌥⇧⌘M are the target's.
        #expect(InputManager.interceptedChord(keyCode: 46, modifiers: .command, layouts: us) == nil)
        #expect(InputManager.interceptedChord(keyCode: 46, modifiers: [.command, .shift, .option], layouts: us) == nil)
        #expect(InputManager.InterceptedChord.toggleViewOnly.keysText == "⇧⌘M")
        #expect(OverlookShortcut.all.contains(OverlookShortcut(keys: "⇧⌘M", action: "Toggle view only")))
    }

    /// Turning view only on stops capture while ⇧⌘M is being handled. Its key-down is kept all the
    /// same: handed back, it would reach View › View Only, whose own ⇧⌘M would turn it off again.
    @Test func shiftCommandMUnderCaptureIsKeptAndActsOnce() {
        let input = makeInput()
        var sent: [InputManager.SentInput] = []
        var shortcuts: [InputManager.LocalShortcut] = []
        input.sentInputObserver = { sent.append($0) }
        input.onLocalShortcut = { [unowned input] shortcut in
            shortcuts.append(shortcut)
            if shortcut == .toggleViewOnly { input.setViewOnly(true) }
        }
        input.startKeyboardCapture()
        input.windowDidBecomeKey(windowNumber: Self.window)

        #expect(input.routeMonitoredKeyEvent(Self.key(.keyDown, 46, [.command, .shift])) == nil)
        #expect(input.isViewOnly)
        #expect(!input.isKeyboardCaptureEnabled)
        #expect(shortcuts == [.toggleViewOnly])
        #expect(sent.isEmpty)
    }

    @Test func theMenusShortcutIgnoresAutoRepeat() {
        #expect(ViewModeCommands.isKeyRepeat(Self.key(.keyDown, 46, [.command, .shift], isARepeat: true)))
        #expect(!ViewModeCommands.isKeyRepeat(Self.key(.keyDown, 46, [.command, .shift])))
    }

    // MARK: - The input manager's gate

    @Test func viewOnlyStopsCaptureAndKeepsItFromStarting() {
        let input = makeInput()
        input.startFullInputCapture()
        #expect(input.isKeyboardCaptureEnabled && input.isMouseCaptureEnabled)

        input.setViewOnly(true)
        #expect(!input.isKeyboardCaptureEnabled)
        #expect(!input.isMouseCaptureEnabled)
        input.startKeyboardCapture()
        input.startMouseCapture()
        #expect(!input.isKeyboardCaptureEnabled)
        #expect(!input.isMouseCaptureEnabled)

        // Off lifts the gate; whoever turned it off starts capture.
        input.setViewOnly(false)
        #expect(!input.isKeyboardCaptureEnabled)
        input.startFullInputCapture()
        #expect(input.isKeyboardCaptureEnabled && input.isMouseCaptureEnabled)
        input.stopFullInputCapture()
    }

    @Test func viewOnlyPastesNothing() async throws {
        let input = makeInput()
        let device = StubDevice()
        input.setGLKVMClient(try device.makeClient())
        input.setViewOnly(true)

        #expect(input.pasteToRemote("echo hello") == nil)
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(device.requests(to: "/api/hid/print").isEmpty)
    }

    @Test func viewOnlyStopsBootKeyTappingAndKeepsItFromStarting() async {
        let input = makeInput()
        var sent: [InputManager.SentInput] = []
        input.sentInputObserver = { sent.append($0) }
        var now: TimeInterval = 0
        input.bootKeys.now = { now }
        input.bootKeys.sleep = { now += $0 }

        input.bootKeys.start(.f2)
        input.setViewOnly(true)
        #expect(!input.bootKeys.isTapping)
        #expect(!input.bootKeys.isStartAllowed)
        await waitForRuns(of: input.bootKeys)

        input.bootKeys.start(.f2)
        #expect(!input.bootKeys.isTapping)
        #expect(!sent.contains(.key(120, isDown: true)))

        input.setViewOnly(false)
        #expect(input.bootKeys.isStartAllowed)
    }

    @Test func lettingGoOfTheClientEndsViewOnly() {
        let input = makeInput()
        input.setViewOnly(true)
        input.setGLKVMClient(nil)
        #expect(!input.isViewOnly)
    }

    // MARK: - On the HID socket

    /// ⇧ went to the target before M made the press ⇧⌘M. Turning view only on releases it there,
    /// and neither ⌘ nor M reaches the target.
    @Test func shiftCommandMLetsGoOfShiftAndSendsNoM() async throws {
        let sockets = FakeHIDSockets()
        let device = StubDevice()
        let input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        input.shortcutLayouts = FakeShortcutLayouts.us
        input.onLocalShortcut = { [unowned input] shortcut in
            if shortcut == .toggleViewOnly { input.setViewOnly(true) }
        }
        input.startKeyboardCapture()
        input.windowDidBecomeKey(windowNumber: Self.window)
        let client = try device.makeClient()
        client.hidSocketTiming = .testing()
        client.makeHIDSocket = { _ in sockets.make() }
        input.setGLKVMClient(client)

        #expect(await waitUntil(timeout: .seconds(5)) {
            sockets.count > 0 && sockets.all[0].frames.contains(where: \.clearsKeyboard)
        })
        let socket = try #require(sockets.all.first)
        let keys = { socket.keyFrames.compactMap(\.keyText) }
        let before = keys().count

        let leftShift = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.shift.rawValue | 0x0002)
        let leftCommand = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | 0x0008)
        let both = leftShift.union(leftCommand)
        _ = input.routeMonitoredKeyEvent(Self.key(.flagsChanged, 56, leftShift))
        _ = input.routeMonitoredKeyEvent(Self.key(.flagsChanged, 55, both))
        #expect(input.routeMonitoredKeyEvent(Self.key(.keyDown, 46, both)) == nil)

        #expect(input.isViewOnly)
        #expect(await waitUntil { Array(keys().dropFirst(before)) == ["ShiftLeft down", "ShiftLeft up"] })
        try await Task.sleep(nanoseconds: 200_000_000)
        let sent = keys().dropFirst(before)
        #expect(!sent.contains { $0.hasPrefix("Meta") || $0.hasPrefix("KeyM") })
        await input.shutdown()
    }

    // MARK: - The session

    @Test func turningItOnNeedsAConnection() {
        let (session, _) = makeSession()
        #expect(!session.canToggleViewOnly)
        session.setViewOnly(true)
        #expect(!session.inputManager.isViewOnly)
    }

    @Test func turningItOffStartsCaptureAgain() async {
        let (session, _) = makeSession()
        _ = await session.connect(to: Fixtures.device())
        #expect(session.canToggleViewOnly)

        session.perform(.toggleViewOnly)
        #expect(session.inputManager.isViewOnly)
        #expect(!session.inputManager.isKeyboardCaptureEnabled)

        session.perform(.toggleViewOnly)
        #expect(!session.inputManager.isViewOnly)
        #expect(session.inputManager.isKeyboardCaptureEnabled)
        #expect(session.inputManager.isMouseCaptureEnabled)
        session.inputManager.stopFullInputCapture()
    }

    /// Turned off while a panel has input paused, capture starts once the panel closes.
    @Test func turningItOffBehindAPanelWaitsForThePanel() async {
        let (session, _) = makeSession()
        _ = await session.connect(to: Fixtures.device())
        session.setViewOnly(true)
        session.panels.show(.log)
        session.syncInputCaptureWithOverlays()

        session.setViewOnly(false)
        #expect(!session.inputManager.isKeyboardCaptureEnabled)

        session.panels.close()
        session.syncInputCaptureWithOverlays()
        #expect(session.inputManager.isKeyboardCaptureEnabled)
        #expect(session.inputManager.isMouseCaptureEnabled)
        session.inputManager.stopFullInputCapture()
    }

    /// A panel closing does not start capture while the window is view only.
    @Test func aPanelClosingKeepsViewOnly() async {
        let (session, _) = makeSession()
        _ = await session.connect(to: Fixtures.device())
        session.inputManager.startFullInputCapture()
        session.panels.show(.log)
        session.syncInputCaptureWithOverlays()
        session.setViewOnly(true)

        session.panels.close()
        session.syncInputCaptureWithOverlays()
        #expect(session.inputManager.isViewOnly)
        #expect(!session.inputManager.isKeyboardCaptureEnabled)
        #expect(!session.inputManager.isMouseCaptureEnabled)
    }

    @Test func aDisconnectEndsIt() async {
        let (session, _) = makeSession()
        _ = await session.connect(to: Fixtures.device())
        session.setViewOnly(true)
        session.disconnect()
        #expect(!session.inputManager.isViewOnly)
    }

    @Test func aNewConnectionStartsWithInputOn() async {
        let (session, _) = makeSession()
        _ = await session.connect(to: Fixtures.device())
        session.setViewOnly(true)
        // The device went away without a disconnect of the operator's.
        session.connection.connectedDevice = nil
        _ = await session.connect(to: Fixtures.device(host: "192.0.2.20"))
        #expect(!session.inputManager.isViewOnly)
    }

    /// Reconnect signing in again stays on the same device, so the window stays view only.
    @Test func aReconnectThatSignsInAgainKeepsIt() async {
        let (session, link) = makeSession()
        _ = await session.connect(to: Fixtures.device())
        session.setViewOnly(true)
        link.rejectsToken = true

        let outcome = await session.reconnect(reason: "Reconnect button")
        guard case .signedInAgain = outcome else {
            Issue.record("expected a sign-in, got \(outcome)")
            return
        }
        #expect(session.inputManager.isViewOnly)
    }

    // MARK: - Title and menu

    /// View only takes the title's note over the mouse's: the mouse sends nothing then.
    @Test func theTitleSaysViewOnly() {
        #expect(ConsoleTitle.inputNote(isViewOnly: true, isRelativeMouse: true, isPointerLocked: true)
                == ConsoleTitle.Note(text: "View only", tone: .secondary))
        #expect(ConsoleTitle.inputNote(isViewOnly: true, isRelativeMouse: false, isPointerLocked: false)?.text == "View only")
        #expect(ConsoleTitle.inputNote(isViewOnly: false, isRelativeMouse: false, isPointerLocked: false) == nil)
        let disconnected = ConsoleTitle(
            deviceName: "Rack 3",
            isConnected: false,
            phase: .live,
            slowReason: nil,
            isViewOnly: true,
            isRelativeMouse: false,
            isPointerLocked: false,
            connectedVia: nil,
            hidRoundTripMs: nil
        )
        #expect(disconnected.note == nil)
    }

    @Test func theMenuItemNeedsAConnectionToTurnItOn() {
        #expect(!ViewModeCommands.canToggleViewOnly(hasSession: false, isViewOnly: false, connectedDevice: nil))
        #expect(!ViewModeCommands.canToggleViewOnly(hasSession: true, isViewOnly: false, connectedDevice: nil))
        #expect(ViewModeCommands.canToggleViewOnly(hasSession: true, isViewOnly: false, connectedDevice: Fixtures.device()))
        #expect(ViewModeCommands.canToggleViewOnly(hasSession: true, isViewOnly: true, connectedDevice: nil))
    }
}
