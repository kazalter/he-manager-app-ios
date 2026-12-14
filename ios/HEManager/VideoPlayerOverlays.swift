import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

// MARK: - Video Aspect Mode

enum VideoAspectMode: String, CaseIterable, Identifiable {
    case fit, fill, stretch

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fit: "适应屏幕"
        case .fill: "裁剪铺满"
        case .stretch: "拉伸铺满"
        }
    }

    var icon: String {
        switch self {
        case .fit: "aspectratio"
        case .fill: "arrow.up.left.and.arrow.down.right.magnifyingglass"
        case .stretch: "rectangle.arrowtriangle.2.outward"
        }
    }

    var videoGravity: AVLayerVideoGravity {
        switch self {
        case .fit: .resizeAspect
        case .fill: .resizeAspectFill
        case .stretch: .resize
        }
    }

    var next: Self {
        switch self {
        case .fit: .fill
        case .fill: .stretch
        case .stretch: .fit
        }
    }
}

// MARK: - Sleep Timer

enum VideoSleepTimerOption: Equatable, Hashable {
    case off
    case endOfCurrent
    case minutes(Int)

    static let presets: [VideoSleepTimerOption] = [
        .off,
        .endOfCurrent,
        .minutes(15),
        .minutes(30),
        .minutes(60)
    ]

    var label: String {
        switch self {
        case .off: "关闭定时"
        case .endOfCurrent: "播完当前暂停"
        case .minutes(let m): "\(m) 分钟后暂停"
        }
    }
}

// MARK: - Embedded Track Selection

struct EmbeddedMediaOption: Identifiable, Equatable {
    let id: String
    let title: String
    let isSelected: Bool
    let optionIndex: Int?
}

// MARK: - Playback gestures

/// Only mounted during a seek or a speed boost. The highlight travels in playback order.
struct PlaybackChevrons: View {
    var backward = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            arrows(active: nil)
        } else {
            PhaseAnimator([0, 1, 2, 3]) { phase in
                arrows(active: phase)
            } animation: { _ in
                .easeInOut(duration: 0.15)
            }
        }
    }

    private func arrows(active: Int?) -> some View {
        HStack(spacing: -1) {
            ForEach(0..<3) { index in
                let lit = active == nil || active == index
                Image(systemName: "chevron.right")
                    .opacity(lit ? 1 : 0.42)
                    .scaleEffect(lit ? 1.12 : 0.92)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .scaleEffect(x: backward ? -1 : 1)
        .accessibilityHidden(true)
    }
}

struct PlaybackSpeedHUD: View {
    var body: some View {
        HStack(spacing: 9) {
            PlaybackChevrons()
                .font(.system(size: 12, weight: .heavy))
            Text("2×")
                .font(.system(.headline, design: .rounded, weight: .bold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 17)
        .frame(minHeight: 38)
        .background(HECinemaGlass.capsuleBackground())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("2 倍速播放中")
        .accessibilityIdentifier("video-speed-boost")
    }
}

// MARK: - Gesture HUD (Brightness / Volume)

enum PlayerAdjustmentKind: Equatable {
    case brightness
    case volume
}

struct PlayerAdjustmentHUD: View {
    let kind: PlayerAdjustmentKind
    let value: Double

    private var icon: String {
        switch kind {
        case .brightness:
            if value < 0.35 { return "sun.min.fill" }
            return "sun.max.fill"
        case .volume:
            if value <= 0.01 { return "speaker.slash.fill" }
            if value < 0.35 { return "speaker.wave.1.fill" }
            if value < 0.70 { return "speaker.wave.2.fill" }
            return "speaker.wave.3.fill"
        }
    }

    private var title: String {
        kind == .brightness ? "亮度" : "音量"
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.84))
                    Spacer(minLength: 8)
                    Text("\(Int((min(1, max(0, value)) * 100).rounded()))%")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                }

                Capsule()
                    .fill(.white.opacity(0.24))
                    .frame(width: 128, height: 5)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(Color.white)
                            .scaleEffect(x: CGFloat(min(1, max(0.02, value))), y: 1, anchor: .leading)
                    }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(HECinemaGlass.capsuleBackground())
        .shadow(color: .black.opacity(0.32), radius: 12, y: 4)
    }
}

// MARK: - System Volume & Brightness Helper

@MainActor
final class DeviceDisplayAudioHelper {
    static let shared = DeviceDisplayAudioHelper()
    private var volumeView: MPVolumeView?

    var brightness: Double {
        Double(activeScreen?.brightness ?? UIScreen.main.brightness)
    }

    func setBrightness(_ value: Double) {
        let clamped = CGFloat(min(1, max(0, value)))
        if let screen = activeScreen {
            screen.brightness = clamped
        } else {
            UIScreen.main.brightness = clamped
        }
    }

    func currentVolume(fallbackPlayer player: AVPlayer) -> Double {
        if let slider = systemVolumeSlider() {
            return Double(slider.value)
        }
        return Double(player.volume)
    }

    func setVolume(_ value: Double, fallbackPlayer player: AVPlayer) {
        let clamped = Float(min(1, max(0, value)))
        if let slider = systemVolumeSlider() {
            slider.value = clamped
            slider.sendActions(for: .valueChanged)
        } else {
            player.volume = clamped
        }
        if clamped > 0.01 && player.isMuted {
            player.isMuted = false
        }
    }

    private var activeScreen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return (scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first)?.screen
    }

    private func systemVolumeSlider() -> UISlider? {
        if volumeView == nil {
            let view = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 1, height: 1))
            view.alpha = 0.001
            view.isUserInteractionEnabled = false
            volumeView = view
        }
        guard let volumeView else { return nil }
        if volumeView.superview == nil {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let window = scenes.first(where: { $0.activationState == .foregroundActive })?.windows.first(where: \.isKeyWindow)
                ?? scenes.first?.windows.first
            window?.addSubview(volumeView)
        }
        return volumeView.subviews.compactMap { $0 as? UISlider }.first
    }
}

// MARK: - Picture in Picture Controller Bridge

@MainActor
final class VideoPiPBridge: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    @Published private(set) var isPossible = false
    @Published private(set) var isActive = false

    private var controller: AVPictureInPictureController?
    private var observation: NSKeyValueObservation?

    func attach(to layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            isPossible = false
            return
        }
        if controller?.playerLayer === layer { return }
        detach()
        guard let pip = AVPictureInPictureController(playerLayer: layer) else {
            isPossible = false
            return
        }
        pip.delegate = self
        pip.canStartPictureInPictureAutomaticallyFromInline = false
        controller = pip
        isPossible = pip.isPictureInPicturePossible
        observation = pip.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] ctrl, _ in
            let possible = ctrl.isPictureInPicturePossible
            Task { @MainActor [weak self] in
                self?.isPossible = possible
            }
        }
    }

    func toggle() {
        guard let controller else { return }
        if controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
        }
    }

    func detach() {
        observation?.invalidate()
        observation = nil
        controller?.delegate = nil
        controller = nil
        isPossible = false
        isActive = false
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in self.isActive = true }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        Task { @MainActor in self.isActive = false }
    }
}

// MARK: - Video Playlist Drawer (Embedded Frosted Sheet / Side Panel)

struct VideoPlaylistDrawer: View {
    let items: [Media]
    let currentIndex: Int
    let isLandscape: Bool
    let safeInsets: EdgeInsets
    let playbackOrder: VideoPlaybackOrder
    let hasMore: Bool
    let loadingMore: Bool
    let onSelect: (Int) -> Void
    let onCycleOrder: () -> Void
    let onLoadMore: (() -> Void)?
    let onDismiss: () -> Void

    @State private var headerDragOffset: CGFloat = 0
    @State private var horizontalSwipeActive = false

    var body: some View {
        ZStack(alignment: isLandscape ? .trailing : .bottom) {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)
                .transition(.opacity)

            panelContent
                .offset(y: isLandscape ? 0 : headerDragOffset)
                .transition(isLandscape
                    ? .move(edge: .trailing).combined(with: .opacity)
                    : .move(edge: .bottom).combined(with: .opacity))
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 18)
                .onChanged { value in
                    if abs(value.translation.width) > max(18, abs(value.translation.height) * 1.2) {
                        horizontalSwipeActive = true
                    }
                }
                .onEnded { _ in
                    DispatchQueue.main.async {
                        horizontalSwipeActive = false
                    }
                }
        )
        .ignoresSafeArea()
    }

    private var panelContent: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                if !isLandscape {
                    Capsule()
                        .fill(.white.opacity(0.32))
                        .frame(width: 38, height: 4)
                        .padding(.top, 10)
                        .padding(.bottom, 6)
                }

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("播放列表")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                        Text("共 \(items.count)\(hasMore ? "+" : "") 部视频")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.68))
                            .monospacedDigit()
                    }

                    Spacer()

                    Button {
                        HEHaptics.selection()
                        onCycleOrder()
                    } label: {
                        Label(playbackOrder.label, systemImage: playbackOrder.icon)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.white.opacity(0.14), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                    }
                    .buttonStyle(HETactileButtonStyle(scale: 0.95))

                    Button {
                        HEHaptics.light()
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white.opacity(0.88))
                            .frame(width: 30, height: 30)
                            .background(.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(HETactileButtonStyle(scale: 0.92))
                    .accessibilityLabel("关闭播放列表")
                }
                .padding(.horizontal, 16)
                .padding(.top, isLandscape ? max(16, safeInsets.top + 10) : 8)
                .padding(.bottom, 12)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { value in
                        guard !isLandscape else { return }
                        headerDragOffset = max(0, value.translation.height)
                    }
                    .onEnded { value in
                        guard !isLandscape else { return }
                        if value.translation.height > 75 || value.predictedEndTranslation.height > 140 {
                            headerDragOffset = 0
                            onDismiss()
                        } else {
                            withAnimation(HETheme.Motion.snappy) {
                                headerDragOffset = 0
                            }
                        }
                    }
            )

            Divider().overlay(.white.opacity(0.14))

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                            let isPlaying = idx == currentIndex
                            Button {
                                guard !horizontalSwipeActive else { return }
                                HEHaptics.selection()
                                onSelect(idx)
                            } label: {
                                playlistRow(item: item, index: idx, isPlaying: isPlaying)
                            }
                            .buttonStyle(HETactileButtonStyle(scale: 0.98))
                            .id(idx)
                            .accessibilityIdentifier("playlist-item-\(idx)")
                        }

                        if hasMore, let onLoadMore {
                            Button {
                                HEHaptics.light()
                                onLoadMore()
                            } label: {
                                HStack(spacing: 8) {
                                    if loadingMore {
                                        ProgressView().tint(.white).controlSize(.small)
                                    } else {
                                        Image(systemName: "arrow.down.circle")
                                    }
                                    Text(loadingMore ? "正在载入更多视频…" : "载入更多视频")
                                        .font(.subheadline.weight(.semibold))
                                }
                                .foregroundStyle(.white.opacity(0.88))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
                                )
                            }
                            .disabled(loadingMore)
                            .padding(.top, 4)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .padding(.bottom, max(18, safeInsets.bottom + 14))
                }
                .onAppear {
                    proxy.scrollTo(currentIndex, anchor: .center)
                }
            }
        }
        .frame(
            maxWidth: isLandscape ? 336 : .infinity,
            maxHeight: isLandscape ? .infinity : 430
        )
        .padding(.trailing, isLandscape ? safeInsets.trailing : 0)
        .background {
            if isLandscape {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(Color.black.opacity(0.56))
                    .overlay(alignment: .leading) {
                        Rectangle().fill(.white.opacity(0.14)).frame(width: 0.5)
                    }
                    .ignoresSafeArea()
            } else {
                UnevenRoundedRectangle(
                    topLeadingRadius: 24,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 24,
                    style: .continuous
                )
                .fill(.ultraThinMaterial)
                .overlay(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 24,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: 24,
                        style: .continuous
                    )
                    .fill(Color.black.opacity(0.58))
                )
                .overlay(
                    UnevenRoundedRectangle(
                        topLeadingRadius: 24,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: 24,
                        style: .continuous
                    )
                    .strokeBorder(.white.opacity(0.16), lineWidth: 0.6)
                )
                .ignoresSafeArea(edges: .bottom)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func playlistRow(item: Media, index: Int, isPlaying: Bool) -> some View {
        HStack(spacing: 11) {
            ZStack(alignment: .bottomTrailing) {
                Cover(name: item.coverPath, kind: .video, resolution: .thumb)
                    .frame(width: 82, height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(isPlaying ? HETheme.accentFill : .white.opacity(0.14), lineWidth: isPlaying ? 1.5 : 0.5)
                    )

                if let duration = item.duration, duration > 0 {
                    Text(duration.clockTime)
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.70), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .padding(4)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.subheadline.weight(isPlaying ? .bold : .medium))
                    .foregroundStyle(isPlaying ? Color.white : .white.opacity(0.88))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 6) {
                    Text("#\(index + 1)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(isPlaying ? Color.heAccent : .white.opacity(0.55))
                    if let artist = item.artist, !artist.isEmpty {
                        Text(artist)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                    }
                    if item.favorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(HETheme.rose)
                    }
                }
            }

            Spacer(minLength: 4)

            if isPlaying {
                Label("播放中", systemImage: "waveform")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(HETheme.accentFill, in: Capsule())
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isPlaying ? HETheme.accentFill.opacity(0.22) : .white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isPlaying ? HETheme.accentFill.opacity(0.55) : .white.opacity(0.08), lineWidth: 0.6)
        )
    }
}
