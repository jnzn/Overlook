import AppKit
import Foundation
import Testing
@testable import Overlook

/// The pictures of each connected KVM's screen in the menu-bar popover: how each is drawn.
@MainActor
@Suite("Screen thumbnails")
struct ScreenThumbnailTests {
    let picture = NSImage(size: NSSize(width: 16, height: 10))

    @Test func aPictureShowsAsItIs() {
        #expect(ScreenThumbnailDisplay(image: picture).image === picture)
    }

    @Test func beforeTheFirstPictureItIsAPlainBox() {
        #expect(ScreenThumbnailDisplay.placeholder.image == nil)
    }
}
