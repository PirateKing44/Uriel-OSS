import Testing
@testable import CommandCenterCore

@Suite("Agent status text")
struct AgentStatusTextTests {
    @Test func knownActivityReadsAsASentence() {
        #expect(AgentStatusText.label("reading") == "reading the thread…")
        #expect(AgentStatusText.label("compacting") == "compacting context…")
        #expect(AgentStatusText.label("thinking") == "thinking…")
        #expect(AgentStatusText.label("waiting_for_input") == "waiting for you…")
    }

    @Test func separatorsAndCaseAreForgiven() {
        #expect(AgentStatusText.label("Compacting-Context") == "compacting context…")
        #expect(AgentStatusText.label("  reading thread  ") == "reading the thread…")
    }

    @Test func unknownStatusFallsBackToWordsAndKeepsWorking() {
        #expect(AgentStatusText.label("") == "working…")
        #expect(AgentStatusText.label("unknown") == "working…")
        #expect(AgentStatusText.label("polishing_the_case") == "polishing the case…")
    }

    @Test func terminalStatusesReadPlain() {
        #expect(AgentStatusText.label("idle") == "idle")
        #expect(AgentStatusText.label("stopped") == "stopped")
        #expect(AgentStatusText.label("online") == "online")
    }

    @Test func problemsAreCalledOut() {
        #expect(AgentStatusText.isProblem("error"))
        #expect(AgentStatusText.isProblem("failed"))
        #expect(AgentStatusText.isProblem("disconnected"))
        #expect(!AgentStatusText.isProblem("reading"))
        #expect(AgentStatusText.label("error") == "hit a problem")
        #expect(AgentStatusText.symbol("error").hasPrefix("exclamationmark"))
    }
}
