import Foundation
import Testing
@testable import CommandCenterCore

private func conversation(
    kind: String = "acp",
    status: String = "finished",
    metadata: String = ""
) throws -> ConversationSummary {
    let json = """
    {"id":"c1","name":"Project review","type":"\(kind)","status":"\(status)",
     "pinned":false,"created_at":1,"modified_at":2\(metadata)}
    """
    return try JSONDecoder().decode(ConversationSummary.self, from: Data(json.utf8))
}

@Test func pairedAssistantTakesPriorityOverLegacyBackend() throws {
    let chat = try conversation(metadata: #", "assistant":{"id":"a1","name":"My agent","source":"user","avatar":"","backend":"codex"},"extra":{"backend":"claude"}"#)
    #expect(chat.agentIcon == .codex)
}

@Test(arguments: ["pending", "running", "finished", "error"])
func agentIconDoesNotChangeWithConversationStatus(status: String) throws {
    let chat = try conversation(status: status, metadata: #", "extra":{"backend":"claude"}"#)
    #expect(chat.agentIcon == .claude)
    #expect(chat.agentIcon?.displayName == "Claude Code")
}

@Test func legacyAndMissingMetadataRemainCompatible() throws {
    #expect(try conversation(kind: "codex").agentIcon == .codex)
    #expect(try conversation(kind: "gemini", metadata: #", "assistant":null,"extra":null"#).agentIcon == .gemini)
    #expect(try conversation(metadata: #", "assistant":{"backend":" "},"extra":{"backend":" CLAUDE "}"#).agentIcon == .claude)
    #expect(try conversation(metadata: #", "extra":{}"#).agentIcon == nil)
    #expect(try conversation(metadata: #", "extra":{"backend":"new-agent"}"#).agentIcon == nil)
    // Do not misidentify an unknown paired agent using stale legacy metadata.
    #expect(try conversation(metadata: #", "assistant":{"backend":"custom"},"extra":{"backend":"claude"}"#).agentIcon == nil)
}

@Test func supportedBackendsResolveToTheirOwnMarks() throws {
    for icon in ConversationAgentIcon.allCases {
        let chat = try conversation(metadata: ", \"extra\":{\"backend\":\"\(icon.rawValue)\"}")
        #expect(chat.agentIcon == icon)
    }
    #expect(ConversationAgentIcon(backend: "claude-code") == .claude)
    #expect(ConversationAgentIcon(backend: "openclaw-gateway") == .openclaw)
}

@Test(arguments: [
    ("anthropic", ConversationAgentIcon.claude),
    ("codex-cli", .codex),
    ("google", .gemini),
    ("gemini-cli", .gemini),
])
func providerAliasesResolveToTheirBundledMarks(backend: String, expected: ConversationAgentIcon) throws {
    let chat = try conversation(metadata: #", "extra":{"backend":"\#(backend)"}"#)
    #expect(chat.agentIcon == expected)
}

@Test(arguments: [
    ("personal-user", "personal-codex", "https://avatars.example/personal.png"),
    ("work-user", "work-codex", "https://avatars.example/work.png"),
])
func savedAssistantBackendChoosesTheSameLogoForEveryAccount(
    userID: String,
    assistantID: String,
    avatar: String
) throws {
    let chat = try conversation(metadata: #", "user_id":"\#(userID)", "assistant":{"id":"\#(assistantID)","name":"Custom assistant","source":"user","avatar":"\#(avatar)","backend":"codex"},"extra":{"backend":"claude"}"#)
    #expect(chat.agentIcon == .codex)
}

@Test(arguments: ["custom", "acp", "aionrs"])
func customAndHostOnlyBackendsDoNotClaimAnAgentMark(backend: String) throws {
    let chat = try conversation(metadata: #", "assistant":{"backend":"\#(backend)"},"extra":{"backend":"claude"}"#)
    #expect(chat.agentIcon == nil)
}

@Test func everyResolvedIconHasABundledImage() throws {
    let appleRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    for icon in ConversationAgentIcon.allCases {
        let directory = appleRoot.appendingPathComponent("App/Assets.xcassets/AgentIcons/\(icon.assetName).imageset")
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent("Contents.json"))) as? [String: Any]
        let images = try #require(catalog?["images"] as? [[String: String]])
        #expect(images.first?["filename"] == "\(icon.assetName).png")
        let image = try Data(contentsOf: directory.appendingPathComponent("\(icon.assetName).png"))
        #expect(Array(image.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10])
    }
}
