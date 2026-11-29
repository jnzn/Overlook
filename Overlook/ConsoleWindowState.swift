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
        self.window = window
        fullScreenControls.window = window
        windowSize.windowState = self
        windowSize.attach(to: window)
        isFullScreen = window?.styleMask.contains(.fullScreen) ?? false
        guard let window else { return }

        let center = NotificationCenter.default
        observers = [
            // Clean view is not for full screen: the chrome comes back first. macOS keeps the
            // frame the window has now for the return from full screen.
            center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let window = note.object as? NSWindow else { return }
                    self.leaveCleanView(window, restoringFrame: false)
                }
            },
            center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isFullScreen = true }
            },
            center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Leaving full screen takes the controls bar down.
                    self?.fullScreenControls.deactivate()
                    self?.isFullScreen = false
                }
            },
        ]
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
