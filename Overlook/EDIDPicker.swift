import SwiftUI
import AppKit

/// One row of the settings panel's EDID menu.
enum EDIDPickerRow: Equatable {
    /// A section title ("Fit this Mac").
    case header(String)
    case separator
    /// A choice, by its tag. `title.address` is the right-aligned size and refresh, if any.
    case entry(id: String, title: DeviceMenuTitle, isEnabled: Bool)
}

/// The EDID menu: a "Fit this Mac" section with Full screen and Maximized window, each with the
/// size and refresh it would set; then the catalog's presets and Custom, as before.
enum EDIDPicker {
    static let sectionTitle = "Fit this Mac"
    /// The disabled row shown for one of Overlook's EDIDs that fits neither entry.
    static let otherScreenName = "Fitted for another screen"
    /// Shown in place of a size when the screen is not known yet or the area is too small.
    static let unavailableDetail = "—"

    static func rows(fullScreen: FitThisMac.Fit?, maximized: FitThisMac.Fit?, fittedElsewhere: FittedEDID?) -> [EDIDPickerRow] {
        func fitRow(_ target: FitThisMacTarget, _ fit: FitThisMac.Fit?) -> EDIDPickerRow {
            .entry(
                id: target.optionID,
                title: DeviceMenuTitle(name: target.label, address: fit?.detail ?? unavailableDetail),
                isEnabled: fit != nil
            )
        }
        var rows: [EDIDPickerRow] = [
            .header(sectionTitle),
            fitRow(.fullScreen, fullScreen),
            fitRow(.maximized, maximized),
        ]
        if let fittedElsewhere {
            rows.append(.entry(
                id: FitThisMacTarget.otherScreenOptionID,
                title: DeviceMenuTitle(name: otherScreenName, address: fittedElsewhere.detail),
                isEnabled: false
            ))
        }
        rows.append(.separator)
        rows += EDIDCatalog.options.map { option in
            .entry(id: option.id, title: DeviceMenuTitle(name: option.label, address: nil), isEnabled: true)
        }
        return rows
    }
}

/// The EDID menu as an AppKit pop-up button, like the Connections panel's device menu: a SwiftUI
/// `Picker` draws rows as plain text, and the sizes have to sit right-aligned in a monospaced font.
struct EDIDPopUpButton: NSViewRepresentable {
    let rows: [EDIDPickerRow]
    /// The tag of the entry shown; an unknown tag shows none.
    let selectedID: String
    let onSelect: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect)
    }

    func makeNSView(context: Context) -> EDIDPopUpNSButton {
        let button = EDIDPopUpNSButton(frame: .zero, pullsDown: false)
        button.autoenablesItems = false
        button.target = context.coordinator
        button.action = #selector(Coordinator.chose(_:))
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setAccessibilityLabel("EDID")
        return button
    }

    func updateNSView(_ button: EDIDPopUpNSButton, context: Context) {
        context.coordinator.onSelect = onSelect
        if rows != context.coordinator.rows {
            context.coordinator.rows = rows
            Self.build(rows, into: button)
        }
        let index = Self.itemIndex(of: selectedID, in: button.menu?.items ?? [])
        if button.indexOfSelectedItem != index {
            button.selectItem(at: index)
        }
        button.isEnabled = context.environment.isEnabled
    }

    /// Fills `button`'s menu with `rows`.
    static func build(_ rows: [EDIDPickerRow], into button: EDIDPopUpNSButton) {
        button.removeAllItems()
        guard let menu = button.menu else { return }
        menu.autoenablesItems = false
        var titles: [Int: DeviceMenuTitle] = [:]
        for row in rows {
            switch row {
            case .header(let title):
                menu.addItem(NSMenuItem.sectionHeader(title: title))
            case .separator:
                menu.addItem(.separator())
            case let .entry(id, title, isEnabled):
                let item = NSMenuItem(title: title.name, action: nil, keyEquivalent: "")
                item.representedObject = id
                item.isEnabled = isEnabled
                item.setAccessibilityLabel([title.name, title.address].compactMap { $0 }.joined(separator: ", "))
                if title.address != nil {
                    titles[menu.items.count] = title
                }
                menu.addItem(item)
            }
        }
        button.rowTitles = titles
    }

    /// The index of the item tagged `id`; -1 (nothing shown) when there is none.
    static func itemIndex(of id: String, in items: [NSMenuItem]) -> Int {
        items.firstIndex { ($0.representedObject as? String) == id } ?? -1
    }

    final class Coordinator: NSObject {
        var onSelect: (String) -> Void
        var rows: [EDIDPickerRow] = []

        init(onSelect: @escaping (String) -> Void) {
            self.onSelect = onSelect
        }

        @objc func chose(_ sender: NSPopUpButton) {
            guard let id = sender.selectedItem?.representedObject as? String else { return }
            onSelect(id)
        }
    }
}

/// The EDID pop-up button: lays the rows with a size out again as its width changes, so the sizes
/// sit against the right edge of the button and of its menu, and draws the closed button the same
/// way (`DevicePopUpCell`).
final class EDIDPopUpNSButton: NSPopUpButton {
    override class var cellClass: AnyClass? {
        get { DevicePopUpCell.self }
        set {}
    }

    /// The rows with a size, by item index.
    var rowTitles: [Int: DeviceMenuTitle] = [:] {
        didSet {
            (cell as? DevicePopUpCell)?.titlesByItemIndex = rowTitles
            applyTitles(force: true)
        }
    }
    private var appliedColumn: CGFloat = -1

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyTitles(force: false)
    }

    private func applyTitles(force: Bool) {
        let column = max(
            DeviceMenuTitle.column(for: Array(rowTitles.values)),
            floor(bounds.width - DevicePopUpButton.DevicePopUpNSButton.trailingInset)
        )
        guard force || column != appliedColumn else { return }
        appliedColumn = column
        for (index, title) in rowTitles {
            item(at: index)?.attributedTitle = title.attributed(column: column)
        }
    }
}

/// The mode control and its captions, under the EDID menu.
struct FitThisMacControls: View {
    @Binding var mode: FitThisMac.Mode

    static let pointsCaption = "Points: no scaling on the target, 60 Hz."
    static let pixelsCaption = "Pixels – Sharp: Retina detail at up to 30 Hz. Pixels – Smooth: largest size at 50 or 60 Hz. "
        + "Pixel sizes need display scaling (about 200%) on the target."
    static let screenCaption = "Sizes are worked out for this window's screen. Choosing one makes the target re-detect its display."

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // The label on its own line: the three segments need the panel's width.
            Text("Fit using:")
            Picker("Fit using:", selection: $mode) {
                ForEach(FitThisMac.Mode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            // Its own height: a segmented picker offered spare height sits in the middle of it.
            .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 3) {
                Text(Self.pointsCaption)
                Text(Self.pixelsCaption)
                Text(Self.screenCaption)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
