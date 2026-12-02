import SwiftUI

private struct Creator: Decodable, Identifiable {
    let key: String
    let kind: String?
    let screenName: String?
    let displayName: String?
    let mediaCount: Int
    let postsKnown: Int?
    let postsPending: Int?
    let coverPath: String?

    var id: String { key }
    var name: String {
        if let displayName, !displayName.isEmpty { return displayName }
        if let screenName { return "@\(screenName)" }
        return String(key.dropFirst(2))
    }
    var isX: Bool { kind == "x" || key.hasPrefix("x:") }
    var pendingCount: Int { postsPending ?? 0 }
    var sortKey: String {
        if let displayName {
            let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let screenName {
            let trimmed = screenName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var section: String {
        guard let first = sortKey.first else { return "#" }
        let letter = String(first).uppercased()
        return letter.count == 1 && ("A"..."Z").contains(letter) ? letter : "#"
    }
    var profileURL: URL? {
        guard isX, let screenName, !screenName.isEmpty else { return nil }
        return URL(string: "https://x.com")?.appending(path: screenName)
    }
}

private enum CreatorIndexSort: String, CaseIterable {
    case count, name, recent, pending

    var label: String {
        switch self {
        case .count: "作品数"
        case .name: "名称"
        case .recent: "最近"
        case .pending: "待入库"
        }
    }

    // The API supports count, name and pending. Recent uses the dates of the matched works.
    var serverValue: String { self == .recent ? "count" : rawValue }
}

private enum CreatorWorkSort: String, CaseIterable {
    case newest, oldest, rating, title

    var label: String {
        switch self {
        case .newest: "最新"
        case .oldest: "最早"
        case .rating: "评分"
        case .title: "标题"
        }
    }

    func ordered(_ lhs: CreatorWork, _ rhs: CreatorWork) -> Bool {
        switch self {
        case .newest, .oldest:
            let left = lhs.createdAt ?? .distantPast
            let right = rhs.createdAt ?? .distantPast
            if left != right { return self == .newest ? left > right : left < right }
        case .rating:
            if lhs.media.rating != rhs.media.rating { return lhs.media.rating > rhs.media.rating }
        case .title:
            let result = lhs.media.title.localizedCompare(rhs.media.title)
            if result != .orderedSame { return result == .orderedAscending }
        }
        return self == .oldest ? lhs.id < rhs.id : lhs.id > rhs.id
    }
}

private struct CreatorKindChips: View {
    @Binding var selection: MediaKind?
    var counts: [String: Int]? = nil

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 7) {
                chip(nil)
                ForEach([MediaKind.manga, .video, .image, .audio], id: \.self) { chip($0) }
            }
        }.scrollIndicators(.hidden)
    }

    private func chip(_ kind: MediaKind?) -> some View {
        let active = selection == kind
        let key = kind?.rawValue ?? "all"
        let label = kind?.label ?? "全部"
        let count = counts.map { $0[key, default: 0] }
        return Button { selection = kind } label: {
            HStack(spacing: 4) {
                Text(label)
                if let count { Text(count, format: .number).monospacedDigit() }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(active ? Color.white : Color.primary)
            .padding(.horizontal, 11).frame(minHeight: 38)
            .background(active ? Color.heAccent : Color(.tertiarySystemFill), in: Capsule())
        }.buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityValue(count.map(String.init) ?? "")
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct CreatorsView: View {
    @EnvironmentObject private var shelf: Shelf
    @State private var creators: [Creator] = []
    @State private var search = ""
    @State private var kind: MediaKind?
    @State private var sort = CreatorIndexSort.count
    @State private var message: String?
    @State private var busy = true
    @State private var retry = 0
    @State private var recentDates: [RecentKey: Date] = [:]
    @State private var dateRevision = 0

    private struct Query: Equatable {
        let search: String
        let kind: MediaKind?
        let sort: CreatorIndexSort
        let revision: Int
        let retry: Int
    }

    private struct RecentKey: Hashable {
        let creator: String
        let kind: MediaKind?
    }

    private var query: Query {
        Query(search: search.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind,
              sort: sort, revision: shelf.revision, retry: retry)
    }

    var body: some View {
        let groups = Dictionary(grouping: creators, by: \.section)
        let letters = groups.keys.sorted { left, right in
            if left == "#" { return false }
            if right == "#" { return true }
            return left < right
        }
        return ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                CreatorKindChips(selection: $kind)
                    .padding(.horizontal).padding(.vertical, 5)
                if sort == .name, letters.count > 1, !busy {
                    ScrollView(.horizontal) {
                        HStack(spacing: 5) {
                            ForEach(letters, id: \.self) { letter in
                                Button {
                                    withAnimation { proxy.scrollTo("creator-section-\(letter)", anchor: .top) }
                                } label: {
                                    Text(letter).font(.footnote.weight(.semibold)).frame(minWidth: 30, minHeight: 36)
                                }.buttonStyle(.plain).foregroundStyle(Color.heAccent)
                                    .accessibilityLabel("跳到 \(letter)")
                            }
                        }.padding(.horizontal)
                    }.scrollIndicators(.hidden)
                }
                List {
                    if let message, !creators.isEmpty {
                        Section {
                            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        }
                    }
                    if sort == .name {
                        ForEach(letters, id: \.self) { letter in
                            Section {
                                ForEach(groups[letter] ?? [], content: row)
                            } header: {
                                Text(letter)
                            }.id("creator-section-\(letter)")
                        }
                    } else {
                        ForEach(creators, content: row)
                    }
                }
                .listStyle(.plain)
                .allowsHitTesting(!busy)
                .overlay {
                    if let message, creators.isEmpty { RetryView(message: message) { retry += 1 } }
                    else if busy {
                        ProgressView(sort == .recent ? "正在按最近入库排序…" : "正在加载创作者…")
                    } else if creators.isEmpty {
                        ContentUnavailableView("没有找到创作者", systemImage: "person.2",
                                               description: kind == .audio ? Text("当前创作者索引聚合漫画和 X 图片、视频。") : nil)
                    }
                }
                .refreshable { await load(query, refresh: true) }
            }
        }
        .accessibilityIdentifier("creators-view")
        .navigationTitle("创作者")
        .searchable(text: $search, prompt: "搜索创作者")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("排序", selection: $sort) {
                        ForEach(CreatorIndexSort.allCases, id: \.self) { option in
                            Text(option.label).tag(option)
                        }
                    }
                } label: {
                    Label("排序", systemImage: "arrow.up.arrow.down")
                }.accessibilityValue(sort.label)
            }
        }
        .task(id: query) { await load(query) }
    }

    private func row(_ creator: Creator) -> some View {
        NavigationLink {
            CreatorWorks(creator: creator)
        } label: {
            HStack(spacing: 14) {
                Cover(name: creator.coverPath, kind: nil).frame(width: 54, height: 54).clipShape(Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(creator.name).font(.headline)
                    if creator.isX, let screenName = creator.screenName {
                        Text("X · @\(screenName)").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("漫画作者").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(workCount(creator)).font(.caption).foregroundStyle(.secondary)
                    if creator.pendingCount > 0 {
                        Label("\(creator.pendingCount) 条待入库", systemImage: "tray")
                            .font(.caption.weight(.medium)).foregroundStyle(.orange)
                    }
                }
            }.padding(.vertical, 4)
        }.accessibilityIdentifier("creator-row-\(creator.key)")
    }

    private func workCount(_ creator: Creator) -> String {
        let count = "\(creator.mediaCount) 部作品"
        guard let known = creator.postsKnown, known > 0 else { return count }
        return count + " · \(known) 条推文"
    }

    @MainActor private func load(_ criteria: Query, refresh: Bool = false) async {
        guard !Task.isCancelled else { return }
        if !refresh || creators.isEmpty { busy = true }
        message = nil
        defer { if !Task.isCancelled, query == criteria { busy = false } }
        if refresh || dateRevision != criteria.revision {
            recentDates.removeAll()
            dateRevision = criteria.revision
        }
        do {
            if !refresh, !criteria.search.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
            // This server falls back to all creators for kind=audio, with all-kind counts.
            guard criteria.kind != .audio else {
                creators = []
                return
            }
            let params: [URLQueryItem] = [
                .init(name: "kind", value: criteria.kind?.rawValue ?? "all"),
                .init(name: "search", value: criteria.search),
                .init(name: "sort", value: criteria.sort.serverValue),
            ]
            let result = try await shelf.api.get([Creator].self, "mobile/creators", query: params)
            try Task.checkCancellation()
            guard query == criteria else { return }
            if criteria.sort == .recent {
                let missing = result.map { RecentKey(creator: $0.key, kind: criteria.kind) }.filter { recentDates[$0] == nil }
                let dates = try await recentWorks(missing)
                try Task.checkCancellation()
                guard query == criteria else { return }
                recentDates.merge(dates) { _, newest in newest }
                creators = result.enumerated().sorted { left, right in
                    let lhs = recentDates[RecentKey(creator: left.element.key, kind: criteria.kind)] ?? .distantPast
                    let rhs = recentDates[RecentKey(creator: right.element.key, kind: criteria.kind)] ?? .distantPast
                    return lhs == rhs ? left.offset < right.offset : lhs > rhs
                }.map(\.element)
            } else {
                creators = result
            }
        } catch {
            if !Task.isCancelled, query == criteria {
                message = error.localizedDescription
                creators = []
            }
        }
    }

    private func recentWorks(_ keys: [RecentKey]) async throws -> [RecentKey: Date] {
        let api = shelf.api
        // Limit concurrency so opting into this index sort does not flood the server.
        return try await withThrowingTaskGroup(of: (RecentKey, Date).self) { group in
            var remaining = keys.makeIterator()
            for _ in 0..<min(4, keys.count) {
                if let key = remaining.next() { group.addTask { try await newestWork(key, api: api) } }
            }
            var dates: [RecentKey: Date] = [:]
            while let (key, date) = try await group.next() {
                dates[key] = date
                if let next = remaining.next() { group.addTask { try await newestWork(next, api: api) } }
            }
            return dates
        }
    }

    private func newestWork(_ key: RecentKey, api: API) async throws -> (RecentKey, Date) {
        struct Reply: Decodable {
            struct Work: Decodable {
                let mediaType: String
                let createdAt: String?
            }
            let media: [Work]
        }
        do {
            let reply = try await api.get(Reply.self, "mobile/creators/detail", query: [.init(name: "key", value: key.creator)])
            let relevant = reply.media.filter { key.kind == nil || $0.mediaType == key.kind?.rawValue }
            return (key, relevant.compactMap { mediaTimestamp($0.createdAt) }.max() ?? .distantPast)
        } catch let error as ServerError where error.status == 404 {
            return (key, .distantPast)
        }
    }
}

private struct CreatorWork: Decodable, Identifiable {
    let media: Media
    let createdAt: Date?
    var id: Int { media.id }

    private enum CodingKeys: String, CodingKey { case createdAt }

    init(from decoder: Decoder) throws {
        media = try Media(from: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        createdAt = mediaTimestamp(try fields.decodeIfPresent(String.self, forKey: .createdAt))
    }
}

private struct CreatorWorksReply: Decodable {
    let creator: Creator
    let media: [CreatorWork]

    static func fetch(key: String, api: API) async throws -> Self {
        let data = try await api.data("mobile/creators/detail", query: [.init(name: "key", value: key)]).0
        // This endpoint serializes ORM rows without loading their tags. MediaDetail fetches the full record.
        guard var reply = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let media = reply["media"] as? [[String: Any]] else {
            return try api.decode(Self.self, data)
        }
        reply["media"] = media.map { item in
            var item = item
            if item["tags"] == nil || item["tags"] is NSNull { item["tags"] = [Any]() }
            if item["progress"] == nil || item["progress"] is NSNull { item["progress"] = 0 }
            if item["favorite"] == nil || item["favorite"] is NSNull { item["favorite"] = false }
            if item["view_status"] == nil || item["view_status"] is NSNull { item["view_status"] = "unviewed" }
            if item["rating"] == nil || item["rating"] is NSNull { item["rating"] = 0 }
            if item["file_size"] == nil || item["file_size"] is NSNull { item["file_size"] = 0 }
            return item
        }
        return try api.decode(Self.self, JSONSerialization.data(withJSONObject: reply))
    }
}

struct CreatorWorks: View {
    let key: String
    private let initialName: String
    private let fallbackArtist: String?
    @EnvironmentObject private var shelf: Shelf
    @State private var creator: Creator?
    @State private var works: [CreatorWork]?
    @State private var kind: MediaKind?
    @State private var sort = CreatorWorkSort.newest
    @State private var message: String?
    @State private var retry = 0

    fileprivate init(creator: Creator) {
        key = creator.key
        initialName = creator.name
        fallbackArtist = nil
        _creator = State(initialValue: creator)
    }

    init(key: String, name: String) {
        self.key = key
        initialName = name
        fallbackArtist = nil
    }

    init(artist: String, source: String?, sourceURL: URL?) {
        let host = sourceURL?.host?.lowercased()
        let isX = source?.lowercased() == "x"
            || ["x.com", "www.x.com", "twitter.com", "www.twitter.com"].contains(host ?? "")
        var handle = artist
        if isX, let sourceURL,
           let status = sourceURL.pathComponents.firstIndex(of: "status"), status > 1,
           sourceURL.pathComponents[status - 1] != "web" {
            handle = sourceURL.pathComponents[status - 1]
        }
        key = isX ? "x:" + handle.trimmingCharacters(in: CharacterSet(charactersIn: "@")) : "a:" + artist
        initialName = artist
        fallbackArtist = artist
    }

    var body: some View {
        let filtered = (works ?? []).filter { kind == nil || $0.media.kind == kind }.sorted(by: sort.ordered)
        let neighbors = filtered.map(\.media)
        return List {
            if let works {
                if let message {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                }
                Section {
                    CreatorKindChips(selection: $kind, counts: typeCounts(works))
                        .accessibilityIdentifier("creator-detail-filter")
                }
                creatorSummary
                if filtered.isEmpty {
                    ContentUnavailableView("该筛选条件下暂无作品", systemImage: "rectangle.stack")
                } else {
                    ForEach(filtered) { item in
                        NavigationLink { MediaDetail(id: item.id, neighbors: neighbors) } label: {
                            workRow(item.media)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(creator?.name ?? initialName).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("作品排序", selection: $sort) {
                        ForEach(CreatorWorkSort.allCases, id: \.self) { option in
                            Text(option.label).tag(option)
                        }
                    }
                } label: {
                    Label("作品排序", systemImage: "arrow.up.arrow.down")
                }.accessibilityValue(sort.label)
            }
        }
        .overlay {
            if let message, works == nil { RetryView(message: message) { retry += 1 } }
            else if works == nil { ProgressView() }
        }
        .task(id: [shelf.revision, retry]) { await load() }
        .refreshable { await load() }
    }

    @ViewBuilder private var creatorSummary: some View {
        if let creator {
            Section {
                LabeledContent("已入库作品", value: "\(creator.mediaCount)")
                if let url = creator.profileURL, creator.pendingCount == 0 {
                    Link(destination: url) { Label("查看 X 主页", systemImage: "arrow.up.right.square") }
                }
            }
            if creator.pendingCount > 0 {
                Section("未入库外部收藏") {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("\(creator.pendingCount) 条推文待入库", systemImage: "tray")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                        if let known = creator.postsKnown, known > 0 {
                            let imported = max(0, known - creator.pendingCount)
                            Text("共 \(known) 条已知推文 · 已入库 \(imported) 条")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }.accessibilityIdentifier("creator-unimported-section")
                    if let url = creator.profileURL {
                        Link(destination: url) { Label("查看 X 主页", systemImage: "arrow.up.right.square") }
                    }
                }
            }
        }
    }

    private func workRow(_ item: Media) -> some View {
        HStack(spacing: 14) {
            Cover(name: item.coverPath, kind: item.kind)
                .frame(width: 48, height: 60).clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                HStack(spacing: 6) {
                    Text(workSubtitle(item)).font(.caption).foregroundStyle(.secondary)
                    if item.rating > 0 {
                        Label("\(item.rating)", systemImage: "star.fill")
                            .font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                    }
                    if item.favorite {
                        Image(systemName: "heart.fill").font(.caption2).foregroundStyle(Color.heAccent)
                    }
                }
            }
        }
    }

    private func workSubtitle(_ item: Media) -> String {
        let base = item.kind?.label ?? item.mediaType
        if item.kind == .manga, let count = item.pageCount, count > 0 { return "\(base) · \(count) 页" }
        if let seconds = item.duration, seconds > 0 { return "\(base) · \(seconds.clockTime)" }
        return base
    }

    private func typeCounts(_ works: [CreatorWork]) -> [String: Int] {
        var counts = ["all": works.count]
        for work in works { counts[work.media.mediaType, default: 0] += 1 }
        return counts
    }

    @MainActor private func load() async {
        message = nil
        do {
            let result = try await CreatorWorksReply.fetch(key: key, api: shelf.api)
            try Task.checkCancellation()
            creator = result.creator
            works = result.media
        } catch let error as ServerError where error.status == 404 {
            guard !Task.isCancelled else { return }
            do {
                let local: [CreatorWork]
                if let fallbackArtist {
                    local = try await localWorks(artist: fallbackArtist)
                } else {
                    local = []
                }
                try Task.checkCancellation()
                creator = nil
                works = local
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }

    private func localWorks(artist: String) async throws -> [CreatorWork] {
        let pageSize = 100
        var all: [CreatorWork] = []
        var offset = 0
        while true {
            try Task.checkCancellation()
            let params: [URLQueryItem] = [
                .init(name: "search", value: artist),
                .init(name: "limit", value: String(pageSize)),
                .init(name: "offset", value: String(offset)),
            ]
            let page = try await shelf.api.get([CreatorWork].self, "mobile/media", query: params)
            all.append(contentsOf: page.filter { $0.media.artist == artist })
            if page.count < pageSize { return all }
            offset += pageSize
        }
    }
}
