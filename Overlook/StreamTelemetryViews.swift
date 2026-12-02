import SwiftUI

/// Renders the HID WebSocket round trip — the path keystrokes and mouse reports take.
///
/// This is its own observer so the chrome that contains it stays out of the telemetry
/// dependency graph: a pong invalidates this label only. Colour is inherited, so callers can
/// tint it with the usual modifiers.
struct HIDRoundTripLabel: View {
    @EnvironmentObject private var telemetryModel: StreamTelemetryModel

    var body: some View {
        let ms = telemetryModel.snapshot.hidRoundTripMs
        Text("HID RTT: \(ms.map { "\($0) ms" } ?? "—")")
            .font(.caption)
    }
}

/// One line of session history: how long the session has been up, how many times it has been
/// reconnected and why the last time. Empty until a session exists. The uptime re-renders on
/// the minute without a single telemetry publish.
struct SessionHistoryLabel: View {
    @EnvironmentObject private var telemetryModel: StreamTelemetryModel

    var body: some View {
        let telemetry = telemetryModel.snapshot
        if let connectedAt = telemetry.sessionConnectedAt {
            TimelineView(.everyMinute) { context in
                Text(Self.text(connectedAt: connectedAt, now: context.date, telemetry: telemetry))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private static func text(connectedAt: Date, now: Date, telemetry: StreamTelemetry) -> String {
        var parts = ["Up \(uptimeText(seconds: now.timeIntervalSince(connectedAt)))"]
        let reconnects = telemetry.sessionReconnectCount
        if reconnects > 0 {
            parts.append("\(reconnects) reconnect\(reconnects == 1 ? "" : "s")")
            if let reason = telemetry.sessionLastReconnectReason, !reason.isEmpty {
                if let at = telemetry.sessionLastReconnectAt {
                    parts.append("last \(agoText(seconds: now.timeIntervalSince(at))): \(reason)")
                } else {
                    parts.append("last: \(reason)")
                }
            }
        }
        return parts.joined(separator: " · ")
    }

    private static func uptimeText(seconds: TimeInterval) -> String {
        let minutes = max(0, Int(seconds / 60))
        if minutes < 1 { return "<1 min" }
        if minutes < 60 { return "\(minutes) min" }
        return "\(minutes / 60) h \(minutes % 60) min"
    }

    private static func agoText(seconds: TimeInterval) -> String {
        let minutes = max(0, Int(seconds / 60))
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min ago" }
        return "\(minutes / 60) h \(minutes % 60) min ago"
    }
}

/// The statistics block of the connections popover: what the device reports over the HID
/// socket, then the WebRTC video and audio figures.
///
/// Observes `StreamTelemetryModel` directly — the popover and everything above it never read
/// telemetry, so a stats tick re-evaluates this subtree and nothing else.
struct StreamStatsSection: View {
    @EnvironmentObject private var telemetryModel: StreamTelemetryModel

    /// Guest resolution. Not telemetry: it also drives input mapping and window aspect, so it
    /// stays on `WebRTCManager` and is handed down.
    let videoSize: CGSize?

    var body: some View {
        let telemetry = telemetryModel.snapshot

        VStack(alignment: .leading, spacing: 6) {
            Text("Device")
                .font(.caption)
                .foregroundColor(.secondary)

            StreamStatRow(label: "HID link", value: Self.hidLinkText(telemetry))
            StreamStatRow(label: "HDMI in", value: Self.hdmiText(telemetry))

            Text("WebRTC")
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.top, 4)

            StreamStatRow(label: "Video", value: Self.videoText(telemetry, videoSize: videoSize))
            StreamStatRow(label: "Codec", value: Self.codecText(telemetry))
            StreamStatRow(label: "Playout", value: Self.msText(telemetry.videoPlayoutDelayMs))
            StreamStatRow(label: "Jitter", value: Self.msText(telemetry.videoJitterMs))
            StreamStatRow(label: "Decode", value: Self.msText(telemetry.videoDecodeMs))
            StreamStatRow(label: "Processing", value: Self.msText(telemetry.videoProcessingDelayMs))
            StreamStatRow(label: "Lost", value: Self.countText(telemetry.videoPacketsLost, unit: "packet"))
            StreamStatRow(label: "Dropped", value: Self.countText(telemetry.videoFramesDropped, unit: "frame"))
            StreamStatRow(label: "Repair", value: Self.repairText(telemetry))
            StreamStatRow(label: "Freezes", value: Self.freezesText(telemetry))
            StreamStatRow(label: "ICE RTT", value: Self.msText(telemetry.videoRoundTripTimeMs))
            StreamStatRow(label: "Path", value: telemetry.networkPath ?? "—")
            StreamStatRow(label: "Remote", value: telemetry.networkRemoteAddress ?? "—")
            if let kbps = telemetry.availableIncomingKbps {
                StreamStatRow(label: "Link", value: "\(kbps) kbps available")
            }

            if telemetry.hasAudioStats {
                StreamStatRow(
                    label: "Audio",
                    value: telemetry.audioKbps.map { "\($0) kbps" } ?? "— kbps"
                )
                StreamStatRow(
                    label: "Audio Playout",
                    value: Self.msText(telemetry.audioPlayoutDelayMs)
                )
                StreamStatRow(label: "Audio Jitter", value: Self.msText(telemetry.audioJitterMs))
                StreamStatRow(
                    label: "Audio Lost",
                    value: telemetry.audioPacketsLost.map(String.init) ?? "—"
                )
                StreamStatRow(
                    label: "Audio ICE RTT",
                    value: Self.msText(telemetry.audioRoundTripTimeMs)
                )
            }
        }
    }

    // MARK: Formatting

    private static func msText(_ value: Int?) -> String {
        value.map { "\($0) ms" } ?? "—"
    }

    private static func countText(_ value: Int?, unit: String) -> String {
        guard let value else { return "—" }
        return "\(value) \(unit)\(value == 1 ? "" : "s")"
    }

    private static func hidLinkText(_ telemetry: StreamTelemetry) -> String {
        let link: String
        switch telemetry.hidLink {
        case .disconnected: link = "Disconnected"
        case .connecting: link = "Connecting…"
        case .connected: link = "Connected"
        case .reconnecting: link = "Reconnecting…"
        }
        var parts = [link]
        if telemetry.hidLink == .connected {
            parts.append("queue \(telemetry.hidQueueDepth)")
        }
        if let usb = telemetry.hidUSBConnected {
            parts.append(usb ? "USB up" : "USB down")
        }
        return parts.joined(separator: " · ")
    }

    private static func hdmiText(_ telemetry: StreamTelemetry) -> String {
        guard let online = telemetry.hdmiOnline else { return "—" }
        guard online else { return "No signal" }
        var parts: [String] = []
        if let resolution = telemetry.hdmiResolution {
            parts.append(resolution)
        }
        switch (telemetry.hdmiCapturedFps, telemetry.hdmiDesiredFps) {
        case (let captured?, let desired?) where captured != desired:
            parts.append("\(captured) fps (\(desired) wanted)")
        case (let captured?, _):
            parts.append("\(captured) fps")
        case (nil, let desired?):
            parts.append("\(desired) fps wanted")
        default:
            break
        }
        parts.append("signal")
        return parts.joined(separator: " · ")
    }

    private static func videoText(_ telemetry: StreamTelemetry, videoSize: CGSize?) -> String {
        let resolutionText: String = {
            guard let videoSize, videoSize.width > 0, videoSize.height > 0 else { return "—" }
            return "\(Int(videoSize.width))x\(Int(videoSize.height))"
        }()
        let kbpsText = telemetry.videoKbps.map { "\($0) kbps" } ?? "— kbps"
        let fpsText = telemetry.videoFps.map { "\($0) fps" } ?? "— fps"
        return "\(resolutionText) · \(fpsText) · \(kbpsText)"
    }

    private static func codecText(_ telemetry: StreamTelemetry) -> String {
        guard telemetry.videoCodec != nil || telemetry.videoDecoder != nil else { return "—" }
        var parts: [String] = []
        if let codec = telemetry.videoCodec { parts.append(codec) }
        if let decoder = telemetry.videoDecoder {
            if let efficient = telemetry.videoDecoderIsPowerEfficient {
                parts.append("\(decoder) (\(efficient ? "hardware" : "software"))")
            } else {
                parts.append(decoder)
            }
        }
        return parts.joined(separator: " · ")
    }

    private static func repairText(_ telemetry: StreamTelemetry) -> String {
        guard telemetry.videoPliCount != nil || telemetry.videoNackCount != nil else { return "—" }
        return "\(telemetry.videoPliCount ?? 0) PLI · \(telemetry.videoNackCount ?? 0) NACK"
    }

    private static func freezesText(_ telemetry: StreamTelemetry) -> String {
        guard let freezes = telemetry.videoFreezeCount else { return "—" }
        var text = "\(freezes)"
        if let durationMs = telemetry.videoFreezeDurationMs, durationMs > 0 {
            text += String(format: " (%.1f s)", Double(durationMs) / 1000.0)
        }
        if let pauses = telemetry.videoPauseCount, pauses > 0 {
            text += " · \(pauses) pause\(pauses == 1 ? "" : "s")"
        }
        return text
    }
}

/// One labelled statistic row.
private struct StreamStatRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.caption)
            Spacer()
            Text(value)
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}

// MARK: - The title

/// What the window's title says: the device's name, a dot for the connection, and a short note
/// when there is one. No live numbers: those are in View › Show Stats and the Connections panel.
struct ConsoleTitle: Equatable {
    enum Dot: Equatable {
        /// Connected, the video live.
        case green
        /// Connected, but slow (`SlowConnectionDetector`).
        case amber
        /// The video connecting, or lost and reconnecting.
        case red
        /// A device chosen, not connected.
        case gray
    }

    enum Tone: Equatable {
        case secondary
        case warning
        case error
    }

    struct Note: Equatable {
        let text: String
        let tone: Tone
    }

    static let noDeviceName = "Overlook"
    static let pointerCapturedNote = "Pointer captured · ⌃⌥ releases"
    static let clickToCaptureNote = "Click the video to capture the pointer"
    static let viewOnlyNote = "View only"
    static let slowNote = "Slow connection"
    static let reconnectingNote = "Reconnecting…"
    /// Window › Float on Top: the pin's tooltip, and its words when there is no other note.
    static let onTopNote = "On top"
    static let onTopSymbol = "pin"

    let name: String
    /// Nil with no device chosen.
    let dot: Dot?
    let note: Note?
    /// The dot's tooltip.
    let dotHelp: String?
    /// The window floats on top (Window › Float on Top): a pin after the dot.
    let isOnTop: Bool

    /// The words after the dot (and the pin): the note, or "On top" when the window floats and
    /// there is no other note. With a note the pin alone says it.
    var shownNote: Note? {
        note ?? (isOnTop ? Note(text: Self.onTopNote, tone: .secondary) : nil)
    }

    /// - Connected: green, or amber while slow ("Slow connection"), or red while the video
    ///   connects or is lost ("Reconnecting…" once it had been up).
    /// - The note otherwise: view only, or in relative mouse mode whether the pointer is
    ///   captured; nothing in absolute mode.
    init(
        deviceName: String?,
        isConnected: Bool,
        phase: StreamPhase,
        slowReason: SlowReason?,
        isViewOnly: Bool,
        isRelativeMouse: Bool,
        isPointerLocked: Bool,
        connectedVia: DeviceAddress?,
        hidRoundTripMs: Int?,
        isOnTop: Bool = false
    ) {
        guard let deviceName else {
            self.init(name: Self.noDeviceName, dot: nil, note: nil, dotHelp: nil, isOnTop: isOnTop)
            return
        }
        guard isConnected else {
            self.init(name: deviceName, dot: .gray, note: nil, dotHelp: "Disconnected", isOnTop: isOnTop)
            return
        }
        let inputNote = Self.inputNote(isViewOnly: isViewOnly, isRelativeMouse: isRelativeMouse, isPointerLocked: isPointerLocked)
        switch phase {
        case .reconnecting:
            self.init(name: deviceName, dot: .red, note: Note(text: Self.reconnectingNote, tone: .error), dotHelp: "Connection lost", isOnTop: isOnTop)
        case .connecting:
            self.init(name: deviceName, dot: .red, note: inputNote, dotHelp: "Connecting…", isOnTop: isOnTop)
        case .live:
            let help = Self.connectedHelp(via: connectedVia, hidRoundTripMs: hidRoundTripMs)
            if slowReason != nil {
                self.init(name: deviceName, dot: .amber, note: Note(text: Self.slowNote, tone: .warning), dotHelp: help, isOnTop: isOnTop)
            } else {
                self.init(name: deviceName, dot: .green, note: inputNote, dotHelp: help, isOnTop: isOnTop)
            }
        }
    }

    init(name: String, dot: Dot?, note: Note?, dotHelp: String?, isOnTop: Bool = false) {
        self.name = name
        self.dot = dot
        self.note = note
        self.dotHelp = dotHelp
        self.isOnTop = isOnTop
    }

    /// View only first: the mouse sends nothing then, so its mode means nothing.
    static func inputNote(isViewOnly: Bool, isRelativeMouse: Bool, isPointerLocked: Bool) -> Note? {
        if isViewOnly { return Note(text: viewOnlyNote, tone: .secondary) }
        guard isRelativeMouse else { return nil }
        return Note(text: isPointerLocked ? pointerCapturedNote : clickToCaptureNote, tone: .secondary)
    }

    /// "Connected via LAN · keys 8 ms": the network, and the HID round trip when known.
    static func connectedHelp(via address: DeviceAddress?, hidRoundTripMs: Int?) -> String {
        var text = address.map { "Connected via \(networkName(of: $0))" } ?? "Connected"
        if let ms = hidRoundTripMs {
            text += " · keys \(ms) ms"
        }
        return text
    }

    /// LAN or Tailscale by the address's tag (`AddressTag`); "public" for an address only the
    /// internet reaches; otherwise the address itself (a `.local` or single-label name, which
    /// could be either).
    static func networkName(of address: DeviceAddress) -> String {
        if let tag = address.tag { return tag.rawValue }
        return MediaNetworkRules.isDirectlyReachable(host: address.host) ? address.label : "public"
    }
}

/// The title in the toolbar, in place of the window's own. It observes the telemetry (for the
/// dot's tooltip) and the connection's health itself, so neither re-evaluates `ContentView`.
struct ConsoleTitleView: View {
    @EnvironmentObject private var telemetryModel: StreamTelemetryModel
    @EnvironmentObject private var health: ConnectionHealthModel

    let deviceName: String?
    let isConnected: Bool
    let isViewOnly: Bool
    let isRelativeMouse: Bool
    let isPointerLocked: Bool
    let connectedVia: DeviceAddress?
    let isOnTop: Bool

    var body: some View {
        let title = ConsoleTitle(
            deviceName: deviceName,
            isConnected: isConnected,
            phase: health.phase,
            slowReason: health.slowReason,
            isViewOnly: isViewOnly,
            isRelativeMouse: isRelativeMouse,
            isPointerLocked: isPointerLocked,
            connectedVia: connectedVia,
            hidRoundTripMs: telemetryModel.snapshot.hidRoundTripMs,
            isOnTop: isOnTop
        )
        HStack(spacing: 6) {
            Text(title.name)
                .font(.headline)
            if let dot = title.dot {
                Circle()
                    .fill(Self.color(of: dot))
                    .frame(width: 8, height: 8)
                    // A little room around the dot, so its tooltip is easy to find.
                    .padding(3)
                    .contentShape(Rectangle())
                    .help(title.dotHelp ?? "")
                    .accessibilityLabel(title.dotHelp ?? "")
            }
            if title.isOnTop {
                Image(systemName: ConsoleTitle.onTopSymbol)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .help(ConsoleTitle.onTopNote)
                    .accessibilityLabel(ConsoleTitle.onTopNote)
            }
            if let note = title.shownNote {
                Text(note.text)
                    .font(.subheadline)
                    .foregroundColor(Self.color(of: note.tone))
            }
        }
        .lineLimit(1)
        .fixedSize()
    }

    static func color(of dot: ConsoleTitle.Dot) -> Color {
        switch dot {
        case .green: return .green
        case .amber: return .orange
        case .red: return .red
        case .gray: return .gray
        }
    }

    static func color(of tone: ConsoleTitle.Tone) -> Color {
        switch tone {
        case .secondary: return .secondary
        case .warning: return .orange
        case .error: return .red
        }
    }
}

// MARK: - The notice over the video

/// The capsule at the top of the video while the connection is slow or lost.
struct ConnectionNotice: Equatable {
    enum Tone: Equatable {
        case warning
        case error
    }

    let text: String
    let tone: Tone

    /// Lost comes first. While the automatic reconnect runs the notice says which retry it is on;
    /// before it starts and after it gives up, only that the connection is lost (the video's own
    /// overlay then offers Reconnect). Nothing while the video connects for the first time.
    static func make(phase: StreamPhase, slowReason: SlowReason?) -> ConnectionNotice? {
        switch phase {
        case .reconnecting(let attempt?):
            return ConnectionNotice(text: "Connection lost · reconnecting (retry \(attempt.number) of \(attempt.of))", tone: .error)
        case .reconnecting(nil):
            return ConnectionNotice(text: "Connection lost", tone: .error)
        case .connecting:
            return nil
        case .live:
            return slowReason.map { ConnectionNotice(text: slowText($0), tone: .warning) }
        }
    }

    static func slowText(_ reason: SlowReason) -> String {
        switch reason {
        case .keys(let ms):
            return "Slow connection: keys take \(ms) ms"
        case .video(let fps, let of):
            return "Slow connection: video at \(fps) of \(of) fps"
        case .loss(let percent):
            return "Slow connection: \(percent)% of video lost"
        }
    }
}

/// Shows the connection's notice, if there is one, with Show log, which opens the Connection Log
/// panel. Observes the connection's health itself.
struct ConnectionNoticeHost: View {
    @EnvironmentObject private var health: ConnectionHealthModel

    let onShowLog: () -> Void

    var body: some View {
        let notice = ConnectionNotice.make(phase: health.phase, slowReason: health.slowReason)
        ZStack {
            if let notice {
                HStack(spacing: 10) {
                    Text(notice.text)
                    Button {
                        onShowLog()
                    } label: {
                        Text("Show log")
                            .fontWeight(.semibold)
                            .underline()
                    }
                    .buttonStyle(.plain)
                }
                .font(.callout)
                .lineLimit(1)
                .foregroundColor(notice.tone == .error ? .white : .black)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(notice.tone == .error ? Color.red : Color.orange))
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: notice)
    }
}

// MARK: - Show Stats

/// View › Show Stats: three lines over the top-right corner of the video. Observes the telemetry
/// and the connection's health itself, so a stats tick re-evaluates only this.
struct StreamStatsOverlay: View {
    /// On or off for every window on this Mac; off at first.
    static let showStatsKey = "overlook.view.showStats"
    static let menuTitle = "Show Stats"

    @EnvironmentObject private var telemetryModel: StreamTelemetryModel
    @EnvironmentObject private var health: ConnectionHealthModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Self.lines(telemetry: telemetryModel.snapshot, lossPercent: health.lossPercent), id: \.self) { line in
                Text(line)
            }
        }
        .font(.caption.monospaced())
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        // Clicks go through to the video.
        .allowsHitTesting(false)
    }

    /// "Keys 8 ms", "Video 455 kbps · 30 fps", "Lost 0%", with a dash for what is not known yet.
    static func lines(telemetry: StreamTelemetry, lossPercent: Int?) -> [String] {
        [
            "Keys \(telemetry.hidRoundTripMs.map { "\($0) ms" } ?? "—")",
            "Video \(telemetry.videoKbps.map(String.init) ?? "—") kbps · \(telemetry.videoFps.map(String.init) ?? "—") fps",
            "Lost \(lossPercent.map { "\($0)%" } ?? "—")",
        ]
    }
}
