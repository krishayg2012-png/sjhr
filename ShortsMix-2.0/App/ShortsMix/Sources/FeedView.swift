import SwiftUI
import AVFoundation

struct FeedView: View {
    @Environment(LibraryStore.self) private var library
    @Binding var path: NavigationPath
    @State private var pool = PlayerPool()
    @State private var currentID: String?
    @State private var selectedComments: CommentsPresentation?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Color.black.ignoresSafeArea()
                if library.feed.isEmpty {
                    EmptyLibraryView { path.append(Route.library) }
                } else {
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(library.feed) { item in
                                ShortPage(item: item, pool: pool, isActive: item.id == currentID,
                                          watched: library.watched.contains(item.id)) {
                                    withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) {
                                        selectedComments = CommentsPresentation(videoID: item.id, title: item.title)
                                    }
                                }
                                .containerRelativeFrame([.horizontal, .vertical])
                                .id(item.id)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollPosition(id: $currentID)
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    // Keep the same Short selected while the comments panel is open.
                    // The comments list remains independently scrollable above it.
                    .scrollDisabled(selectedComments != nil)
                    .ignoresSafeArea()
                }
                topBar

                if let selection = selectedComments {
                    CommentsView(
                        videoID: selection.videoID,
                        title: selection.title,
                        onClose: {
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.9)) {
                                selectedComments = nil
                            }
                        }
                    )
                    .frame(maxWidth: .infinity)
                    // Fixed YouTube-style panel: no presentation detents or drag-to-resize.
                    // Extend through the bottom safe area while keeping its contents clear.
                    .frame(height: min(geometry.size.height * 0.65, 620) + geometry.safeAreaInsets.bottom)
                    .padding(.bottom, -geometry.safeAreaInsets.bottom)
                    .background(Color.black)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24))
                    .overlay(alignment: .top) {
                        UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.45), radius: 16, x: 0, y: -7)
                    .transition(.move(edge: .bottom))
                    .zIndex(5)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            pool.thresholdFraction = library.watchThresholdFraction
            pool.onMeaningfulPlayback = { [weak library] id in library?.markWatched(id) }
            if currentID == nil { currentID = UserDefaults.standard.string(forKey: "feedPosition") ?? library.feed.first?.id }
            if !library.feed.contains(where: { $0.id == currentID }) { currentID = library.feed.first?.id }
            activateCurrent()
        }
        .onDisappear { pool.pauseAll() }                       // leaving feed pauses playback
        .onChange(of: currentID) { _, new in
            if let new { UserDefaults.standard.set(new, forKey: "feedPosition") }
            activateCurrent()
        }
        .onChange(of: library.folderAccessReady) { _, ready in
            if ready { activateCurrent() }
        }
        .onChange(of: library.feed) { _, feed in
            if !feed.contains(where: { $0.id == currentID }) { pool.stopAll(); currentID = feed.first?.id }
        }
        .onChange(of: phase) { _, p in if p == .active, path.isEmpty { pool.resumeIfActive() } else if p != .active { pool.pauseAll() } }
    }

    private func activateCurrent() {
        // Wait for bookmark restoration before creating AVPlayers. A nil URL during
        // app launch is not a media decoding failure and must not leave playback idle.
        guard library.folderAccessReady,
              let id = currentID,
              let idx = library.feed.firstIndex(where: { $0.id == id }) else { return }
        let feed = library.feed
        var n: [(String, URL?)] = []
        if idx + 1 < feed.count { n.append((feed[idx + 1].id, library.url(forEntryKey: feed[idx + 1].entryKey))) }
        if idx > 0 { n.append((feed[idx - 1].id, library.url(forEntryKey: feed[idx - 1].entryKey))) }
        pool.activate(id: id, url: library.url(forEntryKey: feed[idx].entryKey), neighbours: n)
    }

    private var topBar: some View {
        VStack {
            HStack {
                Text("Shorts").font(.system(size: 22, weight: .bold, design: .rounded))
                Spacer()
                Button { path.append(Route.library) } label: {
                    Image(systemName: "square.stack.3d.up").font(.system(size: 20, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Library")
            }
            .foregroundStyle(.white).shadow(radius: 4)
            .padding(.horizontal, 16)
            Spacer()
        }
    }
}

private struct CommentsPresentation: Identifiable {
    let videoID: String
    let title: String
    var id: String { videoID }
}

struct ShortPage: View {
    let item: FeedItem
    let pool: PlayerPool
    let isActive: Bool
    let watched: Bool
    let openComments: () -> Void
    @State private var isScrubbing = false
    @State private var scrubPosition = 0.0

    private var progressBinding: Binding<Double> {
        Binding(
            get: { isScrubbing ? scrubPosition : (isActive ? pool.progress : 0) },
            set: { scrubPosition = $0 }
        )
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
            if let err = pool.failures[item.id] {
                ErrorCard(message: err)
            } else if item.isAudio {
                AudioArtwork(title: item.title)
                    .contentShape(Rectangle())
                    .onTapGesture { if isActive { pool.togglePause() } }
            } else if let p = pool.player(for: item.id) {
                PlayerLayerView(player: p)
                    .contentShape(Rectangle())
                    .onTapGesture { if isActive { pool.togglePause() } }
                    .transition(.opacity)
            } else {
                ThumbnailView(videoID: item.id).opacity(0.9)
            }
            if isActive && pool.isPaused {
                Image(systemName: "play.fill").font(.system(size: 64)).foregroundStyle(.white.opacity(0.85))
                    .frame(maxHeight: .infinity).allowsHitTesting(false)
                    .transition(.scale.combined(with: .opacity))
            }
            LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                .allowsHitTesting(false)
            overlay
        }
        .clipped()
    }

    private var overlay: some View {
        VStack(spacing: 0) {
            HStack {
                if watched { WatchedBadge().padding(.top, 104).padding(.leading, 14) }
                Spacer()
            }
            Spacer()
            HStack(alignment: .bottom, spacing: 12) {
                Text(item.title)
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    .lineLimit(2).multilineTextAlignment(.leading).shadow(radius: 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: openComments) {
                    VStack(spacing: 4) {
                        Image(systemName: "text.bubble.fill").font(.system(size: 28))
                        Text(item.hasComments ? "\(item.commentCount)" : "–").font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white).frame(width: 52).shadow(radius: 3)
                }
                .accessibilityLabel("Comments")
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
            Slider(value: progressBinding, in: 0...1, onEditingChanged: { editing in
                if editing {
                    isScrubbing = true
                    scrubPosition = pool.progress
                } else {
                    pool.seek(to: scrubPosition)
                    isScrubbing = false
                }
            })
            .tint(.white)
            .controlSize(.mini)
            .disabled(!isActive)
            .accessibilityLabel("Video progress")
            .padding(.horizontal, 12)
            .padding(.bottom, 34)   // above home indicator on iPhone 14 Pro
        }
    }
}

struct WatchedBadge: View {
    var body: some View {
        Label("WATCHED", systemImage: "checkmark.circle.fill")
            .font(.system(size: 11, weight: .bold)).tracking(0.8)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Theme.accent.opacity(0.7), lineWidth: 1))
            .foregroundStyle(.white)
    }
}

/// AVPlayerLayer host: portrait videos fill (light crop), landscape videos letterbox (no stretching).
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerUIView { let v = PlayerUIView(); v.set(player); return v }
    func updateUIView(_ v: PlayerUIView, context: Context) { v.set(player) }
    final class PlayerUIView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var pl: AVPlayerLayer { layer as! AVPlayerLayer }
        private var obs: NSKeyValueObservation?
        func set(_ p: AVPlayer) {
            guard pl.player !== p else { return }
            obs?.invalidate()
            obs = nil
            pl.player = p
            pl.videoGravity = .resizeAspectFill
            backgroundColor = .black
            guard let item = p.currentItem else { return }
            obs = item.observe(\.presentationSize, options: [.initial, .new]) { [weak self] item, _ in
                let size = item.presentationSize
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.pl.videoGravity = (size.width > size.height * 0.9) ? .resizeAspect : .resizeAspectFill
                }
            }
        }
    }
}

struct AudioArtwork: View {
    let title: String
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "waveform").font(.system(size: 80, weight: .light)).foregroundStyle(Theme.accent)
            Text(title).font(.headline).foregroundStyle(.white.opacity(0.8)).multilineTextAlignment(.center).padding(.horizontal, 40)
        }
    }
}

struct ErrorCard: View {
    let message: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.yellow)
            Text("Can't play this file").font(.headline)
            Text(message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Text("ShortsMix plays MP4/MOV/M4V with H.264 or HEVC video, and AAC/MP3/WAV/M4A audio.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }.padding(32)
    }
}

struct EmptyLibraryView: View {
    let open: () -> Void
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "play.rectangle.on.rectangle").font(.system(size: 56)).foregroundStyle(Theme.accent)
            Text("Your offline Shorts live here").font(.title3.bold())
            Text("Add the ShortsMix folder created by the downloader from the Files app.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Open Library", action: open).buttonStyle(.borderedProminent)
        }.padding(40)
    }
}
