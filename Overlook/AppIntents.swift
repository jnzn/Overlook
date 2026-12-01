import AppIntents
import AppKit
import Combine

// Connecting from outside Overlook: an `overlook://connect?device=<nickname>&via=<address>` link,
// and the Shortcuts actions Connect to KVM, Disconnect KVM, Take Screenshot of KVM and Wake Target.
// Both reach saved KVMs only, and a connect goes the menu-bar agent's way
// (`MenuBarAgent.connectFromOutside`): no question first, a window of its own, or the KVM's window
// brought forward if it is open.

// MARK: - The link

/// `overlook://connect?device=<nickname>&via=<address>`: which saved KVM a link names, and through
/// which of its addresses. Pure rules, so they can be tested without opening a URL.
enum OverlookLink {
    static let scheme = "overlook"
    static let connectAction = "connect"

    /// A connect link as read.
    struct Connect: Equatable {
        /// A saved KVM's nickname, or one of its addresses.
        let device: String
        /// One of that KVM's saved addresses; nil uses the one used last.
        let via: String?
    }

    /// Why a link connects nowhere.
    enum Failure: Error, Equatable {
        /// No saved KVM has this nickname or address.
        case noDevice(String)
        /// The KVM has no saved address like `via`.
        case noAddress(device: String, via: String)

        /// The alert's title.
        var message: String {
            switch self {
            case .noDevice(let name):
                return "No saved KVM named “\(name)”"
            case .noAddress(let name, let via):
                return "No saved KVM named “\(name)” at \(via)"
            }
        }
    }

    static let failureHelp = "Links reach saved KVMs only, by nickname or by one of their saved addresses. Edit… in the Connections panel shows each KVM's link."
    static let unreadableTitle = "Overlook can't open this link"
    static let unreadableMessage = "A link to a KVM looks like overlook://connect?device=<nickname>."

    /// The link's KVM and address, or nil when `url` is not an overlook connect link with a
    /// `device`. `overlook://connect?…` and `overlook:///connect?…` both read.
    static func parse(_ url: URL) -> Connect? {
        guard url.scheme?.lowercased() == scheme,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let host = components.host?.lowercased() ?? ""
        let path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        guard host == connectAction || (host.isEmpty && path == connectAction) else { return nil }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? {
            let raw = items.first { $0.name.lowercased() == name }?.value
            return raw.flatMap { DeviceNaming.cleanNickname($0) }
        }
        guard let device = value("device") else { return nil }
        return Connect(device: device, via: value("via"))
    }

    /// The saved KVM the link names, through the address it asks for or else the one a plain
    /// Connect uses.
    static func resolve(_ link: Connect, in devices: [KVMDevice]) -> Result<KVMDevice, Failure> {
        guard let device = savedDevice(named: link.device, in: devices) else {
            return .failure(.noDevice(link.device))
        }
        return target(device, via: link.via, name: link.device)
    }

    /// `device` through `via` when it is one of its saved addresses, or through the one a plain
    /// Connect uses when `via` is nil. `name` is what the alert calls the KVM.
    static func target(_ device: KVMDevice, via: String?, name: String) -> Result<KVMDevice, Failure> {
        guard let via else { return .success(ConnectVia.plainConnect(device)) }
        guard let address = savedAddress(matching: via, among: device.addresses) else {
            return .failure(.noAddress(device: name, via: via))
        }
        return .success(device.via(address))
    }

    /// The saved KVM whose nickname is `name`, without regard to case; else the saved KVM that
    /// has `name` as one of its addresses.
    static func savedDevice(named name: String, in devices: [KVMDevice]) -> KVMDevice? {
        let saved = devices.filter(\.isSaved)
        if let named = saved.first(where: { $0.nickname?.caseInsensitiveCompare(name) == .orderedSame }) {
            return named
        }
        return saved.first { savedAddress(matching: name, among: $0.addresses) != nil }
    }

    /// The address in `addresses` that `text` names, read as Manual Connect reads a typed address:
    /// the same host and port, or, for text with no port or port 443, the same host at any port.
    static func savedAddress(matching text: String, among addresses: [DeviceAddress]) -> DeviceAddress? {
        guard case .success(let typed) = AddressInput.parse(text) else { return nil }
        if let exact = addresses.first(where: { $0 == typed }) {
            return exact
        }
        guard typed.port == AddressInput.defaultPort else { return nil }
        return addresses.first { $0.host.caseInsensitiveCompare(typed.host) == .orderedSame }
    }

    /// The link for a KVM called `name` (its nickname, or an address for one without).
    static func connectLink(name: String) -> String {
        "\(scheme)://\(connectAction)?device=\(encode(name))"
    }

    /// The text a saved KVM's link names it by: the nickname, or the address a plain Connect uses.
    static func linkName(nickname: String?, device: KVMDevice) -> String {
        DeviceNaming.cleanNickname(nickname) ?? device.preferredAddress.label
    }

    /// Percent-encodes a query value, `&`, `=`, `+` and `#` included, so a nickname with them in
    /// reads back whole.
    static func encode(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

// MARK: - Shortcuts

/// The app's own objects, for the actions. Nil before the app has finished launching.
@MainActor
enum OverlookIntentHost {
    static var catalog: KVMDeviceManager? { AppDelegate.launched?.kvmDeviceManager }
    static var registry: SessionRegistry? { AppDelegate.launched?.sessionRegistry }
    static var agent: MenuBarAgent? { AppDelegate.launched?.menuBarAgent }

    /// The catalog's entry for `kvm` now.
    static func device(for kvm: KVMEntity) throws -> KVMDevice {
        guard let device = catalog?.availableDevices.first(where: { $0.id == kvm.id && $0.isSaved }) else {
            throw OverlookIntentError.noSavedKVM(kvm.name)
        }
        return device
    }

    /// The window connected to `device`, or an error saying it isn't connected.
    static func connectedSession(for device: KVMDevice) throws -> ConsoleSession {
        guard let session = registry?.session(connectedTo: device) else {
            throw OverlookIntentError.notConnected(device.displayName)
        }
        return session
    }
}

/// What an action says when it cannot do what was asked.
enum OverlookIntentError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    case noSavedKVM(String)
    case noAddress(name: String, address: String)
    case notConnected(String)
    case noVideo(String)
    case notReady
    /// Nothing on the KVM's wake list has this name.
    case noWakeMachine(machine: String, kvm: String)
    /// No machine was named and the KVM has no default one.
    case noDefaultWakeMachine(String)
    /// The KVM did not send the wake, or could not read its list.
    case wakeFailed(kvm: String, reason: String)

    var message: String {
        switch self {
        case .noSavedKVM(let name):
            return OverlookLink.Failure.noDevice(name).message + "."
        case .noAddress(let name, let address):
            return OverlookLink.Failure.noAddress(device: name, via: address).message + "."
        case .notConnected(let name):
            return "\(name) isn't connected. Connect to it in Overlook first."
        case .noVideo(let name):
            return "\(name) has no video to capture yet. Try again once its picture shows."
        case .notReady:
            return "Overlook is still starting. Try again in a moment."
        case .noWakeMachine(let machine, let kvm):
            return "“\(machine)” isn't on \(kvm)'s wake list."
        case .noDefaultWakeMachine(let kvm):
            return "\(kvm) has no default machine to wake. Name one, or choose a default in Power › Wake Target › Edit Wake List…."
        case .wakeFailed(let kvm, let reason):
            return "\(kvm) couldn't send the wake. \(reason)"
        }
    }

    var localizedStringResource: LocalizedStringResource {
        "\(message)"
    }
}

/// A saved KVM, as Shortcuts lists and chooses one: by its nickname (its address for one
/// without), with its addresses under it.
struct KVMEntity: AppEntity, Equatable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "KVM"
    static let defaultQuery = KVMEntityQuery()

    let id: String
    let name: String
    /// Every saved address, the one a plain Connect uses first.
    let addresses: [String]

    init(id: String, name: String, addresses: [String]) {
        self.id = id
        self.name = name
        self.addresses = addresses
    }

    init(_ device: KVMDevice) {
        let preferred = device.preferredAddress
        self.init(
            id: device.id,
            name: device.nickname ?? preferred.label,
            addresses: ([preferred] + device.addresses.filter { $0 != preferred }).map(\.label)
        )
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(addresses.joined(separator: ", "))")
    }

    /// The saved KVMs in `devices`, in the catalog's order: the ones a link or an action reaches.
    static func entities(from devices: [KVMDevice]) -> [KVMEntity] {
        devices.filter(\.isSaved).map(KVMEntity.init)
    }

    /// The saved KVMs whose nickname or address contains `text`, without regard to case.
    static func entities(matching text: String, in devices: [KVMDevice]) -> [KVMEntity] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return entities(from: devices) }
        return entities(from: devices).filter { entity in
            ([entity.name] + entity.addresses).contains { $0.localizedCaseInsensitiveContains(text) }
        }
    }
}

struct KVMEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [KVMEntity.ID]) async throws -> [KVMEntity] {
        KVMEntity.entities(from: OverlookIntentHost.catalog?.availableDevices ?? []).filter { identifiers.contains($0.id) }
    }

    @MainActor
    func entities(matching string: String) async throws -> [KVMEntity] {
        KVMEntity.entities(matching: string, in: OverlookIntentHost.catalog?.availableDevices ?? [])
    }

    @MainActor
    func suggestedEntities() async throws -> [KVMEntity] {
        KVMEntity.entities(from: OverlookIntentHost.catalog?.availableDevices ?? [])
    }
}

struct ConnectToKVMIntent: AppIntent {
    static let title: LocalizedStringResource = "Connect to KVM"
    static let description = IntentDescription("Opens Overlook and connects to a saved KVM in a window of its own. If the KVM is already open, its window comes forward.")
    static let openAppWhenRun = true

    @Parameter(title: "KVM")
    var kvm: KVMEntity

    @Parameter(title: "Address", description: "One of the KVM's saved addresses. Leave empty to use the one used last.")
    var address: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Connect to \(\.$kvm)") {
            \.$address
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let agent = OverlookIntentHost.agent else { throw OverlookIntentError.notReady }
        let device = try OverlookIntentHost.device(for: kvm)
        let via = address.flatMap { DeviceNaming.cleanNickname($0) }
        switch OverlookLink.target(device, via: via, name: kvm.name) {
        case .success(let target):
            agent.connectFromOutside(to: target)
            return .result()
        case .failure:
            throw OverlookIntentError.noAddress(name: kvm.name, address: via ?? "")
        }
    }
}

struct DisconnectKVMIntent: AppIntent {
    static let title: LocalizedStringResource = "Disconnect KVM"
    static let description = IntentDescription("Disconnects the window connected to a saved KVM.")

    @Parameter(title: "KVM")
    var kvm: KVMEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Disconnect \(\.$kvm)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let device = try OverlookIntentHost.device(for: kvm)
        try OverlookIntentHost.connectedSession(for: device).disconnect()
        return .result()
    }
}

struct TakeScreenshotIntent: AppIntent {
    static let title: LocalizedStringResource = "Take Screenshot of KVM"
    static let description = IntentDescription("Saves a screenshot of a connected KVM's screen, as Capture › Save Screenshot does in its window.")

    @Parameter(title: "KVM")
    var kvm: KVMEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Take a screenshot of \(\.$kvm)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let device = try OverlookIntentHost.device(for: kvm)
        let session = try OverlookIntentHost.connectedSession(for: device)
        guard session.captureManager.isVideoShowing else {
            throw OverlookIntentError.noVideo(device.displayName)
        }
        session.perform(.saveScreenshot)
        return .result()
    }
}

struct WakeTargetIntent: AppIntent {
    static let title: LocalizedStringResource = "Wake Target"
    static let description = IntentDescription("Has a connected KVM send Wake-on-LAN to a machine on its wake list, as Power › Wake Target does in its window. Without a machine, the KVM's default machine is woken.")

    @Parameter(title: "KVM")
    var kvm: KVMEntity

    @Parameter(title: "Machine", description: "A name on the KVM's wake list. Leave empty to wake the KVM's default machine.")
    var machine: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Wake a machine through \(\.$kvm)") {
            \.$machine
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let device = try OverlookIntentHost.device(for: kvm)
        let session = try OverlookIntentHost.connectedSession(for: device)
        do {
            _ = try await session.power.wake(named: machine.flatMap { DeviceNaming.cleanNickname($0) })
        } catch let failure as WakeChoice.Failure {
            throw OverlookIntentError(failure, kvm: device.displayName)
        } catch {
            throw OverlookIntentError.wakeFailed(kvm: device.displayName, reason: TargetPowerModel.describe(error))
        }
        return .result()
    }
}

extension OverlookIntentError {
    /// What Wake Target says when it cannot choose a machine.
    init(_ failure: WakeChoice.Failure, kvm: String) {
        switch failure {
        case .noMachine(let name):
            self = .noWakeMachine(machine: name, kvm: kvm)
        case .noDefault:
            self = .noDefaultWakeMachine(kvm)
        case .notConnected:
            self = .notConnected(kvm)
        }
    }
}

struct OverlookShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ConnectToKVMIntent(),
            phrases: [
                "Connect to \(\.$kvm) in \(.applicationName)",
                "Open \(\.$kvm) in \(.applicationName)",
            ],
            shortTitle: "Connect to KVM",
            systemImageName: "display"
        )
        AppShortcut(
            intent: DisconnectKVMIntent(),
            phrases: [
                "Disconnect \(\.$kvm) in \(.applicationName)",
            ],
            shortTitle: "Disconnect KVM",
            systemImageName: "xmark.circle"
        )
        AppShortcut(
            intent: TakeScreenshotIntent(),
            phrases: [
                "Take a screenshot of \(\.$kvm) in \(.applicationName)",
            ],
            shortTitle: "Take Screenshot of KVM",
            systemImageName: "camera"
        )
        AppShortcut(
            intent: WakeTargetIntent(),
            phrases: [
                "Wake the target of \(\.$kvm) in \(.applicationName)",
            ],
            shortTitle: "Wake Target",
            systemImageName: "power"
        )
    }

    /// Tells Shortcuts and Siri the saved KVMs again whenever they change, for the phrases that
    /// name one.
    @MainActor
    static func follow(_ catalog: KVMDeviceManager) -> AnyCancellable {
        catalog.$availableDevices
            .map { KVMEntity.entities(from: $0) }
            .removeDuplicates()
            .sink { _ in
                OverlookShortcuts.updateAppShortcutParameters()
            }
    }
}
