import Foundation
import AVFoundation
import AudioToolbox
import CoreMedia
import CoreVideo
import VideoToolbox
import os
#if canImport(WebRTC)
import WebRTC
#endif

/// What a recording keeps. The container follows the content: anything with video is an `.mp4`,
/// audio alone is an `.m4a`.
enum RecordingMode: String, CaseIterable, Identifiable {
    case videoAndAudio
    case videoOnly
    case audioOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .videoAndAudio: return "Video and Audio"
        case .videoOnly: return "Video Only"
        case .audioOnly: return "Audio Only"
        }
    }

    /// For the toolbar pop-up, where width matters.
    var shortTitle: String {
        switch self {
        case .videoAndAudio: return "Video + Audio"
        case .videoOnly: return "Video"
        case .audioOnly: return "Audio"
        }
    }

    var systemImage: String {
        switch self {
        case .videoAndAudio: return "video.badge.waveform"
        case .videoOnly: return "video"
        case .audioOnly: return "waveform"
        }
    }

    var recordsVideo: Bool { self != .audioOnly }
    var recordsAudio: Bool { self != .videoOnly }

    var fileExtension: String { recordsVideo ? "mp4" : "m4a" }
    var fileType: AVFileType { recordsVideo ? .mp4 : .m4a }
}

enum RecordingVideoCodec: String, CaseIterable, Identifiable {
    case h264
    case hevc

    var id: String { rawValue }

    var title: String {
        switch self {
        case .h264: return "H.264 (plays everywhere)"
        case .hevc: return "HEVC (smaller files)"
        }
    }

    var shortTitle: String {
        switch self {
        case .h264: return "H.264"
        case .hevc: return "HEVC"
        }
    }

    var avCodecType: AVVideoCodecType {
        switch self {
        case .h264: return .h264
        case .hevc: return .hevc
        }
    }
}

struct RecordingResult {
    let url: URL
    let mode: RecordingMode
    let duration: TimeInterval
    let videoFrameCount: Int
}

enum RecordingError: LocalizedError {
    /// Stop came before any frame or sample reached the file; the empty file is removed.
    case nothingRecorded
    case writerFailed(Error?)

    var errorDescription: String? {
        switch self {
        case .nothingRecorded:
            return "Nothing was recorded — no video or audio arrived while recording."
        case .writerFailed(let error):
            if let error {
                return "Recording failed: \(error.localizedDescription)"
            }
            return "Recording failed."
        }
    }
}

/// One recording: an `AVAssetWriter` fed decoded frames from the decoder thread and playout PCM
/// from the HAL render thread, with everything serialized on the recorder's own queue.
///
/// Timing: both feeds are stamped on the shared host clock (`HostClock`) and made relative to
/// the moment Record was pressed, so the movie's clock starts at the press. Video keeps libwebrtc's
/// render time for each frame (the jitter buffer's intended display time — smoother than arrival)
/// when that is plausibly on the host clock, else the arrival time. Audio is anchored once, on the
/// first buffer, and then runs on its sample count: the HAL pulls at a fixed rate, so counting
/// samples is exact and keeps the AAC encoder's input gapless. A real discontinuity (the output
/// unit was stopped and restarted around a reconnect) shows up as a buffer whose playout time is
/// more than `audioGapThreshold` past the end of the previous one; that much silence is inserted so
/// video and audio stay in step across the gap. Slow drift between the audio device's clock and
/// the host clock is left alone (tens of ms per hour on typical hardware).
///
/// The video input needs the frame size up front and `AVAssetWriter` cannot take new inputs once
/// writing, so a recording whose size is not yet known waits for its first frame before
/// `startWriting()`; audio that arrives before then is dropped.
///
/// A capture region (`cropRegion`) is fixed for the recording: the video track is sized to the
/// region as it lands in the first frame, and every frame is cropped to it on the recorder's queue
/// before encoding. A region changed mid-recording applies to the next recording.
final class SessionRecorder: @unchecked Sendable {
    let url: URL
    let mode: RecordingMode
    let codec: RecordingVideoCodec
    /// Frame fractions (origin top-left) of the part of the screen kept, or nil for all of it.
    let cropRegion: CGRect?

    private let cropper: FrameCropper?
    private let queue = DispatchQueue(label: "com.overlook.session-recorder", qos: .userInitiated)
    private let writer: AVAssetWriter
    private let startHostTime: CFTimeInterval
    private let audioChannels: Int
    private let audioSampleRate: Double

    private var videoInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var audioInput: AVAssetWriterInput?

    private var isWriting = false
    private var isStopping = false
    private var failure: Error?

    private var lastVideoPTS: CMTime = .invalid
    private var videoFrameCount = 0
    /// Frames dispatched to the queue but not yet appended. Beyond `maxPendingVideoFrames` the
    /// encoder is behind and new frames are dropped rather than queued without bound.
    private let pendingVideoFrames = OSAllocatedUnfairLock(initialState: 0)
    private static let maxPendingVideoFrames = 6
    /// Playout PCM on its way from the HAL's real-time thread, which must not allocate or
    /// dispatch, to this queue, which empties it every 10 ms (`audioDrain`) and once more at stop.
    private let audioRing: PlayoutAudioRing?
    private var audioDrain: DispatchSourceTimer?

    /// Where audio goes on the movie's clock. Internal so its steps can be tested on their own.
    struct AudioTimeline: Equatable {
        /// Movie-clock seconds where the next buffer goes; advances by the samples written.
        var nextSampleTime: Double
        /// Host-clock seconds (relative to the press) the next buffer should carry if the stream
        /// is continuous: previous buffer's playout time plus its length. Compared per buffer, so
        /// slow clock drift never reads as a gap — only a real hole does.
        var expectedNextPlayoutTime: Double

        /// The timeline the first buffer starts: its first sample goes where it plays.
        static func anchored(at playoutSeconds: Double) -> AudioTimeline {
            AudioTimeline(nextSampleTime: playoutSeconds, expectedNextPlayoutTime: playoutSeconds)
        }

        /// The silence to write before a buffer that plays at `playoutSeconds`: the hole since the
        /// previous buffer ended, when it is more than `threshold`; nil when the stream is
        /// continuous (jitter and slow drift included).
        func silence(before playoutSeconds: Double, threshold: Double) -> Double? {
            let gap = playoutSeconds - expectedNextPlayoutTime
            return gap > threshold ? gap : nil
        }

        /// A buffer of `duration` seconds plays at `playoutSeconds`; the next is compared with its end.
        mutating func notePlayout(at playoutSeconds: Double, duration: Double) {
            expectedNextPlayoutTime = playoutSeconds + duration
        }

        /// Moves the write position on: by the samples written, or by a dropped buffer's length.
        mutating func advance(by seconds: Double) {
            nextSampleTime += seconds
        }
    }
    private var audio: AudioTimeline?
    private var audioFrameCount: Int64 = 0
    /// The track's PCM format is frozen at init (`audioSampleRate` / `audioChannels`); a device
    /// that comes back at another rate after a reconnect is resampled to it here first.
    private var audioFormatDescription: CMAudioFormatDescription?
    private var audioConverter: AVAudioConverter?
    /// Internal for the tests of the timeline.
    static let audioGapThreshold: Double = 0.25
    static let videoTimescale: CMTimeScale = 90_000

    init(
        url: URL,
        mode: RecordingMode,
        codec: RecordingVideoCodec,
        initialVideoSize: CGSize?,
        audioChannels: Int,
        audioSampleRate: Double,
        cropRegion: CGRect? = nil
    ) throws {
        self.url = url
        self.mode = mode
        self.codec = codec
        self.cropRegion = cropRegion
        self.cropper = cropRegion.map { FrameCropper(region: $0) }
        // Named, not `Self`: the stored properties are not all set yet.
        let trackFormat = SessionRecorder.trackAudioFormat(channels: audioChannels, sampleRate: audioSampleRate)
        self.audioChannels = trackFormat.channels
        self.audioSampleRate = trackFormat.sampleRate
        self.startHostTime = HostClock.now
        self.audioRing = mode.recordsAudio ? PlayoutAudioRing() : nil

        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        writer = try AVAssetWriter(outputURL: url, fileType: mode.fileType)
        writer.shouldOptimizeForNetworkUse = true

        if mode.recordsAudio {
            audioFormatDescription = Self.makeFormatDescription(sampleRate: self.audioSampleRate, channels: self.audioChannels)
            addAudioInput()
        }
        if mode.recordsVideo, let size = initialVideoSize, size.width >= 16, size.height >= 16 {
            addVideoInput(size: cropper?.outputSize(forFrameSize: size) ?? size)
        }
        startWritingIfReady()
        if let failure {
            removeFile()
            throw failure
        }
        if audioRing != nil {
            let drain = DispatchSource.makeTimerSource(queue: queue)
            drain.schedule(deadline: .now() + .milliseconds(10), repeating: .milliseconds(10), leeway: .milliseconds(5))
            drain.setEventHandler { [weak self] in self?.drainAudio() }
            drain.resume()
            audioDrain = drain
        }
    }

    // MARK: Feeds (media threads)

    func appendVideoFrame(_ frame: RTCVideoFrame, hostTime: CFTimeInterval) {
        guard mode.recordsVideo else { return }

        let accepted = pendingVideoFrames.withLock { pending -> Bool in
            guard pending < Self.maxPendingVideoFrames else { return false }
            pending += 1
            return true
        }
        guard accepted else { return }

        // libwebrtc stamps received frames with their render time on rtc::TimeNanos, which is
        // mach_absolute_time on Apple platforms — the same clock as `hostTime`. Trust it only when
        // the two agree to within a couple of seconds, so a build with a different clock source
        // degrades to arrival time instead of producing a movie with a wild timeline.
        let frameTime = Self.frameTime(renderTimeNs: frame.timeStampNs, hostTime: hostTime)

        queue.async { [self] in
            defer { pendingVideoFrames.withLock { $0 -= 1 } }
            appendVideoFrameOnQueue(frame, frameTime: frameTime)
        }
    }

    func appendPlayoutAudio(
        _ bufferList: UnsafePointer<AudioBufferList>,
        frameCount: UInt32,
        timestamp: UnsafePointer<AudioTimeStamp>,
        sampleRate: Double,
        channels: Int
    ) {
        guard mode.recordsAudio, frameCount > 0, sampleRate > 0, channels > 0 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferList))
        guard let first = buffers.first, let source = first.mData else { return }

        // Interleaved int16 is what `WebRTCAudioDevice` declares to the HAL unit; a
        // non-interleaved layout would arrive as one buffer per channel and is not expected here.
        let bytesPerFrame = channels * MemoryLayout<Int16>.size
        let byteCount = min(Int(first.mDataByteSize), Int(frameCount) * bytesPerFrame)
        guard byteCount >= bytesPerFrame else { return }
        let frames = byteCount / bytesPerFrame

        // The copy has to happen here: the HAL reuses `bufferList` as soon as this returns. It
        // goes into a slot the ring allocated up front; a full ring drops the buffer, and the
        // timeline treats it as a hole.
        audioRing?.write(
            source,
            byteCount: frames * bytesPerFrame,
            frames: frames,
            playoutTime: HostClock.seconds(from: timestamp.pointee),
            sampleRate: sampleRate,
            channels: channels
        )
    }

    /// On the queue: the buffers the ring holds, in the order they played.
    private func drainAudio() {
        guard let audioRing else { return }
        for chunk in audioRing.drain() {
            appendAudioOnQueue(chunk.data, frames: chunk.frames, playoutTime: chunk.playoutTime, sampleRate: chunk.sampleRate, channels: chunk.channels)
        }
    }

    deinit {
        audioDrain?.cancel()
    }

    // MARK: Stop

    /// Finalizes the file. `completion` runs on a background queue; hop to the main actor for UI.
    func stop(completion: @escaping (Result<RecordingResult, Error>) -> Void) {
        queue.async { [self] in
            guard !isStopping else { return }
            // What the HAL handed over up to now goes in before the file is finished.
            drainAudio()
            audioDrain?.cancel()
            audioDrain = nil
            isStopping = true

            // `cancelWriting` is only legal while writing; a writer that never started or has
            // already failed just needs its file removed.
            if let failure {
                if writer.status == .writing {
                    writer.cancelWriting()
                }
                removeFile()
                completion(.failure(failure))
                return
            }

            guard isWriting, videoFrameCount > 0 || audioFrameCount > 0 else {
                if writer.status == .writing {
                    writer.cancelWriting()
                }
                removeFile()
                completion(.failure(RecordingError.nothingRecorded))
                return
            }

            // Audio was negotiated but never played (nothing on the target's HDMI audio, say):
            // an audio track with no samples confuses players, so it gets silence for the length
            // of the video instead. The input cannot be removed at this point.
            if let audioInput, audioFrameCount == 0, lastVideoPTS.isValid, lastVideoPTS.seconds > 0 {
                var timeline = AudioTimeline(nextSampleTime: 0, expectedNextPlayoutTime: 0)
                appendSilence(seconds: lastVideoPTS.seconds, into: &timeline, input: audioInput)
                audio = timeline
            }

            videoInput?.markAsFinished()
            audioInput?.markAsFinished()

            let duration = max(
                lastVideoPTS.isValid ? lastVideoPTS.seconds : 0,
                audio?.nextSampleTime ?? 0
            )
            let result = RecordingResult(
                url: url,
                mode: mode,
                duration: duration,
                videoFrameCount: videoFrameCount
            )

            writer.finishWriting { [self] in
                if writer.status == .completed {
                    completion(.success(result))
                } else {
                    removeFile()
                    completion(.failure(RecordingError.writerFailed(writer.error)))
                }
            }
        }
    }

    // MARK: Queue-confined internals

    private func addVideoInput(size: CGSize) {
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: Self.videoSettings(size: size, codec: codec))
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else {
            failure = RecordingError.writerFailed(writer.error)
            return
        }
        writer.add(input)
        videoInput = input
        pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: nil
        )
    }

    private func addAudioInput() {
        let input = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: Self.audioSettings(channels: audioChannels, sampleRate: audioSampleRate)
        )
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else {
            failure = RecordingError.writerFailed(writer.error)
            return
        }
        writer.add(input)
        audioInput = input
    }

    /// Both inputs the mode calls for exist: start the file with its clock at zero (= the press).
    private func startWritingIfReady() {
        guard !isWriting, failure == nil else { return }
        if mode.recordsVideo && videoInput == nil { return }
        if mode.recordsAudio && audioInput == nil { return }

        guard writer.startWriting() else {
            failure = RecordingError.writerFailed(writer.error)
            return
        }
        writer.startSession(atSourceTime: .zero)
        isWriting = true
    }

    private func appendVideoFrameOnQueue(_ frame: RTCVideoFrame, frameTime: CFTimeInterval) {
        guard !isStopping, failure == nil else { return }

        if videoInput == nil {
            let frameSize = CGSize(width: Int(frame.width), height: Int(frame.height))
            addVideoInput(size: cropper?.outputSize(forFrameSize: frameSize) ?? frameSize)
            startWritingIfReady()
        }
        guard isWriting, let videoInput, let pixelBufferAdaptor else { return }

        guard let pts = Self.videoPresentationTime(frameTime: frameTime, startHostTime: startHostTime, after: lastVideoPTS) else { return }

        guard videoInput.isReadyForMoreMediaData else { return }   // encoder behind: drop
        guard var pixelBuffer = VideoFrameConversion.pixelBuffer(for: frame) else { return }
        if let cropper {
            guard let cropped = cropper.crop(pixelBuffer) else { return }
            pixelBuffer = cropped
        }

        if pixelBufferAdaptor.append(pixelBuffer, withPresentationTime: pts) {
            lastVideoPTS = pts
            videoFrameCount += 1
        } else if writer.status == .failed {
            failure = RecordingError.writerFailed(writer.error)
        }
    }

    private func appendAudioOnQueue(
        _ data: Data,
        frames: Int,
        playoutTime: CFTimeInterval,
        sampleRate: Double,
        channels: Int
    ) {
        guard !isStopping, failure == nil, isWriting, let audioInput, let format = audioFormatDescription else { return }

        let playoutSeconds = playoutTime - startHostTime
        guard playoutSeconds >= 0 else { return }   // queued for the speakers before the press
        let sourceDuration = Double(frames) / sampleRate

        // Bring a foreign format (the output unit came back on a device with another rate after a
        // reconnect) to the track's format; the writer's own converter is set up by the first
        // buffer and is not relied on to follow a change.
        var pcm = data
        var frameCount = frames
        if sampleRate != audioSampleRate || channels != audioChannels {
            guard let converted = convertAudio(data, frames: frames, sampleRate: sampleRate, channels: channels) else { return }
            pcm = converted.data
            frameCount = converted.frames
        } else {
            audioConverter = nil
        }

        var timeline = audio ?? .anchored(at: playoutSeconds)

        // A buffer that plays well after the previous one ended means samples went missing (the
        // unit was stopped around a reconnect): fill the hole with silence so what follows stays
        // aligned with the video.
        if let gap = timeline.silence(before: playoutSeconds, threshold: Self.audioGapThreshold) {
            appendSilence(seconds: gap, into: &timeline, input: audioInput)
        }
        timeline.notePlayout(at: playoutSeconds, duration: sourceDuration)

        guard frameCount > 0 else {
            audio = timeline
            return
        }
        guard audioInput.isReadyForMoreMediaData else {
            // Dropped while the encoder was busy: leave a hole of its length rather than pulling
            // everything after it earlier than it played.
            timeline.advance(by: sourceDuration)
            audio = timeline
            return
        }
        guard let sampleBuffer = Self.makeSampleBuffer(
            pcm: pcm,
            frames: frameCount,
            channels: audioChannels,
            format: format,
            presentationTime: CMTime(seconds: timeline.nextSampleTime, preferredTimescale: CMTimeScale(audioSampleRate))
        ) else {
            audio = timeline
            return
        }

        if audioInput.append(sampleBuffer) {
            timeline.advance(by: Double(frameCount) / audioSampleRate)
            audioFrameCount += Int64(frameCount)
        } else if writer.status == .failed {
            failure = RecordingError.writerFailed(writer.error)
        }
        audio = timeline
    }

    /// Zeros from `timeline.nextSampleTime` for `seconds`, in one-second buffers.
    private func appendSilence(seconds: Double, into timeline: inout AudioTimeline, input: AVAssetWriterInput) {
        guard let format = audioFormatDescription else { return }
        var remaining = Int(seconds * audioSampleRate)
        let bytesPerFrame = audioChannels * MemoryLayout<Int16>.size
        let chunkFrames = Int(audioSampleRate)
        while remaining > 0, input.isReadyForMoreMediaData {
            let frames = min(remaining, chunkFrames)
            let silence = Data(count: frames * bytesPerFrame)
            guard let sampleBuffer = Self.makeSampleBuffer(
                pcm: silence,
                frames: frames,
                channels: audioChannels,
                format: format,
                presentationTime: CMTime(seconds: timeline.nextSampleTime, preferredTimescale: CMTimeScale(audioSampleRate))
            ), input.append(sampleBuffer) else { return }
            timeline.advance(by: Double(frames) / audioSampleRate)
            audioFrameCount += Int64(frames)
            remaining -= frames
        }
    }

    /// Resamples/remaps interleaved int16 PCM to the track's rate and channel count. One converter
    /// is kept across buffers so the resampler's internal state carries over (its priming latency
    /// is paid once, not per buffer).
    private func convertAudio(_ data: Data, frames: Int, sampleRate: Double, channels: Int) -> (data: Data, frames: Int)? {
        if audioConverter == nil
            || audioConverter?.inputFormat.sampleRate != sampleRate
            || audioConverter?.inputFormat.channelCount != AVAudioChannelCount(channels) {
            guard let source = AVAudioFormat(
                    commonFormat: .pcmFormatInt16,
                    sampleRate: sampleRate,
                    channels: AVAudioChannelCount(channels),
                    interleaved: true
                  ),
                  let target = AVAudioFormat(
                    commonFormat: .pcmFormatInt16,
                    sampleRate: audioSampleRate,
                    channels: AVAudioChannelCount(audioChannels),
                    interleaved: true
                  ),
                  let converter = AVAudioConverter(from: source, to: target) else { return nil }
            audioConverter = converter
        }
        guard let converter = audioConverter else { return nil }

        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: AVAudioFrameCount(frames)),
              let inputChannel = inputBuffer.int16ChannelData?[0] else { return nil }
        inputBuffer.frameLength = AVAudioFrameCount(frames)
        let inputBytes = frames * channels * MemoryLayout<Int16>.size
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            memcpy(inputChannel, base, min(bytes.count, inputBytes))
        }

        let capacity = AVAudioFrameCount(Double(frames) * audioSampleRate / sampleRate) + 64
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else { return nil }

        var handedOver = false
        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, inputStatus in
            if handedOver {
                inputStatus.pointee = .noDataNow
                return nil
            }
            handedOver = true
            inputStatus.pointee = .haveData
            return inputBuffer
        }
        guard status != .error, let outputChannel = outputBuffer.int16ChannelData?[0] else { return nil }

        let outputFrames = Int(outputBuffer.frameLength)
        let outputBytes = outputFrames * audioChannels * MemoryLayout<Int16>.size
        return (Data(bytes: outputChannel, count: outputBytes), outputFrames)
    }

    private func removeFile() {
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Timing and settings (pure; internal for tests)

    /// The time a frame goes in the movie at, on the host clock: libwebrtc's render time when it is
    /// within two seconds of `hostTime` (so on the same clock), else the arrival time.
    static func frameTime(renderTimeNs: Int64, hostTime: CFTimeInterval) -> CFTimeInterval {
        let renderTime = Double(renderTimeNs) / 1_000_000_000
        return abs(renderTime - hostTime) < 2.0 ? renderTime : hostTime
    }

    /// Where a frame at `frameTime` goes on the movie's clock, or nil to drop it: decoded before
    /// the press, or not after the last frame written (times must strictly increase per track).
    static func videoPresentationTime(frameTime: CFTimeInterval, startHostTime: CFTimeInterval, after last: CMTime) -> CMTime? {
        let seconds = frameTime - startHostTime
        guard seconds >= 0 else { return nil }
        let pts = CMTime(seconds: seconds, preferredTimescale: videoTimescale)
        if last.isValid, pts <= last { return nil }
        return pts
    }

    /// The audio track's format for what the device reports: one or two channels, and the rate
    /// itself when AAC takes it (8–96 kHz), else 48 kHz (and a resample).
    static func trackAudioFormat(channels: Int, sampleRate: Double) -> (channels: Int, sampleRate: Double) {
        (max(1, min(2, channels)), (8_000...96_000).contains(sampleRate) ? sampleRate : 48_000)
    }

    /// The video input's settings for frames of `size`.
    static func videoSettings(size: CGSize, codec: RecordingVideoCodec) -> [String: Any] {
        // Encoders want even dimensions.
        let width = max(16, Int(size.width) & ~1)
        let height = max(16, Int(size.height) & ~1)

        // Screen content at 30 fps: ~0.12 bits per pixel per frame for H.264 (1080p ≈ 7.5 Mbps,
        // 4K ≈ 30 Mbps), HEVC at roughly 60% of that.
        let bitsPerPixelPerFrame = codec == .h264 ? 0.12 : 0.075
        let bitrate = Int(Double(width * height) * 30 * bitsPerPixelPerFrame)
        let clampedBitrate = min(max(bitrate, 2_000_000), 40_000_000)

        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: clampedBitrate,
            AVVideoExpectedSourceFrameRateKey: 60,
            AVVideoMaxKeyFrameIntervalKey: 120,
        ]
        switch codec {
        case .h264:
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        case .hevc:
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main_AutoLevel as String
        }

        return [
            AVVideoCodecKey: codec.avCodecType,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            // A guest that changes resolution mid-recording is letterboxed into the original frame
            // rather than stretched; the input cannot be resized once writing has begun.
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: compression,
        ]
    }

    /// The audio input's settings: AAC at the track's rate and channel count.
    static func audioSettings(channels: Int, sampleRate: Double) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: channels == 1 ? 96_000 : 160_000,
        ]
    }

    // MARK: CoreMedia plumbing

    private static func makeFormatDescription(sampleRate: Double, channels: Int) -> CMAudioFormatDescription? {
        let bytesPerFrame = UInt32(channels * MemoryLayout<Int16>.size)
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var description: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &description
        )
        return status == noErr ? description : nil
    }

    private static func makeSampleBuffer(
        pcm: Data,
        frames: Int,
        channels: Int,
        format: CMAudioFormatDescription,
        presentationTime: CMTime
    ) -> CMSampleBuffer? {
        let byteCount = pcm.count
        var blockBuffer: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == kCMBlockBufferNoErr, let blockBuffer else { return nil }

        status = pcm.withUnsafeBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: blockBuffer,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard status == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: presentationTime.timescale),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )
        var sampleSize = channels * MemoryLayout<Int16>.size
        var sampleBuffer: CMSampleBuffer?
        status = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: format,
            sampleCount: CMItemCount(frames),
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        return status == noErr ? sampleBuffer : nil
    }
}

/// Playout PCM handed from the HAL's real-time thread to the recorder's queue.
///
/// The real-time thread must not allocate, wait on a queue or take a lock for long: a late
/// buffer is an audible dropout. The recorder used to copy each buffer into a new `Data` and
/// dispatch it to its queue there. Here every slot is allocated up front; `write` copies into a
/// free slot and takes the lock only to claim and publish it, and `drain`, on the recorder's
/// queue, copies the filled slots out. One writer (the HAL thread) and one reader (the queue).
final class PlayoutAudioRing: @unchecked Sendable {
    struct Chunk {
        let data: Data
        let frames: Int
        let playoutTime: CFTimeInterval
        let sampleRate: Double
        let channels: Int
    }

    private struct Slot {
        var byteCount = 0
        var frames = 0
        var playoutTime: CFTimeInterval = 0
        var sampleRate: Double = 0
        var channels = 0
    }

    private struct Indices {
        var read = 0
        var write = 0
        var filled = 0
        var dropped = 0
    }

    let slotCount: Int
    let slotCapacity: Int
    private let storage: UnsafeMutableRawPointer
    private let slots: UnsafeMutablePointer<Slot>
    private let indices = OSAllocatedUnfairLock(initialState: Indices())

    /// 32 slots of 32 KB: a HAL buffer is a few KB, and the queue empties the ring every 10 ms.
    init(slotCount: Int = 32, slotCapacity: Int = 32 * 1024) {
        self.slotCount = slotCount
        self.slotCapacity = slotCapacity
        storage = UnsafeMutableRawPointer.allocate(byteCount: slotCount * slotCapacity, alignment: 16)
        slots = UnsafeMutablePointer<Slot>.allocate(capacity: slotCount)
        slots.initialize(repeating: Slot(), count: slotCount)
    }

    deinit {
        slots.deinitialize(count: slotCount)
        slots.deallocate()
        storage.deallocate()
    }

    /// Buffers dropped because the ring was full or a buffer was larger than a slot.
    var droppedCount: Int { indices.withLock { $0.dropped } }

    /// The real-time thread. False, and nothing kept, when the ring is full or the buffer is
    /// larger than a slot.
    @discardableResult
    func write(
        _ source: UnsafeRawPointer,
        byteCount: Int,
        frames: Int,
        playoutTime: CFTimeInterval,
        sampleRate: Double,
        channels: Int
    ) -> Bool {
        let slotCount = slotCount
        let claimed = indices.withLock { state -> Int? in
            guard byteCount <= slotCapacity, state.filled < slotCount else {
                state.dropped += 1
                return nil
            }
            return state.write
        }
        guard let index = claimed else { return false }
        // The slot is not the reader's until it is published below.
        memcpy(storage + index * slotCapacity, source, byteCount)
        slots[index] = Slot(byteCount: byteCount, frames: frames, playoutTime: playoutTime, sampleRate: sampleRate, channels: channels)
        indices.withLock { state in
            state.write = (state.write + 1) % slotCount
            state.filled += 1
        }
        return true
    }

    /// The recorder's queue: every filled slot, oldest first, copied out and freed.
    func drain() -> [Chunk] {
        let (start, count) = indices.withLock { ($0.read, $0.filled) }
        guard count > 0 else { return [] }
        var chunks: [Chunk] = []
        chunks.reserveCapacity(count)
        for offset in 0..<count {
            let index = (start + offset) % slotCount
            let slot = slots[index]
            chunks.append(Chunk(
                data: Data(bytes: storage + index * slotCapacity, count: slot.byteCount),
                frames: slot.frames,
                playoutTime: slot.playoutTime,
                sampleRate: slot.sampleRate,
                channels: slot.channels
            ))
        }
        indices.withLock { state in
            state.read = (start + count) % slotCount
            state.filled -= count
        }
        return chunks
    }
}
