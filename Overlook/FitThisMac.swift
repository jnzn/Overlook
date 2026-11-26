import Foundation

/// Works out the EDID mode that fills an area of this Mac's screen: the largest size with the
/// area's aspect ratio (both sides multiples of 16, never larger than the area) that the KVM can
/// take, and the black border that centres it in the area.
///
/// The area is in points for `.points` and in pixels for the two pixel modes; the result and its
/// border are in the same unit.
enum FitThisMac {
    enum Mode: String, CaseIterable, Equatable, Sendable {
        /// One target pixel per point. Refresh 60 Hz (or the highest rate that fits).
        case points
        /// One target pixel per screen pixel, at the full area: the highest rate in 60/50/30 Hz
        /// at which the full size fits, or, when it does not fit even at 30 Hz, the largest size
        /// that does.
        case pixelsSharp
        /// One target pixel per screen pixel where possible, at 60 Hz: the largest size that fits
        /// at 60 Hz.
        case pixelsSmooth

        /// The segmented control's label.
        var label: String {
            switch self {
            case .points: return "Points"
            case .pixelsSharp: return "Pixels – Sharp"
            case .pixelsSmooth: return "Pixels – Smooth"
            }
        }

        /// Whether the area is measured in device pixels rather than points.
        var usesPixels: Bool { self != .points }
    }

    /// The highest pixel clock, in MHz, a mode may need (CVT reduced blanking). 297 MHz is what
    /// GL.iNet's own 3840×2160 at 30 Hz preset uses; Michael's hand test will confirm or change it.
    static let ceilingMHz = 297.0

    /// The rates tried, best first.
    static let refreshRates = [60, 50, 30]

    /// The black space around the mode inside the area. When the leftover is odd, the extra
    /// point or pixel goes to the right and to the bottom.
    struct Border: Equatable {
        let left: Int
        let right: Int
        let top: Int
        let bottom: Int
    }

    struct Fit: Equatable {
        let width: Int
        let height: Int
        /// The refresh asked for (60, 50 or 30); `timing.refreshHz` is the exact rate.
        let refreshHz: Int
        let timing: CVTReducedBlanking
        let border: Border

        var pixelClockMHz: Double { timing.pixelClockMHz }
    }

    /// The mode for an area of `width` × `height`, or nil when the area is smaller than the
    /// smallest EDID mode (640×480) or nothing fits under the ceiling.
    static func fit(width: Int, height: Int, mode: Mode) -> Fit? {
        let sizes = candidateSizes(width: width, height: height)
        guard let full = sizes.first else { return nil }

        switch mode {
        case .points, .pixelsSharp:
            if let rate = refreshRates.first(where: { fits(full, at: $0) }) {
                return make(full, rate: rate, area: (width, height))
            }
            let lowest = refreshRates[refreshRates.count - 1]
            return sizes.first { fits($0, at: lowest) }.map { make($0, rate: lowest, area: (width, height)) }
        case .pixelsSmooth:
            let rate = refreshRates[0]
            return sizes.first { fits($0, at: rate) }.map { make($0, rate: rate, area: (width, height)) }
        }
    }

    /// The border that centres `width` × `height` in the area; the odd one goes right and down.
    static func border(width: Int, height: Int, areaWidth: Int, areaHeight: Int) -> Border {
        let spareX = areaWidth - width
        let spareY = areaHeight - height
        return Border(left: spareX / 2, right: spareX - spareX / 2, top: spareY / 2, bottom: spareY - spareY / 2)
    }

    /// Sizes with the area's aspect ratio, largest first: each width a multiple of 16 no wider
    /// than the area (or 3840), with the height `width × areaHeight / areaWidth` rounded down to a
    /// multiple of 16, kept when it is within the area and 2160, and at least 640×480.
    static func candidateSizes(width areaWidth: Int, height areaHeight: Int) -> [(width: Int, height: Int)] {
        guard areaWidth > 0, areaHeight > 0 else { return [] }
        let widest = min(areaWidth, EDIDGenerator.maxWidth) / 16 * 16
        return stride(from: widest, through: EDIDGenerator.minWidth, by: -16).compactMap { width in
            let height = width * areaHeight / areaWidth / 16 * 16
            guard height >= EDIDGenerator.minHeight, height <= areaHeight, height <= EDIDGenerator.maxHeight else {
                return nil
            }
            return (width, height)
        }
    }

    private static func fits(_ size: (width: Int, height: Int), at rate: Int) -> Bool {
        CVTReducedBlanking(width: size.width, height: size.height, refreshHz: rate).pixelClockMHz <= ceilingMHz
    }

    private static func make(_ size: (width: Int, height: Int), rate: Int, area: (width: Int, height: Int)) -> Fit {
        Fit(
            width: size.width,
            height: size.height,
            refreshHz: rate,
            timing: CVTReducedBlanking(width: size.width, height: size.height, refreshHz: rate),
            border: border(width: size.width, height: size.height, areaWidth: area.width, areaHeight: area.height)
        )
    }
}
