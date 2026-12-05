import Foundation
import Testing
import UserNotifications
@testable import Overlook

/// Stands in for macOS's notification center: answers with `status`, and records what is asked
/// and what is added.
@MainActor
final class FakeNotificationCenter: UserNotificationCenter {
    var status: UNAuthorizationStatus = .authorized
    /// What the operator answers when macOS asks.
    var grants = true
    private(set) var authorizationRequests = 0
    private(set) var added: [OverlookNotification] = []

    func authorizationStatus() async -> UNAuthorizationStatus {
        status
    }

    func requestAuthorization() async -> Bool {
        authorizationRequests += 1
        status = grants ? .authorized : .denied
        return grants
    }

    func add(_ notification: OverlookNotification) async {
        added.append(notification)
    }
}

// MARK: - What each event says

@Suite("Notification text")
struct NotificationTextTests {
    private let english = Locale(identifier: "en_US")

    private func body(_ event: OverlookNotificationEvent) -> String? {
        event.body(locale: english)
    }

    @Test func thePictureComingBackSaysForHowLong() {
        #expect(body(.pictureBack(noSignalFor: 72)) == "The target's picture is back (No Signal for 1 min 12 s).")
        #expect(body(.pictureBack(noSignalFor: 5)) == "The target's picture is back (No Signal for 5 s).")
        #expect(body(.pictureBack(noSignalFor: 120)) == "The target's picture is back (No Signal for 2 min).")
    }

    @Test func aNoSignalUnderFiveSecondsSendsNothing() {
        #expect(body(.pictureBack(noSignalFor: 4.4)) == nil)
        #expect(body(.pictureBack(noSignalFor: 0)) == nil)
    }

    @Test func durationsInSecondsMinutesAndHours() {
        #expect(OverlookNotificationEvent.duration(45) == "45 s")
        #expect(OverlookNotificationEvent.duration(59.6) == "1 min")
        #expect(OverlookNotificationEvent.duration(72) == "1 min 12 s")
        #expect(OverlookNotificationEvent.duration(3600) == "1 h")
        #expect(OverlookNotificationEvent.duration(7_500) == "2 h 5 min")
    }

    @Test func aLostConnectionGivesItsReasonWhenThereIsOne() {
        #expect(body(.connectionLost(reason: nil)) == "Lost the connection to the KVM.")
        #expect(body(.connectionLost(reason: "  ")) == "Lost the connection to the KVM.")
        #expect(body(.connectionLost(reason: "Signaling went silent")) == "Lost the connection to the KVM: Signaling went silent.")
        #expect(body(.reconnectGaveUp(reason: nil)) == "Stopped trying to reconnect to the KVM.")
        #expect(body(.reconnectGaveUp(reason: "Video stream stalled")) == "Stopped trying to reconnect to the KVM: Video stream stalled.")
    }

    @Test func typingSaysWhatFinishedAndWhyItStopped() {
        #expect(body(.typing(.paste(characters: 2_140), .finished)) == "Finished typing 2,140 characters.")
        #expect(body(.typing(.snippet(name: "Sign in"), .finished)) == "Snippet “Sign in” finished.")
        #expect(body(.typing(.paste(characters: 2_140), .failed("The request timed out."))) == "Typing stopped: The request timed out.")
        #expect(body(.typing(.snippet(name: "Sign in"), .failed("step 2 of 3 could not be sent"))) == "Typing stopped: step 2 of 3 could not be sent.")
    }

    @Test func typingTheOperatorStoppedSendsNothing() {
        #expect(body(.typing(.paste(characters: 2_140), .stopped)) == nil)
        #expect(body(.typing(.snippet(name: "Sign in"), .stopped)) == nil)
    }

    @Test func transfersSayWhichFileAndHowTheyEnded() {
        #expect(body(.transfer(.upload, name: "debian-13.iso", outcome: .finished)) == "Uploaded debian-13.iso to the KVM's storage.")
        #expect(body(.transfer(.upload, name: "debian-13.iso", outcome: .failed("Not enough space on the KVM."))) == "Upload of debian-13.iso failed: Not enough space on the KVM.")
        #expect(body(.transfer(.kvmDownload, name: "debian-13.iso", outcome: .finished)) == "The KVM downloaded debian-13.iso to its storage.")
        #expect(body(.transfer(.kvmDownload, name: "debian-13.iso", outcome: .failed("404"))) == "The KVM's download of debian-13.iso failed: 404.")
        #expect(body(.transfer(.upload, name: "debian-13.iso", outcome: .stopped)) == nil)
    }

    @Test func timeLapses() {
        #expect(body(.timeLapse(kvm: "Rack 3", name: "Rack 3 time-lapse 2026-12-01 14.05.mp4", outcome: .finished))
            == "Time-lapse of Rack 3 saved: Rack 3 time-lapse 2026-12-01 14.05.mp4.")
        #expect(body(.timeLapse(kvm: "Rack 3", name: "Rack 3 time-lapse 2026-12-01 14.05", outcome: .finished))
            == "Time-lapse of Rack 3 saved: Rack 3 time-lapse 2026-12-01 14.05.")
        #expect(body(.timeLapse(kvm: "Rack 3", name: "Build", outcome: .failed("the disk is full"))) == "Time-lapse of Rack 3 not saved: the disk is full.")
        #expect(body(.timeLapse(kvm: "Rack 3", name: "Build", outcome: .stopped)) == nil)
    }

    @Test func eachEventHasItsSettingsSwitch() {
        #expect(OverlookNotificationEvent.pictureBack(noSignalFor: 10).kind == .pictureBack)
        #expect(OverlookNotificationEvent.connectionLost(reason: nil).kind == .disconnect)
        #expect(OverlookNotificationEvent.reconnectGaveUp(reason: nil).kind == .disconnect)
        #expect(OverlookNotificationEvent.typing(.snippet(name: "x"), .finished).kind == .typing)
        #expect(OverlookNotificationEvent.transfer(.kvmDownload, name: "x", outcome: .finished).kind == .transfer)
        #expect(OverlookNotificationEvent.timeLapse(kvm: "Rack 3", name: "x", outcome: .finished).kind == .timeLapse)
    }
}

// MARK: - When one is sent

@Suite("When a notification is sent")
struct NotificationDecisionTests {
    private static let looking = NotificationContext(isAppActive: true, isWindowKey: true, isWindowVisible: true)

    @Test func aConnectionsStateReplacesItsLastNotificationAndAJobsDoesNot() {
        let session = UUID()
        let target = NotificationTarget(sessionID: session, deviceID: "saved-a")
        let lost = OverlookNotifier.identifier(for: .connectionLost(reason: "timed out"), target: target)
        #expect(lost == OverlookNotifier.identifier(for: .reconnectGaveUp(reason: nil), target: target))
        #expect(lost == OverlookNotifier.identifier(for: .connectionLost(reason: "reset"), target: target))
        #expect(lost != OverlookNotifier.identifier(for: .pictureBack(noSignalFor: 60), target: target))
        #expect(lost != OverlookNotifier.identifier(for: .connectionLost(reason: nil), target: NotificationTarget(sessionID: UUID(), deviceID: "saved-a")))

        let upload = OverlookNotificationEvent.transfer(.upload, name: "a.iso", outcome: .finished)
        #expect(OverlookNotifier.identifier(for: upload, target: target) != OverlookNotifier.identifier(for: upload, target: target))
    }

    @Test func notWhileTheOperatorIsLookingAtTheWindow() {
        #expect(!OverlookNotifier.shouldSend(isEnabled: true, isEventEnabled: true, context: Self.looking))
    }

    @Test func whenOverlookIsntInFrontOrTheWindowIsntKeyOrCantBeSeen() {
        var otherApp = Self.looking
        otherApp.isAppActive = false
        var otherWindow = Self.looking
        otherWindow.isWindowKey = false
        var hidden = Self.looking
        hidden.isWindowVisible = false
        for context in [otherApp, otherWindow, hidden] {
            #expect(OverlookNotifier.shouldSend(isEnabled: true, isEventEnabled: true, context: context))
        }
    }

    @Test func neverWithEitherSwitchOff() {
        let away = NotificationContext(isAppActive: false, isWindowKey: false, isWindowVisible: false)
        #expect(!OverlookNotifier.shouldSend(isEnabled: false, isEventEnabled: true, context: away))
        #expect(!OverlookNotifier.shouldSend(isEnabled: true, isEventEnabled: false, context: away))
        #expect(!OverlookNotifier.shouldSend(isEnabled: false, isEventEnabled: false, context: away))
    }

    @Test func thePictureIsBackOnceFramesFlowAfterANoSignal() {
        var timer = NoSignalTimer()
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        #expect(timer.update(isSignalLost: false, isPictureShowing: true, now: start) == nil)
        #expect(timer.update(isSignalLost: true, isPictureShowing: false, now: start) == nil)
        // Still no signal later: it counts from when it began.
        #expect(timer.update(isSignalLost: true, isPictureShowing: false, now: start + 30) == nil)
        // The signal is back but the video is still restarting.
        #expect(timer.update(isSignalLost: false, isPictureShowing: false, now: start + 70) == nil)
        #expect(timer.update(isSignalLost: false, isPictureShowing: true, now: start + 72) == 72)
        // Once only.
        #expect(timer.update(isSignalLost: false, isPictureShowing: true, now: start + 80) == nil)
    }

    @Test func aResetForgetsTheNoSignal() {
        var timer = NoSignalTimer()
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        _ = timer.update(isSignalLost: true, isPictureShowing: false, now: start)
        timer.reset()
        #expect(timer.update(isSignalLost: false, isPictureShowing: true, now: start + 60) == nil)
    }
}

// MARK: - Settings

@MainActor
@Suite("Notification settings")
struct NotificationSettingsTests {
    let scratch = ScratchDefaults()

    @Test func everythingIsOnAtFirstButTheTimeLapse() {
        let preferences = NotificationPreferences(defaults: scratch.defaults)
        #expect(preferences.isEnabled)
        #expect(NotificationKind.allCases.filter { preferences.isOn($0) } == [.pictureBack, .disconnect, .typing, .transfer])
        #expect(!preferences.isOn(.timeLapse))
    }

    @Test func theSwitchesAreListedInOrderWithTheirTitles() {
        #expect(NotificationKind.allCases.map(\.settingTitle) == [
            "The target's picture comes back after No Signal",
            "A KVM disconnects while you're in another app or window",
            "A long paste or snippet finishes",
            "An upload or KVM download finishes or fails",
            "A time-lapse finishes",
        ])
        #expect(NotificationSettingsText.toggle == "Send notifications")
        #expect(NotificationSettingsText.footer == "Only while Overlook isn't the app you're using, or the KVM's window is hidden. macOS can also turn them off in System Settings › Notifications.")
    }

    @Test func changesAreStoredUnderTheirKeysAndReadBack() {
        let preferences = NotificationPreferences(defaults: scratch.defaults)
        preferences.isEnabled = false
        preferences.set(.typing, isOn: false)
        preferences.set(.timeLapse, isOn: true)

        #expect(scratch.defaults.object(forKey: "overlook.notifications.enabled") as? Bool == false)
        #expect(scratch.defaults.object(forKey: "overlook.notifications.typing") as? Bool == false)
        #expect(scratch.defaults.object(forKey: "overlook.notifications.timeLapse") as? Bool == true)

        let again = NotificationPreferences(defaults: scratch.defaults)
        #expect(!again.isEnabled)
        #expect(!again.isOn(.typing))
        #expect(again.isOn(.timeLapse))
        #expect(again.isOn(.pictureBack))
    }

    @Test func theKeysAreTheMasterSwitchThenEachEvents() {
        #expect(NotificationPreferences.Keys.all == [
            "overlook.notifications.enabled",
            "overlook.notifications.pictureBack",
            "overlook.notifications.disconnect",
            "overlook.notifications.typing",
            "overlook.notifications.transfer",
            "overlook.notifications.timeLapse",
        ])
        #expect(NotificationPreferences.forDefaults(AppEnvironment.defaults) === NotificationPreferences.shared)
        #expect(NotificationPreferences.forDefaults(scratch.defaults) !== NotificationPreferences.shared)
    }

    @Test func theBlockedLineFollowsWhatMacOSSays() async {
        let center = FakeNotificationCenter()
        let permission = NotificationPermissionModel(center: center)
        center.status = .denied
        await permission.refresh()
        #expect(permission.isBlocked)
        center.status = .notDetermined
        await permission.refresh()
        #expect(!permission.isBlocked)
    }
}

// MARK: - Sending

@MainActor
@Suite("Sending notifications")
struct NotifierTests {
    let scratch = ScratchDefaults()
    let center = FakeNotificationCenter()
    let preferences: NotificationPreferences
    let notifier: OverlookNotifier

    private static let away = NotificationContext(isAppActive: false, isWindowKey: false, isWindowVisible: true)
    private static let target = NotificationTarget(sessionID: UUID(), deviceID: "saved-kvm")

    init() {
        preferences = NotificationPreferences(defaults: scratch.defaults)
        notifier = OverlookNotifier(center: center, preferences: preferences)
    }

    @Test func theFirstNotificationAsksMacOSThenSends() async throws {
        center.status = .notDetermined
        let delivery = try #require(notifier.post(.connectionLost(reason: nil), title: "mdesktop", target: Self.target, context: Self.away))
        await delivery.value
        #expect(center.authorizationRequests == 1)
        let sent = try #require(center.added.first)
        #expect(sent.title == "mdesktop")
        #expect(sent.body == "Lost the connection to the KVM.")
        #expect(sent.target == Self.target)

        // Allowed now: not asked again.
        await notifier.post(.connectionLost(reason: nil), title: "mdesktop", target: Self.target, context: Self.away)?.value
        #expect(center.authorizationRequests == 1)
        #expect(center.added.count == 2)
    }

    @Test func nothingIsSentWhenMacOSSaysNo() async {
        center.status = .notDetermined
        center.grants = false
        await notifier.post(.connectionLost(reason: nil), title: "mdesktop", target: Self.target, context: Self.away)?.value
        #expect(center.added.isEmpty)

        // Denied: not asked again either.
        await notifier.post(.connectionLost(reason: nil), title: "mdesktop", target: Self.target, context: Self.away)?.value
        #expect(center.authorizationRequests == 1)
        #expect(center.added.isEmpty)
    }

    @Test func nothingIsSentWithASwitchOffOrWhileLooking() {
        let looking = NotificationContext(isAppActive: true, isWindowKey: true, isWindowVisible: true)
        #expect(notifier.post(.connectionLost(reason: nil), title: "x", target: Self.target, context: looking) == nil)
        preferences.set(.disconnect, isOn: false)
        #expect(notifier.post(.connectionLost(reason: nil), title: "x", target: Self.target, context: Self.away) == nil)
        preferences.set(.disconnect, isOn: true)
        preferences.isEnabled = false
        #expect(notifier.post(.connectionLost(reason: nil), title: "x", target: Self.target, context: Self.away) == nil)
    }

    @Test func aStoppedPasteOrAShortNoSignalSendsNothing() async {
        #expect(notifier.post(.typing(.paste(characters: 5_000), .stopped), title: "x", target: Self.target, context: Self.away) == nil)
        #expect(notifier.post(.pictureBack(noSignalFor: 3), title: "x", target: Self.target, context: Self.away) == nil)
        #expect(center.authorizationRequests == 0)
        #expect(center.added.isEmpty)
    }

    @Test func theTimeLapseIsOffUntilTurnedOn() async {
        let event = OverlookNotificationEvent.timeLapse(kvm: "Rack 3", name: "Build", outcome: .finished)
        #expect(notifier.post(event, title: "x", target: Self.target, context: Self.away) == nil)
        preferences.set(.timeLapse, isOn: true)
        await notifier.post(event, title: "x", target: Self.target, context: Self.away)?.value
        #expect(center.added.map(\.body) == ["Time-lapse of Rack 3 saved: Build."])
    }

    @Test func theClickedNotificationsTargetComesBackFromItsUserInfo() {
        let userInfo: [AnyHashable: Any] = Self.target.userInfo
        #expect(NotificationTarget(userInfo: userInfo) == Self.target)
        #expect(NotificationTarget(userInfo: [:]) == NotificationTarget(sessionID: nil, deviceID: nil))
    }
}

// MARK: - From a session, and back to it

@MainActor
@Suite("Notifications and windows")
struct NotificationSessionTests {
    let scratch = ScratchDefaults()
    let catalog: KVMDeviceManager
    let registry: SessionRegistry
    let center = FakeNotificationCenter()
    let notifier: OverlookNotifier

    init() {
        let catalog = Fixtures.catalog(scratch)
        self.catalog = catalog
        let notifier = OverlookNotifier(center: self.center, preferences: NotificationPreferences(defaults: scratch.defaults))
        self.notifier = notifier
        let scratch = self.scratch
        registry = SessionRegistry(catalog: catalog) { catalog in
            ConsoleSession(
                catalog: catalog,
                defaults: scratch.defaults,
                link: RecordingSessionLink(catalog: catalog),
                connectionLog: .inMemory(),
                notifier: notifier
            )
        }
        notifier.registry = registry
    }

    /// A session whose window has appeared.
    private func openWindow() -> ConsoleSession {
        let session = registry.sessionForNewWindow()
        registry.add(session)
        return session
    }

    @Test func aSessionWithNoWindowSendsItsEventsNamedForItsKVM() async {
        let session = openWindow()
        _ = await session.connect(to: Fixtures.device(nickname: "mdesktop", host: "192.0.2.31"))
        session.notify(.typing(.snippet(name: "Sign in"), .finished))

        #expect(await waitUntil { center.added.count == 1 })
        let sent = center.added.first
        #expect(sent?.title == session.connection.connectedDevice?.displayName)
        #expect(sent?.title != "Overlook")
        #expect(sent?.body == "Snippet “Sign in” finished.")
        #expect(sent?.target.sessionID == session.log.sessionID)
        #expect(sent?.target.deviceID == session.connection.connectedDevice?.id)
    }

    @Test func aClickBringsForwardTheWindowItCameFrom() {
        let a = openWindow()
        let b = openWindow()
        var broughtForward: [String] = []
        a.bringForwardObserver = { broughtForward.append("a") }
        b.bringForwardObserver = { broughtForward.append("b") }

        let opened = notifier.open(NotificationTarget(sessionID: b.log.sessionID, deviceID: nil))
        #expect(opened === b)
        #expect(broughtForward == ["b"])
    }

    @Test func aClickFindsTheKVMsWindowWhenItsOwnHasClosed() async {
        let a = openWindow()
        let b = openWindow()
        _ = await b.connect(to: Fixtures.device(host: "192.0.2.32"))
        let deviceID = b.connection.connectedDevice?.id
        #expect(deviceID != nil)

        // The window it came from is gone; another shows its KVM.
        let gone = NotificationTarget(sessionID: UUID(), deviceID: deviceID)
        #expect(notifier.session(for: gone) === b)
        #expect(notifier.session(for: NotificationTarget(sessionID: a.log.sessionID, deviceID: deviceID)) === a)
        #expect(notifier.session(for: NotificationTarget(sessionID: UUID(), deviceID: "saved-elsewhere")) == nil)
    }

    @Test func thePictureComingBackAfterANoSignalIsSentOnce() async {
        let session = openWindow()
        _ = await session.connect(to: Fixtures.device(host: "192.0.2.33"))
        let start = Date()
        session.followTargetSignal(isSignalLost: true, isPictureShowing: false, now: start)
        session.followTargetSignal(isSignalLost: false, isPictureShowing: true, now: start + 72)
        session.followTargetSignal(isSignalLost: false, isPictureShowing: true, now: start + 80)

        #expect(await waitUntil { center.added.count == 1 })
        #expect(center.added.map(\.body) == ["The target's picture is back (No Signal for 1 min 12 s)."])
    }

    @Test func aDisconnectForgetsTheNoSignal() async {
        let session = openWindow()
        let device = Fixtures.device(host: "192.0.2.34")
        _ = await session.connect(to: device)
        let start = Date()
        session.followTargetSignal(isSignalLost: true, isPictureShowing: false, now: start)
        session.disconnect()
        _ = await session.connect(to: device)
        session.followTargetSignal(isSignalLost: false, isPictureShowing: true, now: start + 600)

        try? await Task.sleep(for: .milliseconds(100))
        #expect(center.added.isEmpty)
    }
}

// MARK: - Producers

/// Long pastes and snippets through an input manager connected to a stubbed device.
@MainActor
@Suite("Typing notifications")
struct TypingNotificationTests {
    let scratch = ScratchDefaults()
    let device = StubDevice()
    let input: InputManager
    private let events = EventBox()

    final class EventBox {
        var all: [OverlookNotificationEvent] = []
    }

    init() throws {
        input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        input.opensHIDSocket = false
        input.snippetKeyHold = .zero
        input.setGLKVMClient(try device.makeClient())
        let events = self.events
        input.notify = { events.all.append($0) }
    }

    private var prints: [StubDevice.Request] {
        device.requests(to: "/api/hid/print")
    }

    @Test func aLongPasteThatFinishesIsReported() async throws {
        let count = InputManager.largePasteThreshold + 1
        let paste = try #require(input.pasteToRemote(String(repeating: "x", count: count)))
        await paste.value
        #expect(events.all == [.typing(.paste(characters: count), .finished)])
    }

    @Test func aShortPasteIsNot() async throws {
        let paste = try #require(input.pasteToRemote(String(repeating: "x", count: InputManager.largePasteThreshold)))
        await paste.value
        #expect(events.all.isEmpty)
    }

    @Test func aStoppedPasteSendsNothing() async throws {
        let latch = Latch()
        device.setHandler { request in
            if request.path == "/api/hid/print" {
                await latch.wait()
            }
            return .ok()
        }
        let paste = try #require(input.pasteToRemote(String(repeating: "x", count: InputManager.largePasteThreshold * 2)))
        #expect(await waitUntil { prints.count == 1 })

        input.stopPaste()
        await paste.value
        #expect(events.all.isEmpty)
        await latch.open()
    }

    @Test func aPasteTheDeviceTurnsDownIsReportedAsFailed() async throws {
        device.setHandler { _ in StubDevice.Response(status: 500, body: Data()) }
        let count = InputManager.largePasteThreshold + 1
        let paste = try #require(input.pasteToRemote(String(repeating: "x", count: count)))
        await paste.value

        #expect(events.all.count == 1)
        guard case .typing(.paste(characters: count), .failed(let reason))? = events.all.first else {
            Issue.record("Expected a failed paste, got \(events.all)")
            return
        }
        #expect(!reason.isEmpty)
    }

    @Test func aSnippetIsReportedWhenItFinishes() async throws {
        let run = try #require(input.typeSnippet(Snippet(name: "Sign in", text: "admin", interpretsEscapes: false)))
        await run.value
        #expect(events.all == [.typing(.snippet(name: "Sign in"), .finished)])
    }

    @Test func aSnippetWhoseKeyCannotBeSentIsReportedAsFailed() async throws {
        let run = try #require(input.typeSnippet(Snippet(name: "Boot", text: #"first\{F2}second"#)))
        await run.value
        #expect(events.all == [.typing(.snippet(name: "Boot"), .failed("step 2 of 3 could not be sent"))])
    }

    @Test func aStoppedSnippetSendsNothing() async throws {
        let run = try #require(input.typeSnippet(Snippet(name: "Long", text: #"one\{wait 30s}two"#)))
        #expect(await waitUntil { input.typingSnippetName == "Long" && prints.count == 1 })
        input.stopPaste()
        await run.value
        #expect(events.all.isEmpty)
    }
}

@MainActor
@Suite("Upload notifications")
struct UploadNotificationTests {
    @Test func anUploadThatCannotStartIsReportedAsFailed() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("OverlookTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("debian-13.iso")
        try Data("iso".utf8).write(to: file)

        let files = KVMFilesModel { nil }
        var events: [OverlookNotificationEvent] = []
        files.notify = { events.append($0) }
        files.upload([file])

        #expect(await waitUntil { !events.isEmpty })
        #expect(events == [.transfer(.upload, name: "debian-13.iso", outcome: .failed("Not connected to the KVM."))])
    }
}
