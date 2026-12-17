import CommandCenterCore
import Foundation
import Observation
import os

@MainActor
@Observable
final class AppModel {
    private static let log = Logger(subsystem: "org.urieloss.uriel", category: "sign-in")

    enum Phase: Equatable {
        case setup
        case connecting
        case signedOut
        case ready
    }

    enum RealtimeStatus: Equatable {
        case offline
        case connecting
        case connected
    }

    var phase: Phase = .setup
    var hostInput = ""
    var username = "admin"
    var password = ""
    /// The chat list, cached on disk per host.
    let store = ChatStore()
    let firstTurns = FirstTurnOutbox()

    // Bind a restored login to the account that received this token. Older
    // installs without a saved account ID get a separate credential scope.
    private func bindFirstTurns(host: URL, token: String?, userID: String? = nil) {
        let fingerprint = FirstTurnOutbox.fingerprint(token ?? "")
        let key = "firstTurn.user." + fingerprint
        if let userID { defaults.set(userID, forKey: key) }
        let identity = defaults.string(forKey: key).map { "user:" + $0 } ?? "session:" + fingerprint
        firstTurns.bind(host: host, identity: identity)
    }
    var errorMessage: String?
    var hostHealth: HealthResponse?
    var realtimeStatus: RealtimeStatus = .offline
    var realtimeRevision = 0
    /// Live frames, fanned out: the global feed for the Chats list and other
    /// app-wide screens, one feed per conversation for its chat screen.
    let realtimeHub = RealtimeEventHub()
    var lastConnectedAt: Date?
    /// The host's Grok Bot and Hermes switches; nil until the host answers.
    /// Never stored here as a choice: the host holds it, this only reflects it.
    private(set) var integrations: IntegrationsSettings?

    private(set) var client: CommandCenterAPIClient?
    private let defaults = UserDefaults.standard
    private let tokenStore = KeychainTokenStore()
    private static let launchedMarker = "didLaunchBefore"
    /// One client per host and sign-in, kept across backgrounding so its
    /// cursor resumes the stream (`resume_epoch` / `after_seq`).
    private var realtimeClient: HostRealtimeClient?
    private var realtimeTask: Task<Void, Never>?
    private var realtimeRefreshTask: Task<Void, Never>?

    func restore() async {
        // The Keychain outlives the app, the saved host does not: the first
        // launch after an install must not trust what an earlier install left.
        let savedHostPresent = !(defaults.string(forKey: "hostURL") ?? "").isEmpty
        if HostCredential.shouldClearOnLaunch(markerPresent: defaults.bool(forKey: Self.launchedMarker), savedHostPresent: savedHostPresent) {
            tokenStore.delete()
        }
        defaults.set(true, forKey: Self.launchedMarker)
        #if DEBUG
        DebugLaunch.seedCredentials(tokenStore: tokenStore)
        #endif
        // A token from before tokens named their host: bind it to the saved
        // host if that is still valid, else drop it.
        tokenStore.bindLegacyToken(savedHost: defaults.string(forKey: "hostURL"))
        guard let savedHost = defaults.string(forKey: "hostURL"), !savedHost.isEmpty else {
            phase = .setup
            return
        }
        hostInput = savedHost
        // Signed in before: open the chat list at once from the cache and
        // reach the host Mac in the background.
        if let host = try? HostURLPolicy.normalize(savedHost), let token = tokenStore.read(for: host) {
            let restored = CommandCenterAPIClient(baseURL: host, bearerToken: token, uploads: BackgroundUploads.transport)
            bindFirstTurns(host: host, token: token)
            client = restored
            store.restore(host: host)
            phase = .ready
            realtimeStatus = .connecting
            async let health = try? restored.health()
            await refresh()
            if let value = await health {
                hostHealth = value
                lastConnectedAt = Date()
            }
            if phase == .ready { startRealtime() }
            return
        }
        await connect(save: false)
    }

    /// The host's name alone, the key of what this phone keeps per host (no
    /// port, so what was kept before subtitles showed one is still found).
    var hostStorageKey: String { client?.baseURL.host() ?? hostInput }

    /// Host name for subtitles ("mac-mini.tailnet.ts.net"), with its port
    /// unless that is the scheme's default.
    var hostDisplayName: String {
        if let url = client?.baseURL { return HostURLPolicy.displayName(for: url) }
        if let url = try? HostURLPolicy.normalize(hostInput) { return HostURLPolicy.displayName(for: url) }
        return hostInput
    }

    func connect(save: Bool = true) async {
        phase = .connecting
        errorMessage = nil
        do {
            let host = try HostURLPolicy.normalize(hostInput)
            let token = tokenStore.read(for: host)
            let newClient = CommandCenterAPIClient(baseURL: host, bearerToken: token, uploads: BackgroundUploads.transport)
            hostHealth = try await newClient.health()
            lastConnectedAt = Date()
            bindFirstTurns(host: host, token: token)
            client = newClient
            store.restore(host: host)
            if save { defaults.set(host.absoluteString, forKey: "hostURL") }
            if token == nil {
                phase = .signedOut
            } else {
                await refresh()
                if phase == .ready { startRealtime() }
            }
        } catch {
            phase = .setup
            errorMessage = error.localizedDescription
        }
    }

    func signIn() async {
        guard let client else { return }
        phase = .connecting
        errorMessage = nil
        do {
            let response = try await client.login(username: username, password: password)
            try tokenStore.save(response.token, host: client.baseURL)
            bindFirstTurns(host: client.baseURL, token: response.token, userID: response.user.id)
            password = ""
            await refresh()
            if phase == .ready { startRealtime() }
        } catch {
            phase = .signedOut
            // The raw error (a Keychain OSStatus, say) goes to the log only:
            // its domain and code readable there, its text (which can name the
            // host or carry the host's answer) private.
            let raw = error as NSError
            Self.log.error("Sign-in failed: \(raw.domain, privacy: .public) \(raw.code, privacy: .public): \(String(describing: error), privacy: .private)")
            // Say what went wrong: 401 is a bad password, a transport failure
            // names the host, a Keychain failure is a plain sentence, and
            // anything else is the host's own error text.
            let message = SignInFailure.message(for: error, host: hostDisplayName)
            errorMessage = message.isEmpty ? nil : message
        }
    }

    /// Reload the chat list. `includeSettings` also reloads the web's project
    /// names, pins and order (skipped for live-event refreshes).
    func refresh(includeSettings: Bool = true) async {
        guard let client else { return }
        do {
            try await store.refresh(client: client, includeSettings: includeSettings)
            phase = .ready
            if store.error == nil {
                lastConnectedAt = Date()
                errorMessage = nil
            } else {
                errorMessage = store.error
            }
        } catch {
            tokenStore.delete()
            firstTurns.reset()
            discardRealtime()
            phase = .signedOut
            errorMessage = "Your host Mac session expired. Sign in again."
        }
    }

    /// Read the host's integration switches. A failure keeps what is shown.
    func loadIntegrations() async {
        guard let client, phase == .ready else { return }
        if let settings = try? await client.integrationsSettings() {
            integrations = settings
        }
    }

    /// Flip one switch on the host and show the host's answer. On failure the
    /// switches stay as the host last reported them.
    func setIntegrations(_ update: UpdateIntegrationsRequest) async {
        guard let client else { return }
        do {
            integrations = try await client.updateIntegrations(update)
        } catch {
            errorMessage = "Could not change the setting: \(error.localizedDescription)"
            await loadIntegrations()
        }
    }

    /// Sign out of this host but remember it.
    func signOut() {
        firstTurns.reset()
        discardRealtime()
        tokenStore.delete()
        store.clear()
        password = ""
        phase = client == nil ? .setup : .signedOut
    }

    func changeHost() {
        firstTurns.reset()
        discardRealtime()
        tokenStore.delete()
        store.clear()
        client = nil
        hostHealth = nil
        phase = .setup
    }

    func resumeRealtime() async {
        guard phase == .ready else { return }
        await refresh()
        guard phase == .ready else { return }
        startRealtime()
    }

    func suspendRealtime() {
        stopRealtime()
    }

    func reconnectNow() async {
        guard let client else {
            await connect(save: false)
            return
        }
        realtimeStatus = .connecting
        errorMessage = nil
        do {
            hostHealth = try await client.health()
            await refresh()
            guard phase == .ready else { return }
            lastConnectedAt = Date()
            startRealtime()
        } catch {
            realtimeStatus = .offline
            errorMessage = "host Mac unavailable: \(error.localizedDescription)"
        }
    }

    /// (Re)open the live stream. Reuses the host's client, so a resume after
    /// the background or a reconnect carries the last applied cursor; the
    /// client's `connect` replaces its previous stream itself.
    private func startRealtime() {
        guard let client else { return }
        cancelRealtimeTasks()

        let realtime: HostRealtimeClient
        if let existing = realtimeClient, existing.baseURL == client.baseURL {
            realtime = existing
        } else {
            discardRealtime()
            realtime = HostRealtimeClient(baseURL: client.baseURL)
            realtimeClient = realtime
        }
        // Not live until the host's `realtime.ready` handshake.
        realtimeStatus = .connecting
        realtimeTask = Task { [weak self] in
            let stream = await realtime.connect {
                try await client.webSocketToken()
            }
            for await signal in stream {
                guard !Task.isCancelled else { break }
                await self?.handleRealtime(signal)
            }
        }
    }

    /// Close the socket but keep the client and its cursor (backgrounding).
    /// Ending the loop over the stream stops that stream's socket; a stop
    /// arriving late cannot close a newer connection.
    private func stopRealtime() {
        cancelRealtimeTasks()
        realtimeStatus = .offline
    }

    /// Another host or identity (sign-out, expiry, host change): forget the
    /// client, its cursor and every buffered frame.
    private func discardRealtime() {
        integrations = nil
        stopRealtime()
        if let realtimeClient {
            Task { await realtimeClient.stop() }
        }
        realtimeClient = nil
        realtimeHub.reset()
    }

    private func cancelRealtimeTasks() {
        realtimeTask?.cancel()
        realtimeTask = nil
        realtimeRefreshTask?.cancel()
        realtimeRefreshTask = nil
    }

    private func handleRealtime(_ signal: RealtimeSignal) async {
        switch signal {
        case .connected:
            // Sent only after the host's `realtime.ready` handshake.
            realtimeStatus = .connected
            realtimeHub.handshakeCompleted()
            Task { await firstTurns.resumeAvailable(model: self) }
            lastConnectedAt = Date()
            errorMessage = nil
            Task { await loadIntegrations() }
        case .reconnected:
            // The host replays what was missed; a full resync happens only on
            // `.resyncRequired`.
            realtimeStatus = .connected
            realtimeHub.handshakeCompleted()
            Task { await firstTurns.resumeAvailable(model: self) }
            lastConnectedAt = Date()
            errorMessage = nil
            Task { await loadIntegrations() }
        case .resyncRequired:
            await refresh(includeSettings: false)
            realtimeRevision += 1
            await loadIntegrations()
        case let .event(event):
            if let change = IntegrationsSettings(event: event) {
                // The push carries no `isOwner` (it goes to every account), so
                // keep ours; with nothing known yet, ask the host for it.
                if let current = integrations {
                    integrations = current.updated(by: change)
                } else {
                    Task { await loadIntegrations() }
                }
                return
            }
            // A chat's streamed text goes only to that chat's feed, and Hermes
            // and Grok Bot frames only to their topic's feed; they do not wake
            // the list, other chats, or the debounced refresh.
            if realtimeHub.deliver(event).global {
                scheduleRealtimeRefresh(refreshSidebar: shouldRefreshSidebar(for: event.name))
            }
        case let .disconnected(message):
            realtimeStatus = .connecting
            errorMessage = "Live updates reconnecting: \(message)"
        case .authenticationRequired:
            tokenStore.delete()
            firstTurns.reset()
            discardRealtime()
            phase = .signedOut
            errorMessage = "Your host Mac session expired. Sign in again."
        }
    }

    /// Sequence of the newest frame in the global feed (everything except a
    /// chat's streamed text after the first delta of a turn).
    var realtimeEventSequence: Int { realtimeHub.globalSequence }

    /// Global frames after `sequence`, or nil when some were dropped.
    func realtimeEvents(after sequence: Int) -> [RealtimeDelivery]? {
        realtimeHub.globalEvents(after: sequence)
    }

    /// One conversation's frames. Observing its `sequence` wakes only that chat.
    func realtimeFeed(for conversationID: String) -> RealtimeConversationFeed {
        realtimeHub.feed(for: conversationID)
    }

    /// A Hermes or Grok Bot topic's frames (`hermes.*` except
    /// `activityChanged`, and `grokbot.*`). They never reach the global feed
    /// or the sidebar refresh.
    func realtimeFeed(for topic: RealtimeTopic) -> RealtimeFeed {
        realtimeHub.feed(for: topic)
    }

    /// Pushes are flowing: the host's `realtime.ready` handshake completed and
    /// the socket has not dropped since. Screens poll only while this is false.
    var realtimeLive: Bool { realtimeStatus == .connected }

    private func scheduleRealtimeRefresh(refreshSidebar: Bool) {
        realtimeRefreshTask?.cancel()
        realtimeRefreshTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(350))
            } catch {
                return
            }
            guard let self else { return }
            self.realtimeRevision += 1
            if refreshSidebar { await self.refresh(includeSettings: false) }
        }
    }

    private func shouldRefreshSidebar(for eventName: String) -> Bool {
        eventName.hasPrefix("conversation.") ||
            eventName.hasPrefix("team.") ||
            eventName == "runtime.statusChanged"
    }
}
