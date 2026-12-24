import Foundation
import SwiftData

@Model final class ImportedFolder {
    @Attribute(.unique) var id: UUID
    var name: String
    var bookmark: Data
    var addedAt: Date
    var lastScan: Date?
    var status: String          // "Scanning", "Imported", "Imported with errors", "Access lost"
    var videoCount: Int
    var audioCount: Int
    var commentsCount: Int
    var metadataCount: Int
    var errors: [String]
    init(name: String, bookmark: Data) {
        id = UUID(); self.name = name; self.bookmark = bookmark; addedAt = .now
        status = "Scanning"; videoCount = 0; audioCount = 0; commentsCount = 0; metadataCount = 0; errors = []
    }
}

/// One media file inside one imported folder. The same videoID may exist in several folders.
@Model final class MediaEntry {
    @Attribute(.unique) var key: String       // "<folderUUID>|<relativePath>"
    var videoID: String
    var folderID: UUID
    var relativePath: String
    var title: String
    var isAudio: Bool
    var playable: Bool
    var problem: String?
    var hasComments: Bool
    var commentCount: Int
    var sortKey: String                       // filename -> keeps downloader order 00001_, 00002_ ...
    var importedAt: Date
    init(key: String, videoID: String, folderID: UUID, relativePath: String, title: String,
         isAudio: Bool, playable: Bool, problem: String?, sortKey: String) {
        self.key = key; self.videoID = videoID; self.folderID = folderID; self.relativePath = relativePath
        self.title = title; self.isAudio = isAudio; self.playable = playable; self.problem = problem
        hasComments = false; commentCount = 0; self.sortKey = sortKey; importedAt = .now
    }
}

/// Watched state is keyed by videoID and stored separately, so it survives re-imports,
/// rescans, folder moves and library reorganisation.
@Model final class WatchRecord {
    @Attribute(.unique) var videoID: String
    var watchedAt: Date
    init(videoID: String) { self.videoID = videoID; watchedAt = .now }
}

enum AppPaths {
    static let support: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ShortsMix", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static let store = support.appendingPathComponent("library.store")
    static let comments = dir(support, "Comments")
    static let metadata = dir(support, "Metadata")
    static let thumbs = dir(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0], "Thumbnails")
    static func dir(_ base: URL, _ name: String) -> URL {
        let u = base.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func commentsFile(_ id: String) -> URL { comments.appendingPathComponent("\(id).json") }
    static func metadataFile(_ id: String) -> URL { metadata.appendingPathComponent("\(id).json") }
    static func thumb(_ id: String) -> URL { thumbs.appendingPathComponent("\(id).jpg") }
}

enum MediaTypes {
    static let video: Set<String> = ["mp4", "mov", "m4v"]
    static let audio: Set<String> = ["m4a", "mp3", "wav", "aac"]
    /// Recognised but not playable by AVPlayer -> shown with a clear error, never silently "supported".
    static let unsupported: Set<String> = ["webm", "mkv", "avi", "flv", "wmv", "opus", "ogg", "flac3gp", "ts"]
}

enum VideoID {
    private static let tail = try! NSRegularExpression(pattern: "(?:^|_)([A-Za-z0-9_-]{11})(?:_\\d+)?$")
    /// "00001_Virat_Kohli_Century_Edit_ABC123def45" -> "ABC123def45"; "ABC123def45.comments" -> same
    static func from(filename: String) -> String? {
        var stem = (filename as NSString).deletingPathExtension
        for s in [".comments", ".info", ".metadata", ".meta", "_comments", "_metadata"] where stem.hasSuffix(s) {
            stem = String(stem.dropLast(s.count))
        }
        if stem.count == 11, stem.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil { return stem }
        let ns = stem as NSString
        guard let m = tail.firstMatch(in: stem, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }
    static func title(fromFilename name: String, id: String?) -> String {
        var s = (name as NSString).deletingPathExtension
        if let r = s.range(of: "^\\d{3,6}_", options: .regularExpression) { s.removeSubrange(r) }
        if let id, s.hasSuffix(id) { s = String(s.dropLast(id.count)) }
        s = s.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? (id ?? name) : s
    }
}
