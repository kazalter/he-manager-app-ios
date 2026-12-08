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
            ScrollViewReader { proxy in
                discoverScrollView(proxy)
            }
            .background(HETheme.page).heMiniAudioInset().navigationTitle("发现")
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

    private func discoverScrollView(_ proxy: ScrollViewProxy) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HETheme.Space.section) {
                if shelf.api.identity?.account.isAdmin == true {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: HETheme.Space.row) {
                        ForEach(Catalog.allCases, id: \.self) { source in
                            NavigationLink {
                                source.destination
                            } label: {
                                catalogCard(source)
                            }
                            .buttonStyle(HETactileButtonStyle(scale: 0.96))
                            .accessibilityLabel(source.rawValue + "，" + source.subtitle)
                            .accessibilityIdentifier("external-catalog-" + source.rawValue)
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        HESectionHeader(title: "已同步收藏") {
                            DisplayModeMenu(mode: $syncedDisplayMode, accessibilityID: "discover-synced-display-mode")
                            Picker("收藏来源", selection: $selected) {
                                Text("漫画").tag(FavoriteProvider.wnacg)
                                Text("音频").tag(FavoriteProvider.asmr)
                            }.pickerStyle(.segmented).frame(maxWidth: 132)
                        }
                        SyncedFavorites(
                            provider: selected,
                            revision: downloads.libraryRevision,
                            displayMode: syncedDisplayMode,
                            onPageChanged: { proxy.scrollTo("synced-favorites-top", anchor: .top) }
                        ) { opened = $0 }.id(selected)
                    }
                }
                RandomShelf()
            }.padding()
        }
    }

    private func catalogCard(_ source: Catalog) -> some View {
        let shape = RoundedRectangle(cornerRadius: HETheme.Radius.card, style: .continuous)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image("Source" + source.rawValue)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 42, height: 32)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 26, height: 26)
                    .background(.white.opacity(0.14), in: Circle())
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(source.rawValue)
                    .font(.custom("Geist-Bold", size: 21, relativeTo: .title3))
                Text(source.subtitle)
                    .font(.caption.weight(.medium))
                    .opacity(0.86)
            }
        }
        .foregroundStyle(.white)
        .padding(HETheme.Inset.card)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                Rectangle().fill(source.color.gradient)
                RadialGradient(
                    colors: [.white.opacity(0.18), .clear],
                    center: .topTrailing,
                    startRadius: 4,
                    endRadius: 120
                )
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.16), lineWidth: 0.6))
    }
}

private struct SyncedFavorites: View {
    let provider: FavoriteProvider
    let revision: Int
    let displayMode: CollectionDisplayMode
    let onPageChanged: () -> Void
    let open: (ExternalWork) -> Void
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var works: [ExternalWork] = []
    @State private var more = false
    @State private var busy = true
    @State private var problem: String?
    @State private var currentPage = 1
    @State private var requestedPage = 1
    @State private var total: Int?
    @State private var lastRevision: Int?
    @State private var pageRequest = UUID()
    private static let pageSize = 30
    private var pageCount: Int {
        total.map { PaginationBar.pageCount(for: $0, pageSize: Self.pageSize) } ?? (currentPage + (more ? 1 : 0))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Color.clear.frame(height: 0).id("synced-favorites-top")
            if displayMode.isList {
                LazyVStack(spacing: 10) {
                    ForEach(works) { work in
                        Button { open(work) } label: {
                            HStack {
                                ExternalWorkRow(work: work)
                                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                            }.heCard(padding: 9, radius: HETheme.Radius.field)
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
            if let problem { RetryView(message: problem) { Task { await load(page: requestedPage) } } }
            else if busy { ProgressView().frame(maxWidth: .infinity).padding() }
            else if works.isEmpty {
                ContentUnavailableView("暂无同步的收藏", systemImage: "tray", description: Text("打开 \(provider.title) 可以配置来源和同步收藏。"))
            }
            if pageCount > 1 {
                PaginationBar(currentPage: currentPage, totalPages: pageCount,
                              totalIsKnown: total != nil || !more, busy: busy) { page in
                    Task { await load(page: page) }
                }
            }
        }
        .task(id: revision) {
            guard lastRevision != revision else { return }
            await load(page: currentPage)
            if !Task.isCancelled, problem == nil { lastRevision = revision }
        }
        .onChange(of: currentPage) { _, _ in onPageChanged() }
    }

    private func load(page: Int) async {
        let token = UUID()
        pageRequest = token
        requestedPage = page
        busy = true
        problem = nil
        defer { if pageRequest == token { busy = false } }
        do {
            let result = try await shelf.api.externalFavorites(provider, offset: (page - 1) * Self.pageSize, limit: Self.pageSize)
            guard pageRequest == token, !Task.isCancelled else { return }
            if let count = result.total, page > PaginationBar.pageCount(for: count, pageSize: Self.pageSize) {
                await load(page: PaginationBar.pageCount(for: count, pageSize: Self.pageSize))
                return
            }
            works = result.items
            total = result.total
            currentPage = page
            more = result.hasMore
        } catch {
            if pageRequest == token, !Task.isCancelled { problem = error.localizedDescription }
        }
    }
}

struct ExternalCover: View {
    let work: ExternalWork
    var maxPixels: Int = 240
    @Environment(\.shelfStore) private var shelf
    @State private var image: UIImage?

    private var cacheKey: NSString {
        "external-cover/\(work.id)/\(work.coverUrl ?? "")/\(maxPixels)" as NSString
    }

    private var resolvedImage: UIImage? {
        image ?? shelf?.covers.object(forKey: cacheKey)
    }

    var body: some View {
        Color.clear
            .overlay {
                if let resolvedImage {
                    Image(uiImage: resolvedImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.heAccent.opacity(0.12)
                        .overlay {
                            Image(systemName: "rectangle.stack")
                                .foregroundStyle(Color.heAccent.opacity(0.75))
                        }
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: "\(work.id)/\(work.coverUrl ?? "")/\(maxPixels)") {
                guard let shelf else { return }
                let key = cacheKey
                if let cached = shelf.covers.object(forKey: key) {
                    image = cached
                    return
                }
                guard work.coverUrl != nil,
                      let bytes = try? await shelf.api.thumbnailData("external/favorites/\(work.id)/cover"),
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
                .clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.control, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: HETheme.Radius.control, style: .continuous))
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
            HESectionHeader(title: "随机漫游") {
                Button {
                    HEHaptics.light()
                    seed = Int.random(in: 1...999_999)
                } label: {
                    Label("换一批", systemImage: "shuffle")
                        .font(.subheadline.weight(.medium))
                        .symbolEffect(.bounce, value: seed)
                }
            }
            if let message { RetryView(message: message) { seed += 1 } }
            else if busy { ProgressView().frame(maxWidth: .infinity) }
            else if works.isEmpty { ContentUnavailableView("媒体库暂无作品", systemImage: "photo.stack") }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 142), spacing: 12)], alignment: .leading, spacing: 16) {
                ForEach(works) { item in
                    NavigationLink { MediaDetail(id: item.id, neighbors: works) } label: {
                        GalleryTile(item: item, list: false, resolution: .grid).equatable()
                    }
                    .buttonStyle(HETactileButtonStyle(scale: 0.97))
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
