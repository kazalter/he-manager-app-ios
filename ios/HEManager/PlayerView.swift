import AVKit
import Combine
import SwiftUI

private struct AudioTrack: Decodable {
    let title: String
    let duration: Double?
    let lyrics: String?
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
            if media.kind == .audio {
                AudioDeck(media: media, playback: playback) { attempt += 1 }
            } else {
                ZStack {
                Color.black
                NativePlayer(player: playback.player).accessibilityIdentifier("nativePlayer")
                if playback.loading { ProgressView().tint(.white) }
                if let error = playback.problem {
                    RetryView(message: error) { attempt += 1 }.preferredColorScheme(.dark).background(.black)
                }
                }.frame(maxHeight: .infinity)
            }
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
                    let raw = playback.player.currentTime().seconds
                    let elapsed = raw.isFinite ? max(0, raw) : 0
                    let rawDuration = playback.player.currentItem?.duration.seconds ?? 0
                    let length = rawDuration.isFinite && rawDuration > 0 ? rawDuration : track?.duration ?? 0
                    let position = min(length, scrubbing ?? elapsed)
                    VStack(spacing: 5) {
                        Slider(value: Binding(get: { position }, set: { scrubbing = $0 }), in: 0...max(1, length)) { editing in
                            if !editing, let target = scrubbing { seek(target); scrubbing = nil }
                        }.disabled(length <= 0).tint(.white).accessibilityLabel("音轨进度")
                        HStack { Text(Int(position).clockTime); Spacer(); Text(Int(length).clockTime) }.font(.caption.monospacedDigit())
                        HStack {
                            Menu { ForEach([0.75, 1, 1.25, 1.5, 2], id: \.self) { speed in
                                Button("\(speed.formatted())×") { rate = speed; applySpeed() }
                            } } label: { Text("\(rate.formatted())×").font(.callout.bold()).frame(minWidth: 38, minHeight: 44) }
                                .accessibilityLabel("播放速度")
                            Spacer()
                            Button { seek(max(0, elapsed - 15)) } label: { Image(systemName: "gobackward.15") }.accessibilityLabel("后退十五秒")
                            Spacer()
                            let paused = playback.player.timeControlStatus == .paused
                            Button {
                                if paused {
                                    if length > 0 && elapsed >= length - 0.2 { seek(0) }
                                    playback.player.play()
                                } else { playback.player.pause(); playback.save() }
                            } label: { Image(systemName: paused ? "play.circle.fill" : "pause.circle.fill").font(.system(size: 48)) }
                                .accessibilityLabel(paused ? "播放音轨" : "暂停音轨")
                            Spacer()
                            Button { seek(min(length, elapsed + 15)) } label: { Image(systemName: "goforward.15") }.accessibilityLabel("前进十五秒").disabled(length <= 0)
                            Spacer()
                            Button { showLyrics = true } label: { Image(systemName: "text.quote").frame(minWidth: 38, minHeight: 44) }
                                .accessibilityLabel("字幕").disabled(track?.lyrics == nil).opacity(track?.lyrics == nil ? 0.4 : 1)
                        }.font(.title3)
                    }
                }
            }
        }.padding(.horizontal, 20).padding(.vertical, size == .compact ? 7 : 16).foregroundStyle(.white)
            .background(LinearGradient(colors: [MediaKind.audio.ink, Color(red: 0.17, green: 0.14, blue: 0.24)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .onAppear { applySpeed() }.onChange(of: playback.selected) { _, _ in scrubbing = nil }
            .sheet(isPresented: $showLyrics) { TrackLyrics(media: media, playback: playback) }
    }
    private func seek(_ seconds: Double) {
        playback.player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
    private func applySpeed() {
        playback.player.defaultRate = Float(rate)
        if playback.player.rate > 0 { playback.player.rate = Float(rate) }
    }
}

private struct TrackLyrics: View {
    struct Line: Decodable { let t: Double; let text: String }
    struct Lyrics: Decodable { let lines: [Line] }
    let media: Media
    @ObservedObject var playback: Playback
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @State private var lines: [Line]?
    @State private var problem: String?
    @State private var retry = 0
    var body: some View {
        NavigationStack {
            Group {
                if let problem { RetryView(message: problem) { retry += 1 } }
                else if let lines, !lines.isEmpty {
                    List(Array(lines.enumerated()), id: \.offset) { _, line in
                        Button {
                            playback.player.seek(to: CMTime(seconds: line.t, preferredTimescale: 600))
                        } label: {
                            HStack(alignment: .top) {
                                Text(Int(line.t).clockTime).font(.caption.monospacedDigit()).foregroundStyle(Color.heAccent)
                                Text(line.text).foregroundStyle(.primary)
                            }
                        }
                    }.listStyle(.plain)
                } else if lines != nil { ContentUnavailableView("这条音轨没有字幕", systemImage: "text.quote") }
                else { ProgressView() }
            }.navigationTitle("音轨字幕").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { dismiss() } }
                .task(id: "\(retry)/\(playback.selected)") {
                    problem = nil; lines = nil
                    do {
                        let result = try await shelf.api.get(Lyrics.self, "audio/\(media.id)/track/\(playback.selected + 1)/lyrics")
                        try Task.checkCancellation(); lines = result.lines
                    } catch { if !Task.isCancelled { problem = error.localizedDescription } }
                }
        }
    }
}
