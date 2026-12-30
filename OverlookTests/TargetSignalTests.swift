import Foundation
import Testing
@testable import Overlook

/// The decision a stall makes from the KVM's HDMI input, on its own: no timers, no device.
@Suite("Target signal watch")
struct TargetSignalWatchTests {
    @Test func aPushedOfflineSourceWaitsWithoutAsking() {
        var watch = TargetSignalWatch()
        #expect(watch.stallDetected(pushedOnline: false) == .waitForSignal)
        #expect(watch.isSignalLost)
    }

    @Test func otherwiseTheDeviceIsAsked() {
        for pushed in [true, nil] as [Bool?] {
            var watch = TargetSignalWatch()
            #expect(watch.stallDetected(pushedOnline: pushed) == .query)
            #expect(watch.phase == .checking)
            #expect(!watch.isSignalLost)
        }
    }

    @Test func anOfflineAnswerWaitsAndAnythingElseReconnects() {
        var offline = TargetSignalWatch()
        _ = offline.stallDetected(pushedOnline: nil)
        #expect(offline.queryAnswered(online: false) == .waitForSignal)
        #expect(offline.isSignalLost)

        for answer in [true, nil] as [Bool?] {
            var watch = TargetSignalWatch()
            _ = watch.stallDetected(pushedOnline: nil)
            #expect(watch.queryAnswered(online: answer) == .reconnect)
            #expect(watch.phase == .idle)
        }
    }

    @Test func aSecondStallWhileOneIsHandledDoesNothing() {
        var watch = TargetSignalWatch()
        _ = watch.stallDetected(pushedOnline: false)
        #expect(watch.stallDetected(pushedOnline: true) == .nothing)
        #expect(watch.isSignalLost)
    }

    @Test func framesAfterTheSignalReturnsRecover() {
        var watch = TargetSignalWatch()
        _ = watch.stallDetected(pushedOnline: false)
        #expect(watch.sourceReported(online: true, now: 100) == .signalReturned)
        #expect(watch.tick(now: 101, framesFlowing: true) == .recovered)
        #expect(watch.phase == .idle)
    }

    @Test func noFramesForTheGraceRestartsVideoOnce() {
        var watch = TargetSignalWatch()
        _ = watch.stallDetected(pushedOnline: false)
        _ = watch.sourceReported(online: true, now: 100)
        #expect(watch.tick(now: 101, framesFlowing: false) == .nothing)
        #expect(watch.tick(now: 102.9, framesFlowing: false) == .nothing)
        #expect(watch.tick(now: 103, framesFlowing: false) == .restartVideo)
        #expect(watch.tick(now: 104, framesFlowing: false) == .nothing)
        #expect(watch.tick(now: 110, framesFlowing: false) == .nothing)
    }

    @Test func aSourceThatGoesOfflineAgainKeepsWaiting() {
        var watch = TargetSignalWatch()
        _ = watch.stallDetected(pushedOnline: false)
        _ = watch.sourceReported(online: true, now: 100)
        #expect(watch.sourceReported(online: false, now: 101) == .signalLostAgain)
        #expect(watch.tick(now: 200, framesFlowing: false) == .nothing)
        #expect(watch.phase == .waiting)
    }

    @Test func aTargetLeftOffWaitsForever() {
        var watch = TargetSignalWatch()
        _ = watch.stallDetected(pushedOnline: false)
        for second in 0..<600 {
            #expect(watch.tick(now: TimeInterval(second), framesFlowing: false) == .nothing)
            #expect(watch.sourceReported(online: false, now: TimeInterval(second)) == .nothing)
        }
        #expect(watch.phase == .waiting)
    }

    @Test func reportsWhileNoStallIsHandledChangeNothing() {
        var watch = TargetSignalWatch()
        #expect(watch.sourceReported(online: true, now: 1) == .nothing)
        #expect(watch.sourceReported(online: false, now: 1) == .nothing)
        #expect(watch.tick(now: 1, framesFlowing: false) == .nothing)
        #expect(watch.phase == .idle)
    }

    @Test func videoBackWhileTheDeviceIsAskedEndsTheStall() {
        var watch = TargetSignalWatch()
        _ = watch.stallDetected(pushedOnline: nil)
        #expect(watch.tick(now: 1, framesFlowing: true) == .recovered)
        // The answer that arrives after that changes nothing.
        #expect(watch.queryAnswered(online: false) == .nothing)
        #expect(watch.phase == .idle)
    }
}

@Suite("Target source reads")
struct TargetSourceReadTests {
    @Test func apiStreamerSaysWhetherTheSourceIsOnline() throws {
        let json = #"""
        {"ok": true, "result": {"streamer": {"source": {"online": false,
            "resolution": {"width": 1920, "height": 1080}, "captured_fps": 0}}}}
        """#
        let state = try JSONDecoder().decode(GLKVMResponse<GLKVMStreamerState>.self, from: Data(json.utf8)).result
        #expect(state.source == TargetSourceState(online: false, resolution: "1920x1080"))
    }

    /// GL.iNet keeps `online` true with the target off (seen on an RM1PE, 2026-12-30).
    @Test(arguments: [
        (#""hdmi": {"signal": false}, "source": {"online": true}"#, false),
        (#""source": {"online": true, "real_resolution": "no_signal"}"#, false),
        (#""source": {"online": true, "real_resolution": "no_cable"}"#, false),
        (#""hdmi": {"signal": true}, "source": {"online": true, "real_resolution": "1920x1080"}"#, true),
        (#""source": {"online": true}"#, true),
    ])
    func noHDMISignalIsOfflineWhateverOnlineSays(keys: String, online: Bool) throws {
        let json = #"{"ok": true, "result": {"streamer": {"# + keys + "}}}"
        let state = try JSONDecoder().decode(GLKVMResponse<GLKVMStreamerState>.self, from: Data(json.utf8)).result
        #expect(state.source.online == online)
    }

    @Test func aStoppedPipelineIsUnknown() throws {
        let json = #"{"ok": true, "result": {"streamer": null}}"#
        let state = try JSONDecoder().decode(GLKVMResponse<GLKVMStreamerState>.self, from: Data(json.utf8)).result
        #expect(state.source == TargetSourceState())
    }

    @MainActor
    @Test func aSlowReadRunsOutOfTime() async {
        let result = await TargetSourceQuery.read({
            try await Task.sleep(nanoseconds: 5_000_000_000)
            return TargetSourceState(online: false)
        }, timeout: 0.1)
        #expect(result.online == nil)
        if case .answered = result { Issue.record("a read past its deadline must not count as an answer") }
    }

    @MainActor
    @Test func aFailedReadIsUnknown() async {
        let result = await TargetSourceQuery.read({ throw TargetSourceReadError.noClient })
        #expect(result == .failed(TargetSourceReadError.noClient.localizedDescription))
    }
}

/// `streamer` events are partial: a key an event leaves out keeps its value.
@MainActor
@Suite("HDMI state from streamer events")
struct StreamerEventTests {
    let scratch = ScratchDefaults()
    let manager: WebRTCManager
    let input: InputManager

    init() {
        let log = SessionLog(destination: .inMemory())
        manager = WebRTCManager(audioPreferences: AudioPreferences(defaults: scratch.defaults), log: log)
        input = InputManager(defaults: scratch.defaults, log: log)
        input.setup(with: manager)
    }

    private func streamer(_ streamer: JSONValue) -> GLKVMWebSocketEvent {
        GLKVMWebSocketEvent(eventType: "streamer", event: .object(["streamer": streamer]))
    }

    private func source(_ keys: [String: JSONValue]) -> GLKVMWebSocketEvent {
        streamer(.object(["source": .object(keys)]))
    }

    private var snapshot: StreamTelemetry { manager.telemetry.snapshot }

    @Test func aPartialEventKeepsWhatItLeavesOut() {
        input.handleDeviceEvent(source([
            "online": .bool(true),
            "resolution": .object(["width": .int(1920), "height": .int(1080)]),
            "captured_fps": .int(60),
        ]))
        #expect(snapshot.hdmiOnline == true)
        #expect(snapshot.hdmiResolution == "1920x1080")

        // Only the frame rate changed.
        input.handleDeviceEvent(source(["captured_fps": .int(30)]))
        #expect(snapshot.hdmiOnline == true)
        #expect(snapshot.hdmiResolution == "1920x1080")
        #expect(snapshot.hdmiCapturedFps == 30)

        // Something other than the source changed.
        input.handleDeviceEvent(streamer(.object(["encoder": .object(["quality": .int(80)])])))
        #expect(snapshot.hdmiOnline == true)
        #expect(snapshot.hdmiResolution == "1920x1080")
        #expect(snapshot.hdmiCapturedFps == 30)
    }

    @Test func offlineIsKeptUntilTheSourceSaysOtherwise() {
        input.handleDeviceEvent(source(["online": .bool(false)]))
        input.handleDeviceEvent(source(["captured_fps": .int(0)]))
        #expect(snapshot.hdmiOnline == false)
        input.handleDeviceEvent(source(["online": .bool(true)]))
        #expect(snapshot.hdmiOnline == true)
    }

    @Test func theSignalComesAndGoesInEventsOfItsOwn() {
        input.handleDeviceEvent(source(["online": .bool(true)]))
        #expect(snapshot.hdmiOnline == true)
        input.handleDeviceEvent(streamer(.object(["hdmi": .object(["signal": .bool(false)])])))
        #expect(snapshot.hdmiOnline == false)
        input.handleDeviceEvent(source(["online": .bool(true)]))
        #expect(snapshot.hdmiOnline == false)
        input.handleDeviceEvent(streamer(.object(["hdmi": .object(["signal": .bool(true)])])))
        #expect(snapshot.hdmiOnline == true)
    }

    /// The connect of 2026-12-30: ICE up, `online` true, the target off and no frame ever.
    @Test func aTargetThatIsOffIsNoSignalAndNotAReconnect() {
        manager.isConnected = true
        manager.connectedIceTime = 0
        var reconnects: [String] = []
        manager.startStallReconnect = { reconnects.append($0); return true }
        input.handleDeviceEvent(streamer(.object([
            "hdmi": .object(["signal": .bool(false)]),
            "source": .object(["online": .bool(true), "real_resolution": .string("no_signal")]),
        ])))
        manager.streamHealthTick(now: 6, lastFrame: nil)
        #expect(manager.isTargetSignalLost)
        #expect(reconnects.isEmpty)
    }

    @Test func aStoppedPipelineClearsTheState() {
        input.handleDeviceEvent(source([
            "online": .bool(true),
            "resolution": .object(["width": .int(1280), "height": .int(720)]),
        ]))
        input.handleDeviceEvent(streamer(.null))
        #expect(snapshot.hdmiOnline == nil)
        #expect(snapshot.hdmiResolution == nil)
    }

    @Test func aPushedReturnReachesTheStream() {
        manager.isConnected = true
        var reconnects: [String] = []
        manager.startStallReconnect = { reconnects.append($0); return true }
        input.handleDeviceEvent(source(["online": .bool(false)]))
        manager.streamHealthTick(now: 10, lastFrame: 6)
        #expect(manager.isTargetSignalLost)

        input.handleDeviceEvent(source(["online": .bool(true)]))
        manager.streamHealthTick(now: 11, lastFrame: 10.5)
        #expect(!manager.isTargetSignalLost)
        #expect(!manager.isStreamStalled)
        #expect(reconnects.isEmpty)
    }
}

/// The stream's stall handling with the HDMI input in the picture, driven one health tick at a
/// time. The stall's reconnect is recorded rather than run.
@MainActor
@Suite("Stall with the target's signal")
struct TargetSignalStallTests {
    let scratch = ScratchDefaults()
    let manager: WebRTCManager
    let recorder: ReconnectRecorder

    @MainActor
    final class ReconnectRecorder {
        var reasons: [String] = []
    }

    init() {
        manager = WebRTCManager(
            audioPreferences: AudioPreferences(defaults: scratch.defaults),
            log: SessionLog(destination: .inMemory())
        )
        manager.isConnected = true
        let recorder = ReconnectRecorder()
        self.recorder = recorder
        manager.startStallReconnect = { reason in
            recorder.reasons.append(reason)
            return true
        }
    }

    /// A tick 4 s after the last frame: past the 3 s stall threshold.
    private func stall(at now: CFTimeInterval = 10) {
        manager.streamHealthTick(now: now, lastFrame: now - 4)
    }

    private func settleQuery() async {
        await manager.targetSourceQueryTask?.value
    }

    @Test func aPushedOfflineSourceKeepsTheSession() {
        manager.telemetry.update { $0.hdmiOnline = false }
        stall()
        #expect(manager.isTargetSignalLost)
        #expect(manager.isStreamStalled)
        #expect(manager.lastDisconnectReason == nil)
        #expect(recorder.reasons.isEmpty)
        #expect(manager.consecutiveStallReconnects == 0)
        #expect(manager.telemetry.snapshot.sessionReconnectCount == 0)
    }

    @Test func anOfflineAnswerKeepsTheSession() async {
        manager.readTargetSource = { TargetSourceState(online: false) }
        stall()
        #expect(!manager.isTargetSignalLost)
        await settleQuery()
        #expect(manager.isTargetSignalLost)
        #expect(recorder.reasons.isEmpty)
        #expect(manager.consecutiveStallReconnects == 0)
    }

    @Test func noFirstFrameAsksToo() async {
        manager.readTargetSource = { TargetSourceState(online: false) }
        manager.connectedIceTime = 0
        manager.streamHealthTick(now: 6, lastFrame: nil)
        await settleQuery()
        #expect(manager.isTargetSignalLost)
        #expect(recorder.reasons.isEmpty)
    }

    @Test func anOnlineSourceReconnectsAsBefore() async {
        manager.readTargetSource = { TargetSourceState(online: true, resolution: "1920x1080") }
        stall()
        await settleQuery()
        #expect(!manager.isTargetSignalLost)
        #expect(recorder.reasons == ["Video stream stalled"])
        #expect(manager.consecutiveStallReconnects == 1)
        #expect(manager.lastDisconnectReason == "Video stream stalled")
    }

    @Test func anUnknownSourceReconnectsAsBefore() async {
        manager.readTargetSource = { TargetSourceState() }
        stall()
        await settleQuery()
        #expect(recorder.reasons == ["Video stream stalled"])
        #expect(manager.consecutiveStallReconnects == 1)
    }

    @Test func aFailedReadReconnectsAsBefore() async {
        manager.readTargetSource = { throw TargetSourceReadError.noClient }
        stall()
        await settleQuery()
        #expect(recorder.reasons == ["Video stream stalled"])
        #expect(manager.consecutiveStallReconnects == 1)
    }

    @Test func noReaderReconnectsAsBefore() {
        stall()
        #expect(recorder.reasons == ["Video stream stalled"])
        #expect(manager.consecutiveStallReconnects == 1)
    }

    @Test func theSignalReturningWithFramesRecovers() {
        manager.telemetry.update { $0.hdmiOnline = false }
        stall(at: 10)
        manager.noteTargetSourceReport(online: true, origin: "test", now: 20)
        #expect(manager.isTargetSignalLost)
        manager.streamHealthTick(now: 21, lastFrame: 20.5)
        #expect(!manager.isTargetSignalLost)
        #expect(!manager.isStreamStalled)
        #expect(manager.lastDisconnectReason == nil)
        #expect(recorder.reasons.isEmpty)
    }

    @Test func theSignalReturningWithoutFramesRestartsVideoOnceOutsideTheBudget() {
        manager.telemetry.update { $0.hdmiOnline = false }
        stall(at: 10)
        manager.noteTargetSourceReport(online: true, origin: "test", now: 20)
        manager.streamHealthTick(now: 21, lastFrame: 6)
        #expect(recorder.reasons.isEmpty)
        manager.streamHealthTick(now: 23, lastFrame: 6)
        #expect(recorder.reasons == ["Target signal returned; restarting video"])
        #expect(manager.consecutiveStallReconnects == 0)
        #expect(!manager.isTargetSignalLost)
        // Nothing more while that reconnect runs.
        manager.streamHealthTick(now: 24, lastFrame: 6)
        manager.streamHealthTick(now: 30, lastFrame: 6)
        #expect(recorder.reasons.count == 1)
    }

    @Test func aTargetLeftOffNeverReconnects() {
        manager.telemetry.update { $0.hdmiOnline = false }
        for second in 10..<200 {
            manager.streamHealthTick(now: CFTimeInterval(second), lastFrame: 6)
        }
        #expect(manager.isTargetSignalLost)
        #expect(recorder.reasons.isEmpty)
        #expect(manager.consecutiveStallReconnects == 0)
    }

    @Test func aDisconnectLeavesTheNoSignalState() {
        manager.telemetry.update { $0.hdmiOnline = false }
        stall()
        manager.disconnect()
        #expect(!manager.isTargetSignalLost)
    }
}

/// Connecting to a KVM whose target is off: Janus has no video to send, so ICE never connects and
/// there is never a stall to notice.
@MainActor
@Suite("Connecting to a target without signal")
struct ConnectWithoutSignalTests {
    let scratch = ScratchDefaults()
    let manager: WebRTCManager

    init() {
        manager = WebRTCManager(
            audioPreferences: AudioPreferences(defaults: scratch.defaults),
            log: SessionLog(destination: .inMemory())
        )
        manager.isConnecting = true
        manager.streamHealthTick(now: 10, lastFrame: nil)
    }

    @Test func aPushedOfflineSourceSaysNoSignalAfterTheGrace() {
        manager.telemetry.update { $0.hdmiOnline = false }
        manager.streamHealthTick(now: 12, lastFrame: nil)
        #expect(manager.isConnecting)
        #expect(!manager.isTargetSignalLost)

        manager.streamHealthTick(now: 16, lastFrame: nil)
        #expect(manager.isTargetSignalLost)
        #expect(!manager.isConnecting)
    }

    @Test func anUnknownSourceIsAskedAbout() async {
        manager.readTargetSource = { TargetSourceState(online: false) }
        manager.streamHealthTick(now: 16, lastFrame: nil)
        await manager.targetSourceQueryTask?.value
        #expect(manager.isTargetSignalLost)
        #expect(!manager.isConnecting)
    }

    @Test func anOnlineOrUnreadableSourceKeepsConnecting() async {
        manager.readTargetSource = { throw TargetSourceReadError.noClient }
        manager.streamHealthTick(now: 16, lastFrame: nil)
        await manager.targetSourceQueryTask?.value
        #expect(manager.isConnecting)

        manager.telemetry.update { $0.hdmiOnline = true }
        manager.streamHealthTick(now: 17, lastFrame: nil)
        #expect(manager.isConnecting)
        #expect(!manager.isTargetSignalLost)
    }

    @Test func theTargetStartingBringsTheVideoUp() {
        var reconnects: [String] = []
        manager.startStallReconnect = { reconnects.append($0); return true }
        manager.telemetry.update { $0.hdmiOnline = false }
        manager.streamHealthTick(now: 16, lastFrame: nil)
        for second in 17..<100 {
            manager.streamHealthTick(now: CFTimeInterval(second), lastFrame: nil)
        }
        #expect(manager.isTargetSignalLost)
        #expect(reconnects.isEmpty)

        manager.noteTargetSourceReport(online: true, origin: "test", now: 100)
        manager.streamHealthTick(now: 103, lastFrame: nil)
        #expect(reconnects == ["Target signal returned; restarting video"])
        #expect(!manager.isTargetSignalLost)
    }
}
