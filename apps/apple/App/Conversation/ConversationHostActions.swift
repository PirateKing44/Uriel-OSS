// The chat menu's host actions: Copy as Markdown, Export ZIP (download, then the
// share sheet) and "Open in" an application on the host Mac. Wording and
// response handling live in CommandCenterCore (`ConversationExport`, `OpenInApps`).
//
// Mirrors the web's `renderer/components/chat/ConversationMoreMenu/` (ported from
// DeepSeek Harness, MIT, commit fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159) via
// Uriel web port `apps/aionui/packages/desktop/src/renderer/components/chat/ConversationMoreMenu/`.
import CommandCenterCore
import SwiftUI
import UIKit

struct ExportedFile: Identifiable {
    let id = UUID()
    let url: URL
}

@MainActor
@Observable
final class ConversationHostActions {
    let conversationID: String
    private(set) var apps: [OpenInApps.App] = []
    private(set) var icons: [String: UIImage] = [:]
    private(set) var isCopying = false
    private(set) var isExporting = false
    var exported: ExportedFile?
    private var loadedApps = false

    init(conversationID: String) {
        self.conversationID = conversationID
    }

    /// The host's installed apps and their icons, once. A failure leaves the list empty.
    func loadApps(_ client: CommandCenterAPIClient?) async {
        guard let client, !loadedApps else { return }
        loadedApps = true
        guard let list = try? await client.openInApps() else {
            loadedApps = false
            return
        }
        apps = list
        await withTaskGroup(of: (String, UIImage?).self) { group in
            for app in list {
                group.addTask {
                    guard let data = try? await client.openInAppIcon(appID: app.id) else { return (app.id, nil) }
                    return (app.id, Self.menuIcon(from: data))
                }
            }
            for await (id, image) in group {
                if let image { icons[id] = image }
            }
        }
    }

    /// Menus draw images at their natural size and tint them, so hand over a 22pt original.
    nonisolated private static func menuIcon(from data: Data) -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        let size = CGSize(width: 22, height: 22)
        return UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            .withRenderingMode(.alwaysOriginal)
    }

    func copyMarkdown(_ client: CommandCenterAPIClient?) async {
        guard let client, !isCopying else { return }
        isCopying = true
        defer { isCopying = false }
        do {
            let markdown = try await client.exportMarkdown(conversationID: conversationID)
            UIPasteboard.general.string = markdown
            Haptics.success()
            ToastCenter.shared.show(ConversationExport.copied, systemImage: "doc.on.doc")
        } catch {
            Haptics.warn()
            ToastCenter.shared.show(ConversationExport.preparationFailed, systemImage: "exclamationmark.triangle")
        }
    }

    func exportZip(_ client: CommandCenterAPIClient?) async {
        guard let client, !isExporting else { return }
        isExporting = true
        ToastCenter.shared.show("Preparing ZIP…", systemImage: "archivebox")
        defer { isExporting = false }
        do {
            exported = ExportedFile(url: try await client.exportZip(conversationID: conversationID))
            ToastCenter.shared.dismiss()
        } catch {
            Haptics.warn()
            ToastCenter.shared.show(ConversationExport.zipFailed, systemImage: "exclamationmark.triangle")
        }
    }

    func open(_ app: OpenInApps.App, client: CommandCenterAPIClient?) async {
        guard let client else { return }
        do {
            try await client.openInApp(conversationID: conversationID, appID: app.id)
            Haptics.success()
            ToastCenter.shared.show(OpenInApps.openedMessage(app: app.name), systemImage: "checkmark.circle")
        } catch {
            Haptics.warn()
            ToastCenter.shared.show("\(OpenInApps.failedMessage(app: app.name)): \(error.localizedDescription)", systemImage: "exclamationmark.triangle")
        }
    }

    /// Removes the exported file's private folder once the share sheet is gone.
    func discard(_ file: ExportedFile) {
        try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
        if exported?.id == file.id { exported = nil }
    }
}

/// The system share sheet for one file.
struct ActivityView: UIViewControllerRepresentable {
    let url: URL
    let onFinish: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in onFinish() }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// The menu entries, so `ConversationView` only adds one line to its menu.
struct ConversationHostMenuItems: View {
    @Environment(AppModel.self) private var app
    let actions: ConversationHostActions

    var body: some View {
        Section {
            Button {
                Haptics.tap()
                Task { await actions.copyMarkdown(app.client) }
            } label: {
                Label("Copy as Markdown", systemImage: "doc.on.clipboard")
            }
            Button {
                Haptics.tap()
                Task { await actions.exportZip(app.client) }
            } label: {
                Label("Export ZIP", systemImage: "square.and.arrow.up")
            }
            Menu {
                if actions.apps.isEmpty {
                    Text(OpenInApps.none)
                }
                ForEach(actions.apps) { item in
                    Button {
                        Haptics.tap()
                Task { await actions.open(item, client: app.client) }
                    } label: {
                        if let icon = actions.icons[item.id] {
                            Label { Text(item.name) } icon: { Image(uiImage: icon) }
                        } else {
                            Label(item.name, systemImage: "app")
                        }
                    }
                }
            } label: {
                Label("Open in…", systemImage: "macwindow")
            }
        }
    }
}
