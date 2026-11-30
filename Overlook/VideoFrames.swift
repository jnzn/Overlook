import Foundation
import QuartzCore
#if canImport(WebRTC)
@preconcurrency import WebRTC
#endif
#if canImport(AppKit)
import AppKit
#endif
#if canImport(MetalKit)
import MetalKit
#endif

/// When a connection's frames arrive: the last one's time (what freeze detection reads), the frame
/// rate the stats panel shows, and when a frame was last kept for OCR.
///
/// Frames are counted on libwebrtc's decoder thread and the counts are read and reset on the main
/// actor, hence the lock. The counts belong to one connection, named by its generation: a frame
/// from any other connection's track, such as one still in flight from a track a teardown has
/// let go of, is not counted, so it can neither refresh the next connection's last-frame time
/// (hiding a freeze) nor feed its frame rate.
final class VideoFrameMeter: @unchecked Sendable {
    /// What one counted frame calls for.
    struct Tick: Equatable {
        /// A frame rate to publish, about every half second.
        var fps: Int?
        /// Whether to keep this frame for OCR (at most 12 a second, and only while asked for).
        var keepsFrame: Bool
    }

    static let fpsPublishInterval: CFTimeInterval = 0.5
    static let keptFrameInterval: CFTimeInterval = 1.0 / 12.0

    private let lock = NSLock()
    private var generation = 0
    private var lastFrame: CFTimeInterval?
    private var fpsWindowStart: CFTimeInterval = 0
    private var fpsFrameCount = 0
    private var lastFpsPublish: CFTimeInterval = 0
    private var keepsFrames = false
    private var lastKeptFrame: CFTimeInterval = 0

    /// When the current connection's last frame arrived, or nil before its first.
    var lastFrameTime: CFTimeInterval? {
        lock.withLock { lastFrame }
    }

    /// Counts from nothing for `generation`'s frames; frames from every other generation are
    /// ignored from now on.
    func reset(generation: Int) {
        lock.withLock {
            self.generation = generation
            lastFrame = nil
            fpsWindowStart = 0
            fpsFrameCount = 0
            lastFpsPublish = 0
            lastKeptFrame = 0
        }
    }

    /// Whether frames are kept for OCR. Left alone by `reset`: the setting outlives a reconnect.
    func setKeepsFrames(_ keeps: Bool) {
        lock.withLock { keepsFrames = keeps }
    }

    /// Counts a frame from `generation`'s track that arrived at `now`; nil, and nothing counted,
    /// when that connection is no longer the current one.
    func record(at now: CFTimeInterval, generation: Int) -> Tick? {
        lock.withLock {
            guard generation == self.generation else { return nil }
            lastFrame = now
            if fpsWindowStart == 0 {
                fpsWindowStart = now
                lastFpsPublish = now
            }
            fpsFrameCount += 1

            var tick = Tick(fps: nil, keepsFrame: false)
            if now - lastFpsPublish >= Self.fpsPublishInterval {
                let elapsed = now - fpsWindowStart
                if elapsed > 0 {
                    tick.fps = Int((Double(fpsFrameCount) / elapsed).rounded())
                }
                fpsWindowStart = now
                fpsFrameCount = 0
                lastFpsPublish = now
            }
            if keepsFrames, now - lastKeptFrame >= Self.keptFrameInterval {
                lastKeptFrame = now
                tick.keepsFrame = true
            }
            return tick
        }
    }
}

#if canImport(WebRTC)
/// What the manager hangs renderers on: an `RTCVideoTrack` in the app, and in tests a stand-in
/// that records them (a real track can only be made by a peer connection factory, and does not
/// say which renderers it has).
protocol VideoRendererHost: AnyObject {
    func add(_ renderer: RTCVideoRenderer)
    func remove(_ renderer: RTCVideoRenderer)
}

extension RTCVideoTrack: VideoRendererHost {}

/// The manager's renderer on one connection's video track, in place of the manager itself, so
/// the track can be let go of cleanly.
///
/// The manager used to add itself to each track and never take itself off, so an old track kept
/// delivering frames into it after a teardown. Each track now gets a relay of its own, made for
/// the connection the track belongs to. `retire()` stops it: it waits for a frame being handed on
/// at that moment, so once it returns nothing from this track reaches the manager.
final class VideoFrameRelay: NSObject, RTCVideoRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var isRetired = false
    private let onFrame: @Sendable (RTCVideoFrame) -> Void
    private let onSize: @Sendable (CGSize) -> Void

    /// `onFrame` and `onSize` are called on libwebrtc's decoder thread.
    init(onFrame: @escaping @Sendable (RTCVideoFrame) -> Void, onSize: @escaping @Sendable (CGSize) -> Void) {
        self.onFrame = onFrame
        self.onSize = onSize
        super.init()
    }

    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !isRetired else { return }
        onFrame(frame)
    }

    func setSize(_ size: CGSize) {
        lock.lock()
        defer { lock.unlock() }
        guard !isRetired else { return }
        onSize(size)
    }

    func retire() {
        lock.withLock { isRetired = true }
    }
}

/// Hands each of one connection's frames to the video view, then has the view draw it once.
///
/// `RTCMTLNSVideoView` leaves its `MTKView` running on its own display timer, so it drew the last
/// frame at the display's refresh rate whether or not a new one had come in, and its I420
/// renderer copied the whole frame to the GPU on every draw: about 11 MB a draw for a 3456 × 2160
/// target, 60 or more times a second on a still screen. `drawOnDemand(_:)` stops that timer, and
/// this draws the view once for each frame that arrives, on the main thread. AppKit can still
/// have the view draw when it needs to, as when the view first appears. The frame reaches the
/// view before the draw is asked for, so the draw shows it. Draws asked for faster than the main
/// thread takes them are one draw, of the latest frame.
///
/// Like `VideoFrameRelay`, one is made for each connection's track and retired when the track is
/// let go of: once `retire()` returns, nothing from that track reaches the view.
final class VideoViewDrawer: NSObject, RTCVideoRenderer, @unchecked Sendable {
    let videoView: RTCMTLNSVideoView
    private let lock = NSLock()
    private var isRetired = false
    private var isDrawPending = false
    /// Draws done for frames, on the main thread. For tests.
    @MainActor private(set) var drawCount = 0

    init(videoView: RTCMTLNSVideoView) {
        self.videoView = videoView
        super.init()
        Self.drawOnDemand(videoView)
    }

    /// libwebrtc's decoder thread.
    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else { return }
        let schedulesDraw = lock.withLock { () -> Bool in
            guard !isRetired else { return false }
            videoView.renderFrame(frame)
            guard !isDrawPending else { return false }
            isDrawPending = true
            return true
        }
        guard schedulesDraw else { return }
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated { drawLatestFrame() }
        }
    }

    @MainActor private func drawLatestFrame() {
        let draws = lock.withLock { () -> Bool in
            isDrawPending = false
            return !isRetired
        }
        guard draws else { return }
        drawCount += 1
        Self.metalView(in: videoView)?.draw()
    }

    func setSize(_ size: CGSize) {
        lock.withLock {
            guard !isRetired else { return }
            videoView.setSize(size)
        }
    }

    func retire() {
        lock.withLock { isRetired = true }
    }

    /// The `MTKView` `RTCMTLNSVideoView` draws into.
    static func metalView(in videoView: NSView) -> MTKView? {
        videoView.subviews.lazy.compactMap { $0 as? MTKView }.first
    }

    /// Stops the view's own display timer: it draws when a drawer draws it, and when AppKit marks
    /// it for display (as when it first appears).
    static func drawOnDemand(_ videoView: NSView) {
        guard let metalView = metalView(in: videoView) else { return }
        if !metalView.isPaused { metalView.isPaused = true }
        if !metalView.enableSetNeedsDisplay { metalView.enableSetNeedsDisplay = true }
    }
}
#endif
