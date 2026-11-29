import Foundation
import Testing
@testable import Overlook

/// kvmd's HID state with a jiggler object, as `GET /api/hid` and `hid` events carry it.
func kvmdHIDState(jigglerActive: Bool, available: Bool = true) -> JSONValue {
    .object([
        "online": .bool(true),
        "connected": .bool(true),
        "mouse": .object(["absolute": .bool(true)]),
        "jiggler": .object([
            "enabled": .bool(available),
            "active": .bool(jigglerActive),
            "interval": .int(20),
            "schedule": .array([]),
        ]),
    ])
}

/// A device whose jiggler follows `hid/set_params?jiggler=`, as kvmd's does, and on firmware that
/// has it `hid/set_jiggler_config` too.
final class FakeJiggler: @unchecked Sendable {
    private let lock = NSLock()
    private var active = false

    /// What `hid/set_jiggler_config` answers when the firmware does not have it: kvmd's 404 for a
    /// route it does not know, or a 405 where only another method is routed there. Nil for
    /// firmware that has it. The default is the public kvmd source's, which has only
    /// `hid/set_params`.
    let missingConfigStatus: Int?

    init(missingConfigStatus: Int? = 404) {
        self.missingConfigStatus = missingConfigStatus
    }

    var isActive: Bool {
        get { lock.withLock { active } }
        set { lock.withLock { active = newValue } }
    }

    func handle(_ request: StubDevice.Request) -> StubDevice.Response? {
        switch request.path {
        case "/api/hid/set_jiggler_config":
            if let missingConfigStatus {
                return StubDevice.Response(
                    status: missingConfigStatus,
                    body: Data(#"{"ok": false, "result": {"error": "HTTPNotFound", "error_msg": "Not Found"}}"#.utf8)
                )
            }
            if let enabled = request.bodyJSON?["enabled"]?.boolValue {
                isActive = enabled
            }
            return .ok()
        case "/api/hid/set_params":
            if let value = request.query["jiggler"] {
                isActive = value == "true"
            }
            return .ok()
        case "/api/hid":
            return .ok(kvmdHIDState(jigglerActive: isActive))
        default:
            return nil
        }
    }
}

@Suite("Mouse jiggler state")
struct MouseJigglerStateTests {
    @Test func readsTheJigglerFromKvmdsHIDState() {
        let state = GLKVMJigglerState(hidState: kvmdHIDState(jigglerActive: true))
        #expect(state == GLKVMJigglerState(isAvailable: true, isActive: true, interval: 20))
        #expect(GLKVMJigglerState(hidState: kvmdHIDState(jigglerActive: false, available: false))?.isAvailable == false)
    }

    @Test func aStateWithoutAJigglerReadsAsNone() {
        #expect(GLKVMJigglerState(hidState: .object(["online": .bool(true)])) == nil)
        #expect(GLKVMJigglerState(hidState: nil) == nil)
    }
}

/// Which of kvmd's two jiggler switches a client uses: `hid/set_jiggler_config` where the
/// firmware has it, `hid/set_params` where that answers 404 or 405, remembered after the first.
@MainActor
@Suite("Mouse jiggler switch")
struct MouseJigglerSwitchTests {
    let log = SessionLog(destination: .inMemory())

    private func device(_ jiggler: FakeJiggler) -> StubDevice {
        StubDevice { request in jiggler.handle(request) ?? .ok() }
    }

    private func linesLogged(_ text: String) async -> Int {
        let marker = "flush-\(UUID().uuidString)"
        log.debug(.device, marker)
        await waitUntil { log.store.events(in: .allDevices).contains { $0.message.contains(marker) } }
        return log.store.events(in: .allDevices).filter { $0.message.contains(text) }.count
    }

    @Test func firmwareWithTheJigglerConfigSwitchGetsIt() async throws {
        let jiggler = FakeJiggler(missingConfigStatus: nil)
        let stub = device(jiggler)
        let client = try stub.makeClient(log: log)

        try await client.setMouseJiggler(true)
        #expect(jiggler.isActive)
        try await client.setMouseJiggler(false)
        #expect(!jiggler.isActive)

        let requests = stub.requests
        #expect(requests.map(\.method) == ["POST", "POST"])
        #expect(requests.map(\.path) == ["/api/hid/set_jiggler_config", "/api/hid/set_jiggler_config"])
        #expect(requests.map(\.bodyJSON) == [.object(["enabled": .bool(true)]), .object(["enabled": .bool(false)])])
        #expect(stub.requests(to: "/api/hid/set_params").isEmpty)
        #expect(client.jigglerSwitch == .jigglerConfig)
        #expect(await linesLogged("Mouse jiggler: this device switches it with api/hid/set_jiggler_config") == 1)
    }

    @Test(arguments: [404, 405])
    func firmwareWithoutItFallsBackToSetParamsAndRemembers(_ status: Int) async throws {
        let jiggler = FakeJiggler(missingConfigStatus: status)
        let stub = device(jiggler)
        let client = try stub.makeClient(log: log)

        try await client.setMouseJiggler(true)
        #expect(jiggler.isActive)
        #expect(stub.requests.map(\.path) == ["/api/hid/set_jiggler_config", "/api/hid/set_params"])
        #expect(client.jigglerSwitch == .setParams)

        // The second switch goes straight to the one that worked.
        try await client.setMouseJiggler(false)
        #expect(!jiggler.isActive)
        #expect(stub.requests.map(\.path) == ["/api/hid/set_jiggler_config", "/api/hid/set_params", "/api/hid/set_params"])
        #expect(stub.requests(to: "/api/hid/set_params").map(\.query) == [["jiggler": "true"], ["jiggler": "false"]])
        #expect(await linesLogged("Mouse jiggler: this device switches it with api/hid/set_params") == 1)
    }

    @Test(arguments: [401, 500, 502])
    func anyOtherFailureIsThrownAndNothingIsRemembered(_ status: Int) async throws {
        let stub = StubDevice { _ in StubDevice.Response(status: status, body: Data()) }
        let client = try stub.makeClient(log: log)

        var thrownStatus: Int?
        do {
            try await client.setMouseJiggler(true)
        } catch GLKVMClient.ClientError.httpError(let statusCode, _) {
            thrownStatus = statusCode
        }

        #expect(thrownStatus == status)
        #expect(stub.requests.map(\.path) == ["/api/hid/set_jiggler_config"])
        #expect(client.jigglerSwitch == nil)
        #expect(await linesLogged("Mouse jiggler: this device switches it") == 0)
    }

    @Test func aFallbackThatFailsIsThrownAndNothingIsRemembered() async throws {
        let stub = StubDevice { request in
            request.path == "/api/hid/set_jiggler_config"
                ? StubDevice.Response(status: 404, body: Data())
                : StubDevice.Response(status: 503, body: Data())
        }
        let client = try stub.makeClient(log: log)

        var thrownStatus: Int?
        do {
            try await client.setMouseJiggler(true)
        } catch GLKVMClient.ClientError.httpError(let statusCode, _) {
            thrownStatus = statusCode
        }

        #expect(thrownStatus == 503)
        #expect(stub.requests.map(\.path) == ["/api/hid/set_jiggler_config", "/api/hid/set_params"])
        #expect(client.jigglerSwitch == nil)
    }
}

@MainActor
@Suite("Mouse jiggler toggle")
struct MouseJigglerToggleTests {
    let config = FakeUserConfig([
        "mouse_jiggle": .bool(false),
        "theme_mode": .string("0"),
        "language": .string("de"),
    ])
    let jiggler = FakeJiggler()
    let fixture: SettingsPanelFixture

    init() throws {
        let config = self.config
        let jiggler = self.jiggler
        let device = StubDevice { request in
            if let answer = jiggler.handle(request) { return answer }
            return try await config.handle(request)
        }
        fixture = try SettingsPanelFixture(device: device, config: config.stored)
    }

    private var input: InputManager { fixture.input }
    private var actions: WebUISettingsActions { fixture.actions }

    private func hidEvent(jigglerActive: Bool) -> GLKVMWebSocketEvent {
        GLKVMWebSocketEvent(eventType: "hid", event: kvmdHIDState(jigglerActive: jigglerActive))
    }

    @Test func theToggleShowsWhatTheDeviceReports() {
        #expect(input.deviceJiggler == nil)
        #expect(actions.mouseJigglerBinding.wrappedValue == false)

        input.handleDeviceEvent(hidEvent(jigglerActive: true))
        #expect(actions.mouseJigglerBinding.wrappedValue == true)

        // A partial event without the jiggler leaves it as it was.
        input.handleDeviceEvent(GLKVMWebSocketEvent(eventType: "hid", event: .object(["connected": .bool(true)])))
        #expect(actions.mouseJigglerBinding.wrappedValue == true)

        input.handleDeviceEvent(hidEvent(jigglerActive: false))
        #expect(actions.mouseJigglerBinding.wrappedValue == false)
    }

    @Test func anotherDeviceStartsUnknown() {
        input.transportMode = .webRTC
        input.handleDeviceEvent(hidEvent(jigglerActive: true))
        input.setGLKVMClient(nil)
        #expect(input.deviceJiggler == nil)
    }

    @Test func switchingOnDrivesTheDeviceAndShowsItsAnswer() async {
        actions.mouseJigglerBinding.wrappedValue = true

        #expect(await waitUntil { input.deviceJiggler?.isActive == true && !fixture.model.isApplyingJiggler })
        #expect(jiggler.isActive)
        let setParams = fixture.device.requests(to: "/api/hid/set_params")
        #expect(setParams.map(\.query) == [["jiggler": "true"]])
        #expect(actions.mouseJigglerBinding.wrappedValue == true)

        // The web UI's record of its switch follows, and nothing else in the config changes.
        #expect(await waitUntil { config.stored["mouse_jiggle"] == .bool(true) && !fixture.model.isApplying })
        #expect(config.stored["language"] == .string("de"))
        #expect(config.stored["theme_mode"] == .string("0"))
        #expect(fixture.model.errorHistory.isEmpty)
    }

    @Test func theToggleFollowsTheDeviceNotTheConfig() async {
        // The config says on; the device says off. The device wins.
        jiggler.isActive = false
        fixture.model.config?.mouseJiggle = true
        input.handleDeviceEvent(hidEvent(jigglerActive: false))
        #expect(actions.mouseJigglerBinding.wrappedValue == false)

        actions.mouseJigglerBinding.wrappedValue = true
        #expect(await waitUntil { input.deviceJiggler?.isActive == true })
        actions.mouseJigglerBinding.wrappedValue = false
        #expect(await waitUntil { input.deviceJiggler?.isActive == false && !fixture.model.isApplyingJiggler })
        #expect(!jiggler.isActive)
    }
}
