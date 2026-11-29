import AppKit
import Foundation
import Testing
@testable import Overlook

/// When the presses and releases of a run are due, on their own.
@Suite("Boot key tap schedule")
struct BootKeyTapScheduleTests {
    @Test func aRunIsSixtyTapsOverFifteenSeconds() {
        #expect(BootKeyTapSchedule.totalTaps == 60)
        #expect(BootKeyTapSchedule.interval == 0.25)
    }

    @Test func aPressIsReleasedAfterItsHold() {
        var schedule = BootKeyTapSchedule(start: 10)
        #expect(schedule.steps(at: 10) == [.press])
        #expect(schedule.isKeyDown)
        #expect(abs(schedule.nextStepTime(after: 10) - 10.05) < 1e-9)
        #expect(schedule.steps(at: 10.02) == [])
        #expect(schedule.steps(at: 10.05) == [.release])
        #expect(schedule.nextStepTime(after: 10.05) == 10.25)
    }

    @Test func missedSlotsAreSkippedNotBurst() {
        var schedule = BootKeyTapSchedule(start: 0)
        _ = schedule.steps(at: 0)
        // The clock was away for a second: one release and one press, not four presses.
        #expect(schedule.steps(at: 1.0) == [.release, .press])
        #expect(schedule.tapsSent == 2)
        _ = schedule.steps(at: 1.05)
        #expect(schedule.nextStepTime(after: 1.05) == 1.25)
    }

    @Test func stoppingReleasesAKeyThatIsDown() {
        var down = BootKeyTapSchedule(start: 0)
        _ = down.steps(at: 0)
        #expect(down.stop() == [.release])
        #expect(down.steps(at: 0.25) == [])
        #expect(down.isFinished(at: 0.25))

        var up = BootKeyTapSchedule(start: 0)
        _ = up.steps(at: 0)
        _ = up.steps(at: 0.05)
        #expect(up.stop() == [])
    }

    @Test func theRunEndsWithTheKeyUp() {
        var schedule = BootKeyTapSchedule(start: 0)
        // A press still held at the end is released then, whatever its hold.
        _ = schedule.steps(at: 14.99)
        #expect(schedule.isKeyDown)
        #expect(!schedule.isFinished(at: 15))
        #expect(schedule.steps(at: 15) == [.release])
        #expect(schedule.isFinished(at: 15))
    }

    @Test func secondsLeftCountDown() {
        let schedule = BootKeyTapSchedule(start: 0)
        #expect(schedule.secondsLeft(at: 0) == 15)
        #expect(schedule.secondsLeft(at: 3.5) == 12)
        #expect(schedule.secondsLeft(at: 4) == 11)
        #expect(schedule.secondsLeft(at: 15) == 0)
    }
}

/// A run of the tapper on a clock of the test's own: each wait moves the clock on at once.
@MainActor
final class TapHarness {
    struct Sent: Equatable {
        let time: TimeInterval
        let key: BootKey
        let isDown: Bool
    }

    let scratch = ScratchDefaults()
    var now: TimeInterval = 100
    var sent: [Sent] = []
    /// Called after each send is recorded.
    var onSend: ((Sent) -> Void)?
    let tapper: BootKeyTapper

    init() {
        tapper = BootKeyTapper(preferences: BootKeyPreferences(defaults: scratch.defaults))
        tapper.now = { [unowned self] in self.now }
        tapper.sleep = { [unowned self] seconds in self.now += seconds }
        tapper.send = { [unowned self] key, isDown in
            let entry = Sent(time: self.now, key: key, isDown: isDown)
            self.sent.append(entry)
            self.onSend?(entry)
        }
    }

    var presses: [Sent] { sent.filter(\.isDown) }
    var releases: [Sent] { sent.filter { !$0.isDown } }

    /// Waits for the run, and for any run started in its place, to end.
    func runToEnd() async {
        await waitForRuns(of: tapper)
    }
}

/// Waits until `tapper`'s run, and any run started in its place, has ended.
@MainActor
func waitForRuns(of tapper: BootKeyTapper) async {
    while let task = tapper.runTask {
        await task.value
        if tapper.runTask == task { break }
    }
}

private func approximately(_ a: TimeInterval, _ b: TimeInterval) -> Bool {
    abs(a - b) < 1e-6
}

@MainActor
@Suite("Boot key tapper")
struct BootKeyTapperTests {
    @Test func aRunTapsFourTimesASecondForFifteenSecondsAndEndsUp() async {
        let harness = TapHarness()
        harness.tapper.start(.f2)
        #expect(harness.tapper.tappingKey == .f2)
        await harness.runToEnd()

        #expect(harness.presses.count == 60)
        #expect(harness.releases.count == 60)
        #expect(harness.sent.allSatisfy { $0.key == .f2 })
        // Press, release, press, release, …: never two presses without a release between.
        for (index, entry) in harness.sent.enumerated() {
            #expect(entry.isDown == index.isMultiple(of: 2))
        }
        for (index, press) in harness.presses.enumerated() {
            #expect(approximately(press.time, 100 + Double(index) * 0.25))
            #expect(approximately(harness.releases[index].time, press.time + 0.05))
        }
        #expect(harness.sent.last?.isDown == false)
        #expect(approximately(harness.now, 115))
        #expect(!harness.tapper.isTapping)
        #expect(harness.tapper.secondsLeft == 0)
    }

    @Test func stopReleasesTheKeyAtOnce() async {
        let harness = TapHarness()
        harness.onSend = { [unowned harness] sent in
            if sent.isDown, harness.presses.count == 10 {
                harness.tapper.stop()
            }
        }
        harness.tapper.start(.delete)
        await harness.runToEnd()

        #expect(harness.presses.count == 10)
        #expect(harness.releases.count == 10)
        #expect(harness.sent.last?.isDown == false)
        #expect(harness.sent.last?.time == harness.presses.last?.time)
        #expect(!harness.tapper.isTapping)
    }

    @Test func theOperatorsOwnKeyStopsIt() async {
        let harness = TapHarness()
        harness.onSend = { [unowned harness] sent in
            // Between taps: the key is already up, so nothing more is sent.
            if !sent.isDown, harness.releases.count == 4 {
                harness.tapper.operatorPressedKey()
            }
        }
        harness.tapper.start(.escape)
        await harness.runToEnd()

        #expect(harness.presses.count == 4)
        #expect(harness.releases.count == 4)
        #expect(!harness.tapper.isTapping)
    }

    @Test func startingAgainRestartsTheFifteenSeconds() async {
        let harness = TapHarness()
        var restarted = false
        harness.onSend = { [unowned harness] sent in
            if sent.isDown, sent.key == .f2, harness.presses.count == 5, !restarted {
                restarted = true
                harness.tapper.start(.f10)
            }
        }
        harness.tapper.start(.f2)
        await harness.runToEnd()

        let f2 = harness.sent.filter { $0.key == .f2 }
        let f10 = harness.sent.filter { $0.key == .f10 }
        #expect(f2.filter(\.isDown).count == 5)
        #expect(f2.last?.isDown == false)
        #expect(f10.filter(\.isDown).count == 60)
        #expect(f10.last?.isDown == false)
        // The fifth F2 press came at 101; the new run's 15 seconds count from there.
        #expect(approximately(f10.first?.time ?? 0, 101))
        #expect(approximately(harness.now, 116))
        #expect(harness.tapper.selectedKey == .f10)
    }

    @Test func stopWhileIdleSendsNothing() {
        let harness = TapHarness()
        harness.tapper.stop()
        harness.tapper.operatorPressedKey()
        #expect(harness.sent.isEmpty)
    }

    @Test func choosingAKeyDoesNotStartTapping() {
        let harness = TapHarness()
        harness.tapper.select(.f11)
        #expect(harness.tapper.selectedKey == .f11)
        #expect(!harness.tapper.isTapping)
        #expect(harness.sent.isEmpty)
    }

    // MARK: Labels

    @Test func buttonAndStripText() {
        #expect(BootKeyTapper.buttonTitle(key: .delete, isTapping: false) == "Tap Del")
        #expect(BootKeyTapper.buttonTitle(key: .f12, isTapping: true) == "Stop tapping F12")
        #expect(BootKeyTapper.stripText(key: .f2, secondsLeft: 11) == "Tapping F2 · 11 s left")
        #expect(BootKey.allCases.map(\.title) == ["Del", "F2", "F10", "F11", "F12", "Esc"])
    }

    @Test func theButtonTitleFollowsTheRun() async {
        let harness = TapHarness()
        #expect(harness.tapper.buttonTitle == "Tap Del")
        var titles: [String] = []
        harness.onSend = { [unowned harness] sent in
            if sent.isDown, harness.presses.count == 1 {
                titles.append(harness.tapper.buttonTitle)
                // Choosing another key mid-run keeps the label on the key being tapped.
                harness.tapper.select(.escape)
                titles.append(harness.tapper.buttonTitle)
                harness.tapper.stop()
            }
        }
        harness.tapper.start(.f10)
        await harness.runToEnd()
        #expect(titles == ["Stop tapping F10", "Stop tapping F10"])
        #expect(harness.tapper.buttonTitle == "Tap Esc")
    }

    // MARK: The key remembered per KVM

    @Test func delIsTheDefault() {
        let scratch = ScratchDefaults()
        let preferences = BootKeyPreferences(defaults: scratch.defaults)
        #expect(preferences.key(forDeviceID: "saved-a") == .delete)
        let tapper = BootKeyTapper(preferences: preferences)
        tapper.setDevice(id: "saved-a", isSaved: true)
        #expect(tapper.selectedKey == .delete)
    }

    @Test func eachSavedDeviceRemembersItsKey() {
        let scratch = ScratchDefaults()
        let tapper = BootKeyTapper(preferences: BootKeyPreferences(defaults: scratch.defaults))
        tapper.setDevice(id: "saved-a", isSaved: true)
        tapper.select(.f2)
        tapper.setDevice(id: "saved-b", isSaved: true)
        #expect(tapper.selectedKey == .delete)
        tapper.start(.f12)
        tapper.stop()

        // A later session, on the same defaults.
        let later = BootKeyTapper(preferences: BootKeyPreferences(defaults: scratch.defaults))
        later.setDevice(id: "saved-a", isSaved: true)
        #expect(later.selectedKey == .f2)
        later.setDevice(id: "saved-b", isSaved: true)
        #expect(later.selectedKey == .f12)
        later.setDevice(id: nil, isSaved: false)
        #expect(later.selectedKey == .delete)
    }

    @Test func aDeviceNotSavedKeepsItsKeyOnlyForTheSession() {
        let scratch = ScratchDefaults()
        let tapper = BootKeyTapper(preferences: BootKeyPreferences(defaults: scratch.defaults))
        tapper.setDevice(id: "manual-x", isSaved: false)
        tapper.select(.f11)
        #expect(tapper.selectedKey == .f11)
        #expect(scratch.defaults.dictionary(forKey: BootKeyPreferences.defaultsKey) == nil)
    }

    @Test func theKeyboardMenuNeedsAConnectedSession() {
        #expect(!KeyboardCommands.isAvailable(hasSession: false, connectedDevice: nil))
        #expect(!KeyboardCommands.isAvailable(hasSession: true, connectedDevice: nil))
        #expect(KeyboardCommands.isAvailable(hasSession: true, connectedDevice: Fixtures.device()))
    }
}

/// Tapping through the session's input manager: its presses go out on the HID path like any key,
/// and it gives way to the operator's own key and to a disconnect.
@MainActor
@Suite("Boot key tapping through input")
struct BootKeyInputTests {
    static let window = 9_202
    let scratch = ScratchDefaults()
    let input: InputManager
    let recorder: Recorder

    @MainActor
    final class Recorder {
        var sent: [InputManager.SentInput] = []
        var now: TimeInterval = 0
        var onSend: ((InputManager.SentInput) -> Void)?
    }

    init() {
        input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        input.transportMode = .webRTC
        let recorder = Recorder()
        self.recorder = recorder
        input.sentInputObserver = { sent in
            recorder.sent.append(sent)
            recorder.onSend?(sent)
        }
        input.bootKeys.now = { recorder.now }
        input.bootKeys.sleep = { recorder.now += $0 }
    }

    private static func key(_ type: NSEvent.EventType, _ keyCode: UInt16) -> NSEvent {
        NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: Self.window,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    @Test func pressesGoOutAsTheKeysKeyCode() async {
        recorder.onSend = { [weak input, recorder] _ in
            if recorder.sent.count == 4 { input?.bootKeys.stop() }
        }
        input.bootKeys.start(.f2)
        await waitForRuns(of: input.bootKeys)
        #expect(recorder.sent == [
            .key(120, isDown: true), .key(120, isDown: false),
            .key(120, isDown: true), .key(120, isDown: false),
        ])
    }

    @Test func theOperatorsKeyStopsTappingAndStillGoesThrough() async {
        input.startKeyboardCapture()
        input.windowDidBecomeKey(windowNumber: Self.window)
        var pressed = false
        recorder.onSend = { [weak input, recorder] sent in
            // Mid-hold of the second press.
            if sent == .key(117, isDown: true), recorder.sent.filter({ $0 == .key(117, isDown: true) }).count == 2, !pressed {
                pressed = true
                _ = input?.routeMonitoredKeyEvent(Self.key(.keyDown, 0))
            }
        }
        input.bootKeys.start(.delete)
        await waitForRuns(of: input.bootKeys)
        _ = input.routeMonitoredKeyEvent(Self.key(.keyUp, 0))
        input.stopKeyboardCapture()

        #expect(recorder.sent == [
            .key(117, isDown: true), .key(117, isDown: false),
            .key(117, isDown: true), .key(117, isDown: false),
            .key(0, isDown: true), .key(0, isDown: false),
        ])
        #expect(!input.bootKeys.isTapping)
    }

    @Test func aDisconnectStopsTappingWithTheKeyUp() async {
        recorder.onSend = { [weak input, recorder] sent in
            if sent == .key(111, isDown: true), recorder.sent.count == 3 {
                input?.setGLKVMClient(nil)
            }
        }
        input.bootKeys.start(.f12)
        await waitForRuns(of: input.bootKeys)
        #expect(recorder.sent == [
            .key(111, isDown: true), .key(111, isDown: false),
            .key(111, isDown: true), .key(111, isDown: false),
        ])
        #expect(!input.bootKeys.isTapping)
    }
}

/// Keyboard › macOS Shortcuts Go to Target: the same setting as Settings › Input's switch.
@MainActor
@Suite("Keyboard menu: macOS Shortcuts Go to Target")
struct KeyboardMenuMacOSShortcutsTests {
    @Test func turningItOnSetsTheSettingAndAsksForAccessWhenThereIsNone() {
        let scratch = ScratchDefaults()
        let preferences = InputPreferences(defaults: scratch.defaults)
        var asked = 0
        KeyboardCommands.setSendsMacOSShortcuts(true, preferences: preferences, isTrusted: { false }, requestAccess: { asked += 1 })
        #expect(preferences.sendsSystemShortcuts)
        #expect(scratch.defaults.bool(forKey: InputPreferences.Keys.sendsSystemShortcuts))
        #expect(asked == 1)
    }

    @Test func turningItOnWithAccessAsksNothing() {
        let scratch = ScratchDefaults()
        let preferences = InputPreferences(defaults: scratch.defaults)
        var asked = 0
        KeyboardCommands.setSendsMacOSShortcuts(true, preferences: preferences, isTrusted: { true }, requestAccess: { asked += 1 })
        #expect(preferences.sendsSystemShortcuts)
        #expect(asked == 0)
    }

    @Test func turningItOffAsksNothing() {
        let scratch = ScratchDefaults()
        let preferences = InputPreferences(defaults: scratch.defaults)
        preferences.sendsSystemShortcuts = true
        var asked = 0
        KeyboardCommands.setSendsMacOSShortcuts(false, preferences: preferences, isTrusted: { false }, requestAccess: { asked += 1 })
        #expect(!preferences.sendsSystemShortcuts)
        #expect(asked == 0)
    }

    @Test func theTitle() {
        #expect(KeyboardCommands.macOSShortcutsTitle == "macOS Shortcuts Go to Target")
    }
}
