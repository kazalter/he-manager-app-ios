import SwiftUI

struct NamespacedTag: Decodable, Identifiable {
    let id: Int
    let name: String
    let namespace: String?
    let count: Int?

    var label: String {
        guard let namespace, !namespace.isEmpty, namespace != "general" else { return name }
        return "\(namespace):\(name)"
    }
}

struct MediaDetailRecord: Decodable {
    var media: Media
    let tags: [NamespacedTag]
    let sourceUrl: String?
    let relativePath: String?
    let createdAt: String?
    let width: Int?
    let height: Int?
    let fileExtension: String?
    let isMissing: Bool
    let duplicateStatus: String?

    private enum CodingKeys: String, CodingKey {
        case tags, sourceUrl, relativePath, createdAt, width, height, isMissing, duplicateStatus
        case fileExtension = "extension"
    }

    init(from decoder: Decoder) throws {
        media = try Media(from: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        tags = try fields.decodeIfPresent([NamespacedTag].self, forKey: .tags) ?? []
        sourceUrl = try fields.decodeIfPresent(String.self, forKey: .sourceUrl)
        relativePath = try fields.decodeIfPresent(String.self, forKey: .relativePath)
        createdAt = try fields.decodeIfPresent(String.self, forKey: .createdAt)
        width = try fields.decodeIfPresent(Int.self, forKey: .width)
        height = try fields.decodeIfPresent(Int.self, forKey: .height)
        fileExtension = try fields.decodeIfPresent(String.self, forKey: .fileExtension)
        isMissing = try fields.decodeIfPresent(Bool.self, forKey: .isMissing) ?? false
        duplicateStatus = try fields.decodeIfPresent(String.self, forKey: .duplicateStatus)
    }

    var sourceLink: URL? {
        guard let sourceUrl, let url = URL(string: sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host, !host.isEmpty,
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        return url
    }
}

func mediaTimestamp(_ raw: String?) -> Date? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    // SQLAlchemy returns UTC timestamps without a zone on SQLite.
    let hasZone = trimmed.count > 10 && trimmed.dropFirst(10).contains(where: { "Zz+-".contains($0) })
    let text = hasZone ? trimmed : trimmed + "Z"
    return (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        ?? (try? Date(text, strategy: .iso8601))
}

enum ViewingStatus: String, CaseIterable {
    case unviewed, viewing, viewed

    var label: String {
        switch self {
        case .unviewed: "未开始"
        case .viewing: "进行中"
        case .viewed: "已看完"
        }
    }
}

private struct MediaDiscardPreview: Decodable {
    struct File: Decodable {
        let relativePath: String
        let exists: Bool
        let isDirectory: Bool
    }

    let title: String
    let sourceType: String?
    let previewHash: String
    let mediaCount: Int
    let fileSize: Int64
    let scope: String
    let message: String
    let files: [File]
}

private struct MediaDiscardResult: Decodable {
    let cleanupStatus: String
    let cleanupError: String?
}

struct MediaDetail: View {
    let id: Int
    var neighbors: [Media] = []
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @State private var record: MediaDetailRecord?
    @State private var message: String?
    @State private var notice: String?
    @State private var retry = 0
    private struct ViewerLaunch: Identifiable {
        let id = UUID()
        let startPage: Int?
    }

    @State private var editing = false
    @State private var saving = false
    @State private var viewerLaunch: ViewerLaunch?
    @State private var mangaPageCount: Int?
    @State private var discardPreview: MediaDiscardPreview?
    @State private var showingDiscard = false

    private var isAdmin: Bool { shelf.api.identity?.account.isAdmin == true }

    var body: some View {
        Group {
            if let record {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        heading(record)
                        primaryActions(record.media)
                        if let message { Text(message).font(.callout).foregroundStyle(.red) }
                        if let notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
                        metadata(record)
                        if !record.tags.isEmpty { tagSection(record.tags) }
                        if record.media.kind == .manga {
                            mangaPagesSection(record.media)
                        }
                    }
                    .padding().frame(maxWidth: 600).frame(maxWidth: .infinity)
                }
                .refreshable { if !saving { await load() } }
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button { editing = true } label: {
                            Image(systemName: "pencil").accessibilityLabel("整理作品")
                        }.disabled(saving)
                        if isAdmin { organizeMenu(record).disabled(saving) }
                    }
                }
                .sheet(isPresented: $editing) {
                    WorkEditor(record: record) { self.record = $0 }
                }
                .sheet(isPresented: $showingDiscard, onDismiss: { discardPreview = nil }) {
                    if let discardPreview { discardSheet(discardPreview) }
                }
                .fullScreenCover(item: $viewerLaunch, onDismiss: {
                    Task { await refreshAfterViewer() }
                }) { launch in
                    MediaStage(first: record.media, neighbors: neighbors, initialPage: launch.startPage) { viewerLaunch = nil }
                }
            } else if let message { RetryView(message: message) { retry += 1 } }
            else { ProgressView() }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("作品详情").navigationBarTitleDisplayMode(.inline)
        .task(id: retry) { await load() }
    }

    private func heading(_ record: MediaDetailRecord) -> some View {
        let item = record.media
        return ZStack(alignment: .bottomLeading) {
            Cover(name: item.coverPath, kind: item.kind)
            LinearGradient(colors: [.clear, .black.opacity(0.20), .black.opacity(0.88)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 8) {
                Label(item.kind?.label ?? item.mediaType, systemImage: item.kind?.icon ?? "rectangle.stack")
                    .font(.caption.weight(.bold))
                Text(item.title).font(.title.bold()).textSelection(.enabled)
                if let artist = item.artist, !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    NavigationLink {
                        CreatorWorks(artist: artist, source: item.sourceSite, sourceURL: record.sourceLink)
                    } label: {
                        HStack(spacing: 5) {
                            Label(artist, systemImage: "person.crop.circle")
                            Image(systemName: "chevron.forward").font(.caption2.weight(.semibold))
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 11).padding(.vertical, 7)
                        .background(.black.opacity(0.35), in: Capsule())
                    }.buttonStyle(.plain)
                }
            }.foregroundStyle(.white).padding(18)
        }.frame(minHeight: 242).clipShape(RoundedRectangle(cornerRadius: 15))
    }

    private func primaryActions(_ item: Media) -> some View {
        HStack {
            Button {
                viewerLaunch = ViewerLaunch(startPage: nil)
            } label: {
                Label(action(item), systemImage: item.kind == .manga ? "book" : item.kind == .image ? "photo" : "play.fill")
                    .fontWeight(.semibold).frame(maxWidth: .infinity).padding(.vertical, 5)
            }.buttonStyle(.borderedProminent).disabled(item.kind == nil || saving).accessibilityIdentifier("openMedia")
                .transaction { $0.animation = nil }
            Button { Task { await update(["favorite": !item.favorite]) } } label: {
                Image(systemName: item.favorite ? "heart.fill" : "heart").frame(width: 32, height: 30)
            }.buttonStyle(.bordered).disabled(saving).accessibilityIdentifier("favorite")
                .accessibilityLabel(item.favorite ? "取消收藏" : "加入收藏")
        }
    }

    private func metadata(_ record: MediaDetailRecord) -> some View {
        let item = record.media
        return VStack(spacing: 12) {
            LabeledContent("评分") {
                Menu {
                    ForEach(0...5, id: \.self) { n in
                        Button {
                            Task { await update(["rating": n]) }
                        } label: {
                            if n == item.rating { Label(ratingTitle(n), systemImage: "checkmark") }
                            else { Text(ratingTitle(n)) }
                        }
                    }
                } label: {
                    Label(item.rating == 0 ? "未评分" : "\(item.rating) / 5", systemImage: item.rating == 0 ? "star" : "star.fill")
                }.disabled(saving).accessibilityLabel("评分").accessibilityValue(ratingTitle(item.rating))
            }
            LabeledContent("观看状态") {
                let current = ViewingStatus(rawValue: item.viewStatus)
                Menu {
                    ForEach(ViewingStatus.allCases, id: \.self) { status in
                        Button {
                            Task { await update(["view_status": status.rawValue]) }
                        } label: {
                            if current == status { Label(status.label, systemImage: "checkmark") }
                            else { Text(status.label) }
                        }
                    }
                } label: {
                    Label(current?.label ?? item.viewStatus, systemImage: "chevron.up.chevron.down")
                }.disabled(saving).accessibilityLabel("观看状态").accessibilityValue(current?.label ?? item.viewStatus)
            }
            if let count = item.pageCount, count > 0 { LabeledContent("页数", value: "\(count)") }
            if let seconds = item.duration, seconds > 0 { LabeledContent("时长", value: seconds.clockTime) }
            if let width = record.width, let height = record.height, width > 0, height > 0 {
                LabeledContent("分辨率", value: "\(width) × \(height)")
            }
            if item.progress > 0 {
                LabeledContent("上次进度", value: item.kind == .manga ? "第 \(item.progress + 1) 页" : item.progress.clockTime)
                    .accessibilityIdentifier("savedPosition")
                    .accessibilityValue(item.kind == .manga ? String(item.progress + 1) : String(item.progress))
            }
            LabeledContent("文件大小", value: fileSizeLabel(item.fileSize, extension: record.fileExtension))
            if let fileExtension = record.fileExtension, !fileExtension.isEmpty {
                LabeledContent("文件格式", value: formatLabel(fileExtension))
            }
            if let duplicate = duplicateLabel(record.duplicateStatus) {
                LabeledContent("查重状态", value: duplicate)
            }
            if let relativePath = record.relativePath, !relativePath.isEmpty {
                LabeledContent("相对路径") { Text(relativePath).multilineTextAlignment(.trailing).textSelection(.enabled) }
            }
            if let created = record.createdAt { LabeledContent("入库时间", value: dateLabel(created)) }
            if let opened = item.lastOpenedAt { LabeledContent("最近打开", value: dateLabel(opened)) }
            if record.isMissing {
                Label("本地文件缺失", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let site = item.sourceSite, !site.isEmpty {
                LabeledContent("来源") {
                    Text(site.uppercased()).font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.heAccent.opacity(0.14), in: Capsule())
                }
            }
            if let url = record.sourceLink {
                Link(destination: url) { Label("查看原链接", systemImage: "arrow.up.right.square") }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.font(.subheadline).padding(16).background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))
    }

    private func tagSection(_ tags: [NamespacedTag]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("标签").font(.headline)
            TagFlow {
                ForEach(tags) { tag in
                    Text(tag.label).font(.caption.weight(.medium))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(16).background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))
    }

    @ViewBuilder
    private func mangaPagesSection(_ item: Media) -> some View {
        let total = mangaPageCount ?? item.pageCount ?? 0
        if total > 0 {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("页面预览").font(.headline)
                    Spacer()
                    Text("\(total) 页").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 10)], spacing: 10) {
                    ForEach(0..<total, id: \.self) { pageIndex in
                        Button {
                            viewerLaunch = ViewerLaunch(startPage: pageIndex)
                        } label: {
                            MangaPageThumbCell(
                                mediaID: item.id,
                                pageIndex: pageIndex,
                                isCurrent: item.progress == pageIndex && item.progress > 0
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("manga-page-thumb-\(pageIndex + 1)")
                        .accessibilityLabel("第 \(pageIndex + 1) 页")
                    }
                }
            }
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))
        }
    }

    private func organizeMenu(_ record: MediaDetailRecord) -> some View {
        Menu {
            Button { Task { await recheck() } } label: {
                Label("重新检查文件", systemImage: "doc.badge.magnifyingglass")
            }
            if record.media.kind == .video {
                Button { Task { await regenerateThumbnail(previous: record.media.coverPath) } } label: {
                    Label("刷新缩略图", systemImage: "photo")
                }
            }
            Button(role: .destructive) { Task { await previewDiscard() } } label: {
                Label("丢弃作品", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis.circle").accessibilityLabel("管理操作")
        }
    }

    private func discardSheet(_ preview: MediaDiscardPreview) -> some View {
        NavigationStack {
            List {
                Section {
                    Text(preview.title).font(.headline)
                    if let sourceType = preview.sourceType, !sourceType.isEmpty {
                        LabeledContent("来源类型", value: sourceType.uppercased())
                    }
                    LabeledContent("删除范围", value: preview.scope)
                    LabeledContent("入库作品", value: "\(preview.mediaCount)")
                    LabeledContent("文件大小", value: ByteCountFormatter.string(fromByteCount: preview.fileSize, countStyle: .file))
                    Text(preview.message).font(.footnote).foregroundStyle(.secondary)
                }
                Section("本地文件") {
                    if preview.files.isEmpty { Text("没有本地文件").foregroundStyle(.secondary) }
                    ForEach(preview.files.indices, id: \.self) { index in
                        let file = preview.files[index]
                        LabeledContent {
                            Text(file.exists ? (file.isDirectory ? "目录" : "文件") : "已缺失")
                        } label: {
                            Text(file.relativePath).textSelection(.enabled)
                        }
                    }
                }
                Section {
                    if let message { Text(message).foregroundStyle(.red) }
                    Button("确认丢弃", role: .destructive) { Task { await discard(preview) } }
                        .disabled(saving)
                }
            }
            .navigationTitle("确认丢弃作品").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showingDiscard = false }.disabled(saving)
                }
            }
        }.interactiveDismissDisabled(saving)
    }

    @MainActor private func load() async {
        message = nil
        do {
            let result = try await shelf.api.get(MediaDetailRecord.self, "mobile/media/\(id)")
            try Task.checkCancellation()
            if !saving { record = result }
            if result.media.kind == .manga {
                if let known = result.media.pageCount, known > 0 {
                    mangaPageCount = known
                } else {
                    struct PageCountReply: Decodable { let totalPages: Int }
                    if let pages = try? await shelf.api.get(PageCountReply.self, "mobile/manga/\(id)/pages"), !Task.isCancelled {
                        mangaPageCount = pages.totalPages
                    }
                }
            }
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }

    @MainActor private func refreshAfterViewer() async {
        // Refresh silently without toggling `saving`, avoiding button disable flicker on dismiss.
        do {
            let updated = try await shelf.fetchMedia(id)
            try Task.checkCancellation()
            if !saving {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    record?.media = updated
                }
                shelf.revision += 1
            }
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }

    @MainActor private func update(_ fields: [String: Any]) async {
        await perform {
            let data = try await shelf.api.data("media/\(id)", method: "PATCH", body: fields).0
            record = try shelf.api.decode(MediaDetailRecord.self, data)
            shelf.revision += 1
        }
    }

    @MainActor private func recheck() async {
        await perform {
            do {
                let data = try await shelf.api.data("media/\(id)/recheck", method: "POST").0
                record = try shelf.api.decode(MediaDetailRecord.self, data)
                notice = "已重新检查文件。"
            } catch let error as ServerError where error.status == 404 {
                if let refreshed = try? await shelf.api.get(MediaDetailRecord.self, "mobile/media/\(id)") {
                    record = refreshed
                }
                shelf.revision += 1
                throw error
            }
            shelf.revision += 1
        }
    }

    @MainActor private func regenerateThumbnail(previous: String?) async {
        await perform {
            _ = try await shelf.api.data("media/\(id)/regenerate-thumbnail", method: "POST")
            notice = "已提交缩略图刷新。"
            for _ in 0..<6 {
                try await Task.sleep(for: .seconds(1))
                let result = try await shelf.api.get(MediaDetailRecord.self, "mobile/media/\(id)")
                if result.media.coverPath != previous {
                    record = result
                    shelf.revision += 1
                    notice = "已更新缩略图。"
                    return
                }
            }
            shelf.revision += 1
        }
    }

    @MainActor private func previewDiscard() async {
        await perform {
            let data = try await shelf.api.data("discard/preview", method: "POST",
                                                body: ["kind": "media", "target_id": id]).0
            discardPreview = try shelf.api.decode(MediaDiscardPreview.self, data)
            showingDiscard = true
        }
    }

    @MainActor private func discard(_ preview: MediaDiscardPreview) async {
        await perform {
            let body: [String: Any] = ["kind": "media", "target_id": id, "confirm": true, "preview_hash": preview.previewHash]
            do {
                let data = try await shelf.api.data("discard", method: "POST", body: body).0
                let result = try shelf.api.decode(MediaDiscardResult.self, data)
                shelf.revision += 1
                showingDiscard = false
                if result.cleanupStatus != "completed" {
                    shelf.syncError = result.cleanupError ?? "作品已丢弃。请到丢弃记录查看文件清理状态。"
                }
                dismiss()
            } catch let error as ServerError where error.status == 409 {
                showingDiscard = false
                throw error
            }
        }
    }

    @MainActor private func perform(_ operation: () async throws -> Void) async {
        guard !saving else { return }
        saving = true
        message = nil
        notice = nil
        defer { saving = false }
        do { try await operation() }
        catch { if !Task.isCancelled { message = error.localizedDescription } }
    }

    private func ratingTitle(_ rating: Int) -> String { rating == 0 ? "未评分" : "\(rating) 星" }

    private func fileSizeLabel(_ bytes: Int64, extension fileExtension: String?) -> String {
        if bytes == 0, fileExtension == ".dir" { return "本地目录" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func formatLabel(_ raw: String) -> String {
        if raw == ".dir" { return "目录" }
        let clean = raw.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return clean.isEmpty ? raw : clean.uppercased()
    }

    private func duplicateLabel(_ status: String?) -> String? {
        guard let status, !status.isEmpty, status != "unique" else { return nil }
        switch status {
        case "strong_duplicate": return "强重复"
        case "suspected_duplicate": return "疑似重复"
        case "weak_suspected": return "弱疑似重复"
        case "dedup_excluded": return "已查重排除"
        case "checking", "dedup_pending": return "查重检测中"
        case "dedup_error": return "查重异常"
        default: return status
        }
    }

    private func dateLabel(_ raw: String) -> String {
        mediaTimestamp(raw)?.formatted(date: .abbreviated, time: .shortened) ?? raw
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

private struct TagFlow: Layout {
    private let spacing: CGFloat = 7

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(subviews, width: bounds.width)
        for (subview, frame) in zip(subviews, layout.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        var frames: [CGRect] = []
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let size = ideal.width <= width ? ideal : subview.sizeThatFits(.init(width: width, height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            widest = max(widest, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: widest, height: y + rowHeight), frames)
    }
}

private struct MangaPageThumbCell: View {
    let mediaID: Int
    let pageIndex: Int
    let isCurrent: Bool
    @EnvironmentObject private var shelf: Shelf
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color(.tertiarySystemFill)
            if let image {
                GeometryReader { bounds in
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: bounds.size.width, height: bounds.size.height)
                        .clipped()
                }
            } else {
                Image(systemName: "photo")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text("\(pageIndex + 1)")
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.black.opacity(0.65), in: Capsule())
                .padding(5)
        }
        .aspectRatio(0.72, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isCurrent ? Color.heAccent : Color.clear, lineWidth: 2)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .task(id: "\(mediaID)/\(pageIndex)") {
            let key = "manga-page-thumb/\(mediaID)/\(pageIndex)" as NSString
            if let cached = shelf.covers.object(forKey: key) {
                image = cached
                return
            }
            guard let bytes = try? await shelf.api.data(
                "mobile/manga/\(mediaID)/page/\(pageIndex)",
                query: [.init(name: "thumbnail", value: "true")]
            ).0,
                  let decoded = try? await decodedImage(bytes, maxPixels: 320),
                  !Task.isCancelled else { return }
            shelf.covers.setObject(decoded, forKey: key, cost: Int(decoded.size.width * decoded.size.height) * 4)
            image = decoded
        }
    }
}

private struct MediaStage: View {
    let lineup: [Media]
    let initialPage: Int?
    let close: () -> Void
    @ObservedObject private var orientation = OrientationLock.shared
    @State private var index: Int
    @State private var chromeVisible = false
    @State private var imageZoomed = false
    @State private var dismissDragY: CGFloat = 0
    @State private var edgeDragX: CGFloat = 0

    init(first: Media, neighbors: [Media], initialPage: Int? = nil, close: @escaping () -> Void) {
        let candidates = neighbors.filter { $0.mediaType == first.mediaType }
        if (first.kind == .video || first.kind == .image), let n = candidates.firstIndex(where: { $0.id == first.id }) {
            self.lineup = candidates
            _index = State(initialValue: n)
        } else { lineup = [first]; _index = State(initialValue: 0) }
        self.initialPage = initialPage
        self.close = close
    }

    private var current: Media { lineup[index] }

    private var canPullDownToDismiss: Bool {
        switch current.kind {
        case .video: !orientation.isLandscape
        case .image: !imageZoomed
        default: false
        }
    }

    var body: some View {
        Group {
            if current.kind == .audio {
                NavigationStack {
                    PlayerView(media: current)
                        .navigationTitle(current.title)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("完成", action: dismissStage).accessibilityIdentifier("closeViewer")
                            }
                        }
                }
                .tint(.heAccent)
            } else {
                GeometryReader { proxy in
                    ZStack {
                        Color.black
                            .opacity(max(0.35, 1.0 - Double(max(dismissDragY, edgeDragX)) / 520.0))
                            .ignoresSafeArea()
                        immersiveContent(safeInsets: proxy.safeAreaInsets)
                            .offset(x: edgeDragX, y: dismissDragY)
                            .scaleEffect(max(0.90, 1.0 - max(dismissDragY, edgeDragX) / 2200.0))
                            .overlay(alignment: .leading) {
                                EdgeBackSwipeZone(
                                    onDrag: { dx in edgeDragX = dx },
                                    onCommit: handleEdgeBack,
                                    onCancel: { withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) { edgeDragX = 0 } }
                                )
                                .frame(width: 24)
                                .padding(.vertical, 92)
                            }
                            .simultaneousGesture(pullDownGesture)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
                .background(Color.black.ignoresSafeArea())
                .statusBarHidden(!chromeVisible)
                .persistentSystemOverlays(chromeVisible ? .automatic : .hidden)
                .tint(.white)
                .onAppear {
                    chromeVisible = false
                    if current.kind == .video { orientation.enterVideoPortrait() }
                }
                .onDisappear {
                    if current.kind == .video { orientation.restoreDefault() }
                }
                .onChange(of: index) { _, _ in
                    imageZoomed = false
                    dismissDragY = 0
                }
            }
        }
    }

    @ViewBuilder
    private func immersiveContent(safeInsets: EdgeInsets) -> some View {
        switch current.kind {
        case .video:
            TabView(selection: $index) {
                ForEach(Array(lineup.enumerated()), id: \.element.id) { idx, entry in
                    Group {
                        if abs(idx - index) <= 1 {
                            PlayerView(
                                media: entry,
                                isActive: idx == index,
                                positionText: lineup.count > 1 ? "\(idx + 1) / \(lineup.count)" : nil,
                                onClose: dismissStage,
                                onChromeChange: { visible in
                                    if idx == index { chromeVisible = visible }
                                },
                                onVideoEnded: { order in
                                    guard idx == index, lineup.count > 1 else { return }
                                    switch order {
                                    case .loopOne:
                                        break
                                    case .sequential:
                                        withAnimation(.easeInOut(duration: 0.25)) {
                                            index = (index + 1) % lineup.count
                                        }
                                    case .shuffle:
                                        let others = lineup.indices.filter { $0 != index }
                                        if let nextIndex = others.randomElement() {
                                            withAnimation(.easeInOut(duration: 0.25)) {
                                                index = nextIndex
                                            }
                                        }
                                    }
                                }
                            )
                            .safeAreaPadding(safeInsets)
                        } else {
                            Color.black
                        }
                    }
                    .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            .accessibilityIdentifier("videoPager")
        case .image:
            TabView(selection: $index) {
                ForEach(Array(lineup.enumerated()), id: \.element.id) { idx, entry in
                    Group {
                        if abs(idx - index) <= 1 {
                            ReaderView(
                                media: entry,
                                positionText: lineup.count > 1 ? "\(idx + 1) / \(lineup.count)" : nil,
                                onClose: dismissStage,
                                onChromeChange: { visible in
                                    if idx == index { chromeVisible = visible }
                                },
                                onZoomChange: { zoomed in
                                    if idx == index { imageZoomed = zoomed }
                                }
                            )
                            .safeAreaPadding(safeInsets)
                        } else {
                            Color.black
                        }
                    }
                    .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            .accessibilityIdentifier("imagePager")
        case .manga:
            ReaderView(
                media: current,
                initialPage: initialPage,
                onClose: dismissStage,
                onChromeChange: { chromeVisible = $0 }
            )
        case .audio:
            EmptyView()
        case nil:
            ZStack(alignment: .topLeading) {
                ContentUnavailableView("不支持此媒体类型", systemImage: "questionmark")
                    .preferredColorScheme(.dark)
                Button(action: dismissStage) {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .padding(.top, 12).padding(.leading, 16)
                .accessibilityIdentifier("closeViewer")
                .accessibilityLabel("返回")
            }
        }
    }

    private var pullDownGesture: some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { value in
                guard canPullDownToDismiss,
                      edgeDragX == 0,
                      value.translation.height > 18,
                      value.translation.height > abs(value.translation.width) * 1.6 else { return }
                dismissDragY = value.translation.height
            }
            .onEnded { value in
                guard dismissDragY > 0 else { return }
                if value.translation.height > 110 || value.predictedEndTranslation.height > 200 {
                    dismissStage()
                } else {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) { dismissDragY = 0 }
                }
            }
    }

    private func handleEdgeBack() {
        edgeDragX = 0
        if current.kind == .video && orientation.isLandscape {
            orientation.exitLandscapeToPortrait()
        } else {
            dismissStage()
        }
    }

    private func dismissStage() {
        orientation.restoreDefault()
        close()
    }
}

private struct EdgeBackSwipeZone: UIViewRepresentable {
    let onDrag: (CGFloat) -> Void
    let onCommit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDrag: onDrag, onCommit: onCommit, onCancel: onCancel) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onDrag = onDrag
        context.coordinator.onCommit = onCommit
        context.coordinator.onCancel = onCancel
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onDrag: (CGFloat) -> Void
        var onCommit: () -> Void
        var onCancel: () -> Void

        init(onDrag: @escaping (CGFloat) -> Void, onCommit: @escaping () -> Void, onCancel: @escaping () -> Void) {
            self.onDrag = onDrag
            self.onCommit = onCommit
            self.onCancel = onCancel
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            return v.x > 0 && abs(v.x) > abs(v.y) * 1.2
        }

        @objc func handlePan(_ pan: UIPanGestureRecognizer) {
            let dx = max(0, pan.translation(in: pan.view).x)
            let vx = pan.velocity(in: pan.view).x
            switch pan.state {
            case .began, .changed:
                onDrag(dx)
            case .ended:
                if dx > 65 || vx > 450 { onCommit() }
                else { onCancel() }
            default:
                onCancel()
            }
        }
    }
}
