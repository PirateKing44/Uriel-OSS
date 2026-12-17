import Foundation
import Testing
@testable import CommandCenterCore

@Test func planShortcutFindsCodexAndClaudeModesWithoutConfusingModels() throws {
    for key in ["mode", "permission_mode", "collaborationMode"] {
        let data = Data("""
        [
          {"id":"model","type":"select","options":[{"value":"plan"}]},
          {"id":"\(key)","type":"select","options":[{"value":"default"},{"value":"plan"}]}
        ]
        """.utf8)
        let options = try JSONDecoder().decode([AgentConfigOption].self, from: data)
        #expect(AgentConfigOption.planModeOption(in: options)?.id == key)
    }
}

@Test func planShortcutRequiresAnAdvertisedSelectablePlanValue() throws {
    for json in [
        #"[{"id":"mode","type":"select","options":[{"value":"default"}]}]"#,
        #"[{"id":"model","type":"select","options":[{"value":"plan"}]}]"#,
        #"[{"id":"mode","type":"text","options":[{"value":"plan"}]}]"#,
        #"[{"id":"mode","type":"select","options":[{"value":"other","label":"Plan"}]}]"#
    ] {
        let options = try JSONDecoder().decode([AgentConfigOption].self, from: Data(json.utf8))
        #expect(AgentConfigOption.planModeOption(in: options) == nil)
    }
}
