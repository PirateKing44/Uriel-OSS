import Foundation

/// The `[[AION_FILES]]` block the host appends to a user message that carried
/// attachments, split into display text and file paths. A port of the web's
/// `parseFileMarker` (`Messages/components/fileMarker.ts`): every non-empty
/// line after the last marker, up to the next `[[…]]` line, must look like a
/// local path, or the message is shown verbatim.
public enum MessageFileMarker {
    public static let marker = "[[AION_FILES]]"

    public struct Parsed: Equatable, Sendable {
        public let text: String
        public let files: [String]
    }

    public static func parse(_ content: String) -> Parsed {
        let verbatim = Parsed(text: content, files: [])
        guard content.contains(marker) else { return verbatim }
        let lines = content.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        guard let markerIndex = lines.lastIndex(where: { trimmed($0) == marker }) else { return verbatim }

        var blockEnd = lines.count
        for index in (markerIndex + 1) ..< lines.count where trimmed(lines[index]).hasPrefix("[[") {
            blockEnd = index
            break
        }
        let files = lines[(markerIndex + 1) ..< blockEnd].map(trimmed).filter { !$0.isEmpty }
        guard !files.isEmpty, files.allSatisfy(isLocalPath) else { return verbatim }

        let before = lines[..<markerIndex]
        let after = lines[blockEnd...]
        let text = after.isEmpty
            ? before.joined(separator: "\n").replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            : (Array(before) + Array(after)).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return Parsed(text: text, files: files)
    }

    /// Whether a path names an image the app can show as a thumbnail.
    public static func isImage(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tiff", "tif"].contains(ext)
    }

    public static func isAbsolute(_ path: String) -> Bool { path.hasPrefix("/") }

    private static func trimmed(_ line: String) -> String {
        line.trimmingCharacters(in: .whitespaces)
    }

    private static func isLocalPath(_ path: String) -> Bool {
        if path.range(of: "^[a-z][a-z0-9+.-]*://", options: [.regularExpression, .caseInsensitive]) != nil { return false }
        if path.range(of: "^(#{1,6}\\s|[-*+]\\s|\\d+[.)]\\s|>\\s?|```|~~~|\\|)", options: .regularExpression) != nil { return false }
        if path.hasPrefix("/") || path.hasPrefix("\\\\") || path.range(of: "^[A-Za-z]:[\\\\/]", options: .regularExpression) != nil {
            return true
        }
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        return normalized.hasPrefix("./") || normalized.hasPrefix("../") || normalized.contains("/")
            || normalized.range(of: "(?:^|/)[^/]+\\.[^./\\s][^/]*$", options: .regularExpression) != nil
    }
}
