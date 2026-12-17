// Export and "Open in" for one conversation: the response shapes of
// `GET /api/conversations/{id}/export?format=markdown|zip`,
// `GET /api/open-in/apps` and `POST /api/conversations/{id}/open-in`, the
// names of the host applications, and the confirmation wording.
//
// Ported from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
// fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
// `packages/session-query/session-log-export/src/client/` (copy and download)
// and `packages/client/ui-open-in-app/src/client/applications.ts`, via Uriel
// web port `apps/aionui/packages/desktop/src/renderer/components/chat/ConversationMoreMenu/`
// (`exportConversation.ts`, `openInApps.ts`, `useOpenInLauncher.ts`).
import Foundation

public struct MarkdownExport: Decodable, Sendable, Equatable {
    public let title: String?
    public let markdown: String
}

public enum ConversationExport {
    /// Messages for the Copy as Markdown outcomes (the web's `conversation.exportChat.*`).
    public static let copied = "Conversation copied as Markdown"
    public static let preparationFailed = "Could not read the conversation for copying. Try again."
    public static let zipFailed = "Could not export the conversation. Try again."

    /// The ZIP's name from `Content-Disposition: attachment; filename="..."`, reduced to a bare
    /// file name so a hostile header cannot write outside the temporary folder.
    public static func zipFileName(fromDisposition header: String?, fallback: String = "conversation.zip") -> String {
        guard let header,
              let start = header.range(of: "filename=\""),
              let end = header[start.upperBound...].firstIndex(of: "\"")
        else { return fallback }
        let name = header[start.upperBound ..< end].split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        return name.isEmpty || name == "." || name == ".." ? fallback : name
    }
}

public enum OpenInApps {
    /// Product names of the catalog's macOS applications (brand names are not translated).
    public static let names: [String: String] = [
        "finder": "Finder", "cursor": "Cursor", "vscode": "VS Code", "vscodeinsiders": "VS Code Insiders",
        "windsurf": "Windsurf", "zed": "Zed", "sublimetext": "Sublime Text", "xcode": "Xcode",
        "androidstudio": "Android Studio", "intellij": "IntelliJ IDEA", "pycharm": "PyCharm",
        "webstorm": "WebStorm", "phpstorm": "PhpStorm", "goland": "GoLand", "rider": "Rider",
        "rustrover": "RustRover", "fork": "Fork", "sourcetree": "Sourcetree", "github": "GitHub Desktop",
        "tower": "Tower", "gitkraken": "GitKraken", "smartgit": "SmartGit", "sublimemerge": "Sublime Merge",
        "ghostty": "Ghostty", "warp": "Warp", "iterm": "iTerm2", "kitty": "kitty", "terminal": "Terminal",
    ]

    public struct App: Sendable, Equatable, Identifiable, Hashable {
        public let id: String
        public let name: String
    }

    /// The host's installed application ids in its menu order, limited to ones this client can name.
    public static func nameable(_ ids: [String]) -> [App] {
        ids.compactMap { id in names[id].map { App(id: id, name: $0) } }
    }

    public static func name(of id: String) -> String { names[id] ?? id }

    /// The web's `openedOnHost`: a phone is always remote, so it says where the app opened.
    public static func openedMessage(app: String) -> String { "Opened in \(app) on the host Mac" }

    public static func failedMessage(app: String) -> String { "Could not open in \(app)" }

    public static let none = "No supported apps found on the host Mac"
}
