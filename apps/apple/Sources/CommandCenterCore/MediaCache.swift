import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Where a piece of media comes from on the host. The `key` is what the disk
/// cache files it under: the host path for Projects files, the media URL for
/// Hermes deliveries, the file route for a Grok Bot attachment.
public enum MediaSource: Equatable, Sendable {
    /// A Projects file (`GET /api/fs/stream`).
    case host(ChatFileReference)
    /// A file a Hermes agent delivered (`/api/hermes/.../media?path=`).
    case hermes(url: String, name: String)
    /// A file on a Grok Bot message (`GET .../messages/{entry}/files/{index}`).
    case grokBot(agentID: String, entryID: String, index: Int, name: String)

    public var key: String {
        switch self {
        case let .host(reference):
            // A sent file is uploaded as `.upload(path)` and shown later as
            // `.local(path)`: the same file, so the same key.
            switch reference {
            case let .local(path), let .upload(path): "host:\(path)"
            case let .project(peID, relativePath): "host:project:\(peID):\(relativePath)"
            }
        case let .hermes(url, _): "hermes:\(url)"
        case let .grokBot(agentID, entryID, index, _): "grokbot:\(GrokBotPaths.file(agentID: agentID, entryID: entryID, index: index))"
        }
    }

    /// The file's own name, so the cached copy opens as the right type.
    public var name: String {
        switch self {
        case let .host(reference):
            switch reference {
            case let .local(path), let .upload(path): (path as NSString).lastPathComponent
            case let .project(_, relativePath): (relativePath as NSString).lastPathComponent
            }
        case let .hermes(_, name): (name as NSString).lastPathComponent
        case let .grokBot(_, _, _, name): (name as NSString).lastPathComponent
        }
    }
}

/// Bytes from the host, kept on disk so a file is fetched once.
///
/// Each entry is `<directory>/<sha256(key)>/<file name>`: the hashed folder makes
/// the key safe as a path, and the real name inside keeps the type for Quick
/// Look, ImageIO and AVFoundation. Reads touch the file's modification date, and
/// once the folder passes `capacityBytes` the least recently used entries go
/// until it is back under the cap. iOS may also purge `Caches/` under storage
/// pressure, which only means a refetch.
public actor MediaDiskCache {
    /// Downloads `source` to a temporary file the cache may move.
    public typealias Fetch = @Sendable () async throws -> URL

    public nonisolated let directory: URL
    public nonisolated let capacityBytes: Int64

    private let files = FileManager.default
    private var inFlight: [String: Task<URL, Error>] = [:]
    /// Bytes on disk, measured once and then kept current.
    private var total: Int64?

    public init(directory: URL, capacityBytes: Int64) {
        self.directory = directory
        self.capacityBytes = capacityBytes
    }

    /// `Caches/UrielMedia`: purgeable by the system, not backed up, and private
    /// to the app, which is right for copies of files the host Mac owns.
    public static func defaultDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("UrielMedia", isDirectory: true)
    }

    /// 256 MB: room for a few hundred phone photos or a few dozen PDFs, a
    /// small share of a phone's free space. Video and audio stream instead.
    public static let defaultCapacity: Int64 = 256 * 1024 * 1024

    /// The cached file, if any, read without waiting on the actor (and without
    /// marking it used): for a preview a view needs synchronously.
    public nonisolated func peekFile(forKey key: String) -> URL? {
        let folder = folder(forKey: key)
        guard let name = try? FileManager.default.contentsOfDirectory(atPath: folder.path).first(where: { !$0.hasPrefix(".") }) else {
            return nil
        }
        return folder.appendingPathComponent(name)
    }

    /// The cached file for `key`, without touching the network.
    public func cachedFile(forKey key: String) -> URL? {
        guard let url = existingFile(forKey: key) else { return nil }
        touch(url)
        return url
    }

    /// The cached file, or fetch it once: concurrent callers share one download.
    public func file(forKey key: String, name: String, fetch: @escaping Fetch) async throws -> URL {
        if let hit = cachedFile(forKey: key) { return hit }
        if let running = inFlight[key] { return try await running.value }
        // The task files the download too, so every waiter gets the cached URL.
        let task = Task<URL, Error> {
            let downloaded = try await fetch()
            return try self.store(key: key, name: name, moving: downloaded)
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        return try await task.value
    }

    /// File `source` under `key`, moving it (the caller gives it up). Used for a
    /// download and for a photo this phone just uploaded, so the sent message
    /// shows it without fetching it back.
    @discardableResult
    public func store(key: String, name: String, moving source: URL) throws -> URL {
        let folder = folder(forKey: key)
        if files.fileExists(atPath: folder.path) {
            subtract(size(ofFolder: folder))
            try? files.removeItem(at: folder)
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(Self.safeName(name))
        do {
            try files.moveItem(at: source, to: target)
        } catch {
            // Across volumes a move can fail; copy, then drop the source.
            try files.copyItem(at: source, to: target)
            try? files.removeItem(at: source)
        }
        touch(target)
        add(size(of: target))
        evictIfNeeded(keeping: folder)
        return target
    }

    /// Copy (not move) a local file in under `key`.
    @discardableResult
    public func store(key: String, name: String, copying source: URL) throws -> URL {
        let staging = files.temporaryDirectory.appendingPathComponent("UrielMedia-\(UUID().uuidString)")
        try files.copyItem(at: source, to: staging)
        return try store(key: key, name: name, moving: staging)
    }

    public func remove(key: String) {
        let folder = folder(forKey: key)
        guard files.fileExists(atPath: folder.path) else { return }
        subtract(size(ofFolder: folder))
        try? files.removeItem(at: folder)
    }

    public func removeAll() {
        try? files.removeItem(at: directory)
        total = 0
    }

    /// Bytes on disk now.
    public func totalBytes() -> Int64 {
        if let total { return total }
        let measured = entries().reduce(0) { $0 + $1.size }
        total = measured
        return measured
    }

    // MARK: Layout

    nonisolated func folder(forKey key: String) -> URL {
        directory.appendingPathComponent(Self.digest(key), isDirectory: true)
    }

    private func existingFile(forKey key: String) -> URL? {
        peekFile(forKey: key)
    }

    /// The last path component, never empty, `.` or `..`.
    static func safeName(_ name: String) -> String {
        let last = (name as NSString).lastPathComponent.replacingOccurrences(of: ":", with: "_")
        return last.isEmpty || last == "." || last == ".." || last == "/" ? "file" : last
    }

    static func digest(_ key: String) -> String {
        #if canImport(CryptoKit)
        return SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        #else
        // FNV-1a over the key, twice with different offsets: only for platforms
        // without CryptoKit, which the app does not ship on.
        func fnv(_ seed: UInt64) -> UInt64 {
            var hash = seed
            for byte in key.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
            return hash
        }
        return String(format: "%016llx%016llx", fnv(0xcbf29ce484222325), fnv(0x84222325cbf29ce4))
        #endif
    }

    // MARK: Size and eviction

    private struct Entry {
        let folder: URL
        let size: Int64
        let used: Date
    }

    private func entries() -> [Entry] {
        guard let folders = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }
        return folders.compactMap { folder -> Entry? in
            guard let names = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]),
                  !names.isEmpty
            else { return nil }
            let bytes = names.reduce(Int64(0)) { $0 + self.size(of: $1) }
            let used = names.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max() ?? .distantPast
            return Entry(folder: folder, size: bytes, used: used)
        }
    }

    private func evictIfNeeded(keeping current: URL) {
        guard totalBytes() > capacityBytes else { return }
        var remaining = totalBytes()
        for entry in entries().sorted(by: { $0.used < $1.used }) where remaining > capacityBytes {
            guard entry.folder.standardizedFileURL != current.standardizedFileURL else { continue }
            try? files.removeItem(at: entry.folder)
            remaining -= entry.size
        }
        total = max(0, remaining)
    }

    private func touch(_ url: URL) {
        try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    private func size(of url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    private func size(ofFolder folder: URL) -> Int64 {
        let names = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return names.reduce(0) { $0 + size(of: $1) }
    }

    private func add(_ bytes: Int64) {
        if let total { self.total = total + bytes }
    }

    private func subtract(_ bytes: Int64) {
        if let total { self.total = max(0, total - bytes) }
    }
}
