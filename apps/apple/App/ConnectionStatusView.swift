import SwiftUI

struct ConnectionStatusView: View {
    let model: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var isReconnecting = false

    var body: some View {
        NavigationStack {
            Form {
                Section("host Mac") {
                    LabeledContent("Host", value: model.client?.baseURL.host() ?? model.hostInput)
                    if let health = model.hostHealth {
                        LabeledContent("Host version", value: health.version)
                    }
                    LabeledContent("Connection") {
                        Label(statusTitle, systemImage: statusIcon)
                            .foregroundStyle(statusColor)
                    }
                    if let lastConnectedAt = model.lastConnectedAt {
                        LabeledContent("Last reached") {
                            Text(lastConnectedAt, style: .relative)
                        }
                    }
                }

                if let error = model.errorMessage {
                    Section("Recovery") {
                        Label(error, systemImage: "wifi.exclamationmark").foregroundStyle(.orange)
                        Text("Your chats, tasks, and worktrees remain on the host Mac. Reconnecting reloads their durable state and does not resubmit a finished command.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button {
                        Task { await reconnect() }
                    } label: {
                        HStack {
                            Label("Reconnect now", systemImage: "arrow.clockwise")
                            Spacer()
                            if isReconnecting { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(isReconnecting)

                    Button("Use a different host", systemImage: "server.rack", role: .destructive) {
                        dismiss()
                        model.changeHost()
                    }
                }
            }
            .navigationTitle("Connection")
            .commandCenterInlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var statusTitle: String {
        switch model.realtimeStatus {
        case .connected: "Live"
        case .connecting: "Reconnecting"
        case .offline: "Offline"
        }
    }

    private var statusIcon: String {
        switch model.realtimeStatus {
        case .connected: "checkmark.circle.fill"
        case .connecting: "arrow.triangle.2.circlepath"
        case .offline: "xmark.circle.fill"
        }
    }

    private var statusColor: Color {
        switch model.realtimeStatus {
        case .connected: .green
        case .connecting: .orange
        case .offline: .red
        }
    }

    private func reconnect() async {
        isReconnecting = true
        await model.reconnectNow()
        isReconnecting = false
    }
}
