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

struct MediaFeedContext: Equatable {
    let favorites: Bool
    let filter: Filter
    let seed: Int
    let pageOffset: Int
    let pageTotal: Int?
}

@MainActor
final class MediaFeedSession: ObservableObject {
    @Published var items: [Media]
    @Published var index: Int
    @Published var loadingBefore = false
    @Published var loadingAfter = false
    @Published private(set) var hasMoreBefore: Bool
    @Published private(set) var hasMoreAfter: Bool

    let mediaType: String
    private let context: MediaFeedContext?
    private var mixedStartOffset: Int
    private var mixedEndOffset: Int
    private var mixedTotal: Int?
    private var knownIDs: Set<Int>

    init(first: Media, neighbors: [Media], context: MediaFeedContext?) {
        self.mediaType = first.mediaType
        self.context = context

        let resolvedItems: [Media]
        let resolvedIndex: Int
        let matching = neighbors.filter { $0.mediaType == first.mediaType }
        if !matching.isEmpty, let initialIndex = matching.firstIndex(where: { $0.id == first.id }) {
            resolvedItems = matching
            resolvedIndex = initialIndex
        } else {
            resolvedItems = [first]
            resolvedIndex = 0
        }
        self.items = resolvedItems
        self.index = resolvedIndex
        self.knownIDs = Set(resolvedItems.map(\.id))

        if let context, !neighbors.isEmpty, neighbors.contains(where: { $0.id == first.id }) {
            self.mixedStartOffset = max(0, context.pageOffset)
            let endOffset = max(0, context.pageOffset) + neighbors.count
            self.mixedEndOffset = endOffset
            self.mixedTotal = context.pageTotal
            self.hasMoreBefore = context.pageOffset > 0
            if let total = context.pageTotal {
                self.hasMoreAfter = endOffset < total
            } else {
                self.hasMoreAfter = !neighbors.isEmpty
            }
        } else {
            self.mixedStartOffset = 0
            self.mixedEndOffset = 0
            self.mixedTotal = nil
            self.hasMoreBefore = false
            self.hasMoreAfter = false
        }
    }

    var current: Media {
        items[max(0, min(index, items.count - 1))]
    }

    func updateFavorite(mediaID: Int, favorite: Bool) {
        guard let idx = items.firstIndex(where: { $0.id == mediaID }) else { return }
        items[idx].favorite = favorite
    }

    func positionText(for localIndex: Int) -> String? {
        guard items.indices.contains(localIndex) else { return nil }
        if let context, context.filter.kind?.rawValue == mediaType {
            let globalPos = mixedStartOffset + localIndex + 1
            if let mixedTotal, mixedTotal > 0 {
                return "\(globalPos) / \(mixedTotal)"
            }
            return hasMoreAfter ? "\(globalPos) / \(mixedEndOffset)+" : "\(globalPos) / \(mixedEndOffset)"
        }
        guard items.count > 1 || hasMoreBefore || hasMoreAfter else { return nil }
        return "\(localIndex + 1) / \(items.count)\(hasMoreAfter ? "+" : "")"
    }

    func adjacentTitle(offset delta: Int) -> String? {
        let target = index + delta
        guard items.indices.contains(target) else { return nil }
        return items[target].title
    }

    func ensureNeighbors(around idx: Int, api: API, allowBefore: Bool = true) async {
        if hasMoreAfter && !loadingAfter && idx >= items.count - 5 {
            await loadAfterChunk(api: api)
        }
        if allowBefore && hasMoreBefore && !loadingBefore && idx <= 4 {
            await loadBeforeChunk(api: api)
        }
    }

    func stepManga(by delta: Int, api: API) async -> Bool {
        if delta > 0 {
            if !items.indices.contains(index + 1) && hasMoreAfter && !loadingAfter {
                await loadAfterChunk(api: api)
            }
            guard items.indices.contains(index + 1) else { return false }
            index += 1
            return true
        }
        if delta < 0 {
            if !items.indices.contains(index - 1) && hasMoreBefore && !loadingBefore {
                await loadBeforeChunk(api: api)
            }
            guard items.indices.contains(index - 1) else { return false }
            index -= 1
            return true
        }
        return false
    }

    func loadAfterChunk(api: API) async {
        guard let context, hasMoreAfter, !loadingAfter else { return }
        loadingAfter = true
        defer { loadingAfter = false }

        let baseQuery = context.filter.apiQueryItems(favorites: context.favorites, seed: context.seed)
        let batchLimit = context.filter.kind == nil ? 100 : 36
        let maxBatches = context.filter.kind == nil ? 4 : 1

        var cursor = mixedEndOffset
        var total = mixedTotal
        var appended: [Media] = []
        var moreAfter = hasMoreAfter

        for _ in 0..<maxBatches {
            let pagination = [
                URLQueryItem(name: "offset", value: String(cursor)),
                URLQueryItem(name: "limit", value: String(batchLimit))
            ]
            guard let (data, response) = try? await api.data("media", query: baseQuery + pagination),
                  let page = try? api.decode([Media].self, data),
                  !Task.isCancelled else { return }
            total = response.value(forHTTPHeaderField: "X-Total-Count").flatMap(Int.init) ?? total
            cursor += page.count
            mixedEndOffset = cursor
            mixedTotal = total

            for item in page where item.mediaType == mediaType && knownIDs.insert(item.id).inserted {
                appended.append(item)
            }
            moreAfter = !page.isEmpty && (total.map { cursor < $0 } ?? (page.count == batchLimit))
            if appended.count >= 12 || !moreAfter { break }
        }

        hasMoreAfter = moreAfter
        if !appended.isEmpty {
            items.append(contentsOf: appended)
        }
    }

    func loadBeforeChunk(api: API) async {
        guard let context, hasMoreBefore, !loadingBefore, mixedStartOffset > 0 else { return }
        loadingBefore = true
        defer { loadingBefore = false }

        let baseQuery = context.filter.apiQueryItems(favorites: context.favorites, seed: context.seed)
        let batchLimit = context.filter.kind == nil ? 100 : 36
        let maxBatches = context.filter.kind == nil ? 4 : 1

        var cursor = mixedStartOffset
        var prepended: [Media] = []

        for _ in 0..<maxBatches where cursor > 0 {
            let batchStart = max(0, cursor - batchLimit)
            let actualLimit = cursor - batchStart
            guard actualLimit > 0 else { break }
            let pagination = [
                URLQueryItem(name: "offset", value: String(batchStart)),
                URLQueryItem(name: "limit", value: String(actualLimit))
            ]
            guard let (data, _) = try? await api.data("media", query: baseQuery + pagination),
                  let page = try? api.decode([Media].self, data),
                  !Task.isCancelled else { return }
            if page.isEmpty {
                cursor = 0
                break
            }
            let matched = page.filter { $0.mediaType == mediaType && knownIDs.insert($0.id).inserted }
            prepended = matched + prepended
            cursor = batchStart
            mixedStartOffset = cursor
            if prepended.count >= 12 || cursor == 0 { break }
        }

        mixedStartOffset = cursor
        hasMoreBefore = cursor > 0
        if !prepended.isEmpty {
            items = prepended + items
            index += prepended.count
        }
    }
}

/// Keep the original list and filters stable while the viewer pages through works.
struct ViewerLaunch: Identifiable {
    let id: Int
    let first: Media?
    let neighbors: [Media]
    let feedContext: MediaFeedContext?
    let startPage: Int?

    init(_ media: Media, neighbors: [Media] = [], feedContext: MediaFeedContext? = nil, startPage: Int? = nil) {
        id = media.id
        first = media
        self.neighbors = neighbors
        self.feedContext = feedContext
        self.startPage = startPage
    }

    // Download results and external favorites only carry the library ID.
    init(id: Int) {
        self.id = id
        first = nil
        neighbors = []
        feedContext = nil
        startPage = nil
    }

    func present(_ action: () -> Void) {
        // The immersive stage animates itself. Audio uses the standard system transition.
        var transaction = Transaction()
        transaction.disablesAnimations = first?.kind != .audio
        withTransaction(transaction, action)
    }
}

extension View {
    func mediaViewer(_ launch: Binding<ViewerLaunch?>,
                     onCurrentMediaChange: @escaping (Int) -> Void = { _ in },
                     onDismiss: @escaping () -> Void) -> some View {
        fullScreenCover(item: launch, onDismiss: onDismiss) { request in
            MediaViewer(request: request, onCurrentMediaChange: onCurrentMediaChange) {
                launch.wrappedValue = nil
            }
        }
    }
}

private struct MediaViewer: View {
    let request: ViewerLaunch
    let onCurrentMediaChange: (Int) -> Void
    let close: () -> Void
    @EnvironmentObject private var shelf: Shelf
    @State private var resolved: Media?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        if let first = request.first ?? resolved {
            MediaStage(first: first, neighbors: request.neighbors, feedContext: request.feedContext,
                       initialPage: request.startPage, onCurrentMediaChange: onCurrentMediaChange, close: close)
                .presentationBackground(first.kind == .audio ? AnyShapeStyle(Color(.systemBackground)) : AnyShapeStyle(Color.clear))
        } else {
            VStack(spacing: 20) {
                if let error { RetryView(message: error) { retry += 1 } }
                else { ProgressView("正在打开作品") }
                Button("返回", action: close).accessibilityIdentifier("closeViewer")
            }
            .task(id: retry) {
                error = nil
                do {
                    let media = try await shelf.fetchMedia(request.id)
                    if !Task.isCancelled { resolved = media }
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
        }
    }
}

struct MediaDetail: View {
    let id: Int
    var neighbors: [Media] = []
    var feedContext: MediaFeedContext? = nil
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @State private var activeMediaID: Int?
    @State private var record: MediaDetailRecord?
    @State private var message: String?
    @State private var notice: String?
    @State private var retry = 0

    @State private var editing = false
    @State private var saving = false
    @State private var viewerLaunch: ViewerLaunch?
    @State private var mangaPageCount: Int?
    @State private var discardPreview: MediaDiscardPreview?
    @State private var showingDiscard = false

    private var displayedID: Int { activeMediaID ?? id }
    private var isAdmin: Bool { shelf.api.identity?.account.isAdmin == true }

    var body: some View {
        Group {
            if let record {
                ScrollView {
                    VStack(alignment: .leading, spacing: HETheme.Space.section) {
                        heading(record)
                        primaryActions(record.media)
                        quickStatsStrip(record)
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
                .mediaViewer($viewerLaunch, onCurrentMediaChange: { activeMediaID = $0 }) {
                    Task { await refreshAfterViewer() }
                }
            } else if let message { RetryView(message: message) { retry += 1 } }
            else { ProgressView() }
        }
        .background(HETheme.page)
        .navigationTitle("作品详情").navigationBarTitleDisplayMode(.inline)
        .task(id: retry) { await load() }
    }

    private func heading(_ record: MediaDetailRecord) -> some View {
        let item = record.media
        let shape = RoundedRectangle(cornerRadius: HETheme.Radius.hero, style: .continuous)
        return ZStack(alignment: .bottomLeading) {
            Cover(name: item.coverPath, kind: item.kind, resolution: .hero)
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.06), location: 0.0),
                    .init(color: .black.opacity(0.28), location: 0.45),
                    .init(color: .black.opacity(0.90), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Label(item.kind?.label ?? item.mediaType, systemImage: item.kind?.icon ?? "rectangle.stack")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.45), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.20), lineWidth: 0.5))
                    if item.rating > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "star.fill")
                                .foregroundStyle(HETheme.star)
                            Text("\(item.rating)")
                                .monospacedDigit()
                        }
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.45), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.20), lineWidth: 0.5))
                    }
                }
                Text(item.title)
                    .font(.title2.bold())
                    .textSelection(.enabled)
                    .shadow(color: .black.opacity(0.38), radius: 3, y: 1)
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
                        .background(Color.black.opacity(0.44), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                    }
                    .buttonStyle(HETactileButtonStyle(scale: 0.96))
                }
            }.foregroundStyle(.white).padding(18)
        }
        .frame(minHeight: 256)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.6))
    }

    private func primaryActions(_ item: Media) -> some View {
        HStack(spacing: 10) {
            Button {
                HEHaptics.light()
                openViewer(item, startPage: nil)
            } label: {
                Label(action(item), systemImage: item.kind == .manga ? "book.fill" : item.kind == .image ? "photo.fill" : "play.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(HEProminentButtonStyle())
            .disabled(item.kind == nil || saving)
            .accessibilityIdentifier("openMedia")
            .transaction { $0.animation = nil }

            Button {
                HEHaptics.medium()
                Task { await update(["favorite": !item.favorite]) }
            } label: {
                Image(systemName: item.favorite ? "heart.fill" : "heart")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(item.favorite ? HETheme.rose : .primary)
                    .symbolEffect(.bounce, value: item.favorite)
                    .frame(width: 52, height: 48)
                    .background(
                        RoundedRectangle(cornerRadius: HETheme.Radius.field, style: .continuous)
                            .fill(item.favorite ? HETheme.rose.opacity(0.14) : HETheme.card)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: HETheme.Radius.field, style: .continuous)
                            .strokeBorder(item.favorite ? HETheme.rose.opacity(0.38) : HETheme.border, lineWidth: 0.7)
                    )
            }
            .buttonStyle(HETactileButtonStyle(scale: 0.92))
            .disabled(saving)
            .accessibilityIdentifier("favorite")
            .accessibilityLabel(item.favorite ? "取消收藏" : "加入收藏")
        }
    }

    @ViewBuilder
    private func quickStatsStrip(_ record: MediaDetailRecord) -> some View {
        let item = record.media
        let pills: [(icon: String, label: String)] = {
            var out: [(String, String)] = []
            if let count = item.pageCount, count > 0 { out.append(("book.pages", "\(count) 页")) }
            if let seconds = item.duration, seconds > 0 { out.append(("clock", seconds.clockTime)) }
            if let w = record.width, let h = record.height, w > 0, h > 0 { out.append(("viewfinder", "\(w)×\(h)")) }
            if item.fileSize > 0 { out.append(("internaldrive", ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file))) }
            if let ext = record.fileExtension, !ext.isEmpty, ext != ".dir" {
                out.append(("doc", formatLabel(ext)))
            }
            return out
        }()
        if !pills.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Array(pills.enumerated()), id: \.offset) { _, pill in
                        Label(pill.label, systemImage: pill.icon)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .heSurface(radius: HETheme.Radius.control)
                    }
                }
            }
            .scrollIndicators(.hidden)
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
                    HETag(text: site.uppercased(), tint: .heAccent)
                }
            }
            if let url = record.sourceLink {
                Link(destination: url) { Label("查看原链接", systemImage: "arrow.up.right.square") }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.font(.subheadline).heCard()
    }

    private func tagSection(_ tags: [NamespacedTag]) -> some View {
        VStack(alignment: .leading, spacing: HETheme.Space.row) {
            HESectionHeader(title: "标签", subtitle: "\(tags.count)")
            TagFlow {
                ForEach(tags) { tag in
                    HETag(text: tag.label, tint: tagTint(tag.namespace))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.heCard()
    }

    private func tagTint(_ namespace: String?) -> Color {
        switch namespace?.lowercased() {
        case "artist": return .heAccent
        case "character": return HETheme.rose
        case "parody": return .blue
        case "circle": return .teal
        case "language": return .orange
        default: return .secondary
        }
    }

    @ViewBuilder
    private func mangaPagesSection(_ item: Media) -> some View {
        let total = mangaPageCount ?? item.pageCount ?? 0
        if total > 0 {
            VStack(alignment: .leading, spacing: 12) {
                HESectionHeader(title: "页面预览", subtitle: "\(total) 页")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 10)], spacing: 10) {
                    ForEach(0..<total, id: \.self) { pageIndex in
                        Button {
                            openViewer(item, startPage: pageIndex)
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
            .heCard()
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
        let targetID = displayedID
        message = nil
        do {
            let result = try await shelf.api.get(MediaDetailRecord.self, "mobile/media/\(targetID)")
            try Task.checkCancellation()
            if !saving { record = result }
            if result.media.kind == .manga {
                if let known = result.media.pageCount, known > 0 {
                    mangaPageCount = known
                } else {
                    struct PageCountReply: Decodable { let totalPages: Int }
                    if let pages = try? await shelf.api.get(PageCountReply.self, "mobile/manga/\(targetID)/pages"), !Task.isCancelled {
                        mangaPageCount = pages.totalPages
                    }
                }
            } else {
                mangaPageCount = nil
            }
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }

    private func openViewer(_ item: Media, startPage: Int?) {
        let launch = ViewerLaunch(item, neighbors: neighbors, feedContext: feedContext, startPage: startPage)
        launch.present { viewerLaunch = launch }
    }

    @MainActor private func refreshAfterViewer() async {
        let targetID = displayedID
        if targetID != record?.media.id {
            await load()
            shelf.revision += 1
            return
        }
        // Refresh silently without toggling `saving`, avoiding button disable flicker on dismiss.
        // New rows (last position, last opened) ease in instead of pushing the page in one frame.
        do {
            let updated = try await shelf.fetchMedia(targetID)
            try Task.checkCancellation()
            if !saving {
                withAnimation(.easeInOut(duration: 0.25)) {
                    record?.media = updated
                }
                shelf.revision += 1
            }
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }

    @MainActor private func update(_ fields: [String: Any]) async {
        let targetID = displayedID
        await perform {
            let data = try await shelf.api.data("media/\(targetID)", method: "PATCH", body: fields).0
            record = try shelf.api.decode(MediaDetailRecord.self, data)
            shelf.revision += 1
        }
    }

    @MainActor private func recheck() async {
        let targetID = displayedID
        await perform {
            do {
                let data = try await shelf.api.data("media/\(targetID)/recheck", method: "POST").0
                record = try shelf.api.decode(MediaDetailRecord.self, data)
                notice = "已重新检查文件。"
            } catch let error as ServerError where error.status == 404 {
                if let refreshed = try? await shelf.api.get(MediaDetailRecord.self, "mobile/media/\(targetID)") {
                    record = refreshed
                }
                shelf.revision += 1
                throw error
            }
            shelf.revision += 1
        }
    }

    @MainActor private func regenerateThumbnail(previous: String?) async {
        let targetID = displayedID
        await perform {
            _ = try await shelf.api.data("media/\(targetID)/regenerate-thumbnail", method: "POST")
            notice = "已提交缩略图刷新。"
            for _ in 0..<6 {
                try await Task.sleep(for: .seconds(1))
                let result = try await shelf.api.get(MediaDetailRecord.self, "mobile/media/\(targetID)")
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
        let targetID = displayedID
        await perform {
            let data = try await shelf.api.data("discard/preview", method: "POST",
                                                body: ["kind": "media", "target_id": targetID]).0
            discardPreview = try shelf.api.decode(MediaDiscardPreview.self, data)
            showingDiscard = true
        }
    }

    @MainActor private func discard(_ preview: MediaDiscardPreview) async {
        let targetID = displayedID
        await perform {
            let body: [String: Any] = ["kind": "media", "target_id": targetID, "confirm": true, "preview_hash": preview.previewHash]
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
    @Environment(\.shelfStore) private var shelf
    @State private var loaded: UIImage?

    private var cacheKey: NSString { "manga-page-thumb/\(mediaID)/\(pageIndex)" as NSString }
    private var image: UIImage? { loaded ?? shelf?.covers.object(forKey: cacheKey) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HETheme.Radius.thumbnail, style: .continuous)
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    HETheme.fill
                        .overlay {
                            Image(systemName: "photo")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                Text("\(pageIndex + 1)")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.65), in: Capsule())
                    .padding(5)
            }
            .aspectRatio(0.72, contentMode: .fit)
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(isCurrent ? Color.heAccent : HETheme.border, lineWidth: isCurrent ? 2 : 0.5)
            )
            .contentShape(shape)
            .task(id: "\(mediaID)/\(pageIndex)") {
                guard let shelf else { return }
                let key = cacheKey
                if let cached = shelf.covers.object(forKey: key) {
                    if loaded !== cached { loaded = cached }
                    return
                }
                guard let bytes = try? await shelf.api.thumbnailData(
                    "mobile/manga/\(mediaID)/page/\(pageIndex)",
                    query: [.init(name: "thumbnail", value: "true")]
                ),
                      let decoded = try? await decodedImage(bytes, maxPixels: 320),
                      !Task.isCancelled else { return }
                shelf.covers.setObject(decoded, forKey: key, cost: Int(decoded.size.width * decoded.size.height) * 4)
                loaded = decoded
            }
    }
}

/// Drag and presence state of the immersive stage. It lives outside `MediaStage`'s own state so a drag
/// only redraws the two small views that read it, never the reader or player underneath.
@MainActor
final class StageMotion: ObservableObject {
    enum Drag { case none, edge, pull }

    @Published var offset: CGSize = .zero
    @Published var presence: CGFloat = 0
    var drag = Drag.none
    var pullOrigin = CGSize.zero
    var size = CGSize.zero
    var dismissing = false

    /// 0 while the stage covers the screen, 1 once it has been dragged fully away.
    var progress: CGFloat {
        let value: CGFloat
        switch drag {
        case .pull: value = size.height > 0 ? offset.height / (size.height * 0.55) : 0
        case .edge, .none: value = size.width > 0 ? offset.width / size.width : 0
        }
        return min(1, max(0, value))
    }

    func pullDownGesture(canDismiss: @escaping () -> Bool, close: @escaping () -> Void) -> some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { value in
                guard !self.dismissing, canDismiss() else {
                    if self.drag == .pull { self.settle() }
                    return
                }
                if self.drag == .none {
                    guard value.translation.height > 18,
                          value.translation.height > abs(value.translation.width) * 1.6 else { return }
                    self.drag = .pull
                    // Start from where the gesture was recognized so the picture does not jump.
                    self.pullOrigin = value.translation
                }
                guard self.drag == .pull else { return }
                self.offset = CGSize(width: value.translation.width - self.pullOrigin.width,
                                       height: max(0, value.translation.height - self.pullOrigin.height))
            }
            .onEnded { value in
                guard self.drag == .pull, !self.dismissing else { return }
                guard canDismiss() else {
                    self.settle()
                    return
                }
                let travelled = value.translation.height - self.pullOrigin.height
                let predicted = value.predictedEndTranslation.height - self.pullOrigin.height
                if travelled > 110 || (predicted > 220 && value.velocity.height > 0) {
                    self.exit(towards: .bottom, velocity: value.velocity.height, close: close)
                } else {
                    self.settle()
                }
            }
    }

    func settle() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            self.offset = .zero
        } completion: {
            if !self.dismissing, self.offset == .zero { self.drag = .none }
        }
    }

    /// Carries the stage off screen in the direction it was moving, then removes the cover without
    /// the system slide-down, so a back swipe ends where the finger was heading.
    func exit(towards edge: Edge, velocity: CGFloat = 0, close: @escaping () -> Void) {
        guard !self.dismissing else { return }
        self.dismissing = true
        OrientationLock.shared.restoreDefault()
        let size = self.size
        var target = self.offset
        let remaining: CGFloat
        if edge == .bottom {
            self.drag = .pull
            target.height = size.height
            remaining = size.height - self.offset.height
        } else {
            self.drag = .edge
            target = CGSize(width: size.width, height: 0)
            remaining = size.width - self.offset.width
        }
        let duration = min(0.28, max(0.14, Double(max(0, remaining) / max(velocity, 1200))))
        withAnimation(.easeOut(duration: duration)) {
            self.offset = target
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { close() }
        }
    }
}

struct StageMotionEffect: ViewModifier {
    @ObservedObject var motion: StageMotion

    func body(content: Content) -> some View {
        let pull = motion.drag == .pull ? motion.progress : 0
        content
            .scaleEffect((0.96 + 0.04 * motion.presence) * (1 - 0.14 * pull))
            .offset(motion.offset)
            .opacity(Double(motion.presence))
    }
}

struct StageBackdrop: View {
    @ObservedObject var motion: StageMotion

    var body: some View {
        Color.black
            .opacity(Double(motion.presence * (1 - motion.progress)))
            .ignoresSafeArea()
    }
}

private struct MediaStage: View {
    let initialPage: Int?
    let onCurrentMediaChange: (Int) -> Void
    let close: () -> Void
    @EnvironmentObject private var shelf: Shelf
    @StateObject private var session: MediaFeedSession
    @ObservedObject private var orientation = OrientationLock.shared
    @AppStorage("imageReadAsStrip") private var imageStrip = false
    @StateObject private var motion = StageMotion()
    @State private var chromeVisible = false
    @State private var stageLocked = false
    @State private var imageZoomed = false
    @State private var stageSafeInsets = Self.currentWindowSafeInsets()
    @State private var mangaOverrideInitialPage: Int?
    @State private var steppingManga = false

    init(
        first: Media,
        neighbors: [Media],
        feedContext: MediaFeedContext? = nil,
        initialPage: Int? = nil,
        onCurrentMediaChange: @escaping (Int) -> Void,
        close: @escaping () -> Void
    ) {
        _session = StateObject(wrappedValue: MediaFeedSession(first: first, neighbors: neighbors, context: feedContext))
        self.initialPage = initialPage
        self.onCurrentMediaChange = onCurrentMediaChange
        self.close = close
    }

    private var current: Media { session.current }

    private var canPullDownToDismiss: Bool {
        guard !stageLocked else { return false }
        switch current.kind {
        case .video: return !orientation.isLandscape
        case .image: return !imageZoomed && !imageStrip
        default: return false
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
                                Button {
                                    HEHaptics.light()
                                    shelf.audioPlayback.save(force: true)
                                    dismissStage()
                                } label: {
                                    Image(systemName: "chevron.left")
                                        .font(.system(size: 16, weight: .semibold))
                                }
                                .accessibilityIdentifier("closeViewer")
                                .accessibilityLabel("返回")
                            }
                        }
                }
                .tint(.heAccent)
            } else {
                GeometryReader { screen in
                    ZStack {
                        StageBackdrop(motion: motion)
                        immersiveContent(safeInsets: stageSafeInsets)
                            .frame(width: screen.size.width, height: screen.size.height)
                            .modifier(StageMotionEffect(motion: motion))
                            .overlay(alignment: .leading) {
                                EdgeBackSwipeZone(onDrag: edgeDragChanged, onEnd: edgeDragEnded)
                                    .frame(width: 24)
                                    .padding(.vertical, 92)
                                    .allowsHitTesting(!stageLocked)
                            }
                            .simultaneousGesture(
                                motion.pullDownGesture(canDismiss: { canPullDownToDismiss }, close: close),
                                including: canPullDownToDismiss ? .all : .subviews
                            )
                    }
                    .frame(width: screen.size.width, height: screen.size.height)
                    .background(WindowSafeAreaObserver { stageSafeInsets = $0 })
                    .onAppear {
                        motion.size = screen.size
                        stageSafeInsets = Self.currentWindowSafeInsets()
                    }
                    .onChange(of: screen.size) { _, size in
                        motion.size = size
                        stageSafeInsets = Self.currentWindowSafeInsets()
                    }
                }
                .ignoresSafeArea()
                .statusBarHidden(!chromeVisible)
                .persistentSystemOverlays(chromeVisible ? .automatic : .hidden)
                .tint(.white)
                .onAppear {
                    chromeVisible = false
                    onCurrentMediaChange(current.id)
                    if current.kind == .video { orientation.enterVideoPortrait() }
                    if motion.presence < 1 {
                        withAnimation(.easeOut(duration: 0.22)) { motion.presence = 1 }
                    }
                }
                .onDisappear {
                    if current.kind == .video { orientation.restoreDefault() }
                }
                .task(id: "\(session.index)/\(session.items.count)/\(imageStrip)") {
                    await session.ensureNeighbors(
                        around: session.index,
                        api: shelf.api,
                        allowBefore: !(current.kind == .image && imageStrip)
                    )
                }
                .onChange(of: stageLocked) { _, locked in
                    if locked, motion.drag != .none, !motion.dismissing {
                        motion.settle()
                    }
                }
                .onChange(of: session.index) { _, _ in
                    imageZoomed = false
                    onCurrentMediaChange(current.id)
                    if !motion.dismissing {
                        motion.offset = .zero
                        motion.drag = .none
                    }
                }
                .onChange(of: imageStrip) { _, _ in
                    imageZoomed = false
                    if !motion.dismissing {
                        motion.offset = .zero
                        motion.drag = .none
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func immersiveContent(safeInsets: EdgeInsets) -> some View {
        switch current.kind {
        case .video:
            HorizontalPager(
                ids: session.items.map(\.id),
                index: $session.index,
                accessibilityID: "videoPager",
                scrollEnabled: !stageLocked
            ) { idx in
                PlayerView(
                    media: session.items[idx],
                    isActive: idx == session.index,
                    positionText: session.positionText(for: idx),
                    safeInsets: safeInsets,
                    playlistItems: session.items,
                    playlistIndex: session.index,
                    hasMorePlaylist: session.hasMoreAfter,
                    loadingMorePlaylist: session.loadingAfter,
                    onClose: dismissStage,
                    onChromeChange: { visible in
                        if idx == session.index { chromeVisible = visible }
                    },
                    onLockChange: { locked in
                        if idx == session.index { stageLocked = locked }
                    },
                    onVideoEnded: { order in
                        guard idx == session.index, session.items.count > 1 else { return }
                        switch order {
                        case .loopOne, .pauseAtEnd:
                            break
                        case .sequential:
                            withAnimation(.easeInOut(duration: 0.25)) {
                                session.index = (session.index + 1) % session.items.count
                            }
                        case .shuffle:
                            let others = session.items.indices.filter { $0 != session.index }
                            if let nextIndex = others.randomElement() {
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    session.index = nextIndex
                                }
                            }
                        }
                    },
                    onSelectPlaylistIndex: { target in
                        guard session.items.indices.contains(target) else { return }
                        withAnimation(.easeInOut(duration: 0.26)) {
                            session.index = target
                        }
                    },
                    onLoadMorePlaylist: {
                        Task { await session.loadAfterChunk(api: shelf.api) }
                    },
                    onFavoriteChanged: { favorited in
                        session.updateFavorite(mediaID: session.items[idx].id, favorite: favorited)
                    }
                )
            }
            .ignoresSafeArea()
        case .image:
            if imageStrip {
                ImageStripView(
                    items: session.items,
                    index: $session.index,
                    readAsStrip: $imageStrip,
                    positionText: session.positionText(for: session.index),
                    safeInsets: safeInsets,
                    hasMoreBefore: session.hasMoreBefore,
                    loadingBefore: session.loadingBefore,
                    loadingAfter: session.loadingAfter,
                    onLoadBefore: {
                        Task { await session.loadBeforeChunk(api: shelf.api) }
                    },
                    onNearEnd: {
                        Task { await session.ensureNeighbors(around: session.items.count - 1, api: shelf.api, allowBefore: false) }
                    },
                    onClose: dismissStage,
                    onChromeChange: { chromeVisible = $0 }
                )
            } else {
                HorizontalPager(ids: session.items.map(\.id), index: $session.index, accessibilityID: "imagePager") { idx in
                    ReaderView(
                        media: session.items[idx],
                        positionText: session.positionText(for: idx),
                        safeInsets: safeInsets,
                        imageStrip: $imageStrip,
                        onClose: dismissStage,
                        onChromeChange: { visible in
                            if idx == session.index { chromeVisible = visible }
                        },
                        onZoomChange: { zoomed in
                            if idx == session.index { imageZoomed = zoomed }
                        }
                    )
                }
                .ignoresSafeArea()
            }
        case .manga:
            ReaderView(
                media: current,
                initialPage: mangaOverrideInitialPage ?? initialPage,
                safeInsets: safeInsets,
                previousBookTitle: session.adjacentTitle(offset: -1),
                nextBookTitle: session.adjacentTitle(offset: 1),
                bookPositionText: session.positionText(for: session.index),
                onStepBook: { delta in
                    Task {
                        guard !steppingManga else { return }
                        steppingManga = true
                        defer { steppingManga = false }
                        if await session.stepManga(by: delta, api: shelf.api) {
                            mangaOverrideInitialPage = 0
                        }
                    }
                },
                onClose: dismissStage,
                onChromeChange: { chromeVisible = $0 }
            )
            .id(current.id)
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
                .padding(.top, safeInsets.top + 12)
                .padding(.leading, safeInsets.leading + 16)
                .accessibilityIdentifier("closeViewer")
                .accessibilityLabel("返回")
            }
        }
    }

    private static func currentWindowSafeInsets() -> EdgeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let insets = scene?.windows.first(where: \.isKeyWindow)?.safeAreaInsets
            ?? scene?.windows.first?.safeAreaInsets
            ?? .zero
        return EdgeInsets(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right)
    }


    private func edgeDragChanged(_ dx: CGFloat) {
        guard !motion.dismissing, motion.drag != .pull else { return }
        motion.drag = .edge
        motion.offset = CGSize(width: dx, height: 0)
    }

    private func edgeDragEnded(_ dx: CGFloat, _ velocity: CGFloat) {
        guard !motion.dismissing, motion.drag == .edge else { return }
        let width = max(motion.size.width, 1)
        if velocity > 500 || (dx > width * 0.3 && velocity > -300) {
            if current.kind == .video && orientation.isLandscape {
                motion.settle()
                orientation.exitLandscapeToPortrait()
            } else {
                motion.exit(towards: .trailing, velocity: velocity, close: close)
            }
        } else {
            motion.settle()
        }
    }

    private func dismissStage() {
        if current.kind == .audio || motion.size == .zero {
            orientation.restoreDefault()
            close()
        } else {
            motion.exit(towards: .trailing, close: close)
        }
    }
}

private struct EdgeBackSwipeZone: UIViewRepresentable {
    let onDrag: (CGFloat) -> Void
    let onEnd: (_ distance: CGFloat, _ velocity: CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDrag: onDrag, onEnd: onEnd) }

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
        context.coordinator.onEnd = onEnd
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onDrag: (CGFloat) -> Void
        var onEnd: (CGFloat, CGFloat) -> Void

        init(onDrag: @escaping (CGFloat) -> Void, onEnd: @escaping (CGFloat, CGFloat) -> Void) {
            self.onDrag = onDrag
            self.onEnd = onEnd
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: nil)
            let moved = pan.translation(in: nil)
            let x = abs(velocity.x) > 1 ? velocity.x : moved.x
            let y = abs(velocity.x) > 1 ? velocity.y : moved.y
            return x > 0 && x > abs(y) * 1.2
        }

        @objc func handlePan(_ pan: UIPanGestureRecognizer) {
            // Window coordinates: the zone itself never moves, but measuring against the window keeps
            // the reading stable even if a parent transform changes mid-drag.
            let dx = max(0, pan.translation(in: nil).x)
            switch pan.state {
            case .began, .changed:
                onDrag(dx)
            case .ended:
                onEnd(dx, pan.velocity(in: nil).x)
            default:
                onEnd(0, 0)
            }
        }
    }
}

struct WindowSafeAreaObserver: UIViewRepresentable {
    let onChange: (EdgeInsets) -> Void

    static func currentInsets() -> EdgeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let insets = scene?.windows.first(where: \.isKeyWindow)?.safeAreaInsets
            ?? scene?.windows.first?.safeAreaInsets
            ?? .zero
        return EdgeInsets(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right)
    }

    func makeUIView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: ObserverView, context: Context) {
        uiView.onChange = onChange
    }

    final class ObserverView: UIView {
        var onChange: ((EdgeInsets) -> Void)?
        private var lastReported: UIEdgeInsets?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            reportIfNeeded()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            reportIfNeeded()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            reportIfNeeded()
        }

        private func reportIfNeeded() {
            guard let window else { return }
            let ui = window.safeAreaInsets
            guard lastReported != ui else { return }
            lastReported = ui
            let insets = EdgeInsets(top: ui.top, leading: ui.left, bottom: ui.bottom, trailing: ui.right)
            DispatchQueue.main.async { [weak self] in
                self?.onChange?(insets)
            }
        }
    }
}

struct HorizontalPager<ID: Hashable, Page: View>: UIViewControllerRepresentable {
    let ids: [ID]
    @Binding var index: Int
    let accessibilityID: String
    var scrollEnabled: Bool = true
    @ViewBuilder let makePage: (Int) -> Page

    func makeUIViewController(context: Context) -> PagerViewController {
        let pager = PagerViewController()
        pager.view.accessibilityIdentifier = accessibilityID
        pager.setScrollEnabled(scrollEnabled)
        pager.update(
            ids: ids,
            index: index,
            makePage: makePage,
            onIndexChange: { index = $0 },
            animated: false
        )
        return pager
    }

    func updateUIViewController(_ pager: PagerViewController, context: Context) {
        if pager.view.accessibilityIdentifier != accessibilityID {
            pager.view.accessibilityIdentifier = accessibilityID
        }
        pager.setScrollEnabled(scrollEnabled)
        pager.update(
            ids: ids,
            index: index,
            makePage: makePage,
            onIndexChange: { index = $0 },
            animated: context.transaction.animation != nil
        )
    }

    static func dismantleUIViewController(_ pager: PagerViewController, coordinator: ()) {
        pager.teardown()
    }

    final class PageHost: UIHostingController<Page> {
        let itemID: ID

        init(itemID: ID, rootView: Page) {
            self.itemID = itemID
            super.init(rootView: rootView)
            safeAreaRegions = []
            view.backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder aDecoder: NSCoder) { nil }
    }

    final class PagerViewController: UIViewController, UIScrollViewDelegate {
        private let scrollView = UIScrollView()
        private var ids: [ID] = []
        private var currentIndex = 0
        private var makePage: ((Int) -> Page)?
        private var onIndexChange: ((Int) -> Void)?
        private var hosts: [ID: PageHost] = [:]
        private var lastSize: CGSize = .zero
        private var isUpdatingLayout = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            scrollView.backgroundColor = .clear
            scrollView.isPagingEnabled = true
            scrollView.contentInsetAdjustmentBehavior = .never
            scrollView.showsHorizontalScrollIndicator = false
            scrollView.showsVerticalScrollIndicator = false
            scrollView.alwaysBounceHorizontal = false
            scrollView.bounces = true
            scrollView.delegate = self
            view.addSubview(scrollView)
        }

        func setScrollEnabled(_ enabled: Bool) {
            if scrollView.isScrollEnabled != enabled {
                scrollView.isScrollEnabled = enabled
            }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            let sizeChanged = view.bounds.size != lastSize
            lastSize = view.bounds.size
            isUpdatingLayout = true
            defer { isUpdatingLayout = false }
            layoutScrollView(snapToCurrent: sizeChanged, offsetShiftPages: 0)
        }

        func update(
            ids: [ID],
            index: Int,
            makePage: @escaping (Int) -> Page,
            onIndexChange: @escaping (Int) -> Void,
            animated: Bool
        ) {
            self.makePage = makePage
            self.onIndexChange = onIndexChange

            let oldIDs = self.ids
            let prevActiveID: ID? = oldIDs.indices.contains(currentIndex) ? oldIDs[currentIndex] : nil
            self.ids = ids

            let clampedCount = ids.count
            let clampedTarget = clampedCount > 0 ? max(0, min(index, clampedCount - 1)) : 0

            if clampedCount == 0 {
                currentIndex = 0
                syncWindow(around: 0)
                isUpdatingLayout = true
                defer { isUpdatingLayout = false }
                layoutScrollView(snapToCurrent: true, offsetShiftPages: 0)
                return
            }

            for (idx, pageID) in ids.enumerated() where hosts[pageID] != nil {
                hosts[pageID]?.rootView = makePage(idx)
            }

            let targetID = ids[clampedTarget]
            if let prevActiveID, prevActiveID == targetID {
                let shift = clampedTarget - currentIndex
                currentIndex = clampedTarget
                syncWindow(around: currentIndex)
                isUpdatingLayout = true
                defer { isUpdatingLayout = false }
                layoutScrollView(snapToCurrent: oldIDs.isEmpty, offsetShiftPages: shift)
            } else if clampedTarget != currentIndex || oldIDs.isEmpty {
                let previous = currentIndex
                currentIndex = clampedTarget
                if animated && !oldIDs.isEmpty && scrollView.bounds.width > 0 {
                    let keepPrevious = previous >= 0 && previous < clampedCount ? previous : nil
                    syncWindow(around: currentIndex, alsoInclude: keepPrevious)
                    isUpdatingLayout = true
                    layoutScrollView(snapToCurrent: false, offsetShiftPages: 0)
                    isUpdatingLayout = false
                    let targetOffset = CGPoint(x: CGFloat(currentIndex) * scrollView.bounds.width, y: 0)
                    if abs(scrollView.contentOffset.x - targetOffset.x) > 0.5 || scrollView.contentOffset.y != 0 {
                        scrollView.setContentOffset(targetOffset, animated: true)
                    } else {
                        syncWindow(around: currentIndex)
                    }
                } else {
                    syncWindow(around: currentIndex)
                    isUpdatingLayout = true
                    defer { isUpdatingLayout = false }
                    layoutScrollView(snapToCurrent: true, offsetShiftPages: 0)
                }
            } else {
                syncWindow(around: currentIndex)
                isUpdatingLayout = true
                defer { isUpdatingLayout = false }
                layoutScrollView(snapToCurrent: oldIDs.count != ids.count, offsetShiftPages: 0)
            }
        }

        func teardown() {
            scrollView.delegate = nil
            makePage = nil
            onIndexChange = nil
            for key in Array(hosts.keys) {
                removeHost(for: key)
            }
        }

        private func syncWindow(around center: Int, alsoInclude extra: Int? = nil) {
            guard !ids.isEmpty, let makePage else {
                for key in Array(hosts.keys) {
                    removeHost(for: key)
                }
                return
            }

            let lo = max(0, center - 1)
            let hi = min(ids.count - 1, center + 1)
            var keepIndices = Set(lo...hi)
            if let extra, extra >= 0 && extra < ids.count {
                keepIndices.insert(extra)
            }
            let keepIDs = Set(keepIndices.map { ids[$0] })

            for key in Array(hosts.keys) where !keepIDs.contains(key) {
                removeHost(for: key)
            }

            for idx in keepIndices.sorted() {
                let pageID = ids[idx]
                if hosts[pageID] == nil {
                    let host = PageHost(itemID: pageID, rootView: makePage(idx))
                    hosts[pageID] = host
                    addChild(host)
                    host.view.backgroundColor = .clear
                    scrollView.addSubview(host.view)
                    host.didMove(toParent: self)
                }
            }
        }

        private func removeHost(for pageID: ID) {
            guard let host = hosts.removeValue(forKey: pageID) else { return }
            host.willMove(toParent: nil)
            host.view.removeFromSuperview()
            host.removeFromParent()
        }

        private func layoutScrollView(snapToCurrent: Bool, offsetShiftPages: Int) {
            guard scrollView.superview === view else { return }
            let size = view.bounds.size
            if scrollView.frame != view.bounds {
                scrollView.frame = view.bounds
            }
            guard size.width > 0, size.height > 0 else { return }
            let targetContentSize = CGSize(width: size.width * CGFloat(max(ids.count, 1)), height: size.height)
            if scrollView.contentSize != targetContentSize {
                scrollView.contentSize = targetContentSize
            }
            for (idx, pageID) in ids.enumerated() {
                guard let host = hosts[pageID] else { continue }
                let frame = CGRect(x: CGFloat(idx) * size.width, y: 0, width: size.width, height: size.height)
                if host.view.frame != frame {
                    host.view.frame = frame
                }
            }
            if snapToCurrent {
                let targetOffset = CGPoint(x: CGFloat(currentIndex) * size.width, y: 0)
                if abs(scrollView.contentOffset.x - targetOffset.x) > 0.5 || scrollView.contentOffset.y != 0 {
                    scrollView.setContentOffset(targetOffset, animated: false)
                }
            } else if offsetShiftPages != 0 {
                let shiftedX = scrollView.contentOffset.x + CGFloat(offsetShiftPages) * size.width
                let maxX = max(0, scrollView.contentSize.width - size.width)
                let clampedX = max(0, min(shiftedX, maxX))
                scrollView.setContentOffset(CGPoint(x: clampedX, y: scrollView.contentOffset.y), animated: false)
            }
        }

        private func settlePage() {
            guard !isUpdatingLayout, !ids.isEmpty else { return }
            let width = scrollView.bounds.width
            guard width > 0 else { return }
            let raw = Int(round(scrollView.contentOffset.x / width))
            let settled = max(0, min(raw, ids.count - 1))
            let changed = settled != currentIndex
            currentIndex = settled
            syncWindow(around: settled)
            isUpdatingLayout = true
            layoutScrollView(snapToCurrent: false, offsetShiftPages: 0)
            isUpdatingLayout = false
            if changed {
                onIndexChange?(settled)
            }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            settlePage()
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate {
                settlePage()
            }
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            settlePage()
        }
    }
}
