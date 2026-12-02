import AppKit
import Combine
import UserNotifications

// macOS notifications: what each event says, whether one is sent, asking macOS for permission,
// and bringing the KVM's window forward when one is clicked. One is sent only while the operator
// isn't looking at that KVM's window, so nothing the window already shows is repeated in the
// corner of the screen. Producers (the stream, input, the Files panel, and later the time-lapse
// and the KVM's own downloads) hand an `OverlookNotificationEvent` to their session's `notify`,
// which adds the KVM's name and its window and passes it to `OverlookNotifier`.

// MARK: - Events

/// The events with a switch of their own under Settings › General › Notifications, in the order
/// they are listed there.
enum NotificationKind: String, CaseIterable, Identifiable {
    case pictureBack
    case disconnect
    case typing
    case transfer
    case timeLapse

    var id: String { rawValue }

    var settingTitle: String {
        switch self {
        case .pictureBack: return "The target's picture comes back after No Signal"
        case .disconnect: return "A KVM disconnects while you're in another app or window"
        case .typing: return "A long paste or snippet finishes"
        case .transfer: return "An upload or KVM download finishes or fails"
        case .timeLapse: return "A time-lapse finishes"
        }
    }

    /// Every event is on until turned off, except the time-lapse's.
    var isOnByDefault: Bool { self != .timeLapse }

    var defaultsKey: String { "overlook.notifications.\(rawValue)" }
}

/// How a paste, a snippet, a transfer or a time-lapse ended.
enum JobOutcome: Equatable {
    case finished
    /// Stopped by the operator, or by a disconnect or view only. Nothing is sent for it: the
    /// operator stopped it, or the disconnect has a notification of its own.
    case stopped
    case failed(String)

    var isStopped: Bool { self == .stopped }
}

/// Something Overlook can send a notification about.
enum OverlookNotificationEvent: Equatable {
    /// The target's picture came back after the session's No Signal state lasted this long.
    case pictureBack(noSignalFor: TimeInterval)
    /// The stream dropped without the operator asking, and Overlook is reconnecting. `reason` is
    /// the one the video's "Connection Lost" notice shows.
    case connectionLost(reason: String?)
    /// The automatic reconnect stopped trying; the video's Reconnect button is left for the
    /// operator.
    case reconnectGaveUp(reason: String?)
    /// A paste longer than `InputManager.largePasteThreshold`, or any snippet, ended.
    case typing(Typing, JobOutcome)
    /// A file transfer ended. `name` is the file's name on the KVM.
    case transfer(Transfer, name: String, outcome: JobOutcome)
    /// A time-lapse ended. `kvm` is the KVM's name and `name` the file or folder it was saved as.
    case timeLapse(kvm: String, name: String, outcome: JobOutcome)

    enum Typing: Equatable {
        case paste(characters: Int)
        case snippet(name: String)
    }

    enum Transfer: Equatable {
        /// From this Mac to the KVM's storage (the Files panel).
        case upload
        /// A file the KVM downloads into its storage from a URL.
        case kvmDownload
    }

    /// A No Signal shorter than this (a resolution change, a quick restart of the video) sends
    /// nothing.
    static let minimumNoSignal: TimeInterval = 5

    var kind: NotificationKind {
        switch self {
        case .pictureBack: return .pictureBack
        case .connectionLost, .reconnectGaveUp: return .disconnect
        case .typing: return .typing
        case .transfer: return .transfer
        case .timeLapse: return .timeLapse
        }
    }

    /// The notification's text under the KVM's name, or nil when the event sends nothing: a
    /// short No Signal, or something the operator stopped.
    func body(locale: Locale = .current) -> String? {
        switch self {
        case .pictureBack(let seconds):
            guard seconds >= Self.minimumNoSignal else { return nil }
            return "The target's picture is back (No Signal for \(Self.duration(seconds)))."
        case .connectionLost(let reason):
            guard let reason = Self.nonEmpty(reason) else { return "Lost the connection to the KVM." }
            return Self.sentence("Lost the connection to the KVM: \(reason)")
        case .reconnectGaveUp(let reason):
            guard let reason = Self.nonEmpty(reason) else { return "Stopped trying to reconnect to the KVM." }
            return Self.sentence("Stopped trying to reconnect to the KVM: \(reason)")
        case .typing(let job, let outcome):
            switch outcome {
            case .stopped:
                return nil
            case .failed(let reason):
                return Self.sentence("Typing stopped: \(reason)")
            case .finished:
                switch job {
                case .paste(let characters):
                    return "Finished typing \(characters.formatted(.number.locale(locale))) characters."
                case .snippet(let name):
                    return "Snippet “\(name)” finished."
                }
            }
        case .transfer(let transfer, let name, let outcome):
            switch (transfer, outcome) {
            case (_, .stopped):
                return nil
            case (.upload, .finished):
                return "Uploaded \(name) to the KVM's storage."
            case (.upload, .failed(let reason)):
                return Self.sentence("Upload of \(name) failed: \(reason)")
            case (.kvmDownload, .finished):
                return "The KVM downloaded \(name) to its storage."
            case (.kvmDownload, .failed(let reason)):
                return Self.sentence("The KVM's download of \(name) failed: \(reason)")
            }
        case .timeLapse(let kvm, let name, let outcome):
            switch outcome {
            case .stopped:
                return nil
            case .finished:
                return Self.sentence("Time-lapse of \(kvm) saved: \(name)")
            case .failed(let reason):
                return Self.sentence("Time-lapse of \(kvm) not saved: \(reason)")
            }
        }
    }

    /// "45 s", "1 min 12 s", "2 h 5 min".
    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 {
            return "\(total) s"
        }
        if total < 3600 {
            let minutes = total / 60
            let rest = total % 60
            return rest == 0 ? "\(minutes) min" : "\(minutes) min \(rest) s"
        }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        return minutes == 0 ? "\(hours) h" : "\(hours) h \(minutes) min"
    }

    /// `text` ending in one full stop: a reason that already ends in one doesn't get a second.
    static func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return trimmed }
        return ".!?…".contains(last) ? trimmed : trimmed + "."
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

// MARK: - When one is sent

/// Whether the operator is looking at a KVM's window, as far as macOS can say.
struct NotificationContext: Equatable {
    /// Overlook is the app in front.
    var isAppActive: Bool
    /// The KVM's window is the key window.
    var isWindowKey: Bool
    /// Some of the KVM's window can be seen: it isn't minimized, hidden, on another Space or
    /// covered (`ConsoleWindowState.isVisible`, which also stops the video drawing).
    var isWindowVisible: Bool

    var isLookingAtWindow: Bool {
        isAppActive && isWindowKey && isWindowVisible
    }
}

/// Settings › General › Notifications: the master switch and one switch per event, kept on this
/// Mac.
@MainActor
final class NotificationPreferences: ObservableObject {
    enum Keys {
        static let enabled = "overlook.notifications.enabled"

        /// The master switch, then each event's, in the order Settings lists them.
        static var all: [String] {
            [enabled] + NotificationKind.allCases.map(\.defaultsKey)
        }
    }

    /// "Send notifications". On unless turned off.
    @Published var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Keys.enabled) }
    }

    /// The events whose switch is on, whatever the master switch says.
    @Published private(set) var enabledKinds: Set<NotificationKind>

    /// The app's, on this Mac's own defaults (the test host's suite when hosting the tests).
    static let shared = NotificationPreferences(defaults: AppEnvironment.defaults)

    /// The app's object for the app's defaults, or one of its own for a test's scratch suite.
    static func forDefaults(_ defaults: UserDefaults) -> NotificationPreferences {
        defaults === AppEnvironment.defaults ? .shared : NotificationPreferences(defaults: defaults)
    }

    let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        enabledKinds = Set(NotificationKind.allCases.filter { kind in
            defaults.object(forKey: kind.defaultsKey) as? Bool ?? kind.isOnByDefault
        })
    }

    func isOn(_ kind: NotificationKind) -> Bool {
        enabledKinds.contains(kind)
    }

    func set(_ kind: NotificationKind, isOn: Bool) {
        if isOn {
            enabledKinds.insert(kind)
        } else {
            enabledKinds.remove(kind)
        }
        defaults.set(isOn, forKey: kind.defaultsKey)
    }
}

// MARK: - macOS's notification center

/// Where a notification goes when it is clicked: the window of the session it came from, or
/// failing that the window showing its KVM now.
struct NotificationTarget: Equatable {
    var sessionID: UUID?
    var deviceID: String?

    static let sessionKey = "overlook.sessionID"
    static let deviceKey = "overlook.deviceID"

    init(sessionID: UUID?, deviceID: String?) {
        self.sessionID = sessionID
        self.deviceID = deviceID
    }

    /// Read back from a clicked notification's `userInfo`.
    init(userInfo: [AnyHashable: Any]) {
        sessionID = (userInfo[Self.sessionKey] as? String).flatMap(UUID.init(uuidString:))
        deviceID = userInfo[Self.deviceKey] as? String
    }

    var userInfo: [String: String] {
        var info: [String: String] = [:]
        if let sessionID { info[Self.sessionKey] = sessionID.uuidString }
        if let deviceID { info[Self.deviceKey] = deviceID }
        return info
    }
}

/// One notification, as it is handed to macOS.
struct OverlookNotification: Equatable {
    let identifier: String
    /// The KVM's name.
    let title: String
    let body: String
    let target: NotificationTarget
}

/// What Overlook needs of macOS's notification center; tests stand a fake in for it.
@MainActor
protocol UserNotificationCenter: AnyObject {
    /// What macOS allows now. Nothing about it is kept in Overlook: macOS is asked each time.
    func authorizationStatus() async -> UNAuthorizationStatus
    /// Asks macOS for alerts and sounds; true when it allows them.
    func requestAuthorization() async -> Bool
    func add(_ notification: OverlookNotification) async
}

/// The app's: `UNUserNotificationCenter`.
@MainActor
final class SystemNotificationCenter: UserNotificationCenter {
    private var center: UNUserNotificationCenter { .current() }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func add(_ notification: OverlookNotification) async {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.sound = .default
        content.userInfo = notification.target.userInfo
        let request = UNNotificationRequest(identifier: notification.identifier, content: content, trigger: nil)
        try? await center.add(request)
    }
}

// MARK: - Sending and clicking

/// Decides whether an event is sent, sends it, and brings the KVM's window forward when its
/// notification is clicked.
@MainActor
final class OverlookNotifier {
    /// The app's. Sessions under the test host have none (`ConsoleSession.init`).
    static let shared = OverlookNotifier(center: SystemNotificationCenter(), preferences: .shared)

    let center: UserNotificationCenter
    let preferences: NotificationPreferences
    /// Where a click finds the KVM's window. The app delegate sets the app's.
    weak var registry: SessionRegistry?

    init(center: UserNotificationCenter, preferences: NotificationPreferences, registry: SessionRegistry? = nil) {
        self.center = center
        self.preferences = preferences
        self.registry = registry
    }

    /// Whether an event is sent: Send notifications and the event's own switch are on, and the
    /// operator isn't looking at the KVM's window.
    nonisolated static func shouldSend(isEnabled: Bool, isEventEnabled: Bool, context: NotificationContext) -> Bool {
        isEnabled && isEventEnabled && !context.isLookingAtWindow
    }

    /// Sends `event` from `session`'s window, titled with its KVM's name.
    @discardableResult
    func post(_ event: OverlookNotificationEvent, from session: ConsoleSession) -> Task<Void, Never>? {
        post(
            event,
            title: session.notificationTitle,
            target: NotificationTarget(sessionID: session.log.sessionID, deviceID: session.connection.connectedDevice?.id),
            context: session.notificationContext
        )
    }

    /// Sends `event` when `shouldSend` says so and it has something to say. Returns the delivery,
    /// which asks macOS for permission first if it never has been; nil when nothing is sent.
    @discardableResult
    func post(
        _ event: OverlookNotificationEvent,
        title: String,
        target: NotificationTarget,
        context: NotificationContext
    ) -> Task<Void, Never>? {
        guard Self.shouldSend(isEnabled: preferences.isEnabled, isEventEnabled: preferences.isOn(event.kind), context: context),
              let body = event.body() else { return nil }
        let notification = OverlookNotification(identifier: Self.identifier(for: event, target: target), title: title, body: body, target: target)
        return Task { await self.deliver(notification) }
    }

    /// A connection's state (dropped, given up, picture back) replaces the window's last one of
    /// its kind, so a link that keeps dropping leaves one notification, not a stack. A job's end
    /// is news of its own each time.
    nonisolated static func identifier(for event: OverlookNotificationEvent, target: NotificationTarget) -> String {
        switch event.kind {
        case .pictureBack, .disconnect:
            let owner = target.sessionID?.uuidString ?? target.deviceID ?? "overlook"
            return "\(owner).\(event.kind.rawValue)"
        case .typing, .transfer, .timeLapse:
            return UUID().uuidString
        }
    }

    /// Hands `notification` to macOS. The first one asks for permission, not the app's launch;
    /// once macOS has been asked, it alone decides.
    func deliver(_ notification: OverlookNotification) async {
        switch await center.authorizationStatus() {
        case .notDetermined:
            guard await center.requestAuthorization() else { return }
        case .authorized, .provisional:
            break
        default:
            return
        }
        await center.add(notification)
    }

    /// The session a clicked notification belongs to: the one it came from while its window is
    /// open, or the window showing its KVM now.
    func session(for target: NotificationTarget) -> ConsoleSession? {
        let sessions = registry?.sessions ?? []
        if let id = target.sessionID, let session = sessions.first(where: { $0.log.sessionID == id }) {
            return session
        }
        if let deviceID = target.deviceID {
            return sessions.first { $0.connection.connectedDevice?.id == deviceID }
        }
        return nil
    }

    /// A notification was clicked: its KVM's window comes forward, as the menu-bar popover's Show
    /// does, or Overlook does when that window is gone. Returns the session brought forward.
    @discardableResult
    func open(_ target: NotificationTarget) -> ConsoleSession? {
        guard let session = session(for: target) else {
            NSApp.activate()
            return nil
        }
        session.bringWindowForward()
        return session
    }
}

/// macOS's delegate for Overlook's notifications, set as the app launches: a click opens the
/// KVM's window, and a notification that arrives while Overlook is in front (another of its
/// windows is key) still shows as a banner.
final class NotificationClickHandler: NSObject, UNUserNotificationCenterDelegate {
    private let open: @MainActor (NotificationTarget) -> Void

    init(open: @escaping @MainActor (NotificationTarget) -> Void) {
        self.open = open
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let target = NotificationTarget(userInfo: response.notification.request.content.userInfo)
        let open = self.open
        DispatchQueue.main.async {
            MainActor.assumeIsolated { open(target) }
            completionHandler()
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Only sent while the KVM's window isn't the one in use, so it is shown even with
        // Overlook in front.
        completionHandler([.banner, .list, .sound])
    }
}

// MARK: - The session's side

/// How long a session's No Signal has lasted, for "The target's picture is back".
struct NoSignalTimer: Equatable {
    /// When the No Signal began; nil while there is none.
    private(set) var since: Date?

    /// Follows the stream. Returns how long the No Signal lasted once the picture is showing
    /// again after one; nil otherwise.
    mutating func update(isSignalLost: Bool, isPictureShowing: Bool, now: Date) -> TimeInterval? {
        if isSignalLost {
            if since == nil { since = now }
            return nil
        }
        guard let start = since, isPictureShowing else { return nil }
        since = nil
        return now.timeIntervalSince(start)
    }

    /// Forgets the No Signal: a disconnect, or a reconnect that gave up.
    mutating func reset() {
        since = nil
    }
}

extension ConsoleSession {
    /// Sends `event` from this window, if anything is to be sent (`OverlookNotifier.post`). Every
    /// producer goes through here; a later change posts its own events the same way:
    /// `session.notify(.transfer(.kvmDownload, name: "debian-13.iso", outcome: .finished))` or
    /// `session.notify(.timeLapse(kvm: "Rack 3", name: name, outcome: .finished))`.
    func notify(_ event: OverlookNotificationEvent) {
        if case .reconnectGaveUp = event {
            // A picture that comes back after the operator's Reconnect is theirs, not news.
            noSignalTimer.reset()
        }
        notifier?.post(event, from: self)
    }

    /// The stream's No Signal state and whether the picture is showing, as they change.
    func followTargetSignal(isSignalLost: Bool, isPictureShowing: Bool, now: Date = Date()) {
        guard connection.connectedDevice != nil else {
            noSignalTimer.reset()
            return
        }
        if let seconds = noSignalTimer.update(isSignalLost: isSignalLost, isPictureShowing: isPictureShowing, now: now) {
            notify(.pictureBack(noSignalFor: seconds))
        }
    }

    /// A notification's title: the KVM's name.
    var notificationTitle: String {
        connection.connectedDevice?.displayName ?? "Overlook"
    }

    /// Whether the operator is looking at this session's window now.
    var notificationContext: NotificationContext {
        let window = self.window
        return NotificationContext(
            isAppActive: NSApp.isActive,
            isWindowKey: window?.isKeyWindow ?? false,
            isWindowVisible: (window.map { $0.isVisible && !$0.isMiniaturized } ?? false) && windowState.isVisible
        )
    }
}

// MARK: - Settings

/// The text of the "Notifications" section in Settings › General.
enum NotificationSettingsText {
    static let header = "Notifications"
    static let toggle = "Send notifications"
    static let blocked = "macOS is blocking Overlook's notifications."
    static let openSettings = "Open System Settings…"
    static let footer = "Only while Overlook isn't the app you're using, or the KVM's window is hidden. macOS can also turn them off in System Settings › Notifications."
}

/// Whether macOS is blocking Overlook's notifications, for the line under Send notifications.
@MainActor
final class NotificationPermissionModel: ObservableObject {
    @Published private(set) var isBlocked = false

    private let center: UserNotificationCenter

    /// The app's notification center unless a test hands another.
    init(center: UserNotificationCenter? = nil) {
        self.center = center ?? OverlookNotifier.shared.center
    }

    /// Asks macOS again; the switch is in System Settings, so this runs whenever the Settings
    /// window comes forward.
    func refresh() async {
        let blocked = await center.authorizationStatus() == .denied
        if blocked != isBlocked {
            isBlocked = blocked
        }
    }

    /// System Settings › Notifications, at Overlook's entry.
    static var settingsURL: URL {
        let pane = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        guard let id = Bundle.main.bundleIdentifier, let url = URL(string: "\(pane)?id=\(id)") else {
            return URL(string: pane)!
        }
        return url
    }

    func openSystemSettings() {
        NSWorkspace.shared.open(Self.settingsURL)
    }
}
