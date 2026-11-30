import Combine
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
#if canImport(WebRTC)
import WebRTC
#endif
@testable import Overlook

/// Buffers and files for the capture tests.
enum CaptureTestMedia {
    /// An NV12 (video range) frame whose top half has luma `top` and bottom half `bottom`, grey
    /// chroma: white over black by default, so a crop's half can be told from its brightness.
    static func twoToneNV12(width: Int, height: Int, top: UInt8 = 235, bottom: UInt8 = 16) -> CVPixelBuffer? {
        guard let buffer = SyntheticFrames.pixelBuffer(width: width, height: height) else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        for y in 0..<height {
            memset(luma + y * lumaStride, Int32(y < height / 2 ? top : bottom), width)
        }
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        for y in 0..<CVPixelBufferGetHeightOfPlane(buffer, 1) {
            memset(chroma + y * chromaStride, 128, 2 * CVPixelBufferGetWidthOfPlane(buffer, 1))
        }
        return buffer
    }

    /// The same two halves in 4:2:2 `2vuy` (Cb Y Cr Y), a layout the cropper hands to Core Image.
    static func twoTone422(width: Int, height: Int, top: UInt8 = 235, bottom: UInt8 = 16) -> CVPixelBuffer? {
        var created: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_422YpCbCr8, attributes as CFDictionary, &created) == kCVReturnSuccess,
              let buffer = created else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            let row = (base + y * stride).assumingMemoryBound(to: UInt8.self)
            let luma = y < height / 2 ? top : bottom
            for pair in 0..<(width / 2) {
                row[4 * pair] = 128
                row[4 * pair + 1] = luma
                row[4 * pair + 2] = 128
                row[4 * pair + 3] = luma
            }
        }
        return buffer
    }

    static func frame(_ pixelBuffer: CVPixelBuffer) -> RTCVideoFrame {
        RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pixelBuffer), rotation: ._0, timeStampNs: 0)
    }

    static func makeFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("OverlookTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A folder the test can't write into; `restore` makes it removable again.
    static func makeReadOnlyFolder() throws -> URL {
        let url = try makeFolder()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: url.path)
        return url
    }

    static func remove(_ folder: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: folder)
    }

    /// The PNG at `url`, checked to be one.
    static func png(at url: URL) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.png.identifier)
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    /// The image drawn into an RGBA bitmap: the mean of red, green and blue over every pixel, 0…255.
    static func meanBrightness(of image: CGImage) throws -> Double {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        #expect(drawn)
        var total = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            total += Int(pixels[index]) + Int(pixels[index + 1]) + Int(pixels[index + 2])
        }
        return Double(total) / Double(width * height * 3)
    }
}

// MARK: - Cropping frames

@Suite("Frame cropper")
struct FrameCropperTests {
    private func luma(_ buffer: CVPixelBuffer, _ x: Int, _ y: Int) -> UInt8? {
        SyntheticFrames.byte(in: buffer, plane: 0, x: x, y: y)
    }

    private func chroma(_ buffer: CVPixelBuffer, _ x: Int, _ y: Int) -> (cb: UInt8?, cr: UInt8?) {
        (SyntheticFrames.byte(in: buffer, plane: 1, x: 2 * x, y: y), SyntheticFrames.byte(in: buffer, plane: 1, x: 2 * x + 1, y: y))
    }

    private func size(_ buffer: CVPixelBuffer) -> CGSize {
        CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
    }

    @Test func theOutputIsTheRegionInPixels() {
        #expect(FrameCropper(region: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)).outputSize(forFrameSize: CGSize(width: 640, height: 480))
            == CGSize(width: 320, height: 240))
        #expect(FrameCropper(region: CGRect(x: 0, y: 0, width: 1, height: 1)).outputSize(forFrameSize: CGSize(width: 1921, height: 1081))
            == CGSize(width: 1920, height: 1080))
    }

    @Test func aRegionCoveringTheFrameReturnsTheFrameItself() throws {
        let source = try #require(SyntheticFrames.pixelBuffer(width: 64, height: 48))
        let whole = try #require(FrameCropper(region: CGRect(x: 0, y: 0, width: 1, height: 1)).crop(source))
        let larger = try #require(FrameCropper(region: CGRect(x: -0.5, y: -0.5, width: 2, height: 2)).crop(source))
        #expect(whole === source)
        #expect(larger === source, "a region larger than the frame is clamped to it")
    }

    @Test(arguments: [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange])
    func nv12IsCutPlaneByPlane(format: OSType) throws {
        let source = try #require(SyntheticFrames.pixelBuffer(width: 64, height: 48, format: format))
        // The right-hand middle: x 16…48, y 24…48.
        let cropped = try #require(FrameCropper(region: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.5)).crop(source))

        #expect(cropped !== source)
        #expect(CVPixelBufferGetPixelFormatType(cropped) == format)
        #expect(size(cropped) == CGSize(width: 32, height: 24))
        #expect(luma(cropped, 0, 0) == SyntheticFrames.luma(x: 16, y: 24))
        #expect(luma(cropped, 31, 23) == SyntheticFrames.luma(x: 47, y: 47))
        #expect(luma(cropped, 5, 9) == SyntheticFrames.luma(x: 21, y: 33))
        // Chroma is per 2 × 2 block: the region starts at block (8, 12).
        let first = chroma(cropped, 0, 0)
        #expect(first.cb == SyntheticFrames.chroma(x: 8, y: 12).cb)
        #expect(first.cr == SyntheticFrames.chroma(x: 8, y: 12).cr)
        let last = chroma(cropped, 15, 11)
        #expect(last.cb == SyntheticFrames.chroma(x: 23, y: 23).cb)
        #expect(last.cr == SyntheticFrames.chroma(x: 23, y: 23).cr)
    }

    @Test func bgraIsCutRowByRow() throws {
        let source = try #require(SyntheticFrames.pixelBuffer(width: 64, height: 48, format: kCVPixelFormatType_32BGRA))
        // The right half.
        let cropped = try #require(FrameCropper(region: CGRect(x: 0.5, y: 0, width: 0.5, height: 1)).crop(source))

        #expect(CVPixelBufferGetPixelFormatType(cropped) == kCVPixelFormatType_32BGRA)
        #expect(size(cropped) == CGSize(width: 32, height: 48))
        let expected = SyntheticFrames.bgra(x: 37, y: 7)
        #expect(SyntheticFrames.byte(in: cropped, plane: 0, x: 4 * 5, y: 7) == expected.b)
        #expect(SyntheticFrames.byte(in: cropped, plane: 0, x: 4 * 5 + 1, y: 7) == expected.g)
        #expect(SyntheticFrames.byte(in: cropped, plane: 0, x: 4 * 5 + 2, y: 7) == expected.r)
        #expect(SyntheticFrames.byte(in: cropped, plane: 0, x: 4 * 5 + 3, y: 7) == expected.a)
    }

    @Test func aTinyRegionInTheCornerGrowsToSixteenAndStaysInside() throws {
        let source = try #require(SyntheticFrames.pixelBuffer(width: 64, height: 48))
        let cropped = try #require(FrameCropper(region: CGRect(x: 0.99, y: 0.99, width: 0.01, height: 0.01)).crop(source))

        #expect(size(cropped) == CGSize(width: 16, height: 16))
        // Pushed back inside: its corner is at (48, 32).
        #expect(luma(cropped, 0, 0) == SyntheticFrames.luma(x: 48, y: 32))
        #expect(luma(cropped, 15, 15) == SyntheticFrames.luma(x: 63, y: 47))
    }

    @Test func aRegionPastTheEdgeIsClampedToTheFrame() throws {
        let source = try #require(SyntheticFrames.pixelBuffer(width: 64, height: 48))
        // Clamped to x 48…64, y 36…48, then grown to 16 tall inside the frame: y 32…48.
        let cropped = try #require(FrameCropper(region: CGRect(x: 0.75, y: 0.75, width: 0.5, height: 0.5)).crop(source))

        #expect(size(cropped) == CGSize(width: 16, height: 16))
        #expect(luma(cropped, 0, 0) == SyntheticFrames.luma(x: 48, y: 32))
    }

    @Test func anOddSizedFrameIsTrimmedToEvenEvenForTheWholeRegion() throws {
        let source = try #require(SyntheticFrames.pixelBuffer(width: 65, height: 49))
        let cropped = try #require(FrameCropper(region: CGRect(x: 0, y: 0, width: 1, height: 1)).crop(source))

        #expect(size(cropped) == CGSize(width: 64, height: 48))
        #expect(luma(cropped, 0, 0) == SyntheticFrames.luma(x: 0, y: 0))
        #expect(luma(cropped, 63, 47) == SyntheticFrames.luma(x: 63, y: 47))
    }

    @Test func aGuestResolutionChangeGetsBuffersOfTheNewSize() throws {
        let cropper = FrameCropper(region: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        let small = try #require(SyntheticFrames.pixelBuffer(width: 64, height: 48))
        let large = try #require(SyntheticFrames.pixelBuffer(width: 128, height: 96))

        let first = try #require(cropper.crop(small))
        let second = try #require(cropper.crop(large))
        let third = try #require(cropper.crop(small))

        #expect(size(first) == CGSize(width: 32, height: 24))
        #expect(size(second) == CGSize(width: 64, height: 48))
        #expect(size(third) == CGSize(width: 32, height: 24))
        #expect(luma(second, 0, 0) == SyntheticFrames.luma(x: 32, y: 24))
    }

    @Test func anotherLayoutGoesThroughCoreImageTheRightWayUp() throws {
        let source = try #require(CaptureTestMedia.twoTone422(width: 64, height: 48))

        // The top half is white and the bottom black; Core Image counts rows from the bottom.
        let top = try #require(FrameCropper(region: CGRect(x: 0, y: 0, width: 1, height: 0.5)).crop(source))
        let bottom = try #require(FrameCropper(region: CGRect(x: 0, y: 0.5, width: 1, height: 0.5)).crop(source))

        #expect(CVPixelBufferGetPixelFormatType(top) == kCVPixelFormatType_32BGRA)
        #expect(size(top) == CGSize(width: 64, height: 24))
        for channel in 0..<3 {
            #expect((SyntheticFrames.byte(in: top, plane: 0, x: 4 * 10 + channel, y: 5) ?? 0) > 200)
            #expect((SyntheticFrames.byte(in: bottom, plane: 0, x: 4 * 10 + channel, y: 5) ?? 255) < 50)
        }
    }
}

// MARK: - Frame conversion

@Suite("Video frame conversion")
struct VideoFrameConversionTests {
    @Test func aDecodedPixelBufferIsUsedAsIs() throws {
        let pixels = try #require(SyntheticFrames.pixelBuffer(width: 64, height: 48))
        let converted = try #require(VideoFrameConversion.pixelBuffer(for: CaptureTestMedia.frame(pixels)))
        #expect(converted === pixels)
    }

    @Test func i420PlanesAreCopiedIntoNV12() throws {
        let width = 16
        let height = 12
        let lumaPlane = (0..<(width * height)).map { UInt8($0 % 256) }
        let chromaCount = (width / 2) * (height / 2)
        let cbPlane = (0..<chromaCount).map { UInt8(100 + $0) }
        let crPlane = (0..<chromaCount).map { UInt8(200 - $0) }
        let i420 = lumaPlane.withUnsafeBufferPointer { y in
            cbPlane.withUnsafeBufferPointer { u in
                crPlane.withUnsafeBufferPointer { v in
                    RTCI420Buffer(width: Int32(width), height: Int32(height), dataY: y.baseAddress!, dataU: u.baseAddress!, dataV: v.baseAddress!)
                }
            }
        }

        let converted = try #require(VideoFrameConversion.pixelBuffer(for: RTCVideoFrame(buffer: i420, rotation: ._0, timeStampNs: 0)))

        #expect(CVPixelBufferGetPixelFormatType(converted) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        #expect(CVPixelBufferGetWidth(converted) == width)
        #expect(CVPixelBufferGetHeight(converted) == height)
        for (x, y) in [(0, 0), (15, 0), (3, 7), (15, 11)] {
            #expect(SyntheticFrames.byte(in: converted, plane: 0, x: x, y: y) == lumaPlane[y * width + x], "luma \(x),\(y)")
        }
        for (x, y) in [(0, 0), (7, 0), (2, 3), (7, 5)] {
            #expect(SyntheticFrames.byte(in: converted, plane: 1, x: 2 * x, y: y) == cbPlane[y * (width / 2) + x], "Cb \(x),\(y)")
            #expect(SyntheticFrames.byte(in: converted, plane: 1, x: 2 * x + 1, y: y) == crPlane[y * (width / 2) + x], "Cr \(x),\(y)")
        }
    }

    @Test func aPixelBufferThatNeedsCroppingIsCopied() throws {
        // libwebrtc's crop of a decoded frame: 32 × 24 from (16, 8), unscaled.
        let pixels = try #require(SyntheticFrames.pixelBuffer(width: 64, height: 48))
        let buffer = RTCCVPixelBuffer(
            pixelBuffer: pixels,
            adaptedWidth: 32,
            adaptedHeight: 24,
            cropWidth: 32,
            cropHeight: 24,
            cropX: 16,
            cropY: 8
        )
        #expect(buffer.requiresCropping())

        let converted = try #require(VideoFrameConversion.pixelBuffer(for: RTCVideoFrame(buffer: buffer, rotation: ._0, timeStampNs: 0)))

        #expect(converted !== pixels)
        #expect(CVPixelBufferGetWidth(converted) == 32)
        #expect(CVPixelBufferGetHeight(converted) == 24)
        #expect(SyntheticFrames.byte(in: converted, plane: 0, x: 0, y: 0) == SyntheticFrames.luma(x: 16, y: 8))
        #expect(SyntheticFrames.byte(in: converted, plane: 0, x: 31, y: 23) == SyntheticFrames.luma(x: 47, y: 31))
    }
}

// MARK: - Screenshot files

@Suite("Screenshot writer")
struct ScreenshotWriterTests {
    @Test func theWholeFrameIsAPNGOfItsSize() throws {
        let folder = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(folder) }
        let url = folder.appendingPathComponent("shot.png")
        let pixels = try #require(SyntheticFrames.pixelBuffer(width: 64, height: 48))

        try ScreenshotWriter.writePNG(frame: CaptureTestMedia.frame(pixels), region: nil, to: url)

        let image = try CaptureTestMedia.png(at: url)
        #expect(image.width == 64)
        #expect(image.height == 48)
    }

    @Test func aRegionKeepsOnlyThatPart() throws {
        let folder = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(folder) }
        let url = folder.appendingPathComponent("region.png")
        let pixels = try #require(SyntheticFrames.pixelBuffer(width: 64, height: 48))

        try ScreenshotWriter.writePNG(frame: CaptureTestMedia.frame(pixels), region: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), to: url)

        let image = try CaptureTestMedia.png(at: url)
        #expect(image.width == 32)
        #expect(image.height == 24)
    }

    @Test func aRegionIsTakenFromTheTopOfTheFrame() throws {
        let folder = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(folder) }
        let pixels = try #require(CaptureTestMedia.twoToneNV12(width: 64, height: 48))
        let top = folder.appendingPathComponent("top.png")
        let bottom = folder.appendingPathComponent("bottom.png")

        try ScreenshotWriter.writePNG(frame: CaptureTestMedia.frame(pixels), region: CGRect(x: 0, y: 0, width: 1, height: 0.5), to: top)
        try ScreenshotWriter.writePNG(frame: CaptureTestMedia.frame(pixels), region: CGRect(x: 0, y: 0.5, width: 1, height: 0.5), to: bottom)

        // White over black: the top half is the bright one.
        #expect(try CaptureTestMedia.meanBrightness(of: CaptureTestMedia.png(at: top)) > 200)
        #expect(try CaptureTestMedia.meanBrightness(of: CaptureTestMedia.png(at: bottom)) < 50)
    }

    @Test func missingFoldersAreMade() throws {
        let folder = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(folder) }
        let url = folder.appendingPathComponent("Overlook/Screens/shot.png")
        let pixels = try #require(SyntheticFrames.pixelBuffer(width: 64, height: 48))

        try ScreenshotWriter.writePNG(frame: CaptureTestMedia.frame(pixels), region: nil, to: url)

        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aFolderThatCantBeWrittenIsAWriteError() throws {
        let folder = try CaptureTestMedia.makeReadOnlyFolder()
        defer { CaptureTestMedia.remove(folder) }
        let url = folder.appendingPathComponent("shot.png")
        let pixels = try #require(SyntheticFrames.pixelBuffer(width: 64, height: 48))

        do {
            try ScreenshotWriter.writePNG(frame: CaptureTestMedia.frame(pixels), region: nil, to: url)
            Issue.record("A PNG was written into a read-only folder")
        } catch let error as ScreenshotWriter.WriteError {
            guard case .fileWriteFailed(let failed) = error else {
                Issue.record("Unexpected \(error)")
                return
            }
            #expect(failed == url)
            #expect(error.errorDescription == "Could not write shot.png.")
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aFolderThatCantBeMadeFails() throws {
        let folder = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(folder) }
        // A file stands where the folder would go.
        let blocker = folder.appendingPathComponent("Screens")
        #expect(FileManager.default.createFile(atPath: blocker.path, contents: Data()))
        let url = blocker.appendingPathComponent("shot.png")
        let pixels = try #require(SyntheticFrames.pixelBuffer(width: 64, height: 48))

        #expect(throws: (any Error).self) {
            try ScreenshotWriter.writePNG(frame: CaptureTestMedia.frame(pixels), region: nil, to: url)
        }
    }

    @Test func writeErrorsSayWhatWentWrong() {
        #expect(ScreenshotWriter.WriteError.unsupportedFrame.errorDescription == "The video frame is in a format that cannot be saved.")
        #expect(ScreenshotWriter.WriteError.imageCreationFailed.errorDescription == "The frame could not be converted to an image.")
        #expect(ScreenshotWriter.WriteError.fileWriteFailed(URL(fileURLWithPath: "/tmp/a b.png")).errorDescription == "Could not write a b.png.")
    }
}

// MARK: - Saving a screenshot from a window

@MainActor
@Suite("Screenshots")
struct ScreenshotTests {
    let scratch = ScratchDefaults()
    let webRTC: WebRTCManager
    let connection: SessionConnection
    let capture: CaptureManager

    init() {
        webRTC = WebRTCManager()
        let catalog = KVMDeviceManager(
            defaults: scratch.defaults,
            credentials: FakeCredentialStore(),
            trustStore: Fixtures.trustStore(scratch)
        )
        connection = SessionConnection(catalog: catalog)
        capture = CaptureManager(webRTCManager: webRTC, connection: connection, defaults: scratch.defaults)
    }

    /// Connected to "Rack 3", with a 64 × 48 frame decoded.
    private func showFrame(_ pixels: CVPixelBuffer? = SyntheticFrames.pixelBuffer(width: 64, height: 48)) throws {
        connection.connectedDevice = Fixtures.device(nickname: "Rack 3")
        webRTC.captureHub.handleVideoFrame(CaptureTestMedia.frame(try #require(pixels)), hostTime: HostClock.now)
    }

    @Test func withNoFrameThereIsNothingToSave() {
        capture.saveScreenshot()

        #expect(capture.notice?.title == "No video to capture")
        #expect(capture.notice?.isError == true)
        #expect(capture.screenshotFlashCount == 0)
    }

    @Test func theLatestFrameIsSavedUnderATimestampedName() async throws {
        let folder = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(folder) }
        capture.screenshotsFolder = folder
        try showFrame()

        capture.saveScreenshot()
        #expect(capture.screenshotFlashCount == 1)
        #expect(await waitUntil { capture.notice?.title == "Screenshot saved" })

        let url = try #require(capture.notice?.fileURL)
        #expect(url.deletingLastPathComponent().path == folder.path)
        #expect(url.lastPathComponent.hasPrefix("Overlook Rack 3 "))
        #expect(url.pathExtension == "png")
        #expect(capture.notice?.detail == url.lastPathComponent)
        #expect(capture.notice?.isError == false)
        let image = try CaptureTestMedia.png(at: url)
        #expect(image.width == 64)
        #expect(image.height == 48)
    }

    @Test func theCaptureRegionLimitsTheScreenshot() async throws {
        let folder = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(folder) }
        capture.screenshotsFolder = folder
        try showFrame()
        capture.setCaptureRegion(CGRect(x: 0, y: 0, width: 0.5, height: 0.5), videoSize: CGSize(width: 64, height: 48))

        capture.saveScreenshot()
        #expect(await waitUntil { capture.notice?.title == "Screenshot saved" })

        let image = try CaptureTestMedia.png(at: try #require(capture.notice?.fileURL))
        #expect(image.width == 32)
        #expect(image.height == 24)
    }

    @Test func twoScreenshotsInTheSameSecondKeepBothFiles() async throws {
        let folder = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(folder) }
        capture.screenshotsFolder = folder
        try showFrame()

        // The second is named before the first has been written.
        capture.saveScreenshot()
        capture.saveScreenshot()

        #expect(capture.screenshotFlashCount == 2)
        let written = await waitUntil {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).count == 2
        }
        #expect(written)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(Set(names).count == 2)
        #expect(names.allSatisfy { $0.hasPrefix("Overlook Rack 3 ") && $0.hasSuffix(".png") })
    }

    @Test func aFolderThatCantBeWrittenShowsWhy() async throws {
        let folder = try CaptureTestMedia.makeReadOnlyFolder()
        defer { CaptureTestMedia.remove(folder) }
        capture.screenshotsFolder = folder
        try showFrame()

        capture.saveScreenshot()
        #expect(await waitUntil { capture.notice?.title == "Screenshot failed" })

        #expect(capture.notice?.isError == true)
        #expect(capture.notice?.fileURL == nil)
        #expect(capture.notice?.detail?.hasPrefix("Could not write Overlook Rack 3 ") == true)
    }

    @Test func theTimestampIsTwentyFourHourWhateverTheLocale() throws {
        let folder = try CaptureTestMedia.makeFolder()
        defer { CaptureTestMedia.remove(folder) }
        var components = DateComponents()
        components.year = 2026
        components.month = 1
        components.day = 2
        components.hour = 21
        components.minute = 7
        components.second = 3
        let evening = try #require(Calendar(identifier: .gregorian).date(from: components))

        #expect(capture.makeFileURL(in: folder, extension: "png", date: evening).lastPathComponent
            == "Overlook 2026-01-02 at 21.07.03.png")
    }

    @Test func noticesAreToldApartEvenWithTheSameText() {
        // A notice's dismiss timer only clears the notice it was started for.
        let first = CaptureManager.Notice(title: "Screenshot saved", detail: nil, fileURL: nil, isError: false)
        let second = CaptureManager.Notice(title: "Screenshot saved", detail: nil, fileURL: nil, isError: false)
        #expect(first != second)
        #expect(first == first)
    }
}

// MARK: - The recording clock

@MainActor
@Suite("Recording clock")
struct RecordingClockTests {
    @Test func elapsedTimeIsMinutesAndSecondsThenHours() {
        #expect(RecordingClock.text(for: 0) == "0:00")
        #expect(RecordingClock.text(for: 7.9) == "0:07")
        #expect(RecordingClock.text(for: 59.99) == "0:59")
        #expect(RecordingClock.text(for: 61) == "1:01")
        #expect(RecordingClock.text(for: 754) == "12:34")
        #expect(RecordingClock.text(for: 3_599) == "59:59")
        #expect(RecordingClock.text(for: 3_600) == "1:00:00")
        #expect(RecordingClock.text(for: 3_725) == "1:02:05")
        #expect(RecordingClock.text(for: 36_000) == "10:00:00")
    }

    @Test func elapsedIsPublishedOncePerWholeSecond() {
        let clock = RecordingClock()
        var published = 0
        let watch = clock.objectWillChange.sink { published += 1 }
        defer { watch.cancel() }

        for half in 1...6 { clock.tick(Double(half) / 2) }  // 0.5 … 3.0 s

        #expect(published == 3)
        #expect(clock.elapsedText == "0:03")
    }

    @Test func aNewClockShowsZero() {
        let clock = RecordingClock()
        #expect(clock.elapsed == 0)
        #expect(clock.elapsedText == "0:00")
    }

    @Test func itCountsWhileStartedAndHoldsWhenStopped() async {
        let clock = RecordingClock()

        clock.start()
        #expect(clock.elapsed == 0)
        #expect(await waitUntil { clock.elapsed > 0 }, "the clock ticks every half second")

        clock.stop()
        let held = clock.elapsed
        try? await Task.sleep(for: .milliseconds(700))
        #expect(clock.elapsed == held)

        clock.start()
        #expect(clock.elapsed == 0)
        clock.stop()
    }
}
