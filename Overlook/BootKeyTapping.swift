import Foundation
import Combine

/// A key a target's firmware listens for while it boots: setup (Del, F2), the boot menu (F10,
/// F11, F12), or Esc. Tapping one is optional and only ever started by the operator.
enum BootKey: String, CaseIterable, Identifiable, Sendable {
    case delete
    case f2
    case f10
    case f11
    case f12
    case escape

    var id: String { rawValue }

    /// What the menus and the strip call it.
    var title: String {
        switch self {
        case .delete: return "Del"
        case .f2: return "F2"
        case .f10: return "F10"
        case .f11: return "F11"
        case .f12: return "F12"
        case .escape: return "Esc"
        }
    }

    /// The Mac key code that types it, which the HID path maps to the device's key name
    /// (`InputManager.glkvmKey(forMacKeyCode:isISOKeyboard:)`): forward Delete, F2, F10, F11, F12,
    /// Escape.
    var macKeyCode: UInt16 {
        switch self {
        case .delete: return 117
        case .f2: return 120
        case .f10: return 109
        case .f11: return 103
        case .f12: return 111
        case .escape: return 53
        }
    }

    /// Chosen when nothing is remembered for a device.
    static let defaultKey: BootKey = .delete
}

/// When each press and release of a tapping run is due: 4 taps a second for 15 seconds, each a
/// press held for 50 ms and then released. A tap is never left held: the release follows every
/// press, `stop()` releases a key that is down, and the run only ends with the key up.
///
/// Pure: the caller hands in the time, so a test drives it with a clock of its own.
struct BootKeyTapSchedule: Equatable {
    enum Step: Equatable {
        case press
        case release
    }

    static let tapsPerSecond = 4
    static let durationSeconds: TimeInterval = 15
    static let holdSeconds: TimeInterval = 0.05
    static var interval: TimeInterval { 1 / TimeInterval(tapsPerSecond) }
    static var totalTaps: Int { Int(durationSeconds) * tapsPerSecond }
    /// Clock readings a hair early still count as on time.
    private static let tolerance: TimeInterval = 1e-6

    let start: TimeInterval
    /// Presses sent so far.
    private(set) var tapsSent = 0
    private(set) var isKeyDown = false
    private var nextSlot = 0
    private var pressedAt: TimeInterval = 0
    private var isStopped = false

    init(start: TimeInterval) {
        self.start = start
    }

    var end: TimeInterval { start + Self.durationSeconds }

    /// The steps due at `now`, in order: a release whose hold is over, then the press of a slot
    /// that has come. Slots missed while the clock was away (a stalled run loop) are skipped, not
    /// made up in a burst.
    mutating func steps(at now: TimeInterval) -> [Step] {
        guard !isStopped else { return [] }
        var steps: [Step] = []
        if isKeyDown, now + Self.tolerance >= pressedAt + Self.holdSeconds || now + Self.tolerance >= end {
            isKeyDown = false
            steps.append(.release)
        }
        if !isKeyDown, nextSlot < Self.totalTaps, now + Self.tolerance < end {
            let due = start + TimeInterval(nextSlot) * Self.interval
            if now + Self.tolerance >= due {
                let current = Int(((now - start) / Self.interval + Self.tolerance).rounded(.down))
                nextSlot = max(nextSlot, min(current, Self.totalTaps - 1)) + 1
                isKeyDown = true
                pressedAt = now
                tapsSent += 1
                steps.append(.press)
            }
        }
        return steps
    }

    /// When the next step is due, after `now`; the run's end once no press is left.
    func nextStepTime(after now: TimeInterval) -> TimeInterval {
        if isKeyDown {
            return min(pressedAt + Self.holdSeconds, end)
        }
        if nextSlot < Self.totalTaps {
            return start + TimeInterval(nextSlot) * Self.interval
        }
        return end
    }

    /// The run is over: the 15 seconds are up (or it was stopped) and the key is up.
    func isFinished(at now: TimeInterval) -> Bool {
        isStopped || (!isKeyDown && now + Self.tolerance >= end)
    }

    /// Whole seconds left, rounded up, for the strip.
    func secondsLeft(at now: TimeInterval) -> Int {
        max(0, Int((end - now - Self.tolerance).rounded(.up)))
    }

    /// Ends the run early. A key that is down is released.
    mutating func stop() -> [Step] {
        isStopped = true
        guard isKeyDown else { return [] }
        isKeyDown = false
        return [.release]
    }
}

/// The boot key chosen for each KVM on this Mac, in `AppEnvironment.defaults`: one dictionary
/// from the saved device's id (`KVMDevice.id`, "saved-…") to the key (`BootKey.rawValue`), the way
/// Fit this Mac keeps its entry per device.
@MainActor
final class BootKeyPreferences {
    nonisolated static let defaultsKey = "overlook.boot_key.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    private var keys: [String: String] {
        (defaults.dictionary(forKey: Self.defaultsKey) as? [String: String]) ?? [:]
    }

    /// The key last chosen for the device `deviceID`; Del when none has been.
    func key(forDeviceID deviceID: String) -> BootKey {
        keys[deviceID].flatMap(BootKey.init(rawValue:)) ?? .defaultKey
    }

    func remember(_ key: BootKey, forDeviceID deviceID: String) {
        var keys = keys
        guard keys[deviceID] != key.rawValue else { return }
        keys[deviceID] = key.rawValue
        defaults.set(keys, forKey: Self.defaultsKey)
    }
}

/// Taps a boot key on the target for one session: started only by the operator (the No Signal
/// overlay's button or Keyboard › Tap Boot Key), it presses and releases the key 4 times a second
/// for 15 seconds over the session's HID path. It stops early when the operator clicks Stop,
/// presses a key of their own, or the session disconnects; starting again restarts the 15
/// seconds. The key chosen is remembered per KVM.
@MainActor
final class BootKeyTapper: ObservableObject {
    /// Why a run ended, for the log.
    enum StopReason: Equatable {
        case finished
        case operatorStopped
        case operatorKey
        case disconnected
        case restarted
        case viewOnly

        var logText: String {
            switch self {
            case .finished: return "15 s elapsed"
            case .operatorStopped: return "stopped by the operator"
            case .operatorKey: return "the operator pressed a key"
            case .disconnected: return "the session disconnected"
            case .restarted: return "started again"
            case .viewOnly: return "the window became view only"
            }
        }
    }

    /// The key the button and menus tap: the one remembered for the connected device.
    @Published private(set) var selectedKey: BootKey = .defaultKey
    /// The key being tapped; nil while idle.
    @Published private(set) var tappingKey: BootKey?
    /// Whole seconds left in the run, for the strip.
    @Published private(set) var secondsLeft = 0

    var isTapping: Bool { tappingKey != nil }

    /// False while the session's window is view only: nothing may be tapped on the target then,
    /// so `start` does nothing. The input manager keeps it in step (`InputManager.setViewOnly`).
    @Published var isStartAllowed = true

    /// Sends one press (true) or release (false) of the key over the session's HID path. The
    /// input manager points it at its own key path.
    var send: ((BootKey, Bool) -> Void)?
    /// The clock and the wait between steps. Tests replace both, so a run takes no real time.
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var sleep: (TimeInterval) async -> Void = { seconds in
        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }

    private let preferences: BootKeyPreferences
    private let log: SessionLog?
    /// The saved device whose key is shown and remembered; nil for none or one not saved, whose
    /// choice lasts only as long as the session.
    private var deviceID: String?
    private var schedule: BootKeyTapSchedule?
    /// Bumped by every start and stop, so a run loop left over from an earlier run stands down.
    private var generation = 0
    /// The run loop of the current run. Internal so a test can wait for it.
    private(set) var runTask: Task<Void, Never>?

    init(preferences: BootKeyPreferences, log: SessionLog? = nil) {
        self.preferences = preferences
        self.log = log
    }

    /// The session is now on `device` (nil: none). Shows the key remembered for it.
    func setDevice(id: String?, isSaved: Bool) {
        let savedID = isSaved ? id : nil
        guard savedID != deviceID || id == nil else { return }
        deviceID = savedID
        selectedKey = savedID.map(preferences.key(forDeviceID:)) ?? .defaultKey
    }

    /// Chooses the key the button taps, and remembers it for the device. Does not start tapping.
    func select(_ key: BootKey) {
        selectedKey = key
        if let deviceID {
            preferences.remember(key, forDeviceID: deviceID)
        }
    }

    /// Starts tapping `key` (the selected key when nil), choosing it too. A run in progress is
    /// stopped first, so starting again restarts the 15 seconds.
    func start(_ key: BootKey? = nil) {
        if let key {
            select(key)
        }
        guard isStartAllowed else { return }
        if isTapping {
            stop(.restarted)
        }
        let tapped = selectedKey
        generation += 1
        let runGeneration = generation
        schedule = BootKeyTapSchedule(start: now())
        tappingKey = tapped
        secondsLeft = Int(BootKeyTapSchedule.durationSeconds)
        log?.notice(
            .hid,
            "Tapping \(tapped.title) on the target: \(BootKeyTapSchedule.tapsPerSecond) taps a second "
                + "for \(Int(BootKeyTapSchedule.durationSeconds)) s"
        )
        runTask = Task { @MainActor [weak self] in
            await self?.run(generation: runGeneration)
        }
    }

    /// Ends a run early, releasing the key if it is down. Does nothing while idle.
    func stop(_ reason: StopReason = .operatorStopped) {
        guard let key = tappingKey, var schedule else { return }
        generation += 1
        for step in schedule.stop() {
            emit(step, key: key)
        }
        finish(key: key, schedule: schedule, reason: reason)
    }

    /// The operator pressed a key of their own on the target: tapping gives way to it. The
    /// release goes out before their key does.
    func operatorPressedKey() {
        stop(.operatorKey)
    }

    /// The label of the overlay's button: what clicking it does.
    static func buttonTitle(key: BootKey, isTapping: Bool) -> String {
        isTapping ? "Stop tapping \(key.title)" : "Tap \(key.title)"
    }

    /// The strip's text while a run is in progress.
    static func stripText(key: BootKey, secondsLeft: Int) -> String {
        "Tapping \(key.title) · \(secondsLeft) s left"
    }

    /// The overlay button's title for the current state.
    var buttonTitle: String {
        Self.buttonTitle(key: tappingKey ?? selectedKey, isTapping: isTapping)
    }

    private func run(generation: Int) async {
        while generation == self.generation, var schedule = self.schedule, let key = tappingKey {
            let time = now()
            let steps = schedule.steps(at: time)
            // Stored before the steps go out: a step's send can stop or restart the run.
            self.schedule = schedule
            for step in steps {
                emit(step, key: key)
                guard generation == self.generation else { return }
            }
            let left = schedule.secondsLeft(at: time)
            if secondsLeft != left {
                secondsLeft = left
            }
            if schedule.isFinished(at: time) {
                self.generation += 1
                finish(key: key, schedule: schedule, reason: .finished)
                return
            }
            await sleep(max(0, schedule.nextStepTime(after: time) - time))
            if Task.isCancelled { return }
        }
    }

    private func emit(_ step: BootKeyTapSchedule.Step, key: BootKey) {
        send?(key, step == .press)
    }

    private func finish(key: BootKey, schedule: BootKeyTapSchedule, reason: StopReason) {
        self.schedule = nil
        tappingKey = nil
        secondsLeft = 0
        runTask?.cancel()
        runTask = nil
        log?.notice(.hid, "Stopped tapping \(key.title) after \(schedule.tapsSent) taps: \(reason.logText)")
    }
}
