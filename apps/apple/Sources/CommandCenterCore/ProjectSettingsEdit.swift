import Foundation

/// The web's project-setting writers, as pure functions over the latest value
/// read from the host. Each mirrors a function in `GroupedHistory/hooks`:
/// re-read, merge, and write only when something changed, so another client's
/// edits survive. Every result is the full new value for one key, written with
/// `PUT /api/settings/client {key: value}`; nil means "no write needed".
public enum ProjectSettingsEdit {
    /// `setProjectPinned` (useProjectLayout.ts): a newly pinned project goes to
    /// the top of Pinned; unpinning removes it.
    public static func pinning(_ workspace: String, pinned: Bool, latest: JSONValue?) -> [String]? {
        let path = WorkspacePath.normalize(workspace)
        let current = WorkspaceSettings.readList(latest)
        let others = current.filter { $0 != path }
        let next = pinned ? [path] + others : others
        return next == current ? nil : next
    }

    /// `useProjectNames.confirmRename`: `{...latest, [workspace]: trimmed}`,
    /// keyed by the workspace exactly as the sidebar group holds it.
    public static func renaming(_ storedWorkspace: String, to name: String, latest: JSONValue?) -> [String: String]? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var names = readNames(latest)
        names[storedWorkspace] = trimmed
        return names
    }

    /// `saveVisibleOrder` (useProjectLayout.ts) for one list: the dragged order
    /// of the projects this client shows, merged into the full saved list.
    public static func reordering(visible: [String], latest: JSONValue?) -> [String]? {
        let current = WorkspaceSettings.readList(latest)
        let next = placeVisibleOrder(current, visible.map(WorkspacePath.normalize))
        return next == current ? nil : next
    }

    /// `placeNewProjects`: projects without a saved position go on top.
    public static func placingNew(_ workspaces: [String], latest: JSONValue?) -> [String]? {
        let current = WorkspaceSettings.readList(latest)
        let saved = Set(current)
        var added: [String] = []
        for path in workspaces.map(WorkspacePath.normalize) where !saved.contains(path) && !added.contains(path) {
            added.append(path)
        }
        return added.isEmpty ? nil : added + current
    }

    /// `unregisterProject`'s registry half (useProjectRegistry.ts): drop the
    /// folder from `workspace.projects`. Malformed rows are dropped, as the
    /// web's `readRegistry` does. Unpin it first with `pinning(_:pinned:false)`.
    public static func unregistering(_ workspace: String, latest: JSONValue?) -> [JSONValue]? {
        let path = WorkspacePath.normalize(workspace)
        let current = readRegistry(latest)
        let next = current.filter { entry in
            entry["workspace"]?.stringValue.map(WorkspacePath.normalize) != path
        }
        return next.count == current.count ? nil : next
    }

    /// `registerProject`: add a folder once, with the time it was added.
    public static func registering(_ workspace: String, addedAt: Int64, latest: JSONValue?) -> [JSONValue]? {
        let path = WorkspacePath.normalize(workspace)
        let current = readRegistry(latest)
        guard !current.contains(where: { $0["workspace"]?.stringValue.map(WorkspacePath.normalize) == path }) else {
            return nil
        }
        return current + [.object(["workspace": .string(path), "added_at": .number(Double(addedAt))])]
    }

    /// `placeVisibleOrder` (projectOrder.ts): saved entries this client does
    /// not show keep their slots; visible ones missing from the list are added
    /// on top first.
    public static func placeVisibleOrder(_ savedOrder: [String], _ visibleOrder: [String]) -> [String] {
        let saved = Set(savedOrder)
        let visible = Set(visibleOrder)
        let base = visibleOrder.filter { !saved.contains($0) } + savedOrder
        var queue = visibleOrder[...]
        return base.map { key in
            guard visible.contains(key) else { return key }
            return queue.popFirst() ?? key
        }
    }

    /// The pinned and unpinned lists after moving one project up or down in
    /// its list (a native stand-in for the web's drag), or nil at an end.
    public static func moving(_ key: String, by offset: Int, in visible: [String]) -> [String]? {
        guard let index = visible.firstIndex(of: key) else { return nil }
        let target = index + offset
        guard visible.indices.contains(target) else { return nil }
        var next = visible
        next.swapAt(index, target)
        return next
    }

    // MARK: Readers (malformed rows from older clients are ignored)

    static func readNames(_ value: JSONValue?) -> [String: String] {
        var names: [String: String] = [:]
        for (workspace, value) in value?.objectValue ?? [:] {
            if let name = value.stringValue, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                names[workspace] = name
            }
        }
        return names
    }

    static func readRegistry(_ value: JSONValue?) -> [JSONValue] {
        (value?.arrayValue ?? []).filter { entry in
            guard let workspace = entry["workspace"]?.stringValue else { return false }
            return !workspace.isEmpty
        }
    }
}

public extension JSONValue {
    /// A list of strings as a JSON array.
    static func strings(_ values: [String]) -> JSONValue { .array(values.map(JSONValue.string)) }

    /// A string map as a JSON object.
    static func strings(_ values: [String: String]) -> JSONValue { .object(values.mapValues(JSONValue.string)) }
}
