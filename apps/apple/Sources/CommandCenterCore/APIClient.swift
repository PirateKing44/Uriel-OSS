import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum APIClientError: LocalizedError, Equatable {
    case invalidResponse
    case unauthorized
    case server(status: Int, message: String)
    case missingData

    public var errorDescription: String? {
        switch self {
        case .invalidResponse: "The host Mac returned an invalid response."
        case .unauthorized: "Sign in to continue."
        case let .server(_, message): message
        case .missingData: "The host Mac returned an empty response."
        }
    }
}

public actor CommandCenterAPIClient {
    public nonisolated let baseURL: URL
    private let session: URLSession
    /// Sends upload bodies from files. The app passes a background session
    /// (`BackgroundUploadTransport`); by default it is `session`.
    private let uploads: any UploadTransport
    private var bearerToken: String?
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder
    // Native authentication uses an explicit bearer, never ambient session cookies.
    // The host also requires a double-submit CSRF pair, including for POST reads.
    private let csrfToken = UUID().uuidString + UUID().uuidString

    public init(baseURL: URL, session: URLSession = .shared, bearerToken: String? = nil, uploads: (any UploadTransport)? = nil) {
        self.baseURL = baseURL
        self.session = session
        self.uploads = uploads ?? SessionUploadTransport(session: session)
        self.bearerToken = bearerToken
        decoder = JSONDecoder()
        encoder = JSONEncoder()
    }

    public func setBearerToken(_ value: String?) {
        bearerToken = value
    }

    public func health() async throws -> HealthResponse {
        // Before sign-in, and to a host the user only typed: no bearer token.
        try await request(path: "/health", authenticated: false)
    }

    @discardableResult
    public func login(username: String, password: String) async throws -> LoginResponse {
        struct LoginBody: Encodable { let username: String; let password: String }
        let response: LoginResponse = try await request(
            path: "/login",
            method: "POST",
            body: encoder.encode(LoginBody(username: username, password: password)),
            authenticated: false
        )
        bearerToken = response.token
        return response
    }

    public func sidebar(limit: Int = 30) async throws -> SidebarResponse {
        try await sidebarPayload(limit: limit).sidebar
    }

    /// The sidebar plus the exact response body, so it can be cached and
    /// decoded again on the next launch.
    public func sidebarPayload(limit: Int = 30) async throws -> (sidebar: SidebarResponse, data: Data) {
        let data = try await requestData(path: "/api/sidebar?limit=\(limit)")
        return (try SidebarResponse.decodeEnvelope(data), data)
    }

    /// Client settings the web keeps on the host (`GET /api/settings/client`).
    /// The server splits `keys` on commas; missing keys are simply absent.
    public func clientSettings(keys: [String]) async throws -> [String: JSONValue] {
        var components = URLComponents()
        components.path = "/api/settings/client"
        components.queryItems = [URLQueryItem(name: "keys", value: keys.joined(separator: ","))]
        let path = components.percentEncodedPath + "?" + (components.percentEncodedQuery ?? "")
        let envelope: APIEnvelope<[String: JSONValue]> = try await request(path: path)
        guard envelope.success else {
            throw APIClientError.server(status: 200, message: envelope.message ?? "Request failed")
        }
        return envelope.data ?? [:]
    }

    /// The web's project list, names, pins and order.
    public func workspaceSettings() async throws -> WorkspaceSettings {
        WorkspaceSettings(values: try await clientSettings(keys: WorkspaceSettings.keys))
    }

    /// One client setting's latest value, for a read-modify-write.
    public func clientSetting(_ key: String) async throws -> JSONValue? {
        try await clientSettings(keys: [key])[key]
    }

    /// `PUT /api/settings/client {key: value}`, as `setClientBusinessSetting` writes.
    public func updateClientSettings(_ values: [String: JSONValue]) async throws {
        let response: APIEnvelope<JSONValue> = try await request(
            path: "/api/settings/client",
            method: "PUT",
            body: encoder.encode(values)
        )
        guard response.success else {
            throw APIClientError.server(status: 200, message: response.message ?? "Unable to save the setting.")
        }
    }

    /// Every unarchived chat, as the web sidebar loads them
    /// (`GET /api/conversations?limit=10000`), plus the raw body for the cache.
    public func conversationList(limit: Int = 10_000) async throws -> (conversations: [ConversationSummary], data: Data) {
        let data = try await requestData(path: "/api/conversations?limit=\(limit)")
        return (try Self.decodeConversationList(data), data)
    }

    public static func decodeConversationList(_ data: Data) throws -> [ConversationSummary] {
        struct Page: Decodable, Sendable {
            let items: [Lossy<ConversationSummary>]
        }
        let envelope = try JSONDecoder().decode(APIEnvelope<Page>.self, from: data)
        guard envelope.success, let page = envelope.data else { throw APIClientError.missingData }
        return page.items.compactMap(\.value)
    }

    /// Every unarchived Team (`GET /api/teams`), plus the raw body for the cache.
    public func teamList() async throws -> (teams: [TeamListItem], data: Data) {
        let data = try await requestData(path: "/api/teams")
        return (try Self.decodeTeamList(data), data)
    }

    public static func decodeTeamList(_ data: Data) throws -> [TeamListItem] {
        let envelope = try JSONDecoder().decode(APIEnvelope<[Lossy<TeamListItem>]>.self, from: data)
        guard envelope.success, let items = envelope.data else { throw APIClientError.missingData }
        return items.compactMap(\.value)
    }

    /// Runtime catalogs (models, modes, effort) for every agent.
    public func managedAgents() async throws -> [ManagedAgent] {
        let envelope: APIEnvelope<[Lossy<ManagedAgent>]> = try await request(path: "/api/agents/management")
        return try unwrap(envelope).compactMap(\.value)
    }

    /// An authenticated GET's raw body, for decoders kept beside their models.
    func rawGet(_ path: String) async throws -> Data {
        try await requestData(path: path)
    }

    /// An authenticated request's raw body, for feature files that decode their own shapes.
    func rawRequest(_ path: String, method: String, body: Data? = nil, timeout: TimeInterval = 20) async throws -> Data {
        try await requestData(path: path, method: method, body: body, timeout: timeout)
    }

    /// Probe one agent and return its refreshed catalog.
    public func healthCheckAgent(agentID: String) async throws -> ManagedAgent {
        let envelope: APIEnvelope<ManagedAgent> = try await request(
            path: "/api/agents/\(encodePath(agentID))/health-check",
            method: "POST",
            timeout: 60
        )
        return try unwrap(envelope)
    }

    /// An assistant's saved defaults and last picks.
    public func assistantDetail(assistantID: String) async throws -> AssistantDetail {
        let envelope: APIEnvelope<AssistantDetail> = try await request(
            path: "/api/assistants/\(encodePath(assistantID))?locale=\(NewChatRequestBody.locale)"
        )
        return try unwrap(envelope)
    }

    /// Create a chat with the web's New Chat body.
    public func createConversation(_ body: NewChatRequestBody) async throws -> CreatedConversation {
        try await createConversation(payload: encoder.encode(body), key: UUID().uuidString)
    }

    /// Recover a slow create with the exact bytes the host hashed on the first attempt.
    public func createConversation(payload: Data, key: String) async throws -> CreatedConversation {
        let envelope: APIEnvelope<CreatedConversation> = try await request(
            path: "/api/conversations", method: "POST", body: payload, idempotencyKey: key, timeout: 300
        )
        return try unwrap(envelope)
    }

    /// Create a Team with the web's New Team body.
    public func createTeam(_ body: NewTeamRequestBody) async throws -> TeamListItem {
        let envelope: APIEnvelope<TeamListItem> = try await request(
            path: "/api/teams",
            method: "POST",
            body: encoder.encode(body),
            timeout: 120
        )
        return try unwrap(envelope)
    }

    /// Add one agent to an existing team. The host creates its conversation.
    public func addTeamAgent(teamID: String, _ body: AddTeamAgentRequest) async throws -> TeamAgent {
        let envelope: APIEnvelope<TeamAgent> = try await request(
            path: "/api/teams/\(teamID)/agents",
            method: "POST",
            body: encoder.encode(body),
            timeout: 60
        )
        return try unwrap(envelope)
    }

    /// Whether a folder can host coding worktrees.
    public func repositoryStatus(path: String) async throws -> Bool {
        struct Body: Encodable { let path: String }
        struct Status: Decodable {
            let hasRepository: Bool
            enum CodingKeys: String, CodingKey { case hasRepository = "has_repository" }
        }
        let envelope: APIEnvelope<Status> = try await request(
            path: "/api/worktrees/repository-status",
            method: "POST",
            body: encoder.encode(Body(path: path))
        )
        return try unwrap(envelope).hasRepository
    }

    /// `git init` plus a first commit of the folder's files.
    public func initializeRepository(path: String) async throws {
        struct Body: Encodable { let path: String }
        let envelope: APIEnvelope<JSONValue> = try await request(
            path: "/api/worktrees/initialize-repository",
            method: "POST",
            body: encoder.encode(Body(path: path)),
            timeout: 120
        )
        guard envelope.success else {
            throw APIClientError.server(status: 200, message: envelope.message ?? "Could not create a Git repository.")
        }
    }

    public func archiveConversation(conversationID: String) async throws {
        try await sidebarAction("/api/sidebar/conversation/\(encodePath(conversationID))/archive", failure: "Unable to archive chat.")
    }

    public func unarchiveConversation(conversationID: String) async throws {
        try await sidebarAction("/api/sidebar/conversation/\(encodePath(conversationID))/unarchive", failure: "Unable to restore chat.")
    }

    /// Stop the agent's current turn. The server ignores a cancel whose turn id
    /// is not the active one, so without a known id this reads the live turn
    /// from the conversation's runtime first. Returns false when no turn is open.
    @discardableResult
    public func cancel(conversationID: String, turnID: String? = nil) async throws -> Bool {
        var turn = turnID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if turn?.isEmpty != false {
            turn = try await conversation(conversationID: conversationID).runtime?.turnID
        }
        guard let turn, !turn.isEmpty else { return false }
        struct CancelBody: Encodable {
            let turnID: String
            enum CodingKeys: String, CodingKey { case turnID = "turn_id" }
        }
        let envelope: APIEnvelope<CancelConversationResult> = try await request(
            path: "/api/conversations/\(encodePath(conversationID))/cancel",
            method: "POST",
            body: encoder.encode(CancelBody(turnID: turn))
        )
        guard envelope.success else {
            throw APIClientError.server(status: 200, message: envelope.message ?? "Unable to stop the agent.")
        }
        return true
    }

    private func sidebarAction(_ path: String, failure: String) async throws {
        let response: APIEnvelope<JSONValue> = try await request(path: path, method: "POST")
        guard response.success else {
            throw APIClientError.server(status: 200, message: response.message ?? failure)
        }
    }

    public func assistants() async throws -> [AssistantSummary] {
        let envelope: APIEnvelope<[AssistantSummary]> = try await request(path: "/api/assistants")
        return try unwrap(envelope)
    }

    public func createProjectConversation(
        workspace: String,
        assistantID: String,
        name: String? = nil
    ) async throws -> CreatedConversation {
        struct CreateBody: Encodable {
            struct Assistant: Encodable {
                let id: String
                let locale = "en"
            }

            struct Extra: Encodable {
                let workspace: String
                let customWorkspace = true
                let workspaceMode = "worktree"

                enum CodingKeys: String, CodingKey {
                    case workspace
                    case customWorkspace = "custom_workspace"
                    case workspaceMode = "workspace_mode"
                }
            }

            let name: String?
            let assistant: Assistant
            let extra: Extra
        }

        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let submissionKey = UUID().uuidString
        let envelope: APIEnvelope<CreatedConversation> = try await request(
            path: "/api/conversations",
            method: "POST",
            body: encoder.encode(
                CreateBody(
                    name: trimmedName?.isEmpty == false ? trimmedName : nil,
                    assistant: .init(id: assistantID),
                    extra: .init(workspace: workspace)
                )
            ),
            idempotencyKey: submissionKey
        )
        return try unwrap(envelope)
    }

    public func webSocketToken() async throws -> String {
        let response: WebSocketTokenResponse = try await request(path: "/api/ws-token")
        guard response.success, !response.token.isEmpty else { throw APIClientError.missingData }
        return response.token
    }

    /// The newest `limit` messages, or the page before `before` (a page's `oldestCursor`).
    public func messages(conversationID: String, limit: Int = 100, before: String? = nil) async throws -> MessagePage {
        let id = encodePath(conversationID)
        var query = "limit=\(limit)"
        if let before, let encoded = before.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            query += "&before=\(encoded)"
        }
        let envelope: APIEnvelope<MessagePage> = try await request(
            path: "/api/conversations/\(id)/messages?\(query)"
        )
        return try unwrap(envelope)
    }

    /// Fork a chat at a message (inclusive) into a new chat with the same
    /// workspace, agent and history (`POST /api/conversations/{id}/fork`).
    public func forkConversation(conversationID: String, messageID: String, name: String? = nil) async throws -> CreatedConversation {
        struct Body: Encodable {
            let messageID: String
            let name: String?
            enum CodingKeys: String, CodingKey {
                case messageID = "message_id"
                case name
            }
        }
        let envelope: APIEnvelope<CreatedConversation> = try await request(
            path: "/api/conversations/\(encodePath(conversationID))/fork",
            method: "POST",
            body: encoder.encode(Body(messageID: messageID, name: name))
        )
        return try unwrap(envelope)
    }

    public func conversation(conversationID: String) async throws -> ConversationDetail {
        let id = encodePath(conversationID)
        let envelope: APIEnvelope<ConversationDetail> = try await request(path: "/api/conversations/\(id)")
        return try unwrap(envelope)
    }

    public func availableSkills() async throws -> [AvailableSkill] {
        let envelope: APIEnvelope<[AvailableSkill]> = try await request(path: "/api/skills")
        return try unwrap(envelope)
    }

    /// Upload a file on the phone for the next message (`POST /api/fs/upload`).
    /// The file is streamed into a multipart body file and sent from there, so
    /// it is never held in memory; `fileURL` itself is left alone.
    public func uploadAttachment(
        fileURL: URL,
        fileName: String,
        mimeType: String,
        conversationID: String,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> ChatFileReference {
        let boundary = "CommandCenterBoundary-\(UUID().uuidString)"
        let fields = [(name: "file_name", value: fileName), (name: "conversation_id", value: conversationID)]
        let body = try await Task.detached(priority: .userInitiated) {
            try MultipartForm.writeBody(boundary: boundary, fileName: fileName, mimeType: mimeType, source: fileURL, fields: fields)
        }.value

        guard let url = URL(string: "/api/fs/upload", relativeTo: baseURL)?.absoluteURL else {
            try? FileManager.default.removeItem(at: body)
            throw APIClientError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // Up to 30 MB over cellular: five minutes, as Hermes uploads.
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        authenticate(&request)

        let (responseData, http) = try await uploads.upload(request, bodyFile: body, progress: progress)
        if http.statusCode == 401 { throw APIClientError.unauthorized }
        guard (200 ..< 300).contains(http.statusCode) else {
            throw APIClientError.server(
                status: http.statusCode,
                message: http.statusCode == 413 ? "The attachment is larger than 30 MB." : "Attachment upload failed."
            )
        }
        let envelope = try decoder.decode(APIEnvelope<String>.self, from: responseData)
        return .upload(path: try unwrap(envelope))
    }

    public func teamTasks(teamID: String) async throws -> [TeamTask] {
        let id = encodePath(teamID)
        let envelope: APIEnvelope<[TeamTask]> = try await request(path: "/api/teams/\(id)/tasks")
        return try unwrap(envelope)
    }

    public func team(teamID: String) async throws -> TeamDetail {
        let id = encodePath(teamID)
        let envelope: APIEnvelope<TeamDetail> = try await request(path: "/api/teams/\(id)")
        return try unwrap(envelope)
    }

    public func subteams(parentTeamID: String) async throws -> [SubteamSummary] {
        let id = encodePath(parentTeamID)
        let envelope: APIEnvelope<[SubteamSummary]> = try await request(path: "/api/teams/\(id)/subteams")
        return try unwrap(envelope)
    }

    public func createSubteam(parentTeamID: String, draft: SubteamDraft) async throws -> TeamDetail {
        guard draft.isValid else {
            throw APIClientError.server(status: 400, message: "Enter a subteam name and assignment within the size limits.")
        }
        let envelope: APIEnvelope<TeamDetail> = try await request(
            path: "/api/teams/\(encodePath(parentTeamID))/subteams",
            method: "POST",
            body: encoder.encode(draft),
            idempotencyKey: draft.requestID,
            timeout: 180
        )
        return try unwrap(envelope)
    }

    public func renameTeam(teamID: String, name: String) async throws {
        struct RenameBody: Encodable { let name: String }
        let response: APIEnvelope<JSONValue> = try await request(
            path: "/api/teams/\(encodePath(teamID))/name",
            method: "PATCH",
            body: encoder.encode(RenameBody(name: name.trimmingCharacters(in: .whitespacesAndNewlines)))
        )
        guard response.success else {
            throw APIClientError.server(status: 200, message: response.message ?? "Unable to rename team.")
        }
    }

    public func setTeamPinned(teamID: String, pinned: Bool) async throws {
        let response: APIEnvelope<JSONValue> = try await request(
            path: "/api/order/pinned/team/\(encodePath(teamID))",
            method: pinned ? "PUT" : "DELETE"
        )
        guard response.success else {
            throw APIClientError.server(status: 200, message: response.message ?? "Unable to update team pin.")
        }
    }

    public func archiveTeam(teamID: String) async throws {
        let response: APIEnvelope<JSONValue> = try await request(
            path: "/api/sidebar/team/\(encodePath(teamID))/archive",
            method: "POST"
        )
        guard response.success else {
            throw APIClientError.server(status: 200, message: response.message ?? "Unable to archive team.")
        }
    }

    @discardableResult
    /// Team-owned conversations only take messages through the Team API: the
    /// lead through the team, any other member through its slot.
    public func sendTeamMessage(
        teamID: String,
        content: String,
        slotID: String? = nil,
        files: [ChatFileReference] = [],
        submissionKey: String? = nil
    ) async throws -> TeamMessageAck {
        struct SendBody: Encodable {
            let content: String
            let files: [ChatFileReference]
        }
        let team = encodePath(teamID)
        let path: String
        if let slotID {
            path = "/api/teams/\(team)/agents/\(encodePath(slotID))/messages"
        } else {
            path = "/api/teams/\(team)/messages"
        }
        let envelope: APIEnvelope<TeamMessageAck> = try await request(
            path: path,
            method: "POST",
            body: encoder.encode(SendBody(content: content, files: files)),
            idempotencyKey: submissionKey ?? UUID().uuidString
        )
        return try unwrap(envelope)
    }

    public func worktreeRecovery() async throws -> WorktreeRecovery {
        let envelope: APIEnvelope<WorktreeRecovery> = try await request(path: "/api/worktrees/recovery")
        return try unwrap(envelope)
    }

    public func worktreeChanges(projectID: String, conversationID: String) async throws -> WorktreeChanges {
        let project = encodePath(projectID)
        let conversation = encodePath(conversationID)
        let envelope: APIEnvelope<WorktreeChanges> = try await request(
            path: "/api/projects/\(project)/worktrees/\(conversation)/changes"
        )
        return try unwrap(envelope)
    }

    public func project(projectID: String) async throws -> ProjectDetail {
        let project = encodePath(projectID)
        let envelope: APIEnvelope<ProjectDetail> = try await request(path: "/api/projects/\(project)")
        return try unwrap(envelope)
    }

    public func projectDirectory(peID: String, relativePath: String = "") async throws -> [ProjectFileNode] {
        struct DirectoryBody: Encodable {
            let peID: String
            let relativePath: String

            enum CodingKeys: String, CodingKey {
                case peID = "pe_id"
                case relativePath = "relative_path"
            }
        }
        let envelope: APIEnvelope<[ProjectFileNode]> = try await request(
            path: "/api/fs/project-dir",
            method: "POST",
            body: encoder.encode(DirectoryBody(peID: peID, relativePath: relativePath))
        )
        return try unwrap(envelope)
    }

    public func projectFileContent(peID: String, relativePath: String) async throws -> String {
        try await fileContent(file: .project(peID: peID, relativePath: relativePath))
    }

    public func fileContent(file: ChatFileReference, encoding: String = "utf8") async throws -> String {
        struct ReadBody: Encodable {
            let file: ChatFileReference
            let encoding: String
        }
        let envelope: APIEnvelope<String> = try await request(
            path: "/api/fs/content",
            method: "POST",
            body: encoder.encode(ReadBody(file: file, encoding: encoding))
        )
        return try unwrap(envelope)
    }

    /// Browse the host filesystem using the same endpoint as the WebUI picker.
    public func remoteDirectory(path: String) async throws -> [RemoteFileNode] {
        struct DirectoryBody: Encodable { let dir: String; let root: String }
        let envelope: APIEnvelope<[RemoteFileNode]> = try await request(
            path: "/api/fs/dir", method: "POST",
            body: encoder.encode(DirectoryBody(dir: path, root: path))
        )
        return try unwrap(envelope)
    }

    public func attachProjectFolder(projectID: String, path: String) async throws -> ProjectExplorerEntry {
        guard path.hasPrefix("/") else {
            throw APIClientError.server(status: 400, message: "Enter an absolute folder path on the host Mac.")
        }
        struct AttachBody: Encodable { let uri: String }
        let envelope: APIEnvelope<ProjectExplorerEntry> = try await request(
            path: "/api/projects/\(encodePath(projectID))/folders", method: "POST",
            body: encoder.encode(AttachBody(uri: URL(fileURLWithPath: path, isDirectory: true).absoluteString))
        )
        return try unwrap(envelope)
    }

    /// An authenticated `GET /api/fs/stream` for a host file. The route is a
    /// range server, so `AVURLAsset` can stream from it with these headers
    /// (`allHTTPHeaderFields`), as Hermes video does.
    public func streamRequest(file: ChatFileReference) throws -> URLRequest {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: true)!
        components.path = "/api/fs/stream"
        switch file {
        case let .project(peID, relativePath):
            components.queryItems = [
                .init(name: "kind", value: "project"), .init(name: "pe_id", value: peID),
                .init(name: "relative_path", value: relativePath),
            ]
        case let .local(path):
            components.queryItems = [.init(name: "kind", value: "local"), .init(name: "path", value: path)]
        case let .upload(path):
            components.queryItems = [.init(name: "kind", value: "upload"), .init(name: "path", value: path)]
        }
        guard let url = components.url else { throw APIClientError.invalidResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        authenticate(&request)
        return request
    }

    /// Download a temporary preview copy; authoritative files stay on the host.
    public func downloadFile(file: ChatFileReference, name: String) async throws -> URL {
        try await download(streamRequest(file: file), name: name, failure: "The file could not be downloaded from the host Mac.")
    }

    /// Download `request` to `<tmp>/Uriel-preview-<uuid>/<name>`. The caller
    /// owns the file (and may move it, as the media cache does).
    private func download(_ request: URLRequest, name: String, failure: String) async throws -> URL {
        let (temporaryURL, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        guard let http = response as? HTTPURLResponse else { throw APIClientError.invalidResponse }
        if http.statusCode == 401 { throw APIClientError.unauthorized }
        guard (200 ..< 300).contains(http.statusCode) else {
            let message = (try? decoder.decode(ServerError.self, from: Data(contentsOf: temporaryURL)).error) ?? failure
            throw APIClientError.server(status: http.statusCode, message: message)
        }
        try Task.checkCancellation()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Uriel-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeName = URL(fileURLWithPath: name).lastPathComponent
        let destination = directory.appendingPathComponent(safeName.isEmpty || safeName == "." || safeName == ".." ? "File" : safeName)
        do {
            try FileManager.default.moveItem(at: temporaryURL, to: destination)
            return destination
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    public func integrationHistory(projectID: String) async throws -> [IntegrationReceipt] {
        let project = encodePath(projectID)
        let envelope: APIEnvelope<[IntegrationReceipt]> = try await request(
            path: "/api/projects/\(project)/integrations"
        )
        return try unwrap(envelope)
    }

    public func reviewIntegration(
        projectID: String,
        sourceConversationID: String,
        targetConversationID: String?
    ) async throws -> IntegrationPreview {
        struct ReviewBody: Encodable {
            let sourceConversationID: String
            let targetConversationID: String?

            enum CodingKeys: String, CodingKey {
                case sourceConversationID = "source_conversation_id"
                case targetConversationID = "target_conversation_id"
            }
        }
        let project = encodePath(projectID)
        let envelope: APIEnvelope<IntegrationPreview> = try await request(
            path: "/api/projects/\(project)/integrations/review",
            method: "POST",
            body: encoder.encode(
                ReviewBody(
                    sourceConversationID: sourceConversationID,
                    targetConversationID: targetConversationID
                )
            ),
            idempotencyKey: UUID().uuidString
        )
        return try unwrap(envelope)
    }

    public func approveIntegration(projectID: String, integrationID: String) async throws -> IntegrationReceipt {
        struct ApprovalBody: Encodable { let approved = true }
        let project = encodePath(projectID)
        let integration = encodePath(integrationID)
        let envelope: APIEnvelope<IntegrationReceipt> = try await request(
            path: "/api/projects/\(project)/integrations/\(integration)/approve",
            method: "POST",
            body: encoder.encode(ApprovalBody()),
            idempotencyKey: UUID().uuidString
        )
        return try unwrap(envelope)
    }

    public func confirmations(conversationID: String) async throws -> [PendingConfirmation] {
        let id = encodePath(conversationID)
        let envelope: APIEnvelope<[PendingConfirmation]> = try await request(
            path: "/api/conversations/\(id)/confirmations"
        )
        return try unwrap(envelope)
    }

    public func ensureRuntime(conversationID: String) async throws -> RuntimeConfiguration {
        let id = encodePath(conversationID)
        let envelope: APIEnvelope<RuntimeConfiguration> = try await request(
            path: "/api/conversations/\(id)/runtime/ensure",
            method: "POST"
        )
        return try unwrap(envelope)
    }

    public func setConfigOption(
        conversationID: String,
        optionID: String,
        value: String
    ) async throws -> SetConfigOptionResult {
        struct SetBody: Encodable { let value: String }
        let conversation = encodePath(conversationID)
        let option = encodePath(optionID)
        let envelope: APIEnvelope<SetConfigOptionResult> = try await request(
            path: "/api/conversations/\(conversation)/config-options/\(option)",
            method: "PUT",
            body: encoder.encode(SetBody(value: value))
        )
        return try unwrap(envelope)
    }

    public func confirm(
        conversationID: String,
        confirmation: PendingConfirmation,
        value: JSONValue,
        alwaysAllow: Bool = false
    ) async throws {
        struct ConfirmBody: Encodable {
            let msgID: String
            let data: JSONValue
            let alwaysAllow: Bool

            enum CodingKeys: String, CodingKey {
                case data
                case msgID = "msg_id"
                case alwaysAllow = "always_allow"
            }
        }

        let conversation = encodePath(conversationID)
        let call = encodePath(confirmation.callID)
        let response: SuccessResponse = try await request(
            path: "/api/conversations/\(conversation)/confirmations/\(call)/confirm",
            method: "POST",
            body: encoder.encode(
                ConfirmBody(
                    msgID: "confirmation:\(confirmation.id)",
                    data: value,
                    alwaysAllow: alwaysAllow
                )
            )
        )
        guard response.success else { throw APIClientError.server(status: 200, message: "Approval failed") }
    }

    public func answerQuestions(
        conversationID: String,
        requestID: String,
        answers: [AskQuestionAnswer]
    ) async throws {
        struct AnswerBody: Encodable { let answers: [AskQuestionAnswer] }
        guard !answers.isEmpty else { throw APIClientError.missingData }
        try await sendAskResponse(
            conversationID: conversationID,
            requestID: requestID,
            body: encoder.encode(AnswerBody(answers: answers))
        )
    }

    public func declineQuestions(conversationID: String, requestID: String) async throws {
        struct DeclineBody: Encodable { let decline = true }
        try await sendAskResponse(
            conversationID: conversationID,
            requestID: requestID,
            body: encoder.encode(DeclineBody())
        )
    }

    @discardableResult
    public func sendMessage(
        conversationID: String,
        content: String,
        files: [ChatFileReference] = [],
        injectSkills: [String] = [],
        submissionKey: String? = nil
    ) async throws -> SendMessageResponse {
        try await sendMessage(
            conversationID: conversationID,
            payload: Self.messagePayload(content: content, files: files, injectSkills: injectSkills),
            key: submissionKey ?? UUID().uuidString
        )
    }

    public nonisolated static func messagePayload(content: String, files: [ChatFileReference], injectSkills: [String]) throws -> Data {
        struct SendBody: Encodable {
            let content: String
            let files: [ChatFileReference]
            let sessions: [String] = []
            let injectSkills: [String]
            let hidden = false

            enum CodingKeys: String, CodingKey {
                case content, files, sessions, hidden
                case injectSkills = "inject_skills"
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(SendBody(content: content, files: files, injectSkills: injectSkills))
    }

    public func sendMessage(conversationID: String, payload: Data, key: String) async throws -> SendMessageResponse {
        let id = encodePath(conversationID)
        let envelope: APIEnvelope<SendMessageResponse> = try await request(
            path: "/api/conversations/\(id)/messages",
            method: "POST",
            body: payload,
            idempotencyKey: key
        )
        return try unwrap(envelope)
    }

    // MARK: Export and Open in (`aionui-conversation` routes)

    /// The conversation rendered as Markdown by the host.
    public func exportMarkdown(conversationID: String) async throws -> String {
        let envelope: APIEnvelope<MarkdownExport> = try await request(
            path: "/api/conversations/\(encodePath(conversationID))/export?format=markdown", timeout: 60
        )
        return try unwrap(envelope).markdown
    }

    /// Download the conversation ZIP (Markdown and attachments) into a fresh temporary
    /// folder and return its URL, ready for the share sheet. The caller removes the folder.
    public func exportZip(conversationID: String) async throws -> URL {
        guard let url = URL(string: "/api/conversations/\(encodePath(conversationID))/export?format=zip", relativeTo: baseURL)?.absoluteURL else {
            throw APIClientError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 180
        authenticate(&request)
        let (temporaryURL, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        guard let http = response as? HTTPURLResponse else { throw APIClientError.invalidResponse }
        if http.statusCode == 401 { throw APIClientError.unauthorized }
        guard (200 ..< 300).contains(http.statusCode) else {
            throw APIClientError.server(status: http.statusCode, message: "Export failed: HTTP \(http.statusCode)")
        }
        try Task.checkCancellation()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Uriel-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(
            ConversationExport.zipFileName(fromDisposition: http.value(forHTTPHeaderField: "Content-Disposition"))
        )
        do {
            try FileManager.default.moveItem(at: temporaryURL, to: destination)
            return destination
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    /// Applications installed on the host Mac (not on the phone), in the host's menu order.
    public func openInApps() async throws -> [OpenInApps.App] {
        struct Body: Decodable { let apps: [String] }
        let envelope: APIEnvelope<Body> = try await request(path: "/api/open-in/apps")
        return OpenInApps.nameable(try unwrap(envelope).apps)
    }

    /// One application's icon (PNG) as the host extracted it; throws when the host has none.
    public func openInAppIcon(appID: String) async throws -> Data {
        try await requestData(path: "/api/open-in/icons/\(encodePath(appID))")
    }

    /// Open the conversation's folder in `appID` on the host Mac.
    public func openInApp(conversationID: String, appID: String) async throws {
        struct Body: Encodable { let app: String }
        let response: SuccessResponse = try await request(
            path: "/api/conversations/\(encodePath(conversationID))/open-in", method: "POST", body: encoder.encode(Body(app: appID))
        )
        guard response.success else { throw APIClientError.server(status: 200, message: "The application failed to open.") }
    }

    // MARK: Usage (`aionui-usage` routes)

    public func usageSummary(_ input: UsageSummaryInput) async throws -> UsageSummary {
        let envelope: APIEnvelope<UsageSummary> = try await request(
            path: "/api/usage/summary", method: "POST", body: encoder.encode(input), timeout: 60
        )
        return try unwrap(envelope)
    }

    public func usageLimits() async throws -> [ProviderUsageLimitsEntry] {
        let envelope: APIEnvelope<UsageLimitsResponse> = try await request(path: "/api/usage/limits", timeout: 40)
        return try unwrap(envelope).providers
    }

    // MARK: Pull requests (`aionui-forge` routes)

    private func pullRequestsPath(_ conversationID: String) -> String {
        "/api/conversations/\(encodePath(conversationID))/pull-requests"
    }

    public func pullRequests(conversationID: String) async throws -> [PullRequestLink] {
        let envelope: APIEnvelope<PullRequestListResponse> = try await request(path: pullRequestsPath(conversationID))
        return try unwrap(envelope).pullRequests
    }

    /// Add a pull request by pasted URL.
    public func trackPullRequest(conversationID: String, url: String) async throws -> PullRequestLink {
        struct Body: Encodable { let url: String }
        let envelope: APIEnvelope<PullRequestLink> = try await request(
            path: pullRequestsPath(conversationID), method: "POST", body: encoder.encode(Body(url: url))
        )
        return try unwrap(envelope)
    }

    public func refreshPullRequest(conversationID: String, id: String) async throws {
        try await pullRequestAction(conversationID: conversationID, id: id, action: "refresh")
    }

    /// Remove a pull request from this chat.
    public func dismissPullRequest(conversationID: String, id: String) async throws {
        try await pullRequestAction(conversationID: conversationID, id: id, action: "dismiss")
    }

    /// One user tap; the host never marks a pull request ready on its own.
    public func markPullRequestReady(conversationID: String, id: String) async throws -> PullRequestLink {
        let envelope: APIEnvelope<PullRequestLink> = try await request(
            path: "\(pullRequestsPath(conversationID))/\(encodePath(id))/ready", method: "POST", body: Data("{}".utf8)
        )
        return try unwrap(envelope)
    }

    /// One user tap; `headSha` is the commit the user saw. The host answers 409
    /// (`forge_stale`) when the head moved since, and that error is thrown as is.
    public func mergePullRequest(conversationID: String, id: String, method: MergeMethod, headSha: String) async throws -> PullRequestLink {
        struct Body: Encodable { let method: MergeMethod; let headSha: String }
        let envelope: APIEnvelope<PullRequestLink> = try await request(
            path: "\(pullRequestsPath(conversationID))/\(encodePath(id))/merge", method: "POST",
            body: encoder.encode(Body(method: method, headSha: headSha))
        )
        return try unwrap(envelope)
    }

    private func pullRequestAction(conversationID: String, id: String, action: String) async throws {
        let response: SuccessResponse = try await request(
            path: "\(pullRequestsPath(conversationID))/\(encodePath(id))/\(action)", method: "POST", body: Data("{}".utf8)
        )
        guard response.success else { throw APIClientError.server(status: 200, message: "The host refused the request.") }
    }

    private func unwrap<Value>(_ envelope: APIEnvelope<Value>) throws -> Value {
        guard envelope.success else {
            throw APIClientError.server(status: 200, message: envelope.message ?? "Request failed")
        }
        guard let data = envelope.data else { throw APIClientError.missingData }
        return data
    }

    private func encodePath(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))) ?? value
    }

    private func authenticate(_ request: inout URLRequest, authenticated: Bool = true) {
        request.httpShouldHandleCookies = false
        request.setValue("aionui-csrf-token=\(csrfToken)", forHTTPHeaderField: "Cookie")
        request.setValue(csrfToken, forHTTPHeaderField: "x-csrf-token")
        if authenticated, let bearerToken {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
    }

    private func sendAskResponse(conversationID: String, requestID: String, body: Data) async throws {
        let conversation = encodePath(conversationID)
        let requestID = encodePath(requestID)
        let response: SuccessResponse = try await request(
            path: "/api/conversations/\(conversation)/asks/\(requestID)/answer",
            method: "POST",
            body: body
        )
        guard response.success else { throw APIClientError.server(status: 200, message: "Answer failed") }
    }

    // MARK: - Grok Bots
    //
    // Grok Bot is a separate desktop app; these endpoints read its replica and,
    // for create/send, drive its own UI through the host. Anything that touches the
    // app is slower than a normal write and gets a matching timeout.

    /// Whether the app is running with a control channel, plus the remedy when not.
    public func grokBotStatus() async throws -> GrokBotStatus {
        let envelope: APIEnvelope<GrokBotStatus> = try await request(path: "/api/grokbot/status")
        return try unwrap(envelope)
    }

    /// Grok Bot's own sidebar: sections, bots, previews and unread counts.
    public func grokBotRoster() async throws -> GrokBotRoster {
        let envelope: APIEnvelope<GrokBotRoster> = try await request(path: "/api/grokbot/roster")
        return try unwrap(envelope)
    }

    public func grokBotTranscript(agentID: String) async throws -> GrokBotTranscript {
        let envelope: APIEnvelope<GrokBotTranscript> = try await request(
            path: "/api/grokbot/agents/\(encodePath(agentID))/transcript"
        )
        return try unwrap(envelope)
    }

    /// Send into the real bot. `landed` is only true once the host has watched the
    /// message arrive in Grok Bot's transcript, so budget for a slow round-trip.
    @discardableResult
    /// `replyTo` answers that entry through Grok Bot's own Reply
    /// (`GrokBotSendMessageRequest.reply_to`, `replyTo` on the wire).
    public func sendGrokBotMessage(agentID: String, text: String, replyTo: String? = nil) async throws -> GrokBotSendResult {
        let envelope: APIEnvelope<GrokBotSendResult> = try await request(
            path: "/api/grokbot/agents/\(encodePath(agentID))/message",
            method: "POST",
            body: encoder.encode(GrokBotSendBody(text: text, replyTo: replyTo)),
            idempotencyKey: UUID().uuidString,
            timeout: 60
        )
        return try unwrap(envelope)
    }

    /// Create a bot by driving Grok Bot's own New Bot dialog.
    public func createGrokBot(name: String, sectionID: String? = nil) async throws -> GrokBotCreateResult {
        struct Body: Encodable {
            let name: String
            let sectionID: String?

            enum CodingKeys: String, CodingKey {
                case name
                case sectionID = "sectionId"
            }
        }
        let envelope: APIEnvelope<GrokBotCreateResult> = try await request(
            path: "/api/grokbot/agents",
            method: "POST",
            body: encoder.encode(Body(name: name, sectionID: sectionID)),
            idempotencyKey: UUID().uuidString,
            timeout: 60
        )
        return try unwrap(envelope)
    }

    /// Clear a bot's unread badge; false means Grok Bot has not caught up yet.
    @discardableResult
    public func markGrokBotRead(agentID: String) async throws -> Bool {
        let envelope: APIEnvelope<GrokBotReadResult> = try await request(
            path: "/api/grokbot/agents/\(encodePath(agentID))/read",
            method: "POST",
            timeout: 60
        )
        return try unwrap(envelope).performed
    }

    /// Relaunch the app with its debugger socket so the host can drive it.
    @discardableResult
    public func enableGrokBotControl() async throws -> GrokBotControl {
        let envelope: APIEnvelope<GrokBotControlAction> = try await request(
            path: "/api/grokbot/control/enable",
            method: "POST",
            timeout: 120
        )
        return try unwrap(envelope).control
    }

    /// Raise the Grok Bot window so the user can take over.
    @discardableResult
    public func openGrokBotWindow() async throws -> GrokBotControl {
        let envelope: APIEnvelope<GrokBotControlAction> = try await request(
            path: "/api/grokbot/control/open-window",
            method: "POST",
            timeout: 60
        )
        return try unwrap(envelope).control
    }

    /// An authenticated GET for a file on a Grok Bot message
    /// (`GET /api/grokbot/agents/{id}/messages/{entry}/files/{index}`). The host
    /// reads it through the app, so this is slow the first time; the media
    /// cache keeps it after that.
    public func grokBotFileRequest(agentID: String, entryID: String, index: Int) throws -> URLRequest {
        guard index >= 0,
              let url = URL(string: GrokBotPaths.file(agentID: agentID, entryID: entryID, index: index), relativeTo: baseURL)?.absoluteURL
        else { throw APIClientError.invalidResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = 90
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        authenticate(&request)
        return request
    }

    /// Download a Grok Bot attachment to a temporary file named like the original.
    public func downloadGrokBotFile(agentID: String, entryID: String, index: Int, name: String) async throws -> URL {
        try await download(
            grokBotFileRequest(agentID: agentID, entryID: entryID, index: index), name: name,
            failure: "Grok Bot didn't hand this file over."
        )
    }

    /// Toggle the user's `emoji` on a message through the app's own menu
    /// (`POST .../messages/{entry}/reaction`). Like a send, `landed` is only true
    /// once the replica shows the change.
    public func reactGrokBotMessage(agentID: String, entryID: String, emoji: String) async throws -> GrokBotReactResult {
        let envelope: APIEnvelope<GrokBotReactResult> = try await request(
            path: GrokBotPaths.reaction(agentID: agentID, entryID: entryID),
            method: "POST",
            body: encoder.encode(GrokBotReactRequest(emoji: emoji)),
            timeout: 60
        )
        return try unwrap(envelope)
    }

    // MARK: - Hermes
    //
    // Hermes Agent runs on the host Mac; every call goes to the Uriel host, never
    // to Hermes. Ids are percent-encoded as path segments (`HermesPaths`).

    public func hermesStatus() async throws -> HermesStatus {
        let envelope: APIEnvelope<HermesStatus> = try await request(path: "/api/hermes/status")
        return try unwrap(envelope)
    }

    /// Starting a gateway can take about 90 seconds.
    public func startHermesAgent(profile: String) async throws -> HermesStartAgentResponse {
        let envelope: APIEnvelope<HermesStartAgentResponse> = try await request(
            path: "\(HermesPaths.agent(profile))/start", method: "POST", idempotencyKey: UUID().uuidString, timeout: 150
        )
        return try unwrap(envelope)
    }

    public func hermesThreads(profile: String, query: String? = nil, cursor: String? = nil, limit: Int? = nil) async throws -> HermesThreadsResponse {
        let suffix = HermesPaths.query([("query", query), ("cursor", cursor), ("limit", limit.map(String.init))])
        let envelope: APIEnvelope<HermesThreadsResponse> = try await request(path: "\(HermesPaths.agent(profile))/threads\(suffix)")
        return try unwrap(envelope)
    }

    public func createHermesThread(profile: String, title: String? = nil) async throws -> HermesThread {
        struct Body: Encodable { let title: String? }
        let envelope: APIEnvelope<HermesThread> = try await request(
            path: "\(HermesPaths.agent(profile))/threads", method: "POST",
            body: encoder.encode(Body(title: title)), idempotencyKey: UUID().uuidString, timeout: 60
        )
        return try unwrap(envelope)
    }

    public func hermesCommands(profile: String) async throws -> HermesCommandsResponse {
        let envelope: APIEnvelope<HermesCommandsResponse> = try await request(path: "\(HermesPaths.agent(profile))/commands")
        return try unwrap(envelope)
    }

    /// Newest page first when `cursor` is nil; rows come back oldest-first.
    public func hermesTranscript(profile: String, sessionID: String, cursor: String? = nil, limit: Int? = nil) async throws -> HermesTranscriptResponse {
        let suffix = HermesPaths.query([("cursor", cursor), ("limit", limit.map(String.init))])
        let envelope: APIEnvelope<HermesTranscriptResponse> = try await request(
            path: "\(HermesPaths.thread(profile, sessionID))/transcript\(suffix)"
        )
        return try unwrap(envelope)
    }

    /// Attach the host to the thread so its live turns are buffered for `events`.
    public func openHermesThread(profile: String, sessionID: String) async throws -> HermesOpenThreadResponse {
        let envelope: APIEnvelope<HermesOpenThreadResponse> = try await request(
            path: "\(HermesPaths.thread(profile, sessionID))/open", method: "POST", timeout: 60
        )
        return try unwrap(envelope)
    }

    public func hermesEvents(profile: String, sessionID: String, after: Int) async throws -> HermesEventsResponse {
        let envelope: APIEnvelope<HermesEventsResponse> = try await request(
            path: "\(HermesPaths.thread(profile, sessionID))/events?after=\(after)"
        )
        return try unwrap(envelope)
    }

    /// `clientId` is the idempotency key: a retried send is not admitted twice.
    /// `text` may be empty when `attachmentIds` is not.
    @discardableResult
    public func sendHermesMessage(
        profile: String, sessionID: String, text: String, attachmentIds: [String] = [], clientID: String = UUID().uuidString
    ) async throws -> HermesSendResult {
        let envelope: APIEnvelope<HermesSendResult> = try await request(
            path: "\(HermesPaths.thread(profile, sessionID))/message", method: "POST",
            body: encoder.encode(HermesSendBody(text: text, clientId: clientID, attachmentIds: attachmentIds)),
            idempotencyKey: clientID, timeout: 60
        )
        return try unwrap(envelope)
    }

    /// Stage a file on the host for the next message. `progress` reports 0...1.
    /// Sent from a body file, like `uploadAttachment`; `fileURL` is left alone.
    public func uploadHermesAttachment(
        profile: String, fileURL: URL, fileName: String, mimeType: String,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> HermesAttachment {
        let boundary = "CommandCenterBoundary-\(UUID().uuidString)"
        let body = try await Task.detached(priority: .userInitiated) {
            try MultipartForm.writeBody(boundary: boundary, fileName: fileName, mimeType: mimeType, source: fileURL)
        }.value
        guard let url = URL(string: "\(HermesPaths.agent(profile))/attachments", relativeTo: baseURL)?.absoluteURL else {
            try? FileManager.default.removeItem(at: body)
            throw APIClientError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        authenticate(&request)
        let (responseData, http) = try await uploads.upload(request, bodyFile: body, progress: progress)
        if http.statusCode == 401 { throw APIClientError.unauthorized }
        guard (200 ..< 300).contains(http.statusCode) else {
            let message = (try? decoder.decode(ServerError.self, from: responseData).error)
                ?? (http.statusCode == 413 ? "That file is too large." : "Upload failed.")
            throw APIClientError.server(status: http.statusCode, message: message)
        }
        return try unwrap(decoder.decode(APIEnvelope<HermesAttachment>.self, from: responseData))
    }

    /// An authenticated GET for a Hermes media URL (relative to the host), as
    /// `AVURLAsset` needs it (`allHTTPHeaderFields`) or `data(for:)` loads it.
    public func hermesMediaRequest(url path: String) throws -> URLRequest {
        guard path.hasPrefix("/api/hermes/"), let url = URL(string: path, relativeTo: baseURL)?.absoluteURL else {
            throw APIClientError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        authenticate(&request)
        return request
    }

    /// Download a delivered file to a temporary file named like the original.
    public func downloadHermesMedia(url path: String, name: String) async throws -> URL {
        try await download(hermesMediaRequest(url: path), name: name, failure: "The file could not be downloaded.")
    }

    @discardableResult
    public func interruptHermesThread(profile: String, sessionID: String) async throws -> HermesActionResponse {
        let envelope: APIEnvelope<HermesActionResponse> = try await request(
            path: "\(HermesPaths.thread(profile, sessionID))/interrupt", method: "POST", timeout: 60
        )
        return try unwrap(envelope)
    }

    @discardableResult
    public func respondHermesPrompt(profile: String, sessionID: String, body: HermesRespondBody) async throws -> HermesActionResponse {
        let envelope: APIEnvelope<HermesActionResponse> = try await request(
            path: "\(HermesPaths.thread(profile, sessionID))/respond", method: "POST",
            body: encoder.encode(body), idempotencyKey: UUID().uuidString, timeout: 60
        )
        return try unwrap(envelope)
    }

    @discardableResult
    public func renameHermesThread(profile: String, sessionID: String, title: String) async throws -> HermesActionResponse {
        struct Body: Encodable { let title: String }
        let envelope: APIEnvelope<HermesActionResponse> = try await request(
            path: "\(HermesPaths.thread(profile, sessionID))/rename", method: "POST",
            body: encoder.encode(Body(title: title)), timeout: 60
        )
        return try unwrap(envelope)
    }

    @discardableResult
    public func archiveHermesThread(profile: String, sessionID: String, archived: Bool) async throws -> HermesActionResponse {
        struct Body: Encodable { let archived: Bool }
        let envelope: APIEnvelope<HermesActionResponse> = try await request(
            path: "\(HermesPaths.thread(profile, sessionID))/archive", method: "POST",
            body: encoder.encode(Body(archived: archived)), timeout: 60
        )
        return try unwrap(envelope)
    }

    /// Point the profile's Telegram home chat at this thread.
    public func startHermesHandoff(profile: String, sessionID: String, platform: String = "telegram") async throws -> HermesHandoffState {
        struct Body: Encodable { let platform: String }
        let envelope: APIEnvelope<HermesHandoffState> = try await request(
            path: "\(HermesPaths.thread(profile, sessionID))/handoff", method: "POST",
            body: encoder.encode(Body(platform: platform)), timeout: 60
        )
        return try unwrap(envelope)
    }

    public func hermesHandoff(profile: String, sessionID: String) async throws -> HermesHandoffState {
        let envelope: APIEnvelope<HermesHandoffState> = try await request(path: "\(HermesPaths.thread(profile, sessionID))/handoff")
        return try unwrap(envelope)
    }

    /// Set, change or take back the user's reaction on one message (`emoji: nil`
    /// clears; the same emoji again retracts). Returns the row's full list.
    public func reactHermesMessage(
        profile: String, sessionID: String, target: HermesReactTarget, emoji: String?
    ) async throws -> HermesReactResponse {
        let envelope: APIEnvelope<HermesReactResponse> = try await request(
            path: "\(HermesPaths.thread(profile, sessionID))/react", method: "POST",
            body: encoder.encode(HermesReactBody(target: target, emoji: emoji)), timeout: 30
        )
        return try unwrap(envelope)
    }

    /// The thread was looked at: drop its "finished" mark (host memory only).
    @discardableResult
    public func markHermesThreadSeen(profile: String, sessionID: String) async throws -> HermesActionResponse {
        let envelope: APIEnvelope<HermesActionResponse> = try await request(
            path: "\(HermesPaths.thread(profile, sessionID))/seen", method: "POST", timeout: 30
        )
        return try unwrap(envelope)
    }

    /// `GET /api/integrations`: the host's Grok Bot and Hermes switches.
    public func integrationsSettings() async throws -> IntegrationsSettings {
        let envelope: APIEnvelope<IntegrationsSettings> = try await request(path: "/api/integrations")
        return try unwrap(envelope)
    }

    /// `PUT /api/integrations`: change the named switches, returning the host's new state.
    public func updateIntegrations(_ update: UpdateIntegrationsRequest) async throws -> IntegrationsSettings {
        let envelope: APIEnvelope<IntegrationsSettings> = try await request(
            path: "/api/integrations",
            method: "PUT",
            body: encoder.encode(update)
        )
        return try unwrap(envelope)
    }

    /// Threads working, waiting on the user, or finished unseen, across every agent.
    public func hermesActivity() async throws -> HermesActivity {
        let envelope: APIEnvelope<HermesActivity> = try await request(path: "/api/hermes/activity")
        return try unwrap(envelope)
    }

    private func request<Response: Decodable>(
        path: String,
        method: String = "GET",
        body: Data? = nil,
        authenticated: Bool = true,
        idempotencyKey: String? = nil,
        timeout: TimeInterval = 20
    ) async throws -> Response {
        let data = try await requestData(
            path: path,
            method: method,
            body: body,
            authenticated: authenticated,
            idempotencyKey: idempotencyKey,
            timeout: timeout
        )
        return try decoder.decode(Response.self, from: data)
    }

    private func requestData(
        path: String,
        method: String = "GET",
        body: Data? = nil,
        authenticated: Bool = true,
        idempotencyKey: String? = nil,
        timeout: TimeInterval = 20
    ) async throws -> Data {
        guard let url = URL(string: path, relativeTo: baseURL)?.absoluteURL else {
            throw APIClientError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let idempotencyKey { request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key") }
        authenticate(&request, authenticated: authenticated)

        let dataAndResponse: (Data, URLResponse)
        do {
            dataAndResponse = try await session.data(for: request)
        } catch where idempotencyKey != nil && !Task.isCancelled {
            // The server persists the response under the same key. Retrying
            // once is safe even when the first response was lost after the
            // agent command had already been accepted.
            dataAndResponse = try await session.data(for: request)
        }
        let (data, response) = dataAndResponse
        guard let http = response as? HTTPURLResponse else { throw APIClientError.invalidResponse }
        if http.statusCode == 401 { throw APIClientError.unauthorized }
        guard (200 ..< 300).contains(http.statusCode) else {
            let detail = try? decoder.decode(ServerError.self, from: data)
            if idempotencyKey != nil, detail?.code == "SUBMISSION_OUTCOME_UNKNOWN" {
                throw SubmissionUnconfirmed(status: http.statusCode)
            }
            let message = detail?.error ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw APIClientError.server(status: http.statusCode, message: message)
        }
        return data
    }
}

private struct ServerError: Decodable {
    let code: String?
    let error: String
}

private struct SuccessResponse: Decodable {
    let success: Bool
}

/// Decodes one list element, or nothing: a single unreadable row (an older
/// shape, a legacy agent type) must not hide the rest of the list.
struct Lossy<Value: Decodable & Sendable>: Decodable, Sendable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

// MARK: Scheduled tasks and message search (read-only)

public extension CommandCenterAPIClient {
    /// Every scheduled task (`GET /api/cron/jobs`).
    func cronJobs() async throws -> [CronJob] {
        try CronJob.decodeList(await rawGet("/api/cron/jobs"))
    }

    /// The host's message search (`GET /api/messages/search`), the endpoint the
    /// web's `searchConversationMessages` uses.
    func searchMessages(keyword: String, page: Int = 1, pageSize: Int = 50) async throws -> [MessageHit] {
        // Everything but unreserved characters is encoded: a "+" must not read as a space.
        let encoded = keyword.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")) ?? ""
        let query = "keyword=\(encoded)&page=\(page)&page_size=\(pageSize)"
        return try ChatSearch.decodeMessageHits(await rawGet("/api/messages/search?\(query)"))
    }
}
