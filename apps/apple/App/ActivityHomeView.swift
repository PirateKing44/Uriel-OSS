// Cross-project work queue. It shares the host-backed activity tracker and
// approval action used by each chat. Realtime updates fold locally; only a
// new decision, reconnect, or explicit refresh reaches the host.
import CommandCenterCore
import SwiftUI

struct ActivityHomeView: View {
  @Environment(AppModel.self) private var model
  @Environment(ChatStore.self) private var store
  @Environment(Router.self) private var router

  let activity: ChatActivityStore
  let hermesActivity: HermesActivityStore?
  @State private var confirmations: [String: [PendingConfirmation]] = [:]
  @State private var filter = ActivityFilter.all
  @State private var isLoading = true
  @State private var failureMessage: String?
  @State private var refreshTask: Task<Void, Never>?

  private enum ActivityFilter: String, CaseIterable, Identifiable {
    case all, needsYou, inProgress
    var id: String { rawValue }
    var title: String { self == .all ? "All" : self == .needsYou ? "Needs you" : "In progress" }
  }

  private var overview: ActivityOverview {
    ActivityOverview(
      conversations: store.conversations, pending: activity.isWaiting,
      generating: activity.isGenerating, unread: activity.hasCompletionUnread)
  }
  private var hermesThreads: [HermesThreadActivity] { hermesActivity?.activity?.threads ?? [] }
  private var needsYouCount: Int {
    overview.waiting.count + hermesThreads.filter { $0.state == HermesThreadActivity.waiting }.count
  }
  private var inProgressCount: Int {
    overview.running.count + hermesThreads.filter { $0.state == HermesThreadActivity.working }.count
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 22) {
          HStack {
            Menu {
              Button("Projects") { router.tab = .projects }
              if hermesActivity != nil { Button("Hermes") { router.tab = .hermes } }
            } label: {
              Image(systemName: "line.3.horizontal")
                .font(.body.weight(.semibold)).frame(width: 32, height: 32)
            }.tint(.primary)
            Text("Activity").font(.title3.weight(.bold))
            Spacer()
            Menu {
              Button("All activity") { filter = .all }
              Button("Needs you") { filter = .needsYou }
              Button("In progress") { filter = .inProgress }
              Divider()
              Button("Refresh", systemImage: "arrow.clockwise") {
                scheduleRefresh(force: true, immediately: true)
              }
            } label: {
              Image(systemName: "slider.horizontal.3")
                .font(.body.weight(.semibold)).frame(width: 32, height: 32)
            }
            .tint(.primary)
            .accessibilityLabel("Activity settings")
          }
          HStack {
            Text("All projects").font(.title2.weight(.bold))
            Spacer()
            Menu {
              Button("All activity") { filter = .all }
              Button("Needs you") { filter = .needsYou }
              Button("In progress") { filter = .inProgress }
            } label: {
              Label(filterLabel, systemImage: "slider.horizontal.3")
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .tint(.primary)
          }
          HStack(spacing: 0) {
            filterButton(.all, title: "All", count: 0, color: .clear)
            filterButton(.needsYou, title: "Needs you", count: needsYouCount, color: .orange)
            filterButton(.inProgress, title: "In progress", count: inProgressCount, color: .blue)
          }
          .padding(4)
          .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
          .accessibilityIdentifier("activity.filter")
          if let failureMessage {
            Label(failureMessage, systemImage: "exclamationmark.triangle.fill")
              .font(.subheadline.weight(.medium)).foregroundStyle(.orange)
          }
          if filter == .all || filter == .needsYou { approvals }
          if filter == .needsYou && needsYouCount == 0 && !isLoading {
            Text("Nothing needs approval").foregroundStyle(.secondary)
          }
          if filter == .all || filter == .inProgress { runningWork }
          if filter == .all { completedWork }
        }
        .padding(.horizontal, 16).padding(.bottom, 28)
      }
      .background(Color(.systemBackground))
      .toolbar(.hidden, for: .navigationBar)
      .overlay {
        if isLoading {
          ProgressView("Loading activity…")
        } else if failureMessage == nil && store.conversations.isEmpty && hermesThreads.isEmpty {
          ContentUnavailableView(
            "No activity yet", systemImage: "waveform.path.ecg",
            description: Text("Project work and Hermes threads will appear here."))
        }

      }
    }
    .task { await refresh(force: true) }
    .onDisappear { refreshTask?.cancel() }
    .onChange(of: activity.tracker.pending) {
      if !activity.pendingConversationIDs.isEmpty { scheduleRefresh(force: true) }
    }
    .onChange(of: model.realtimeStatus) {
      if model.realtimeStatus == .connected { scheduleRefresh(force: true) }
    }

  }

  private var filterLabel: String {
    switch filter {
    case .all: "All activity"
    case .needsYou: "Needs you"
    case .inProgress: "In progress"
    }
  }

  private func filterButton(_ value: ActivityFilter, title: String, count: Int, color: Color) -> some View {
    Button {
      withAnimation(.snappy(duration: 0.18)) { filter = value }
    } label: {
      HStack(spacing: 5) {
        if count > 0 { Circle().fill(color).frame(width: 6, height: 6) }
        Text(title).font(.subheadline.weight(.semibold))
        if count > 0 { Text(count, format: .number).font(.subheadline.weight(.bold)) }
      }
      .foregroundStyle(.primary)
      .lineLimit(1).minimumScaleFactor(0.78)
      .frame(maxWidth: .infinity, minHeight: 42)
      .background(filter == value ? Color(.systemBackground) : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
      .shadow(color: filter == value ? .black.opacity(0.06) : .clear, radius: 2, y: 1)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(count > 0 ? "\(title), \(count)" : title)
  }

  @ViewBuilder private var approvals: some View {
    let hermesWaiting = hermesThreads.filter { $0.state == HermesThreadActivity.waiting }
    if !overview.waiting.isEmpty || !hermesWaiting.isEmpty {
      VStack(alignment: .leading, spacing: 12) {
        Text("Needs you  \(needsYouCount)").font(.headline.weight(.bold))
        ForEach(overview.waiting) { conversation in
          let requests = confirmations[conversation.id] ?? []
          if requests.isEmpty {
            activityRow(conversation, icon: "hand.raised.fill", subtitle: "Review in chat")
          } else {
            ForEach(requests, id: \.id) { approvalCard(conversation, confirmation: $0) }
          }
        }
        ForEach(hermesWaiting, id: \.sessionId) { hermesRow($0, icon: "bolt.horizontal.circle") }
      }
    }
  }

  @ViewBuilder private var runningWork: some View {
    let hermesRunning = hermesThreads.filter { $0.state == HermesThreadActivity.working }
    if !overview.running.isEmpty || !hermesRunning.isEmpty {
      VStack(alignment: .leading, spacing: 5) {
        Text("In progress  \(overview.running.count + hermesRunning.count)").font(.headline.weight(.bold))
        ForEach(overview.running) {
          activityRow($0, icon: "circle.dotted", subtitle: projectName(for: $0))
        }
        ForEach(hermesRunning, id: \.sessionId) { hermesRow($0, icon: "circle.dotted") }
      }
    }
  }

  @ViewBuilder private var completedWork: some View {
    let hermesCompleted = hermesThreads.filter { $0.state == HermesThreadActivity.completed }
    if !overview.completed.isEmpty || !hermesCompleted.isEmpty {
      VStack(alignment: .leading, spacing: 5) {
        Text("Completed  \(overview.completed.count + hermesCompleted.count)").font(.headline.weight(.bold))
        ForEach(overview.completed) {
          activityRow($0, icon: "checkmark.circle", subtitle: projectName(for: $0))
        }
        ForEach(hermesCompleted, id: \.sessionId) { hermesRow($0, icon: "checkmark.circle") }
      }
    }
  }

  private func approvalCard(_ conversation: ConversationSummary, confirmation: PendingConfirmation)
    -> some View
  {
    VStack(alignment: .leading, spacing: 12) {
      originButton(projectName: projectName(for: conversation), title: displayName(conversation)) {
        open(conversation)
      }
      Divider()
      PendingDecisionCard(
        client: model.client, conversationID: conversation.id, confirmation: confirmation,
        source: conversation,
        onResolved: {
          confirmations[conversation.id] = nil
          scheduleRefresh(force: true, immediately: true)
        })
    }
    .padding(14)
    .background(LinearGradient(colors: [Color.orange.opacity(0.075), Color(.systemBackground)], startPoint: .top, endPoint: .center), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
    .overlay { RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(Color.orange.opacity(0.43)) }
    .accessibilityIdentifier(
      "activity.approval.\(conversation.id).\(confirmation.id)")
  }

  private func activityRow(_ conversation: ConversationSummary, icon: String, subtitle: String)
    -> some View
  {
    Button {
      open(conversation)
    } label: {
      HStack(spacing: 12) {
        Image(systemName: icon).foregroundStyle(icon == "circle.dotted" ? Brand.accent : .secondary)
          .frame(width: 22)
        VStack(alignment: .leading, spacing: 3) {
          Text(displayName(conversation)).font(.body.weight(.semibold)).lineLimit(1)
          Text(subtitle).font(.caption.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer()
        Text(lastUpdated(conversation), format: .relative(presentation: .named)).font(.caption)
          .foregroundStyle(.tertiary).lineLimit(1)
        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
      }.padding(.vertical, 11)
    }.buttonStyle(.plain)
      .accessibilityIdentifier("activity.chat.\(conversation.id)")
  }

  private func hermesRow(_ thread: HermesThreadActivity, icon: String) -> some View {
    Button {
      router.requestedHermesThread = thread
      router.tab = .hermes
    } label: {
      HStack(spacing: 12) {
        Image(systemName: icon).foregroundStyle(Brand.accent).frame(width: 22)
        VStack(alignment: .leading, spacing: 3) {
          Text(thread.title ?? "Hermes thread").font(.body.weight(.semibold)).lineLimit(1)
          Text(HermesNaming.prettify(thread.profile)).font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        }
        Spacer()
        Image(systemName: "arrow.up.forward.app").font(.caption.weight(.bold)).foregroundStyle(
          .tertiary)
      }.padding(.vertical, 11)
    }.buttonStyle(.plain).accessibilityIdentifier(
      "activity.hermes.\(thread.profile).\(thread.sessionId)")
  }

  private func originButton(projectName: String, title: String, action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      HStack(spacing: 10) {
        Image(systemName: "folder")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(Color(red: 0.41, green: 0.31, blue: 0.90))
          .frame(width: 34, height: 34)
          .background(Color(red: 0.41, green: 0.31, blue: 0.90).opacity(0.11), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        VStack(alignment: .leading, spacing: 2) {
          Text(projectName).font(.subheadline.weight(.bold))
          Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer()
        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
      }
    }.buttonStyle(.plain)
  }

  private func scheduleRefresh(force: Bool, immediately: Bool = false) {
    refreshTask?.cancel()
    refreshTask = Task {
      if !immediately { try? await Task.sleep(for: .milliseconds(450)) }
      guard !Task.isCancelled else { return }
      await refresh(force: force)
    }
  }

  private func refresh(force: Bool) async {
    guard let client = model.client else {
      isLoading = false
      failureMessage = "Connect to your Mac to load activity."
      return
    }
    failureMessage = nil
    do { try await store.refresh(client: client, includeSettings: false) } catch {
      if !Task.isCancelled {
        failureMessage = "Couldn’t refresh activity. Check the connection to your Mac."
      }
    }
    guard !Task.isCancelled else { return }
    let lists = await activity.reconcile(
      client: client, conversations: store.conversations, force: force)
    await activity.reconcileRunning(
      client: client, conversations: store.conversations, activeChatID: nil)
    guard !Task.isCancelled else { return }
    confirmations = lists.filter { !$0.value.isEmpty }
    if !activity.pendingConversationIDs.isSubset(of: Set(lists.keys)) {
      failureMessage = "Some decisions couldn’t load. Open the chat to review them."
    }
    isLoading = false
  }

  private func open(_ conversation: ConversationSummary) {
    router.open(
      .conversation(ChatReference(conversation, projectName: projectName(for: conversation))))
  }
  private func projectName(for conversation: ConversationSummary) -> String {
    store.section(containing: conversation.id)?.title ?? "Chats"
  }
  private func displayName(_ conversation: ConversationSummary) -> String {
    conversation.name.isEmpty ? "New chat" : ProductBranding.display(conversation.name)
  }
  private func lastUpdated(_ conversation: ConversationSummary) -> Date {
    Date(timeIntervalSince1970: TimeInterval(conversation.modifiedAt) / 1_000)
  }
}
