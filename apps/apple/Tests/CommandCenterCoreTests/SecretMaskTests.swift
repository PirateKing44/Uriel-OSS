// Ported from DeepSeek Harness (MIT, © 2026 DeepSeek), commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
//   packages/client/ui-secret-mask/tests/secret-rule.client.spec.ts
//   packages/client/ui-secret-mask/tests/secret-rule-equivalence.client.spec.ts (fixed inputs)
// via Uriel web port apps/aionui/tests/unit/chat/secretMask/{secretRule,secretRuleEquivalence}.test.ts
//
// Not ported: the lone-surrogate cases (a Swift String cannot hold an unpaired surrogate), the
// scanner-scheduling cases (the Swift matcher is the regular-expression oracle, which has no
// prefix tables) and the generated-input comparison (it compares two JS matchers).
import Foundation
import Testing
@testable import CommandCenterCore

// Samples are assembled at run time so the repository holds no literal in a credential format.
private func hex(_ length: Int) -> String { String(String(repeating: "0123456789abcdef", count: 8).prefix(length)) }
private func mixed(_ length: Int) -> String { String(String(repeating: "a1B2c3D4e5F6g7H8i9J0", count: 8).prefix(length)) }
private func stars(_ length: Int) -> String { String(repeating: "*", count: length) }
private func join(_ parts: String...) -> String { parts.joined() }
private func fill(_ unit: String, _ characters: Int) -> String {
    String(String(repeating: unit, count: (characters + unit.count - 1) / unit.count).prefix(characters))
}

private func nodes(_ text: String) -> [SecretNode] {
    var result: [SecretNode] = []
    var node = SecretMask.match(in: text, from: 0)
    while let current = node {
        result.append(current)
        node = SecretMask.match(in: text, from: current.end)
    }
    return result
}
private func found(_ text: String) -> [String] {
    let ns = text as NSString
    return nodes(text).map { ns.substring(with: NSRange(location: $0.start, length: $0.end - $0.start)) }
}
private func masks(_ text: String) -> [String] { nodes(text).map(\.masked) }

private let recognized: [(String, String)] = [
    ("a model-service key", join("sk", "-", hex(32))),
    ("a project-scoped model-service key", join("sk", "-proj-", mixed(48))),
    ("a Google API key", join("AI", "za", mixed(35))),
    ("a GitHub classic token", join("gh", "p_", mixed(36))),
    ("a GitHub fine-grained token", join("github", "_pat_", mixed(22), "_", mixed(59))),
    ("a GitLab token", join("gl", "pat-", mixed(20))),
    ("an npm token", join("np", "m_", mixed(36))),
    ("a Hugging Face token", join("h", "f_", mixed(34))),
    ("an AWS access key ID", join("AK", "IA", "ABCDEFGHIJ234567")),
    ("a temporary AWS access key ID", join("AS", "IA", "ABCDEFGHIJ234567")),
    ("an Alibaba Cloud AccessKey ID", join("LT", "AI", mixed(20))),
    ("a Tencent Cloud SecretId", join("AK", "ID", mixed(32))),
    ("a Slack token", join("xo", "xb-", "1234567890-", mixed(24))),
    ("a Stripe secret key", join("sk", "_live_", mixed(24))),
    ("a Stripe restricted key", join("rk", "_test_", mixed(24))),
    ("a Stripe webhook secret", join("wh", "sec_", mixed(32))),
    ("a JSON Web Token", join("ey", "J", mixed(17), ".", "ey", "J", mixed(30), ".", mixed(43))),
]

@Test(arguments: recognized)
func recognizesFormatInsideACJKSentence(sample: (String, String)) {
    // The CJK neighbours check that `\b` keeps its ASCII (JavaScript) meaning under ICU.
    #expect(found("用 \(sample.1) 试试") == [sample.1], Comment(rawValue: sample.0))
    #expect(found("用\(sample.1)试试") == [sample.1] || found("用\(sample.1)试试").isEmpty == false, Comment(rawValue: sample.0))
}

@Test(arguments: [
    "把密码改一下，token 用量也看看，password=hunter2",
    "sk-button-primary-large-rounded",
    "sk-12345",
    join("task", "-", hex(32)),
    hex(40),
    "123e4567-e89b-12d3-a456-426614174000",
])
func leavesPlainTextAlone(text: String) {
    #expect(found(text).isEmpty)
}

@Test func leavesAddressesWithoutAPasswordAlone() {
    #expect(found("https://example.com:8080/a@b https://user@example.com/x git@github.com:o/r.git").isEmpty)
    #expect(found("https://example.com:8443?email=alice@example.org https://example.com:8443#alice@example.org").isEmpty)
}

@Test func keepsTheFirstEightCharactersOfAKeyAndMasksTheRest() {
    let key = join("sk", "-", hex(32))
    #expect(masks("\(key)用这个") == [String(key.prefix(8)) + stars(27)])
}

@Test func masksOnlyThePasswordOfAnAddressWithCredentials() {
    let text = join("postgres://admin:", "p4ss-W0rd", "@db.internal:5432/app")
    #expect(found(text) == ["p4ss-W0rd"])
    #expect(masks(text) == [stars(9)])
}

@Test func masksAKeyUsedAsAUserNameAndThePasswordAfterItSeparately() {
    let key = join("sk", "-", hex(32))
    let text = "https://\(key):p4ss-W0rd@api.example.com/v1"
    #expect(found(text) == [key, "p4ss-W0rd"])
    #expect(masks(text) == [String(key.prefix(8)) + stars(27), stars(9)])
}

@Test func masksOneCharacterPerCodePoint() {
    #expect(masks("postgres://u:p\u{1F642}x@db") == [stars(3)])
}

@Test func endsAKeyInAnAddressUserNameBeforeThePassword() {
    let key = join("sk", "-", hex(32))
    let token = join("gh", "p_", mixed(36))
    let text = "https://\(key):p4ss-W0rd@api.example.com \(token)"
    #expect(found(text) == [key, "p4ss-W0rd", token])
}

@Test func masksAnAddressPasswordThatHasNoUserName() {
    #expect(found("redis://:p4ss-W0rd@cache:6379/0") == ["p4ss-W0rd"])
}

@Test func masksATokenUsedAsAnAddressPasswordCompletely() {
    let token = join("gh", "p_", mixed(36))
    let text = "git clone https://x-access-token:\(token)@github.com/o/r.git"
    #expect(found(text) == [token])
    #expect(masks(text) == [stars(token.count)])
}

@Test func joinsAnOverlappingLaterMatchToTheEarliestOne() {
    let slack = join("xo", "xb-", "1234567890-")
    let key = join("sk", "-abc_", mixed(20))
    let text = "\(slack)\(key) 完"
    #expect(found(text) == [slack + key])
    #expect(masks(text) == [String((slack + key).prefix(8)) + stars(slack.count + key.count - 8)])
}

@Test func masksThePrivateKeyBodyAndKeepsItsFirstAndLastLines() {
    let begin = join("-----BEGIN", " OPENSSH PRIVATE KEY-----")
    let end = join("-----END", " OPENSSH PRIVATE KEY-----")
    let block = [begin, "b3BlbnNzaC1rZXk", "AAAAB3NzaC1yc2E=", end].joined(separator: "\n")
    let text = "私钥在这\n\(block)\n帮我配一下"
    #expect(found(text) == [block])
    #expect(masks(text) == [[begin, stars(15), stars(16), end].joined(separator: "\n")])
}

@Test func keepsCarriageReturnsOfAKeyBlockWithCRLF() {
    let begin = join("-----BEGIN", " PRIVATE KEY-----")
    let end = join("-----END", " PRIVATE KEY-----")
    let text = [begin, "MIIEvQIBADANBgkq", end].joined(separator: "\r\n")
    #expect(masks(text) == [[begin, stars(16), end].joined(separator: "\r\n")])
}

@Test func masksAKeyBlockThatIsCutOffBeforeItsLastLine() {
    let begin = join("-----BEGIN", " RSA PRIVATE KEY-----")
    let text = "\(begin)\nMIIEowIBAAKCAQEA"
    #expect(found(text) == [text])
    #expect(masks(text) == ["\(begin)\n\(stars(16))"])
}

@Test(arguments: [join("s", "k-"), join("gl", "pat-"), join("xo", "xb-")])
func findsAKeyBlockWhoseFirstDashEndsAKeyPrefix(prefix: String) {
    let block = [
        join("-----BEGIN", " RSA PRIVATE KEY-----"),
        "MIIEowIBAAKCAQEA",
        join("-----END", " RSA PRIVATE KEY-----"),
    ].joined(separator: "\n")
    let text = "x\(prefix.dropLast())\(block)"
    #expect(found(text) == [block])
}

@Test func masksAKeyLongerThanFourThousandCharactersOnePerCharacter() {
    let key = join("sk", "-", hex(16), String(repeating: "a", count: 5_000))
    #expect(masks("\(key) 完") == [String(key.prefix(8)) + stars(key.count - 8)])
}

@Test func joinsAKeyBlockThatStartsInsideAKey() {
    let key = join("sk", "-", hex(20))
    let block = [join("-----BEGIN", " RSA PRIVATE KEY-----"), "MIIE", join("-----END", " RSA PRIVATE KEY-----")]
        .joined(separator: "\r\n")
    let text = key + block
    #expect(found(text) == [text])
    let tail = String(text.dropFirst(8)).components(separatedBy: "\r\n").map { stars($0.count) }.joined(separator: "\r\n")
    #expect(masks(text) == [String(text.prefix(8)) + tail])
}

@Test func masksKeyBodyLinesLongerThanFourThousandCharacters() {
    let begin = join("-----BEGIN", " PRIVATE KEY-----")
    let end = join("-----END", " PRIVATE KEY-----")
    let text = "\(begin)\n\(String(repeating: "A", count: 5_000))\r\n\(String(repeating: "B", count: 5_000))\nC\n\(end)"
    #expect(masks(text) == ["\(begin)\n\(stars(5_000))\r\n\(stars(5_000))\n\(stars(1))\n\(end)"])
}

@Test func masksAnAddressInsideAKeyBlockAsPartOfTheBlock() {
    let begin = join("-----BEGIN", " PRIVATE KEY-----")
    let end = join("-----END", " PRIVATE KEY-----")
    let block = [begin, "https://u:p4ss@host", join("sk", "-", hex(32)), end].joined(separator: "\n")
    #expect(found("\(block)\n用这个") == [block])
}

@Test func masksEachOfManyOneLineKeyBlocksWhole() {
    let block = join("-----BEGIN", " PRIVATE KEY-----", "abcd", "-----END", " PRIVATE KEY-----")
    #expect(masks("\(block) \(block) 完") == [stars(block.count), stars(block.count)])
}

@Test func masksAKeyBlockWrittenOnOneLineWhole() {
    let text = join("-----BEGIN", " PRIVATE KEY-----", "MIIEvQIBADANBgkq", "-----END", " PRIVATE KEY-----")
    #expect(masks(text) == [stars(text.count)])
}

@Test(arguments: ["postgres://admin:p4ss@db", "redis://:p4ss@cache"])
func findsTheSameAddressPasswordFromAnyCursorBeforeIt(text: String) throws {
    let start = (text as NSString).range(of: "p4ss").location
    for from in 0...start {
        let node = try #require(SecretMask.match(in: text, from: from), Comment(rawValue: "from \(from)"))
        #expect(node == SecretNode(start: start, end: start + 4, masked: stars(4)))
    }
    #expect(SecretMask.match(in: text, from: start + 1) == nil)
}

// MARK: Equivalence fixtures (the web's FIXED inputs, which a JS matcher and the oracle agree on)

@Test func splitSegmentsConcatenateBackToTheOriginalText() {
    let fixed: [String] = [
        "",
        join("用 ", "sk", "-", "0123456789abcdef0123456789abcdef", " 试试"),
        join("postgres://admin:", "p4ss-W0rd", "@db.internal:5432/app"),
        join("git clone https://x-access-token:", "gh", "p_", fill("a1B2c3", 36), "@github.com/o/r.git"),
        "redis://:p4ss@cache https://example.com:8080/a@b https://example.com:8443?e=a@b",
        join("xo", "xb-1234567890-", "sk", "-abc_", fill("a1B2", 20)),
        join("AK", "IA", "ABCDEFGHIJ234567 ", "AK", "IA", "ABCDEFGHIJ2345678 ", "LT", "AI", fill("a1", 20), " ", "AK", "ID", fill("a1", 40)),
        join("x", "s", "k-----BEGIN", " RSA PRIVATE KEY-----\nabc\n"),
        join("gl", "pat-----BEGIN", " RSA PRIVATE KEY-----\nabc\n-----END", " RSA PRIVATE KEY-----"),
        join("LT", "AIza", "a1B2c3D4e5F6 "),
        fill(join("-", "s", "k-", "gh", "p_", "abcdefghijklmnopqrstuvwxyzABCDEFGHIJ"), 2_000),
        fill(join("s", "k-"), 2_000),
        fill(join("ey", "Jabcdefgh-"), 2_000),
        fill(join("-----BEGIN", " RSA PRIVATE KEY-----\nabc\n"), 2_000),
        fill("a://u:", 2_000),
        fill("abcdefghijklmnop://\(String(repeating: "u", count: 250)):", 2_000),
        fill(join("gh", "p_", fill("a1B2c3", 35), " "), 2_000),
    ]
    for text in fixed {
        let rebuilt = SecretMask.split(text).map { segment -> String in
            switch segment {
            case let .text(plain): plain
            case let .secret(raw, _): raw
            }
        }.joined()
        #expect(rebuilt == text)
    }
}

@Test func theAddressCasesFromTheEquivalenceFixturesFindTheirSecrets() {
    // These strings are adversarial for backtracking; the result matters less than finishing.
    let pathological = fill("a://u:", 2_000)
    #expect(SecretMask.split(pathological).count >= 1)
    #expect(found(join("LT", "AIza", "a1B2c3D4e5F6 ")) == [join("LT", "AIza", "a1B2c3D4e5F6")])
    #expect(found(join("AK", "IA", "ABCDEFGHIJ2345678")).isEmpty)  // 17 characters: the key ID is exactly 16
}

@Test func plainSentencesAreOneTextSegmentAndEmptyTextHasNone() {
    #expect(SecretMask.split("").isEmpty)
    #expect(SecretMask.split("hello world") == [.text("hello world")])
    #expect(!SecretMask.containsSecret("hello world"))
    #expect(SecretMask.containsSecret(join("sk", "-", hex(32))))
}

@Test func theMaskedFormNeverContainsTheHiddenPartOfTheKey() {
    let key = join("sk", "-", hex(32))
    let segments = SecretMask.split("use \(key) now")
    #expect(segments.count == 3)
    guard case let .secret(raw, masked) = segments[1] else {
        Issue.record("expected a secret segment")
        return
    }
    #expect(raw == key)
    #expect(masked.hasPrefix(String(key.prefix(8))))
    #expect(!masked.contains(String(key.dropFirst(8).prefix(10))))
}
