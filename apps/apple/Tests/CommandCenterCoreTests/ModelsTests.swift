import Foundation
import Testing
@testable import CommandCenterCore

@Test func decodesRecoveredPermissionAndStructuredQuestionCards() throws {
    let data = Data(#"[{"id":"p1","call_id":"call-1","title":"Bash","action":"command_execution","description":"Run tests","command_type":"bash","options":[{"label":"Allow once","value":"allow","params":null}],"questions":null},{"id":"q1","call_id":"request-1","title":"AskUserQuestion","action":null,"description":"","command_type":null,"options":[],"questions":[{"header":"Target","question":"Which app?","multi_select":false,"options":[{"label":"iOS","description":"Native client"}]}]}]"#.utf8)

    let cards = try JSONDecoder().decode([PendingConfirmation].self, from: data)

    #expect(cards[0].options[0].value == .string("allow"))
    #expect(cards[1].questions?.first?.question == "Which app?")
    #expect(cards[1].questions?.first?.multiSelect == false)
}

@Test func jsonValueRoundTripsForConfirmationResponses() throws {
    let value = JSONValue.object(["value": .string("proceed_always")])
    let data = try JSONEncoder().encode(value)

    #expect(try JSONDecoder().decode(JSONValue.self, from: data) == value)
}

@Test func assistantAvailabilityRequiresEnabledOnlineAgent() throws {
    let data = Data(#"[{"id":"codex","name":"Codex","description":null,"enabled":true,"agent_id":"builtin-codex","agent_status":"online","agent_status_message":null},{"id":"claude","name":"Claude","description":null,"enabled":true,"agent_id":"builtin-claude","agent_status":"offline","agent_status_message":"Sign in"}]"#.utf8)

    let assistants = try JSONDecoder().decode([AssistantSummary].self, from: data)

    #expect(assistants[0].isAvailable)
    #expect(!assistants[1].isAvailable)
}

@Test func decodesAgentNativeModelAndPermissionOptions() throws {
    let data = Data(#"{"recovered":false,"config_options":[{"id":"model","name":"Model","type":"select","current_value":"gpt-5.6","options":[{"value":"gpt-5.6","name":"GPT-5.6"}]},{"id":"mode","label":"Permission","type":"select","current_value":"plan","options":[{"value":"default","name":"Default"},{"value":"plan","name":"Plan mode"},{"value":"agent-full-access","name":"YOLO"}]}],"runtime":{"state":"ready"}}"#.utf8)

    let configuration = try JSONDecoder().decode(RuntimeConfiguration.self, from: data)

    #expect(configuration.configOptions[0].currentValue == "gpt-5.6")
    #expect(configuration.configOptions[1].options.last?.value == "agent-full-access")
}

@Test func decodesProjectsChatsAndTeamsFromSidebarContract() throws {
    let data = Data(
        #"""
        {
          "success": true,
          "data": {
            "groups": [
              {
                "scope": {"type":"project","project_id":"p1","name":"Command Center","workspace":"/repo"},
                "items": [
                  {
                    "type":"conversation",
                    "conversation": {
                      "id":"c1","name":"Build mobile","type":"acp","status":"pending","pinned":false,
                      "project_id":"p1","created_at":1,"modified_at":2,"extra":{}
                    }
                  },
                  {
                    "type":"team","team_id":"t1","name":"Release team","updated_at":3,"pinned":false,
                    "member_conversation_ids":["c2","c3"]
                  }
                ],
                "has_more": false
              }
            ],
            "has_more_groups": false
          }
        }
        """#.utf8
    )

    let envelope = try JSONDecoder().decode(APIEnvelope<SidebarResponse>.self, from: data)
    let group = try #require(envelope.data?.groups.first)

    #expect(group.scope.title == "Command Center")
    #expect(group.items.count == 2)
    #expect(group.items.map(\.id) == ["c1", "t1"])
}

@Test func decodesStructuredMessageContentWithoutLosingFields() throws {
    let data = Data(
        #"""
        {
          "id":"m1","conversation_id":"c1","type":"assistant",
          "content":{"text":"Done","usage":{"tokens":42}},
          "status":"success","hidden":false,"created_at":10
        }
        """#.utf8
    )

    let message = try JSONDecoder().decode(Message.self, from: data)

    #expect(
        message.content ==
            .object(["text": .string("Done"), "usage": .object(["tokens": .number(42)])])
    )
}

@Test func decodesNativeTeamBoardSubteamsAndWorktreeRecovery() throws {
    let teamData = Data(
        #"{"id":"t1","name":"TestTeam","workspace":"/repo","workspace_mode":"isolated","leader_assistant_id":"lead","created_at":1,"updated_at":2,"assistants":[{"slot_id":"lead","assistant_name":"Fable","name":"Fable","role":"lead","conversation_id":"c1","assistant_backend":"claude","backend":"claude","model":"sonnet","status":"idle","pending_confirmations":0,"context_reset":{"supported":false,"availability":"leader_not_targetable"}}],"subteam":null}"#.utf8
    )
    let recoveryData = Data(
        #"{"worktrees":[{"parent_team_id":null,"conversation_id":"c1","project_id":"p1","team_id":"t1","agent_name":"Fable","agent_role":"lead","worktree_path":"/repo/wt","branch_name":"aion/chat/c1","base_ref":"main","base_commit":"base","head_commit":"head","state":"ready","dirty":false,"conflicted":false,"error_code":null,"checked_at":3}],"issues":[],"integrations":[{"project_id":"p1","receipt":{"integration_id":"i1","source_conversation_id":"c1","target_conversation_id":null,"target_branch_ref":"refs/heads/main","source_head":"head","target_head":"base","result_head":null,"state":"reviewed","error_code":null,"approved_at":null,"created_at":4}}],"unavailable_projects":[]}"#.utf8
    )

    let team = try JSONDecoder().decode(TeamDetail.self, from: teamData)
    let recovery = try JSONDecoder().decode(WorktreeRecovery.self, from: recoveryData)

    #expect(team.assistants.first?.displayName == "Fable")
    #expect(team.workspaceMode == "isolated")
    #expect(recovery.worktrees.first?.branchName == "aion/chat/c1")
    #expect(recovery.integrations.first?.receipt.state == "reviewed")
}

@Test func organizesMainTeamsWithNestedSubteams() throws {
    let teams = try JSONDecoder().decode(
        [TeamSummary].self,
        from: Data(
            #"[{"team_id":"main","name":"Main Team","updated_at":3,"pinned":false,"member_conversation_ids":["c1","c2"]},{"team_id":"child","name":"Research Subteam","updated_at":2,"pinned":false,"member_conversation_ids":["c3"]},{"team_id":"other","name":"Other Team","updated_at":1,"pinned":false,"member_conversation_ids":[]}]"#.utf8
        )
    )
    let subteams = try JSONDecoder().decode(
        [SubteamSummary].self,
        from: Data(
            #"[{"child_team_id":"child","parent_team_id":"main","project_id":"p1","name":"Research Subteam","brief":"Research","base_commit":"abc","state":"ready"}]"#.utf8
        )
    )

    let families = organizeTeamNavigation(teams: teams, subteams: subteams)

    #expect(families.map(\.parent.id) == ["main", "other"])
    #expect(families[0].children.map(\.id) == ["child"])
    #expect(families[0].children.first?.memberCount == 1)
    #expect(families[1].children.isEmpty)

    let afterArchive = organizeTeamNavigation(teams: teams.filter { $0.id != "child" }, subteams: subteams)
    #expect(afterArchive[0].children.isEmpty)
}

@Test func subteamDraftValidatesTrimmedUTF8Limits() {
    #expect(!SubteamDraft(name: "\n ", brief: "Work").isValid)
    #expect(!SubteamDraft(name: "Team", brief: "\n ").isValid)
    #expect(SubteamDraft(name: String(repeating: "a", count: 160), brief: String(repeating: "b", count: 16_000)).isValid)
    #expect(!SubteamDraft(name: String(repeating: "é", count: 81), brief: "Work").isValid)
    #expect(!SubteamDraft(name: "Team", brief: String(repeating: "b", count: 16_001)).isValid)
}

@Test func subteamEligibilityRequiresIsolatedMainTeam() throws {
    let json = #"{"id":"t1","name":"Team","workspace":"/repo","workspace_mode":"MODE","assistants":[],"created_at":1,"updated_at":1,"subteam":RELATION}"#
    func decode(mode: String, relation: String = "null") throws -> TeamDetail {
        try JSONDecoder().decode(TeamDetail.self, from: Data(json.replacingOccurrences(of: "MODE", with: mode).replacingOccurrences(of: "RELATION", with: relation).utf8))
    }
    #expect(try decode(mode: "isolated").canCreateSubteam)
    #expect(try !decode(mode: "shared").canCreateSubteam)
    #expect(try !decode(mode: "isolated", relation: #"{"child_team_id":"t1","parent_team_id":"parent","project_id":"p1","name":"Team","brief":"Work","base_commit":"abc","state":"ready"}"#).canCreateSubteam)
}
