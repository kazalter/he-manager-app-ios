import SwiftUI
import ImageIO
import WebKit

enum AppTab: Hashable {
    case library, discover, favorites, more
}

@MainActor
final class Shelf: ObservableObject {
    let api: API
    let webStore = WKWebsiteDataStore.nonPersistent()
    let covers = NSCache<NSString, UIImage>()
    @Published var activeTab: AppTab = .library
    @Published var libraryFilter = Filter()
    @Published var favoritesFilter = Filter()
    @Published private(set) var libraryJumpRevision = 0
    @Published var revision = 0
    @Published var syncError: String?
    // Chain writes per work so an older position cannot finish after a newer one.
    private var positions: [Int: Task<Void, Never>] = [:]
    private var generations: [Int: UUID] = [:]
    private var coverLoads: [String: Task<UIImage, Error>] = [:]

    init(api: API) {
        self.api = api
        covers.totalCostLimit = 128 * 1024 * 1024
    }

    func openLibrary(with filter: Filter) {
        libraryFilter = filter
        libraryJumpRevision += 1
        activeTab = .library
    }

    func resetCaches() {
        covers.removeAllObjects()
        for load in coverLoads.values { load.cancel() }
        coverLoads.removeAll()
        for task in positions.values { task.cancel() }
        positions.removeAll()
        generations.removeAll()
        syncError = nil
        let store = webStore
        store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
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

    func cover(_ name: String) async throws -> UIImage {
        let key = name as NSString
        if let image = covers.object(forKey: key) { return image }
        // Several cells can ask for the same cover at once (spotlight and grid); share one download.
        if let pending = coverLoads[name] { return try await pending.value }
        let api = api
        let load = Task {
            let data = try await api.data("mobile/thumbnails/" + (name as NSString).lastPathComponent).0
            return try await decodedImage(data, maxPixels: 580)
        }
        coverLoads[name] = load
        defer { coverLoads[name] = nil }
        let image = try await load.value
        covers.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height) * 4)
        return image
    }
}

/// Decodes off the main thread into a ready-to-draw bitmap.
/// `minWidth` keeps very tall pages (webtoon strips) sharp: the long-side limit grows until the
/// width reaches `minWidth` pixels, within a total pixel budget.
func decodedImage(_ data: Data, maxPixels: Int, minWidth: Int? = nil) async throws -> UIImage {
    try Task.checkCancellation()
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
        throw ServerError("无法显示这张图片。")
    }
    var limit = maxPixels
    if let minWidth,
       let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
       var width = properties[kCGImagePropertyPixelWidth] as? Int,
       var height = properties[kCGImagePropertyPixelHeight] as? Int,
       width > 0, height > 0 {
        if let orientation = properties[kCGImagePropertyOrientation] as? Int, orientation >= 5 {
            swap(&width, &height)
        }
        if height > width, height > maxPixels {
            let budget = 8_000_000.0
            let aspect = Double(height) / Double(width)
            let wantedWidth = min(Double(width), Double(minWidth), (budget / aspect).squareRoot())
            limit = max(maxPixels, min(height, Int((wantedWidth * aspect).rounded(.up))))
        }
    }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: limit
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        throw ServerError("无法显示这张图片。")
    }
    return UIImage(cgImage: image)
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
            BrowseView(favorites: false)
                .tabItem { Label("媒体库", systemImage: "rectangle.stack") }
                .tag(AppTab.library)
            DiscoverView()
                .tabItem { Label("发现", systemImage: "safari") }
                .tag(AppTab.discover)
            BrowseView(favorites: true)
                .tabItem { Label("收藏", systemImage: "heart") }
                .tag(AppTab.favorites)
            MoreView(session: session)
                .tabItem { Label("更多", systemImage: "ellipsis.circle") }
                .tag(AppTab.more)
        }
        .environmentObject(shelf)
        .environment(\.shelfStore, shelf)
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
    }
}

struct Cover: View {
    let name: String?
    let kind: MediaKind?
    @Environment(\.shelfStore) private var shelf
    @State private var loaded: (name: String, image: UIImage)?

    /// Reads the memory cache synchronously, so a cell scrolled back into view
    /// shows its cover on the first frame instead of flashing the placeholder.
    private var image: UIImage? {
        guard let name else { return nil }
        if let loaded, loaded.name == name { return loaded.image }
        return shelf?.covers.object(forKey: name as NSString)
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [(kind?.ink ?? .heAccent).opacity(0.64), kind?.ink ?? .heAccent], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let image {
                GeometryReader { bounds in
                    Image(uiImage: image).resizable().scaledToFill().frame(width: bounds.size.width, height: bounds.size.height).clipped()
                }
                .transition(.opacity)
            } else {
                Image(systemName: kind?.icon ?? "rectangle.stack").font(.largeTitle.weight(.light)).foregroundStyle(.white.opacity(0.86))
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: name) {
            guard let name, let shelf, image == nil else { return }
            guard let result = try? await shelf.cover(name), !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) { loaded = (name, result) }
        }
    }
}

enum Sort: String, CaseIterable {
    case date, opened, title, rating, random
    var label: String {
        switch self { case .date: "最近入库"; case .opened: "最近打开"; case .title: "标题"; case .rating: "评分"; case .random: "随机漫游" }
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
        return clean
    }

    func apiQueryItems(favorites: Bool, seed: Int) -> [URLQueryItem] {
        var query = [URLQueryItem(name: "sort", value: sort.rawValue)]
        if let kind { query.append(.init(name: "media_type", value: kind.rawValue)) }
        if viewing != .all { query.append(.init(name: "view_status", value: viewing.rawValue)) }
        let trimmedSearch = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSearch.isEmpty { query.append(.init(name: "search", value: trimmedSearch)) }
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

struct BrowseView: View {
    let favorites: Bool
    @EnvironmentObject private var shelf: Shelf
    @State private var path = NavigationPath()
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
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var heading: String { favorites ? "收藏" : "媒体库" }
    private var isActiveTab: Bool { favorites ? shelf.activeTab == .favorites : shelf.activeTab == .library }
    private var filterBinding: Binding<Filter> {
        favorites ? $shelf.favoritesFilter : $shelf.libraryFilter
    }
    private var filter: Filter {
        get { favorites ? shelf.favoritesFilter : shelf.libraryFilter }
        nonmutating set {
            if favorites { shelf.favoritesFilter = newValue }
            else { shelf.libraryFilter = newValue }
        }
    }
    private var advancedCount: Int { filter.advancedCount }
    private var totalPages: Int {
        if let total {
            return max(1, (total + pageSize - 1) / pageSize)
        }
        return hasMore ? currentPage + 1 : max(1, currentPage)
    }
    private var spotlight: Media? {
        guard !favorites, filter == Filter() else { return nil }
        return history.first ?? items.first
    }
    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        Color.clear.frame(height: 0).id("browse-top")
                        if let spotlight {
                            if history.count > 1 {
                                TabView(selection: $resumeIndex) {
                                    ForEach(Array(history.enumerated()), id: \.element.id) { index, item in
                                        NavigationLink(value: item.id) { ContinueCard(item: item, continuing: true) }
                                            .buttonStyle(.plain).tag(index)
                                    }
                                }.tabViewStyle(.page(indexDisplayMode: .never)).frame(height: 178)
                                    .overlay(alignment: .topTrailing) {
                                        Text("\(resumeIndex + 1) / \(history.count)").font(.caption2.monospacedDigit().bold())
                                            .padding(.horizontal, 7).padding(.vertical, 4).foregroundStyle(.white)
                                            .background(.black.opacity(0.52), in: Capsule()).padding(10).allowsHitTesting(false)
                                    }.padding(.horizontal)
                            } else {
                                NavigationLink(value: spotlight.id) {
                                    ContinueCard(item: spotlight, continuing: !history.isEmpty)
                                }.buttonStyle(.plain).padding(.horizontal).accessibilityIdentifier("spotlight")
                            }
                        }
                        HStack(spacing: 6) {
                            chip(nil)
                            ForEach(MediaKind.allCases, id: \.self) { chip($0) }
                        }.padding(.horizontal)
                        HStack {
                            Text(total.map { "\($0) 部作品" } ?? "作品").font(.headline)
                            Spacer()
                            Menu {
                                Picker("排序", selection: filterBinding.sort) {
                                    ForEach(Sort.allCases, id: \.self) { Text($0.label).tag($0) }
                                }
                                if filter.sort == .random {
                                    Button("换一批") {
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
                            } label: { Label(filter.sort.label, systemImage: "arrow.up.arrow.down").font(.subheadline) }
                            Menu {
                                Button("紧凑列表") { list = true }
                                ForEach(1...4, id: \.self) { n in Button("\(n) 列海报") { columns = n; list = false } }
                            } label: {
                                Image(systemName: list ? "list.bullet" : "square.grid.2x2")
                                    .frame(width: 36, height: 42)
                                    .contentShape(Rectangle())
                            }.accessibilityLabel("显示方式")
                            Button { filterSheet = true } label: {
                                Image(systemName: advancedCount > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                                    .font(.title3).frame(width: 36, height: 42)
                                    .contentShape(Rectangle())
                            }.accessibilityLabel("作品筛选")
                        }.padding(.horizontal).zIndex(2)
                        if advancedCount > 0 {
                            Button("清除 \(advancedCount) 项筛选") { filter = filter.clearingAdvanced() }
                                .font(.subheadline).padding(.horizontal)
                        }
                        let count = list ? 1 : min(6, max(1, columns) + (sizeClass == .regular ? 2 : 0))
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: count), spacing: list ? 4 : 16) {
                            ForEach(items) { item in
                                NavigationLink(value: item.id) { GalleryTile(item: item, list: list, wide: filter.kind == .video) }
                                    .buttonStyle(.plain).accessibilityIdentifier("media-\(item.id)")
                            }
                        }.padding(.horizontal)
                        if let error {
                            RetryView(message: error) { Task { await load(page: currentPage) } }
                        } else if busy && !refreshing {
                            ProgressView().frame(maxWidth: .infinity).padding()
                        } else if items.isEmpty {
                            ContentUnavailableView(favorites && filter == Filter() ? "还没有收藏" : "没有找到作品",
                                                   systemImage: favorites ? "heart" : "rectangle.stack",
                                                   description: Text(favorites && filter == Filter() ? "在作品详情中点爱心，即可加入收藏。" : "试试其他关键词或筛选条件。"))
                        }
                        if totalPages > 1 || hasMore || currentPage > 1 {
                            PaginationBar(
                                currentPage: currentPage,
                                totalPages: totalPages,
                                hasMore: hasMore,
                                busy: busy
                            ) { targetPage in
                                currentPage = targetPage
                                Task {
                                    await load(page: targetPage, preserveContent: false)
                                    withAnimation(.easeOut(duration: 0.2)) {
                                        scrollProxy.scrollTo("browse-top", anchor: .top)
                                    }
                                }
                            }
                        }
                    }.padding(.vertical, 8)
                }.background(Color(.systemGroupedBackground))
            }
            .navigationTitle(heading).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if favorites {
                    ToolbarItem(placement: .principal) {
                        HStack(spacing: 7) {
                            Image("Brand").resizable().frame(width: 24, height: 24).clipShape(RoundedRectangle(cornerRadius: 6)).accessibilityHidden(true)
                            Text(heading).font(.headline)
                        }
                    }
                }
            }
            .toolbar(favorites ? .visible : .hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索标题、作者或标签", text: filterBinding.search)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
                        .accessibilityIdentifier("library-search")
                    if !filter.search.isEmpty {
                        Button { filter.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.accessibilityLabel("清除搜索")
                    }
                }.padding(.horizontal, 12).frame(height: 42)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal).padding(.vertical, 5).background(Color(.systemGroupedBackground))
            }.scrollDismissesKeyboard(.interactively)
            .sheet(isPresented: $filterSheet) { FilterSheet(selection: filter) { filter = $0 } }
            .refreshable {
                if !favorites { historyRevision += 1 }
                await load(page: currentPage)
            }
            .navigationDestination(for: Int.self) { id in
                MediaDetail(
                    id: id,
                    neighbors: items,
                    feedContext: MediaFeedContext(
                        favorites: favorites,
                        filter: filter,
                        seed: seed,
                        pageOffset: (currentPage - 1) * pageSize,
                        pageTotal: total
                    )
                )
                .toolbar(.visible, for: .navigationBar)
            }
            .onChange(of: shelf.libraryJumpRevision) { _, _ in
                if !favorites { path = NavigationPath() }
            }
            .task(id: filter) {
                if loadedFilter != filter {
                    let searchChanged = loadedFilter?.search != filter.search
                    currentPage = 1
                    await load(page: 1, debounce: searchChanged && !filter.search.isEmpty, preserveContent: false)
                }
            }
            .task(id: historyRevision) {
                guard !favorites else { return }
                let recent = try? await shelf.api.get([Media].self, "mobile/media", query: [.init(name: "sort", value: "opened"), .init(name: "view_status", value: "viewing"), .init(name: "limit", value: "8")])
                if !Task.isCancelled, let recent {
                    history = recent.filter { $0.lastOpenedAt != nil }
                    resumeIndex = min(resumeIndex, max(0, history.count - 1))
                }
            }
            .onChange(of: shelf.revision) { _, _ in
                if !favorites { historyRevision += 1 }
                if loadedFilter != nil { Task { await load(page: currentPage) } }
            }
            .onChange(of: shelf.activeTab) { _, _ in
                guard isActiveTab, loadedFilter != nil, loadedRevision != shelf.revision else { return }
                if !favorites { historyRevision += 1 }
                Task { await load(page: currentPage) }
            }
            .onAppear {
                guard isActiveTab, loadedFilter != nil, loadedRevision != shelf.revision, !busy else { return }
                if !favorites { historyRevision += 1 }
                Task { await load(page: currentPage) }
            }
        }
    }

    private func chip(_ kind: MediaKind?) -> some View {
        Button {
            filter.kind = kind
        } label: {
            Text(kind?.label ?? "全部").font(.subheadline.weight(.medium))
                .foregroundStyle(filter.kind == kind ? Color.white : .primary)
                .frame(maxWidth: .infinity).padding(.vertical, 9)
                .background(filter.kind == kind ? Color(red: 0.33, green: 0.26, blue: 0.70) : Color(.secondarySystemBackground), in: Capsule())
        }.accessibilityAddTraits(filter.kind == kind ? .isSelected : [])
    }

    @MainActor private func load(page targetPage: Int, debounce: Bool = false, preserveContent: Bool = true) async {
        let request = UUID()
        generation = request
        let selection = filter
        let targetRevision = shelf.revision
        let clampedTarget = max(1, targetPage)
        let keepExisting = preserveContent && selection == loadedFilter && !items.isEmpty
        if !keepExisting { items = []; hasMore = false }
        error = nil
        busy = true
        refreshing = keepExisting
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
        } catch {
            if request == generation && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

struct RetryView: View {
    let message: String
    let action: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("重试", action: action).buttonStyle(.bordered)
        }.padding().frame(maxWidth: .infinity)
    }
}
