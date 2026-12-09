import Foundation
import Testing
@testable import Overlook

/// A CVT-RB timing written out from published references (VESA DMT's reduced-blanking entries
/// and the `cvt -r` tool), so the formula is checked against numbers it did not produce.
struct CVTReference: Sendable, CustomTestStringConvertible {
    let width: Int
    let height: Int
    let refreshHz: Int
    let pixelClockKHz: Int
    let hTotal: Int
    let vTotal: Int
    let vSync: Int

    var testDescription: String { "\(width)x\(height)@\(refreshHz)" }

    static let all: [CVTReference] = [
        CVTReference(width: 1920, height: 1080, refreshHz: 60, pixelClockKHz: 138_500, hTotal: 2080, vTotal: 1111, vSync: 5),
        CVTReference(width: 2560, height: 1440, refreshHz: 60, pixelClockKHz: 241_500, hTotal: 2720, vTotal: 1481, vSync: 5),
        CVTReference(width: 1920, height: 1200, refreshHz: 60, pixelClockKHz: 154_000, hTotal: 2080, vTotal: 1235, vSync: 6),
        CVTReference(width: 2560, height: 1600, refreshHz: 60, pixelClockKHz: 268_500, hTotal: 2720, vTotal: 1646, vSync: 6),
        CVTReference(width: 3840, height: 2160, refreshHz: 60, pixelClockKHz: 533_250, hTotal: 4000, vTotal: 2222, vSync: 5),
        CVTReference(width: 1280, height: 720, refreshHz: 60, pixelClockKHz: 64_000, hTotal: 1440, vTotal: 741, vSync: 5),
    ]
}

/// The four EDIDs Michael applies by hand, as an independent Python implementation of the same
/// layout produced them (and as `edid-decode` checked them). The Swift generator must give the
/// same bytes, in the same text form, so the files he pastes are what Overlook would generate.
struct GoldenEDID: Sendable, CustomTestStringConvertible {
    let width: Int
    let height: Int
    let refreshHz: Int
    let hex: String

    var testDescription: String { "\(width)x\(height)@\(refreshHz)" }
}

private let goldenEDIDs: [GoldenEDID] = [
    GoldenEDID(width: 1728, height: 1072, refreshHz: 60, hex: """
    00 ff ff ff ff ff ff 00 3e cc 43 6c 3c 30 04 6c
    30 24 01 03 80 2e 1c 78 0e ee 91 a3 54 4c 99 26
    0f 50 54 21 08 00 b3 00 a9 c0 95 00 81 80 81 00
    81 c0 01 01 01 01 bb 30 c0 a0 60 30 1f 40 30 20
    3a 00 c9 1c 11 00 00 1a 00 00 00 fd 00 3b 3d 1f
    43 0f 00 0a 20 20 20 20 20 20 00 00 00 fc 00 4f
    56 4c 20 31 37 32 38 78 31 30 37 32 00 00 00 10
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 01 3e
    02 03 18 c1 42 04 01 23 09 07 07 83 01 00 00 65
    03 0c 00 10 00 e2 00 4a bb 30 c0 a0 60 30 1f 40
    30 20 3a 00 c9 1c 11 00 00 1a 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 99
    """),
    GoldenEDID(width: 2704, height: 1680, refreshHz: 60, hex: """
    00 ff ff ff ff ff ff 00 3e cc 69 a9 3c 90 06 a9
    30 24 01 03 80 48 2c 78 0e ee 91 a3 54 4c 99 26
    0f 50 54 21 08 00 d1 00 d1 c0 b3 00 a9 c0 95 00
    81 80 81 00 81 c0 eb 73 90 a0 a0 90 30 60 30 20
    3a 00 cb bd 21 00 00 1a 00 00 00 fd 00 3b 3d 1f
    68 1e 00 0a 20 20 20 20 20 20 00 00 00 fc 00 4f
    56 4c 20 32 37 30 34 78 31 36 38 30 00 00 00 10
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 01 b9
    02 03 19 c1 43 10 04 01 23 09 07 07 83 01 00 00
    65 03 0c 00 10 00 e2 00 4a eb 73 90 a0 a0 90 30
    60 30 20 3a 00 cb bd 21 00 00 1a 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 c0
    """),
    GoldenEDID(width: 3456, height: 2160, refreshHz: 30, hex: """
    00 ff ff ff ff ff ff 00 3e cc 87 d8 1e 70 08 d8
    30 24 01 03 80 5b 39 78 0e ee 91 a3 54 4c 99 26
    0f 50 54 21 08 00 d1 00 d1 c0 b3 00 a9 c0 95 00
    81 80 81 00 81 c0 c6 5c 80 a0 d0 70 1f 80 30 20
    36 00 92 3c 32 00 00 1a 00 00 00 fd 00 1d 3d 1f
    4b 18 00 0a 20 20 20 20 20 20 00 00 00 fc 00 4f
    56 4c 20 33 34 35 36 78 32 31 36 30 00 00 00 10
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 01 75
    02 03 19 c1 43 10 04 01 23 09 07 07 83 01 00 00
    65 03 0c 00 10 00 e2 00 4a c6 5c 80 a0 d0 70 1f
    80 30 20 36 00 92 3c 32 00 00 1a 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 9a
    """),
    GoldenEDID(width: 2816, height: 1760, refreshHz: 60, hex: """
    00 ff ff ff ff ff ff 00 3e cc 6e b0 3c e0 06 b0
    30 24 01 03 80 4b 2f 78 0e ee 91 a3 54 4c 99 26
    0f 50 54 21 08 00 d1 00 d1 c0 b3 00 a9 c0 95 00
    81 80 81 00 81 c0 2c 7e 00 a0 b0 e0 32 60 30 20
    36 00 e9 d2 21 00 00 1a 00 00 00 fd 00 3b 3d 1f
    6d 21 00 0a 20 20 20 20 20 20 00 00 00 fc 00 4f
    56 4c 20 32 38 31 36 78 31 37 36 30 00 00 00 10
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 01 f8
    02 03 19 c1 43 10 04 01 23 09 07 07 83 01 00 00
    65 03 0c 00 10 00 e2 00 4a 2c 7e 00 a0 b0 e0 32
    60 30 20 36 00 e9 d2 21 00 00 1a 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 73
    """),
]

/// The sizes the decoding tests run on: the four hand-test sizes and a few others.
private let sampleModes: [(width: Int, height: Int, refreshHz: Int)] = [
    (1728, 1072, 60), (2704, 1680, 60), (3456, 2160, 30), (2816, 1760, 60), (3456, 2160, 60),
    (1920, 1200, 60), (640, 480, 50), (3840, 2160, 30), (2880, 1584, 60), (1504, 928, 60),
]

@Suite("CVT reduced blanking")
struct CVTReducedBlankingTests {
    @Test(arguments: CVTReference.all)
    func reproducesThePublishedTimings(_ reference: CVTReference) {
        let timing = CVTReducedBlanking(width: reference.width, height: reference.height, refreshHz: reference.refreshHz)
        #expect(timing.pixelClockKHz == reference.pixelClockKHz)
        #expect(timing.hTotal == reference.hTotal)
        #expect(timing.vTotal == reference.vTotal)
        #expect(timing.vSync == reference.vSync)
    }

    @Test func theBlankingIsFixedHorizontallyAndSplitVertically() {
        // cvt -r 1920 1080: 1920 1968 2000 2080 / 1080 1083 1088 1111.
        let timing = CVTReducedBlanking(width: 1920, height: 1080, refreshHz: 60)
        #expect(CVTReducedBlanking.hFrontPorch == 48)
        #expect(CVTReducedBlanking.hSync == 32)
        #expect(CVTReducedBlanking.hBackPorch == 80)
        #expect(CVTReducedBlanking.vFrontPorch == 3)
        #expect(timing.vBackPorch == 23)
        #expect(abs(timing.refreshHz - 59.934) < 0.001)
    }

    @Test func theSyncWidthFollowsTheAspectRatio() {
        #expect(CVTReducedBlanking.vSyncWidth(width: 1024, height: 768) == 4)
        #expect(CVTReducedBlanking.vSyncWidth(width: 1920, height: 1080) == 5)
        #expect(CVTReducedBlanking.vSyncWidth(width: 3456, height: 2160) == 6)
        #expect(CVTReducedBlanking.vSyncWidth(width: 1280, height: 1024) == 7)
        #expect(CVTReducedBlanking.vSyncWidth(width: 1280, height: 768) == 7)
        // Any other aspect is a custom one, which CVT marks with a 10-line sync.
        #expect(CVTReducedBlanking.vSyncWidth(width: 1728, height: 1072) == 10)
    }

    @Test func theClockIsRoundedDownToAQuarterMegahertz() {
        #expect(abs(CVTReducedBlanking(width: 640, height: 480, refreshHz: 50).refreshHz - 49.442) < 0.001)
        for mode in sampleModes {
            let timing = CVTReducedBlanking(width: mode.width, height: mode.height, refreshHz: mode.refreshHz)
            #expect(timing.pixelClockKHz % 250 == 0, "\(mode)")
            #expect(timing.refreshHz <= Double(mode.refreshHz), "\(mode)")
            // Rounding the clock down costs most on small modes: 640×480@50 runs at 49.44 Hz.
            #expect(timing.refreshHz > Double(mode.refreshHz) - 0.6, "\(mode)")
        }
    }
}

@Suite("EDID generator")
struct EDIDGeneratorTests {
    private func make(_ width: Int, _ height: Int, _ refreshHz: Int) throws -> EDIDGenerator.Output {
        try EDIDGenerator.make(width: width, height: height, refreshHz: refreshHz)
    }

    @Test(arguments: goldenEDIDs)
    func matchesTheIndependentImplementation(_ golden: GoldenEDID) throws {
        let output = try make(golden.width, golden.height, golden.refreshHz)
        #expect(output.hex == golden.hex)
        #expect(output.bytes == edidBytes(golden.hex))
    }

    @Test func decodingGivesBackTheRequestedMode() throws {
        for mode in sampleModes {
            let output = try make(mode.width, mode.height, mode.refreshHz)
            let decoded = try #require(DecodedEDID(output.bytes), "\(mode)")
            #expect(decoded.width == mode.width && decoded.height == mode.height, "\(mode)")
            #expect(abs(decoded.refreshHz - output.timing.refreshHz) < 0.01, "\(mode)")
            #expect(decoded.pixelClockKHz == output.timing.pixelClockKHz, "\(mode)")
            #expect(decoded.hTotal == output.timing.hTotal && decoded.vTotal == output.timing.vTotal, "\(mode)")
            #expect(!decoded.interlaced, "\(mode)")
            #expect(decoded.manufacturer == "OVL", "\(mode)")
            #expect(decoded.name == "OVL \(mode.width)x\(mode.height)", "\(mode)")
        }
    }

    @Test func theHandTestSizesRefreshAtTheirCVTRates() throws {
        // CVT-RB lands a little under the nominal rate.
        let rates = [
            (1728, 1072, 60, 59.905), (2704, 1680, 60, 59.962), (3456, 2160, 30, 29.977), (2816, 1760, 60, 59.964),
        ]
        for (width, height, refresh, actual) in rates {
            let output = try make(width, height, refresh)
            let decoded = try #require(DecodedEDID(output.bytes))
            #expect(abs(decoded.refreshHz - actual) < 0.001, "\(width)x\(height)@\(refresh)")
        }
    }

    @Test func bothBlocksAreWellFormed() throws {
        for mode in sampleModes {
            let bytes = try make(mode.width, mode.height, mode.refreshHz).bytes
            #expect(bytes.count == 256, "\(mode)")
            #expect(bytes.prefix(8) == [0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00], "\(mode)")
            #expect(bytes[18] == 1 && bytes[19] == 3, "\(mode) is EDID 1.3")
            #expect(bytes[126] == 1, "\(mode) has one extension")
            #expect(bytes[0..<128].reduce(UInt8(0), &+) == 0, "\(mode) base checksum")
            #expect(bytes[128..<256].reduce(UInt8(0), &+) == 0, "\(mode) extension checksum")
        }
    }

    @Test func theHexIsInTheCatalogsFormat() throws {
        let output = try make(1728, 1072, 60)
        let lines = output.hex.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.count == 16)
        for line in lines {
            let tokens = line.split(separator: " ", omittingEmptySubsequences: false)
            #expect(tokens.count == 16 && tokens.allSatisfy { $0.count == 2 && $0 == $0.lowercased() })
        }
        #expect(edidBytes(output.hex) == output.bytes)
    }

    @Test func thePreferredTimingUsesCVTReducedBlanking() throws {
        let output = try make(2704, 1680, 60)
        let dtd = Array(output.bytes[54..<72])
        let hBlank = Int(dtd[3]) | Int(dtd[4] & 0x0f) << 8
        let hFront = Int(dtd[8]) | Int(dtd[11] >> 6) << 8
        let hSync = Int(dtd[9]) | Int((dtd[11] >> 4) & 0x03) << 8
        let vFront = Int(dtd[10] >> 4) | Int((dtd[11] >> 2) & 0x03) << 4
        let vSync = Int(dtd[10] & 0x0f) | Int(dtd[11] & 0x03) << 4
        #expect(hBlank == 160 && hFront == 48 && hSync == 32)
        #expect(vFront == 3 && vSync == 10)
        #expect(dtd[17] == 0x1a) // digital separate sync, +H −V
        // EDID 1.3 features: RGB colour display, sRGB default, first timing preferred, no GTF.
        #expect(output.bytes[24] == 0x0e)
        #expect(output.bytes[20] == 0x80) // digital input, no 1.4-only bits
    }

    @Test func differentModesAreDifferentMonitors() throws {
        var identities: Set<[UInt8]> = []
        var productCodes: Set<[UInt8]> = []
        let sizes = Set(sampleModes.map { "\($0.width)x\($0.height)" })
        for mode in sampleModes {
            let bytes = try make(mode.width, mode.height, mode.refreshHz).bytes
            identities.insert(Array(bytes[8..<16]))
            productCodes.insert(Array(bytes[10..<12]))
        }
        #expect(identities.count == sampleModes.count) // product code + serial differ per mode
        #expect(productCodes.count == sizes.count) // the product code alone differs per size
    }

    @Test func theRangeLimitsCoverThePreferredMode() throws {
        for mode in sampleModes {
            let output = try make(mode.width, mode.height, mode.refreshHz)
            let descriptor = Array(output.bytes[72..<90])
            #expect(descriptor[3] == 0xfd, "\(mode)")
            #expect(Double(descriptor[5]) <= output.timing.refreshHz && output.timing.refreshHz <= Double(descriptor[6]), "\(mode)")
            #expect(Double(descriptor[7]) <= output.timing.hFrequencyKHz && output.timing.hFrequencyKHz <= Double(descriptor[8]), "\(mode)")
            #expect(output.timing.pixelClockMHz <= Double(descriptor[9]) * 10, "\(mode)")
            #expect(descriptor[10] == 0x00, "\(mode)") // EDID 1.3: no secondary GTF; 0x01 is 1.4-only
        }
    }

    @Test func fallbackModesAreNoLargerThanThePreferredMode() throws {
        let small = try make(1728, 1072, 60).bytes
        let large = try make(3456, 2160, 30).bytes
        // Standard timings: width is (byte + 31) × 8; 0x01 0x01 is an empty slot.
        func standardWidths(_ bytes: [UInt8]) -> [Int] {
            stride(from: 38, to: 54, by: 2).compactMap { bytes[$0] == 0x01 ? nil : (Int(bytes[$0]) + 31) * 8 }
        }
        #expect(standardWidths(small) == [1680, 1600, 1440, 1280, 1280, 1280])
        #expect(standardWidths(large) == [1920, 1920, 1680, 1600, 1440, 1280, 1280, 1280])
        // 640×480, 800×600 and 1024×768 established timings fit both.
        #expect(small[35] == 0x21 && small[36] == 0x08)

        let tiny = try make(640, 480, 60).bytes
        #expect(standardWidths(tiny).isEmpty)
        #expect(tiny[35] == 0x20 && tiny[36] == 0x00)
    }

    @Test func theCTABlockCarriesHDMIAudioAndThePreferredMode() throws {
        let bytes = try make(1728, 1072, 60).bytes
        let block = Array(bytes[128..<256])
        #expect(block[0] == 0x02 && block[1] == 0x03) // CTA-861, revision 3
        #expect(block[3] & 0x40 != 0) // basic audio

        var blocks: [Int: [UInt8]] = [:] // tag → payload
        var offset = 4
        let dtdStart = Int(block[2])
        while offset < dtdStart {
            let tag = Int(block[offset] >> 5)
            let length = Int(block[offset] & 0x1f)
            blocks[tag] = Array(block[(offset + 1)...(offset + length)])
            offset += 1 + length
        }
        #expect(offset == dtdStart)
        #expect(blocks[3].map { Array($0.prefix(3)) } == [0x03, 0x0c, 0x00]) // HDMI VSDB, OUI 00-0C-03
        #expect(blocks[1] == [0x09, 0x07, 0x07]) // LPCM 2 ch; 32/44.1/48 kHz; 16/20/24-bit
        #expect(blocks[4] == [0x01, 0x00, 0x00]) // FL/FR
        #expect(blocks[2] == [4, 1]) // 720p60 and 640×480 fit; 1080p60 does not
        #expect(Array(block[dtdStart..<(dtdStart + 18)]) == Array(bytes[54..<72]))
    }

    @Test func theGeneratorAllowsModesOverTheSizingCeiling() throws {
        // Only FitThisMac enforces the 297 MHz ceiling; the boundary hand test (323 MHz, under
        // HDMI 1.4's 340 MHz) and larger modes still generate.
        let boundary = try make(2816, 1760, 60)
        #expect(boundary.timing.pixelClockKHz == 323_000)
        #expect(boundary.timing.pixelClockMHz > FitThisMac.ceilingMHz)
        #expect(try make(3456, 2160, 60).timing.pixelClockKHz == 482_000)
    }

    @Test func badInputIsRejected() {
        #expect(throws: EDIDGenerator.Failure.sizeNotMultipleOf16) { try make(1730, 1072, 60) }
        #expect(throws: EDIDGenerator.Failure.sizeNotMultipleOf16) { try make(1728, 1080, 60) }
        #expect(throws: EDIDGenerator.Failure.unsupportedRefresh) { try make(1728, 1072, 59) }
        #expect(throws: EDIDGenerator.Failure.unsupportedRefresh) { try make(1728, 1072, 75) }
        #expect(throws: EDIDGenerator.Failure.unsupportedRefresh) { try make(1728, 1072, 0) }
        #expect(throws: EDIDGenerator.Failure.sizeOutOfRange) { try make(3856, 2160, 30) }
        #expect(throws: EDIDGenerator.Failure.sizeOutOfRange) { try make(3840, 2176, 30) }
        #expect(throws: EDIDGenerator.Failure.sizeOutOfRange) { try make(624, 480, 60) }
        #expect(throws: EDIDGenerator.Failure.sizeOutOfRange) { try make(640, 464, 60) }
        #expect(throws: EDIDGenerator.Failure.sizeOutOfRange) { try make(0, 0, 60) }
    }

    @Test func aClockBeyondWhatADescriptorHoldsIsRejected() throws {
        // A descriptor holds at most 655.35 MHz. Within the generator's size and refresh limits
        // the clock tops out at 533.25 MHz (3840×2160@60), so the encoder's own check is tested
        // directly with a 75 Hz timing.
        let tooFast = CVTReducedBlanking(width: 3840, height: 2160, refreshHz: 75)
        #expect(tooFast.pixelClockMHz > 655.35)
        #expect(throws: EDIDGenerator.Failure.timingNotEncodable) {
            try EDIDGenerator.detailedTiming(tooFast, imageWidthMM: 1016, imageHeightMM: 572)
        }
        let largest = CVTReducedBlanking(width: 3840, height: 2160, refreshHz: 60)
        #expect(try EDIDGenerator.detailedTiming(largest, imageWidthMM: 1016, imageHeightMM: 572).count == 18)
    }
}

/// The preferred-timing decoder the connection log uses for every EDID change.
@Suite("EDID preferred timing")
struct EDIDPreferredTimingTests {
    @Test func readsGLiNetsOwn2560x1440Preset() throws {
        let hex = try #require(EDIDCatalog.resolvedEdid(forID: "E2560x1440"))
        let timing = try #require(EDIDPreferredTiming(hex: hex))
        #expect(timing.width == 2560)
        #expect(timing.height == 1440)
        #expect(timing.pixelClockKHz == 241_500)
        #expect(!timing.interlaced)
        #expect(timing.summary.hasPrefix("2560x1440 @ 59.95"))
    }

    @Test func readsBackWhatTheGeneratorWrites() throws {
        let generated = try EDIDGenerator.make(width: 2560, height: 1584, refreshHz: 60)
        let timing = try #require(EDIDPreferredTiming(hex: generated.hex))
        let expected = CVTReducedBlanking(width: 2560, height: 1584, refreshHz: 60)
        #expect(timing.width == 2560)
        #expect(timing.height == 1584)
        #expect(timing.pixelClockKHz == expected.pixelClockKHz)
        #expect(timing.hTotal == expected.hTotal)
        #expect(timing.vTotal == expected.vTotal)
    }

    @Test func rejectsWhatIsNotAnEDID() {
        #expect(EDIDPreferredTiming(hex: "") == nil)
        #expect(EDIDPreferredTiming(hex: "00 11 22") == nil)
        #expect(EDIDPreferredTiming(bytes: [UInt8](repeating: 0, count: 128)) == nil)
    }
}
