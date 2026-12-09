import CoreGraphics
import Foundation
import Testing
@testable import Overlook

/// The 13" MacBook Air (Mac16,12): a 2560×1664 panel.
enum Air {
    static func mode(_ w: Int, _ h: Int, px pw: Int, _ ph: Int, native: Bool = false, hz: Double = 60) -> DisplayModeInfo {
        DisplayModeInfo(width: w, height: h, pixelWidth: pw, pixelHeight: ph, refreshHz: hz, isNative: native, isUsableForDesktopGUI: true)
    }

    static let panel = mode(2560, 1664, px: 2560, 1664, native: true)
    static let moreSpace = mode(1710, 1112, px: 3420, 2224)
    static let defaultLooksLike = mode(1470, 956, px: 2940, 1912)
    static let exact2x = mode(1280, 832, px: 2560, 1664)
    static let lowRes = mode(1280, 832, px: 1280, 832)
    static let all = [panel, moreSpace, defaultLooksLike, exact2x, lowRes]
}

@Suite("Native pixels in full screen: choosing the mode")
struct NativeDisplayModeChoiceTests {
    @Test func thePanelIsTheNativeMode() throws {
        let panel = try #require(NativeDisplayMode.panelSize(of: Air.all))
        #expect(panel.width == 2560 && panel.height == 1664)
    }

    @Test func withoutANativeFlagThePanelIsTheLargest1xMode() throws {
        let modes = Air.all.map { var m = $0; m.isNative = false; return m }
        let panel = try #require(NativeDisplayMode.panelSize(of: modes))
        #expect(panel.width == 2560 && panel.height == 1664)
    }

    @Test func moreSpaceSwitchesToTheExact2xMode() {
        #expect(NativeDisplayMode.target(current: Air.moreSpace, modes: Air.all) == Air.exact2x)
    }

    @Test func theDefaultScaledModeSwitchesToo() {
        #expect(NativeDisplayMode.target(current: Air.defaultLooksLike, modes: Air.all) == Air.exact2x)
    }

    @Test func alreadyDrawnAtThePanelSizeNeedsNoSwitch() {
        #expect(NativeDisplayMode.target(current: Air.exact2x, modes: Air.all) == nil)
    }

    @Test func noHiDPIModeAtThePanelSizeMeansNoSwitch() {
        let modes = Air.all.filter { $0 != Air.exact2x }
        #expect(NativeDisplayMode.target(current: Air.moreSpace, modes: modes) == nil)
    }

    @Test func theCurrentRefreshIsKeptWhenOffered() {
        let at120 = Air.mode(1280, 832, px: 2560, 1664, hz: 120)
        let current = Air.mode(1710, 1112, px: 3420, 2224, hz: 120)
        #expect(NativeDisplayMode.target(current: current, modes: Air.all + [at120]) == at120)
    }

    @Test(arguments: [
        (true, true, true, true),
        (false, true, true, false),
        (true, false, true, false),
        (true, true, false, false),
    ])
    func nativeOnlyWhenOnInFrontAndFullScreen(enabled: Bool, active: Bool, fullScreen: Bool, expected: Bool) {
        #expect(NativeDisplayMode.wantsNative(isEnabled: enabled, appIsActive: active, mainWindowIsFullScreen: fullScreen) == expected)
    }
}

/// Stands in for CoreGraphics: one display on `current`, recording what the controller asks for.
@MainActor
final class FakeDisplay {
    var current = Air.moreSpace
    let original = Air.moreSpace
    var applied: [DisplayModeInfo] = []
    var restores = 0
    var refuses = false

    var hardware: DisplayModeHardware {
        DisplayModeHardware(
            modes: { [unowned self] _ in MainActor.assumeIsolated { (self.current, Air.all) } },
            apply: { [unowned self] _, mode in
                MainActor.assumeIsolated {
                    guard !self.refuses else { return false }
                    self.applied.append(mode)
                    self.current = mode
                    return true
                }
            },
            restore: { [unowned self] in
                MainActor.assumeIsolated {
                    self.restores += 1
                    self.current = self.original
                }
            }
        )
    }
}

@MainActor
@Suite("Native pixels in full screen: switching")
struct NativeDisplayModeControllerTests {
    let scratch = ScratchDefaults()
    let display = FakeDisplay()
    let log = ConnectionLog.inMemory()

    /// The log writes on its own queue: waits up to 5 s for a line matching `match`.
    private func logged(_ match: (String) -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if log.store.events.contains(where: { match($0.message) }) { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return false
    }

    private func controller(enabled: Bool = true) -> (NativeDisplayModeController, DisplayPreferences) {
        let preferences = DisplayPreferences(defaults: scratch.defaults)
        preferences.nativePixelsInFullScreen = enabled
        let controller = NativeDisplayModeController(preferences: preferences, hardware: display.hardware, log: log)
        return (controller, preferences)
    }

    @Test func fullScreenInFrontSwitchesAndLogs() async {
        let (controller, _) = controller()
        controller.appIsActive = { true }
        controller.fullScreenMainWindowDisplay = { 1 }
        controller.update()
        #expect(display.applied == [Air.exact2x])
        #expect(await logged { $0 == "Display switched to native pixels for full screen: 1710x1112 (3420x2224 px) → 1280x832 (2560x1664 px)" })
    }

    @Test func aWindowAboutToGoFullScreenSwitchesBeforeItIs() {
        let (controller, _) = controller()
        controller.appIsActive = { true }
        controller.fullScreenMainWindowDisplay = { nil }
        controller.update(fullScreenDisplay: 1)
        #expect(display.applied == [Air.exact2x])
    }

    @Test func aSecondUpdateDoesNotSwitchAgain() {
        let (controller, _) = controller()
        controller.appIsActive = { true }
        controller.fullScreenMainWindowDisplay = { 1 }
        controller.update()
        controller.update()
        #expect(display.applied.count == 1)
        #expect(display.restores == 0)
    }

    @Test func goingToAnotherAppRestores() async {
        let (controller, _) = controller()
        var active = true
        controller.appIsActive = { active }
        controller.fullScreenMainWindowDisplay = { 1 }
        controller.update()
        active = false
        controller.update()
        #expect(display.restores == 1)
        #expect(display.current == Air.moreSpace)
        #expect(await logged { $0 == "Display back to 1710x1112 (3420x2224 px) (Overlook not in front in full screen)" })
    }

    @Test func leavingFullScreenRestores() {
        let (controller, _) = controller()
        var fullScreen: CGDirectDisplayID? = 1
        controller.appIsActive = { true }
        controller.fullScreenMainWindowDisplay = { fullScreen }
        controller.update()
        fullScreen = nil
        controller.update()
        #expect(display.restores == 1)
    }

    @Test func turningTheSettingOffRestores() async {
        let (controller, preferences) = controller()
        controller.appIsActive = { true }
        controller.fullScreenMainWindowDisplay = { 1 }
        controller.update()
        preferences.nativePixelsInFullScreen = false
        controller.update()
        #expect(display.restores == 1)
        #expect(await logged { $0.hasSuffix("(turned off)") })
    }

    @Test func offNeverSwitches() {
        let (controller, _) = controller(enabled: false)
        controller.appIsActive = { true }
        controller.fullScreenMainWindowDisplay = { 1 }
        controller.update()
        #expect(display.applied.isEmpty)
        #expect(display.restores == 0)
    }

    @Test func nothingSwitchedMeansNothingRestored() {
        let (controller, _) = controller()
        controller.appIsActive = { false }
        controller.fullScreenMainWindowDisplay = { nil }
        controller.update()
        #expect(display.restores == 0)
    }

    @Test func aRefusedSwitchIsLoggedAndNotRestored() async {
        display.refuses = true
        let (controller, _) = controller()
        controller.appIsActive = { true }
        controller.fullScreenMainWindowDisplay = { 1 }
        controller.update()
        #expect(controller.switched == nil)
        #expect(await logged { $0.hasPrefix("Display could not switch to native pixels") })
        controller.appIsActive = { false }
        controller.update()
        #expect(display.restores == 0)
    }
}
