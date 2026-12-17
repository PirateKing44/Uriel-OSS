import Foundation
import Testing
@testable import CommandCenterCore

// The one transcript model (`ChatItem`) every chat surface renders from, and
// the one pin rule (`ChatScrollPin`) every transcript scrolls by.

private func projectMessage(_ id: String, _ position: String, _ content: String, type: String = "text", createdAt: Int64 = 0) -> Message {
    Message(
        id: id, conversationID: "c1", messageID: nil, type: type,
        content: .object(["content": .string(content)]), position: position,
        status: "finish", hidden: false, createdAt: createdAt, backendTurnID: nil
    )
}

private func message(_ item: ChatItem) -> ChatMessage? { item.message }

@Suite struct ChatItemProjectTests {
    @Test func userMessageSplitsQuoteFilesAndWords() throws {
        let raw = ChatReply.compose(quote: "Earlier answer", id: "m0", text: "Why?")
            + "\n\n\(MessageFileMarker.marker)\n/Users/a/shot.png\n/Users/a/report.pdf"
        let item = ChatItems.project(projectMessage("u1", "right", raw, createdAt: 42))
        let user = try #require(message(item))
        #expect(item.id == "u1")
        #expect(user.role == .user)
        #expect(user.text == "Why?")
        #expect(user.quote == ChatQuote(author: .unknown, text: "Earlier answer", targetID: "m0"))
        #expect(user.attachments.map(\.name) == ["shot.png", "report.pdf"])
        #expect(user.attachments.map(\.kind) == [.image, .pdf])
        #expect(user.attachments.first?.source == .host(.local(path: "/Users/a/shot.png")))
        #expect(user.atMs == 42)
        #expect(user.hasBubble)
        // Secret masking and Copy read the words as sent, quote included.
        #expect(user.rawText.hasSuffix("Why?"))
        #expect(user.rawText.contains("Earlier answer"))
    }

    @Test func filesOnlyMessageHasNoBubble() throws {
        let item = ChatItems.project(projectMessage("u2", "right", "\(MessageFileMarker.marker)\n/Users/a/clip.mov"))
        let user = try #require(message(item))
        #expect(!user.hasBubble)
        #expect(user.attachments.first?.streams == true)
    }

    @Test func assistantReplySplitsImagesAndLinkedFiles() throws {
        let text = "Here it is:\n\n![chart](/w/chart.png)\n\nSee [the log](/w/run.log)."
        let item = ChatItems.project(projectMessage("a1", "left", text), workspace: "/w")
        let reply = try #require(message(item))
        #expect(reply.role == .assistant)
        #expect(reply.blocks.count == 4)
        #expect(reply.blocks[0] == .markdown("Here it is:"))
        #expect(reply.blocks[1] == .inlineImage(alt: "chart", source: "/w/chart.png"))
        // The linked log is shown as a file; the picture already shown is not repeated.
        #expect(reply.blocks[3] == .media([.host("/w/run.log")]))
    }

    @Test func streamingReplyHoldsLinkedFilesBack() throws {
        let item = ChatItems.project(projectMessage("a1", "left", "See [log](/w/run.log)."), live: true, workspace: "/w")
        let reply = try #require(message(item))
        #expect(reply.streaming)
        #expect(reply.blocks == [.markdown("See [log](/w/run.log).")])
    }

    @Test func workRowsStayProjectActivity() {
        let tool = Message(
            id: "t1", conversationID: "c1", messageID: nil, type: "tool_call",
            content: .object(["name": .string("Bash")]), position: "left",
            status: "finish", hidden: false, createdAt: 0, backendTurnID: nil
        )
        #expect(ChatItems.project(tool).kind == .projectActivity(tool))
    }

    @Test func transcriptMarksTheTurnReplyLatestReplyAndWorkingRow() throws {
        let messages = [
            projectMessage("u1", "right", "Hi"),
            projectMessage("a1", "left", "Hello"),
            projectMessage("u2", "right", "And?"),
        ]
        let entries = messages.map { TranscriptEntry.item($0, live: false, continueReceipt: false) }
        let items = ChatItems.project(entries, visible: messages, isRunning: true, working: true)
        #expect(items.map(\.id) == ["u1", "a1", "u2", "working"])
        let reply = try #require(items[1].message)
        #expect(reply.turnReply == "Hello")
        #expect(reply.isLatestReply)
        #expect(reply.copyText == "Hello")
        #expect(items[3].kind == .working("Working…"))
    }
}

@Suite struct ChatItemHermesTests {
    private let image = HermesMedia(path: "/tmp/a.png", name: "a.png", kind: "image", url: "/api/hermes/agents/p/threads/s/media?path=%2Ftmp%2Fa.png")
    private let pdf = HermesMedia(path: "/tmp/r.pdf", name: "r.pdf", kind: "pdf", url: "/api/hermes/agents/p/threads/s/media?path=%2Ftmp%2Fr.pdf")

    @Test func assistantReplyKeepsMediaInPlaceAndReactions() throws {
        var item = HermesTimelineItem(id: "h1", kind: .assistant, text: "Look:\n\n![a](media:0)\n\nAnd [r](media:1)", atMs: 9)
        item.media = [image, pdf]
        item.reactions = [HermesReaction(emoji: "👍", author: HermesReactions.user), HermesReaction(emoji: "👍", author: "sample-agent")]
        let chat = ChatItems.hermes(item)
        let reply = try #require(chat.message)
        #expect(chat.id == "h1")
        #expect(reply.role == .assistant)
        #expect(reply.blocks.first == .markdown("Look:"))
        #expect(reply.blocks.contains(.media([.hermes(image)])))
        #expect(reply.blocks.contains(.media([.hermes(pdf)])))
        #expect(reply.reactions == [ChatReaction(emoji: "👍", count: 2, mine: true, authors: [HermesReactions.user, "sample-agent"])])
        #expect(reply.atMs == 9)
        #expect(ChatAttachment.hermes(image).source == .hermes(url: image.url!, name: "a.png"))
    }

    @Test func userMessageParsesTheReplyPointerAndUploads() throws {
        let target = HermesReplyTarget(isAgentMessage: true, quote: "Variant A is strongest")
        var item = HermesTimelineItem(id: "h2", kind: .user, text: HermesReply.compose(target, text: "Use A"))
        item.attachments = [HermesAttachment(id: "att-1", name: "A.png", mime: "image/png", size: 10, kind: "image")]
        let user = try #require(ChatItems.hermes(item).message)
        #expect(user.text == "Use A")
        #expect(user.quote == ChatQuote(author: .agent, text: "Variant A is strongest"))
        #expect(user.attachments.count == 1)
        #expect(user.attachments[0].kind == .image)
        #expect(user.attachments[0].source == nil)
        #expect(user.copyText == "Use A")
    }

    @Test func mediaWithoutURLIsAChip() {
        let chip = ChatAttachment.hermes(HermesMedia(path: "rel.png", name: "rel.png", kind: "image"))
        #expect(chip.origin == .unavailable)
        #expect(chip.source == nil)
    }

    @Test func toolRowsPromptsAndWorkingLine() {
        let tool = HermesTimelineItem(id: "t", kind: .tool)
        let items = ChatItems.hermes([tool], prompts: [], working: "Running terminal")
        #expect(items.map(\.id) == ["t", "hermes.working"])
        #expect(items[0].kind == .hermesActivity(tool))
        #expect(items[1].kind == .working("Running terminal"))
    }
}

@Suite struct ChatItemGrokBotTests {
    private let file = GrokBotAttachment(index: 0, name: "notes.pdf", sizeBytes: 1200, kind: "pdf", downloadable: true)
    private let locked = GrokBotAttachment(index: 1, name: "photo.jpg", kind: "image", downloadable: false)

    @Test func messagesMapWithRepliesReactionsAndFiles() throws {
        let target = GrokBotMessage(seq: 1, kind: "message", role: "assistant", text: "Here are the notes", streaming: false, entryID: "e1")
        let reply = GrokBotMessage(
            seq: 2, kind: "message", role: "user", text: "Thanks", atMs: 5, streaming: false, entryID: "e2",
            replyTo: "e1", reactions: [GrokBotReaction(emoji: "❤️", count: 1, mine: true, reactorIds: ["me"])]
        )
        let withFiles = GrokBotMessage(seq: 3, kind: "message", role: "assistant", text: "**Done**", streaming: false, entryID: "e3", attachments: [file, locked])
        let transcript = GrokBotTranscript(agentId: "a1", entries: [target, reply, withFiles], truncated: true, fingerprint: "f")
        let items = ChatItems.grokBot(transcript, agentID: "a1")

        #expect(items.map(\.id) == ["grokbot.trimmed", "grokbot:1", "grokbot:2", "grokbot:3"])
        #expect(items[0].kind == .notice("Earlier messages were trimmed by Grok Bot."))

        let assistant = try #require(items[1].message)
        #expect(assistant.role == .assistant)
        // Assistant text goes through the markdown renderer, as on every surface.
        #expect(assistant.blocks == [.markdown("Here are the notes")])

        let user = try #require(items[2].message)
        #expect(user.role == .user)
        #expect(user.blocks.isEmpty)
        #expect(user.quote == ChatQuote(author: .agent, text: "Here are the notes", targetID: "grokbot:1"))
        #expect(user.reactions == [ChatReaction(emoji: "❤️", count: 1, mine: true, authors: ["me"])])
        #expect(user.atMs == 5)

        let files = try #require(items[3].message).attachments
        #expect(files.map(\.kind) == [.pdf, .image])
        // `files/{index}` through MediaLoader, only when Grok Bot lets it download.
        #expect(files[0].source == .grokBot(agentID: "a1", entryID: "e3", index: 0, name: "notes.pdf"))
        #expect(files[1].source == nil)
        #expect(!files[0].loadsOnAppear)
    }

    @Test func pendingReactionsOverrideTheReplica() throws {
        let entry = GrokBotMessage(seq: 1, kind: "message", role: "assistant", text: "Hi", streaming: false, entryID: "e1", canReact: true)
        let transcript = GrokBotTranscript(agentId: "a1", entries: [entry], truncated: false, fingerprint: "f")
        let pending = [GrokBotReaction(emoji: "👍", count: 1, mine: true, reactorIds: ["me"])]
        let items = ChatItems.grokBot(transcript, agentID: "a1") { _ in pending }
        #expect(try #require(items.first?.message).reactions.map(\.emoji) == ["👍"])
    }

    @Test func replyToAMissingTargetStillQuotes() throws {
        let orphan = GrokBotMessage(seq: 4, kind: "message", role: "user", text: "Re", streaming: false, replyTo: "gone", replyQuote: "old words")
        let item = ChatItems.grokBot(orphan, agentID: "a1")
        #expect(try #require(item.message).quote == ChatQuote(author: .unknown, text: "old words", targetID: nil))
    }
}

@Suite struct ChatScrollPinTests {
    @Test func startsPinnedAndFollowsContent() {
        let pin = ChatScrollPin()
        #expect(pin.pinned)
        #expect(pin.shouldScroll(on: .content))
        #expect(!pin.showsJumpToLatest)
    }

    // MARK: Show more / Show less

    @Test func unfoldingHoldsTheReadersPlace() {
        var pin = ChatScrollPin()
        pin.beginFold()
        #expect(pin.holding)
        #expect(!pin.shouldScroll(on: .content), "a reply arriving now must not carry the reader to the end")
        // The bubble's size changing, or the app's own scroll, does not follow the end again.
        pin.geometryChanged(atBottom: false, motion: .idle)
        pin.geometryChanged(atBottom: true, motion: .programmatic)
        #expect(pin.holding)
        #expect(!pin.pinned)
    }

    @Test func aFoldThatSettlesAwayFromTheEndKeepsHolding() {
        var pin = ChatScrollPin()
        pin.beginFold()
        pin.geometryChanged(atBottom: false, motion: .idle)
        pin.foldSettled()
        #expect(pin.holding)
        #expect(pin.showsJumpToLatest)
    }

    @Test func aFoldThatSettlesWithTheEndInViewFollowsAgain() {
        var pin = ChatScrollPin()
        pin.beginFold()
        pin.foldSettled()
        #expect(!pin.holding)
        #expect(pin.pinned)
        // Settling twice, or without a fold, changes nothing.
        pin.geometryChanged(atBottom: false, motion: .dragging)
        pin.foldSettled()
        #expect(!pin.pinned)
    }

    @Test func theReaderScrollingToTheEndEndsTheHold() {
        var pin = ChatScrollPin()
        pin.beginFold()
        pin.geometryChanged(atBottom: false, motion: .idle)
        pin.geometryChanged(atBottom: true, motion: .decelerating)
        #expect(!pin.holding)
        #expect(pin.pinned)
        // With the end already in view there is no geometry change to say so: the drag does.
        pin.beginFold()
        pin.scrollPhaseChanged(motion: .dragging)
        #expect(!pin.holding)
        #expect(pin.pinned)
    }

    @Test func sendAndJumpEndTheHoldButALateSendDoesNot() {
        var pin = ChatScrollPin()
        pin.requestEnd()
        let atTheTap = pin.endRequest
        // Unfolded while the post was on its way: its return leaves the reader alone.
        pin.beginFold()
        pin.requestEndAfterSend()
        #expect(pin.endRequest == atTheTap)
        #expect(pin.holding)
        pin.jumpToLatest()
        #expect(!pin.holding)
        #expect(pin.pinned)
        pin.beginFold()
        pin.requestEnd()
        #expect(!pin.holding)
        pin.jumpLanded()
        let before = pin.endRequest
        pin.requestEndAfterSend()
        #expect(pin.endRequest != before)
    }

    @Test func scrollingUpUnpinsAndNewTokensDoNotScroll() {
        var pin = ChatScrollPin()
        pin.geometryChanged(atBottom: false, motion: .dragging)
        #expect(!pin.pinned)
        // A new token or a new row (Grok: every `entries.count` change) does not move the view.
        #expect(!pin.shouldScroll(on: .content))
        #expect(pin.showsJumpToLatest)
    }

    @Test func flickMomentumLeavingTheEndUnpins() {
        var pin = ChatScrollPin()
        pin.geometryChanged(atBottom: false, motion: .decelerating)
        #expect(!pin.pinned)
    }

    @Test func contentGrowingAboveTheEndDoesNotUnpin() {
        var pin = ChatScrollPin()
        // An image loading or a fold opening: the end moves away, the user is not scrolling.
        pin.geometryChanged(atBottom: false, motion: .idle)
        #expect(pin.pinned)
        #expect(pin.shouldScroll(on: .content))
    }

    @Test func theAppsOwnAnimatedScrollDoesNotUnpin() {
        var pin = ChatScrollPin()
        // Rows re-estimating during an animated scroll to the end (was: any non-idle phase unpinned).
        pin.geometryChanged(atBottom: false, motion: .programmatic)
        pin.scrollPhaseChanged(motion: .programmatic)
        #expect(pin.pinned)
    }

    @Test func phaseChangeAfterLeavingTheEndUnpins() {
        var pin = ChatScrollPin()
        pin.geometryChanged(atBottom: false, motion: .idle)
        pin.scrollPhaseChanged(motion: .dragging)
        #expect(!pin.pinned)
    }

    @Test func scrollingWhileAtTheEndKeepsThePin() {
        var pin = ChatScrollPin()
        pin.scrollPhaseChanged(motion: .dragging)
        #expect(pin.pinned)
    }

    @Test func reachingTheEndOrJumpingRepins() {
        var pin = ChatScrollPin()
        pin.geometryChanged(atBottom: false, motion: .dragging)
        pin.geometryChanged(atBottom: true, motion: .dragging)
        #expect(pin.pinned)

        pin.geometryChanged(atBottom: false, motion: .dragging)
        #expect(pin.shouldScroll(on: .userRequest))
        pin.follow()
        #expect(pin.pinned)
        #expect(!pin.showsJumpToLatest)
    }

    /// Build 31: a tap on "jump to latest" while a flick still decelerated was
    /// undone. The leftover momentum must not unpin while the jump lands.
    @Test func jumpTappedDuringMomentumStaysPinned() {
        var pin = ChatScrollPin()
        pin.geometryChanged(atBottom: false, motion: .dragging)
        pin.scrollPhaseChanged(motion: .decelerating)
        #expect(pin.showsJumpToLatest)

        pin.jumpToLatest()
        #expect(pin.pinned)
        #expect(pin.jumping)
        #expect(pin.showsJumpToLatest)
        // Momentum from the flick the tap interrupted, still away from the end.
        pin.scrollPhaseChanged(motion: .decelerating)
        pin.geometryChanged(atBottom: false, motion: .decelerating)
        #expect(pin.pinned)
        // The jump's own animation, the end moving as rows re-estimate.
        pin.scrollPhaseChanged(motion: .programmatic)
        pin.geometryChanged(atBottom: true, motion: .programmatic)
        pin.geometryChanged(atBottom: false, motion: .programmatic)
        #expect(pin.pinned)
        #expect(pin.shouldScroll(on: .content), "following streaming resumes")

        pin.geometryChanged(atBottom: true, motion: .programmatic)
        pin.jumpLanded()
        #expect(!pin.jumping)
        #expect(pin.pinned)
    }

    @Test func aNewDragDuringAJumpUnpins() {
        var pin = ChatScrollPin()
        pin.geometryChanged(atBottom: false, motion: .dragging)
        pin.jumpToLatest()
        // The user grabs the list again before the jump lands.
        pin.scrollPhaseChanged(motion: .dragging)
        #expect(!pin.jumping)
        #expect(!pin.pinned)
        #expect(pin.showsJumpToLatest)
        // And that drag's own momentum unpins as usual.
        pin.geometryChanged(atBottom: true, motion: .dragging)
        pin.geometryChanged(atBottom: false, motion: .decelerating)
        #expect(!pin.pinned)
    }

    @Test func sendDuringAFlickRequestsTheEndAndHoldsThePin() {
        var pin = ChatScrollPin()
        #expect(pin.endRequest == nil)
        pin.geometryChanged(atBottom: false, motion: .dragging)
        pin.scrollPhaseChanged(motion: .decelerating)
        #expect(!pin.pinned)

        // Send: the same scroll to the end as the jump button, without its glide.
        pin.requestEnd()
        #expect(pin.pinned && pin.jumping)
        #expect(pin.endRequest == ChatScrollPin.EndRequest(serial: 1, animated: false))
        pin.geometryChanged(atBottom: false, motion: .decelerating)
        #expect(pin.pinned, "leftover momentum does not undo the Send")

        // After the send lands, again: each request is new, so it runs again.
        pin.requestEnd()
        #expect(pin.endRequest?.serial == 2)
        pin.jumpToLatest()
        #expect(pin.endRequest == ChatScrollPin.EndRequest(serial: 3, animated: true))
    }

    @Test func momentumAfterALandedJumpUnpinsAgain() {
        var pin = ChatScrollPin()
        pin.geometryChanged(atBottom: false, motion: .dragging)
        pin.jumpToLatest()
        pin.geometryChanged(atBottom: true, motion: .programmatic)
        pin.jumpLanded()
        pin.geometryChanged(atBottom: false, motion: .decelerating)
        #expect(!pin.pinned)
    }

    @Test func bottomDetectionAllowsTheToleranceAndTheComposerInset() {
        // 1000 of content, a 600 high view with a 100 composer inset.
        #expect(ChatScrollPin.isAtBottom(contentOffsetY: 500, containerHeight: 600, bottomInset: 100, contentHeight: 1000))
        #expect(ChatScrollPin.isAtBottom(contentOffsetY: 421, containerHeight: 600, bottomInset: 100, contentHeight: 1000))
        #expect(!ChatScrollPin.isAtBottom(contentOffsetY: 419, containerHeight: 600, bottomInset: 100, contentHeight: 1000))
    }

    @Test func jumpControlRemainsUntilTheActualEndMarkerLands() {
        var pin = ChatScrollPin()
        pin.geometryChanged(atBottom: false, motion: .dragging)
        pin.jumpToLatest()
        #expect(pin.showsJumpToLatest)

        // A timed layout pass that misses the end must leave a usable button.
        pin.jumpLanded()
        #expect(!pin.pinned)
        #expect(pin.showsJumpToLatest)

        pin.jumpToLatest()
        pin.geometryChanged(atBottom: true, motion: .programmatic)
        pin.jumpLanded()
        #expect(pin.pinned)
        #expect(!pin.showsJumpToLatest)
    }

    @Test func lateAcknowledgementHonorsManualScroll() {
        var pin = ChatScrollPin()
        pin.requestEnd()
        pin.geometryChanged(atBottom: false, motion: .dragging)
        let before = pin.endRequest
        pin.requestEndAfterSend()
        #expect(!pin.pinned)
        #expect(pin.endRequest == before)
    }

    @Test func exactEndRequiresMoreThanTheFollowingTolerance() {
        #expect(ChatScrollPin.isAtBottom(contentOffsetY: 421, containerHeight: 600, bottomInset: 100, contentHeight: 1000))
        #expect(!ChatScrollPin.isAtEnd(contentOffsetY: 421, containerHeight: 600, bottomInset: 100, contentHeight: 1000))
        #expect(ChatScrollPin.isAtEnd(contentOffsetY: 499, containerHeight: 600, bottomInset: 100, contentHeight: 1000))
    }
}
