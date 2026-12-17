import Foundation
import Testing
@testable import CommandCenterCore

@Suite("Add team agent request")
struct AddTeamAgentRequestTests {
    private func json(_ body: AddTeamAgentRequest) throws -> [String: Any] {
        let data = try JSONEncoder().encode(body)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func usesTheHostsSnakeCaseKeys() throws {
        let member = TeamMemberDraft(assistantID: "asst_1", assistantName: "Tess")
        let body = try json(AddTeamAgentRequest(member: member, role: "teammate", resolvedModel: "sonnet"))
        #expect(body["assistant_id"] as? String == "asst_1")
        #expect(body["name"] as? String == "Tess")
        #expect(body["role"] as? String == "teammate")
        #expect(body["model"] as? String == "sonnet")
        // The endpoint rejects unknown keys, so no thought level or fast flag.
        #expect(body["thought_level"] == nil)
        #expect(body["fast"] == nil)
    }

    @Test func fallsBackToTheDefaultModel() throws {
        let member = TeamMemberDraft(assistantID: "asst_1", assistantName: "Tess")
        let body = try json(AddTeamAgentRequest(member: member, role: "teammate", resolvedModel: ""))
        #expect(body["model"] as? String == "default")
    }

    @Test func anExplicitModelCarriesItsProvider() throws {
        var member = TeamMemberDraft(assistantID: "asst_1", assistantName: "Tess")
        member.model = "gpt-5"
        member.providerID = "openai"
        let body = try json(AddTeamAgentRequest(member: member, role: "lead", resolvedModel: "sonnet"))
        #expect(body["model"] as? String == "gpt-5")
        #expect(body["provider_id"] as? String == "openai")
    }

    @Test func aDefaultedModelDropsAStaleProvider() throws {
        var member = TeamMemberDraft(assistantID: "asst_1", assistantName: "Tess")
        member.providerID = "openai"
        let body = try json(AddTeamAgentRequest(member: member, role: "teammate", resolvedModel: "sonnet"))
        #expect(body["provider_id"] == nil)
    }
}
