import AppKit
import CoreGraphics

/// Native pixels in full screen: while Overlook is the active app and its main window is in
/// full screen, that window's display runs at exactly twice the panel's own size in points
/// (a 2560×1664 panel at "looks like 1280×832"), so one device pixel is one panel pixel and a
/// Pixels – Sharp stream lands on the panel 1:1. Any other time the display is back on the mode
/// the operator chose (a scaled "More Space" mode, say, which macOS draws larger and shrinks to
/// the panel, softening every picture on it).
///
/// The switch is made for this app only (`CGConfigurationOption.forAppOnly`): macOS puts the
/// operator's mode back when Overlook quits, crashes included.

/// One display mode as far as the switch cares.
struct DisplayModeInfo: Equatable {
    /// "Looks like" size, in points.
    var width: Int
    var height: Int
    /// What the display is driven at, in pixels.
    var pixelWidth: Int
    var pixelHeight: Int
    var refreshHz: Double
    /// Whether this is the panel's own resolution (`kDisplayModeNativeFlag`).
    var isNative: Bool
    var isUsableForDesktopGUI: Bool

    var isHiDPI: Bool { pixelWidth == width * 2 && pixelHeight == height * 2 }

    /// `1710x1112 (3420x2224 px)`.
    var summary: String { "\(width)x\(height) (\(pixelWidth)x\(pixelHeight) px)" }
}

enum NativeDisplayMode {
    /// The panel's own size in pixels: the largest of the modes flagged native, or, when none is,
    /// the largest 1× mode.
    static func panelSize(of modes: [DisplayModeInfo]) -> (width: Int, height: Int)? {
        let native = modes.filter(\.isNative)
        let pool = native.isEmpty ? modes.filter { $0.width == $0.pixelWidth } : native
        return pool.max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
            .map { ($0.pixelWidth, $0.pixelHeight) }
    }

    /// The mode to switch to from `current`, or nil when `current` already shows the panel's
    /// pixels 1:1 (or no mode does): the HiDPI mode drawn at exactly the panel's size, at the
    /// current refresh rate when that is on offer.
    static func target(current: DisplayModeInfo, modes: [DisplayModeInfo]) -> DisplayModeInfo? {
        guard let panel = panelSize(of: modes) else { return nil }
        if current.pixelWidth == panel.width, current.pixelHeight == panel.height { return nil }
        let candidates = modes.filter {
            $0.isHiDPI && $0.isUsableForDesktopGUI && $0.pixelWidth == panel.width && $0.pixelHeight == panel.height
        }
        return candidates.min {
            abs($0.refreshHz - current.refreshHz) < abs($1.refreshHz - current.refreshHz)
        }
    }

    /// Whether the display should be at native pixels now.
    static func wantsNative(isEnabled: Bool, appIsActive: Bool, mainWindowIsFullScreen: Bool) -> Bool {
        isEnabled && appIsActive && mainWindowIsFullScreen
    }
}

/// The CoreGraphics calls the switch makes, gathered so a test can stand in for the display.
struct DisplayModeHardware {
    /// The display's current mode and every mode it offers, duplicates of low resolutions
    /// included (HiDPI modes are among those); nil when the display cannot be read.
    var modes: (_ display: CGDirectDisplayID) -> (current: DisplayModeInfo, all: [DisplayModeInfo])?
    /// Switches `display` to the mode matching `mode`, for this app only. True when it took.
    var apply: (_ display: CGDirectDisplayID, _ mode: DisplayModeInfo) -> Bool
    /// Puts every display back on the operator's own modes.
    var restore: () -> Void

    static let live = DisplayModeHardware(
        modes: { display in
            guard let current = CGDisplayCopyDisplayMode(display) else { return nil }
            let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
            let all = (CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode]) ?? []
            return (info(current), all.map(info))
        },
        apply: { display, wanted in
            let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
            let all = (CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode]) ?? []
            guard let mode = all.first(where: { info($0) == wanted }) else { return false }
            var config: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
            guard CGConfigureDisplayWithDisplayMode(config, display, mode, nil) == .success else {
                CGCancelDisplayConfiguration(config)
                return false
            }
            return CGCompleteDisplayConfiguration(config, .forAppOnly) == .success
        },
        restore: { CGRestorePermanentDisplayConfiguration() }
    )

    private static func info(_ mode: CGDisplayMode) -> DisplayModeInfo {
        DisplayModeInfo(
            width: mode.width,
            height: mode.height,
            pixelWidth: mode.pixelWidth,
            pixelHeight: mode.pixelHeight,
            refreshHz: mode.refreshRate,
            isNative: mode.ioFlags & UInt32(kDisplayModeNativeFlag) != 0,
            isUsableForDesktopGUI: mode.isUsableForDesktopGUI()
        )
    }
}

/// Follows the app and its windows and switches the display in and out of native pixels. One for
/// the app: the display mode belongs to the whole Mac, not to a window.
@MainActor
final class NativeDisplayModeController {
    static let shared = NativeDisplayModeController(preferences: .shared, hardware: .live, log: ConnectionLog.shared)

    private let preferences: DisplayPreferences
    private let hardware: DisplayModeHardware
    private let log: ConnectionLogging?
    /// The display switched, and the mode it was on; nil while nothing is switched.
    private(set) var switched: (display: CGDirectDisplayID, from: DisplayModeInfo, to: DisplayModeInfo)?
    private var observers: [NSObjectProtocol] = []
    private var pending: DispatchWorkItem?

    /// What the controller reads of the app; replaced in tests.
    var appIsActive: () -> Bool = { NSApp.isActive }
    /// The main window's display when that window is in full screen, else nil.
    var fullScreenMainWindowDisplay: () -> CGDirectDisplayID? = {
        guard let window = NSApp.mainWindow, window.styleMask.contains(.fullScreen),
              let screen = window.screen,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return nil }
        return CGDirectDisplayID(number.uint32Value)
    }

    init(preferences: DisplayPreferences, hardware: DisplayModeHardware, log: ConnectionLogging?) {
        self.preferences = preferences
        self.hardware = hardware
        self.log = log
    }

    /// Starts following the app. Idempotent.
    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSApplication.didBecomeActiveNotification,
            NSApplication.didResignActiveNotification,
            NSWindow.willEnterFullScreenNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.willExitFullScreenNotification,
            NSWindow.didExitFullScreenNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.didResignMainNotification,
            NSWindow.willCloseNotification,
            NSWindow.didChangeScreenNotification,
            UserDefaults.didChangeNotification,
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    // Leaving full screen restores at once, before the window shrinks, so the
                    // way out is not drawn at the wrong size; everything else waits for the
                    // app's windows to settle.
                    guard let self else { return }
                    switch note.name {
                    case NSWindow.willEnterFullScreenNotification:
                        // Before the animation: macOS then lays the full-screen window out once,
                        // at the size it keeps. Switched during the animation (0.25 s after the
                        // window's notifications, as before), the window came out shifted up on
                        // the Air on 2026-12-08.
                        self.isInTransition = true
                        self.pending?.cancel()
                        if let window = note.object as? NSWindow, let display = Self.displayID(of: window) {
                            self.update(fullScreenDisplay: display)
                        }
                    case NSWindow.didEnterFullScreenNotification:
                        self.isInTransition = false
                        if let window = note.object as? NSWindow {
                            self.logFullScreenState(window, when: "entered full screen")
                        }
                        self.scheduleUpdate()
                    case NSWindow.willExitFullScreenNotification:
                        self.isInTransition = true
                        self.pending?.cancel()
                        self.restoreIfSwitched(reason: "leaving full screen")
                    case NSWindow.didExitFullScreenNotification:
                        self.isInTransition = false
                        self.scheduleUpdate()
                    default:
                        // Not in the middle of an animation: it ends with its own update.
                        if !self.isInTransition { self.scheduleUpdate() }
                    }
                }
            })
        }
        scheduleUpdate()
    }

    /// Updates after the burst of notifications one change raises (resign main, become main,
    /// resign active come close together).
    private func scheduleUpdate() {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.update() }
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    /// A window is going into or out of full screen: updates wait for it to finish.
    private var isInTransition = false

    static func displayID(of window: NSWindow) -> CGDirectDisplayID? {
        guard let number = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        return CGDirectDisplayID(number.uint32Value)
    }

    /// Switches or restores to match the app's state now. `fullScreenDisplay` stands in for the
    /// main window's display when a window is about to go full screen (it is not full screen yet).
    func update(fullScreenDisplay: CGDirectDisplayID? = nil) {
        let display = fullScreenDisplay ?? fullScreenMainWindowDisplay()
        let wanted = NativeDisplayMode.wantsNative(
            isEnabled: preferences.nativePixelsInFullScreen,
            appIsActive: appIsActive(),
            mainWindowIsFullScreen: display != nil
        )
        guard wanted, let display else {
            restoreIfSwitched(reason: preferences.nativePixelsInFullScreen ? "Overlook not in front in full screen" : "turned off")
            return
        }
        if let switched, switched.display == display { return }
        if switched != nil { restoreIfSwitched(reason: "moved to another display") }
        guard let modes = hardware.modes(display),
              let target = NativeDisplayMode.target(current: modes.current, modes: modes.all) else { return }
        if hardware.apply(display, target) {
            switched = (display, modes.current, target)
            log?.notice(.lifecycle, "Display switched to native pixels for full screen: \(modes.current.summary) → \(target.summary)")
            if let window = NSApp.mainWindow {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak window] in
                    guard let window else { return }
                    MainActor.assumeIsolated { self?.logFullScreenState(window, when: "1.5 s after the display switch") }
                }
            }
        } else {
            log?.warning(.lifecycle, "Display could not switch to native pixels (\(target.summary)); staying at \(modes.current.summary)")
        }
    }

    /// What macOS has applied to a full-screen window: whether the menu bar and toolbar
    /// auto-hide, and whether the window still matches its screen.
    private func logFullScreenState(_ window: NSWindow, when: String) {
        let options = NSApp.presentationOptions
        let current = NSApp.currentSystemPresentationOptions
        let frame = window.frame.size
        let origin = window.frame.origin
        let screen = window.screen?.frame.size ?? .zero
        let content = window.contentLayoutRect
        func yes(_ b: Bool) -> String { b ? "yes" : "no" }
        log?.notice(.lifecycle, "Full screen \(when): app active \(yes(NSApp.isActive)), "
            + "menu bar auto-hide asked \(yes(options.contains(.autoHideMenuBar))) / in effect \(yes(current.contains(.autoHideMenuBar))), "
            + "toolbar auto-hide asked \(yes(options.contains(.autoHideToolbar))) / in effect \(yes(current.contains(.autoHideToolbar))), "
            + "window \(Int(frame.width))x\(Int(frame.height)) at (\(Int(origin.x)), \(Int(origin.y))) on screen \(Int(screen.width))x\(Int(screen.height)) pt, "
            + "content \(Int(content.width))x\(Int(content.height)) at y \(Int(content.minY))")
    }

    private func restoreIfSwitched(reason: String) {
        guard let switched else { return }
        hardware.restore()
        self.switched = nil
        log?.notice(.lifecycle, "Display back to \(switched.from.summary) (\(reason))")
    }
}
