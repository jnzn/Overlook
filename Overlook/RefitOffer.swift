import AppKit
import SwiftUI

// MARK: - When to offer

/// "Fitted for another screen": the KVM keeps the EDID last applied to it, so after switching
/// Macs it is still sized for the other one. After a connect the window reads the device's EDID
/// and, when it is one of Overlook's own sized for another screen, offers to refit it for this
/// one. It is an offer rather than a refit because the KVM takes two viewers at once, and the
/// other one may be on the Mac the EDID was made for.
struct RefitOffer: Equatable {
    static let title = "Fitted for another screen"
    static let systemImage = "aspectratio"
    static let refitTitle = "Refit for this Mac"
    static let notNowTitle = "Not now"

    let deviceName: String
    /// The EDID on the device now.
    let current: FittedEDID
    /// The entry Refit for this Mac applies.
    let target: FitThisMacTarget
    /// That entry's size and refresh on this Mac, in the current mode.
    let fit: FitThisMac.Fit

    /// "Test KVM is set to 1504×976. This Mac's full screen fits 1728×1072 · 60 Hz." The size and
    /// refresh are held together with no-break spaces, so a wrapped line does not split them.
    var message: String {
        let detail = fit.detail.replacingOccurrences(of: " ", with: "\u{00A0}")
        return "\(deviceName) is set to \(current.width)×\(current.height). "
            + "This Mac's \(target.label.lowercased()) fits \(detail)."
    }

    /// The offer for a device whose EDID is `edidHex`, or nil when there is none to make:
    /// - the EDID is not one of Overlook's (a GL.iNet preset, a Custom one, none read);
    /// - it is this Mac's Full screen or Maximized window entry in the current mode;
    /// - this Mac has no size for the entry (the screen is not known yet, or too small).
    ///
    /// The entry offered is `remembered`, the one last chosen for this KVM on this Mac, or else
    /// the one the device's EDID is closest to (`closestTarget`).
    static func make(
        edidHex: String,
        deviceName: String,
        fullScreen: FitThisMac.Fit?,
        maximized: FitThisMac.Fit?,
        remembered: FitThisMacTarget?
    ) -> RefitOffer? {
        guard let current = FittedEDID(hex: edidHex) else { return nil }
        if let fullScreen, current.matches(fullScreen) { return nil }
        if let maximized, current.matches(maximized) { return nil }
        let target = remembered ?? closestTarget(to: current, fullScreen: fullScreen, maximized: maximized)
        guard let fit = target == .fullScreen ? fullScreen : maximized else { return nil }
        return RefitOffer(deviceName: deviceName, current: current, target: target, fit: fit)
    }

    /// The entry whose shape the device's EDID is closest to: a full-screen fit made on another
    /// Mac has about the shape of this Mac's full screen, and a maximized-window fit is wider
    /// for its height. Compared by aspect ratio, since the sizes differ from Mac to Mac. Full
    /// screen on a tie, or when neither entry has a size.
    static func closestTarget(to current: FittedEDID, fullScreen: FitThisMac.Fit?, maximized: FitThisMac.Fit?) -> FitThisMacTarget {
        func distance(_ fit: FitThisMac.Fit?) -> Double? {
            guard let fit, fit.height > 0, current.height > 0 else { return nil }
            let currentAspect = Double(current.width) / Double(current.height)
            let fitAspect = Double(fit.width) / Double(fit.height)
            return abs(log(currentAspect / fitAspect))
        }
        switch (distance(fullScreen), distance(maximized)) {
        case let (toFullScreen?, toMaximized?):
            return toMaximized < toFullScreen ? .maximized : .fullScreen
        case (nil, _?):
            return .maximized
        default:
            return .fullScreen
        }
    }
}

// MARK: - One window's offer

/// The refit offer for one console window: looked at once per connect of the window's session
/// (`ConsoleSession.connectCount`), shown until answered, and gone when the session disconnects.
///
/// Not now just hides it: the next connect looks again, and nothing about it is stored. The
/// stream's own reconnects (a stall, the network coming back) are not connects, so an offer
/// answered once stays answered for the rest of the connection.
@MainActor
final class RefitOfferModel: ObservableObject {
    @Published private(set) var offer: RefitOffer?
    /// While Refit for this Mac is applying the EDID.
    @Published private(set) var isRefitting = false

    /// The last connect looked at; each is looked at once.
    private(set) var checkedConnect = 0
    /// The connect whose EDID is being read or was read; nil once the session disconnected.
    private var liveConnect: Int?

    /// Reads the device's EDID after connect number `connect` and makes the offer, if any.
    /// Does nothing for a connect already looked at, or while the window's screen is not known
    /// yet; the window calls again once it is.
    func check(connect: Int, device: KVMDevice, client: GLKVMClient, fitThisMac: FitThisMacModel) async {
        guard connect > checkedConnect else { return }
        fitThisMac.recompute()
        guard fitThisMac.areas != nil else { return }
        checkedConnect = connect
        liveConnect = connect
        offer = nil

        guard let hex = try? await client.getEDID() else { return }
        // Disconnected, or connected again, while the EDID was being read.
        guard liveConnect == connect, checkedConnect == connect else { return }
        offer = RefitOffer.make(
            edidHex: hex,
            deviceName: device.displayName,
            fullScreen: fitThisMac.fit(.fullScreen),
            maximized: fitThisMac.fit(.maximized),
            remembered: device.isSaved ? fitThisMac.lastEntry(forDeviceID: device.id) : nil
        )
    }

    /// Not now, and the close button: hidden until the next connect.
    func notNow() {
        guard !isRefitting else { return }
        offer = nil
    }

    /// Refit for this Mac: applies the offered entry through the EDID menu's own path
    /// (`WebUISettingsActions.refit`), so the menu shows the result, and an error goes where the
    /// menu's errors go. The offer is answered either way. True when the device took the EDID.
    func refit(with actions: WebUISettingsActions) async -> Bool {
        guard let offer, !isRefitting else { return false }
        isRefitting = true
        let applied = await actions.refit(offer.target)
        isRefitting = false
        self.offer = nil
        return applied
    }

    /// The device's EDID changed while the offer was up (chosen in the EDID menu): the offer
    /// goes when it no longer applies.
    func deviceEdidChanged(to hex: String, fitThisMac: FitThisMacModel) {
        guard let offer, !isRefitting, !hex.isEmpty else { return }
        let still = RefitOffer.make(
            edidHex: hex,
            deviceName: offer.deviceName,
            fullScreen: fitThisMac.fit(.fullScreen),
            maximized: fitThisMac.fit(.maximized),
            remembered: offer.target
        )
        if still == nil { self.offer = nil }
    }

    /// The session disconnected.
    func connectionEnded() {
        liveConnect = nil
        offer = nil
    }
}

// MARK: - The notice

/// The offer, bottom-right over the video, in the style of the capture notices
/// (`CaptureNoticeView`), with two buttons. It stays until answered; the ✕ is Not now.
struct RefitOfferView: View {
    let offer: RefitOffer
    let isRefitting: Bool
    let onRefit: () -> Void
    let onNotNow: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: RefitOffer.systemImage)
                .foregroundStyle(.secondary)
                .font(.title3)

            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(RefitOffer.title)
                        .font(.callout.weight(.medium))
                    Text(offer.message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    if isRefitting {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Button(RefitOffer.notNowTitle, action: onNotNow)
                        .controlSize(.small)
                    Button(RefitOffer.refitTitle, action: onRefit)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .keyboardShortcut(.defaultAction)
                }
                .disabled(isRefitting)
            }

            Button(action: onNotNow) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .disabled(isRefitting)
            .help(RefitOffer.notNowTitle)
            .accessibilityLabel(RefitOffer.notNowTitle)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
        .frame(maxWidth: 420)
    }
}
