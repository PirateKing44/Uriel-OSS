// Reorder Projects: the native stand-in for the web's drag. Pinned and other
// projects are separate lists, as on the web; each move is saved to the host
// (workspace.pinnedProjects / workspace.projectOrder) at once, merged into the
// latest saved order so projects this phone doesn't show keep their places.
import CommandCenterCore
import SwiftUI

struct ReorderProjectsSheet: View {
    let request: ReorderProjectsRequest

    @Environment(AppModel.self) private var model
    @Environment(ChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var pinned: [ChatProject] = []
    @State private var others: [ChatProject] = []
    @State private var editMode: EditMode = .active

    var body: some View {
        NavigationStack {
            List {
                if !pinned.isEmpty {
                    Section {
                        ForEach(pinned) { project in
                            row(project, pinned: true)
                        }
                        .onMove { from, to in
                            pinned.move(fromOffsets: from, toOffset: to)
                            Haptics.select()
                            store.saveOrder(pinned: true, visible: pinned.map(\.workspace), client: model.client)
                        }
                    } header: {
                        Text("Pinned")
                    }
                }
                Section {
                    ForEach(others) { project in
                        row(project, pinned: false)
                    }
                    .onMove { from, to in
                        others.move(fromOffsets: from, toOffset: to)
                        Haptics.select()
                        store.saveOrder(pinned: false, visible: others.map(\.workspace), client: model.client)
                    }
                } header: {
                    Text("Projects")
                } footer: {
                    Text("The order is saved on your host Mac, so the web and your other devices show it too.")
                }
            }
            .environment(\.editMode, $editMode)
            .navigationTitle("Reorder Projects")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .onAppear(perform: load)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func row(_ project: ChatProject, pinned: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: pinned ? "pin.fill" : "folder.fill")
                .foregroundStyle(pinned ? Brand.accent : Color.secondary)
                .frame(width: 22)
            Text(project.name)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func load() {
        let sections = store.sections.filter(\.isProject)
        pinned = ChatListLayout.projects(in: sections.filter(\.isPinnedProject))
        others = ChatListLayout.projects(in: sections.filter { !$0.isPinnedProject })
    }
}
