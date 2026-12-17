// Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
// fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
//   packages/client/ui-secret-mask/src/client/{credential-formats,credential-masks,secret-rule}.ts
//   packages/client/ui-secret-mask/tests/regex-oracle.client.ts
// via Uriel web port
//   apps/aionui/packages/desktop/src/renderer/components/chat/SecretMask/
//   apps/aionui/tests/unit/chat/secretMask/regexOracle.ts
//
// This ports the regular-expression matcher the web keeps as its equivalence oracle, not the
// prefix-pruned scanner: both produce the same nodes, and the oracle is the readable one.
// Offsets are UTF-16 code units, as in the web, so a Swift `NSRange` lines up with a JS index.
import Foundation

/// One recognized credential: a nonempty half-open UTF-16 range of the original text.
public struct SecretNode: Sendable, Equatable {
    public let start: Int
    public let end: Int
    /// Display form of the original range; line breaks stay in place.
    public let masked: String
}

/// A run of the original text, either plain or one credential with its masked form.
public enum SecretSegment: Sendable, Equatable {
    case text(String)
    case secret(raw: String, masked: String)
}

public enum SecretMask {
    /// Character that replaces each hidden credential character.
    public static let mask: Character = "*"
    /// Leading characters of a prefixed key left readable: the provider prefix and little else.
    public static let visiblePrefix = 8

    private enum MaskKind { case keyBlock, address, prefixed }

    private struct Format {
        /// nil for the address-password format, which is a hand scan (see `findAddressPassword`).
        let regex: NSRegularExpression?
        let kind: MaskKind
        /// A text with none of these cannot match, so the (costly) regular expression is skipped.
        let needles: [String]
    }

    // JS `\b` is an ASCII word boundary; ICU's is Unicode-aware (a CJK letter before `sk-` would
    // suppress it). These lookarounds keep the JS meaning.
    private static let wordBefore = #"(?<![A-Za-z0-9_])"#
    private static let wordAfter = #"(?![A-Za-z0-9_])"#

    /// Same-start matches resolve in this order, so a token used as an address password is masked
    /// completely.
    private static let formats: [Format] = {
        let b = wordBefore
        let a = wordAfter
        let prefixed = [
            // Model services: `sk-` keys carry at least one digit, which hyphenated identifiers rarely do.
            b + #"sk-(?=[A-Za-z0-9_-]{0,255}\d)[A-Za-z0-9_-]{20,}"#,
            b + #"AIza[A-Za-z0-9_-]{35}"#,
            // Code hosting and package registries.
            b + #"gh[pousr]_[A-Za-z0-9]{36,}"#,
            b + #"github_pat_[A-Za-z0-9_]{22,}"#,
            b + #"glpat-[A-Za-z0-9_-]{20,}"#,
            b + #"npm_[A-Za-z0-9]{36,}"#,
            b + #"hf_[A-Za-z0-9]{30,}"#,
            // Cloud access key IDs.
            b + #"(?:AKIA|ASIA)[A-Z0-9]{16}"# + a,
            b + #"LTAI[A-Za-z0-9]{12,20}"# + a,
            b + #"AKID[A-Za-z0-9]{28,36}"# + a,
            // Collaboration and payment services.
            b + #"xox[abprs]-[A-Za-z0-9-]{10,}"#,
            b + #"(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{16,}"#,
            b + #"whsec_[A-Za-z0-9]{24,}"#,
            // JSON Web Tokens.
            b + #"eyJ[A-Za-z0-9_-]{8,2048}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}"#,
        ]
        let blockEnd = #"(?:-----END [A-Z0-9 ]{0,40}PRIVATE KEY-----|\z)"#
        let keyBlock = #"-----BEGIN [A-Z0-9 ]{0,40}PRIVATE KEY-----[\s\S]*?"# + blockEnd
        // The address password is found by `findAddressPassword`: the web's pattern is a bounded
        // lookbehind that ICU evaluates at every position, which is quadratic on long texts.
        var result = [Format]()
        if let regex = try? NSRegularExpression(pattern: keyBlock) {
            result.append(Format(regex: regex, kind: .keyBlock, needles: ["-----BEGIN "]))
        }
        result.append(Format(regex: nil, kind: .address, needles: ["://"]))
        let needles: [[String]] = [
            ["sk-"], ["AIza"], ["gh"], ["github_pat_"], ["glpat-"], ["npm_"], ["hf_"],
            ["AKIA", "ASIA"], ["LTAI"], ["AKID"], ["xox"], ["sk_", "rk_"], ["whsec_"], ["eyJ"],
        ]
        for (pattern, needle) in zip(prefixed, needles) {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                result.append(Format(regex: regex, kind: .prefixed, needles: needle))
            }
        }
        return result
    }()

    /// Literals every format starts with or contains; a text with none has no credential.
    private static let anchors = [
        "sk-", "AIza", "gh", "github_pat_", "glpat-", "npm_", "hf_", "AKIA", "ASIA", "LTAI", "AKID",
        "xox", "sk_", "rk_", "whsec_", "eyJ", "-----BEGIN ", "://",
    ]

    private struct Hit {
        var start: Int
        var end: Int
    }

    private static func find(_ format: Format, in text: NSString, string: String, from: Int) -> Hit? {
        guard from <= text.length, format.needles.contains(where: { string.contains($0) }) else { return nil }
        guard let regex = format.regex else { return findAddressPassword(in: text, from: from) }
        let range = NSRange(location: from, length: text.length - from)
        guard let match = regex.firstMatch(
            in: string,
            options: [.withTransparentBounds, .withoutAnchoringBounds],
            range: range
        ) else { return nil }
        return Hit(start: match.range.location, end: match.range.location + match.range.length)
    }

    private static func isWordUnit(_ unit: unichar) -> Bool {
        (unit >= 48 && unit <= 57) || (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122) || unit == 95
    }

    private static func isSpaceUnit(_ unit: unichar) -> Bool {
        (unit >= 9 && unit <= 13) || unit == 32 || unit == 0xA0 || unit == 0x1680 || (unit >= 0x2000 && unit <= 0x200A)
            || unit == 0x2028 || unit == 0x2029 || unit == 0x202F || unit == 0x205F || unit == 0x3000 || unit == 0xFEFF
    }

    /// `(?<=\b[a-z][a-z0-9+.-]{1,15}://[^\s/:@?#]{0,256}:)[^\s/@?#]+(?=@)`: the password of an
    /// address that carries credentials, the nearest one starting at or after `from`. Neither the
    /// user name nor the password crosses `?` or `#`, where the authority ends; the user name may be
    /// empty. Offsets are UTF-16, as in the web.
    private static func findAddressPassword(in text: NSString, from: Int) -> Hit? {
        let length = text.length
        var search = NSRange(location: max(0, from - 258), length: length - max(0, from - 258))
        while search.length >= 3 {
            let marker = text.range(of: "://", options: .literal, range: search)
            if marker.location == NSNotFound { return nil }
            search = NSRange(location: marker.location + 1, length: length - marker.location - 1)

            // A scheme of 2 to 16 characters ends right before the marker: `\b[a-z][a-z0-9+.-]{1,15}`.
            var hasScheme = false
            var index = marker.location - 1
            while index >= 0, index >= marker.location - 16 {
                let unit = text.character(at: index)
                let lower = unit >= 97 && unit <= 122
                let allowed = lower || (unit >= 48 && unit <= 57) || unit == 43 || unit == 46 || unit == 45
                if !allowed { break }
                if lower, marker.location - index >= 2, index == 0 || !isWordUnit(text.character(at: index - 1)) {
                    hasScheme = true
                    break
                }
                index -= 1
            }
            guard hasScheme else { continue }

            // User name: up to 256 characters outside `\s/:@?#`, then the `:` before the password.
            let userStart = marker.location + 3
            var cursor = userStart
            while cursor < length, cursor - userStart <= 256 {
                let unit = text.character(at: cursor)
                if isSpaceUnit(unit) || unit == 47 || unit == 58 || unit == 64 || unit == 63 || unit == 35 { break }
                cursor += 1
            }
            guard cursor < length, cursor - userStart <= 256, text.character(at: cursor) == 58 else { continue }

            // Password: a nonempty run outside `\s/@?#` that is followed by `@`.
            let passwordStart = cursor + 1
            cursor = passwordStart
            while cursor < length {
                let unit = text.character(at: cursor)
                if isSpaceUnit(unit) || unit == 47 || unit == 64 || unit == 63 || unit == 35 { break }
                cursor += 1
            }
            guard cursor > passwordStart, cursor < length, text.character(at: cursor) == 64 else { continue }
            if passwordStart >= from { return Hit(start: passwordStart, end: cursor) }
        }
        return nil
    }

    /// The nearest credential at or after `from`. Overlapping matches of any format join the
    /// earliest one and take its mask, so no credential is drawn half masked.
    public static func match(in string: String, from: Int = 0) -> SecretNode? {
        guard anchors.contains(where: { string.contains($0) }) else { return nil }
        let text = string as NSString
        var scans: [(format: Format, hit: Hit?)] = formats.map { ($0, find($0, in: text, string: string, from: from)) }

        var first: (format: Format, hit: Hit)?
        for scan in scans {
            // The strict comparison keeps the earlier format at an equal start.
            if let hit = scan.hit, first == nil || hit.start < first!.hit.start {
                first = (scan.format, hit)
            }
        }
        guard let first else { return nil }
        let start = first.hit.start
        var end = first.hit.end
        var grown = true
        while grown {
            grown = false
            for index in scans.indices {
                while let hit = scans[index].hit, hit.start < end {
                    if hit.end > end {
                        end = hit.end
                        grown = true
                    }
                    // Overlapping matches of one format join as well, so a key that starts inside
                    // another is masked whole.
                    scans[index].hit = find(scans[index].format, in: text, string: string, from: hit.start + 1)
                }
            }
        }
        let slice = text.substring(with: NSRange(location: start, length: end - start))
        return SecretNode(start: start, end: end, masked: masked(slice, kind: first.format.kind))
    }

    /// Replaces every character except line breaks, one mark per code point.
    private static func maskRun(_ value: String) -> String {
        String(value.unicodeScalars.map { $0 == "\n" || $0 == "\r" ? Character($0) : mask })
    }

    private static func maskAfterPrefix(_ value: String) -> String {
        let scalars = Array(value.unicodeScalars)
        let head = String(String.UnicodeScalarView(scalars.prefix(visiblePrefix)))
        return head + maskRun(String(String.UnicodeScalarView(scalars.dropFirst(visiblePrefix))))
    }

    /// Keeps the BEGIN line, the END line when present, and every line break. A block written on
    /// one line has no line to keep and is masked whole.
    private static func maskKeyBlock(_ value: String) -> String {
        let text = value as NSString
        let newline = text.range(of: "\n")
        let bodyStart = newline.location == NSNotFound ? 0 : newline.location + 1
        let endMarker = text.range(of: "\n-----END", options: .backwards)
        let bodyEnd = endMarker.location == NSNotFound || endMarker.location < bodyStart
            ? text.length : endMarker.location
        return text.substring(to: bodyStart)
            + maskRun(text.substring(with: NSRange(location: bodyStart, length: bodyEnd - bodyStart)))
            + text.substring(from: bodyEnd)
    }

    private static func masked(_ value: String, kind: MaskKind) -> String {
        switch kind {
        case .address: maskRun(value)
        case .prefixed: maskAfterPrefix(value)
        case .keyBlock: maskKeyBlock(value)
        }
    }

    /// Splits `text` into plain runs and credentials, querying forward once per credential. The
    /// segments concatenate back to `text` when each secret contributes its `raw`.
    public static func split(_ string: String) -> [SecretSegment] {
        let text = string as NSString
        var segments: [SecretSegment] = []
        var cursor = 0
        while cursor < text.length {
            guard let node = match(in: string, from: cursor) else { break }
            if node.start > cursor {
                segments.append(.text(text.substring(with: NSRange(location: cursor, length: node.start - cursor))))
            }
            segments.append(.secret(
                raw: text.substring(with: NSRange(location: node.start, length: node.end - node.start)),
                masked: node.masked
            ))
            cursor = node.end
        }
        if cursor < text.length {
            segments.append(.text(text.substring(from: cursor)))
        }
        return segments
    }

    private final class SegmentBox: @unchecked Sendable {
        let segments: [SecretSegment]
        init(_ segments: [SecretSegment]) { self.segments = segments }
    }

    nonisolated(unsafe) private static let cache: NSCache<NSString, SegmentBox> = {
        let cache = NSCache<NSString, SegmentBox>()
        cache.countLimit = 256
        return cache
    }()

    /// `split` memoized per text, so a re-rendered transcript scans each message once.
    public static func cachedSplit(_ string: String) -> [SecretSegment] {
        let key = string as NSString
        if let hit = cache.object(forKey: key) { return hit.segments }
        let segments = split(string)
        cache.setObject(SegmentBox(segments), forKey: key)
        return segments
    }

    /// Whether the text holds at least one credential.
    public static func containsSecret(_ string: String) -> Bool {
        cachedSplit(string).contains { if case .secret = $0 { true } else { false } }
    }
}
