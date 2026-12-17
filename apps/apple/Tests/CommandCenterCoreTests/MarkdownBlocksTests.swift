import Testing
@testable import CommandCenterCore

@Test func parsesHeadingsParagraphsAndRules() {
    let blocks = MarkdownParser.parse("""
    # Title ##
    Some **bold** text
    on two lines.

    ---
    Setext
    ======
    ###### Six
    #NotAHeading
    """)
    #expect(blocks == [
        .heading(level: 1, text: "Title"),
        .paragraph("Some **bold** text\non two lines."),
        .rule,
        .heading(level: 1, text: "Setext"),
        .heading(level: 6, text: "Six"),
        .paragraph("#NotAHeading"),
    ])
}

@Test func parsesFencedCodeWithLanguageAndKeepsIndentation() {
    let blocks = MarkdownParser.parse("""
    Run this:
    ```swift
    func hello() {
        print("hi")
    }
    ```
    Done.
    """)
    #expect(blocks == [
        .paragraph("Run this:"),
        .code(language: "swift", code: "func hello() {\n    print(\"hi\")\n}", isComplete: true),
        .paragraph("Done."),
    ])
}

@Test func streamingFenceStaysOpenUntilItCloses() {
    let blocks = MarkdownParser.parse("Partial\n~~~~\nlet x = 1\n```\nstill code")
    #expect(blocks == [
        .paragraph("Partial"),
        .code(language: nil, code: "let x = 1\n```\nstill code", isComplete: false),
    ])
}

@Test func parsesBulletOrderedNestedAndTaskLists() {
    let blocks = MarkdownParser.parse("""
    - one
    - two
      - nested
    - [x] done
    - [ ] todo

    3. third
    4. fourth
       continued
    """)
    #expect(blocks.count == 2)
    guard case let .list(bullets) = blocks[0], case let .list(numbers) = blocks[1] else {
        Issue.record("expected two lists, got \(blocks)")
        return
    }
    #expect(!bullets.ordered)
    #expect(bullets.items.map(\.text) == ["one", "two", "done", "todo"])
    #expect(bullets.items[1].children == [.list(MarkdownList(ordered: false, items: [MarkdownListItem(text: "nested")]))])
    #expect(bullets.items[2].checked == true)
    #expect(bullets.items[3].checked == false)
    #expect(numbers.ordered)
    #expect(numbers.start == 3)
    #expect(numbers.items.map(\.text) == ["third", "fourth\ncontinued"])
}

@Test func looseListKeepsItemsAcrossBlankLinesAndCodeInsideItems() {
    let blocks = MarkdownParser.parse("""
    1. First

    2. Second
       ```sh
       make test
       ```
    After the list.
    """)
    guard case let .list(list) = blocks.first else {
        Issue.record("expected a list, got \(blocks)")
        return
    }
    #expect(list.items.map(\.text) == ["First", "Second"])
    #expect(list.items[1].children == [.code(language: "sh", code: "make test", isComplete: true)])
    #expect(blocks.last == .paragraph("After the list."))
}

@Test func parsesQuotesRecursively() {
    let blocks = MarkdownParser.parse("> Note:\n> - a\n> - b\n\nafter")
    #expect(blocks == [
        .quote([.paragraph("Note:"), .list(MarkdownList(ordered: false, items: [.init(text: "a"), .init(text: "b")]))]),
        .paragraph("after"),
    ])
}

@Test func parsesTablesWithAlignmentAndEscapedPipes() {
    let blocks = MarkdownParser.parse("""
    | Name | Count | Note |
    |:-----|------:|:----:|
    | a    | 1     | `x|y` |
    | b \\| c | 22 |
    """)
    #expect(blocks == [
        .table(MarkdownTable(
            header: ["Name", "Count", "Note"],
            alignments: [.leading, .trailing, .center],
            rows: [["a", "1", "`x|y`"], ["b | c", "22"]]
        )),
    ])
    if case let .table(table) = blocks.first { #expect(table.columnCount == 3) }
}

@Test func starRulesAreNotListsAndPlainTextIsOneParagraph() {
    #expect(MarkdownParser.parse("* * *") == [.rule])
    #expect(MarkdownParser.parse("Hello world") == [.paragraph("Hello world")])
    #expect(MarkdownParser.parse("   \n\n") == [])
    #expect(MarkdownParser.parse("Costs 2. Then\n2. not a list start") == [.paragraph("Costs 2. Then\n2. not a list start")])
}
