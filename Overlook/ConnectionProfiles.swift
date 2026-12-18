import Combine
import Foundation
import SwiftUI

// MARK: - What a profile holds

/// The EDID a connection profile keeps on the KVM.
enum ProfileEDID: Equatable, Codable, Sendable {
    /// Fit this Mac's entry in pixel mode (one target pixel per screen pixel) at a fixed refresh:
    /// the largest size with the entry's shape the KVM captures at that rate. On a 13-inch Air
    /// full screen at 50 Hz that is the whole 2560×1664 panel.
    case fitThisMac(FitThisMacTarget, refreshHz: Int)
    /// A catalog preset (which carries `MonitorIdentity`, as every preset does).
    case preset(id: String)

    var label: String {
        switch self {
        case let .fitThisMac(target, refreshHz):
            return "Fit this Mac › \(target.label), \(refreshHz) Hz"
        case let .preset(id):
            return EDIDCatalog.options.first { $0.id == id }?.label ?? id
        }
    }

    /// The hex to send, or nil when this Mac has no size for it yet (the screen is not known).
    func hex(areas: FitThisMacAreas?) -> String? {
        switch self {
        case let .fitThisMac(target, refreshHz):
            guard let areas else { return nil }
            let area = areas.measuredArea(target, mode: .pixelsSharp)
            guard let fit = FitThisMac.fit(width: area.width, height: area.height, refreshHz: refreshHz) else { return nil }
            return try? EDIDGenerator.make(width: fit.width, height: fit.height, refreshHz: fit.refreshHz).hex
        case let .preset(id):
            return EDIDCatalog.resolvedEdid(forID: id)
        }
    }
}

extension FitThisMacTarget: Codable {}

/// What Overlook keeps the KVM set to while connected over one kind of network. Each part left
/// nil is not touched.
struct ConnectionProfile: Equatable, Codable, Sendable {
    var edid: ProfileEDID?
    var quality: Int?
    var zeroDelay: Bool?

    var qualityPreset: QualityPreset? { quality.flatMap(QualityPreset.init(rawValue:)) }

    /// Over the LAN: every screen pixel, 50 Hz, the most bitrate, the least delay.
    static let lanDefault = ConnectionProfile(
        edid: .fitThisMac(.fullScreen, refreshHz: 50),
        quality: QualityPreset.lossless.rawValue,
        zeroDelay: true
    )

    /// Over Tailscale: 1920×1080 at 60 Hz and Medium (2 Mbit/s).
    static let tailscaleDefault = ConnectionProfile(
        edid: .preset(id: "E1920x1080"),
        quality: QualityPreset.medium.rawValue,
        zeroDelay: nil
    )

    static func defaultProfile(for tag: AddressTag) -> ConnectionProfile {
        switch tag {
        case .lan: return lanDefault
        case .tailscale: return tailscaleDefault
        }
    }
}

// MARK: - Deciding what to change

/// What one connect has to change on the KVM so it matches the profile. Pure, so the rules can
/// be tested without a device.
struct ConnectionProfilePlan: Equatable {
    /// The EDID hex to send, when the KVM's differs.
    var edidHex: String?
    /// The quality preset to apply, when the KVM's H.264 bitrate is not the preset's.
    var quality: QualityPreset?
    /// The zero-delay setting to send, when the KVM's differs.
    var zeroDelay: Bool?

    var isEmpty: Bool { edidHex == nil && quality == nil && zeroDelay == nil }

    /// - Parameters:
    ///   - desiredEdidHex: the profile's EDID as hex (nil when it has none, or no size yet).
    ///   - currentEdidHex: the KVM's EDID as read (nil when it could not be read: not changed then).
    ///   - currentBitrate, currentZeroDelay: the streamer's params as read (nil: not changed).
    static func make(
        profile: ConnectionProfile,
        desiredEdidHex: String?,
        currentEdidHex: String?,
        currentBitrate: Int?,
        currentZeroDelay: Bool?
    ) -> ConnectionProfilePlan {
        var plan = ConnectionProfilePlan()
        if let desiredEdidHex, let currentEdidHex, normalized(desiredEdidHex) != normalized(currentEdidHex) {
            plan.edidHex = desiredEdidHex
        }
        if let preset = profile.qualityPreset, let currentBitrate, currentBitrate != preset.h264Bitrate {
            plan.quality = preset
        }
        if let wanted = profile.zeroDelay, let currentZeroDelay, wanted != currentZeroDelay {
            plan.zeroDelay = wanted
        }
        return plan
    }

    static func normalized(_ hex: String) -> String {
        hex.components(separatedBy: .whitespacesAndNewlines).joined().lowercased()
    }
}

// MARK: - Stored preferences

/// Settings › Display › Connection profiles: on by default, one profile for LAN addresses and
/// one for Tailscale ones (`AddressTag`). An address with no tag (a public name, a bare MagicDNS
/// short name) gets none. Stored on this Mac, for every KVM.
@MainActor
final class ConnectionProfilePreferences: ObservableObject {
    enum Keys {
        static let enabled = "overlook.connectionProfiles.enabled"
        static func profile(_ tag: AddressTag) -> String { "overlook.connectionProfiles.\(tag.rawValue)" }
    }

    @Published var enabled: Bool {
        didSet { defaults.set(enabled, forKey: Keys.enabled) }
    }

    @Published private(set) var profiles: [AddressTag: ConnectionProfile]

    static let shared = ConnectionProfilePreferences(defaults: AppEnvironment.defaults)

    let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        enabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        var loaded: [AddressTag: ConnectionProfile] = [:]
        for tag in AddressTag.allCases {
            let stored = defaults.data(forKey: Keys.profile(tag)).flatMap { try? JSONDecoder().decode(ConnectionProfile.self, from: $0) }
            loaded[tag] = stored ?? ConnectionProfile.defaultProfile(for: tag)
        }
        profiles = loaded
    }

    func profile(for tag: AddressTag) -> ConnectionProfile {
        profiles[tag] ?? ConnectionProfile.defaultProfile(for: tag)
    }

    func setProfile(_ profile: ConnectionProfile, for tag: AddressTag) {
        profiles[tag] = profile
        if let data = try? JSONEncoder().encode(profile) {
            defaults.set(data, forKey: Keys.profile(tag))
        }
    }

    /// The profile for a connect through `address`, or nil when profiles are off or the address
    /// is on neither network.
    func activeProfile(for address: DeviceAddress) -> (tag: AddressTag, profile: ConnectionProfile)? {
        guard enabled, let tag = address.tag else { return nil }
        return (tag, profile(for: tag))
    }
}

// MARK: - Applying on connect

extension WebUISettingsActions {
    /// Brings the KVM in line with `profile` after a connect through a `tag` address: reads its
    /// EDID and streamer params and changes only what differs, so a setting changed elsewhere
    /// (the phone app, the web UI, another Mac) is put back, and a KVM already set as the profile
    /// asks is left alone (no screen blink on the target). Each step is logged.
    func applyConnectionProfile(_ profile: ConnectionProfile, tag: AddressTag) async {
        guard let client = connection.glkvmClient else { return }
        let log = webRTCManager.log

        fitThisMac?.recompute()
        let desiredEdid = profile.edid?.hex(areas: fitThisMac?.areas)
        if profile.edid != nil, desiredEdid == nil {
            log.warning(.device, "\(tag.rawValue) profile: no size on this screen for \(profile.edid?.label ?? "its EDID"); EDID left as it is")
        }
        let currentEdid = profile.edid == nil ? nil : try? await client.getEDID()
        let streamer = (profile.quality == nil && profile.zeroDelay == nil) ? nil : try? await client.getStreamerState()
        if let streamer { model.streamerState = streamer }

        let plan = ConnectionProfilePlan.make(
            profile: profile,
            desiredEdidHex: desiredEdid,
            currentEdidHex: currentEdid,
            currentBitrate: streamer?.params?.h264Bitrate,
            currentZeroDelay: streamer?.params?.zeroDelay
        )
        guard !plan.isEmpty else {
            log.info(.device, "\(tag.rawValue) profile: the KVM already matches")
            return
        }

        if let hex = plan.edidHex {
            log.notice(.device, "\(tag.rawValue) profile: EDID → \(profile.edid?.label ?? "?")")
            await applyEdid(hex)
        }
        if let preset = plan.quality {
            log.notice(.device, "\(tag.rawValue) profile: quality → \(preset.label)")
            await applyVideoQualityPreset(preset.rawValue)
        }
        if let zeroDelay = plan.zeroDelay {
            log.notice(.device, "\(tag.rawValue) profile: zero delay → \(zeroDelay ? "on" : "off")")
            do {
                try await client.setStreamerParams(["zero_delay": zeroDelay ? "true" : "false"])
                let state = try? await client.getStreamerState()
                model.streamerState = state
                syncStreamerDraft(from: state)
            } catch {
                log.error(.device, "\(tag.rawValue) profile: zero delay change failed: \(error)")
            }
        }
    }
}

// MARK: - Settings


/// Settings › Display: the switch, and a row of pickers for each network.
struct ConnectionProfilesSettingsSection: View {
    @ObservedObject var preferences: ConnectionProfilePreferences

    var body: some View {
        Section {
            Toggle("Apply connection profiles when connecting", isOn: $preferences.enabled)
                .help("After each connect, Overlook reads the KVM's EDID and stream settings and changes whatever differs from the profile for the network you connected over. A setting changed from the phone app or the web UI is put back the next time Overlook connects.")
            if preferences.enabled {
                ForEach(AddressTag.allCases, id: \.self) { tag in
                    ProfileRows(tag: tag, preferences: preferences)
                }
            }
        } header: {
            Text("Connection profiles")
        } footer: {
            SettingsCaption("LAN means a 10.x, 172.16–31.x or 192.168.x address; Tailscale a 100.64–127.x address or a .ts.net name. Other addresses get no profile. Changing the EDID blinks the target's screen, so it is only sent when the KVM's differs.")
        }
    }
}

private struct ProfileRows: View {
    let tag: AddressTag
    @ObservedObject var preferences: ConnectionProfilePreferences

    private var profile: ConnectionProfile { preferences.profile(for: tag) }

    private func update(_ change: (inout ConnectionProfile) -> Void) {
        var copy = profile
        change(&copy)
        preferences.setProfile(copy, for: tag)
    }

    var body: some View {
        Picker("\(tag.rawValue) EDID", selection: Binding(
            get: { ProfileEDIDChoice.tag(for: profile.edid) },
            set: { value in update { $0.edid = ProfileEDIDChoice.edid(for: value) } }
        )) {
            ForEach(ProfileEDIDChoice.all, id: \.tag) { choice in
                Text(choice.label).tag(choice.tag)
            }
        }
        Picker("\(tag.rawValue) quality", selection: Binding(
            get: { profile.quality ?? -1 },
            set: { value in update { $0.quality = value < 0 ? nil : value } }
        )) {
            Text("Don't change").tag(-1)
            ForEach(QualityPreset.allCases, id: \.rawValue) { preset in
                Text("\(preset.label) (\(preset.h264Bitrate) kbit/s)").tag(preset.rawValue)
            }
        }
        Picker("\(tag.rawValue) zero delay", selection: Binding(
            get: { profile.zeroDelay.map { $0 ? 1 : 0 } ?? -1 },
            set: { value in update { $0.zeroDelay = value < 0 ? nil : value == 1 } }
        )) {
            Text("Don't change").tag(-1)
            Text("On").tag(1)
            Text("Off").tag(0)
        }
    }
}

/// The EDID picker's rows: don't change, Fit this Mac entries at each rate, then the presets.
struct ProfileEDIDChoice {
    let tag: String
    let label: String
    let edid: ProfileEDID?

    static let none = "none"

    static var all: [ProfileEDIDChoice] {
        var rows = [ProfileEDIDChoice(tag: none, label: "Don't change", edid: nil)]
        for target in FitThisMacTarget.allCases {
            for rate in FitThisMac.refreshRates {
                let edid = ProfileEDID.fitThisMac(target, refreshHz: rate)
                rows.append(ProfileEDIDChoice(tag: tag(for: edid), label: edid.label, edid: edid))
            }
        }
        for option in EDIDCatalog.options where option.edid != nil {
            let edid = ProfileEDID.preset(id: option.id)
            rows.append(ProfileEDIDChoice(tag: tag(for: edid), label: option.label, edid: edid))
        }
        return rows
    }

    static func tag(for edid: ProfileEDID?) -> String {
        switch edid {
        case nil: return none
        case let .fitThisMac(target, rate)?: return "fit:\(target.rawValue):\(rate)"
        case let .preset(id)?: return "preset:\(id)"
        }
    }

    static func edid(for tag: String) -> ProfileEDID? {
        all.first { $0.tag == tag }?.edid
    }
}
