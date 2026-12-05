import AppKit
import Combine
import SwiftUI

// MARK: - What is measured

/// What Fit this Mac needs to know about a screen: read from `NSScreen`, or written out in a test.
struct FitThisMacScreen: Equatable {
    /// The screen's frame size, in points.
    var size: CGSize
    /// The visible frame's size, in points: the screen less the menu bar and the Dock.
    var visibleSize: CGSize
    /// The strip at the top that the camera housing takes (`safeAreaInsets.top`); 0 on a screen
    /// without a notch.
    var notchHeight: CGFloat
    /// Device pixels per point.
    var backingScale: CGFloat

    init(size: CGSize, visibleSize: CGSize, notchHeight: CGFloat, backingScale: CGFloat) {
        self.size = size
        self.visibleSize = visibleSize
        self.notchHeight = notchHeight
        self.backingScale = backingScale
    }

    /// `safeAreaInsets` (macOS 12 and later) is the area full-screen windows avoid; on a notched
    /// built-in display its top is the camera housing's height, and it is zero elsewhere.
    @MainActor
    init(_ screen: NSScreen) {
        self.init(
            size: screen.frame.size,
            visibleSize: screen.visibleFrame.size,
            notchHeight: screen.safeAreaInsets.top,
            backingScale: screen.backingScaleFactor
        )
    }
}

/// The two "Fit this Mac" entries.
enum FitThisMacTarget: String, CaseIterable, Sendable {
    /// Overlook full screen: the whole screen below the notch.
    case fullScreen
    /// Overlook's window filling the screen's visible frame: its content area.
    case maximized

    var label: String {
        switch self {
        case .fullScreen: return "Full screen"
        case .maximized: return "Maximized window"
        }
    }

    /// The EDID picker's tag for the entry.
    var optionID: String {
        switch self {
        case .fullScreen: return "FIT_FULLSCREEN"
        case .maximized: return "FIT_MAXIMIZED"
        }
    }

    /// The picker's disabled row for one of Overlook's EDIDs that matches neither entry.
    static let otherScreenOptionID = "FIT_OTHER_SCREEN"

    init?(optionID: String) {
        guard let target = Self.allCases.first(where: { $0.optionID == optionID }) else { return nil }
        self = target
    }
}

/// The two areas on one screen, in points, and the screen's scale.
struct FitThisMacAreas: Equatable {
    var fullScreen: CGSize
    var maximized: CGSize
    var backingScale: CGFloat

    /// - Full screen: the screen's frame less the notch strip at the top; the whole screen
    ///   without a notch. A full-screen window on a notched display sits below the camera housing.
    /// - Maximized window: the visible frame (no menu bar, no Dock) less the window's own title
    ///   bar and toolbar, `windowChrome`, as measured on the window.
    init(screen: FitThisMacScreen, windowChrome: CGSize) {
        fullScreen = CGSize(width: screen.size.width, height: max(0, screen.size.height - screen.notchHeight))
        maximized = CGSize(
            width: max(0, screen.visibleSize.width - windowChrome.width),
            height: max(0, screen.visibleSize.height - windowChrome.height)
        )
        backingScale = screen.backingScale
    }

    init(fullScreen: CGSize, maximized: CGSize, backingScale: CGFloat) {
        self.fullScreen = fullScreen
        self.maximized = maximized
        self.backingScale = backingScale
    }

    func area(_ target: FitThisMacTarget) -> CGSize {
        switch target {
        case .fullScreen: return fullScreen
        case .maximized: return maximized
        }
    }

    /// The area as `FitThisMac` takes it: whole points for Points, whole device pixels for the
    /// two pixel modes.
    func measuredArea(_ target: FitThisMacTarget, mode: FitThisMac.Mode) -> (width: Int, height: Int) {
        let points = area(target)
        let scale = mode.usesPixels ? backingScale : 1
        return (Int((points.width * scale).rounded(.down)), Int((points.height * scale).rounded(.down)))
    }

    func fit(_ target: FitThisMacTarget, mode: FitThisMac.Mode) -> FitThisMac.Fit? {
        let area = measuredArea(target, mode: mode)
        return FitThisMac.fit(width: area.width, height: area.height, mode: mode)
    }
}

/// The title bar and toolbar around a window's content: its frame less its content layout rect,
/// the part the video fills. Measured only while the window is not full screen, where the chrome
/// is hidden.
enum FitThisMacWindowChrome {
    static func chrome(frameSize: CGSize, contentLayoutSize: CGSize) -> CGSize {
        CGSize(width: max(0, frameSize.width - contentLayoutSize.width), height: max(0, frameSize.height - contentLayoutSize.height))
    }

    /// For a window that has never been seen out of full screen: the title bar alone, from the
    /// window's windowed style mask. The toolbar's height cannot be read while it is hidden.
    @MainActor
    static func titleBarOnly(styleMask: NSWindow.StyleMask) -> CGSize {
        var mask = styleMask
        mask.remove(.fullScreen)
        mask.remove(.fullSizeContentView)
        let content = NSRect(x: 0, y: 0, width: 1000, height: 1000)
        let frame = NSWindow.frameRect(forContentRect: content, styleMask: mask)
        return CGSize(width: frame.width - content.width, height: frame.height - content.height)
    }
}

// MARK: - Where the video goes

/// How the video sits in its view.
enum VideoPlacement: Equatable {
    /// Scaled to fit, aspect kept, centred: black bars on two sides.
    case fit
    /// Each video pixel covers `pointsPerPixel` view points, centred, with black around it.
    /// `backingScale` is the screen's, so the picture's edges land on whole device pixels.
    case exact(pointsPerPixel: CGFloat, backingScale: CGFloat)

    /// How the picture is filtered as it is scaled onto the screen. At exact scale each video
    /// pixel covers whole device pixels (2×2 for Points on Retina, 1×1 for Pixels – Sharp), so
    /// nearest neighbour copies it with hard edges; smoothing would only blur them. Scaled to
    /// fit, the picture is resampled and stays smooth (linear), as before.
    var scalingFilter: CALayerContentsFilter {
        switch self {
        case .fit: return .linear
        case .exact: return .nearest
        }
    }
}

extension FitThisMac {
    /// How to place a `videoSize` stream in a view of `viewSize`: at exact scale when the stream
    /// is one of this screen's Fit this Mac sizes for `mode` and the view has room for it at that
    /// scale; scaled to fit otherwise.
    ///
    /// - Points: one video pixel per point.
    /// - Pixels – Sharp: one video pixel per device pixel.
    /// - Pixels – Smooth: always scaled to fit; it is meant to be scaled.
    static func placement(
        videoSize: CGSize?,
        viewSize: CGSize,
        mode: Mode,
        fits: [Fit],
        backingScale: CGFloat
    ) -> VideoPlacement {
        guard mode != .pixelsSmooth, let videoSize, videoSize.width > 0, videoSize.height > 0, backingScale > 0 else {
            return .fit
        }
        let isFitted = fits.contains { CGFloat($0.width) == videoSize.width && CGFloat($0.height) == videoSize.height }
        guard isFitted else { return .fit }
        let pointsPerPixel: CGFloat = mode == .points ? 1 : 1 / backingScale
        // A device pixel of slack: a window held to the video's aspect can come out a fraction
        // short of the exact size.
        let slack = 1 / backingScale
        guard videoSize.width * pointsPerPixel <= viewSize.width + slack,
              videoSize.height * pointsPerPixel <= viewSize.height + slack else {
            return .fit
        }
        return .exact(pointsPerPixel: pointsPerPixel, backingScale: backingScale)
    }
}

// MARK: - One window's view of its screen

/// Hands the console window to its `FitThisMacModel` as soon as this view is in it.
///
/// AppKit tells a view when it moves into a window (`viewDidMoveToWindow`). SwiftUI's
/// `updateNSView` is not run again for that: a hook that reads `nsView.window` there sees nil on
/// its first pass, before the view is in the window, and may never run again. That is what kept
/// the model without a window, and the EDID menu's Fit this Mac entries disabled.
struct FitThisMacWindowHook: NSViewRepresentable {
    let model: FitThisMacModel

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView(frame: .zero)
        view.onWindow = { [weak model] window in
            // After the current pass: measuring publishes the areas, which SwiftUI must not see
            // in the middle of an update.
            Task { @MainActor in
                model?.attach(to: window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: WindowView, context: Context) {}

    final class WindowView: NSView {
        var onWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                onWindow?(window)
            }
        }
    }
}

/// Fit this Mac for one console window: the areas on the window's screen, kept up to date as the
/// window moves between screens and the screens change, and the mode, which is kept on this Mac
/// for every window.
@MainActor
final class FitThisMacModel: ObservableObject {
    /// Where the mode is stored, in `AppEnvironment.defaults`.
    nonisolated static let modeKey = "fitThisMacMode"

    /// The window's screen's areas; nil before the window is known.
    @Published private(set) var areas: FitThisMacAreas?

    /// Whether a window has been attached (`FitThisMacWindowHook`).
    var hasWindow: Bool { window != nil }

    /// Points, Pixels – Sharp or Pixels – Smooth. Points until chosen.
    @Published var mode: FitThisMac.Mode {
        didSet {
            guard mode != oldValue else { return }
            defaults.set(mode.rawValue, forKey: Self.modeKey)
        }
    }

    private let defaults: UserDefaults
    private weak var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    /// The window's chrome, last measured while it was not full screen.
    private var windowedChrome: CGSize?

    init(defaults: UserDefaults = AppEnvironment.defaults) {
        self.defaults = defaults
        mode = Self.storedMode(in: defaults)
        // Another window changing the mode changes it here too.
        observers.append(NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.readStoredMode() }
        })
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    nonisolated static func storedMode(in defaults: UserDefaults) -> FitThisMac.Mode {
        defaults.string(forKey: modeKey).flatMap(FitThisMac.Mode.init(rawValue:)) ?? .points
    }

    private func readStoredMode() {
        let stored = Self.storedMode(in: defaults)
        if stored != mode { mode = stored }
    }

    /// Follows `window`: its screen, its chrome, and screen changes (resolution, arrangement,
    /// the Dock).
    func attach(to window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        let center = NotificationCenter.default
        let windowNotes = [
            NSWindow.didChangeScreenNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.didExitFullScreenNotification,
        ]
        for name in windowNotes {
            observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.recompute() }
            })
        }
        // Resolution, arrangement and Dock changes.
        observers.append(center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.recompute() }
        })
        recompute()
    }

    /// Measures the window's screen again. Also run as the settings panel opens.
    func recompute() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let isFullScreen = window.styleMask.contains(.fullScreen)
        if !isFullScreen {
            windowedChrome = FitThisMacWindowChrome.chrome(
                frameSize: window.frame.size,
                contentLayoutSize: window.contentLayoutRect.size
            )
        }
        let chrome = windowedChrome ?? FitThisMacWindowChrome.titleBarOnly(styleMask: window.styleMask)
        let measured = FitThisMacAreas(screen: FitThisMacScreen(screen), windowChrome: chrome)
        if measured != areas { areas = measured }
    }

    // MARK: The entry last chosen for each KVM

    /// Where the entry last chosen for each KVM on this Mac is kept, in `AppEnvironment.defaults`:
    /// one dictionary from the saved device's id (`KVMDevice.id`, "saved-…") to the entry
    /// (`FitThisMacTarget.rawValue`). The refit offer applies that entry.
    nonisolated static let lastEntriesKey = "overlook.fit_this_mac_last_entry.v1"

    private var lastEntries: [String: String] {
        (defaults.dictionary(forKey: Self.lastEntriesKey) as? [String: String]) ?? [:]
    }

    /// Full screen or Maximized window, as last chosen in the EDID menu for the saved device
    /// `deviceID` on this Mac; nil when neither has been chosen for it here.
    func lastEntry(forDeviceID deviceID: String) -> FitThisMacTarget? {
        lastEntries[deviceID].flatMap(FitThisMacTarget.init(rawValue:))
    }

    /// Remembers `target` as the entry last chosen for the saved device `deviceID`.
    func rememberEntry(_ target: FitThisMacTarget, forDeviceID deviceID: String) {
        var entries = lastEntries
        guard entries[deviceID] != target.rawValue else { return }
        entries[deviceID] = target.rawValue
        defaults.set(entries, forKey: Self.lastEntriesKey)
    }

    /// For tests: the areas as if measured.
    func setAreas(_ areas: FitThisMacAreas?) {
        self.areas = areas
    }

    /// The entry's size and refresh for the current mode; nil before the screen is known or when
    /// the area is too small.
    func fit(_ target: FitThisMacTarget) -> FitThisMac.Fit? {
        areas?.fit(target, mode: mode)
    }

    /// Where the video goes in a view of `viewSize`.
    func placement(videoSize: CGSize?, viewSize: CGSize) -> VideoPlacement {
        guard let areas else { return .fit }
        return FitThisMac.placement(
            videoSize: videoSize,
            viewSize: viewSize,
            mode: mode,
            fits: FitThisMacTarget.allCases.compactMap { areas.fit($0, mode: mode) },
            backingScale: areas.backingScale
        )
    }
}
