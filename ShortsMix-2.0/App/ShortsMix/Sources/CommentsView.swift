import SwiftUI

struct SavedComment: Decodable, Identifiable, Sendable {
    let id: String
    let parent: String?
    let author: String?
    let text: String?
    let timestamp: Double?
    let time_text: String?
    let like_count: Int?
    let is_pinned: Bool?
    let is_uploader: Bool?
}
struct CommentsDoc: Decodable, Sendable {
    let video_id: String?
    let title: String?
    let status: String?
    let comment_count_reported: Int?
    let comments: [SavedComment]?
}
struct CommentThread: Identifiable, Sendable { let comment: SavedComment; let replies: [SavedComment]; var id: String { comment.id } }

enum CommentsLoader {
    static func load(_ videoID: String) async -> (threads: [CommentThread], doc: CommentsDoc?)? {
        await Task.detached(priority: .userInitiated) {
            guard let d = try? Data(contentsOf: AppPaths.commentsFile(videoID), options: .mappedIfSafe),
                  let doc = try? JSONDecoder().decode(CommentsDoc.self, from: d) else { return nil }
            let all = doc.comments ?? []
            var replies: [String: [SavedComment]] = [:]
            var tops: [SavedComment] = []
            let ids = Set(all.map(\.id))
            for c in all {
                if let p = c.parent, p != "root", ids.contains(p) { replies[p, default: []].append(c) } else { tops.append(c) }
            }
            return (tops.map { CommentThread(comment: $0, replies: replies[$0.id] ?? []) }, doc)
        }.value
    }
}

struct CommentsView: View {
    let videoID: String
    let title: String
    let onClose: () -> Void
    @State private var threads: [CommentThread] = []
    @State private var doc: CommentsDoc?
    @State private var loaded = false
    @State private var query = ""
    @State private var scope = Scope.text
    @State private var showSearch = false
    enum Scope: String, CaseIterable { case text = "Text", author = "Author" }

    private var reportedCount: Int {
        doc?.comment_count_reported ?? doc?.comments?.count ?? 0
    }

    private var compactCount: String {
        reportedCount.formatted(.number.notation(.compactName))
    }

    var filtered: [CommentThread] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return threads }
        func hit(_ c: SavedComment) -> Bool {
            (scope == .text ? c.text : c.author)?.localizedCaseInsensitiveContains(q) ?? false
        }
        return threads.compactMap { t in
            if hit(t.comment) { return t }
            let r = t.replies.filter(hit)
            return r.isEmpty ? nil : CommentThread(comment: t.comment, replies: r)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Decorative handle matches the reference layout; this panel is intentionally fixed-size.
            Capsule()
                .fill(Color.white.opacity(0.32))
                .frame(width: 38, height: 5)
                .padding(.top, 10)
                .padding(.bottom, 14)

            HStack(spacing: 9) {
                Text("Comments")
                    .font(.system(size: 23, weight: .bold))
                    .foregroundStyle(.white)
                if reportedCount > 0 {
                    Text(compactCount)
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(.white.opacity(0.7))
                }
                Spacer(minLength: 8)
                Menu {
                    Picker("Search in", selection: $scope) {
                        ForEach(Scope.allCases, id: \.self) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    Button(showSearch ? "Hide search" : "Search comments", systemImage: "magnifyingglass") {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showSearch.toggle()
                            if !showSearch { query = "" }
                        }
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 42)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Comment search options")

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 42)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Close comments")
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 12)

            if showSearch {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search comments", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 14)
                .frame(height: 42)
                .background(Color.white.opacity(0.10), in: Capsule())
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }

            Rectangle()
                .fill(Color.white.opacity(0.16))
                .frame(height: 1)

            Group {
                if !loaded {
                    ProgressView()
                        .tint(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if threads.isEmpty {
                    ContentUnavailableView("No saved comments", systemImage: "text.bubble",
                        description: Text(emptyReason))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            ForEach(filtered) { t in
                                CommentRow(c: t.comment)
                                    .listRowBackground(Color.black)
                                    .listRowSeparator(.hidden)
                                ForEach(t.replies) { CommentRow(c: $0).padding(.leading, 36)
                                    .listRowBackground(Color.black)
                                    .listRowSeparator(.hidden)
                                }
                            }
                        } header: {
                            Text("\(doc?.comments?.count ?? 0) saved comments" + (doc?.status == "partial" ? " (partial – \(doc?.comment_count_reported ?? 0) on YouTube)" : ""))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(Color.black)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .task {
            if let r = await CommentsLoader.load(videoID) { threads = r.threads; doc = r.doc }
            loaded = true
        }
    }

    var emptyReason: String {
        switch doc?.status {
        case "disabled_or_empty", "none": "Comments were disabled or empty when this Short was downloaded."
        case "error": "Comments could not be retrieved when this Short was downloaded."
        case nil: "No comments file was found for this Short (\(videoID))."
        default: "This Short has no saved comments."
        }
    }
}

/// Read-only: deliberately no like / reply / share / subscribe controls.
struct CommentRow: View {
    let c: SavedComment
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(c.author ?? "Unknown").font(.footnote.weight(.semibold))
                if c.is_uploader == true { Text("Creator").font(.caption2).padding(.horizontal, 5).background(Theme.accent.opacity(0.3), in: Capsule()) }
                if c.is_pinned == true { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary) }
                if let t = timeString { Text("· \(t)").font(.caption).foregroundStyle(.secondary) }
            }
            Text(c.text ?? "").font(.subheadline).textSelection(.enabled)
            if let l = c.like_count, l > 0 { Text("\(l.formatted()) likes").font(.caption2).foregroundStyle(.secondary) }
        }.padding(.vertical, 4)
    }
    var timeString: String? {
        if let ts = c.timestamp { return Date(timeIntervalSince1970: ts).formatted(date: .abbreviated, time: .omitted) }
        return c.time_text
    }
}
