import AppKit
import Foundation
import Testing
@testable import Overlook

/// Clean view (⌃⌘C, View › Clean View): only the video, where it was on screen, with the chrome
/// put back as it was on the way out.
@MainActor
@Suite("Clean view: frames")
struct CleanViewGeometryTests {
    /// A 960 × 540 video under a 52-point title bar and toolbar.
    static let frame = NSRect(x: 200, y: 300, width: 960, height: 592)
    static let layout = NSRect(x: 0, y: 0, width: 960, height: 540)

    @Test func theCleanWindowIsTheRectTheVideoHad() {
        let clean = CleanViewGeometry.cleanFrame(windowFrame: Self.frame, contentLayoutRect: Self.layout)
        #expect(clean == NSRect(x: 200, y: 300, width: 960, height: 540))
        // The video's top-left corner on screen does not move.
        #expect(clean.maxY == Self.frame.maxY - 52)
    }

    @Test func leavingUnmovedGivesBackTheExactFrame() {
        let clean = CleanViewGeometry.cleanFrame(windowFrame: Self.frame, contentLayoutRect: Self.layout)
        let back = CleanViewGeometry.restoredFrame(
            savedFrame: Self.frame,
            cleanFrame: clean,
            currentFrame: clean.offsetBy(dx: 0.25, dy: -0.25),
            contentLayoutRect: Self.layout,
            visibleFrame: NSRect(x: 0, y: 0, width: 1728, height: 1079)
        )
        #expect(back == Self.frame)
    }

    /// Moved or resized in clean view: the chrome goes back around the video where it is now.
    @Test func leavingAfterAMoveKeepsTheMove() {
        let clean = CleanViewGeometry.cleanFrame(windowFrame: Self.frame, contentLayoutRect: Self.layout)
        let moved = NSRect(x: 400, y: 100, width: 640, height: 360)
        let back = CleanViewGeometry.restoredFrame(
            savedFrame: Self.frame,
            cleanFrame: clean,
            currentFrame: moved,
            contentLayoutRect: Self.layout,
            visibleFrame: NSRect(x: 0, y: 0, width: 1728, height: 1079)
        )
        #expect(back == NSRect(x: 400, y: 100, width: 640, height: 412))
    }

    /// A video pushed up to the top of the screen gets its title bar back below the menu bar.
    @Test func theTitleBarComesBackOnScreen() {
        let clean = CleanViewGeometry.cleanFrame(windowFrame: Self.frame, contentLayoutRect: Self.layout)
        let visible = NSRect(x: 0, y: 0, width: 1728, height: 1079)
        let atTop = NSRect(x: 0, y: 1079 - 540, width: 960, height: 540)
        let back = CleanViewGeometry.restoredFrame(
            savedFrame: Self.frame,
            cleanFrame: clean,
            currentFrame: atTop,
            contentLayoutRect: Self.layout,
            visibleFrame: visible
        )
        #expect(back.maxY == visible.maxY)
        #expect(back.size == NSSize(width: 960, height: 592))
    }

    @Test func theVideoFillsTheWholeCleanWindow() {
        #expect(CleanViewGeometry.videoAreaSize(windowFrame: Self.frame, contentLayoutRect: Self.layout, isCleanView: false) == NSSize(width: 960, height: 540))
        #expect(CleanViewGeometry.videoAreaSize(windowFrame: Self.frame, contentLayoutRect: Self.layout, isCleanView: true) == NSSize(width: 960, height: 592))
    }

    @Test func theDragStripIsAFewPoints() {
        #expect(CleanViewGeometry.dragStripHeight == 6)
    }

    @Test func aDragMovesTheWindowAsFarAsThePointer() {
        let drag = WindowDragTracker(windowOrigin: NSPoint(x: 100, y: 200), mouseAtPress: NSPoint(x: 500, y: 700))
        #expect(drag.origin(forMouse: NSPoint(x: 530, y: 690)) == NSPoint(x: 130, y: 190))
        #expect(drag.origin(forMouse: NSPoint(x: 500, y: 700)) == NSPoint(x: 100, y: 200))
    }

    /// The window's own title, which a meeting app's window picker lists, is the device's name
    /// alone in and out of clean view: nothing in it changes while the connection does.
    @Test func theTitleStaysPutForMeetingWindowPickers() {
        let device = Fixtures.device(nickname: "Rack 3")
        #expect(ContentView.titleDevice(connectedDevice: device, selectedDevice: nil, isConnected: true)?.displayName == "Rack 3")
        #expect(ContentView.titleDevice(connectedDevice: nil, selectedDevice: device, isConnected: false)?.displayName == "Rack 3")
        #expect(ContentView.titleDevice(connectedDevice: nil, selectedDevice: nil, isConnected: false) == nil)
        #expect(ConsoleTitle.noDeviceName == "Overlook")
    }
}

@MainActor
@Suite("Clean view: the chord")
struct CleanViewChordTests {
    static let us = FakeShortcutLayouts.us

    @Test func controlCommandCIsCleanView() {
        #expect(InputManager.interceptedChord(keyCode: 8, modifiers: [.control, .command], layouts: Self.us) == .toggleCleanView)
        // ⇧⌘C is still OCR selection, and ⌘C, ⌃⇧⌘C and ⌃⌥⌘C are the target's.
        #expect(InputManager.interceptedChord(keyCode: 8, modifiers: [.shift, .command], layouts: Self.us) == .copyMode)
        #expect(InputManager.interceptedChord(keyCode: 8, modifiers: .command, layouts: Self.us) == nil)
        #expect(InputManager.interceptedChord(keyCode: 8, modifiers: [.control, .shift, .command], layouts: Self.us) == nil)
        #expect(InputManager.interceptedChord(keyCode: 8, modifiers: [.control, .option, .command], layouts: Self.us) == nil)
        #expect(OverlookShortcut.all.contains(OverlookShortcut(keys: "⌃⌘C", action: "Toggle clean view")))
    }

    @Test func underCaptureItIsKeptOncePerPress() {
        let scratch = ScratchDefaults()
        let input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        input.shortcutLayouts = Self.us
        var sent: [InputManager.SentInput] = []
        var shortcuts: [InputManager.LocalShortcut] = []
        input.sentInputObserver = { sent.append($0) }
        input.onLocalShortcut = { shortcuts.append($0) }
        input.startKeyboardCapture()
        input.windowDidBecomeKey(windowNumber: 9_401)
        for isARepeat in [false, true, true] {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.control, .command], timestamp: 0,
                windowNumber: 9_401, context: nil, characters: "c", charactersIgnoringModifiers: "c",
                isARepeat: isARepeat, keyCode: 8
            )!
            #expect(input.routeMonitoredKeyEvent(event) == nil)
        }
        #expect(shortcuts == [.toggleCleanView])
        #expect(sent.isEmpty)
        input.stopKeyboardCapture()
    }
}

/// On a window that is never shown.
@MainActor
@Suite("Clean view: the window")
struct CleanViewWindowTests {
    let window: NSWindow
    let state = ConsoleWindowState()

    init() {
        window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 960, height: 540),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        state.attach(to: window)
    }

    @Test func onlyTheVideoIsLeftWhereItWas() {
        let before = window.frame
        let layout = window.contentLayoutRect
        #expect(state.canToggleCleanView)

        state.setCleanView(true)
        #expect(state.isCleanView)
        #expect(window.styleMask.contains(.titled))
        #expect(window.styleMask.contains(.resizable))
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.titleVisibility == .hidden)
        #expect(window.titlebarAppearsTransparent)
        #expect(!window.hasShadow)
        #expect(!window.isMovable)
        #expect(window.standardWindowButton(.closeButton)?.isHidden != false)
        #expect(CleanViewGeometry.isSame(window.frame, CleanViewGeometry.cleanFrame(windowFrame: before, contentLayoutRect: layout)))
        // The video is the whole window now.
        #expect(state.videoAreaSize(of: window) == window.frame.size)
        window.close()
    }

    @Test func leavingPutsEverythingBack() {
        let before = window.frame
        let titleVisibility = window.titleVisibility
        let transparent = window.titlebarAppearsTransparent
        let shadow = window.hasShadow

        state.toggleCleanView()
        state.toggleCleanView()

        #expect(!state.isCleanView)
        #expect(CleanViewGeometry.isSame(window.frame, before))
        #expect(!window.styleMask.contains(.fullSizeContentView))
        #expect(window.titleVisibility == titleVisibility)
        #expect(window.titlebarAppearsTransparent == transparent)
        #expect(window.hasShadow == shadow)
        #expect(window.isMovable)
        #expect(window.standardWindowButton(.closeButton)?.isHidden != true)
        window.close()
    }

    /// Going into full screen ends clean view first, leaving the frame to full screen. Clean view
    /// sets no frame on the way; putting the title bar back makes AppKit keep the content size, so
    /// the video keeps the area it had in clean view, with the title bar above it again.
    @Test func fullScreenEndsIt() async {
        state.setCleanView(true)
        let clean = window.frame
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        #expect(await waitUntil { !state.isCleanView })
        #expect(window.hasShadow)
        #expect(!window.styleMask.contains(.fullSizeContentView))
        #expect(CleanViewGeometry.isSame(window.contentRect(forFrameRect: window.frame), clean))
        #expect(state.videoAreaSize(of: window) == clean.size)
        window.close()
    }

    @Test func theSessionsChordTogglesItsOwnWindow() {
        let scratch = ScratchDefaults()
        let catalog = Fixtures.catalog(scratch)
        let session = ConsoleSession(catalog: catalog, defaults: scratch.defaults, link: RecordingSessionLink(catalog: catalog), connectionLog: .inMemory())
        session.windowState.attach(to: window)
        session.perform(.toggleCleanView)
        #expect(session.windowState.isCleanView)
        session.perform(.toggleCleanView)
        #expect(!session.windowState.isCleanView)
        window.close()
    }

    @Test func withoutAWindowThereIsNothingToClean() {
        let detached = ConsoleWindowState()
        #expect(!detached.canToggleCleanView)
        detached.setCleanView(true)
        #expect(!detached.isCleanView)
        window.close()
    }
}
