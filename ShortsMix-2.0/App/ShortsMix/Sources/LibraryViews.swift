import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct LibraryView: View {
    @Environment(LibraryStore.self) private var library
    @Query private var folders: [ImportedFolder]
    @State private var picking = false
    var body: some View {
        List {
            Section {
                Button { picking = true } label: { Label("Add Folder", systemImage: "folder.badge.plus") }
                NavigationLink(value: Route.addedFolders) {
                    LabeledContent { Text("\(folders.count)") } label: { Label("Added Folders", systemImage: "folder") }
                }
            } header: { Text("Folders") } footer: {
                Text("Pick the ShortsMix folder (with videos/, comments/, metadata/). Videos stay in Files; ShortsMix only reads them.")
            }
            Section("Library") {
                LabeledContent("Shorts in feed", value: "\(library.feed.count)")
                LabeledContent("Watched", value: "\(library.watched.count)")
                NavigationLink(value: Route.settings) { Label("Settings & Storage", systemImage: "gearshape") }
            }
            Section {
                NavigationLink(value: Route.clearAll) {
                    Label("Delete All Shorts from App", systemImage: "trash").foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Library")
        .folderImporter(isPresented: $picking)
    }
}

extension View {
    func folderImporter(isPresented: Binding<Bool>) -> some View { modifier(FolderImporterModifier(isPresented: isPresented)) }
}
struct FolderImporterModifier: ViewModifier {
    @Environment(LibraryStore.self) private var library
    @Binding var isPresented: Bool
    func body(content: Content) -> some View {
        content.fileImporter(isPresented: $isPresented, allowedContentTypes: [.folder], allowsMultipleSelection: true) { res in
            guard case .success(let urls) = res else { return }
            Task { for u in urls { await library.addFolder(u) } }
        }
    }
}

struct AddedFoldersView: View {
    @Environment(LibraryStore.self) private var library
    @Query(sort: \ImportedFolder.addedAt) private var folders: [ImportedFolder]
    @State private var picking = false
    @State private var pendingRemoval: ImportedFolder?
    var body: some View {
        List {
            if folders.isEmpty {
                ContentUnavailableView("No folders yet", systemImage: "folder", description: Text("Tap + to import a folder from Files."))
            }
            ForEach(folders) { f in
                NavigationLink(value: Route.folder(f.id)) { FolderRow(folder: f, progress: library.importProgress[f.id]) }
                    .swipeActions {
                        Button("Remove", role: .destructive) { pendingRemoval = f }
                        Button("Rescan") { Task { await library.rescan(f.id) } }.tint(Theme.accent)
                    }
            }
        }
        .navigationTitle("Added Folders")
        .toolbar { Button { picking = true } label: { Image(systemName: "plus") }.accessibilityLabel("Import another folder") }
        .folderImporter(isPresented: $picking)
        .confirmationDialog("Remove folder from ShortsMix?", isPresented: .init(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
                            titleVisibility: .visible, presenting: pendingRemoval) { f in
            Button("Remove \"\(f.name)\"", role: .destructive) { library.removeFolder(f.id) }
        } message: { _ in
            Text("Its Shorts disappear from the feed. Videos also present in another added folder stay. The original files in the Files app are NOT deleted. Watched history is kept.")
        }
    }
}

struct FolderRow: View {
    let folder: ImportedFolder
    let progress: Int?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(folder.name).font(.headline)
            HStack(spacing: 12) {
                Label("\(folder.videoCount)", systemImage: "film")
                if folder.audioCount > 0 { Label("\(folder.audioCount)", systemImage: "music.note") }
                Label("\(folder.commentsCount)", systemImage: "text.bubble")
            }.font(.caption).foregroundStyle(.secondary)
            if let progress { Text("Scanning… \(progress) files").font(.caption2).foregroundStyle(Theme.accent) }
            else { Text(folder.status).font(.caption2).foregroundStyle(folder.errors.isEmpty ? .green : .orange) }
        }.padding(.vertical, 2)
    }
}

struct FolderContentsView: View {
    @Environment(LibraryStore.self) private var library
    let folderID: UUID
    @Query private var folder: [ImportedFolder]
    @Query private var entries: [MediaEntry]
    init(folderID: UUID) {
        self.folderID = folderID
        _folder = Query(filter: #Predicate<ImportedFolder> { $0.id == folderID })
        _entries = Query(filter: #Predicate<MediaEntry> { $0.folderID == folderID }, sort: \MediaEntry.sortKey)
    }
    var body: some View {
        List {
            if let f = folder.first {
                Section {
                    LabeledContent("Videos", value: "\(f.videoCount)")
                    LabeledContent("Audio", value: "\(f.audioCount)")
                    LabeledContent("Comments files", value: "\(f.commentsCount)")
                    LabeledContent("Metadata files", value: "\(f.metadataCount)")
                    LabeledContent("Status", value: f.status)
                    NavigationLink(value: Route.importDetails(f.id)) { Text("Import details & errors (\(f.errors.count))") }
                    Button { Task { await library.rescan(f.id) } } label: { Label("Rescan folder", systemImage: "arrow.clockwise") }
                        .disabled(library.activeImports.contains(f.id))
                }
            }
            Section("Files (\(entries.count))") {
                ForEach(entries) { e in
                    NavigationLink(value: Route.mediaInfo(e.key)) {
                        HStack(spacing: 12) {
                            ThumbnailView(videoID: e.videoID, entryKey: e.key).frame(width: 46, height: 82).clipShape(RoundedRectangle(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(e.title).font(.subheadline).lineLimit(2)
                                HStack(spacing: 8) {
                                    if library.watched.contains(e.videoID) { Text("WATCHED").font(.caption2.bold()).foregroundStyle(Theme.accent) }
                                    if e.hasComments { Text("\(e.commentCount) comments").font(.caption2).foregroundStyle(.secondary) }
                                    if let p = e.problem { Text(p).font(.caption2).foregroundStyle(.orange).lineLimit(1) }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(folder.first?.name ?? "Folder")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ImportDetailsView: View {
    let folderID: UUID
    @Query private var folder: [ImportedFolder]
    init(folderID: UUID) { self.folderID = folderID; _folder = Query(filter: #Predicate<ImportedFolder> { $0.id == folderID }) }
    var body: some View {
        List {
            if let f = folder.first {
                Section("Summary") {
                    LabeledContent("Added", value: f.addedAt.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("Last scan", value: f.lastScan?.formatted(date: .abbreviated, time: .shortened) ?? "—")
                    LabeledContent("Status", value: f.status)
                }
                Section("Errors") {
                    if f.errors.isEmpty { Text("No errors").foregroundStyle(.secondary) }
                    ForEach(Array(f.errors.enumerated()), id: \.offset) { Text($0.element).font(.footnote) }
                }
            }
        }.navigationTitle("Import Details")
    }
}

struct ClearAllView: View {
    @Environment(LibraryStore.self) private var library
    @Binding var path: NavigationPath
    @State private var resetWatched = false
    @State private var confirm = false
    var body: some View {
        List {
            Section("This will remove from ShortsMix") {
                Label("All imported Shorts and folder links (\(library.feed.count) Shorts)", systemImage: "film.stack")
                Label("Cached comments and metadata copies", systemImage: "text.bubble")
                Label("Thumbnails and cached media data", systemImage: "photo")
                Label("Feed position and playback state", systemImage: "play.circle")
            }
            Section("This will NOT be deleted") {
                Label("Original videos and JSON files in the Files app", systemImage: "checkmark.shield")
                Label("Your downloader's ShortsMix folder", systemImage: "checkmark.shield")
                Label("Any other app's files", systemImage: "checkmark.shield")
            }
            Section { Toggle("Also reset watched history (\(library.watched.count))", isOn: $resetWatched) }
                footer: { Text("Rebuild the library at any time by adding the folders again.") }
            Section { Button("Delete All Shorts from App", role: .destructive) { confirm = true } }
        }
        .navigationTitle("Delete All Shorts")
        .alert("Delete all Shorts from ShortsMix?", isPresented: $confirm) {
            Button("Delete", role: .destructive) { library.clearAll(resetWatched: resetWatched); path = NavigationPath() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Original files in the Files app stay untouched.") }
    }
}

struct SettingsView: View {
    @Environment(LibraryStore.self) private var library
    @State private var fraction = 0.6
    @State private var confirmReset = false
    @State private var used: Int64 = 0
    var body: some View {
        Form {
            Section { Slider(value: $fraction, in: 0.25...1, step: 0.05) { Text("Threshold") }
                Text("Mark watched after \(Int(fraction * 100))% of real playback").font(.footnote) } header: { Text("Watched") }
            Section { Button("Reset all watched status", role: .destructive) { confirmReset = true } }
            Section("Storage") {
                LabeledContent("ShortsMix data", value: ByteCountFormatter.string(fromByteCount: used, countStyle: .file))
                LabeledContent("Free on iPhone", value: ByteCountFormatter.string(fromByteCount: LibraryStore.freeBytes(), countStyle: .file))
                Button("Clear thumbnail cache") { try? FileManager.default.removeItem(at: AppPaths.thumbs); _ = AppPaths.dir(AppPaths.thumbs.deletingLastPathComponent(), "Thumbnails"); used = library.appStorageBytes() }
            }
            Section("About") { LabeledContent("Version", value: "2.0") ; Text("Offline only. No accounts, ads or network access.").font(.footnote).foregroundStyle(.secondary) }
        }
        .navigationTitle("Settings")
        .onAppear { fraction = library.watchThresholdFraction; used = library.appStorageBytes() }
        .onChange(of: fraction) { _, v in library.watchThresholdFraction = v }
        .alert("Reset watched status for all Shorts?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { library.resetWatched() }; Button("Cancel", role: .cancel) {}
        }
    }
}
