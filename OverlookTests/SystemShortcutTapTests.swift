import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import Overlook

/// Settings › Input › "Send macOS shortcuts to the target": an event tap, there only while this
/// window's keys are going to the target, that hands every key to the same key path the local
/// monitor uses and keeps it from macOS.
@MainActor
@Suite("macOS shortcuts: when the tap is wanted")
struct SystemShortcutTapPolicyTests {
    @Test func theTapNeedsEverythingAtOnce() {
        #expect(SystemShortcutTapPolicy.wantsTap(isEnabled: true, isAccessAllowed: true, isAppActive: true, isWindowKey: true, isCapturingKeys: true, isViewOnly: false))
        // Each one missing is enough to go without it.
        #expect(!SystemShortcutTapPolicy.wantsTap(isEnabled: false, isAccessAllowed: true, isAppActive: true, isWindowKey: true, isCapturingKeys: true, isViewOnly: false))
        #expect(!SystemShortcutTapPolicy.wantsTap(isEnabled: true, isAccessAllowed: false, isAppActive: true, isWindowKey: true, isCapturingKeys: true, isViewOnly: false))
        #expect(!SystemShortcutTapPolicy.wantsTap(isEnabled: true, isAccessAllowed: true, isAppActive: false, isWindowKey: true, isCapturingKeys: true, isViewOnly: false))
        #expect(!SystemShortcutTapPolicy.wantsTap(isEnabled: true, isAccessAllowed: true, isAppActive: true, isWindowKey: false, isCapturingKeys: true, isViewOnly: false))
        #expect(!SystemShortcutTapPolicy.wantsTap(isEnabled: true, isAccessAllowed: true, isAppActive: true, isWindowKey: true, isCapturingKeys: false, isViewOnly: false))
        #expect(!SystemShortcutTapPolicy.wantsTap(isEnabled: true, isAccessAllowed: true, isAppActive: true, isWindowKey: true, isCapturingKeys: true, isViewOnly: true))
    }

    @Test func anOpenMenuKeepsItsKeys() {
        #expect(SystemShortcutTapPolicy.takesEvent(isAppActive: true, isWindowKey: true, isCapturingKeys: true, isViewOnly: false, isMenuOpen: false))
        #expect(!SystemShortcutTapPolicy.takesEvent(isAppActive: true, isWindowKey: true, isCapturingKeys: true, isViewOnly: false, isMenuOpen: true))
        #expect(!SystemShortcutTapPolicy.takesEvent(isAppActive: false, isWindowKey: true, isCapturingKeys: true, isViewOnly: false, isMenuOpen: false))
    }

    @Test func aTapMacOSTurnedOffIsTurnedBackOn() {
        #expect(SystemShortcutTapPolicy.isTapDisabledNotice(.tapDisabledByTimeout))
        #expect(SystemShortcutTapPolicy.isTapDisabledNotice(.tapDisabledByUserInput))
        #expect(!SystemShortcutTapPolicy.isTapDisabledNotice(.keyDown))
    }

    @Test func theTapAsksForKeysAndModifiersOnly() {
        let mask = SystemShortcutTapPolicy.eventMask
        for type: CGEventType in [.keyDown, .keyUp, .flagsChanged] {
            #expect(mask & (CGEventMask(1) << type.rawValue) != 0)
        }
        for type: CGEventType in [.leftMouseDown, .mouseMoved, .scrollWheel] {
            #expect(mask & (CGEventMask(1) << type.rawValue) == 0)
        }
    }

    @Test func theSettingIsStoredWithTheOtherInputSettings() {
        let scratch = ScratchDefaults()
        let preferences = InputPreferences(defaults: scratch.defaults)
        #expect(!preferences.sendsSystemShortcuts)
        preferences.sendsSystemShortcuts = true
        #expect(scratch.defaults.bool(forKey: "overlook.input.sendSystemShortcuts"))
        #expect(InputPreferences(defaults: scratch.defaults).sendsSystemShortcuts)
        #expect(SettingsTab.input.storedKeys.contains(InputPreferences.Keys.sendsSystemShortcuts))
    }

    @Test func theSettingsText() {
        #expect(SystemShortcutsSettingsText.toggle == "Send macOS shortcuts to the target")
        #expect(SystemShortcutsSettingsText.footer == "While keys are going to the target, ⌘Tab, ⌘Space, Mission Control and ⇧⌘3/4/5 go to the target instead of this Mac. Overlook's own shortcuts below still stay here. Power, Touch ID and password fields can't be caught.")
    }
}

/// A tap that installs nothing, and says what it was asked to do.
@MainActor
final class FakeShortcutTap: SystemShortcutTapping {
    var isInstalled = false
    var handle: ((CGEvent) -> Bool)?
    var onReenabled: (() -> Void)?
    /// Makes `install` fail, as macOS does without Accessibility access.
    var refuses = false
    private(set) var installs = 0
    private(set) var removals = 0

    func install() -> Bool {
        installs += 1
        guard !refuses else { return false }
        isInstalled = true
        return true
    }

    func remove() {
        removals += 1
        isInstalled = false
    }
}

@MainActor
@Suite("macOS shortcuts: through the input manager")
struct SystemShortcutTapInputTests {
    static let window = 9_501
    let scratch = ScratchDefaults()
    let log = SessionLog(destination: .inMemory())
    let input: InputManager
    let tap = FakeShortcutTap()
    let state = State()

    @MainActor
    final class State {
        var trusted = true
        var active = true
        var sent: [InputManager.SentInput] = []
        var shortcuts: [InputManager.LocalShortcut] = []
        var quits = 0
    }

    init() {
        input = InputManager(defaults: scratch.defaults, log: log)
        input.shortcutLayouts = FakeShortcutLayouts.us
        input.opensHIDSocket = false
        let state = self.state
        input.isAccessibilityTrusted = { state.trusted }
        input.isAppActive = { state.active }
        input.sentInputObserver = { state.sent.append($0) }
        input.onLocalShortcut = { state.shortcuts.append($0) }
        input.terminateApp = { state.quits += 1 }
        input.systemShortcutTap = tap
    }

    /// The setting on, keys going to the target, the window key.
    private func capturing() {
        input.inputPreferences.sendsSystemShortcuts = true
        input.startKeyboardCapture()
        input.windowDidBecomeKey(windowNumber: Self.window)
    }

    private static func key(_ keyCode: CGKeyCode, down: Bool, _ flags: CGEventFlags = []) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: down)!
        event.flags = flags
        return event
    }

    private static func modifier(_ keyCode: CGKeyCode, _ flags: CGEventFlags) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true)!
        event.type = .flagsChanged
        event.flags = flags
        return event
    }

    /// Left ⌘ (the device-dependent bit macOS sets for it, and ⌘ itself).
    static let leftCommand = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x0008)

    private func send(_ event: CGEvent) -> Bool {
        tap.handle?(event) ?? false
    }

    @Test func theTapIsThereOnlyWhileKeysGoToTheTarget() {
        #expect(!tap.isInstalled)
        capturing()
        #expect(tap.isInstalled)

        input.stopKeyboardCapture()
        #expect(!tap.isInstalled)
        input.startKeyboardCapture()
        #expect(tap.isInstalled)

        input.windowDidResignKey()
        #expect(!tap.isInstalled)
        input.windowDidBecomeKey(windowNumber: Self.window)
        #expect(tap.isInstalled)

        input.setViewOnly(true)
        #expect(!tap.isInstalled)
        input.setViewOnly(false)
        input.startKeyboardCapture()
        #expect(tap.isInstalled)

        input.inputPreferences.sendsSystemShortcuts = false
        #expect(!tap.isInstalled)
        input.stopKeyboardCapture()
    }

    @Test func offByDefault() {
        input.startKeyboardCapture()
        input.windowDidBecomeKey(windowNumber: Self.window)
        #expect(!tap.isInstalled)
        #expect(tap.installs == 0)
        input.stopKeyboardCapture()
    }

    /// Without Accessibility access there is no tap. Once access is given, the window coming
    /// forward again installs it.
    @Test func accessGivenLaterIsPickedUpWhenTheWindowComesForward() {
        state.trusted = false
        capturing()
        #expect(!tap.isInstalled)
        #expect(tap.installs == 0)

        state.trusted = true
        input.windowDidResignKey()
        input.windowDidBecomeKey(windowNumber: Self.window)
        #expect(tap.isInstalled)
        input.stopKeyboardCapture()
    }

    @Test func aRefusedTapIsLoggedOnce() async throws {
        tap.refuses = true
        capturing()
        input.windowDidResignKey()
        input.windowDidBecomeKey(windowNumber: Self.window)
        #expect(tap.installs == 2)
        #expect(!tap.isInstalled)
        let refusals = { log.store.events(in: .allDevices).filter { $0.message.contains("refused the event tap") }.count }
        #expect(await waitUntil { refusals() >= 1 })
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(refusals() == 1)
        input.stopKeyboardCapture()
    }

    /// ⌘Tab reaches the target as Meta+Tab, and macOS never sees it.
    @Test func commandTabGoesToTheTarget() {
        capturing()
        #expect(send(Self.modifier(55, Self.leftCommand)))
        #expect(send(Self.key(48, down: true, Self.leftCommand)))
        #expect(send(Self.key(48, down: false, Self.leftCommand)))
        #expect(send(Self.modifier(55, [])))
        #expect(state.sent == [.key(55, isDown: true), .key(48, isDown: true), .key(48, isDown: false), .key(55, isDown: false)])
        input.stopKeyboardCapture()
    }

    /// Overlook's own chords still stay here: ⌘Q quits, ⇧⌘M is view only's.
    @Test func overlooksChordsStillWork() {
        capturing()
        #expect(send(Self.key(12, down: true, .maskCommand)))
        #expect(state.quits == 1)
        #expect(send(Self.key(46, down: true, [.maskCommand, .maskShift])))
        #expect(state.shortcuts == [.toggleViewOnly])
        #expect(state.sent.isEmpty)
        input.stopKeyboardCapture()
    }

    @Test func keysAreLeftAloneWhileTheyAreNotTheTargets() {
        capturing()
        state.active = false
        #expect(!send(Self.key(0, down: true)))
        state.active = true
        input.stopKeyboardCapture()
        #expect(!send(Self.key(0, down: true)))
        #expect(state.sent.isEmpty)
    }

    /// A menu being tracked gets its keys. The probe is a modifier change of a key that is no
    /// modifier, which sends nothing either way.
    @Test func anOpenMenuGetsItsKeys() async {
        capturing()
        let probe = Self.modifier(0, [])
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu())
        #expect(await waitUntil { !send(probe) })
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: NSMenu())
        #expect(await waitUntil { send(probe) })
        #expect(state.sent.isEmpty)
        input.stopKeyboardCapture()
    }

    @Test func aTapTurnedBackOnIsLogged() async {
        capturing()
        tap.onReenabled?()
        #expect(await waitUntil { log.store.events(in: .allDevices).contains { $0.message.contains("turned the shortcut event tap off") } })
        input.stopKeyboardCapture()
    }

    @Test func swappingTheTapRemovesTheOldOne() {
        capturing()
        let other = FakeShortcutTap()
        input.systemShortcutTap = other
        #expect(!tap.isInstalled)
        #expect(other.isInstalled)
        input.stopKeyboardCapture()
    }
}

@MainActor
@Suite("macOS shortcuts: Accessibility access")
struct AccessibilityAccessTests {
    @Test func theStatusFollowsMacOS() {
        var trusted = false
        let model = AccessibilityAccessModel(isTrusted: { trusted })
        #expect(!model.isAllowed)
        trusted = true
        model.refresh()
        #expect(model.isAllowed)
        #expect(AccessibilityAccessModel.settingsURL.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }
}
