import Foundation
import SwiftData
import Observation

struct FeedItem: Identifiable, Hashable, Sendable {
    let id: String          // videoID (deduplicated across folders)
    let entryKey: String
    let title: String
    let isAudio: Bool
    let hasComments: Bool
    let commentCount: Int
}

@MainActor @Observable
final class LibraryStore {
    let container: ModelContainer
    private(set) var feed: [FeedItem] = []           // lightweight; 10k items ≈ a few hundred KB
    private(set) var watched: Set<String> = []
    private(set) var activeImports: Set<UUID> = []
    var importProgress: [UUID: Int] = [:]
    private var folderURLs: [UUID: URL] = [:]       // security-scoped, kept open while app runs
    private(set) var folderAccessReady = false
    var watchThresholdFraction: Double {
        get { UserDefaults.standard.object(forKey: "watchFraction") as? Double ?? 0.6 }
        set { UserDefaults.standard.set(newValue, forKey: "watchFraction") }
    }

    init(container: ModelContainer) {
        self.container = container
        reloadWatched(); reloadFeed()
    }

    var context: ModelContext { container.mainContext }

    // MARK: Feed
    func reloadFeed() {
        var d = FetchDescriptor<MediaEntry>(predicate: #Predicate { $0.playable },
                                            sortBy: [SortDescriptor(\.sortKey), SortDescriptor(\.key)])
        d.propertiesToFetch = [\.videoID, \.key, \.title, \.isAudio, \.hasComments, \.commentCount, \.sortKey]
        let entries = (try? context.fetch(d)) ?? []
        var seen = Set<String>(); var out: [FeedItem] = []; out.reserveCapacity(entries.count)
        for e in entries where seen.insert(e.videoID).inserted {
            out.append(FeedItem(id: e.videoID, entryKey: e.key, title: e.title, isAudio: e.isAudio,
                                hasComments: e.hasComments, commentCount: e.commentCount))
        }
        feed = out
    }

    func url(forEntryKey key: String) -> URL? {
        guard let e = try? context.fetch(FetchDescriptor<MediaEntry>(predicate: #Predicate { $0.key == key })).first,
              let base = folderURLs[e.folderID] else { return nil }
        return base.appendingPathComponent(e.relativePath)
    }

    // MARK: Watched
    func reloadWatched() {
        watched = Set(((try? context.fetch(FetchDescriptor<WatchRecord>())) ?? []).map(\.videoID))
    }
    func markWatched(_ id: String) {
        guard !watched.contains(id) else { return }
        context.insert(WatchRecord(videoID: id)); try? context.save(); watched.insert(id)
    }
    func resetWatched(_ id: String? = nil) {
        if let id { try? context.delete(model: WatchRecord.self, where: #Predicate { $0.videoID == id }); watched.remove(id) }
        else { try? context.delete(model: WatchRecord.self); watched.removeAll() }
        try? context.save()
    }

    // MARK: Folder access
    func restoreFolderAccess() async {
        // The feed must not ask for file URLs until security-scoped bookmarks have
        // been resolved. FeedView observes this flag and activates playback after it
        // becomes true, avoiding the launch-time nil-URL race.
        folderAccessReady = false
        let folders = (try? context.fetch(FetchDescriptor<ImportedFolder>())) ?? []
        for f in folders { _ = openAccess(f) }
        try? context.save()
        reloadFeed()
        folderAccessReady = true
    }

    @discardableResult
    func openAccess(_ f: ImportedFolder) -> URL? {
        if let u = folderURLs[f.id] { return u }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: f.bookmark, bookmarkDataIsStale: &stale),
              url.startAccessingSecurityScopedResource() else {
            f.status = "Access lost – re-add folder"; return nil
        }
        if stale, let nb = try? url.bookmarkData() { f.bookmark = nb }
        if f.status.hasPrefix("Access lost") { f.status = "Imported" }
        folderURLs[f.id] = url
        return url
    }

    // MARK: Import
    func addFolder(_ url: URL) async {
        guard url.startAccessingSecurityScopedResource() else { return }
        defer { url.stopAccessingSecurityScopedResource() }
        guard let bm = try? url.bookmarkData() else { return }
        // Same folder added twice -> rescan instead of duplicating
        let existing = (try? context.fetch(FetchDescriptor<ImportedFolder>())) ?? []
        if let dup = existing.first(where: { folderURLs[$0.id]?.standardizedFileURL == url.standardizedFileURL }) {
            await rescan(dup.id); return
        }
        let f = ImportedFolder(name: url.lastPathComponent, bookmark: bm)
        context.insert(f); try? context.save()
        await rescan(f.id)
    }

    func rescan(_ folderID: UUID) async {
        guard !activeImports.contains(folderID),
              let f = try? context.fetch(FetchDescriptor<ImportedFolder>(predicate: #Predicate { $0.id == folderID })).first,
              let url = openAccess(f) else { return }
        activeImports.insert(folderID); f.status = "Scanning"; importProgress[folderID] = 0
        let container = self.container
        let result = await Task.detached(priority: .userInitiated) {
            await FolderImporter.importFolder(url: url, folderID: folderID, container: container) { n in
                Task { @MainActor in self.importProgress[folderID] = n }
            }
        }.value
        f.videoCount = result.videos; f.audioCount = result.audio
        f.commentsCount = result.comments; f.metadataCount = result.metadata
        f.errors = result.errors; f.lastScan = .now
        f.status = result.errors.isEmpty ? "Imported" : "Imported with \(result.errors.count) issue(s)"
        try? context.save()
        activeImports.remove(folderID); importProgress[folderID] = nil
        reloadFeed()
    }

    // MARK: Removal (never touches original files)
    func removeFolder(_ folderID: UUID) {
        let fid = folderID
        let ids = Set(((try? context.fetch(FetchDescriptor<MediaEntry>(predicate: #Predicate { $0.folderID == fid })) ) ?? []).map(\.videoID))
        try? context.delete(model: MediaEntry.self, where: #Predicate { $0.folderID == fid })
        try? context.delete(model: ImportedFolder.self, where: #Predicate { $0.id == fid })
        try? context.save()
        // purge app-owned caches only for videos no other folder still provides
        let remaining = Set(((try? context.fetch(FetchDescriptor<MediaEntry>())) ?? []).map(\.videoID))
        for id in ids.subtracting(remaining) {
            for u in [AppPaths.commentsFile(id), AppPaths.metadataFile(id), AppPaths.thumb(id)] { try? FileManager.default.removeItem(at: u) }
        }
        folderURLs.removeValue(forKey: fid)?.stopAccessingSecurityScopedResource()
        reloadFeed()
    }

    /// Deletes only ShortsMix's own database rows + app-container caches.
    func clearAll(resetWatched: Bool) {
        for u in folderURLs.values { u.stopAccessingSecurityScopedResource() }
        folderURLs.removeAll()
        try? context.delete(model: MediaEntry.self)
        try? context.delete(model: ImportedFolder.self)
        if resetWatched { try? context.delete(model: WatchRecord.self) }
        try? context.save()
        for d in [AppPaths.comments, AppPaths.metadata, AppPaths.thumbs] {
            try? FileManager.default.removeItem(at: d)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        UserDefaults.standard.removeObject(forKey: "feedPosition")
        reloadWatched(); reloadFeed()
    }

    // MARK: Storage
    func appStorageBytes() -> Int64 {
        [AppPaths.support, AppPaths.thumbs].reduce(0) { $0 + Self.size(of: $1) }
    }
    static func size(of dir: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var t: Int64 = 0
        for case let u as URL in e { t += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return t
    }
    static func freeBytes() -> Int64 {
        let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}
