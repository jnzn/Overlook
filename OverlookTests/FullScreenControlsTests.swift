import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Overlook

@Suite("Full-screen controls bar: when it shows")
struct FullScreenControlsVisibilityTests {
    typealias Visibility = FullScreenControlsVisibility

    /// In full screen, with the bar in the window.
    private func available() -> Visibility {
        var visibility = Visibility()
        visibility.becameAvailable()
        return visibility
    }

    private func shown() -> Visibility {
        var visibility = available()
        visibility.toggle()
        return visibility
    }

    @Test func theShortcutTogglesItOnAndOff() {
        var visibility = available()
        #expect(!visibility.isShown)
        let taken1 = visibility.toggle()
        #expect(taken1)
        #expect(visibility.isShown)
        let taken2 = visibility.toggle()
        #expect(taken2)
        #expect(!visibility.isShown)
    }

    @Test func outsideFullScreenTheShortcutDoesNothing() {
        var visibility = Visibility()
        let taken3 = visibility.toggle()
        #expect(!taken3)
        #expect(!visibility.isShown)
        let taken4 = visibility.escape()
        #expect(!taken4)
        let taken5 = visibility.videoClicked()
        #expect(!taken5)
    }

    @Test func escapeTakesItDownAndIsTakenOnlyWhileItIsUp() {
        var visibility = shown()
        let taken6 = visibility.escape()
        #expect(taken6)
        #expect(!visibility.isShown)
        // Down, Escape is the target's.
        let taken7 = visibility.escape()
        #expect(!taken7)
    }

    @Test func aClickOnTheVideoTakesItDownAndIsConsumed() {
        var visibility = shown()
        let taken8 = visibility.videoClicked()
        #expect(taken8)
        #expect(!visibility.isShown)
        // Down, a click is the video's (and the target's) as usual.
        let taken9 = visibility.videoClicked()
        #expect(!taken9)
        #expect(!visibility.isShown)
    }

    @Test func leavingFullScreenTakesItDownAndForgetsEverything() {
        var visibility = shown()
        visibility.menuOpened()
        visibility.reset()
        #expect(visibility == Visibility())
        // And the shortcut does nothing until full screen comes back.
        let taken10 = visibility.toggle()
        #expect(!taken10)
        #expect(!visibility.isShown)
    }

    @Test func anOpenMenuKeepsItUpThroughEscapeAndClicks() {
        var visibility = shown()
        visibility.menuOpened()
        #expect(visibility.isMenuOpen)
        // Both are still Overlook's, not the target's; they close the menu, and the bar stays.
        let taken11 = visibility.escape()
        #expect(taken11)
        let taken12 = visibility.videoClicked()
        #expect(taken12)
        #expect(visibility.isShown)

        visibility.menuClosed()
        #expect(!visibility.isMenuOpen)
        #expect(visibility.isShown)
        let taken13 = visibility.videoClicked()
        #expect(taken13)
        #expect(!visibility.isShown)
    }

    @Test func theShortcutTakesItDownEvenWithAMenuOpen() {
        var visibility = shown()
        visibility.menuOpened()
        let taken14 = visibility.toggle()
        #expect(taken14)
        #expect(!visibility.isShown)
        #expect(!visibility.isMenuOpen)
    }

    @Test func aMenuWhileItIsDownIsNotTheBars() {
        var visibility = available()
        visibility.menuOpened()
        #expect(!visibility.isMenuOpen)
    }
}

@Suite("Full-screen controls bar: where it sits")
struct FullScreenControlsLayoutTests {
    /// A 16-inch MacBook Pro's screen, origin at zero, with its 32 pt notch strip.
    static let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    static let notch: CGFloat = 32

    @Test func aWindowBelowTheNotchNeedsNoMoreRoom() {
        let window = CGRect(x: 0, y: 0, width: 1728, height: 1117 - 32)
        #expect(FullScreenControlsLayout.topInset(screenFrame: Self.screen, screenSafeAreaTop: Self.notch, windowFrame: window) == 0)
    }

    @Test func aWindowReachingIntoTheNotchStripPutsTheBarBelowIt() {
        #expect(FullScreenControlsLayout.topInset(screenFrame: Self.screen, screenSafeAreaTop: Self.notch, windowFrame: Self.screen) == 32)
        let partWay = CGRect(x: 0, y: 0, width: 1728, height: 1117 - 12)
        #expect(FullScreenControlsLayout.topInset(screenFrame: Self.screen, screenSafeAreaTop: Self.notch, windowFrame: partWay) == 20)
    }

    @Test func aScreenWithoutANotch() {
        let screen = CGRect(x: 1728, y: 0, width: 2560, height: 1440)
        #expect(FullScreenControlsLayout.topInset(screenFrame: screen, screenSafeAreaTop: 0, windowFrame: screen) == 0)
    }

    @Test func theGapBelowTheNotch() {
        #expect(FullScreenControls.barGap == 6)
    }

    @MainActor
    @Test func noWindowNoInset() {
        #expect(FullScreenControlsLayout.liveTopInset(in: nil) == 0)
    }
}

/// What full screen asks of macOS: the toolbar stays, and hides with the menu bar.
@MainActor
@Suite("Full screen: the toolbar")
struct FullScreenToolbarTests {
    @Test func theToolbarHidesWithTheMenuBar() {
        let proposed: NSApplication.PresentationOptions = [.fullScreen, .autoHideDock, .autoHideMenuBar]
        #expect(FullScreenPresentation.options(proposed: proposed) == [.fullScreen, .autoHideDock, .autoHideMenuBar, .autoHideToolbar])
    }

    @Test func theOptionsTheToolbarNeedsAreAlwaysThere() {
        // `.autoHideToolbar` is valid only with `.fullScreen` and `.autoHideMenuBar`.
        let options = FullScreenPresentation.options(proposed: [])
        #expect(options.contains(.fullScreen))
        #expect(options.contains(.autoHideMenuBar))
        #expect(options.contains(.autoHideToolbar))
    }

    /// Stands in for SwiftUI's delegate, which is asked first and here drops the toolbar's
    /// hiding.
    final class SwiftUIDelegate: NSObject, NSWindowDelegate {
        var asked: [NSApplication.PresentationOptions] = []

        func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions) -> NSApplication.PresentationOptions {
            asked.append(proposedOptions)
            return proposedOptions.subtracting(.autoHideToolbar)
        }
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 640, height: 400),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        let toolbar = NSToolbar(identifier: "FullScreenToolbarTests")
        window.toolbar = toolbar
        toolbar.isVisible = true
        return window
    }

    @Test func theConsoleWindowAsksForTheToolbarToHideWithTheMenuBar() throws {
        let window = makeWindow()
        let swiftUI = SwiftUIDelegate()
        window.delegate = swiftUI
        let coordinator = WindowAspectRatioSetter.Coordinator()
        coordinator.configure(window)
        defer {
            coordinator.detach()
            window.close()
        }

        let delegate = try #require(window.delegate)
        let options = delegate.window?(window, willUseFullScreenPresentationOptions: [.fullScreen, .autoHideDock, .autoHideMenuBar])
        #expect(options == [.fullScreen, .autoHideDock, .autoHideMenuBar, .autoHideToolbar])
        // SwiftUI's delegate was asked, first.
        #expect(swiftUI.asked == [[.fullScreen, .autoHideDock, .autoHideMenuBar]])
    }

    @Test func theToolbarAndTitleStayThroughFullScreen() throws {
        let window = makeWindow()
        let coordinator = WindowAspectRatioSetter.Coordinator()
        coordinator.configure(window)
        defer {
            coordinator.detach()
            window.close()
        }
        // The plain windowed chrome.
        #expect(!window.titlebarAppearsTransparent)
        #expect(!window.styleMask.contains(.fullSizeContentView))

        let delegate = try #require(window.delegate)
        delegate.windowDidEnterFullScreen?(Notification(name: NSWindow.didEnterFullScreenNotification, object: window))
        #expect(window.toolbar?.isVisible == true)
        #expect(window.titleVisibility == .visible)
        #expect(!window.titlebarAppearsTransparent)

        delegate.windowDidExitFullScreen?(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
        #expect(window.toolbar?.isVisible == true)
        #expect(window.titleVisibility == .visible)
        #expect(!window.styleMask.contains(.fullSizeContentView))
    }
}

/// The model the window's state owns: what the shortcut, Escape, a click on the video and the
/// menus reach.
@MainActor
@Suite("Full-screen controls bar: the window's model")
struct FullScreenControlsModelTests {
    @Test func nothingHappensOutsideFullScreen() {
        let model = FullScreenControlsModel()
        model.toggle()
        #expect(!model.isShown)
        #expect(!model.escape())
        #expect(!model.videoClicked())
    }

    @Test func theShortcutEscapeAndAClick() {
        let model = FullScreenControlsModel()
        model.activate()
        defer { model.deactivate() }
        #expect(model.isActive)

        model.toggle()
        #expect(model.isShown)
        model.toggle()
        #expect(!model.isShown)

        model.toggle()
        #expect(model.escape())
        #expect(!model.isShown)
        #expect(!model.escape())

        model.toggle()
        #expect(model.videoClicked())
        #expect(!model.isShown)
        #expect(!model.videoClicked())
    }

    @Test func comingUpCallsOnShowOnce() {
        let model = FullScreenControlsModel()
        var shows = 0
        model.onShow = { shows += 1 }
        model.activate()
        defer { model.deactivate() }

        model.toggle()
        #expect(shows == 1)
        // A click with a menu open keeps it up: no second call.
        model.menus.onMenuOpened?()
        _ = model.videoClicked()
        #expect(shows == 1)
        model.toggle()
        model.toggle()
        #expect(shows == 2)
    }

    @Test func leavingFullScreenTakesItDown() {
        let model = FullScreenControlsModel()
        model.activate()
        model.toggle()
        #expect(model.isShown)
        model.deactivate()
        #expect(!model.isShown)
        #expect(!model.isActive)
        // And the shortcut does nothing until full screen comes back.
        model.toggle()
        #expect(!model.isShown)
    }

    @Test func theWindowStateTakesItDownWhenFullScreenEnds() throws {
        let state = ConsoleWindowState()
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        state.attach(to: window)
        #expect(state.fullScreenControls.window === window)

        let controls = state.fullScreenControls
        controls.activate()
        controls.toggle()
        #expect(controls.isShown)

        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        #expect(!controls.isShown)
        #expect(!controls.isActive)
        state.attach(to: nil)
    }

    @Test func aMenuFromTheBarKeepsItUpUntilItCloses() {
        let model = FullScreenControlsModel()
        model.activate()
        defer { model.deactivate() }
        model.toggle()

        model.menus.onMenuOpened?()
        #expect(model.escape())
        #expect(model.videoClicked())
        #expect(model.isShown)

        model.menus.onMenuClosed?()
        // Closing the menu alone does not take it down.
        #expect(model.isShown)
        #expect(model.videoClicked())
        #expect(!model.isShown)
    }

    /// The View menu's item, and the Settings list.
    @Test func theMenuItemAndTheSettingsList() {
        #expect(FullScreenControlsCommands.menuTitle == "Show Full-Screen Controls")
        #expect(OverlookShortcut.all.contains(OverlookShortcut(keys: "⌃⌥⌘B", action: "Show or hide the full-screen controls")))
    }
}

@MainActor
@Suite("Full-screen controls: menus opened from the bar")
struct FullScreenControlsMenuTests {
    /// A window that is never shown, with the bar near its top edge, as the full-screen controls
    /// lay it out (AppKit's coordinates: y grows upwards).
    @MainActor
    private struct Layout {
        let window: NSWindow
        let bar: NSView

        static let inBar = NSPoint(x: 150, y: 80)
        static let besideBar = NSPoint(x: 500, y: 110)
        static let overVideo = NSPoint(x: 300, y: 20)

        init() {
            window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 600, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let content = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 120))
            window.contentView = content
            bar = NSView(frame: NSRect(x: 12, y: 74, width: 300, height: 40))
            content.addSubview(bar)
        }
    }

    @MainActor
    private final class Fixture {
        let layout = Layout()
        let tracker = FullScreenControlsMenuTracker()
        /// Where the pointer is, in the window; nil when the window has neither the click nor the
        /// keyboard.
        var pointer: NSPoint? = Layout.overVideo
        var opened = 0
        var closed = 0

        init() {
            tracker.register(layout.bar)
            tracker.pointerLocation = { [unowned self] _ in self.pointer }
            tracker.onMenuOpened = { [unowned self] in self.opened += 1 }
            tracker.onMenuClosed = { [unowned self] in self.closed += 1 }
            tracker.start()
        }

        func begin(_ menu: NSMenu) {
            NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        }

        func end(_ menu: NSMenu) {
            NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        }

        func tearDown() {
            tracker.stop()
            layout.window.close()
        }
    }

    @Test func aMenuClickedOpenOnTheBarIsTheBarsUntilItCloses() {
        let fixture = Fixture()
        defer { fixture.tearDown() }
        let menu = NSMenu(title: "Record")

        fixture.pointer = Layout.inBar
        fixture.begin(menu)
        #expect(fixture.opened == 1)
        #expect(fixture.tracker.isMenuOpen)

        // An item chosen over the video.
        fixture.pointer = Layout.overVideo
        fixture.end(menu)
        #expect(!fixture.tracker.isMenuOpen)
        #expect(fixture.closed == 1)
    }

    @Test func menusOpenedElsewhereAreNotTheBars() {
        let fixture = Fixture()
        defer { fixture.tearDown() }

        // Over the video, beside the bar, and from another window (no pointer here).
        fixture.pointer = Layout.overVideo
        fixture.begin(NSMenu(title: "Video"))
        fixture.pointer = Layout.besideBar
        fixture.begin(NSMenu(title: "Beside"))
        fixture.pointer = nil
        let other = NSMenu(title: "Other window")
        fixture.begin(other)
        #expect(fixture.opened == 0)
        #expect(!fixture.tracker.isMenuOpen)

        // Their closing is not reported either.
        fixture.end(other)
        #expect(fixture.closed == 0)
    }

    @Test func theMainMenuIsNeverTheBars() throws {
        let fixture = Fixture()
        defer { fixture.tearDown() }
        // The test host's own menu bar, and one of its menus.
        let mainMenu = try #require(NSApp.mainMenu)
        let submenu = try #require(mainMenu.items.compactMap(\.submenu).first)

        fixture.pointer = Layout.inBar
        fixture.begin(mainMenu)
        fixture.begin(submenu)
        #expect(fixture.opened == 0)
        fixture.end(submenu)
        fixture.end(mainMenu)
        #expect(fixture.closed == 0)
    }

    @Test func aSecondMenuKeepsItOpenUntilTheLastCloses() {
        let fixture = Fixture()
        defer { fixture.tearDown() }
        let first = NSMenu(title: "First")
        let second = NSMenu(title: "Second")
        fixture.pointer = Layout.inBar
        fixture.begin(first)
        fixture.begin(second)
        #expect(fixture.opened == 1)
        fixture.end(second)
        #expect(fixture.closed == 0)
        #expect(fixture.tracker.isMenuOpen)
        fixture.end(first)
        #expect(fixture.closed == 1)
    }

    @Test func nothingIsReportedOnceStopped() {
        let fixture = Fixture()
        defer { fixture.layout.window.close() }
        fixture.tracker.stop()
        fixture.pointer = Layout.inBar
        fixture.begin(NSMenu(title: "Record"))
        #expect(fixture.opened == 0)
    }

    @Test func aBarThatIsNotInAWindowOwnsNothing() {
        let fixture = Fixture()
        defer { fixture.tearDown() }
        fixture.layout.bar.removeFromSuperview()
        fixture.pointer = Layout.inBar
        fixture.begin(NSMenu(title: "Record"))
        #expect(fixture.opened == 0)
    }
}

@MainActor
@Suite("Full-screen controls: button sizes")
struct FullScreenControlsSizeTests {
    /// Each control on its own, as the bar shows it, at the size it asks for.
    private func size(of view: some View, session: ConsoleSession) -> CGSize {
        let host = NSHostingView(rootView: view.consoleSession(session))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    @Test func everyButtonIsTheSameSizeAndThePopUpIsAsTall() async throws {
        let scratch = ScratchDefaults()
        let catalog = Fixtures.catalog(scratch)
        let session = ControlsTestSession.make(scratch, catalog: catalog)

        let plain = size(of: Button(action: {}) { Image(systemName: "personalhotspot").consoleControlIcon() }, session: session)
        let buttons: [(String, CGSize)] = [
            ("Connections", plain),
            ("Capture region", size(of: CaptureRegionToggle(isConnected: true), session: session)),
            ("Screenshot", size(of: ScreenshotButton(), session: session)),
            ("Record", size(of: RecordingButton(), session: session)),
            ("OCR selection", size(of: OCRSelectionToggle(isConnected: true), session: session)),
            ("Copy Text from Area", size(of: OCRSnippetButton(), session: session)),
            ("Log", size(of: ConnectionLogToolbarButton(action: {}), session: session)),
            ("Settings", size(of: Button(action: {}) { Image(systemName: "gearshape").consoleControlIcon() }, session: session)),
        ]
        for (name, buttonSize) in buttons {
            #expect(buttonSize == plain, "\(name) is \(buttonSize), Connections is \(plain)")
        }

        // The log button with its dot is the size it is without.
        session.log.warning(.hid, "A problem, for the dot")
        #expect(await waitUntil { session.log.store.unseenProblemCount(for: session.log.sessionID) > 0 })
        let logWithDot = size(of: ConnectionLogToolbarButton(action: {}), session: session)
        #expect(logWithDot == plain)

        // The record-mode pop-up is wider, with its label, and as tall.
        let picker = size(of: RecordingModePicker(), session: session)
        #expect(picker.height == plain.height, "the pop-up is \(picker.height) tall, the buttons \(plain.height)")
        #expect(picker.width > plain.width)
    }
}

/// A console session that touches nothing real: scratch defaults, a log in memory.
@MainActor
enum ControlsTestSession {
    static func make(_ scratch: ScratchDefaults, catalog: KVMDeviceManager) -> ConsoleSession {
        ConsoleSession(
            catalog: catalog,
            defaults: scratch.defaults,
            link: RecordingSessionLink(catalog: catalog),
            audioPreferences: AudioPreferences(defaults: scratch.defaults),
            connectionLog: .inMemory()
        )
    }
}
