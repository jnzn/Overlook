import SwiftUI
import AppKit

// MARK: - Toolbar controls

/// One size for every icon in the console's controls, in the titlebar toolbar and in the
/// full-screen bar, so every button comes out the same width and height whatever its symbol —
/// symbols differ by several points, and a bordered button sizes itself to its label. Wide enough
/// for the widest symbol (OCR selection's). Anything drawn over an icon, like the log button's
/// dot, goes in an overlay inside this size and changes nothing.
enum ConsoleControlMetrics {
    static let iconSize = CGSize(width: 20, height: 16)
}

extension View {
    /// Draws a control's icon at `ConsoleControlMetrics.iconSize`.
    func consoleControlIcon() -> some View {
        frame(width: ConsoleControlMetrics.iconSize.width, height: ConsoleControlMetrics.iconSize.height)
    }
}

/// Camera button: saves the frame on screen as a PNG. Greyed out unless video is showing, like
/// Capture › Save Screenshot.
struct ScreenshotButton: View {
    @EnvironmentObject var captureManager: CaptureManager

    var body: some View {
        Button(action: { captureManager.saveScreenshot() }) {
            Image(systemName: "camera")
                .consoleControlIcon()
        }
        .disabled(!captureManager.canSaveScreenshot)
        .help("Save Screenshot (⇧⌘S)")
    }
}

/// Record button: click to start or stop. What gets recorded is chosen in `RecordingModePicker`.
/// Starting needs video showing; stopping is always available.
struct RecordingButton: View {
    @EnvironmentObject var captureManager: CaptureManager

    var body: some View {
        Button(action: { captureManager.toggleRecording() }) {
            if captureManager.isRecording {
                Image(systemName: "stop.circle.fill")
                    .foregroundStyle(.red)
                    .consoleControlIcon()
            } else {
                Image(systemName: "record.circle")
                    .consoleControlIcon()
            }
        }
        .disabled(!captureManager.canToggleRecording)
        .help(captureManager.isRecording ? "Stop Recording (⇧⌘R)" : "Start Recording (⇧⌘R)")
    }
}

/// Menu next to the record button: video and audio, video only, or audio only. Its own control
/// rather than items inside the record button's menu — a SwiftUI `Menu` attached to the record
/// button showed the choices but neither applied nor refreshed a selection made inside it.
///
/// A menu-style Picker sizes its box for the widest title, but a toolbar draws only its icon, which
/// left a wide box with an icon in it. A Menu whose label is the current mode's icon is sized to
/// the icon and its arrow; the Picker inside it, inline, gives the open menu its checkmarked choices.
/// Time-lapse… follows them, below a separator.
struct RecordingModePicker: View {
    @EnvironmentObject var captureManager: CaptureManager

    var body: some View {
        Menu {
            Picker("Record", selection: $captureManager.recordingMode) {
                ForEach(RecordingMode.allCases) { mode in
                    Label(mode.shortTitle, systemImage: mode.systemImage).tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()

            Divider()

            Button("Time-lapse…") {
                captureManager.showTimeLapseSheet()
            }
            .disabled(!captureManager.canStartTimeLapse)
        } label: {
            Image(systemName: captureManager.recordingMode.systemImage)
                .consoleControlIcon()
        }
        .menuIndicator(.visible)
        .fixedSize()
        .accessibilityLabel("Recording keeps \(captureManager.recordingMode.title)")
        .help(captureManager.isRecording
              ? "What the next recording keeps — this one is \(captureManager.activeRecordingMode?.title ?? "in progress")"
              : "What a recording keeps")
    }
}

/// `0:42` next to the record button while recording.
struct RecordingElapsedLabel: View {
    @ObservedObject var clock: RecordingClock

    var body: some View {
        Text(clock.elapsedText)
            .font(.callout)
            .monospacedDigit()
            .foregroundStyle(.red)
            .accessibilityLabel("Recording for \(clock.elapsedText)")
    }
}

/// "42 · 7:00" with a clock, next to the record button while a time-lapse runs: the pictures kept
/// and the time since it started. Clicking it stops the time-lapse, without asking.
struct TimeLapseStatusButton: View {
    @ObservedObject var timeLapse: TimeLapse
    let onStop: () -> Void

    var body: some View {
        Button(action: onStop) {
            HStack(spacing: 4) {
                Image(systemName: "clock")
                Text(timeLapse.statusText)
                    .monospacedDigit()
            }
            .font(.callout)
            .foregroundStyle(.orange)
        }
        .buttonStyle(.borderless)
        .help("Stop Time-lapse")
        .accessibilityLabel("Time-lapse, \(timeLapse.keptCount) pictures, \(RecordingClock.text(for: timeLapse.elapsed)). Stop Time-lapse")
    }
}

/// The two OCR buttons' symbols. Each button keeps its own symbol whatever its state, so the two
/// never look alike: the selection toggle shows "on" the way the other titlebar toggles do, lit.
enum OCRToolbarSymbols {
    /// Enable OCR Selection, off and on alike.
    static let selection = "rectangle.and.text.magnifyingglass"
    /// Copy Text from Area.
    static let copyTextFromArea = "text.viewfinder"
}

/// OCR selection toggle (⇧⌘C): lit while OCR mode is on, like the capture-region and Copy Text
/// from Area toggles beside it. Greyed out unless connected.
struct OCRSelectionToggle: View {
    @EnvironmentObject var session: ConsoleSession
    let isConnected: Bool

    var body: some View {
        Toggle(isOn: $session.isOCRModeEnabled) {
            Image(systemName: OCRToolbarSymbols.selection)
                .consoleControlIcon()
        }
        .toggleStyle(.button)
        .disabled(!isConnected)
        .help(session.isOCRModeEnabled ? "Disable OCR Selection (⇧⌘C)" : "Enable OCR Selection (⇧⌘C)")
        .accessibilityLabel("OCR Selection")
    }
}

/// OCR snippet button: click, drag a box over text on the video, and the text goes on this Mac's
/// clipboard. Lit while the box is being drawn; clicking it then cancels. Greyed out unless video
/// is showing.
struct OCRSnippetButton: View {
    @EnvironmentObject var session: ConsoleSession
    @EnvironmentObject var ocrSnippet: OCRSnippet

    var body: some View {
        Toggle(isOn: Binding(
            get: { ocrSnippet.isSelecting },
            set: { _ in session.toggleOCRSnippet() }
        )) {
            Image(systemName: OCRToolbarSymbols.copyTextFromArea)
                .consoleControlIcon()
        }
        .toggleStyle(.button)
        .disabled(!ocrSnippet.isAvailable && !ocrSnippet.isSelecting)
        .help("Copy Text from Area (⇧⌘T)")
        .accessibilityLabel("Copy Text from Area")
    }
}

/// Capture-region button. Off: click, then drag a rectangle on the video. Lit while selecting
/// (click again cancels) and while a region is set (click again clears it). Choosing a different
/// region without clearing first is Capture › Select Capture Region….
struct CaptureRegionToggle: View {
    @EnvironmentObject var captureManager: CaptureManager
    @EnvironmentObject var webRTCManager: WebRTCManager
    let isConnected: Bool

    var body: some View {
        Toggle(isOn: Binding(
            get: { captureManager.isSelectingRegion || captureManager.captureRegion != nil },
            set: { _ in captureManager.toggleRegionSelection() }
        )) {
            Image(systemName: captureManager.captureRegion == nil ? "rectangle.dashed" : "rectangle.inset.filled")
                .consoleControlIcon()
        }
        .toggleStyle(.button)
        // Turning a set region off must work even after a disconnect; starting one needs video.
        .disabled(!isConnected && captureManager.captureRegion == nil && !captureManager.isSelectingRegion)
        .help(helpText)
        .accessibilityLabel("Capture Region")
    }

    private var helpText: String {
        if captureManager.isSelectingRegion {
            return "Drag on the video to select the capture region — Esc or click again to cancel"
        }
        if captureManager.captureRegion != nil {
            let size = captureManager.regionSizeText(videoSize: webRTCManager.videoSize).map { " \($0)" } ?? ""
            return "Capture region\(size) — screenshots and recordings keep only this area. Click to turn it off"
        }
        return "Select Capture Region — drag a rectangle on the video; screenshots and recordings then keep only that area"
    }
}

// MARK: - Overlays on the video

/// Top-right capsule while recording: pulsing red dot, elapsed time, what is being recorded.
/// Also the indicator in full screen, where the toolbar is out of sight until the pointer pushes
/// to the top.
struct RecordingBadge: View {
    @ObservedObject var clock: RecordingClock
    let mode: RecordingMode
    /// The recording keeps only the capture region; shown as a crop mark.
    var isCropped = false

    @State private var isDimmed = false

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(.red)
                .frame(width: 8, height: 8)
                .opacity(isDimmed ? 0.35 : 1)
                .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: isDimmed)
            Text(clock.elapsedText)
                .monospacedDigit()
            Image(systemName: mode.systemImage)
                .foregroundStyle(.secondary)
            if isCropped {
                Image(systemName: "crop")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial)
        .clipShape(Capsule())
        .allowsHitTesting(false)
        .onAppear { isDimmed = true }
        .accessibilityLabel("Recording \(mode.title)\(isCropped ? " of the capture region" : ""), \(clock.elapsedText)")
    }
}

/// Brief white flash over the video when a screenshot is taken: snaps to 65% white, fades out.
struct ScreenshotFlash: View {
    let trigger: Int

    var body: some View {
        Color.white
            .phaseAnimator([false, true], trigger: trigger) { view, lit in
                view.opacity(lit ? 0.65 : 0)
            } animation: { lit in
                lit ? .linear(duration: 0.02) : .easeOut(duration: 0.35)
            }
            .allowsHitTesting(false)
    }
}

/// Drag-to-select overlay while a capture region or an OCR snippet's box is being drawn: the video
/// dims except inside the rubber band, the band's size in guest pixels hangs off its corner (for a
/// capture region), and a hint sits top-center. Esc cancels through a local key monitor — keyboard
/// capture is paused while selecting, so the key reaches the app, but nothing in the video surface
/// has focus to receive it.
struct CaptureRegionSelectionOverlay: View {
    /// The hint at the top and how far the video dims, per tool.
    struct Hint: Equatable {
        let systemImage: String
        let text: String
        let cancelText: String
        /// Opacity of the black laid over the video outside the band.
        let dimming: Double

        static let captureRegion = Hint(
            systemImage: "rectangle.dashed",
            text: "Drag to select the capture region",
            cancelText: "Esc cancels",
            dimming: 0.4
        )
        /// Dims only slightly: the text to read is usually outside the band until the drag starts.
        static let textSnippet = Hint(
            systemImage: "text.viewfinder",
            text: "Drag over text to copy it",
            cancelText: "Esc to cancel",
            dimming: 0.2
        )
    }

    let selectionRectInView: CGRect?
    let sizeText: String?
    let viewSize: CGSize
    var hint: Hint = .captureRegion
    let onCancel: () -> Void

    @State private var escapeMonitor: Any?

    var body: some View {
        ZStack(alignment: .top) {
            // Everything outside the band is dimmed (even-odd fill leaves the band clear).
            Path { path in
                path.addRect(CGRect(origin: .zero, size: viewSize))
                if let selectionRectInView {
                    path.addRect(selectionRectInView)
                }
            }
            .fill(Color.black.opacity(hint.dimming), style: FillStyle(eoFill: true))

            if let selectionRectInView {
                let labelFitsBelow = selectionRectInView.maxY + 26 <= viewSize.height
                Rectangle()
                    .stroke(Color.white, lineWidth: 1.5)
                    .shadow(color: .black.opacity(0.7), radius: 1)
                    .frame(width: selectionRectInView.width, height: selectionRectInView.height)
                    .overlay(alignment: .bottomTrailing) {
                        if let sizeText {
                            Text(sizeText)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
                                .fixedSize()
                                // Hangs just below the bottom-right corner; inside it when the
                                // band reaches the bottom of the view.
                                .alignmentGuide(.bottom) { d in labelFitsBelow ? d[.top] - 6 : d[.bottom] + 6 }
                                .alignmentGuide(.trailing) { d in labelFitsBelow ? d[.trailing] : d[.trailing] + 6 }
                        }
                    }
                    .position(x: selectionRectInView.midX, y: selectionRectInView.midY)
            }

            HStack(spacing: 6) {
                Image(systemName: hint.systemImage)
                Text(hint.text)
                Text("·")
                    .foregroundStyle(.secondary)
                Text(hint.cancelText)
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial)
            .clipShape(Capsule())
            .padding(.top, 12)
        }
        .frame(width: viewSize.width, height: viewSize.height)
        .allowsHitTesting(false)
        .onAppear {
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.keyCode == 53 else { return event }   // Escape
                onCancel()
                return nil
            }
        }
        .onDisappear {
            if let escapeMonitor {
                NSEvent.removeMonitor(escapeMonitor)
            }
            escapeMonitor = nil
        }
    }
}

/// Dashed outline of the set capture region over the video, with corner marks so it reads on any
/// content. Never hit-testable; hidden by Capture › Show Capture Region Outline.
struct CaptureRegionOutline: View {
    let rectInView: CGRect

    var body: some View {
        ZStack {
            Rectangle()
                .stroke(Color.black.opacity(0.55), lineWidth: 3.5)
            Rectangle()
                .stroke(Color.white, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            CornerMarks(length: 10)
                .stroke(Color.white, style: StrokeStyle(lineWidth: 2, lineCap: .square))
                .shadow(color: .black.opacity(0.7), radius: 1)
        }
        .frame(width: rectInView.width, height: rectInView.height)
        .position(x: rectInView.midX, y: rectInView.midY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct CornerMarks: Shape {
        let length: CGFloat

        func path(in rect: CGRect) -> Path {
            var path = Path()
            let l = min(length, rect.width / 2, rect.height / 2)
            // Top-left
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + l))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX + l, y: rect.minY))
            // Top-right
            path.move(to: CGPoint(x: rect.maxX - l, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + l))
            // Bottom-right
            path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - l))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX - l, y: rect.maxY))
            // Bottom-left
            path.move(to: CGPoint(x: rect.minX + l, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - l))
            return path
        }
    }
}

/// Bottom-right toast after a save (or a failure, an OCR that found no text, or an OCR snippet
/// copied to the clipboard), with Show for the file, Show text for copied text, and a close button.
struct CaptureNoticeView: View {
    let notice: CaptureManager.Notice
    let onShow: (URL) -> Void
    var onShowText: (String) -> Void = { _ in }
    let onDismiss: () -> Void

    private var symbolColor: Color {
        if notice.tintsSymbol { return .green }
        if notice.systemImage != nil { return .secondary }
        return notice.isError ? .orange : .green
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: notice.systemImage ?? (notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"))
                .foregroundStyle(symbolColor)
                .font(.title3)
                .overlay {
                    if let badge = notice.systemImageBadge {
                        // Sits in the clipboard's body, below its clip.
                        Image(systemName: badge)
                            .font(.system(size: 9, weight: .heavy))
                            .foregroundStyle(symbolColor)
                            .offset(y: 2)
                    }
                }

            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title)
                    .font(.callout.weight(.medium))
                if let detail = notice.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            if let url = notice.fileURL {
                Button("Show") { onShow(url) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            if let text = notice.copiedText {
                Button("Show text") { onShowText(text) }
                    .buttonStyle(.link)
                    .font(.callout)
                    .help("Open everything that was copied")
            }

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
        .frame(maxWidth: 420)
    }
}

/// "Time-lapse of Rack 3": how often a picture is taken, whether they are saved as images or a
/// video (and how fast it plays), when it stops, whether unchanged pictures are skipped, the area
/// and where it saves. Start hands the choices over; the sheet opens with the last ones started.
struct TimeLapseSheet: View {
    let deviceName: String
    let hasCaptureRegion: Bool
    let recordingsFolder: URL
    let screenshotsFolder: URL
    let onCancel: () -> Void
    let onStart: (TimeLapseSettings) -> Void

    @State private var settings: TimeLapseSettings
    /// The two number fields as typed, so the video's length follows each keystroke.
    @State private var intervalText: String
    @State private var speedText: String

    init(
        deviceName: String,
        settings: TimeLapseSettings,
        hasCaptureRegion: Bool,
        recordingsFolder: URL,
        screenshotsFolder: URL,
        onCancel: @escaping () -> Void,
        onStart: @escaping (TimeLapseSettings) -> Void
    ) {
        self.deviceName = deviceName
        self.hasCaptureRegion = hasCaptureRegion
        self.recordingsFolder = recordingsFolder
        self.screenshotsFolder = screenshotsFolder
        self.onCancel = onCancel
        self.onStart = onStart
        _settings = State(initialValue: settings)
        _intervalText = State(initialValue: String(settings.interval))
        _speedText = State(initialValue: String(settings.speed))
    }

    /// The typed number when it is a whole number in `range`.
    private static func number(_ text: String, in range: ClosedRange<Int>) -> Int? {
        Int(text.trimmingCharacters(in: .whitespaces)).flatMap { range.contains($0) ? $0 : nil }
    }

    private var interval: Int? { Self.number(intervalText, in: TimeLapseSettings.intervalRange) }
    private var speed: Int? { Self.number(speedText, in: TimeLapseSettings.speedRange) }

    /// The choices as they would start: nil while a field the choice uses holds no valid number.
    private var chosen: TimeLapseSettings? {
        guard let interval else { return nil }
        var chosen = settings
        chosen.interval = interval
        if settings.output == .video {
            guard let speed else { return nil }
            chosen.speed = speed
        }
        return chosen
    }

    private var saveLocationText: String {
        switch settings.output {
        case .video: return "Saves a video in \(CaptureManager.displayPath(recordingsFolder))."
        case .images: return "Saves the pictures in a new folder in \(CaptureManager.displayPath(screenshotsFolder))."
        }
    }

    private func start() {
        guard let chosen else { return }
        onStart(chosen)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Time-lapse of \(deviceName)")
                .font(.headline)

            HStack(spacing: 6) {
                Text("One picture every")
                TextField("10", text: $intervalText)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 60)
                    .help("1 to 3600 seconds")
                Text(interval == 1 ? "second" : "seconds")
            }

            Picker("Save as", selection: $settings.output) {
                ForEach(TimeLapseOutput.allCases) { output in
                    Text(output.title).tag(output)
                }
            }
            .pickerStyle(.segmented)
            .fixedSize()

            if settings.output == .video {
                HStack(spacing: 6) {
                    Text("Video speed")
                    TextField("10", text: $speedText)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 50)
                        .help("1 to 60 pictures per second")
                    Text(speed == 1 ? "picture per second" : "pictures per second")
                    if let interval, let speed {
                        Text("(\(TimeLapseSettings.hourText(interval: interval, speed: speed)))")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }

            Picker("Stop", selection: $settings.stop) {
                ForEach(TimeLapseStop.allCases) { stop in
                    Text(stop.title).tag(stop)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()

            Toggle("Skip pictures when nothing changed", isOn: $settings.skipsUnchanged)

            VStack(alignment: .leading, spacing: 4) {
                Text(hasCaptureRegion ? "Area: the capture region" : "Area: the whole screen")
                Text(saveLocationText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Start", action: start)
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen == nil)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

/// A paste being typed into the target: how far it has got, and Stop.
struct PasteProgressView: View {
    let progress: RemotePasteQueue.Progress
    let onStop: () -> Void

    /// "Pasting 512 of 12,345 characters", counted in whole parts.
    static func title(for progress: RemotePasteQueue.Progress) -> String {
        let total = progress.characterCount
        guard progress.partCount > 1 else {
            return "Pasting \(total.formatted()) characters"
        }
        let done = min(total, progress.partsDone * progress.scalarsPerPart)
        return "Pasting \(done.formatted()) of \(total.formatted()) characters"
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "keyboard")
                .foregroundStyle(.secondary)
                .font(.title3)
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.title(for: progress))
                    .font(.callout.weight(.medium))
                if progress.partCount > 1 {
                    ProgressView(value: Double(progress.partsDone), total: Double(progress.partCount))
                        .progressViewStyle(.linear)
                        .frame(width: 180)
                }
            }
            Button("Stop", action: onStop)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
        .frame(maxWidth: 420)
    }
}

// MARK: - Capture menu (menu bar of the app)

/// The Capture menu. Its shortcuts work when the window has focus and keys are not being sent to
/// the target; `InputManager` reproduces ⇧⌘S, ⇧⌘R and ⇧⌘T while they are.
///
/// Every item acts on the key window's session, and the menu is greyed out while no console
/// window is key. Save Screenshot, Start Recording and Copy Text from Area follow one rule: greyed
/// out unless that window is connected with its video showing (Stop Recording stays available
/// while a recording runs). Their "Not connected" and "No video" notices are left as a fallback
/// for a path that does not go through these items.
struct CaptureCommands: Commands {
    @FocusedObject private var captureManager: CaptureManager?
    @FocusedObject private var session: ConsoleSession?
    @FocusedObject private var ocrSnippet: OCRSnippet?

    private var hasSession: Bool { captureManager != nil }

    var body: some Commands {
        CommandMenu("Capture") {
            Button("Save Screenshot") {
                captureManager?.saveScreenshot()
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .disabled(!Self.canSaveScreenshot(captureManager))

            Button(captureManager?.isRecording == true ? "Stop Recording" : "Start Recording") {
                captureManager?.toggleRecording()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!Self.canToggleRecording(captureManager))

            // No key equivalent, like the region items: every chord taken here is one the target
            // loses. It runs alongside a recording.
            Button(Self.timeLapseTitle(captureManager)) {
                captureManager?.toggleTimeLapse()
            }
            .disabled(!Self.canToggleTimeLapse(captureManager))

            // While keys are being sent to the target, `InputManager` reproduces ⇧⌘T as it does
            // ⇧⌘S and ⇧⌘R. Choosing it again while the box is up cancels.
            Button("Copy Text from Area") {
                session?.toggleOCRSnippet()
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(!Self.canCopyTextFromArea(ocrSnippet))

            Divider()

            // No key equivalents on purpose: every chord intercepted here is one the target loses,
            // and drawing a region is a mouse action anyway.
            Button("Select Capture Region…") {
                captureManager?.beginRegionSelection()
            }
            .disabled(!hasSession)
            Button("Clear Capture Region") {
                captureManager?.clearCaptureRegion()
            }
            .disabled(captureManager?.captureRegion == nil)
            Toggle("Show Capture Region Outline", isOn: binding(\.showsRegionOutline, otherwise: true))
                .disabled(!hasSession)

            Divider()

            Picker("Record", selection: binding(\.recordingMode, otherwise: .videoAndAudio)) {
                ForEach(RecordingMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .disabled(!hasSession)

            Picker("Video Codec", selection: binding(\.videoCodec, otherwise: .h264)) {
                ForEach(RecordingVideoCodec.allCases) { codec in
                    Text(codec.title).tag(codec)
                }
            }
            .disabled(!hasSession)

            Divider()

            Button("Show Screenshots in Finder") {
                captureManager?.revealFolder(.screenshots)
            }
            .disabled(!hasSession)
            Button("Show Recordings in Finder") {
                captureManager?.revealFolder(.recordings)
            }
            .disabled(!hasSession)
        }
    }

    /// Whether each of these items is enabled, for the key window's objects (nil with no
    /// console window key).
    static func canSaveScreenshot(_ captureManager: CaptureManager?) -> Bool {
        captureManager?.canSaveScreenshot ?? false
    }

    static func canToggleRecording(_ captureManager: CaptureManager?) -> Bool {
        captureManager?.canToggleRecording ?? false
    }

    static func canToggleTimeLapse(_ captureManager: CaptureManager?) -> Bool {
        captureManager?.canToggleTimeLapse ?? false
    }

    /// "Stop Time-lapse" while one runs in the key window, "Time-lapse…" otherwise.
    static func timeLapseTitle(_ captureManager: CaptureManager?) -> String {
        captureManager?.timeLapse != nil ? "Stop Time-lapse" : "Time-lapse…"
    }

    static func canCopyTextFromArea(_ ocrSnippet: OCRSnippet?) -> Bool {
        ocrSnippet.map { $0.isAvailable || $0.isSelecting } ?? false
    }

    /// A binding into the key window's capture manager. With none there is nothing to bind to, so
    /// the item shows `otherwise` and is disabled.
    private func binding<Value>(
        _ keyPath: ReferenceWritableKeyPath<CaptureManager, Value>,
        otherwise fallback: Value
    ) -> Binding<Value> {
        guard let captureManager else { return .constant(fallback) }
        return Binding(
            get: { captureManager[keyPath: keyPath] },
            set: { captureManager[keyPath: keyPath] = $0 }
        )
    }
}

// MARK: - Edit menu: OCR selection and paste to the target

/// Overlook's clipboard commands, in the Edit menu below the standard Copy and Paste: ⇧⌘C
/// toggles OCR selection (copying text off the remote screen), ⇧⌘V types this Mac's clipboard
/// on the target, and ⌥⇧⌘V types it slowly (`slow=true`, for BIOS and boot screens). The
/// standard ⌘C and ⌘V stay as they are, so they copy and paste in Overlook's own text fields
/// while keys are not being sent to the target; while they are, ⌘C and ⌘V go to the target and
/// `InputManager` reproduces ⇧⌘C, ⇧⌘V and ⌥⇧⌘V.
///
/// All act on the key window's session and are greyed out while it is not connected.
struct RemoteClipboardCommands: Commands {
    @FocusedObject private var session: ConsoleSession?
    @FocusedObject private var connection: SessionConnection?
    @FocusedObject private var inputManager: InputManager?

    private var isConnected: Bool { session != nil && connection?.connectedDevice != nil }

    static let pasteSlowlyTitle = "Paste Slowly to Target"

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Divider()

            Button("Toggle OCR Selection") {
                session?.perform(.toggleCopyMode)
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(!isConnected)

            Button("Paste Clipboard to Target") {
                session?.inputManager.pasteClipboardToRemote()
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])
            // A view-only window types nothing on the target.
            .disabled(!isConnected || inputManager?.isViewOnly == true)

            Button(Self.pasteSlowlyTitle) {
                session?.inputManager.pasteClipboardToRemote(slowly: true)
            }
            .keyboardShortcut("v", modifiers: [.command, .shift, .option])
            .disabled(!isConnected || inputManager?.isViewOnly == true)
        }
    }
}
