import SwiftUI
import SwiftData
import AVFoundation

@main
struct ShortsMixApp: App {
    let container: ModelContainer
    @State private var library: LibraryStore

    init() {
        let schema = Schema([ImportedFolder.self, MediaEntry.self, WatchRecord.self])
        let config = ModelConfiguration(schema: schema, url: AppPaths.store)
        container = try! ModelContainer(for: schema, configurations: config)
        _library = State(initialValue: LibraryStore(container: container))
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .modelContainer(container)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .task { await library.restoreFolderAccess() }
        }
    }
}

enum Theme {
    static let accent = Color(red: 0.36, green: 0.62, blue: 1.0)
    static let card = Color(white: 0.09)
}

enum Route: Hashable {
    case library, addedFolders, folder(UUID), importDetails(UUID), settings, clearAll
    case comments(videoID: String, title: String), mediaInfo(String)
}

struct RootView: View {
    @State private var path = NavigationPath()
    var body: some View {
        NavigationStack(path: $path) {
            FeedView(path: $path)
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .library: LibraryView()
                    case .addedFolders: AddedFoldersView()
                    case .folder(let id): FolderContentsView(folderID: id)
                    case .importDetails(let id): ImportDetailsView(folderID: id)
                    case .settings: SettingsView()
                    case .clearAll: ClearAllView(path: $path)
                    case .comments(let v, let t): CommentsView(videoID: v, title: t)
                    case .mediaInfo(let key): MediaInfoView(entryKey: key)
                    }
                }
        }
    }
}
