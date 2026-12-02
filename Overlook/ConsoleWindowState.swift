import AppKit
import SwiftUI

/// The window a console's `ContentView` is in, and whether that window is in macOS full screen.
///
/// The session owns it, so it is this window's alone. `ConsoleWindowHook` hands the window over
/// from `viewDidMoveToWindow`, as soon as the view is in it; full screen then follows the window's
/// own enter and exit notifications.
@MainActor
final class ConsoleWindowState: ObservableObject {
    @Published private(set) var window: NSWindow?
    /// The window is in macOS full screen: the toolbar hides with the menu bar and comes down
    /// with it when the pointer pushes to the top, and ⌃⌥⌘B brings up the controls bar.
    @Published private(set) var isFullScreen = false
    /// Whether any of the window can be seen: false while it is minimized, on another Space, or
    /// covered by other windows. True with no window.
    @Published private(set) var isVisible = true
    /// The controls bar in full screen: up or down. Here rather than in the view, so ⌃⌥⌘B,
    /// Escape, a click on the video and the View menu reach it.
    let fullScreenControls = FullScreenControlsModel()
    /// Clean view (⌃⌘C, View › Clean View): no title bar, traffic lights, toolbar or shadow, only
    /// the video. Never in full screen. Set through `setCleanView`.
    @Published private(set) var isCleanView = false
    /// What clean view changed, to put back; nil outside clean view.
    private var cleanViewSaved: CleanViewSavedChrome?
    /// Window › Window Size for this window.
    let windowSize = WindowSizeModel()
    /// Window › Float on Top for this window: kept above other apps' windows. Not remembered, so
    /// every window starts with it off. Set through `setFloatOnTop`.
    @Published private(set) var isFloatOnTop = false
    /// The window is floating now: Float on Top is on and the window is not in full screen, where
    /// it goes back to the normal level until it leaves.
    var floatsOnTop: Bool {
        window != nil && FloatOnTop.level(isOn: isFloatOnTop, isFullScreen: isFullScreen) == .floating
    }

    private var observers: [NSObjectProtocol] = []

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Follows `window`, or nothing when nil.
    func attach(to window: NSWindow?) {
        guard window !== self.window else { return }
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        // What clean view saved belongs to the window it was saved from.
        cleanViewSaved = nil
        isCleanView = false
        // Float on Top is the window's own: a window left behind goes back to the normal level,
        // and the new one starts off.
        if isFloatOnTop {
            self.window?.level = .normal
            isFloatOnTop = false
        }
        self.window = window
        fullScreenControls.window = window
        windowSize.windowState = self
        windowSize.attach(to: window)
        isFullScreen = window?.styleMask.contains(.fullScreen) ?? false
        isVisible = window?.occlusionState.contains(.visible) ?? true
        guard let window else { return }

        let center = NotificationCenter.default
        observers = [
            // Clean view is not for full screen: the chrome comes back first. macOS keeps the
            // frame the window has now for the return from full screen.
            center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let window = note.object as? NSWindow else { return }
                    self.leaveCleanView(window, restoringFrame: false)
                    // A full-screen window keeps to its own Space at the normal level.
                    self.applyWindowLevel(isFullScreen: true)
                }
            },
            center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isFullScreen = true }
            },
            center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let window = note.object as? NSWindow else { return }
                    let visible = window.occlusionState.contains(.visible)
                    if visible != self.isVisible { self.isVisible = visible }
                }
            },
            center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Leaving full screen takes the controls bar down.
                    self?.fullScreenControls.deactivate()
                    self?.isFullScreen = false
                    // Back on top if Float on Top is still on.
                    self?.applyWindowLevel(isFullScreen: false)
                }
            },
        ]
    }

    // MARK: - Float on Top

    /// Window › Float on Top. Clean view keeps the level; full screen puts the window at the
    /// normal level while it lasts.
    func setFloatOnTop(_ on: Bool) {
        guard on != isFloatOnTop, window != nil else { return }
        isFloatOnTop = on
        applyWindowLevel(isFullScreen: isFullScreen)
    }

    private func applyWindowLevel(isFullScreen: Bool) {
        guard let window else { return }
        let level = FloatOnTop.level(isOn: isFloatOnTop, isFullScreen: isFullScreen)
        if window.level != level {
            window.level = level
        }
    }

    // MARK: - Clean view

    /// Whether clean view can be turned on or off: there is a window, and it is not in full screen.
    var canToggleCleanView: Bool {
        window != nil && !isFullScreen
    }

    /// ⌃⌘C and View › Clean View.
    func toggleCleanView() {
        setCleanView(!isCleanView)
    }

    /// Turns clean view on or off for this window. Only window settings change, so the
    /// connection, the stream and input carry on as they were.
    ///
    /// On: the toolbar, the title, the traffic lights and the shadow go, the content runs under
    /// the (transparent) title bar, and the window shrinks to the rect the video had, so the video
    /// stays where it was on screen. The window stays titled, which SwiftUI's window needs to
    /// become key, and resizable by its edges. It is made not movable: its hidden title bar would
    /// otherwise move it on a drag meant for the target, so the top strip
    /// (`CleanViewDragStrip`) moves it instead.
    ///
    /// Off: all of that comes back as it was, and the window gets its old frame back
    /// (`CleanViewGeometry.restoredFrame`).
    func setCleanView(_ cleanView: Bool) {
        guard cleanView != isCleanView, let window else { return }
        if cleanView {
            guard !window.styleMask.contains(.fullScreen) else { return }
            enterCleanView(window)
        } else {
            leaveCleanView(window, restoringFrame: true)
        }
    }

    private func enterCleanView(_ window: NSWindow) {
        let frame = window.frame
        let layout = window.contentLayoutRect
        let clean = CleanViewGeometry.cleanFrame(windowFrame: frame, contentLayoutRect: layout)
        cleanViewSaved = CleanViewSavedChrome(
            frame: frame,
            cleanFrame: clean,
            contentLayoutRect: layout,
            titleVisibility: window.titleVisibility,
            titlebarAppearsTransparent: window.titlebarAppearsTransparent,
            titlebarSeparatorStyle: window.titlebarSeparatorStyle,
            hadFullSizeContentView: window.styleMask.contains(.fullSizeContentView),
            toolbarWasVisible: window.toolbar?.isVisible,
            hasShadow: window.hasShadow,
            isMovable: window.isMovable
        )
        // Before the frame changes, so the aspect-ratio delegate measures the video as the whole
        // window from here on.
        isCleanView = true
        window.toolbar?.isVisible = false
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.styleMask.insert(.fullSizeContentView)
        Self.setStandardButtonsHidden(true, in: window)
        window.hasShadow = false
        window.isMovable = false
        window.setFrame(clean, display: true)
        windowSize.refresh()
    }

    /// Puts back what clean view changed. `restoringFrame` is false on the way into full screen,
    /// where the screen sets the frame.
    private func leaveCleanView(_ window: NSWindow, restoringFrame: Bool) {
        guard let saved = cleanViewSaved else { return }
        cleanViewSaved = nil
        let current = window.frame
        window.hasShadow = saved.hasShadow
        window.isMovable = saved.isMovable
        Self.setStandardButtonsHidden(false, in: window)
        if !saved.hadFullSizeContentView {
            window.styleMask.remove(.fullSizeContentView)
        }
        window.titlebarAppearsTransparent = saved.titlebarAppearsTransparent
        window.titlebarSeparatorStyle = saved.titlebarSeparatorStyle
        window.titleVisibility = saved.titleVisibility
        if let visible = saved.toolbarWasVisible {
            window.toolbar?.isVisible = visible
        }
        isCleanView = false
        defer { windowSize.refresh() }
        guard restoringFrame else { return }
        window.setFrame(CleanViewGeometry.restoredFrame(
            savedFrame: saved.frame,
            cleanFrame: saved.cleanFrame,
            currentFrame: current,
            contentLayoutRect: saved.contentLayoutRect,
            visibleFrame: (window.screen ?? NSScreen.main)?.visibleFrame
        ), display: true)
    }

    private static func setStandardButtonsHidden(_ hidden: Bool, in window: NSWindow) {
        for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(type)?.isHidden = hidden
        }
    }

    /// The part of `window` the video fills: all of it in clean view, the content below the title
    /// bar and toolbar otherwise.
    func videoAreaSize(of window: NSWindow) -> NSSize {
        CleanViewGeometry.videoAreaSize(
            windowFrame: window.frame,
            contentLayoutRect: window.contentLayoutRect,
            isCleanView: isCleanView && window === self.window
        )
    }

    /// Fit window to guest: resizes this window, and no other, so its content is the video's
    /// size, or as near as the screen's visible frame allows at the video's aspect ratio. The
    /// window's top-left corner stays put. Nothing in full screen, where the screen sets the size.
    func fitToGuest(videoSize: CGSize?, animate: Bool = true) {
        guard let window, !window.styleMask.contains(.fullScreen),
              let videoSize, videoSize.width > 0, videoSize.height > 0 else { return }
        window.setFrame(Self.guestFrame(for: window, videoSize: videoSize), display: true, animate: animate)
    }

    /// The frame `fitToGuest` gives `window`.
    static func guestFrame(for window: NSWindow, videoSize: CGSize) -> NSRect {
        let currentFrame = window.frame
        let currentLayout = window.contentLayoutRect

        let deltaW = currentFrame.size.width - currentLayout.size.width
        let deltaH = currentFrame.size.height - currentLayout.size.height

        var desiredLayoutW = CGFloat(videoSize.width)
        var desiredLayoutH = CGFloat(videoSize.height)

        if let screen = window.screen ?? NSScreen.main {
            let maxLayoutW = max(100, screen.visibleFrame.size.width - deltaW)
            let maxLayoutH = max(100, screen.visibleFrame.size.height - deltaH)
            let scale = min(1.0, maxLayoutW / desiredLayoutW, maxLayoutH / desiredLayoutH)
            desiredLayoutW = floor(desiredLayoutW * scale)
            desiredLayoutH = floor(desiredLayoutH * scale)
        }

        var newFrame = currentFrame
        newFrame.size = NSSize(width: desiredLayoutW + deltaW, height: desiredLayoutH + deltaH)
        newFrame.origin.y += currentFrame.size.height - newFrame.size.height
        return newFrame
    }
}

/// An empty view that reports the window it moves into (`viewDidMoveToWindow`), and nil when it
/// leaves one. SwiftUI runs `updateNSView` once as a representable is made, before its view is in
/// a window, and need not run it again; a hook that reads `nsView.window` there can miss the
/// window for good.
final class WindowHookView: NSView {
    var onWindow: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindow?(window)
    }
}

/// Hands the console window to `ConsoleWindowState` as soon as the view is in it.
struct ConsoleWindowHook: NSViewRepresentable {
    let state: ConsoleWindowState

    func makeNSView(context: Context) -> WindowHookView {
        let view = WindowHookView(frame: .zero)
        view.onWindow = { [weak state] window in
            // After the current pass: SwiftUI must not see the state change in the middle of an
            // update.
            Task { @MainActor in
                state?.attach(to: window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: WindowHookView, context: Context) {}
}

/// How a console window keeps to the video's shape.
///
/// An edge drag is held to the video's shape, and nothing else is: macOS filling or tiling the
/// window, Zoom, and the frames Overlook sets itself (Window Size, Fit window to guest, clean
/// view) keep the size they ask for, and the video is letterboxed inside it. The window takes
/// the video's shape on its own only when a video size first arrives and on leaving full screen,
/// and then never past the screen's visible frame, and not while it fills the screen.
///
/// macOS's Fill goes through `setFrame(_:display:animate:)`, which asks the delegate's
/// will-resize as a drag does. Held to the video's shape there, a filled window kept the full
/// width and took the height that goes with it, which on a 16:10 video is taller than the
/// screen, so it ran off the bottom.
enum VideoAspectSizing {
    /// The frame size a resize to `proposed` ends at. `chrome` is the window's size outside the
    /// video area (title bar and toolbar). A drag follows the edge that moved more; a size that
    /// would not fit `visibleSize` is fitted inside the proposed size instead.
    static func resize(
        proposed: NSSize,
        current: NSSize,
        chrome: NSSize,
        aspect: Double,
        isLiveResize: Bool,
        visibleSize: NSSize?
    ) -> NSSize {
        guard isLiveResize, aspect.isFinite, aspect > 0 else { return proposed }
        let videoW = proposed.width - chrome.width
        let videoH = proposed.height - chrome.height
        guard videoW > 0, videoH > 0 else { return proposed }

        let dw = abs(proposed.width - current.width)
        let dh = abs(proposed.height - current.height)
        let held = dw >= dh
            ? NSSize(width: proposed.width, height: videoW / aspect + chrome.height)
            : NSSize(width: videoH * aspect + chrome.width, height: proposed.height)

        if let visibleSize, held.width > visibleSize.width + 0.5 || held.height > visibleSize.height + 0.5 {
            let bounds = NSSize(
                width: min(proposed.width, visibleSize.width),
                height: min(proposed.height, visibleSize.height)
            )
            return fitted(within: bounds, chrome: chrome, aspect: aspect) ?? proposed
        }
        return held
    }

    /// The largest frame size inside `bounds` whose video area has the video's shape.
    static func fitted(within bounds: NSSize, chrome: NSSize, aspect: Double) -> NSSize? {
        let availW = bounds.width - chrome.width
        let availH = bounds.height - chrome.height
        guard availW > 0, availH > 0, aspect.isFinite, aspect > 0 else { return nil }
        let videoW = min(availW, availH * aspect)
        return NSSize(width: videoW + chrome.width, height: videoW / aspect + chrome.height)
    }

    /// Whether `frame` fills `visibleFrame`, to within a point: macOS's Fill, or a maximized
    /// window.
    static func fills(_ frame: NSRect, visibleFrame: NSRect) -> Bool {
        frame.width >= visibleFrame.width - 1 && frame.height >= visibleFrame.height - 1
    }

    /// The frame that gives a window the video's shape: the same width and top-left corner, or,
    /// if that would be taller or wider than the visible frame, the largest that fits it, kept on
    /// screen. Nil when the window fills the screen (it stays filled, letterboxed) or already has
    /// that frame.
    static func reshaped(frame: NSRect, chrome: NSSize, aspect: Double, visibleFrame: NSRect?) -> NSRect? {
        guard aspect.isFinite, aspect > 0 else { return nil }
        if let visibleFrame, fills(frame, visibleFrame: visibleFrame) { return nil }
        let videoW = frame.width - chrome.width
        guard videoW > 0 else { return nil }

        var size = NSSize(width: frame.width, height: videoW / aspect + chrome.height)
        if let visibleFrame, size.width > visibleFrame.width + 0.5 || size.height > visibleFrame.height + 0.5 {
            guard let fit = fitted(within: visibleFrame.size, chrome: chrome, aspect: aspect) else { return nil }
            size = fit
        }

        var result = NSRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height)
        if let visibleFrame {
            if result.maxY > visibleFrame.maxY { result.origin.y = visibleFrame.maxY - result.height }
            if result.minY < visibleFrame.minY { result.origin.y = visibleFrame.minY }
            if result.maxX > visibleFrame.maxX { result.origin.x = max(visibleFrame.minX, visibleFrame.maxX - result.width) }
        }
        let unchanged = abs(result.width - frame.width) < 0.5 && abs(result.height - frame.height) < 0.5
            && abs(result.minX - frame.minX) < 0.5 && abs(result.minY - frame.minY) < 0.5
        return unchanged ? nil : result
    }
}
