import AVFoundation
import CoreMedia
import Foundation
import Testing
import VideoToolbox
#if canImport(WebRTC)
import WebRTC
#endif
@testable import Overlook

extension Tag {
    /// Encodes video through VideoToolbox. H.264 has a software encoder on every Mac; these can
    /// still fail on a CI runner without a GPU.
    @Tag static var videoEncoder: Self
    /// Needs a hardware encoder: HEVC on a Mac (or a virtual one) without one fails here.
    @Tag static var hardwareEncoder: Self
}

// MARK: - What a recording is

@Suite("Recording modes and codecs")
struct RecordingModeTests {
    @Test func eachModeKeepsWhatItsNameSays() {
        #expect(RecordingMode.videoAndAudio.recordsVideo && RecordingMode.videoAndAudio.recordsAudio)
        #expect(RecordingMode.videoOnly.recordsVideo && !RecordingMode.videoOnly.recordsAudio)
        #expect(!RecordingMode.audioOnly.recordsVideo && RecordingMode.audioOnly.recordsAudio)
    }

    @Test func anythingWithVideoIsAnMP4AndAudioAloneAnM4A() {
        #expect(RecordingMode.videoAndAudio.fileType == .mp4)
        #expect(RecordingMode.videoOnly.fileType == .mp4)
        #expect(RecordingMode.audioOnly.fileType == .m4a)
    }

    @Test func savedNamesStayTheSame() {
        // The raw values are what the Capture settings save.
        #expect(RecordingMode.allCases.map(\.rawValue) == ["videoAndAudio", "videoOnly", "audioOnly"])
        #expect(RecordingVideoCodec.allCases.map(\.rawValue) == ["h264", "hevc"])
        #expect(RecordingMode.allCases.map(\.id) == RecordingMode.allCases.map(\.rawValue))
    }

    @Test func h264IsListedFirstAndHEVCIsTheOption() {
        #expect(RecordingVideoCodec.allCases == [.h264, .hevc])
        #expect(RecordingVideoCodec.h264.avCodecType == .h264)
        #expect(RecordingVideoCodec.hevc.avCodecType == .hevc)
        #expect(RecordingVideoCodec.allCases.map(\.shortTitle) == ["H.264", "HEVC"])
    }

    @Test func errorsSayWhatHappened() {
        #expect(RecordingError.nothingRecorded.errorDescription
            == "Nothing was recorded — no video or audio arrived while recording.")
        #expect(RecordingError.writerFailed(nil).errorDescription == "Recording failed.")
        let diskFull = NSError(domain: "test", code: 28, userInfo: [NSLocalizedDescriptionKey: "The disk is full."])
        #expect(RecordingError.writerFailed(diskFull).errorDescription == "Recording failed: The disk is full.")
    }
}

// MARK: - Encoder settings

@Suite("Recording encoder settings")
struct RecordingSettingsTests {
    private func compression(_ settings: [String: Any]) -> [String: Any] {
        settings[AVVideoCompressionPropertiesKey] as? [String: Any] ?? [:]
    }

    @Test func h264IsHighProfileAtAboutPointOneTwoBitsPerPixel() {
        let settings = SessionRecorder.videoSettings(size: CGSize(width: 1920, height: 1080), codec: .h264)

        #expect(settings[AVVideoCodecKey] as? AVVideoCodecType == .h264)
        #expect(settings[AVVideoWidthKey] as? Int == 1920)
        #expect(settings[AVVideoHeightKey] as? Int == 1080)
        #expect(settings[AVVideoScalingModeKey] as? String == AVVideoScalingModeResizeAspect)
        let properties = compression(settings)
        #expect(properties[AVVideoProfileLevelKey] as? String == AVVideoProfileLevelH264HighAutoLevel)
        #expect(properties[AVVideoAverageBitRateKey] as? Int == 7_464_960)   // 1920 × 1080 × 30 × 0.12
        #expect(properties[AVVideoExpectedSourceFrameRateKey] as? Int == 60)
        #expect(properties[AVVideoMaxKeyFrameIntervalKey] as? Int == 120)
    }

    @Test func hevcIsMainProfileAtAboutSixtyPercentOfThat() {
        let settings = SessionRecorder.videoSettings(size: CGSize(width: 1920, height: 1080), codec: .hevc)

        #expect(settings[AVVideoCodecKey] as? AVVideoCodecType == .hevc)
        let properties = compression(settings)
        #expect(properties[AVVideoProfileLevelKey] as? String == kVTProfileLevel_HEVC_Main_AutoLevel as String)
        #expect(properties[AVVideoAverageBitRateKey] as? Int == 4_665_600)   // 1920 × 1080 × 30 × 0.075
    }

    @Test func theBitrateStaysBetweenTwoAndFortyMegabits() {
        let small = SessionRecorder.videoSettings(size: CGSize(width: 320, height: 240), codec: .h264)
        let huge = SessionRecorder.videoSettings(size: CGSize(width: 7680, height: 4320), codec: .h264)
        #expect(compression(small)[AVVideoAverageBitRateKey] as? Int == 2_000_000)
        #expect(compression(huge)[AVVideoAverageBitRateKey] as? Int == 40_000_000)
    }

    @Test func framesAreEncodedAtEvenSizesOfAtLeastSixteen() {
        let odd = SessionRecorder.videoSettings(size: CGSize(width: 1921, height: 1081), codec: .h264)
        #expect(odd[AVVideoWidthKey] as? Int == 1920)
        #expect(odd[AVVideoHeightKey] as? Int == 1080)

        let tiny = SessionRecorder.videoSettings(size: CGSize(width: 10, height: 3), codec: .hevc)
        #expect(tiny[AVVideoWidthKey] as? Int == 16)
        #expect(tiny[AVVideoHeightKey] as? Int == 16)
    }

    @Test func audioIsAACAtTheTracksRate() {
        let stereo = SessionRecorder.audioSettings(channels: 2, sampleRate: 48_000)
        #expect(stereo[AVFormatIDKey] as? AudioFormatID == kAudioFormatMPEG4AAC)
        #expect(stereo[AVSampleRateKey] as? Double == 48_000)
        #expect(stereo[AVNumberOfChannelsKey] as? Int == 2)
        #expect(stereo[AVEncoderBitRateKey] as? Int == 160_000)

        let mono = SessionRecorder.audioSettings(channels: 1, sampleRate: 44_100)
        #expect(mono[AVSampleRateKey] as? Double == 44_100)
        #expect(mono[AVEncoderBitRateKey] as? Int == 96_000)
    }

    @Test func theAudioTrackIsOneOrTwoChannelsAtARateAACTakes() {
        #expect(SessionRecorder.trackAudioFormat(channels: 0, sampleRate: 48_000).channels == 1)
        #expect(SessionRecorder.trackAudioFormat(channels: 1, sampleRate: 48_000).channels == 1)
        #expect(SessionRecorder.trackAudioFormat(channels: 2, sampleRate: 48_000).channels == 2)
        #expect(SessionRecorder.trackAudioFormat(channels: 6, sampleRate: 48_000).channels == 2)

        for kept in [8_000.0, 44_100, 48_000, 96_000] {
            #expect(SessionRecorder.trackAudioFormat(channels: 2, sampleRate: kept).sampleRate == kept)
        }
        for replaced in [0.0, 7_999, 192_000, -1] {
            #expect(SessionRecorder.trackAudioFormat(channels: 2, sampleRate: replaced).sampleRate == 48_000, "\(replaced)")
        }
    }
}

// MARK: - Timing

/// Video goes in at libwebrtc's render time when that is on the host clock, relative to the
/// press; audio is anchored by its first buffer and then runs on its sample count, with silence
/// written into a real hole.
@Suite("Recording timeline")
struct RecordingTimelineTests {
    typealias Timeline = SessionRecorder.AudioTimeline

    // MARK: Video

    @Test func aFrameUsesItsRenderTimeWhenItIsOnTheHostClock() {
        #expect(SessionRecorder.frameTime(renderTimeNs: 100_250_000_000, hostTime: 100.3) == 100.25)
        #expect(SessionRecorder.frameTime(renderTimeNs: 101_900_000_000, hostTime: 100) == 101.9)
        #expect(SessionRecorder.frameTime(renderTimeNs: 98_500_000_000, hostTime: 100) == 98.5)
    }

    @Test func aFrameWhoseRenderTimeIsOnAnotherClockUsesItsArrival() {
        #expect(SessionRecorder.frameTime(renderTimeNs: 0, hostTime: 100) == 100)
        #expect(SessionRecorder.frameTime(renderTimeNs: 102_000_000_000, hostTime: 100) == 100)
        #expect(SessionRecorder.frameTime(renderTimeNs: 5_000_000_000_000, hostTime: 100) == 100)
    }

    @Test func theMoviesClockStartsAtThePress() throws {
        let pts = try #require(SessionRecorder.videoPresentationTime(frameTime: 50.5, startHostTime: 50, after: .invalid))
        #expect(pts.timescale == SessionRecorder.videoTimescale)
        #expect(pts.value == 45_000)

        let atThePress = try #require(SessionRecorder.videoPresentationTime(frameTime: 50, startHostTime: 50, after: .invalid))
        #expect(atThePress == .zero)
    }

    @Test func aFrameDecodedBeforeThePressIsDropped() {
        #expect(SessionRecorder.videoPresentationTime(frameTime: 49.99, startHostTime: 50, after: .invalid) == nil)
    }

    @Test func framesMustMoveForward() {
        let last = CMTime(value: 45_000, timescale: 90_000)
        #expect(SessionRecorder.videoPresentationTime(frameTime: 50.5, startHostTime: 50, after: last) == nil, "same time")
        #expect(SessionRecorder.videoPresentationTime(frameTime: 50.4, startHostTime: 50, after: last) == nil, "earlier")
        #expect(SessionRecorder.videoPresentationTime(frameTime: 50.6, startHostTime: 50, after: last)?.value == 54_000)
    }

    // MARK: Audio

    @Test func theFirstBufferAnchorsAudioWhereItPlays() {
        let timeline = Timeline.anchored(at: 0.37)
        #expect(timeline == Timeline(nextSampleTime: 0.37, expectedNextPlayoutTime: 0.37))
        #expect(timeline.silence(before: 0.37, threshold: SessionRecorder.audioGapThreshold) == nil)
    }

    @Test func noteAndAdvanceMoveTheirOwnClocks() {
        var timeline = Timeline.anchored(at: 1)

        timeline.notePlayout(at: 1, duration: 0.25)
        #expect(timeline == Timeline(nextSampleTime: 1, expectedNextPlayoutTime: 1.25))

        timeline.advance(by: 0.5)
        #expect(timeline == Timeline(nextSampleTime: 1.5, expectedNextPlayoutTime: 1.25))
    }

    @Test func jitterUpToTheThresholdIsNotAGap() {
        let timeline = Timeline(nextSampleTime: 3, expectedNextPlayoutTime: 1)
        let threshold = SessionRecorder.audioGapThreshold
        #expect(threshold == 0.25)

        #expect(timeline.silence(before: 1.2, threshold: threshold) == nil)
        #expect(timeline.silence(before: 1.25, threshold: threshold) == nil, "exactly the threshold")
        #expect(timeline.silence(before: 0.9, threshold: threshold) == nil, "early")
        let gap = timeline.silence(before: 1.26, threshold: threshold)
        #expect(gap != nil)
        #expect(abs((gap ?? 0) - 0.26) < 1e-9)
    }

    @Test func slowDriftNeverReadsAsAGap() {
        // The device's clock runs 0.1% slow against the host's: after 1,000 buffers of 10 ms the
        // playout times are a second ahead of the sample count, but each buffer is only 10 µs late.
        var timeline = Timeline.anchored(at: 0)
        for index in 0..<1_000 {
            let playout = Double(index) * 0.01 * 1.001
            #expect(timeline.silence(before: playout, threshold: SessionRecorder.audioGapThreshold) == nil)
            timeline.notePlayout(at: playout, duration: 0.01)
            timeline.advance(by: 0.01)
        }
        #expect(abs(timeline.nextSampleTime - 10) < 1e-6)
    }

    @Test func silenceFillsAHoleSoWhatFollowsPlaysAtItsTime() {
        // Three 100 ms buffers from 0.5 s, then the output unit restarts around a reconnect and
        // the next buffer plays at 2 s.
        var timeline = Timeline.anchored(at: 0.5)
        for index in 0..<3 {
            let playout = 0.5 + Double(index) * 0.1
            #expect(timeline.silence(before: playout, threshold: SessionRecorder.audioGapThreshold) == nil)
            timeline.notePlayout(at: playout, duration: 0.1)
            timeline.advance(by: 0.1)
        }
        #expect(abs(timeline.nextSampleTime - 0.8) < 1e-9)

        let silence = timeline.silence(before: 2, threshold: SessionRecorder.audioGapThreshold)
        #expect(abs((silence ?? 0) - 1.2) < 1e-9)
        timeline.advance(by: silence ?? 0)
        timeline.notePlayout(at: 2, duration: 0.1)

        // The buffer after the hole goes where it played.
        #expect(abs(timeline.nextSampleTime - 2) < 1e-9)
        #expect(abs(timeline.expectedNextPlayoutTime - 2.1) < 1e-9)
    }

    @Test func aDroppedBufferLeavesAHoleOfItsLength() {
        // The recorder advances by a dropped buffer's length, so the buffers after it keep their times.
        var timeline = Timeline.anchored(at: 0)
        timeline.notePlayout(at: 0, duration: 0.1)
        timeline.advance(by: 0.1)          // written
        timeline.notePlayout(at: 0.1, duration: 0.1)
        timeline.advance(by: 0.1)          // dropped: the encoder was busy
        #expect(timeline.silence(before: 0.2, threshold: SessionRecorder.audioGapThreshold) == nil)
        #expect(abs(timeline.nextSampleTime - 0.2) < 1e-9)
    }
}

// MARK: - Writing a file

/// Real recordings of synthetic frames and PCM into temporary files, read back with AVFoundation.
/// Serialized: several encoders at once make dropped frames more likely.
@Suite("Session recorder files", .serialized)
struct SessionRecorderFileTests {
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("OverlookTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func removeFolder() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeRecorder(
        _ name: String,
        mode: RecordingMode,
        codec: RecordingVideoCodec = .h264,
        videoSize: CGSize? = CGSize(width: 320, height: 240),
        cropRegion: CGRect? = nil,
        channels: Int = 2,
        sampleRate: Double = 48_000
    ) throws -> SessionRecorder {
        try SessionRecorder(
            url: folder.appendingPathComponent(name),
            mode: mode,
            codec: codec,
            initialVideoSize: videoSize,
            audioChannels: channels,
            audioSampleRate: sampleRate,
            cropRegion: cropRegion
        )
    }

    private func stop(_ recorder: SessionRecorder) async -> Result<RecordingResult, Error> {
        await withCheckedContinuation { continuation in
            recorder.stop { continuation.resume(returning: $0) }
        }
    }

    /// Frames of `pixelBuffer` at 30 fps from `start` (host-clock seconds), with render time and
    /// arrival the same, a little apart in real time so the recorder's queue keeps up.
    private func feedVideo(_ recorder: SessionRecorder, _ pixelBuffer: CVPixelBuffer, count: Int, from start: CFTimeInterval) async throws {
        for index in 0..<count {
            let time = start + Double(index) / 30
            let frame = RTCVideoFrame(
                buffer: RTCCVPixelBuffer(pixelBuffer: pixelBuffer),
                rotation: ._0,
                timeStampNs: Int64((time * 1_000_000_000).rounded())
            )
            recorder.appendVideoFrame(frame, hostTime: time)
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// `frames` of silent interleaved int16 PCM, as the HAL hands it over, playing at `playout`
    /// (host-clock seconds).
    private func feedAudio(_ recorder: SessionRecorder, frames: Int, at playout: CFTimeInterval, sampleRate: Double = 48_000, channels: Int = 2) {
        var samples = [Int16](repeating: 0, count: frames * channels)
        samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
            )
            var stamp = AudioTimeStamp()
            let ticks = playout * 1_000_000_000 * Double(Self.timebase.denom) / Double(Self.timebase.numer)
            stamp.mHostTime = UInt64(ticks.rounded())
            stamp.mFlags = .hostTimeValid
            recorder.appendPlayoutAudio(&list, frameCount: UInt32(frames), timestamp: &stamp, sampleRate: sampleRate, channels: channels)
        }
    }

    /// The container's major brand, from the `ftyp` box at the start of the file.
    private func majorBrand(_ url: URL) throws -> String {
        let head = try Data(contentsOf: url).prefix(12)
        #expect(String(decoding: head.dropFirst(4).prefix(4), as: UTF8.self) == "ftyp")
        return String(decoding: head.dropFirst(8).prefix(4), as: UTF8.self)
    }

    private func sampleCount(_ track: AVAssetTrack, in asset: AVAsset) throws -> Int {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        #expect(reader.startReading())
        var count = 0
        while let sample = output.copyNextSampleBuffer() {
            count += CMSampleBufferGetNumSamples(sample)
        }
        return count
    }

    private func isNothingRecorded(_ result: Result<RecordingResult, Error>) -> Bool {
        guard case .failure(let error) = result, let recording = error as? RecordingError else { return false }
        if case .nothingRecorded = recording { return true }
        return false
    }

    // MARK: Audio only

    @Test func audioAloneIsAnM4AWithOneAACTrack() async throws {
        defer { removeFolder() }
        let before = HostClock.now
        let recorder = try makeRecorder("audio.m4a", mode: .audioOnly, videoSize: nil)
        let start = HostClock.now
        // The press is somewhere in the recorder's init: between `before` and `start`.
        let slack = start - before

        // One second in ten 100 ms buffers, the first playing 50 ms after the press.
        for index in 0..<10 {
            feedAudio(recorder, frames: 4_800, at: start + 0.05 + Double(index) * 0.1)
        }
        let result = try await stop(recorder).get()

        #expect(result.mode == .audioOnly)
        #expect(result.videoFrameCount == 0)
        // Anchored at the first buffer (50 ms plus the moment between the press and `start`),
        // then a second of samples.
        #expect(result.duration >= 1.05 - 1e-6 && result.duration <= 1.05 + slack + 1e-3, "\(result.duration)")

        let asset = AVURLAsset(url: result.url)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        #expect(videoTracks.isEmpty)
        #expect(audioTracks.count == 1)
        let track = try #require(audioTracks.first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        let description = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee)
        #expect(description.mFormatID == kAudioFormatMPEG4AAC)
        #expect(description.mSampleRate == 48_000)
        #expect(description.mChannelsPerFrame == 2)
        // The file holds the second of samples. The recording's duration also counts the lead-in
        // before the first buffer (50 ms plus the recorder's setup, which runs longer when the
        // whole suite is busy), and the file may leave that lead-in out.
        let fileDuration = try await asset.load(.duration).seconds
        #expect(fileDuration >= 1.0 - 0.02 && fileDuration <= result.duration + 0.02, "\(fileDuration) vs \(result.duration)")
        #expect(try majorBrand(result.url) == "M4A ")
    }

    @Test func audioAtAnotherRateIsResampledToTheTracks() async throws {
        defer { removeFolder() }
        // The device reports a rate AAC won't take, so the track is 48 kHz; the unit then plays
        // 44.1 kHz mono.
        let before = HostClock.now
        let recorder = try makeRecorder("resampled.m4a", mode: .audioOnly, videoSize: nil, channels: 6, sampleRate: 192_000)
        let start = HostClock.now
        for index in 0..<10 {
            feedAudio(recorder, frames: 4_410, at: start + 0.05 + Double(index) * 0.1, sampleRate: 44_100, channels: 1)
        }
        let result = try await stop(recorder).get()

        // About a second: the resampler holds back a few milliseconds.
        #expect(result.duration > 0.9 && result.duration < 1.2 + (start - before), "\(result.duration)")
        let audioTracks = try await AVURLAsset(url: result.url).loadTracks(withMediaType: .audio)
        let track = try #require(audioTracks.first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        let description = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee)
        #expect(description.mSampleRate == 48_000)
        #expect(description.mChannelsPerFrame == 2)
    }

    @Test func stoppingBeforeAnythingArrivesRecordsNothingAndLeavesNoFile() async throws {
        defer { removeFolder() }
        let recorder = try makeRecorder("empty.mp4", mode: .videoOnly)

        let result = await stop(recorder)

        #expect(isNothingRecorded(result))
        #expect(!FileManager.default.fileExists(atPath: recorder.url.path))
    }

    @Test func audioBeforeTheFirstFrameIsDropped() async throws {
        defer { removeFolder() }
        // With video and audio but no frame size yet, the file waits for the first frame.
        let recorder = try makeRecorder("waiting.mp4", mode: .videoAndAudio, videoSize: nil)
        let start = HostClock.now
        for index in 0..<5 {
            feedAudio(recorder, frames: 4_800, at: start + 0.05 + Double(index) * 0.1)
        }

        #expect(isNothingRecorded(await stop(recorder)))
        #expect(!FileManager.default.fileExists(atPath: recorder.url.path))
    }

    // MARK: Video

    @Test(.tags(.videoEncoder))
    func videoAloneIsAnH264MP4OfTheFramesWritten() async throws {
        defer { removeFolder() }
        let before = HostClock.now
        let recorder = try makeRecorder("video.mp4", mode: .videoOnly)
        let pixels = try #require(SyntheticFrames.pixelBuffer(width: 320, height: 240))
        let start = HostClock.now

        // A frame decoded before the press is dropped; then 20 frames from 50 ms after it.
        try await feedVideo(recorder, pixels, count: 1, from: start - 1)
        try await feedVideo(recorder, pixels, count: 20, from: start + 0.05)
        let result = try await stop(recorder).get()

        #expect(result.mode == .videoOnly)
        #expect(result.videoFrameCount >= 10 && result.videoFrameCount <= 20, "\(result.videoFrameCount)")
        // The last frame written is at most the 20th, 50 ms + 19/30 s after `start`.
        #expect(result.duration > 0 && result.duration <= (start - before) + 0.05 + 19.0 / 30 + 1e-3, "\(result.duration)")

        let asset = AVURLAsset(url: result.url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        #expect(audioTracks.isEmpty)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let size = try await video.load(.naturalSize)
        #expect(size == CGSize(width: 320, height: 240))
        let format = try #require(try await video.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_H264)
        #expect(try sampleCount(video, in: asset) == result.videoFrameCount)
        #expect(try majorBrand(result.url) != "M4A ")
    }

    @Test(.tags(.videoEncoder, .hardwareEncoder))
    func hevcIsWrittenWhenChosen() async throws {
        defer { removeFolder() }
        let recorder = try makeRecorder("hevc.mp4", mode: .videoOnly, codec: .hevc)
        let pixels = try #require(SyntheticFrames.pixelBuffer(width: 320, height: 240))

        try await feedVideo(recorder, pixels, count: 10, from: HostClock.now + 0.05)
        let result = try await stop(recorder).get()

        let videoTracks = try await AVURLAsset(url: result.url).loadTracks(withMediaType: .video)
        let video = try #require(videoTracks.first)
        let format = try #require(try await video.load(.formatDescriptions).first)
        #expect(CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_HEVC)
    }

    @Test(.tags(.videoEncoder))
    func audioThatNeverPlayedIsSilenceForTheLengthOfTheVideo() async throws {
        defer { removeFolder() }
        // Video and audio, but nothing on the target's HDMI audio: the track gets silence.
        let recorder = try makeRecorder("both.mp4", mode: .videoAndAudio)
        let pixels = try #require(SyntheticFrames.pixelBuffer(width: 320, height: 240))

        try await feedVideo(recorder, pixels, count: 15, from: HostClock.now + 0.05)
        let result = try await stop(recorder).get()

        #expect(result.mode == .videoAndAudio)
        let asset = AVURLAsset(url: result.url)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        #expect(videoTracks.count == 1)
        let audio = try #require(audioTracks.first)
        let audioRange = try await audio.load(.timeRange)
        #expect(audioRange.duration.seconds > 0)
        #expect(try majorBrand(result.url) != "M4A ")
    }

    @Test(.tags(.videoEncoder))
    func withNoSizeUpFrontTheFirstFrameSetsIt() async throws {
        defer { removeFolder() }
        let recorder = try makeRecorder("first-frame.mp4", mode: .videoOnly, videoSize: nil)
        let pixels = try #require(SyntheticFrames.pixelBuffer(width: 352, height: 288))

        try await feedVideo(recorder, pixels, count: 10, from: HostClock.now + 0.05)
        let result = try await stop(recorder).get()

        let videoTracks = try await AVURLAsset(url: result.url).loadTracks(withMediaType: .video)
        let video = try #require(videoTracks.first)
        let size = try await video.load(.naturalSize)
        #expect(size == CGSize(width: 352, height: 288))
    }

    @Test(.tags(.videoEncoder))
    func aCaptureRegionSizesTheTrackToTheRegion() async throws {
        defer { removeFolder() }
        let region = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        let recorder = try makeRecorder("cropped.mp4", mode: .videoOnly, videoSize: CGSize(width: 640, height: 480), cropRegion: region)
        let pixels = try #require(SyntheticFrames.pixelBuffer(width: 640, height: 480))

        try await feedVideo(recorder, pixels, count: 10, from: HostClock.now + 0.05)
        let result = try await stop(recorder).get()

        #expect(recorder.cropRegion == region)
        #expect(result.videoFrameCount > 0)
        let videoTracks = try await AVURLAsset(url: result.url).loadTracks(withMediaType: .video)
        let video = try #require(videoTracks.first)
        let size = try await video.load(.naturalSize)
        #expect(size == CGSize(width: 320, height: 240))
    }
}

/// The hand-off from the HAL's real-time thread to the recorder's queue.
@Suite("Playout audio ring")
struct PlayoutAudioRingTests {
    private func write(_ ring: PlayoutAudioRing, _ bytes: [UInt8], at time: CFTimeInterval) -> Bool {
        bytes.withUnsafeBytes { buffer in
            ring.write(buffer.baseAddress!, byteCount: buffer.count, frames: buffer.count / 4, playoutTime: time, sampleRate: 48_000, channels: 2)
        }
    }

    @Test func buffersComeOutInOrderAndIntact() {
        let ring = PlayoutAudioRing(slotCount: 4, slotCapacity: 16)
        #expect(write(ring, [1, 2, 3, 4], at: 1))
        #expect(write(ring, [5, 6, 7, 8, 9, 10, 11, 12], at: 2))

        let chunks = ring.drain()

        #expect(chunks.map { [UInt8]($0.data) } == [[1, 2, 3, 4], [5, 6, 7, 8, 9, 10, 11, 12]])
        #expect(chunks.map(\.playoutTime) == [1, 2])
        #expect(chunks.map(\.frames) == [1, 2])
        #expect(ring.drain().isEmpty)
    }

    @Test func aFullRingDropsAndCountsIt() {
        let ring = PlayoutAudioRing(slotCount: 2, slotCapacity: 16)
        #expect(write(ring, [1], at: 1))
        #expect(write(ring, [2], at: 2))
        #expect(write(ring, [3], at: 3) == false)
        #expect(ring.droppedCount == 1)

        #expect(ring.drain().map(\.playoutTime) == [1, 2])
        // Emptied: room again, and the slots are reused in order.
        #expect(write(ring, [4], at: 4))
        #expect(write(ring, [5], at: 5))
        #expect(ring.drain().map { [UInt8]($0.data) } == [[4], [5]])
    }

    @Test func aBufferLargerThanASlotIsDropped() {
        let ring = PlayoutAudioRing(slotCount: 2, slotCapacity: 4)
        #expect(write(ring, [1, 2, 3, 4, 5], at: 1) == false)
        #expect(ring.droppedCount == 1)
        #expect(ring.drain().isEmpty)
    }
}
