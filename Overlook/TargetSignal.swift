import Foundation

/// The KVM's HDMI input as the device reports it: in a `streamer` event on the HID socket, or in
/// `api/streamer`. `online` is nil when the report does not say.
struct TargetSourceState: Equatable, Sendable {
    var online: Bool?
    var resolution: String?
}

/// What a read of `api/streamer` for the HDMI input came to.
enum TargetSourceQuery: Equatable, Sendable {
    case answered(TargetSourceState)
    /// The read failed or ran out of time; `reason` is for the log.
    case failed(String)

    /// The source's online state, or nil when it is not known.
    var online: Bool? {
        if case .answered(let state) = self { return state.online }
        return nil
    }
}

/// Decides what the stream does when video stops, from what the KVM says about its HDMI input.
///
/// A target that reboots drops its HDMI output for a few seconds while the KVM's signaling and HID
/// socket stay up. Reconnecting then cannot bring video back, and spends the stall budget before
/// the target's firmware has even shown its boot screen. So a stall first asks whether the source
/// is offline. If it is, the session is kept and this waits for the source to return; once it
/// has, video gets a short grace to resume on its own before one restart of the video, which is
/// not counted against the stall budget. Anything else (online, unknown, a failed read) is an
/// ordinary stall and reconnects as before.
///
/// Pure state: the stream's health tick, the device's reports and the clock are handed in, so a
/// test drives it without timers or a device.
struct TargetSignalWatch: Equatable {
    enum Phase: Equatable {
        /// No stall is being handled.
        case idle
        /// A stall was seen and `api/streamer` is being asked about the source.
        case checking
        /// The source is offline: the session is kept and nothing reconnects.
        case waiting
        /// The source came back at `since` (a `CACurrentMediaTime` value); frames get
        /// `returnGraceSeconds` to resume.
        case returned(since: TimeInterval)
    }

    enum Action: Equatable {
        case nothing
        /// Read `api/streamer` and hand the answer to `queryAnswered`.
        case query
        /// The source is offline: enter the no-signal state and keep the session.
        case waitForSignal
        /// An ordinary stall: reconnect under the stall budget, as before.
        case reconnect
        /// The source reported online again; frames get the grace to resume.
        case signalReturned
        /// The source went offline again during the grace.
        case signalLostAgain
        /// Frames are flowing again: leave the no-signal state.
        case recovered
        /// The source has been back for the whole grace with no frames: restart the video once,
        /// outside the stall budget.
        case restartVideo
    }

    /// How long video gets to resume on its own after the source returns.
    static let returnGraceSeconds: TimeInterval = 3.0

    private(set) var phase: Phase = .idle

    /// True while the session is kept for a target without signal: waiting for the source, or in
    /// the grace after it returned.
    var isSignalLost: Bool {
        switch phase {
        case .waiting, .returned: return true
        case .idle, .checking: return false
        }
    }

    /// True while a stall is being handled here, so the stream's own stall checks stand aside.
    var isHandlingStall: Bool { phase != .idle }

    /// Video stopped (no frame for the stall threshold, or no first frame after ICE connected).
    /// `pushedOnline` is the source state the device last pushed over the HID socket.
    mutating func stallDetected(pushedOnline: Bool?) -> Action {
        guard phase == .idle else { return .nothing }
        if pushedOnline == false {
            phase = .waiting
            return .waitForSignal
        }
        phase = .checking
        return .query
    }

    /// The answer to the `query` a stall asked for. Nil, or a failed read, means not known.
    mutating func queryAnswered(online: Bool?) -> Action {
        guard phase == .checking else { return .nothing }
        if online == false {
            phase = .waiting
            return .waitForSignal
        }
        phase = .idle
        return .reconnect
    }

    /// The device reported the source's state while the session waits: a push, or a poll of
    /// `api/streamer`. Reports while no signal is lost change nothing.
    mutating func sourceReported(online: Bool?, now: TimeInterval) -> Action {
        guard let online else { return .nothing }
        switch phase {
        case .waiting where online:
            phase = .returned(since: now)
            return .signalReturned
        case .returned where !online:
            phase = .waiting
            return .signalLostAgain
        default:
            return .nothing
        }
    }

    /// One health tick while a stall is handled here. `framesFlowing` is whether a frame arrived
    /// within the stall threshold: video that comes back ends the stall in any phase, an answer
    /// still on its way included.
    mutating func tick(now: TimeInterval, framesFlowing: Bool) -> Action {
        guard phase != .idle else { return .nothing }
        if framesFlowing {
            phase = .idle
            return .recovered
        }
        if case .returned(let since) = phase, now - since >= Self.returnGraceSeconds {
            phase = .idle
            return .restartVideo
        }
        return .nothing
    }

    /// Forgets the stall: a teardown, a reconnect, or video flowing again.
    mutating func reset() {
        phase = .idle
    }
}

extension TargetSourceState {
    /// ustreamer's `source` object (`streamer.source` in a `streamer` event or in `api/streamer`).
    /// Keys the object does not have stay nil.
    init(source: JSONValue) {
        online = source["online"]?.boolValue
        resolution = Self.resolution(source["resolution"])
    }

    /// Whether the target sends an HDMI signal, from the pipeline's state (`streamer`). GL.iNet's
    /// `source.online` stays true with the target off or unplugged; `hdmi.signal` and
    /// `source.real_resolution` ("no_signal", "no_cable", or a size) say so, and are what its web
    /// page goes by. Nil when the state has neither.
    static func hdmiSignal(streamer: JSONValue) -> Bool? {
        let realResolution = streamer["source"]?["real_resolution"]?.stringValue
        if realResolution == "no_signal" || realResolution == "no_cable" { return false }
        return streamer["hdmi"]?["signal"]?.boolValue ?? realResolution.map { _ in true }
    }

    /// `source.online`, unless the KVM says there is no HDMI signal.
    static func online(sourceOnline: Bool?, signal: Bool?) -> Bool? {
        signal == false ? false : sourceOnline
    }

    /// "WIDTHxHEIGHT" for a `resolution` object with a positive width and height; nil otherwise.
    static func resolution(_ value: JSONValue?) -> String? {
        guard let width = value?["width"]?.intValue,
              let height = value?["height"]?.intValue,
              width > 0, height > 0 else { return nil }
        return "\(width)x\(height)"
    }
}

extension GLKVMStreamerState {
    /// The HDMI input as `api/streamer` reports it. Unknown (both nil) when the capture pipeline
    /// is not running (`streamer: null`) or the answer has no `source`.
    var source: TargetSourceState {
        guard let streamer, let source = streamer["source"], !source.isNull else { return TargetSourceState() }
        var state = TargetSourceState(source: source)
        state.online = TargetSourceState.online(
            sourceOnline: state.online,
            signal: TargetSourceState.hdmiSignal(streamer: streamer)
        )
        return state
    }
}

/// Reads the HDMI input from the device (`api/streamer`). The session points it at its HTTP
/// client; it throws when there is no client to ask.
typealias TargetSourceReader = @MainActor () async throws -> TargetSourceState

enum TargetSourceReadError: LocalizedError {
    case noClient

    var errorDescription: String? { "not signed in to the device" }
}

extension TargetSourceQuery {
    /// How long a stall waits for `api/streamer` before treating the source as unknown.
    static let deadlineSeconds: TimeInterval = 2.0

    /// Runs `reader`, giving up after `timeout` seconds. Never throws: a failure or a timeout is
    /// `.failed`.
    @MainActor
    static func read(_ reader: @escaping TargetSourceReader, timeout: TimeInterval = deadlineSeconds) async -> TargetSourceQuery {
        await withTaskGroup(of: TargetSourceQuery?.self) { group in
            group.addTask { @MainActor in
                do {
                    return .answered(try await reader())
                } catch {
                    return .failed(error.localizedDescription)
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return Task.isCancelled ? nil : .failed("no answer within \(String(format: "%.0f", timeout))s")
            }
            var outcome: TargetSourceQuery?
            while outcome == nil, let next = await group.next() {
                outcome = next
            }
            group.cancelAll()
            return outcome ?? .failed("cancelled")
        }
    }
}
