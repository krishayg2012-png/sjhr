import Foundation
import SwiftData

struct ImportResult: Sendable { var videos = 0, audio = 0, comments = 0, metadata = 0; var errors: [String] = [] }

/// Runs off the main actor with its own ModelContext; inserts in batches of 250.
enum FolderImporter {
    static func importFolder(url root: URL, folderID: UUID, container: ModelContainer,
                             progress: @escaping @Sendable (Int) -> Void) async -> ImportResult {
        let ctx = ModelContext(container); ctx.autosaveEnabled = false
        var r = ImportResult()
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            r.errors.append("Folder could not be read."); return r
        }
        var media: [URL] = [], jsons: [URL] = []
        let rootPath = root.standardizedFileURL.path
        for case let u as URL in en {
            guard (try? u.resourceValues(forKeys: Set(keys)).isRegularFile) == true else { continue }
            let ext = u.pathExtension.lowercased()
            if ext == "json" { jsons.append(u) }
            else if MediaTypes.video.contains(ext) || MediaTypes.audio.contains(ext) || MediaTypes.unsupported.contains(ext) { media.append(u) }
        }
        // 1) JSON sidecars -> copy into app sandbox (keeps working offline + after restart)
        var commentCounts: [String: Int] = [:], titles: [String: String] = [:]
        for j in jsons {
            guard let data = try? Data(contentsOf: j, options: .mappedIfSafe),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                r.errors.append("Unreadable JSON: \(j.lastPathComponent)"); continue
            }
            let id = (obj["video_id"] as? String) ?? (obj["id"] as? String).flatMap { $0.count == 11 ? $0 : nil }
                ?? VideoID.from(filename: j.lastPathComponent)
            guard let vid = id else { continue }
            let isComments = obj["comments"] is [Any] || j.path.lowercased().contains("comment")
            let dest = isComments ? AppPaths.commentsFile(vid) : AppPaths.metadataFile(vid)
            try? fm.removeItem(at: dest)
            do { try data.write(to: dest, options: .atomic) } catch { r.errors.append("Could not cache \(j.lastPathComponent)"); continue }
            if isComments { r.comments += 1; commentCounts[vid] = (obj["comments"] as? [Any])?.count ?? 0 }
            else { r.metadata += 1; if let t = obj["title"] as? String { titles[vid] = t } }
        }
        // 2) Media files (replace previous rows for this folder; WatchRecords untouched)
        let fid = folderID
        try? ctx.delete(model: MediaEntry.self, where: #Predicate { $0.folderID == fid })
        var n = 0
        for u in media.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let rel = String(u.standardizedFileURL.path.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let ext = u.pathExtension.lowercased()
            let parsed = VideoID.from(filename: u.lastPathComponent)
            let vid = parsed ?? "local-" + String(rel.hashValueStable, radix: 36)
            let isAudio = MediaTypes.audio.contains(ext)
            var problem: String? = nil
            if MediaTypes.unsupported.contains(ext) {
                problem = ".\(ext) is not supported by iOS AVPlayer. Re-download as MP4 (H.264/HEVC + AAC)."
                r.errors.append("Unsupported format: \(u.lastPathComponent)")
            } else if ((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) == 0 {
                problem = "File is empty (incomplete download)."; r.errors.append("Empty file: \(u.lastPathComponent)")
            }
            let e = MediaEntry(key: "\(folderID.uuidString)|\(rel)", videoID: vid, folderID: folderID, relativePath: rel,
                               title: titles[vid] ?? VideoID.title(fromFilename: u.lastPathComponent, id: parsed),
                               isAudio: isAudio, playable: problem == nil, problem: problem, sortKey: u.lastPathComponent)
            if let c = commentCounts[vid] ?? cachedCommentCount(vid) { e.hasComments = c > 0; e.commentCount = c }
            ctx.insert(e)
            if problem == nil { if isAudio { r.audio += 1 } else { r.videos += 1 } }
            n += 1
            if n % 250 == 0 { try? ctx.save(); progress(n) }
        }
        try? ctx.save(); progress(n)
        if media.isEmpty { r.errors.append("No video or audio files found in this folder.") }
        return r
    }

    private static func cachedCommentCount(_ id: String) -> Int? {
        guard let d = try? Data(contentsOf: AppPaths.commentsFile(id)),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
        return (o["comments"] as? [Any])?.count
    }
}

extension String {
    /// Deterministic across launches (Swift's hashValue is randomised per process).
    var hashValueStable: UInt64 {
        var h: UInt64 = 1469598103934665603
        for b in utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return h
    }
}
