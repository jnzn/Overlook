import AppKit
import ApplicationServices
import CoreGraphics

// MARK: - When the tap is wanted

/// Settings › Input › "Send macOS shortcuts to the target": while keys are going to the target,
/// the shortcuts macOS keeps for itself (⌘Tab, ⌘Space, Mission Control's ⌃ arrows, ⇧⌘3/4/5 and the
/// rest) go to the target too. A local event monitor never sees those, because macOS acts on them
/// before the app gets the key; an active event tap (`SystemShortcutTap`) sees every key first and
/// can keep it from macOS.
///
/// The tap exists only while it is wanted: the setting is on, macOS allows Overlook Accessibility
/// access (an event tap that keeps events from the system needs it), Overlook is the active app,
/// a console window is key, its keys are going to the target, and it is not view only. Every
/// console's input manager asks this about its own window, and only one window is key, so at
/// most one tap exists.
enum SystemShortcutTapPolicy {
    static func wantsTap(
        isEnabled: Bool,
        isAccessAllowed: Bool,
        isAppActive: Bool,
        isWindowKey: Bool,
        isCapturingKeys: Bool,
        isViewOnly: Bool
    ) -> Bool {
        isEnabled && isAccessAllowed && isAppActive && isWindowKey && isCapturingKeys && !isViewOnly
    }

    /// Whether the tap takes a key event it sees (the input manager handles it, and macOS and the
    /// app never get it) or lets it go on as it was. It is let go while a menu is open, so the
    /// menu's keys work, and whenever the tap is not wanted any more but has not been removed yet.
    static func takesEvent(
        isAppActive: Bool,
        isWindowKey: Bool,
        isCapturingKeys: Bool,
        isViewOnly: Bool,
        isMenuOpen: Bool
    ) -> Bool {
        isAppActive && isWindowKey && isCapturingKeys && !isViewOnly && !isMenuOpen
    }

    /// macOS turns a tap off when its callback is too slow, or when the user's own input asks it to
    /// (secure input, for one). It is turned straight back on.
    static func isTapDisabledNotice(_ type: CGEventType) -> Bool {
        type == .tapDisabledByTimeout || type == .tapDisabledByUserInput
    }

    /// The events the tap asks for.
    static let eventMask: CGEventMask =
        (CGEventMask(1) << CGEventType.keyDown.rawValue)
        | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
}

// MARK: - The tap

/// What the input manager needs of an event tap; the tests stand in one of their own.
@MainActor
protocol SystemShortcutTapping: AnyObject {
    var isInstalled: Bool { get }
    /// Gets each key event while installed; true when it took the event, which then goes nowhere
    /// else.
    var handle: ((CGEvent) -> Bool)? { get set }
    /// Called after macOS turned the tap off and it was turned back on: key events may have been
    /// missed meanwhile.
    var onReenabled: (() -> Void)? { get set }
    /// Creates and enables the tap; false when macOS refuses it (no Accessibility access).
    func install() -> Bool
    func remove()
}

/// An active `CGEvent` tap for key-down, key-up and modifier changes, at the HID level when macOS
/// allows it (before any system shortcut is matched) and at the session level otherwise. Its run
/// loop source is on the main run loop in the common modes, so the callback runs on the main
/// thread, and `handle` is called there.
@MainActor
final class SystemShortcutTap: SystemShortcutTapping {
    var handle: ((CGEvent) -> Bool)?
    var onReenabled: (() -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// While `handle` runs, inside the tap's own callback. A key handled there can remove the tap
    /// (⇧⌘M turning view only on): it is turned off at once, and let go of once the callback is
    /// over.
    private var isHandling = false
    private var removesAfterHandling = false

    var isInstalled: Bool { tap != nil && !removesAfterHandling }

    deinit {
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
    }

    func install() -> Bool {
        if removesAfterHandling, let tap {
            // Removed and installed again within one key's handling: keep the tap after all.
            removesAfterHandling = false
            CGEvent.tapEnable(tap: tap, enable: true)
            return true
        }
        guard tap == nil else { return true }
        // This object comes back to the callback through `userInfo`, unretained: it outlives the
        // tap, which it removes before it goes.
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        for location in [CGEventTapLocation.cghidEventTap, .cgSessionEventTap] {
            guard let port = CGEvent.tapCreate(
                tap: location,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: SystemShortcutTapPolicy.eventMask,
                callback: systemShortcutTapCallback,
                userInfo: userInfo
            ) else { continue }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            tap = port
            self.source = source
            return true
        }
        return false
    }

    func remove() {
        if isHandling {
            if let tap {
                CGEvent.tapEnable(tap: tap, enable: false)
            }
            removesAfterHandling = tap != nil
            return
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        tap = nil
        source = nil
    }

    /// True when the event was taken. Called by `systemShortcutTapCallback`, on the main thread.
    fileprivate func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if SystemShortcutTapPolicy.isTapDisabledNotice(type) {
            if let tap, !removesAfterHandling {
                CGEvent.tapEnable(tap: tap, enable: true)
                onReenabled?()
            }
            return false
        }
        switch type {
        case .keyDown, .keyUp, .flagsChanged:
            isHandling = true
            let taken = handle?(event) ?? false
            isHandling = false
            if removesAfterHandling {
                removesAfterHandling = false
                remove()
            }
            return taken
        default:
            return false
        }
    }
}

/// The tap's callback: a C function, so a plain function rather than a closure in the class. The
/// run loop source is on the main run loop, so this runs on the main thread.
private func systemShortcutTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let owner = Unmanaged<SystemShortcutTap>.fromOpaque(userInfo).takeUnretainedValue()
    let taken = MainActor.assumeIsolated { owner.receive(type, event) }
    return taken ? nil : Unmanaged.passUnretained(event)
}

// MARK: - Accessibility access

/// Whether macOS allows Overlook Accessibility access, which the tap needs, and the way to ask for
/// it. Settings › Input shows it, refreshed whenever a window becomes key (coming back from System
/// Settings, say).
@MainActor
final class AccessibilityAccessModel: ObservableObject {
    @Published private(set) var isAllowed: Bool

    private let isTrusted: () -> Bool

    /// `isTrusted` is for tests; the app asks macOS.
    init(isTrusted: @escaping () -> Bool = { AXIsProcessTrusted() }) {
        self.isTrusted = isTrusted
        isAllowed = isTrusted()
    }

    func refresh() {
        let allowed = isTrusted()
        if allowed != isAllowed {
            isAllowed = allowed
        }
    }

    /// System Settings › Privacy & Security › Accessibility.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    /// Asks macOS to prompt for access, which also lists Overlook in System Settings › Privacy &
    /// Security › Accessibility, and opens that pane, where the switch is. (macOS prompts only
    /// once; after that the pane is the way.)
    func request() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        NSWorkspace.shared.open(Self.settingsURL)
        refresh()
    }
}
