import Foundation
import Testing
@testable import Overlook

/// Statistics polling ticks, run on reports made here rather than read from a peer connection:
/// a tick whose reports come back after the connection was replaced must leave the new
/// connection's numbers alone, and a current tick's numbers must reach the panel.
@MainActor
@Suite("Stream stats")
struct StreamStatsTests {
    let scratch = ScratchDefaults()
    let manager: WebRTCManager

    init() {
        manager = WebRTCManager(
            audioPreferences: AudioPreferences(defaults: scratch.defaults),
            log: SessionLog(destination: .inMemory())
        )
    }

    /// Lets a report read wait until the test has done something in the middle of the tick.
    @MainActor
    final class HeldRead {
        let latch = Latch()
        private(set) var hasStarted = false

        func read(_ report: [String: StatsEntry]) async -> [String: StatsEntry] {
            hasStarted = true
            await latch.wait()
            return report
        }
    }

    private func video(bytes: Int64, packetsLost: Int) -> [String: StatsEntry] {
        ["IT01V": StatsEntry(type: "inbound-rtp", values: [
            "kind": "video",
            "bytesReceived": NSNumber(value: bytes),
            "packetsLost": NSNumber(value: packetsLost),
        ])]
    }

    private func audio(bytes: Int64, packetsLost: Int) -> [String: StatsEntry] {
        ["IT01A": StatsEntry(type: "inbound-rtp", values: [
            "kind": "audio",
            "bytesReceived": NSNumber(value: bytes),
            "packetsLost": NSNumber(value: packetsLost),
        ])]
    }

    private var snapshot: StreamTelemetry { manager.telemetry.snapshot }

    @Test func aCurrentTicksNumbersReachThePanel() async throws {
        await manager.measureStreamStats(
            readVideo: { video(bytes: 0, packetsLost: 2) },
            readAudio: { audio(bytes: 0, packetsLost: 1) }
        )
        #expect(snapshot.videoPacketsLost == 2)
        #expect(snapshot.audioPacketsLost == 1)
        // The first tick has nothing to compare with.
        #expect(snapshot.videoKbps == nil)

        try await Task.sleep(for: .milliseconds(100))
        await manager.measureStreamStats(
            readVideo: { video(bytes: 125_000, packetsLost: 3) },
            readAudio: { audio(bytes: 4_000, packetsLost: 1) }
        )
        #expect(snapshot.videoPacketsLost == 3)
        #expect((snapshot.videoKbps ?? 0) > 0)
        #expect((snapshot.audioKbps ?? 0) > 0)
    }

    /// The slow-connection check works out the share of packets lost from these two counters.
    @Test func thePacketsReceivedReachThePanel() async {
        let report = ["IT01V": StatsEntry(type: "inbound-rtp", values: [
            "kind": "video",
            "bytesReceived": NSNumber(value: 0),
            "packetsLost": NSNumber(value: 2),
            "packetsReceived": NSNumber(value: 480),
        ])]
        await manager.measureStreamStats(readVideo: { report }, readAudio: nil)
        #expect(snapshot.videoPacketsLost == 2)
        #expect(snapshot.videoPacketsReceived == 480)
    }

    @Test func aVideoReportFromBeforeAReconnectIsDropped() async throws {
        // The bug this guards: the old peer's report came back after the teardown and became the
        // new connection's baseline and numbers.
        let held = HeldRead()
        let staleTick = Task {
            await manager.measureStreamStats(
                readVideo: { await held.read(video(bytes: 1_000, packetsLost: 99)) },
                readAudio: nil
            )
        }
        #expect(await waitUntil { held.hasStarted })

        manager.disconnect()  // the teardown every reconnect starts with
        await held.latch.open()
        await staleTick.value

        #expect(snapshot.videoPacketsLost == nil)

        // The new connection's first tick. Had the old report been kept as the baseline, this
        // would compare 5 MB with 1 kB and show a burst of tens of thousands of kbps.
        await manager.measureStreamStats(readVideo: { video(bytes: 5_000_000, packetsLost: 3) }, readAudio: nil)
        #expect(snapshot.videoPacketsLost == 3)
        #expect(snapshot.videoKbps == nil)
    }

    @Test func aTeardownDuringTheAudioReadDropsTheWholeTick() async throws {
        // The second of the tick's two reads: the video report is already in, and must not be
        // applied either.
        let held = HeldRead()
        let staleTick = Task {
            await manager.measureStreamStats(
                readVideo: { video(bytes: 1_000, packetsLost: 99) },
                readAudio: { await held.read(audio(bytes: 1_000, packetsLost: 98)) }
            )
        }
        #expect(await waitUntil { held.hasStarted })

        manager.disconnect()
        await held.latch.open()
        await staleTick.value

        #expect(snapshot.videoPacketsLost == nil)
        #expect(snapshot.audioPacketsLost == nil)

        await manager.measureStreamStats(
            readVideo: { video(bytes: 5_000_000, packetsLost: 3) },
            readAudio: { audio(bytes: 900_000, packetsLost: 4) }
        )
        #expect(snapshot.videoPacketsLost == 3)
        #expect(snapshot.audioPacketsLost == 4)
        #expect(snapshot.videoKbps == nil)
        #expect(snapshot.audioKbps == nil)
    }
}

/// Two ticks of one connection whose reads overlap: the one that started first and finished last
/// is dropped, not applied over the newer numbers.
@MainActor
@Suite("Stream stats tick order")
struct StreamStatsTickOrderTests {
    let scratch = ScratchDefaults()
    let manager: WebRTCManager

    init() {
        manager = WebRTCManager(
            audioPreferences: AudioPreferences(defaults: scratch.defaults),
            log: SessionLog(destination: .inMemory())
        )
    }

    private func video(bytes: Int64, packetsLost: Int) -> [String: StatsEntry] {
        ["IT01V": StatsEntry(type: "inbound-rtp", values: [
            "kind": "video",
            "bytesReceived": NSNumber(value: bytes),
            "packetsLost": NSNumber(value: packetsLost),
        ])]
    }

    private var snapshot: StreamTelemetry { manager.telemetry.snapshot }

    @Test func aSlowTickOvertakenByTheNextIsDropped() async throws {
        let held = StreamStatsTests.HeldRead()
        // `statistics()` taking more than the 1 s interval: this tick is still reading when the
        // next one starts.
        let slowTick = Task {
            await manager.measureStreamStats(
                readVideo: { await held.read(video(bytes: 1_000, packetsLost: 7)) },
                readAudio: nil
            )
        }
        #expect(await waitUntil { held.hasStarted })

        await manager.measureStreamStats(readVideo: { video(bytes: 9_000_000, packetsLost: 8) }, readAudio: nil)
        #expect(snapshot.videoPacketsLost == 8)

        await held.latch.open()
        await slowTick.value
        #expect(snapshot.videoPacketsLost == 8, "the older numbers did not replace the newer")

        // The baseline is still the newer tick's: had the slow tick's 1 kB become it, this would
        // show a burst of tens of thousands of kbps.
        try await Task.sleep(for: .milliseconds(200))
        await manager.measureStreamStats(readVideo: { video(bytes: 9_025_000, packetsLost: 8) }, readAudio: nil)
        let kbps = try #require(snapshot.videoKbps)
        #expect(kbps < 10_000)
    }

    @Test func ticksThatFinishInOrderAreAllApplied() async {
        await manager.measureStreamStats(readVideo: { video(bytes: 0, packetsLost: 1) }, readAudio: nil)
        #expect(snapshot.videoPacketsLost == 1)
        await manager.measureStreamStats(readVideo: { video(bytes: 1_000, packetsLost: 2) }, readAudio: nil)
        #expect(snapshot.videoPacketsLost == 2)
    }
}

/// The slow-connection check (`SlowConnectionDetector`): its thresholds, the 5 seconds a problem
/// must last, and the 5 seconds it must be gone, on samples one second apart with made-up dates.
@Suite("Slow connection")
struct SlowConnectionTests {
    let start = Date(timeIntervalSinceReferenceDate: 0)

    private func at(_ seconds: Int) -> Date {
        start.addingTimeInterval(TimeInterval(seconds))
    }

    /// Feeds `sample` once a second, from second `from` through second `through`.
    private func feed(
        _ detector: inout SlowConnectionDetector,
        _ sample: SlowConnectionDetector.Sample,
        from: Int,
        through: Int
    ) {
        for second in from...through {
            detector.add(sample, at: at(second))
        }
    }

    @Test func keysOverTheLimitForFiveSecondsAreSlow() {
        var detector = SlowConnectionDetector()
        let slowKeys = SlowConnectionDetector.Sample(hidRoundTripMs: 340)
        feed(&detector, slowKeys, from: 0, through: 4)
        #expect(!detector.isSlow)
        detector.add(slowKeys, at: at(5))
        #expect(detector.reason == .keys(ms: 340))
        // The figure follows the latest sample while it stays slow.
        detector.add(SlowConnectionDetector.Sample(hidRoundTripMs: 352), at: at(6))
        #expect(detector.reason == .keys(ms: 352))
    }

    @Test func theLimitItselfIsNotSlow() {
        var detector = SlowConnectionDetector()
        feed(&detector, SlowConnectionDetector.Sample(hidRoundTripMs: 150), from: 0, through: 10)
        #expect(!detector.isSlow)
        feed(&detector, SlowConnectionDetector.Sample(videoFps: 15, hdmiFps: 30), from: 11, through: 20)
        #expect(!detector.isSlow)
    }

    @Test func aBreakStartsTheFiveSecondsAgain() {
        var detector = SlowConnectionDetector()
        let slow = SlowConnectionDetector.Sample(hidRoundTripMs: 200)
        feed(&detector, slow, from: 0, through: 3)
        detector.add(SlowConnectionDetector.Sample(hidRoundTripMs: 8), at: at(4))
        feed(&detector, slow, from: 5, through: 9)
        #expect(!detector.isSlow)
        detector.add(slow, at: at(10))
        #expect(detector.isSlow)
    }

    @Test func videoUnderHalfTheHDMIRateIsSlow() {
        var detector = SlowConnectionDetector()
        feed(&detector, SlowConnectionDetector.Sample(videoFps: 12, hdmiFps: 30), from: 0, through: 5)
        #expect(detector.reason == .video(fps: 12, of: 30))
    }

    @Test func anUnknownOrZeroHDMIRateIsNeverSlow() {
        var detector = SlowConnectionDetector()
        feed(&detector, SlowConnectionDetector.Sample(videoFps: 0, hdmiFps: 0), from: 0, through: 10)
        feed(&detector, SlowConnectionDetector.Sample(videoFps: 0, hdmiFps: nil), from: 11, through: 20)
        #expect(!detector.isSlow)
    }

    @Test func lossOverTwoPercentIsSlow() {
        var detector = SlowConnectionDetector()
        // 3 lost for every 97 received: 3%.
        for second in 0...6 {
            detector.add(SlowConnectionDetector.Sample(packetsLost: 3 * second, packetsReceived: 97 * second), at: at(second))
        }
        #expect(detector.reason == .loss(percent: 3))
        #expect(detector.lossFraction.map { abs($0 - 0.03) < 0.0001 } == true)
    }

    @Test func twoPercentLossIsNotSlow() {
        var detector = SlowConnectionDetector()
        for second in 0...10 {
            detector.add(SlowConnectionDetector.Sample(packetsLost: 2 * second, packetsReceived: 98 * second), at: at(second))
        }
        #expect(!detector.isSlow)
    }

    @Test func itClearsOnlyAfterFiveSecondsWithoutAProblem() {
        var detector = SlowConnectionDetector()
        feed(&detector, SlowConnectionDetector.Sample(hidRoundTripMs: 400), from: 0, through: 5)
        #expect(detector.isSlow)
        let healthy = SlowConnectionDetector.Sample(hidRoundTripMs: 8, videoFps: 30, hdmiFps: 30)
        feed(&detector, healthy, from: 6, through: 10)
        #expect(detector.isSlow)
        detector.add(healthy, at: at(11))
        #expect(!detector.isSlow)
    }

    @Test func aProblemDuringTheClearingStartsItAgain() {
        var detector = SlowConnectionDetector()
        feed(&detector, SlowConnectionDetector.Sample(hidRoundTripMs: 400), from: 0, through: 5)
        let healthy = SlowConnectionDetector.Sample(hidRoundTripMs: 8)
        feed(&detector, healthy, from: 6, through: 9)
        detector.add(SlowConnectionDetector.Sample(videoFps: 5, hdmiFps: 60), at: at(10))
        #expect(detector.reason == .video(fps: 5, of: 60))
        feed(&detector, healthy, from: 11, through: 15)
        #expect(detector.isSlow)
        detector.add(healthy, at: at(16))
        #expect(!detector.isSlow)
    }

    @Test func keysComeFirstWhenSeveralHold() {
        var detector = SlowConnectionDetector()
        feed(&detector, SlowConnectionDetector.Sample(hidRoundTripMs: 300, videoFps: 5, hdmiFps: 30), from: 0, through: 5)
        #expect(detector.reason == .keys(ms: 300))
    }

    @Test func lossIsMeasuredOverTheLastFiveSeconds() {
        var window = PacketLossWindow()
        #expect(window.add(lost: 0, received: 0, at: at(0)) == nil)
        // A burst: 10 lost of 100.
        #expect(window.add(lost: 10, received: 90, at: at(1)) == 0.1)
        // Then clean for five seconds: the burst falls out of the window.
        for second in 2...6 {
            _ = window.add(lost: 10, received: 90 + 100 * (second - 1), at: at(second))
        }
        #expect(window.add(lost: 10, received: 690, at: at(7)) == 0)
        // A new connection's counters start again.
        #expect(window.add(lost: 0, received: 5, at: at(8)) == nil)
        // Nothing known, nothing measured.
        #expect(window.add(lost: nil, received: 10, at: at(9)) == nil)
    }

    @MainActor
    @Test func theModelPublishesOnlyChanges() {
        let model = ConnectionHealthModel()
        for second in 0...5 {
            model.add(SlowConnectionDetector.Sample(hidRoundTripMs: 200, packetsLost: 0, packetsReceived: 100 * second), at: at(second))
        }
        #expect(model.slowReason == .keys(ms: 200))
        #expect(model.lossPercent == 0)
        // Stopping forgets the slow spell.
        model.setMeasuring(false)
        #expect(model.slowReason == nil)
        #expect(model.lossPercent == nil)
    }
}

/// The video's phase as the title, the notice and the menu-bar icon tell it.
@Suite("Stream phase and notices")
struct StreamPhaseTests {
    @Test func thePhaseFollowsTheStream() {
        let attempt = ReconnectAttempt(number: 2, of: 4)
        func phase(
            connected: Bool = false,
            connecting: Bool = false,
            ever: Bool = false,
            stalled: Bool = false,
            noSignal: Bool = false,
            attempt: ReconnectAttempt? = nil
        ) -> StreamPhase {
            StreamPhase.of(
                isConnected: connected,
                isConnecting: connecting,
                hasEverConnected: ever,
                isStalled: stalled,
                isTargetSignalLost: noSignal,
                reconnectAttempt: attempt
            )
        }
        #expect(phase() == .live)
        #expect(phase(connected: true, ever: true) == .live)
        #expect(phase(connecting: true) == .connecting)
        #expect(phase(ever: true) == .reconnecting(nil))
        // Each retry's connect starts the stream afresh; the attempt says it is a reconnect.
        #expect(phase(connecting: true, attempt: attempt) == .reconnecting(attempt))
        #expect(phase(connected: true, ever: true, stalled: true) == .reconnecting(nil))
        // No signal from the target: the session is kept, nothing is reconnected.
        #expect(phase(connected: true, ever: true, stalled: true, noSignal: true) == .live)
    }

    @Test func theNoticeSaysWhatIsWrong() {
        #expect(ConnectionNotice.make(phase: .live, slowReason: nil) == nil)
        #expect(ConnectionNotice.make(phase: .connecting, slowReason: nil) == nil)
        #expect(ConnectionNotice.make(phase: .live, slowReason: .keys(ms: 340))
                == ConnectionNotice(text: "Slow connection: keys take 340 ms", tone: .warning))
        #expect(ConnectionNotice.make(phase: .live, slowReason: .video(fps: 12, of: 30))?.text
                == "Slow connection: video at 12 of 30 fps")
        #expect(ConnectionNotice.make(phase: .live, slowReason: .loss(percent: 3))?.text
                == "Slow connection: 3% of video lost")
        #expect(ConnectionNotice.make(phase: .reconnecting(ReconnectAttempt(number: 2, of: 4)), slowReason: nil)
                == ConnectionNotice(text: "Connection lost · reconnecting (retry 2 of 4)", tone: .error))
        // Before the retries start and after they give up.
        #expect(ConnectionNotice.make(phase: .reconnecting(nil), slowReason: .keys(ms: 340))
                == ConnectionNotice(text: "Connection lost", tone: .error))
    }

    @Test func theStatsDisplayHasThreeLines() {
        var telemetry = StreamTelemetry.empty
        #expect(StreamStatsOverlay.lines(telemetry: telemetry, lossPercent: nil)
                == ["Keys —", "Video — kbps · — fps", "Lost —"])
        telemetry.hidRoundTripMs = 8
        telemetry.videoKbps = 455
        telemetry.videoFps = 30
        #expect(StreamStatsOverlay.lines(telemetry: telemetry, lossPercent: 0)
                == ["Keys 8 ms", "Video 455 kbps · 30 fps", "Lost 0%"])
        #expect(StreamStatsOverlay.showStatsKey == "overlook.view.showStats")
        #expect(StreamStatsOverlay.menuTitle == "Show Stats")
    }

    @Test func theMenuBarIconTakesTheWorstConnection() {
        #expect(StatusMenuModel.Health(phase: .live, slowReason: nil) == .good)
        #expect(StatusMenuModel.Health(phase: .live, slowReason: .keys(ms: 200)) == .slow)
        #expect(StatusMenuModel.Health(phase: .reconnecting(nil), slowReason: nil) == .lost)
        #expect(StatusMenuModel.Health(phase: .connecting, slowReason: nil) == .good)
    }
}
