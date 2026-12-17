import CommandCenterCore
import QuickLook
import SwiftUI

struct RemotePreviewFile: Identifiable {
    let id = UUID()
    let name: String
    let reference: ChatFileReference
}

struct ProjectFilesView: View {
    let client: CommandCenterAPIClient?
    let projectID: String
    let onAttach: (String, ChatFileReference) -> Void

    @State private var project: ProjectDetail?
    @State private var errorMessage: String?
    @State private var loading = false
    @State private var browsingDrive = false
    @State private var revision = 0
    @State private var folders: [ProjectFolderLocation] = []

    var body: some View {
        // This view lives in an edge drawer inside the workspace NavigationStack.
        // A nested stack can reset its parent's bound path when it is presented.
        // Keep folder navigation local to the drawer instead.
        VStack(spacing: 0) {
            HStack {
                if !folders.isEmpty {
                    Button("Back", systemImage: "chevron.left") { _ = folders.popLast() }
                        .accessibilityIdentifier("files.back")
                }
                Text(folders.last?.name ?? "Project files")
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityIdentifier("files.currentFolder")
                Spacer()
            }
            .padding()
            List {
                Button("Browse remote drive", systemImage: "externaldrive") { browsingDrive = true }
                    .accessibilityIdentifier("files.browseRemote")
                if loading { ProgressView("Loading folders…") }
                if let errorMessage {
                    FileLoadError(message: errorMessage) { Task { await load() } }
                }
                if let folder = folders.last {
                    ProjectDirectoryRows(
                        client: client, entry: folder.entry, path: folder.path, onAttach: onAttach,
                        onOpenDirectory: { open($0, in: folder.entry) }
                    )
                    .id("\(folder.entry.id):\(folder.path):\(revision)")
                } else if let project {
                    if project.explorer.entries.isEmpty {
                        Text("No folders yet. Browse the remote drive to add one.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(project.explorer.entries) { entry in
                        Section {
                            if entry.runtimeStatus == "available" {
                                ProjectDirectoryRows(
                                    client: client, entry: entry, path: "", onAttach: onAttach,
                                    onOpenDirectory: { open($0, in: entry) }
                                )
                                .id("\(entry.id):\(revision)")
                            } else {
                                Label("Folder unavailable. Check the drive connection on the host Mac.", systemImage: "externaldrive.badge.xmark")
                                    .foregroundStyle(.secondary)
                            }
                        } header: {
                            Text(entry.title)
                        } footer: {
                            Text(entry.displayPath).textSelection(.enabled)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .refreshable { await load() }
            .task(id: projectID) { await load() }
            .sheet(isPresented: $browsingDrive) {
                RemoteDriveBrowser(
                    client: client, projectID: projectID,
                    initialPath: project?.explorer.entries.first?.displayPath ?? "/Volumes",
                    onAttach: onAttach,
                    onFolderAdded: { Task { await load() } }
                )
            }
        }
    }

    private func open(_ node: ProjectFileNode, in entry: ProjectExplorerEntry) {
        folders.append(ProjectFolderLocation(entry: entry, path: node.relativePath, name: node.name))
    }

    private func load() async {
        guard let client else { errorMessage = "Connect to your host to browse files."; return }
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            project = try await client.project(projectID: projectID)
            revision += 1
        } catch { errorMessage = error.localizedDescription }
    }
}

private struct ProjectFolderLocation {
    let entry: ProjectExplorerEntry
    let path: String
    let name: String
}

/// Each visited folder issues its own request; prefetched children are not a complete tree.
private struct ProjectDirectoryRows: View {
    let client: CommandCenterAPIClient?
    let entry: ProjectExplorerEntry
    let path: String
    let onAttach: (String, ChatFileReference) -> Void
    let onOpenDirectory: (ProjectFileNode) -> Void

    @State private var nodes: [ProjectFileNode] = []
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var search = ""
    @State private var selectedFile: RemotePreviewFile?

    private var visibleNodes: [ProjectFileNode] {
        nodes.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        Group {
            HStack {
                TextField("Filter this folder", text: $search)
                    .commandCenterNoAutocapitalization().autocorrectionDisabled()
                Button("Refresh folder", systemImage: "arrow.clockwise") { Task { await load() } }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(loading)
            }
            .task(id: path) { await load() }
            .sheet(item: $selectedFile) { file in
                RemoteFilePreview(client: client, file: file, onAttach: onAttach)
            }
            if loading { ProgressView("Loading files…") }
            if let errorMessage {
                FileLoadError(message: errorMessage) { Task { await load() } }
            }
            if !loading, errorMessage == nil, visibleNodes.isEmpty {
                Text(search.isEmpty ? "This folder is empty." : "No matching files in this folder.")
                    .foregroundStyle(.secondary)
            }
            ForEach(visibleNodes) { node in
                if node.isDirectory {
                    Button {
                        onOpenDirectory(node)
                    } label: {
                        Label(node.name, systemImage: "folder.fill")
                    }
                } else {
                    Button {
                        selectedFile = .init(name: node.name, reference: .project(peID: entry.entryID, relativePath: node.relativePath))
                    } label: {
                        Label(node.name, systemImage: "doc")
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func load() async {
        guard let client else { loading = false; errorMessage = "Connect to your host to browse files."; return }
        loading = true
        errorMessage = nil
        defer { loading = false }
        do { nodes = try await client.projectDirectory(peID: entry.entryID, relativePath: path) }
        catch { errorMessage = error.localizedDescription }
    }
}

struct RemoteDriveBrowser: View {
    let client: CommandCenterAPIClient?
    let projectID: String?
    var initialPath = "/Volumes"
    let onAttach: (String, ChatFileReference) -> Void
    var onFolderAdded: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var currentPath = ""
    @State private var pathDraft = ""
    @State private var search = ""
    @State private var entries: [RemoteFileNode] = []
    @State private var loading = false
    @State private var addingFolder = false
    @State private var errorMessage: String?
    @State private var selectedFile: RemotePreviewFile?
    @State private var requestedPath: String?
    @State private var retryID = UUID()

    private var visibleEntries: [RemoteFileNode] {
        entries.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("Folder path on host Mac", text: $pathDraft)
                            .commandCenterNoAutocapitalization().autocorrectionDisabled()
                            .onSubmit { navigate(pathDraft) }
                        Button("Go") { navigate(pathDraft) }.disabled(addingFolder)
                    }
                    HStack {
                        Button("Drives", systemImage: "externaldrive") { navigate("/Volumes") }
                        Spacer()
                        Button("Up", systemImage: "arrow.up") {
                            navigate(URL(fileURLWithPath: currentPath).deletingLastPathComponent().path)
                        }
                        .disabled(currentPath.isEmpty || currentPath == "/")
                    }
                    .buttonStyle(.borderless)
                    .disabled(addingFolder)
                    TextField("Filter this folder", text: $search)
                        .commandCenterNoAutocapitalization().autocorrectionDisabled()
                } footer: {
                    Text("Files are on your host Mac and its mounted drives.")
                }
                if loading { ProgressView("Loading remote files…") }
                if let errorMessage {
                    FileLoadError(message: errorMessage) { retryID = UUID() }
                }
                if !loading, errorMessage == nil, visibleEntries.isEmpty {
                    Text(search.isEmpty ? "This folder is empty." : "No matching files in this folder.")
                        .foregroundStyle(.secondary)
                }
                ForEach(visibleEntries) { entry in
                    Button {
                        if entry.isDirectory { navigate(entry.fullPath) }
                        else { selectedFile = .init(name: entry.name, reference: .local(path: entry.fullPath)) }
                    } label: {
                        HStack {
                            Label(entry.name, systemImage: entry.isDirectory ? "folder.fill" : "doc")
                            Spacer()
                            Image(systemName: entry.isDirectory ? "chevron.right" : "eye")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(addingFolder || loading)
                }
                if projectID != nil {
                    Section {
                        Button {
                            addingFolder = true
                            Task { await attachFolder() }
                        } label: {
                            Label(addingFolder ? "Adding folder…" : "Add this folder to project", systemImage: "folder.badge.plus")
                        }
                        .disabled(loading || addingFolder || errorMessage != nil || currentPath.isEmpty)
                    } footer: {
                        Text(currentPath).textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("Remote drive")
            .commandCenterInlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task(id: "\(requestedPath ?? initialPath):\(retryID)") { await load(requestedPath ?? initialPath) }
            .refreshable { retryID = UUID() }
            .sheet(item: $selectedFile) { file in
                RemoteFilePreview(client: client, file: file, onAttach: onAttach)
            }
        }
    }

    private func navigate(_ path: String) {
        guard !addingFolder else { return }
        requestedPath = path
        search = ""
        retryID = UUID()
    }

    private func load(_ path: String) async {
        loading = false
        entries = []
        pathDraft = path
        guard let client else { errorMessage = "Connect to your host to browse files."; return }
        guard path.hasPrefix("/") else { errorMessage = "Enter an absolute folder path, starting with /."; return }
        loading = true
        errorMessage = nil
        do {
            let result = try await client.remoteDirectory(path: path)
            try Task.checkCancellation()
            entries = result
            currentPath = path
            loading = false
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
            loading = false
        }
    }

    private func attachFolder() async {
        defer { addingFolder = false }
        guard let client, let projectID else { return }
        do {
            _ = try await client.attachProjectFolder(projectID: projectID, path: currentPath)
            onFolderAdded()
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

private struct RemoteFilePreview: View {
    let client: CommandCenterAPIClient?
    let file: RemotePreviewFile
    let onAttach: (String, ChatFileReference) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var localURL: URL?
    @State private var previewURL: URL?
    @State private var previewCopy = TemporaryPreviewCopy()
    @State private var errorMessage: String?
    @State private var loading = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(file.name, systemImage: "doc")
                    Button("Add to message", systemImage: "paperclip") {
                        onAttach(file.name, file.reference)
                        dismiss()
                    }
                }
                if loading { ProgressView("Downloading preview from host Mac…") }
                if let errorMessage {
                    FileLoadError(message: errorMessage) { Task { await load() } }
                }
                if let localURL {
                    Button("Open preview", systemImage: "eye") { previewURL = localURL }
                    ShareLink(item: localURL, label: { Label("Save or share a copy", systemImage: "square.and.arrow.up") })
                }
            }
            .navigationTitle(file.name)
            .commandCenterInlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .quickLookPreview($previewURL)
            .task { await load() }
        }
    }

    private func load() async {
        guard let client else { errorMessage = "Connect to your host to preview files."; return }
        guard localURL == nil, !loading else { return }
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let url = try await client.downloadFile(file: file.reference, name: file.name)
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                return
            }
            previewCopy.url = url
            localURL = url
        } catch { if !Task.isCancelled { errorMessage = error.localizedDescription } }
    }
}

/// Keep the copy alive while Quick Look or a share sheet covers the preview.
private final class TemporaryPreviewCopy {
    var url: URL?

    deinit {
        if let url { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }
}

private struct FileLoadError: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
            Button("Retry", action: retry)
        }
    }
}
