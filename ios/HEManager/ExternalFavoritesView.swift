import SwiftUI

enum ExternalWorkFilter: String, CaseIterable, Identifiable {
    case all, pending, imported, discarded
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: "全部"
        case .pending: "待下载"
        case .imported: "已入库"
        case .discarded: "已丢弃"
        }
    }

    func matches(_ work: ExternalWork) -> Bool {
        switch self {
        case .all: true
        case .pending: work.canDownload
        case .imported: work.localMediaId != nil && work.status != "discarded"
        case .discarded: work.status == "discarded"
        }
    }
}

struct ExternalFavoritesView: View {
    private struct Query: Equatable {
        let source: Int?
        let search: String
        let reload: Int
    }

    let provider: FavoriteProvider
    @EnvironmentObject private var shelf: Shelf
    @EnvironmentObject private var downloads: FavoriteDownloads
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage("externalFavoritesDisplayMode") private var displayMode: CollectionDisplayMode = .list
    @State private var statusFilter: ExternalWorkFilter = .all
    @State private var sources: [ExternalSource] = []
    @State private var sourceID: Int?
    @State private var loaded = false
    @State private var sourceProblem: String?
    @State private var works: [ExternalWork] = []
    @State private var search = ""
    @State private var nextOffset = 0
    @State private var reload = 0
    @State private var hasMore = false
    @State private var gettingPage = false
    @State private var pageProblem: String?
    @State private var selecting = false
    @State private var selection: [Int: String] = [:]
    @State private var configuring = false
    @State private var addingSource = false
    @State private var jobID: String?
    @State private var opened: ExternalWork?
    @FocusState private var searching: Bool

    private var source: ExternalSource? { sources.first { $0.id == sourceID } }
    private var query: Query {
        Query(source: sourceID, search: search.trimmingCharacters(in: .whitespacesAndNewlines), reload: reload)
    }
    private var filteredWorks: [ExternalWork] {
        works.filter { statusFilter.matches($0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let sourceProblem {
                    RetryView(message: sourceProblem) { Task { await loadSources() } }
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                }
                if let source {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("收藏来源").font(.subheadline.weight(.medium))
                            Spacer()
                            Picker("收藏来源", selection: $sourceID) {
                                ForEach(sources) { item in Text(item.name).tag(Optional(item.id)) }
                            }
                            .labelsHidden()
                        }
                        Divider()
                        SourceSyncStatus(source: source, provider: provider)
                    }
                    .padding(14)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Text("收藏作品").font(.headline)
                            Spacer()
                            DisplayModeMenu(mode: $displayMode, accessibilityID: "external-display-mode")
                        }

                        HStack(spacing: 9) {
                            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                            TextField("搜索标题或分类", text: $search)
                                .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
                                .focused($searching).onSubmit { searching = false }
                                .accessibilityIdentifier("external-search")
                            if !search.isEmpty {
                                Button {
                                    search = ""
                                    searching = false
                                } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                }.buttonStyle(.borderless).accessibilityLabel("清除搜索")
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(ExternalWorkFilter.allCases) { option in
                                    let active = statusFilter == option
                                    Button {
                                        statusFilter = option
                                    } label: {
                                        Text(option.label)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(active ? Color.white : .primary)
                                            .padding(.horizontal, 13)
                                            .padding(.vertical, 7)
                                            .background(active ? Color.heAccent : Color(.secondarySystemGroupedBackground), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("external-filter-\(option.rawValue)")
                                }
                            }
                        }
                    }

                    if displayMode.isList {
                        if !filteredWorks.isEmpty {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(filteredWorks.enumerated()), id: \.element.id) { idx, item in
                                    externalItemRow(item)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                    if idx + 1 < filteredWorks.count {
                                        Divider().padding(.leading, 72)
                                    }
                                }
                            }
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                        }
                    } else {
                        let colCount = displayMode.gridColumns(for: sizeClass)
                        let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: colCount)
                        LazyVGrid(columns: gridColumns, spacing: 14) {
                            ForEach(filteredWorks) { item in
                                externalItemCard(item)
                            }
                        }
                    }

                    if let pageProblem {
                        RetryView(message: pageProblem) { reload += 1 }
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                    } else if gettingPage {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("读取收藏").font(.footnote).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                    } else if filteredWorks.isEmpty {
                        ContentUnavailableView(
                            search.isEmpty && statusFilter == .all ? "暂无收藏" : "没有符合条件的收藏",
                            systemImage: search.isEmpty && statusFilter == .all ? "tray" : "magnifyingglass"
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                    }

                    if hasMore && !gettingPage && pageProblem == nil {
                        Button("载入更多") {
                            let request = query
                            let offset = nextOffset
                            Task { await loadPage(request, offset: offset) }
                        }
                        .buttonStyle(.bordered)
                        .frame(maxWidth: .infinity)
                    }
                } else if loaded, sourceProblem == nil {
                    ContentUnavailableView {
                        Label("尚未配置 \(provider.title)", systemImage: "tray")
                    } actions: {
                        Button("配置来源") { addingSource = true }
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                } else if sourceProblem == nil {
                    ProgressView("读取来源")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(provider.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { sourceToolbar }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if selecting, let source {
                DownloadSelectionBar(provider: provider, sourceName: source.name, directory: source.downloadRootPath,
                                     titles: selection) { id in
                    selecting = false
                    selection.removeAll()
                    jobID = id
                }
            }
        }
        .navigationDestination(item: $jobID) { DownloadJobView(jobID: $0) }
        .navigationDestination(item: $opened) { ExternalWorkDestination(provider: provider, work: $0, source: source) }
        .sheet(isPresented: $configuring) {
            ExternalSourceSettings(provider: provider, source: source, onSave: useSource)
        }
        .sheet(isPresented: $addingSource) {
            ExternalSourceSettings(provider: provider, source: nil, onSave: useSource)
        }
        .onChange(of: sourceID) { _, _ in
            selecting = false
            selection.removeAll()
        }
        .onChange(of: statusFilter) { _, newValue in
            if newValue != .all && filteredWorks.isEmpty && hasMore && !gettingPage {
                let request = query
                let offset = nextOffset
                Task { await loadPage(request, offset: offset) }
            }
        }
        .onChange(of: downloads.libraryRevision) { _, _ in reload += 1 }
        .task { await loadSources() }
        .task(id: query) { await loadPage(query, offset: 0) }
        .refreshable {
            await loadSources()
            reload += 1
        }
    }

    @ViewBuilder
    private func externalItemRow(_ item: ExternalWork) -> some View {
        if selecting {
            Button {
                if selection[item.id] == nil { selection[item.id] = item.title }
                else { selection[item.id] = nil }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: selection[item.id] == nil ? "circle" : "checkmark.circle.fill")
                        .font(.title3).foregroundStyle(Color.heAccent).accessibilityHidden(true)
                    ExternalWorkRow(work: item)
                }
            }
            .buttonStyle(.plain)
            .disabled(!item.canDownload)
            .accessibilityAddTraits(selection[item.id] == nil ? [] : .isSelected)
            .accessibilityIdentifier("external-select-\(item.id)")
        } else {
            Button { opened = item } label: {
                HStack {
                    ExternalWorkRow(work: item)
                    Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                }
            }.buttonStyle(.plain)
            .accessibilityIdentifier("external-work-\(item.id)")
        }
    }

    @ViewBuilder
    private func externalItemCard(_ item: ExternalWork) -> some View {
        let aspect: CGFloat = provider == .wnacg ? 0.78 : 1.0
        if selecting {
            Button {
                if selection[item.id] == nil { selection[item.id] = item.title }
                else { selection[item.id] = nil }
            } label: {
                ExternalWorkGridCard(
                    work: item,
                    aspectRatio: aspect,
                    selectionState: selection[item.id] != nil
                )
            }
            .buttonStyle(.plain)
            .disabled(!item.canDownload)
            .accessibilityAddTraits(selection[item.id] == nil ? [] : .isSelected)
            .accessibilityIdentifier("external-select-\(item.id)")
        } else {
            Button { opened = item } label: {
                ExternalWorkGridCard(work: item, aspectRatio: aspect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("external-work-\(item.id)")
        }
    }

    @ToolbarContentBuilder private var sourceToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if source != nil {
                Button(selecting ? "完成" : "选择") {
                    selecting.toggle()
                    selection.removeAll()
                }.accessibilityIdentifier("select-external")
            }
            Menu {
                if source != nil {
                    Button("来源设置", systemImage: "gearshape") { configuring = true }
                }
                Button("添加来源", systemImage: "plus") { addingSource = true }
                NavigationLink { DownloadCenterView() } label: { Label("下载任务", systemImage: "arrow.down.circle") }
            } label: {
                Image(systemName: "ellipsis.circle").accessibilityLabel("来源操作")
            }
        }
    }

    private func useSource(_ updated: ExternalSource) {
        sources.removeAll { $0.id == updated.id }
        sources.insert(updated, at: 0)
        sourceID = updated.id
        reload += 1
    }

    private func loadSources() async {
        sourceProblem = nil
        do {
            let result = try await shelf.api.externalSources(provider)
            try Task.checkCancellation()
            sources = result
            if !result.contains(where: { $0.id == sourceID }) { sourceID = result.first?.id }
            loaded = true
        } catch {
            if !Task.isCancelled { sourceProblem = error.localizedDescription }
        }
    }

    private func loadPage(_ request: Query, offset: Int) async {
        guard let id = request.source else { return }
        if offset == 0 {
            works.removeAll()
            hasMore = false
        } else if gettingPage {
            return
        }
        gettingPage = true
        pageProblem = nil
        defer { if query == request { gettingPage = false } }
        do {
            if offset == 0, !request.search.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
            let result = try await shelf.api.externalFavorites(provider, source: id, search: request.search,
                                                              offset: offset, limit: 30)
            try Task.checkCancellation()
            guard query == request else { return }
            if offset == 0 { works = result.items }
            else {
                var existing = Set(works.map(\.id))
                works += result.items.filter { existing.insert($0.id).inserted }
            }
            for item in result.items where !item.canDownload { selection[item.id] = nil }
            nextOffset = offset + result.items.count
            hasMore = result.hasMore
        } catch {
            guard !Task.isCancelled, query == request else { return }
            pageProblem = error.localizedDescription
        }
    }
}

private struct SourceSyncStatus: View {
    let source: ExternalSource
    let provider: FavoriteProvider

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if source.status == "syncing" {
                Label("正在同步收藏", systemImage: "arrow.clockwise")
            } else if source.status == "error" {
                Label(source.lastError ?? "同步失败", systemImage: "exclamationmark.circle").foregroundStyle(.red)
            } else if let last = source.lastSyncedAt {
                Label("上次同步 \(syncTime(last))", systemImage: "clock")
            } else {
                Label("尚未同步收藏", systemImage: "clock")
            }
            if provider == .wnacg {
                if source.autoSyncLastStatus == "running" {
                    Label("自动同步运行中", systemImage: "arrow.clockwise")
                } else {
                    Text(source.autoSyncEnabled ? "每 \(source.autoSyncIntervalHours) 小时自动同步" : "自动同步已关闭")
                }
                if let last = source.autoSyncLastRunAt, source.autoSyncLastStatus == "failed" {
                    Label("上次自动同步失败 \(syncTime(last))", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                }
                if source.autoSyncEnabled, let next = source.autoSyncNextRunAt {
                    Text("下次同步 \(syncTime(next))")
                }
                if let message = source.autoSyncLastMessage, !message.isEmpty { Text(message) }
            }
        }.font(.footnote).foregroundStyle(.secondary)
    }
}

private func syncTime(_ value: String) -> String {
    let suffix = value.dropFirst(19)
    let timestamp = suffix.contains("+") || suffix.contains("-") || value.hasSuffix("Z") ? value : value + "Z"
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = parser.date(from: timestamp) { return date.formatted(date: .abbreviated, time: .shortened) }
    parser.formatOptions = [.withInternetDateTime]
    return parser.date(from: timestamp)?.formatted(date: .abbreviated, time: .shortened)
        ?? value.replacingOccurrences(of: "T", with: " ")
}

struct ExternalWorkRow: View {
    let work: ExternalWork
    var imported = false

    var body: some View {
        HStack(spacing: 12) {
            ExternalCover(work: work)
                .frame(width: 48, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(work.title).font(.headline).lineLimit(3)
                if let category = work.categoryName, !category.isEmpty {
                    Text(category).font(.caption).foregroundStyle(.secondary)
                }
                Label(imported ? "已入库" : work.libraryStatus, systemImage: statusIcon).font(.caption)
                    .foregroundStyle(work.canDownload && !imported ? Color.heAccent : Color.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var statusIcon: String {
        if work.status == "discarded" { return "archivebox" }
        return work.canDownload && !imported ? "arrow.down.circle" : "checkmark.circle"
    }
}

struct ExternalWorkDestination: View {
    let provider: FavoriteProvider
    let work: ExternalWork
    var source: ExternalSource?

    var body: some View {
        if let id = work.localMediaId, work.status != "discarded" { MediaDetail(id: id) }
        else { ExternalFavoriteDetail(provider: provider, work: work, source: source) }
    }
}

private struct ExternalFavoriteDetail: View {
    let provider: FavoriteProvider
    let work: ExternalWork
    var source: ExternalSource?
    @EnvironmentObject private var shelf: Shelf
    @EnvironmentObject private var downloads: FavoriteDownloads
    @State private var loadedSource: ExternalSource?
    @State private var problem: String?
    @State private var retry = 0
    @State private var jobID: String?

    private var mediaID: Int? {
        work.localMediaId ?? downloads.records.lazy.compactMap { record in
            record.job.results.first { $0.itemId == work.id && $0.localMediaId != nil }?.localMediaId
        }.first
    }

    var body: some View {
        List {
            ExternalWorkRow(work: work, imported: mediaID != nil && work.status != "discarded")
            if work.status != "discarded", let mediaID {
                NavigationLink("打开已入库作品") { MediaDetail(id: mediaID) }
            }
            if let link = URL(string: work.url), ["https", "http"].contains(link.scheme?.lowercased()) {
                Link(destination: link) { Label("查看原作品", systemImage: "arrow.up.right") }
            }
            if work.canDownload, mediaID == nil, source == nil, loadedSource == nil {
                if let problem { RetryView(message: problem) { retry += 1 } }
                else { ProgressView("读取下载设置") }
            }
        }
        .navigationTitle(provider.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if work.canDownload, mediaID == nil, let settings = source ?? loadedSource {
                DownloadSelectionBar(provider: provider, sourceName: settings.name, directory: settings.downloadRootPath,
                                     titles: [work.id: work.title]) { jobID = $0 }
            }
        }
        .navigationDestination(item: $jobID) { DownloadJobView(jobID: $0) }
        .task(id: retry) {
            guard work.canDownload, source == nil else { return }
            problem = nil
            do {
                try await downloads.load()
                let sources = try await shelf.api.externalSources(provider)
                try Task.checkCancellation()
                guard let match = sources.first(where: { $0.id == work.sourceId }) else {
                    throw ServerError("服务器已找不到该收藏来源。")
                }
                loadedSource = match
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}

private struct DownloadSelectionBar: View {
    let provider: FavoriteProvider
    let sourceName: String
    let directory: String?
    let titles: [Int: String]
    let onSubmitted: (String) -> Void
    @State private var showingSheet = false
    @State private var queuedID: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { summary; Spacer(); action }
            VStack(alignment: .leading, spacing: 8) { summary; action }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
        .sheet(isPresented: $showingSheet, onDismiss: {
            if let queuedID { onSubmitted(queuedID) }
            queuedID = nil
        }) {
            DownloadConfirmation(provider: provider, sourceName: sourceName, directory: directory ?? "", titles: titles) {
                queuedID = $0
            }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("已选 \(titles.count) 部作品").font(.subheadline.weight(.semibold))
            Label(directory.flatMap { $0.isEmpty ? nil : $0 } ?? "未设置服务器目录", systemImage: "folder")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }
    }

    private var action: some View {
        Button("服务器下载") { showingSheet = true }
            .buttonStyle(.borderedProminent).disabled(titles.isEmpty)
    }
}

private struct DownloadConfirmation: View {
    let provider: FavoriteProvider
    let sourceName: String
    let titles: [Int: String]
    let onQueued: (String) -> Void
    @EnvironmentObject private var downloads: FavoriteDownloads
    @Environment(\.dismiss) private var dismiss
    @State private var directory: String
    @State private var problem: String?
    @State private var busy = false

    init(provider: FavoriteProvider, sourceName: String, directory: String, titles: [Int: String],
         onQueued: @escaping (String) -> Void) {
        self.provider = provider
        self.sourceName = sourceName
        self.titles = titles
        self.onQueued = onQueued
        _directory = State(initialValue: directory)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(sourceName, value: "\(titles.count) 部作品")
                }
                Section {
                    TextField("服务器下载目录", text: $directory, prompt: Text("/media/downloads"))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("download-directory")
                } header: { Text("服务器下载目录") }
                if let problem { Text(problem).foregroundStyle(.red) }
                if downloads.unconfirmed != nil, !busy {
                    NavigationLink("查看下载任务") { DownloadCenterView() }
                }
                Button {
                    busy = true
                    problem = nil
                    let request = DownloadRequest(provider: provider, sourceName: sourceName,
                                                  directory: directory.trimmingCharacters(in: .whitespacesAndNewlines), titles: titles)
                    Task {
                        defer { busy = false }
                        do {
                            onQueued(try await downloads.submit(request))
                            dismiss()
                        } catch { problem = error.localizedDescription }
                    }
                } label: {
                    if busy { ProgressView("正在提交") }
                    else { Text("提交下载") }
                }
                .disabled(busy || downloads.unconfirmed != nil || directory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .navigationTitle("服务器下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) } }
        }.interactiveDismissDisabled(busy)
    }
}
