import Foundation
import AVFoundation
import Combine
import CoreGraphics
import CoreMedia
import CoreVideo

// Time-lapse: one picture of the target's screen every so many seconds, kept as numbered PNGs in
// a folder or as the frames of a video. Each picture is the newest decoded frame with the capture
// region applied, as a screenshot is, so it is taken whether or not the window can be seen. The
// schedule and the stop conditions run on the main actor (`TimeLapse`); grabbing, comparing and
// writing the pictures run on a queue of their own (`TimeLapseWriter`).

// MARK: - Choices

/// What the pictures are saved as.
enum TimeLapseOutput: String, CaseIterable, Identifiable {
    case images
    case video

    var id: String { rawValue }

    var title: String {
        switch self {
        case .images: return "Images"
        case .video: return "Video"
        }
    }
}

/// When a time-lapse stops on its own. Every one can also be stopped by hand.
enum TimeLapseStop: String, CaseIterable, Identifiable {
    case manually
    case after15Minutes
    case after1Hour
    case after4Hours
    case whenPictureReturns

    var id: String { rawValue }

    var title: String {
        switch self {
        case .manually: return "When I stop it"
        case .after15Minutes: return "After 15 minutes"
        case .after1Hour: return "After 1 hour"
        case .after4Hours: return "After 4 hours"
        case .whenPictureReturns: return "When the picture comes back after No Signal"
        }
    }

    /// How long it runs before it stops itself, for the timed choices.
    var duration: TimeInterval? {
        switch self {
        case .after15Minutes: return 15 * 60
        case .after1Hour: return 60 * 60
        case .after4Hours: return 4 * 60 * 60
        case .manually, .whenPictureReturns: return nil
        }
    }
}

/// The Time-lapse sheet's choices. The last ones started with are remembered on this Mac.
struct TimeLapseSettings: Equatable {
    static let intervalRange = 1...3600
    static let speedRange = 1...60

    /// Seconds between pictures.
    var interval = 10
    var output: TimeLapseOutput = .video
    /// Pictures per second of video.
    var speed = 10
    var stop: TimeLapseStop = .manually
    /// Leaves out a picture that looks the same as the last one kept (`TimeLapseChange`).
    var skipsUnchanged = false

    enum Keys {
        static let interval = "overlook.timeLapse.interval"
        static let output = "overlook.timeLapse.output"
        static let speed = "overlook.timeLapse.speed"
        static let stop = "overlook.timeLapse.stop"
        static let skipsUnchanged = "overlook.timeLapse.skipsUnchanged"
    }

    /// The choices last started with, or the sheet's defaults.
    static func load(from defaults: UserDefaults) -> TimeLapseSettings {
        var settings = TimeLapseSettings()
        if let interval = defaults.object(forKey: Keys.interval) as? Int {
            settings.interval = interval
        }
        if let output = defaults.string(forKey: Keys.output).flatMap(TimeLapseOutput.init(rawValue:)) {
            settings.output = output
        }
        if let speed = defaults.object(forKey: Keys.speed) as? Int {
            settings.speed = speed
        }
        if let stop = defaults.string(forKey: Keys.stop).flatMap(TimeLapseStop.init(rawValue:)) {
            settings.stop = stop
        }
        settings.skipsUnchanged = defaults.bool(forKey: Keys.skipsUnchanged)
        return settings.clamped
    }

    func save(to defaults: UserDefaults) {
        defaults.set(interval, forKey: Keys.interval)
        defaults.set(output.rawValue, forKey: Keys.output)
        defaults.set(speed, forKey: Keys.speed)
        defaults.set(stop.rawValue, forKey: Keys.stop)
        defaults.set(skipsUnchanged, forKey: Keys.skipsUnchanged)
    }

    /// The interval and the speed held to what the sheet offers.
    var clamped: TimeLapseSettings {
        var settings = self
        settings.interval = min(max(interval, Self.intervalRange.lowerBound), Self.intervalRange.upperBound)
        settings.speed = min(max(speed, Self.speedRange.lowerBound), Self.speedRange.upperBound)
        return settings
    }

    /// "1 h → 36 s": how long an hour of pictures plays for in the video.
    static func hourText(interval: Int, speed: Int) -> String {
        let pictures = 3600 / Double(max(interval, 1))
        return "1 h → " + lengthText(pictures / Double(max(speed, 1)))
    }

    /// "0.4 s", "36 s", "6 min", "1 h 30 min": whole seconds from 10 s up, tenths below.
    static func lengthText(_ seconds: Double) -> String {
        guard seconds < 10 else { return OverlookNotificationEvent.duration(seconds) }
        let tenths = (seconds * 10).rounded() / 10
        if tenths == tenths.rounded() {
            return "\(Int(tenths)) s"
        }
        return String(format: "%.1f s", tenths)
    }
}

// MARK: - Schedule

/// When each picture is taken: the first as the time-lapse starts, then one every `interval`,
/// always on that grid. A late timer (the Mac was busy, or asleep) does not move the pictures
/// after it, and the pictures it missed are not made up.
struct TimeLapseSchedule: Equatable {
    let start: Date
    let interval: TimeInterval

    /// The next picture after one taken at `now`.
    func nextPicture(after now: Date) -> Date {
        // A timer that fires a hair before its time (or Date arithmetic that lands just short)
        // must not read as the previous slot, which would take the same picture twice.
        let slots = (now.timeIntervalSince(start) / interval + 0.001).rounded(.down)
        return start.addingTimeInterval(interval * (max(slots, 0) + 1))
    }
}

/// Follows the stream for "When the picture comes back after No Signal": true once the picture
/// is showing again after a No Signal seen while the time-lapse runs (or as it started).
struct PictureReturnWatch: Equatable {
    private(set) var sawNoSignal = false

    mutating func update(isSignalLost: Bool, isPictureShowing: Bool) -> Bool {
        if isSignalLost {
            sawNoSignal = true
            return false
        }
        return sawNoSignal && isPictureShowing
    }
}

// MARK: - Clock

/// What the time-lapse reads the time from and schedules its pictures on. Tests stand in a clock
/// they move by hand.
@MainActor
protocol TimeLapseClock: AnyObject {
    var now: Date { get }
    /// Runs `action` once at `date`, or as soon as it can when `date` has passed. Cancelling the
    /// returned object, or letting it go, stops it.
    func schedule(at date: Date, _ action: @escaping @MainActor () -> Void) -> AnyCancellable
}

/// The app's: timers on the main run loop, in every mode so a menu held open does not hold up a
/// picture.
@MainActor
final class SystemTimeLapseClock: TimeLapseClock {
    var now: Date { Date() }

    func schedule(at date: Date, _ action: @escaping @MainActor () -> Void) -> AnyCancellable {
        let timer = Timer(fire: date, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        return AnyCancellable { timer.invalidate() }
    }
}

// MARK: - Names

/// "Rack 3 time-lapse 2026-12-02 14.05", as a video in the Recordings folder or a folder of
/// pictures in the Screenshots folder.
@MainActor
enum TimeLapseNaming {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        return formatter
    }()

    static func baseName(deviceName: String?, date: Date) -> String {
        let cleaned = deviceName.map(CaptureManager.fileNameComponent) ?? ""
        let device = cleaned.isEmpty ? "Overlook" : cleaned
        return "\(device) time-lapse \(formatter.string(from: date))"
    }

    /// `baseName` in `folder`, with " (2)", " (3)"… when something of that name is already there.
    /// `pathExtension` nil names a folder.
    static func uniqueURL(in folder: URL, baseName: String, pathExtension: String?) -> URL {
        func url(_ stem: String) -> URL {
            guard let pathExtension else { return folder.appendingPathComponent(stem, isDirectory: true) }
            return folder.appendingPathComponent(stem).appendingPathExtension(pathExtension)
        }
        var candidate = url(baseName)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url("\(baseName) (\(counter))")
            counter += 1
        }
        return candidate
    }
}

// MARK: - Skipping unchanged pictures

/// A small grayscale copy of a picture, for telling whether the screen changed.
struct PictureFingerprint: Equatable, Sendable {
    static let width = 160
    static let height = 90

    let pixels: [UInt8]

    init(pixels: [UInt8]) {
        self.pixels = pixels
    }

    /// `image` scaled to `width` × `height` gray levels; nil if it could not be drawn.
    init?(image: CGImage) {
        let width = Self.width
        let height = Self.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            // Averaging while scaling down is what keeps the decoder's noise out of the comparison.
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.pixels = pixels
    }

    /// The mean difference of the two, from 0 (the same) to 1 (black everywhere one is white).
    func meanDifference(from other: PictureFingerprint) -> Double {
        guard pixels.count == other.pixels.count, !pixels.isEmpty else { return 1 }
        var total = 0
        for index in pixels.indices {
            total += abs(Int(pixels[index]) - Int(other.pixels[index]))
        }
        return Double(total) / Double(pixels.count * 255)
    }
}

enum TimeLapseChange {
    /// A picture whose mean difference from the last one kept is below this is skipped: about
    /// 0.4 of a gray level across the whole 160 × 90 copy. The decoder's flicker on a still screen
    /// stays under it; a new line of terminal text across the screen (about 0.6 of a level) does
    /// not. A clock ticking in a corner is too small to count.
    static let unchangedThreshold = 0.0015

    static func isUnchanged(_ picture: PictureFingerprint, from lastKept: PictureFingerprint) -> Bool {
        picture.meanDifference(from: lastKept) < unchangedThreshold
    }
}

// MARK: - Where the pictures go

enum TimeLapseError: LocalizedError {
    case cannotWrite(URL)
    case encoderNotReady

    var errorDescription: String? {
        switch self {
        case .cannotWrite(let url): return "Could not write \(url.lastPathComponent)."
        case .encoderNotReady: return "The video encoder stopped taking pictures."
        }
    }
}

/// A folder of numbered pictures or a video. Used only on its writer's queue.
protocol TimeLapseSink: AnyObject {
    /// The folder or file the pictures go to.
    var url: URL { get }
    /// Adds picture number `index`, from 0.
    func append(_ image: CGImage, index: Int) throws
    /// Finishes with `count` pictures. With none, whatever was made is removed and the result is
    /// nil. Completion may run on another queue.
    func finish(count: Int, completion: @escaping (Result<URL?, Error>) -> Void)
    /// A picture failed to go in: a video is removed (it cannot be finished), pictures already in
    /// a folder stay.
    func abandon()
}

/// "00001.png", "00002.png"… in a folder of its own.
final class TimeLapseImageSink: TimeLapseSink {
    let url: URL

    init(folder: URL) {
        url = folder
    }

    /// The name of picture `index` (from 0): numbered from 1, in five digits so the names sort
    /// in order everywhere, not just in Finder, up to 99,999 pictures (over a day at one a
    /// second).
    static func fileName(forPicture index: Int) -> String {
        String(format: "%05d.png", index + 1)
    }

    func append(_ image: CGImage, index: Int) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try ScreenshotWriter.writePNG(image, to: url.appendingPathComponent(Self.fileName(forPicture: index)))
    }

    func finish(count: Int, completion: @escaping (Result<URL?, Error>) -> Void) {
        if count == 0 {
            // The folder is made with the first picture, so there is normally nothing to remove.
            if let contents = try? FileManager.default.contentsOfDirectory(atPath: url.path), contents.isEmpty {
                try? FileManager.default.removeItem(at: url)
            }
            completion(.success(nil))
            return
        }
        completion(.success(url))
    }

    func abandon() {}
}

/// An H.264 or HEVC video, each picture one frame at `speed` frames a second, video only. The
/// frame size is the first picture's; a later picture of another size is fitted into it with
/// black bars.
final class TimeLapseVideoSink: TimeLapseSink {
    let url: URL
    let codec: RecordingVideoCodec
    let speed: Int

    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?

    /// How long a picture may wait for the encoder before the time-lapse gives up.
    static let encoderWait: TimeInterval = 10

    init(url: URL, codec: RecordingVideoCodec, speed: Int) {
        self.url = url
        self.codec = codec
        self.speed = max(1, speed)
    }

    /// The recording's encoder settings, told the frame rate the video plays at.
    static func videoSettings(size: CGSize, codec: RecordingVideoCodec, speed: Int) -> [String: Any] {
        var settings = SessionRecorder.videoSettings(size: size, codec: codec)
        if var compression = settings[AVVideoCompressionPropertiesKey] as? [String: Any] {
            compression[AVVideoExpectedSourceFrameRateKey] = speed
            compression[AVVideoMaxKeyFrameIntervalKey] = max(1, speed * 2)
            settings[AVVideoCompressionPropertiesKey] = compression
        }
        return settings
    }

    func append(_ image: CGImage, index: Int) throws {
        if writer == nil {
            try startWriting(size: CGSize(width: image.width, height: image.height))
        }
        guard let writer, let input, let adaptor else { throw TimeLapseError.cannotWrite(url) }

        let deadline = Date().addingTimeInterval(Self.encoderWait)
        while !input.isReadyForMoreMediaData {
            if writer.status == .failed { throw RecordingError.writerFailed(writer.error) }
            if Date() > deadline { throw TimeLapseError.encoderNotReady }
            Thread.sleep(forTimeInterval: 0.005)
        }

        guard let pool = adaptor.pixelBufferPool else { throw RecordingError.writerFailed(writer.error) }
        var created: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &created) == kCVReturnSuccess,
              let buffer = created,
              Self.draw(image, into: buffer) else {
            throw TimeLapseError.cannotWrite(url)
        }
        let time = CMTime(value: CMTimeValue(index), timescale: CMTimeScale(speed))
        guard adaptor.append(buffer, withPresentationTime: time) else {
            throw RecordingError.writerFailed(writer.error)
        }
    }

    func finish(count: Int, completion: @escaping (Result<URL?, Error>) -> Void) {
        guard let writer, let input, count > 0 else {
            abandon()
            completion(.success(nil))
            return
        }
        input.markAsFinished()
        // The last picture lasts one frame like the rest: without an end time the video would stop
        // where it starts.
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(count), timescale: CMTimeScale(speed)))
        let url = self.url
        writer.finishWriting {
            if writer.status == .completed {
                completion(.success(url))
            } else {
                try? FileManager.default.removeItem(at: url)
                completion(.failure(RecordingError.writerFailed(writer.error)))
            }
        }
    }

    func abandon() {
        if writer?.status == .writing {
            writer?.cancelWriting()
        }
        if writer != nil {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func startWriting(size: CGSize) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let settings = Self.videoSettings(size: size, codec: codec, speed: speed)
        let width = settings[AVVideoWidthKey] as? Int ?? Int(size.width)
        let height = settings[AVVideoHeightKey] as? Int ?? Int(size.height)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw RecordingError.writerFailed(writer.error) }
        writer.add(input)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            ]
        )
        guard writer.startWriting() else { throw RecordingError.writerFailed(writer.error) }
        writer.startSession(atSourceTime: .zero)
        self.writer = writer
        self.input = input
        self.adaptor = adaptor
    }

    /// `image` fitted into the whole of `buffer` (BGRA) on black.
    private static func draw(_ image: CGImage, into buffer: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return false }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(bounds)
        let scale = min(bounds.width / CGFloat(image.width), bounds.height / CGFloat(image.height))
        let fitted = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(
            x: (bounds.width - fitted.width) / 2,
            y: (bounds.height - fitted.height) / 2,
            width: fitted.width,
            height: fitted.height
        ))
        return true
    }
}

// MARK: - Taking and writing pictures

/// Grabs, compares and writes pictures on a queue of its own, one at a time and in order, so a
/// slow disk or encoder never holds up the main thread and a stop is written after every picture
/// taken before it.
final class TimeLapseWriter: @unchecked Sendable {
    enum PictureOutcome: Equatable, Sendable {
        /// Written; the count of pictures kept so far.
        case kept(Int)
        /// The same as the last picture kept.
        case skipped
        /// No frame to take (before the first, or while the video is down).
        case noPicture
        /// Writing failed, and the time-lapse cannot go on.
        case failed(String)
    }

    struct Summary: Sendable {
        /// The folder or file saved, or nil when no picture was kept.
        let url: URL?
        let pictures: Int
    }

    private let queue = DispatchQueue(label: "com.overlook.time-lapse", qos: .utility)
    private let sink: TimeLapseSink
    private let skipsUnchanged: Bool
    private let grab: @Sendable () -> CGImage?

    private var kept = 0
    private var lastKept: PictureFingerprint?
    private var failure: Error?
    private var isFinished = false

    init(sink: TimeLapseSink, skipsUnchanged: Bool, grab: @escaping @Sendable () -> CGImage?) {
        self.sink = sink
        self.skipsUnchanged = skipsUnchanged
        self.grab = grab
    }

    /// Takes the newest frame now (on the queue) and keeps it unless it is unchanged.
    func takePicture(completion: @escaping @Sendable (PictureOutcome) -> Void) {
        queue.async { [self] in
            completion(takePictureOnQueue())
        }
    }

    /// Finishes the folder or video after every picture already asked for.
    func finish(completion: @escaping @Sendable (Result<Summary, Error>) -> Void) {
        queue.async { [self] in
            guard !isFinished else { return }
            isFinished = true
            if let failure {
                sink.abandon()
                completion(.failure(failure))
                return
            }
            let count = kept
            sink.finish(count: count) { result in
                completion(result.map { Summary(url: $0, pictures: count) })
            }
        }
    }

    private func takePictureOnQueue() -> PictureOutcome {
        guard !isFinished, failure == nil else { return .noPicture }
        guard let image = grab() else { return .noPicture }

        var fingerprint: PictureFingerprint?
        if skipsUnchanged {
            fingerprint = PictureFingerprint(image: image)
            if let fingerprint, let lastKept, TimeLapseChange.isUnchanged(fingerprint, from: lastKept) {
                return .skipped
            }
        }

        do {
            try sink.append(image, index: kept)
        } catch {
            failure = error
            return .failed(error.localizedDescription)
        }
        kept += 1
        if let fingerprint {
            lastKept = fingerprint
        }
        return .kept(kept)
    }
}

// MARK: - The time-lapse

/// One time-lapse: the pictures on their schedule, the stop conditions, and how it ended.
///
/// Its own object, published by `CaptureManager` only as it starts and stops, so the toolbar's
/// label is all that re-renders as the count and the time move on.
@MainActor
final class TimeLapse: ObservableObject {
    enum End: Equatable {
        case saved(URL, pictures: Int)
        /// Stopped before a picture was kept: nothing is saved.
        case nothingTaken
        case failed(String)
    }

    /// After the picture comes back from No Signal, the time-lapse waits this long for the screen
    /// to settle, takes one more picture, and stops.
    static let finalPictureDelay: TimeInterval = 2

    @Published private(set) var keptCount = 0
    /// Whole seconds since the start, moving once a second.
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var isRunning = false
    private(set) var end: End?

    let settings: TimeLapseSettings
    /// The folder or file the pictures go to.
    let url: URL
    /// The KVM's name, for the notification.
    let deviceName: String
    /// The capture region it was started with, nil for the whole screen.
    let region: CGRect?
    /// Told how it ended, once.
    var onEnd: ((End) -> Void)?

    private let clock: TimeLapseClock
    private let writer: TimeLapseWriter
    private var schedule: TimeLapseSchedule?
    private var deadline: Date?
    private var pictureReturn = PictureReturnWatch()
    private var failure: String?
    private var pictureTimer: AnyCancellable?
    private var secondTimer: AnyCancellable?
    private var deadlineTimer: AnyCancellable?
    private var finalPictureTimer: AnyCancellable?
    private var endWaiters: [CheckedContinuation<End, Never>] = []

    /// `grab` returns the newest frame as it should be saved (cropped to `region`), or nil while
    /// there is none; it runs on the writer's queue.
    init(
        settings: TimeLapseSettings,
        sink: TimeLapseSink,
        deviceName: String,
        region: CGRect?,
        clock: TimeLapseClock,
        grab: @escaping @Sendable () -> CGImage?
    ) {
        self.settings = settings.clamped
        self.url = sink.url
        self.deviceName = deviceName
        self.region = region
        self.clock = clock
        writer = TimeLapseWriter(sink: sink, skipsUnchanged: settings.skipsUnchanged, grab: grab)
    }

    /// "42 · 7:00": pictures kept, and the time since the start.
    var statusText: String {
        "\(keptCount) · \(RecordingClock.text(for: elapsed))"
    }

    /// Takes the first picture now and schedules the rest.
    func start() {
        guard !isRunning, end == nil, schedule == nil else { return }
        let start = clock.now
        schedule = TimeLapseSchedule(start: start, interval: TimeInterval(settings.interval))
        isRunning = true
        if let limit = settings.stop.duration {
            let deadline = start.addingTimeInterval(limit)
            self.deadline = deadline
            deadlineTimer = clock.schedule(at: deadline) { [weak self] in self?.stop() }
        }
        scheduleSecondTick()
        pictureDue()
    }

    /// Stops and saves what was taken. The end arrives through `onEnd` and `finished()`.
    func stop() {
        finish(failure: nil)
    }

    /// Waits for the folder or video to be finished, after `stop`.
    func finished() async -> End {
        if let end { return end }
        return await withCheckedContinuation { continuation in
            endWaiters.append(continuation)
        }
    }

    /// The stream's No Signal state and whether the picture is showing, as they change: with
    /// "When the picture comes back after No Signal" the picture coming back takes one last
    /// picture a moment later and stops.
    func followSignal(isSignalLost: Bool, isPictureShowing: Bool) {
        guard isRunning, settings.stop == .whenPictureReturns else { return }
        guard pictureReturn.update(isSignalLost: isSignalLost, isPictureShowing: isPictureShowing) else {
            // Gone again before the last picture: wait for it to come back once more.
            finalPictureTimer = nil
            return
        }
        guard finalPictureTimer == nil else { return }
        finalPictureTimer = clock.schedule(at: clock.now.addingTimeInterval(Self.finalPictureDelay)) { [weak self] in
            guard let self, self.isRunning else { return }
            self.capture()
            self.stop()
        }
    }

    // MARK: Internals

    private func pictureDue() {
        guard isRunning, let schedule else { return }
        let now = clock.now
        if let deadline, now >= deadline {
            stop()
            return
        }
        capture()
        pictureTimer = clock.schedule(at: schedule.nextPicture(after: now)) { [weak self] in
            self?.pictureDue()
        }
    }

    private func capture() {
        writer.takePicture { outcome in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.handle(outcome) }
            }
        }
    }

    private func handle(_ outcome: TimeLapseWriter.PictureOutcome) {
        switch outcome {
        case .kept(let count):
            if count > keptCount {
                keptCount = count
            }
        case .skipped, .noPicture:
            break
        case .failed(let reason):
            finish(failure: reason)
        }
    }

    private func scheduleSecondTick() {
        guard let start = schedule?.start else { return }
        let seconds = clock.now.timeIntervalSince(start).rounded(.down)
        secondTimer = clock.schedule(at: start.addingTimeInterval(seconds + 1)) { [weak self] in
            guard let self, self.isRunning else { return }
            self.elapsed = self.clock.now.timeIntervalSince(start).rounded(.down)
            self.scheduleSecondTick()
        }
    }

    private func finish(failure: String?) {
        guard isRunning else { return }
        isRunning = false
        self.failure = failure
        pictureTimer = nil
        secondTimer = nil
        deadlineTimer = nil
        finalPictureTimer = nil
        if let start = schedule?.start {
            elapsed = clock.now.timeIntervalSince(start).rounded(.down)
        }
        writer.finish { result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.ended(result) }
            }
        }
    }

    private func ended(_ result: Result<TimeLapseWriter.Summary, Error>) {
        let end: End
        switch result {
        case .success(let summary):
            keptCount = summary.pictures
            if let failure {
                end = .failed(failure)
            } else if let url = summary.url, summary.pictures > 0 {
                end = .saved(url, pictures: summary.pictures)
            } else {
                end = .nothingTaken
            }
        case .failure(let error):
            end = .failed(failure ?? error.localizedDescription)
        }
        self.end = end
        onEnd?(end)
        onEnd = nil
        let waiters = endWaiters
        endWaiters = []
        for waiter in waiters {
            waiter.resume(returning: end)
        }
    }
}
