import AVKit
import Combine
import SwiftUI

private struct AudioTrack: Decodable {
    let title: String
    let duration: Double?
}
private struct TrackList: Decodable { let tracks: [AudioTrack] }

@MainActor
private final class Playback: ObservableObject {
    private static let audioSessionQueue = DispatchQueue(label: "com.hemanager.playback.audio-session")
    let player = AVPlayer()
    @Published var tracks: [AudioTrack] = []
    @Published var selected = 0
    @Published var loading = true
    @Published var problem: String?
    private var durations: [Double?] = []
    private var media: Media?
    private var shelf: Shelf?
    private var prefix: Double = 0
    private var periodic: Any?
    private var status: AnyCancellable?
    private var ended: AnyCancellable?
    private var generation = UUID()
    private var lastSaved: Int?
    private var active = false

    func prepare(_ media: Media, shelf: Shelf) async {
        stop()
        self.media = media
        self.shelf = shelf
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
            }
            try validate(request)
            await play(index: index, offset: offset)
        } catch { report(error, request) }
    }

    func play(index: Int, offset: Double = 0) async {
        guard let media else { return }
        save()
        clearPlayer()
        let request = UUID()
        generation = request
        selected = index
        problem = nil
        loading = true
        do {
            var start: Double = 0
            if media.kind == .audio {
                for n in 0..<index { start += try await length(at: n, request: request) }
            }
            try validate(request)
            let asset = AVURLAsset(url: try stream(index))
            guard try await asset.load(.isPlayable) else { throw ServerError("系统播放器不支持此文件的编码。") }
            try validate(request)
            let mode: AVAudioSession.Mode = media.kind == .audio ? .default : .moviePlayback
            try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
                Self.audioSessionQueue.async {
                    let session = AVAudioSession.sharedInstance()
                    do {
                        try session.setCategory(.playback, mode: mode)
                        try session.setActive(true)
                        completion.resume()
                    } catch { completion.resume(throwing: error) }
                }
            }
            try validate(request)
            let item = AVPlayerItem(asset: asset)
            prefix = start
            lastSaved = nil
            player.replaceCurrentItem(with: item)
            if offset > 0 {
                let gotThere = await player.seek(to: CMTime(seconds: offset, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                try validate(request)
                if !gotThere { throw ServerError("无法跳转到上次播放的位置。") }
            }
            status = item.publisher(for: \.status).receive(on: RunLoop.main).sink { [weak self] value in
                guard value == .failed, let self else { return }
                self.report(ServerError("无法播放此文件，请检查网络和媒体编码。"), request)
            }
            ended = NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
                .receive(on: RunLoop.main).sink { [weak self] _ in
                    guard let self, self.generation == request else { return }
                    self.save(finished: true)
                    if media.kind == .audio && index + 1 < self.tracks.count {
                        Task { if self.generation == request { await self.play(index: index + 1) } }
                    }
                }
            periodic = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 6, preferredTimescale: 1), queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.generation == request { self?.save() } }
            }
            active = true
            loading = false
            player.play()
        } catch { report(error, request) }
    }

    func save(finished: Bool = false) {
        guard active, let item = player.currentItem, item.status == .readyToPlay, let media, let shelf else { return }
        let time = item.currentTime().seconds
        guard time.isFinite, time >= 0 else { return }
        let position = Int(prefix + time)
        guard position > 0, finished || position != lastSaved else { return }
        lastSaved = position
        let complete = finished && (media.kind != .audio || selected == tracks.count - 1)
        shelf.savePosition(media.id, position, status: complete ? "viewed" : "viewing")
    }

    func stop() {
        generation = UUID()
        save()
        clearPlayer()
        Self.audioSessionQueue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func clearPlayer() {
        active = false
        if let periodic { player.removeTimeObserver(periodic); self.periodic = nil }
        ended = nil
        status = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func validate(_ request: UUID) throws {
        try Task.checkCancellation()
        if generation != request { throw CancellationError() }
    }

    private func length(at index: Int, request: UUID) async throws -> Double {
        try validate(request)
        if let known = durations[index] { return known }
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
        active = false
        loading = false
        problem = error.localizedDescription
    }
}

struct PlayerView: View {
    let media: Media
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.scenePhase) private var phase
    @StateObject private var playback = Playback()
    @State private var attempt = 0

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                NativePlayer(player: playback.player).accessibilityIdentifier("nativePlayer")
                if playback.loading { ProgressView().tint(.white) }
                if let error = playback.problem {
                    RetryView(message: error) { attempt += 1 }.preferredColorScheme(.dark).background(.black)
                }
            }.frame(maxHeight: media.kind == .audio ? 235 : .infinity)
            if media.kind == .audio {
                List(Array(playback.tracks.enumerated()), id: \.offset) { index, track in
                    Button {
                        Task { await playback.play(index: index) }
                    } label: {
                        HStack(spacing: 12) {
                            if index == playback.selected { Image(systemName: "waveform").foregroundStyle(Color.heAccent) }
                            else { Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary) }
                            Text(track.title).foregroundStyle(.primary)
                            Spacer()
                            if let duration = track.duration { Text(Int(duration).clockTime).font(.caption).foregroundStyle(.secondary) }
                        }
                    }.accessibilityIdentifier("track-\(index + 1)")
                }.listStyle(.plain)
            }
        }.task(id: attempt) { await playback.prepare(media, shelf: shelf) }
            .onChange(of: phase) { _, value in if value != .active { playback.save() } }
            .onDisappear { playback.stop() }
    }
}

private struct NativePlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = false
        return controller
    }
    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}
}
