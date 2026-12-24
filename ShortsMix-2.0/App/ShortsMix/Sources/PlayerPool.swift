import AVFoundation
import Observation
import UIKit

/// Keeps at most 3 AVPlayers alive (previous, current, next). Exactly one ever plays.
@MainActor @Observable
final class PlayerPool {
    private(set) var players: [String: AVPlayer] = [:]
    private(set) var activeID: String?
    private(set) var failures: [String: String] = [:]
    var isPaused = false
    var progress: Double = 0
    private var timeObserver: Any?
    private var observedPlayer: AVPlayer?
    private var endObservers: [String: NSObjectProtocol] = [:]
    private var statusObs: [String: NSKeyValueObservation] = [:]
    private var playedSeconds: Double = 0
    private var lastTime: Double = 0
    var onMeaningfulPlayback: ((String) -> Void)?
    var thresholdFraction: Double = 0.6
    private var center: [NSObjectProtocol] = []

    init() {
        let nc = NotificationCenter.default
        center.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            Task { @MainActor in self?.resumeIfActive() }
        })
        center.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.pauseAll() }
        })
        center.append(nc.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.trim(keep: [self?.activeID].compactMap { $0 }) }
        })
    }

    func player(for id: String) -> AVPlayer? { players[id] }

    /// Called whenever the visible page changes.
    func activate(id: String, url: URL?, neighbours: [(String, URL?)]) {
        // 1. Pause everything else immediately.
        for (key, player) in players where key != id { player.pause() }
        activeID = id
        isPaused = false
        progress = 0
        playedSeconds = 0
        lastTime = 0
        failures[id] = nil

        // 2. Validate the current file before constructing AVPlayer. A missing
        // bookmark/file should show an error card, not leave a blank player page.
        if let url {
            ensure(id, url)
        } else {
            failures[id] = "The video file is unavailable. Re-add or rescan its folder in ShortsMix."
        }
        // Preload adjacent files only when their URLs are valid and readable.
        for (neighbourID, neighbourURL) in neighbours {
            if let neighbourURL { ensure(neighbourID, neighbourURL) }
        }
        trim(keep: [id] + neighbours.map(\.0))
        // 3. play current
        guard let p = players[id] else { return }
        p.isMuted = false
        attachTimeObserver(to: p, id: id)
        p.play()
    }

    private func ensure(_ id: String, _ url: URL) {
        guard players[id] == nil else { return }
        guard url.isFileURL,
              FileManager.default.fileExists(atPath: url.path),
              FileManager.default.isReadableFile(atPath: url.path) else {
            failures[id] = "The file is missing or cannot be read. Rescan the imported folder."
            return
        }
        failures[id] = nil
        let item = AVPlayerItem(asset: AVURLAsset(url: url))
        item.preferredForwardBufferDuration = 4
        let p = AVPlayer(playerItem: item)
        p.automaticallyWaitsToMinimizeStalling = false
        p.actionAtItemEnd = .none
        players[id] = p
        endObservers[id] = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak p] _ in
            p?.seek(to: .zero); p?.play()            // Shorts loop
        }
        statusObs[id] = item.observe(\.status) { [weak self] it, _ in
            guard it.status == .failed else { return }
            let msg = (it.error as NSError?)?.localizedDescription ?? "This file can't be played."
            Task { @MainActor in self?.failures[id] = msg }
        }
        // Do not preroll every neighbouring player: AVFoundation can prepare the
        // active item on demand, while avoiding unnecessary simultaneous decode work.
    }

    private func trim(keep: [String]) {
        // Snapshot keys before mutating the dictionary. Iterating players.keys while
        // deleting entries from players can invalidate the dictionary iteration.
        let idsToRemove = players.keys.filter { !keep.contains($0) }
        for id in idsToRemove {
            guard let player = players[id] else { continue }
            player.pause()
            if observedPlayer === player { detachTimeObserver() }
            player.replaceCurrentItem(with: nil)
            players[id] = nil
            if let observer = endObservers.removeValue(forKey: id) {
                NotificationCenter.default.removeObserver(observer)
            }
            statusObs.removeValue(forKey: id)?.invalidate()
            failures[id] = nil
        }
    }

    private func attachTimeObserver(to p: AVPlayer, id: String) {
        detachTimeObserver()
        observedPlayer = p
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            Task { @MainActor in self?.tick(t.seconds, player: p, id: id) }
        }
    }
    private func detachTimeObserver() {
        if let o = timeObserver { observedPlayer?.removeTimeObserver(o) }
        timeObserver = nil; observedPlayer = nil
    }

    private func tick(_ t: Double, player p: AVPlayer, id: String) {
        guard id == activeID else { return }
        let dur = p.currentItem?.duration.seconds ?? 0
        if dur.isFinite, dur > 0 { progress = min(1, t / dur) }
        // count only real forward playback (ignores seeks/loops), then mark watched once
        let dt = t - lastTime; lastTime = t
        if p.rate > 0, dt > 0, dt < 1 { playedSeconds += dt }
        if dur.isFinite, dur > 0, playedSeconds >= min(dur * thresholdFraction, max(dur - 0.5, 1)) {
            onMeaningfulPlayback?(id)
        }
    }

    func togglePause() {
        guard let id = activeID, let p = players[id] else { return }
        if p.rate > 0 { p.pause(); isPaused = true } else { p.play(); isPaused = false }
    }

    /// Seek the active Short to a normalized position (0...1) without changing
    /// its current paused/playing state.
    func seek(to fraction: Double) {
        guard let id = activeID,
              let player = players[id],
              let item = player.currentItem else { return }
        let duration = item.duration.seconds
        guard duration.isFinite, duration > 0 else { return }
        let value = min(1, max(0, fraction))
        let target = CMTime(seconds: duration * value, preferredTimescale: 600)
        progress = value
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }
    func pauseAll() { players.values.forEach { $0.pause() } }
    func resumeIfActive() { if let id = activeID, !isPaused { players[id]?.play() } }
    func stopAll() {
        pauseAll()
        detachTimeObserver()
        trim(keep: [])
        activeID = nil
        isPaused = false
    }
}
