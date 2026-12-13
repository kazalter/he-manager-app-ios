import SwiftUI
import UIKit
import WebKit

enum AppTab: Hashable {
    case library, discover, favorites, more
}

@MainActor
final class Shelf: ObservableObject {
    struct CachedBrowsePage {
        let items: [Media]
        let total: Int?
        let hasMore: Bool
        let revision: Int
    }

    let api: API
    let webStore = WKWebsiteDataStore.nonPersistent()
    let covers = NSCache<NSString, UIImage>()
    let coverPipeline: CoverImagePipeline
    let audioPlayback = Playback()
    @Published var activeTab: AppTab = .library
    @Published var libraryFilter = Filter()
    @Published var favoritesFilter = Filter()
    @Published private(set) var libraryJumpRevision = 0
    @Published var revision = 0
    @Published var syncError: String?
    @Published var viewerLaunch: ViewerLaunch?
    // Chain writes per work so an older position cannot finish after a newer one.
    private var positions: [Int: Task<Void, Never>] = [:]
    private var generations: [Int: UUID] = [:]
    private var browseCache: [String: CachedBrowsePage] = [:]
    private var warmupTask: Task<Void, Never>?

    init(api: API) {
        self.api = api
        covers.totalCostLimit = 160 * 1024 * 1024
        let scope = "\(api.base.absoluteString)|\(api.identity?.account.username ?? "anon")"
        self.coverPipeline = CoverImagePipeline(memoryCache: covers, scopeKey: scope)
    }

    func openLibrary(with filter: Filter) {
        libraryFilter = filter
        libraryJumpRevision += 1
        activeTab = .library
    }

    func openMedia(_ launch: ViewerLaunch) {
        guard viewerLaunch == nil else { return }
        launch.present { viewerLaunch = launch }
    }

    func refreshAfterViewing() async {
        // Wait for the reader/player to persist progress before reloading the list and history.
        let pending = Array(positions.values)
        for write in pending { await write.value }
        revision += 1
    }

    func resetCaches() {
        warmupTask?.cancel()
        warmupTask = nil
        browseCache.removeAll()
        audioPlayback.stop()
        viewerLaunch = nil
        coverPipeline.reset()
        for task in positions.values { task.cancel() }
        positions.removeAll()
        generations.removeAll()
        syncError = nil
        let store = webStore
        store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
    }

    func browseCacheKey(favorites: Bool, filter: Filter, seed: Int) -> String {
        let items = filter.apiQueryItems(favorites: favorites, seed: seed)
        return (favorites ? "fav:" : "lib:") + items.map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&")
    }

    func cachedBrowsePage(favorites: Bool, filter: Filter, seed: Int) -> CachedBrowsePage? {
        browseCache[browseCacheKey(favorites: favorites, filter: filter, seed: seed)]
    }

    func storeBrowsePage(_ page: CachedBrowsePage, favorites: Bool, filter: Filter, seed: Int) {
        browseCache[browseCacheKey(favorites: favorites, filter: filter, seed: seed)] = page
        if browseCache.count > 40 {
            browseCache.removeAll()
            browseCache[browseCacheKey(favorites: favorites, filter: filter, seed: seed)] = page
        }
    }

    /// Pre-warms page 1 and top covers for the four media kinds in the background so switching
    /// between 全部 / 视频 / 漫画 / 图片 / 音频 happens in a single frame without flashing.
    func warmupMediaKinds(favorites: Bool, baseFilter: Filter, seed: Int, pageSize: Int, resolution: CoverResolution) {
        guard baseFilter.kind == nil else { return }
        warmupTask?.cancel()
        let targetRevision = revision
        warmupTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            for kind in baseFilter.availableKinds {
                guard !Task.isCancelled else { return }
                var kindFilter = baseFilter
                kindFilter.kind = kind
                if let existing = self.cachedBrowsePage(favorites: favorites, filter: kindFilter, seed: seed),
                   existing.revision == targetRevision {
                    continue
                }
                let query = kindFilter.apiQueryItems(favorites: favorites, seed: seed)
                let pagination = [URLQueryItem(name: "offset", value: "0"), URLQueryItem(name: "limit", value: String(pageSize))]
                guard let (data, response) = try? await self.api.data("media", query: query + pagination),
                      !Task.isCancelled,
                      let decoded = try? self.api.decode([Media].self, data) else { continue }
                let total = response.value(forHTTPHeaderField: "X-Total-Count").flatMap(Int.init)
                let hasMore = !decoded.isEmpty && (total.map { decoded.count < $0 } ?? (decoded.count == pageSize))
                let page = CachedBrowsePage(items: decoded, total: total, hasMore: hasMore, revision: targetRevision)
                self.storeBrowsePage(page, favorites: favorites, filter: kindFilter, seed: seed)
                let kindResolution: CoverResolution = kind == .video ? .hero : resolution
                self.prefetchCovers(decoded.prefix(8).compactMap(\.coverPath), resolution: kindResolution)
            }
        }
    }

    func savePosition(_ id: Int, _ position: Int, status: String? = nil) {
        let previous = positions[id]
        let generation = UUID()
        generations[id] = generation
        positions[id] = Task {
            await previous?.value
            if Task.isCancelled || generations[id] != generation { return }
            var fields: [String: Any] = ["progress": position]
            if let status { fields["view_status"] = status }
            do { _ = try await api.patch(id, fields) }
            catch {
                if !Task.isCancelled {
                    syncError = "进度未同步。\(error.localizedDescription)"
                }
            }
            if generations[id] == generation {
                positions[id] = nil
                generations[id] = nil
            }
        }
    }

    func fetchMedia(_ id: Int, recordOpen: Bool = false) async throws -> Media {
        await positions[id]?.value
        let path = recordOpen ? "media/\(id)" : "mobile/media/\(id)"
        return try await api.get(Media.self, path)
    }

    func cover(_ name: String, resolution: CoverResolution = .grid) async throws -> UIImage {
        try await coverPipeline.load(name: name, resolution: resolution, api: api)
    }

    func prefetchCovers(_ names: [String], resolution: CoverResolution) {
        coverPipeline.prefetch(names: names, resolution: resolution, api: api)
    }
}

private struct ShelfStoreKey: EnvironmentKey {
    static let defaultValue: Shelf? = nil
}

extension EnvironmentValues {
    /// The current shelf without subscribing to its published changes. Views that only need the API
    /// or the image caches read this, so typing in search or switching tabs does not redraw them.
    var shelfStore: Shelf? {
        get { self[ShelfStoreKey.self] }
        set { self[ShelfStoreKey.self] = newValue }
    }
}

struct LibraryRoot: View {
    let session: LoginSession
    @EnvironmentObject private var connection: Connection
    @StateObject private var shelf: Shelf
    @StateObject private var downloads: FavoriteDownloads
    init(session: LoginSession) {
        self.session = session
        let api = API(base: session.base, identity: session)
        _shelf = StateObject(wrappedValue: Shelf(api: api))
        _downloads = StateObject(wrappedValue: FavoriteDownloads(api: api))
    }
    var body: some View {
        TabView(selection: $shelf.activeTab) {
            NavigationStack { BrowseView(mode: .library, filter: $shelf.libraryFilter) }
                .tabItem { Label("媒体库", systemImage: "rectangle.stack") }
                .tag(AppTab.library)
            DiscoverView()
                .tabItem { Label("发现", systemImage: "safari") }
                .tag(AppTab.discover)
            NavigationStack { BrowseView(mode: .favorites, filter: $shelf.favoritesFilter) }
                .tabItem { Label("收藏", systemImage: "heart") }
                .tag(AppTab.favorites)
            MoreView(session: session)
                .tabItem { Label("更多", systemImage: "ellipsis.circle") }
                .tag(AppTab.more)
        }
        .environmentObject(downloads)
        .onChange(of: downloads.libraryRevision) { _, _ in shelf.revision += 1 }
        .onChange(of: connection.session?.id) { _, newID in
            if newID != session.id { shelf.resetCaches() }
        }
        .onDisappear {
            if connection.session?.id != session.id { shelf.resetCaches() }
        }
        .alert("同步提示", isPresented: Binding(get: { shelf.syncError != nil }, set: { if !$0 { shelf.syncError = nil } })) {
            Button("好") { shelf.syncError = nil }
        } message: { Text(shelf.syncError ?? "") }
        .mediaViewer($shelf.viewerLaunch) {
            Task { await shelf.refreshAfterViewing() }
        }
        .environmentObject(shelf)
        .environment(\.shelfStore, shelf)
    }
}

/// Attaches the floating mini audio bar above the tab bar without subscribing the host screen
/// to `Shelf`'s published changes.
struct HEMiniAudioInsetModifier: ViewModifier {
    @Environment(\.shelfStore) private var shelf

    func body(content: Content) -> some View {
        if let shelf {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                MiniAudioPlayerBar(playback: shelf.audioPlayback) { media in
                    shelf.openMedia(ViewerLaunch(media))
                }
            }
        } else {
            content
        }
    }
}

extension View {
    func heMiniAudioInset() -> some View {
        modifier(HEMiniAudioInsetModifier())
    }
}

/// Zero-GeometryReader, zero-overdraw cover view backed by `CoverImagePipeline`.
/// Hits L1 RAM synchronously on frame 1 so scrolling cells never flash placeholders or stall layout,
/// and uses a soft adaptive placeholder (never a harsh black block) during async decode.
struct Cover: View {
    let name: String?
    let kind: MediaKind?
    var resolution: CoverResolution = .grid
    @Environment(\.shelfStore) private var shelf
    @State private var loaded: (name: String, resolution: CoverResolution, image: UIImage)?

    private var resolvedImage: UIImage? {
        guard let name else { return nil }
        if let loaded, loaded.name == name, loaded.resolution.rawValue >= resolution.rawValue {
            return loaded.image
        }
        return shelf?.coverPipeline.cachedImage(for: name, resolution: resolution)
    }

    var body: some View {
        let image = resolvedImage
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        HETheme.fill
                        (kind?.ink ?? .heAccent).opacity(0.14)
                        Image(systemName: kind?.icon ?? "rectangle.stack")
                            .font(.title2.weight(.light))
                            .foregroundStyle(.secondary.opacity(0.65))
                    }
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: "\(name ?? "")#\(resolution.rawValue)") {
                guard let name, let shelf else { return }
                // Always sync `@State loaded` on L1 cache hit: if prefetch populated NSCache between
                // `body` and `.task`, mutating `loaded` guarantees SwiftUI re-renders immediately.
                if let hit = shelf.coverPipeline.cachedImage(for: name, resolution: resolution) {
                    if loaded?.name != name || loaded?.image !== hit {
                        loaded = (name, resolution, hit)
                    }
                    return
                }
                for attempt in 0..<2 {
                    do {
                        let result = try await shelf.cover(name, resolution: resolution)
                        guard !Task.isCancelled else { return }
                        loaded = (name, resolution, result)
                        return
                    } catch {
                        if Task.isCancelled { return }
                        if attempt == 0 {
                            try? await Task.sleep(for: .milliseconds(250))
                        }
                    }
                }
            }
    }
}

enum Sort: String, CaseIterable {
    case date, opened, title, rating, random
    case watchDays = "watch_days", viewCount = "view_count"
    var label: String {
        switch self { case .date: "最近入库"; case .opened: "最近打开"; case .title: "标题"; case .rating: "评分"; case .random: "随机漫游"
        case .watchDays: "观看天数"; case .viewCount: "观看次数"
        }
    }
}

enum Viewing: String, CaseIterable {
    case all, unviewed, viewing, viewed
    var label: String {
        switch self { case .all: "全部进度"; case .unviewed: "未开始"; case .viewing: "进行中"; case .viewed: "已看完" }
    }
}

struct Filter: Equatable {
    var source = ""
    var minRating = 0
    var include: Set<String> = []
    var exclude: Set<String> = []
    var matchAll = true
    var tagNamespace = ""
    var viewing = Viewing.all
    var search = ""
    var kind: MediaKind?
    var sort = Sort.date
    var worth = false

    var availableKinds: [MediaKind] { worth ? [.video, .manga] : MediaKind.allCases }

    var advancedCount: Int {
        include.count
            + exclude.count
            + (minRating > 0 ? 1 : 0)
            + (source.isEmpty ? 0 : 1)
            + (tagNamespace.isEmpty ? 0 : 1)
            + (viewing == .all ? 0 : 1)
    }

    func clearingAdvanced() -> Filter {
        var clean = Filter()
        clean.kind = kind
        clean.search = search
        clean.sort = sort
        clean.worth = worth
        return clean
    }

    func apiQueryItems(favorites: Bool, seed: Int) -> [URLQueryItem] {
        var query = [URLQueryItem(name: "sort", value: sort.rawValue)]
        if let kind { query.append(.init(name: "media_type", value: kind.rawValue)) }
        if viewing != .all { query.append(.init(name: "view_status", value: viewing.rawValue)) }
        let trimmedSearch = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSearch.isEmpty { query.append(.init(name: "search", value: trimmedSearch)) }
        if worth { query.append(.init(name: "worth", value: "1")) }
        if favorites { query.append(.init(name: "favorite", value: "true")) }
        query.append(.init(name: "is_missing", value: "false"))
        if !source.isEmpty { query.append(.init(name: "source_site", value: source)) }
        if minRating > 0 { query.append(.init(name: "min_rating", value: String(minRating))) }
        if !include.isEmpty {
            query.append(.init(name: "tags", value: include.sorted().joined(separator: ",")))
            query.append(.init(name: "tag_mode", value: matchAll ? "all" : "any"))
        }
        if !exclude.isEmpty { query.append(.init(name: "exclude_tags", value: exclude.sorted().joined(separator: ","))) }
        if !tagNamespace.isEmpty { query.append(.init(name: "tag_namespace", value: tagNamespace)) }
        if sort == .random { query.append(.init(name: "seed", value: String(seed))) }
        return query
    }
}

private struct MediaKindTabBar: UIViewRepresentable {
    @Binding var selection: MediaKind?
    private static let kinds: [MediaKind?] = [nil] + MediaKind.allCases.map(Optional.some)

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection)
    }

    func makeUIView(context: Context) -> UITabBar {
        let bar = UITabBar()
        bar.delegate = context.coordinator
        bar.tintColor = UIColor(.heAccent)
        bar.accessibilityIdentifier = "library-media-kind"
        bar.items = Self.kinds.enumerated().map { index, kind in
            UITabBarItem(
                title: kind?.label ?? "全部",
                image: UIImage(systemName: kind?.icon ?? "rectangle.stack"),
                tag: index
            )
        }
        return bar
    }

    func updateUIView(_ bar: UITabBar, context: Context) {
        context.coordinator.selection = $selection
        let item = bar.items?.first { Self.kinds[$0.tag] == selection }
        if bar.selectedItem !== item {
            bar.selectedItem = item
        }
    }

    final class Coordinator: NSObject, UITabBarDelegate {
        var selection: Binding<MediaKind?>

        init(selection: Binding<MediaKind?>) {
            self.selection = selection
        }

        func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
            selection.wrappedValue = MediaKindTabBar.kinds[item.tag]
        }
    }
}

/// Isolated grid view that does not subscribe to `Shelf` directly, so typing or unrelated state
/// changes never force SwiftUI to re-evaluate visible gallery tiles.
private struct BrowseGalleryGrid: View {
    let items: [Media]
    let list: Bool
    let columnCount: Int
    let wide: Bool
    let resolution: CoverResolution
    let showViewing: Bool
    let onOpen: (Media) -> Void
    let onDetails: ((Media) -> Void)?
    let onPrefetchFrom: (Int) -> Void

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: HETheme.Space.gutter, alignment: .top), count: columnCount)
    }

    var body: some View {
        LazyVGrid(columns: gridColumns, spacing: list ? 8 : HETheme.Space.margin) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                VStack(spacing: 0) {
                    Button { onOpen(item) } label: {
                        GalleryTile(item: item, list: list, wide: wide, resolution: resolution)
                            .equatable()
                    }
                    .buttonStyle(HETactileButtonStyle(scale: list ? 0.985 : 0.968))
                    .contextMenu {
                        if let onDetails {
                            Button("作品详情", systemImage: "info.circle") { onDetails(item) }
                        }
                    }
                    .accessibilityIdentifier("media-\(item.id)")
                    if showViewing, let stats = item.viewing {
                        WorthActions(id: item.id, stats: stats)
                    }
                }
                .onAppear {
                    if index % max(1, columnCount) == 0 {
                        onPrefetchFrom(index)
                    }
                }
            }
        }
        .padding(.horizontal)
    }
}

struct WorthView: View {
    static let explanation = "累计看过至少 3 次，跨至少 2 天，尚未收藏。"
    @State private var filter = Filter(sort: .watchDays, worth: true)

    var body: some View {
        BrowseView(mode: .worth, filter: $filter)
    }
}

private struct WorthActions: View {
    @EnvironmentObject private var shelf: Shelf
    let id: Int
    let stats: Media.ViewingStats
    @State private var saving = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) { counts; Spacer(minLength: 0); favorite }
            VStack(spacing: 0) { counts; favorite }
        }
    }

    private var counts: some View {
        Text("\(stats.viewCount) 次 · \(stats.watchDays) 天")
            .monospacedDigit().font(.caption.weight(.medium)).foregroundStyle(.secondary)
    }

    private var favorite: some View {
        Button {
            saving = true
            Task {
                defer { saving = false }
                do {
                    _ = try await shelf.api.patch(id, ["favorite": true])
                    HEHaptics.light()
                    shelf.revision += 1
                } catch { shelf.syncError = error.localizedDescription }
            }
        } label: {
            Group {
                if saving { ProgressView() }
                else { Image(systemName: "heart").foregroundStyle(HETheme.rose) }
            }
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(saving)
        .accessibilityLabel("加入收藏")
        .accessibilityIdentifier("worth-favorite-\(id)")
    }
}

struct BrowseView: View {
    enum Mode: String {
        case library = "媒体库", favorites = "收藏", details = "作品详情", worth = "值得收藏"
    }

    let mode: Mode
    @Binding var filter: Filter
    @EnvironmentObject private var shelf: Shelf
    @State private var detailID: Int?
    @State private var items: [Media] = []
    @State private var currentPage = 1
    @State private var total: Int?
    @State private var hasMore = false
    @State private var busy = false
    @State private var refreshing = false
    @State private var error: String?
    @State private var generation = UUID()
    private let pageSize = 36

    @AppStorage("galleryColumns") private var columns = 2
    @AppStorage("galleryRows") private var list = false
    @State private var filterSheet = false
    @State private var history: [Media] = []
    @State private var seed = Int.random(in: 1...999_999)
    @State private var historyRevision = 0
    @State private var resumeIndex = 0
    @State private var loadedFilter: Filter?
    @State private var loadedRevision = -1
    @Namespace private var kindChipNamespace
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var heading: String { mode.rawValue }
    private var favorites: Bool { mode == .favorites }
    private var isActiveTab: Bool {
        switch mode {
        case .library: shelf.activeTab == .library
        case .favorites: shelf.activeTab == .favorites
        case .details: shelf.activeTab == .more
        case .worth: shelf.activeTab == .favorites || shelf.activeTab == .more
        }
    }
    private var feedContext: MediaFeedContext {
        MediaFeedContext(favorites: favorites, filter: filter, seed: seed,
                         pageOffset: (currentPage - 1) * pageSize, pageTotal: total)
    }

    private func open(_ item: Media) {
        if mode == .details || item.kind == nil {
            detailID = item.id
        } else {
            shelf.openMedia(ViewerLaunch(item, neighbors: items, feedContext: feedContext))
        }
    }

    private var advancedCount: Int { filter.advancedCount }
    private var columnCount: Int { list ? 1 : min(6, max(1, columns) + (sizeClass == .regular ? 2 : 0)) }
    private var tileResolution: CoverResolution {
        CoverResolution.forGrid(list: list, columns: columnCount, wide: filter.kind == .video)
    }
    private var totalPages: Int {
        if let total {
            return max(1, (total + pageSize - 1) / pageSize)
        }
        return hasMore ? currentPage + 1 : max(1, currentPage)
    }
    private var searchHeaderShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(bottomLeadingRadius: HETheme.Radius.card,
                               bottomTrailingRadius: HETheme.Radius.card,
                               style: .continuous)
    }
    private var spotlight: Media? {
        guard mode == .library, filter == Filter() else { return nil }
        return history.first ?? items.first
    }
    var body: some View {
        Group {
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: HETheme.Space.stack) {
                        Color.clear.frame(height: 0).id("browse-top")
                        if mode == .library {
                            mediaKindSwitcher
                                .padding(.horizontal)
                        }
                        if let spotlight {
                            spotlightSection(spotlight)
                        }

                        if mode == .worth {
                            Text(WorthView.explanation)
                                .font(.footnote).foregroundStyle(.secondary)
                                .padding(.horizontal)
                        }
                        if mode != .library {
                            kindChipRow
                                .padding(.horizontal)
                                .animation(HETheme.Motion.snappy, value: filter.kind)
                        }

                        controlsRow(scrollProxy: scrollProxy)
                            .padding(.horizontal)
                            .zIndex(2)

                        if advancedCount > 0 {
                            Button {
                                HEHaptics.light()
                                withAnimation(HETheme.Motion.snappy) {
                                    filter = filter.clearingAdvanced()
                                }
                            } label: {
                                Label("清除 \(advancedCount) 项筛选", systemImage: "xmark.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.heAccent)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(HETheme.accentFill.opacity(0.12), in: Capsule())
                                    .overlay(Capsule().strokeBorder(HETheme.accentFill.opacity(0.24), lineWidth: 0.5))
                            }
                            .buttonStyle(HETactileButtonStyle(scale: 0.95))
                            .padding(.horizontal)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        if !items.isEmpty {
                            BrowseGalleryGrid(
                                items: items,
                                list: list,
                                columnCount: columnCount,
                                wide: filter.kind == .video,
                                resolution: tileResolution,
                                showViewing: mode == .worth,
                                onOpen: open,
                                onDetails: mode == .details ? nil : { detailID = $0.id }
                            ) { startIndex in
                                prefetchAhead(from: startIndex)
                            }
                        }

                        if let error {
                            RetryView(message: error) { Task { await load(page: currentPage) } }
                        } else if busy && !refreshing && items.isEmpty {
                            skeletonGrid
                        } else if !busy && items.isEmpty && mode == .worth && filter.kind == nil && filter.search.isEmpty && advancedCount == 0 {
                            ContentUnavailableView("暂时没有值得收藏的作品", systemImage: "heart",
                                                   description: Text("以后常看的视频和漫画会出现在这里。"))
                        } else if !busy && items.isEmpty {
                            ContentUnavailableView(
                                favorites && filter == Filter() ? "还没有收藏" : "没有找到作品",
                                systemImage: favorites ? "heart" : "rectangle.stack",
                                description: Text(favorites && filter == Filter() ? "在媒体库长按作品，选择「作品详情」后点爱心。" : "试试其他关键词或筛选条件。")
                            )
                            .padding(.top, 28)
                        }

                        if totalPages > 1 || hasMore || currentPage > 1 {
                            PaginationBar(
                                currentPage: currentPage,
                                totalPages: totalPages,
                                totalIsKnown: total != nil || !hasMore,
                                busy: busy
                            ) { targetPage in
                                currentPage = targetPage
                                Task {
                                    await load(page: targetPage, preserveContent: false)
                                    withAnimation(.easeOut(duration: 0.22)) {
                                        scrollProxy.scrollTo("browse-top", anchor: .top)
                                    }
                                }
                            }
                        }
                    }.padding(.vertical, 8)
                }.background(HETheme.page)
                .heMiniAudioInset()
            }
            .navigationTitle(heading).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if favorites {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink("值得收藏") { WorthView() }
                    }
                    ToolbarItem(placement: .principal) {
                        HStack(spacing: 7) {
                            Image("Brand").resizable().frame(width: 24, height: 24).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous)).accessibilityHidden(true)
                            Text(heading).font(.headline)
                        }
                    }
                }
            }
            .toolbar(mode == .library ? .hidden : .visible, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    HESearchField(prompt: "搜索标题、作者或标签", text: $filter.search, identifier: "library-search")
                        .padding(.horizontal)
                        .padding(.vertical, 7)
                    Divider().opacity(0.45)
                }
                .clipShape(searchHeaderShape)
                .background {
                    searchHeaderShape.fill(.bar).ignoresSafeArea(edges: .top)
                }
            }.scrollDismissesKeyboard(.interactively)
            .sheet(isPresented: $filterSheet) { FilterSheet(selection: filter) { filter = $0 } }
            .refreshable {
                if mode == .library { historyRevision += 1 }
                await load(page: currentPage)
            }
            .navigationDestination(item: $detailID) { id in
                MediaDetail(id: id, neighbors: items, feedContext: feedContext)
                    .toolbar(.visible, for: .navigationBar)
            }
            .onChange(of: shelf.libraryJumpRevision) { _, _ in
                if mode == .library { detailID = nil }
            }
            .task(id: filter) {
                if loadedFilter != filter {
                    let searchChanged = loadedFilter?.search != filter.search
                    currentPage = 1
                    await load(page: 1, debounce: searchChanged && !filter.search.isEmpty, preserveContent: false)
                } else if loadedRevision != shelf.revision {
                    await load(page: currentPage, preserveContent: true)
                }
            }
            .task(id: historyRevision) {
                guard mode == .library else { return }
                let recent = try? await shelf.api.get([Media].self, "mobile/media", query: [.init(name: "sort", value: "opened"), .init(name: "view_status", value: "viewing"), .init(name: "limit", value: "8")])
                if !Task.isCancelled, let recent {
                    history = recent.filter { $0.lastOpenedAt != nil }
                    resumeIndex = min(resumeIndex, max(0, history.count - 1))
                    shelf.prefetchCovers(history.prefix(3).compactMap(\.coverPath), resolution: .hero)
                }
            }
            .onChange(of: shelf.revision) { _, _ in
                if mode == .library { historyRevision += 1 }
                if loadedFilter != nil { Task { await load(page: currentPage) } }
            }
            .onChange(of: shelf.activeTab) { _, _ in
                guard isActiveTab, loadedFilter != nil, loadedRevision != shelf.revision else { return }
                if mode == .library { historyRevision += 1 }
                Task { await load(page: currentPage) }
            }
            .onAppear {
                guard isActiveTab, loadedFilter != nil, loadedRevision != shelf.revision, !busy else { return }
                if mode == .library { historyRevision += 1 }
                Task { await load(page: currentPage) }
            }
        }
    }

    @ViewBuilder
    private func spotlightSection(_ spotlight: Media) -> some View {
        if history.count > 1 {
            VStack(spacing: 8) {
                TabView(selection: $resumeIndex) {
                    ForEach(Array(history.enumerated()), id: \.element.id) { index, item in
                        Button { open(item) } label: { ContinueCard(item: item, continuing: true) }
                            .buttonStyle(HETactileButtonStyle(scale: 0.985))
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(height: 186)
                .overlay(alignment: .topTrailing) {
                    Text("\(resumeIndex + 1) / \(history.count)")
                        .font(.caption2.monospacedDigit().bold())
                        .contentTransition(.numericText())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .foregroundStyle(.white)
                        .background(Color.black.opacity(0.50), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                        .padding(12)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal)

                HStack(spacing: 5) {
                    ForEach(history.indices, id: \.self) { idx in
                        Capsule()
                            .fill(idx == resumeIndex ? HETheme.accentFill : Color.primary.opacity(0.18))
                            .frame(width: idx == resumeIndex ? 16 : 5, height: 5)
                            .animation(HETheme.Motion.snappy, value: resumeIndex)
                    }
                }
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
            }
        } else {
            Button { open(spotlight) } label: {
                ContinueCard(item: spotlight, continuing: !history.isEmpty)
            }
            .buttonStyle(HETactileButtonStyle(scale: 0.985))
            .padding(.horizontal)
            .accessibilityIdentifier("spotlight")
        }
    }

    @ViewBuilder private var mediaKindSwitcher: some View {
        let selection = Binding(get: { filter.kind }, set: selectMediaKind)
        if #available(iOS 26.0, *) {
            MediaKindTabBar(selection: selection)
                .frame(height: 64)
        } else {
            Picker("媒体类型", selection: selection) {
                Text("全部").tag(nil as MediaKind?)
                ForEach(MediaKind.allCases, id: \.self) { kind in
                    Text(kind.label).tag(kind as MediaKind?)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.large)
            .accessibilityIdentifier("library-media-kind")
        }
    }

    private var kindChipRow: some View {
        HStack(spacing: 5) {
            kindChip(nil)
            ForEach(filter.availableKinds, id: \.self) { kindChip($0) }
        }
        .padding(4)
        .background(HETheme.card, in: Capsule())
        .overlay(Capsule().strokeBorder(HETheme.border, lineWidth: 0.5))
    }

    private func kindChip(_ kind: MediaKind?) -> some View {
        let active = filter.kind == kind
        return Button {
            selectMediaKind(kind)
        } label: {
            Text(kind?.label ?? "全部")
                .font(.subheadline.weight(active ? .semibold : .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .foregroundStyle(active ? HETheme.onAccent : Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background {
                    if active {
                        Capsule()
                            .fill(HETheme.accentGradient)
                            .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
                            .matchedGeometryEffect(id: "activeKindChip", in: kindChipNamespace)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func selectMediaKind(_ kind: MediaKind?) {
        guard filter.kind != kind else { return }
        HEHaptics.selection()
        var nextFilter = filter
        nextFilter.kind = kind
        if let cached = shelf.cachedBrowsePage(favorites: favorites, filter: nextFilter, seed: seed),
           cached.revision == shelf.revision {
            // Synchronous swap from pre-warmed memory cache with zero opacity fade-to-black dip.
            currentPage = 1
            items = cached.items
            total = cached.total
            hasMore = cached.hasMore
            loadedFilter = nextFilter
            loadedRevision = cached.revision
            error = nil
            filter = nextFilter
            return
        }
        // Instant client-side pre-filter from currently loaded "全部" items when first switching
        // before background warmup completes, eliminating empty/black screen flash.
        if let kind {
            var allFilter = nextFilter
            allFilter.kind = nil
            let source = shelf.cachedBrowsePage(favorites: favorites, filter: allFilter, seed: seed)?.items ?? (filter.kind == nil ? items : [])
            let matched = source.filter { $0.kind == kind }
            if !matched.isEmpty {
                currentPage = 1
                items = matched
                filter = nextFilter
                return
            }
        }
        filter = nextFilter
    }

    private func controlsRow(scrollProxy: ScrollViewProxy) -> some View {
        HStack(spacing: 6) {
            Text(total.map { "\($0) 部作品" } ?? "作品")
                .font(.headline.weight(.bold))
                .monospacedDigit()
                .contentTransition(.numericText())
            Spacer()
            Menu {
                Picker("排序", selection: $filter.sort) {
                    ForEach(Sort.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if filter.sort == .random {
                    Button("换一批") {
                        HEHaptics.light()
                        seed = Int.random(in: 1...999_999)
                        currentPage = 1
                        Task {
                            await load(page: 1, preserveContent: false)
                            withAnimation(.easeOut(duration: 0.2)) {
                                scrollProxy.scrollTo("browse-top", anchor: .top)
                            }
                        }
                    }
                }
            } label: {
                Label(filter.sort.label, systemImage: "arrow.up.arrow.down")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(HETheme.card, in: Capsule())
                    .overlay(Capsule().strokeBorder(HETheme.border, lineWidth: 0.5))
            }
            .accessibilityLabel("排序：" + filter.sort.label)

            Menu {
                Button {
                    HEHaptics.selection()
                    withAnimation(HETheme.Motion.smooth) { list = true }
                } label: {
                    if list { Label("紧凑列表", systemImage: "checkmark") } else { Text("紧凑列表") }
                }
                ForEach(1...4, id: \.self) { n in
                    Button {
                        HEHaptics.selection()
                        withAnimation(HETheme.Motion.smooth) {
                            columns = n
                            list = false
                        }
                    } label: {
                        if !list && columns == n { Label("\(n) 列海报", systemImage: "checkmark") }
                        else { Text("\(n) 列海报") }
                    }
                }
            } label: {
                Image(systemName: list ? "list.bullet" : "square.grid.2x2")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(HETheme.card, in: Circle())
                    .overlay(Circle().strokeBorder(HETheme.border, lineWidth: 0.5))
            }
            .accessibilityLabel("显示方式")

            Button {
                HEHaptics.light()
                filterSheet = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: advancedCount > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(advancedCount > 0 ? Color.heAccent : .primary)
                        .frame(width: 36, height: 36)
                        .background(HETheme.card, in: Circle())
                        .overlay(
                            Circle().strokeBorder(
                                advancedCount > 0 ? HETheme.accentFill.opacity(0.55) : HETheme.border,
                                lineWidth: advancedCount > 0 ? 1 : 0.5
                            )
                        )
                    if advancedCount > 0 {
                        Text("\(advancedCount)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(HETheme.accentFill, in: Circle())
                            .offset(x: 3, y: -3)
                    }
                }
            }
            .buttonStyle(HETactileButtonStyle(scale: 0.92))
            .accessibilityLabel("作品筛选")
        }
    }

    private var skeletonGrid: some View {
        let count = columnCount
        let placeholders = list ? 6 : max(6, count * 3)
        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: HETheme.Space.gutter, alignment: .top), count: count),
            spacing: list ? 8 : HETheme.Space.margin
        ) {
            ForEach(0..<placeholders, id: \.self) { _ in
                GallerySkeletonTile(list: list, wide: filter.kind == .video)
            }
        }
        .padding(.horizontal)
    }

    private func prefetchAhead(from index: Int) {
        let start = index + 1
        guard start < items.count else { return }
        let end = min(items.count, start + max(8, columnCount * 4))
        let names = items[start..<end].compactMap(\.coverPath)
        shelf.prefetchCovers(names, resolution: tileResolution)
    }

    @MainActor private func load(page targetPage: Int, debounce: Bool = false, preserveContent: Bool = true) async {
        let request = UUID()
        generation = request
        let selection = filter
        let targetRevision = shelf.revision
        let clampedTarget = max(1, targetPage)
        let cachedFirstPage = clampedTarget == 1 ? shelf.cachedBrowsePage(favorites: favorites, filter: selection, seed: seed) : nil
        let alreadyShowingKindMatch = selection.kind != nil && !items.isEmpty && items.allSatisfy { $0.kind == selection.kind }
        let keepExisting = (preserveContent && selection == loadedFilter && !items.isEmpty) || alreadyShowingKindMatch
        if let cachedFirstPage, !keepExisting {
            items = cachedFirstPage.items
            total = cachedFirstPage.total
            hasMore = cachedFirstPage.hasMore
        } else if !keepExisting {
            items = []
            hasMore = false
        }
        error = nil
        busy = true
        refreshing = keepExisting || cachedFirstPage != nil
        defer {
            if request == generation {
                busy = false
                refreshing = false
            }
        }
        do {
            if debounce { try await Task.sleep(for: .milliseconds(300)) }
            let query = selection.apiQueryItems(favorites: favorites, seed: seed)
            var resolvedPage = clampedTarget
            var cursor = (resolvedPage - 1) * pageSize
            var pagination = [URLQueryItem(name: "offset", value: String(cursor)), URLQueryItem(name: "limit", value: String(pageSize))]
            var (data, response) = try await shelf.api.data("media", query: query + pagination)
            guard request == generation, !Task.isCancelled else { return }
            var decoded = try shelf.api.decode([Media].self, data)
            var filteredTotal = response.value(forHTTPHeaderField: "X-Total-Count").flatMap(Int.init)

            if decoded.isEmpty, resolvedPage > 1 {
                let fallbackPage = filteredTotal.map { max(1, ($0 + pageSize - 1) / pageSize) } ?? (resolvedPage - 1)
                resolvedPage = max(1, min(fallbackPage, resolvedPage - 1))
                cursor = (resolvedPage - 1) * pageSize
                pagination = [URLQueryItem(name: "offset", value: String(cursor)), URLQueryItem(name: "limit", value: String(pageSize))]
                (data, response) = try await shelf.api.data("media", query: query + pagination)
                guard request == generation, !Task.isCancelled else { return }
                decoded = try shelf.api.decode([Media].self, data)
                filteredTotal = response.value(forHTTPHeaderField: "X-Total-Count").flatMap(Int.init)
            }

            currentPage = resolvedPage
            items = decoded
            loadedFilter = selection
            loadedRevision = targetRevision
            total = filteredTotal
            let endOffset = cursor + decoded.count
            hasMore = !decoded.isEmpty && (filteredTotal.map { endOffset < $0 } ?? (decoded.count == pageSize))
            if resolvedPage == 1 {
                shelf.storeBrowsePage(
                    Shelf.CachedBrowsePage(items: decoded, total: filteredTotal, hasMore: hasMore, revision: targetRevision),
                    favorites: favorites,
                    filter: selection,
                    seed: seed
                )
            }
            // Warm covers below the initial fold so visible top cells get full priority.
            let initialVisible = min(decoded.count, max(4, columnCount * 3))
            shelf.prefetchCovers(decoded.dropFirst(initialVisible).prefix(12).compactMap(\.coverPath), resolution: tileResolution)
            if resolvedPage == 1, selection.kind == nil {
                shelf.warmupMediaKinds(favorites: favorites, baseFilter: selection, seed: seed, pageSize: pageSize, resolution: tileResolution)
            }
        } catch {
            if request == generation && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

/// Error state with a retry button. Every list screen shows this instead of its own layout.
struct RetryView: View {
    let message: String
    let action: () -> Void
    var body: some View {
        HEErrorState(message: message, retry: action)
    }
}
