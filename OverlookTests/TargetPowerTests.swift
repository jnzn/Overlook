import Foundation
import Testing
@testable import Overlook

// MARK: - kvmd's replies

/// Wake-on-LAN replies, from GL.iNet's kvmd SOURCE (`kvmd/apps/kvmd/api/wol.py`), wrapped by
/// `make_json_response` as every reply is. Not captured from an RM10.
enum WolReplies {
    /// `GET /api/wol/list`: the KVM's `wol_list.json` as written by `wol/add`.
    static let list = #"""
    {"ok": true, "result": {"devices": [
        {"ip": "192.168.0.20", "mac": "AA:BB:CC:DD:EE:01", "name": "linux-box"},
        {"ip": "", "mac": "aa:bb:cc:dd:ee:02", "name": "nas"}
    ]}}
    """#
    /// `GET /api/wol/list` before anything was ever added: no file, an empty list.
    static let empty = #"{"ok": true, "result": {"devices": []}}"#
    /// `GET /api/wol/scan`: each machine named `device-` and its MAC's last four digits.
    static let scan = #"""
    {"ok": true, "result": {"devices": [
        {"ip": "192.168.0.31", "mac": "11:22:33:44:55:66", "name": "device-5566"},
        {"ip": "192.168.0.20", "mac": "aa:bb:cc:dd:ee:01", "name": "device-ee01"}
    ]}}
    """#
    /// `POST /api/wol/wake`.
    static let wake = #"{"ok": true, "result": {"result": "WOL packet sent to AA:BB:CC:DD:EE:01"}}"#
    /// `POST /api/wol/add`.
    static let add = #"{"ok": true, "result": {"action": "added", "device": {"ip": "", "mac": "11:22:33:44:55:66", "name": "device-5566"}, "ok": true}}"#
    /// `POST /api/wol/remove` for a MAC not on the list.
    static let removeNotFound = #"{"ok": false, "result": {"error": "Device not found", "ok": false}}"#
}

private func reply(_ json: String, status: Int = 200) -> StubDevice.Response {
    StubDevice.Response(status: status, body: Data(json.utf8))
}

private func result(_ json: String) throws -> JSONValue {
    try JSONDecoder().decode(GLKVMResponse<JSONValue>.self, from: Data(json.utf8)).result
}

private let linuxBox = WakeMachine(name: "linux-box", mac: "AA:BB:CC:DD:EE:01", ip: "192.168.0.20")
private let nas = WakeMachine(name: "nas", mac: "aa:bb:cc:dd:ee:02", ip: "")

// MARK: - Wake list

@Suite("Wake list")
struct WakeListTests {
    @Test func theListIsReadInTheKVMsOrder() throws {
        let machines = try WakeMachine.list(from: result(WolReplies.list))
        #expect(machines == [linuxBox, nas])
        #expect(machines.map(\.id) == ["aa:bb:cc:dd:ee:01", "aa:bb:cc:dd:ee:02"])
    }

    @Test func noFileIsAnEmptyList() throws {
        #expect(try WakeMachine.list(from: result(WolReplies.empty)).isEmpty)
        #expect(WakeMachine.list(from: .object([:])).isEmpty)
    }

    @Test func aMachineWithoutANameIsCalledByItsMACAndOneWithoutAMACIsSkipped() {
        let json = JSONValue.object(["devices": .array([
            .object(["mac": .string("aa:bb:cc:dd:ee:03"), "name": .string("  ")]),
            .object(["name": .string("no mac"), "ip": .string("10.0.0.1")]),
        ])])
        #expect(WakeMachine.list(from: json) == [WakeMachine(name: "aa:bb:cc:dd:ee:03", mac: "aa:bb:cc:dd:ee:03", ip: "")])
    }

    @Test func aMACListedTwiceInDifferentCaseIsKeptOnce() {
        let json = JSONValue.object(["devices": .array([
            .object(["mac": .string("AA:BB:CC:DD:EE:01"), "name": .string("first")]),
            .object(["mac": .string("aa-bb-cc-dd-ee-01"), "name": .string("second")]),
        ])])
        #expect(WakeMachine.list(from: json).map(\.name) == ["first"])
    }

    @Test(arguments: [
        ("aa:bb:cc:dd:ee:ff", "aa:bb:cc:dd:ee:ff"),
        ("AA:BB:CC:DD:EE:FF", "aa:bb:cc:dd:ee:ff"),
        ("aa-bb-cc-dd-ee-ff", "aa:bb:cc:dd:ee:ff"),
        ("  aabbccddeeff ", "aa:bb:cc:dd:ee:ff"),
        ("00:11:22:33:44:55", "00:11:22:33:44:55"),
    ])
    func validMACs(text: String, normalized: String) {
        #expect(MACAddress.normalized(text) == normalized)
    }

    @Test(arguments: ["", "aa:bb:cc:dd:ee", "aa:bb:cc:dd:ee:ff:00", "aa:bb:cc:dd:ee:fg", "a:bb:cc:dd:ee:fff",
                      "aabbccddeef", "aa::bb:cc:dd:ee", "aa bb cc dd ee ff", "ａａ:bb:cc:dd:ee:ff", "linux-box"])
    func invalidMACs(text: String) {
        #expect(MACAddress.normalized(text) == nil)
    }
}

// MARK: - Choosing the machine

@Suite("Wake: the default machine")
@MainActor
struct WakeDefaultTests {
    @Test func eachSavedKVMRemembersItsDefault() {
        let scratch = ScratchDefaults()
        let preferences = WakeTargetPreferences(defaults: scratch.defaults)
        #expect(preferences.defaultMachineID(forDeviceID: "saved-a") == nil)
        preferences.setDefaultMachineID(linuxBox.id, forDeviceID: "saved-a")
        preferences.setDefaultMachineID(nas.id, forDeviceID: "saved-b")

        let later = WakeTargetPreferences(defaults: scratch.defaults)
        #expect(later.defaultMachineID(forDeviceID: "saved-a") == "aa:bb:cc:dd:ee:01")
        #expect(later.defaultMachineID(forDeviceID: "saved-b") == "aa:bb:cc:dd:ee:02")
        later.setDefaultMachineID(nil, forDeviceID: "saved-a")
        #expect(later.defaultMachineID(forDeviceID: "saved-a") == nil)
    }

    @Test func aNameInAnyCaseOrAMACChoosesTheMachine() {
        let machines = [linuxBox, nas]
        #expect(WakeChoice.resolve(named: "LINUX-BOX", in: machines, defaultID: nil) == .success(linuxBox))
        #expect(WakeChoice.resolve(named: "aa-bb-cc-dd-ee-02", in: machines, defaultID: nil) == .success(nas))
        #expect(WakeChoice.resolve(named: "printer", in: machines, defaultID: nas.id) == .failure(.noMachine("printer")))
    }

    @Test func noNameChoosesTheDefaultWhileItIsListed() {
        let machines = [linuxBox, nas]
        #expect(WakeChoice.resolve(named: nil, in: machines, defaultID: nas.id) == .success(nas))
        #expect(WakeChoice.resolve(named: nil, in: machines, defaultID: nil) == .failure(.noDefault))
        #expect(WakeChoice.resolve(named: nil, in: [linuxBox], defaultID: nas.id) == .failure(.noDefault))
    }

    @Test func theShortcutsActionSaysWhichMachineItCouldNotFind() {
        #expect(OverlookIntentError(.noMachine("printer"), kvm: "Desk").message == "“printer” isn't on Desk's wake list.")
        #expect(OverlookIntentError(.noDefault, kvm: "Desk") == .noDefaultWakeMachine("Desk"))
        #expect(OverlookIntentError(.notConnected, kvm: "Desk") == .notConnected("Desk"))
    }
}

// MARK: - The menu

@Suite("Power menu: wake")
struct PowerMenuWakeTests {
    @Test func disconnectedShowsNothingToWakeAndIsGreyedOut() {
        let menu = PowerMenuModel(isConnected: false, machines: [linuxBox, nas], defaultID: linuxBox.id)
        #expect(!menu.isWakeEnabled)
        #expect(menu.machines.isEmpty)
        #expect(menu.defaultMachine == nil)
    }

    @Test func theDefaultMachineIsOneClick() {
        let menu = PowerMenuModel(isConnected: true, machines: [linuxBox, nas], defaultID: nas.id)
        #expect(menu.isWakeEnabled)
        #expect(menu.machines == [linuxBox, nas])
        #expect(menu.defaultMachine == nas)
        #expect(PowerMenuModel.wakeTitle(for: nas) == "Wake nas")
        #expect(PowerMenuModel.wakeSentNotice(for: linuxBox) == "Wake sent to linux-box")
    }

    @Test func noDefaultOrOneNoLongerListedHasNoOneClickItem() {
        #expect(PowerMenuModel(isConnected: true, machines: [linuxBox], defaultID: nil).defaultMachine == nil)
        #expect(PowerMenuModel(isConnected: true, machines: [linuxBox], defaultID: nas.id).defaultMachine == nil)
    }
}

// MARK: - Through the client

@Suite("Wake list: client")
struct WakeListClientTests {
    @Test func theListIsAGet() async throws {
        let stub = StubDevice { _ in reply(WolReplies.list) }
        let machines = try await stub.makeClient().getWakeList()
        #expect(machines.map(\.name) == ["linux-box", "nas"])
        #expect(stub.requests(to: "/api/wol/list").first?.method == "GET")
    }

    @Test func aScanIsAGet() async throws {
        let stub = StubDevice { _ in reply(WolReplies.scan) }
        let found = try await stub.makeClient().scanForWakeMachines()
        #expect(found.map(\.name) == ["device-5566", "device-ee01"])
        #expect(stub.requests(to: "/api/wol/scan").first?.method == "GET")
    }

    @Test func wakeAddAndRemoveAreKvmdsQuery() async throws {
        let stub = StubDevice { request in
            reply(request.path == "/api/wol/add" ? WolReplies.add : WolReplies.wake)
        }
        let client = try stub.makeClient()

        try await client.wake(mac: "AA:BB:CC:DD:EE:01")
        try await client.addWakeMachine(mac: "11:22:33:44:55:66", ip: "", name: "")
        try await client.addWakeMachine(mac: "11:22:33:44:55:66", ip: "192.168.0.31", name: "pi")
        try await client.removeWakeMachine(mac: "aa:bb:cc:dd:ee:02")

        let wake = try #require(stub.requests(to: "/api/wol/wake").first)
        #expect(wake.method == "POST")
        #expect(wake.query == ["mac": "AA:BB:CC:DD:EE:01"])
        let adds = stub.requests(to: "/api/wol/add")
        #expect(adds.map(\.query) == [
            ["mac": "11:22:33:44:55:66"],
            ["mac": "11:22:33:44:55:66", "ip": "192.168.0.31", "name": "pi"],
        ])
        #expect(stub.requests(to: "/api/wol/remove").first?.query == ["mac": "aa:bb:cc:dd:ee:02"])
    }

    @Test func removingAMachineNotListedIsA404() async throws {
        let stub = StubDevice { _ in reply(WolReplies.removeNotFound, status: 404) }
        do {
            try await stub.makeClient().removeWakeMachine(mac: "aa:bb:cc:dd:ee:09")
            Issue.record("Expected a 404")
        } catch GLKVMClient.ClientError.httpError(let status, _) {
            #expect(status == 404)
        }
    }
}

// MARK: - The session's model

/// What a model sent and showed, against a stubbed KVM whose list is `WolReplies.list`.
@MainActor
private final class PowerHarness {
    let scratch = ScratchDefaults()
    let stub: StubDevice
    let client: GLKVMClient
    let model: TargetPowerModel
    var notices: [(title: String, isError: Bool)] = []

    init(handler: StubDevice.Handler? = nil) throws {
        let listAndWake: StubDevice.Handler = { request in
            reply(request.path == "/api/wol/list" ? WolReplies.list : WolReplies.wake)
        }
        stub = StubDevice(handler: handler ?? listAndWake)
        let client = try stub.makeClient()
        self.client = client
        model = TargetPowerModel(defaults: scratch.defaults) { client }
        model.notify = { [unowned self] title, _, isError in
            self.notices.append((title, isError))
        }
    }
}

@Suite("Wake: the session's model")
@MainActor
struct TargetPowerModelTests {
    @Test func theDefaultIsKeptPerSavedKVM() async throws {
        let harness = try PowerHarness()
        let model = harness.model
        await model.refreshWakeList()
        model.setDevice(id: "saved-desk", isSaved: true)
        #expect(model.canRememberDefault)
        model.setDefault(nas)
        #expect(model.defaultMachine == nas)

        model.setDevice(id: "saved-lab", isSaved: true)
        #expect(model.defaultID == nil)
        model.setDevice(id: "saved-desk", isSaved: true)
        #expect(model.defaultID == nas.id)

        model.setDevice(id: "manual-x", isSaved: false)
        #expect(!model.canRememberDefault)
        model.setDefault(linuxBox)
        #expect(model.defaultID == nil)
    }

    @Test func removingTheDefaultForgetsIt() async throws {
        let harness = try PowerHarness()
        let model = harness.model
        model.setDevice(id: "saved-desk", isSaved: true)
        await model.refreshWakeList()
        model.setDefault(linuxBox)

        await model.remove(linuxBox)

        #expect(harness.stub.requests(to: "/api/wol/remove").first?.query == ["mac": "AA:BB:CC:DD:EE:01"])
        #expect(model.defaultID == nil)
        #expect(WakeTargetPreferences(defaults: harness.scratch.defaults).defaultMachineID(forDeviceID: "saved-desk") == nil)
    }

    @Test func addingAListedMACKeepsTheKVMsSpellingSoItIsUpdated() async throws {
        let harness = try PowerHarness()
        let model = harness.model
        await model.refreshWakeList()

        #expect(await model.add(name: " desk ", mac: "aa-bb-cc-dd-ee-01", ip: ""))
        #expect(await model.add(name: "", mac: "112233445566", ip: " 192.168.0.31 "))
        #expect(await model.add(name: "x", mac: "not a mac", ip: "") == false)

        #expect(harness.stub.requests(to: "/api/wol/add").map(\.query) == [
            ["mac": "AA:BB:CC:DD:EE:01", "name": "desk"],
            ["mac": "11:22:33:44:55:66", "ip": "192.168.0.31"],
        ])
        #expect(model.editError == "“not a mac” isn't a MAC address.")
    }

    @Test func theShortcutsActionWakesTheDefaultFromTheListAsItIsNow() async throws {
        let harness = try PowerHarness()
        let model = harness.model
        model.setDevice(id: "saved-desk", isSaved: true)
        model.setDefault(nas)

        let woken = try await model.wake(named: nil)

        #expect(woken == nas)
        #expect(model.machines == [linuxBox, nas])
        #expect(harness.stub.requests(to: "/api/wol/wake").first?.query == ["mac": "aa:bb:cc:dd:ee:02"])
        #expect(harness.notices.map(\.title) == ["Wake sent to nas"])
        await #expect(throws: WakeChoice.Failure.noMachine("printer")) {
            try await model.wake(named: "printer")
        }
    }

    @Test func noClientIsNotConnected() async {
        let model = TargetPowerModel(defaults: ScratchDefaults().defaults) { nil }
        await #expect(throws: WakeChoice.Failure.notConnected) {
            try await model.wake(named: nil)
        }
    }

    @Test func aScanListsWhatTheKVMFound() async throws {
        let harness = try PowerHarness { request in
            reply(request.path == "/api/wol/scan" ? WolReplies.scan : WolReplies.list)
        }
        let model = harness.model
        await model.refreshWakeList()

        model.scan()
        #expect(model.isScanning)
        while model.isScanning {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.scanResults.map(\.name) == ["device-5566", "device-ee01"])
        #expect(model.scanResults.map { model.isListed($0) } == [false, true])
    }

    @Test func aNewConnectionStartsOver() async throws {
        let harness = try PowerHarness()
        let model = harness.model
        await model.refreshWakeList()
        model.isEditingWakeList = true

        model.reset()

        #expect(model.machines.isEmpty)
        #expect(!model.isEditingWakeList)
    }
}

// MARK: - ATX power

/// `GET /api/atx` from GL.iNet's plugin with the target off, and with the disk light lit on a
/// PiKVM-style GPIO board. The other states are `KvmdReplies.atxGPIO`, `.atxGLiNet` and
/// `.atxDisabled`.
enum AtxReplies {
    static let glinetOff = #"{"ok": true, "result": {"busy": false, "enabled": true, "leds": {"hdd": false, "power": false}, "power": "off"}}"#
    static let gpioDiskActive = #"{"ok": true, "result": {"busy": false, "enabled": true, "leds": {"hdd": true, "power": true}}}"#
    static let busy = #"{"ok": true, "result": {"busy": true, "enabled": true, "leds": {"hdd": false, "power": false}, "power": "on"}}"#
}

@Suite("ATX power")
struct ATXStateTests {
    @Test func eachPluginsReplyReadsAsOnOffAndDisk() throws {
        #expect(try ATXState(result(KvmdReplies.atxGLiNet)) == ATXState(isEnabled: true, isOn: true))
        #expect(try ATXState(result(KvmdReplies.atxGPIO)) == ATXState(isEnabled: true, isOn: true))
        #expect(try ATXState(result(KvmdReplies.atxDisabled)) == ATXState(isEnabled: false, isOn: false))
        #expect(try ATXState(result(AtxReplies.glinetOff)) == ATXState(isEnabled: true, isOn: false))
        #expect(try ATXState(result(AtxReplies.gpioDiskActive)) == ATXState(isEnabled: true, isOn: true, isDiskActive: true))
        #expect(try ATXState(result(AtxReplies.busy)) == ATXState(isEnabled: true, isBusy: true, isOn: true))
        #expect(ATXState(.object([:])) == ATXState(isEnabled: false, isOn: false))
    }

    @Test func thePanelLineSaysOnOrOff() {
        #expect(ATXState(isEnabled: true, isOn: true).powerText == "on")
        #expect(ATXState(isEnabled: true, isOn: false).powerText == "off")
        #expect(ATXState.diskActiveText == "disk active")
    }

    @Test func theItemsAreKvmdsActionsInMenuOrder() {
        #expect(TargetPowerAction.allCases.map(\.menuTitle) == ["Power On", "Shut Down", "Force Off…", "Reset…"])
        #expect(TargetPowerAction.allCases.map(\.atxAction) == [.on, .off, .offHard, .resetHard])
        #expect(TargetPowerAction.allCases.filter(\.needsConfirmation) == [.forceOff, .reset])
    }

    private func enabled(_ menu: PowerMenuModel) -> [TargetPowerAction] {
        TargetPowerAction.allCases.filter { menu.isEnabled($0) }
    }

    @Test func powerOnOnlyWhenOffTheRestOnlyWhenOn() {
        let off = PowerMenuModel(isConnected: true, machines: [], defaultID: nil, atx: ATXState(isEnabled: true, isOn: false))
        let on = PowerMenuModel(isConnected: true, machines: [], defaultID: nil, atx: ATXState(isEnabled: true, isOn: true, isDiskActive: true))
        #expect(off.showsATX && on.showsATX)
        #expect(enabled(off) == [.powerOn])
        #expect(enabled(on) == [.shutDown, .forceOff, .reset])
    }

    @Test func nothingWhileBusy() {
        for isOn in [false, true] {
            let menu = PowerMenuModel(isConnected: true, machines: [], defaultID: nil, atx: ATXState(isEnabled: true, isBusy: true, isOn: isOn))
            #expect(menu.showsATX)
            #expect(enabled(menu).isEmpty)
        }
    }

    @Test func noItemsWithoutTheBoardOrDisconnected() {
        let disabled = PowerMenuModel(isConnected: true, machines: [], defaultID: nil, atx: ATXState(isEnabled: false, isOn: false))
        let unread = PowerMenuModel(isConnected: true, machines: [], defaultID: nil, atx: nil)
        let disconnected = PowerMenuModel(isConnected: false, machines: [], defaultID: nil, atx: ATXState(isEnabled: true, isOn: true))
        for menu in [disabled, unread, disconnected] {
            #expect(!menu.showsATX)
            #expect(enabled(menu).isEmpty)
        }
    }

    @Test func forceOffAndResetAskFirst() throws {
        let forceOff = try #require(TargetPowerAction.forceOff.confirmation(kvmName: "Desk"))
        #expect(forceOff.title == "Force off Desk's target?")
        #expect(forceOff.message == "This holds the power button for 5 seconds. Unsaved work on the target is lost.")
        #expect(forceOff.button == "Force Off")
        #expect(forceOff.isDestructive)

        let reset = try #require(TargetPowerAction.reset.confirmation(kvmName: "Desk"))
        #expect(reset.title == "Reset Desk's target?")
        #expect(reset.message == "This presses the reset button. Unsaved work on the target is lost.")
        #expect(reset.button == "Reset")
        #expect(reset.isDestructive)

        #expect(TargetPowerAction.powerOn.confirmation(kvmName: "Desk") == nil)
        #expect(TargetPowerAction.shutDown.confirmation(kvmName: "Desk") == nil)
    }

    @Test func viewOnlyGreysOutEverythingThatReachesTheTarget() {
        let machine = WakeMachine(name: "linux-box", mac: "a8:a1:59:00:00:3c", ip: "")
        let menu = PowerMenuModel(
            isConnected: true,
            machines: [machine],
            defaultID: nil,
            atx: ATXState(isEnabled: true, isOn: true),
            isViewOnly: true
        )
        // Edit Wake List… stays: it changes the KVM's list, not the target.
        #expect(menu.isWakeEnabled)
        #expect(!menu.isSendEnabled)
        for action in TargetPowerAction.allCases {
            #expect(!menu.isEnabled(action))
        }
        let control = PowerMenuModel(isConnected: true, machines: [machine], defaultID: nil, atx: ATXState(isEnabled: true, isOn: true))
        #expect(control.isSendEnabled)
    }
}

@Suite("ATX power: the session's model")
@MainActor
struct TargetPowerATXModelTests {
    @Test func theStateIsReadThroughTheClient() async throws {
        let harness = try PowerHarness { _ in reply(AtxReplies.glinetOff) }
        let model = harness.model

        #expect(await model.readATX(ifStillOn: ObjectIdentifier(harness.client)))

        #expect(model.atx == ATXState(isEnabled: true, isOn: false))
        #expect(harness.stub.requests(to: "/api/atx").first?.method == "GET")
    }

    @Test func aKVMWithoutTheATXAPIIsNotAskedAgain() async throws {
        let harness = try PowerHarness { _ in reply(KvmdReplies.unauthorized, status: 404) }
        let model = harness.model

        #expect(await model.readATX(ifStillOn: ObjectIdentifier(harness.client)) == false)
        #expect(model.atx == nil)
    }

    @Test func forceOffAndResetWaitForTheAnswer() throws {
        let harness = try PowerHarness()
        let model = harness.model

        model.request(.forceOff)
        #expect(model.pendingConfirmation == .forceOff)
        model.request(.reset)
        #expect(model.pendingConfirmation == .reset)
        #expect(harness.stub.requests(to: "/api/atx/power").isEmpty)
    }

    @Test func aConfirmedActionIsSentAndTheStateReadAgain() async throws {
        let harness = try PowerHarness { request in
            reply(request.path == "/api/atx" ? KvmdReplies.atxGLiNet : #"{"ok": true, "result": {}}"#)
        }
        let model = harness.model
        model.request(.forceOff)

        model.perform(.forceOff)
        #expect(model.pendingConfirmation == nil)
        while model.atx == nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(harness.stub.requests(to: "/api/atx/power").map(\.query) == [["action": "off_hard"]])
        #expect(model.atx?.isOn == true)
    }

    @Test func aNewConnectionForgetsThePowerState() async throws {
        let harness = try PowerHarness { _ in reply(KvmdReplies.atxGLiNet) }
        let model = harness.model
        await model.readATX(ifStillOn: ObjectIdentifier(harness.client))
        model.request(.reset)

        model.reset()

        #expect(model.atx == nil)
        #expect(model.pendingConfirmation == nil)
    }
}

// MARK: - Fingerbot

@Suite("Fingerbot")
@MainActor
struct FingerbotTests {
    private nonisolated static func config(_ keys: String) -> StubDevice.Response {
        reply(#"{"ok": true, "result": {"config": {"# + keys + #"}}}"#)
    }

    @Test func thePressFollowsTheKVMsOwnSettings() {
        #expect(FingerbotPress(config: ["fingerbot_strength": .int(1), "fingerbot_press_time": .int(1500)])
            == FingerbotPress(milliseconds: 1500, strength: .light))
        // What the web UI uses when the KVM holds nothing, or something kvmd would refuse.
        let usual = FingerbotPress(milliseconds: 500, strength: .firm)
        #expect(FingerbotPress(config: [:]) == usual)
        #expect(FingerbotPress(config: ["fingerbot_strength": .int(50), "fingerbot_press_time": .int(0)]) == usual)
    }

    @Test func aPressIsAPostWithTimeAndStrength() async throws {
        let harness = try PowerHarness { request in
            request.path == "/api/system/get_config"
                ? Self.config(#""fingerbot_strength": 1, "fingerbot_press_time": 700"#)
                : reply(#"{"ok": true, "result": {"result": "success"}}"#)
        }
        await harness.model.pressFingerbot()

        let presses = harness.stub.requests(to: "/api/fingerbot/click")
        #expect(presses.map(\.method) == ["POST"])
        #expect(presses.map(\.query) == [["press_time": "700", "angle_enum": "1"]])
        #expect(!harness.model.isPressingFingerbot)
    }

    @Test func aRefusedPressIsReportedAndNotRepeated() async throws {
        let harness = try PowerHarness { request in
            request.path == "/api/system/get_config" ? Self.config("") : reply(#"{"ok": false}"#, status: 502)
        }
        var notices: [(String, Bool)] = []
        harness.model.notify = { title, _, isError in notices.append((title, isError)) }
        await harness.model.pressFingerbot()

        #expect(harness.stub.requests(to: "/api/fingerbot/click").count == 1)
        #expect(notices.map(\.0) == ["The Fingerbot didn't press"])
        #expect(notices.map(\.1) == [true])
    }

    @Test func theMenuItemNeedsTheDongleAndControl() {
        func menu(connected: Bool = true, fingerbot: Bool = true, viewOnly: Bool = false) -> PowerMenuModel {
            PowerMenuModel(isConnected: connected, machines: [], defaultID: nil, isViewOnly: viewOnly, hasFingerbot: fingerbot)
        }
        #expect(menu().showsFingerbot)
        #expect(menu().isSendEnabled)
        #expect(!menu(fingerbot: false).showsFingerbot)
        #expect(!menu(connected: false).showsFingerbot)
        #expect(!menu(viewOnly: true).isSendEnabled)
    }

    @Test func theKVMSaysWhetherItsDongleIsThere() throws {
        let scratch = ScratchDefaults()
        let input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        var reports: [Bool] = []
        input.onFingerbotState = { reports.append($0) }
        input.handleDeviceEvent(GLKVMWebSocketEvent(eventType: "fingerbot", event: .object(["exist": .bool(true)])))
        input.handleDeviceEvent(GLKVMWebSocketEvent(eventType: "fingerbot", event: .object(["exist": .bool(false)])))
        #expect(reports == [true, false])
    }

    @Test func aNewConnectionForgetsTheFingerbot() throws {
        let harness = try PowerHarness()
        harness.model.setHasFingerbot(true)
        harness.model.isConfirmingFingerbot = true
        harness.model.reset()
        #expect(!harness.model.hasFingerbot)
        #expect(!harness.model.isConfirmingFingerbot)
    }
}
