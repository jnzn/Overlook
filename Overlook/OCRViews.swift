import SwiftUI
import AppKit

struct OCRSelectionOverlay: View {
    let regions: [TextRegion]
    let selectionRectInView: CGRect?
    let viewSize: CGSize
    let videoSize: CGSize?
    /// Where the video is drawn: the regions are placed over it.
    var placement: VideoPlacement = .fit

    var body: some View {
        let contentRect = videoContentRect(viewSize: viewSize, videoSize: videoSize)

        ZStack {
            ForEach(regions) { region in
                let r = regionRectInView(region.boundingBox, contentRect: contentRect)
                Rectangle()
                    .stroke(Color.green.opacity(0.8), lineWidth: 1)
                    .frame(width: r.width, height: r.height)
                    .position(x: r.midX, y: r.midY)
            }

            if let selectionRectInView {
                Rectangle()
                    .fill(Color.blue.opacity(0.12))
                    .overlay(
                        Rectangle().stroke(Color.blue.opacity(0.9), lineWidth: 2)
                    )
                    .frame(width: selectionRectInView.width, height: selectionRectInView.height)
                    .position(x: selectionRectInView.midX, y: selectionRectInView.midY)
            }
        }
        .frame(width: viewSize.width, height: viewSize.height)
        .allowsHitTesting(false)
    }

    private func videoContentRect(viewSize: CGSize, videoSize: CGSize?) -> CGRect {
        guard viewSize.width > 0, viewSize.height > 0 else {
            return CGRect(origin: .zero, size: viewSize)
        }
        return VideoSelectionGeometry.contentRect(viewSize: viewSize, videoSize: videoSize, placement: placement)
    }

    private func regionRectInView(_ normalizedVisionRect: CGRect, contentRect: CGRect) -> CGRect {
        let x = contentRect.minX + normalizedVisionRect.minX * contentRect.width
        let y = contentRect.minY + (1.0 - normalizedVisionRect.maxY) * contentRect.height
        let width = normalizedVisionRect.width * contentRect.width
        let height = normalizedVisionRect.height * contentRect.height
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

struct OCRResultView: View {
    @Binding var selectedText: String
    @Environment(\.dismiss) var dismiss

    var body: some View {
        VStack(spacing: 20) {
            Text("Recognized Text")
                .font(.headline)

            ScrollView {
                Text(selectedText)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .frame(height: 200)
            .background(Color(NSColor.textBackgroundColor))
            .cornerRadius(8)

            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(selectedText, forType: .string)
                    dismiss()
                }

                Button("Close") {
                    dismiss()
                }
            }
        }
        .padding()
        .frame(width: 400, height: 300)
    }
}
