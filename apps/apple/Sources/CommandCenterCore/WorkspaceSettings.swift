import Foundation

/// The project list the web keeps on the host as client settings
/// (`GET /api/settings/client?keys=…`). Mirrors the web's readers in
/// `GroupedHistory/hooks/useProjectRegistry.ts`, `useProjectLayout.ts` and
/// `useProjectNames.ts`: malformed rows from older clients are ignored and
/// paths are normalized the same way.
public struct WorkspaceSettings: Sendable, Equatable {
    public struct RegisteredProject: Sendable, Equatable {
        public let workspace: String
        /// Milliseconds since 1970, as the web writes `Date.now()`.
        public let addedAt: Int64

        public init(workspace: String, addedAt: Int64) {
            self.workspace = workspace
            self.addedAt = addedAt
        }
    }

    public static let projectsKey = "workspace.projects"
    public static let projectNamesKey = "workspace.projectNames"
    public static let pinnedProjectsKey = "workspace.pinnedProjects"
    public static let projectOrderKey = "workspace.projectOrder"
    public static let keys = [projectsKey, projectNamesKey, pinnedProjectsKey, projectOrderKey]

    public var projects: [RegisteredProject]
    /// Display labels keyed by the workspace path exactly as the web stored it.
    public var projectNames: [String: String]
    /// Normalized workspace paths, top of Pinned first.
    public var pinnedProjects: [String]
    /// Normalized workspace paths in the saved sidebar order.
    public var projectOrder: [String]

    public init(
        projects: [RegisteredProject] = [],
        projectNames: [String: String] = [:],
        pinnedProjects: [String] = [],
        projectOrder: [String] = []
    ) {
        self.projects = projects
        self.projectNames = projectNames
        self.pinnedProjects = pinnedProjects
        self.projectOrder = projectOrder
    }

    public static let empty = WorkspaceSettings()

    /// Read the raw `{key: value}` map the host returns.
    public init(values: [String: JSONValue]) {
        projects = (values[Self.projectsKey]?.arrayValue ?? []).compactMap { entry in
            guard let workspace = entry["workspace"]?.stringValue, !workspace.isEmpty else { return nil }
            let addedAt = entry["added_at"]?.numberValue.map { Int64($0) } ?? 0
            return RegisteredProject(workspace: workspace, addedAt: addedAt)
        }
        var names: [String: String] = [:]
        for (workspace, value) in values[Self.projectNamesKey]?.objectValue ?? [:] {
            if let name = value.stringValue, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                names[workspace] = name
            }
        }
        projectNames = names
        pinnedProjects = Self.readList(values[Self.pinnedProjectsKey])
        projectOrder = Self.readList(values[Self.projectOrderKey])
    }

    /// The web's label for a project, falling back to the given default.
    /// Names are looked up by the stored path first, then by its normalized form.
    public func displayName(for workspace: String, fallback: String) -> String {
        if let name = projectNames[workspace] { return name }
        let key = WorkspacePath.normalize(workspace)
        if let name = projectNames[key] { return name }
        if let match = projectNames.first(where: { WorkspacePath.normalize($0.key) == key }) { return match.value }
        return fallback
    }

    static func readList(_ value: JSONValue?) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for entry in value?.arrayValue ?? [] {
            guard let path = entry.stringValue, !path.isEmpty else { continue }
            let key = WorkspacePath.normalize(path)
            if seen.insert(key).inserted { out.append(key) }
        }
        return out
    }
}

public enum WorkspacePath {
    /// The web's `normalizeWorkspacePath`: trailing separators removed. A
    /// `file://` URI (the server's project scope) becomes its plain path.
    public static func normalize(_ value: String) -> String {
        var path = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.lowercased().hasPrefix("file://"), let url = URL(string: path), url.isFileURL {
            path = url.path
        }
        while path.count > 1, path.hasSuffix("/") || path.hasSuffix("\\") {
            path.removeLast()
        }
        return path
    }

    /// The last path component, as the web shows a project without a saved label.
    public static func lastComponent(_ value: String) -> String {
        let path = normalize(value)
        let parts = path.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        return parts.last.map(String.init) ?? path
    }
}
