import AppKit
import Foundation
import Testing
@testable import Overlook

// MARK: - A device's HID socket, answered in the test

/// Stands in for the WebSocket under a HID client. It records every frame it is given, and can be
/// told to hold frames (a connection that has stopped draining), to leave pings unanswered (one
/// that has gone silent), or to take a moment over each frame (so frames sent at the same time
/// would overlap). It opens with a greeting, as kvmd sends its state when a socket opens.
final class FakeHIDSocket: HIDSocket, @unchecked Sendable {
    enum Frame: Equatable {
        case text(String)
        case binary([UInt8])

        var isPing: Bool {
            if case .text(let text) = self { return text.contains(#""event_type":"ping""#) }
            return false
        }

        /// A key report: the key's name and whether it went down.
        var key: (name: String, isDown: Bool)? {
            guard case .binary(let bytes) = self, bytes.count > 2, bytes[0] == 0x01 else { return nil }
            return (String(decoding: bytes[2...], as: UTF8.self), bytes[1] == 0x01)
        }

        /// "KeyA down", "ShiftLeft up"; nil for anything but a key report.
        var keyText: String? {
            key.map { "\($0.name) \($0.isDown ? "down" : "up")" }
        }

        /// The report that clears every key on the target.
        var clearsKeyboard: Bool { self == .binary([0x01, 0x00]) }
    }

    private let lock = NSLock()
    private var recorded: [Frame] = []
    private var inFlight = 0
    private var mostInFlight = 0
    private var held: [@Sendable (Error?) -> Void] = []
    private var inbox: [URLSessionWebSocketTask.Message] = []
    private var receiver: CheckedContinuation<URLSessionWebSocketTask.Message, Error>?
    private var isClosed = false
    private var closedHow: String?

    private var _holdsFrames = false
    private var _completesHeldFramesWhenClosed = true
    private var _answersPings = true
    private var _sendDelay: Duration?

    /// New frames are held until the socket is closed.
    var holdsFrames: Bool {
        get { lock.withLock { _holdsFrames } }
        set { lock.withLock { _holdsFrames = newValue } }
    }
    /// Whether closing fails the held frames, as URLSession does. Off for a socket so stuck that
    /// it never gives them back.
    var completesHeldFramesWhenClosed: Bool {
        get { lock.withLock { _completesHeldFramesWhenClosed } }
        set { lock.withLock { _completesHeldFramesWhenClosed = newValue } }
    }
    var answersPings: Bool {
        get { lock.withLock { _answersPings } }
        set { lock.withLock { _answersPings = newValue } }
    }
    /// How long the socket takes over each frame; nil to take it at once.
    var sendDelay: Duration? {
        get { lock.withLock { _sendDelay } }
        set { lock.withLock { _sendDelay = newValue } }
    }

    var frames: [Frame] { lock.withLock { recorded } }
    var keyFrames: [Frame] { frames.filter { $0.key != nil } }
    var pingCount: Int { frames.filter(\.isPing).count }
    /// The most frames the socket was ever asked to hold at the same time.
    var mostFramesAtOnce: Int { lock.withLock { mostInFlight } }
    /// "aborted", "closed" (with a close frame), or nil while open.
    var howClosed: String? { lock.withLock { closedHow } }

    /// Whether the socket opens with kvmd's greeting. One that does not stands for a device that
    /// never answered: the HID link never comes up.
    let greets: Bool
    /// Whether the handshake fails, as it does while nginx or kvmd is down: the socket closes as
    /// soon as it starts.
    let refuses: Bool

    init(greets: Bool = true, refuses: Bool = false) {
        self.greets = greets
        self.refuses = refuses
    }

    func resume() {
        if refuses {
            close(how: "refused")
            return
        }
        guard greets else { return }
        deliver(#"{"event_type":"hid","event":{}}"#)
    }

    func send(_ message: URLSessionWebSocketTask.Message, completion: @escaping @Sendable (Error?) -> Void) {
        enum Next {
            case fail
            case hold
            case take(after: Duration?, pong: Bool)
        }
        let frame: Frame
        switch message {
        case .string(let text): frame = .text(text)
        case .data(let data): frame = .binary(Array(data))
        @unknown default: frame = .text("")
        }
        let next: Next = lock.withLock {
            recorded.append(frame)
            guard !isClosed else { return .fail }
            inFlight += 1
            mostInFlight = max(mostInFlight, inFlight)
            if _holdsFrames {
                held.append(completion)
                return .hold
            }
            return .take(after: _sendDelay, pong: frame.isPing && _answersPings)
        }
        switch next {
        case .fail:
            completion(URLError(.cancelled))
        case .hold:
            break
        case .take(let delay, let pong):
            let finish: @Sendable () -> Void = { [self] in
                lock.withLock { inFlight -= 1 }
                completion(nil)
                if pong {
                    deliver(#"{"event_type":"pong","event":{}}"#)
                }
            }
            if let delay {
                DispatchQueue.global().asyncAfter(deadline: .now() + .nanoseconds(Int(delay / .nanoseconds(1)))) { finish() }
            } else {
                DispatchQueue.global().async { finish() }
            }
        }
    }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        try await withCheckedThrowingContinuation { continuation in
            let ready: Result<URLSessionWebSocketTask.Message, Error>? = lock.withLock {
                if isClosed { return .failure(URLError(.cancelled)) }
                if !inbox.isEmpty { return .success(inbox.removeFirst()) }
                receiver = continuation
                return nil
            }
            if let ready {
                continuation.resume(with: ready)
            }
        }
    }

    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        close(how: "closed")
    }

    func abort() {
        close(how: "aborted")
    }

    private func deliver(_ text: String) {
        let waiting: CheckedContinuation<URLSessionWebSocketTask.Message, Error>? = lock.withLock {
            guard !isClosed else { return nil }
            guard let receiver else {
                inbox.append(.string(text))
                return nil
            }
            self.receiver = nil
            return receiver
        }
        waiting?.resume(returning: .string(text))
    }

    private func close(how: String) {
        let (waiting, failing) = lock.withLock {
            () -> (CheckedContinuation<URLSessionWebSocketTask.Message, Error>?, [@Sendable (Error?) -> Void]) in
            guard !isClosed else { return (nil, []) }
            isClosed = true
            closedHow = how
            let waiting = receiver
            receiver = nil
            var failing: [@Sendable (Error?) -> Void] = []
            if _completesHeldFramesWhenClosed {
                failing = held
                held.removeAll()
                inFlight -= failing.count
            }
            return (waiting, failing)
        }
        waiting?.resume(throwing: URLError(.cancelled))
        failing.forEach { $0(URLError(.cancelled)) }
    }
}

/// Hands out a new `FakeHIDSocket` each time a HID client connects, and keeps them all.
final class FakeHIDSockets: @unchecked Sendable {
    private let lock = NSLock()
    private var made: [FakeHIDSocket] = []
    private var _greet = true
    private var _refuse = false

    var all: [FakeHIDSocket] { lock.withLock { made } }
    var count: Int { all.count }
    /// Whether the sockets made from now on open with kvmd's greeting.
    var greet: Bool {
        get { lock.withLock { _greet } }
        set { lock.withLock { _greet = newValue } }
    }

    /// Whether the sockets made from now on fail their handshake.
    var refuse: Bool {
        get { lock.withLock { _refuse } }
        set { lock.withLock { _refuse = newValue } }
    }

    func make() -> FakeHIDSocket {
        let socket = FakeHIDSocket(greets: greet, refuses: refuse)
        lock.withLock { made.append(socket) }
        return socket
    }
}

typealias HIDTiming = GLKVMClient.WebSocketClient.Timing
typealias HIDError = GLKVMClient.WebSocketClient.WebSocketError

extension HIDTiming {
    /// Long enough that nothing fires unless a test asks for it.
    static func testing(
        pingInterval: Duration = .seconds(60),
        sendTimeout: Duration = .seconds(30),
        openTimeout: Duration = .seconds(30),
        pongDeadline: Duration = .seconds(60)
    ) -> HIDTiming {
        HIDTiming(pingInterval: pingInterval, sendTimeout: sendTimeout, openTimeout: openTimeout, pongDeadline: pongDeadline)
    }
}

// MARK: - The HID client on its own

/// The HID client's send path, deadlines and pings, on a socket answered in the test.
@MainActor
@Suite("HID socket")
struct HIDSocketTests {
    let log = SessionLog(destination: .inMemory())

    private func client(on socket: FakeHIDSocket, timing: HIDTiming) -> GLKVMClient.WebSocketClient {
        GLKVMClient.WebSocketClient(
            session: GLKVMURLSession(URLSession(configuration: .ephemeral)),
            request: URLRequest(url: URL(string: "wss://hid.invalid/api/ws")!),
            timing: timing,
            log: log,
            makeSocket: { _ in socket }
        )
    }

    @MainActor
    final class StreamWatch {
        private(set) var hasEnded = false
        private var task: Task<Void, Never>?

        init(_ client: GLKVMClient.WebSocketClient) {
            task = Task { @MainActor [weak self] in
                for await _ in client.events {}
                self?.hasEnded = true
            }
        }
    }

    private func logged(_ text: String) -> Bool {
        log.store.events(in: .allDevices).contains { $0.message.contains(text) }
    }

    @Test func aFrameTheSocketNeverTakesTimesOutAndClosesIt() async throws {
        let socket = FakeHIDSocket()
        let ws = client(on: socket, timing: .testing(sendTimeout: .milliseconds(200), openTimeout: .milliseconds(200)))
        await ws.connect()
        let stream = StreamWatch(ws)
        try await ws.sendHidKey(key: "KeyA", state: true)
        #expect(await ws.isConnected)

        socket.holdsFrames = true
        let start = ContinuousClock.now
        await #expect(throws: HIDError.sendTimedOut) {
            try await ws.sendHidKey(key: "KeyA", state: false)
        }

        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(socket.howClosed == "aborted")
        #expect(await ws.isConnected == false)
        // The owner hears of it the way it hears of any drop, and reconnects.
        #expect(await waitUntil { stream.hasEnded })
        #expect(await waitUntil { logged("did not take a HID report frame within 200 ms") })
    }

    @Test func framesQueuedBehindAStuckOneFailAtOnceWhenItTimesOut() async throws {
        let socket = FakeHIDSocket()
        let ws = client(on: socket, timing: .testing(sendTimeout: .milliseconds(300), openTimeout: .milliseconds(300)))
        await ws.connect()
        socket.holdsFrames = true

        let stuck = Task { try await ws.sendHidKey(key: "KeyA", state: true) }
        #expect(await waitUntil { socket.frames.count == 1 })
        let queued = Task { try await ws.sendHidKey(key: "KeyB", state: true) }
        let start = ContinuousClock.now

        await #expect(throws: HIDError.sendTimedOut) { try await stuck.value }
        await #expect(throws: HIDError.notConnected) { try await queued.value }
        #expect(ContinuousClock.now - start < .seconds(2))
        // The queued frame never reached the socket: it was waiting its turn when the socket closed.
        #expect(socket.frames.count == 1)
    }

    @Test func closingDuringAStuckFrameReturnsAtOnce() async throws {
        let socket = FakeHIDSocket()
        socket.holdsFrames = true
        socket.completesHeldFramesWhenClosed = false  // stuck for good, even after the close
        let ws = client(on: socket, timing: .testing())
        await ws.connect()

        let stuck = Task { try await ws.sendHidKey(key: "KeyA", state: true) }
        #expect(await waitUntil { socket.frames.count == 1 })
        let queued = Task { try await ws.sendHidKey(key: "KeyA", state: false) }
        try await Task.sleep(for: .milliseconds(50))

        let start = ContinuousClock.now
        await ws.disconnect()
        #expect(ContinuousClock.now - start < .milliseconds(500))

        await #expect(throws: HIDError.notConnected) { try await stuck.value }
        await #expect(throws: HIDError.notConnected) { try await queued.value }
        #expect(ContinuousClock.now - start < .seconds(1))
        #expect(socket.howClosed == "closed")
    }

    @Test func aSocketThatStopsAnsweringPingsIsClosed() async throws {
        let socket = FakeHIDSocket()
        socket.answersPings = false
        let ws = client(on: socket, timing: .testing(pingInterval: .milliseconds(50), pongDeadline: .milliseconds(300)))
        await ws.connect()
        let stream = StreamWatch(ws)

        #expect(await waitUntil(timeout: .seconds(5)) { stream.hasEnded })
        #expect(socket.howClosed == "aborted")
        #expect(socket.pingCount >= 2)
        #expect(await waitUntil { logged("No pong from the device") })
    }

    @Test func aSocketThatAnswersItsPingsStaysOpen() async throws {
        let socket = FakeHIDSocket()
        let ws = client(on: socket, timing: .testing(pingInterval: .milliseconds(50), pongDeadline: .milliseconds(300)))
        await ws.connect()
        let stream = StreamWatch(ws)

        try await Task.sleep(for: .seconds(1))

        #expect(stream.hasEnded == false)
        #expect(socket.howClosed == nil)
        #expect(socket.pingCount >= 5)
        #expect(await ws.isConnected)
        await ws.disconnect()
    }

    @Test func pingsNeverOverlapInputAndInputKeepsItsOrder() async throws {
        // The bug this guards: the ping loop sent on its own, so a ping and a key report could be
        // on the socket at the same time.
        let socket = FakeHIDSocket()
        socket.sendDelay = .milliseconds(3)
        let ws = client(on: socket, timing: .testing(pingInterval: .milliseconds(5), pongDeadline: .seconds(30)))
        await ws.connect()

        var expected: [String] = []
        for index in 0..<40 {
            let key = index.isMultiple(of: 2) ? "ShiftLeft" : "KeyA"
            for isDown in [true, false] {
                try await ws.sendHidKey(key: key, state: isDown)
                expected.append("\(key) \(isDown ? "down" : "up")")
            }
        }

        #expect(socket.pingCount > 0)
        #expect(socket.mostFramesAtOnce == 1)
        #expect(socket.keyFrames.compactMap(\.keyText) == expected)
        await ws.disconnect()
    }
}

// MARK: - Through the input manager

/// Typing through an input manager whose HID sockets are answered in the test: a stuck socket is
/// replaced and typing carries on, and quitting neither hangs on a stuck socket nor skips the
/// release of held keys on a healthy one.
@MainActor
@Suite("HID socket recovery")
struct HIDRecoveryTests {
    private static let window = 9_101

    let scratch = ScratchDefaults()
    let device = StubDevice()
    let sockets = FakeHIDSockets()
    let input: InputManager

    init() {
        input = InputManager(defaults: scratch.defaults, log: SessionLog(destination: .inMemory()))
        input.startKeyboardCapture()
        input.windowDidBecomeKey(windowNumber: Self.window)
    }

    private func connect(timing: HIDTiming) throws {
        let client = try device.makeClient()
        client.hidSocketTiming = timing
        let sockets = self.sockets
        client.makeHIDSocket = { _ in sockets.make() }
        input.setGLKVMClient(client)
    }

    /// Waits for socket `index` to be made and for the keyboard resync that follows its greeting.
    private func openedSocket(_ index: Int) async throws -> FakeHIDSocket {
        #expect(await waitUntil(timeout: .seconds(5)) {
            sockets.count > index && sockets.all[index].frames.contains(where: \.clearsKeyboard)
        })
        return try #require(sockets.all.count > index ? sockets.all[index] : nil)
    }

    private func press(_ keyCode: UInt16, down: Bool) {
        let event = NSEvent.keyEvent(
            with: down ? .keyDown : .keyUp,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: Self.window,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: keyCode
        )!
        #expect(input.routeMonitoredKeyEvent(event) == nil)
    }

    private func keys(on socket: FakeHIDSocket) -> [String] {
        socket.keyFrames.compactMap(\.keyText)
    }

    @Test func aStuckSocketIsReplacedAndTypingCarriesOn() async throws {
        try connect(timing: .testing(sendTimeout: .milliseconds(200), openTimeout: .milliseconds(200)))
        let first = try await openedSocket(0)

        first.holdsFrames = true
        press(0, down: true)   // KeyA, which the stuck socket never takes
        press(0, down: false)

        // The stuck frame times out, the socket is dropped and the HID reconnect opens another.
        let second = try await openedSocket(1)
        #expect(first.howClosed == "aborted")

        press(11, down: true)  // KeyB
        press(11, down: false)
        #expect(await waitUntil { keys(on: second).suffix(2) == ["KeyB down", "KeyB up"] })
        #expect(keys(on: first) == ["KeyA down"])

        await input.shutdown()
    }

    @Test func quittingOverAStuckSocketDoesNotWaitForIt() async throws {
        try connect(timing: .testing(sendTimeout: .milliseconds(300), openTimeout: .milliseconds(300)))
        let socket = try await openedSocket(0)
        socket.holdsFrames = true
        socket.completesHeldFramesWhenClosed = false
        press(0, down: true)
        #expect(await waitUntil { keys(on: socket) == ["KeyA down"] })

        let start = ContinuousClock.now
        await input.shutdown()

        #expect(ContinuousClock.now - start < .seconds(2))
        // Nothing reconnects once quitting has begun.
        try await Task.sleep(for: .milliseconds(500))
        #expect(sockets.count == 1)
    }

    @Test func quittingReleasesHeldKeysOnAHealthySocket() async throws {
        try connect(timing: .testing())
        let socket = try await openedSocket(0)
        press(0, down: true)  // KeyA, still held at quit
        #expect(await waitUntil { keys(on: socket) == ["KeyA down"] })

        await input.shutdown()

        // Everything the resync sent went before the key press, in the HID queue's order.
        let frames = socket.frames
        let pressIndex = frames.firstIndex { $0.keyText == "KeyA down" }
        let press = try #require(pressIndex)
        let afterPress = Array(frames[(press + 1)...])
        #expect(afterPress.first?.keyText == "KeyA up")
        let clearsKeyboard = afterPress.contains(where: \.clearsKeyboard)
        #expect(clearsKeyboard)
        #expect(socket.howClosed == "closed")
    }
}

// MARK: - Scrolling

extension HIDSocketTests {
    /// Scrolling reaches the device only as a wheel report on the HID socket (kvmd's binary
    /// event 0x05: squash flag, then X and Y as signed bytes, clamped to -128...127). There is no
    /// HTTP wheel call.
    @Test func aWheelReportGoesOutOnTheHIDSocket() async throws {
        let socket = FakeHIDSocket()
        let ws = client(on: socket, timing: .testing(sendTimeout: .seconds(2), openTimeout: .seconds(2)))
        await ws.connect()

        try await ws.sendHidMouseWheel(deltaX: 0, deltaY: 3)
        try await ws.sendHidMouseWheel(deltaX: -2, deltaY: -1)
        try await ws.sendHidMouseWheel(deltaX: 300, deltaY: -300)

        let wheels = socket.frames.filter {
            if case .binary(let bytes) = $0 { return bytes.first == 0x05 }
            return false
        }
        #expect(wheels == [
            .binary([0x05, 0x00, 0x00, 0x03]),
            .binary([0x05, 0x00, 0xFE, 0xFF]),
            .binary([0x05, 0x00, 0x7F, 0x80]),
        ])
    }
}

// MARK: - Keeping the socket, and the video, up

/// The HID socket after a kvmd or nginx restart. It is what keeps kvmd's video streamer running
/// (it asks for the stream), so it is tried again for as long as the session is connected, and a
/// video reconnect opens it first if it has died.
@MainActor
@Suite("HID socket after a device restart")
struct HIDSocketRestartTests {
    private static let window = 9_102

    let scratch = ScratchDefaults()
    let device = StubDevice()
    let sockets = FakeHIDSockets()
    let log = SessionLog(destination: .inMemory())
    let input: InputManager

    /// The URL of each socket's handshake request, in order.
    final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []
        var all: [URL] { lock.withLock { urls } }
        func note(_ request: URLRequest) {
            guard let url = request.url else { return }
            lock.withLock { urls.append(url) }
        }
    }
    let requests = Requests()

    init() {
        input = InputManager(defaults: scratch.defaults, log: log)
    }

    private func connect(schedule: InputManager.HIDReconnectSchedule) throws {
        input.hidReconnectSchedule = schedule
        let client = try device.makeClient()
        client.hidSocketTiming = .testing()
        let sockets = self.sockets
        let requests = self.requests
        client.makeHIDSocket = { request in
            requests.note(request)
            return sockets.make()
        }
        input.setGLKVMClient(client)
    }

    /// Waits for socket `index` to be made and for the keyboard resync that follows its greeting.
    private func openedSocket(_ index: Int) async throws -> FakeHIDSocket {
        #expect(await waitUntil(timeout: .seconds(5)) {
            sockets.count > index && sockets.all[index].frames.contains(where: \.clearsKeyboard)
        })
        return try #require(sockets.all.count > index ? sockets.all[index] : nil)
    }

    private func linesLogged(_ text: String) -> Int {
        log.store.events(in: .allDevices).filter { $0.message.contains(text) }.count
    }

    /// Retries every 100 ms once two quick ones have failed.
    private static let quick = InputManager.HIDReconnectSchedule(
        round: [.milliseconds(10)],
        quickRounds: 2,
        slowInterval: .milliseconds(100)
    )

    /// No automatic retry within a test's time.
    private static let never = InputManager.HIDReconnectSchedule(
        round: [.seconds(60)],
        quickRounds: 1,
        slowInterval: .seconds(60)
    )

    // MARK: The stream query

    @Test func theSocketURLSaysWhetherItWantsTheStream() throws {
        let client = try GLKVMClient(host: "kvm.invalid")
        #expect(try client.websocketURL().absoluteString == "wss://kvm.invalid:443/api/ws?stream=1")
        #expect(try client.websocketURL(stream: true).absoluteString == "wss://kvm.invalid:443/api/ws?stream=1")
        #expect(try client.websocketURL(stream: false).absoluteString == "wss://kvm.invalid:443/api/ws?stream=0")
        let plain = try GLKVMClient(host: "kvm.invalid", port: 80)
        #expect(try plain.websocketURL(stream: false).absoluteString == "ws://kvm.invalid:80/api/ws?stream=0")
    }

    @Test func theHIDSocketAsksForTheStream() async throws {
        try connect(schedule: Self.never)
        _ = try await openedSocket(0)

        let url = try #require(requests.all.first)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(url.path == "/api/ws")
        #expect(query == [URLQueryItem(name: "stream", value: "1")])
        await input.shutdown()
    }

    // MARK: Before a video reconnect

    @Test func aLiveSocketIsLeftAlone() async throws {
        try connect(schedule: Self.never)
        let socket = try await openedSocket(0)

        #expect(await input.ensureHIDSocket(timeout: .seconds(3)))

        #expect(sockets.count == 1)
        #expect(socket.howClosed == nil)
        #expect(linesLogged("opening a new one before the video reconnects") == 0)
        await input.shutdown()
    }

    @Test func aDeadSocketIsReplacedAndOpenBeforeTheVideoStarts() async throws {
        sockets.refuse = true
        try connect(schedule: Self.never)
        #expect(await waitUntil { linesLogged("HID socket dropped; starting reconnect") == 1 })
        #expect(sockets.count == 1)

        // nginx and kvmd are back; the drop's next try is a minute off.
        sockets.refuse = false
        let start = ContinuousClock.now
        let opened = await input.ensureHIDSocket(timeout: .seconds(3))

        #expect(opened)
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(sockets.count == 2)
        let replacement = try await openedSocket(1)
        #expect(replacement.howClosed == nil)
        #expect(linesLogged("opening a new one before the video reconnects") == 1)
        await input.shutdown()
    }

    @Test func aReplacementThatDoesNotOpenInTimeIsWaitedForOnlyUntilTheTimeout() async throws {
        sockets.refuse = true
        try connect(schedule: Self.never)
        #expect(await waitUntil { linesLogged("HID socket dropped; starting reconnect") == 1 })

        // Back, but the handshake never finishes.
        sockets.refuse = false
        sockets.greet = false
        let start = ContinuousClock.now
        let opened = await input.ensureHIDSocket(timeout: .milliseconds(300))

        #expect(opened == false)
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(sockets.count == 2)
        #expect(await waitUntil { linesLogged("did not open within 300 ms") == 1 })
        await input.shutdown()
    }

    @Test func nothingIsOpenedWithoutAClient() async {
        #expect(await input.ensureHIDSocket(timeout: .seconds(3)) == false)
        #expect(sockets.count == 0)
    }

    // MARK: After the quick tries

    @Test func triesGoOnSlowlyAfterTheQuickOnesAndStopOnDisconnect() async throws {
        sockets.refuse = true
        try connect(schedule: Self.quick)

        // The first socket, two quick tries, then one every 100 ms.
        #expect(await waitUntil(timeout: .seconds(5)) { sockets.count >= 7 })
        #expect(linesLogged("HID socket still down after 2 tries; trying every 100 ms while connected") == 1)
        // One line each for the drop, not one per try.
        #expect(linesLogged("HID socket dropped; starting reconnect") == 1)
        #expect(linesLogged("HID link disconnected") == 1)
        #expect(linesLogged("HID link connecting") == 1)

        input.setGLKVMClient(nil)
        let made = sockets.count
        try await Task.sleep(for: .milliseconds(500))
        #expect(sockets.count == made)
    }

    @Test func aSocketThatComesBackDuringSlowTriesEndsThem() async throws {
        sockets.refuse = true
        try connect(schedule: Self.quick)
        #expect(await waitUntil(timeout: .seconds(5)) { linesLogged("HID socket still down after") == 1 })

        sockets.refuse = false
        #expect(await waitUntil(timeout: .seconds(5)) { linesLogged("HID socket is back") == 1 })
        let socket = try await openedSocket(sockets.count - 1)

        let made = sockets.count
        try await Task.sleep(for: .milliseconds(400))
        #expect(sockets.count == made)
        #expect(socket.howClosed == nil)
        #expect(linesLogged("HID socket is back") == 1)
        #expect(linesLogged("HID socket still down after") == 1)
        await input.shutdown()
    }

    @Test func quittingStopsTheSlowTries() async throws {
        sockets.refuse = true
        try connect(schedule: Self.quick)
        #expect(await waitUntil(timeout: .seconds(5)) { linesLogged("HID socket still down after") == 1 })

        await input.shutdown()
        let made = sockets.count
        try await Task.sleep(for: .milliseconds(400))
        #expect(sockets.count == made)
    }

    @Test func theStandardScheduleSlowsToEveryFiveSecondsAfterThreeRounds() {
        let schedule = InputManager.HIDReconnectSchedule.standard
        #expect(schedule.quickAttempts == 12)
        #expect((0..<4).map { schedule.delay(beforeAttempt: $0) } == [.milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2)])
        #expect(schedule.delay(beforeAttempt: 11) == .seconds(2))
        #expect(schedule.delay(beforeAttempt: 12) == .seconds(5))
        #expect(schedule.delay(beforeAttempt: 40) == .seconds(5))
    }
}

/// A video reconnect brings the HID socket up before anything of the video's, through the hook
/// the session sets (`WebRTCManager.prepareReconnect`). Nothing here reaches the network: the
/// host-name lookup that starts a connect's media route is answered in the test.
@MainActor
@Suite("Video reconnect and the HID socket")
struct VideoReconnectHIDTests {
    let scratch = ScratchDefaults()
    let manager: WebRTCManager

    final class Steps: @unchecked Sendable {
        var all: [String] = []
    }
    let steps = Steps()

    init() {
        manager = WebRTCManager(
            audioPreferences: AudioPreferences(defaults: scratch.defaults),
            networkPreferences: NetworkPreferences(defaults: scratch.defaults),
            log: SessionLog(destination: .inMemory())
        )
        manager.localInterfaces = { [] }
    }

    @Test func theHIDSocketComesFirst() async {
        let steps = self.steps
        manager.prepareReconnect = { steps.all.append("hid") }
        // The media route is the first step of the video's connect. Disconnecting there ends the
        // attempt before any signaling.
        let manager = self.manager
        manager.resolveHost = { [weak manager] _ in
            steps.all.append("video")
            await manager?.disconnect()
            return []
        }

        await manager.reconnect(to: Fixtures.device(host: "kvm.invalid"), reason: "Reconnect button")

        #expect(steps.all == ["hid", "video"])
    }

    @Test func aDisconnectWhileTheHIDSocketOpensStopsTheReconnect() async {
        let steps = self.steps
        let manager = self.manager
        manager.prepareReconnect = { [weak manager] in
            steps.all.append("hid")
            manager?.disconnect()
        }
        manager.resolveHost = { _ in
            steps.all.append("video")
            return []
        }

        await manager.reconnect(to: Fixtures.device(host: "kvm.invalid"), reason: "Reconnect button")

        #expect(steps.all == ["hid"])
        #expect(manager.isConnecting == false)
    }

    @Test func theSessionPointsTheHookAtItsHIDSocket() async throws {
        let session = ConsoleSession(
            catalog: Fixtures.catalog(scratch),
            defaults: scratch.defaults,
            link: RecordingSessionLink(),
            connectionLog: .inMemory()
        )
        let hook = try #require(session.webRTCManager.prepareReconnect)
        let sockets = FakeHIDSockets()
        let stub = StubDevice()
        let client = try stub.makeClient()
        client.hidSocketTiming = .testing()
        client.makeHIDSocket = { _ in sockets.make() }
        sockets.refuse = true
        session.inputManager.hidReconnectSchedule = .init(round: [.seconds(60)], quickRounds: 1, slowInterval: .seconds(60))
        session.inputManager.setGLKVMClient(client)
        #expect(await waitUntil { sockets.count == 1 && sockets.all[0].howClosed == "refused" })
        try await Task.sleep(for: .milliseconds(100))

        sockets.refuse = false
        await hook()

        #expect(sockets.count == 2)
        #expect(sockets.all[1].howClosed == nil)
        await session.inputManager.shutdown()
    }
}
