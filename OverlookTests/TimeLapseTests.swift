import AVFoundation
import Combine
import CoreGraphics
import CoreMedia
import Foundation
import Testing
#if canImport(WebRTC)
import WebRTC
#endif
@testable import Overlook

// MARK: - Stand-ins

/// A clock moved by hand: `advance` runs everything scheduled up to the new time, in order.
@MainActor
final class ManualTimeLapseClock: TimeLapseClock {
    private struct Pending {
        let id: Int
        let date: Date
        let action: @MainActor () -> Void
    }

    private(set) var now: Date
    private var pending: [Pending] = []
    private var nextID = 0

    init(now: Date = Date(timeIntervalSinceReferenceDate: 800_000_000)) {
        self.now = now
    }

    func schedule(at date: Date, _ action: @escaping @MainActor () -> Void) -> AnyCancellable {
        let id = nextID
        nextID += 1
        pending.append(Pending(id: id, date: date, action: action))
        return AnyCancellable { [weak self] in
            self?.pending.removeAll { $0.id == id }
        }
    }

    func advance(by seconds: TimeInterval) {
        let target = now.addingTimeInterval(seconds)
        while let next = pending.filter({ $0.date <= target }).min(by: { ($0.date, $0.id) < ($1.date, $1.id) }) {
            pending.removeAll { $0.id == next.id }
            now = max(now, next.date)
            next.action()
        }
        now = target
    }
}

/// Keeps the index of every picture handed to it; `failsAt` makes that picture's write throw.
final class FakeTimeLapseSink: TimeLapseSink {
    let url = URL(fileURLWithPath: "/tmp/Rack 3 time-lapse.mp4")
    var failsAt: Int?
    private(set) var appended: [Int] = []
    private(set) var finishedCount: Int?
    private(set) var abandoned = false

    func append(_ image: CGImage, index: Int) throws {
        if index == failsAt { throw TestError(name: "write failed") }
        appended.append(index)
    }

    func finish(count: Int, completion: @escaping (Result<URL?, Error>) -> Void) {
        finishedCount = count
        completion(.success(count > 0 ? url : nil))
    }

    func abandon() {
        abandoned = true
    }
}

/// Pictures handed out one after another from the writer's queue; the last repeats.
final class PictureSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var images: [CGImage?]

    init(_ images: [CGImage?]) {
        self.images = images
    }

    func next() -> CGImage? {
        lock.withLock {
            images.count > 1 ? images.removeFirst() : images.first ?? nil
        }
    }
}

enum TimeLapseTestImages {
    /// A `width` × `height` image of gray `level`, with `box` (top-left origin) filled with
    /// `boxLevel`.
    static func gray(_ level: UInt8, width: Int = 1600, height: Int = 900, box: CGRect? = nil, boxLevel: UInt8 = 255) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        let value = CGFloat(level) / 255
        context.setFillColor(CGColor(red: value, green: value, blue: value, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let box {
            let boxValue = CGFloat(boxLevel) / 255
            context.setFillColor(CGColor(red: boxValue, green: boxValue, blue: boxValue, alpha: 1))
            context.fill(CGRect(x: box.minX, y: CGFloat(height) - box.maxY, width: box.width, height: box.height))
        }
        return context.makeImage()!
    }
}

// MARK: - Choices, schedule and names

@Suite("Time-lapse choices and schedule")
struct TimeLapseScheduleTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func picturesStayOnTheirGrid() {
        let schedule = TimeLapseSchedule(start: start, interval: 10)
        #expect(schedule.nextPicture(after: start) == start.addingTimeInterval(10))
        #expect(schedule.nextPicture(after: start.addingTimeInterval(10)) == start.addingTimeInterval(20))
        // A timer a hair early is still that slot, not the one before.
        #expect(schedule.nextPicture(after: start.addingTimeInterval(9.9999)) == start.addingTimeInterval(20))
        // A late one does not move the pictures after it, and what it missed is not made up.
        #expect(schedule.nextPicture(after: start.addingTimeInterval(13)) == start.addingTimeInterval(20))
        #expect(schedule.nextPicture(after: start.addingTimeInterval(95)) == start.addingTimeInterval(100))
    }

    @Test func anHourOfPicturesPlaysForAsLongAsTheSpeedSays() {
        #expect(TimeLapseSettings.hourText(interval: 10, speed: 10) == "1 h → 36 s")
        #expect(TimeLapseSettings.hourText(interval: 1, speed: 30) == "1 h → 2 min")
        #expect(TimeLapseSettings.hourText(interval: 4, speed: 10) == "1 h → 1 min 30 s")
        #expect(TimeLapseSettings.hourText(interval: 7, speed: 10) == "1 h → 51 s")
        #expect(TimeLapseSettings.hourText(interval: 60, speed: 1) == "1 h → 1 min")
        #expect(TimeLapseSettings.hourText(interval: 1, speed: 1) == "1 h → 1 h")
        #expect(TimeLapseSettings.hourText(interval: 600, speed: 10) == "1 h → 0.6 s")
        #expect(TimeLapseSettings.hourText(interval: 3600, speed: 1) == "1 h → 1 s")
    }

    @Test func theSheetsDefaultsAndRememberedChoices() {
        let scratch = ScratchDefaults()
        #expect(TimeLapseSettings.load(from: scratch.defaults) == TimeLapseSettings(
            interval: 10, output: .video, speed: 10, stop: .manually, skipsUnchanged: false
        ))

        let chosen = TimeLapseSettings(interval: 30, output: .images, speed: 24, stop: .whenPictureReturns, skipsUnchanged: true)
        chosen.save(to: scratch.defaults)
        #expect(TimeLapseSettings.load(from: scratch.defaults) == chosen)
    }

    @Test func numbersAreHeldToWhatTheSheetOffers() {
        let wild = TimeLapseSettings(interval: 0, output: .video, speed: 500, stop: .manually, skipsUnchanged: false)
        #expect(wild.clamped.interval == 1)
        #expect(wild.clamped.speed == 60)
        #expect(TimeLapseSettings(interval: 9000).clamped.interval == 3600)
    }

    @Test func theStopChoicesInOrder() {
        #expect(TimeLapseStop.allCases.map(\.title) == [
            "When I stop it",
            "After 15 minutes",
            "After 1 hour",
            "After 4 hours",
            "When the picture comes back after No Signal",
        ])
        #expect(TimeLapseStop.allCases.map(\.duration) == [nil, 900, 3600, 14_400, nil])
        #expect(TimeLapseOutput.allCases.map(\.title) == ["Images", "Video"])
    }

    @Test func thePictureComesBackOnlyAfterANoSignal() {
        var watch = PictureReturnWatch()
        #expect(watch.update(isSignalLost: false, isPictureShowing: true) == false)
        #expect(watch.update(isSignalLost: true, isPictureShowing: false) == false)
        // Stalled, not yet showing.
        #expect(watch.update(isSignalLost: false, isPictureShowing: false) == false)
        #expect(watch.update(isSignalLost: false, isPictureShowing: true) == true)
    }
}

@MainActor
@Suite("Time-lapse names")
struct TimeLapseNamingTests {
    private let date: Date = {
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 2
        components.hour = 14
        components.minute = 5
        components.second = 41
        return Calendar.current.date(from: components)!
    }()

    @Test func namedForTheKVMAndTheMinute() {
        #expect(TimeLapseNaming.baseName(deviceName: "Rack 3", date: date) == "Rack 3 time-lapse 2026-12-02 14.05")
        #expect(TimeLapseNaming.baseName(deviceName: "lab/desk: 2", date: date) == "lab-desk- 2 time-lapse 2026-12-02 14.05")
        #expect(TimeLapseNaming.baseName(deviceName: nil, date: date) == "Overlook time-lapse 2026-12-02 14.05")
    }

    @Test func aSecondOneInTheSameMinuteIsNumbered() throws {
        let folder = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(folder) }
        let base = "Rack 3 time-lapse 2026-12-02 14.05"

        let video = TimeLapseNaming.uniqueURL(in: folder, baseName: base, pathExtension: "mp4")
        #expect(video.lastPathComponent == "Rack 3 time-lapse 2026-12-02 14.05.mp4")
        try Data().write(to: video)
        #expect(TimeLapseNaming.uniqueURL(in: folder, baseName: base, pathExtension: "mp4").lastPathComponent
            == "Rack 3 time-lapse 2026-12-02 14.05 (2).mp4")

        let pictures = TimeLapseNaming.uniqueURL(in: folder, baseName: base, pathExtension: nil)
        #expect(pictures.lastPathComponent == "Rack 3 time-lapse 2026-12-02 14.05")
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        #expect(TimeLapseNaming.uniqueURL(in: folder, baseName: base, pathExtension: nil).lastPathComponent
            == "Rack 3 time-lapse 2026-12-02 14.05 (2)")
    }

    @Test func picturesAreNumberedFromOneInFiveDigits() {
        #expect(TimeLapseImageSink.fileName(forPicture: 0) == "00001.png")
        #expect(TimeLapseImageSink.fileName(forPicture: 41) == "00042.png")
        #expect(TimeLapseImageSink.fileName(forPicture: 9999) == "10000.png")
        #expect(TimeLapseImageSink.fileName(forPicture: 99_999) == "100000.png")
    }

    @Test func theCaptureMenuItemSaysWhatItDoes() {
        #expect(CaptureCommands.timeLapseTitle(nil) == "Time-lapse…")
        #expect(CaptureCommands.canToggleTimeLapse(nil) == false)
    }
}

// MARK: - Skipping unchanged pictures

@Suite("Time-lapse unchanged pictures")
struct TimeLapseChangeTests {
    private func fingerprint(_ image: CGImage) throws -> PictureFingerprint {
        try #require(PictureFingerprint(image: image))
    }

    @Test func theMeanDifferenceIsOfTheWholeCopy() {
        let black = PictureFingerprint(pixels: [0, 0, 0, 0])
        #expect(black.meanDifference(from: black) == 0)
        #expect(PictureFingerprint(pixels: [255, 0, 0, 0]).meanDifference(from: black) == 0.25)
        #expect(PictureFingerprint(pixels: [255, 255, 255, 255]).meanDifference(from: black) == 1)
        // Copies of different sizes cannot be compared: they count as changed.
        #expect(PictureFingerprint(pixels: [0, 0]).meanDifference(from: black) == 1)
    }

    @Test func theSameScreenIsUnchanged() throws {
        let screen = try fingerprint(TimeLapseTestImages.gray(40))
        let again = try fingerprint(TimeLapseTestImages.gray(40))
        #expect(screen.pixels.count == PictureFingerprint.width * PictureFingerprint.height)
        #expect(TimeLapseChange.isUnchanged(again, from: screen))
    }

    @Test func aClockTickingInACornerIsUnchanged() throws {
        let before = try fingerprint(TimeLapseTestImages.gray(20))
        let after = try fingerprint(TimeLapseTestImages.gray(20, box: CGRect(x: 1560, y: 880, width: 30, height: 12)))
        #expect(after.meanDifference(from: before) < TimeLapseChange.unchangedThreshold)
        #expect(TimeLapseChange.isUnchanged(after, from: before))
    }

    @Test func aNewLineAcrossTheScreenIsAChange() throws {
        let before = try fingerprint(TimeLapseTestImages.gray(20))
        // One line of 50, 64 gray levels brighter, all the way across.
        let after = try fingerprint(TimeLapseTestImages.gray(20, box: CGRect(x: 0, y: 450, width: 1600, height: 18), boxLevel: 84))
        #expect(after.meanDifference(from: before) > TimeLapseChange.unchangedThreshold)
        #expect(!TimeLapseChange.isUnchanged(after, from: before))
    }

    @Test func aDifferentScreenIsAChange() throws {
        let black = try fingerprint(TimeLapseTestImages.gray(0))
        let white = try fingerprint(TimeLapseTestImages.gray(255))
        #expect(white.meanDifference(from: black) > 0.99)
    }
}

// MARK: - The time-lapse on its clock

@MainActor
@Suite("Time-lapse schedule and stops")
struct TimeLapseRunTests {
    let clock = ManualTimeLapseClock()
    let sink = FakeTimeLapseSink()
    let picture = TimeLapseTestImages.gray(60, width: 64, height: 36)

    private func makeTimeLapse(
        _ settings: TimeLapseSettings = TimeLapseSettings(interval: 10),
        grab: (@Sendable () -> CGImage?)? = nil
    ) -> TimeLapse {
        let picture = self.picture
        return TimeLapse(
            settings: settings,
            sink: sink,
            deviceName: "Rack 3",
            region: nil,
            clock: clock,
            grab: grab ?? { () -> CGImage? in picture }
        )
    }

    @Test func theFirstPictureIsTakenAtOnceThenOnePerInterval() async {
        let timeLapse = makeTimeLapse()
        timeLapse.start()
        clock.advance(by: 35)
        #expect(timeLapse.isRunning)
        #expect(timeLapse.elapsed == 35)

        timeLapse.stop()
        let end = await timeLapse.finished()

        // At 0, 10, 20 and 30 s.
        #expect(end == .saved(sink.url, pictures: 4))
        #expect(sink.appended == [0, 1, 2, 3])
        #expect(timeLapse.keptCount == 4)
        #expect(timeLapse.statusText == "4 · 0:35")
    }

    @Test func aTimedOneStopsItselfAtItsTime() async {
        let timeLapse = makeTimeLapse(TimeLapseSettings(interval: 10, stop: .after15Minutes))
        timeLapse.start()
        clock.advance(by: 15 * 60 - 1)
        #expect(timeLapse.isRunning)
        clock.advance(by: 5 * 60)
        #expect(timeLapse.isRunning == false)

        let end = await timeLapse.finished()
        // 0 to 890 s: the picture due at the stop is not taken.
        #expect(end == .saved(sink.url, pictures: 90))
        #expect(timeLapse.elapsed == 15 * 60)
    }

    @Test func anIntervalLongerThanTheTimeStillStopsOnTime() async {
        let timeLapse = makeTimeLapse(TimeLapseSettings(interval: 3600, stop: .after15Minutes))
        timeLapse.start()
        clock.advance(by: 15 * 60)
        #expect(timeLapse.isRunning == false)
        #expect(await timeLapse.finished() == .saved(sink.url, pictures: 1))
    }

    @Test func thePictureComingBackTakesOneMoreAndStops() async {
        let timeLapse = makeTimeLapse(TimeLapseSettings(interval: 10, stop: .whenPictureReturns))
        timeLapse.start()
        timeLapse.followSignal(isSignalLost: true, isPictureShowing: false)
        clock.advance(by: 30)
        timeLapse.followSignal(isSignalLost: false, isPictureShowing: true)
        #expect(timeLapse.isRunning)

        clock.advance(by: TimeLapse.finalPictureDelay)
        #expect(timeLapse.isRunning == false)
        // 0, 10, 20 and 30 s, and the one 2 s after the picture came back.
        #expect(await timeLapse.finished() == .saved(sink.url, pictures: 5))
    }

    @Test func thePictureShowingWithoutANoSignalStopsNothing() {
        let timeLapse = makeTimeLapse(TimeLapseSettings(interval: 10, stop: .whenPictureReturns))
        timeLapse.start()
        timeLapse.followSignal(isSignalLost: false, isPictureShowing: true)
        clock.advance(by: 60)
        #expect(timeLapse.isRunning)
        timeLapse.stop()
    }

    @Test func goingAgainBeforeTheLastPictureWaitsForItToComeBack() {
        let timeLapse = makeTimeLapse(TimeLapseSettings(interval: 10, stop: .whenPictureReturns))
        timeLapse.start()
        timeLapse.followSignal(isSignalLost: true, isPictureShowing: false)
        timeLapse.followSignal(isSignalLost: false, isPictureShowing: true)
        clock.advance(by: 1)
        timeLapse.followSignal(isSignalLost: true, isPictureShowing: false)
        clock.advance(by: 10)
        #expect(timeLapse.isRunning)

        timeLapse.followSignal(isSignalLost: false, isPictureShowing: true)
        clock.advance(by: TimeLapse.finalPictureDelay)
        #expect(timeLapse.isRunning == false)
    }

    @Test func otherStopsIgnoreTheSignal() {
        let timeLapse = makeTimeLapse(TimeLapseSettings(interval: 10, stop: .manually))
        timeLapse.start()
        timeLapse.followSignal(isSignalLost: true, isPictureShowing: false)
        timeLapse.followSignal(isSignalLost: false, isPictureShowing: true)
        clock.advance(by: 60)
        #expect(timeLapse.isRunning)
        timeLapse.stop()
    }

    @Test func unchangedPicturesAreSkippedWhenAsked() async {
        let dark = TimeLapseTestImages.gray(20, width: 320, height: 180)
        let light = TimeLapseTestImages.gray(200, width: 320, height: 180)
        let sequence = PictureSequence([dark, dark, light, light, dark])
        let timeLapse = makeTimeLapse(TimeLapseSettings(interval: 1, skipsUnchanged: true)) { sequence.next() }
        timeLapse.start()
        clock.advance(by: 4)
        timeLapse.stop()

        // Kept: the first dark, the first light, and dark again.
        #expect(await timeLapse.finished() == .saved(sink.url, pictures: 3))
        #expect(sink.appended == [0, 1, 2])
    }

    @Test func withoutSkippingEveryPictureIsKept() async {
        let timeLapse = makeTimeLapse(TimeLapseSettings(interval: 1, skipsUnchanged: false))
        timeLapse.start()
        clock.advance(by: 4)
        timeLapse.stop()
        #expect(await timeLapse.finished() == .saved(sink.url, pictures: 5))
    }

    @Test func noPicturesSavesNothing() async {
        let timeLapse = makeTimeLapse { nil }
        timeLapse.start()
        clock.advance(by: 30)
        timeLapse.stop()
        #expect(await timeLapse.finished() == .nothingTaken)
        #expect(sink.finishedCount == 0)
    }

    @Test func aFailedWriteStopsIt() async {
        sink.failsAt = 2
        let timeLapse = makeTimeLapse()
        timeLapse.start()
        clock.advance(by: 20)
        let end = await timeLapse.finished()
        guard case .failed = end else {
            Issue.record("Expected a failure, got \(end)")
            return
        }
        #expect(timeLapse.isRunning == false)
        #expect(sink.abandoned)
        #expect(sink.appended == [0, 1])
    }
}

// MARK: - Files

/// Real folders and videos in a temporary folder, read back as the recording tests do.
@Suite("Time-lapse files", .serialized)
struct TimeLapseFileTests {
    private func finish(_ sink: TimeLapseSink, count: Int) async -> Result<URL?, Error> {
        await withCheckedContinuation { continuation in
            sink.finish(count: count) { continuation.resume(returning: $0) }
        }
    }

    @Test func picturesAreNumberedInTheOrderTaken() async throws {
        let parent = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(parent) }
        let sink = TimeLapseImageSink(folder: parent.appendingPathComponent("Rack 3 time-lapse 2026-12-02 14.05", isDirectory: true))

        let levels: [UInt8] = [10, 120, 240]
        for (index, level) in levels.enumerated() {
            try sink.append(TimeLapseTestImages.gray(level, width: 64, height: 36), index: index)
        }
        let url = try #require(try await finish(sink, count: levels.count).get())

        let names = try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
        #expect(names == ["00001.png", "00002.png", "00003.png"])
        let brightness = try names.map { try CaptureTestMedia.meanBrightness(of: CaptureTestMedia.png(at: url.appendingPathComponent($0))) }
        #expect(brightness == brightness.sorted())
        // Saving and reading a PNG back can shift gray levels a little (color matching), so this
        // checks the dark picture came first and the light one last, not exact levels.
        #expect(brightness[0] < 40 && brightness[2] > 200, "\(brightness)")
    }

    @Test func aFolderWithNoPicturesIsNotLeftBehind() async throws {
        let parent = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(parent) }
        let sink = TimeLapseImageSink(folder: parent.appendingPathComponent("Empty", isDirectory: true))
        #expect(try await finish(sink, count: 0).get() == nil)
        #expect(FileManager.default.fileExists(atPath: sink.url.path) == false)
    }

    @Test func theEncoderIsToldTheVideosFrameRate() {
        let settings = TimeLapseVideoSink.videoSettings(size: CGSize(width: 1920, height: 1080), codec: .hevc, speed: 12)
        let compression = settings[AVVideoCompressionPropertiesKey] as? [String: Any] ?? [:]
        #expect(settings[AVVideoCodecKey] as? AVVideoCodecType == .hevc)
        #expect(compression[AVVideoExpectedSourceFrameRateKey] as? Int == 12)
        #expect(compression[AVVideoMaxKeyFrameIntervalKey] as? Int == 24)
    }

    @Test(.tags(.videoEncoder))
    func aVideoLastsPicturesDividedBySpeed() async throws {
        let folder = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(folder) }
        let sink = TimeLapseVideoSink(url: folder.appendingPathComponent("Rack 3 time-lapse.mp4"), codec: .h264, speed: 4)

        for index in 0..<10 {
            try sink.append(TimeLapseTestImages.gray(UInt8(index * 20), width: 320, height: 240), index: index)
        }
        let url = try #require(try await finish(sink, count: 10).get())

        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        #expect(abs(duration - 10.0 / 4) < 0.01, "\(duration)")
        #expect(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await video.load(.naturalSize) == CGSize(width: 320, height: 240))
        let format = try #require(try await video.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_H264)

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
        reader.add(output)
        #expect(reader.startReading())
        var frames = 0
        while let sample = output.copyNextSampleBuffer() {
            frames += CMSampleBufferGetNumSamples(sample)
        }
        #expect(frames == 10)
    }

    @Test(.tags(.videoEncoder))
    func aVideoWithNoPicturesIsNotMade() async throws {
        let folder = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(folder) }
        let sink = TimeLapseVideoSink(url: folder.appendingPathComponent("Nothing.mp4"), codec: .h264, speed: 10)
        #expect(try await finish(sink, count: 0).get() == nil)
        #expect(FileManager.default.fileExists(atPath: sink.url.path) == false)
    }
}

// MARK: - In a window's session

/// A session connected to "Rack 3" with a frame in its capture hub, as the stream leaves one.
@MainActor
@Suite("Time-lapse in a session", .serialized)
struct TimeLapseSessionTests {
    let scratch = ScratchDefaults()
    let catalog: KVMDeviceManager
    let clock = ManualTimeLapseClock()

    init() {
        catalog = KVMDeviceManager(
            defaults: scratch.defaults,
            credentials: FakeCredentialStore(),
            trustStore: Fixtures.trustStore(scratch)
        )
    }

    /// Notifications the capture manager hands its session.
    final class Posted {
        var events: [OverlookNotificationEvent] = []
    }

    private func connectedSession(link: RecordingSessionLink, folder: URL, posted: Posted, withFrame: Bool = true) async throws -> ConsoleSession {
        let session = ConsoleSession(catalog: catalog, defaults: scratch.defaults, link: link, connectionLog: .inMemory())
        _ = await session.connect(to: Fixtures.device(nickname: "Rack 3", host: "192.0.2.80"))
        session.captureManager.screenshotsFolder = folder
        session.captureManager.recordingsFolder = folder
        session.captureManager.timeLapseClock = clock
        session.captureManager.notify = { posted.events.append($0) }
        if withFrame {
            let pixels = try #require(CaptureTestMedia.twoToneNV12(width: 320, height: 240))
            session.webRTCManager.captureHub.handleVideoFrame(CaptureTestMedia.frame(pixels), hostTime: 0)
        }
        return session
    }

    private func pictures(in url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
    }

    @Test func aDisconnectStopsItAndSavesWhatWasTaken() async throws {
        let folder = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(folder) }
        let posted = Posted()
        let session = try await connectedSession(link: RecordingSessionLink(), folder: folder, posted: posted)
        let capture = session.captureManager

        let timeLapse = try #require(capture.startTimeLapse(TimeLapseSettings(interval: 10, output: .images)))
        #expect(capture.timeLapse === timeLapse)
        #expect(capture.canToggleTimeLapse)
        clock.advance(by: 20)

        session.disconnect()
        #expect(capture.timeLapse == nil)
        let end = await timeLapse.finished()

        let url = timeLapse.url
        #expect(end == .saved(url, pictures: 3))
        #expect(url.deletingLastPathComponent().path == folder.path)
        #expect(url.lastPathComponent.hasPrefix("Rack 3 time-lapse "))
        #expect(try pictures(in: url) == ["00001.png", "00002.png", "00003.png"])
        #expect(capture.notice?.title == "Time-lapse saved (3 pictures)")
        #expect(capture.notice?.fileURL == url)
        #expect(posted.events == [.timeLapse(kvm: "Rack 3", name: url.lastPathComponent, outcome: .finished)])
    }

    @Test func itRemembersTheChoicesItStartedWith() async throws {
        let folder = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(folder) }
        let session = try await connectedSession(link: RecordingSessionLink(), folder: folder, posted: Posted())
        let chosen = TimeLapseSettings(interval: 5, output: .images, speed: 24, stop: .after1Hour, skipsUnchanged: true)

        let timeLapse = try #require(session.captureManager.startTimeLapse(chosen))
        #expect(session.captureManager.timeLapseSettings == chosen)
        session.captureManager.stopTimeLapse()
        _ = await timeLapse.finished()
    }

    @Test func withNoPictureTakenNothingIsSavedOrPosted() async throws {
        let folder = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(folder) }
        let posted = Posted()
        let session = try await connectedSession(link: RecordingSessionLink(), folder: folder, posted: posted, withFrame: false)

        let timeLapse = try #require(session.captureManager.startTimeLapse(TimeLapseSettings(interval: 10, output: .images)))
        clock.advance(by: 30)
        session.captureManager.stopTimeLapse()

        #expect(await timeLapse.finished() == .nothingTaken)
        #expect(try pictures(in: folder).isEmpty)
        #expect(posted.events.isEmpty)
        #expect(session.captureManager.notice?.title == "Time-lapse not saved")
    }

    @Test func aWindowMakingATimeLapseAsksBeforeClosing() async throws {
        let folder = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(folder) }
        let link = RecordingSessionLink()
        let session = try await connectedSession(link: link, folder: folder, posted: Posted())
        let timeLapse = try #require(session.captureManager.startTimeLapse(TimeLapseSettings(interval: 10, output: .images)))

        #expect(session.closeDecision == .confirmStopRecording(deviceName: "Rack 3", running: .timeLapse))

        await session.stopRecordingAndDisconnect()

        #expect(session.captureManager.timeLapse == nil)
        #expect(timeLapse.end == .saved(timeLapse.url, pictures: 1))
        #expect(session.connection.connectedDevice == nil)
        #expect(session.closeDecision == .close)
    }

    @Test func theQuestionNamesWhatIsRunning() {
        let device = Fixtures.device(nickname: "Rack 3")
        #expect(ConsoleSession.closeDecision(device: device, isConnecting: false, isRecording: false, isTimeLapseRunning: true)
            == .confirmStopRecording(deviceName: "Rack 3", running: .timeLapse))
        #expect(ConsoleSession.closeDecision(device: device, isConnecting: false, isRecording: true, isTimeLapseRunning: true)
            == .confirmStopRecording(deviceName: "Rack 3", running: .both))
        #expect(ConsoleSession.closeDecision(device: device, isConnecting: false, isRecording: true)
            == .confirmStopRecording(deviceName: "Rack 3", running: .recording))

        #expect(StopRecordingQuestion.messageText(deviceName: "Rack 3", running: .timeLapse) == "Rack 3 is making a time-lapse")
        #expect(StopRecordingQuestion.messageText(deviceName: "Rack 3", running: .both) == "Rack 3 is recording and making a time-lapse")
        #expect(StopRecordingQuestion.informativeText(deviceName: "Rack 3", running: .timeLapse)
            == "Closing this window stops the time-lapse and disconnects from Rack 3. The pictures so far are saved.")
        let buttons = StopRecordingQuestion.buttons(for: .timeLapse)
        #expect(buttons.map(\.title) == ["Cancel", "Stop time-lapse and close"])
        // The same keys as the recording's question: Return cancels, stopping takes a click.
        #expect(buttons.map(\.keyEquivalent) == StopRecordingQuestion.buttons.map(\.keyEquivalent))
        #expect(buttons.map(\.answer) == StopRecordingQuestion.buttons.map(\.answer))
    }
}
