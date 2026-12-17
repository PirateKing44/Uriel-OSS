import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router

    var restoresState = true

    var body: some View {
        @Bindable var router = router
        Group {
            switch model.phase {
            case .setup:
                HostSetupView(model: model)
            case .connecting:
                // Only on a first connection: a saved host opens from the cache.
                VStack(spacing: 28) {
                    UrielLockup()
                    ProgressView("Connecting to host Mac…")
                        .controlSize(.regular)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
            case .signedOut:
                LoginView(model: model)
            case .ready:
                MainTabView(restoresState: restoresState)
                    .task { await model.firstTurns.resumeAvailable(model: model) }
            }
        }
        .animation(.default, value: model.phase)
        .overlay { ToastOverlay() }
        .sheet(item: $router.newChat, onDismiss: { model.firstTurns.endReview() }) { request in
            NewChatSheet(request: request)
        }
        .sheet(item: $router.newTeam) { request in
            NewTeamSheet(request: request)
        }
        .sheet(item: $router.reorder) { request in
            ReorderProjectsSheet(request: request)
        }
        .sheet(isPresented: $router.usage) {
            UsageSheet()
        }
        .sheet(isPresented: $router.connection) {
            ConnectionStatusView(model: model)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onChange(of: model.phase) { _, phase in
            if phase != .ready {
                router.reset()
            }
        }
    }
}

/// Keep pending operations inside the Projects list. Placing this above
/// the entire tab view obscures the navigation bar on compact phones.
struct PendingFirstTurns: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @State private var draftToDiscard: UUID?

    /// Opening a saved operation is explicit. A delayed completion never
    /// replaces the project the reader switched to while it was running.
    var body: some View {
        let entries = model.firstTurns.entries.values.sorted { $0.id.uuidString < $1.id.uuidString }
        if !entries.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(entries) { entry in
                        let running = model.firstTurns.progress[entry.id]
                        Button {
                            model.firstTurns.pause(entry.id)
                            router.newChat = NewChatRequest(id: entry.id, workspace: entry.workspace)
                        } label: {
                            Label((entry.projectName ?? "New Chat") + " · " +
                                  (running ?? (entry.ready ? "Check status" : "Review draft")),
                                  systemImage: running == nil ? "square.and.pencil" : "clock")
                                .font(.footnote.weight(.semibold))
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .disabled(running != nil)
                        .accessibilityIdentifier("newChat.resume")
                        .contextMenu {
                            if running == nil, !entry.ready {
                                Button("Discard saved draft", systemImage: "trash", role: .destructive) {
                                    draftToDiscard = entry.id
                                }
                            }
                        }
                    }
                }.padding(.horizontal)
            }
            .background(Brand.soft)
            .confirmationDialog("Discard this saved draft?", isPresented: Binding(
                get: { draftToDiscard != nil },
                set: { if !$0 { draftToDiscard = nil } }
            ), titleVisibility: .visible, presenting: draftToDiscard) { id in
                Button("Discard draft", role: .destructive) {
                    guard model.firstTurns.entries[id]?.ready == false else { return }
                    do { try model.firstTurns.discard(id) }
                    catch { ToastCenter.shared.show("Couldn’t remove the draft.", systemImage: "exclamationmark.triangle") }
                }
                Button("Keep draft", role: .cancel) {}
            } message: { _ in
                Text("This removes the saved prompt and its local files from this iPhone. Any chat or message already on the Mac stays there.")
            }
        }
    }
}
