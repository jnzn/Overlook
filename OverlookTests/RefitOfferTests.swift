import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Overlook

// The 16-inch MacBook Pro's built-in display at "looks like 1728 × 1117", a 37-point notch strip,
// the Dock at the bottom, and a 52-point title bar and toolbar: Points gives Full screen
// 1728×1072 · 60 Hz and Maximized window 1728×944 · 60 Hz.
private let sixteenInch = FitThisMacAreas(
    screen: FitThisMacScreen(
        size: CGSize(width: 1728, height: 1117),
        visibleSize: CGSize(width: 1728, height: 1010),
        notchHeight: 37,
        backingScale: 2
    ),
    windowChrome: CGSize(width: 0, height: 52)
)

private func hex(_ width: Int, _ height: Int, _ refresh: Int) -> String {
    (try? EDIDGenerator.make(width: width, height: height, refreshHz: refresh).hex) ?? ""
}

/// A 14-inch MacBook Pro's full-screen fit (1512 × 982, 32-point notch) and maximized fit, as
/// another Mac would have set them.
private let fourteenFullScreen = hex(1504, 944, 60)
private let fourteenMaximized = hex(1504, 832, 60)

/// A device whose EDID is whatever was last set; `refuseSets` makes every set fail.
private final class EDIDBox: @unchecked Sendable {
    let lock = NSLock()
    var edid: String
    var refuseSets = false
    init(_ edid: String) { self.edid = edid }
    var current: String { lock.withLock { edid } }
}

private func edidDevice(_ initial: String) -> (StubDevice, EDIDBox) {
    let box = EDIDBox(initial)
    let device = StubDevice { request in
        switch request.path {
        case "/api/upgrade/get_edid":
            return .ok(.object(["edid": .string(box.current)]))
        case "/api/upgrade/edid":
            if box.lock.withLock({ box.refuseSets }) {
                return StubDevice.Response(status: 500, body: Data())
            }
            let text = request.bodyText
            if let start = text.range(of: "name=\"edid\"\r\n\r\n"),
               let end = text.range(of: "\r\n--", range: start.upperBound..<text.endIndex) {
                let value = String(text[start.upperBound..<end.lowerBound])
                box.lock.withLock { box.edid = value }
            }
            return .ok(.object(["status": .string("success")]))
        default:
            return .ok()
        }
    }
    return (device, box)
}

/// A settings panel's behaviour on a stub device, connected as the saved device `deviceID`, with
/// the window's screen written out.
@MainActor
private struct OfferFixture {
    let panel: SettingsPanelFixture
    let box: EDIDBox
    let fit: FitThisMacModel
    let actions: WebUISettingsActions
    let device: KVMDevice
    let offer = RefitOfferModel()

    init(edid: String, deviceID: String = "saved-kvm-a", mode: FitThisMac.Mode = .points) throws {
        let (stub, box) = edidDevice(edid)
        panel = try SettingsPanelFixture(device: stub, config: [:])
        self.box = box
        fit = FitThisMacModel(defaults: panel.scratch.defaults)
        fit.mode = mode
        fit.setAreas(sixteenInch)
        device = Fixtures.device(id: deviceID, nickname: "Desk KVM")
        panel.connection.connectedDevice = device
        var actions = panel.actions
        actions.fitThisMac = fit
        self.actions = actions
    }

    var client: GLKVMClient { panel.connection.glkvmClient! }

    func check(connect: Int) async {
        await offer.check(connect: connect, device: device, client: client, fitThisMac: fit)
    }

    var edidReads: Int { panel.device.requests(to: "/api/upgrade/get_edid").count }
    var edidSets: [StubDevice.Request] { panel.device.requests(to: "/api/upgrade/edid") }
}

@MainActor
@Suite("Refit offer: when it is shown")
struct RefitOfferWhenTests {
    @Test func anOverlookEDIDForAnotherScreenIsOffered() async throws {
        let fixture = try OfferFixture(edid: fourteenFullScreen)
        await fixture.check(connect: 1)

        let offer = try #require(fixture.offer.offer)
        #expect(offer.current == FittedEDID(width: 1504, height: 944, refreshHz: 60))
        #expect(offer.target == .fullScreen)
        #expect(offer.fit.detail == "1728×1072 · 60 Hz")
        #expect(offer.message.replacingOccurrences(of: "\u{00A0}", with: " ") == "Desk KVM is set to 1504×944. This Mac's full screen fits 1728×1072 · 60 Hz.")
        #expect(RefitOffer.title == "Fitted for another screen")
        // The size and refresh do not break across lines.
        #expect(offer.message.hasSuffix("1728×1072\u{00A0}·\u{00A0}60\u{00A0}Hz."))
        // Reading is all a check does.
        #expect(fixture.edidReads == 1)
        #expect(fixture.edidSets.isEmpty)
    }

    @Test func aMatchingFitIsNotOffered() async throws {
        for edid in [hex(1728, 1072, 60), hex(1728, 944, 60)] {
            let fixture = try OfferFixture(edid: edid)
            await fixture.check(connect: 1)
            #expect(fixture.offer.offer == nil)
        }
    }

    @Test func theCurrentModeDecidesWhatMatches() async throws {
        // Pixels – Sharp's full screen on this Mac: offered in Points, not in Pixels – Sharp.
        let points = try OfferFixture(edid: hex(3456, 2160, 30))
        await points.check(connect: 1)
        #expect(points.offer.offer != nil)

        let sharp = try OfferFixture(edid: hex(3456, 2160, 30), mode: .pixelsSharp)
        await sharp.check(connect: 1)
        #expect(sharp.offer.offer == nil)
    }

    @Test func aGLiNetPresetOrACustomEDIDIsNotOffered() async throws {
        let preset = try #require(EDIDCatalog.resolvedEdid(forID: "E2560x1440"))
        // An EDID of another vendor's with an Overlook-sized timing: Custom.
        let custom = fourteenFullScreen.replacingOccurrences(of: "4c 2d", with: "10 ac")
        #expect(custom != fourteenFullScreen)
        for edid in [preset, custom, ""] {
            let fixture = try OfferFixture(edid: edid)
            await fixture.check(connect: 1)
            #expect(fixture.offer.offer == nil)
        }
    }

    @Test func notNowHidesItUntilTheNextConnect() async throws {
        let fixture = try OfferFixture(edid: fourteenFullScreen)
        await fixture.check(connect: 1)
        #expect(fixture.offer.offer != nil)

        fixture.offer.notNow()
        #expect(fixture.offer.offer == nil)

        // The same connect again (the window asking twice, a stream that reconnected on its own):
        // not looked at again.
        await fixture.check(connect: 1)
        #expect(fixture.offer.offer == nil)
        #expect(fixture.edidReads == 1)

        // The next connect looks again. Nothing about Not now was stored.
        await fixture.check(connect: 2)
        #expect(fixture.offer.offer != nil)
        #expect(fixture.edidReads == 2)
        #expect(fixture.panel.scratch.defaults.dictionaryRepresentation().keys.allSatisfy { !$0.lowercased().contains("refit") })
    }

    @Test func aDisconnectTakesItAway() async throws {
        let fixture = try OfferFixture(edid: fourteenFullScreen)
        await fixture.check(connect: 1)
        fixture.offer.connectionEnded()
        #expect(fixture.offer.offer == nil)
    }

    @Test func notLookedAtUntilTheWindowsScreenIsKnown() async throws {
        let fixture = try OfferFixture(edid: fourteenFullScreen)
        fixture.fit.setAreas(nil)
        await fixture.check(connect: 1)
        #expect(fixture.offer.offer == nil)
        #expect(fixture.edidReads == 0)
        #expect(fixture.offer.checkedConnect == 0)

        fixture.fit.setAreas(sixteenInch)
        await fixture.check(connect: 1)
        #expect(fixture.offer.offer != nil)
    }

    @Test func choosingAMatchingEntryInTheMenuTakesItAway() async throws {
        let fixture = try OfferFixture(edid: fourteenFullScreen)
        await fixture.check(connect: 1)
        // Still another screen's: stays.
        fixture.offer.deviceEdidChanged(to: hex(1504, 960, 60), fitThisMac: fixture.fit)
        #expect(fixture.offer.offer != nil)
        fixture.offer.deviceEdidChanged(to: hex(1728, 944, 60), fitThisMac: fixture.fit)
        #expect(fixture.offer.offer == nil)
    }

    @Test func theSymbolExists() {
        #expect(NSImage(systemSymbolName: RefitOffer.systemImage, accessibilityDescription: nil) != nil)
    }
}

@MainActor
@Suite("Refit offer: Refit for this Mac")
struct RefitOfferRefitTests {
    @Test func refitAppliesTheRememberedEntryInTheCurrentMode() async throws {
        let fixture = try OfferFixture(edid: fourteenFullScreen, mode: .pixelsSharp)
        // Full-screen shaped, but Maximized window was the last chosen for this KVM here.
        fixture.fit.rememberEntry(.maximized, forDeviceID: fixture.device.id)
        await fixture.check(connect: 1)
        let offer = try #require(fixture.offer.offer)
        #expect(offer.target == .maximized)
        #expect(offer.message.replacingOccurrences(of: "\u{00A0}", with: " ") == "Desk KVM is set to 1504×944. This Mac's maximized window fits 3456×1904 · 30 Hz.")

        let applied = await fixture.offer.refit(with: fixture.actions)

        #expect(applied)
        let expected = hex(3456, 1904, 30)
        #expect(fixture.edidSets.count == 1)
        #expect(fixture.edidSets.first?.bodyText.contains("name=\"edid\"\r\n\r\n\(expected)\r\n") == true)
        #expect(fixture.box.current == expected)
        // The menu shows the result, as when the entry is chosen there.
        #expect(fixture.panel.model.currentEdid == expected)
        #expect(fixture.panel.model.selectedEdidOption == FitThisMacTarget.maximized.optionID)
        #expect(fixture.panel.model.errorHistory.isEmpty)
        #expect(fixture.offer.offer == nil)
    }

    @Test func refitInPointsAppliesThePointsSize() async throws {
        let fixture = try OfferFixture(edid: fourteenFullScreen)
        await fixture.check(connect: 1)
        #expect(await fixture.offer.refit(with: fixture.actions))
        #expect(fixture.box.current == hex(1728, 1072, 60))
        #expect(fixture.panel.model.selectedEdidOption == FitThisMacTarget.fullScreen.optionID)
    }

    @Test func aRefusedRefitIsReportedAsTheMenusErrorsAre() async throws {
        let fixture = try OfferFixture(edid: fourteenFullScreen)
        fixture.box.lock.withLock { fixture.box.refuseSets = true }
        await fixture.check(connect: 1)

        let applied = await fixture.offer.refit(with: fixture.actions)

        #expect(!applied)
        #expect(fixture.box.current == fourteenFullScreen)
        #expect(fixture.panel.model.errorMessage?.hasPrefix("Failed to apply EDID") == true)
        #expect(fixture.offer.offer == nil)
    }

    @Test func withNothingRememberedTheClosestEntryIsOffered() async throws {
        let full = try OfferFixture(edid: fourteenFullScreen)
        await full.check(connect: 1)
        #expect(full.offer.offer?.target == .fullScreen)

        let maximized = try OfferFixture(edid: fourteenMaximized)
        await maximized.check(connect: 1)
        #expect(maximized.offer.offer?.target == .maximized)
        #expect(await maximized.offer.refit(with: maximized.actions))
        #expect(maximized.box.current == hex(1728, 944, 60))
    }

    @Test func fullScreenWhenNothingDecides() {
        let current = FittedEDID(width: 1504, height: 944, refreshHz: 60)
        #expect(RefitOffer.closestTarget(to: current, fullScreen: nil, maximized: nil) == .fullScreen)
        let fit = FitThisMac.fit(width: 1728, height: 1080, mode: .points)
        // The same shape both ways: a tie.
        #expect(RefitOffer.closestTarget(to: current, fullScreen: fit, maximized: fit) == .fullScreen)
        #expect(RefitOffer.closestTarget(to: current, fullScreen: nil, maximized: fit) == .maximized)
    }

    @Test func anUnsavedDevicesRememberedEntryIsNotUsed() async throws {
        let fixture = try OfferFixture(edid: fourteenFullScreen, deviceID: "manual-kvm")
        fixture.fit.rememberEntry(.maximized, forDeviceID: "manual-kvm")
        await fixture.check(connect: 1)
        #expect(fixture.offer.offer?.target == .fullScreen)
    }
}

@MainActor
@Suite("Refit offer: the entry last chosen for each KVM")
struct RefitOfferLastEntryTests {
    @Test func choosingAnEntryInTheMenuRemembersItForThatKVM() async throws {
        let fixture = try OfferFixture(edid: "", deviceID: "saved-kvm-a")
        fixture.actions.chooseEdidOption(FitThisMacTarget.maximized.optionID)
        #expect(fixture.fit.lastEntry(forDeviceID: "saved-kvm-a") == .maximized)
        #expect(fixture.fit.lastEntry(forDeviceID: "saved-kvm-b") == nil)

        fixture.actions.chooseEdidOption(FitThisMacTarget.fullScreen.optionID)
        #expect(fixture.fit.lastEntry(forDeviceID: "saved-kvm-a") == .fullScreen)

        // A preset or Custom leaves it as it was.
        fixture.actions.chooseEdidOption(EDIDCatalog.customOptionID)
        #expect(fixture.fit.lastEntry(forDeviceID: "saved-kvm-a") == .fullScreen)
        _ = await waitUntil { !fixture.panel.model.isApplyingEdid && fixture.edidSets.count == 2 }
    }

    @Test func eachKVMKeepsItsOwnOnThisMac() throws {
        let scratch = ScratchDefaults()
        let model = FitThisMacModel(defaults: scratch.defaults)
        model.rememberEntry(.maximized, forDeviceID: "saved-kvm-a")
        model.rememberEntry(.fullScreen, forDeviceID: "saved-kvm-b")

        // Another window, or the next launch.
        let other = FitThisMacModel(defaults: scratch.defaults)
        #expect(other.lastEntry(forDeviceID: "saved-kvm-a") == .maximized)
        #expect(other.lastEntry(forDeviceID: "saved-kvm-b") == .fullScreen)
        #expect(other.lastEntry(forDeviceID: "saved-kvm-c") == nil)

        let stored = scratch.defaults.dictionary(forKey: FitThisMacModel.lastEntriesKey) as? [String: String]
        #expect(stored == ["saved-kvm-a": "maximized", "saved-kvm-b": "fullScreen"])
    }

    @Test func anUnsavedDeviceIsNotRemembered() throws {
        let fixture = try OfferFixture(edid: "", deviceID: "manual-kvm")
        fixture.actions.chooseEdidOption(FitThisMacTarget.maximized.optionID)
        #expect(fixture.panel.scratch.defaults.dictionary(forKey: FitThisMacModel.lastEntriesKey) == nil)
    }
}

// MARK: - In the window

@MainActor
@Suite("Refit offer: the console window")
struct RefitOfferWindowTests {
    /// A console window as the app builds its content, on a session of its own, never shown.
    private func makeWindow(_ scratch: ScratchDefaults, catalog: KVMDeviceManager, link: RecordingSessionLink) -> (NSWindow, ConsoleSession) {
        let session = ConsoleSession(
            catalog: catalog,
            defaults: scratch.defaults,
            link: link,
            audioPreferences: AudioPreferences(defaults: scratch.defaults),
            connectionLog: .inMemory()
        )
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 1200, height: 800),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView().consoleSession(session).environmentObject(catalog))
        return (window, session)
    }

    private func close(_ window: NSWindow) {
        window.contentView = nil
        window.close()
    }

    /// Two windows; one connects to a KVM fitted for another screen. Only that window offers, once.
    @Test func onlyTheWindowThatConnectedOffersOncePerConnect() async throws {
        // The offer is off unless turned on in Settings › Display.
        let display = DisplayPreferences.shared
        let wasOffering = display.offersRefit
        display.offersRefit = true
        defer { display.offersRefit = wasOffering }
        let scratch = ScratchDefaults()
        let catalog = Fixtures.catalog(scratch)
        // An EDID of another size: whatever this Mac's screen is, it matches neither entry.
        let (stub, _) = edidDevice(hex(640, 480, 50))
        let link = RecordingSessionLink(catalog: catalog)
        link.client = { try stub.makeClient() }
        let (first, firstSession) = makeWindow(scratch, catalog: catalog, link: link)
        let (second, secondSession) = makeWindow(scratch, catalog: catalog, link: RecordingSessionLink(catalog: catalog))
        defer {
            close(first)
            close(second)
        }
        await waitUntil { firstSession.panels.openPanel != nil && secondSession.panels.openPanel != nil }

        _ = await firstSession.connect(to: Fixtures.device(host: "192.0.2.60"))
        #expect(firstSession.connectCount == 1)
        await waitUntil { firstSession.refitOffer.offer != nil }

        let offer = try #require(firstSession.refitOffer.offer)
        #expect(offer.current == FittedEDID(width: 640, height: 480, refreshHz: 50))
        #expect(offer.deviceName == "Test KVM")
        #expect(secondSession.refitOffer.offer == nil)
        #expect(secondSession.connectCount == 0)
        #expect(stub.requests(to: "/api/upgrade/get_edid").count >= 1)
        let reads = stub.requests(to: "/api/upgrade/get_edid").count

        // Not now; the window keeps redrawing, and nothing is read or offered again.
        firstSession.refitOffer.notNow()
        try await Task.sleep(for: .milliseconds(500))
        #expect(firstSession.refitOffer.offer == nil)
        #expect(stub.requests(to: "/api/upgrade/get_edid").count == reads)
        // Nothing was applied.
        #expect(stub.requests(to: "/api/upgrade/edid").isEmpty)

        // Disconnect and connect again: offered again.
        firstSession.disconnect()
        _ = await firstSession.connect(to: Fixtures.device(host: "192.0.2.60"))
        await waitUntil { firstSession.refitOffer.offer != nil }
        #expect(firstSession.refitOffer.offer != nil)
        #expect(firstSession.connectCount == 2)
        firstSession.disconnect()
    }
}

@MainActor
@Suite("Refit offer: a connect counts")
struct RefitOfferConnectCountTests {
    @Test func eachSuccessfulConnectCountsAndAFailedOneDoesNot() async {
        let scratch = ScratchDefaults()
        let catalog = Fixtures.catalog(scratch)
        let link = RecordingSessionLink(catalog: catalog)
        let session = ConsoleSession(catalog: catalog, defaults: scratch.defaults, link: link, connectionLog: .inMemory())

        _ = await session.connect(to: Fixtures.device(host: "192.0.2.61"))
        #expect(session.connectCount == 1)

        // The stream failing still leaves a connected session: it counts.
        session.disconnect()
        link.streamError = TestError(name: "no stream")
        _ = await session.connect(to: Fixtures.device(host: "192.0.2.61"))
        #expect(session.connectCount == 2)

        session.disconnect()
        link.streamError = nil
        link.signInError = KVMError.authenticationFailed
        _ = await session.connect(to: Fixtures.device(host: "192.0.2.61"))
        #expect(session.connectCount == 2)
    }
}
