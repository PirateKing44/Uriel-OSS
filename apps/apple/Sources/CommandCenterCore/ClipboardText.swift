// What the text that rides along with a pasted file is.
import Foundation

public enum ClipboardText {
    /// The words that ride along with pasted files and should go into the box: nil when the
    /// clipboard has none, or only a bare web address (a copied web image brings its source
    /// address). A caption, a sentence, or an address inside a sentence stays.
    public static func accompanying(_ text: String?) -> String? {
        guard let text, !text.isEmpty, !isOnlyURL(text) else { return nil }
        return text
    }

    /// True when the text is nothing but one web address (http or https), with
    /// only whitespace around it. Copying an image in Safari puts the image and
    /// its source address on the clipboard together; the address is not
    /// something the person typed, so it is not pasted beside the attached
    /// image. A caption, a sentence, or an address inside a sentence is not
    /// "only a URL".
    public static func isOnlyURL(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return false }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty
        else { return false }
        return true
    }
}
