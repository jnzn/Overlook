import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Overlook

/// A console window's content as the app builds it, on a session of its own, in a window that is
/// never shown.
@MainActor
private struct TestConsoleWindow {
    let window: NSWindow
    let session: ConsoleSession

    init(_ scratch: ScratchDefaults, catalog: KVMDeviceManager, frame: NSRect = NSRect(x: 100, y: 100, width: 1200, height: 800)) {
        session = ConsoleSession(
            catalog: catalog,
            defaults: scratch.defaults,
            link: RecordingSessionLink(catalog: catalog),
            audioPreferences: AudioPreferences(defaults: scratch.defaults),
            connectionLog: .inMemory()
        )
        window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
    }

    func mount(_ catalog: KVMDeviceManager) {
        window.contentView = NSHostingView(rootView: ContentView().consoleSession(session).environmentObject(catalog))
    }

    func close() {
        window.contentView = nil
        window.close()
    }
}

@MainActor
@Suite("Console window: the window reference")
struct ConsoleWindowReferenceTests {
    /// The bug: `WindowReferenceSetter` read `nsView.window` in `updateNSView`, which SwiftUI ran
    /// once, before the view was in the window, so the window was never known: full screen was
    /// never noticed and Fit window to guest fell back to whichever window was key.
    @Test func theWindowIsKnownOnceTheViewIsInIt() async throws {
        let scratch = ScratchDefaults()
        let catalog = Fixtures.catalog(scratch)
        let console = TestConsoleWindow(scratch, catalog: catalog)
        defer { console.close() }
        #expect(console.session.windowState.window == nil)

        console.mount(catalog)
        #expect(await waitUntil { console.session.windowState.window === console.window })
        #expect(console.session.windowState.isFullScreen == false)
    }

    @Test func theChromeIsSetUpWithoutWaitingForVideo() async throws {
        let scratch = ScratchDefaults()
        let catalog = Fixtures.catalog(scratch)
        let console = TestConsoleWindow(scratch, catalog: catalog)
        defer { console.close() }
        console.window.styleMask.insert(.fullSizeContentView)
        console.window.titlebarAppearsTransparent = true

        console.mount(catalog)

        // The aspect-ratio coordinator joins the window's delegate (and swaps the chrome in and
        // out of full screen) as soon as the view is in the window, with no video yet.
        #expect(await waitUntil { WindowDelegateInterposer.installed(on: console.window) != nil })
        #expect(!console.window.styleMask.contains(.fullSizeContentView))
        #expect(!console.window.titlebarAppearsTransparent)
        // The title is set on the first pass too.
        #expect(await waitUntil { console.window.title == "Overlook" })
    }
}

@MainActor
@Suite("Console window: full screen")
struct ConsoleWindowFullScreenTests {
    @Test func isFullScreenFollowsTheWindowsNotifications() async throws {
        let scratch = ScratchDefaults()
        let catalog = Fixtures.catalog(scratch)
        let console = TestConsoleWindow(scratch, catalog: catalog)
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer {
            console.close()
            other.close()
        }
        console.mount(catalog)
        #expect(await waitUntil { console.session.windowState.window === console.window })
        let state = console.session.windowState

        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: console.window)
        #expect(state.isFullScreen)

        // Another window's full screen is not this one's.
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: other)
        #expect(state.isFullScreen)

        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: console.window)
        #expect(!state.isFullScreen)
    }

    @Test func aStateLetsGoOfItsWindow() {
        let state = ConsoleWindowState()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        state.attach(to: window)
        state.attach(to: nil)
        #expect(state.window == nil)
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        #expect(!state.isFullScreen)
    }
}

@MainActor
@Suite("Console window: Fit window to guest")
struct ConsoleWindowFitToGuestTests {
    @Test func itResizesItsOwnWindowWhenThereAreTwo() async throws {
        let scratch = ScratchDefaults()
        let catalog = Fixtures.catalog(scratch)
        let first = TestConsoleWindow(scratch, catalog: catalog, frame: NSRect(x: 100, y: 100, width: 1000, height: 700))
        let second = TestConsoleWindow(scratch, catalog: catalog, frame: NSRect(x: 200, y: 150, width: 900, height: 600))
        defer {
            first.close()
            second.close()
        }
        first.mount(catalog)
        second.mount(catalog)
        #expect(await waitUntil {
            first.session.windowState.window === first.window && second.session.windowState.window === second.window
        })
        let secondBefore = second.window.frame
        let firstTop = first.window.frame.maxY
        let firstLeft = first.window.frame.minX
        let video = CGSize(width: 640, height: 400)

        first.session.windowState.fitToGuest(videoSize: video, animate: false)

        // The first window's content is the video's size, its top-left corner where it was.
        #expect(first.window.contentLayoutRect.size == video)
        #expect(first.window.frame.maxY == firstTop)
        #expect(first.window.frame.minX == firstLeft)
        // The other window is untouched.
        #expect(second.window.frame == secondBefore)
    }

    @Test func withoutVideoNothingMoves() async throws {
        let scratch = ScratchDefaults()
        let catalog = Fixtures.catalog(scratch)
        let console = TestConsoleWindow(scratch, catalog: catalog)
        defer { console.close() }
        console.mount(catalog)
        #expect(await waitUntil { console.session.windowState.window === console.window })
        let before = console.window.frame
        console.session.windowState.fitToGuest(videoSize: nil, animate: false)
        console.session.windowState.fitToGuest(videoSize: .zero, animate: false)
        #expect(console.window.frame == before)
    }

    @Test func aLargerVideoIsFittedToTheScreenAtItsAspect() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let screen = try #require(window.screen ?? NSScreen.main)
        let frame = ConsoleWindowState.guestFrame(for: window, videoSize: CGSize(width: 7680, height: 4320))
        let chrome = window.frame.height - window.contentLayoutRect.height
        #expect(frame.width <= screen.visibleFrame.width)
        #expect(frame.height <= screen.visibleFrame.height)
        let aspect = frame.width / (frame.height - chrome)
        #expect(abs(aspect - 16.0 / 9.0) < 0.01)
    }
}
