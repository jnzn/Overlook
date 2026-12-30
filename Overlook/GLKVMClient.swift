import Foundation

typealias GLKVMJSONObject = [String: JSONValue]

struct GLKVMResponse<Result: Decodable>: Decodable {
    let ok: Bool
    let result: Result
}

struct GLKVMEmptyResult: Decodable {}

/// `api/2fa/is_enabled`: whether signing in needs an authenticator code as well.
struct GLKVMTwoFactorStatus: Decodable {
    let enabled: Bool
}

/// `api/upgrade/version`: the firmware this KVM runs.
struct GLKVMFirmwareVersion: Decodable {
    let version: String?
    let model: String?
}

/// `api/upgrade/compare`: the firmware this KVM runs and the newest release GL.iNet offers for it.
/// The KVM's web interface reads the same reply for its "New version available" notice. The KVM
/// asks GL.iNet's server for the newest release, so this fails when the KVM has no internet access.
struct GLKVMFirmwareVersions: Decodable {
    let localVersion: String?
    let localModel: String?
    let serverVersion: String?
    let releaseNote: String?

    enum CodingKeys: String, CodingKey {
        case localVersion = "local_version"
        case localModel = "local_model"
        case serverVersion = "server_version"
        case releaseNote = "release_note"
    }
}

/// A GL.iNet firmware version, such as `V1.4.1` or `V1.5.0 beta2`, ordered as the KVM's web
/// interface orders them: by the three numbers, then a plain version above `release`, `beta` and
/// `alpha` in that order, then by the number after that word.
struct FirmwareVersion: Comparable {
    let major: Int
    let minor: Int
    let patch: Int
    let suffixRank: Int
    let suffixNumber: Int

    private static let suffixRanks: [(name: String, rank: Int)] = [("release", 3), ("beta", 2), ("alpha", 1)]

    init?(_ text: String) {
        let parts = text.split(whereSeparator: \.isWhitespace)
        guard (1...2).contains(parts.count), parts[0].first == "V" else { return nil }
        let numbers = parts[0].dropFirst().split(separator: ".", omittingEmptySubsequences: false)
        guard numbers.count == 3,
              let major = Self.number(numbers[0]),
              let minor = Self.number(numbers[1]),
              let patch = Self.number(numbers[2]) else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
        guard parts.count == 2 else {
            suffixRank = 4
            suffixNumber = 0
            return
        }
        let suffix = parts[1]
        guard let match = Self.suffixRanks.first(where: { suffix.hasPrefix($0.name) }) else { return nil }
        let digits = suffix.dropFirst(match.name.count)
        if digits.isEmpty {
            suffixNumber = 0
        } else if let n = Self.number(digits) {
            suffixNumber = n
        } else {
            return nil
        }
        suffixRank = match.rank
    }

    private static func number(_ digits: Substring) -> Int? {
        guard !digits.isEmpty, digits.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        return Int(digits)
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch, lhs.suffixRank, lhs.suffixNumber)
            < (rhs.major, rhs.minor, rhs.patch, rhs.suffixRank, rhs.suffixNumber)
    }
}

/// `api/upgrade/download` and `api/upgrade/download_info`: how much of the firmware the KVM has
/// downloaded from GL.iNet, and how much there is in all. `download` answers with the total in
/// `size`.
struct GLKVMFirmwareDownload: Decodable {
    let size: Int64?
    let totalSize: Int64?

    enum CodingKeys: String, CodingKey {
        case size
        case totalSize = "total_size"
    }
}

/// `api/upgrade/start`: whether the KVM began installing the downloaded firmware.
struct GLKVMFirmwareInstall: Decodable {
    /// `"Upgrade started"` or `"Upgrade failed"`.
    let status: String?
    let firmwareValid: Bool?
    let signatureValid: Bool?

    enum CodingKeys: String, CodingKey {
        case status
        case firmwareValid = "firmware_valid"
        case signatureValid = "signature_valid"
    }

    var hasStarted: Bool { status == "Upgrade started" }
    /// A firmware file whose signature does not check out. The web interface refuses it and
    /// cancels the download.
    var isSignatureRejected: Bool { firmwareValid == true && signatureValid == false }
}

/// The KVM's clock: `api/system/time`. Read leniently: the reply's fields are not documented.
struct GLKVMSystemTime: Equatable {
    /// An IANA name, such as `America/Chicago`.
    var timezoneName: String?
    /// The KVM's time now, when the reply carries it (seconds or milliseconds since 1970).
    var date: Date?

    init(timezoneName: String?, date: Date?) {
        self.timezoneName = timezoneName
        self.date = date
    }

    init(_ value: JSONValue) {
        timezoneName = value["timezone_name"]?.stringValue ?? value["timezone"]?.stringValue
        let stamp = ["time", "timestamp", "unix_time", "now"].lazy.compactMap { value[$0]?.doubleValue }.first
        date = stamp.map { Date(timeIntervalSince1970: $0 > 100_000_000_000 ? $0 / 1000 : $0) }
    }
}

/// The KVM's Ethernet settings: `api/system/get_network_config`.
struct GLKVMNetworkConfig: Equatable {
    enum Mode: String, Equatable { case dhcp, staticIP = "static" }

    var mode: Mode
    var ipAddress: String
    var netmask: String
    var gateway: String
    var dnsServers: [String]

    init(mode: Mode, ipAddress: String = "", netmask: String = "", gateway: String = "", dnsServers: [String] = []) {
        self.mode = mode
        self.ipAddress = ipAddress
        self.netmask = netmask
        self.gateway = gateway
        self.dnsServers = dnsServers
    }

    /// From the reply's `config` (or the reply itself). DNS servers come as a comma-separated
    /// string or an array.
    init(_ value: JSONValue) {
        let config = value["config"] ?? value
        mode = config["mode"]?.stringValue.flatMap(Mode.init(rawValue:)) ?? .dhcp
        ipAddress = config["ip_address"]?.stringValue ?? config["ip"]?.stringValue ?? ""
        netmask = config["netmask"]?.stringValue ?? ""
        gateway = config["gateway"]?.stringValue ?? ""
        let dns = config["dns_servers"] ?? config["dns"]
        if case .array(let items)? = dns {
            dnsServers = items.compactMap(\.stringValue)
        } else {
            dnsServers = (dns?.stringValue ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }

    /// What `api/system/set_network_config` is sent, as the web UI sends it: the mode, and for a
    /// static address the address fields with the DNS servers joined by a comma.
    var queryItems: [URLQueryItem] {
        var items = [URLQueryItem(name: "mode", value: mode.rawValue)]
        if mode == .staticIP {
            items += [
                URLQueryItem(name: "ip_address", value: ipAddress),
                URLQueryItem(name: "netmask", value: netmask),
                URLQueryItem(name: "gateway", value: gateway),
                URLQueryItem(name: "dns_servers", value: dnsServers.filter { !$0.isEmpty }.joined(separator: ",")),
            ]
        }
        return items
    }

    /// Whether a static setting can be sent: IPv4 address, gateway and first DNS server, a
    /// contiguous netmask, and a second DNS server that is empty or an address, as the web UI
    /// checks before sending.
    var isValidStatic: Bool {
        guard mode == .staticIP else { return true }
        let required = [ipAddress, gateway, dnsServers.first ?? ""]
        return required.allSatisfy { AddressTag.ipv4Octets($0) != nil }
            && LocalSweep.prefixLength(ofNetmask: netmask) != nil
            && dnsServers.dropFirst().allSatisfy { $0.isEmpty || AddressTag.ipv4Octets($0) != nil }
    }
}

/// The KVM's Wi-Fi, on models that have it: `api/repeater/get_status` (joined to a network as a
/// client, "repeater" in GL.iNet's API) and `api/ap/status` (its own hotspot).
struct GLKVMWiFiStatus: Equatable {
    var clientEnabled: Bool
    var connected: Bool
    var ssid: String?
    /// The address the network gave the KVM (`ip`).
    var ipAddress: String? = nil
    /// dBm (`signal`), such as -41.
    var signal: Int? = nil
    /// MHz (`freq`), such as 5785.
    var frequency: Int? = nil
    var hotspotEnabled: Bool
    var hotspotSSID: String?

    /// The address, band and signal while connected: "192.168.0.131 · 5 GHz · signal excellent
    /// (-41 dBm)".
    var detail: String? {
        guard connected else { return nil }
        var parts: [String] = []
        if let ipAddress { parts.append(ipAddress) }
        if let frequency { parts.append(frequency >= 5000 ? (frequency >= 5925 ? "6 GHz" : "5 GHz") : "2.4 GHz") }
        if let signal {
            parts.append("signal \(Self.signalWord(signal)) (\(signal) dBm)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The hotspot's row: shown, not changed, as turning one on opens another way into the KVM.
    var hotspotSummary: String {
        guard hotspotEnabled else { return "Off" }
        return hotspotSSID.flatMap { $0.isEmpty ? nil : "On · \($0)" } ?? "On"
    }

    /// Bars out of three for a signal in dBm, as the web UI draws them: above -50, -75 and -99.
    static func signalBars(_ dBm: Int) -> Int {
        dBm > -50 ? 3 : dBm > -75 ? 2 : dBm > -99 ? 1 : 0
    }

    static func signalWord(_ dBm: Int) -> String {
        ["weak", "fair", "good", "excellent"][signalBars(dBm)]
    }

    /// Whether this window reaches the KVM over its Wi-Fi, so turning Wi-Fi off (or forgetting
    /// the joined network) cuts it off: it is connected through the address the network gave the
    /// KVM, or the KVM has no Ethernet in use and Wi-Fi is its only way in.
    func carriesWindow(host: String?, ethernetInUse: Bool) -> Bool {
        guard connected, let host, !host.isEmpty else { return false }
        if !ethernetInUse { return true }
        return ipAddress.map { $0.caseInsensitiveCompare(host) == .orderedSame } ?? false
    }
}

// MARK: - Wi-Fi setup

/// A network the KVM's Wi-Fi scan found (`api/repeater/scan`): one row per name, at its
/// strongest, as a network seen on two bands or from two access points is listed once.
struct GLKVMWiFiNetwork: Equatable, Identifiable {
    var ssid: String
    /// dBm, such as -58; nil when the scan didn't say.
    var signal: Int?
    /// Needs a password. A scan that doesn't say counts as secured, so a password field is offered.
    var isSecured: Bool

    var id: String { ssid }

    /// One scanned entry, or nil for one without a name (a hidden network).
    init?(_ item: JSONValue) {
        guard let name = (item["ssid"]?.stringValue ?? item.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        ssid = name
        signal = Self.number(item["signal"]) ?? Self.number(item["rssi"])
        isSecured = Self.securedFlag(in: item)
    }

    init(ssid: String, signal: Int?, isSecured: Bool) {
        self.ssid = ssid
        self.signal = signal
        self.isSecured = isSecured
    }

    /// The scan's result: a list, bare or under `res` (as GL.iNet's routers answer) or `ap_list`.
    /// Strongest first. Nil when the reply holds no list at all.
    static func scanList(_ result: JSONValue) -> [GLKVMWiFiNetwork]? {
        guard let items = listItems(in: result, keys: ["res", "ap_list", "list", "aps"]) else { return nil }
        var strongest: [String: GLKVMWiFiNetwork] = [:]
        for network in items.compactMap({ GLKVMWiFiNetwork($0) }) {
            guard let known = strongest[network.ssid] else {
                strongest[network.ssid] = network
                continue
            }
            if (network.signal ?? Int.min) > (known.signal ?? Int.min) {
                strongest[network.ssid] = GLKVMWiFiNetwork(ssid: network.ssid, signal: network.signal, isSecured: known.isSecured || network.isSecured)
            }
        }
        return strongest.values.sorted {
            ($0.signal ?? Int.min, $1.ssid) > ($1.signal ?? Int.min, $0.ssid)
        }
    }

    /// The saved networks' names, from `api/repeater/get_saved_ap_list`'s `{ap_list: [...]}`:
    /// each a name or an object with an `ssid`. A null list is none saved. Nil when the reply
    /// holds no list.
    static func savedNames(_ result: JSONValue) -> [String]? {
        guard let items = listItems(in: result, keys: ["ap_list", "res", "list"]) else { return nil }
        var names: [String] = []
        for item in items {
            guard let name = (item["ssid"]?.stringValue ?? item.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, !names.contains(name) else { continue }
            names.append(name)
        }
        return names
    }

    private static func listItems(in result: JSONValue, keys: [String]) -> [JSONValue]? {
        if case .array(let items) = result { return items }
        for key in keys {
            switch result[key] {
            case .array(let items)?: return items
            case .null?: return []
            default: continue
            }
        }
        return nil
    }

    private static func number(_ value: JSONValue?) -> Int? {
        guard let value else { return nil }
        return value.intValue ?? value.stringValue.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// `encryption` as a word ("none", "psk2"), a switch, or an object with `enabled`, as
    /// GL.iNet's routers answer; a scan that says nothing counts as secured.
    private static func securedFlag(in item: JSONValue) -> Bool {
        let openWords: Set<String> = ["", "none", "open", "off"]
        for key in ["encryption", "encrypt", "security"] {
            switch item[key] {
            case .bool(let on)?:
                return on
            case .string(let word)?:
                return !openWords.contains(word.trimmingCharacters(in: .whitespaces).lowercased())
            case .object?:
                if let enabled = item[key]?["enabled"]?.boolValue { return enabled }
                if let word = item[key]?["description"]?.stringValue {
                    return !openWords.contains(word.trimmingCharacters(in: .whitespaces).lowercased())
                }
            default:
                continue
            }
        }
        return true
    }
}

/// What the KVM panel does once the KVM has been asked to join a network, so the window follows
/// the KVM as it does after a new Ethernet address.
enum WiFiJoinFollowUp: Equatable {
    /// Nothing moves: the window doesn't use the KVM's Wi-Fi address, or the KVM kept it.
    case none
    /// The KVM has a new Wi-Fi address the window isn't using: the saved KVM gains it.
    case addAddress(String)
    /// The window was connected through the old Wi-Fi address: the saved KVM moves to the new
    /// one and the window reconnects there.
    case moveAndReconnect(String)
    /// The window was connected through the old Wi-Fi address and the new one couldn't be read:
    /// Search for KVM is offered.
    case offerSearch

    /// `windowHost` is the address the window is connected through; `oldAddress` the KVM's Wi-Fi
    /// address before the join (nil when it wasn't joined); `newAddress` the one it reported on
    /// the new network, nil when it didn't.
    static func decide(windowHost: String?, oldAddress: String?, newAddress: String?) -> WiFiJoinFollowUp {
        func same(_ a: String?, _ b: String?) -> Bool {
            guard let a, let b else { return false }
            return a.caseInsensitiveCompare(b) == .orderedSame
        }
        let windowWasOnWiFi = same(windowHost, oldAddress)
        guard let newAddress else { return windowWasOnWiFi ? .offerSearch : .none }
        if same(newAddress, windowHost) || same(newAddress, oldAddress) && !windowWasOnWiFi { return .none }
        return windowWasOnWiFi ? .moveAndReconnect(newAddress) : .addAddress(newAddress)
    }
}

/// Wi-Fi setup, from kvmd's `api/repeater.py` (github.com/gl-inet/glkvm at 3e8dd23), which hands
/// each call to the KVM's `repeater` ubus service. Every reply is kvmd's `{ok, result}`.
///
/// | Call | Method, path | Sends | Reply `result` |
/// |---|---|---|---|
/// | Status | GET `api/repeater/get_status` | — | `enable`, `connected`, `ssid`, `ip`, `signal`, `freq`, … (read from an RM10) |
/// | Scan | GET `api/repeater/scan` | — | ubus's reply as is; its shape isn't in the source (read leniently: `GLKVMWiFiNetwork.scanList`) |
/// | Saved | GET `api/repeater/get_saved_ap_list` | — | `{ap_list: [...]}`; the entries' shape isn't in the source |
/// | Join | POST `api/repeater/connect` | JSON `{ssid, key}` | `{result: "success" \| "failed"}` |
/// | Forget | POST `api/repeater/remove_saved_ap` | JSON `{ssid}` | `{result: "success" \| "failed"}` |
/// | On/off | POST `api/repeater/enable?enable=true\|false` | — | `{result: "success" \| "failed"}` |
/// | Hotspot | GET `api/ap/status` | — | `enable`, `ssid` (status only) |
///
/// The source answers 200 with `result: "failed"` when ubus reports an error; that throws
/// `WiFiReplyError.failed` here. A scan or saved list without a list throws `.unreadable`.
extension GLKVMClient {
    enum WiFiReplyError: Error, Equatable {
        case unreadable
        case failed
    }

    /// The networks the KVM can see. On the long timeouts: a scan of both bands takes seconds.
    func scanWiFi() async throws -> [GLKVMWiFiNetwork] {
        let result = try await request(
            method: "GET",
            path: "api/repeater/scan",
            responseType: GLKVMResponse<JSONValue>.self,
            on: printURLSession.session
        ).result
        guard let networks = GLKVMWiFiNetwork.scanList(result) else { throw WiFiReplyError.unreadable }
        return networks
    }

    func savedWiFiNetworks() async throws -> [String] {
        guard let names = GLKVMWiFiNetwork.savedNames(try await loggedGET("api/repeater/get_saved_ap_list")) else {
            throw WiFiReplyError.unreadable
        }
        return names
    }

    /// Turns joining networks on (the KVM rejoins a saved one) or off.
    func setWiFiEnabled(_ enabled: Bool) async throws {
        try await wifiCommand("api/repeater/enable", query: [URLQueryItem(name: "enable", value: enabled ? "true" : "false")])
    }

    /// Joins `ssid`, saving it. The KVM may move to another address, and may stop answering here
    /// before it replies.
    func joinWiFi(ssid: String, password: String) async throws {
        try await wifiCommand("api/repeater/connect", json: ["ssid": ssid, "key": password])
    }

    func forgetWiFi(ssid: String) async throws {
        try await wifiCommand("api/repeater/remove_saved_ap", json: ["ssid": ssid])
    }

    private func wifiCommand(_ path: String, query: [URLQueryItem] = [], json: [String: String]? = nil) async throws {
        let result = try await request(
            method: "POST",
            path: path,
            query: query,
            body: try json.map { try JSONEncoder().encode($0) },
            contentType: json == nil ? nil : "application/json",
            responseType: GLKVMResponse<JSONValue>.self
        ).result
        if result["result"]?.stringValue == "failed" {
            throw WiFiReplyError.failed
        }
    }
}

/// What the KVM panel shows about a KVM's firmware.
struct FirmwareStatus: Equatable {
    /// The version the KVM runs, as it reports it.
    let installed: String?
    /// The newest release GL.iNet offers, or nil when the KVM could not find out.
    let latest: String?
    let releaseNotes: String?
    /// The web interface's rule: an update is offered when the installed version is older than
    /// the newest release. An installed version that cannot be read counts as older, as it does
    /// there; a newest version that cannot be read offers nothing.
    let isUpdateAvailable: Bool

    init(_ versions: GLKVMFirmwareVersions) {
        installed = Self.nonEmpty(versions.localVersion)
        latest = Self.nonEmpty(versions.serverVersion)
        releaseNotes = Self.nonEmpty(versions.releaseNote)
        if let latest, let newest = FirmwareVersion(latest), let installed {
            isUpdateAvailable = FirmwareVersion(installed).map { $0 < newest } ?? true
        } else {
            isUpdateAvailable = false
        }
    }

    /// Only the installed version: the KVM could not reach GL.iNet's server.
    init(installed: String?) {
        self.installed = Self.nonEmpty(installed)
        latest = nil
        releaseNotes = nil
        isUpdateAvailable = false
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// Only a kvmd reply's `ok`: whether the device did what was asked.
struct GLKVMReplyStatus: Decodable {
    let ok: Bool
}

struct GLKVMInitStatus: Decodable {
    let countryCode: String
    let isInited: Bool

    enum CodingKeys: String, CodingKey {
        case countryCode = "country_code"
        case isInited = "is_inited"
    }
}

struct GLKVMSystemGetConfigResult: Decodable {
    let config: GLKVMSystemConfig
}

/// The same answer, with the config kept as the JSON the device holds: every key, not only the
/// ones `GLKVMSystemConfig` models.
struct GLKVMSystemGetConfigObjectResult: Decodable {
    let config: GLKVMJSONObject
}

struct GLKVMSystemConfigShortcut: Codable, Hashable {
    let keys: [String]
    let label: String
}

struct GLKVMSystemConfig: Codable, Hashable {
    var shortcuts: [GLKVMSystemConfigShortcut]
    var orientation: Int
    /// Nil when the device has no `stream_quality` or holds something other than a whole number.
    /// It is then left out of the JSON this model writes, so a settings write keeps the device's
    /// own value until the operator picks a Quality preset.
    var streamQuality: Int?
    var videoMode: String
    var showCursor: Bool
    var mousePolling: Int
    var mouseControl: Bool
    var relativeSense: Int
    var scrollRate: Int
    var reverseScrolling: String
    var keyboardControl: Bool
    var themeMode: String
    var mouseJiggle: Bool
    var keymap: String
    var gotMutedPanelTip: Bool
    var isAbsoluteMouse: Bool
    var fingerbotStrength: Int
    var videoProcessing: String

    enum CodingKeys: String, CodingKey {
        case shortcuts
        case orientation
        case streamQuality = "stream_quality"
        case videoMode = "video_mode"
        case showCursor = "show_cursor"
        case mousePolling = "mouse_polling"
        case mouseControl = "mouse_control"
        case relativeSense = "relative_sense"
        case scrollRate = "scroll_rate"
        case reverseScrolling = "reverse_scrolling"
        case keyboardControl = "keyboard_control"
        case themeMode = "theme_mode"
        case mouseJiggle = "mouse_jiggle"
        case keymap
        case gotMutedPanelTip = "got_muted_panel_tip"
        case isAbsoluteMouse = "is_absolute_mouse"
        case fingerbotStrength = "fingerbot_strength"
        case videoProcessing = "video_processing"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        shortcuts = (try? container.decode([GLKVMSystemConfigShortcut].self, forKey: .shortcuts)) ?? []
        orientation = (try? container.decode(Int.self, forKey: .orientation)) ?? 0
        streamQuality = try? container.decode(Int.self, forKey: .streamQuality)
        videoMode = (try? container.decode(String.self, forKey: .videoMode)) ?? ""
        showCursor = (try? container.decode(Bool.self, forKey: .showCursor)) ?? true
        mousePolling = (try? container.decode(Int.self, forKey: .mousePolling)) ?? 10
        mouseControl = (try? container.decode(Bool.self, forKey: .mouseControl)) ?? true
        relativeSense = (try? container.decode(Int.self, forKey: .relativeSense)) ?? 10
        scrollRate = (try? container.decode(Int.self, forKey: .scrollRate)) ?? 5
        reverseScrolling = (try? container.decode(String.self, forKey: .reverseScrolling)) ?? "STANDARD"
        keyboardControl = (try? container.decode(Bool.self, forKey: .keyboardControl)) ?? true
        themeMode = (try? container.decode(String.self, forKey: .themeMode)) ?? "auto"
        mouseJiggle = (try? container.decode(Bool.self, forKey: .mouseJiggle)) ?? false
        keymap = (try? container.decode(String.self, forKey: .keymap)) ?? "en-us"
        gotMutedPanelTip = (try? container.decode(Bool.self, forKey: .gotMutedPanelTip)) ?? false
        isAbsoluteMouse = (try? container.decode(Bool.self, forKey: .isAbsoluteMouse)) ?? true
        fingerbotStrength = (try? container.decode(Int.self, forKey: .fingerbotStrength)) ?? 0
        videoProcessing = (try? container.decode(String.self, forKey: .videoProcessing)) ?? ""
    }
}

extension GLKVMSystemConfig {
    /// The modeled keys, as the JSON they are written as.
    func jsonObject() throws -> GLKVMJSONObject {
        try JSONDecoder().decode(GLKVMJSONObject.self, from: JSONEncoder().encode(self))
    }

    /// The keys whose value differs from `previous`, with their new values. This is what a
    /// settings change asks the device to write. A key the decoder filled with a default because
    /// the device did not have it is not written unless it was changed, so a default never
    /// replaces a value the device holds in a form this model does not read.
    func changes(from previous: GLKVMSystemConfig) -> GLKVMJSONObject {
        guard let next = try? jsonObject(), let before = try? previous.jsonObject() else { return [:] }
        return next.filter { before[$0.key] != $0.value }
    }
}

// MARK: - Video mode

/// The KVM's video mode: `video_mode` in its system config on firmware 1.10.0 and later, one of
/// `webrtc`, `gl_webrtc`, `direct_h264` or `flex_fec` (the default). Overlook's stream goes through
/// Janus, which the device stops in `gl_webrtc` ("WebRTC (Native)"); that one mode cannot work.
/// Overlook only reads the mode; changing it is the operator's, in the KVM's web page.
enum GLKVMVideoMode {
    static let nativeWebRTC = "gl_webrtc"

    /// Reads the device's `video_mode`; nil when it cannot be read.
    typealias Reader = @MainActor () async -> String?

    static func blocksStream(_ mode: String?) -> Bool {
        mode == nativeWebRTC
    }

    /// The error to report for a stream connect that failed with `error` at the Janus stage: the
    /// video-mode error when the device turns out to be in WebRTC (Native) mode, `error` itself
    /// otherwise (any other mode, no mode, or a config that could not be read). `mode` is what
    /// was read, for the caller to keep.
    @MainActor
    static func explain(_ error: Error, readMode: Reader?) async -> (error: Error, mode: String?) {
        guard let readMode else { return (error, nil) }
        let mode = await readMode()
        return (blocksStream(mode) ? NativeWebRTCVideoModeError() : error, mode)
    }
}

/// The stream cannot come up because the KVM is in the WebRTC (Native) video mode.
struct NativeWebRTCVideoModeError: LocalizedError, CustomStringConvertible, Equatable {
    static let message = "This KVM is set to the WebRTC (Native) video mode, which Overlook can't use. "
        + "In the KVM's web page, change Video › Mode to another mode, then connect again."

    var errorDescription: String? { Self.message }
    var description: String { Self.message }
}

extension GLKVMClient {
    /// The device's `video_mode`, read fresh; nil when it cannot be read.
    func readVideoMode() async -> String? {
        try? await getSystemConfig().videoMode
    }
}

struct GLKVMTurnCredentials: Decodable {
    let password: String
    let ttl: Int
    let uris: [String]
    let username: String
}

struct GLKVMHidKeymapsState: Decodable, Hashable {
    struct Keymaps: Decodable, Hashable {
        let `default`: String
        let available: [String]
    }

    let keymaps: Keymaps
}

/// The device's mouse jiggler, from the `jiggler` object of kvmd's HID state (`GET /api/hid`,
/// and every `hid` event on the HID socket).
struct GLKVMJigglerState: Equatable {
    /// Whether this device has the jiggler at all (kvmd's `jiggler.enabled` option). When it is
    /// false, kvmd ignores requests to switch it.
    let isAvailable: Bool
    /// Whether it is moving the mouse now: switched on, or inside a scheduled period.
    let isActive: Bool
    /// Seconds without input before it moves the mouse.
    let interval: Int?

    init(isAvailable: Bool, isActive: Bool, interval: Int? = nil) {
        self.isAvailable = isAvailable
        self.isActive = isActive
        self.interval = interval
    }

    /// Nil when the state has no jiggler object, as a partial `hid` event may not.
    init?(hidState: JSONValue?) {
        guard let jiggler = hidState?["jiggler"],
              let enabled = jiggler["enabled"]?.boolValue,
              let active = jiggler["active"]?.boolValue else { return nil }
        self.init(isAvailable: enabled, isActive: active, interval: jiggler["interval"]?.intValue)
    }
}

struct GLKVMStreamerState: Decodable, Hashable {
    struct Features: Decodable, Hashable {
        let quality: Bool
        let resolution: Bool
        let h264: Bool
        let zeroDelay: Bool

        enum CodingKeys: String, CodingKey {
            case quality
            case resolution
            case h264
            case zeroDelay = "zero_delay"
        }
    }

    struct Limits: Decodable, Hashable {
        struct MinMax: Decodable, Hashable {
            let min: Int
            let max: Int
        }

        // Each optional: a device without H.264, say, sends limits without its fields, and one
        // missing limit must not stop the whole state decoding (the HDMI check during a stall
        // reads it).
        let desiredFps: MinMax?
        let h264Bitrate: MinMax?
        let h264Gop: MinMax?

        enum CodingKeys: String, CodingKey {
            case desiredFps = "desired_fps"
            case h264Bitrate = "h264_bitrate"
            case h264Gop = "h264_gop"
        }
    }

    struct Params: Decodable, Hashable {
        let desiredFps: Int?
        let quality: Int?
        let h264Bitrate: Int?
        let h264Gop: Int?
        let zeroDelay: Bool?
        let resolution: String?

        enum CodingKeys: String, CodingKey {
            case desiredFps = "desired_fps"
            case quality
            case h264Bitrate = "h264_bitrate"
            case h264Gop = "h264_gop"
            case zeroDelay = "zero_delay"
            case resolution
        }
    }

    let features: Features?
    let limits: Limits?
    let params: Params?
    /// The capture pipeline's own state (ustreamer's `/state`); its `source` is the HDMI input.
    /// Null while the pipeline is not running. Kept as JSON: only `source` is read (`source`).
    let streamer: JSONValue?
}

struct GLKVMMSDPartitionDevice: Decodable, Hashable {
    let path: String
    let size: Int
    let uuid: String
    let filesystem: String
    let label: String
    let isCurrent: Bool

    enum CodingKeys: String, CodingKey {
        case path
        case size
        case uuid
        case filesystem
        case label
        case isCurrent = "is_current"
    }
}

struct GLKVMMSDPartitionShowResult: Decodable, Hashable {
    let devices: [String: GLKVMMSDPartitionDevice]
}

struct GLKVMMSDWriteImageInfo: Decodable, Hashable {
    let name: String
    let size: Int
    let written: Int
}

struct GLKVMMSDWriteResult: Decodable, Hashable {
    let image: GLKVMMSDWriteImageInfo
}

struct GLKVMWebSocketEvent: Decodable, Hashable {
    let eventType: String
    let event: JSONValue?
    /// For a `pong`: the time since the ping it answers, measured by the socket that sent it.
    var roundTripMs: Int? = nil

    enum CodingKeys: String, CodingKey {
        case eventType = "event_type"
        case event
    }
}

struct GLKVMWebSocketSend: Encodable {
    let eventType: String
    let event: JSONValue

    enum CodingKeys: String, CodingKey {
        case eventType = "event_type"
        case event
    }
}

struct GLKVMAuthLoginResult: Decodable {
    let token: String?

    enum CodingKeys: String, CodingKey {
        case token
        case authToken = "auth_token"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        token = try container.decodeIfPresent(String.self, forKey: .token)
            ?? container.decodeIfPresent(String.self, forKey: .authToken)
    }
}

/// The URLSession a `GLKVMClient` and its HID sockets share, invalidated when the last of them
/// lets go of it.
///
/// A URLSession made with a delegate keeps itself and that delegate alive until it is invalidated,
/// so a client that simply went away left both behind: one per connect. Invalidating when the
/// owner disconnects would be too early, since the hang-up and the release of held keys are still
/// going out over this session as the session disconnects or quits. Tying it to the last user
/// covers every way a client is let go of: a request in flight holds its client, and an open
/// socket's receive loop holds its `WebSocketClient` until the socket is closed.
final class GLKVMURLSession: Sendable {
    let session: URLSession

    init(_ session: URLSession) {
        self.session = session
    }

    deinit {
        // Nothing can be using the session by now, so there should be nothing left to finish;
        // finishing rather than cancelling still lets a socket's closing frame go out.
        session.finishTasksAndInvalidate()
    }
}

/// Lets one caller through at a time, in the order they arrived. It is a lock for async work that
/// awaits in the middle, such as a read followed by a write that depends on it.
actor AsyncSerialGate {
    private var isHeld = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        guard isHeld else {
            isHeld = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Hands the gate to the next caller in line, or opens it when nobody is waiting.
    func leave() {
        if waiting.isEmpty {
            isHeld = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}

final class GLKVMClient {
    enum ClientError: Error {
        case invalidBaseURL
        case invalidURL
        case httpError(statusCode: Int, body: String?)
        case decodingFailed
    }

    let baseURL: URL
    var authToken: String?

    /// Shared with every socket made from this client, which keeps it alive after the client.
    /// Not private so tests can check it is released.
    let urlSession: GLKVMURLSession
    private var session: URLSession { urlSession.session }

    /// The URLSession for `hid/print` alone, with long timeouts. The device answers a print only
    /// once it has typed the text, and it stops typing when the request's connection closes, so
    /// the ordinary 15 s / 30 s limits cut a long paste off partway. Kept apart so every other
    /// request still gives up at the ordinary limits. Held and invalidated the same way as
    /// `urlSession`, and released with the client (no socket uses it). Not private so tests can
    /// check that.
    let printURLSession: GLKVMURLSession

    /// The URLSession for file transfers to and from the KVM's storage: an ISO takes minutes, so
    /// the whole transfer may run for hours, but two minutes with nothing moving still ends it.
    /// Kept apart for the same reason as `printURLSession`.
    let transferURLSession: GLKVMURLSession

    /// Deadlines for the HID sockets made from this client. Tests shorten them.
    var hidSocketTiming = WebSocketClient.Timing.standard
    /// Makes the socket under each HID client made from this one; nil for a URLSession WebSocket
    /// task on `urlSession`. Tests set it to stand in for the device's socket.
    var makeHIDSocket: (@Sendable (URLRequest) -> HIDSocket)?

    /// The session's log: certificate pinning while this client signs in, settings writes, and
    /// the HID sockets' timeouts.
    private let log: SessionLog?
    /// Settings writes take turns; see `updateSystemConfig`.
    private let configWriteGate = AsyncSerialGate()

    /// kvmd's two switches for the mouse jiggler; see `setMouseJiggler`.
    enum JigglerSwitch: Equatable, Sendable {
        /// `POST api/hid/set_jiggler_config` with `{"enabled": …}`, reported on newer firmware.
        case jigglerConfig
        /// `POST api/hid/set_params?jiggler=`, the only one in the public kvmd source.
        case setParams
    }
    private let jigglerSwitchLock = NSLock()
    private var knownJigglerSwitch: JigglerSwitch?
    /// The switch this device took, once one has worked: later switches go straight to it rather
    /// than paying for a 404 each time. Behind a lock, as switches can come from more than one
    /// task. Internal so tests can see it.
    var jigglerSwitch: JigglerSwitch? {
        get { jigglerSwitchLock.withLock { knownJigglerSwitch } }
        set { jigglerSwitchLock.withLock { knownJigglerSwitch = newValue } }
    }

    /// `log` is the session's, for certificate pinning and for settings writes.
    /// `sessionConfiguration` is the starting point for this client's URLSession. Tests pass one
    /// whose protocol classes answer in place of a device, so no request reaches the network.
    /// `trustStore` holds the certificate pins; a connection passes its catalog's.
    init(
        host: String,
        port: Int = 443,
        authToken: String? = nil,
        log: SessionLog? = nil,
        sessionConfiguration: URLSessionConfiguration = .default,
        trustStore: DeviceTrustStore = .shared
    ) throws {
        let scheme = Self.defaultHTTPScheme(for: port)
        guard let url = URL(string: "\(scheme)://\(host):\(port)") else {
            throw ClientError.invalidBaseURL
        }

        self.baseURL = url
        self.authToken = authToken
        self.log = log

        let config = Self.deviceSessionConfiguration(from: sessionConfiguration)
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30

        // Self-signed device certificates are pinned on first use; see DeviceTrustStore.
        self.urlSession = GLKVMURLSession(
            URLSession(configuration: config, delegate: DeviceTrustSessionDelegate(trustStore: trustStore, log: log), delegateQueue: nil)
        )

        // A print request sends nothing back until the text is typed, so the request timeout,
        // which counts time without data, bounds how long one part of a paste may take to type.
        // RemotePasteQueue keeps each part to seconds of typing, not minutes; these leave a wide
        // margin.
        let printConfig = (config.copy() as? URLSessionConfiguration) ?? config
        printConfig.timeoutIntervalForRequest = Self.printRequestTimeout
        printConfig.timeoutIntervalForResource = Self.printResourceTimeout
        self.printURLSession = GLKVMURLSession(
            URLSession(configuration: printConfig, delegate: DeviceTrustSessionDelegate(trustStore: trustStore, log: log), delegateQueue: nil)
        )

        let transferConfig = (config.copy() as? URLSessionConfiguration) ?? config
        transferConfig.timeoutIntervalForRequest = Self.transferIdleTimeout
        transferConfig.timeoutIntervalForResource = Self.transferResourceTimeout
        self.transferURLSession = GLKVMURLSession(
            URLSession(configuration: transferConfig, delegate: DeviceTrustSessionDelegate(trustStore: trustStore, log: log), delegateQueue: nil)
        )
    }

    /// How long a file transfer may go with nothing moving. The KVM syncs a finished upload to
    /// its storage before it answers, which takes a while for a large one.
    static let transferIdleTimeout: TimeInterval = 120
    static let transferResourceTimeout: TimeInterval = 24 * 3600

    /// `base`, keeping nothing on disk: no URL cache (a device's config and TURN credentials are
    /// replies) and no cookie store. The token goes in a header set on each request, and a
    /// login's token is read from the reply's own headers, so neither store is needed.
    static func deviceSessionConfiguration(from base: URLSessionConfiguration) -> URLSessionConfiguration {
        let config = (base.copy() as? URLSessionConfiguration) ?? .ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        return config
    }

    static let printRequestTimeout: TimeInterval = 120
    static let printResourceTimeout: TimeInterval = 300

    static func defaultHTTPScheme(for port: Int) -> String {
        switch port {
        case 80, 8080:
            return "http"
        default:
            return "https"
        }
    }

    static func defaultWebSocketScheme(for port: Int) -> String {
        defaultHTTPScheme(for: port) == "https" ? "wss" : "ws"
    }

    convenience init(device: KVMDevice, log: SessionLog? = nil, trustStore: DeviceTrustStore = .shared) throws {
        try self.init(
            host: device.host,
            port: device.port,
            authToken: device.authToken.isEmpty ? nil : device.authToken,
            log: log,
            trustStore: trustStore
        )
    }

    private func makeURL(path: String, queryItems: [URLQueryItem] = []) throws -> URL {
        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw ClientError.invalidURL
        }

        components.path = "/" + trimmed
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }

        guard let url = components.url else {
            throw ClientError.invalidURL
        }

        return url
    }

    private func request<Response: Decodable>(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        contentType: String? = nil,
        responseType: Response.Type,
        on sessionOverride: URLSession? = nil
    ) async throws -> Response {
        let url = try makeURL(path: path, queryItems: query)

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body

        if let contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }

        if let authToken, !authToken.isEmpty {
            request.setValue("auth_token=\(authToken)", forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await (sessionOverride ?? session).data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ClientError.decodingFailed
        }

        guard (200...299).contains(http.statusCode) else {
            throw ClientError.httpError(statusCode: http.statusCode, body: Self.errorMessage(in: data) ?? String(data: data, encoding: .utf8))
        }
        // kvmd pairs `ok: false` with an error status, but a refusal is a refusal whatever the
        // status: thrown as one, as a login does, rather than read as a reply.
        if let status = try? JSONDecoder().decode(GLKVMReplyStatus.self, from: data), !status.ok {
            throw ClientError.httpError(statusCode: http.statusCode, body: Self.errorMessage(in: data) ?? String(data: data, encoding: .utf8))
        }

        let decoder = JSONDecoder()
        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            // The reply itself stays out of the logs: a device's config or TURN credentials are
            // replies too. Its path (no query), status, size and what was wrong with it are enough.
            log?.warning(.device, Self.unreadableReplyLine(path: url.path, status: http.statusCode, byteCount: data.count, error: error))
            throw ClientError.decodingFailed
        }
    }

    /// The log line for a reply that could not be read: never the reply's text.
    static func unreadableReplyLine(path: String, status: Int, byteCount: Int, error: Error) -> String {
        let reason: String
        switch error {
        case DecodingError.keyNotFound(let key, _): reason = "no \"\(key.stringValue)\""
        case DecodingError.typeMismatch(let type, let context): reason = "\(context.codingPath.map(\.stringValue).joined(separator: ".")) is not \(type)"
        case DecodingError.valueNotFound(_, let context): reason = "\(context.codingPath.map(\.stringValue).joined(separator: ".")) is null"
        case DecodingError.dataCorrupted: reason = "not JSON"
        default: reason = "unreadable"
        }
        return "Could not read the reply to \(path) (HTTP \(status), \(byteCount) bytes): \(reason)"
    }

    /// The message in a kvmd error reply (`error_msg`, or `message`), if the body is one.
    static func errorMessage(in data: Data) -> String? {
        guard let wrapped = try? JSONDecoder().decode(GLKVMResponse<GLKVMJSONObject>.self, from: data) else { return nil }
        if case .string(let message) = wrapped.result["error_msg"] { return message }
        if case .string(let message) = wrapped.result["message"] { return message }
        return nil
    }

    func isInited() async throws -> GLKVMInitStatus {
        let response = try await request(
            method: "GET",
            path: "api/init/is_inited",
            responseType: GLKVMResponse<GLKVMInitStatus>.self
        )

        return response.result
    }

    /// Whether the device asks for an authenticator code at sign-in (GL.iNet's 2FA). Answered
    /// before signing in; the device's own login page asks it first. With it on, the code is
    /// sent after the password in the same field (`passwd` is password + code).
    func isTwoFactorEnabled() async throws -> Bool {
        try await request(
            method: "GET",
            path: "api/2fa/is_enabled",
            responseType: GLKVMResponse<GLKVMTwoFactorStatus>.self
        ).result.enabled
    }

    func getFirmwareVersion() async throws -> GLKVMFirmwareVersion {
        try await request(
            method: "GET",
            path: "api/upgrade/version",
            responseType: GLKVMResponse<GLKVMFirmwareVersion>.self
        ).result
    }

    func getFirmwareVersions() async throws -> GLKVMFirmwareVersions {
        try await request(
            method: "GET",
            path: "api/upgrade/compare",
            responseType: GLKVMResponse<GLKVMFirmwareVersions>.self
        ).result
    }

    // MARK: - System and network

    /// A GET for the undocumented system and network replies, read as JSON. A failure goes to
    /// the connection log with the KVM's reason (a KVM on Wi-Fi refuses the Ethernet settings,
    /// one without a hotspot its status). Replies themselves aren't logged: the Wi-Fi status
    /// carries the KVM's and its access point's MAC addresses.
    private func loggedGET(_ path: String) async throws -> JSONValue {
        do {
            return try await request(method: "GET", path: path, responseType: GLKVMResponse<JSONValue>.self).result
        } catch {
            log?.notice(.device, "KVM reply \(path): failed (\(error))")
            throw error
        }
    }

    func getSystemTime() async throws -> GLKVMSystemTime {
        GLKVMSystemTime(try await loggedGET("api/system/time"))
    }

    /// IANA timezone names the KVM accepts, from `{timezones: [...]}` (names, or objects with a
    /// `name` or `value`).
    func getTimezoneList() async throws -> [String] {
        let result = try await request(method: "GET", path: "api/system/timezone/list", responseType: GLKVMResponse<JSONValue>.self).result
        guard case .array(let items) = result["timezones"] ?? result else { return [] }
        return items.compactMap { $0.stringValue ?? $0["name"]?.stringValue ?? $0["value"]?.stringValue }
    }

    func setTimezone(_ name: String) async throws {
        _ = try await request(
            method: "POST",
            path: "api/system/timezone",
            query: [URLQueryItem(name: "timezone", value: name)],
            responseType: GLKVMReplyStatus.self
        )
    }

    func getHostname() async throws -> String {
        let result = try await loggedGET("api/system/get_hostname")
        return result["hostname"]?.stringValue ?? result.stringValue ?? ""
    }

    func setHostname(_ hostname: String) async throws {
        _ = try await request(
            method: "POST",
            path: "api/system/set_hostname",
            query: [URLQueryItem(name: "hostname", value: hostname)],
            responseType: GLKVMReplyStatus.self
        )
    }

    /// Throws the KVM's refusal when Ethernet isn't in use: 400, "Ethernet service not found".
    func getNetworkConfig() async throws -> GLKVMNetworkConfig {
        GLKVMNetworkConfig(try await loggedGET("api/system/get_network_config"))
    }

    /// Changes the KVM's Ethernet settings. With a new address the KVM may stop answering here
    /// before it replies.
    func setNetworkConfig(_ config: GLKVMNetworkConfig) async throws {
        _ = try await request(
            method: "POST",
            path: "api/system/set_network_config",
            query: config.queryItems,
            responseType: GLKVMReplyStatus.self
        )
    }

    /// The KVM's Wi-Fi, or nil on a model without it (both calls refused or unanswered).
    func getWiFiStatus() async -> GLKVMWiFiStatus? {
        async let clientReply = try? loggedGET("api/repeater/get_status")
        async let hotspotReply = try? loggedGET("api/ap/status")
        let client = await clientReply
        let hotspot = await hotspotReply
        guard client != nil || hotspot != nil else { return nil }
        return GLKVMWiFiStatus(
            clientEnabled: client?["enable"]?.boolValue ?? false,
            connected: client?["connected"]?.boolValue ?? false,
            ssid: client?["ssid"]?.stringValue,
            ipAddress: client?["ip"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
            signal: client?["signal"]?.intValue,
            frequency: client?["freq"]?.intValue,
            hotspotEnabled: hotspot?["enable"]?.boolValue ?? false,
            hotspotSSID: hotspot?["ssid"]?.stringValue
        )
    }

    /// Erases the KVM's settings, network and password, and restarts it: `api/upgrade/reset_default`.
    func resetToFactorySettings() async throws {
        _ = try await request(method: "POST", path: "api/upgrade/reset_default", responseType: GLKVMReplyStatus.self)
    }

    /// Has the KVM download the newest release from GL.iNet; answers with its total size. The
    /// download itself carries on in the KVM; `firmwareDownloadProgress` follows it. On the long
    /// timeouts, as the web interface sets none for it.
    func startFirmwareDownload() async throws -> GLKVMFirmwareDownload {
        try await request(
            method: "POST",
            path: "api/upgrade/download",
            responseType: GLKVMResponse<GLKVMFirmwareDownload>.self,
            on: printURLSession.session
        ).result
    }

    func firmwareDownloadProgress() async throws -> GLKVMFirmwareDownload {
        try await request(
            method: "GET",
            path: "api/upgrade/download_info",
            responseType: GLKVMResponse<GLKVMFirmwareDownload>.self
        ).result
    }

    func cancelFirmwareDownload() async throws {
        _ = try await request(method: "POST", path: "api/upgrade/download_cancel", responseType: GLKVMReplyStatus.self)
    }

    /// Has the KVM install the firmware it downloaded and restart. `keepingSettings` is the web
    /// interface's "Keep settings", on unless the operator turns it off. On the long timeouts:
    /// the KVM checks the file before it answers.
    func installFirmware(keepingSettings: Bool = true) async throws -> GLKVMFirmwareInstall {
        try await request(
            method: "POST",
            path: "api/upgrade/start",
            query: [URLQueryItem(name: "save_config", value: keepingSettings ? "true" : "false")],
            responseType: GLKVMResponse<GLKVMFirmwareInstall>.self,
            on: printURLSession.session
        ).result
    }

    /// Whether kvmd answers at all: `api/auth/check` accepting the token, or turning it down as a
    /// restarted kvmd does. The KVM's upgrading page waits for the same answer.
    func isAnswering() async -> Bool {
        do {
            try await authCheck()
            return true
        } catch ClientError.httpError(let status, _) {
            return status == 401 || status == 403
        } catch {
            return false
        }
    }

    /// The firmware the KVM runs and whether GL.iNet offers a newer release, or nil when the KVM
    /// answers neither. Only the installed version when the KVM cannot reach GL.iNet's server.
    func firmwareStatus() async -> FirmwareStatus? {
        if let versions = try? await getFirmwareVersions() {
            return FirmwareStatus(versions)
        }
        if let version = try? await getFirmwareVersion() {
            return FirmwareStatus(installed: version.version)
        }
        return nil
    }

    func authCheck() async throws {
        _ = try await request(
            method: "GET",
            path: "api/auth/check",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }

    func authLogin(user: String = "admin", password: String) async throws -> String {
        let boundary = "----OverlookBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"

        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8) ?? Data())
        body.append("Content-Disposition: form-data; name=\"user\"\r\n\r\n".data(using: .utf8) ?? Data())
        body.append("\(user)\r\n".data(using: .utf8) ?? Data())
        body.append("--\(boundary)\r\n".data(using: .utf8) ?? Data())
        body.append("Content-Disposition: form-data; name=\"passwd\"\r\n\r\n".data(using: .utf8) ?? Data())
        body.append("\(password)\r\n".data(using: .utf8) ?? Data())
        body.append("--\(boundary)--\r\n".data(using: .utf8) ?? Data())

        let url = try makeURL(path: "api/auth/login")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ClientError.decodingFailed
        }

        guard (200...299).contains(http.statusCode) else {
            let bodyString = String(data: data, encoding: .utf8)
            throw ClientError.httpError(statusCode: http.statusCode, body: bodyString)
        }

        if let wrapped = try? JSONDecoder().decode(GLKVMResponse<GLKVMAuthLoginResult>.self, from: data) {
            if let token = wrapped.result.token, !token.isEmpty {
                return token
            }
            if wrapped.ok == false {
                let bodyString = String(data: data, encoding: .utf8)
                throw ClientError.httpError(statusCode: http.statusCode, body: bodyString)
            }
        }

        if let token = authTokenFromSetCookieHeaders(in: http, for: url) {
            return token
        }

        log?.warning(.device, "Login answered HTTP \(http.statusCode) with no token (\(data.count) bytes)")
        throw ClientError.decodingFailed
    }

    func getSystemConfig() async throws -> GLKVMSystemConfig {
        let response = try await request(
            method: "GET",
            path: "api/system/get_config",
            responseType: GLKVMResponse<GLKVMSystemGetConfigResult>.self
        )

        return response.result.config
    }

    func getSystemConfigObject() async throws -> GLKVMJSONObject {
        let response = try await request(
            method: "GET",
            path: "api/system/get_config",
            responseType: GLKVMResponse<GLKVMSystemGetConfigObjectResult>.self
        )

        return response.result.config
    }

    /// Writes `changes` into the device's user config and returns the config as written.
    ///
    /// `set_config` replaces the whole config file with the request body. Sending only the keys
    /// Overlook models therefore erased every other key: the ones the device's web UI keeps for
    /// itself and the ones newer firmware adds. So each write reads the config as the device
    /// holds it at that moment, puts the changed keys over it, and sends the whole object back.
    /// Keys Overlook does not know keep their value and their JSON type.
    ///
    /// Writes from one client take turns. Two that overlapped would read the same config, and
    /// the second would put back the value the first had just changed.
    func updateSystemConfig(_ changes: GLKVMJSONObject) async throws -> GLKVMSystemConfig {
        await configWriteGate.enter()
        do {
            let written = try await mergeIntoSystemConfig(changes)
            await configWriteGate.leave()
            return written
        } catch {
            await configWriteGate.leave()
            throw error
        }
    }

    private func mergeIntoSystemConfig(_ changes: GLKVMJSONObject) async throws -> GLKVMSystemConfig {
        // Read fresh every time: a copy kept from earlier would undo changes made since, in the
        // web UI or by firmware.
        let current = try await getSystemConfigObject()
        let merged = current.merging(changes) { _, changed in changed }
        let kept = current.keys.filter { changes[$0] == nil }.sorted()
        log?.debug(.device, "Settings write: \(changes.keys.sorted().joined(separator: ", ")); kept \(kept.count) other keys: \(kept.joined(separator: ", "))")

        let response = try await request(
            method: "POST",
            path: "api/system/set_config",
            body: try JSONEncoder().encode(merged),
            contentType: "application/json",
            responseType: GLKVMResponse<GLKVMSystemGetConfigResult>.self
        )

        return response.result.config
    }

    func getStreamerState() async throws -> GLKVMStreamerState {
        let response = try await request(
            method: "GET",
            path: "api/streamer",
            responseType: GLKVMResponse<GLKVMStreamerState>.self
        )
        return response.result
    }

    func setStreamerParams(_ params: [String: String]) async throws {
        let queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        _ = try await request(
            method: "POST",
            path: "api/streamer/set_params",
            query: queryItems,
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }

    func setHIDParams(_ params: [String: String]) async throws {
        let queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        _ = try await request(
            method: "POST",
            path: "api/hid/set_params",
            query: queryItems,
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }

    func getTurnCredentials() async throws -> GLKVMTurnCredentials {
        let response = try await request(
            method: "GET",
            path: "api/turn/get_turn",
            responseType: GLKVMResponse<GLKVMTurnCredentials>.self
        )

        return response.result
    }

    /// kvmd's event and HID socket. `stream` is its `stream` query parameter: kvmd runs the video
    /// streamer only while some client holds this socket with it on (or something else needs a
    /// frame), so a socket with it off does not keep the video going. kvmd takes it as on when it
    /// is missing; it is always sent, so what a socket asks for is plain from its URL.
    func websocketURL(stream: Bool = true) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw ClientError.invalidURL
        }
        components.scheme = baseURL.scheme == "http" ? "ws" : "wss"
        components.path = "/api/ws"
        components.queryItems = [URLQueryItem(name: "stream", value: stream ? "1" : "0")]
        guard let url = components.url else {
            throw ClientError.invalidURL
        }
        return url
    }

}

private func authTokenFromSetCookieHeaders(in response: HTTPURLResponse, for url: URL) -> String? {
    var headerFields: [String: String] = [:]
    for (key, value) in response.allHeaderFields {
        headerFields[String(describing: key)] = String(describing: value)
    }

    return HTTPCookie
        .cookies(withResponseHeaderFields: headerFields, for: url)
        .first(where: { $0.name == "auth_token" })?
        .value
}

extension GLKVMClient.ClientError: CustomStringConvertible {
    var description: String {
        switch self {
        case .invalidBaseURL:
            return "invalidBaseURL"
        case .invalidURL:
            return "invalidURL"
        case .decodingFailed:
            return "decodingFailed"
        case .httpError(let statusCode, let body):
            if let body, !body.isEmpty {
                return "httpError(\(statusCode)): \(body)"
            }
            return "httpError(\(statusCode))"
        }
    }
}

extension GLKVMClient {
    private func requestData(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        contentType: String? = nil
    ) async throws -> Data {
        let url = try makeURL(path: path, queryItems: query)

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body

        if let contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }

        if let authToken, !authToken.isEmpty {
            request.setValue("auth_token=\(authToken)", forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ClientError.decodingFailed
        }

        guard (200...299).contains(http.statusCode) else {
            throw ClientError.httpError(statusCode: http.statusCode, body: Self.errorMessage(in: data) ?? String(data: data, encoding: .utf8))
        }
        // kvmd pairs `ok: false` with an error status, but a refusal is a refusal whatever the
        // status: thrown as one, as a login does, rather than read as a reply.
        if let status = try? JSONDecoder().decode(GLKVMReplyStatus.self, from: data), !status.ok {
            throw ClientError.httpError(statusCode: http.statusCode, body: Self.errorMessage(in: data) ?? String(data: data, encoding: .utf8))
        }

        return data
    }
}

extension GLKVMClient {
    func getEDID() async throws -> String {
        let data = try await requestData(
            method: "GET",
            path: "api/upgrade/get_edid"
        )

        let decoder = JSONDecoder()

        if let wrapped = try? decoder.decode(GLKVMResponse<String>.self, from: data) {
            return wrapped.result
        }

        if let wrapped = try? decoder.decode(GLKVMResponse<GLKVMJSONObject>.self, from: data) {
            if case .string(let s) = wrapped.result["edid"] {
                return s
            }
            if case .string(let s) = wrapped.result["EDID"] {
                return s
            }
        }

        if let s = String(data: data, encoding: .utf8) {
            return s
        }

        throw ClientError.decodingFailed
    }

    func setEDID(_ edid: String) async throws {
        let boundary = "----geckoformboundary\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"

        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8) ?? Data())
        body.append("Content-Disposition: form-data; name=\"edid\"\r\n\r\n".data(using: .utf8) ?? Data())
        body.append("\(edid)\r\n".data(using: .utf8) ?? Data())
        body.append("--\(boundary)--\r\n".data(using: .utf8) ?? Data())

        _ = try await requestData(
            method: "POST",
            path: "api/upgrade/edid",
            body: body,
            contentType: "multipart/form-data; boundary=\(boundary)"
        )
    }
}

extension GLKVMClient {
    func getHidState() async throws -> GLKVMJSONObject {
        let response = try await request(
            method: "GET",
            path: "api/hid",
            responseType: GLKVMResponse<GLKVMJSONObject>.self
        )
        return response.result
    }

    /// The jiggler as the device reports it; nil for firmware whose HID state has none.
    func getMouseJiggler() async throws -> GLKVMJigglerState? {
        GLKVMJigglerState(hidState: .object(try await getHidState()))
    }

    /// Switches the device's mouse jiggler. Newer GL.iNet firmware is reported to switch it with
    /// `hid/set_jiggler_config`; the public kvmd source (1.10.0) has only
    /// `hid/set_params?jiggler=`. The newer one is tried first, and a 404 or 405 falls back to the
    /// older one (kvmd routes a request before it checks the token, so either means the route is
    /// not there). Whichever works is remembered for this client and logged once. Any other
    /// failure is thrown as it is, and nothing is remembered. The config's `mouse_jiggle` key is
    /// the web UI's record of its own toggle and moves nothing.
    func setMouseJiggler(_ on: Bool) async throws {
        switch jigglerSwitch {
        case .jigglerConfig:
            try await setJigglerConfig(enabled: on)
        case .setParams:
            try await setHIDParams(["jiggler": on ? "true" : "false"])
        case nil:
            do {
                try await setJigglerConfig(enabled: on)
                rememberJigglerSwitch(.jigglerConfig, path: "api/hid/set_jiggler_config")
            } catch ClientError.httpError(let statusCode, _) where statusCode == 404 || statusCode == 405 {
                try await setHIDParams(["jiggler": on ? "true" : "false"])
                rememberJigglerSwitch(.setParams, path: "api/hid/set_params")
            }
        }
    }

    private func setJigglerConfig(enabled: Bool) async throws {
        let body = try JSONEncoder().encode(["enabled": enabled])
        _ = try await request(
            method: "POST",
            path: "api/hid/set_jiggler_config",
            body: body,
            contentType: "application/json",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }

    private func rememberJigglerSwitch(_ jigglerSwitch: JigglerSwitch, path: String) {
        let isNew = jigglerSwitchLock.withLock { () -> Bool in
            guard knownJigglerSwitch == nil else { return false }
            knownJigglerSwitch = jigglerSwitch
            return true
        }
        if isNew {
            log?.info(.device, "Mouse jiggler: this device switches it with \(path)")
        }
    }

    func setHidConnected(_ connected: Bool) async throws {
        _ = try await request(
            method: "POST",
            path: "api/hid/set_connected",
            query: [URLQueryItem(name: "connected", value: connected ? "true" : "false")],
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }

    func resetHid() async throws {
        _ = try await request(
            method: "POST",
            path: "api/hid/reset",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }

    func getHidKeymaps() async throws -> GLKVMHidKeymapsState {
        let response = try await request(
            method: "GET",
            path: "api/hid/keymaps",
            responseType: GLKVMResponse<GLKVMHidKeymapsState>.self
        )
        return response.result
    }

    /// Types `text` on the target. kvmd cuts the text to `limit` code points, 1024 when no limit
    /// is given; 0 means no limit, so that is the default here. The request returns once the text
    /// has been typed, and goes over `printURLSession` so a long one is not timed out.
    func hidPrint(text: String, keymap: String? = nil, limit: Int = 0, slow: Bool? = nil) async throws {
        var query: [URLQueryItem] = []
        if let keymap {
            query.append(URLQueryItem(name: "keymap", value: keymap))
        }
        query.append(URLQueryItem(name: "limit", value: String(limit)))
        if let slow {
            query.append(URLQueryItem(name: "slow", value: slow ? "true" : "false"))
        }
        let body = text.data(using: .utf8) ?? Data()
        _ = try await request(
            method: "POST",
            path: "api/hid/print",
            query: query,
            body: body,
            contentType: "text/plain; charset=utf-8",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self,
            on: printURLSession.session
        )
    }

    func sendHidKey(key: String, state: Bool? = nil, finish: Bool? = nil) async throws {
        var query: [URLQueryItem] = [URLQueryItem(name: "key", value: key)]
        if let state {
            query.append(URLQueryItem(name: "state", value: state ? "true" : "false"))
        }
        if let finish {
            query.append(URLQueryItem(name: "finish", value: finish ? "true" : "false"))
        }
        _ = try await request(
            method: "POST",
            path: "api/hid/events/send_key",
            query: query,
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }

    func sendHidMouseButton(button: String, state: Bool? = nil) async throws {
        var query: [URLQueryItem] = [URLQueryItem(name: "button", value: button)]
        if let state {
            query.append(URLQueryItem(name: "state", value: state ? "true" : "false"))
        }
        _ = try await request(
            method: "POST",
            path: "api/hid/events/send_mouse_button",
            query: query,
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }

    func sendHidMouseMove(toX: Int, toY: Int) async throws {
        _ = try await request(
            method: "POST",
            path: "api/hid/events/send_mouse_move",
            query: [
                URLQueryItem(name: "to_x", value: String(toX)),
                URLQueryItem(name: "to_y", value: String(toY)),
            ],
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }

    func sendHidMouseRelative(deltaX: Int, deltaY: Int) async throws {
        _ = try await request(
            method: "POST",
            path: "api/hid/events/send_mouse_relative",
            query: [
                URLQueryItem(name: "delta_x", value: String(deltaX)),
                URLQueryItem(name: "delta_y", value: String(deltaY)),
            ],
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }
}

extension GLKVMClient {
    func getMsdState() async throws -> GLKVMJSONObject {
        let response = try await request(
            method: "GET",
            path: "api/msd",
            responseType: GLKVMResponse<GLKVMJSONObject>.self
        )
        return response.result
    }

    func setMsdParams(image: String? = nil, cdrom: Bool? = nil, rw: Bool? = nil) async throws {
        var query: [URLQueryItem] = []
        if let image {
            query.append(URLQueryItem(name: "image", value: image))
        }
        if let cdrom {
            query.append(URLQueryItem(name: "cdrom", value: cdrom ? "true" : "false"))
        }
        if let rw {
            query.append(URLQueryItem(name: "rw", value: rw ? "true" : "false"))
        }
        _ = try await request(
            method: "POST",
            path: "api/msd/set_params",
            query: query,
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }

    func setMsdConnected(_ connected: Bool) async throws {
        _ = try await request(
            method: "POST",
            path: "api/msd/set_connected",
            query: [URLQueryItem(name: "connected", value: connected ? "true" : "false")],
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }

    func msdPartitionShow() async throws -> GLKVMMSDPartitionShowResult {
        let response = try await request(
            method: "GET",
            path: "api/msd/partition_show",
            responseType: GLKVMResponse<GLKVMMSDPartitionShowResult>.self
        )
        return response.result
    }

    /// Plugs the KVM's storage into the target as a USB drive. The KVM unmounts it first and
    /// syncs, so this goes over `printURLSession` rather than the 15-second one.
    func msdPartitionConnect() async throws {
        _ = try await request(
            method: "GET",
            path: "api/msd/partition_connect",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self,
            on: printURLSession.session
        )
    }

    /// Unplugs it, and the KVM mounts it again (about a second, then a remount).
    func msdPartitionDisconnect() async throws {
        _ = try await request(
            method: "GET",
            path: "api/msd/partition_disconnect",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self,
            on: printURLSession.session
        )
    }

    /// Erases a partition (exFAT). No path erases the KVM's own storage, as the web UI does.
    func msdPartitionFormat(path: String? = nil) async throws {
        _ = try await request(
            method: "GET",
            path: "api/msd/partition_format",
            query: path.map { [URLQueryItem(name: "path", value: $0)] } ?? [],
            responseType: GLKVMResponse<GLKVMEmptyResult>.self,
            on: printURLSession.session
        )
    }

    func msdRead(image: String, compress: String? = nil) async throws -> Data {
        var query: [URLQueryItem] = [URLQueryItem(name: "image", value: image)]
        if let compress {
            query.append(URLQueryItem(name: "compress", value: compress))
        }
        return try await requestData(
            method: "GET",
            path: "api/msd/read",
            query: query
        )
    }

    func msdWrite(image: String, data: Data, prefix: String? = nil, removeIncomplete: Bool? = nil) async throws -> GLKVMMSDWriteResult {
        var query: [URLQueryItem] = [URLQueryItem(name: "image", value: image)]
        if let prefix {
            query.append(URLQueryItem(name: "prefix", value: prefix))
        }
        if let removeIncomplete {
            query.append(URLQueryItem(name: "remove_incomplete", value: removeIncomplete ? "true" : "false"))
        }
        let response = try await request(
            method: "POST",
            path: "api/msd/write",
            query: query,
            body: data,
            contentType: "application/octet-stream",
            responseType: GLKVMResponse<GLKVMMSDWriteResult>.self
        )
        return response.result
    }

    func msdRemove(image: String) async throws {
        _ = try await request(
            method: "POST",
            path: "api/msd/remove",
            query: [URLQueryItem(name: "image", value: image)],
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }

    func msdReset() async throws {
        _ = try await request(
            method: "POST",
            path: "api/msd/reset",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }
}

// MARK: - The KVM's storage (Files panel)

extension GLKVMClient {
    /// How far a transfer has got: bytes moved so far, and the total when known (0 when not).
    typealias TransferProgress = @Sendable (_ done: Int64, _ total: Int64) -> Void

    /// `GET api/msd`, read into what the Files panel shows.
    func getStorageState() async throws -> KVMStorageState {
        let reply = try await request(
            method: "GET",
            path: "api/msd",
            responseType: GLKVMResponse<JSONValue>.self
        )
        return KVMStorageState(reply.result)
    }

    /// `POST api/msd/set_enabled`: turns the storage feature on or off in the KVM's software.
    func setMsdEnabled(_ enabled: Bool) async throws {
        _ = try await request(
            method: "POST",
            path: "api/msd/set_enabled",
            query: [URLQueryItem(name: "enabled", value: enabled ? "true" : "false")],
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }

    /// `GET api/system/otg_functions`: which USB functions the KVM presents to the target. Image
    /// mounting needs the CD-ROM function and sharing the flash one; both are off out of the box.
    func getUSBFunctions() async throws -> KVMUSBFunctions {
        let reply = try await request(
            method: "GET",
            path: "api/system/otg_functions",
            query: [URLQueryItem(name: "wait_ready", value: "false")],
            responseType: GLKVMResponse<JSONValue>.self
        )
        return KVMUSBFunctions(reply.result)
    }

    /// `POST api/system/otg_functions` for one function. The KVM rebuilds its USB device, so the
    /// target sees the keyboard and mouse go and come back.
    func setUSBFunction(_ function: KVMUSBFunctions.Function, enabled: Bool) async throws {
        _ = try await request(
            method: "POST",
            path: "api/system/otg_functions",
            query: [URLQueryItem(name: function.rawValue, value: enabled ? "true" : "false")],
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<JSONValue>.self,
            on: printURLSession.session
        )
    }

    /// Uploads the file at `fileURL` to the KVM's storage as `image`, streaming it from disk.
    /// An upload that stops partway is removed rather than left half-written.
    func msdUpload(fileAt fileURL: URL, as image: String, progress: TransferProgress? = nil) async throws -> GLKVMMSDWriteResult {
        let url = try makeURL(path: "api/msd/write", queryItems: [
            URLQueryItem(name: "image", value: image),
            URLQueryItem(name: "remove_incomplete", value: "true"),
        ])
        var request = transferRequest(url, method: "POST")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let session = transferURLSession.session
        let (data, response): (Data, URLResponse) = try await runTransfer(direction: .upload, progress: progress) { finish in
            session.uploadTask(with: request, fromFile: fileURL) { data, response, error in
                if let error {
                    finish(.failure(error))
                } else if let response {
                    finish(.success((data ?? Data(), response)))
                } else {
                    finish(.failure(ClientError.decodingFailed))
                }
            }
        }
        try Self.throwIfRefused(data, response)
        guard let reply = try? JSONDecoder().decode(GLKVMResponse<GLKVMMSDWriteResult>.self, from: data) else {
            throw ClientError.decodingFailed
        }
        return reply.result
    }

    /// `POST api/msd/write_remote`: the KVM downloads `url` into its storage as `image` itself,
    /// and nothing passes through this Mac. Returns the last progress the KVM reported.
    ///
    /// kvmd answers a download it starts with a stream (`application/x-ndjson`): one JSON line
    /// each, ending in CRLF, in the usual envelope, `{"ok": true, "result": {"image": {"name",
    /// "size", "written"}}}`. The first comes once the file is open (`written` 0), then one at
    /// most every two seconds as it downloads, and a last one when the file is complete. `size`
    /// is the server's Content-Length; kvmd refuses a server that sends none. A failure partway
    /// is a progress line and then `{"ok": false, "result": {"error", "error_msg"}}`, still under
    /// HTTP 200, which is thrown here as the KVM's refusal with its `error_msg`. A failure before
    /// the download starts (a bad URL, the server's own refusal, too little space, a name that is
    /// taken) is an ordinary error reply.
    ///
    /// `remove_incomplete` has the KVM delete what it has written when the download stops
    /// partway. Cancelling the calling task closes the connection, kvmd's next progress line
    /// then fails to go out, and that ends its download, so a stopped download is removed too.
    func msdWriteRemote(url: URL, as image: String, insecure: Bool, progress: TransferProgress? = nil) async throws -> GLKVMMSDWriteImageInfo {
        let address = try writeRemoteURL(url: url, image: image, insecure: insecure)
        let request = transferRequest(address, method: "POST")
        let (bytes, response) = try await transferURLSession.session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw ClientError.decodingFailed }
        guard (200...299).contains(http.statusCode) else {
            var body = Data()
            for try await byte in bytes {
                body.append(byte)
                if body.count >= 64 * 1024 { break }
            }
            try Self.throwIfRefused(body, response)
            throw ClientError.httpError(statusCode: http.statusCode, body: nil)
        }

        var last: GLKVMMSDWriteImageInfo?
        for try await line in bytes.lines {
            switch KVMRemoteWriteReply(line: line) {
            case .progress(let info)?:
                last = info
                progress?(Int64(info.written), Int64(info.size))
            case .failed(let reason)?:
                throw ClientError.httpError(statusCode: http.statusCode, body: reason)
            case nil:
                continue
            }
        }
        // kvmd reports a failure before it ends the stream, so one that ends short was cut off.
        guard let last, last.written >= last.size else {
            throw ClientError.httpError(statusCode: http.statusCode, body: KVMRemoteWriteReply.cutOffMessage)
        }
        return last
    }

    /// The `write_remote` request's address. Its values are encoded in full, `&`, `=`, `+` and
    /// `?` included, as the source URL often has a query of its own.
    func writeRemoteURL(url: URL, image: String, insecure: Bool) throws -> URL {
        let base = try makeURL(path: "api/msd/write_remote")
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw ClientError.invalidURL
        }
        let items: [(String, String)] = [
            ("url", url.absoluteString),
            ("image", image),
            ("insecure", insecure ? "true" : "false"),
            ("remove_incomplete", "true"),
        ]
        components.percentEncodedQuery = items
            .map { name, value in "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: Self.queryValueCharacters) ?? "")" }
            .joined(separator: "&")
        guard let built = components.url else { throw ClientError.invalidURL }
        return built
    }

    /// What goes unencoded in a query value: RFC 3986's unreserved characters.
    private static let queryValueCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// Downloads `image` from the KVM's storage into `folder`, under its own name, or with a
    /// number added when that name is taken there. Returns where it was saved.
    func msdDownload(image: String, into folder: URL, progress: TransferProgress? = nil) async throws -> URL {
        let url = try makeURL(path: "api/msd/read", queryItems: [URLQueryItem(name: "image", value: image)])
        let request = transferRequest(url, method: "GET")
        let session = transferURLSession.session
        let fileName = KVMFileNames.downloadName(for: image)
        return try await runTransfer(direction: .download, progress: progress) { finish in
            session.downloadTask(with: request) { location, response, error in
                // The file at `location` is gone once this returns, so it is moved here.
                if let error {
                    finish(.failure(error))
                    return
                }
                guard let location, let response else {
                    finish(.failure(ClientError.decodingFailed))
                    return
                }
                do {
                    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                        let body = (try? Data(contentsOf: location)) ?? Data()
                        try Self.throwIfRefused(body, response)
                    }
                    let destination = KVMFileNames.unusedURL(for: fileName, in: folder)
                    try FileManager.default.moveItem(at: location, to: destination)
                    finish(.success(destination))
                } catch {
                    finish(.failure(error))
                }
            }
        }
    }

    /// A request for a transfer, signed in as the other requests are.
    private func transferRequest(_ url: URL, method: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let authToken, !authToken.isEmpty {
            request.setValue("auth_token=\(authToken)", forHTTPHeaderField: "Cookie")
        }
        return request
    }

    /// Throws the KVM's refusal, as `request` does: an error status, or `ok: false`.
    static func throwIfRefused(_ data: Data, _ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw ClientError.decodingFailed }
        let refused = !(200...299).contains(http.statusCode)
            || (try? JSONDecoder().decode(GLKVMReplyStatus.self, from: data)).map { !$0.ok } == true
        if refused {
            throw ClientError.httpError(statusCode: http.statusCode, body: errorMessage(in: data) ?? String(data: data, encoding: .utf8))
        }
    }

    enum TransferDirection {
        case upload
        case download
    }

    /// Runs a task made by `makeTask`, reporting its bytes as they move and cancelling it when the
    /// calling task is cancelled. A completion-handler task rather than the async calls, which do
    /// not hand over the task whose byte counts the progress is read from.
    private func runTransfer<Value: Sendable>(
        direction: TransferDirection,
        progress: TransferProgress?,
        makeTask: (@escaping @Sendable (Result<Value, Error>) -> Void) -> URLSessionTask
    ) async throws -> Value {
        let running = RunningTransfer()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, Error>) in
                let task = makeTask { result in
                    running.finish()
                    continuation.resume(with: result)
                }
                if let progress {
                    running.observe(task, direction: direction, report: progress)
                }
                running.start(task)
            }
        } onCancel: {
            running.cancel()
        }
    }
}

/// One transfer's task, its progress observations, and whether it was cancelled before it began.
private final class RunningTransfer: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?
    private var observations: [NSKeyValueObservation] = []
    private var isCancelled = false
    private var lastReport = Date.distantPast

    /// At most this often, plus the last.
    private static let reportInterval: TimeInterval = 0.2

    func start(_ task: URLSessionTask) {
        let cancelled = lock.withLock {
            self.task = task
            return isCancelled
        }
        task.resume()
        // Cancelled before it began: resumed first, so its completion handler still runs.
        if cancelled {
            task.cancel()
        }
    }

    func observe(_ task: URLSessionTask, direction: GLKVMClient.TransferDirection, report: @escaping GLKVMClient.TransferProgress) {
        let send: (URLSessionTask, Bool) -> Void = { [weak self] task, force in
            guard let self else { return }
            let now = Date()
            let due = self.lock.withLock {
                guard force || now.timeIntervalSince(self.lastReport) >= Self.reportInterval else { return false }
                self.lastReport = now
                return true
            }
            guard due else { return }
            switch direction {
            case .upload:
                report(task.countOfBytesSent, max(task.countOfBytesExpectedToSend, 0))
            case .download:
                report(task.countOfBytesReceived, max(task.countOfBytesExpectedToReceive, 0))
            }
        }
        let observation: NSKeyValueObservation
        switch direction {
        case .upload:
            observation = task.observe(\.countOfBytesSent) { task, _ in
                send(task, task.countOfBytesSent == task.countOfBytesExpectedToSend)
            }
        case .download:
            observation = task.observe(\.countOfBytesReceived) { task, _ in
                send(task, task.countOfBytesReceived == task.countOfBytesExpectedToReceive)
            }
        }
        lock.withLock { observations.append(observation) }
    }

    func finish() {
        let finished = lock.withLock {
            let finished = observations
            observations = []
            return finished
        }
        finished.forEach { $0.invalidate() }
    }

    func cancel() {
        let task = lock.withLock {
            isCancelled = true
            return self.task
        }
        task?.cancel()
    }
}

extension GLKVMClient {
    enum AtxPowerAction: String {
        case on
        case off
        case offHard = "off_hard"
        case resetHard = "reset_hard"
    }

    enum AtxButton: String {
        case power
        case powerLong = "power_long"
        case reset
    }

    func getAtxState() async throws -> GLKVMJSONObject {
        let response = try await request(
            method: "GET",
            path: "api/atx",
            responseType: GLKVMResponse<GLKVMJSONObject>.self
        )
        return response.result
    }

    func atxPower(_ action: AtxPowerAction, wait: Bool? = nil) async throws {
        var query: [URLQueryItem] = [URLQueryItem(name: "action", value: action.rawValue)]
        if let wait {
            query.append(URLQueryItem(name: "wait", value: wait ? "true" : "false"))
        }
        _ = try await request(
            method: "POST",
            path: "api/atx/power",
            query: query,
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }

    func atxClick(_ button: AtxButton, wait: Bool? = nil) async throws {
        var query: [URLQueryItem] = [
            URLQueryItem(name: "button", value: button.rawValue),
        ]
        if let wait {
            query.append(URLQueryItem(name: "wait", value: wait ? "true" : "false"))
        }
        _ = try await request(
            method: "POST",
            path: "api/atx/click",
            query: query,
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }
}

/// The Fingerbot (kvmd's `api/fingerbot.py`): a Bluetooth button pusher stuck on the target's power
/// button, reached through a dongle in the KVM.
extension GLKVMClient {
    /// `POST api/fingerbot/click`, as the KVM's web page sends it. Answers once the arm has moved.
    func pressFingerbot(_ press: FingerbotPress) async throws {
        log?.notice(.device, "Pressing the Fingerbot (\(press.milliseconds) ms, \(press.strength.title.lowercased()))")
        _ = try await request(
            method: "POST",
            path: "api/fingerbot/click",
            query: [
                URLQueryItem(name: "press_time", value: String(press.milliseconds)),
                URLQueryItem(name: "angle_enum", value: String(press.strength.rawValue)),
            ],
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }
}

/// Wake-on-LAN (kvmd's `api/wol.py`): the KVM sends the magic packet on its own network, to a
/// machine on a list it keeps for itself and for GL.iNet's web UI.
extension GLKVMClient {
    /// `GET api/wol/list`: the KVM's wake list; empty when it has never had one.
    func getWakeList() async throws -> [WakeMachine] {
        let reply = try await request(
            method: "GET",
            path: "api/wol/list",
            responseType: GLKVMResponse<JSONValue>.self
        )
        return WakeMachine.list(from: reply.result)
    }

    /// `GET api/wol/scan`: the machines answering an ARP scan of the KVM's networks, named by the
    /// KVM (`device-` and the MAC's last four digits). On the long-timeout session: the KVM
    /// answers once every network has been swept.
    func scanForWakeMachines() async throws -> [WakeMachine] {
        let reply = try await request(
            method: "GET",
            path: "api/wol/scan",
            responseType: GLKVMResponse<JSONValue>.self,
            on: printURLSession.session
        )
        return WakeMachine.list(from: reply.result)
    }

    /// `POST api/wol/wake?mac=`: sends the magic packet from every network the KVM is on.
    func wake(mac: String) async throws {
        _ = try await request(
            method: "POST",
            path: "api/wol/wake",
            query: [URLQueryItem(name: "mac", value: mac)],
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<JSONValue>.self
        )
    }

    /// `POST api/wol/add?mac=&ip=&name=`: adds a machine, or replaces the one listed with exactly
    /// this MAC. An empty name has the KVM make one up.
    func addWakeMachine(mac: String, ip: String, name: String) async throws {
        var query = [URLQueryItem(name: "mac", value: mac)]
        if !ip.isEmpty {
            query.append(URLQueryItem(name: "ip", value: ip))
        }
        if !name.isEmpty {
            query.append(URLQueryItem(name: "name", value: name))
        }
        _ = try await request(
            method: "POST",
            path: "api/wol/add",
            query: query,
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<JSONValue>.self
        )
    }

    /// `POST api/wol/remove?mac=`: removes the machine listed with exactly this MAC. The KVM
    /// answers 404 when there is none.
    func removeWakeMachine(mac: String) async throws {
        _ = try await request(
            method: "POST",
            path: "api/wol/remove",
            query: [URLQueryItem(name: "mac", value: mac)],
            body: Data(),
            contentType: "application/x-www-form-urlencoded",
            responseType: GLKVMResponse<JSONValue>.self
        )
    }
}

extension GLKVMClient {
    func resetStreamer() async throws {
        _ = try await request(
            method: "POST",
            path: "api/streamer/reset",
            responseType: GLKVMResponse<GLKVMEmptyResult>.self
        )
    }
}

/// The socket under a HID `WebSocketClient`: a `URLSessionWebSocketTask` in the app, and in tests a
/// stand-in that can hold a frame or leave a ping unanswered.
protocol HIDSocket: AnyObject, Sendable {
    func resume()
    /// Calls `completion` once: when the socket has taken the frame, or with the error that
    /// stopped it.
    func send(_ message: URLSessionWebSocketTask.Message, completion: @escaping @Sendable (Error?) -> Void)
    func receive() async throws -> URLSessionWebSocketTask.Message
    /// Closes the socket with a close frame.
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
    /// Drops the socket without waiting to say goodbye, for one that has stopped working.
    func abort()
}

/// A `URLSessionWebSocketTask` as a `HIDSocket`.
final class URLSessionHIDSocket: HIDSocket, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    init(_ task: URLSessionWebSocketTask) {
        self.task = task
    }

    func resume() {
        task.resume()
    }

    func send(_ message: URLSessionWebSocketTask.Message, completion: @escaping @Sendable (Error?) -> Void) {
        task.send(message) { error in completion(error) }
    }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        try await task.receive()
    }

    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        task.cancel(with: closeCode, reason: reason)
    }

    func abort() {
        task.cancel()
    }
}

extension GLKVMClient {
    /// A HID client for `/api/ws`; `stream` as for `websocketURL(stream:)`.
    func makeWebSocketClient(stream: Bool = true) throws -> WebSocketClient {
        let url = try websocketURL(stream: stream)

        var request = URLRequest(url: url)
        if let authToken, !authToken.isEmpty {
            request.setValue("auth_token=\(authToken)", forHTTPHeaderField: "Cookie")
        }

        return WebSocketClient(
            session: urlSession,
            request: request,
            timing: hidSocketTiming,
            log: log,
            makeSocket: makeHIDSocket
        )
    }

    actor WebSocketClient {
        enum WebSocketError: LocalizedError {
            case notConnected
            case encodingFailed
            case decodingFailed
            /// The socket did not take a frame within its deadline, and has been closed.
            case sendTimedOut

            /// What a failed HID command's log line says.
            var errorDescription: String? {
                switch self {
                case .notConnected: return "the HID socket is not connected"
                case .encodingFailed: return "the frame could not be encoded"
                case .decodingFailed: return "the frame could not be decoded"
                case .sendTimedOut: return "the HID socket did not take the frame in time"
                }
            }
        }

        /// How long the socket may take over each thing before it is taken to be dead.
        struct Timing: Sendable {
            /// Between pings. kvmd answers each one with a pong.
            var pingInterval: Duration
            /// For the socket to take one frame once it is open.
            var sendTimeout: Duration
            /// For the socket to take a frame sent before it is known to be open, which waits for
            /// the handshake first.
            var openTimeout: Duration
            /// For a pong, counted from the oldest ping still waiting for one.
            var pongDeadline: Duration

            /// A frame is a few bytes, and an open socket takes it as soon as it is handed to the
            /// network stack: it waits only when the connection has stopped draining. A second is
            /// far past that and already too late for a keystroke, and every input queued behind
            /// it waits too. The handshake (TCP, TLS, HTTP upgrade) takes 30–80 ms on the LAN and a
            /// few hundred over a Tailscale relay; two seconds leaves room for that. Both keep
            /// quitting inside its 3 s grace: a stuck frame gives way in time for the held-key
            /// release and the video hang-up to go out. kvmd answers a ping at once; six seconds is
            /// three missed intervals, past a Wi-Fi hiccup or a retransmission, and a socket that
            /// silent is reconnected rather than left taking input it never delivers.
            static let standard = Timing(
                pingInterval: .seconds(2),
                sendTimeout: .seconds(1),
                openTimeout: .seconds(2),
                pongDeadline: .seconds(6)
            )
        }

        nonisolated let events: AsyncStream<GLKVMWebSocketEvent>
        private let continuation: AsyncStream<GLKVMWebSocketEvent>.Continuation

        /// Held so the session outlives the client that made this socket.
        private let session: GLKVMURLSession
        private let request: URLRequest
        private let timing: Timing
        private let log: SessionLog?
        /// Nil for a URLSession WebSocket task on `session`.
        private let makeSocket: (@Sendable (URLRequest) -> HIDSocket)?

        private var socket: HIDSocket?
        private var receiveTask: Task<Void, Never>?
        private var pingTask: Task<Void, Never>?
        /// When the last ping went out; cleared by the pong that answers it.
        private var pingSentAt: ContinuousClock.Instant?
        /// When the oldest ping still without a pong went out; nil while every ping is answered.
        private var unansweredPingSince: ContinuousClock.Instant?
        /// True once a frame has been sent successfully; cleared when the socket drops.
        private(set) var isConnected = false
        private(set) var isConnecting = false
        /// True once the device has sent a frame or the socket has taken one: the handshake is done.
        private(set) var isOpen = false

        // Frames go out one at a time, in the order they were sent: see `transmit`.
        private var isSending = false
        /// Sends waiting for the one before them, resumed with false if the socket closes first.
        private var waitingToSend: [CheckedContinuation<Bool, Never>] = []
        private var sendInFlight: PendingSend?

        init(
            session: GLKVMURLSession,
            request: URLRequest,
            timing: Timing = .standard,
            log: SessionLog? = nil,
            makeSocket: (@Sendable (URLRequest) -> HIDSocket)? = nil
        ) {
            self.session = session
            self.request = request
            self.timing = timing
            self.log = log
            self.makeSocket = makeSocket

            var c: AsyncStream<GLKVMWebSocketEvent>.Continuation!
            self.events = AsyncStream { continuation in
                c = continuation
            }
            self.continuation = c
        }

        func connect() {
            guard socket == nil else { return }
            let ws: HIDSocket = makeSocket?(request) ?? URLSessionHIDSocket(session.session.webSocketTask(with: request))
            socket = ws
            isConnecting = true
            ws.resume()

            receiveTask = Task { [weak self] in
                guard let self else { return }
                await self.receiveLoop()
            }

            let interval = timing.pingInterval
            pingTask = Task { [weak self] in
                guard let self else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: interval)
                    if Task.isCancelled { break }
                    let check = await self.pingCheck()
                    if check == .notYetOpen {
                        // Nothing to ping yet; URLSession gives up on a handshake that never
                        // completes by itself.
                        continue
                    }
                    guard check == .due else { break }
                    do {
                        try await self.sendPing()
                    } catch {
                        // A failed ping is how a dropped socket is noticed.
                        await self.markDisconnected()
                        break
                    }
                }
            }
        }

        func disconnect() {
            close(abort: false)
        }

        /// Waits until the handshake is done (kvmd sends its state as soon as the socket opens),
        /// for at most `timeout`. False when the socket closes first, is not connecting at all, or
        /// the time runs out.
        func waitUntilOpen(timeout: Duration) async -> Bool {
            let deadline = ContinuousClock.now + timeout
            while true {
                guard socket != nil else { return false }
                if isOpen { return true }
                guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }

        /// Clears the keyboard report and releases every mouse button on the device, so a key or
        /// button that was down when the socket goes away does not stay down on the target.
        func releaseAllHIDInputs() async throws {
            try await sendBinary(Data([0x01, 0x00]))
            try await sendHidMouseButton(button: "left", state: false)
            try await sendHidMouseButton(button: "right", state: false)
            try await sendHidMouseButton(button: "middle", state: false)
        }

        /// A client is single-use: once its socket drops, the event stream ends so the owner
        /// notices (the ping loop is how a silently dead socket is caught), and the owner opens a
        /// fresh client rather than reconnecting this one.
        private func markDisconnected() {
            close(abort: true)
        }

        /// Returns without waiting for anything: a frame the socket is still holding, and every
        /// frame waiting behind it, fail at once instead of whenever (or if ever) it lets go.
        private func close(abort: Bool) {
            receiveTask?.cancel()
            receiveTask = nil
            pingTask?.cancel()
            pingTask = nil
            if abort {
                socket?.abort()
            } else {
                socket?.cancel(with: .goingAway, reason: nil)
            }
            socket = nil
            isConnected = false
            isConnecting = false
            sendInFlight?.end(.closed)
            sendInFlight = nil
            let waiting = waitingToSend
            waitingToSend.removeAll()
            waiting.forEach { $0.resume(returning: false) }
            continuation.finish()
        }

        private enum PingCheck {
            case due
            case notYetOpen
            /// No pong within the deadline; the socket has been closed.
            case silent
        }

        /// Whether to ping now. The deadline is checked once per ping interval, so a socket that
        /// stops answering is closed between `pongDeadline` and one interval after it.
        private func pingCheck() -> PingCheck {
            guard socket != nil else { return .silent }
            guard isOpen else { return .notYetOpen }
            if let since = unansweredPingSince {
                let silence = ContinuousClock.now - since
                if silence >= timing.pongDeadline {
                    log?.warning(.hid, "No pong from the device for \(Self.milliseconds(silence)) ms; closing the HID socket")
                    markDisconnected()
                    return .silent
                }
            }
            return .due
        }

        private func sendPing() async throws {
            let now = ContinuousClock.now
            pingSentAt = now
            if unansweredPingSince == nil {
                unansweredPingSince = now
            }
            try await send(eventType: "ping")
        }

        /// Attaches the measured round trip to a pong; other events pass through untouched.
        private func timed(_ event: GLKVMWebSocketEvent) -> GLKVMWebSocketEvent {
            guard event.eventType == "pong" else { return event }
            unansweredPingSince = nil
            guard let sentAt = pingSentAt else { return event }
            pingSentAt = nil
            var timedEvent = event
            timedEvent.roundTripMs = Self.milliseconds(ContinuousClock.now - sentAt)
            return timedEvent
        }

        private static func milliseconds(_ duration: Duration) -> Int {
            Int((duration / .milliseconds(1)).rounded())
        }

        func send(eventType: String, event: JSONValue = .object([:])) async throws {
            let payload = GLKVMWebSocketSend(eventType: eventType, event: event)
            let encoder = JSONEncoder()
            let data: Data
            do {
                data = try encoder.encode(payload)
            } catch {
                throw WebSocketError.encodingFailed
            }

            let text = String(decoding: data, as: UTF8.self)
            try await transmit(.string(text), describing: eventType)
        }

        private func sendBinary(_ data: Data) async throws {
            try await transmit(.data(data), describing: "HID report")
        }

        /// Puts one frame on the socket, after every frame sent before it. Every send goes through
        /// here, pings and input alike, so the socket is never asked to take two frames at once
        /// and they reach the device in the order they were sent. (The ping loop used to send on
        /// its own, overlapping whatever input was going out.)
        ///
        /// Each frame has a deadline. A socket that has not taken a frame by then has stopped
        /// draining: it is closed, the event stream ends so the owner reconnects, and the frames
        /// queued behind it fail at once instead of waiting on a socket that is gone.
        private func transmit(_ message: URLSessionWebSocketTask.Message, describing what: String) async throws {
            guard socket != nil else { throw WebSocketError.notConnected }
            if isSending {
                let isOurTurn = await withCheckedContinuation { waitingToSend.append($0) }
                guard isOurTurn else { throw WebSocketError.notConnected }
            } else {
                isSending = true
            }
            defer { passTheTurn() }

            guard let socket else { throw WebSocketError.notConnected }
            let deadline = isOpen ? timing.sendTimeout : timing.openTimeout
            let outcome: PendingSend.Outcome = await withCheckedContinuation { continuation in
                let pending = PendingSend(continuation)
                sendInFlight = pending
                socket.send(message) { error in
                    pending.end(error.map { PendingSend.Outcome.failed($0) } ?? .sent)
                }
                pending.startDeadline(deadline)
            }
            sendInFlight = nil

            switch outcome {
            case .sent:
                // The socket may have been dropped while the frame was in flight.
                guard self.socket === socket else { return }
                isOpen = true
                isConnecting = false
                isConnected = true
            case .failed(let error):
                throw error
            case .timedOut:
                if self.socket === socket {
                    log?.warning(
                        .hid,
                        "HID socket did not take a \(what) frame within \(Self.milliseconds(deadline)) ms; closing it"
                    )
                    markDisconnected()
                }
                throw WebSocketError.sendTimedOut
            case .closed:
                throw WebSocketError.notConnected
            }
        }

        private func passTheTurn() {
            if waitingToSend.isEmpty {
                isSending = false
            } else {
                waitingToSend.removeFirst().resume(returning: true)
            }
        }

        func sendHidKey(key: String, state: Bool, finish: Bool = false) async throws {
            var payload = Data()
            payload.reserveCapacity(2 + key.utf8.count)
            payload.append(0x01)
            payload.append(state ? 0x01 : 0x00)
            payload.append(contentsOf: key.utf8)
            try await sendBinary(payload)

            if finish {
                let finishPayload = Data([0x01, 0x00])
                try await sendBinary(finishPayload)
            }
        }

        func sendHidMouseButton(button: String, state: Bool) async throws {
            var payload = Data()
            payload.reserveCapacity(2 + button.utf8.count)
            payload.append(0x02)
            payload.append(state ? 0x01 : 0x00)
            payload.append(contentsOf: button.utf8)
            try await sendBinary(payload)
        }

        func sendHidMouseMove(toX: Int, toY: Int) async throws {
            let sx = Int16(clamping: toX)
            let sy = Int16(clamping: toY)
            let ux = UInt16(bitPattern: sx)
            let uy = UInt16(bitPattern: sy)
            let payload = Data([
                0x03,
                UInt8((ux >> 8) & 0xFF),
                UInt8(ux & 0xFF),
                UInt8((uy >> 8) & 0xFF),
                UInt8(uy & 0xFF),
            ])
            try await sendBinary(payload)
        }

        func sendHidMouseRelative(deltaX: Int, deltaY: Int, squash: Bool = false) async throws {
            let dx = UInt8(bitPattern: Int8(clamping: deltaX))
            let dy = UInt8(bitPattern: Int8(clamping: deltaY))
            let payload = Data([
                0x04,
                squash ? 0x01 : 0x00,
                dx,
                dy,
            ])
            try await sendBinary(payload)
        }

        func sendHidMouseWheel(deltaX: Int, deltaY: Int, squash: Bool = false) async throws {
            let dx = UInt8(bitPattern: Int8(clamping: deltaX))
            let dy = UInt8(bitPattern: Int8(clamping: deltaY))
            let payload = Data([
                0x05,
                squash ? 0x01 : 0x00,
                dx,
                dy,
            ])
            try await sendBinary(payload)
        }

        private func receiveLoop() async {
            let decoder = JSONDecoder()
            while !Task.isCancelled {
                guard let socket else { break }
                do {
                    let msg = try await socket.receive()
                    // kvmd sends its state as soon as the socket opens.
                    isOpen = true
                    switch msg {
                    case .string(let text):
                        guard let data = text.data(using: .utf8) else { continue }
                        if let event = try? decoder.decode(GLKVMWebSocketEvent.self, from: data) {
                            continuation.yield(timed(event))
                        }
                    case .data(let data):
                        if let event = try? decoder.decode(GLKVMWebSocketEvent.self, from: data) {
                            continuation.yield(timed(event))
                        }
                    @unknown default:
                        break
                    }
                } catch {
                    markDisconnected()
                    break
                }
            }
        }

        /// One frame's wait for the socket, ended once by whichever comes first: the socket
        /// taking the frame (or failing it), the deadline, or the socket being closed. The
        /// socket's completion arrives on a URLSession queue, hence the lock.
        private final class PendingSend: @unchecked Sendable {
            enum Outcome: Sendable {
                case sent
                case failed(Error)
                case timedOut
                case closed
            }

            private let lock = NSLock()
            private var continuation: CheckedContinuation<Outcome, Never>?
            private var deadline: Task<Void, Never>?

            init(_ continuation: CheckedContinuation<Outcome, Never>) {
                self.continuation = continuation
            }

            func startDeadline(_ duration: Duration) {
                let timer = Task { [weak self] in
                    try? await Task.sleep(for: duration)
                    guard !Task.isCancelled else { return }
                    self?.end(.timedOut)
                }
                let hasEnded = lock.withLock { () -> Bool in
                    guard continuation != nil else { return true }
                    deadline = timer
                    return false
                }
                if hasEnded {
                    timer.cancel()
                }
            }

            func end(_ outcome: Outcome) {
                let (continuation, deadline) = lock.withLock {
                    () -> (CheckedContinuation<Outcome, Never>?, Task<Void, Never>?) in
                    defer {
                        self.continuation = nil
                        self.deadline = nil
                    }
                    return (self.continuation, self.deadline)
                }
                deadline?.cancel()
                continuation?.resume(returning: outcome)
            }
        }
    }
}
