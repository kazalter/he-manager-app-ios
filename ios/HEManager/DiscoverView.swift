import SwiftUI

private enum Catalog: String, CaseIterable {
    case wnacg = "WNACG", x = "X", asmr = "ASMR", pawchive = "Pawchive"
    var provider: FavoriteProvider? { FavoriteProvider(rawValue: rawValue.lowercased()) }
    var route: String { "/external?source=" + rawValue.lowercased() }
    var subtitle: String {
        switch self { case .wnacg: "漫画收藏"; case .x: "喜欢的帖子"; case .asmr: "声音作品"; case .pawchive: "作者与归档" }
    }
    var color: Color {
        switch self { case .wnacg: .indigo; case .x: .black; case .asmr: MediaKind.audio.ink; case .pawchive: MediaKind.image.ink }
    }
}

struct DiscoverView: View {
    @EnvironmentObject private var shelf: Shelf
    @EnvironmentObject private var downloads: FavoriteDownloads
    @State private var selected: FavoriteProvider = .wnacg
    @State private var opened: ExternalWork?
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if shelf.api.identity?.account.isAdmin == true {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            ForEach(Catalog.allCases, id: \.self) { source in
                                NavigationLink {
                                    if let provider = source.provider { ExternalFavoritesView(provider: provider) }
                                    else { WebTool(title: source.rawValue, route: source.route) }
                                } label: {
                                    VStack(alignment: .leading, spacing: 11) {
                                        HStack {
                                            Image("Source" + source.rawValue).resizable().scaledToFit().frame(width: 42, height: 32)
                                            Spacer()
                                            Image(systemName: source.provider == nil ? "arrow.up.right" : "chevron.forward").font(.subheadline)
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(source.rawValue).font(.custom("Geist-Bold", size: 21, relativeTo: .title3))
                                            Text(source.subtitle).font(.caption).opacity(0.86)
                                        }
                                    }.foregroundStyle(.white).padding(14).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(source.color.gradient, in: RoundedRectangle(cornerRadius: 14))
                                }.buttonStyle(.plain).accessibilityLabel(source.rawValue + "，" + source.subtitle)
                                    .accessibilityIdentifier("external-catalog-" + source.rawValue)
                            }
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("已同步收藏").font(.title3.bold())
                                Spacer()
                                Picker("收藏来源", selection: $selected) {
                                    Text("漫画").tag(FavoriteProvider.wnacg)
                                    Text("音频").tag(FavoriteProvider.asmr)
                                }.pickerStyle(.segmented).frame(maxWidth: 145)
                            }
                            SyncedFavorites(provider: selected, revision: downloads.libraryRevision) { opened = $0 }.id(selected)
                        }
                    }
                    RandomShelf()
                }.padding()
            }.background(Color(.systemGroupedBackground)).navigationTitle("发现")
            .navigationDestination(item: $opened) { ExternalWorkDestination(provider: selected, work: $0) }
            .toolbar {
                if shelf.api.identity?.account.isAdmin == true {
                    NavigationLink { DownloadCenterView() } label: {
                        Image(systemName: "arrow.down.circle").accessibilityLabel("下载任务")
                    }
                }
            }
        }
    }
}

private struct SyncedFavorites: View {
    let provider: FavoriteProvider
    let revision: Int
    let open: (ExternalWork) -> Void
    @EnvironmentObject private var shelf: Shelf
    @State private var works: [ExternalWork] = []
    @State private var more = false
    @State private var busy = true
    @State private var problem: String?
    @State private var offset = 0
    @State private var lastRevision: Int?
    var body: some View {
        LazyVStack(spacing: 10) {
            ForEach(works) { work in
                Button { open(work) } label: {
                    HStack {
                        ExternalWorkRow(work: work)
                        Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                    }.padding(9).background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 11))
                }.buttonStyle(.plain)
            }
            if let problem { RetryView(message: problem) { Task { await load() } } }
            else if busy { ProgressView().padding() }
            else if works.isEmpty {
                ContentUnavailableView("暂无同步的收藏", systemImage: "tray", description: Text("打开 \(provider.title) 可以配置来源和同步收藏。"))
            } else if more { Button("载入更多") { Task { await load() } } }
        }.task(id: revision) {
            guard lastRevision != revision else { return }
            works.removeAll()
            offset = 0
            more = false
            await load()
            if !Task.isCancelled, problem == nil { lastRevision = revision }
        }
    }
    private func load() async {
        busy = true; problem = nil
        defer { busy = false }
        do {
            let result = try await shelf.api.externalFavorites(provider, offset: offset, limit: 30)
            try Task.checkCancellation()
            var ids = Set(works.map(\.id))
            works += result.items.filter { ids.insert($0.id).inserted }
            offset += result.items.count
            more = result.hasMore
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }
}

struct ExternalCover: View {
    let work: ExternalWork
    @EnvironmentObject private var shelf: Shelf
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Color.heAccent.opacity(0.12)
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Image(systemName: "rectangle.stack").foregroundStyle(Color.heAccent) }
        }.task(id: "\(work.id)/\(work.coverUrl ?? "")") {
            let key = "external-cover/\(work.id)/\(work.coverUrl ?? "")" as NSString
            image = shelf.covers.object(forKey: key)
            guard image == nil, work.coverUrl != nil,
                  let bytes = try? await shelf.api.data("external/favorites/\(work.id)/cover").0,
                  let result = try? await decodedImage(bytes, maxPixels: 240),
                  !Task.isCancelled else { return }
            shelf.covers.setObject(result, forKey: key, cost: Int(result.size.width * result.size.height) * 4)
            image = result
        }
    }
}

private struct RandomShelf: View {
    @EnvironmentObject private var shelf: Shelf
    @State private var works: [Media] = []
    @State private var seed = Int.random(in: 1...999_999)
    @State private var busy = false
    @State private var message: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("随机漫游").font(.title3.bold())
                Spacer()
                Button { seed = Int.random(in: 1...999_999) } label: { Label("换一批", systemImage: "shuffle") }.font(.subheadline)
            }
            if let message { RetryView(message: message) { seed += 1 } }
            else if busy { ProgressView().frame(maxWidth: .infinity) }
            else if works.isEmpty { ContentUnavailableView("媒体库暂无作品", systemImage: "photo.stack") }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 142), spacing: 12)], alignment: .leading, spacing: 16) {
                ForEach(works) { item in
                    NavigationLink { MediaDetail(id: item.id, neighbors: works) } label: {
                        GalleryTile(item: item, list: false)
                    }.buttonStyle(.plain)
                }
            }
        }.task(id: seed) {
            busy = true; message = nil
            do {
                let result = try await shelf.api.get([Media].self, "mobile/media", query: [.init(name: "sort", value: "random"), .init(name: "seed", value: String(seed)), .init(name: "limit", value: "12")])
                try Task.checkCancellation(); works = result
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
            if !Task.isCancelled { busy = false }
        }
    }
}
