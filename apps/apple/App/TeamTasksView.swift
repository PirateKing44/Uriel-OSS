import CommandCenterCore
import SwiftUI

struct TeamTasksView: View {
    let model: AppModel
    let teamID: String
    let title: String

    @State private var tasks: [TeamTask] = []
    @State private var errorMessage: String?

    var body: some View {
        List {
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            ForEach(tasks) { task in
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text(task.subject).font(.headline)
                        Spacer()
                        Text(task.status.replacingOccurrences(of: "_", with: " ").capitalized)
                            .font(.caption.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.quaternary, in: Capsule())
                    }
                    if let description = task.description, !description.isEmpty {
                        Text(description)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let owner = task.owner {
                        Label(owner, systemImage: "person.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .navigationTitle(title)
        .commandCenterInlineNavigationTitle()
        .task { await load() }
        .onChange(of: model.realtimeRevision) {
            Task { await load() }
        }
        .refreshable { await load() }
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            tasks = try await client.teamTasks(teamID: teamID)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
