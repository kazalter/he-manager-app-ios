import SwiftUI
import ImageIO

@MainActor
final class Shelf: ObservableObject {
    let api: API
    let covers = NSCache<NSString, UIImage>()
    @Published var revision = 0
    @Published var syncError: String?
    // Chain writes per work so an older position cannot finish after a newer one.
    private var positions: [Int: Task<Void, Never>] = [:]
    private var generations: [Int: UUID] = [:]

    init(session: LoginSession) {
        api = API(base: session.base, identity: session)
        covers.totalCostLimit = 48 * 1024 * 1024
    }

    func savePosition(_ id: Int, _ position: Int, status: String? = nil) {
        let previous = positions[id]
        let generation = UUID()
        generations[id] = generation
        positions[id] = Task {
            await previous?.value
            if generations[id] != generation { return }
            var fields: [String: Any] = ["progress": position]
            if let status { fields["view_status"] = status }
            do { _ = try await api.patch(id, fields) }
            catch { syncError = "进度未同步。\(error.localizedDescription)" }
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
        let data = try await api.data("mobile/thumbnails/" + (name as NSString).lastPathComponent).0
        let image = try await decodedImage(data, maxPixels: 580)
        covers.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height) * 4)
        return image
    }
}

func decodedImage(_ data: Data, maxPixels: Int) async throws -> UIImage {
    try Task.checkCancellation()
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixels
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        throw ServerError("无法显示这张图片。")
    }
    return UIImage(cgImage: image)
}

struct LibraryRoot: View {
    let session: LoginSession
    @StateObject private var shelf: Shelf
    init(session: LoginSession) {
        self.session = session
        _shelf = StateObject(wrappedValue: Shelf(session: session))
    }
    var body: some View {
        TabView {
            BrowseView(favorites: false).tabItem { Label("媒体库", systemImage: "rectangle.stack") }
            BrowseView(favorites: true).tabItem { Label("收藏", systemImage: "heart") }
            CreatorsView().tabItem { Label("创作者", systemImage: "person.2") }
            AccountView(session: session).tabItem { Label("设置", systemImage: "gearshape") }
        }
        .environmentObject(shelf)
        .alert("同步提示", isPresented: Binding(get: { shelf.syncError != nil }, set: { if !$0 { shelf.syncError = nil } })) {
            Button("好") { shelf.syncError = nil }
        } message: { Text(shelf.syncError ?? "") }
    }
}

struct Cover: View {
    let name: String?
    let kind: MediaKind?
    @EnvironmentObject private var shelf: Shelf
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Color.heAccent.opacity(0.10)
            if let image {
                GeometryReader { bounds in
                    Image(uiImage: image).resizable().scaledToFill().frame(width: bounds.size.width, height: bounds.size.height).clipped()
                }
            } else {
                Image(systemName: kind?.icon ?? "rectangle.stack").font(.largeTitle.weight(.light)).foregroundStyle(Color.heAccent.opacity(0.7))
            }
        }
        .accessibilityHidden(true)
        .task(id: name) {
            image = nil
            guard let name else { return }
            let result = try? await shelf.cover(name)
            if !Task.isCancelled { image = result }
        }
    }
}

private enum Sort: String, CaseIterable {
    case date, opened, title, rating
    var label: String {
        switch self { case .date: "最近入库"; case .opened: "最近打开"; case .title: "标题"; case .rating: "评分" }
    }
}

private enum Viewing: String, CaseIterable {
    case all, unviewed, viewing, viewed
    var label: String {
        switch self { case .all: "全部进度"; case .unviewed: "未开始"; case .viewing: "进行中"; case .viewed: "已看完" }
    }
}

private struct Filter: Equatable {
    var viewing = Viewing.all
    var search = ""
    var kind: MediaKind?
    var sort = Sort.date
}

struct BrowseView: View {
    let favorites: Bool
    @EnvironmentObject private var shelf: Shelf
    @State private var filter = Filter()
    @State private var items: [Media] = []
    @State private var offset = 0
    @State private var total: Int?
    @State private var hasMore = false
    @State private var busy = false
    @State private var error: String?
    @State private var generation = UUID()
    private let pageSize = 48

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            chip(nil)
                            ForEach(MediaKind.allCases, id: \.self) { chip($0) }
                        }.padding(.horizontal)
                    }.scrollIndicators(.hidden)
                    HStack {
                        if let total { Text("\(total) 部作品").monospacedDigit() }
                        Spacer()
                        Menu {
                            Picker("阅读与播放进度", selection: $filter.viewing) {
                                ForEach(Viewing.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                        } label: { Text(filter.viewing.label) }
                        Menu {
                            Picker("排序", selection: $filter.sort) {
                                ForEach(Sort.allCases, id: \.self) { Text($0.label).tag($0) }
                            }
                        } label: { Label(filter.sort.label, systemImage: "arrow.up.arrow.down") }
                    }.font(.subheadline).foregroundStyle(.secondary).padding(.horizontal)
                    if !items.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 145, maximum: 260), spacing: 14)], alignment: .leading, spacing: 20) {
                            ForEach(items) { item in
                                NavigationLink(value: item.id) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Cover(name: item.coverPath, kind: item.kind)
                                            .aspectRatio(0.80, contentMode: .fit)
                                            .clipShape(RoundedRectangle(cornerRadius: 9))
                                            .overlay(alignment: .bottomLeading) {
                                                if let kind = item.kind {
                                                    Image(systemName: kind.icon).font(.caption.weight(.semibold))
                                                        .padding(6).foregroundStyle(.white).background(.black.opacity(0.65), in: Capsule()).padding(6)
                                                }
                                            }
                                        Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                                        Text(item.caption).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(.plain).accessibilityIdentifier("media-\(item.id)")
                            }
                        }.padding(.horizontal)
                    }
                    if let error {
                        RetryView(message: error) { Task { await load(reset: items.isEmpty) } }
                    } else if busy { ProgressView().frame(maxWidth: .infinity).padding() }
                    else if items.isEmpty {
                        ContentUnavailableView(favorites && filter == Filter() ? "还没有收藏" : "没有找到作品",
                                               systemImage: favorites ? "heart" : "rectangle.stack",
                                               description: Text(favorites && filter == Filter() ? "在作品详情中点爱心，即可加入收藏。" : "可以试试其他关键词或媒体类型。"))
                    }
                    if hasMore && !busy && error == nil {
                        Button("载入更多") { Task { await load(reset: false) } }.frame(maxWidth: .infinity)
                    }
                }.padding(.vertical, 12)
            }
            .navigationTitle(favorites ? "收藏" : "媒体库")
            .searchable(text: $filter.search, prompt: "搜索标题、作者或标签")
            .refreshable { await load(reset: true) }
            .navigationDestination(for: Int.self) { MediaDetail(id: $0) }
            .task(id: filter) { await load(reset: true, debounce: !filter.search.isEmpty) }
            .onChange(of: shelf.revision) { _, _ in Task { await load(reset: true) } }
        }
    }

    private func chip(_ kind: MediaKind?) -> some View {
        Button {
            filter.kind = kind
        } label: {
            Text(kind?.label ?? "全部").font(.subheadline.weight(.medium))
                .foregroundStyle(filter.kind == kind ? Color.white : .primary)
                .padding(.vertical, 8).padding(.horizontal, 15)
                .background(filter.kind == kind ? Color(red: 0.33, green: 0.26, blue: 0.70) : Color(.secondarySystemBackground), in: Capsule())
        }.accessibilityAddTraits(filter.kind == kind ? .isSelected : [])
    }

    @MainActor private func load(reset: Bool, debounce: Bool = false) async {
        if !reset && busy { return }
        let request = UUID()
        generation = request
        let selection = filter
        if reset { items = []; offset = 0; total = nil; hasMore = false }
        error = nil
        busy = true
        defer { if request == generation { busy = false } }
        do {
            if debounce { try await Task.sleep(for: .milliseconds(300)) }
            var query = [URLQueryItem(name: "limit", value: String(pageSize)), URLQueryItem(name: "offset", value: String(offset)), URLQueryItem(name: "sort", value: selection.sort.rawValue)]
            if let kind = selection.kind { query.append(.init(name: "media_type", value: kind.rawValue)) }
            if selection.viewing != .all { query.append(.init(name: "view_status", value: selection.viewing.rawValue)) }
            if !selection.search.isEmpty { query.append(.init(name: "search", value: selection.search)) }
            if favorites { query += [.init(name: "favorite", value: "true"), .init(name: "is_missing", value: "false")] }
            let (data, response) = try await shelf.api.data(favorites ? "media" : "mobile/media", query: query)
            let page = try shelf.api.decode([Media].self, data)
            guard request == generation, !Task.isCancelled else { return }
            total = response.value(forHTTPHeaderField: "X-Total-Count").flatMap(Int.init)
            var known = Set(items.map(\.id))
            items += page.filter { known.insert($0.id).inserted }
            offset += page.count
            hasMore = !page.isEmpty && (total.map { offset < $0 } ?? (page.count == pageSize))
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

private struct AccountView: View {
    let session: LoginSession
    @EnvironmentObject private var connection: Connection
    @State private var confirm = false
    private var webURL: URL? {
        var parts = URLComponents(url: session.base, resolvingAgainstBaseURL: false)
        if parts?.port == 8010 { parts?.port = 8011 }
        return parts?.url
    }
    var body: some View {
        NavigationStack {
            List {
                Section("当前账号") {
                    LabeledContent("用户名", value: session.account.username)
                    LabeledContent("权限", value: session.account.isAdmin ? "管理员" : "用户")
                }
                Section("服务器") {
                    Text(session.base.absoluteString).textSelection(.enabled)
                    if let webURL { Link(destination: webURL) { Label("打开网页版管理工具", systemImage: "safari") } }
                }
                Button("退出登录", role: .destructive) { confirm = true }
            }.navigationTitle("设置")
            .alert("退出当前账号？", isPresented: $confirm) {
                Button("取消", role: .cancel) {}
                Button("退出登录", role: .destructive) { connection.disconnect() }
            }
        }
    }
}
