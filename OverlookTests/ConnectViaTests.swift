import AppKit
import Foundation
import Testing
@testable import Overlook

/// Which address a connect goes through: a plain Connect uses the last-used address, an address
/// picked from the Connect menu is used as it is and becomes the last-used one, a failure makes
/// one attempt and says which address it tried, and the status line and the log name the address.
@MainActor
@Suite("Connect via an address")
struct ConnectViaTests {
    let scratch = ScratchDefaults()
    let credentials = FakeCredentialStore()
    let log = ConnectionLog.inMemory()
    let catalog: KVMDeviceManager

    static let lan = DeviceAddress(host: "192.168.0.131", port: 443)
    static let tailnet = DeviceAddress(host: "mdesktopkvm.tail1234.ts.net", port: 443)

    init() {
        catalog = Fixtures.catalog(scratch, credentials: credentials)
    }

    private func makeSession(_ link: RecordingSessionLink) -> ConsoleSession {
        ConsoleSession(catalog: catalog, defaults: scratch.defaults, link: link, connectionLog: log)
    }

    /// The Desk KVM saved with both addresses, LAN first, and nothing used yet.
    private func saveDesk() throws -> KVMDevice {
        try Fixtures.writeRecords([
            StoredDeviceRecordV2(
                id: "saved-192.168.0.131-443",
                nickname: "Desk",
                addresses: [.init(host: Self.lan.host, port: 443), .init(host: Self.tailnet.host, port: 443)],
                lastUsed: nil,
                type: "glinet_comet",
                capabilities: ["video_streaming"]
            ),
        ], to: scratch.defaults)
        let catalog = Fixtures.catalog(scratch, credentials: credentials)
        return try #require(catalog.availableDevices.first)
    }

    private func desk(in catalog: KVMDeviceManager) throws -> KVMDevice {
        try #require(catalog.availableDevices.first { $0.nickname == "Desk" })
    }

    /// Waits until `text` is in the log, or gives up.
    private func logged(_ text: String) async -> Bool {
        var turns = 0
        while !log.store.events.contains(where: { $0.message == text }), turns < 1_000 {
            await Task.yield()
            turns += 1
        }
        return log.store.events.contains { $0.message == text }
    }

    // MARK: - The menu

    @Test func theMenuListsEveryAddressWithItsTagAndMarksTheLastUsed() {
        var device = Fixtures.device(id: "saved-x", nickname: "Desk", host: Self.lan.host, addresses: [Self.lan, Self.tailnet])
        #expect(ConnectVia.items(for: device) == [
            .init(address: Self.lan, title: "192.168.0.131 (LAN)", isLastUsed: false),
            .init(address: Self.tailnet, title: "mdesktopkvm.tail1234.ts.net (Tailscale)", isLastUsed: false),
        ])

        device.lastUsedAddress = Self.tailnet
        #expect(ConnectVia.items(for: device) == [
            .init(address: Self.lan, title: "192.168.0.131 (LAN)", isLastUsed: false),
            .init(address: Self.tailnet, title: "mdesktopkvm.tail1234.ts.net (Tailscale) — last used", isLastUsed: true),
        ])
    }

    @Test func aDeviceWithOneAddressHasAOneItemMenu() {
        let device = Fixtures.device(nickname: nil, host: "kvm.example", port: 8443)
        #expect(ConnectVia.items(for: device).map(\.title) == ["kvm.example:8443"])
    }

    // MARK: - Plain Connect

    @Test func plainConnectUsesTheFirstAddressUntilOneIsUsed() async throws {
        _ = try saveDesk()
        let catalog = Fixtures.catalog(scratch, credentials: credentials)
        let link = RecordingSessionLink(catalog: catalog)
        let session = ConsoleSession(catalog: catalog, defaults: scratch.defaults, link: link, connectionLog: log)

        _ = await session.connect(to: ConnectVia.plainConnect(try desk(in: catalog)))

        #expect(link.steps.first == .signIn(host: Self.lan.host, password: nil))
    }

    @Test func plainConnectUsesTheLastUsedAddress() async throws {
        _ = try saveDesk()
        let catalog = Fixtures.catalog(scratch, credentials: credentials)
        catalog.setLastUsedAddress(Self.tailnet, for: try desk(in: catalog))
        let link = RecordingSessionLink(catalog: catalog)
        let session = ConsoleSession(catalog: catalog, defaults: scratch.defaults, link: link, connectionLog: log)

        _ = await session.connect(to: ConnectVia.plainConnect(try desk(in: catalog)))

        #expect(link.steps.first == .signIn(host: Self.tailnet.host, password: nil))
        #expect(session.connection.connectedDevice?.address == Self.tailnet)
    }

    // MARK: - Picking an address

    @Test func pickingAnAddressConnectsThroughExactlyThatOneAndMakesItLastUsed() async throws {
        _ = try saveDesk()
        let catalog = Fixtures.catalog(scratch, credentials: credentials)
        let link = RecordingSessionLink(catalog: catalog)
        let session = ConsoleSession(catalog: catalog, defaults: scratch.defaults, link: link, connectionLog: log)

        let target = ConnectVia.pick(Self.tailnet, of: try desk(in: catalog), in: catalog)
        // Recorded on the pick, before the connect has done anything.
        #expect(try desk(in: catalog).lastUsedAddress == Self.tailnet)

        _ = await session.connect(to: target)

        #expect(link.steps.filter { if case .signIn = $0 { return true } else { return false } }
            == [.signIn(host: Self.tailnet.host, password: nil)])
        #expect(link.steps.contains(.startStream(host: Self.tailnet.host)))

        // The next plain Connect repeats the choice.
        session.disconnect()
        let again = RecordingSessionLink(catalog: catalog)
        let next = ConsoleSession(catalog: catalog, defaults: scratch.defaults, link: again, connectionLog: log)
        _ = await next.connect(to: ConnectVia.plainConnect(try desk(in: catalog)))
        #expect(again.steps.first == .signIn(host: Self.tailnet.host, password: nil))
    }

    @Test func aPickThatFailsStillBecomesLastUsed() async throws {
        _ = try saveDesk()
        let catalog = Fixtures.catalog(scratch, credentials: credentials)
        let link = RecordingSessionLink(catalog: catalog)
        link.signInError = KVMError.connectionFailed
        let session = ConsoleSession(catalog: catalog, defaults: scratch.defaults, link: link, connectionLog: log)

        _ = await session.connect(to: ConnectVia.pick(Self.tailnet, of: try desk(in: catalog), in: catalog))

        #expect(try desk(in: catalog).lastUsedAddress == Self.tailnet)
        #expect(ConnectVia.plainConnect(try desk(in: catalog)).address == Self.tailnet)
    }

    // MARK: - A failed connect

    @Test func aFailedConnectMakesOneAttemptAndNamesTheAddress() async throws {
        _ = try saveDesk()
        let catalog = Fixtures.catalog(scratch, credentials: credentials)
        let link = RecordingSessionLink(catalog: catalog)
        link.signInError = KVMError.connectionFailed
        let session = ConsoleSession(catalog: catalog, defaults: scratch.defaults, link: link, connectionLog: log)
        let device = ConnectVia.plainConnect(try desk(in: catalog))

        let outcome = await session.connect(to: device)

        guard case .failed(let error) = outcome else {
            Issue.record("Expected a failure, got \(outcome)")
            return
        }
        // One sign-in, through the LAN address, and nothing after it: no second address tried.
        #expect(link.steps == [.signIn(host: Self.lan.host, password: nil)])
        #expect(session.connection.connectedDevice == nil)
        #expect(session.isIdle)
        #expect(ConnectVia.failureMessage(address: device.address, deviceHasOtherAddresses: true, error: error)
            == "Couldn't reach 192.168.0.131 (LAN). To use another address, choose it from the Connect menu.")
        #expect(await logged("Connect via 192.168.0.131 (LAN) failed: \(KVMError.connectionFailed.localizedDescription)"))
    }

    @Test func theFailureMessageFitsTheDeviceAndTheError() {
        #expect(ConnectVia.failureMessage(address: Self.lan, deviceHasOtherAddresses: false, error: KVMError.connectionFailed)
            == "Couldn't reach 192.168.0.131 (LAN).")
        let timeout = ConnectVia.failureMessage(address: Self.tailnet, deviceHasOtherAddresses: true, error: URLError(.timedOut))
        #expect(timeout.hasPrefix("Couldn't reach mdesktopkvm.tail1234.ts.net (Tailscale). To use another address, choose it from the Connect menu.\n\n"))
        let other = ConnectVia.failureMessage(address: DeviceAddress(host: "kvm.example", port: 8443), deviceHasOtherAddresses: false, error: TestError(name: "boom"))
        #expect(other.hasPrefix("Couldn't connect to kvm.example:8443.\n\n"))
        #expect(other.contains("boom"))
    }

    // MARK: - Status and log

    @Test func theStatusLineAndTheLogNameTheAddressUsed() async throws {
        _ = try saveDesk()
        let catalog = Fixtures.catalog(scratch, credentials: credentials)
        let link = RecordingSessionLink(catalog: catalog)
        let session = ConsoleSession(catalog: catalog, defaults: scratch.defaults, link: link, connectionLog: log)

        _ = await session.connect(to: ConnectVia.pick(Self.tailnet, of: try desk(in: catalog), in: catalog))

        let connected = try #require(session.connection.connectedDevice)
        #expect(ConnectVia.statusText(connectedThrough: connected.address) == "Connected via mdesktopkvm.tail1234.ts.net (Tailscale)")
        #expect(ConnectVia.statusText(connectedThrough: Self.lan) == "Connected via 192.168.0.131 (LAN)")
        #expect(await logged("Connecting via mdesktopkvm.tail1234.ts.net (Tailscale)"))
        #expect(await logged("Connected via mdesktopkvm.tail1234.ts.net (Tailscale)"))
        // The log's device tag stays the address, not the nickname.
        let line = log.store.events.first { $0.message == "Connected via mdesktopkvm.tail1234.ts.net (Tailscale)" }
        #expect(line?.source?.device == "mdesktopkvm.tail1234.ts.net")
    }

    @Test func aPasswordPromptIsNotLoggedAsAFailure() async throws {
        let link = RecordingSessionLink(catalog: catalog)
        link.signInError = KVMError.authenticationFailed
        let session = makeSession(link)

        _ = await session.connect(to: Fixtures.device(host: "192.0.2.5"))

        #expect(await logged("Connecting via 192.0.2.5"))
        #expect(log.store.events.contains { $0.message.contains("failed") } == false)
    }
}

/// `overlook://connect?device=<nickname>&via=<address>` and the Shortcuts actions' KVMs: which
/// saved KVM a link names and through which of its addresses, what it says when there is none,
/// the link the Edit sheet copies, and the KVMs Shortcuts offers.
@MainActor
@Suite("Links and Shortcuts")
struct OverlookLinkTests {
    static let lan = DeviceAddress(host: "192.168.0.131", port: 443)
    static let tailnet = DeviceAddress(host: "mdesktopkvm.tail1234.ts.net", port: 443)

    /// "Linux KVM", saved with its LAN address and its Tailscale name, last used over Tailscale.
    static var desk: KVMDevice {
        var device = Fixtures.device(id: "saved-desk", nickname: "Linux KVM", host: lan.host, addresses: [lan, tailnet], authToken: "token")
        device.lastUsedAddress = tailnet
        return ConnectVia.plainConnect(device)
    }

    /// A saved KVM with no nickname, on a port of its own.
    static let rack = Fixtures.device(id: "saved-rack", nickname: nil, host: "10.0.0.5", port: 8443)
    /// Found by a scan and never connected: not saved, so no link reaches it.
    static let scanned = Fixtures.device(id: "scanned-10.0.0.9", nickname: "Lab KVM", host: "10.0.0.9")

    static var devices: [KVMDevice] { [desk, rack, scanned] }

    private func parse(_ text: String) -> OverlookLink.Connect? {
        URL(string: text).flatMap(OverlookLink.parse)
    }

    private func resolve(_ text: String) -> Result<KVMDevice, OverlookLink.Failure>? {
        parse(text).map { OverlookLink.resolve($0, in: Self.devices) }
    }

    // MARK: Reading a link

    @Test func aLinkGivesTheKVMAndTheAddress() {
        #expect(parse("overlook://connect?device=Linux%20KVM&via=192.168.0.131")
            == OverlookLink.Connect(device: "Linux KVM", via: "192.168.0.131"))
        #expect(parse("overlook://connect?device=Linux%20KVM") == OverlookLink.Connect(device: "Linux KVM", via: nil))
        #expect(parse("overlook:///connect?device=rack") == OverlookLink.Connect(device: "rack", via: nil))
        #expect(parse("OVERLOOK://Connect?Device=rack&via=") == OverlookLink.Connect(device: "rack", via: nil))
    }

    @Test func aLinkWithoutAKVMOrForAnotherActionIsNotRead() {
        #expect(parse("overlook://connect") == nil)
        #expect(parse("overlook://connect?device=%20%20") == nil)
        #expect(parse("overlook://disconnect?device=rack") == nil)
        #expect(parse("https://connect?device=rack") == nil)
    }

    // MARK: Which KVM, through which address

    @Test func theNicknameMatchesWithoutRegardToCaseThroughTheLastUsedAddress() throws {
        let device = try #require(try resolve("overlook://connect?device=linux%20kvm")?.get())

        #expect(device.id == "saved-desk")
        #expect(device.address == Self.tailnet)
    }

    @Test func viaPicksOneOfTheKVMsSavedAddresses() throws {
        let device = try #require(try resolve("overlook://connect?device=Linux%20KVM&via=192.168.0.131")?.get())
        #expect(device.address == Self.lan)

        let withPort = try #require(try resolve("overlook://connect?device=Linux%20KVM&via=192.168.0.131:443")?.get())
        #expect(withPort.address == Self.lan)
    }

    @Test func aKVMCanBeNamedByAnyOfItsAddresses() throws {
        let byTailnet = try #require(try resolve("overlook://connect?device=mdesktopkvm.tail1234.ts.net")?.get())
        #expect(byTailnet.id == "saved-desk")
        #expect(byTailnet.address == Self.tailnet)

        // No port, or 443, finds the host at whatever port it is saved with.
        let rack = try #require(try resolve("overlook://connect?device=10.0.0.5")?.get())
        #expect(rack.id == "saved-rack")
        #expect(rack.address == DeviceAddress(host: "10.0.0.5", port: 8443))
        #expect(resolve("overlook://connect?device=10.0.0.5:9000") == .failure(.noDevice("10.0.0.5:9000")))
    }

    @Test func anUnknownOrUnsavedKVMConnectsNowhere() {
        #expect(resolve("overlook://connect?device=Nope") == .failure(.noDevice("Nope")))
        #expect(resolve("overlook://connect?device=Lab%20KVM") == .failure(.noDevice("Lab KVM")))
        #expect(OverlookLink.Failure.noDevice("Nope").message == "No saved KVM named “Nope”")
    }

    @Test func anAddressTheKVMDoesNotHaveConnectsNowhere() {
        #expect(resolve("overlook://connect?device=Linux%20KVM&via=10.0.0.5")
            == .failure(.noAddress(device: "Linux KVM", via: "10.0.0.5")))
        #expect(OverlookLink.Failure.noAddress(device: "Linux KVM", via: "10.0.0.5").message
            == "No saved KVM named “Linux KVM” at 10.0.0.5")
    }

    // MARK: The link the Edit sheet copies

    @Test func theLinkNamesTheKVMByItsNicknameAndReadsBackWhole() throws {
        #expect(OverlookLink.connectLink(name: "Linux KVM") == "overlook://connect?device=Linux%20KVM")

        let awkward = "A&B = C+D #1"
        let link = OverlookLink.connectLink(name: awkward)
        #expect(parse(link) == OverlookLink.Connect(device: awkward, via: nil))
    }

    @Test func theEditSheetsLinkFollowsTheNameAsTyped() {
        let model = DeviceEditModel(device: Self.desk)
        #expect(model.link == "overlook://connect?device=Linux%20KVM")

        model.name = "Rack 2"
        #expect(model.link == "overlook://connect?device=Rack%202")

        // An empty name shows the address, so the link names the KVM by the one used last.
        model.name = "  "
        #expect(model.link == "overlook://connect?device=mdesktopkvm.tail1234.ts.net")

        #expect(DeviceEditModel(device: Self.scanned).link == nil)
    }

    @Test func copyLinkPutsTheLinkOnThePasteboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("OverlookTests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        DeviceEditModel(device: Self.desk).copyLink(to: pasteboard)

        #expect(pasteboard.string(forType: .string) == "overlook://connect?device=Linux%20KVM")
    }

    @Test func theAppRegistersTheOverlookScheme() throws {
        let types = try #require(Bundle.main.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]])
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        #expect(schemes.contains(OverlookLink.scheme))
    }

    // MARK: The KVMs Shortcuts offers

    @Test func shortcutsListsTheSavedKVMsByNicknameOrAddress() {
        #expect(KVMEntity.entities(from: Self.devices) == [
            KVMEntity(id: "saved-desk", name: "Linux KVM", addresses: ["mdesktopkvm.tail1234.ts.net", "192.168.0.131"]),
            KVMEntity(id: "saved-rack", name: "10.0.0.5:8443", addresses: ["10.0.0.5:8443"]),
        ])
    }

    @Test func shortcutsFindsKVMsByPartOfTheirNameOrAddress() {
        #expect(KVMEntity.entities(matching: "linux", in: Self.devices).map(\.id) == ["saved-desk"])
        #expect(KVMEntity.entities(matching: "TAIL1234", in: Self.devices).map(\.id) == ["saved-desk"])
        #expect(KVMEntity.entities(matching: "10.0.0", in: Self.devices).map(\.id) == ["saved-rack"])
        #expect(KVMEntity.entities(matching: "lab", in: Self.devices).isEmpty)
        #expect(KVMEntity.entities(matching: " ", in: Self.devices).map(\.id) == ["saved-desk", "saved-rack"])
    }
}
