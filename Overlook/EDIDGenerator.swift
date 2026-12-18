import Foundation

/// A video mode's timing under VESA CVT reduced blanking, version 1 (CVT-RB).
///
/// CVT-RB fixes the horizontal blanking and works the vertical blanking out from a minimum
/// blanking time, so the sizes Overlook asks for get timings any CVT-aware source can produce:
///
/// - Horizontal: blanking is always 160 pixels, as front porch 48, sync 32, back porch 80.
/// - Vertical: front porch 3 lines; sync width by aspect ratio (4:3 → 4, 16:9 → 5, 16:10 → 6,
///   5:4 and 15:9 → 7, any other aspect → 10, which CVT uses to mark a custom aspect ratio);
///   a back porch of at least 6 lines.
/// - Line period estimate, in µs: `((1_000_000 / refresh) − 460) / height`, where 460 µs is the
///   minimum vertical blanking time.
/// - Vertical blanking lines: `floor(460 / linePeriodEstimate) + 1`, but at least
///   `3 + sync + 6`. Worked exactly as `floor(460 · height · refresh / (1_000_000 − 460 · refresh)) + 1`
///   so no rounding error can move a boundary.
/// - Totals: `hTotal = width + 160`, `vTotal = height + vertical blanking`.
/// - Pixel clock: `refresh · hTotal · vTotal`, rounded *down* to a 0.25 MHz step.
/// - The actual refresh is then `clock / (hTotal · vTotal)`, a little under the requested rate
///   (59.93 Hz for 1920×1080 at 60).
/// - Sync polarity is +H −V.
///
/// Reference values (VESA DMT and the `cvt -r` tool agree): 1920×1080@60 → 138.50 MHz, 2080×1111;
/// 2560×1440@60 → 241.50 MHz, 2720×1481; 1920×1200@60 → 154.00 MHz, 2080×1235;
/// 2560×1600@60 → 268.50 MHz, 2720×1646; 3840×2160@60 → 533.25 MHz, 4000×2222.
struct CVTReducedBlanking: Equatable {
    static let hFrontPorch = 48
    static let hSync = 32
    static let hBackPorch = 80
    static let hBlank = hFrontPorch + hSync + hBackPorch
    static let vFrontPorch = 3
    static let minVBackPorch = 6
    /// The minimum vertical blanking time, in microseconds.
    static let minVBlankMicroseconds = 460
    /// The pixel clock step, in kHz.
    static let clockStepKHz = 250

    let width: Int
    let height: Int
    /// The refresh asked for, in Hz.
    let requestedRefreshHz: Int
    let vSync: Int
    let vBlank: Int
    /// The pixel clock, in kHz: always a whole number of 0.25 MHz steps.
    let pixelClockKHz: Int

    init(width: Int, height: Int, refreshHz: Int) {
        precondition(width > 0 && height > 0 && refreshHz > 0, "CVT-RB needs a positive size and refresh")
        self.width = width
        self.height = height
        requestedRefreshHz = refreshHz

        let sync = Self.vSyncWidth(width: width, height: height)
        let frameMicroseconds = 1_000_000
        let blankNumerator = Self.minVBlankMicroseconds * height * refreshHz
        let blankDenominator = frameMicroseconds - Self.minVBlankMicroseconds * refreshHz
        let estimatedBlank = blankNumerator / blankDenominator + 1
        vSync = sync
        vBlank = max(estimatedBlank, Self.vFrontPorch + sync + Self.minVBackPorch)

        let totalPixelsPerSecond = refreshHz * (width + Self.hBlank) * (height + vBlank)
        let stepHz = Self.clockStepKHz * 1000
        pixelClockKHz = totalPixelsPerSecond / stepHz * Self.clockStepKHz
    }

    /// The vertical sync width CVT gives an aspect ratio.
    static func vSyncWidth(width: Int, height: Int) -> Int {
        if height * 4 == width * 3 { return 4 }
        if height * 16 == width * 9 { return 5 }
        if height * 16 == width * 10 { return 6 }
        if height * 5 == width * 4 || height * 15 == width * 9 { return 7 }
        return 10
    }

    var hTotal: Int { width + Self.hBlank }
    var vTotal: Int { height + vBlank }
    var vBackPorch: Int { vBlank - Self.vFrontPorch - vSync }
    var pixelClockMHz: Double { Double(pixelClockKHz) / 1000 }
    /// The refresh this timing actually gives, in Hz.
    var refreshHz: Double { Double(pixelClockKHz) * 1000 / Double(hTotal * vTotal) }
    /// The line rate, in kHz.
    var hFrequencyKHz: Double { Double(pixelClockKHz) / Double(hTotal) }
}

/// Builds a 256-byte EDID (an EDID 1.3 base block plus one CTA-861 extension) for a monitor whose
/// preferred mode is exactly the size and refresh asked for, so the KVM's target renders that size.
///
/// Base block:
/// - The one `MonitorIdentity` every EDID Overlook sends carries (SAM, one product code, one
///   serial, the name "SAMSUNG"), whatever its size: the target sees the same Samsung monitor at
///   every resolution. Until 2026-12-17 the code was "OVL", the name "OVL WxH", and the product
///   code and serial followed the size; `FittedEDID` still recognises those.
/// - EDID 1.3, the version HDMI requires alongside its vendor-specific block (GL.iNet's own
///   presets are 1.3 too).
/// - Digital input (1.3 has no colour-depth or interface bits). Screen
///   size worked out at a nominal 96 DPI (a 0×0 size can upset software that works out a DPI from it).
/// - Features: RGB colour display, sRGB default colour space, first detailed timing preferred,
///   no GTF. sRGB chromaticity; gamma 2.2.
/// - Fallback modes no larger than the requested size, so a target that refuses the preferred
///   mode still has a picture: established 640×480, 800×600 and 1024×768 at 60 Hz, and standard
///   timings 1920×1200, 1920×1080, 1680×1050, 1600×900, 1440×900, 1280×1024, 1280×800 and
///   1280×720 at 60 Hz.
/// - Descriptors: the preferred mode (CVT-RB), range limits covering every listed mode, the name
///   "SAMSUNG", and a dummy descriptor.
///
/// CTA-861 extension (revision 3): underscan and basic audio flags; a video data block with the
/// CTA modes 1080p60, 720p60 and 640×480p60 where they fit; LPCM 2-channel audio at 32/44.1/48 kHz
/// and 16/20/24 bits; speaker allocation FL/FR; an HDMI vendor-specific block (OUI 00-0C-03,
/// physical address 1.0.0.0) so the target treats the sink as HDMI and sends audio; a video
/// capability block (RGB range selectable, IT and CE underscanned); and the preferred mode again.
///
/// Only the public structure of EDID 1.3 and CTA-861 is followed; no vendor's bytes are copied.
enum EDIDGenerator {
    enum Failure: Error, Equatable {
        /// Width or height is not a multiple of 16.
        case sizeNotMultipleOf16
        /// Width or height is outside 640×480 … 3840×2160.
        case sizeOutOfRange
        /// The refresh is not 60, 50 or 30 Hz.
        case unsupportedRefresh
        /// A detailed timing descriptor cannot hold this timing (the pixel clock tops out at 655.35 MHz).
        case timingNotEncodable
    }

    static let supportedRefreshRates = [60, 50, 30]
    static let minWidth = 640
    static let minHeight = 480
    static let maxWidth = 3840
    static let maxHeight = 2160
    /// The manufacturer code Overlook's EDIDs carried before they said SAM.
    static let legacyManufacturerID = "OVL"
    static let nominalDPI = 96

    /// A generated EDID.
    struct Output: Equatable {
        let timing: CVTReducedBlanking
        let bytes: [UInt8]

        /// The bytes as Overlook's EDID catalog and Custom field hold them: two-digit lowercase hex,
        /// separated by spaces, 16 bytes to a line. The device strips all whitespace before parsing.
        var hex: String { EDIDGenerator.hexString(bytes) }
    }

    /// The EDID for `width` × `height` at `refreshHz`.
    static func make(width: Int, height: Int, refreshHz: Int) throws -> Output {
        guard width % 16 == 0, height % 16 == 0 else { throw Failure.sizeNotMultipleOf16 }
        guard (minWidth...maxWidth).contains(width), (minHeight...maxHeight).contains(height) else {
            throw Failure.sizeOutOfRange
        }
        guard supportedRefreshRates.contains(refreshHz) else { throw Failure.unsupportedRefresh }

        let timing = CVTReducedBlanking(width: width, height: height, refreshHz: refreshHz)
        let imageSize = (width: millimetres(width), height: millimetres(height))
        let dtd = try detailedTiming(timing, imageWidthMM: imageSize.width, imageHeightMM: imageSize.height)
        let fallbacks = Fallback.all.filter { $0.width <= width && $0.height <= height }

        let base = baseBlock(timing: timing, dtd: dtd, fallbacks: fallbacks)
        let cta = ctaBlock(dtd: dtd, fallbacks: fallbacks)
        return Output(timing: timing, bytes: base + cta)
    }

    /// Two-digit lowercase hex, space-separated, 16 bytes to a line.
    static func hexString(_ bytes: [UInt8]) -> String {
        stride(from: 0, to: bytes.count, by: 16).map { start in
            bytes[start..<min(start + 16, bytes.count)].map { String(format: "%02x", $0) }.joined(separator: " ")
        }.joined(separator: "\n")
    }

    // MARK: - Fallback modes

    /// A mode listed besides the preferred one, with the worst-case rates of its VESA DMT
    /// timings (some sizes have both a normal and a reduced-blanking DMT timing), so the range
    /// limits descriptor covers whichever one the target picks.
    struct Fallback {
        enum Slot {
            /// Established timing: byte offset in the base block and bit.
            case established(byte: Int, bit: Int)
            /// Standard timing with its aspect-ratio code (0 = 16:10, 1 = 4:3, 2 = 5:4, 3 = 16:9).
            case standard(aspect: UInt8)
        }

        let width: Int
        let height: Int
        let slot: Slot
        /// The CTA-861 video identification code for this mode, when it has one.
        let vic: UInt8?
        /// Refresh in Hz, line rate in kHz, and pixel clock in MHz, over the mode's DMT timings.
        let refreshHz: ClosedRange<Double>
        let hFrequencyKHz: ClosedRange<Double>
        let maxPixelClockMHz: Double

        static let all: [Fallback] = [
            Fallback(width: 640, height: 480, slot: .established(byte: 35, bit: 5), vic: 1,
                     refreshHz: 59.94...59.94, hFrequencyKHz: 31.469...31.469, maxPixelClockMHz: 25.175),
            Fallback(width: 800, height: 600, slot: .established(byte: 35, bit: 0), vic: nil,
                     refreshHz: 60.317...60.317, hFrequencyKHz: 37.879...37.879, maxPixelClockMHz: 40),
            Fallback(width: 1024, height: 768, slot: .established(byte: 36, bit: 3), vic: nil,
                     refreshHz: 60.004...60.004, hFrequencyKHz: 48.363...48.363, maxPixelClockMHz: 65),
            Fallback(width: 1920, height: 1200, slot: .standard(aspect: 0), vic: nil,
                     refreshHz: 59.885...59.95, hFrequencyKHz: 74.038...74.556, maxPixelClockMHz: 193.25),
            Fallback(width: 1920, height: 1080, slot: .standard(aspect: 3), vic: 16,
                     refreshHz: 60...60, hFrequencyKHz: 67.5...67.5, maxPixelClockMHz: 148.5),
            Fallback(width: 1680, height: 1050, slot: .standard(aspect: 0), vic: nil,
                     refreshHz: 59.883...59.954, hFrequencyKHz: 64.674...65.29, maxPixelClockMHz: 146.25),
            Fallback(width: 1600, height: 900, slot: .standard(aspect: 3), vic: nil,
                     refreshHz: 60...60, hFrequencyKHz: 60...60, maxPixelClockMHz: 108),
            Fallback(width: 1440, height: 900, slot: .standard(aspect: 0), vic: nil,
                     refreshHz: 59.887...59.901, hFrequencyKHz: 55.469...55.935, maxPixelClockMHz: 106.5),
            Fallback(width: 1280, height: 1024, slot: .standard(aspect: 2), vic: nil,
                     refreshHz: 60.02...60.02, hFrequencyKHz: 63.981...63.981, maxPixelClockMHz: 108),
            Fallback(width: 1280, height: 800, slot: .standard(aspect: 0), vic: nil,
                     refreshHz: 59.81...59.91, hFrequencyKHz: 49.306...49.702, maxPixelClockMHz: 83.5),
            Fallback(width: 1280, height: 720, slot: .standard(aspect: 3), vic: 4,
                     refreshHz: 60...60, hFrequencyKHz: 45...45, maxPixelClockMHz: 74.25),
        ]
    }

    // MARK: - Base block

    private static func baseBlock(timing: CVTReducedBlanking, dtd: [UInt8], fallbacks: [Fallback]) -> [UInt8] {
        var block: [UInt8] = [0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00]

        block += MonitorIdentity.vendorAndProductBytes
        block += [0x01, 0x03] // EDID 1.3
        block += [0x80] // digital input
        block += [UInt8(centimetres(timing.width)), UInt8(centimetres(timing.height))]
        block += [120] // gamma 2.2, stored as (gamma × 100) − 100
        block += [0x0e] // RGB colour display; sRGB default; first detailed timing preferred; no GTF
        block += chromaticity()

        var established: [UInt8] = [0, 0, 0]
        var standard: [UInt8] = []
        for mode in fallbacks {
            switch mode.slot {
            case let .established(byte, bit):
                established[byte - 35] |= 1 << bit
            case let .standard(aspect):
                // (width / 8) − 31, then aspect in bits 7–6 and (refresh − 60) in bits 5–0.
                standard += [UInt8(mode.width / 8 - 31), aspect << 6]
            }
        }
        block += established
        while standard.count < 16 { standard += [0x01, 0x01] } // unused slot
        block += standard

        block += dtd
        block += rangeLimits(timing: timing, fallbacks: fallbacks)
        block += textDescriptor(tag: 0xfc, text: MonitorIdentity.name)
        block += [0x00, 0x00, 0x00, 0x10] + [UInt8](repeating: 0, count: 14) // dummy descriptor
        block += [1] // one extension block
        block.append(checksum(block))
        return block
    }

    /// sRGB primaries and D65 white as 10-bit binary fractions: two low bits of each packed into
    /// bytes 25–26, then the high eight bits of red x, red y, green x, green y, blue x, blue y,
    /// white x, white y.
    private static func chromaticity() -> [UInt8] {
        let coordinates = [0.640, 0.330, 0.300, 0.600, 0.150, 0.060, 0.3127, 0.3290]
        let tenBit = coordinates.map { Int(($0 * 1024).rounded()) }
        let low = tenBit.map { UInt8($0 & 0x03) }
        let redGreen = low[0] << 6 | low[1] << 4 | low[2] << 2 | low[3]
        let blueWhite = low[4] << 6 | low[5] << 4 | low[6] << 2 | low[7]
        return [redGreen, blueWhite] + tenBit.map { UInt8($0 >> 2) }
    }

    /// A Display Range Limits descriptor (tag 0xFD) wide enough for the preferred mode and every
    /// fallback. Byte 10 is 0x00: no secondary GTF curve (1.3 has no "range limits only" flag;
    /// GTF stays off through the feature byte).
    private static func rangeLimits(timing: CVTReducedBlanking, fallbacks: [Fallback]) -> [UInt8] {
        let refresh = timing.refreshHz
        let hFrequency = timing.hFrequencyKHz
        let minRefresh = fallbacks.map(\.refreshHz.lowerBound).reduce(refresh, min)
        let maxRefresh = fallbacks.map(\.refreshHz.upperBound).reduce(refresh, max)
        let minH = fallbacks.map(\.hFrequencyKHz.lowerBound).reduce(hFrequency, min)
        let maxH = fallbacks.map(\.hFrequencyKHz.upperBound).reduce(hFrequency, max)
        let maxClock = fallbacks.map(\.maxPixelClockMHz).reduce(timing.pixelClockMHz, max)
        return [0x00, 0x00, 0x00, 0xfd, 0x00,
                UInt8(minRefresh.rounded(.down)), UInt8(maxRefresh.rounded(.up)),
                UInt8(minH.rounded(.down)), UInt8(maxH.rounded(.up)),
                UInt8((maxClock / 10).rounded(.up)), // in 10 MHz units
                0x00, 0x0a, 0x20, 0x20, 0x20, 0x20, 0x20, 0x20]
    }

    /// A three-letter PNP ID packed as EDID bytes 8–9 hold it (big-endian, five bits a letter).
    static func pnpCode(_ id: String) -> UInt16 {
        let letters = id.unicodeScalars.map { UInt16($0.value - 64) }
        return letters[0] << 10 | letters[1] << 5 | letters[2]
    }

    /// A text descriptor: up to 13 ASCII characters, ended by a line feed and padded with
    /// spaces when shorter.
    static func textDescriptor(tag: UInt8, text: String) -> [UInt8] {
        var body = Array(text.utf8.prefix(13))
        if body.count < 13 {
            body.append(0x0a)
            body += [UInt8](repeating: 0x20, count: 13 - body.count)
        }
        return [0x00, 0x00, 0x00, tag, 0x00] + body
    }

    // MARK: - Detailed timing descriptor

    /// An 18-byte detailed timing descriptor for `timing`: non-interlaced, digital separate
    /// sync, +H −V.
    static func detailedTiming(_ timing: CVTReducedBlanking, imageWidthMM: Int, imageHeightMM: Int) throws -> [UInt8] {
        let clock = timing.pixelClockKHz / 10 // 10 kHz units
        let hBlank = CVTReducedBlanking.hBlank
        let hFront = CVTReducedBlanking.hFrontPorch
        let hSync = CVTReducedBlanking.hSync
        let vFront = CVTReducedBlanking.vFrontPorch
        guard timing.pixelClockKHz % 10 == 0, (1...0xffff).contains(clock),
              timing.width <= 0xfff, timing.height <= 0xfff, timing.vBlank <= 0xfff,
              timing.vSync <= 0x3f, vFront <= 0x3f,
              imageWidthMM <= 0xfff, imageHeightMM <= 0xfff
        else { throw Failure.timingNotEncodable }

        let width = timing.width
        let height = timing.height
        let vBlank = timing.vBlank
        let vSync = timing.vSync
        return [
            UInt8(clock & 0xff), UInt8(clock >> 8),
            UInt8(width & 0xff), UInt8(hBlank & 0xff), UInt8((width >> 8) << 4 | hBlank >> 8),
            UInt8(height & 0xff), UInt8(vBlank & 0xff), UInt8((height >> 8) << 4 | vBlank >> 8),
            UInt8(hFront & 0xff), UInt8(hSync & 0xff),
            UInt8((vFront & 0x0f) << 4 | vSync & 0x0f),
            UInt8((hFront >> 8) << 6 | (hSync >> 8) << 4 | (vFront >> 4) << 2 | vSync >> 4),
            UInt8(imageWidthMM & 0xff), UInt8(imageHeightMM & 0xff),
            UInt8((imageWidthMM >> 8) << 4 | imageHeightMM >> 8),
            0, 0, // no border
            0x1a, // digital separate sync, V sync negative, H sync positive
        ]
    }

    // MARK: - CTA-861 extension

    private static func ctaBlock(dtd: [UInt8], fallbacks: [Fallback]) -> [UInt8] {
        let vics = fallbacks.compactMap(\.vic).sorted(by: >)
        var dataBlocks: [UInt8] = [0x40 | UInt8(vics.count)] + vics // video data block
        dataBlocks += [0x23, 0x09, 0x07, 0x07] // audio: LPCM, 2 channels; 32/44.1/48 kHz; 16/20/24-bit
        dataBlocks += [0x83, 0x01, 0x00, 0x00] // speaker allocation: FL/FR
        dataBlocks += [0x65, 0x03, 0x0c, 0x00, 0x10, 0x00] // HDMI VSDB: OUI 00-0C-03, address 1.0.0.0
        dataBlocks += [0xe2, 0x00, 0x4a] // video capability: RGB range selectable; IT, CE underscanned

        // Revision 3; data blocks end at byte 4 + their length; underscan, basic audio, one native DTD.
        var block: [UInt8] = [0x02, 0x03, UInt8(4 + dataBlocks.count), 0xc1]
        block += dataBlocks
        block += dtd
        block += [UInt8](repeating: 0, count: 127 - block.count)
        block.append(checksum(block))
        return block
    }

    // MARK: - Helpers

    static func checksum(_ bytes: [UInt8]) -> UInt8 {
        0 &- bytes.reduce(UInt8(0), &+)
    }

    /// `pixels` at the nominal DPI, in millimetres, rounded half up in whole numbers (a
    /// floating-point 444.5 could land either side).
    private static func millimetres(_ pixels: Int) -> Int {
        (pixels * 254 + 5 * nominalDPI) / (10 * nominalDPI)
    }

    /// `pixels` at the nominal DPI, in centimetres, rounded half up.
    private static func centimetres(_ pixels: Int) -> Int {
        (pixels * 254 + 50 * nominalDPI) / (100 * nominalDPI)
    }
}

/// One of Overlook's own EDIDs, as read back from the device, and the size and refresh of its
/// preferred timing. Nil for any other EDID (a catalog preset, a pasted one, a real monitor's).
///
/// Every EDID Overlook sends carries `MonitorIdentity`, the catalog presets included, so an EDID
/// is a fitted one when it carries that identity and is not one of the presets. One made before
/// 2026-12-17 says OVL, which no real vendor uses, and is taken on that alone.
struct FittedEDID: Equatable {
    let width: Int
    let height: Int
    /// The nominal rate (60, 50 or 30), from the timing's exact one (59.905 Hz reads as 60).
    let refreshHz: Int

    init(width: Int, height: Int, refreshHz: Int) {
        self.width = width
        self.height = height
        self.refreshHz = refreshHz
    }

    /// Reads hex in the catalog's form (any whitespace between bytes).
    init?(hex: String) {
        let tokens = hex.split(whereSeparator: { $0.isWhitespace })
        let bytes = tokens.compactMap { $0.count == 2 ? UInt8($0, radix: 16) : nil }
        guard bytes.count == tokens.count, bytes.count == 128 || bytes.count == 256 else { return nil }
        self.init(bytes: bytes)
    }

    init?(bytes: [UInt8]) {
        guard bytes.count >= 128,
              bytes.prefix(8).elementsEqual([0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00]) else { return nil }
        let isLegacy = UInt16(bytes[8]) << 8 | UInt16(bytes[9]) == EDIDGenerator.pnpCode(EDIDGenerator.legacyManufacturerID)
        guard isLegacy || (MonitorIdentity.isCarried(by: bytes) && !EDIDCatalog.isPreset(bytes)) else { return nil }

        let dtd = Array(bytes[54..<72])
        let clockKHz = (Int(dtd[0]) | Int(dtd[1]) << 8) * 10
        let width = Int(dtd[2]) | Int(dtd[4] & 0xf0) << 4
        let hBlank = Int(dtd[3]) | Int(dtd[4] & 0x0f) << 8
        let height = Int(dtd[5]) | Int(dtd[7] & 0xf0) << 4
        let vBlank = Int(dtd[6]) | Int(dtd[7] & 0x0f) << 8
        let total = (width + hBlank) * (height + vBlank)
        guard clockKHz > 0, width > 0, height > 0, total > 0 else { return nil }
        let exact = Double(clockKHz) * 1000 / Double(total)
        guard let nominal = EDIDGenerator.supportedRefreshRates.first(where: { abs(Double($0) - exact) < 1 }) else {
            return nil
        }
        self.init(width: width, height: height, refreshHz: nominal)
    }

    /// Whether `fit` is this size and refresh.
    func matches(_ fit: FitThisMac.Fit) -> Bool {
        fit.width == width && fit.height == height && fit.refreshHz == refreshHz
    }

    /// "1728×1072 · 60 Hz", as the picker shows it.
    var detail: String { FitThisMac.detail(width: width, height: height, refreshHz: refreshHz) }
}

extension FitThisMac {
    /// "1728×1072 · 60 Hz".
    static func detail(width: Int, height: Int, refreshHz: Int) -> String {
        "\(width)×\(height) · \(refreshHz) Hz"
    }
}

extension FitThisMac.Fit {
    var detail: String { FitThisMac.detail(width: width, height: height, refreshHz: refreshHz) }
}

/// The preferred mode any EDID asks the target for: its first detailed timing descriptor (bytes
/// 54–71), decoded for the connection log, so what a preset or Fit this Mac entry really asks of
/// the KVM's HDMI input can be read next to what the KVM then reports.
struct EDIDPreferredTiming: Equatable {
    let width: Int
    let height: Int
    let hBlank: Int
    let vBlank: Int
    let pixelClockKHz: Int
    let interlaced: Bool

    var hTotal: Int { width + hBlank }
    var vTotal: Int { height + vBlank }
    var refreshHz: Double { Double(pixelClockKHz) * 1000 / Double(hTotal * vTotal) }
    var lineRateKHz: Double { Double(pixelClockKHz) / Double(hTotal) }

    /// Reads hex in the catalog's form (any whitespace between bytes).
    init?(hex: String) {
        let tokens = hex.split(whereSeparator: { $0.isWhitespace })
        let bytes = tokens.compactMap { $0.count == 2 ? UInt8($0, radix: 16) : nil }
        guard bytes.count == tokens.count else { return nil }
        self.init(bytes: bytes)
    }

    init?(bytes: [UInt8]) {
        guard bytes.count >= 128,
              bytes.prefix(8).elementsEqual([0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00]) else { return nil }
        let d = Array(bytes[54..<72])
        let clock = Int(d[0]) | Int(d[1]) << 8
        guard clock > 0 else { return nil }
        pixelClockKHz = clock * 10
        width = Int(d[2]) | Int(d[4] >> 4) << 8
        hBlank = Int(d[3]) | Int(d[4] & 0x0f) << 8
        height = Int(d[5]) | Int(d[7] >> 4) << 8
        vBlank = Int(d[6]) | Int(d[7] & 0x0f) << 8
        interlaced = d[17] & 0x80 != 0
        guard width > 0, height > 0 else { return nil }
    }

    /// `2560x1584 @ 59.977 Hz, 265.75 MHz pixel clock, 97.7 kHz line rate (total 2720x1629)`.
    var summary: String {
        let hz = String(format: "%.3f", refreshHz)
        let mhz = String(format: "%.2f", Double(pixelClockKHz) / 1000)
        let khz = String(format: "%.1f", lineRateKHz)
        return "\(width)x\(height)\(interlaced ? "i" : "") @ \(hz) Hz, \(mhz) MHz pixel clock, \(khz) kHz line rate (total \(hTotal)x\(vTotal))"
    }
}

/// The one monitor the KVM's HDMI input shows the target, whichever EDID is applied: Overlook's
/// generated ones and every catalog preset. Each EDID keeps its own timings; only who made the
/// monitor, which model and unit it is, and its name change. One identity means the target sees
/// a single Samsung monitor change resolution, rather than a new monitor for each EDID.
///
/// The target files per-monitor settings (scaling, colour profile, arrangement) under this
/// identity, so they now carry across resolutions instead of being kept per resolution.
enum MonitorIdentity {
    /// Samsung's PNP ID.
    static let manufacturerID = "SAM"
    static let productCode: UInt16 = 0x7262
    static let serialNumber: UInt32 = 0x3053_4E48
    /// The serial-number text descriptor (0xff), where an EDID has one.
    static let serialText = "HNTX500123"
    /// The monitor name descriptor (0xfc): what the target calls the display and its HDMI audio.
    static let name = "SAMSUNG"
    static let manufactureWeek = 48
    static let manufactureYear = 2026

    /// Bytes 8–17 of a base block: manufacturer, product code, serial, week and year.
    static var vendorAndProductBytes: [UInt8] {
        let manufacturer = EDIDGenerator.pnpCode(manufacturerID)
        return [UInt8(manufacturer >> 8), UInt8(manufacturer & 0xff),
                UInt8(productCode & 0xff), UInt8(productCode >> 8)]
            + [0, 8, 16, 24].map { UInt8((serialNumber >> $0) & 0xff) }
            + [UInt8(manufactureWeek), UInt8(manufactureYear - 1990)]
    }

    /// Whether `bytes` (an EDID) says this manufacturer, product code and serial.
    static func isCarried(by bytes: [UInt8]) -> Bool {
        bytes.count >= 128 && Array(bytes[8..<16]) == Array(vendorAndProductBytes[0..<8])
    }

    /// `bytes` with this identity in place of its own: bytes 8–17, the name descriptor (one is
    /// added in place of a vendor-text, empty or dummy descriptor when there is none), and any
    /// serial-number text. Timings, range limits and extension blocks are left as they are, and
    /// the base block's checksum is worked out again. Anything not an EDID comes back unchanged.
    static func applied(to bytes: [UInt8]) -> [UInt8] {
        guard bytes.count >= 128,
              bytes.prefix(8).elementsEqual([0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00]) else { return bytes }
        var out = bytes
        out.replaceSubrange(8..<18, with: vendorAndProductBytes)

        let descriptors = stride(from: 54, to: 126, by: 18).filter { out[$0] == 0 && out[$0 + 1] == 0 }
        let tag = { (offset: Int) in out[offset + 3] }
        let nameSlot = descriptors.first { tag($0) == 0xfc }
            ?? descriptors.first { tag($0) == 0xfe }
            ?? descriptors.first { tag($0) == 0x10 }
        if let nameSlot {
            out.replaceSubrange(nameSlot..<nameSlot + 18, with: EDIDGenerator.textDescriptor(tag: 0xfc, text: name))
        }
        for offset in descriptors where offset != nameSlot {
            switch tag(offset) {
            case 0xfc, 0xfe:
                // A second name or a vendor's own text (a panel part number): left blank.
                out.replaceSubrange(offset..<offset + 18, with: [0, 0, 0, 0x10] + [UInt8](repeating: 0, count: 14))
            case 0xff:
                out.replaceSubrange(offset..<offset + 18, with: EDIDGenerator.textDescriptor(tag: 0xff, text: serialText))
            default:
                break
            }
        }
        out[127] = EDIDGenerator.checksum(Array(out[0..<127]))
        return out
    }

    /// `hex` (any whitespace between bytes) with this identity applied, in `EDIDGenerator.hexString`
    /// form; unchanged when it is not whole hex bytes of an EDID.
    static func applied(toHex hex: String) -> String {
        let tokens = hex.split(whereSeparator: { $0.isWhitespace })
        let bytes = tokens.compactMap { $0.count == 2 ? UInt8($0, radix: 16) : nil }
        guard bytes.count == tokens.count, bytes.count >= 128 else { return hex }
        return EDIDGenerator.hexString(applied(to: bytes))
    }
}
