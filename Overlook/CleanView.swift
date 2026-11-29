import AppKit
import SwiftUI

// MARK: - Clean view: where the window goes

/// The window frames of clean view (⌃⌘C, View › Clean View), worked out from rects alone.
///
/// Clean view takes away the title bar, the traffic lights, the toolbar and the shadow, so the
/// window is the video and nothing else, for sharing it in a meeting. The video does not move on
/// screen: the window shrinks to the rect the video already had. Leaving puts the window back as
/// it was. Screen coordinates throughout (y grows upwards).
enum CleanViewGeometry {
    /// How tall the strip along the top of a clean window is that moves the window when dragged.
    /// Everything below it goes to the target as usual.
    static let dragStripHeight: CGFloat = 6

    /// The frame that leaves only the video: the content layout rect (window coordinates, below
    /// the title bar and toolbar) placed where it is on screen.
    static func cleanFrame(windowFrame: NSRect, contentLayoutRect: NSRect) -> NSRect {
        NSRect(
            x: windowFrame.minX + contentLayoutRect.minX,
            y: windowFrame.minY + contentLayoutRect.minY,
            width: contentLayoutRect.width,
            height: contentLayoutRect.height
        )
    }

    /// The frame on leaving clean view. Unmoved and unresized since it began (`currentFrame` is
    /// still `cleanFrame`), the window gets back exactly the frame it had (`savedFrame`).
    /// Otherwise the chrome goes back around the video where it is now, so a move or a resize made
    /// in clean view is kept, with the title bar kept below the top of `visibleFrame`.
    static func restoredFrame(
        savedFrame: NSRect,
        cleanFrame: NSRect,
        currentFrame: NSRect,
        contentLayoutRect: NSRect,
        visibleFrame: NSRect?
    ) -> NSRect {
        if isSame(currentFrame, cleanFrame) {
            return savedFrame
        }
        let chrome = NSSize(
            width: savedFrame.width - contentLayoutRect.width,
            height: savedFrame.height - contentLayoutRect.height
        )
        var frame = NSRect(
            x: currentFrame.minX - contentLayoutRect.minX,
            y: currentFrame.minY - contentLayoutRect.minY,
            width: currentFrame.width + chrome.width,
            height: currentFrame.height + chrome.height
        )
        if let visibleFrame, frame.maxY > visibleFrame.maxY {
            frame.origin.y = max(visibleFrame.maxY - frame.height, visibleFrame.minY)
        }
        return frame
    }

    /// Equal to within half a point: AppKit can round a frame it was given.
    static func isSame(_ a: NSRect, _ b: NSRect) -> Bool {
        abs(a.minX - b.minX) <= 0.5 && abs(a.minY - b.minY) <= 0.5
            && abs(a.width - b.width) <= 0.5 && abs(a.height - b.height) <= 0.5
    }

    /// The part of the window the video fills: all of it in clean view, the content layout rect
    /// (below the title bar and toolbar) otherwise.
    static func videoAreaSize(windowFrame: NSRect, contentLayoutRect: NSRect, isCleanView: Bool) -> NSSize {
        isCleanView ? windowFrame.size : contentLayoutRect.size
    }
}

/// The window's own settings that clean view changes, as they were before it began, so leaving
/// puts back exactly these.
struct CleanViewSavedChrome {
    let frame: NSRect
    /// The frame clean view gave the window.
    let cleanFrame: NSRect
    /// Where the video was inside the window, in window coordinates.
    let contentLayoutRect: NSRect
    let titleVisibility: NSWindow.TitleVisibility
    let titlebarAppearsTransparent: Bool
    let titlebarSeparatorStyle: NSTitlebarSeparatorStyle
    let hadFullSizeContentView: Bool
    let toolbarWasVisible: Bool?
    let hasShadow: Bool
    let isMovable: Bool
}

// MARK: - Moving a window by hand

/// Moves a window with the pointer, by the distance the pointer has gone since the press. Used
/// where the window itself will not move (a clean window is not movable, so its hidden title bar
/// cannot drag it): the drag strip, and the video of a view-only window in clean view.
struct WindowDragTracker: Equatable {
    /// The window's origin and the pointer, in screen coordinates, at the press.
    let windowOrigin: NSPoint
    let mouseAtPress: NSPoint

    func origin(forMouse mouse: NSPoint) -> NSPoint {
        NSPoint(x: windowOrigin.x + mouse.x - mouseAtPress.x, y: windowOrigin.y + mouse.y - mouseAtPress.y)
    }
}

/// The top `CleanViewGeometry.dragStripHeight` points of a clean window: nothing is drawn, and a
/// drag there moves the window. A click there goes nowhere.
struct CleanViewDragStrip: NSViewRepresentable {
    func makeNSView(context: Context) -> DragStripView {
        DragStripView(frame: .zero)
    }

    func updateNSView(_ nsView: DragStripView, context: Context) {}

    final class DragStripView: NSView {
        private var drag: WindowDragTracker?

        /// A press on a window in the background moves it at once.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            drag = WindowDragTracker(windowOrigin: window.frame.origin, mouseAtPress: NSEvent.mouseLocation)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let drag else { return }
            window.setFrameOrigin(drag.origin(forMouse: NSEvent.mouseLocation))
        }

        override func mouseUp(with event: NSEvent) {
            drag = nil
        }
    }
}
