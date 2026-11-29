import AppKit
import Foundation
import Testing
@testable import Overlook

/// Keyboard › Send Ctrl+Alt+Delete: ControlLeft, AltLeft and Delete down in that order, then up in
/// reverse, over the session's HID path. Greyed out unless connected, and while view only.
@MainActor
@Suite("Send Ctrl+Alt+Delete")
struct CtrlAltDeleteTests {
    let scratch = ScratchDefaults()

    private func makeInput() -> InputManager {
        let input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        input.ctrlAltDeleteHold = .zero
        return input
    }

    @Test func theKeysGoDownInOrderAndUpInReverse() {
        #expect(InputManager.pressAndRelease(InputManager.ctrlAltDeleteKeyCodes) == [
            .key(59, isDown: true), .key(58, isDown: true), .key(117, isDown: true),
            .key(117, isDown: false), .key(58, isDown: false), .key(59, isDown: false),
        ])
    }

    /// Delete is the forward delete key, not Backspace.
    @Test func theKeysAreControlAltAndForwardDelete() {
        let input = makeInput()
        #expect(InputManager.ctrlAltDeleteKeyCodes.map { input.glkvmKeyForMacKeyCode($0) } == ["ControlLeft", "AltLeft", "Delete"])
    }

    @Test func itGoesOutThroughTheKeyPath() async throws {
        let input = makeInput()
        let device = StubDevice()
        input.transportMode = .webRTC
        input.setGLKVMClient(try device.makeClient())
        var sent: [InputManager.SentInput] = []
        input.sentInputObserver = { sent.append($0) }

        let release = try #require(input.sendCtrlAltDelete())
        // The presses go out at once; the releases after the hold.
        #expect(sent == [.key(59, isDown: true), .key(58, isDown: true), .key(117, isDown: true)])
        await release.value
        #expect(sent == InputManager.pressAndRelease([59, 58, 117]))
    }

    @Test func nothingIsSentWithoutAConnection() {
        let input = makeInput()
        var sent: [InputManager.SentInput] = []
        input.sentInputObserver = { sent.append($0) }
        #expect(!input.canSendCtrlAltDelete)
        #expect(input.sendCtrlAltDelete() == nil)
        #expect(sent.isEmpty)
    }

    @Test func nothingIsSentWhileViewOnly() throws {
        let input = makeInput()
        let device = StubDevice()
        input.transportMode = .webRTC
        input.setGLKVMClient(try device.makeClient())
        var sent: [InputManager.SentInput] = []
        input.sentInputObserver = { sent.append($0) }
        input.setViewOnly(true)

        #expect(!input.canSendCtrlAltDelete)
        #expect(input.sendCtrlAltDelete() == nil)
        #expect(sent.isEmpty)
    }

    /// Like any key of the operator's own, it ends a boot-key run first, with the boot key up.
    @Test func itStopsBootKeyTapping() async throws {
        let input = makeInput()
        let device = StubDevice()
        input.transportMode = .webRTC
        input.setGLKVMClient(try device.makeClient())
        input.bootKeys.now = { 0 }
        input.bootKeys.sleep = { _ in await Task.yield() }
        input.bootKeys.start(.f2)
        #expect(input.bootKeys.isTapping)

        let release = input.sendCtrlAltDelete()
        #expect(!input.bootKeys.isTapping)
        await release?.value
        await waitForRuns(of: input.bootKeys)
    }

    @Test func theMenuItemNeedsAConnectionAndInput() {
        #expect(!KeyboardCommands.canSendCtrlAltDelete(hasSession: false, connectedDevice: nil, isViewOnly: false))
        #expect(!KeyboardCommands.canSendCtrlAltDelete(hasSession: true, connectedDevice: nil, isViewOnly: false))
        #expect(!KeyboardCommands.canSendCtrlAltDelete(hasSession: true, connectedDevice: Fixtures.device(), isViewOnly: true))
        #expect(KeyboardCommands.canSendCtrlAltDelete(hasSession: true, connectedDevice: Fixtures.device(), isViewOnly: false))
        #expect(KeyboardCommands.ctrlAltDeleteTitle == "Send Ctrl+Alt+Delete")
    }

    /// As the device sees it.
    @Test func onTheHIDSocket() async throws {
        let sockets = FakeHIDSockets()
        let device = StubDevice()
        let input = makeInput()
        let client = try device.makeClient()
        client.hidSocketTiming = .testing()
        client.makeHIDSocket = { _ in sockets.make() }
        input.setGLKVMClient(client)
        #expect(await waitUntil(timeout: .seconds(5)) {
            sockets.count > 0 && sockets.all[0].frames.contains(where: \.clearsKeyboard)
        })
        let socket = try #require(sockets.all.first)
        let before = socket.keyFrames.count

        await input.sendCtrlAltDelete()?.value

        let expected = ["ControlLeft down", "AltLeft down", "Delete down", "Delete up", "AltLeft up", "ControlLeft up"]
        #expect(await waitUntil { Array(socket.keyFrames.dropFirst(before).compactMap(\.keyText)) == expected })
        await input.shutdown()
    }
}
