import AppKit
import SwiftUI
import CoreImage
#if canImport(WebRTC)
import WebRTC
#endif

// A small picture of each connected KVM's screen, on its row in the menu-bar popover, taken from
// its live video every few seconds. Pictures are kept in memory for as long as the app runs, never
// on disk.

// MARK: - What a picture shows

/// How one KVM's picture is drawn: the picture, or a plain box with a desktop icon until the first
/// one is taken.
struct ScreenThumbnailDisplay: Equatable {
    /// Nil draws a plain box with a desktop icon.
    let image: NSImage?

    static let placeholder = ScreenThumbnailDisplay(image: nil)
}

// MARK: - Taking pictures

/// A picture from the live video's newest frame.
enum ScreenSnapshot {
    /// Twice the size a picture is shown at (96 × 60 points in the menu-bar popover), for Retina
    /// screens.
    static let maxPixelWidth = 192
    static let maxPixelHeight = 120

    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// `frame` scaled down to fit the picture size. Off the main thread: it converts a whole frame.
    static func image(from frame: RTCVideoFrame) -> NSImage? {
        guard let pixelBuffer = VideoFrameConversion.pixelBuffer(for: frame) else { return nil }
        let source = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = source.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = min(CGFloat(maxPixelWidth) / extent.width, CGFloat(maxPixelHeight) / extent.height, 1)
        let scaled = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent.integral) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: CGFloat(cgImage.width) / 2, height: CGFloat(cgImage.height) / 2))
    }
}

// MARK: - The pictures the app holds

/// Every connected KVM's latest picture, by device id, for as long as the app runs.
///
/// The registry owns it. The menu-bar popover samples the live video while it is open
/// (`startSamplingLiveVideo` as it opens, `stopSamplingLiveVideo` as it closes): nothing else
/// shows the pictures, so no frame is converted while nobody is looking.
@MainActor
final class ScreenThumbnailStore: ObservableObject {
    /// The last picture of each KVM's screen, by device id.
    @Published private(set) var pictures: [String: NSImage] = [:]

    /// How often a connected KVM's picture is taken from its live video.
    static let liveInterval: TimeInterval = 5

    private let catalog: KVMDeviceManager
    private weak var registry: SessionRegistry?
    private var timer: Timer?

    init(catalog: KVMDeviceManager) {
        self.catalog = catalog
    }

    /// The registry whose sessions are the connected KVMs.
    func attach(to registry: SessionRegistry) {
        self.registry = registry
    }

    func display(for device: KVMDevice) -> ScreenThumbnailDisplay {
        ScreenThumbnailDisplay(image: pictures[device.id])
    }

    /// Takes a picture from each connected KVM's video now and every `liveInterval` after, in the
    /// common run loop modes so an open popover's pictures keep up.
    func startSamplingLiveVideo() {
        sampleLiveVideo()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.liveInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.sampleLiveVideo()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Stops the sampling; the pictures taken stay for the next time the popover opens.
    func stopSamplingLiveVideo() {
        timer?.invalidate()
        timer = nil
    }

    /// A picture of each connected KVM from its newest decoded frame. A KVM whose video has no
    /// frame keeps the picture it had.
    func sampleLiveVideo() {
        guard let registry else { return }
        for device in catalog.availableDevices {
            guard let session = registry.session(connectedTo: device),
                  let frame = session.webRTCManager.captureHub.latestFrame else { continue }
            let id = device.id
            Task.detached(priority: .utility) { [weak self] in
                guard let image = ScreenSnapshot.image(from: frame) else { return }
                await self?.storeLiveSample(image, for: id)
            }
        }
    }

    private func storeLiveSample(_ image: NSImage, for id: String) {
        pictures[id] = image
    }
}

// MARK: - Drawing a picture in SwiftUI

/// A KVM's picture in a rounded box of `size` points, as the menu-bar popover shows it.
struct ScreenThumbnailView: View {
    let display: ScreenThumbnailDisplay
    let size: CGSize

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color(nsColor: .quaternaryLabelColor))
            if let image = display.image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "desktopcomputer")
                    .font(.system(size: size.height * 0.4))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
    }
}
