import AVFoundation
import Combine
import MediaPlayer
import SwiftUI

enum VideoPlaybackOrder: String, CaseIterable {
    case sequential, loopOne, shuffle, pauseAtEnd

    var label: String {
        switch self {
        case .sequential: "顺序连播"
        case .loopOne: "循环本视频"
        case .shuffle: "随机连播"
        case .pauseAtEnd: "播放完暂停"
        }
    }

    var icon: String {
        switch self {
        case .sequential: "repeat"
        case .loopOne: "repeat.1"
        case .shuffle: "shuffle"
        case .pauseAtEnd: "pause.circle"
        }
    }

    var next: Self {
        switch self {
        case .sequential: .loopOne
        case .loopOne: .shuffle
        case .shuffle: .pauseAtEnd
        case .pauseAtEnd: .sequential
        }
    }
}

private struct AudioTrack: Decodable {
    let title: String
    let duration: Double?
    let lyrics: String?
}

private struct TrackList: Decodable { let tracks: [AudioTrack] }

private enum PlaybackAudioSession {
    private static let queue = DispatchQueue(label: "com.hemanager.playback.audio-session")
    // Only the playback that activated the session can deactivate it.
    private static var owner: UUID?

    static func activate(for id: UUID, mode: AVAudioSession.Mode, force: Bool = false) async throws {
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
            queue.async {
                if !force, owner == id {
                    completion.resume()
                    return
                }
                let session = AVAudioSession.sharedInstance()
                do {
                    try session.setCategory(.playback, mode: mode)
                    try session.setActive(true)
                    owner = id
                    completion.resume()
                } catch {
                    completion.resume(throwing: error)
                }
            }
        }
    }

    static func deactivate(for id: UUID) {
        queue.async {
            guard owner == id else { return }
            owner = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

@MainActor
private final class BackgroundProgressFlush {
    private var task = UIBackgroundTaskIdentifier.invalid

    init(shelf: Shelf, mediaID: Int) {
        task = UIApplication.shared.beginBackgroundTask(withName: "Save playback position") { [weak self] in
            self?.end()
        }
        guard task != .invalid else { return }
        Task {
            // Shelf waits for its pending writes for this work before the read.
            _ = try? await shelf.fetchMedia(mediaID)
            end()
        }
    }

    private func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

@MainActor
private final class Playback: ObservableObject {
    private static weak var nowPlayingOwner: Playback?

    let player = AVPlayer()
    @Published private(set) var tracks: [AudioTrack] = []
    @Published private(set) var selected = 0
    @Published private(set) var loading = true
    @Published private(set) var problem: String?
    @Published private(set) var isPaused = true
    @Published private(set) var isMuted = false
    @Published private(set) var completed = false

    var videoPlaybackOrder: VideoPlaybackOrder = .sequential

    private let sessionID = UUID()
    private var durations: [Double?] = []
    private var media: Media?
    private var shelf: Shelf?
    private var prefix: Double = 0
    private var periodic: Any?
    private var playerEvents = Set<AnyCancellable>()
    private var sessionEvents = Set<AnyCancellable>()
    private var generation = UUID()
    private var lastSaved: (seconds: Int, complete: Bool)?
    private var pendingSeek: (id: UUID, seconds: Double)?
    private var active = false
    private var pageActive = true
    private var wantsPlayback = false
    private var interrupted = false
    private var resumeAfterInterruption = false
    private var sessionNeedsReactivation = false
    private var remoteTargets: [(command: MPRemoteCommand, token: Any, wasEnabled: Bool)] = []
    private var artwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?

    private var track: AudioTrack? { tracks.indices.contains(selected) ? tracks[selected] : nil }
    var elapsed: Double {
        if let pendingSeek { return pendingSeek.seconds }
        let time = player.currentTime().seconds
        return time.isFinite ? max(0, time) : 0
    }
    var duration: Double {
        let itemDuration = player.currentItem?.duration.seconds ?? 0
        if itemDuration > 0, itemDuration < Double(Int.max) { return itemDuration }
        let known = media?.kind == .audio ? track?.duration ?? 0 : Double(media?.duration ?? 0)
        return (0..<Double(Int.max)).contains(known) ? known : 0
    }

    func isPrepared(for mediaID: Int) -> Bool {
        media?.id == mediaID && active && problem == nil
    }

    func setPageActive(_ isActive: Bool) {
        pageActive = isActive
        if !isActive {
            wantsPlayback = false
            resumeAfterInterruption = false
            player.pause()
            isPaused = true
            save(force: true)
            sessionNeedsReactivation = true
            publishNowPlaying()
        }
    }

    func prepare(_ media: Media, shelf: Shelf) async {
        stop()
        self.media = media
        self.shelf = shelf
        tracks = []
        durations = []
        selected = 0
        loading = true
        problem = nil
        let request = generation
        do {
            let current = try await shelf.fetchMedia(media.id, recordOpen: true)
            try validate(request)
            let resume = current.viewStatus == "viewed" ? 0 : max(0, current.progress)
            var index = 0
            var offset = Double(resume)
            if media.kind == .audio {
                let list = try await shelf.api.get(TrackList.self, "audio/\(media.id)/tracks")
                try validate(request)
                guard !list.tracks.isEmpty else { throw ServerError("这部作品没有可播放的音轨。") }
                tracks = list.tracks
                durations = tracks.map { ($0.duration ?? 0) > 0 ? $0.duration : nil }
                while offset > 0 && index < tracks.count - 1 {
                    let seconds = try await length(at: index, request: request)
                    if offset < seconds { break }
                    offset -= seconds
                    index += 1
                }
                installRemoteCommands()
                loadArtwork(media, shelf: shelf)
            }
            observeAudioSession()
            try validate(request)
            await play(index: index, offset: offset)
        } catch {
            report(error, request)
        }
    }

    func play(index: Int, offset: Double = 0) async {
        guard let media, media.kind != .audio || tracks.indices.contains(index) else { return }
        player.pause()
        save(force: true)
        clearPlayer()
        let request = UUID()
        generation = request
        selected = index
        problem = nil
        loading = true
        wantsPlayback = !interrupted && pageActive
        publishNowPlaying()
        do {
            var start: Double = 0
            if media.kind == .audio {
                for n in 0..<index { start += try await length(at: n, request: request) }
            }
            try validate(request)
            let asset = AVURLAsset(url: try stream(index))
            guard try await asset.load(.isPlayable) else { throw ServerError("系统播放器不支持此文件的编码。") }
            try validate(request)
            if pageActive {
                let mode: AVAudioSession.Mode = media.kind == .audio ? .default : .moviePlayback
                try await PlaybackAudioSession.activate(for: sessionID, mode: mode, force: sessionNeedsReactivation)
                try validate(request)
                sessionNeedsReactivation = false
            } else {
                sessionNeedsReactivation = true
            }
            let item = AVPlayerItem(asset: asset)
            prefix = start
            player.replaceCurrentItem(with: item)
            if offset > 0 {
                let gotThere = await player.seek(to: CMTime(seconds: offset, preferredTimescale: 600),
                                                 toleranceBefore: .zero, toleranceAfter: .zero)
                try validate(request)
                if !gotThere { throw ServerError("无法跳转到上次播放的位置。") }
            }
            observe(item, request: request)
            active = true
            loading = false
            if wantsPlayback && pageActive { player.play() }
            publishNowPlaying()
        } catch {
            report(error, request)
        }
    }

    func moveTrack(_ step: Int) {
        let target = selected + step
        guard active, tracks.indices.contains(target) else { return }
        let request = generation
        Task {
            guard request == generation else { return }
            await play(index: target)
        }
    }

    func resume() {
        guard !interrupted, pageActive else { return }
        wantsPlayback = true
        guard active else { return }
        let restart = completed || (duration > 0 && elapsed >= duration)
        if sessionNeedsReactivation {
            let request = generation
            let mode: AVAudioSession.Mode = media?.kind == .audio ? .default : .moviePlayback
            Task { [weak self] in
                guard let self else { return }
                try? await PlaybackAudioSession.activate(for: self.sessionID, mode: mode, force: true)
                guard self.generation == request, self.active, self.wantsPlayback, self.pageActive, !self.interrupted else { return }
                self.sessionNeedsReactivation = false
                if restart {
                    self.seek(to: 0, autoPlay: true)
                } else {
                    self.player.play()
                    self.publishNowPlaying()
                }
            }
            return
        }
        if restart {
            seek(to: 0, autoPlay: true)
            return
        }
        player.play()
        publishNowPlaying()
    }

    func pause() {
        wantsPlayback = false
        resumeAfterInterruption = false
        player.pause()
        isPaused = true
        save(force: true)
        publishNowPlaying()
    }

    func toggle() {
        if player.timeControlStatus == .paused { resume() }
        else { pause() }
    }

    func toggleMute() {
        let next = !isMuted
        player.isMuted = next
        isMuted = next
    }

    func setTemporarySpeedBoost(_ active: Bool) {
        if active {
            guard player.timeControlStatus != .paused else { return }
            player.rate = 2.0
        } else if player.rate > 0 {
            player.rate = player.defaultRate
        }
    }

    func seek(to seconds: Double, autoPlay: Bool = false) {
        guard active, seconds.isFinite else { return }
        let target = duration > 0 ? min(duration, max(0, seconds)) : max(0, seconds)
        let request = generation
        let id = UUID()
        pendingSeek = (id, target)
        completed = false
        Task {
            guard request == generation, pendingSeek?.id == id else { return }
            let success = await player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                                            toleranceBefore: .zero, toleranceAfter: .zero)
            guard request == generation, pendingSeek?.id == id else { return }
            pendingSeek = nil
            if success, autoPlay, wantsPlayback, pageActive, !interrupted { player.play() }
            if success { save(force: true) }
            publishNowPlaying()
        }
        publishNowPlaying()
    }

    func setRate(_ rate: Double) {
        player.defaultRate = Float(rate)
        if player.rate > 0 { player.rate = Float(rate) }
        publishNowPlaying()
    }

    func save(force: Bool = false, enteringBackground: Bool = false) {
        guard active, let item = player.currentItem, item.status == .readyToPlay, let media, let shelf else { return }
        let time = pendingSeek?.seconds ?? item.currentTime().seconds
        let total = prefix + time
        guard time.isFinite, time >= 0, total < Double(Int.max) else { return }
        // Integer progress must resolve to the new track even when its start lies between seconds.
        let position = max(Int(prefix.rounded(.up)), Int(total))
        if force || lastSaved?.seconds != position || lastSaved?.complete != completed {
            lastSaved = (position, completed)
            shelf.savePosition(media.id, position, status: completed ? "viewed" : "viewing")
            if enteringBackground || (force && UIApplication.shared.applicationState != .active) {
                _ = BackgroundProgressFlush(shelf: shelf, mediaID: media.id)
            }
        }
    }

    func stop() {
        player.pause()
        save(force: true)
        generation = UUID()
        clearPlayer()
        sessionEvents.removeAll()
        artworkTask?.cancel()
        artworkTask = nil
        artwork = nil
        removeRemoteCommands()
        interrupted = false
        resumeAfterInterruption = false
        sessionNeedsReactivation = false
        wantsPlayback = false
        media = nil
        shelf = nil
        PlaybackAudioSession.deactivate(for: sessionID)
    }

    private func clearPlayer() {
        active = false
        completed = false
        isPaused = true
        lastSaved = nil
        pendingSeek = nil
        if let periodic {
            player.removeTimeObserver(periodic)
            self.periodic = nil
        }
        playerEvents.removeAll()
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func observe(_ item: AVPlayerItem, request: UUID) {
        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                guard let self, self.generation == request else { return }
                if value == .failed {
                    self.report(ServerError("无法播放此文件，请检查网络和媒体编码。"), request)
                } else if value == .readyToPlay {
                    self.save()
                    self.publishNowPlaying()
                }
            }.store(in: &playerEvents)
        player.publisher(for: \.timeControlStatus, options: [.initial, .new])
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self, self.generation == request else { return }
                self.isPaused = state == .paused
                if state == .paused {
                    self.save(force: true)
                } else if state == .playing, self.completed, self.duration > 0, self.elapsed < self.duration {
                    self.completed = false
                }
                self.publishNowPlaying()
            }.store(in: &playerEvents)
        item.publisher(for: \.duration, options: [.new])
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.generation == request else { return }
                self.publishNowPlaying()
            }.store(in: &playerEvents)
        NotificationCenter.default.publisher(for: AVPlayerItem.timeJumpedNotification, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.generation == request, self.pendingSeek == nil else { return }
                if self.completed, self.duration > 0, self.elapsed < self.duration - 0.2 {
                    self.completed = false
                }
                self.save(force: true)
                self.publishNowPlaying()
            }.store(in: &playerEvents)
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.generation == request else { return }
                if self.media?.kind == .video, self.videoPlaybackOrder == .loopOne,
                   self.wantsPlayback, self.pageActive, !self.interrupted {
                    self.seek(to: 0, autoPlay: true)
                    return
                }
                self.completed = self.media?.kind != .audio || self.selected == self.tracks.count - 1
                self.wantsPlayback = false
                self.save(force: true)
                self.publishNowPlaying()
                if !self.completed { self.moveTrack(1) }
            }.store(in: &playerEvents)
        periodic = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 6, preferredTimescale: 1), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == request, self.pendingSeek == nil else { return }
                self.save()
                self.publishNowPlaying()
            }
        }
    }

    private func observeAudioSession() {
        let center = NotificationCenter.default
        center.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.handleInterruption($0) }
            .store(in: &sessionEvents)
        center.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notice in
                let value = notice.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                if value == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { self?.pause() }
            }.store(in: &sessionEvents)
    }

    private func handleInterruption(_ notice: Notification) {
        guard let raw = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }

        switch type {
        case .began:
            sessionNeedsReactivation = true
            let value = notice.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
            let reason = value.flatMap(AVAudioSession.InterruptionReason.init(rawValue:))
            if reason == .routeDisconnected {
                pause()
                return
            }
            guard !interrupted else { return }
            interrupted = true
            // AVPlayer can already be paused when the session posts this notification.
            let shouldResume = wantsPlayback
            pause()
            resumeAfterInterruption = shouldResume
        case .ended:
            interrupted = false
            let value = notice.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = resumeAfterInterruption && AVAudioSession.InterruptionOptions(rawValue: value).contains(.shouldResume)
            resumeAfterInterruption = false
            if shouldResume { resume() }
        @unknown default:
            break
        }
    }

    private func loadArtwork(_ media: Media, shelf: Shelf) {
        guard let cover = media.coverPath, !cover.isEmpty else { return }
        artworkTask = Task { [weak self] in
            guard let image = try? await shelf.cover(cover), !Task.isCancelled, let self else { return }
            self.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.publishNowPlaying()
        }
    }

    private func installRemoteCommands() {
        Self.nowPlayingOwner?.removeRemoteCommands()
        Self.nowPlayingOwner = self
        let center = MPRemoteCommandCenter.shared()
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.preferredIntervals = [15]
        register(center.playCommand) { playback, _ in playback.resume() }
        register(center.pauseCommand) { playback, _ in playback.pause() }
        register(center.togglePlayPauseCommand) { playback, _ in playback.toggle() }
        register(center.nextTrackCommand) { playback, _ in playback.moveTrack(1) }
        register(center.previousTrackCommand) { playback, _ in playback.moveTrack(-1) }
        register(center.skipForwardCommand) { playback, _ in playback.seek(to: playback.elapsed + 15) }
        register(center.skipBackwardCommand) { playback, _ in playback.seek(to: playback.elapsed - 15) }
        register(center.changePlaybackPositionCommand) { playback, event in
            if let event = event as? MPChangePlaybackPositionCommandEvent { playback.seek(to: event.positionTime) }
        }
    }

    private func register(_ command: MPRemoteCommand, action: @escaping @MainActor (Playback, MPRemoteCommandEvent) -> Void) {
        let token = command.addTarget { [weak self] event in
            guard self != nil else { return .noActionableNowPlayingItem }
            Task { @MainActor [weak self] in
                guard let self, Self.nowPlayingOwner === self, self.active else { return }
                action(self, event)
            }
            return .success
        }
        remoteTargets.append((command, token, command.isEnabled))
    }

    private func publishNowPlaying() {
        guard Self.nowPlayingOwner === self, let media else { return }
        let center = MPRemoteCommandCenter.shared()
        for target in remoteTargets { target.command.isEnabled = active }
        center.previousTrackCommand.isEnabled = active && selected > 0
        center.nextTrackCommand.isEnabled = active && selected + 1 < tracks.count
        center.changePlaybackPositionCommand.isEnabled = active && duration > 0

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track?.title ?? media.title,
            MPMediaItemPropertyAlbumTitle: media.title,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: player.timeControlStatus == .playing ? player.rate : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: player.defaultRate
        ]
        info[MPMediaItemPropertyArtist] = media.artist
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        info[MPMediaItemPropertyArtwork] = artwork
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func removeRemoteCommands() {
        for target in remoteTargets {
            target.command.removeTarget(target.token)
            target.command.isEnabled = target.wasEnabled
        }
        remoteTargets.removeAll()
        if Self.nowPlayingOwner === self {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            Self.nowPlayingOwner = nil
        }
    }

    private func validate(_ request: UUID) throws {
        try Task.checkCancellation()
        if generation != request { throw CancellationError() }
    }

    private func length(at index: Int, request: UUID) async throws -> Double {
        try validate(request)
        if let known = durations[index], known.isFinite { return known }
        let value = try await AVURLAsset(url: stream(index)).load(.duration).seconds
        try validate(request)
        guard value.isFinite, value > 0 else { throw ServerError("无法读取音轨时长。") }
        durations[index] = value
        return value
    }

    private func stream(_ index: Int) throws -> URL {
        guard let work = media, let shelf else { throw CancellationError() }
        let path = work.kind == .audio ? "audio/\(work.id)/track/\(index + 1)" : "mobile/stream/\(work.id)"
        return shelf.api.playbackURL(path)
    }

    private func report(_ error: Error, _ request: UUID) {
        guard request == generation, !Task.isCancelled, !(error is CancellationError) else { return }
        clearPlayer()
        loading = false
        problem = error.localizedDescription
        publishNowPlaying()
    }
}

struct PlayerView: View {
    let media: Media
    var isActive: Bool = true
    var positionText: String? = nil
    var safeInsets: EdgeInsets = .init()
    var onClose: (() -> Void)? = nil
    var onChromeChange: ((Bool) -> Void)? = nil
    var onVideoEnded: ((VideoPlaybackOrder) -> Void)? = nil

    @EnvironmentObject private var shelf: Shelf
    @Environment(\.scenePhase) private var phase
    @StateObject private var playback = Playback()
    @State private var attempt = 0

    init(
        media: Media,
        isActive: Bool = true,
        positionText: String? = nil,
        safeInsets: EdgeInsets = .init(),
        onClose: (() -> Void)? = nil,
        onChromeChange: ((Bool) -> Void)? = nil,
        onVideoEnded: ((VideoPlaybackOrder) -> Void)? = nil
    ) {
        self.media = media
        self.isActive = isActive
        self.positionText = positionText
        self.safeInsets = safeInsets
        self.onClose = onClose
        self.onChromeChange = onChromeChange
        self.onVideoEnded = onVideoEnded
    }

    var body: some View {
        Group {
            if media.kind == .audio {
                VStack(spacing: 0) {
                    AudioDeck(media: media, playback: playback) { attempt += 1 }
                    List(Array(playback.tracks.enumerated()), id: \.offset) { index, track in
                        Button {
                            Task { await playback.play(index: index) }
                        } label: {
                            HStack(spacing: 12) {
                                if index == playback.selected { Image(systemName: "waveform").foregroundStyle(Color.heAccent) }
                                else { Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary) }
                                Text(track.title).foregroundStyle(.primary)
                                Spacer()
                                if let duration = track.duration, duration > 0, duration < Double(Int.max) {
                                    Text(Int(duration).clockTime).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }.accessibilityIdentifier("track-\(index + 1)")
                    }.listStyle(.plain)
                }
            } else {
                VideoPlayerDeck(
                    playback: playback,
                    isActive: isActive,
                    positionText: positionText,
                    safeInsets: safeInsets,
                    onClose: onClose,
                    onChromeChange: onChromeChange,
                    onVideoEnded: onVideoEnded
                ) {
                    attempt += 1
                }
            }
        }
        .task(id: "\(media.id)/\(attempt)/\(isActive)") {
            playback.setPageActive(isActive)
            guard isActive else { return }
            if playback.isPrepared(for: media.id) {
                playback.resume()
            } else {
                await playback.prepare(media, shelf: shelf)
            }
        }
        .onChange(of: phase) { _, value in
            if value != .active { playback.save(force: true, enteringBackground: value == .background) }
        }
        .onDisappear { playback.stop() }
    }
}

private struct VideoPlayerDeck: View {
    private enum SeekDirection {
        case backward
        case forward
    }

    private struct SeekFeedback: Equatable {
        let id = UUID()
        let direction: SeekDirection
    }

    @ObservedObject var playback: Playback
    let isActive: Bool
    let positionText: String?
    let safeInsets: EdgeInsets
    let onClose: (() -> Void)?
    let onChromeChange: ((Bool) -> Void)?
    let onVideoEnded: ((VideoPlaybackOrder) -> Void)?
    let retry: () -> Void

    @ObservedObject private var orientation = OrientationLock.shared
    @Environment(\.dismiss) private var dismiss
    @AppStorage("videoPlaybackRate") private var rate = 1.0
    @AppStorage("videoPlaybackOrder") private var orderRaw = VideoPlaybackOrder.sequential.rawValue
    @State private var showControls = false
    @State private var scrubbing: Double?
    @State private var isSpeedBoosting = false
    @State private var seekIndicator: SeekFeedback?
    @State private var orderToast: String?
    @State private var autoHideTask: Task<Void, Never>?
    @State private var seekFeedbackTask: Task<Void, Never>?
    @State private var orderToastTask: Task<Void, Never>?

    private var playbackOrder: VideoPlaybackOrder {
        VideoPlaybackOrder(rawValue: orderRaw) ?? .sequential
    }

    private var effectiveChromeVisible: Bool { showControls || playback.problem != nil }

    var body: some View {
        ZStack {
            // Transparent: the immersive stage paints the black backdrop and fades it while the
            // video is pulled down, so only the picture itself travels with the finger.
            Color.clear

            VideoSurface(
                player: playback.player,
                onSingleTap: handleSingleTap,
                onDoubleTapLeft: { handleDoubleTapSeek(-10) },
                onDoubleTapRight: { handleDoubleTapSeek(10) },
                onDoubleTapCenter: handleCenterDoubleTap,
                onLongPressChanged: handleLongPressChanged
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            .accessibilityIdentifier("nativePlayer")

            if playback.loading && playback.problem == nil {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                    .allowsHitTesting(false)
            }

            if let error = playback.problem {
                RetryView(message: error, action: retry)
                    .padding(safeInsets)
                    .preferredColorScheme(.dark)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.ignoresSafeArea())
            }

            seekFeedbackOverlay

            if isSpeedBoosting {
                VStack {
                    HStack(spacing: 6) {
                        Image(systemName: "forward.fill")
                            .font(.caption.weight(.bold))
                        Text("2× 倍速播放中")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.62), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
                    .padding(.top, safeInsets.top + 14)
                    Spacer()
                }
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                .allowsHitTesting(false)
            } else if let orderToast {
                VStack {
                    Label(orderToast, systemImage: playbackOrder.icon)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.65), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
                        .padding(.top, safeInsets.top + 14)
                    Spacer()
                }
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                if effectiveChromeVisible {
                    topOverlay
                        .transition(.opacity)
                }
                Spacer(minLength: 0)
                if showControls && !playback.loading && playback.problem == nil {
                    bottomOverlay
                        .transition(.opacity)
                }
            }

            if showControls && !playback.loading && playback.problem == nil {
                Button {
                    playback.toggle()
                    if playback.isPaused {
                        cancelAutoHide()
                    } else {
                        scheduleAutoHide()
                    }
                } label: {
                    Image(systemName: playback.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                        .offset(x: playback.isPaused ? 2 : 0)
                        .frame(width: 56, height: 56)
                        .background(.black.opacity(0.5), in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                }
                .accessibilityLabel(playback.isPaused ? "播放" : "暂停")
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onChange(of: proxy.size, initial: true) { _, _ in
                        orientation.syncFromCurrentScene()
                    }
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .onChange(of: rate, initial: true) { _, newRate in
            playback.setRate(newRate)
        }
        .onChange(of: playbackOrder, initial: true) { _, order in
            playback.videoPlaybackOrder = order
        }
        .onChange(of: effectiveChromeVisible, initial: true) { _, visible in
            if isActive { onChromeChange?(visible) }
        }
        .onChange(of: isActive) { _, active in
            if active {
                onChromeChange?(effectiveChromeVisible)
                if showControls { scheduleAutoHide() }
            } else {
                cancelAutoHide()
                endSpeedBoost()
                scrubbing = nil
            }
        }
        .onChange(of: playback.isPaused) { _, paused in
            if paused {
                cancelAutoHide()
                endSpeedBoost()
            } else if showControls {
                scheduleAutoHide()
            }
        }
        .onChange(of: playback.completed) { _, completed in
            guard completed && isActive else { return }
            if playbackOrder != .pauseAtEnd, playbackOrder != .loopOne, let onVideoEnded {
                onVideoEnded(playbackOrder)
            } else {
                withAnimation(.easeInOut(duration: 0.25)) { showControls = true }
                cancelAutoHide()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            orientation.syncFromCurrentScene()
        }
        .onDisappear {
            cancelAutoHide()
            seekFeedbackTask?.cancel()
            seekFeedbackTask = nil
            orderToastTask?.cancel()
            orderToastTask = nil
            endSpeedBoost()
        }
    }

    private var topOverlay: some View {
        HStack(spacing: 10) {
            Button(action: handleBackButton) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(.black.opacity(0.48), in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
            }
            .accessibilityIdentifier("closeViewer")
            .accessibilityLabel("返回")

            if showControls, let positionText, !positionText.isEmpty {
                Text(positionText)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(.black.opacity(0.45), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
            }

            Spacer()
        }
        .padding(.leading, safeInsets.leading + 16)
        .padding(.trailing, safeInsets.trailing + 16)
        .padding(.top, safeInsets.top + 10)
        .padding(.bottom, 16)
        .background {
            if showControls && playback.problem == nil {
                LinearGradient(
                    colors: [.black.opacity(0.62), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(edges: [.top, .horizontal])
            }
        }
    }

    private var bottomOverlay: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let elapsed = playback.elapsed
            let length = playback.duration
            let position = min(max(length, 0), max(0, scrubbing ?? elapsed))

            VStack(spacing: 6) {
                VideoScrubber(
                    value: position,
                    duration: length,
                    isScrubbing: scrubbing != nil,
                    onChanged: { target in
                        cancelAutoHide()
                        scrubbing = target
                    },
                    onEnded: { target in
                        playback.seek(to: target)
                        playback.save(force: true)
                        scrubbing = nil
                        scheduleAutoHide()
                    }
                )

                HStack(spacing: 6) {
                    Text("\(Int(position).clockTime) / \(Int(length).clockTime)")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.92))

                    Spacer()

                    Button {
                        let nextOrder = playbackOrder.next
                        playback.videoPlaybackOrder = nextOrder
                        orderRaw = nextOrder.rawValue
                        orderToastTask?.cancel()
                        withAnimation(.easeOut(duration: 0.16)) { orderToast = nextOrder.label }
                        orderToastTask = Task {
                            try? await Task.sleep(for: .milliseconds(1200))
                            guard !Task.isCancelled else { return }
                            withAnimation(.easeIn(duration: 0.22)) { orderToast = nil }
                        }
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: playbackOrder.icon)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("video-order-toggle")
                    .accessibilityLabel("播放顺序")
                    .accessibilityValue(playbackOrder.label)

                    Button {
                        playback.toggleMute()
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("静音")
                    .accessibilityValue(playback.isMuted ? "已开启" : "已关闭")

                    Menu {
                        ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { speed in
                            Button {
                                rate = speed
                                scheduleAutoHide()
                            } label: {
                                if rate == speed {
                                    Label("\(speed.formatted())×", systemImage: "checkmark")
                                } else {
                                    Text("\(speed.formatted())×")
                                }
                            }
                        }
                    } label: {
                        Text("\(rate.formatted())×")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .frame(minWidth: 40, minHeight: 36)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("播放速度")

                    Button {
                        orientation.toggleLandscape()
                        scheduleAutoHide()
                    } label: {
                        Image(systemName: orientation.isLandscape
                            ? "arrow.down.right.and.arrow.up.left"
                            : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("video-fullscreen-toggle")
                    .accessibilityLabel(orientation.isLandscape ? "退出横屏" : "横屏全屏")
                }
            }
            .padding(.leading, safeInsets.leading + 16)
            .padding(.trailing, safeInsets.trailing + 16)
            .padding(.top, 20)
            .padding(.bottom, safeInsets.bottom + 12)
            .background {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.75)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(edges: [.bottom, .horizontal])
            }
        }
    }

    private var seekFeedbackOverlay: some View {
        HStack {
            Group {
                if seekIndicator?.direction == .backward {
                    seekBadge(icon: "gobackward.10", text: "-10 秒")
                }
            }
            .frame(maxWidth: .infinity)

            Spacer()
                .frame(maxWidth: .infinity)

            Group {
                if seekIndicator?.direction == .forward {
                    seekBadge(icon: "goforward.10", text: "+10 秒")
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.leading, safeInsets.leading + 16)
        .padding(.trailing, safeInsets.trailing + 16)
        .allowsHitTesting(false)
    }

    private func seekBadge(icon: String, text: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 22, weight: .semibold))
            Text(text)
                .font(.caption.weight(.semibold).monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.black.opacity(0.58), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }

    private func handleBackButton() {
        if orientation.isLandscape {
            orientation.exitLandscapeToPortrait()
        } else if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    private func handleSingleTap() {
        withAnimation(.easeInOut(duration: 0.22)) {
            showControls.toggle()
        }
        if showControls {
            scheduleAutoHide()
        } else {
            cancelAutoHide()
        }
    }

    private func handleDoubleTapSeek(_ delta: Double) {
        guard !playback.loading, playback.problem == nil else { return }
        let base = scrubbing ?? playback.elapsed
        playback.seek(to: base + delta)
        showSeekIndicator(delta < 0 ? .backward : .forward)
        if showControls { scheduleAutoHide() }
    }

    private func handleCenterDoubleTap() {
        guard !playback.loading, playback.problem == nil else { return }
        playback.toggle()
        if playback.isPaused {
            cancelAutoHide()
        } else if showControls {
            scheduleAutoHide()
        }
    }

    private func handleLongPressChanged(_ pressing: Bool) {
        if pressing {
            guard !playback.loading, playback.problem == nil, !playback.isPaused else { return }
            playback.setTemporarySpeedBoost(true)
            withAnimation(.easeInOut(duration: 0.16)) { isSpeedBoosting = true }
        } else {
            endSpeedBoost()
        }
    }

    private func endSpeedBoost() {
        guard isSpeedBoosting else { return }
        playback.setTemporarySpeedBoost(false)
        withAnimation(.easeInOut(duration: 0.16)) { isSpeedBoosting = false }
    }

    private func showSeekIndicator(_ direction: SeekDirection) {
        seekFeedbackTask?.cancel()
        let feedback = SeekFeedback(direction: direction)
        withAnimation(.easeOut(duration: 0.12)) {
            seekIndicator = feedback
        }
        seekFeedbackTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, seekIndicator?.id == feedback.id else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                seekIndicator = nil
            }
        }
    }

    private func scheduleAutoHide() {
        autoHideTask?.cancel()
        guard showControls, !playback.isPaused, scrubbing == nil, playback.problem == nil, isActive else { return }
        autoHideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, showControls, !playback.isPaused, scrubbing == nil, playback.problem == nil else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                showControls = false
            }
        }
    }

    private func cancelAutoHide() {
        autoHideTask?.cancel()
        autoHideTask = nil
    }
}

private struct VideoScrubber: View {
    let value: Double
    let duration: Double
    let isScrubbing: Bool
    let onChanged: (Double) -> Void
    let onEnded: (Double) -> Void

    @State private var dragging = false

    private var progress: CGFloat {
        guard duration > 0 else { return 0 }
        return CGFloat(min(1, max(0, value / duration)))
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let active = dragging || isScrubbing
            let trackHeight: CGFloat = active ? 7 : 4
            let knobSize: CGFloat = active ? 16 : 12
            let fillWidth = width * progress
            let knobOffset = min(max(0, fillWidth - knobSize / 2), max(0, width - knobSize))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.3))
                    .frame(height: trackHeight)
                Capsule()
                    .fill(.white)
                    .frame(width: max(0, fillWidth), height: trackHeight)
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .frame(width: knobSize, height: knobSize)
                    .offset(x: knobOffset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard duration > 0 else { return }
                        if !dragging {
                            withAnimation(.easeOut(duration: 0.12)) { dragging = true }
                        }
                        let ratio = min(1, max(0, gesture.location.x / width))
                        onChanged(Double(ratio) * duration)
                    }
                    .onEnded { gesture in
                        guard duration > 0 else { return }
                        let ratio = min(1, max(0, gesture.location.x / width))
                        let target = Double(ratio) * duration
                        withAnimation(.easeOut(duration: 0.15)) { dragging = false }
                        onEnded(target)
                    }
            )
        }
        .frame(height: 32)
        .opacity(duration > 0 ? 1 : 0.45)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("视频进度")
        .accessibilityValue(Int(value).clockTime)
        .accessibilityAdjustableAction { direction in
            guard duration > 0 else { return }
            let step = max(5, duration * 0.05)
            switch direction {
            case .increment:
                onEnded(min(duration, value + step))
            case .decrement:
                onEnded(max(0, value - step))
            @unknown default:
                break
            }
        }
    }
}

private struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer
    let onSingleTap: () -> Void
    let onDoubleTapLeft: () -> Void
    let onDoubleTapRight: () -> Void
    let onDoubleTapCenter: () -> Void
    let onLongPressChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(surface: self) }

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.backgroundColor = .clear
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.cancelsTouchesInView = false
        doubleTap.delaysTouchesBegan = false

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        singleTap.cancelsTouchesInView = false
        singleTap.delaysTouchesBegan = false

        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        longPress.allowableMovement = 12
        longPress.cancelsTouchesInView = false
        longPress.delaysTouchesBegan = false

        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(singleTap)
        view.addGestureRecognizer(longPress)
        return view
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        context.coordinator.surface = self
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        if uiView.playerLayer.videoGravity != .resizeAspect {
            uiView.playerLayer.videoGravity = .resizeAspect
        }
    }

    final class PlayerLayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }

        var playerLayer: AVPlayerLayer {
            layer as! AVPlayerLayer
        }
    }

    final class Coordinator: NSObject {
        var surface: VideoSurface

        init(surface: VideoSurface) {
            self.surface = surface
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            surface.onSingleTap()
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let view = gesture.view, view.bounds.width > 0 else { return }
            let fraction = gesture.location(in: view).x / view.bounds.width
            if fraction < 0.35 {
                surface.onDoubleTapLeft()
            } else if fraction > 0.65 {
                surface.onDoubleTapRight()
            } else {
                surface.onDoubleTapCenter()
            }
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began:
                surface.onLongPressChanged(true)
            case .ended, .cancelled, .failed:
                surface.onLongPressChanged(false)
            default:
                break
            }
        }
    }
}

private struct AudioDeck: View {
    let media: Media
    @ObservedObject var playback: Playback
    let retry: () -> Void
    @State private var scrubbing: Double?
    @State private var showLyrics = false
    @AppStorage("listeningRate") private var rate = 1.0
    @Environment(\.verticalSizeClass) private var size
    private var track: AudioTrack? { playback.tracks.indices.contains(playback.selected) ? playback.tracks[playback.selected] : nil }

    var body: some View {
        VStack(spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                Cover(name: media.coverPath, kind: .audio)
                    .frame(width: size == .compact ? 52 : 83, height: size == .compact ? 52 : 83)
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 5) {
                    Label("音轨 \(playback.selected + 1) / \(playback.tracks.count)", systemImage: "waveform")
                        .font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.8))
                    Text(track?.title ?? media.title).font(.title3.bold()).lineLimit(2)
                    if let artist = media.artist { Text(artist).font(.caption) }
                }
                Spacer()
            }
            if let problem = playback.problem { RetryView(message: problem, action: retry) }
            else if playback.loading { ProgressView().tint(.white) }
            else {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    let elapsed = playback.elapsed
                    let length = playback.duration
                    let position = min(length, scrubbing ?? elapsed)
                    VStack(spacing: 5) {
                        Slider(value: Binding(get: { position }, set: { scrubbing = $0 }), in: 0...max(1, length)) { editing in
                            if !editing, let target = scrubbing {
                                playback.seek(to: target)
                                scrubbing = nil
                            }
                        }.disabled(length <= 0).tint(.white).accessibilityLabel("音轨进度")
                        HStack {
                            Text(Int(position).clockTime)
                            Spacer()
                            Text(Int(length).clockTime)
                        }.font(.caption.monospacedDigit())
                        HStack(spacing: 0) {
                            Menu { ForEach([0.75, 1, 1.25, 1.5, 2], id: \.self) { speed in
                                Button("\(speed.formatted())×") { rate = speed }
                            } } label: {
                                Text("\(rate.formatted())×")
                                    .font(.callout.bold())
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }.accessibilityLabel("播放速度")
                            if playback.tracks.count > 1 {
                                control("上一音轨", icon: "backward.end.fill") { playback.moveTrack(-1) }
                                    .disabled(playback.selected == 0)
                            }
                            control("后退十五秒", icon: "gobackward.15") { playback.seek(to: elapsed - 15) }
                            control(playback.isPaused ? "播放音轨" : "暂停音轨",
                                    icon: playback.isPaused ? "play.circle.fill" : "pause.circle.fill", size: 42) {
                                playback.toggle()
                            }
                            control("前进十五秒", icon: "goforward.15") { playback.seek(to: elapsed + 15) }
                                .disabled(length <= 0)
                            if playback.tracks.count > 1 {
                                control("下一音轨", icon: "forward.end.fill") { playback.moveTrack(1) }
                                    .disabled(playback.selected == playback.tracks.count - 1)
                            }
                            control("字幕", icon: "text.quote") { showLyrics = true }.disabled(track?.lyrics == nil)
                        }.font(.title3)
                    }
                }
            }
        }.padding(.horizontal, 12).padding(.vertical, size == .compact ? 7 : 16).foregroundStyle(.white)
            .background(LinearGradient(colors: [MediaKind.audio.ink, Color(red: 0.17, green: 0.14, blue: 0.24)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .onChange(of: rate, initial: true) { _, rate in playback.setRate(rate) }
            .onChange(of: playback.selected) { _, _ in scrubbing = nil }
            .sheet(isPresented: $showLyrics) { TrackLyrics(media: media, playback: playback) }
    }

    private func control(_ label: String, icon: String, size: CGFloat = 19, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size)).frame(maxWidth: .infinity, minHeight: 44)
        }.accessibilityLabel(label)
    }
}

private struct TrackLyrics: View {
    struct Line: Decodable { let t: Double; let text: String }
    struct Lyrics: Decodable { let lines: [Line] }
    let media: Media
    @ObservedObject var playback: Playback
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @AppStorage("autoScrollLyrics") private var autoScroll = true
    @State private var lines: [Line]?
    @State private var problem: String?
    @State private var retry = 0
    var body: some View {
        NavigationStack {
            Group {
                if let problem { RetryView(message: problem) { retry += 1 } }
                else if let lines, !lines.isEmpty {
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        let active = activeLine(in: lines)
                        ScrollViewReader { scroll in
                            List(lines.indices, id: \.self) { index in
                                let line = lines[index]
                                Button {
                                    playback.seek(to: line.t)
                                } label: {
                                    HStack(alignment: .top) {
                                        Text(Int(line.t).clockTime).font(.caption.monospacedDigit()).foregroundStyle(Color.heAccent)
                                        Text(line.text)
                                            .fontWeight(active == index ? .semibold : .regular)
                                            .foregroundStyle(active == index ? Color.heAccent : .primary)
                                    }
                                }
                                .listRowBackground(active == index ? Color.heAccent.opacity(0.12) : Color.clear)
                                .accessibilityAddTraits(active == index ? .isSelected : [])
                                .id(index)
                            }
                            .listStyle(.plain)
                            .onChange(of: active, initial: true) { _, index in
                                if autoScroll, let index { withAnimation { scroll.scrollTo(index, anchor: .center) } }
                            }
                            .onChange(of: autoScroll) { _, enabled in
                                if enabled, let active { withAnimation { scroll.scrollTo(active, anchor: .center) } }
                            }
                        }
                    }
                } else if lines != nil { ContentUnavailableView("这条音轨没有字幕", systemImage: "text.quote") }
                else { ProgressView() }
            }.navigationTitle("音轨字幕").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { autoScroll.toggle() } label: {
                            Image(systemName: autoScroll ? "arrow.down.to.line.compact" : "pause")
                        }.accessibilityLabel("自动滚动").accessibilityValue(autoScroll ? "已开启" : "已关闭")
                    }
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                }
                .task(id: "\(retry)/\(playback.selected)") {
                    problem = nil
                    lines = nil
                    do {
                        let result = try await shelf.api.get(Lyrics.self, "audio/\(media.id)/track/\(playback.selected + 1)/lyrics")
                        try Task.checkCancellation()
                        lines = result.lines.filter { (0..<Double(Int.max)).contains($0.t) }.sorted { $0.t < $1.t }
                    } catch {
                        if !Task.isCancelled { problem = error.localizedDescription }
                    }
                }
        }
    }

    private func activeLine(in lines: [Line]) -> Int? {
        let time = playback.elapsed
        var low = 0
        var high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].t <= time { low = middle + 1 }
            else { high = middle }
        }
        return low > 0 ? low - 1 : nil
    }
}
