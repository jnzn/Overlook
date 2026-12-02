import AppKit
import Combine
import SwiftUI

// MARK: - The sizes

/// One choice in Window › Window Size.
enum WindowSizeChoice: Hashable {
    /// A multiple of the video's size, where 1 is one video pixel to one pixel of the screen.
    case scale(Double)
    /// The largest size at the video's aspect ratio that fits the screen's visible frame.
    case fitToScreen
}

/// One item of Window › Window Size: the video area it gives, in points, and whether it can be
/// chosen.
struct WindowSizeItem: Identifiable, Equatable {
    let choice: WindowSizeChoice
    /// The video's part of the window, in points; the title bar and toolbar go on top.
    let videoAreaSize: CGSize
    /// The window, chrome included, fits the screen's visible frame (without the menu bar and
    /// Dock) at this size.
    let fits: Bool
    /// The window could not be made this small.
    let isTooSmall: Bool
    /// The video area is this size now (to within a point).
    let isCurrent: Bool

    var id: WindowSizeChoice { choice }
    var isEnabled: Bool { fits && !isTooSmall }

    /// "0.5× — 480 × 270", "1× pixel for pixel — 960 × 540", "Fit to Screen — 1512 × 850", and
    /// "2× — 3840 × 2160 (won't fit)" for one that does not fit.
    var title: String {
        let name: String
        switch choice {
        case .scale(let scale):
            name = scale == 1 ? "1× pixel for pixel" : "\(WindowSizeMenu.number(CGFloat(scale)))×"
        case .fitToScreen:
            name = "Fit to Screen"
        }
        let size = "\(WindowSizeMenu.number(videoAreaSize.width)) × \(WindowSizeMenu.number(videoAreaSize.height))"
        let note = !fits ? " (won't fit)" : isTooSmall ? " (too small)" : ""
        return "\(name) — \(size)\(note)"
    }
}

/// Window › Window Size: sizes for the window's video area worked out from the video's size and the
/// window's screen, and the frame that gives one. No AppKit state here, so it can be tested.
///
/// 1× is pixel for pixel: one video pixel to one backing pixel of the window's screen, so its
/// size in points is the video's size in pixels over the screen's backing scale factor (half of
/// it on Retina). The other multiples are of that, rounded to whole points. The sizes are the
/// video's area; the title bar and toolbar (`chromeSize`) go on top of them.
enum WindowSizeMenu {
    static let scales: [Double] = [0.5, 0.75, 1, 1.5, 2]
    static let choices: [WindowSizeChoice] = scales.map { .scale($0) } + [.fitToScreen]

    /// The video area `choice` gives.
    static func videoAreaSize(
        for choice: WindowSizeChoice,
        videoSize: CGSize,
        backingScale: CGFloat,
        visibleFrameSize: CGSize,
        chromeSize: CGSize
    ) -> CGSize {
        switch choice {
        case .scale(let scale):
            let width = videoSize.width * CGFloat(scale) / backingScale
            let height = videoSize.height * CGFloat(scale) / backingScale
            // Pixel for pixel stays exact, half points included; the rest are whole points.
            return scale == 1 ? CGSize(width: width, height: height) : CGSize(width: width.rounded(), height: height.rounded())
        case .fitToScreen:
            let room = CGSize(
                width: max(0, visibleFrameSize.width - chromeSize.width),
                height: max(0, visibleFrameSize.height - chromeSize.height)
            )
            let factor = min(room.width / videoSize.width, room.height / videoSize.height)
            // Rounded down to whole points, past the hair under that x × (room / x) can land on.
            return CGSize(
                width: (videoSize.width * factor + 1e-6).rounded(.down),
                height: (videoSize.height * factor + 1e-6).rounded(.down)
            )
        }
    }

    /// Every item, in menu order. Nil (no menu) without a video size or a screen to measure.
    static func items(
        videoSize: CGSize,
        backingScale: CGFloat,
        visibleFrameSize: CGSize,
        chromeSize: CGSize,
        currentVideoArea: CGSize,
        minimumVideoArea: CGSize = .zero
    ) -> [WindowSizeItem] {
        guard videoSize.width > 0, videoSize.height > 0, backingScale > 0 else { return [] }
        return choices.map { choice in
            let size = videoAreaSize(
                for: choice,
                videoSize: videoSize,
                backingScale: backingScale,
                visibleFrameSize: visibleFrameSize,
                chromeSize: chromeSize
            )
            // Half a point of slack: Fit to Screen is worked out to fit exactly.
            let fits = size.width + chromeSize.width <= visibleFrameSize.width + 0.5
                && size.height + chromeSize.height <= visibleFrameSize.height + 0.5
            let isTooSmall = size.width < minimumVideoArea.width || size.height < minimumVideoArea.height
                || size.width < 1 || size.height < 1
            let isCurrent = abs(currentVideoArea.width - size.width) <= 1 && abs(currentVideoArea.height - size.height) <= 1
            return WindowSizeItem(choice: choice, videoAreaSize: size, fits: fits, isTooSmall: isTooSmall, isCurrent: isCurrent)
        }
    }

    /// The window frame for a video area of `videoArea`: its top-left corner kept where it is
    /// (`currentFrame`), and moved only as far as it takes to stay inside `visibleFrame`.
    static func frame(videoArea: CGSize, chromeSize: CGSize, currentFrame: NSRect, visibleFrame: NSRect?) -> NSRect {
        let size = CGSize(width: videoArea.width + chromeSize.width, height: videoArea.height + chromeSize.height)
        var frame = NSRect(x: currentFrame.minX, y: currentFrame.maxY - size.height, width: size.width, height: size.height)
        if let visible = visibleFrame {
            frame.origin.x = max(min(frame.minX, visible.maxX - frame.width), visible.minX)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        }
        return frame
    }

    /// "960", "960.5", "0.75": no trailing zeros.
    static func number(_ value: CGFloat) -> String {
        let rounded = (value * 100).rounded() / 100
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        return String(format: "%g", Double(rounded))
    }
}

// MARK: - Float on Top

/// Window › Float on Top: a console window kept above other apps' windows, say to watch a target
/// boot while working in another app.
enum FloatOnTop {
    static let menuTitle = "Float on Top"

    /// The level for a window with Float on Top `isOn`: floating, except in full screen, where the
    /// window has a Space of its own and goes back on top when it leaves.
    static func level(isOn: Bool, isFullScreen: Bool) -> NSWindow.Level {
        isOn && !isFullScreen ? .floating : .normal
    }
}

// MARK: - One window's menu

/// Window › Window Size for one console window: its items, kept up to date as the window resizes
/// or moves to another screen and as the video's size changes, and the resize when one is chosen.
/// The window's `ConsoleWindowState` owns it. Separate from that state so that only the menu
/// follows the window's every resize.
@MainActor
final class WindowSizeModel: ObservableObject {
    /// Empty while there is no menu: no window, no video size, or full screen.
    @Published private(set) var items: [WindowSizeItem] = []

    var isAvailable: Bool { !items.isEmpty }

    /// For clean view, where the video is the whole window.
    weak var windowState: ConsoleWindowState?

    private weak var window: NSWindow?
    private var videoSize: CGSize?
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
        if let window {
            let center = NotificationCenter.default
            let names: [Notification.Name] = [
                NSWindow.didResizeNotification,
                NSWindow.didMoveNotification,
                NSWindow.didChangeScreenNotification,
                NSWindow.didChangeBackingPropertiesNotification,
                NSWindow.didEnterFullScreenNotification,
                NSWindow.didExitFullScreenNotification,
            ]
            observers = names.map { name in
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
            }
            // The Dock or the menu bar moving, or a display changing, changes the room there is.
            observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        refresh()
    }

    /// The stream's size in pixels; nil while there is none.
    func setVideoSize(_ size: CGSize?) {
        guard size != videoSize else { return }
        videoSize = size
        refresh()
    }

    func refresh() {
        let updated = measure().map { WindowSizeMenu.items(
            videoSize: $0.videoSize,
            backingScale: $0.backingScale,
            visibleFrameSize: $0.visibleFrame.size,
            chromeSize: $0.chrome,
            currentVideoArea: $0.videoArea,
            minimumVideoArea: $0.minimumVideoArea
        ) } ?? []
        if updated != items {
            items = updated
        }
    }

    /// Resizes the window to `choice`, when it is one that can be chosen now.
    func apply(_ choice: WindowSizeChoice) {
        refresh()
        guard let window, let measured = measure(),
              let item = items.first(where: { $0.choice == choice }), item.isEnabled else { return }
        let frame = WindowSizeMenu.frame(
            videoArea: item.videoAreaSize,
            chromeSize: measured.chrome,
            currentFrame: window.frame,
            visibleFrame: measured.visibleFrame
        )
        window.setFrame(frame, display: true, animate: true)
    }

    private struct Measurement {
        let videoSize: CGSize
        let backingScale: CGFloat
        let visibleFrame: NSRect
        let videoArea: CGSize
        let chrome: CGSize
        let minimumVideoArea: CGSize
    }

    private func measure() -> Measurement? {
        guard let window, !window.styleMask.contains(.fullScreen),
              let videoSize, videoSize.width > 0, videoSize.height > 0,
              let screen = window.screen ?? NSScreen.main else { return nil }
        let frame = window.frame
        let videoArea = windowState?.videoAreaSize(of: window) ?? window.contentLayoutRect.size
        let chrome = CGSize(width: frame.width - videoArea.width, height: frame.height - videoArea.height)
        return Measurement(
            videoSize: videoSize,
            backingScale: screen.backingScaleFactor,
            visibleFrame: screen.visibleFrame,
            videoArea: videoArea,
            chrome: chrome,
            minimumVideoArea: CGSize(
                width: max(0, window.minSize.width - chrome.width),
                height: max(0, window.minSize.height - chrome.height)
            )
        )
    }
}

// MARK: - The menu

/// Window › Window Size, after Minimize and Zoom: 0.5×, 0.75×, 1× pixel for pixel, 1.5×, 2× and
/// Fit to Screen, for the key window. Each item gives the video area's size in points; the size
/// the window has now is checked, and one that does not fit the screen is greyed out. The window
/// keeps its top-left corner, and moves only as far as it must to stay on screen. Greyed out
/// without a video size and in full screen. No key equivalents.
///
/// Then Window › Float on Top, checked while the key window has it on (`ConsoleWindowState`).
/// No key equivalent.
struct WindowSizeCommands: Commands {
    @FocusedObject private var windowSize: WindowSizeModel?
    @FocusedObject private var windowState: ConsoleWindowState?

    static let menuTitle = "Window Size"

    var body: some Commands {
        CommandGroup(after: .windowSize) {
            if let windowSize, windowSize.isAvailable {
                Menu(Self.menuTitle) {
                    ForEach(windowSize.items) { item in
                        if item.choice == .fitToScreen {
                            Divider()
                        }
                        Toggle(item.title, isOn: Binding(
                            get: { item.isCurrent },
                            set: { _ in windowSize.apply(item.choice) }
                        ))
                        .disabled(!item.isEnabled)
                    }
                }
            } else {
                // A menu with a submenu is not greyed out by `.disabled`; a plain item is.
                Button(Self.menuTitle) {}
                    .disabled(true)
            }

            Toggle(FloatOnTop.menuTitle, isOn: Binding(
                get: { windowState?.isFloatOnTop ?? false },
                set: { windowState?.setFloatOnTop($0) }
            ))
            .disabled(windowState?.window == nil)
        }
    }
}
