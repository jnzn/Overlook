import SwiftUI
import AppKit
import MetalKit
#if canImport(CoreVideo)
import CoreVideo
#endif
#if canImport(WebRTC)
import WebRTC
#endif

struct VideoSurfaceView: View {
    @EnvironmentObject var webRTCManager: WebRTCManager
    @EnvironmentObject var inputManager: InputManager
    @EnvironmentObject var ocrManager: OCRManager
    @EnvironmentObject var captureManager: CaptureManager
    @EnvironmentObject var ocrSnippet: OCRSnippet
    @EnvironmentObject var fitThisMac: FitThisMacModel
    @EnvironmentObject var bootKeys: BootKeyTapper
    @EnvironmentObject var power: TargetPowerModel

    @Binding var isOCRModeEnabled: Bool
    @Binding var selectedText: String
    @Binding var isShowingOCRResult: Bool

    let onReconnect: () -> Void
    /// Since when the video has been lost while signed in; Search for KVM is offered once that is
    /// `KVMSearchState.offerAfter` ago.
    var streamLostSince: Date? = nil
    var kvmSearch: KVMSearchState = .idle
    /// What each search choice covers, for the panel; nil when the KVM can't be searched for.
    var searchChoices: () -> KVMDeviceManager.MovedDeviceSearchChoices? = { nil }
    var onSearch: (KVMDeviceManager.MovedDeviceSearchOptions) -> Void = { _ in }

    @State private var ocrDragStart: CGPoint?
    @State private var ocrDragCurrent: CGPoint?
    @State private var ocrRegionsTask: Task<Void, Never>?

    @State private var regionDragStart: CGPoint?
    @State private var regionDragCurrent: CGPoint?

    /// What a drag on the video is for while one of the two box-drawing tools is up. Both use the
    /// same overlay, rubber band and Esc handling, and both pause input to the target.
    private enum BoxSelection: Hashable {
        /// The capture region for screenshots and recordings.
        case captureRegion
        /// The OCR snippet: the text in the box goes on the clipboard.
        case textSnippet
    }

    private var boxSelection: BoxSelection? {
        if ocrSnippet.isSelecting { return .textSnippet }
        if captureManager.isSelectingRegion { return .captureRegion }
        return nil
    }

    /// Mouse, buttons and scrolling over the video go to the target only while nothing else
    /// has the pointer: not in OCR mode, and not while a box is being drawn.
    private var isPointerForTarget: Bool {
        !isOCRModeEnabled && boxSelection == nil
    }

    private var ocrSelectionRect: CGRect? {
        guard let start = ocrDragStart, let current = ocrDragCurrent else { return nil }
        let x = min(start.x, current.x)
        let y = min(start.y, current.y)
        let width = abs(start.x - current.x)
        let height = abs(start.y - current.y)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// The overlay while the target has no signal (`WebRTCManager.isTargetSignalLost`).
    static let noSignalTitle = "No Signal from Target"
    static let noSignalDetail = "The KVM is connected. Waiting for the target's video — it may be off, rebooting or asleep."

    var body: some View {
        GeometryReader { geometry in
            let placement = currentPlacement(viewSize: geometry.size)
            ZStack {
                Color.black

#if canImport(WebRTC)
                if let videoView = webRTCManager.videoView {
                    VideoViewRepresentable(
                        videoView: videoView,
                        // Always the picture's own rect, letterboxed when scaled to fit: the
                        // drawing layer's aspect gravity is not kept by AppKit (it stretched a
                        // 16:9 picture over a 16:10 full screen on the Air, 2026-12-08), and the
                        // pointer is mapped through this same rect.
                        videoRect: VideoSelectionGeometry.contentRect(viewSize: geometry.size, videoSize: currentVideoSize(), placement: placement),
                        scalingFilter: placement.scalingFilter,
                        // View only: a drag on the video moves the window. OCR mode and the box
                        // tools keep the pointer for themselves, as they do otherwise.
                        isWindowDragEnabled: inputManager.isViewOnly && isPointerForTarget,
                        onMouseMove: { pointInView, deltaInView in
                            guard isPointerForTarget else { return }
                            inputManager.videoPlacement = placement
                            inputManager.handleVideoMouseMove(
                                pointInView: pointInView,
                                deltaInView: deltaInView,
                                viewSize: geometry.size,
                                videoSize: currentVideoSize()
                            )
                        },
                        onMouseButton: { button, isDown, pointInView in
                            guard isPointerForTarget else { return }
                            inputManager.videoPlacement = placement
                            inputManager.handleVideoMouseButton(
                                button: button,
                                isDown: isDown,
                                pointInView: pointInView,
                                viewSize: geometry.size,
                                videoSize: currentVideoSize()
                            )
                        },
                        onScrollWheel: { input in
                            guard isPointerForTarget else { return }
                            inputManager.handleVideoMouseScroll(input)
                        }
                    )
                        .frame(width: geometry.size.width, height: geometry.size.height)
                } else {
                    Text("No Video Stream")
                        .foregroundColor(.white)
                }
#else
                Text("WebRTC not installed")
                    .foregroundColor(.white)
#endif

                if let region = captureManager.captureRegion,
                   captureManager.showsRegionOutline,
                   boxSelection == nil {
                    CaptureRegionOutline(rectInView: regionRectInView(region, viewSize: geometry.size))
                }

                if isOCRModeEnabled {
                    OCRSelectionOverlay(
                        regions: ocrManager.recognizedRegions,
                        selectionRectInView: ocrSelectionRect,
                        viewSize: geometry.size,
                        videoSize: currentVideoSize(),
                        placement: placement
                    )
                }

                if let selection = boxSelection {
                    let selectionRect = regionSelectionRectInView(viewSize: geometry.size)
                    CaptureRegionSelectionOverlay(
                        selectionRectInView: selectionRect,
                        sizeText: selection == .captureRegion ? selectionRect.flatMap { rect -> String? in
                            guard let videoSize = currentVideoSize() else { return nil }
                            return CaptureRegionGeometry.sizeText(
                                for: normalizedRegion(forViewRect: rect, viewSize: geometry.size),
                                in: videoSize
                            )
                        } : nil,
                        viewSize: geometry.size,
                        hint: selection == .captureRegion
                            ? .captureRegion
                            : .textSnippet,
                        onCancel: { cancelBoxSelection(selection) }
                    )
                    // A new overlay per tool, so its Esc monitor cancels the tool that is up.
                    .id(selection)

                    // Same arrangement as OCR mode below: a clear layer over the video view takes
                    // the drag. Input capture is paused by the session while this is up, so the
                    // target sees none of it.
                    Color.clear
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active: NSCursor.crosshair.set()
                            case .ended: NSCursor.arrow.set()
                            }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    if regionDragStart == nil {
                                        regionDragStart = value.startLocation
                                    }
                                    regionDragCurrent = value.location
                                    NSCursor.crosshair.set()
                                    if selection == .textSnippet {
                                        ocrSnippet.dragDidChange()
                                    }
                                }
                                .onEnded { _ in
                                    defer {
                                        regionDragStart = nil
                                        regionDragCurrent = nil
                                    }
                                    let rect = regionSelectionRectInView(viewSize: geometry.size)
                                    switch selection {
                                    case .captureRegion:
                                        // A click or a tiny drag is not a region; stay in selection mode.
                                        guard let rect, rect.width >= 4, rect.height >= 4 else { return }
                                        captureManager.setCaptureRegion(
                                            normalizedRegion(forViewRect: rect, viewSize: geometry.size),
                                            videoSize: currentVideoSize()
                                        )
                                    case .textSnippet:
                                        // The snippet ends here either way: a box too small to
                                        // read (a click included) ends it quietly.
                                        ocrSnippet.release(
                                            region: rect.map { normalizedRegion(forViewRect: $0, viewSize: geometry.size) },
                                            videoSize: currentVideoSize()
                                        )
                                    }
                                }
                        )
                }

                if !isOCRModeEnabled, inputManager.isMouseCaptureEnabled, inputManager.isRelativeMouseMode {
                    PointerLockHint(isLocked: inputManager.isPointerLocked)
                }

                if isOCRModeEnabled {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    if ocrDragStart == nil {
                                        ocrDragStart = value.startLocation
                                    }
                                    ocrDragCurrent = value.location
                                }
                                .onEnded { value in
                                    let location = value.location
                                    let start = ocrDragStart ?? value.startLocation
                                    let dx = location.x - start.x
                                    let dy = location.y - start.y
                                    let distance = hypot(dx, dy)

                                    if distance < 8 {
                                        performOCR(at: location, in: geometry)
                                    } else if let rect = ocrSelectionRect, rect.width > 4, rect.height > 4 {
                                        performOCR(inViewRect: rect, in: geometry)
                                    }

                                    ocrDragStart = nil
                                    ocrDragCurrent = nil
                                }
                        )
                }

                if webRTCManager.isConnecting || webRTCManager.isStreamStalled || webRTCManager.isTargetSignalLost
                    || (webRTCManager.hasEverConnectedToStream && !webRTCManager.isConnected) {
                    // The target's HDMI output is off (rebooting, asleep): the session is kept,
                    // so this says so rather than "Connection Lost".
                    let isNoSignal = webRTCManager.isTargetSignalLost && !webRTCManager.isConnecting
                    VStack(spacing: 10) {
                        Text(webRTCManager.isConnecting
                             ? "Connecting…"
                             : isNoSignal
                                ? Self.noSignalTitle
                                : webRTCManager.lastDisconnectReason == NativeWebRTCVideoModeError.message
                                    ? "Video Mode Not Supported"
                                    : "Connection Lost")
                            .font(.headline)

                        if isNoSignal {
                            Text(Self.noSignalDetail)
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 360)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if let reason = webRTCManager.lastDisconnectReason, !reason.isEmpty {
                            Text(reason)
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }

                        if let age = webRTCManager.lastVideoFrameAgeSeconds, webRTCManager.isConnecting == false {
                            Text("Last video frame: \(age)s ago")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        // One line each: the card grows to fit the buttons rather than wrap them.
                        HStack(spacing: 8) {
                            // Whatever the video is doing: starting the target can be what it waits for.
                            FingerbotButton(power: power, isViewOnly: inputManager.isViewOnly)

                            if isNoSignal {
                                BootKeySplitButton(tapper: bootKeys)
                            }

                            Button("Reconnect") {
                                onReconnect()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(webRTCManager.isConnecting)

                            if !isNoSignal, let lostSince = streamLostSince {
                                TimelineView(.periodic(from: lostSince, by: 5)) { context in
                                    if kvmSearch != .idle || context.date.timeIntervalSince(lostSince) >= KVMSearchState.offerAfter {
                                        KVMSearchButton(
                                            choices: searchChoices,
                                            isSearching: kvmSearch == .searching,
                                            onSearch: onSearch
                                        )
                                    }
                                }
                            }
                        }
                        .lineLimit(1)
                        .fixedSize()

                        if let message = kvmSearch.message {
                            HStack(spacing: 6) {
                                if kvmSearch == .searching {
                                    ProgressView().controlSize(.small)
                                }
                                Text(message)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: 360)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(14)
                    .background(.ultraThinMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding()
                }

                // Boot-key tapping's countdown: up whether or not the overlay is, since the
                // firmware wants the key once the picture is back, and in full screen too.
                BootKeyTappingStrip(tapper: bootKeys)
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            // Files dragged from the Finder: drop areas over the video, and a drop uploads to the
            // KVM's storage. A modifier of its own, so the Files model's progress updates redraw
            // it rather than this view.
            .modifier(VideoFileDrop(width: geometry.size.width))
            // While the pointer is locked the lock monitor swallows mouse-moved events, so the
            // move path above never runs; a window resize or a guest resolution change during a
            // capture has to push the relative-mode scale explicitly.
            .onChange(of: geometry.size) { _, size in
                inputManager.videoPlacement = currentPlacement(viewSize: size)
                inputManager.updateRelativeDeltaScale(viewSize: size, videoSize: currentVideoSize())
            }
            // The mouse maps through the rect the picture is drawn in, exact scale or not.
            .onChange(of: placement, initial: true) { _, newPlacement in
                inputManager.videoPlacement = newPlacement
                inputManager.updateRelativeDeltaScale(viewSize: geometry.size, videoSize: currentVideoSize())
            }
            .onChange(of: webRTCManager.videoSize) { _, _ in
                inputManager.updateRelativeDeltaScale(viewSize: geometry.size, videoSize: currentVideoSize())
            }
        }
        .onChange(of: isOCRModeEnabled) { _, enabled in
            setOCRMode(enabled)
        }
        .onChange(of: boxSelection) { _, selection in
            regionDragStart = nil
            regionDragCurrent = nil
            if selection == nil {
                NSCursor.arrow.set()
            }
        }
        .onAppear {
            setOCRMode(isOCRModeEnabled)
        }
        .onDisappear {
            ocrRegionsTask?.cancel()
            ocrRegionsTask = nil
        }
    }

    private func setOCRMode(_ enabled: Bool) {
        if enabled {
            inputManager.unlockPointer()
            ocrRegionsTask?.cancel()
            ocrRegionsTask = Task { @MainActor in
                while !Task.isCancelled && isOCRModeEnabled {
                    _ = try? await ocrManager.detectTextRegions(in: webRTCManager.latestPixelBuffer())
                    try? await Task.sleep(nanoseconds: 650_000_000)
                }
            }
        } else {
            ocrRegionsTask?.cancel()
            ocrRegionsTask = nil
            ocrDragStart = nil
            ocrDragCurrent = nil
            ocrManager.recognizedRegions = []
        }
    }

    /// Exact scale for a Fit this Mac size that the view has room for; scaled to fit otherwise.
    private func currentPlacement(viewSize: CGSize) -> VideoPlacement {
        fitThisMac.placement(videoSize: currentVideoSize(), viewSize: viewSize)
    }

    private func currentVideoSize() -> CGSize? {
        if let size = webRTCManager.videoSize, size.width > 0, size.height > 0 {
            return size
        }

        guard let size = webRTCManager.latestFrameSize, size.width > 0, size.height > 0 else {
            return nil
        }
        return size
    }

    // MARK: Capture region geometry

    private func cancelBoxSelection(_ selection: BoxSelection) {
        switch selection {
        case .captureRegion: captureManager.cancelRegionSelection()
        case .textSnippet: ocrSnippet.cancel()
        }
    }

    /// The rect the video occupies (letterboxed, or at exact scale); the whole view until the
    /// stream's size is known.
    private func videoContentRect(viewSize: CGSize) -> CGRect {
        VideoSelectionGeometry.contentRect(viewSize: viewSize, videoSize: currentVideoSize(), placement: currentPlacement(viewSize: viewSize))
    }

    /// The rubber band in view points, clamped to the video so the black bars cannot be selected.
    private func regionSelectionRectInView(viewSize: CGSize) -> CGRect? {
        guard let start = regionDragStart, let current = regionDragCurrent else { return nil }
        return VideoSelectionGeometry.selectionRect(
            from: start, to: current, viewSize: viewSize, videoSize: currentVideoSize(), placement: currentPlacement(viewSize: viewSize)
        )
    }

    /// View points → frame fractions (origin top-left, the frame's own orientation).
    private func normalizedRegion(forViewRect rect: CGRect, viewSize: CGSize) -> CGRect {
        VideoSelectionGeometry.normalizedRegion(
            forViewRect: rect, viewSize: viewSize, videoSize: currentVideoSize(), placement: currentPlacement(viewSize: viewSize)
        )
    }

    /// Frame fractions → view points, showing the region as it is actually cut (snapped to even
    /// pixels and the 16 px minimum) once the stream's size is known.
    private func regionRectInView(_ region: CGRect, viewSize: CGSize) -> CGRect {
        let content = videoContentRect(viewSize: viewSize)
        var shown = region
        if let videoSize = currentVideoSize(), videoSize.width >= 2, videoSize.height >= 2 {
            let pixels = CaptureRegionGeometry.pixelRect(for: region, in: videoSize)
            shown = CGRect(
                x: pixels.minX / videoSize.width,
                y: pixels.minY / videoSize.height,
                width: pixels.width / videoSize.width,
                height: pixels.height / videoSize.height
            )
        }
        return CGRect(
            x: content.minX + shown.minX * content.width,
            y: content.minY + shown.minY * content.height,
            width: shown.width * content.width,
            height: shown.height * content.height
        )
    }

    // MARK: OCR

    /// Opens the results sheet for text; anything else gets a notice instead of an empty sheet.
    private func showOCROutcome(_ outcome: OCROutcome) {
        if let text = outcome.sheetText {
            selectedText = text
            isShowingOCRResult = true
        } else {
            captureManager.showOCRNotice(for: outcome)
        }
    }

    private func performOCR(at location: CGPoint, in geometry: GeometryProxy) {
        let normalized = inputManager.normalizePointInViewToVideo(
            pointInView: location,
            viewSize: geometry.size,
            videoSize: currentVideoSize()
        )
        let videoPoint = CGPoint(x: normalized.x, y: 1.0 - normalized.y)

        Task { @MainActor in
            do {
                showOCROutcome(OCROutcome(.success(try await ocrManager.recognizeText(at: videoPoint, in: webRTCManager.latestPixelBuffer()))))
            } catch {
                showOCROutcome(OCROutcome(.failure(error)))
            }
        }
    }

    private func performOCR(inViewRect rect: CGRect, in geometry: GeometryProxy) {
        let topLeft = CGPoint(x: rect.minX, y: rect.minY)
        let bottomRight = CGPoint(x: rect.maxX, y: rect.maxY)

        let n1 = inputManager.normalizePointInViewToVideo(
            pointInView: topLeft,
            viewSize: geometry.size,
            videoSize: currentVideoSize()
        )

        let n2 = inputManager.normalizePointInViewToVideo(
            pointInView: bottomRight,
            viewSize: geometry.size,
            videoSize: currentVideoSize()
        )

        let v1 = CGPoint(x: n1.x, y: 1.0 - n1.y)
        let v2 = CGPoint(x: n2.x, y: 1.0 - n2.y)

        let minX = max(0, min(v1.x, v2.x))
        let minY = max(0, min(v1.y, v2.y))
        let maxX = min(1, max(v1.x, v2.x))
        let maxY = min(1, max(v1.y, v2.y))

        let region = CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
        guard region.width > 0.001, region.height > 0.001 else { return }

        Task { @MainActor in
            do {
                showOCROutcome(OCROutcome(.success(try await ocrManager.recognizeTextInRegion(region, in: webRTCManager.latestPixelBuffer()))))
            } catch {
                showOCROutcome(OCROutcome(.failure(error)))
            }
        }
    }
}

/// Bottom-center capsule shown in relative mouse mode: a standing "click to capture" prompt while
/// the pointer is free, and a "captured — ⌃⌥ to release" notice that fades a few seconds after lock.
private struct PointerLockHint: View {
    let isLocked: Bool

    @State private var isVisible = true
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            if isVisible {
                HStack(spacing: 6) {
                    Image(systemName: isLocked ? "cursorarrow.rays" : "cursorarrow.click")
                    Text(isLocked ? "Pointer captured — press ⌃⌥ to release" : "Click the video to capture the pointer")
                }
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial)
                .clipShape(Capsule())
                .padding(.bottom, 14)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .onAppear { updateVisibility() }
        .onChange(of: isLocked) { _, _ in updateVisibility() }
        .onDisappear { hideTask?.cancel() }
    }

    private func updateVisibility() {
        hideTask?.cancel()
        withAnimation(.easeInOut(duration: 0.15)) { isVisible = true }
        guard isLocked else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.3)) { isVisible = false }
        }
    }
}

#if canImport(WebRTC)
struct VideoViewRepresentable: NSViewRepresentable {
    let videoView: VideoFrameView
    /// Where the picture goes, in the view's top-left coordinates, for exact scale; nil fills the
    /// view (the video view scales the picture to fit inside itself).
    let videoRect: CGRect?
    /// Nearest neighbour at exact scale, linear when scaled to fit (`VideoPlacement.scalingFilter`).
    let scalingFilter: CALayerContentsFilter
    /// A press on the video drags the window rather than going anywhere (view only).
    let isWindowDragEnabled: Bool
    let onMouseMove: (CGPoint, CGSize) -> Void
    let onMouseButton: (MouseButton, Bool, CGPoint) -> Void
    let onScrollWheel: (ScrollWheelInput) -> Void

    func makeNSView(context: Context) -> TrackingContainerView {
        let container = TrackingContainerView()
        container.isWindowDragEnabled = isWindowDragEnabled
        container.onMouseMove = onMouseMove
        container.onMouseButton = onMouseButton
        container.onScrollWheel = onScrollWheel
        container.videoRect = videoRect
        container.scalingFilter = scalingFilter
        container.embedVideoViewIfNeeded(videoView)
        return container
    }

    func updateNSView(_ nsView: TrackingContainerView, context: Context) {
        nsView.isWindowDragEnabled = isWindowDragEnabled
        nsView.onMouseMove = onMouseMove
        nsView.onMouseButton = onMouseButton
        nsView.onScrollWheel = onScrollWheel
        nsView.videoRect = videoRect
        nsView.scalingFilter = scalingFilter
        nsView.embedVideoViewIfNeeded(videoView)
    }
}

final class TrackingContainerView: NSView {
    /// View only: a left-button press moves the window (`NSWindow.performDrag(with:)`), and no
    /// button event is reported for it.
    var isWindowDragEnabled = false
    /// A window drag done by hand: in clean view the window is not movable, so `performDrag`
    /// would not move it.
    private var windowDrag: WindowDragTracker?
    var onMouseMove: ((CGPoint, CGSize) -> Void)?
    var onMouseButton: ((MouseButton, Bool, CGPoint) -> Void)?
    var onScrollWheel: ((ScrollWheelInput) -> Void)?

    private var trackingAreaRef: NSTrackingArea?

    private weak var embeddedVideoView: VideoFrameView?

    /// The picture's rect in top-left coordinates, for exact scale; nil fills the container.
    /// The container keeps the whole area for the mouse either way.
    var videoRect: CGRect? {
        didSet {
            guard videoRect != oldValue else { return }
            needsLayout = true
        }
    }

    /// The filter the picture is scaled with: nearest neighbour at exact scale, linear when
    /// scaled to fit. Set on the video view's drawing layer (`drawingLayer(in:)`).
    var scalingFilter: CALayerContentsFilter = .linear {
        didSet {
            guard scalingFilter != oldValue else { return }
            applyScalingFilter()
        }
    }

    /// The layer the picture is scaled by. `VideoFrameView` draws each frame, at the video's own
    /// size, into its `CAMetalLayer`'s drawable, sampling the frame 1:1; Core Animation then
    /// scales that drawable to the view with the layer's filters, so these filters are the ones
    /// that decide how the picture looks. Screenshots and recordings never pass through here:
    /// they take the decoded frame (`MediaCaptureHub`).
    static func drawingLayer(in videoView: NSView) -> CALayer? {
        (videoView as? VideoFrameView)?.metalLayer
    }

    /// Sets `scalingFilter` on the drawing layer, both ways: magnification for Points (2×2
    /// device pixels per video pixel on Retina), minification for completeness.
    private func applyScalingFilter() {
        guard let videoView = embeddedVideoView, let layer = Self.drawingLayer(in: videoView) else { return }
        if layer.magnificationFilter != scalingFilter {
            layer.magnificationFilter = scalingFilter
        }
        if layer.minificationFilter != scalingFilter {
            layer.minificationFilter = scalingFilter
        }
    }

    /// The video view's frame in this (bottom-left) view: `rect` flipped, or the whole bounds.
    static func videoFrame(for rect: CGRect?, in bounds: CGRect) -> CGRect {
        guard let rect else { return bounds }
        return CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        self
    }

    /// Never: in clean view the video lies under the hidden title bar, and a drag there is the
    /// target's, not a move of the window.
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        applyScalingFilter()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()

        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }

        let options: NSTrackingArea.Options = [
            .activeInKeyWindow,
            .inVisibleRect,
            .mouseMoved,
        ]
        let area = NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingAreaRef = area
    }

    func embedVideoViewIfNeeded(_ videoView: VideoFrameView) {
        guard embeddedVideoView !== videoView else { return }

        embeddedVideoView?.removeFromSuperview()
        embeddedVideoView = videoView

        videoView.removeFromSuperview()
        addSubview(videoView)

        // Laid out by frame (`layout()`), so the picture can sit at exact scale inside the
        // container rather than always filling it.
        videoView.translatesAutoresizingMaskIntoConstraints = true
        videoView.autoresizingMask = []
        needsLayout = true
        applyScalingFilter()
    }

    override func layout() {
        super.layout()
        embeddedVideoView?.frame = Self.videoFrame(for: videoRect, in: bounds)
        // Again here: the video view's layer is made when it becomes layer-backed, which can be
        // after it was embedded.
        applyScalingFilter()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        emitMouseMove(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if isWindowDragEnabled, let window {
            if window.isMovable {
                // The window server moves the window from here. A mouse-up that still reaches
                // this view goes nowhere either: view only has mouse capture off, and the focus
                // gate passes no release of a press it did not see.
                window.performDrag(with: event)
            } else {
                windowDrag = WindowDragTracker(windowOrigin: window.frame.origin, mouseAtPress: NSEvent.mouseLocation)
            }
            return
        }
        super.mouseDown(with: event)
        let p = convert(event.locationInWindow, from: nil)
        let flipped = CGPoint(x: p.x, y: bounds.height - p.y)
        onMouseButton?(.left, true, flipped)
    }

    override func mouseUp(with event: NSEvent) {
        if windowDrag != nil {
            windowDrag = nil
            return
        }
        super.mouseUp(with: event)
        let p = convert(event.locationInWindow, from: nil)
        let flipped = CGPoint(x: p.x, y: bounds.height - p.y)
        onMouseButton?(.left, false, flipped)
    }

    override func rightMouseDown(with event: NSEvent) {
        super.rightMouseDown(with: event)
        let p = convert(event.locationInWindow, from: nil)
        let flipped = CGPoint(x: p.x, y: bounds.height - p.y)
        onMouseButton?(.right, true, flipped)
    }

    override func rightMouseUp(with event: NSEvent) {
        super.rightMouseUp(with: event)
        let p = convert(event.locationInWindow, from: nil)
        let flipped = CGPoint(x: p.x, y: bounds.height - p.y)
        onMouseButton?(.right, false, flipped)
    }

    override func otherMouseDown(with event: NSEvent) {
        super.otherMouseDown(with: event)
        guard event.buttonNumber == 2 else { return }
        let p = convert(event.locationInWindow, from: nil)
        let flipped = CGPoint(x: p.x, y: bounds.height - p.y)
        onMouseButton?(.middle, true, flipped)
    }

    override func otherMouseUp(with event: NSEvent) {
        super.otherMouseUp(with: event)
        guard event.buttonNumber == 2 else { return }
        let p = convert(event.locationInWindow, from: nil)
        let flipped = CGPoint(x: p.x, y: bounds.height - p.y)
        onMouseButton?(.middle, false, flipped)
    }

    override func mouseDragged(with event: NSEvent) {
        if let windowDrag, let window {
            window.setFrameOrigin(windowDrag.origin(forMouse: NSEvent.mouseLocation))
            return
        }
        super.mouseDragged(with: event)
        emitMouseMove(with: event)
    }

    override func rightMouseDragged(with event: NSEvent) {
        super.rightMouseDragged(with: event)
        emitMouseMove(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        onScrollWheel?(ScrollWheelInput(event: event))
    }

    private func emitMouseMove(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let flipped = CGPoint(x: p.x, y: bounds.height - p.y)
        // NSEvent.deltaX/deltaY for mouse-moved/dragged events are in display space (y grows
        // downward), which matches the HID relative-report convention. Only the *position* needs
        // the AppKit bottom-left -> top-left flip above.
        let delta = CGSize(width: event.deltaX, height: event.deltaY)
        onMouseMove?(flipped, delta)
    }
}
#endif

/// Search for KVM…: opens a panel of where to look, each a checkbox with what it covers, and a
/// Search button. The choices are remembered for next time.
struct KVMSearchButton: View {
    typealias Choices = KVMDeviceManager.MovedDeviceSearchChoices
    typealias Options = KVMDeviceManager.MovedDeviceSearchOptions

    /// Nil when the KVM can't be searched for: the button then searches at once, and the window
    /// says why it can't.
    let choices: () -> Choices?
    let isSearching: Bool
    let onSearch: (Options) -> Void
    var controlSize: ControlSize = .regular

    @AppStorage("overlook.kvmSearch.otherAddresses") private var otherAddresses = true
    @AppStorage("overlook.kvmSearch.macNetworks") private var macNetworks = true
    @AppStorage("overlook.kvmSearch.aroundLastAddress") private var aroundLastAddress = true
    @State private var shown: Choices?

    var body: some View {
        Button("Search for KVM…") {
            if let choices = choices() {
                shown = choices
            } else {
                onSearch(Options())
            }
        }
        .controlSize(controlSize)
        .disabled(isSearching)
        .help("Look for this KVM at another address by its certificate: after a firmware update or a new DHCP lease")
        .popover(isPresented: Binding(get: { shown != nil }, set: { if !$0 { shown = nil } }), arrowEdge: .bottom) {
            if let shown {
                panel(shown)
            }
        }
    }

    private func panel(_ choices: Choices) -> some View {
        let hasOthers = !choices.otherAddresses.isEmpty
        let hasAround = choices.aroundLastRange != nil
        let options = Options(
            otherAddresses: otherAddresses && hasOthers,
            macNetworks: macNetworks,
            aroundLastAddress: aroundLastAddress && hasAround
        )
        let canSearch = options.otherAddresses || options.macNetworks || options.aroundLastAddress
        return VStack(alignment: .leading, spacing: 12) {
            Text("Search for this KVM")
                .font(.headline)
            Text("Overlook looks for the certificate it remembers for this KVM, and sends the KVMs it checks nothing else.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            choice(
                "Its other saved addresses",
                detail: hasOthers ? choices.otherAddresses.map(\.labelWithTag).joined(separator: ", ") : "None saved",
                isOn: $otherAddresses,
                isEnabled: hasOthers
            )
            choice(
                "This Mac's networks",
                detail: choices.macRanges.isEmpty
                    ? "Bonjour only: no Ethernet or Wi-Fi network"
                    : choices.macRanges.joined(separator: ", ") + ", and Bonjour",
                isOn: $macNetworks,
                isEnabled: true
            )
            choice(
                "Around its last address",
                detail: choices.aroundLastRange.map { "\($0), over whatever route reaches it" } ?? (choices.aroundLastNote ?? ""),
                isOn: $aroundLastAddress,
                isEnabled: hasAround
            )

            HStack {
                Spacer()
                Button("Search") {
                    shown = nil
                    onSearch(options)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSearch)
            }
        }
        .padding()
        .frame(width: 330)
    }

    private func choice(_ title: String, detail: String, isOn: Binding<Bool>, isEnabled: Bool) -> some View {
        Toggle(isOn: Binding(get: { isOn.wrappedValue && isEnabled }, set: { isOn.wrappedValue = $0 })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        .disabled(!isEnabled)
    }
}
