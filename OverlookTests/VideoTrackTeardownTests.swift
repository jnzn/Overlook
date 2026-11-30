import Foundation
import QuartzCore
import CoreVideo
import AppKit
import simd
import Testing
@testable import Overlook

/// Stands in for a connection's `RTCVideoTrack`, which only a peer connection factory can make
/// and which does not say which renderers it has. Records every renderer added and removed.
final class FakeVideoTrack: VideoRendererHost {
    private(set) var added: [RTCVideoRenderer] = []
    private(set) var removed: [RTCVideoRenderer] = []

    /// The renderers still on the track.
    var current: [RTCVideoRenderer] {
        added.filter { renderer in !removed.contains { $0 === renderer } }
    }

    /// The manager's relay among the renderers added.
    var relay: VideoFrameRelay? {
        added.lazy.compactMap { $0 as? VideoFrameRelay }.first
    }

    /// The manager's video view drawer among the renderers added.
    var drawer: VideoViewDrawer? {
        added.lazy.compactMap { $0 as? VideoViewDrawer }.first
    }

    func add(_ renderer: RTCVideoRenderer) {
        added.append(renderer)
    }

    func remove(_ renderer: RTCVideoRenderer) {
        removed.append(renderer)
    }
}

private func makeFrame() -> RTCVideoFrame {
    RTCVideoFrame(buffer: RTCI420Buffer(width: 2, height: 2), rotation: ._0, timeStampNs: 0)
}

/// Waits until the work already queued on the main queue has run.
@MainActor
private func runQueuedMainWork() async {
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
}

/// What the manager hangs on a connection's video track, and what a late frame from an old
/// track can still do. The track is a stand-in; frames are real `RTCVideoFrame`s delivered the
/// way libwebrtc delivers them, through the renderer the manager added.
@MainActor
@Suite("Video track teardown")
struct VideoTrackTeardownTests {
    let scratch = ScratchDefaults()
    let manager: WebRTCManager

    init() {
        manager = WebRTCManager(
            audioPreferences: AudioPreferences(defaults: scratch.defaults),
            log: SessionLog(destination: .inMemory())
        )
    }

    @Test func aTrackGetsADrawerForTheVideoViewAndTheManagersRelay() throws {
        let track = FakeVideoTrack()
        manager.attachVideoTrack(track)

        #expect(track.current.count == 2)
        #expect(track.relay != nil)
        let view = try #require(manager.videoView)
        let drawer = try #require(track.drawer)
        #expect(drawer.videoView === view)
    }

    @Test func aFrameInAWindowIsDrawnToTheScreenOnceAtItsOwnSize() async throws {
        try #require(VideoFrameView.isMetalAvailable)
        let view = try #require(manager.videoView)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.contentView = nil
            window.close()
        }
        window.contentView = view
        let track = FakeVideoTrack()
        manager.attachVideoTrack(track)
        let drawer = try #require(track.drawer)

        drawer.renderFrame(RTCVideoFrame(buffer: RTCI420Buffer(width: 64, height: 36), rotation: ._0, timeStampNs: 0))
        await runQueuedMainWork()

        #expect(view.drawnFrames == 1)
        #expect(view.metalLayer?.drawableSize == CGSize(width: 64, height: 36))
    }

    @Test func aViewInNoWindowDrawsNothingUntilItIsPutInOne() async throws {
        try #require(VideoFrameView.isMetalAvailable)
        let view = try #require(manager.videoView)
        let track = FakeVideoTrack()
        manager.attachVideoTrack(track)
        let drawer = try #require(track.drawer)

        drawer.renderFrame(makeFrame())
        await runQueuedMainWork()
        #expect(drawer.drawCount == 1)
        #expect(view.drawnFrames == 0)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.contentView = nil
            window.close()
        }
        window.contentView = view
        #expect(view.drawnFrames == 1)
    }

    @Test func aFrameIsDrawnOnce() async throws {
        let track = FakeVideoTrack()
        manager.attachVideoTrack(track)
        let drawer = try #require(track.drawer)

        drawer.renderFrame(makeFrame())
        await runQueuedMainWork()

        #expect(drawer.drawCount == 1)
    }

    @Test func framesFasterThanTheMainThreadAreOneDraw() async throws {
        let track = FakeVideoTrack()
        manager.attachVideoTrack(track)
        let drawer = try #require(track.drawer)

        for _ in 0..<5 { drawer.renderFrame(makeFrame()) }
        await runQueuedMainWork()

        #expect(drawer.drawCount == 1)
    }

    @Test func aHiddenWindowDrawsNothingThenTheLatestFrameOnceShown() async throws {
        let track = FakeVideoTrack()
        manager.attachVideoTrack(track)
        let drawer = try #require(track.drawer)

        manager.setVideoVisible(false)
        for _ in 0..<3 { drawer.renderFrame(makeFrame()) }
        await runQueuedMainWork()
        #expect(drawer.drawCount == 0)

        manager.setVideoVisible(true)
        #expect(drawer.drawCount == 1)
        drawer.renderFrame(makeFrame())
        await runQueuedMainWork()
        #expect(drawer.drawCount == 2)
    }

    @Test func aDrawScheduledBeforeHidingIsDropped() async throws {
        let track = FakeVideoTrack()
        manager.attachVideoTrack(track)
        let drawer = try #require(track.drawer)

        drawer.renderFrame(makeFrame())
        manager.setVideoVisible(false)
        await runQueuedMainWork()

        #expect(drawer.drawCount == 0)
    }

    @Test func aTrackAttachedWhileHiddenStartsHidden() async throws {
        manager.setVideoVisible(false)
        let track = FakeVideoTrack()
        manager.attachVideoTrack(track)
        let drawer = try #require(track.drawer)

        drawer.renderFrame(makeFrame())
        await runQueuedMainWork()
        #expect(drawer.drawCount == 0)

        manager.setVideoVisible(true)
        #expect(drawer.drawCount == 1)
    }

    @Test func showingWithNoFrameYetDrawsNothing() async throws {
        let track = FakeVideoTrack()
        manager.attachVideoTrack(track)
        let drawer = try #require(track.drawer)

        manager.setVideoVisible(false)
        manager.setVideoVisible(true)

        #expect(drawer.drawCount == 0)
    }

    @Test func aRetiredDrawerDrawsNothing() async throws {
        let old = FakeVideoTrack()
        manager.attachVideoTrack(old)
        let oldDrawer = try #require(old.drawer)
        manager.attachVideoTrack(FakeVideoTrack())  // the next connection's track

        oldDrawer.renderFrame(makeFrame())
        await runQueuedMainWork()

        #expect(oldDrawer.drawCount == 0)
    }

    @Test func replacingTheTrackTakesEveryRendererOffTheOldOne() {
        let old = FakeVideoTrack()
        let new = FakeVideoTrack()
        manager.attachVideoTrack(old)
        let addedToOld = old.added

        manager.attachVideoTrack(new)

        #expect(old.current.isEmpty)
        #expect(old.removed.count == addedToOld.count)
        #expect(new.current.count == 2)
        #expect(new.relay !== old.relay)
    }

    @Test func ocrReadsTheLatestFrameWhenItNeedsIt() throws {
        // OCR used to have a copy of the frame published 12 times a second; it now reads the one
        // the capture hub keeps, and only when it runs.
        let track = FakeVideoTrack()
        manager.attachVideoTrack(track)
        #expect(manager.latestPixelBuffer() == nil)
        #expect(manager.latestFrameSize == nil)

        try #require(track.relay).renderFrame(makeFrame())

        let buffer = try #require(manager.latestPixelBuffer())
        #expect(CVPixelBufferGetWidth(buffer) == 2)
        #expect(manager.latestFrameSize == CGSize(width: 2, height: 2))

        manager.disconnect()
        #expect(manager.latestPixelBuffer() == nil)
    }

    @Test func aTeardownTakesEveryRendererOffTheTrack() {
        // The bug this guards: the manager and the video view stayed on the old track for good.
        let track = FakeVideoTrack()
        manager.attachVideoTrack(track)

        manager.disconnect()

        #expect(track.current.isEmpty)
        #expect(track.removed.count == 2)
    }

    @Test func aFrameFromTheOldTrackDoesNotCountForTheNextConnection() throws {
        let old = FakeVideoTrack()
        manager.attachVideoTrack(old)
        let oldRelay = try #require(old.relay)
        oldRelay.renderFrame(makeFrame())
        #expect(manager.lastVideoFrameTimestamp != nil)
        #expect(manager.captureHub.latestFrame != nil)

        manager.disconnect()
        #expect(manager.lastVideoFrameTimestamp == nil)

        let new = FakeVideoTrack()
        manager.attachVideoTrack(new)  // the next connection's track
        oldRelay.renderFrame(makeFrame())
        oldRelay.setSize(CGSize(width: 1920, height: 1080))

        #expect(manager.lastVideoFrameTimestamp == nil)
        #expect(manager.captureHub.latestFrame == nil)

        let newRelay = try #require(new.relay)
        newRelay.renderFrame(makeFrame())
        #expect(manager.lastVideoFrameTimestamp != nil)
    }

    @Test func aFrameRateFromBeforeATeardownIsNotPublishedAfterIt() async throws {
        // A frame handled just before the teardown queues its frame rate for the main actor; that
        // work runs after the teardown has cleared the stats.
        let track = FakeVideoTrack()
        manager.attachVideoTrack(track)
        let relay = try #require(track.relay)
        relay.renderFrame(makeFrame())
        try await Task.sleep(for: .milliseconds(550))
        relay.renderFrame(makeFrame())  // a rate is due: queued for the main actor
        manager.disconnect()            // before the main actor gets to it

        try await Task.sleep(for: .milliseconds(100))
        #expect(manager.telemetry.snapshot.videoFps == nil)
    }

    @Test func aCurrentTracksFrameRateIsPublished() async throws {
        let track = FakeVideoTrack()
        manager.attachVideoTrack(track)
        let relay = try #require(track.relay)
        relay.renderFrame(makeFrame())
        try await Task.sleep(for: .milliseconds(550))
        relay.renderFrame(makeFrame())

        #expect(await waitUntil { manager.telemetry.snapshot.videoFps != nil })
    }

    @Test func theSizeOfACurrentTracksVideoIsPublished() async throws {
        let track = FakeVideoTrack()
        manager.attachVideoTrack(track)
        try #require(track.relay).setSize(CGSize(width: 1280, height: 720))
        #expect(await waitUntil { manager.videoSize == CGSize(width: 1280, height: 720) })
    }
}

/// Frame arrivals, counted for one connection at a time.
@Suite("Video frame meter")
struct VideoFrameMeterTests {
    @Test func aFrameFromAnotherConnectionIsNotCounted() {
        let meter = VideoFrameMeter()
        meter.reset(generation: 1)
        #expect(meter.record(at: 10, generation: 1) != nil)
        #expect(meter.lastFrameTime == 10)

        meter.reset(generation: 2)
        #expect(meter.lastFrameTime == nil)
        // In flight from connection 1's track when connection 2 took over.
        #expect(meter.record(at: 11, generation: 1) == nil)
        #expect(meter.lastFrameTime == nil)

        #expect(meter.record(at: 12, generation: 2) != nil)
        #expect(meter.lastFrameTime == 12)
    }

    @Test func theFrameRateIsPublishedAboutEveryHalfSecond() {
        let meter = VideoFrameMeter()
        meter.reset(generation: 1)
        var published: [Int] = []
        for index in 0...30 {
            let tick = meter.record(at: 100 + Double(index) / 30, generation: 1)
            if let fps = tick?.fps { published.append(fps) }
        }
        // 31 frames at 30 fps over one second: a rate at 0.5 s and at 1.0 s.
        #expect(published.count == 2)
        #expect(published.allSatisfy { (28...32).contains($0) })
    }

}

/// What the video view draws: the decoder's NV12 buffer with its crop and turn, and the colour
/// conversion it asks for.
@Suite("Video frame drawing")
struct VideoFrameDrawingTests {
    private func nv12(width: Int, height: Int, fullRange: Bool = false) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let format = fullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        #expect(CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attributes, &buffer) == kCVReturnSuccess)
        return try #require(buffer)
    }

    @Test func aDecodersBufferIsDrawnAsItIsWithItsCrop() throws {
        let buffer = try nv12(width: 1920, height: 1088)
        let cropped = RTCCVPixelBuffer(pixelBuffer: buffer, adaptedWidth: 1920, adaptedHeight: 1080, cropWidth: 1920, cropHeight: 1080, cropX: 0, cropY: 0)
        let frame = try #require(DrawableVideoFrame(RTCVideoFrame(buffer: cropped, rotation: ._0, timeStampNs: 0)))

        #expect(frame.pixelBuffer === buffer)
        #expect(frame.crop == CGRect(x: 0, y: 0, width: 1920, height: 1080))
        #expect(frame.displaySize == CGSize(width: 1920, height: 1080))
    }

    @Test func aQuarterTurnSwapsTheSize() throws {
        let buffer = try nv12(width: 640, height: 480)
        let frame = try #require(DrawableVideoFrame(RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: buffer), rotation: ._90, timeStampNs: 0)))
        #expect(frame.quarterTurns == 1)
        #expect(frame.displaySize == CGSize(width: 480, height: 640))
    }

    @Test func anI420FrameIsCopiedIntoNV12() throws {
        let frame = try #require(DrawableVideoFrame(RTCVideoFrame(buffer: RTCI420Buffer(width: 4, height: 2), rotation: ._0, timeStampNs: 0)))
        #expect(DrawableVideoFrame.isNV12(frame.pixelBuffer))
        #expect(frame.displaySize == CGSize(width: 4, height: 2))
    }

    @Test func videoRangeBlackAndWhiteAreBlackAndWhite() {
        let conversion = YCbCrConversion(matrix: .bt709, fullRange: false)
        let black = conversion.rgb(y: 16 / 255, cb: 128 / 255, cr: 128 / 255)
        let white = conversion.rgb(y: 235 / 255, cb: 128 / 255, cr: 128 / 255)
        #expect(simd_reduce_max(simd_abs(black)) < 0.01)
        #expect(simd_reduce_min(white) > 0.99)
    }

    @Test func fullRangeIsNotExpanded() {
        let conversion = YCbCrConversion(matrix: .bt709, fullRange: true)
        let grey = conversion.rgb(y: 0.5, cb: 128 / 255, cr: 128 / 255)
        #expect(abs(grey.x - 0.5) < 0.01 && abs(grey.y - 0.5) < 0.01 && abs(grey.z - 0.5) < 0.01)
    }

    @Test func bt709AndBt601RedDiffer() {
        // BT.709 red, video range: Y 63, Cb 102, Cr 240.
        let red709 = YCbCrConversion(matrix: .bt709, fullRange: false).rgb(y: 63 / 255, cb: 102 / 255, cr: 240 / 255)
        #expect(red709.x > 0.98 && red709.y < 0.02 && red709.z < 0.02)
        let red601 = YCbCrConversion(matrix: .bt601, fullRange: false).rgb(y: 63 / 255, cb: 102 / 255, cr: 240 / 255)
        // Read as BT.601, the same samples come out a duller red.
        #expect(red601.x < 0.95)
    }

    @Test func anUntaggedBufferIsBT709AtHDAndBT601Below() throws {
        #expect(YCbCrConversion(for: try nv12(width: 1280, height: 720)) == YCbCrConversion(matrix: .bt709, fullRange: false))
        #expect(YCbCrConversion(for: try nv12(width: 640, height: 480)) == YCbCrConversion(matrix: .bt601, fullRange: false))
        let tagged = try nv12(width: 640, height: 480, fullRange: true)
        CVBufferSetAttachment(tagged, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        #expect(YCbCrConversion(for: tagged) == YCbCrConversion(matrix: .bt709, fullRange: true))
    }
}
