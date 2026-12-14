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

struct AudioTrack: Decodable {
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
final class Playback: ObservableObject {
    private static weak var nowPlayingOwner: Playback?

    let player = AVPlayer()
    @Published private(set) var currentMedia: Media?
    @Published private(set) var tracks: [AudioTrack] = []
    @Published private(set) var selected = 0
    @Published private(set) var loading = true
    @Published private(set) var isBuffering = false
    @Published private(set) var problem: String?
    @Published private(set) var isPaused = true
    @Published private(set) var isMuted = false
    @Published private(set) var completed = false
    @Published private(set) var audioOptions: [EmbeddedMediaOption] = []
    @Published private(set) var subtitleOptions: [EmbeddedMediaOption] = []

    var videoPlaybackOrder: VideoPlaybackOrder = .sequential
    var pauseAtEndOnce = false

    private let sessionID = UUID()
    private var durations: [Double?] = []
    private var media: Media? {
        didSet { currentMedia = media }
    }
    private var shelf: Shelf?
    private var videoURL: URL?
    private var prefix: Double = 0
    private var periodic: Any?
    private var viewing: ViewingTracker?
    private var viewingTimer: Task<Void, Never>?
    private var lastRate = 1.0

    func suspendViewing() { viewing?.interrupt() }

    private func sampleViewing(final: Bool = false) {
        guard let viewing else { return }
        guard pageActive, active, pendingSeek == nil, UIApplication.shared.applicationState == .active,
              final || player.timeControlStatus == .playing else {
            viewing.interrupt()
            return
        }
        let speed = Double(player.rate)
        if speed > 0 { lastRate = speed }
        viewing.video(seconds: elapsed, length: duration, rate: lastRate)
    }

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
    private var mediaGroupsTask: Task<Void, Never>?
    private var audibleGroup: AVMediaSelectionGroup?
    private var legibleGroup: AVMediaSelectionGroup?

    private var kind: MediaKind? { videoURL == nil ? media?.kind : .video }
    private var track: AudioTrack? { tracks.indices.contains(selected) ? tracks[selected] : nil }
    var currentTrackTitle: String {
        track?.title ?? currentMedia?.title ?? ""
    }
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
    var bufferedDuration: Double {
        guard let ranges = player.currentItem?.loadedTimeRanges else { return 0 }
        let current = elapsed
        var best: Double = 0
        for value in ranges {
            let range = value.timeRangeValue
            let start = range.start.seconds
            let end = start + range.duration.seconds
            guard start.isFinite, end.isFinite else { continue }
            if start <= current + 1.0 && end > best {
                best = end
            }
        }
        return best
    }

    func isPrepared(for mediaID: Int) -> Bool {
        media?.id == mediaID && active && problem == nil
    }

    func isPrepared(for url: URL) -> Bool {
        videoURL == url && active && problem == nil
    }

    func setPageActive(_ isActive: Bool) {
        pageActive = isActive
        if !isActive {
            suspendViewing()
            wantsPlayback = false
            resumeAfterInterruption = false
            player.pause()
            isPaused = true
            isBuffering = false
            save(force: true)
            sessionNeedsReactivation = true
            publishNowPlaying()
        }
    }

    func prepare(_ media: Media, shelf: Shelf) async {
        stop()
        self.media = media
        self.shelf = shelf
        if media.kind == .video {
            viewing = ViewingTracker(api: shelf.api, id: media.id, manga: false)
            viewingTimer = Task { [weak self] in
                while !Task.isCancelled {
                    guard self != nil else { return }
                    self?.sampleViewing()
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        }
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

    func prepareVideo(at url: URL) async {
        stop()
        videoURL = url
        observeAudioSession()
        await play(index: 0)
    }

    func play(index: Int, offset: Double = 0) async {
        guard media != nil || videoURL != nil else { return }
        let kind = kind
        guard kind != .audio || tracks.indices.contains(index) else { return }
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
            if kind == .audio {
                for n in 0..<index { start += try await length(at: n, request: request) }
            }
            try validate(request)
            let asset = AVURLAsset(url: try stream(index))
            guard try await asset.load(.isPlayable) else { throw ServerError("系统播放器不支持此文件的编码。") }
            try validate(request)
            if pageActive {
                let mode: AVAudioSession.Mode = kind == .audio ? .default : .moviePlayback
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
            if kind == .video {
                inspectMediaSelectionGroups(item: item, request: request)
            }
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

    func selectAudioOption(_ optionIndex: Int) {
        guard let item = player.currentItem, let group = audibleGroup,
              group.options.indices.contains(optionIndex) else { return }
        item.select(group.options[optionIndex], in: group)
        refreshSelectionLists(item: item)
    }

    func selectSubtitleOption(_ optionIndex: Int?) {
        guard let item = player.currentItem, let group = legibleGroup else { return }
        if let optionIndex, group.options.indices.contains(optionIndex) {
            item.select(group.options[optionIndex], in: group)
        } else {
            item.select(nil, in: group)
        }
        refreshSelectionLists(item: item)
    }

    func resume() {
        guard !interrupted, pageActive else { return }
        wantsPlayback = true
        guard active else { return }
        let restart = completed || (duration > 0 && elapsed >= duration)
        if sessionNeedsReactivation {
            let request = generation
            let mode: AVAudioSession.Mode = kind == .audio ? .default : .moviePlayback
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
        isBuffering = false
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
        suspendViewing()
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
        viewingTimer?.cancel()
        viewingTimer = nil
        suspendViewing()
        viewing = nil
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
        videoURL = nil
        PlaybackAudioSession.deactivate(for: sessionID)
    }

    private func clearPlayer() {
        active = false
        completed = false
        isPaused = true
        isBuffering = false
        lastSaved = nil
        pendingSeek = nil
        mediaGroupsTask?.cancel()
        mediaGroupsTask = nil
        audibleGroup = nil
        legibleGroup = nil
        audioOptions = []
        subtitleOptions = []
        if let periodic {
            player.removeTimeObserver(periodic)
            self.periodic = nil
        }
        playerEvents.removeAll()
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func inspectMediaSelectionGroups(item: AVPlayerItem, request: UUID) {
        mediaGroupsTask?.cancel()
        let asset = item.asset
        mediaGroupsTask = Task { [weak self] in
            let audible = try? await asset.loadMediaSelectionGroup(for: .audible)
            let legible = try? await asset.loadMediaSelectionGroup(for: .legible)
            guard !Task.isCancelled, let self, self.generation == request else { return }
            self.audibleGroup = audible
            self.legibleGroup = legible
            self.refreshSelectionLists(item: item)
        }
    }

    private func refreshSelectionLists(item: AVPlayerItem) {
        if let audibleGroup, audibleGroup.options.count > 1 {
            let current = item.currentMediaSelection.selectedMediaOption(in: audibleGroup)
            audioOptions = audibleGroup.options.enumerated().map { idx, opt in
                EmbeddedMediaOption(
                    id: "audio-\(idx)",
                    title: opt.displayName,
                    isSelected: opt == current,
                    optionIndex: idx
                )
            }
        } else {
            audioOptions = []
        }

        if let legibleGroup, !legibleGroup.options.isEmpty {
            let current = item.currentMediaSelection.selectedMediaOption(in: legibleGroup)
            var list: [EmbeddedMediaOption] = [
                EmbeddedMediaOption(id: "sub-off", title: "关闭字幕", isSelected: current == nil, optionIndex: nil)
            ]
            for (idx, opt) in legibleGroup.options.enumerated() {
                list.append(
                    EmbeddedMediaOption(
                        id: "sub-\(idx)",
                        title: opt.displayName,
                        isSelected: opt == current,
                        optionIndex: idx
                    )
                )
            }
            subtitleOptions = list
        } else {
            subtitleOptions = []
        }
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
                if state == .paused { self.sampleViewing(final: true) }
                self.sampleViewing()
                self.isPaused = state == .paused
                self.isBuffering = state == .waitingToPlayAtSpecifiedRate && self.active && !self.loading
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
                self.suspendViewing()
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
                self.sampleViewing(final: true)
                self.suspendViewing()
                if self.kind == .video, !self.pauseAtEndOnce, self.videoPlaybackOrder == .loopOne,
                   self.wantsPlayback, self.pageActive, !self.interrupted {
                    self.seek(to: 0, autoPlay: true)
                    return
                }
                self.completed = self.kind != .audio || self.selected == self.tracks.count - 1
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
            guard let image = try? await shelf.cover(cover, resolution: .grid), !Task.isCancelled, let self else { return }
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
        if let videoURL { return videoURL }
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

private enum PlayerSource {
    case library(Media)
    case remoteVideo(url: URL, title: String, artist: String?)

    var libraryMedia: Media? {
        if case .library(let media) = self { return media }
        return nil
    }

    var title: String {
        switch self {
        case .library(let media): media.title
        case .remoteVideo(_, let title, _): title
        }
    }

    var artist: String? {
        switch self {
        case .library(let media): media.artist
        case .remoteVideo(_, _, let artist): artist
        }
    }

    enum ID: Hashable {
        case library(Int)
        case remoteVideo(URL)
    }

    var id: ID {
        switch self {
        case .library(let media): .library(media.id)
        case .remoteVideo(let url, _, _): .remoteVideo(url)
        }
    }
}

struct PlayerView: View {
    private struct VideoTaskID: Equatable {
        let source: PlayerSource.ID
        let attempt: Int
        let isActive: Bool
    }

    private let source: PlayerSource
    var isActive: Bool = true
    var positionText: String? = nil
    var safeInsets: EdgeInsets = .init()
    var playlistItems: [Media] = []
    var playlistIndex: Int = 0
    var hasMorePlaylist: Bool = false
    var loadingMorePlaylist: Bool = false
    var onClose: (() -> Void)? = nil
    var onChromeChange: ((Bool) -> Void)? = nil
    var onLockChange: ((Bool) -> Void)? = nil
    var onVideoEnded: ((VideoPlaybackOrder) -> Void)? = nil
    var onSelectPlaylistIndex: ((Int) -> Void)? = nil
    var onLoadMorePlaylist: (() -> Void)? = nil
    var onFavoriteChanged: ((Bool) -> Void)? = nil
    private var surfaceAccessibilityID = "nativePlayer"

    @EnvironmentObject private var shelf: Shelf
    @Environment(\.scenePhase) private var phase
    @StateObject private var videoPlayback = Playback()
    @State private var attempt = 0

    init(
        media: Media,
        isActive: Bool = true,
        positionText: String? = nil,
        safeInsets: EdgeInsets = .init(),
        playlistItems: [Media] = [],
        playlistIndex: Int = 0,
        hasMorePlaylist: Bool = false,
        loadingMorePlaylist: Bool = false,
        onClose: (() -> Void)? = nil,
        onChromeChange: ((Bool) -> Void)? = nil,
        onLockChange: ((Bool) -> Void)? = nil,
        onVideoEnded: ((VideoPlaybackOrder) -> Void)? = nil,
        onSelectPlaylistIndex: ((Int) -> Void)? = nil,
        onLoadMorePlaylist: (() -> Void)? = nil,
        onFavoriteChanged: ((Bool) -> Void)? = nil
    ) {
        self.source = .library(media)
        self.isActive = isActive
        self.positionText = positionText
        self.safeInsets = safeInsets
        self.playlistItems = playlistItems
        self.playlistIndex = playlistIndex
        self.hasMorePlaylist = hasMorePlaylist
        self.loadingMorePlaylist = loadingMorePlaylist
        self.onClose = onClose
        self.onChromeChange = onChromeChange
        self.onLockChange = onLockChange
        self.onVideoEnded = onVideoEnded
        self.onSelectPlaylistIndex = onSelectPlaylistIndex
        self.onLoadMorePlaylist = onLoadMorePlaylist
        self.onFavoriteChanged = onFavoriteChanged
    }

    init(videoURL: URL, title: String, artist: String?, isActive: Bool, positionText: String?, safeInsets: EdgeInsets,
         surfaceAccessibilityID: String,
         onClose: @escaping () -> Void, onChromeChange: @escaping (Bool) -> Void,
         onLockChange: @escaping (Bool) -> Void, onVideoEnded: ((VideoPlaybackOrder) -> Void)?) {
        self.source = .remoteVideo(url: videoURL, title: title, artist: artist)
        self.isActive = isActive
        self.positionText = positionText
        self.safeInsets = safeInsets
        self.surfaceAccessibilityID = surfaceAccessibilityID
        self.onClose = onClose
        self.onChromeChange = onChromeChange
        self.onLockChange = onLockChange
        self.onVideoEnded = onVideoEnded
    }

    var body: some View {
        Group {
            if let media = source.libraryMedia, media.kind == .audio {
                AudioPlayerContent(media: media, playback: shelf.audioPlayback)
            } else {
                VideoPlayerDeck(
                    source: source,
                    playback: videoPlayback,
                    isActive: isActive,
                    positionText: positionText,
                    safeInsets: safeInsets,
                    surfaceAccessibilityID: surfaceAccessibilityID,
                    playlistItems: playlistItems,
                    playlistIndex: playlistIndex,
                    hasMorePlaylist: hasMorePlaylist,
                    loadingMorePlaylist: loadingMorePlaylist,
                    onClose: onClose,
                    onChromeChange: onChromeChange,
                    onLockChange: onLockChange,
                    onVideoEnded: onVideoEnded,
                    onSelectPlaylistIndex: onSelectPlaylistIndex,
                    onLoadMorePlaylist: onLoadMorePlaylist,
                    onFavoriteChanged: onFavoriteChanged
                ) {
                    attempt += 1
                }
                .task(id: VideoTaskID(source: source.id, attempt: attempt, isActive: isActive)) {
                    videoPlayback.setPageActive(isActive)
                    guard isActive else { return }
                    // Stop any background audio before video takes over audio playback.
                    if shelf.audioPlayback.currentMedia != nil {
                        shelf.audioPlayback.stop()
                    }
                    switch source {
                    case .library(let media):
                        if videoPlayback.isPrepared(for: media.id) { videoPlayback.resume() }
                        else { await videoPlayback.prepare(media, shelf: shelf) }
                    case .remoteVideo(let url, _, _):
                        if videoPlayback.isPrepared(for: url) { videoPlayback.resume() }
                        else { await videoPlayback.prepareVideo(at: url) }
                    }
                }
                .onChange(of: phase) { _, value in
                    if value != .active {
                        videoPlayback.suspendViewing()
                        videoPlayback.save(force: true, enteringBackground: value == .background)
                    }
                }
                .onDisappear { videoPlayback.stop() }
            }
        }
    }
}

/// Persistent audio player view bound to `shelf.audioPlayback` so audio keeps playing after
/// leaving the screen, and returning to the same work reattaches seamlessly without restarting.
private struct AudioPlayerContent: View {
    let media: Media
    @ObservedObject var playback: Playback
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.scenePhase) private var phase
    @State private var attempt = 0

    var body: some View {
        VStack(spacing: 0) {
            AudioDeck(media: media, playback: playback) { attempt += 1 }
            List(Array(playback.tracks.enumerated()), id: \.offset) { index, track in
                let isCurrent = index == playback.selected
                Button {
                    HEHaptics.selection()
                    Task { await playback.play(index: index) }
                } label: {
                    HStack(spacing: 12) {
                        Group {
                            if isCurrent {
                                Image(systemName: "waveform")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.heAccent)
                                    .symbolEffect(.variableColor.iterative, isActive: !playback.isPaused)
                            } else {
                                Text("\(index + 1)")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: 24)
                        Text(track.title)
                            .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? Color.heAccent : .primary)
                            .lineLimit(2)
                        Spacer()
                        if let duration = track.duration, duration > 0, duration < Double(Int.max) {
                            Text(Int(duration).clockTime)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 3)
                }
                .listRowBackground(isCurrent ? HETheme.accentFill.opacity(0.09) : Color.clear)
                .accessibilityIdentifier("track-\(index + 1)")
            }
            .listStyle(.plain)
        }
        .task(id: "\(media.id)/\(attempt)") {
            playback.setPageActive(true)
            if playback.isPrepared(for: media.id) {
                return
            }
            await playback.prepare(media, shelf: shelf)
        }
        .onChange(of: phase) { _, value in
            if value != .active { playback.save(force: true, enteringBackground: value == .background) }
        }
        .onDisappear {
            // Persist current progress on exit while letting audio keep playing in the background.
            playback.save(force: true)
        }
    }
}

/// Floating Apple Music-style mini bar shown above the tab bar whenever audio continues playing
/// after leaving the audio player screen.
struct MiniAudioPlayerBar: View {
    @ObservedObject var playback: Playback
    let onOpen: (Media) -> Void

    var body: some View {
        if let media = playback.currentMedia, media.kind == .audio {
            HStack(spacing: 11) {
                Button {
                    HEHaptics.light()
                    onOpen(media)
                } label: {
                    HStack(spacing: 11) {
                        Cover(name: media.coverPath, kind: .audio, resolution: .thumb)
                            .frame(width: 40, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(HETheme.border, lineWidth: 0.5)
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Image(systemName: "waveform")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(Color.heAccent)
                                    .symbolEffect(.variableColor.iterative, isActive: !playback.isPaused)
                                Text(playback.currentTrackTitle)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                            Text(media.artist?.isEmpty == false ? (media.artist ?? media.title) : media.title)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("mini-audio-open")
                .accessibilityLabel("返回正在播放的音频：\(playback.currentTrackTitle)")

                Button {
                    HEHaptics.medium()
                    playback.toggle()
                } label: {
                    Image(systemName: playback.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(HETactileButtonStyle(scale: 0.90))
                .accessibilityIdentifier("mini-audio-toggle")
                .accessibilityLabel(playback.isPaused ? "继续播放音频" : "暂停音频")

                Button {
                    HEHaptics.light()
                    withAnimation(HETheme.Motion.snappy) {
                        playback.stop()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(HETheme.fill, in: Circle())
                }
                .buttonStyle(HETactileButtonStyle(scale: 0.90))
                .accessibilityIdentifier("mini-audio-stop")
                .accessibilityLabel("停止音频播放")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(HETheme.border, lineWidth: 0.6)
            )
            .shadow(color: .black.opacity(0.10), radius: 10, y: 3)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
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
        let seconds: Int
    }

    private struct ToastFeedback: Equatable {
        let id = UUID()
        let icon: String
        let text: String
    }

    let source: PlayerSource
    @ObservedObject var playback: Playback
    let isActive: Bool
    let positionText: String?
    let safeInsets: EdgeInsets
    let surfaceAccessibilityID: String
    let playlistItems: [Media]
    let playlistIndex: Int
    let hasMorePlaylist: Bool
    let loadingMorePlaylist: Bool
    let onClose: (() -> Void)?
    let onChromeChange: ((Bool) -> Void)?
    let onLockChange: ((Bool) -> Void)?
    let onVideoEnded: ((VideoPlaybackOrder) -> Void)?
    let onSelectPlaylistIndex: ((Int) -> Void)?
    let onLoadMorePlaylist: (() -> Void)?
    let onFavoriteChanged: ((Bool) -> Void)?
    let retry: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var shelf: Shelf
    @ObservedObject private var orientation = OrientationLock.shared
    @Environment(\.dismiss) private var dismiss
    @StateObject private var pip = VideoPiPBridge()
    @AppStorage("videoPlaybackRate") private var rate = 1.0
    @AppStorage("videoPlaybackOrder") private var orderRaw = VideoPlaybackOrder.sequential.rawValue
    @AppStorage("videoAspectMode") private var aspectRaw = VideoAspectMode.fit.rawValue
    @AppStorage("videoSeekStep") private var seekStep = 10
    @AppStorage("videoShowRemaining") private var showRemaining = false

    @State private var showControls = false
    @State private var isLocked = false
    @State private var showUnlockButton = false
    @State private var showPlaylist = false
    @State private var isFavorite: Bool
    @State private var savingFavorite = false
    @State private var sleepOption: VideoSleepTimerOption = .off
    @State private var sleepDeadline: Date?
    @State private var scrubbing: Double?
    @State private var scrubOrigin: Double?
    @State private var isSpeedBoosting = false
    @State private var seekIndicator: SeekFeedback?
    @State private var toast: ToastFeedback?
    @State private var adjustmentHUD: (kind: PlayerAdjustmentKind, value: Double)?

    @State private var autoHideTask: Task<Void, Never>?
    @State private var unlockHideTask: Task<Void, Never>?
    @State private var seekFeedbackTask: Task<Void, Never>?
    @State private var toastTask: Task<Void, Never>?
    @State private var adjustmentHideTask: Task<Void, Never>?
    @State private var sleepTask: Task<Void, Never>?

    init(
        source: PlayerSource,
        playback: Playback,
        isActive: Bool,
        positionText: String?,
        safeInsets: EdgeInsets,
        surfaceAccessibilityID: String,
        playlistItems: [Media],
        playlistIndex: Int,
        hasMorePlaylist: Bool,
        loadingMorePlaylist: Bool,
        onClose: (() -> Void)?,
        onChromeChange: ((Bool) -> Void)?,
        onLockChange: ((Bool) -> Void)?,
        onVideoEnded: ((VideoPlaybackOrder) -> Void)?,
        onSelectPlaylistIndex: ((Int) -> Void)?,
        onLoadMorePlaylist: (() -> Void)?,
        onFavoriteChanged: ((Bool) -> Void)?,
        retry: @escaping () -> Void
    ) {
        self.source = source
        self.playback = playback
        self.isActive = isActive
        self.positionText = positionText
        self.safeInsets = safeInsets
        self.surfaceAccessibilityID = surfaceAccessibilityID
        self.playlistItems = playlistItems
        self.playlistIndex = playlistIndex
        self.hasMorePlaylist = hasMorePlaylist
        self.loadingMorePlaylist = loadingMorePlaylist
        self.onClose = onClose
        self.onChromeChange = onChromeChange
        self.onLockChange = onLockChange
        self.onVideoEnded = onVideoEnded
        self.onSelectPlaylistIndex = onSelectPlaylistIndex
        self.onLoadMorePlaylist = onLoadMorePlaylist
        self.onFavoriteChanged = onFavoriteChanged
        self.retry = retry
        self._isFavorite = State(initialValue: source.libraryMedia?.favorite ?? false)
    }

    private var playbackOrder: VideoPlaybackOrder {
        VideoPlaybackOrder(rawValue: orderRaw) ?? .sequential
    }

    private var aspectMode: VideoAspectMode {
        VideoAspectMode(rawValue: aspectRaw) ?? .fit
    }

    private var clampedSeekStep: Int {
        [5, 10, 15, 30].contains(seekStep) ? seekStep : 10
    }

    private var canShowPlaylist: Bool {
        onSelectPlaylistIndex != nil && (playlistItems.count > 1 || hasMorePlaylist)
    }

    private var effectiveChromeVisible: Bool {
        (!isLocked && showControls) || playback.problem != nil
    }

    /// Blocks stage pull-to-dismiss, edge back swipe, and horizontal video paging whenever
    /// screen lock is active OR the playlist drawer is expanded.
    private var blocksStageGestures: Bool {
        isLocked || showPlaylist
    }

    var body: some View {
        ZStack {
            // Only tint the letterbox behind the picture, without decoding another video frame.
            if isActive, aspectMode == .fit, showControls || isSpeedBoosting,
               let name = source.libraryMedia?.coverPath,
               let cover = shelf.coverPipeline.cachedImage(for: name, resolution: .thumb) {
                Color.clear
                    .overlay { Image(uiImage: cover).resizable().scaledToFill() }
                    .clipped()
                    .blur(radius: 56)
                    .opacity(0.3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }

            VideoSurface(
                player: playback.player,
                videoGravity: aspectMode.videoGravity,
                allowVerticalAdjustments: orientation.isLandscape && !isLocked && !showPlaylist && playback.problem == nil,
                onLayerReady: { layer in
                    pip.attach(to: layer)
                },
                onSingleTap: handleSingleTap,
                onDoubleTapLeft: { handleDoubleTapSeek(-Double(clampedSeekStep)) },
                onDoubleTapRight: { handleDoubleTapSeek(Double(clampedSeekStep)) },
                onDoubleTapCenter: handleCenterDoubleTap,
                onLongPressChanged: handleLongPressChanged,
                onVerticalAdjust: handleVerticalAdjust,
                onVerticalAdjustEnd: handleVerticalAdjustEnd
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            .accessibilityIdentifier(surfaceAccessibilityID)

            if (playback.loading || playback.isBuffering) && playback.problem == nil {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.regular)
                        .tint(.white)
                    Text(playback.loading ? "加载中…" : "缓冲中…")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.88))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(HECinemaGlass.panelBackground(cornerRadius: 16))
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }

            if let error = playback.problem {
                RetryView(message: error, action: retry)
                    .padding(safeInsets)
                    .preferredColorScheme(.dark)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.ignoresSafeArea())
            }

            seekFeedbackOverlay

            // Top floating status pills (Speed Boost / Brightness-Volume HUD / Toast)
            VStack {
                if isSpeedBoosting {
                    PlaybackSpeedHUD()
                        .transition(reduceMotion ? .opacity : .opacity
                            .combined(with: .offset(y: -10))
                            .combined(with: .scale(scale: 0.82, anchor: .top)))
                } else if let adjustmentHUD {
                    PlayerAdjustmentHUD(kind: adjustmentHUD.kind, value: adjustmentHUD.value)
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                } else if let toast {
                    Label(toast.text, systemImage: toast.icon)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 9)
                        .background(HECinemaGlass.capsuleBackground())
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
                Spacer()
            }
            .padding(.top, safeInsets.top + (effectiveChromeVisible ? 64 : 16))
            .allowsHitTesting(false)

            // Main Cinema Controls (Top + Bottom bars)
            VStack(spacing: 0) {
                if effectiveChromeVisible && !showPlaylist {
                    topOverlay
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                Spacer(minLength: 0)
                if !isLocked && showControls && !showPlaylist && !playback.loading && playback.problem == nil {
                    bottomOverlay
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            // Center Cinema Transport Cluster (-10s / Play-Pause / +10s)
            if !isLocked && showControls && !showPlaylist && !playback.loading && playback.problem == nil {
                centerTransport
                    .transition(.opacity.combined(with: .scale(scale: 0.90)))
            }

            // Screen Lock Unlock Button
            if isLocked && showUnlockButton {
                HStack {
                    Button {
                        toggleLock()
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 16, weight: .semibold))
                            Text("点击解锁")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 44)
                        .background(HECinemaGlass.capsuleBackground(tinted: true))
                    }
                    .buttonStyle(HETactileButtonStyle(scale: 0.94))
                    .accessibilityIdentifier("video-unlock-button")
                    .accessibilityLabel("解除锁屏")
                    Spacer()
                }
                .padding(.leading, safeInsets.leading + 20)
                .transition(.move(edge: .leading).combined(with: .opacity))
            }

            // Embedded Frosted Playlist Drawer
            if showPlaylist {
                VideoPlaylistDrawer(
                    items: playlistItems,
                    currentIndex: playlistIndex,
                    isLandscape: orientation.isLandscape,
                    safeInsets: safeInsets,
                    playbackOrder: playbackOrder,
                    hasMore: hasMorePlaylist,
                    loadingMore: loadingMorePlaylist,
                    onSelect: { idx in
                        withAnimation(HETheme.Motion.smooth) { showPlaylist = false }
                        if idx != playlistIndex {
                            onSelectPlaylistIndex?(idx)
                        } else {
                            scheduleAutoHide()
                        }
                    },
                    onCycleOrder: {
                        cyclePlaybackOrder()
                    },
                    onLoadMore: onLoadMorePlaylist,
                    onDismiss: {
                        withAnimation(HETheme.Motion.smooth) { showPlaylist = false }
                        scheduleAutoHide()
                    }
                )
                .zIndex(20)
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
        .environment(\.colorScheme, .dark)
        .onChange(of: source.libraryMedia?.favorite) { _, newValue in
            isFavorite = newValue ?? false
        }
        .onChange(of: rate, initial: true) { _, newRate in
            playback.setRate(newRate)
        }
        .onChange(of: playbackOrder, initial: true) { _, order in
            playback.videoPlaybackOrder = order
        }
        .onChange(of: effectiveChromeVisible, initial: true) { _, visible in
            if isActive { onChromeChange?(visible) }
        }
        .onChange(of: blocksStageGestures, initial: true) { _, blocked in
            if isActive { onLockChange?(blocked) }
        }
        .onChange(of: isActive) { _, active in
            if active {
                onChromeChange?(effectiveChromeVisible)
                onLockChange?(blocksStageGestures)
                if showControls && !showPlaylist { scheduleAutoHide() }
            } else {
                cancelAutoHide()
                unlockHideTask?.cancel()
                endSpeedBoost()
                scrubbing = nil
                scrubOrigin = nil
                showPlaylist = false
                if isLocked {
                    isLocked = false
                    showUnlockButton = false
                }
                onLockChange?(false)
            }
        }
        .onChange(of: playback.isPaused) { _, paused in
            if paused {
                cancelAutoHide()
                endSpeedBoost()
            } else if showControls && !showPlaylist {
                scheduleAutoHide()
            }
        }
        .onChange(of: playback.completed) { _, completed in
            guard completed && isActive else { return }
            if sleepOption == .endOfCurrent {
                clearSleepTimer()
                showToast(icon: "moon.zzz.fill", text: "定时关闭已暂停播放")
                withAnimation(HETheme.Motion.snappy) { showControls = true }
                cancelAutoHide()
                return
            }
            if playbackOrder != .pauseAtEnd, playbackOrder != .loopOne, let onVideoEnded {
                onVideoEnded(playbackOrder)
            } else {
                withAnimation(HETheme.Motion.snappy) { showControls = true }
                cancelAutoHide()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            orientation.syncFromCurrentScene()
        }
        .onDisappear {
            cancelAutoHide()
            unlockHideTask?.cancel()
            seekFeedbackTask?.cancel()
            toastTask?.cancel()
            adjustmentHideTask?.cancel()
            sleepTask?.cancel()
            pip.detach()
            endSpeedBoost()
            if isLocked || showPlaylist {
                isLocked = false
                showPlaylist = false
                onLockChange?(false)
            }
        }
    }

    // MARK: - Top Overlay

    private var topOverlay: some View {
        HStack(spacing: 10) {
            Button(action: handleBackButton) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(HECinemaGlass.circleBackground())
            }
            .buttonStyle(HETactileButtonStyle(scale: 0.92))
            .accessibilityIdentifier("closeViewer")
            .accessibilityLabel("返回")

            if showControls && playback.problem == nil {
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .shadow(color: .black.opacity(0.5), radius: 2, y: 1)

                    HStack(spacing: 6) {
                        if let positionText, !positionText.isEmpty {
                            Text(positionText)
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(.white.opacity(0.16), in: Capsule())
                        }
                        if let artist = source.artist, !artist.isEmpty {
                            Text(artist)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white.opacity(0.76))
                                .lineLimit(1)
                        }
                        if sleepOption != .off {
                            sleepBadge
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Grouped frosted action capsule for cleaner portrait rhythm & wider title space.
                HStack(spacing: 2) {
                    if let media = source.libraryMedia {
                        Button {
                            toggleFavorite(media)
                        } label: {
                            Image(systemName: isFavorite ? "heart.fill" : "heart")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(isFavorite ? HETheme.rose : .white)
                                .symbolEffect(.bounce, value: isFavorite)
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(HETactileButtonStyle(scale: 0.90))
                        .disabled(savingFavorite)
                        .accessibilityIdentifier("video-favorite-toggle")
                        .accessibilityLabel(isFavorite ? "取消收藏视频" : "收藏视频")
                    }

                    if pip.isPossible {
                        Button {
                            HEHaptics.light()
                            pip.toggle()
                            scheduleAutoHide()
                        } label: {
                            Image(systemName: pip.isActive ? "pip.exit" : "pip.enter")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(pip.isActive ? Color.heAccent : .white)
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(HETactileButtonStyle(scale: 0.90))
                        .accessibilityLabel(pip.isActive ? "退出画中画" : "画中画")
                    }

                    if !orientation.isLandscape {
                        Button {
                            toggleLock()
                        } label: {
                            Image(systemName: "lock.open")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(HETactileButtonStyle(scale: 0.90))
                        .accessibilityIdentifier("video-lock-toggle")
                        .accessibilityLabel("锁定屏幕")
                    }

                    moreSettingsMenu
                }
                .padding(.horizontal, 4)
                .frame(height: 40)
                .background(HECinemaGlass.capsuleBackground())
            } else {
                Spacer()
            }
        }
        .padding(.leading, safeInsets.leading + 16)
        .padding(.trailing, safeInsets.trailing + 16)
        .padding(.top, safeInsets.top + 10)
        .padding(.bottom, 22)
        .background {
            if showControls && playback.problem == nil {
                LinearGradient(
                    colors: [.black.opacity(0.78), .black.opacity(0.36), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(edges: [.top, .horizontal])
            }
        }
    }

    @ViewBuilder
    private var sleepBadge: some View {
        if let sleepDeadline {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = max(0, Int(sleepDeadline.timeIntervalSince(context.date).rounded(.up)))
                Label(remaining.clockTime, systemImage: "moon.zzz.fill")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(HETheme.accentFill.opacity(0.78), in: Capsule())
            }
        } else {
            Label("播完停", systemImage: "moon.zzz.fill")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(HETheme.accentFill.opacity(0.78), in: Capsule())
        }
    }

    private var moreSettingsMenu: some View {
        Menu {
            Menu("画面比例：\(aspectMode.label)") {
                ForEach(VideoAspectMode.allCases) { mode in
                    Button {
                        selectAspectMode(mode)
                    } label: {
                        if aspectMode == mode {
                            Label(mode.label, systemImage: "checkmark")
                        } else {
                            Label(mode.label, systemImage: mode.icon)
                        }
                    }
                }
            }

            Menu("快进步长：\(clampedSeekStep) 秒") {
                ForEach([5, 10, 15, 30], id: \.self) { step in
                    Button {
                        HEHaptics.selection()
                        seekStep = step
                        showToast(icon: "goforward.\(step)", text: "快进/快退步长：\(step) 秒")
                        scheduleAutoHide()
                    } label: {
                        if clampedSeekStep == step {
                            Label("\(step) 秒", systemImage: "checkmark")
                        } else {
                            Text("\(step) 秒")
                        }
                    }
                }
            }

            Menu("定时关闭：\(sleepOption.label)") {
                ForEach(VideoSleepTimerOption.presets, id: \.self) { option in
                    Button {
                        setSleepTimer(option)
                    } label: {
                        if sleepOption == option {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            }

            if !playback.audioOptions.isEmpty {
                Menu("音轨选择") {
                    ForEach(playback.audioOptions) { option in
                        Button {
                            if let idx = option.optionIndex {
                                playback.selectAudioOption(idx)
                                showToast(icon: "waveform", text: "音轨：\(option.title)")
                            }
                            scheduleAutoHide()
                        } label: {
                            if option.isSelected {
                                Label(option.title, systemImage: "checkmark")
                            } else {
                                Text(option.title)
                            }
                        }
                    }
                }
            }

            if !playback.subtitleOptions.isEmpty {
                Menu("字幕轨道") {
                    ForEach(playback.subtitleOptions) { option in
                        Button {
                            playback.selectSubtitleOption(option.optionIndex)
                            showToast(icon: "captions.bubble", text: "字幕：\(option.title)")
                            scheduleAutoHide()
                        } label: {
                            if option.isSelected {
                                Label(option.title, systemImage: "checkmark")
                            } else {
                                Text(option.title)
                            }
                        }
                    }
                }
            }

            if let infoText = videoTechnicalSummary {
                Divider()
                Text(infoText)
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("video-more-menu")
        .accessibilityLabel("更多播放设置")
    }

    private var videoTechnicalSummary: String? {
        guard let media = source.libraryMedia else { return nil }
        var parts: [String] = []
        if let w = media.width, let h = media.height, w > 0, h > 0 {
            parts.append("\(w)×\(h)")
        }
        if media.fileSize > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: media.fileSize, countStyle: .file))
        }
        if let ext = media.extension?.trimmingCharacters(in: CharacterSet(charactersIn: ".")), !ext.isEmpty {
            parts.append(ext.uppercased())
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Center Cinema Transport

    private var centerTransport: some View {
        HStack(spacing: orientation.isLandscape ? 42 : 28) {
            seekButton(.backward)

            Button {
                HEHaptics.medium()
                playback.toggle()
                if playback.isPaused {
                    cancelAutoHide()
                } else {
                    scheduleAutoHide()
                }
            } label: {
                Image(systemName: playback.isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
                    .offset(x: playback.isPaused ? 2 : 0)
                    .frame(width: 68, height: 68)
                    .background(HECinemaGlass.circleBackground())
                    .shadow(color: .black.opacity(0.28), radius: 14, y: 4)
            }
            .buttonStyle(HETactileButtonStyle(scale: 0.90))
            .accessibilityLabel(playback.isPaused ? "播放" : "暂停")

            seekButton(.forward)
        }
    }

    private func seekButton(_ direction: SeekDirection) -> some View {
        let backward = direction == .backward
        return Button {
            handleDoubleTapSeek(Double(backward ? -clampedSeekStep : clampedSeekStep))
        } label: {
            ZStack {
                if let seekIndicator, seekIndicator.direction == direction {
                    seekLabel(seekIndicator, compact: true)
                } else {
                    Image(systemName: "\(backward ? "gobackward" : "goforward").\(clampedSeekStep)")
                        .font(.system(size: 20, weight: .semibold))
                }
            }
            .foregroundStyle(.white)
            .frame(width: 52, height: 52)
            .background(HECinemaGlass.circleBackground())
        }
        .buttonStyle(HETactileButtonStyle(scale: 0.90))
        .accessibilityLabel("\(backward ? "快退" : "快进") \(clampedSeekStep) 秒")
    }

    // MARK: - Bottom Overlay

    private var bottomOverlay: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let elapsed = playback.elapsed
            let length = playback.duration
            let buffered = playback.bufferedDuration
            let position = min(max(length, 0), max(0, scrubbing ?? elapsed))

            VStack(spacing: 8) {
                VideoScrubber(
                    value: position,
                    buffered: buffered,
                    duration: length,
                    isScrubbing: scrubbing != nil,
                    scrubDelta: scrubOrigin.map { position - $0 },
                    onChanged: { target in
                        cancelAutoHide()
                        if scrubOrigin == nil { scrubOrigin = elapsed }
                        scrubbing = target
                    },
                    onEnded: { target in
                        playback.seek(to: target)
                        playback.save(force: true)
                        scrubbing = nil
                        scrubOrigin = nil
                        scheduleAutoHide()
                    }
                )

                HStack(spacing: 8) {
                    Button {
                        HEHaptics.selection()
                        showRemaining.toggle()
                        scheduleAutoHide()
                    } label: {
                        let rightText = showRemaining && length > 0
                            ? "-\(Int(max(0, length - position)).clockTime)"
                            : Int(length).clockTime
                        Text("\(Int(position).clockTime) / \(rightText)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.95))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(HETactileButtonStyle(scale: 0.96))
                    .accessibilityLabel("播放时间")

                    Spacer(minLength: 4)

                    // Unified frosted dock for all bottom controls so spacing & styling stay symmetrical.
                    HStack(spacing: orientation.isLandscape ? 4 : 1) {
                        if canShowPlaylist {
                            Button {
                                HEHaptics.light()
                                cancelAutoHide()
                                withAnimation(HETheme.Motion.smooth) { showPlaylist = true }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "list.bullet.below.rectangle")
                                        .font(.system(size: 14, weight: .semibold))
                                    if orientation.isLandscape {
                                        Text("选集")
                                            .font(.caption.weight(.semibold))
                                    }
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, orientation.isLandscape ? 8 : 0)
                                .frame(minWidth: 34, minHeight: 34)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(HETactileButtonStyle(scale: 0.90))
                            .accessibilityIdentifier("video-playlist-toggle")
                            .accessibilityLabel("播放列表")
                        }

                        if orientation.isLandscape {
                            Button {
                                toggleLock()
                            } label: {
                                Image(systemName: "lock.open")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 34, height: 34)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(HETactileButtonStyle(scale: 0.90))
                            .accessibilityIdentifier("video-lock-toggle")
                            .accessibilityLabel("锁定屏幕")

                            Button {
                                selectAspectMode(aspectMode.next)
                            } label: {
                                Image(systemName: aspectMode.icon)
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(aspectMode == .fit ? .white : Color.heAccent)
                                    .frame(width: 34, height: 34)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(HETactileButtonStyle(scale: 0.90))
                            .accessibilityIdentifier("video-aspect-toggle")
                            .accessibilityLabel("画面比例")
                            .accessibilityValue(aspectMode.label)
                        }

                        Button {
                            cyclePlaybackOrder()
                        } label: {
                            Image(systemName: playbackOrder.icon)
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(playbackOrder == .sequential ? .white : Color.heAccent)
                                .frame(width: 34, height: 34)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(HETactileButtonStyle(scale: 0.90))
                        .accessibilityIdentifier("video-order-toggle")
                        .accessibilityLabel("播放顺序")
                        .accessibilityValue(playbackOrder.label)

                        Button {
                            HEHaptics.light()
                            playback.toggleMute()
                            scheduleAutoHide()
                        } label: {
                            Image(systemName: playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(playback.isMuted ? .orange : .white)
                                .frame(width: 34, height: 34)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(HETactileButtonStyle(scale: 0.90))
                        .accessibilityLabel("静音")
                        .accessibilityValue(playback.isMuted ? "已开启" : "已关闭")

                        Menu {
                            ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0], id: \.self) { speed in
                                Button {
                                    HEHaptics.selection()
                                    rate = speed
                                    showToast(icon: "gauge.with.dots.needle.67percent", text: "播放速度 \(speed.formatted())×")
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
                                .foregroundStyle(rate == 1.0 ? .white : Color.heAccent)
                                .lineLimit(1)
                                .padding(.horizontal, 6)
                                .frame(minWidth: 34, minHeight: 34)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("播放速度")

                        Button {
                            HEHaptics.light()
                            orientation.toggleLandscape()
                            scheduleAutoHide()
                        } label: {
                            Image(systemName: orientation.isLandscape
                                ? "arrow.down.right.and.arrow.up.left"
                                : "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(HETactileButtonStyle(scale: 0.90))
                        .accessibilityIdentifier("video-fullscreen-toggle")
                        .accessibilityLabel(orientation.isLandscape ? "退出横屏" : "横屏全屏")
                    }
                    .padding(.horizontal, 5)
                    .frame(height: 42)
                    .background(HECinemaGlass.capsuleBackground())
                }
            }
            .padding(.leading, safeInsets.leading + 16)
            .padding(.trailing, safeInsets.trailing + 16)
            .padding(.top, 26)
            .padding(.bottom, safeInsets.bottom + 14)
            .background {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.42), .black.opacity(0.84)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(edges: [.bottom, .horizontal])
            }
        }
    }

    // MARK: - Seek Feedback Overlay

    @ViewBuilder private var seekFeedbackOverlay: some View {
        // With controls visible the same cue lives inside the tapped button.
        if let seekIndicator, !showControls, !isLocked, !showPlaylist {
            let backward = seekIndicator.direction == .backward
            GeometryReader { proxy in
                let sideWidth = proxy.size.width * 0.36
                ZStack {
                    RadialGradient(colors: [.black.opacity(0.48), .clear],
                                   center: backward ? .leading : .trailing,
                                   startRadius: 0, endRadius: sideWidth)
                    seekLabel(seekIndicator, compact: false)
                        .shadow(color: .black.opacity(0.65), radius: 4, y: 1)
                }
                .frame(width: sideWidth)
                .frame(maxWidth: .infinity, alignment: backward ? .leading : .trailing)
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private func seekLabel(_ feedback: SeekFeedback, compact: Bool) -> some View {
        let backward = feedback.direction == .backward
        return VStack(spacing: compact ? 2 : 6) {
            PlaybackChevrons(backward: backward)
                .font(.system(size: compact ? 10 : 18, weight: .heavy))
                .id(feedback.id)
            Text("\(backward ? "−" : "+")\(feedback.seconds) 秒")
                .font(.system(size: compact ? 11 : 16, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(reduceMotion ? .opacity : .numericText())
        }
        .foregroundStyle(.white)
        .frame(maxWidth: compact ? 44 : nil)
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.8)))
    }

    // MARK: - Actions & Gestures

    private func handleBackButton() {
        HEHaptics.light()
        if orientation.isLandscape {
            orientation.exitLandscapeToPortrait()
        } else if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    private func handleSingleTap() {
        if showPlaylist {
            withAnimation(HETheme.Motion.smooth) { showPlaylist = false }
            scheduleAutoHide()
            return
        }
        if isLocked {
            withAnimation(HETheme.Motion.snappy) {
                showUnlockButton.toggle()
            }
            if showUnlockButton {
                scheduleUnlockAutoHide()
            } else {
                unlockHideTask?.cancel()
            }
            return
        }
        withAnimation(HETheme.Motion.snappy) {
            showControls.toggle()
        }
        if showControls {
            scheduleAutoHide()
        } else {
            cancelAutoHide()
        }
    }

    private func handleDoubleTapSeek(_ delta: Double) {
        guard !isLocked, !showPlaylist, !playback.loading, playback.problem == nil else { return }
        HEHaptics.light()
        let base = scrubbing ?? playback.elapsed
        playback.seek(to: base + delta)
        showSeekIndicator(delta < 0 ? .backward : .forward, step: Int(abs(delta)))
        if showControls { scheduleAutoHide() }
    }

    private func handleCenterDoubleTap() {
        guard !isLocked, !showPlaylist, !playback.loading, playback.problem == nil else { return }
        HEHaptics.medium()
        playback.toggle()
        if playback.isPaused {
            showToast(icon: "pause.fill", text: "已暂停")
            cancelAutoHide()
        } else {
            showToast(icon: "play.fill", text: "继续播放")
            if showControls { scheduleAutoHide() }
        }
    }

    private func handleLongPressChanged(_ pressing: Bool) {
        guard pressing else {
            endSpeedBoost()
            return
        }
        guard isActive, !isLocked, !showPlaylist, !playback.loading,
              playback.problem == nil, !playback.isPaused else { return }
        HEHaptics.medium()
        playback.setTemporarySpeedBoost(true)
        withAnimation(reduceMotion ? HETheme.Motion.quick : HETheme.Motion.bouncy) {
            isSpeedBoosting = true
        }
    }

    private func handleVerticalAdjust(_ kind: PlayerAdjustmentKind, _ value: Double) {
        adjustmentHideTask?.cancel()
        switch kind {
        case .brightness:
            DeviceDisplayAudioHelper.shared.setBrightness(value)
        case .volume:
            DeviceDisplayAudioHelper.shared.setVolume(value, fallbackPlayer: playback.player)
        }
        withAnimation(HETheme.Motion.quick) {
            adjustmentHUD = (kind, value)
        }
    }

    private func handleVerticalAdjustEnd() {
        adjustmentHideTask?.cancel()
        adjustmentHideTask = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                adjustmentHUD = nil
            }
        }
    }

    private func toggleLock() {
        HEHaptics.medium()
        endSpeedBoost()
        let next = !isLocked
        withAnimation(HETheme.Motion.snappy) {
            isLocked = next
            if next {
                showControls = false
                showPlaylist = false
                showUnlockButton = true
            } else {
                showUnlockButton = false
                showControls = true
            }
        }
        if next {
            cancelAutoHide()
            scheduleUnlockAutoHide()
            showToast(icon: "lock.fill", text: "屏幕已锁定")
        } else {
            unlockHideTask?.cancel()
            scheduleAutoHide()
            showToast(icon: "lock.open.fill", text: "已解除锁屏")
        }
    }

    private func cyclePlaybackOrder() {
        HEHaptics.selection()
        let nextOrder = playbackOrder.next
        playback.videoPlaybackOrder = nextOrder
        orderRaw = nextOrder.rawValue
        showToast(icon: nextOrder.icon, text: nextOrder.label)
        scheduleAutoHide()
    }

    private func selectAspectMode(_ mode: VideoAspectMode) {
        HEHaptics.selection()
        aspectRaw = mode.rawValue
        showToast(icon: mode.icon, text: "画面比例：\(mode.label)")
        scheduleAutoHide()
    }

    private func setSleepTimer(_ option: VideoSleepTimerOption) {
        HEHaptics.selection()
        sleepTask?.cancel()
        sleepTask = nil
        sleepOption = option
        playback.pauseAtEndOnce = (option == .endOfCurrent)
        switch option {
        case .off:
            sleepDeadline = nil
            showToast(icon: "moon.zzz", text: "已关闭定时关闭")
        case .endOfCurrent:
            sleepDeadline = nil
            showToast(icon: "moon.zzz.fill", text: "播完当前视频后暂停")
        case .minutes(let mins):
            let deadline = Date().addingTimeInterval(TimeInterval(mins * 60))
            sleepDeadline = deadline
            showToast(icon: "moon.zzz.fill", text: "\(mins) 分钟后自动暂停")
            sleepTask = Task {
                try? await Task.sleep(for: .seconds(mins * 60))
                guard !Task.isCancelled else { return }
                playback.pause()
                clearSleepTimer()
                showToast(icon: "moon.zzz.fill", text: "定时关闭已暂停播放")
                withAnimation(HETheme.Motion.snappy) { showControls = true }
            }
        }
        scheduleAutoHide()
    }

    private func clearSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepOption = .off
        sleepDeadline = nil
        playback.pauseAtEndOnce = false
    }

    private func toggleFavorite(_ media: Media) {
        guard !savingFavorite else { return }
        let target = !isFavorite
        HEHaptics.medium()
        isFavorite = target
        savingFavorite = true
        showToast(icon: target ? "heart.fill" : "heart", text: target ? "已加入收藏" : "已取消收藏")
        scheduleAutoHide()
        Task {
            defer { savingFavorite = false }
            do {
                _ = try await shelf.api.patch(media.id, ["favorite": target])
                shelf.revision += 1
                onFavoriteChanged?(target)
            } catch {
                isFavorite = !target
                showToast(icon: "exclamationmark.triangle", text: "收藏更新失败")
            }
        }
    }

    private func endSpeedBoost() {
        guard isSpeedBoosting else { return }
        HEHaptics.light()
        playback.setTemporarySpeedBoost(false)
        withAnimation(HETheme.Motion.quick) { isSpeedBoosting = false }
    }

    private func showSeekIndicator(_ direction: SeekDirection, step: Int) {
        seekFeedbackTask?.cancel()
        let accumulated: Int
        if let existing = seekIndicator, existing.direction == direction {
            accumulated = existing.seconds + step
        } else {
            accumulated = step
        }
        let feedback = SeekFeedback(direction: direction, seconds: accumulated)
        withAnimation(reduceMotion ? HETheme.Motion.quick : HETheme.Motion.snappy) {
            seekIndicator = feedback
        }
        seekFeedbackTask = Task {
            try? await Task.sleep(for: .milliseconds(720))
            guard !Task.isCancelled, seekIndicator?.id == feedback.id else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                seekIndicator = nil
            }
        }
    }

    private func showToast(icon: String, text: String) {
        toastTask?.cancel()
        let next = ToastFeedback(icon: icon, text: text)
        withAnimation(HETheme.Motion.snappy) { toast = next }
        toastTask = Task {
            try? await Task.sleep(for: .milliseconds(1350))
            guard !Task.isCancelled, toast?.id == next.id else { return }
            withAnimation(.easeOut(duration: 0.22)) { toast = nil }
        }
    }

    private func scheduleAutoHide() {
        autoHideTask?.cancel()
        guard showControls, !showPlaylist, !playback.isPaused, scrubbing == nil, playback.problem == nil, isActive else { return }
        autoHideTask = Task {
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled, showControls, !showPlaylist, !playback.isPaused, scrubbing == nil, playback.problem == nil else { return }
            withAnimation(HETheme.Motion.snappy) {
                showControls = false
            }
        }
    }

    private func cancelAutoHide() {
        autoHideTask?.cancel()
        autoHideTask = nil
    }

    private func scheduleUnlockAutoHide() {
        unlockHideTask?.cancel()
        unlockHideTask = Task {
            try? await Task.sleep(for: .milliseconds(2600))
            guard !Task.isCancelled, isLocked else { return }
            withAnimation(HETheme.Motion.snappy) {
                showUnlockButton = false
            }
        }
    }
}

private struct VideoScrubber: View {
    let value: Double
    let buffered: Double
    let duration: Double
    let isScrubbing: Bool
    let scrubDelta: Double?
    let onChanged: (Double) -> Void
    let onEnded: (Double) -> Void

    @State private var dragging = false

    private var progress: CGFloat {
        guard duration > 0 else { return 0 }
        return CGFloat(min(1, max(0, value / duration)))
    }

    private var bufferedProgress: CGFloat {
        guard duration > 0 else { return 0 }
        return CGFloat(min(1, max(0, buffered / duration)))
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let active = dragging || isScrubbing
            let trackHeight: CGFloat = active ? 9 : 5
            let knobSize: CGFloat = active ? 18 : trackHeight
            let fillWidth = width * progress
            let bufferedWidth = width * bufferedProgress
            let knobOffset = min(max(0, fillWidth - knobSize / 2), max(0, width - knobSize))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(0.24))
                    .frame(height: trackHeight)
                if bufferedWidth > 0 {
                    Capsule()
                        .fill(.white.opacity(0.42))
                        .frame(width: max(0, bufferedWidth), height: trackHeight)
                }
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color.heAccent, Color.white],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(0, fillWidth), height: trackHeight)
                Circle()
                    .fill(.white)
                    .shadow(color: active ? HETheme.accentFill.opacity(0.65) : .black.opacity(0.35), radius: active ? 6 : 2, y: 1)
                    .frame(width: knobSize, height: knobSize)
                    .offset(x: knobOffset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .overlay(alignment: .topLeading) {
                if active, duration > 0 {
                    let previewCenterX = min(max(58, fillWidth), max(58, width - 58))
                    scrubPreviewPill
                        .position(x: previewCenterX, y: -24)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard duration > 0 else { return }
                        if !dragging {
                            HEHaptics.light()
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

    private var scrubPreviewPill: some View {
        HStack(spacing: 5) {
            Text(Int(value).clockTime)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
            if let scrubDelta, abs(scrubDelta) >= 1 {
                let sign = scrubDelta > 0 ? "+" : "-"
                Text("\(sign)\(Int(abs(scrubDelta)).clockTime)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(scrubDelta > 0 ? Color.heAccent : .orange)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(HECinemaGlass.capsuleBackground())
        .fixedSize()
    }
}

private struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer
    let videoGravity: AVLayerVideoGravity
    let allowVerticalAdjustments: Bool
    let onLayerReady: (AVPlayerLayer) -> Void
    let onSingleTap: () -> Void
    let onDoubleTapLeft: () -> Void
    let onDoubleTapRight: () -> Void
    let onDoubleTapCenter: () -> Void
    let onLongPressChanged: (Bool) -> Void
    let onVerticalAdjust: (PlayerAdjustmentKind, Double) -> Void
    let onVerticalAdjustEnd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(surface: self) }

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.backgroundColor = .clear
        view.playerLayer.videoGravity = videoGravity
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

        let verticalPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleVerticalPan(_:)))
        verticalPan.maximumNumberOfTouches = 1
        verticalPan.delegate = context.coordinator

        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(singleTap)
        view.addGestureRecognizer(longPress)
        view.addGestureRecognizer(verticalPan)

        let layer = view.playerLayer
        DispatchQueue.main.async {
            onLayerReady(layer)
        }
        return view
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        context.coordinator.surface = self
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        if uiView.playerLayer.videoGravity != videoGravity {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.22)
            uiView.playerLayer.videoGravity = videoGravity
            CATransaction.commit()
        }
    }

    final class PlayerLayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }

        var playerLayer: AVPlayerLayer {
            layer as! AVPlayerLayer
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var surface: VideoSurface
        private var panKind: PlayerAdjustmentKind?
        private var panStartValue: Double = 0.5

        init(surface: VideoSurface) {
            self.surface = surface
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view else { return true }
            guard surface.allowVerticalAdjustments else { return false }
            let loc = pan.location(in: view)
            // Keep edge areas clear for back-swipe and system gestures.
            guard loc.x > 28, loc.x < view.bounds.width - 28,
                  loc.y > 44, loc.y < view.bounds.height - 64 else { return false }
            let vel = pan.velocity(in: view)
            return abs(vel.y) > abs(vel.x) * 1.45
        }

        @objc func handleVerticalPan(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view, view.bounds.height > 0 else { return }
            switch pan.state {
            case .began:
                let startX = pan.location(in: view).x
                let kind: PlayerAdjustmentKind = startX < view.bounds.width * 0.5 ? .brightness : .volume
                panKind = kind
                Task { @MainActor in
                    let initial = kind == .brightness
                        ? DeviceDisplayAudioHelper.shared.brightness
                        : DeviceDisplayAudioHelper.shared.currentVolume(fallbackPlayer: surface.player)
                    self.panStartValue = initial
                    self.surface.onVerticalAdjust(kind, initial)
                }
            case .changed:
                guard let kind = panKind else { return }
                let dy = -pan.translation(in: view).y
                let sensitivity = max(180, view.bounds.height * 0.62)
                let target = min(1, max(0, panStartValue + Double(dy / sensitivity)))
                surface.onVerticalAdjust(kind, target)
            case .ended, .cancelled, .failed:
                if panKind != nil {
                    panKind = nil
                    surface.onVerticalAdjustEnd()
                }
            default:
                break
            }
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
    @State private var sleepMinutes: Int?
    @State private var sleepTask: Task<Void, Never>?
    @AppStorage("listeningRate") private var rate = 1.0
    @Environment(\.verticalSizeClass) private var size
    private var track: AudioTrack? { playback.tracks.indices.contains(playback.selected) ? playback.tracks[playback.selected] : nil }

    var body: some View {
        VStack(spacing: size == .compact ? 10 : 14) {
            HStack(alignment: .center, spacing: 14) {
                Cover(name: media.coverPath, kind: .audio, resolution: .grid)
                    .frame(width: size == .compact ? 56 : 86, height: size == .compact ? 56 : 86)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(.white.opacity(0.22), lineWidth: 0.7)
                    )
                    .shadow(color: .black.opacity(0.32), radius: playback.isPaused ? 4 : 12, y: 4)
                    .scaleEffect(playback.isPaused ? 0.93 : 1.0)
                    .animation(HETheme.Motion.smooth, value: playback.isPaused)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Label("音轨 \(playback.selected + 1) / \(max(1, playback.tracks.count))", systemImage: "waveform")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.84))
                        if let sleepMinutes {
                            Label("\(sleepMinutes)m", systemImage: "moon.zzz.fill")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.white.opacity(0.18), in: Capsule())
                        }
                    }
                    Text(track?.title ?? media.title)
                        .font(.title3.bold())
                        .lineLimit(2)
                    if let artist = media.artist, !artist.isEmpty {
                        Text(artist)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(1)
                    }
                }
                Spacer()
            }
            if let problem = playback.problem { RetryView(message: problem, action: retry) }
            else if playback.loading { ProgressView().tint(.white).padding(.vertical, 12) }
            else {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    let elapsed = playback.elapsed
                    let length = playback.duration
                    let position = min(length, scrubbing ?? elapsed)
                    VStack(spacing: 6) {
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
                        }.font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.84))
                        HStack(spacing: 0) {
                            Menu {
                                ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { speed in
                                    Button {
                                        HEHaptics.selection()
                                        rate = speed
                                    } label: {
                                        if rate == speed { Label("\(speed.formatted())×", systemImage: "checkmark") }
                                        else { Text("\(speed.formatted())×") }
                                    }
                                }
                                Divider()
                                Menu("定时关闭") {
                                    Button("关闭") { setSleep(nil) }
                                    ForEach([15, 30, 60], id: \.self) { mins in
                                        Button("\(mins) 分钟") { setSleep(mins) }
                                    }
                                }
                            } label: {
                                Text("\(rate.formatted())×")
                                    .font(.callout.bold().monospacedDigit())
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }.accessibilityLabel("播放速度")
                            if playback.tracks.count > 1 {
                                control("上一音轨", icon: "backward.end.fill") {
                                    HEHaptics.light()
                                    playback.moveTrack(-1)
                                }.disabled(playback.selected == 0)
                            }
                            control("后退十五秒", icon: "gobackward.15") {
                                HEHaptics.light()
                                playback.seek(to: elapsed - 15)
                            }
                            control(playback.isPaused ? "播放音轨" : "暂停音轨",
                                    icon: playback.isPaused ? "play.circle.fill" : "pause.circle.fill", size: 46) {
                                HEHaptics.medium()
                                playback.toggle()
                            }
                            control("前进十五秒", icon: "goforward.15") {
                                HEHaptics.light()
                                playback.seek(to: elapsed + 15)
                            }.disabled(length <= 0)
                            if playback.tracks.count > 1 {
                                control("下一音轨", icon: "forward.end.fill") {
                                    HEHaptics.light()
                                    playback.moveTrack(1)
                                }.disabled(playback.selected == playback.tracks.count - 1)
                            }
                            control("字幕", icon: "text.quote") {
                                HEHaptics.light()
                                showLyrics = true
                            }.disabled(track?.lyrics == nil)
                        }.font(.title3)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, size == .compact ? 10 : 18)
        .foregroundStyle(.white)
        .background {
            ZStack {
                LinearGradient(
                    colors: [
                        MediaKind.audio.ink,
                        Color(red: 0.22, green: 0.15, blue: 0.34),
                        Color(red: 0.13, green: 0.11, blue: 0.22)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [Color(red: 0.90, green: 0.45, blue: 0.72).opacity(0.22), .clear],
                    center: .topTrailing,
                    startRadius: 10,
                    endRadius: 220
                )
            }
        }
        .onChange(of: rate, initial: true) { _, rate in playback.setRate(rate) }
        .onChange(of: playback.selected) { _, _ in scrubbing = nil }
        .onDisappear { sleepTask?.cancel() }
        .sheet(isPresented: $showLyrics) { TrackLyrics(media: media, playback: playback) }
    }

    private func setSleep(_ minutes: Int?) {
        sleepTask?.cancel()
        sleepTask = nil
        sleepMinutes = minutes
        guard let minutes else { return }
        sleepTask = Task {
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled else { return }
            playback.pause()
            sleepMinutes = nil
        }
    }

    private func control(_ label: String, icon: String, size: CGFloat = 19, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: size)).frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(HETactileButtonStyle(scale: 0.90))
        .accessibilityLabel(label)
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
                                    HEHaptics.light()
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
