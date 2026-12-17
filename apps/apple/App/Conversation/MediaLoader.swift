// Media from the host Mac for every chat surface: Projects files, files a
// Hermes agent delivers, and Grok Bot attachments. Bytes are fetched once and
// kept on disk (`MediaDiskCache`, `Caches/UrielMedia`, 256 MB, least recently
// used out first); images are decoded from that file, thumbnails through ImageIO
// so a full photo is never decoded for a chip. Video and audio from Projects and
// Hermes stream instead (AVURLAsset with the app's auth headers), so they do not
// fill the cache.
import CommandCenterCore
import ImageIO
import UIKit

@MainActor
enum MediaLoader {
    static let cache = MediaDiskCache(directory: MediaDiskCache.defaultDirectory(), capacityBytes: MediaDiskCache.defaultCapacity)

    /// The file on disk, fetched from the host only the first time.
    static func file(_ source: MediaSource, client: CommandCenterAPIClient) async throws -> URL {
        try await cache.file(forKey: source.key, name: source.name) { try await fetch(source, client: client) }
    }

    /// A display-size image (`maxPixel` points on the long side), or full size when nil.
    static func image(_ source: MediaSource, client: CommandCenterAPIClient, maxPixel: CGFloat? = 600) async throws -> UIImage {
        let url = try await file(source, client: client)
        guard let image = await decode(url, maxPixel: maxPixel) else { throw APIClientError.invalidResponse }
        return image
    }

    /// From disk only, never the network: nil when it has not been fetched yet.
    static func cachedImage(_ source: MediaSource, maxPixel: CGFloat? = 600) async -> UIImage? {
        guard let url = await cache.cachedFile(forKey: source.key) else { return nil }
        return await decode(url, maxPixel: maxPixel)
    }

    /// A small preview for a composer chip, synchronously from disk.
    static func cachedThumbnail(_ source: MediaSource) -> UIImage? {
        cache.peekFile(forKey: source.key).flatMap { AttachmentReader.thumbnail(url: $0) }
    }

    /// A file this phone just uploaded, filed under the host path it now has,
    /// so the sent message shows it without fetching it back. The pick is moved
    /// in (the composer is done with it).
    static func prime(_ source: MediaSource, moving file: URL) async {
        _ = try? await cache.store(key: source.key, name: source.name, moving: file)
    }

    private static func decode(_ url: URL, maxPixel: CGFloat?) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            if let maxPixel { return AttachmentReader.thumbnail(url: url, maxPixel: maxPixel) }
            return UIImage(contentsOfFile: url.path)
        }.value
    }

    /// One download into a flat temporary file the cache then moves into place.
    nonisolated private static func fetch(_ source: MediaSource, client: CommandCenterAPIClient) async throws -> URL {
        let downloaded: URL
        switch source {
        case let .host(reference):
            downloaded = try await client.downloadFile(file: reference, name: source.name)
        case let .hermes(url, _):
            downloaded = try await client.downloadHermesMedia(url: url, name: source.name)
        case let .grokBot(agentID, entryID, index, _):
            downloaded = try await client.downloadGrokBotFile(agentID: agentID, entryID: entryID, index: index, name: source.name)
        }
        // Each download comes in its own preview folder; keep only the file.
        let flat = FileManager.default.temporaryDirectory.appendingPathComponent("UrielMedia-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: downloaded.deletingLastPathComponent()) }
        try FileManager.default.moveItem(at: downloaded, to: flat)
        return flat
    }
}
