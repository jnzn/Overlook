import Combine
import Foundation

// The Power menu's model: the KVM's wake list (Wake-on-LAN sent by the KVM to machines on its
// network), the machine remembered per KVM as the one to wake in one click, and the target's
// power through the KVM's ATX board.

// MARK: - Wake list

/// A machine on the KVM's wake list (`GET api/wol/list`, kvmd's `/etc/kvmd/user/wol_list.json`,
/// which GL.iNet's web UI shares), or one the KVM's ARP scan found (`GET api/wol/scan`). Both
/// replies are `{"devices": [{"ip", "mac", "name"}]}` inside kvmd's usual envelope.
struct WakeMachine: Identifiable, Hashable, Sendable {
    let name: String
    /// As the KVM wrote it: kvmd removes and updates an entry by this exact text.
    let mac: String
    /// Empty when the list has none.
    let ip: String

    /// The MAC in one spelling, so a machine matches however its MAC was written.
    var id: String { MACAddress.normalized(mac) ?? mac.lowercased() }

    /// The machines in a wol reply's `result`, in the KVM's order. An entry without a MAC is
    /// skipped, and a MAC listed twice (kvmd compares MACs as text, so `AA:…` and `aa:…` can both
    /// be there) is kept once.
    static func list(from result: JSONValue) -> [WakeMachine] {
        guard case .array(let devices)? = result["devices"] else { return [] }
        var seen = Set<String>()
        var machines: [WakeMachine] = []
        for device in devices {
            guard let mac = device["mac"]?.stringValue, !mac.isEmpty else { continue }
            let machine = WakeMachine(
                name: DeviceNaming.cleanNickname(device["name"]?.stringValue) ?? mac,
                mac: mac,
                ip: device["ip"]?.stringValue ?? ""
            )
            guard seen.insert(machine.id).inserted else { continue }
            machines.append(machine)
        }
        return machines
    }
}

/// MAC addresses as the wake list takes them.
enum MACAddress {
    /// `aa:bb:cc:dd:ee:ff` from six pairs of hex digits split by colons or dashes (what kvmd's
    /// `valid_mac` accepts) or from twelve hex digits in a row; nil for anything else.
    static func normalized(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == ":" || $0 == "-") }) else { return nil }
        var pairs = trimmed.split(omittingEmptySubsequences: false, whereSeparator: { $0 == ":" || $0 == "-" }).map(String.init)
        if pairs.count == 1, trimmed.count == 12 {
            let digits = Array(trimmed)
            pairs = stride(from: 0, to: 12, by: 2).map { String(digits[$0..<$0 + 2]) }
        }
        guard pairs.count == 6, pairs.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isHexDigit) }) else { return nil }
        return pairs.joined(separator: ":").lowercased()
    }
}

/// The machine each KVM wakes in one click (Power › Wake <name>), in `AppEnvironment.defaults`:
/// one dictionary from the saved device's id (`KVMDevice.id`, "saved-…") to the machine's MAC
/// (`WakeMachine.id`), the way the boot key is kept per device.
@MainActor
final class WakeTargetPreferences {
    nonisolated static let defaultsKey = "overlook.wake_default.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    private var machines: [String: String] {
        (defaults.dictionary(forKey: Self.defaultsKey) as? [String: String]) ?? [:]
    }

    /// The MAC of the device's default machine; nil when none has been chosen.
    func defaultMachineID(forDeviceID deviceID: String) -> String? {
        machines[deviceID]
    }

    /// Remembers `machineID` (nil forgets it) for the device `deviceID`.
    func setDefaultMachineID(_ machineID: String?, forDeviceID deviceID: String) {
        var machines = machines
        guard machines[deviceID] != machineID else { return }
        machines[deviceID] = machineID
        defaults.set(machines, forKey: Self.defaultsKey)
    }
}

/// Which machine a wake goes to: one named, or the KVM's default.
enum WakeChoice {
    enum Failure: Error, Equatable {
        /// Nothing on the wake list is called this.
        case noMachine(String)
        /// No machine was named and the KVM has no default (or its default is no longer listed).
        case noDefault
        /// The window is not connected to the KVM.
        case notConnected
    }

    /// The listed machine whose id is `defaultID`.
    static func defaultMachine(in machines: [WakeMachine], defaultID: String?) -> WakeMachine? {
        guard let defaultID else { return nil }
        return machines.first { $0.id == defaultID }
    }

    /// The machine called `name` (in any case, or by its MAC), or the default when `name` is nil.
    static func resolve(named name: String?, in machines: [WakeMachine], defaultID: String?) -> Result<WakeMachine, Failure> {
        guard let name else {
            guard let machine = defaultMachine(in: machines, defaultID: defaultID) else { return .failure(.noDefault) }
            return .success(machine)
        }
        if let named = machines.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return .success(named)
        }
        if let mac = MACAddress.normalized(name), let byMAC = machines.first(where: { $0.id == mac }) {
            return .success(byMAC)
        }
        return .failure(.noMachine(name))
    }
}

// MARK: - ATX power

/// The target's power as `GET api/atx` reports it. GL.iNet's plugin (kvmd `plugins/atx/glatx.py`)
/// puts what its `atxpower` tool prints in `power` and leaves both LEDs false; PiKVM's GPIO plugin
/// has no `power` and reports the power LED. Either one saying on counts.
struct ATXState: Equatable {
    /// The KVM has an ATX board it can reach.
    var isEnabled: Bool
    /// The KVM is pressing a button now.
    var isBusy: Bool
    var isOn: Bool
    /// The target's disk light is lit.
    var isDiskActive: Bool

    init(isEnabled: Bool, isBusy: Bool = false, isOn: Bool, isDiskActive: Bool = false) {
        self.isEnabled = isEnabled
        self.isBusy = isBusy
        self.isOn = isOn
        self.isDiskActive = isDiskActive
    }

    /// From the reply's `result`.
    init(_ json: JSONValue) {
        let power = json["power"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.init(
            isEnabled: json["enabled"]?.boolValue ?? false,
            isBusy: json["busy"]?.boolValue ?? false,
            isOn: power == "on" || json["leds"]?["power"]?.boolValue == true,
            isDiskActive: json["leds"]?["hdd"]?.boolValue ?? false
        )
    }

    /// The Connections panel's "Target power: ● on · ● disk active": "on" or "off".
    var powerText: String { isOn ? "on" : "off" }
    static let diskActiveText = "disk active"
}

/// The Power menu's ATX items, in menu order.
enum TargetPowerAction: CaseIterable, Identifiable {
    case powerOn
    case shutDown
    case forceOff
    case reset

    var id: Self { self }

    var name: String {
        switch self {
        case .powerOn: return "Power On"
        case .shutDown: return "Shut Down"
        case .forceOff: return "Force Off"
        case .reset: return "Reset"
        }
    }

    /// With "…" for the two that ask first.
    var menuTitle: String { needsConfirmation ? name + "…" : name }

    /// kvmd's `api/atx/power` action: on and off press the power button only when the target is
    /// in the other state; off_hard holds it for 5 seconds; reset_hard presses reset.
    var atxAction: GLKVMClient.AtxPowerAction {
        switch self {
        case .powerOn: return .on
        case .shutDown: return .off
        case .forceOff: return .offHard
        case .reset: return .resetHard
        }
    }

    var needsConfirmation: Bool { self == .forceOff || self == .reset }

    /// Power On only while the target is off, the rest only while it is on; nothing while the KVM
    /// is pressing a button.
    func isEnabled(for state: ATXState) -> Bool {
        guard state.isEnabled, !state.isBusy else { return false }
        return self == .powerOn ? !state.isOn : state.isOn
    }

    /// The alert asked before Force Off… and Reset…; nil for the others.
    func confirmation(kvmName: String) -> PowerConfirmation? {
        switch self {
        case .forceOff:
            return PowerConfirmation(
                action: self,
                title: "Force off \(kvmName)'s target?",
                message: "This holds the power button for 5 seconds. Unsaved work on the target is lost.",
                button: "Force Off",
                isDestructive: true
            )
        case .reset:
            return PowerConfirmation(
                action: self,
                title: "Reset \(kvmName)'s target?",
                message: "This presses the reset button. Unsaved work on the target is lost.",
                button: "Reset",
                isDestructive: true
            )
        case .powerOn, .shutDown:
            return nil
        }
    }
}

/// The question before an ATX action that loses the target's unsaved work.
struct PowerConfirmation: Equatable {
    let action: TargetPowerAction
    let title: String
    let message: String
    let button: String
    let isDestructive: Bool
}

// MARK: - Fingerbot

/// One press of the Fingerbot, as the KVM's own settings have it (its web page's Fingerbot panel).
struct FingerbotPress: Equatable {
    /// kvmd's `angle_enum`: how far the arm goes down.
    enum Strength: Int, CaseIterable {
        case light = 1
        case firm = 2

        var title: String { self == .light ? "Lightly" : "Firmly" }

        /// The strength the KVM's config holds; firm, the web page's default, for anything else.
        init(configValue: Int?) {
            self = configValue.flatMap(Strength.init(rawValue:)) ?? .firm
        }
    }

    /// What kvmd accepts.
    static let allowedMilliseconds = 100...60_000
    static let defaultMilliseconds = 500

    var milliseconds: Int
    var strength: Strength

    init(milliseconds: Int = defaultMilliseconds, strength: Strength = .firm) {
        self.milliseconds = milliseconds
        self.strength = strength
    }

    init(config: GLKVMJSONObject) {
        let time = config["fingerbot_press_time"]?.intValue
        self.init(
            milliseconds: time.flatMap { Self.allowedMilliseconds.contains($0) ? $0 : nil } ?? Self.defaultMilliseconds,
            strength: Strength(configValue: config["fingerbot_strength"]?.intValue)
        )
    }
}

// MARK: - The menu

/// What the Power menu shows for the key window's session.
struct PowerMenuModel: Equatable {
    static let menuTitle = "Power"
    static let wakeTargetTitle = "Wake Target"
    static let editWakeListTitle = "Edit Wake List…"
    static let fingerbotTitle = "Press Power Button"

    let isConnected: Bool
    /// The wake list, by name.
    let machines: [WakeMachine]
    /// The KVM's default machine while it is on the list: "Wake <name>" above the submenu.
    let defaultMachine: WakeMachine?
    /// The KVM's ATX state as last read; nil before it is, or without the ATX API.
    let atx: ATXState?

    /// View only: nothing reaches the target, a wake packet or a power button included.
    let isViewOnly: Bool

    /// The KVM has its Fingerbot dongle: Press Power Button… is there.
    let showsFingerbot: Bool

    init(
        isConnected: Bool,
        machines: [WakeMachine],
        defaultID: String?,
        atx: ATXState? = nil,
        isViewOnly: Bool = false,
        hasFingerbot: Bool = false
    ) {
        self.showsFingerbot = isConnected && hasFingerbot
        self.isConnected = isConnected
        self.isViewOnly = isViewOnly
        self.machines = isConnected ? machines : []
        self.defaultMachine = isConnected ? WakeChoice.defaultMachine(in: machines, defaultID: defaultID) : nil
        self.atx = isConnected ? atx : nil
    }

    /// Wake Target, its machines, Edit Wake List… and Wake <name> all need the window connected.
    var isWakeEnabled: Bool { isConnected }

    /// Sending a wake packet: connected and not view only. Edit Wake List… stays available in view
    /// only, as it changes the KVM's list and sends nothing to the target.
    var isSendEnabled: Bool { isConnected && !isViewOnly }

    /// The ATX items are there only while the KVM reports its ATX board enabled.
    var showsATX: Bool { atx?.isEnabled == true }

    func isEnabled(_ action: TargetPowerAction) -> Bool {
        guard let atx, !isViewOnly else { return false }
        return action.isEnabled(for: atx)
    }

    /// The one-click item for the default machine.
    static func wakeTitle(for machine: WakeMachine) -> String {
        "Wake \(machine.name)"
    }

    /// The brief notice after a wake was sent.
    static func wakeSentNotice(for machine: WakeMachine) -> String {
        "Wake sent to \(machine.name)"
    }
}

// MARK: - The session's model

/// One window's wake list, default machine and target power. The list is read from the KVM when
/// the window connects and when Edit Wake List… opens, and kept for the connection; changes are
/// written to the KVM's own list. The ATX state is read on connect and every few seconds while
/// connected. A new connection, or none, starts over.
@MainActor
final class TargetPowerModel: ObservableObject {
    /// The KVM's wake list as last read.
    @Published private(set) var machines: [WakeMachine] = []
    /// The connected KVM's default machine (`WakeMachine.id`); nil when it has none.
    @Published private(set) var defaultID: String?
    /// Edit Wake List… is open.
    @Published var isEditingWakeList = false
    /// What went wrong with the last change made in Edit Wake List…; nil once one works.
    @Published var editError: String?
    /// The machines the last scan found.
    @Published private(set) var scanResults: [WakeMachine] = []
    @Published private(set) var isScanning = false
    /// Why the last scan failed; nil when it worked.
    @Published private(set) var scanError: String?
    /// The KVM's ATX state as last read; nil while not connected, before the first read, or when
    /// the last read failed.
    @Published private(set) var atx: ATXState?
    /// Force Off… or Reset…, waiting for the operator to confirm.
    @Published var pendingConfirmation: TargetPowerAction?

    /// The KVM has its Fingerbot dongle. The Fingerbot itself may still be out of reach.
    @Published private(set) var hasFingerbot = false
    @Published private(set) var isPressingFingerbot = false
    /// Press Power Button…, waiting for the operator to confirm.
    @Published var isConfirmingFingerbot = false

    /// How often the ATX state is read while connected.
    static let atxPollInterval: Duration = .seconds(3)

    /// Shows a brief notice in the window: title, detail, whether it is an error.
    var notify: ((String, String?, Bool) -> Void)?

    private let client: () -> GLKVMClient?
    private let preferences: WakeTargetPreferences
    /// The saved device the default machine is kept for; nil for one not saved.
    private var deviceID: String?
    private var scanTask: Task<Void, Never>?
    private var atxWatch: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    /// `client` is the session's current client (`SessionConnection.glkvmClient`).
    init(defaults: UserDefaults, client: @escaping () -> GLKVMClient?) {
        self.client = client
        self.preferences = WakeTargetPreferences(defaults: defaults)
    }

    /// The default machine can be chosen only for a saved KVM.
    var canRememberDefault: Bool { deviceID != nil }

    var defaultMachine: WakeMachine? { WakeChoice.defaultMachine(in: machines, defaultID: defaultID) }

    /// Follows the session's client: a new client, or none, starts over.
    func follow(_ clients: AnyPublisher<GLKVMClient?, Never>) {
        clients
            .map { $0.map(ObjectIdentifier.init) }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.reset() }
            .store(in: &cancellables)
    }

    /// The connected device, whose default machine the menu offers.
    func setDevice(id: String?, isSaved: Bool) {
        let savedID = isSaved ? id : nil
        guard savedID != deviceID else { return }
        deviceID = savedID
        defaultID = savedID.flatMap(preferences.defaultMachineID(forDeviceID:))
    }

    /// After a connect has signed in: reads the wake list, and starts reading the ATX state.
    func start() {
        Task { await refreshWakeList() }
        watchATX()
    }

    /// Forgets the list, the scan and the ATX state, stops reading it, and closes Edit Wake List…
    /// and any confirmation.
    func reset() {
        scanTask?.cancel()
        scanTask = nil
        atxWatch?.cancel()
        atxWatch = nil
        atx = nil
        pendingConfirmation = nil
        hasFingerbot = false
        isPressingFingerbot = false
        isConfirmingFingerbot = false
        machines = []
        scanResults = []
        isScanning = false
        scanError = nil
        editError = nil
        isEditingWakeList = false
    }

    func refreshWakeList() async {
        guard let client = client() else { return }
        do {
            let machines = try await client.getWakeList()
            guard self.client() === client else { return }
            self.machines = machines
        } catch {
            // The menu keeps the list it had; the sheet says why it could not be read.
            guard self.client() === client, isEditingWakeList else { return }
            editError = "Couldn't read the wake list: \(Self.describe(error))"
        }
    }

    // MARK: Waking

    /// Power › Wake <name> and the machines under Wake Target: sends the wake, then a brief notice.
    func wake(_ machine: WakeMachine) {
        guard let client = client() else { return }
        Task {
            do {
                try await client.wake(mac: machine.mac)
                notify?(PowerMenuModel.wakeSentNotice(for: machine), nil, false)
            } catch {
                notify?("Couldn't wake \(machine.name)", Self.describe(error), true)
            }
        }
    }

    /// The Shortcuts action: wakes the machine called `name`, or the default one, from the wake
    /// list as the KVM has it now.
    func wake(named name: String?) async throws -> WakeMachine {
        guard let client = client() else { throw WakeChoice.Failure.notConnected }
        let machines = try await client.getWakeList()
        if self.client() === client {
            self.machines = machines
        }
        let machine = try WakeChoice.resolve(named: name, in: machines, defaultID: defaultID).get()
        try await client.wake(mac: machine.mac)
        notify?(PowerMenuModel.wakeSentNotice(for: machine), nil, false)
        return machine
    }

    // MARK: ATX

    /// Reads the ATX state now and every `atxPollInterval` until the client changes (`reset`
    /// cancels it) or the KVM turns out not to have the ATX API.
    func watchATX() {
        atxWatch?.cancel()
        guard let client = client() else { return }
        let watched = ObjectIdentifier(client)
        // Holds neither the model nor the client while it sleeps.
        atxWatch = Task { [weak self] in
            while !Task.isCancelled {
                guard let keepWatching = await self?.readATX(ifStillOn: watched), keepWatching else { return }
                try? await Task.sleep(for: TargetPowerModel.atxPollInterval)
            }
        }
    }

    /// Reads the ATX state through the session's client, if it is still the one `watched`. False
    /// once there is nothing more to read.
    @discardableResult
    func readATX(ifStillOn watched: ObjectIdentifier) async -> Bool {
        guard let client = client(), ObjectIdentifier(client) == watched else { return false }
        do {
            let reply = try await client.getAtxState()
            let state = ATXState(.object(reply))
            guard self.client() === client else { return false }
            if atx != state {
                atx = state
            }
            return true
        } catch {
            guard self.client() === client else { return false }
            atx = nil
            // Firmware without the ATX API answers 404: there is nothing to watch.
            if let error = error as? GLKVMClient.ClientError, case .httpError(404, _) = error {
                return false
            }
            return !(error is CancellationError)
        }
    }

    /// A Power menu ATX item: Power On and Shut Down at once, Force Off… and Reset… once confirmed.
    func request(_ action: TargetPowerAction) {
        if action.needsConfirmation {
            pendingConfirmation = action
        } else {
            perform(action)
        }
    }

    /// Sends the action, then reads the state again so the menu and the panel follow.
    func perform(_ action: TargetPowerAction) {
        pendingConfirmation = nil
        guard let client = client() else { return }
        let watched = ObjectIdentifier(client)
        Task {
            do {
                try await client.atxPower(action.atxAction)
            } catch {
                notify?("\(action.name) failed", Self.describe(error), true)
            }
            await readATX(ifStillOn: watched)
        }
    }

    // MARK: Fingerbot

    func setHasFingerbot(_ value: Bool) {
        guard hasFingerbot != value else { return }
        hasFingerbot = value
    }

    /// Presses the target's power button once, for the time and strength set on the KVM. Never
    /// sent twice: a second press could switch the target off again.
    func pressFingerbot() async {
        guard !isPressingFingerbot, let client = client() else { return }
        isPressingFingerbot = true
        defer {
            if self.client() === client {
                isPressingFingerbot = false
            }
        }
        do {
            let press = FingerbotPress(config: (try? await client.getSystemConfigObject()) ?? [:])
            // The settings read can outlast the connection.
            guard self.client() === client else { return }
            try await client.pressFingerbot(press)
            notify?("Power button pressed", nil, false)
        } catch {
            notify?("The Fingerbot didn't press", Self.describe(error), true)
        }
    }

    // MARK: Editing

    /// Makes `machine` the KVM's default (nil for none). Remembered on this Mac, per saved KVM.
    func setDefault(_ machine: WakeMachine?) {
        guard let deviceID else { return }
        defaultID = machine?.id
        preferences.setDefaultMachineID(machine?.id, forDeviceID: deviceID)
    }

    /// Adds a machine to the KVM's list, or renames the one with this MAC. An empty name lets the
    /// KVM name it (`device-` and the MAC's last four digits). False when the MAC is not one or
    /// the KVM refused.
    @discardableResult
    func add(name: String, mac: String, ip: String) async -> Bool {
        guard let normalized = MACAddress.normalized(mac) else {
            editError = "“\(mac)” isn't a MAC address."
            return false
        }
        guard let client = client() else { return false }
        // kvmd updates an entry only when the MAC is written exactly as it is listed.
        let listed = machines.first { $0.id == normalized }?.mac ?? normalized
        do {
            try await client.addWakeMachine(
                mac: listed,
                ip: ip.trimmingCharacters(in: .whitespacesAndNewlines),
                name: name.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            editError = nil
            await refreshWakeList()
            return true
        } catch {
            editError = "Couldn't add \(listed): \(Self.describe(error))"
            return false
        }
    }

    /// Removes a machine from the KVM's list; it stops being the default if it was.
    func remove(_ machine: WakeMachine) async {
        guard let client = client() else { return }
        do {
            try await client.removeWakeMachine(mac: machine.mac)
            editError = nil
            if defaultID == machine.id {
                setDefault(nil)
            }
            await refreshWakeList()
        } catch {
            editError = "Couldn't remove \(machine.name): \(Self.describe(error))"
        }
    }

    /// Asks the KVM which machines answer on its network.
    func scan() {
        guard let client = client() else { return }
        scanTask?.cancel()
        isScanning = true
        scanError = nil
        scanResults = []
        scanTask = Task { [weak self] in
            let outcome: Result<[WakeMachine], Error>
            do {
                outcome = .success(try await client.scanForWakeMachines())
            } catch {
                outcome = .failure(error)
            }
            // A scan cancelled, or started over, leaves the newer one's state alone.
            guard let self, !Task.isCancelled, self.client() === client else { return }
            self.isScanning = false
            switch outcome {
            case .success(let found):
                self.scanResults = found
            case .failure(let error):
                self.scanError = "The scan failed: \(TargetPowerModel.describe(error))"
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
    }

    /// Whether a scanned machine is already on the list.
    func isListed(_ machine: WakeMachine) -> Bool {
        machines.contains { $0.id == machine.id }
    }

    /// The KVM's own reason when it gave one.
    nonisolated static func describe(_ error: Error) -> String {
        if let error = error as? GLKVMClient.ClientError {
            switch error {
            case .httpError(let status, let body):
                if let body, !body.isEmpty, body.count < 300 { return body }
                return "The KVM refused it (HTTP \(status))."
            case .decodingFailed:
                return "The KVM's reply couldn't be read."
            case .invalidBaseURL, .invalidURL:
                return "The KVM's address isn't valid."
            }
        }
        return error.localizedDescription
    }
}
