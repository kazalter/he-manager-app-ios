import SwiftUI

private enum Catalog: String, CaseIterable {
    case wnacg = "WNACG", x = "X", asmr = "ASMR", pawchive = "Pawchive"
    var subtitle: String {
        switch self { case .wnacg: "漫画收藏"; case .x: "喜欢的帖子"; case .asmr: "声音作品"; case .pawchive: "作者与归档" }
    }
    var color: Color {
        switch self { case .wnacg: .indigo; case .x: .black; case .asmr: MediaKind.audio.ink; case .pawchive: MediaKind.image.ink }
    }
    @ViewBuilder var destination: some View {
        switch self {
        case .wnacg: ExternalFavoritesView(provider: .wnacg)
        case .x: XSourceView()
        case .asmr: ExternalFavoritesView(provider: .asmr)
        case .pawchive: PawchiveView()
        }
    }
}

struct DiscoverView: View {
    @EnvironmentObject private var shelf: Shelf
    @EnvironmentObject private var downloads: FavoriteDownloads
    @State private var selected: FavoriteProvider = .wnacg
    @AppStorage("discoverSyncedDisplayMode") private var syncedDisplayMode: CollectionDisplayMode = .list
    @State private var opened: ExternalWork?
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if shelf.api.identity?.account.isAdmin == true {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            ForEach(Catalog.allCases, id: \.self) { source in
                                NavigationLink {
                                    source.destination
                                } label: {
                                    VStack(alignment: .leading, spacing: 11) {
                                        HStack {
                                            Image("Source" + source.rawValue).resizable().scaledToFit().frame(width: 42, height: 32)
                                            Spacer()
                                            Image(systemName: "chevron.forward").font(.subheadline)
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
                            HStack(spacing: 8) {
                                Text("已同步收藏").font(.title3.bold())
                                Spacer()
                                DisplayModeMenu(mode: $syncedDisplayMode, accessibilityID: "discover-synced-display-mode")
                                Picker("收藏来源", selection: $selected) {
                                    Text("漫画").tag(FavoriteProvider.wnacg)
                                    Text("音频").tag(FavoriteProvider.asmr)
                                }.pickerStyle(.segmented).frame(maxWidth: 132)
                            }
                            SyncedFavorites(
                                provider: selected,
                                revision: downloads.libraryRevision,
                                displayMode: syncedDisplayMode
                            ) { opened = $0 }.id(selected)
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
    let displayMode: CollectionDisplayMode
    let open: (ExternalWork) -> Void
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var works: [ExternalWork] = []
    @State private var more = false
    @State private var busy = true
    @State private var problem: String?
    @State private var offset = 0
    @State private var lastRevision: Int?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if displayMode.isList {
                LazyVStack(spacing: 10) {
                    ForEach(works) { work in
                        Button { open(work) } label: {
                            HStack {
                                ExternalWorkRow(work: work)
                                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                            }.padding(9).background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 11))
                        }.buttonStyle(.plain)
                    }
                }
            } else {
                let colCount = displayMode.gridColumns(for: sizeClass)
                let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: colCount)
                LazyVGrid(columns: gridColumns, spacing: 14) {
                    ForEach(works) { work in
                        Button { open(work) } label: {
                            ExternalWorkGridCard(
                                work: work,
                                aspectRatio: provider == .wnacg ? 0.78 : 1.0
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if let problem { RetryView(message: problem) { Task { await load() } } }
            else if busy { ProgressView().frame(maxWidth: .infinity).padding() }
            else if works.isEmpty {
                ContentUnavailableView("暂无同步的收藏", systemImage: "tray", description: Text("打开 \(provider.title) 可以配置来源和同步收藏。"))
            } else if more { Button("载入更多") { Task { await load() } }.frame(maxWidth: .infinity) }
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
    var maxPixels: Int = 240
    @EnvironmentObject private var shelf: Shelf
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Color.heAccent.opacity(0.12)
            if let image {
                GeometryReader { proxy in
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                }
            } else {
                Image(systemName: "rectangle.stack").foregroundStyle(Color.heAccent)
            }
        }.task(id: "\(work.id)/\(work.coverUrl ?? "")/\(maxPixels)") {
            let key = "external-cover/\(work.id)/\(work.coverUrl ?? "")/\(maxPixels)" as NSString
            image = shelf.covers.object(forKey: key)
            guard image == nil, work.coverUrl != nil,
                  let bytes = try? await shelf.api.data("external/favorites/\(work.id)/cover").0,
                  let result = try? await decodedImage(bytes, maxPixels: maxPixels),
                  !Task.isCancelled else { return }
            shelf.covers.setObject(result, forKey: key, cost: Int(result.size.width * result.size.height) * 4)
            image = result
        }
    }
}

struct ExternalWorkGridCard: View {
    let work: ExternalWork
    var imported = false
    var aspectRatio: CGFloat = 0.78
    var selectionState: Bool? = nil

    private var statusLabel: String {
        if imported { return "已入库" }
        return work.libraryStatus
    }

    private var statusColor: Color {
        if work.status == "discarded" { return .orange }
        return (work.canDownload && !imported) ? .heAccent : .green
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ExternalCover(work: work, maxPixels: 560)
                .aspectRatio(aspectRatio, contentMode: .fit)
                .overlay(alignment: .topTrailing) {
                    if let selected = selectionState {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(selected ? Color.heAccent : Color.white)
                            .shadow(radius: 2)
                            .padding(7)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    Text(statusLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(statusColor.opacity(0.88), in: Capsule())
                        .padding(7)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .contentShape(RoundedRectangle(cornerRadius: 10))
            Text(work.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .foregroundStyle(.primary)
            if let category = work.categoryName, !category.isEmpty {
                Text(category)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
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
