import SwiftUI

struct HostSetupView: View {
    @Bindable var model: AppModel
    @FocusState private var hostFocused: Bool

    private var canConnect: Bool {
        !model.hostInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    UrielLockup(subtitle: "Your agents, anywhere. Connect securely to Uriel on your host Mac.")
                        .padding(.vertical, 12)
                        .listRowBackground(Color.clear)
                }

                Section {
                    TextField("https://your-mac.example.ts.net", text: $model.hostInput)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        .focused($hostFocused)
                        .submitLabel(.go)
                        .onSubmit { connect() }
                } header: {
                    Text("Host")
                } footer: {
                    Text("Use your host Mac’s HTTPS address, such as its Tailscale name.")
                }

                if let error = model.errorMessage {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button(action: connect) {
                        Text("Connect")
                            .font(.headline)
                            .foregroundStyle(Brand.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(!canConnect)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func connect() {
        guard canConnect else { return }
        Haptics.tap()
        hostFocused = false
        Task { await model.connect() }
    }
}
