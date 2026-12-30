import SwiftUI

// MARK: - Power menu (menu bar of the app)

/// The Power menu: Wake <name> for the key window's KVM's default machine, when it has one, then
/// Wake Target, which lists the KVM's wake list by name with each MAC after it and ends with Edit
/// Wake List…. Then, only while the KVM reports its ATX board, Power On, Shut Down, Force Off… and
/// Reset…, each enabled only in the power state it makes sense in and none while the KVM is
/// pressing a button. All act on the key window's session and are greyed out unless it is
/// connected; in view only everything that reaches the target is greyed out too.
struct PowerCommands: Commands {
    @FocusedObject private var power: TargetPowerModel?
    @FocusedObject private var connection: SessionConnection?
    @FocusedObject private var inputManager: InputManager?

    private var menu: PowerMenuModel {
        PowerMenuModel(
            isConnected: power != nil && connection?.connectedDevice != nil,
            machines: power?.machines ?? [],
            defaultID: power?.defaultID,
            atx: power?.atx,
            isViewOnly: inputManager?.isViewOnly ?? false,
            hasFingerbot: power?.hasFingerbot ?? false
        )
    }

    var body: some Commands {
        CommandMenu(PowerMenuModel.menuTitle) {
            if let machine = menu.defaultMachine {
                Button(PowerMenuModel.wakeTitle(for: machine)) {
                    power?.wake(machine)
                }
                .disabled(!menu.isSendEnabled)
            }

            Menu(PowerMenuModel.wakeTargetTitle) {
                ForEach(menu.machines) { machine in
                    Button {
                        power?.wake(machine)
                    } label: {
                        Text(machine.name) + Text("  \(machine.mac)").foregroundColor(.secondary)
                    }
                    .disabled(!menu.isSendEnabled)
                }
                if !menu.machines.isEmpty {
                    Divider()
                }
                Button(PowerMenuModel.editWakeListTitle) {
                    power?.isEditingWakeList = true
                }
            }
            .disabled(!menu.isWakeEnabled)

            if menu.showsFingerbot {
                Divider()

                Button(PowerMenuModel.fingerbotTitle + "…") {
                    power?.isConfirmingFingerbot = true
                }
                .disabled(!menu.isSendEnabled || power?.isPressingFingerbot == true)
            }

            if menu.showsATX {
                Divider()

                ForEach(TargetPowerAction.allCases) { action in
                    Button(action.menuTitle) {
                        power?.request(action)
                    }
                    .disabled(!menu.isEnabled(action))
                }
            }
        }
    }
}

// MARK: - The window's sheets

/// The Power menu's sheet and the question before Force Off… and Reset…, on the window whose
/// session they belong to.
struct PowerPresentations: ViewModifier {
    @ObservedObject var power: TargetPowerModel
    /// The connected KVM's name.
    let kvmName: String

    private var confirmation: PowerConfirmation? {
        power.pendingConfirmation?.confirmation(kvmName: kvmName)
    }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $power.isEditingWakeList) {
                WakeListSheet(power: power, kvmName: kvmName)
            }
            .alert(
                confirmation?.title ?? "",
                isPresented: Binding(
                    get: { power.pendingConfirmation != nil },
                    set: { if !$0 { power.pendingConfirmation = nil } }
                ),
                presenting: confirmation
            ) { confirmation in
                Button("Cancel", role: .cancel) {
                    power.pendingConfirmation = nil
                }
                Button(confirmation.button, role: confirmation.isDestructive ? ButtonRole.destructive : nil) {
                    power.perform(confirmation.action)
                }
            } message: { confirmation in
                Text(confirmation.message)
            }
            .alert("Press the power button on \(kvmName)'s target?", isPresented: $power.isConfirmingFingerbot) {
                Button("Cancel", role: .cancel) {}
                Button("Press") {
                    Task { await power.pressFingerbot() }
                }
            } message: {
                Text("The Fingerbot presses it once. A target that is already on may shut down or sleep.")
            }
    }
}

/// The No Signal overlay's Press Power Button, while the KVM has its Fingerbot dongle. It asks
/// first, like the menu item: a target without a picture may still be on.
struct FingerbotButton: View {
    @ObservedObject var power: TargetPowerModel
    let isViewOnly: Bool

    var body: some View {
        if power.hasFingerbot {
            Button(power.isPressingFingerbot ? "Pressing…" : PowerMenuModel.fingerbotTitle) {
                power.isConfirmingFingerbot = true
            }
            .disabled(isViewOnly || power.isPressingFingerbot)
        }
    }
}

/// Power › Wake Target › Edit Wake List…: the KVM's wake list, which machine is its default, and
/// adding machines by hand or from a scan. Every change goes to the KVM's own list, which its web
/// UI shows too.
struct WakeListSheet: View {
    @ObservedObject var power: TargetPowerModel
    let kvmName: String

    @State private var name = ""
    @State private var mac = ""
    @State private var ip = ""
    @State private var isAdding = false
    @State private var isShowingScan = false

    private var isMACValid: Bool { MACAddress.normalized(mac) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Wake List")
                .font(.headline)
            Text("The machines \(kvmName) can wake. The list is kept on the KVM and shared with its web UI. The default machine is Power › Wake <name>.")
                .font(.callout)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Table(power.machines) {
                TableColumn("Default") { machine in
                    let isDefault = power.defaultID == machine.id
                    Button {
                        // Clicking the default again leaves the KVM with none.
                        power.setDefault(isDefault ? nil : machine)
                    } label: {
                        Image(systemName: isDefault ? "largecircle.fill.circle" : "circle")
                    }
                    .buttonStyle(.plain)
                    .disabled(!power.canRememberDefault)
                    .accessibilityLabel(isDefault ? "Default" : "Make default")
                }
                .width(52)
                TableColumn("Name") { machine in
                    Text(machine.name)
                }
                TableColumn("MAC") { machine in
                    Text(machine.mac)
                        .font(.body.monospaced())
                }
                TableColumn("IP") { machine in
                    Text(machine.ip.isEmpty ? "—" : machine.ip)
                }
                TableColumn("") { machine in
                    Button("Remove") {
                        Task { await power.remove(machine) }
                    }
                }
                .width(72)
            }
            .frame(minHeight: 160)

            HStack {
                TextField("Name", text: $name)
                TextField("MAC address", text: $mac)
                    .font(.body.monospaced())
                TextField("IP (optional)", text: $ip)
                Button("Add") {
                    add()
                }
                .disabled(!isMACValid || isAdding)
            }
            if !mac.trimmingCharacters(in: .whitespaces).isEmpty, !isMACValid {
                Text("A MAC address is six pairs of hex digits, like 00:11:22:33:44:55.")
                    .font(.caption)
                    .foregroundColor(.orange)
            }
            if let error = power.editError {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Scan…") {
                    isShowingScan = true
                }
                Spacer()
                Button("Done") {
                    power.isEditingWakeList = false
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 600)
        .task {
            power.editError = nil
            await power.refreshWakeList()
        }
        .sheet(isPresented: $isShowingScan) {
            WakeScanSheet(power: power)
        }
    }

    private func add() {
        isAdding = true
        Task {
            if await power.add(name: name, mac: mac, ip: ip) {
                name = ""
                mac = ""
                ip = ""
            }
            isAdding = false
        }
    }
}

/// Edit Wake List › Scan…: the machines the KVM finds on its network, each with Add.
struct WakeScanSheet: View {
    @ObservedObject var power: TargetPowerModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Scan for Machines")
                .font(.headline)

            if power.isScanning {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("The KVM is scanning its network…")
                        .foregroundColor(.secondary)
                }
                Spacer()
            } else if let error = power.scanError {
                Text(error)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
            } else if power.scanResults.isEmpty {
                Text("No machines found.")
                    .foregroundColor(.secondary)
                Spacer()
            } else {
                Table(power.scanResults) {
                    TableColumn("Name") { machine in
                        Text(machine.name)
                    }
                    TableColumn("MAC") { machine in
                        Text(machine.mac)
                            .font(.body.monospaced())
                    }
                    TableColumn("IP") { machine in
                        Text(machine.ip.isEmpty ? "—" : machine.ip)
                    }
                    TableColumn("") { machine in
                        if power.isListed(machine) {
                            Text("Listed")
                                .foregroundColor(.secondary)
                        } else {
                            Button("Add") {
                                Task { await power.add(name: machine.name, mac: machine.mac, ip: machine.ip) }
                            }
                        }
                    }
                    .width(72)
                }
            }

            HStack {
                Spacer()
                Button("Done") {
                    power.cancelScan()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 360)
        .onAppear {
            power.scan()
        }
    }
}

// MARK: - The Connections panel's line

/// "Target power: ● on · ● disk active" under the connection status: a green dot while the target
/// is on (gray and "off" while it is off) and an amber one only while its disk light is lit. Only
/// while the KVM reports its ATX board.
struct TargetPowerLabel: View {
    @EnvironmentObject private var power: TargetPowerModel

    var body: some View {
        if let atx = power.atx, atx.isEnabled {
            HStack(spacing: 4) {
                Text("Target power:")
                dot(atx.isOn ? .green : .gray)
                Text(atx.powerText)
                if atx.isDiskActive {
                    Text("·")
                    dot(.orange)
                    Text(ATXState.diskActiveText)
                }
            }
            .font(.caption)
            .accessibilityElement(children: .combine)
        }
    }

    private func dot(_ color: Color) -> some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    }
}
