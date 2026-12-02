import SwiftUI

struct MediaDetail: View {
    let id: Int
    @EnvironmentObject private var shelf: Shelf
    @State private var media: Media?
    @State private var message: String?
    @State private var retry = 0
    @State private var saving = false
    @State private var showingViewer = false
    var body: some View {
        Group {
            if let item = media {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Cover(name: item.coverPath, kind: item.kind)
                            .frame(maxWidth: .infinity).frame(height: 240)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                        VStack(alignment: .leading, spacing: 7) {
                            Label(item.kind?.label ?? item.mediaType, systemImage: item.kind?.icon ?? "rectangle.stack")
                                .font(.subheadline.weight(.medium)).foregroundStyle(Color.heAccent)
                            Text(item.title).font(.title.bold()).textSelection(.enabled)
                            if let artist = item.artist { Text(artist).foregroundStyle(.secondary) }
                        }
                        HStack {
                            Button {
                                showingViewer = true
                            } label: {
                                Label(action(item), systemImage: item.kind == .manga ? "book" : item.kind == .image ? "photo" : "play.fill")
                                    .fontWeight(.semibold).frame(maxWidth: .infinity).padding(.vertical, 5)
                            }.buttonStyle(.borderedProminent).disabled(item.kind == nil).accessibilityIdentifier("openMedia")
                            Button {
                                Task {
                                    await update(["favorite": !item.favorite])
                                }
                            } label: {
                                Image(systemName: item.favorite ? "heart.fill" : "heart").frame(width: 32, height: 30)
                            }.buttonStyle(.bordered).disabled(saving).accessibilityIdentifier("favorite")
                                .accessibilityLabel(item.favorite ? "取消收藏" : "加入收藏")
                        }
                        if let message { Text(message).font(.callout).foregroundStyle(.red) }
                        VStack(spacing: 12) {
                            LabeledContent("评分") {
                                Menu {
                                    ForEach(0...5, id: \.self) { n in
                                        Button(n == 0 ? "清除评分" : "\(n) 星") { Task { await update(["rating": n]) } }
                                    }
                                } label: {
                                    Label(item.rating == 0 ? "未评分" : "\(item.rating) / 5", systemImage: item.rating == 0 ? "star" : "star.fill")
                                }.disabled(saving)
                            }
                            if let count = item.pageCount, count > 0 { LabeledContent("页数", value: "\(count)") }
                            if let seconds = item.duration, seconds > 0 { LabeledContent("时长", value: seconds.clockTime) }
                            if item.progress > 0 {
                                LabeledContent("上次进度", value: item.kind == .manga ? "第 \(item.progress + 1) 页" : item.progress.clockTime)
                                    .accessibilityIdentifier("savedPosition")
                                    .accessibilityValue(item.kind == .manga ? String(item.progress + 1) : String(item.progress))
                            }
                            LabeledContent("文件大小", value: ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file))
                            if !item.tags.isEmpty {
                                Divider()
                                Text(item.tags.map(\.name).joined(separator: "　")).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }.font(.subheadline)
                    }.padding().frame(maxWidth: 600).frame(maxWidth: .infinity)
                }
                .fullScreenCover(isPresented: $showingViewer, onDismiss: { retry += 1; shelf.revision += 1 }) {
                    NavigationStack {
                        Group {
                            switch item.kind {
                            case .video, .audio: PlayerView(media: item)
                            case .image, .manga: ReaderView(media: item)
                            case nil: ContentUnavailableView("不支持此媒体类型", systemImage: "questionmark")
                            }
                        }.navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("完成") { showingViewer = false }.accessibilityIdentifier("closeViewer")
                                }
                            }
                    }.tint(.heAccent)
                }
            } else if let message { RetryView(message: message) { retry += 1 } }
            else { ProgressView() }
        }
        .navigationTitle("作品详情").navigationBarTitleDisplayMode(.inline)
        .task(id: retry) {
            message = nil
            do { media = try await shelf.fetchMedia(id) }
            catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }
    @MainActor private func update(_ fields: [String: Any]) async {
        guard !saving else { return }
        saving = true
        message = nil
        defer { saving = false }
        do {
            media = try await shelf.api.patch(id, fields)
            shelf.revision += 1
        } catch { message = error.localizedDescription }
    }

    private func action(_ item: Media) -> String {
        switch item.kind {
        case .manga: item.progress > 0 ? "继续阅读" : "开始阅读"
        case .image: "查看原图"
        case .video, .audio: item.progress > 0 && item.viewStatus != "viewed" ? "继续播放" : "播放"
        case nil: "未知类型"
        }
    }
}
