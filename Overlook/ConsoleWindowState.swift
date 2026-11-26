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
        self.window = window
        fullScreenControls.window = window
        isFullScreen = window?.styleMask.contains(.fullScreen) ?? false
        guard let window else { return }

        let center = NotificationCenter.default
        observers = [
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
