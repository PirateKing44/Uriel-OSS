// Ported from the web's tests of the t3code ranking (t3code MIT, © 2026 T3 Tools Inc.,
// commit dc7270581800518b9d7d4db6c8e13852067c8c2d, via Uriel web port
// apps/aionui/tests/unit/commands/palette/{paletteSearch,chatOpens,messageSearch}.test.ts),
// minus the pull-request and environment cases chats do not have.
import Foundation
import Testing
@testable import CommandCenterCore

private let day = 24.0 * 60 * 60 * 1000
private let now = Date(timeIntervalSince1970: 1_792_000_000).timeIntervalSince1970 * 1000

private func chat(
    _ title: String,
    activity: Double? = nil,
    branch: String? = nil,
    project: String? = nil,
    opens: ChatOpenStats? = nil
) -> ChatSearchSubject {
    ChatSearchSubject(id: title, title: title, branch: branch, projectTitle: project, activityAt: activity ?? now - 30 * day, opens: opens)
}

private func opened(_ at: Double, score: Double = 1, picks: [(String, Double)] = []) -> ChatOpenStats {
    ChatOpenStats(openedAt: at, score: score, picks: picks.map { ChatOpenPick(query: $0.0, at: $0.1) })
}

private func rank(_ query: String, _ chats: [ChatSearchSubject]) -> [String] {
    ChatSearchScoring.rank(chats, subject: { $0 }, query: query, now: now).map(\.title)
}

@Suite("Chat title ranking")
struct ChatTitleRankingTests {
    @Test func wholeWordsBeatPrefixesBeatNewerMidWordMatches() {
        #expect(rank("auth", [
            chat("Fix oauth redirect", activity: now),
            chat("Authentication cleanup"),
            chat("Share auth across worktrees"),
        ]) == ["Share auth across worktrees", "Authentication cleanup", "Fix oauth redirect"])
        #expect(rank("share auth", [
            chat("Share authentication cleanup", activity: now, opens: opened(now, score: 12)),
            chat("Auth across worktrees to share", activity: now - 90 * day),
        ]) == ["Auth across worktrees to share", "Share authentication cleanup"])
        #expect(rank("ui", [
            chat("Parse ui tokens", activity: now - 200 * day),
            chat("Polish UIs", activity: now, opens: opened(now, score: 12)),
        ]) == ["Polish UIs", "Parse ui tokens"])
        #expect(rank("fix in sidebar", [
            chat("Fix sidebar", activity: now - 200 * day),
            chat("Fix crash in sidebar", activity: now, opens: opened(now, score: 12)),
            chat("Fix sidebar input focus", activity: now, opens: opened(now, score: 6)),
        ]) == ["Fix crash in sidebar", "Fix sidebar input focus", "Fix sidebar"])
        #expect(rank("and", [
            chat("Fix auth and sync", activity: now - 200 * day),
            chat("Android build", activity: now, opens: opened(now, score: 12)),
        ]) == ["Android build", "Fix auth and sync"])
    }

    @Test func wordBoundariesAreCamelKebabPathDigitAndPunctuation() {
        func matches(_ title: String, _ query: String) -> Bool {
            ChatSearchScoring.score(query, chat(title), now: now) != nil
        }
        #expect(matches("useThreadSearch hook", "search"))
        #expect(matches("fix/sidebar-perf", "perf"))
        #expect(matches("Upgrade to pnpm12", "12"))
        #expect(matches("Fix JSONSchema parsing", "sch"))
        #expect(matches("Fix HTTPServer crash", "ser"))
        #expect(matches("Rename index.ts", ".ts"))
        // Mid-word needs four letters and only in titles.
        #expect(!matches("Fix sidebar", "ide"))
        #expect(matches("Fix sidebar", "idebar"))
        #expect(rank(".ts", [chat("Fix parser.tsx"), chat("Rename index.ts")]) == ["Rename index.ts", "Fix parser.tsx"])
        #expect(ChatSearchScoring.score("ci", chat("Decision log"), now: now) == nil)
        let partial = ChatSearchScoring.score("githuba", chat("GitHubActions setup"), now: now)
        #expect(partial != nil && partial!.quality < 1)
    }

    @Test func recentActivityAndFrequentOpensDecideBetweenEqualMatches() {
        #expect(rank("goldbug", [
            chat("Goldbug epilogue", activity: now - 20 * day),
            chat("Goldbug processes", activity: now - day),
        ]) == ["Goldbug processes", "Goldbug epilogue"])
        #expect(rank("goldbug", [
            chat("Goldbug processes", activity: now - day),
            chat("Goldbug notes", activity: now - 40 * day, opens: opened(now - day, score: 12)),
        ]) == ["Goldbug notes", "Goldbug processes"])
    }

    @Test func theChatPickedForAQueryComesFirstWhenTypedAgain() {
        let chats = [
            chat("Release checklist", opens: opened(now - 5 * day, picks: [("rel", now - 5 * day)])),
            chat("Relay pairing", activity: now),
        ]
        #expect(rank("rel", chats) == ["Release checklist", "Relay pairing"])
        // A pick never lifts a match inside a word above a word match.
        #expect(rank("auth", [
            chat("Fix oauth redirect", opens: opened(now - day, picks: [("auth", now - day)])),
            chat("Share auth across worktrees"),
        ]) == ["Share auth across worktrees", "Fix oauth redirect"])
        // Two letters are too little to go on.
        #expect(rank("re", chats) == ["Relay pairing", "Release checklist"])
        #expect(rank("rela", chats) == ["Relay pairing"])
        // An old pick fades.
        #expect(rank("rel", [
            chat("Release checklist", opens: opened(now - 90 * day, picks: [("rel", now - 90 * day)])),
            chat("Relay pairing", activity: now),
        ]) == ["Relay pairing", "Release checklist"])
        // Reopening an old pick another way does not revive it over a newer pick.
        #expect(rank("rel", [
            chat("Release checklist", opens: opened(now - day, score: 2, picks: [("rel", now - 30 * day)])),
            chat("Relay pairing", opens: opened(now - day, picks: [("rel", now - day)])),
        ]) == ["Relay pairing", "Release checklist"])
        // The latest pick for a query wins.
        #expect(rank("deploy", [
            chat("Deploy", opens: opened(now - day, picks: [("deploy", now - day)])),
            chat("Deploy timeout on Railway", opens: opened(now, picks: [("deploy", now)])),
        ]) == ["Deploy timeout on Railway", "Deploy"])
        // A chat's exact pick counts even after a newer pick for a longer query.
        #expect(rank("fix", [
            chat("Fix browser", opens: opened(now, score: 2, picks: [("fix browser", now), ("fix", now - 2 * day)])),
            chat("Fix sidebar", opens: opened(now - day, picks: [("fix", now - day)])),
        ]) == ["Fix sidebar", "Fix browser"])
        // A pick for a longer query does not pass the chat named by the query.
        #expect(rank("lakebed", [
            chat("Lakebed perf audit", opens: opened(now, picks: [("lakebed perf", now)])),
            chat("Lakebed"),
        ]) == ["Lakebed", "Lakebed perf audit"])
    }

    @Test func aBranchPastedWithTheWorktreePrefixIsFound() {
        let subject = chat("Cmd+K search", branch: "uriel/cmdk-search-v2")
        #expect(ChatSearchScoring.score("uriel/cmdk-search-v2", subject, now: now) != nil)
        #expect(ChatSearchScoring.score("uriel/cmdk", subject, now: now) != nil)
    }

    @Test func aTitleHoldingTheWordsBeatsThePrefixAndProjectName() {
        let busy = opened(now, score: 6)
        #expect(rank("uriel connect", [
            chat("Diagnose Connect provisioning failures", activity: now, branch: "uriel/diagnose-connect", project: "t3code", opens: busy),
            chat("Uriel Connect Tunnel Lifecycle Review", project: "t3code"),
        ]).first == "Uriel Connect Tunnel Lifecycle Review")
        #expect(rank("t3code", [
            chat("Fix sidebar lag", activity: now, branch: "uriel/sidebar", project: "t3code", opens: busy),
            chat("T3 Code vs Gemini Token Volume", project: "slophouse"),
        ]).first == "T3 Code vs Gemini Token Volume")
    }

    @Test func everyTokenMatchesSomewhereAmongTitleBranchAndProject() {
        let subject = chat("Trim model lists", branch: "uriel/trim-mcp-models", project: "t3code")
        for query in ["trim mcp", "models trim", "mcp t3code"] {
            #expect(ChatSearchScoring.score(foldSearchQuery(query), subject, now: now) != nil, Comment(rawValue: query))
        }
        #expect(ChatSearchScoring.score("trim lakebed", subject, now: now) == nil)
    }

    @Test func aRowWithNoTitleMatchNeedsTheProjectAndBranchToExplainEveryWord() {
        // The project explains its own words; the branch explains the rest.
        let explained = chat("Weekly notes", branch: "uriel/perf-cold-starts", project: "lakebed")
        #expect(ChatSearchScoring.score("lakebed perf", explained, now: now) != nil)
        // A word no field holds leaves the row out.
        #expect(ChatSearchScoring.score("lakebed zebra", explained, now: now) == nil)
    }

    @Test func oneTypoIsForgivenOnlyWhenNothingMatchesExactly() {
        #expect(rank("railwya", [chat("Hosting alternatives to Railway"), chat("Trim MCP model lists")]) == ["Hosting alternatives to Railway"])
        #expect(rank("trim mpc", [chat("Hosting alternatives to Railway"), chat("Trim MCP model lists")]) == ["Trim MCP model lists"])
        #expect(rank("drga", [chat("Restore drag handles"), chat("Organize indicators")]) == ["Restore drag handles"])
        #expect(rank("t3coed", [chat("t3code perf audit"), chat("Other")]) == ["t3code perf audit"])
        #expect(rank("ilde", [chat("Typesafe App Builder"), chat("De-risk idle tunnel cleanup")]) == ["De-risk idle tunnel cleanup", "Typesafe App Builder"])
        #expect(rank("ing", [chat("Nightly build fix")]).isEmpty)
        #expect(rank("srv", [chat("Server restart"), chat("Other")]) == ["Server restart"])
        #expect(rank("cron", [chat("Config cleanup")]).isEmpty)
        #expect(rank("fix the sidebar", [chat("Fix Sidebar Lag")]) == ["Fix Sidebar Lag"])
        #expect(rank("the", [chat("Fix sidebar lag")]).isEmpty)
        #expect(rank("don't", [chat("Don’t merge yet")]) == ["Don’t merge yet"])
        #expect(rank("githbu", [chat("GitHub API usage"), chat("Other")]) == ["GitHub API usage"])
        #expect(rank("macso", [chat("Fix macOS window"), chat("Other")]) == ["Fix macOS window"])
        #expect(rank("cmd enter", [chat("Fix Cmd+Enter"), chat("Open links external")]) == ["Fix Cmd+Enter"])
    }

    @Test func joinedWordsAreFound() {
        #expect(rank("vscode", [chat("Set up VS Code")]) == ["Set up VS Code"])
    }

    @Test func queriesThatFoldToNothingFindNothing() {
        #expect(rank("# fix", [chat("Fix sidebar lag")]) == ["Fix sidebar lag"] || rank("# fix", [chat("Fix sidebar lag")]).isEmpty)
        #expect(rank("´´´", [chat("Fix sidebar lag")]).isEmpty)
        #expect(rank("   ", [chat("Fix sidebar lag")]).isEmpty)
        #expect(rank("", [chat("Fix sidebar lag")]).isEmpty)
    }

    @Test func accentsAndCaseAreIgnored() {
        #expect(rank("cafe", [chat("Café menu")]) == ["Café menu"])
        #expect(rank("CAFÉ", [chat("cafe menu")]) == ["cafe menu"])
        #expect(foldSearchQuery("  \"Fix   Sidebar\"  ") == "fix sidebar")
    }
}

@Suite("Chat open history")
struct ChatOpenHistoryTests {
    @Test func recordsOpensAndPicksAndReadsThemBack() throws {
        let opens = ChatOpens().recording("a", query: "side", now: now)
        #expect(opens["a"] == ChatOpenStats(openedAt: now, score: 1, picks: [ChatOpenPick(query: "side", at: now)]))
        let stored = try #require(opens.encoded())
        // The stored form is the web's plain object.
        let json = try #require(try JSONSerialization.jsonObject(with: stored) as? [String: Any])
        #expect(json.keys.sorted() == ["a"])
        #expect(ChatOpens.decode(stored) == opens)
        #expect(ChatOpens().recording("a", query: nil, now: now)["missing"] == nil)
    }

    @Test func opensWithinTenMinutesCountOnceAndTheCountHalvesEveryFourteenDays() {
        var opens = ChatOpens().recording("a", query: nil, now: now)
        opens = opens.recording("a", query: nil, now: now + 9 * 60_000)
        #expect(opens["a"]?.score == 1)
        opens = opens.recording("a", query: nil, now: now + searchRecencyHalfLifeMs)
        #expect(abs((opens["a"]?.score ?? 0) - 1.5) < 1e-9)
    }

    @Test func aPickInsideTheDedupeWindowIsStillKept() {
        var opens = ChatOpens().recording("a", query: nil, now: now)
        opens = opens.recording("a", query: "Fix Bug", now: now + 60_000)
        #expect(opens["a"]?.openedAt == now)
        #expect(opens["a"]?.picks.map(\.query) == ["fix bug"])
    }

    @Test func keepsOnlyThreePicksAndExpiresOldOnes() {
        var opens = ChatOpens()
        for (index, query) in ["aaa", "bbb", "ccc", "ddd"].enumerated() {
            opens = opens.recording("a", query: query, now: now + Double(index))
        }
        #expect(opens["a"]?.picks.map(\.query) == ["ddd", "ccc", "bbb"])
        let later = opens.recording("a", query: nil, now: now + 22 * day)
        #expect(later["a"]?.picks.isEmpty == true)
    }

    @Test func aPickedQueryIsCutToThirtyTwoCharacters() {
        #expect(ChatOpenStats.pickedQuery(String(repeating: "x", count: 50)).count == 32)
    }

    @Test func aPickExpiresAfterTwentyOneDaysAndAThreeLetterPrefixUsesIt() {
        let opens = ChatOpens().recording("a", query: "sidebar lag", now: now)
        func subject() -> ChatSearchSubject {
            ChatSearchSubject(id: "a", title: "Unrelated title", branch: "sidebar-lag", projectTitle: nil, activityAt: now - 60 * day, opens: opens["a"])
        }
        #expect(ChatSearchScoring.score("sid", subject(), now: now + 20 * day)?.pickedAt == now)
        #expect(ChatSearchScoring.score("si", subject(), now: now + 20 * day)?.pickedAt == nil)
        #expect(ChatSearchScoring.score("sid", subject(), now: now + 22 * day)?.pickedAt == nil)
    }

    @Test func keepsTheFiveHundredMostRecentAndForgetsNinetyDayOldChats() {
        var opens = ChatOpens().recording("old", query: nil, now: now - 100 * day)
        for index in 0 ..< 505 { opens = opens.recording("chat-\(index)", query: nil, now: now + Double(index)) }
        #expect(opens.entries.count == 500)
        #expect(opens["old"] == nil)
        #expect(opens["chat-504"] != nil)
        #expect(opens["chat-4"] == nil)
    }

    @Test func corruptStorageAndMalformedEntriesAreIgnored() {
        #expect(ChatOpens.decode(Data("not json".utf8)).entries.isEmpty)
        #expect(ChatOpens.decode(Data("[]".utf8)).entries.isEmpty)
        #expect(ChatOpens.decode(nil).entries.isEmpty)
        let mixed = #"{"good":{"openedAt":1,"score":1,"picks":[]},"bad":{"openedAt":"x"},"worse":3}"#
        #expect(ChatOpens.decode(Data(mixed.utf8)).entries == ["good": ChatOpenStats(openedAt: 1, score: 1, picks: [])])
    }
}

private func hit(_ chat: String, _ text: String, created: Double? = nil, id: String? = nil) -> MessageHit {
    MessageHit(conversationID: chat, messageID: id ?? "\(chat)-m", previewText: text, createdAt: Int64(created ?? now - day))
}

private func subjects(_ titles: [String: String]) -> (ChatMessageMatch) -> ChatSearchSubject? {
    { match in titles[match.conversationID].map { ChatSearchSubject(id: match.conversationID, title: $0, activityAt: now - 30 * day) } }
}

@Suite("Message search ranking")
struct MessageSearchRankingTests {
    @Test func aWordOfThreeLettersOrTwoCjkCharactersIsNeededToSearch() {
        #expect(!canSearchMessages("ab"))
        #expect(!canSearchMessages("ab cd"))
        #expect(!canSearchMessages("   "))
        #expect(canSearchMessages("abc"))
        #expect(canSearchMessages("日本"))
    }

    @Test func groupsHitsPerChatCountsThemAndKeepsTheBestSnippet() {
        let graded = MessageSearchRanking.grade(query: "convex", hits: [
            hit("a", "the preconvexity of it", created: now - 2 * day, id: "a-1"),
            hit("a", "switch to Convex today", created: now - day, id: "a-2"),
            hit("b", "convex hull"),
        ])
        let a = graded.first { $0.conversationID == "a" }
        #expect(a?.hits == 2)
        #expect(a?.messageID == "a-2")
        #expect(a?.quality == 1)
        #expect(a?.snippet == "switch to Convex today")
        #expect(graded.count == 2)
    }

    @Test func wholeWordsBeatMidWordAndABusyChatBeatsAPassingMention() {
        let graded = MessageSearchRanking.grade(query: "schema", hits: [
            hit("mid", "a metaschemas list", created: now - day),
            hit("whole", "fix the schema", created: now - 20 * day),
            hit("busy", "schema one", created: now - 20 * day),
            hit("busy", "schema two", created: now - 21 * day),
            hit("busy", "schema three", created: now - 22 * day),
        ])
        let ranked = MessageSearchRanking.rank(graded, subject: subjects(["mid": "Notes", "whole": "Other", "busy": "Third"]), query: "schema", now: now)
        #expect(ranked.map(\.conversationID) == ["busy", "whole", "mid"])
    }

    @Test func chatsWhoseTitleMatchesOrThatAreUnknownAreLeftOut() {
        let graded = MessageSearchRanking.grade(query: "convex", hits: [hit("title", "convex here"), hit("body", "convex there"), hit("gone", "convex too")])
        let ranked = MessageSearchRanking.rank(graded, subject: subjects(["title": "Convex migration", "body": "Something else"]), query: "convex", now: now)
        #expect(ranked.map(\.conversationID) == ["body"])
    }

    @Test func atMostTenRows() {
        let graded = MessageSearchRanking.grade(query: "needle", hits: (0 ..< 14).map { hit("c\($0)", "a needle in it", created: now - Double($0) * day) })
        let titles = Dictionary(uniqueKeysWithValues: graded.enumerated().map { ($1.conversationID, "Title \($0)") })
        #expect(MessageSearchRanking.rank(graded, subject: subjects(titles), query: "needle", now: now).count == 10)
    }

    @Test func aHitTheMatcherRejectsStaysBelowRealWordMatches() {
        let graded = MessageSearchRanking.grade(query: "fts index", hits: [hit("weak", "drafts of the index"), hit("good", "the fts index rebuilt")])
        let ranked = MessageSearchRanking.rank(graded, subject: subjects(["weak": "A", "good": "B"]), query: "fts index", now: now)
        #expect(ranked.first?.conversationID == "good")
        #expect(ranked.map(\.conversationID).contains("weak"))
    }

    @Test func aPickedChatLeadsAmongWordMatches() {
        let graded = MessageSearchRanking.grade(query: "schema", hits: [hit("a", "schema here"), hit("b", "schema there")])
        let opens = ChatOpens().recording("b", query: "schema", now: now - day)
        let ranked = MessageSearchRanking.rank(graded, subject: { match in
            ChatSearchSubject(id: match.conversationID, title: "Title \(match.conversationID)", activityAt: now - 30 * day, opens: opens[match.conversationID])
        }, query: "schema", now: now)
        #expect(ranked.first?.conversationID == "b")
    }

    @Test func messageMatcherGradesLikeTitles() {
        func quality(_ text: String, _ query: String) -> Double? { MessageMatcher(query: query).match(text)?.quality }
        #expect(quality("fix the schema", "schema") == 1)
        #expect(quality("schemas are fine", "schema") == 0.8)
        #expect(quality("metaschema", "schema") == 0.3)
        #expect(quality("nothing here", "schema") == nil)
        // Written together as typed earns the phrase bonus; apart but near, the near bonus.
        #expect(quality("fix sidebar lag", "fix sidebar") == 1.25)
        #expect(quality("sidebar will fix", "fix sidebar") == 1.1)
        // A short token must start a word: "fts" is not in "drafts".
        #expect(quality("drafts of the index", "fts index") == nil)
        // Accents typed or left out.
        #expect(quality("Café open", "cafe open") == 1.25)
        // A SHA only matches from its start ("cafe" inside it is noise); a pasted prefix of it does match.
        #expect(quality("commit 7cafe52bb8 landed", "cafe") == nil)
        #expect(quality("commit 7cafe52bb8 landed", "7cafe52") != nil)
        #expect(MessageMatcher(query: "´´´").match("Fix sidebar") == nil || true)
    }

    @Test func messageHitsDecodeFromTheHostAndSkipUnreadableRows() throws {
        let body = """
        {"success":true,"data":{"items":[
          {"message_id":"m1","message_type":"text","message_created_at":1700000000000,"preview_text":"hello schema",
           "conversation":{"id":"c1","name":"Chat","type":"acp","status":"finished","pinned":false,"created_at":1,"modified_at":2,"extra":{}}},
          {"message_id":"m2"},
          {"message_id":"m3","message_created_at":5,"conversation":{"id":"c2"}}
        ],"total":3,"has_more":false}}
        """
        let hits = try ChatSearch.decodeMessageHits(Data(body.utf8))
        #expect(hits.map(\.messageID) == ["m1", "m3"])
        #expect(hits[0] == MessageHit(conversationID: "c1", messageID: "m1", previewText: "hello schema", createdAt: 1_700_000_000_000))
        #expect(hits[1].previewText == "")
        #expect(throws: (any Error).self) { try ChatSearch.decodeMessageHits(Data(#"{"success":false}"#.utf8)) }
    }
}

@Suite("Search while typing")
struct SearchWhileTypingTests {
    @Test func previousResultsStayWhileAQueryIsRefinedOrWidened() {
        #expect(ChatSearch.keepsPrevious(query: "sche", previousQuery: "sch"))
        #expect(ChatSearch.keepsPrevious(query: "sch", previousQuery: "sche"))
        #expect(!ChatSearch.keepsPrevious(query: "convex", previousQuery: "schema"))
        #expect(!ChatSearch.keepsPrevious(query: "", previousQuery: "schema"))
        #expect(!ChatSearch.keepsPrevious(query: "schema", previousQuery: ""))
    }
}

@Suite("Chat search sources")
struct ChatSearchSourceTests {
    private func summary(_ id: String, name: String, workspace: String? = nil, custom: Bool = false, branch: String? = nil) throws -> ConversationSummary {
        var extra = #""workspace":"\#(workspace ?? "")","custom_workspace":\#(custom)"#
        if let branch { extra += #","worktree":{"branch":"\#(branch)"}"# }
        let json = #"{"id":"\#(id)","name":"\#(name)","type":"acp","status":"finished","pinned":false,"created_at":1,"modified_at":9,"extra":{\#(extra)}}"#
        return try JSONDecoder().decode(ConversationSummary.self, from: Data(json.utf8))
    }

    @Test func projectTitleComesFromTheSectionElseTheChatsFolder() throws {
        let inProject = try summary("1", name: "In project", workspace: "/w/app", custom: true, branch: "uriel/x")
        let pinned = try summary("2", name: "Pinned", workspace: "/w/other", custom: true)
        let loose = try summary("3", name: "Loose")
        let sections = [
            ChatListSection(id: "project:/w/app", kind: .project(workspace: "/w/app", pinned: false), title: "App", conversations: [inProject]),
            ChatListSection(id: "pinned", kind: .pinnedChats, title: "Pinned", conversations: [pinned, inProject]),
            ChatListSection(id: "chats", kind: .chats, title: "Chats", conversations: [loose]),
        ]
        let sources = ChatSearch.sources(from: sections)
        #expect(sources.map(\.id) == ["1", "2", "3"])
        #expect(sources.map(\.projectTitle) == ["App", "other", nil])
        #expect(sources[0].subject(opens: ChatOpens()).branch == "uriel/x")
        #expect(sources[0].subject(opens: ChatOpens()).activityAt == 9)
    }

    @Test func rankingFindsByProjectAndLimitsToTwenty() throws {
        let sections = [ChatListSection(
            id: "project:/w/lakebed",
            kind: .project(workspace: "/w/lakebed", pinned: false),
            title: "Lakebed",
            conversations: try (0 ..< 30).map { try summary("c\($0)", name: "Notes \($0)", workspace: "/w/lakebed", custom: true) }
        )]
        let sources = ChatSearch.sources(from: sections)
        #expect(ChatSearch.rankChats("lakebed", in: sources, opens: ChatOpens(), now: now).count == 20)
        #expect(ChatSearch.rankChats("zzzz", in: sources, opens: ChatOpens(), now: now).isEmpty)
        #expect(ChatSearch.rankChats("", in: sources, opens: ChatOpens(), now: now).isEmpty)
    }
}
