import AppKit
import Foundation
import Testing
@testable import Overlook

/// Window › Window Size: video-area sizes from the video's size and the window's screen, which
/// ones fit, which one the window has, and the frame that gives one.
@Suite("Window Size menu: the sizes")
struct WindowSizeMenuTests {
    /// A 16-inch MacBook Pro's visible frame (below the menu bar), 2× backing.
    static let visible = CGSize(width: 1728, height: 1079)
    static let chrome = CGSize(width: 0, height: 52)
    static let fullHD = CGSize(width: 1920, height: 1080)

    private func items(_ video: CGSize = fullHD, backing: CGFloat = 2, current: CGSize = .zero, minimum: CGSize = .zero) -> [WindowSizeItem] {
        WindowSizeMenu.items(
            videoSize: video,
            backingScale: backing,
            visibleFrameSize: Self.visible,
            chromeSize: Self.chrome,
            currentVideoArea: current,
            minimumVideoArea: minimum
        )
    }

    @Test func theChoicesAreInMenuOrder() {
        #expect(items().map(\.choice) == [.scale(0.5), .scale(0.75), .scale(1), .scale(1.5), .scale(2), .fitToScreen])
    }

    /// 1× is one video pixel to one screen pixel: half the pixels in points on Retina.
    @Test func pixelForPixelOnRetinaIsHalfThePixelsInPoints() {
        let sizes = items().map(\.videoAreaSize)
        #expect(sizes == [
            CGSize(width: 480, height: 270),
            CGSize(width: 720, height: 405),
            CGSize(width: 960, height: 540),
            CGSize(width: 1440, height: 810),
            CGSize(width: 1920, height: 1080),
            CGSize(width: 1728, height: 972),
        ])
    }

    @Test func onAStandardDisplayPixelsArePoints() {
        let one = items(backing: 1).first { $0.choice == .scale(1) }
        #expect(one?.videoAreaSize == CGSize(width: 1920, height: 1080))
        // 1080 points of video and 52 of chrome are more than 1079.
        #expect(one?.fits == false)
    }

    /// Sizes that are not whole points: 1× keeps its half points, the other multiples round.
    @Test func oddSizes() {
        let odd = items(CGSize(width: 1367, height: 769))
        #expect(odd.first { $0.choice == .scale(1) }?.videoAreaSize == CGSize(width: 683.5, height: 384.5))
        #expect(odd.first { $0.choice == .scale(0.75) }?.videoAreaSize == CGSize(width: 513, height: 288))
    }

    @Test func sizesThatDoNotFitAreDisabled() {
        let all = items()
        #expect(all.filter { !$0.isEnabled }.map(\.choice) == [.scale(2)])
        #expect(all.first { $0.choice == .fitToScreen }?.fits == true)
    }

    @Test func fitToScreenFillsTheRoomAtTheVideosShape() {
        let fit = WindowSizeMenu.videoAreaSize(for: .fitToScreen, videoSize: CGSize(width: 1024, height: 768), backingScale: 2, visibleFrameSize: Self.visible, chromeSize: Self.chrome)
        // 1027 points of height are the limit: 1027 × 4/3 = 1369.3.
        #expect(fit == CGSize(width: 1369, height: 1027))
    }

    @Test func theSizeTheWindowHasIsChecked() {
        let checked = items(current: CGSize(width: 960.4, height: 539.6)).filter(\.isCurrent).map(\.choice)
        #expect(checked == [.scale(1)])
        #expect(items(current: CGSize(width: 1000, height: 600)).filter(\.isCurrent).isEmpty)
    }

    @Test func tooSmallForTheWindowIsDisabled() {
        let small = items(minimum: CGSize(width: 600, height: 300))
        #expect(small.first { $0.choice == .scale(0.5) }?.isEnabled == false)
        #expect(small.first { $0.choice == .scale(0.75) }?.isEnabled == true)
    }

    @Test func noVideoSizeNoMenu() {
        #expect(items(.zero).isEmpty)
    }

    @Test func titles() {
        let titles = items().map(\.title)
        #expect(titles == [
            "0.5× — 480 × 270",
            "0.75× — 720 × 405",
            "1× pixel for pixel — 960 × 540",
            "1.5× — 1440 × 810",
            "2× — 1920 × 1080 (won't fit)",
            "Fit to Screen — 1728 × 972",
        ])
        #expect(WindowSizeMenu.number(683.5) == "683.5")
        #expect(WindowSizeMenu.number(960) == "960")
    }

    // MARK: - The frame

    @Test func theTopLeftCornerStaysPut() {
        let frame = WindowSizeMenu.frame(
            videoArea: CGSize(width: 960, height: 540),
            chromeSize: Self.chrome,
            currentFrame: NSRect(x: 100, y: 300, width: 800, height: 502),
            visibleFrame: NSRect(x: 0, y: 0, width: 1728, height: 1079)
        )
        #expect(frame == NSRect(x: 100, y: 210, width: 960, height: 592))
        #expect(frame.maxY == 802)
    }

    @Test func theWindowMovesOnlyAsFarAsItMustToStayOnScreen() {
        let visible = NSRect(x: 0, y: 0, width: 1728, height: 1079)
        // Off the right edge and the bottom: moved left and up, just enough.
        let frame = WindowSizeMenu.frame(
            videoArea: CGSize(width: 1440, height: 810),
            chromeSize: Self.chrome,
            currentFrame: NSRect(x: 600, y: 100, width: 800, height: 502),
            visibleFrame: visible
        )
        #expect(frame == NSRect(x: 288, y: 0, width: 1440, height: 862))
    }
}

/// The model on a window that is never shown, on the Mac's main screen.
@MainActor
@Suite("Window Size menu: a window")
struct WindowSizeModelTests {
    @Test func choosingASizeResizesTheVideoArea() throws {
        let screen = try #require(NSScreen.main)
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 400, height: 225),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let state = ConsoleWindowState()
        state.attach(to: window)
        let model = state.windowSize
        #expect(!model.isAvailable)

        model.setVideoSize(CGSize(width: 1280, height: 720))
        #expect(model.items.count == 6)

        model.apply(.scale(0.5))
        model.refresh()
        let expected = CGSize(width: (640 / screen.backingScaleFactor).rounded(), height: (360 / screen.backingScaleFactor).rounded())
        #expect(abs(window.contentLayoutRect.width - expected.width) <= 1)
        #expect(abs(window.contentLayoutRect.height - expected.height) <= 1)
        #expect(model.items.first { $0.choice == .scale(0.5) }?.isCurrent == true)

        model.setVideoSize(nil)
        #expect(!model.isAvailable)
    }

    /// In clean view the video is the whole window, so the sizes are of the whole window.
    @Test func inCleanViewTheWholeWindowIsTheVideo() throws {
        _ = try #require(NSScreen.main)
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 640, height: 360),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let state = ConsoleWindowState()
        state.attach(to: window)
        state.windowSize.setVideoSize(CGSize(width: 1280, height: 720))
        state.setCleanView(true)

        state.windowSize.apply(.scale(0.75))
        let item = try #require(state.windowSize.items.first { $0.choice == .scale(0.75) })
        #expect(abs(window.frame.width - item.videoAreaSize.width) <= 1)
        #expect(abs(window.frame.height - item.videoAreaSize.height) <= 1)
    }
}

/// Window › Float on Top: the level each window gets, and that full screen sets it aside.
@MainActor
@Suite("Float on Top")
struct FloatOnTopTests {
    @Test func theLevelFollowsTheToggleOutsideFullScreen() {
        #expect(FloatOnTop.level(isOn: true, isFullScreen: false) == .floating)
        #expect(FloatOnTop.level(isOn: false, isFullScreen: false) == .normal)
        // Full screen is at the normal level whatever the toggle says.
        #expect(FloatOnTop.level(isOn: true, isFullScreen: true) == .normal)
        #expect(FloatOnTop.level(isOn: false, isFullScreen: true) == .normal)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 640, height: 360),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }

    @Test func turningItOnAndOffSetsTheWindowsLevel() {
        let window = makeWindow()
        defer { window.close() }
        let state = ConsoleWindowState()
        state.attach(to: window)
        // Every window starts off.
        #expect(!state.isFloatOnTop)
        #expect(!state.floatsOnTop)
        #expect(window.level == .normal)

        state.setFloatOnTop(true)
        #expect(state.isFloatOnTop)
        #expect(state.floatsOnTop)
        #expect(window.level == .floating)

        state.setFloatOnTop(false)
        #expect(!state.floatsOnTop)
        #expect(window.level == .normal)
    }

    /// Clean view changes the chrome, not the level.
    @Test func cleanViewKeepsItOnTop() {
        let window = makeWindow()
        defer { window.close() }
        let state = ConsoleWindowState()
        state.attach(to: window)
        state.setFloatOnTop(true)
        state.setCleanView(true)
        #expect(window.level == .floating)
        state.setCleanView(false)
        #expect(window.level == .floating)
    }

    /// Float on Top belongs to the window: another window starts off, and the one left behind
    /// goes back to the normal level.
    @Test func aNewWindowStartsOff() {
        let first = makeWindow()
        let second = makeWindow()
        defer {
            first.close()
            second.close()
        }
        let state = ConsoleWindowState()
        state.attach(to: first)
        state.setFloatOnTop(true)
        state.attach(to: second)
        #expect(!state.isFloatOnTop)
        #expect(first.level == .normal)
        #expect(second.level == .normal)
    }

    @Test func withNoWindowThereIsNothingToFloat() {
        let state = ConsoleWindowState()
        state.setFloatOnTop(true)
        #expect(!state.isFloatOnTop)
        #expect(!state.floatsOnTop)
    }
}

/// The console window and the video's shape: an edge drag is held to it, macOS's Fill and
/// Overlook's own frames are not, and nothing worked out from the shape runs off the screen.
@Suite("Window and video shape")
struct VideoAspectSizingTests {
    /// A 16-inch MacBook Pro's visible frame below the menu bar, and Overlook's title bar and
    /// toolbar.
    static let visible = NSRect(x: 0, y: 0, width: 1728, height: 1079)
    static let chrome = NSSize(width: 0, height: 52)
    /// The Fit this Mac full-screen size, 3456 × 2160.
    static let aspect = 1.6

    /// macOS's Fill (drag to the top of the screen) goes through `setFrame(_:display:animate:)`,
    /// which asks will-resize too. Not a live resize, so the window keeps the screen's size and
    /// the video is letterboxed: it used to keep the width, take a 1132-point height and run off
    /// the bottom.
    @Test func fillKeepsTheSizeMacOSGivesIt() {
        let size = VideoAspectSizing.resize(
            proposed: Self.visible.size,
            current: NSSize(width: 1200, height: 802),
            chrome: Self.chrome,
            aspect: Self.aspect,
            isLiveResize: false,
            visibleSize: Self.visible.size
        )
        #expect(size == Self.visible.size)
    }

    @Test func draggingAnEdgeSideToSideKeepsTheVideosShape() {
        let size = VideoAspectSizing.resize(
            proposed: NSSize(width: 1000, height: 802),
            current: NSSize(width: 1200, height: 802),
            chrome: Self.chrome,
            aspect: Self.aspect,
            isLiveResize: true,
            visibleSize: Self.visible.size
        )
        #expect(size == NSSize(width: 1000, height: 1000 / 1.6 + 52))
    }

    @Test func draggingAnEdgeUpAndDownKeepsTheVideosShape() {
        let size = VideoAspectSizing.resize(
            proposed: NSSize(width: 1200, height: 652),
            current: NSSize(width: 1200, height: 802),
            chrome: Self.chrome,
            aspect: Self.aspect,
            isLiveResize: true,
            visibleSize: Self.visible.size
        )
        #expect(size == NSSize(width: 600 * 1.6, height: 652))
    }

    /// A drag to the screen's full width would need more height than there is; the size is
    /// fitted inside what there is instead.
    @Test func aDragNeverTakesTheWindowPastTheScreen() {
        let size = VideoAspectSizing.resize(
            proposed: NSSize(width: 1728, height: 900),
            current: NSSize(width: 1400, height: 927),
            chrome: Self.chrome,
            aspect: Self.aspect,
            isLiveResize: true,
            visibleSize: Self.visible.size
        )
        #expect(size.height <= Self.visible.height)
        #expect(size.width <= 1728)
        #expect(abs((size.width - Self.chrome.width) / (size.height - Self.chrome.height) - Self.aspect) < 0.001)
    }

    @Test func noVideoAreaLeavesTheSizeAlone() {
        let proposed = NSSize(width: 300, height: 40)
        let size = VideoAspectSizing.resize(
            proposed: proposed,
            current: NSSize(width: 1200, height: 802),
            chrome: Self.chrome,
            aspect: Self.aspect,
            isLiveResize: true,
            visibleSize: Self.visible.size
        )
        #expect(size == proposed)
    }

    @Test func fittedIsTheLargestSizeWithTheVideosShape() throws {
        let size = try #require(VideoAspectSizing.fitted(within: Self.visible.size, chrome: Self.chrome, aspect: Self.aspect))
        #expect(abs(size.width - 1027 * 1.6) < 0.001)
        #expect(abs(size.height - 1079) < 0.001)
    }

    /// A video size arriving while the window fills the screen leaves it filled, letterboxed.
    @Test func aFilledWindowIsNotReshaped() {
        #expect(VideoAspectSizing.reshaped(
            frame: Self.visible,
            chrome: Self.chrome,
            aspect: Self.aspect,
            visibleFrame: Self.visible
        ) == nil)
    }

    @Test func reshapingKeepsTheWidthAndTopLeftCorner() throws {
        let frame = NSRect(x: 100, y: 200, width: 1000, height: 700)
        let reshaped = try #require(VideoAspectSizing.reshaped(
            frame: frame,
            chrome: Self.chrome,
            aspect: Self.aspect,
            visibleFrame: Self.visible
        ))
        #expect(reshaped.width == 1000)
        #expect(reshaped.height == 1000 / 1.6 + 52)
        #expect(reshaped.minX == 100)
        #expect(reshaped.maxY == frame.maxY)
    }

    /// The old reshape kept the width whatever the height came to: on a wide window that ran
    /// off the screen.
    @Test func reshapingTooTallFitsTheScreenAndStaysOnIt() throws {
        let frame = NSRect(x: 0, y: 100, width: 1700, height: 900)
        let reshaped = try #require(VideoAspectSizing.reshaped(
            frame: frame,
            chrome: Self.chrome,
            aspect: Self.aspect,
            visibleFrame: Self.visible
        ))
        #expect(reshaped.height <= Self.visible.height)
        #expect(reshaped.minY >= Self.visible.minY)
        #expect(reshaped.maxY <= Self.visible.maxY)
        #expect(abs((reshaped.width - Self.chrome.width) / (reshaped.height - Self.chrome.height) - Self.aspect) < 0.001)
    }

    @Test func aWindowAlreadyInShapeIsLeftAlone() {
        let frame = NSRect(x: 50, y: 100, width: 1000, height: 1000 / 1.6 + 52)
        #expect(VideoAspectSizing.reshaped(
            frame: frame,
            chrome: Self.chrome,
            aspect: Self.aspect,
            visibleFrame: Self.visible
        ) == nil)
    }
}
