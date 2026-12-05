import SwiftUI

// Both sheets hand the password to `onConnect` as a value and clear the bound field on submit,
// cancel, and dismissal, so the secret does not sit in view state between prompts. A sheet can
// submit once: Enter and the Connect button can otherwise both fire for a single keystroke.

struct ManualConnectSheet: View {
    @Binding var isPresented: Bool
    @Binding var hostPort: String
    @Binding var port: String
    @Binding var password: String
    @Binding var savePassword: Bool

    let onConnect: (String) -> Void

    @State private var hasSubmitted = false

    private var canConnect: Bool {
        !hostPort.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submit() {
        guard canConnect, !hasSubmitted else { return }
        hasSubmitted = true
        let submittedPassword = password
        password = ""
        onConnect(submittedPassword)
        isPresented = false
    }

    private func cancel() {
        password = ""
        isPresented = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Manual Connect")
                .font(.headline)

            TextField("Host or IP (optionally host:port)", text: $hostPort)
                .textFieldStyle(.roundedBorder)

            TextField("Port", text: $port)
                .textFieldStyle(.roundedBorder)

            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)

            Toggle("Save password for this device", isOn: $savePassword)

            HStack {
                Spacer()
                Button("Cancel") {
                    cancel()
                }
                Button("Connect") {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canConnect)
            }
        }
        .padding()
        .frame(width: 420)
        .onSubmit(submit)
        .onAppear {
            hasSubmitted = false
        }
        .onDisappear {
            password = ""
        }
    }
}

struct PasswordPromptSheet: View {
    @Binding var isPresented: Bool
    @Binding var password: String
    @Binding var savePassword: Bool
    /// The device has two-factor sign-in on: a 6-digit authenticator code is asked for too.
    var asksForCode = false
    /// A password is saved for the device: with a code to ask for, the password field may stay
    /// empty and the saved one is used.
    var hasSavedPassword = false

    let onCancel: () -> Void
    /// The password (empty: use the saved one) and, when asked for, the code.
    let onConnect: (String, String?) -> Void

    @State private var code = ""
    @State private var hasSubmitted = false

    private var passwordIsOptional: Bool { asksForCode && hasSavedPassword }

    private var canConnect: Bool {
        let hasPassword = !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasPassword || passwordIsOptional else { return false }
        return !asksForCode || SessionConnection.validCode(code) != nil
    }

    private func submit() {
        guard canConnect, !hasSubmitted else { return }
        hasSubmitted = true
        let submittedPassword = password
        let submittedCode = asksForCode ? SessionConnection.validCode(code) : nil
        password = ""
        code = ""
        onConnect(submittedPassword, submittedCode)
        isPresented = false
    }

    private func cancel() {
        password = ""
        code = ""
        onCancel()
        isPresented = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(asksForCode ? "Password and Code Required" : "Password Required")
                .font(.headline)

            if asksForCode {
                Text("This KVM has two-factor sign-in on. Enter the 6-digit code from your authenticator app.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SecureField(passwordIsOptional ? "Password (blank uses the saved one)" : "Password", text: $password)
                .textFieldStyle(.roundedBorder)

            if asksForCode {
                TextField("6-digit code", text: $code)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospacedDigit())
            }

            Toggle("Save password for this device", isOn: $savePassword)

            HStack {
                Spacer()
                Button("Cancel") {
                    cancel()
                }
                Button("Connect") {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canConnect)
            }
        }
        .padding()
        .frame(width: 420)
        .onSubmit(submit)
        .onAppear {
            hasSubmitted = false
        }
        .onDisappear {
            password = ""
            code = ""
        }
    }
}
