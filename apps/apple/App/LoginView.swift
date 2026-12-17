import SwiftUI

struct LoginView: View {
    @Bindable var model: AppModel
    @State private var signingIn = false

    private var canSignIn: Bool { !model.username.isEmpty && !model.password.isEmpty && !signingIn }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    UrielLockup(subtitle: "Sign in to \(model.hostDisplayName)")
                        .padding(.vertical, 8)
                        .listRowBackground(Color.clear)
                }

                Section {
                    TextField("Username", text: $model.username)
                        .textInputAutocapitalization(.never)
                        .textContentType(.username)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $model.password)
                        .textContentType(.password)
                        .submitLabel(.go)
                        .onSubmit { signIn() }
                } footer: {
                    Text("Your Codex and Claude credentials never leave the host Mac.")
                }
                // The last failure stops applying the moment a field changes.
                .onChange(of: model.username) { _, _ in model.errorMessage = nil }
                .onChange(of: model.password) { _, _ in model.errorMessage = nil }

                if let error = model.errorMessage {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button(action: signIn) {
                        Group {
                            if signingIn {
                                ProgressView().tint(Brand.onAccent)
                            } else {
                                Text("Sign In").font(.headline)
                            }
                        }
                        .foregroundStyle(Brand.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(!canSignIn)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())

                    Button("Use a Different Host") {
                        model.changeHost()
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func signIn() {
        guard canSignIn else { return }
        Haptics.tap()
        signingIn = true
        Task {
            await model.signIn()
            signingIn = false
        }
    }
}
