import Foundation
import Testing
@testable import CommandCenterCore

private func text(_ id: String, _ position: String, _ content: String, type: String = "text") -> Message {
    Message(
        id: id, conversationID: "c1", messageID: nil, type: type,
        content: .object(["content": .string(content)]), position: position,
        status: "finish", hidden: false, createdAt: 0, backendTurnID: nil
    )
}

private func tool(_ id: String) -> Message {
    Message(
        id: id, conversationID: "c1", messageID: nil, type: "tool_call",
        content: .object(["name": .string("Bash")]), position: "left",
        status: "finish", hidden: false, createdAt: 0, backendTurnID: nil
    )
}

@Suite struct ChatReplyTests {
    @Test func composesTheDesktopBlockquote() {
        #expect(ChatReply.compose(quote: "Line one\nLine two", text: "Why?") == "> Line one\n> Line two\n\nWhy?")
    }

    @Test func roundTrips() {
        let parsed = ChatReply.parse(ChatReply.compose(quote: "A\nB", text: "Go on"))
        #expect(parsed.quote == "A\nB")
        #expect(parsed.body == "Go on")
    }

    @Test func plainMessageHasNoQuote() {
        let parsed = ChatReply.parse("Hello\n> not a quote")
        #expect(parsed.quote == nil)
        #expect(parsed.body == "Hello\n> not a quote")
    }

    @Test func quoteWithoutBlankLineIsNotAReply() {
        #expect(ChatReply.parse("> quoted\nstraight on").quote == nil)
    }

    @Test func longQuotesAreCut() {
        let long = String(repeating: "x", count: ChatReply.maxQuoteCharacters + 50)
        let sent = ChatReply.compose(quote: long, text: "ok")
        #expect(sent.count < long.count)
        #expect(sent.hasSuffix("…\n\nok"))
    }

    @Test func previewIsOneLine() {
        #expect(ChatReply.preview("a\nb\nc") == "a b c")
    }

    @Test func previewDropsMarkdown() {
        let quote = "Here are three:\n\n| # | Headline |\n|---|---|\n| 1 | **Bold one** |"
        #expect(ChatReply.preview(quote) == "Here are three: # Headline 1 Bold one")
    }

    @Test func namesTheMessageItAnswers() {
        let sent = ChatReply.compose(quote: "A", id: "msg_42", text: "Go on")
        #expect(sent == "reply_to: msg_42\n> A\n\nGo on")
        #expect(ChatReply.target(of: sent) == "msg_42")
    }

    @Test func withoutAnIDTheMessageIsUnchanged() {
        #expect(ChatReply.compose(quote: "A", text: "Go on") == "> A\n\nGo on")
        #expect(ChatReply.target(of: "> A\n\nGo on") == nil)
    }

    @Test func quoteStillParsesBesideTheReference() {
        let sent = ChatReply.compose(quote: "A\nB", id: "m1", text: "Go on")
        let split = ChatReply.split(sent)
        #expect(split.target == "m1")
        #expect(split.quote == "A\nB")
        #expect(split.body == "Go on")
        // The plain parse ignores the reference line, so the bubble is unchanged.
        let parsed = ChatReply.parse(sent)
        #expect(parsed.quote == "A\nB")
        #expect(parsed.body == "Go on")
    }

    @Test func anEmptyIDAddsNoLine() {
        #expect(ChatReply.compose(quote: "A", id: "", text: "Go on") == "> A\n\nGo on")
        #expect(ChatReply.target(of: "reply_to: \n> A\n\nGo on") == nil)
    }
}

@Suite struct ChatTurnsTests {
    @Test func wholeReplyEndsAtItsLastText() {
        let messages = [
            text("u1", "right", "Fix it"),
            text("a1", "left", "Looking."),
            tool("t1"),
            text("a2", "left", "Fixed."),
            text("u2", "right", "Thanks"),
            text("a3", "left", "Welcome."),
        ]
        let ends = ChatTurns.replyEnds(messages)
        #expect(ends == ["a2": "Looking.\n\nFixed.", "a3": "Welcome."])
    }

    @Test func lastUserMessageKeepsFiles() {
        let messages = [
            text("u1", "right", "Old"),
            text("u2", "right", "Look\n[[AION_FILES]]\n/tmp/a.png"),
            text("a1", "left", "Seen."),
        ]
        let last = ChatTurns.lastUserMessage(messages)
        #expect(last?.text == "Look")
        #expect(last?.files == ["/tmp/a.png"])
    }
}

@Suite struct ReplySegmentsTests {
    @Test func splitsStandaloneImages() {
        let segments = ReplySegments.split("Here:\n\n![Chart](https://x.test/a.png)\n\nDone.")
        #expect(segments == [.text("Here:"), .image(alt: "Chart", url: "https://x.test/a.png"), .text("Done.")])
    }

    @Test func inlineImagesAndFencesStayText() {
        let text = "See ![a](/tmp/a.png) here\n```\n![b](/tmp/b.png)\n```"
        #expect(ReplySegments.split(text) == [.text(text)])
    }

    @Test func severalImagesOnOneLine() {
        #expect(ReplySegments.split("![A](/a.png) ![B](/b.png)") == [.image(alt: "A", url: "/a.png"), .image(alt: "B", url: "/b.png")])
    }
}

@Suite struct ChatForkTests {
    @Test func gatingFollowsTheWeb() {
        #expect(!ChatFork.isEnabled(nil, isLastMessage: true, hasTurnAnchor: true))
        #expect(ChatFork.isEnabled(ForkCapability(atTurn: false), isLastMessage: true, hasTurnAnchor: false))
        #expect(!ChatFork.isEnabled(ForkCapability(atTurn: false), isLastMessage: false, hasTurnAnchor: true))
        #expect(ChatFork.isEnabled(ForkCapability(atTurn: true), isLastMessage: false, hasTurnAnchor: true))
        #expect(!ChatFork.isEnabled(ForkCapability(atTurn: true), isLastMessage: false, hasTurnAnchor: false))
    }

    @Test func anchorsStartAtTheFirstTurnID() {
        func message(_ id: String, turn: String?) -> Message {
            Message(id: id, conversationID: "c", messageID: nil, type: "text", content: .object([:]),
                    position: "left", status: nil, hidden: false, createdAt: 0, backendTurnID: turn)
        }
        let ids = ChatFork.anchoredIDs([message("a", turn: nil), message("b", turn: "t1"), message("c", turn: nil)])
        #expect(ids == ["b", "c"])
    }

    @Test func decodesCapability() throws {
        let detail = try JSONDecoder().decode(ConversationDetail.self, from: Data(
            #"{"id":"c","name":"n","type":"acp","status":"finished","extra":{},"fork_capability":{"at_turn":true}}"#.utf8
        ))
        #expect(detail.forkCapability == ForkCapability(atTurn: true))
        let none = try JSONDecoder().decode(ConversationDetail.self, from: Data(
            #"{"id":"c","name":"n","type":"acp","status":"finished","extra":{}}"#.utf8
        ))
        #expect(none.forkCapability == nil)
    }

    @Test func errorsAreReadable() {
        #expect(ChatFork.errorMessage("409 FORK_TURN_IN_FLIGHT").hasPrefix("Wait"))
    }
}

@Suite struct HostFileLinksTests {
    private let reply = """
    ![Six feed ads](</Volumes/Workspace/ads/static/feed-preview.jpg>)

    **Open a full-size ad:** [Superhuman](</Volumes/Workspace/ads/static/feed/01-superhuman-4x5.png>) · [Price](ops/ads/05-price.png)

    [Download all](</Volumes/Workspace/ads/Example-Mail-static-ads.zip>) · [Pricing page](https://example.com/pricing)
    ```
    [not this](/tmp/in-code.png)
    ```
    """

    @Test func findsHostFilesOnly() {
        #expect(HostFileLinks.paths(in: reply) == [
            "/Volumes/Workspace/ads/static/feed-preview.jpg",
            "/Volumes/Workspace/ads/static/feed/01-superhuman-4x5.png",
            "ops/ads/05-price.png",
            "/Volumes/Workspace/ads/Example-Mail-static-ads.zip",
        ])
    }

    @Test func standaloneImageWithSpacesRenders() {
        let segments = ReplySegments.split("![Six feed ads](</Volumes/Workspace/ads/feed-preview.jpg>)\n\nText")
        #expect(segments.first == .image(alt: "Six feed ads", url: "/Volumes/Workspace/ads/feed-preview.jpg"))
    }

    @Test func tappedLinksMapToPaths() {
        #expect(HostFileLinks.path(from: URL(string: "/Volumes/Demo%20Drive/a.png")!) == "/Volumes/Demo Drive/a.png")
        #expect(HostFileLinks.path(from: URL(string: "file:///tmp/a%20b.pdf")!) == "/tmp/a b.pdf")
        #expect(HostFileLinks.path(from: URL(string: "https://example.com/a.png")!) == nil)
    }

    @Test func relativePathsResolveInTheWorkspace() {
        #expect(HostFileLinks.resolve("ops/a.png", workspace: "/w/example") == "/w/example/ops/a.png")
        #expect(HostFileLinks.resolve("./a.png", workspace: "/w") == "/w/a.png")
        #expect(HostFileLinks.resolve("/abs/a.png", workspace: nil) == "/abs/a.png")
        #expect(HostFileLinks.resolve("ops/a.png", workspace: nil) == nil)
    }
}

@Suite struct MediaReplyTests {
    @Test func quoteNamesTheExactItem() {
        #expect(MediaReply.quote(path: "/Volumes/Workspace/ads/01-ad.png") == "Image: 01-ad.png (/Volumes/Workspace/ads/01-ad.png)")
        #expect(MediaReply.quote(path: "/v/cut.mp4") == "Video: cut.mp4 (/v/cut.mp4)")
        #expect(MediaReply.quote(path: "/v/brief.pdf") == "PDF: brief.pdf (/v/brief.pdf)")
        #expect(MediaReply.quote(path: "/v/all.zip") == "File: all.zip (/v/all.zip)")
    }

    @Test func replyComposesWithTheQuote() {
        let sent = ChatReply.compose(quote: MediaReply.quote(path: "/v/a.png"), text: "Make the headline bigger")
        #expect(sent == "> Image: a.png (/v/a.png)\n\nMake the headline bigger")
    }
}

// MARK: - Shared actions per surface (Step 7)

private func projectItems() -> [ChatItem] {
    let user = text("u1", "right", ChatReply.compose(quote: "Earlier", id: "m0", text: "Why?") + "\n\n\(MessageFileMarker.marker)\n/Users/a/shot.png")
    let reply = text("a1", "left", "Because.")
    let visible = [user, reply]
    return ChatItems.project(visible.map { .item($0, live: false, continueReceipt: false) }, visible: visible, isRunning: false)
}

private func hermesItems(lastUser: HermesTimelineItem? = nil) -> [ChatItem] {
    var first = HermesTimelineItem(id: "h1", kind: .user, text: "First question")
    first.rowId = 1
    let answer = HermesTimelineItem(id: "h2", kind: .assistant, text: "First answer")
    let ask = lastUser ?? HermesTimelineItem(
        id: "h3", kind: .user,
        text: HermesReply.compose(HermesReplyTarget(isAgentMessage: true, quote: "First answer"), text: "Say more")
    )
    let latest = HermesTimelineItem(id: "h4", kind: .assistant, text: "More.")
    return ChatItems.hermes([first, answer, ask, latest])
}

private let grokUser = GrokBotMessage(seq: 1, kind: "user_message", role: "user", text: "Ship it", streaming: false, entryID: "e1", canReply: true)
private let grokReply = GrokBotMessage(seq: 2, kind: "assistant_message", role: "agent", text: "Done.", streaming: false, entryID: "e2", canReply: true, canReact: true)
private let grokNotice = GrokBotMessage(seq: 3, kind: "notice", role: "agent", text: "Bot updated", streaming: false)

private func grokItems(_ entries: [GrokBotMessage] = [grokUser, grokReply]) -> [ChatItem] {
    ChatItems.grokBot(GrokBotTranscript(agentId: "a1", entries: entries, truncated: false, fingerprint: "f"), agentID: "a1")
}

private func message(_ items: [ChatItem], _ id: String) -> ChatMessage {
    items.first { $0.id == id }!.message!
}

@Suite struct ChatMessageMenuTests {
    // MARK: Projects

    @Test func projectsUserMessageOffersTheWebSet() {
        let user = message(projectItems(), "u1")
        #expect(ChatMessageMenu.actions(for: user, context: ChatActionContext()) == [.copy, .selectText, .edit, .reply, .share])
        #expect(
            ChatMessageMenu.actions(for: user, context: ChatActionContext(canEditInBranch: true))
                == [.copy, .selectText, .edit, .editInNewBranch, .reply, .share]
        )
        // Rows without a chat screen behind them: read-only.
        #expect(ChatMessageMenu.actions(for: user, context: ChatActionContext(canControl: false)) == [.copy, .selectText, .share])
    }

    @Test func projectsNewestReplyOffersAskAgainAndBranch() {
        let reply = message(projectItems(), "a1")
        #expect(reply.isLatestReply)
        #expect(
            ChatMessageMenu.actions(for: reply, context: ChatActionContext(canBranch: true))
                == [.copy, .selectText, .reply, .share, .askAgain, .branch, .readAloud]
        )
    }

    @Test func projectsAskAgainWaitsAndIsNotOfferedInTeams() {
        let reply = message(projectItems(), "a1")
        #expect(!ChatMessageMenu.actions(for: reply, context: ChatActionContext(isBusy: true)).contains(.askAgain))
        #expect(!ChatMessageMenu.actions(for: reply, context: ChatActionContext(isTeamChat: true)).contains(.askAgain))
    }

    @Test func projectsAskAgainResendsTheTurnWithItsFiles() throws {
        let resend = try #require(ChatResends.lastUserTurn(projectItems()))
        #expect(resend.text == ChatReply.compose(quote: "Earlier", id: "m0", text: "Why?"))
        #expect(resend.filePaths == ["/Users/a/shot.png"])
        #expect(resend.droppedFiles == 0)
        #expect(ChatResends.droppedFilesNote(resend.droppedFiles, surface: .projects) == nil)
    }

    @Test func projectsEditPutsWordsQuoteAndFilesBack() throws {
        let draft = try #require(ChatResends.edit(message(projectItems(), "u1")))
        #expect(draft == ChatEditDraft(text: "Why?", quote: "Earlier", quoteTargetID: "m0", filePaths: ["/Users/a/shot.png"]))
        // The menu's Edit uses the same parse on the raw message.
        let raw = ChatReply.compose(quote: "Earlier", id: "m0", text: "Why?") + "\n\n\(MessageFileMarker.marker)\n/Users/a/shot.png"
        #expect(ChatResends.projectEdit(raw) == draft)
    }

    // MARK: Hermes

    @Test func hermesNewestReplyOffersAskAgain() {
        let items = hermesItems()
        let latest = message(items, "h4")
        let earlier = message(items, "h2")
        #expect(latest.isLatestReply)
        #expect(!earlier.isLatestReply)
        #expect(ChatMessageMenu.actions(for: latest, context: ChatActionContext(canReact: true)) == [.react, .reply, .copy, .askAgain, .share])
        #expect(ChatMessageMenu.actions(for: earlier, context: ChatActionContext()) == [.reply, .copy, .share])
        #expect(!ChatMessageMenu.actions(for: latest, context: ChatActionContext(isBusy: true)).contains(.askAgain))
        #expect(!ChatMessageMenu.actions(for: latest, context: ChatActionContext(canResendLastTurn: false)).contains(.askAgain))
    }

    @Test func hermesUserMessageOffersEditAndResendButNoBranch() {
        let user = message(hermesItems(), "h3")
        let offered = ChatMessageMenu.actions(for: user, context: ChatActionContext())
        #expect(offered == [.reply, .copy, .edit])
        #expect(!offered.contains(.editInNewBranch), "Hermes has no fork route")
        #expect(!offered.contains(.branch))
    }

    @Test func hermesViewOnlyOffersCopyAndShareOnly() {
        let items = hermesItems()
        let readOnly = ChatActionContext(canControl: false)
        #expect(ChatMessageMenu.actions(for: message(items, "h3"), context: readOnly) == [.copy])
        #expect(ChatMessageMenu.actions(for: message(items, "h4"), context: readOnly) == [.copy, .share])
    }

    @Test func hermesAskAgainSendsTheLastTurnAsSentPointerIncluded() throws {
        let resend = try #require(ChatResends.lastUserTurn(hermesItems()))
        #expect(resend.text == HermesReply.compose(HermesReplyTarget(isAgentMessage: true, quote: "First answer"), text: "Say more"))
        #expect(resend.filePaths.isEmpty)
        #expect(resend.droppedFiles == 0)
    }

    @Test func hermesAskAgainCannotResendUploadsAndSaysSo() throws {
        var withFile = HermesTimelineItem(id: "h3", kind: .user, text: "Look at this")
        withFile.attachments = [HermesAttachment(id: "att-1", name: "A.png", mime: "image/png", size: 10, kind: "image")]
        let resend = try #require(ChatResends.lastUserTurn(hermesItems(lastUser: withFile)))
        #expect(resend.text == "Look at this")
        #expect(resend.droppedFiles == 1)
        #expect(
            ChatResends.droppedFilesNote(resend.droppedFiles, surface: .hermes)
                == "Sent again as a new message, without the 1 file: Hermes takes new uploads only. Attach them again to include them."
        )
    }

    @Test func hermesSlashCommandsAndFileOnlyTurnsAreNotRepeated() {
        #expect(ChatResends.lastUserTurn(hermesItems(lastUser: HermesTimelineItem(id: "h3", kind: .user, text: "/model"))) == nil)
        var filesOnly = HermesTimelineItem(id: "h3", kind: .user, text: "")
        filesOnly.attachments = [HermesAttachment(id: "att-1", name: "A.png", mime: "image/png", size: 10, kind: "image")]
        #expect(ChatResends.lastUserTurn(hermesItems(lastUser: filesOnly)) == nil)
        let user = message(hermesItems(lastUser: filesOnly), "h3")
        #expect(!ChatMessageMenu.actions(for: user, context: ChatActionContext()).contains(.edit), "nothing to put back")
    }

    @Test func hermesEditRestoresTheReplyPointerAsAQuote() throws {
        let draft = try #require(ChatResends.edit(message(hermesItems(), "h3")))
        #expect(draft == ChatEditDraft(text: "Say more", quote: "First answer", quoteIsAgent: true))
        // Sent again through the composer it reads exactly as the original did.
        let target = HermesReplyTarget(isAgentMessage: draft.quoteIsAgent, quote: draft.quote!)
        #expect(HermesReply.compose(target, text: draft.text) == message(hermesItems(), "h3").rawText)
    }

    // MARK: Grok Bots

    @Test func grokReplyAndAskAgainOnlyWhereTheSendRouteCanExpressThem() {
        let items = grokItems()
        let user = message(items, "grokbot:1")
        let reply = message(items, "grokbot:2")
        #expect(reply.isLatestReply)
        #expect(ChatMessageMenu.actions(for: reply, context: ChatActionContext(canReact: true)) == [.react, .reply, .copy, .askAgain])
        #expect(ChatMessageMenu.actions(for: user, context: ChatActionContext()) == [.reply, .copy, .edit])
        // Never a fork, a branch or Select Text on Grok Bot.
        for action in ChatMessageMenu.actions(for: user, context: ChatActionContext(canBranch: true, canEditInBranch: true))
            + ChatMessageMenu.actions(for: reply, context: ChatActionContext(canBranch: true, canEditInBranch: true)) {
            #expect(![.branch, .editInNewBranch, .selectText, .share].contains(action))
        }
    }

    @Test func grokWithoutCanReplyOrControlOffersCopyOnly() {
        let notice = message(grokItems([grokUser, grokReply, grokNotice]), "grokbot:3")
        #expect(notice.isLatestReply)
        #expect(ChatMessageMenu.actions(for: notice, context: ChatActionContext()) == [.copy, .askAgain], "no Reply where Grok Bot offers none")
        let reply = message(grokItems(), "grokbot:2")
        #expect(ChatMessageMenu.actions(for: reply, context: ChatActionContext(canControl: false)) == [.copy])
    }

    @Test func grokAskAgainAndEditProduceTextOnly() throws {
        let attached = GrokBotMessage(
            seq: 1, kind: "user-attachment", role: "user", text: "Use B", streaming: false, entryID: "e1",
            replyTo: "e0", replyQuote: "A or B?",
            attachments: [GrokBotAttachment(index: 0, name: "b.png", kind: "image", downloadable: true)], canReply: true
        )
        let items = grokItems([attached, grokReply])
        #expect(ChatResends.lastUserTurn(items) == ChatResend(text: "Use B", droppedFiles: 1, replyTo: "e0"))
        let draft = try #require(ChatResends.edit(message(items, "grokbot:1")))
        #expect(draft == ChatEditDraft(text: "Use B", quote: "A or B?", quoteTargetID: "e0", droppedFiles: 1))
        #expect(
            ChatResends.droppedFilesNote(1, surface: .grokBot, editing: true)
                == "Your words are back in the message box, without the 1 file: Grok Bot's send route takes text only."
        )
    }

    @Test func grokSendBodyMatchesTheHostRequest() throws {
        // Rust `GrokBotSendMessageRequest` is camelCase and skips a nil `reply_to`.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(String(data: try encoder.encode(GrokBotSendBody(text: "Hi", replyTo: "e2")), encoding: .utf8) == #"{"replyTo":"e2","text":"Hi"}"#)
        #expect(String(data: try encoder.encode(GrokBotSendBody(text: "Hi")), encoding: .utf8) == #"{"text":"Hi"}"#)
        #expect(String(data: try encoder.encode(GrokBotSendBody(text: "Hi", replyTo: " ")), encoding: .utf8) == #"{"text":"Hi"}"#)
    }

    // MARK: Every surface

    @Test func systemLinesOfferNothing() {
        let system = ChatMessage(role: .system, text: "Model changed", origin: .project(text("s1", "center", "Model changed")))
        #expect(ChatMessageMenu.actions(for: system, context: ChatActionContext()).isEmpty)
    }

    @Test func aStreamingReplyIsNotRegenerated() {
        var reply = message(hermesItems(), "h4")
        reply.streaming = true
        #expect(!ChatMessageMenu.actions(for: reply, context: ChatActionContext()).contains(.askAgain))
    }

    @Test func surfacesAreKnownFromTheMessage() {
        #expect(message(projectItems(), "u1").origin.surface == .projects)
        #expect(message(hermesItems(), "h3").origin.surface == .hermes)
        #expect(message(grokItems(), "grokbot:1").origin.surface == .grokBot)
    }
}

@Suite struct ChatFeedbackTests {
    @Test func eachEventPlaysOneOfTheAppsFiveHaptics() {
        #expect(ChatFeedback.Kind.allCases.map(\.rawValue) == ["tap", "select", "success", "warn", "thud"])
        #expect(ChatFeedback.kind(for: .send) == .tap)
        #expect(ChatFeedback.kind(for: .sendFailed) == .warn)
        #expect(ChatFeedback.kind(for: .sendUnconfirmed) == .warn)
        #expect(ChatFeedback.kind(for: .resent) == .success)
        #expect(ChatFeedback.kind(for: .tabSelected) == .select)
        #expect(ChatFeedback.kind(for: .rowSelected) == .select)
    }

    @Test func grokSendOutcomesMapToEvents() {
        #expect(GrokBotSendOutcome.landed.feedback == nil)
        #expect(GrokBotSendOutcome.skipped.feedback == nil)
        #expect(GrokBotSendOutcome.unconfirmed.feedback == .sendUnconfirmed)
        #expect(GrokBotSendOutcome.failed.feedback == .sendFailed)
    }
}

@Suite struct RecentPhotosTests {
    @Test func onlyWherePhotosCanGo() {
        #expect(ChatSurfaceKind.projects.acceptsImageAttachments)
        #expect(ChatSurfaceKind.hermes.acceptsImageAttachments)
        #expect(!ChatSurfaceKind.grokBot.acceptsImageAttachments, "Grok Bot's send route is text only")
        #expect(RecentPhotos.presentation(access: .authorized, surface: .grokBot, showing: true, canAttach: true) == .hidden)
    }

    @Test func eachAccessStateDegradesGracefully() {
        func shown(_ access: RecentPhotos.Access) -> RecentPhotos.Presentation {
            RecentPhotos.presentation(access: access, surface: .hermes, showing: true, canAttach: true)
        }
        #expect(shown(.notDetermined) == .allowAccess, "one chip; the question comes only on its tap")
        #expect(shown(.authorized) == .strip(limited: false))
        #expect(shown(.limited) == .strip(limited: true))
        #expect(shown(.denied) == .hidden)
        #expect(shown(.restricted) == .hidden)
    }

    @Test func theLibraryIsReadOnlyOnceAccessIsGranted() {
        #expect(RecentPhotos.mayFetch(.authorized))
        #expect(RecentPhotos.mayFetch(.limited))
        #expect(!RecentPhotos.mayFetch(.notDetermined), "a fetch before access would ask")
        #expect(!RecentPhotos.mayFetch(.denied))
        #expect(!RecentPhotos.mayFetch(.restricted))
    }

    @Test func hiddenWhileTypingOrFull() {
        #expect(RecentPhotos.presentation(access: .authorized, surface: .projects, showing: false, canAttach: true) == .hidden)
        #expect(RecentPhotos.presentation(access: .authorized, surface: .projects, showing: true, canAttach: false) == .hidden)
    }

    @Test func fileNamesKeepTheOriginalFormat() {
        #expect(RecentPhotos.fileName(original: "IMG_0042.HEIC", uniformTypeExtension: "heic", stamp: 7) == "IMG_0042.HEIC")
        #expect(RecentPhotos.fileName(original: "IMG_0042", uniformTypeExtension: "heic", stamp: 7) == "IMG_0042.heic")
        #expect(RecentPhotos.fileName(original: nil, uniformTypeExtension: nil, stamp: 7) == "Photo-7.jpg")
        #expect(RecentPhotos.fileName(original: "../", uniformTypeExtension: "png", stamp: 7) == "Photo-7.png")
    }
}
