import Foundation
import SwiftUI

/// State for `WebUISettingsPanel` that must outlive the view.
///
/// Ticket 03: the settings panel is now conditionally mounted (it is unmounted while closed, so
/// its Picker-heavy body is never evaluated and it costs no layout pass). Everything the panel
/// used to keep in `@State` — loaded device config, keymaps, streamer state, section expansion,
/// in-progress drafts, error history — lives here instead, owned by `ContentView` as a
/// `@StateObject`, so closing and reopening the panel shows the previously loaded content
/// instead of starting from scratch.
///
/// This is storage only: the load/apply logic lives in `WebUISettingsActions` (ticket 05) and the
/// streamer fields' `@FocusState` stays in the view that owns them (it cannot live in an
/// `ObservableObject`), mirrored here as `focusedStreamerField`.
@MainActor
final class WebUISettingsPanelModel: ObservableObject {
    struct ErrorEntry: Identifiable, Hashable {
        let id = UUID()
        let date: Date
        let message: String
    }

    /// One of the custom-quality streamer text fields.
    enum StreamerField: Hashable {
        case fps
        case quality
        case bitrate
        case gop
        case resolution
    }

    /// Tag of the "Custom" entry in the video quality picker (i.e. "use the streamer fields").
    nonisolated static let videoQualityCustomTag: Int = -1
    /// Tag of the "Lossless" preset: its `stream_quality` value, 4.
    nonisolated static let videoQualityLosslessTag: Int = QualityPreset.lossless.rawValue

    // Loaded remote state.
    @Published var config: GLKVMSystemConfig?
    @Published var keymaps: GLKVMHidKeymapsState?
    @Published var streamerState: GLKVMStreamerState?
    @Published var isCheckingFirmware = false
    // System and network, each nil until read (or when the KVM doesn't answer for it).
    @Published var systemTime: GLKVMSystemTime?
    @Published var timezones: [String] = []
    @Published var hostname: String?
    @Published var networkConfig: GLKVMNetworkConfig?
    /// Why the Ethernet settings weren't read, from the KVM's refusal: "Ethernet service not
    /// found" on a KVM using Wi-Fi.
    @Published var networkConfigUnavailable: String?
    /// Nil on a model without Wi-Fi.
    @Published var wifi: GLKVMWiFiStatus?
    /// The networks the last scan found; empty until the operator scans.
    @Published var wifiNetworks: [GLKVMWiFiNetwork] = []
    @Published var hasScannedWiFi = false
    @Published var savedWiFiNetworks: [String] = []
    @Published var isScanningWiFi = false
    /// A join, forget or on/off is under way.
    @Published var isChangingWiFi = false
    /// What a join is doing, while it runs.
    @Published var wifiProgress: String?
    /// The last Wi-Fi scan, change or reply that failed, in words.
    @Published var wifiError: String?
    /// The network a join went to when the window lost the KVM and couldn't read its new
    /// address: Search for KVM is offered.
    @Published var wifiLostOnJoin: String?
    @Published var isApplyingNetwork = false
    @Published var isResettingKVM = false
    /// The window moves its saved device to `address` after a static-address change: held to
    /// the device's pin, and connected to there when `connect` is true (the session was on the
    /// old address).
    var moveToAddress: ((DeviceAddress, _ connect: Bool) -> Void)?
    /// The window after a factory reset: disconnect, and forget the device's sign-in and pin.
    var kvmWasReset: (() -> Void)?

    /// `networkConfigUnavailable` for a KVM that refused its Ethernet settings because it isn't
    /// using Ethernet.
    nonisolated static let ethernetNotInUse = "Not in use"

    /// The KVM said it isn't using Ethernet, so Wi-Fi is its only way in.
    var isEthernetUnused: Bool {
        networkConfig == nil && networkConfigUnavailable == Self.ethernetNotInUse
    }

    /// Clears what the Wi-Fi rows found and said, for a fresh load.
    func resetWiFiSetup() {
        wifiNetworks = []
        hasScannedWiFi = false
        savedWiFiNetworks = []
        wifiError = nil
        wifiLostOnJoin = nil
    }

    /// Where a firmware update started from this panel has got to.
    @Published var firmwareUpdate: FirmwareUpdatePhase = .idle
    /// The update itself. Held here, not by the panel's view, so it carries on while the panel is
    /// closed.
    var firmwareUpdateTask: Task<Void, Never>?
    /// The window's Reconnect button, set by the window: once the KVM is back from its restart,
    /// the update reconnects the session the way that button does, signing in again with a saved
    /// password or asking for one.
    var reconnectSession: (() -> Void)?
    /// The window's Search for KVM, offered when the KVM has not answered for the time its own
    /// upgrading page allows: it may have come back at another address.
    var searchForKVM: ((KVMDeviceManager.MovedDeviceSearchOptions) -> Void)?
    /// What each search choice covers, for the Search for KVM panel.
    var searchChoices: (() -> KVMDeviceManager.MovedDeviceSearchChoices?)?

    // In-flight indicators.
    @Published var isLoading = false
    @Published var isApplying = false
    @Published var isApplyingStreamer = false
    @Published var isApplyingEdid = false
    @Published var isApplyingJiggler = false

    // Errors.
    @Published var errorMessage: String?
    @Published var errorHistory: [ErrorEntry] = []
    @Published var showingErrorHistory: Bool = false

    // Section expansion.
    @Published var isVideoExpanded = true
    @Published var isRemoteExpanded = true
    @Published var isKeyboardExpanded = true
    @Published var isSystemExpanded = false
    @Published var isNetworkExpanded = false
    @Published var isAdvancedExpanded = false

    // EDID.
    @Published var currentEdid: String = ""
    @Published var selectedEdidOption: String = "CUSTOMIZE"
    @Published var customEdidDraft: String = ""
    @Published var isProgrammaticEdidSelectionUpdate: Bool = false
    /// The device's EDID when it is one of Overlook's own that fits neither Fit this Mac entry on
    /// this screen in this mode: the picker shows it as a disabled "Fitted for another screen" row.
    @Published var fittedElsewhere: FittedEDID?

    // Video quality.
    @Published var selectedVideoQualityPreset: Int = 1

    /// Mirror of the streamer fields' `@FocusState` (which cannot live in an `ObservableObject`).
    /// Deliberately *not* `@Published`: it exists so the apply/sync logic can skip clobbering a
    /// field the user is editing, and publishing it would invalidate the panel on every focus
    /// change on top of the invalidation SwiftUI already does for `@FocusState`.
    var focusedStreamerField: StreamerField?

    // Debounced apply tasks. Deliberately not cancelled when the panel closes: an apply that is
    // already scheduled should still reach the device.
    var applyTask: Task<Void, Never>?
    var applyStreamerTask: Task<Void, Never>?

    /// Config keys changed since the last write, with their new values; the next write sends
    /// these and nothing else.
    var pendingConfigChanges: GLKVMJSONObject = [:]
    /// Config writes started and not yet finished. `isApplying` stays on until the last is done.
    var configWritesInFlight = 0

    // Streamer drafts.
    @Published var isProgrammaticStreamerDraftUpdate: Bool = false
    @Published var streamerDesiredFps: Int = 30
    @Published var streamerQuality: Int = 80
    @Published var streamerH264Bitrate: Int = 2000
    @Published var streamerH264Gop: Int = 30
    @Published var streamerZeroDelay: Bool = false
    @Published var streamerResolution: String = ""

    @Published var streamerDesiredFpsText: String = ""
    @Published var streamerQualityText: String = ""
    @Published var streamerH264BitrateText: String = ""
    @Published var streamerH264GopText: String = ""
}

/// The steps of a firmware update: the KVM downloads the release from GL.iNet, checks and
/// installs it, and restarts; then the session reconnects.
enum FirmwareUpdatePhase: Equatable {
    case idle
    /// `fraction` is nil until the KVM reports the download's size.
    case downloading(fraction: Double?)
    case installing
    /// The KVM is installing and restarting, since `startedAt`.
    case restarting(startedAt: Date)
    case reconnecting
    case finished(String)
    case failed(String)

    /// Between the operator's Update and the end of the reconnect.
    var isBusy: Bool {
        switch self {
        case .downloading, .installing, .restarting, .reconnecting: return true
        case .idle, .finished, .failed: return false
        }
    }
}
