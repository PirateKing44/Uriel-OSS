import Foundation
import Testing
@testable import CommandCenterCore

/// Stands in for the network: counts fetches and writes a fresh temp file each time.
private actor FakeFetcher {
    private(set) var calls: [String] = []
    private var failNext = false
    private var gate: CheckedContinuation<Void, Never>?
    private var holding = false

    func fail() { failNext = true }
    func hold() { holding = true }
    func release() {
        holding = false
        gate?.resume()
        gate = nil
    }

    func fetch(_ key: String, bytes: Int = 16) async throws -> URL {
        calls.append(key)
        if holding { await withCheckedContinuation { gate = $0 } }
        if failNext {
            failNext = false
            throw APIClientError.server(status: 503, message: "offline")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("fetch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("download")
        try Data(repeating: UInt8(calls.count % 256), count: bytes).write(to: url)
        return url
    }
}

private func scratchDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("media-cache-\(UUID().uuidString)", isDirectory: true)
}

@Suite struct MediaCacheTests {
    @Test func aSecondRequestForTheSameKeyIsServedFromDiskWithoutFetching() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = MediaDiskCache(directory: directory, capacityBytes: 1024 * 1024)
        let fetcher = FakeFetcher()
        let key = MediaSource.host(.upload(path: "/tmp/aionui/c1/photo.heic")).key

        let first = try await cache.file(forKey: key, name: "photo.heic") { try await fetcher.fetch(key) }
        let second = try await cache.file(forKey: key, name: "photo.heic") { try await fetcher.fetch(key) }

        #expect(await fetcher.calls == [key], "one fetch for two requests")
        #expect(first == second)
        #expect(first.lastPathComponent == "photo.heic", "the cached copy keeps its name and type")
        #expect(first.path.hasPrefix(directory.path), "bytes live in the cache folder, on disk")
        #expect(try Data(contentsOf: first).count == 16)
        #expect(await cache.cachedFile(forKey: key) == first)

        // A new cache over the same folder (the next launch) still has it.
        let relaunched = MediaDiskCache(directory: directory, capacityBytes: 1024 * 1024)
        _ = try await relaunched.file(forKey: key, name: "photo.heic") { try await fetcher.fetch(key) }
        #expect(await fetcher.calls.count == 1)
    }

    @Test func concurrentRequestsShareOneDownload() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = MediaDiskCache(directory: directory, capacityBytes: 1024 * 1024)
        let fetcher = FakeFetcher()
        await fetcher.hold()
        let key = "hermes:/api/hermes/agents/p/threads/s/media?path=%2Fa.png"
        async let a = cache.file(forKey: key, name: "a.png") { try await fetcher.fetch(key) }
        async let b = cache.file(forKey: key, name: "a.png") { try await fetcher.fetch(key) }
        for _ in 0..<400 where await fetcher.calls.isEmpty { await Task.yield() }
        await fetcher.release()
        let (first, second) = try await (a, b)
        #expect(first == second, "the waiter gets the cached file, not a moved temp file")
        #expect(FileManager.default.fileExists(atPath: first.path))
        #expect(await fetcher.calls.count == 1)
    }

    @Test func aFailedFetchIsNotCachedAndTheNextRequestTriesAgain() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = MediaDiskCache(directory: directory, capacityBytes: 1024 * 1024)
        let fetcher = FakeFetcher()
        await fetcher.fail()
        await #expect(throws: APIClientError.server(status: 503, message: "offline")) {
            _ = try await cache.file(forKey: "k", name: "a.png") { try await fetcher.fetch("k") }
        }
        #expect(await cache.cachedFile(forKey: "k") == nil)
        _ = try await cache.file(forKey: "k", name: "a.png") { try await fetcher.fetch("k") }
        #expect(await fetcher.calls.count == 2)
    }

    @Test func pastTheCapTheLeastRecentlyUsedEntriesGo() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // Room for three 100-byte files.
        let cache = MediaDiskCache(directory: directory, capacityBytes: 300)
        let fetcher = FakeFetcher()
        for key in ["a", "b", "c"] {
            _ = try await cache.file(forKey: key, name: "\(key).png") { try await fetcher.fetch(key, bytes: 100) }
            try await Task.sleep(for: .milliseconds(20))
        }
        // Using "a" makes "b" the oldest.
        #expect(await cache.cachedFile(forKey: "a") != nil)
        try await Task.sleep(for: .milliseconds(20))
        _ = try await cache.file(forKey: "d", name: "d.png") { try await fetcher.fetch("d", bytes: 100) }

        #expect(await cache.cachedFile(forKey: "b") == nil, "least recently used is evicted")
        #expect(await cache.cachedFile(forKey: "a") != nil)
        #expect(await cache.cachedFile(forKey: "c") != nil)
        #expect(await cache.cachedFile(forKey: "d") != nil, "the file just stored is never the one evicted")
        #expect(await cache.totalBytes() <= 300)
    }

    @Test func aFileThisPhoneUploadedIsFiledUnderItsHostPath() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = MediaDiskCache(directory: directory, capacityBytes: 1024 * 1024)
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("picked-\(UUID().uuidString).heic")
        try Data([1, 2, 3]).write(to: local)
        defer { try? FileManager.default.removeItem(at: local) }
        let key = MediaSource.host(.upload(path: "/tmp/aionui/IMG_0001.heic")).key

        try await cache.store(key: key, name: "IMG_0001.heic", copying: local)

        let fetcher = FakeFetcher()
        let hit = try await cache.file(forKey: key, name: "IMG_0001.heic") { try await fetcher.fetch(key) }
        #expect(await fetcher.calls.isEmpty, "the sent photo shows without fetching it back")
        #expect(try Data(contentsOf: hit) == Data([1, 2, 3]))
        #expect(FileManager.default.fileExists(atPath: local.path), "copying leaves the original")
    }

    @Test func keysForDifferentSourcesNeverCollide() {
        // Uploaded as `.upload`, shown as `.local`: one file, one key.
        #expect(MediaSource.host(.upload(path: "/a/b.png")).key == MediaSource.host(.local(path: "/a/b.png")).key)
        let keys = [
            MediaSource.host(.local(path: "/a/b.png")).key,
            MediaSource.host(.local(path: "/a/c.png")).key,
            MediaSource.host(.project(peID: "pe", relativePath: "a/b.png")).key,
            MediaSource.hermes(url: "/a/b.png", name: "b.png").key,
            MediaSource.grokBot(agentID: "a", entryID: "b", index: 0, name: "b.png").key,
        ]
        #expect(Set(keys).count == keys.count)
        #expect(MediaSource.host(.project(peID: "pe", relativePath: "dir/c.mov")).name == "c.mov")
        #expect(MediaDiskCache.safeName("../..") == "file")
        #expect(MediaDiskCache.safeName("") == "file")
        #expect(MediaDiskCache.digest("a") != MediaDiskCache.digest("b"))
    }

    @Test func theDefaultFolderIsUnderCaches() {
        let directory = MediaDiskCache.defaultDirectory()
        #expect(directory.lastPathComponent == "UrielMedia")
        #expect(directory.deletingLastPathComponent().lastPathComponent == "Caches")
        #expect(MediaDiskCache.defaultCapacity == 256 * 1024 * 1024)
    }
}
