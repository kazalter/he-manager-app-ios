import MetalKit
import SwiftUI

struct Live2DNativePlayer: View {
    let title: String
    let badge: String?
    let modelURL: String
    let openWebVersion: () -> Void

    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var stage: Stage?
    @State private var failure: String?
    @State private var revision = 0
    @State private var cameraRevision = 0
    @State private var fullscreen = false
    @State private var ready = false
    @State private var showTiming = ProcessInfo.processInfo.arguments.contains("--measure-live2d")
    @State private var timing = ""

    var body: some View {
        ZStack {
            Color(red: 0.035, green: 0.045, blue: 0.07).ignoresSafeArea()
            if let stage {
                Live2DMetalView(renderer: stage.renderer, interaction: stage.interaction,
                                active: scenePhase == .active, showTiming: showTiming,
                                cameraRevision: cameraRevision,
                                onPresented: { ready = true }, onTiming: { timing = $0 })
                    .id(revision)
                    .ignoresSafeArea(.container, edges: fullscreen ? .all : [])
            }
            if let failure {
                RetryView(message: failure) { revision += 1 }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .padding()
            } else if !ready {
                ProgressView("正在载入…")
                    .tint(.white)
                    .foregroundStyle(.white)
                    .padding(16)
                    .background(.black.opacity(0.7), in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            if fullscreen {
                HStack {
                    backButton.frame(width: 44, height: 44)
                    .background(.regularMaterial, in: Circle())
                    Spacer()
                    HStack(spacing: 0) {
                        options.frame(width: 44, height: 44)
                        fullscreenButton.frame(width: 44, height: 44)
                    }
                    .background(.regularMaterial, in: Capsule())
                }
                .labelStyle(.iconOnly)
                .padding(.horizontal, 12)
            }
        }
        .overlay(alignment: .bottom) {
            if showTiming && !timing.isEmpty {
                Text(timing).font(.caption.monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(8)
                    .background(.black.opacity(0.7), in: Capsule())
                    .padding()
                    .accessibilityIdentifier("live2d-timing")
                    .allowsHitTesting(false)
            }
        }
        .background(CharacterNavigationGestures().allowsHitTesting(false))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbarBackground(Color(red: 0.035, green: 0.045, blue: 0.07), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar(fullscreen ? .hidden : .visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .statusBarHidden(fullscreen)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { backButton }
            if let badge {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 2) {
                        Text(title).font(.headline).lineLimit(1)
                        Text(badge).font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                options
                fullscreenButton
            }
        }
        .task(id: revision) { await load() }
    }

    private var backButton: some View {
        Button { dismiss() } label: { Label("返回", systemImage: "chevron.backward") }
            .accessibilityIdentifier("live2d-close")
    }

    private var fullscreenButton: some View {
        Button { fullscreen.toggle() } label: {
            Label(fullscreen ? "退出全屏" : "进入全屏",
                  systemImage: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
        }
        .accessibilityIdentifier("live2d-viewer-fullscreen")
    }

    private var options: some View {
        Menu {
            Button("重置取景", systemImage: "viewfinder") { cameraRevision += 1 }
                .disabled(stage == nil)
            Button("重新载入", systemImage: "arrow.clockwise") { revision += 1 }
            Toggle("显示帧耗时", isOn: $showTiming)
            Button("对照网页版", systemImage: "safari", action: openWebVersion)
        } label: {
            Label("播放器选项", systemImage: "ellipsis.circle")
        }
        .accessibilityIdentifier("live2d-player-options")
    }

    @MainActor private func load() async {
        stage = nil
        failure = nil
        ready = false
        timing = ""
        do {
            let api = shelf.api
            let assets = try await Live2DAssets.load(api: api, modelURL: modelURL)
            try Task.checkCancellation()
            guard let device = MTLCreateSystemDefaultDevice() else {
                throw ServerError("此设备无法使用 Metal。")
            }
            let renderer = try HELive2DRenderer(modelJSON: assets.modelJSON, files: assets.files, device: device)
            if let framing = assets.framing {
                renderer.setFraming(offset: framing.offset, rootScale: framing.scale)
            }
            let storageKey = "live2d.\(api.base.absoluteString).\(api.identity?.account.id ?? 0)"
            let interaction = try Live2DInteraction(renderer: renderer, assets: assets, storageKey: storageKey)
            stage = Stage(renderer: renderer, interaction: interaction)
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private struct Stage {
        let renderer: HELive2DRenderer
        let interaction: Live2DInteraction
    }
}
