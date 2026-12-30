import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A display-ready snapshot of everything the connections panel shows about the session: the
/// HID socket and what the device reports over it, the session's history, and the periodic
/// WebRTC video + audio statistics.
///
/// Every field is already quantized to the precision the UI renders (whole kbps, whole fps,
/// whole milliseconds), so two ticks that would render identically compare equal — which is
/// what lets `StreamTelemetryModel` skip the publish and keep the SwiftUI graph quiet while
/// a stream is steady.
///
/// Ownership: `InputManager` writes the device fields, `WebRTCManager` the session and stream
/// fields. The three groups are cleared independently: a stream teardown (including the ones
/// inside an automatic reconnect) must not blank the HID link or the session history.
struct StreamTelemetry: Equatable {
    // MARK: Device — the HID WebSocket and the state the device pushes over it

    enum HIDLink: Equatable {
        case disconnected
        case connecting
        case connected
        case reconnecting
    }

    var hidLink: HIDLink = .disconnected
    /// Ping → pong on the HID WebSocket, in whole milliseconds: the round trip keystrokes and
    /// mouse reports actually travel.
    var hidRoundTripMs: Int?
    /// HID commands queued and not yet sent, sampled with each pong.
    var hidQueueDepth: Int = 0
    /// The device's USB link to the target, as the device reports it.
    var hidUSBConnected: Bool?

    var hdmiOnline: Bool?
    /// What `hdmiOnline` is made of, as last pushed: `source.online`, and whether the KVM sees an
    /// HDMI signal (`TargetSourceState.hdmiSignal`).
    var hdmiSourceOnline: Bool?
    var hdmiSignal: Bool?
    var hdmiResolution: String?
    var hdmiCapturedFps: Int?
    var hdmiDesiredFps: Int?

    // MARK: Session — survives stream teardowns; cleared by an operator connect/disconnect

    var sessionConnectedAt: Date?
    var sessionReconnectCount: Int = 0
    var sessionLastReconnectReason: String?
    var sessionLastReconnectAt: Date?

    // MARK: Stream — WebRTC statistics; cleared on every teardown

    var videoKbps: Int?
    /// Whole frames per second, as rendered — the raw rate jitters every window.
    var videoFps: Int?
    var videoPlayoutDelayMs: Int?
    var videoJitterMs: Int?
    var videoDecodeMs: Int?
    /// Packet in to frame out inside WebRTC (jitter buffer + assembly + decode), per frame.
    var videoProcessingDelayMs: Int?
    var videoPacketsLost: Int?
    /// Packets received so far on this connection; with `videoPacketsLost`, the share lost
    /// (`PacketLossWindow`).
    var videoPacketsReceived: Int?
    var videoFramesDropped: Int?
    /// Picture-loss indications and NACKs this receiver has sent: repair requests.
    var videoPliCount: Int?
    var videoNackCount: Int?
    var videoFreezeCount: Int?
    var videoFreezeDurationMs: Int?
    var videoPauseCount: Int?
    var videoRoundTripTimeMs: Int?
    /// e.g. "H264"
    var videoCodec: String?
    /// e.g. "VideoToolbox"
    var videoDecoder: String?
    var videoDecoderIsPowerEfficient: Bool?

    /// e.g. "host → host · UDP"
    var networkPath: String?
    var networkRemoteAddress: String?
    var availableIncomingKbps: Int?

    var audioKbps: Int?
    var audioPlayoutDelayMs: Int?
    var audioJitterMs: Int?
    var audioPacketsLost: Int?
    var audioRoundTripTimeMs: Int?

    static let empty = StreamTelemetry()

    /// True once the audio peer connection has reported anything worth showing; the stats
    /// UI hides its audio rows otherwise.
    var hasAudioStats: Bool {
        audioKbps != nil
            || audioJitterMs != nil
            || audioPacketsLost != nil
            || audioRoundTripTimeMs != nil
    }

    mutating func clearStreamStats() {
        apply(video: .empty)
        apply(audio: .empty)
        videoFps = nil
    }

    mutating func clearSession() {
        sessionConnectedAt = nil
        sessionReconnectCount = 0
        sessionLastReconnectReason = nil
        sessionLastReconnectAt = nil
    }

    mutating func clearDevice() {
        hidLink = .disconnected
        hidRoundTripMs = nil
        hidQueueDepth = 0
        hidUSBConnected = nil
        hdmiOnline = nil
        hdmiSourceOnline = nil
        hdmiSignal = nil
        hdmiResolution = nil
        hdmiCapturedFps = nil
        hdmiDesiredFps = nil
    }
}

/// One polling tick of inbound video statistics, rounded to display precision.
///
/// Frames-per-second is deliberately absent: it is measured on the decode path, not in the
/// stats report, and is published on its own cadence.
struct VideoStatsSample: Equatable {
    var kbps: Int?
    var playoutDelayMs: Int?
    var jitterMs: Int?
    var decodeMs: Int?
    var processingDelayMs: Int?
    var packetsLost: Int?
    var packetsReceived: Int?
    var framesDropped: Int?
    var pliCount: Int?
    var nackCount: Int?
    var freezeCount: Int?
    var freezeDurationMs: Int?
    var pauseCount: Int?
    var roundTripTimeMs: Int?
    var codec: String?
    var decoder: String?
    var decoderIsPowerEfficient: Bool?
    var networkPath: String?
    var networkRemoteAddress: String?
    var availableIncomingKbps: Int?

    static let empty = VideoStatsSample()
}

/// One polling tick of inbound audio statistics, rounded to display precision.
struct AudioStatsSample: Equatable {
    var kbps: Int?
    var playoutDelayMs: Int?
    var jitterMs: Int?
    var packetsLost: Int?
    var roundTripTimeMs: Int?

    static let empty = AudioStatsSample()
}

extension StreamTelemetry {
    mutating func apply(video: VideoStatsSample) {
        videoKbps = video.kbps
        videoPlayoutDelayMs = video.playoutDelayMs
        videoJitterMs = video.jitterMs
        videoDecodeMs = video.decodeMs
        videoProcessingDelayMs = video.processingDelayMs
        videoPacketsLost = video.packetsLost
        videoPacketsReceived = video.packetsReceived
        videoFramesDropped = video.framesDropped
        videoPliCount = video.pliCount
        videoNackCount = video.nackCount
        videoFreezeCount = video.freezeCount
        videoFreezeDurationMs = video.freezeDurationMs
        videoPauseCount = video.pauseCount
        videoRoundTripTimeMs = video.roundTripTimeMs
        videoCodec = video.codec
        videoDecoder = video.decoder
        videoDecoderIsPowerEfficient = video.decoderIsPowerEfficient
        networkPath = video.networkPath
        networkRemoteAddress = video.networkRemoteAddress
        availableIncomingKbps = video.availableIncomingKbps
    }

    mutating func apply(audio: AudioStatsSample) {
        audioKbps = audio.kbps
        audioPlayoutDelayMs = audio.playoutDelayMs
        audioJitterMs = audio.jitterMs
        audioPacketsLost = audio.packetsLost
        audioRoundTripTimeMs = audio.roundTripTimeMs
    }
}

/// Owns the single telemetry value the stats UI observes.
///
/// Telemetry lives here rather than on `WebRTCManager` for two reasons: a stats tick then
/// invalidates only the views that render stats, and every write goes through one
/// equality gate, so a steady stream publishes nothing at all.
@MainActor
final class StreamTelemetryModel: ObservableObject {
    @Published private(set) var snapshot: StreamTelemetry = .empty

    /// Publishes `next` only when it differs from what the UI is already showing.
    func publish(_ next: StreamTelemetry) {
        guard next != snapshot else { return }
        snapshot = next
    }

    /// Applies a batch of changes to the current snapshot as **one** potential publish.
    /// Producers should collect a whole tick's worth of values and call this once.
    func update(_ mutate: (inout StreamTelemetry) -> Void) {
        var next = snapshot
        mutate(&next)
        publish(next)
    }

    /// Clears the WebRTC statistics — used when a stream is torn down. The device and session
    /// groups are left alone; their owners clear them.
    func clearStreamStats() {
        update { $0.clearStreamStats() }
    }
}

// MARK: - Connection health

/// One try of the automatic reconnect's retry loop: the second of four, say.
struct ReconnectAttempt: Equatable {
    let number: Int
    let of: Int
}

/// The video's state as the window's title and notices tell it. The session can stay signed in
/// while its stream is down (the KVM restarting, the network gone).
enum StreamPhase: Equatable {
    /// Video flowing, or none asked for yet.
    case live
    /// The video's first connect after the operator's.
    case connecting
    /// The video was up and has gone: stalled, lost, or being reconnected. The attempt while the
    /// automatic retry loop runs; nil before it starts and after it gives up.
    case reconnecting(ReconnectAttempt?)

    /// From `WebRTCManager`'s state. A stall counts as lost (the video's overlay says "Connection
    /// Lost" then), except while the target has no signal: the session is kept and nothing is
    /// reconnected. Each retry's connect starts the stream afresh (`hasEverConnectedToStream` goes
    /// false), so the attempt, not that flag, says it is a reconnect.
    static func of(
        isConnected: Bool,
        isConnecting: Bool,
        hasEverConnected: Bool,
        isStalled: Bool,
        isTargetSignalLost: Bool,
        reconnectAttempt: ReconnectAttempt?
    ) -> StreamPhase {
        if isStalled && !isTargetSignalLost { return .reconnecting(reconnectAttempt) }
        if isConnected { return .live }
        if let reconnectAttempt { return .reconnecting(reconnectAttempt) }
        if isConnecting { return .connecting }
        return hasEverConnected ? .reconnecting(nil) : .live
    }

    var isReconnecting: Bool {
        if case .reconnecting = self { return true }
        return false
    }
}

/// Why the connection counts as slow, with the figures the notice gives.
enum SlowReason: Equatable {
    /// The HID round trip: how long a key takes to reach the KVM and be answered.
    case keys(ms: Int)
    /// The video arrives at under half the frame rate of the KVM's HDMI input.
    case video(fps: Int, of: Int)
    /// The share of video packets lost over the last few seconds, in whole percent.
    case loss(percent: Int)
}

/// The share of video packets lost over the last `span` seconds, from the cumulative counters
/// WebRTC reports (`videoPacketsLost`, `videoPacketsReceived`).
struct PacketLossWindow {
    static let span: TimeInterval = 5

    private var marks: [(at: Date, lost: Int, received: Int)] = []

    /// Adds the counters read at `now` and returns the share lost since the oldest reading in
    /// the window, 0 to 1. Nil until there are two readings, when nothing arrived between them,
    /// or when a counter is missing. The counters start again with each connection, so a smaller
    /// count than the last starts the window again.
    mutating func add(lost: Int?, received: Int?, at now: Date) -> Double? {
        guard let lost, let received else {
            marks.removeAll()
            return nil
        }
        if let last = marks.last, received < last.received {
            marks.removeAll()
        }
        marks.append((at: now, lost: lost, received: received))
        marks.removeAll { now.timeIntervalSince($0.at) > Self.span }
        guard marks.count >= 2, let first = marks.first else { return nil }
        // WebRTC can lower its lost count when a packet it gave up on turns up late.
        let lostSince = max(0, lost - first.lost)
        let receivedSince = max(0, received - first.received)
        let total = lostSince + receivedSince
        guard total > 0 else { return nil }
        return Double(lostSince) / Double(total)
    }
}

/// Decides from once-a-second samples whether the connection is slow: keys taking over 150 ms,
/// video at under half the HDMI input's frame rate, or over 2% of video packets lost, any of them
/// for 5 seconds running. It stops being slow once none of them has held for 5 seconds. A pure
/// value, so the thresholds and the hold can be tested with dates made up.
struct SlowConnectionDetector {
    static let maxKeysMs = 150
    static let maxLossFraction = 0.02
    /// How long a problem must last before the connection is slow, and how long it must be gone
    /// before it is not.
    static let hold: TimeInterval = 5

    /// Why it is slow, with the latest figures; nil while it is not.
    private(set) var reason: SlowReason?
    /// The share of video packets lost over the last few seconds, as the stats display shows it.
    private(set) var lossFraction: Double?

    private var loss = PacketLossWindow()
    /// Since when a problem has held without a break, while not yet slow.
    private var problemSince: Date?
    /// Since when no problem has held, while slow.
    private var clearSince: Date?

    var isSlow: Bool { reason != nil }

    mutating func add(_ sample: Sample, at now: Date) {
        lossFraction = loss.add(lost: sample.packetsLost, received: sample.packetsReceived, at: now)
        if let problem = problem(in: sample) {
            clearSince = nil
            if reason != nil {
                reason = problem
                return
            }
            let since = problemSince ?? now
            problemSince = since
            if now.timeIntervalSince(since) >= Self.hold {
                reason = problem
                problemSince = nil
            }
        } else {
            problemSince = nil
            guard reason != nil else { return }
            let since = clearSince ?? now
            clearSince = since
            if now.timeIntervalSince(since) >= Self.hold {
                reason = nil
                clearSince = nil
            }
        }
    }

    /// The first problem this sample shows: keys, then video, then loss.
    private func problem(in sample: Sample) -> SlowReason? {
        if let ms = sample.hidRoundTripMs, ms > Self.maxKeysMs {
            return .keys(ms: ms)
        }
        if let fps = sample.videoFps, let hdmi = sample.hdmiFps, hdmi > 0, fps * 2 < hdmi {
            return .video(fps: fps, of: hdmi)
        }
        if let lossFraction, lossFraction > Self.maxLossFraction {
            return .loss(percent: Int((lossFraction * 100).rounded()))
        }
        return nil
    }

    /// What the detector reads from the telemetry each second.
    struct Sample: Equatable {
        var hidRoundTripMs: Int?
        var videoFps: Int?
        /// The KVM's HDMI input, as it reports it.
        var hdmiFps: Int?
        var packetsLost: Int?
        var packetsReceived: Int?

        init(
            hidRoundTripMs: Int? = nil,
            videoFps: Int? = nil,
            hdmiFps: Int? = nil,
            packetsLost: Int? = nil,
            packetsReceived: Int? = nil
        ) {
            self.hidRoundTripMs = hidRoundTripMs
            self.videoFps = videoFps
            self.hdmiFps = hdmiFps
            self.packetsLost = packetsLost
            self.packetsReceived = packetsReceived
        }

        init(_ telemetry: StreamTelemetry) {
            self.init(
                hidRoundTripMs: telemetry.hidRoundTripMs,
                videoFps: telemetry.videoFps,
                hdmiFps: telemetry.hdmiCapturedFps,
                packetsLost: telemetry.videoPacketsLost,
                packetsReceived: telemetry.videoPacketsReceived
            )
        }
    }
}

/// One window's connection health: the video's phase, and whether the connection is slow.
/// The title's dot and note, the notice over the video, the stats display and the menu-bar icon
/// read it. `ConsoleSession` keeps `phase` current and turns the measuring on while video flows.
@MainActor
final class ConnectionHealthModel: ObservableObject {
    @Published var phase: StreamPhase = .live
    /// Why the connection is slow; nil while it is not, or while nothing is measured.
    @Published private(set) var slowReason: SlowReason?
    /// The share of video packets lost over the last few seconds, in whole percent; nil while
    /// nothing is measured or nothing has arrived.
    @Published private(set) var lossPercent: Int?

    /// Where each sample comes from: the session's telemetry.
    var readTelemetry: @MainActor () -> StreamTelemetry? = { nil }

    private var detector = SlowConnectionDetector()
    private var timer: Timer?

    deinit {
        timer?.invalidate()
    }

    /// Samples the telemetry once a second while `measuring`. Stopping forgets everything, so a
    /// slow spell does not carry over a reconnect.
    func setMeasuring(_ measuring: Bool) {
        if measuring {
            guard timer == nil else { return }
            // In `.common`, so an open menu or a window drag does not pause it.
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.sample() }
            }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else {
            timer?.invalidate()
            timer = nil
            detector = SlowConnectionDetector()
            publish()
        }
    }

    /// One sample at `now`. Internal so a test can feed samples of its own.
    func add(_ sample: SlowConnectionDetector.Sample, at now: Date) {
        detector.add(sample, at: now)
        publish()
    }

    private func sample() {
        guard let telemetry = readTelemetry() else { return }
        add(SlowConnectionDetector.Sample(telemetry), at: Date())
    }

    /// Writes only what changed, so a steady connection publishes nothing.
    private func publish() {
        if detector.reason != slowReason { slowReason = detector.reason }
        let percent = detector.lossFraction.map { Int(($0 * 100).rounded()) }
        if percent != lossPercent { lossPercent = percent }
    }
}
