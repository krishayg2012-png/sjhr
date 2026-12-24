import SwiftUI
import AVFoundation
import CoreMedia

actor ThumbnailCache {
    static let shared = ThumbnailCache()
    private var memory = NSCache<NSString, UIImage>()
    init() { memory.countLimit = 150 }
    func image(videoID: String, url: URL?) async -> UIImage? {
        if let m = memory.object(forKey: videoID as NSString) { return m }
        let file = AppPaths.thumb(videoID)
        if let d = try? Data(contentsOf: file), let i = UIImage(data: d) { memory.setObject(i, forKey: videoID as NSString); return i }
        guard let url else { return nil }
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 360, height: 640)
        guard let cg = try? await gen.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image else { return nil }
        let img = UIImage(cgImage: cg)
        try? img.jpegData(compressionQuality: 0.7)?.write(to: file)
        memory.setObject(img, forKey: videoID as NSString)
        return img
    }
}

struct ThumbnailView: View {
    @Environment(LibraryStore.self) private var library
    let videoID: String
    var entryKey: String? = nil
    @State private var img: UIImage?
    var body: some View {
        ZStack {
            Color(white: 0.08)
            if let img { Image(uiImage: img).resizable().scaledToFill() }
        }
        .task(id: videoID) {
            let key = entryKey ?? library.feed.first(where: { $0.id == videoID })?.entryKey
            img = await ThumbnailCache.shared.image(videoID: videoID, url: key.flatMap { library.url(forEntryKey: $0) })
        }
    }
}

/// Native FFprobe replacement: AVFoundation reports codec, resolution, duration and streams.
struct MediaReport: Sendable {
    var videoCodec = "—", audioCodec = "—", resolution = "—", duration = "—", streams = 0, playable = false, error: String?
}
enum MediaInspector {
    static func codecName(_ fourcc: FourCharCode) -> String {
        switch fourcc {
        case kCMVideoCodecType_HEVC, 0x68657631: "HEVC / H.265"
        case kCMVideoCodecType_H264: "H.264 / AVC"
        case kAudioFormatMPEG4AAC: "AAC"
        case kAudioFormatMPEGLayer3: "MP3"
        case kAudioFormatLinearPCM: "PCM (WAV)"
        default:
            String(bytes: [24, 16, 8, 0].map { UInt8((fourcc >> $0) & 0xFF) }, encoding: .ascii) ?? "unknown"
        }
    }
    static func inspect(_ url: URL) async -> MediaReport {
        var r = MediaReport()
        let asset = AVURLAsset(url: url)
        do {
            r.playable = try await asset.load(.isPlayable)
            let d = try await asset.load(.duration).seconds
            r.duration = d.isFinite ? String(format: "%.1f s", d) : "—"
            let tracks = try await asset.load(.tracks); r.streams = tracks.count
            if let v = try await asset.loadTracks(withMediaType: .video).first {
                let size = try await v.load(.naturalSize).applying(try await v.load(.preferredTransform))
                r.resolution = "\(Int(abs(size.width)))×\(Int(abs(size.height)))"
                if let f = try await v.load(.formatDescriptions).first { r.videoCodec = codecName(CMFormatDescriptionGetMediaSubType(f)) }
            }
            if let a = try await asset.loadTracks(withMediaType: .audio).first,
               let f = try await a.load(.formatDescriptions).first { r.audioCodec = codecName(CMFormatDescriptionGetMediaSubType(f)) }
        } catch { r.error = error.localizedDescription }
        return r
    }
}

struct MediaInfoView: View {
    @Environment(LibraryStore.self) private var library
    let entryKey: String
    @State private var report: MediaReport?
    @State private var url: URL?
    var body: some View {
        List {
            Section("File") { Text(url?.lastPathComponent ?? "File unavailable (folder access lost or file moved)").font(.footnote) }
            if let r = report {
                Section("Streams (AVFoundation)") {
                    LabeledContent("Video codec", value: r.videoCodec)
                    LabeledContent("Audio codec", value: r.audioCodec)
                    LabeledContent("Resolution", value: r.resolution)
                    LabeledContent("Duration", value: r.duration)
                    LabeledContent("Tracks", value: "\(r.streams)")
                    LabeledContent("Playable on iOS", value: r.playable ? "Yes" : "No")
                    if let e = r.error { Text(e).foregroundStyle(.orange).font(.footnote) }
                }
            } else if url != nil { ProgressView() }
        }
        .navigationTitle("Media Info")
        .task { url = library.url(forEntryKey: entryKey); if let url { report = await MediaInspector.inspect(url) } }
    }
}
