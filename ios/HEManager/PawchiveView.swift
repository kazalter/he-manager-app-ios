import SwiftUI

@MainActor
final class PawchiveStore: ObservableObject {
    enum ServiceState: Equatable {
        case loading
        case enabled
        case disabled(String)
        case failed(String)
    }

    @Published private(set) var serviceState: ServiceState = .loading
    @Published private(set) var capabilities: PawchiveCapabilities?

    @Published private(set) var accountConnected = false
    @Published private(set) var accountLoading = false
    @Published var accountError: String?

    @Published private(set) var localFavorites: [PawchiveCreator] = []
    @Published private(set) var localFavoritesLoading = false
    @Published var localFavoritesError: String?

    @Published private(set) var accountFavorites: [PawchiveCreator] = []
    @Published private(set) var accountFavoritesLoading = false
    @Published var accountFavoritesError: String?

    @Published private(set) var busyLocalFavoriteIDs: Set<String> = []
    @Published private(set) var busyAccountFavoriteIDs: Set<String> = []
    @Published var notice: String?

    func bootstrap(api: API) async {
        serviceState = .loading
        do {
            let caps = try await api.pawchiveCapabilities()
            try Task.checkCancellation()
            capabilities = caps
            serviceState = .enabled
            async let localLoad: Void = refreshLocalFavorites(api: api)
            async let accountLoad: Void = refreshAccountStatus(api: api)
            _ = await (localLoad, accountLoad)
        } catch let error as PawchiveAPIError where error.isDisabled {
            if !Task.isCancelled {
                capabilities = nil
                serviceState = .disabled(error.message)
            }
        } catch {
            if !Task.isCancelled {
                serviceState = .failed(error.localizedDescription)
            }
        }
    }

    func refreshLocalFavorites(api: API) async {
        localFavoritesLoading = true
        localFavoritesError = nil
        defer { localFavoritesLoading = false }
        do {
            let items = try await api.pawchiveLocalFavorites()
            try Task.checkCancellation()
            localFavorites = items
        } catch {
            if !Task.isCancelled {
                localFavoritesError = error.localizedDescription
            }
        }
    }

    func refreshAccountStatus(api: API) async {
        accountLoading = true
        accountError = nil
        defer { accountLoading = false }
        do {
            let status = try await api.pawchiveAccountStatus()
            try Task.checkCancellation()
            accountConnected = status.connected
            if status.connected {
                await refreshAccountFavorites(api: api)
            } else {
                accountFavorites = []
                accountFavoritesError = nil
            }
        } catch {
            if !Task.isCancelled {
                accountConnected = false
                accountFavorites = []
                accountError = error.localizedDescription
            }
        }
    }

    func refreshAccountFavorites(api: API) async {
        accountFavoritesLoading = true
        accountFavoritesError = nil
        defer { accountFavoritesLoading = false }
        do {
            let items = try await api.pawchiveAccountFavorites()
            try Task.checkCancellation()
            accountFavorites = items
            accountConnected = true
        } catch let error as PawchiveAPIError where error.isAccountAuthRequired {
            if !Task.isCancelled {
                accountConnected = false
                accountFavorites = []
                accountFavoritesError = error.message
            }
        } catch {
            if !Task.isCancelled {
                accountFavoritesError = error.localizedDescription
            }
        }
    }

    func isLocalFavorite(_ creator: PawchiveCreator) -> Bool {
        localFavorites.contains { $0.id == creator.id }
    }

    func isAccountFavorite(_ creator: PawchiveCreator) -> Bool {
        accountFavorites.contains { $0.id == creator.id }
    }

    func toggleLocalFavorite(_ creator: PawchiveCreator, api: API) async {
        guard busyLocalFavoriteIDs.insert(creator.id).inserted else { return }
        defer { busyLocalFavoriteIDs.remove(creator.id) }
        localFavoritesError = nil
        notice = nil
        do {
            if isLocalFavorite(creator) {
                try await api.pawchiveRemoveLocalFavorite(service: creator.service, creatorId: creator.creatorId)
                localFavorites.removeAll { $0.id == creator.id }
                notice = "已取消本地收藏 \(creator.displayName)"
            } else {
                let saved = try await api.pawchiveSaveLocalFavorite(creator)
                localFavorites.removeAll { $0.id == saved.id }
                localFavorites.insert(saved, at: 0)
                notice = "已加入本地收藏 \(saved.displayName)"
            }
        } catch {
            localFavoritesError = error.localizedDescription
        }
    }

    /// Returns false when the user must connect a Pawchive account before modifying account favorites.
    func toggleAccountFavorite(_ creator: PawchiveCreator, api: API) async -> Bool {
        guard accountConnected else { return false }
        guard busyAccountFavoriteIDs.insert(creator.id).inserted else { return true }
        defer { busyAccountFavoriteIDs.remove(creator.id) }
        accountFavoritesError = nil
        notice = nil
        do {
            let exists = isAccountFavorite(creator)
            try await api.pawchiveSetAccountFavorite(service: creator.service, creatorId: creator.creatorId, favorite: !exists)
            if exists {
                accountFavorites.removeAll { $0.id == creator.id }
                notice = "已取消账号收藏 \(creator.displayName)"
            } else {
                accountFavorites.insert(creator, at: 0)
                notice = "已加入账号收藏 \(creator.displayName)"
            }
            return true
        } catch let error as PawchiveAPIError where error.isAccountAuthRequired {
            accountConnected = false
            accountFavorites = []
            accountFavoritesError = error.message
            return false
        } catch {
            accountFavoritesError = error.localizedDescription
            return true
        }
    }

    func loginAccount(username: String, password: String, api: API) async throws {
        let reply = try await api.pawchiveAccountLogin(username: username, password: password)
        accountConnected = reply.connected
        accountFavorites = reply.items ?? []
        accountError = nil
        accountFavoritesError = nil
        notice = "已连接 Pawchive 账号。"
    }

    func logoutAccount(api: API) async throws {
        try await api.pawchiveAccountLogout()
        accountConnected = false
        accountFavorites = []
        accountError = nil
        accountFavoritesError = nil
        notice = "已退出 Pawchive 账号。"
    }
}

private enum PawchiveTab: String, CaseIterable, Identifiable {
    case search, local, account

    var id: String { rawValue }
    var title: String {
        switch self {
        case .search: "搜索作者"
        case .local: "本地收藏"
        case .account: "账号收藏"
        }
    }
    var accessibilityID: String { "pawchive-tab-\(rawValue)" }
}

struct PawchiveView: View {
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.horizontalSizeClass) private var sizeClass
    @StateObject private var store = PawchiveStore()
    @AppStorage("pawchiveCreatorsDisplayMode") private var creatorsDisplayMode: CollectionDisplayMode = .list
    @State private var selectedTab: PawchiveTab = .search
    @State private var reloadTick = 0
    @State private var showingAccountSheet = false
    @State private var directCreator: PawchiveCreator?

    // Creator directory / search state
    @State private var searchDraft = ""
    @State private var committedQuery = ""
    @State private var selectedService = ""
    @State private var selectedSort: PawchiveCreatorSort = .popular
    @State private var directoryItems: [PawchiveCreator] = []
    @State private var directoryServices: [String] = []
    @State private var directoryPage = 1
    @State private var directoryRequestedPage = 1
    @State private var directoryPageSize = 1
    @State private var directoryTotal = 0
    @State private var directoryStale = false
    @State private var directoryPopularityAvailable = true
    @State private var directoryLoading = false
    @State private var directoryError: String?
    @State private var directoryLoadedOnce = false
    @State private var directoryGeneration = UUID()

    // Local & account favorite filter
    @State private var favoriteServiceFilter = ""
    @FocusState private var searchFocused: Bool

    private var availableServices: [String] {
        var set = Set(["patreon", "fanbox", "discord"])
        set.formUnion(directoryServices)
        set.formUnion(store.localFavorites.map(\.service))
        set.formUnion(store.accountFavorites.map(\.service))
        return set.sorted()
    }

    private var filteredLocalFavorites: [PawchiveCreator] {
        store.localFavorites.filter { favoriteServiceFilter.isEmpty || $0.service == favoriteServiceFilter }
    }

    private var filteredAccountFavorites: [PawchiveCreator] {
        store.accountFavorites.filter { favoriteServiceFilter.isEmpty || $0.service == favoriteServiceFilter }
    }

    var body: some View {
        VStack(spacing: 0) {
            switch store.serviceState {
            case .loading:
                ProgressView("检查 Pawchive 服务")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(HETheme.page)
            case .disabled(let message):
                ContentUnavailableView {
                    Label("Pawchive 服务未启用", systemImage: "pawprint")
                        .accessibilityIdentifier("pawchive-disabled")
                } description: {
                    Text(message)
                } actions: {
                    Button("重试") { reloadTick += 1 }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(HETheme.page)
            case .failed(let message):
                RetryView(message: message) { reloadTick += 1 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(HETheme.page)
            case .enabled:
                enabledContent
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pawchive-view")
        .navigationTitle("Pawchive")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if store.serviceState == .enabled {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showingAccountSheet = true
                    } label: {
                        Image(systemName: store.accountConnected ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                            .accessibilityLabel(store.accountConnected ? "Pawchive 账号已连接" : "连接 Pawchive 账号")
                    }
                    NavigationLink {
                        PawchiveDownloadsView()
                    } label: {
                        Image(systemName: "arrow.down.circle")
                            .accessibilityLabel("Pawchive 下载任务")
                    }
                }
            }
        }
        .navigationDestination(item: $directCreator) { creator in
            PawchiveCreatorView(creator: creator, store: store)
        }
        .sheet(isPresented: $showingAccountSheet) {
            PawchiveAccountSheet(store: store)
        }
        .task(id: reloadTick) {
            await store.bootstrap(api: shelf.api)
            if store.serviceState == .enabled, !directoryLoadedOnce {
                await loadDirectory(page: 1)
            }
        }
    }

    private var enabledContent: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    tabSelector

                    if let notice = store.notice {
                        HStack {
                            Text(notice)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                store.notice = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("关闭提示")
                        }
                        .padding(12)
                        .heSurface(radius: HETheme.Radius.field)
                    }

                    switch selectedTab {
                    case .search:
                        searchSection
                    case .local:
                        localFavoritesSection
                    case .account:
                        accountFavoritesSection
                    }
                }
                .padding()
            }
            .background(HETheme.page)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: directoryPage) { _, _ in
                guard selectedTab == .search else { return }
                scrollProxy.scrollTo("pawchive-directory-top", anchor: .top)
            }
            .refreshable {
                await refreshCurrentTab()
            }
        }
    }

    private var tabSelector: some View {
        HStack(spacing: 6) {
            ForEach(PawchiveTab.allCases) { tab in
                HEChip(title: tabLabel(tab),
                       isActive: selectedTab == tab,
                       expands: true,
                       identifier: tab.accessibilityID) {
                    selectedTab = tab
                    if tab == .search && !directoryLoadedOnce && !directoryLoading {
                        Task { await loadDirectory(page: 1) }
                    }
                }
            }
        }
    }

    private func tabLabel(_ tab: PawchiveTab) -> String {
        switch tab {
        case .search: "搜索作者"
        case .local: store.localFavorites.isEmpty ? "本地收藏" : "本地收藏 \(store.localFavorites.count)"
        case .account: store.accountConnected && !store.accountFavorites.isEmpty
            ? "账号收藏 \(store.accountFavorites.count)" : "账号收藏"
        }
    }

    @ViewBuilder
    private var searchSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    HESearchField(prompt: "作者名、ID 或粘贴主页链接",
                                  text: $searchDraft,
                                  identifier: "pawchive-search",
                                  focus: $searchFocused,
                                  onSubmit: submitCreatorSearch,
                                  onClear: {
                                      committedQuery = ""
                                      if selectedSort == .relevance { selectedSort = .popular }
                                      Task { await loadDirectory(page: 1) }
                                  })
                    Button("搜索") { submitCreatorSearch() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }

                Divider()

                HStack {
                    Picker("平台", selection: $selectedService) {
                        Text("全部平台").tag("")
                        ForEach(availableServices, id: \.self) { service in
                            Text(PawchiveFormatting.serviceTitle(service)).tag(service)
                        }
                    }
                    .onChange(of: selectedService) { _, _ in
                        Task { await loadDirectory(page: 1) }
                    }

                    Spacer(minLength: 8)

                    Picker("排序", selection: $selectedSort) {
                        Text(PawchiveCreatorSort.popular.label).tag(PawchiveCreatorSort.popular)
                        Text(PawchiveCreatorSort.updated.label).tag(PawchiveCreatorSort.updated)
                        if !committedQuery.isEmpty {
                            Text(PawchiveCreatorSort.relevance.label).tag(PawchiveCreatorSort.relevance)
                        }
                    }
                    .onChange(of: selectedSort) { _, _ in
                        Task { await loadDirectory(page: 1) }
                    }
                }
                .labelsHidden()
            }
            .padding(12)
            .heSurface(radius: HETheme.Radius.field)

            Text("可直接输入作者名、ID，或粘贴 pawchive.pw 作者链接 / service/id 直达作品页。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }

        if directoryStale {
            Label("来源更新暂有延迟，当前显示上次成功同步的作者目录。", systemImage: "clock.badge.exclamationmark")
                .font(.footnote)
                .foregroundStyle(.orange)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .heSurface(radius: HETheme.Radius.field)
        }
        if !directoryPopularityAvailable && !directoryItems.isEmpty {
            Text("来源暂未提供收藏人数，当前按最近更新排序。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }

        VStack(alignment: .leading, spacing: 10) {
            Color.clear.frame(height: 0).id("pawchive-directory-top")
            HESectionHeader(title: directorySectionTitle) {
                DisplayModeMenu(mode: $creatorsDisplayMode, accessibilityID: "pawchive-creators-display-mode")
            }

            if let directoryError, directoryItems.isEmpty {
                RetryView(message: directoryError) { Task { await loadDirectory(page: directoryRequestedPage) } }
                    .padding()
                    .frame(maxWidth: .infinity)
                    .heSurface(radius: HETheme.Radius.field)
            } else if directoryLoading && directoryItems.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取作者目录…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .heSurface(radius: HETheme.Radius.field)
            } else if directoryItems.isEmpty {
                ContentUnavailableView(
                    "没有找到匹配作者",
                    systemImage: "magnifyingglass",
                    description: Text("试试其他关键词、作者 ID，或直接粘贴作者主页链接。")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else {
                creatorCollection(directoryItems, favoriteMode: .local)

                if let directoryError {
                    RetryView(message: directoryError) { Task { await loadDirectory(page: directoryRequestedPage) } }
                        .frame(maxWidth: .infinity)
                } else if directoryLoading {
                    ProgressView("正在读取作者目录…")
                        .frame(maxWidth: .infinity)
                }
            }

            let pageCount = PaginationBar.pageCount(for: directoryTotal, pageSize: directoryPageSize)
            if pageCount > 1 {
                PaginationBar(currentPage: directoryPage, totalPages: pageCount, busy: directoryLoading) { page in
                    Task { await loadDirectory(page: page) }
                }
            }
        }
    }

    private var directorySectionTitle: String {
        if !committedQuery.isEmpty {
            return "“\(committedQuery)”结果（\(directoryTotal) 位）"
        }
        let base = selectedSort == .updated ? "最近更新作者" : "热门作者"
        return directoryTotal > 0 ? "\(base)（\(directoryTotal) 位）" : base
    }

    @ViewBuilder
    private var localFavoritesSection: some View {
        if !store.localFavorites.isEmpty {
            HStack {
                Text("筛选平台").font(.subheadline)
                Spacer()
                Picker("筛选平台", selection: $favoriteServiceFilter) {
                    Text("全部平台").tag("")
                    ForEach(availableServices, id: \.self) { service in
                        Text(PawchiveFormatting.serviceTitle(service)).tag(service)
                    }
                }
                .labelsHidden()
            }
            .padding(12)
            .heSurface(radius: HETheme.Radius.field)
        }

        VStack(alignment: .leading, spacing: 10) {
            HESectionHeader(title: "HE Manager 本地收藏") {
                DisplayModeMenu(mode: $creatorsDisplayMode, accessibilityID: "pawchive-creators-display-mode")
            }

            if let error = store.localFavoritesError {
                RetryView(message: error) { Task { await store.refreshLocalFavorites(api: shelf.api) } }
                    .padding()
                    .frame(maxWidth: .infinity)
                    .heSurface(radius: HETheme.Radius.field)
            } else if store.localFavoritesLoading && store.localFavorites.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("读取本地收藏…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .heSurface(radius: HETheme.Radius.field)
            } else if filteredLocalFavorites.isEmpty {
                ContentUnavailableView {
                    Label("暂无本地收藏作者", systemImage: "heart")
                } description: {
                    Text("本地收藏保存在 HE Manager 服务器中，无需登录 Pawchive 账号。")
                } actions: {
                    Button("去搜索作者") { selectedTab = .search }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else {
                creatorCollection(filteredLocalFavorites, favoriteMode: .local)
            }

            Text("与 Pawchive 账号收藏独立保存，适合无需登录上游账号时记录常看作者。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    @ViewBuilder
    private var accountFavoritesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HESectionHeader(title: "Pawchive 账号收藏") {
                if store.accountConnected {
                    DisplayModeMenu(mode: $creatorsDisplayMode, accessibilityID: "pawchive-creators-display-mode")
                    Button {
                        Task { await store.refreshAccountFavorites(api: shelf.api) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline)
                            .frame(width: 30, height: 30)
                            .accessibilityLabel("刷新账号收藏")
                    }
                    .disabled(store.accountFavoritesLoading)
                }
            }

            if store.accountLoading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("检查 Pawchive 账号状态…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .heSurface(radius: HETheme.Radius.field)
            } else if !store.accountConnected {
                ContentUnavailableView {
                    Label("账号未连接", systemImage: "person.crop.circle.badge.xmark")
                } description: {
                    Text(store.accountError ?? store.accountFavoritesError ?? "连接 Pawchive 账号后可同步并管理账号收藏作者；本地收藏与作者搜索无需登录。")
                } actions: {
                    Button("连接 Pawchive 账号") { showingAccountSheet = true }
                        .buttonStyle(.borderedProminent)
                }
                .accessibilityIdentifier("pawchive-account-unlinked")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else if let error = store.accountFavoritesError, store.accountFavorites.isEmpty {
                RetryView(message: error) { Task { await store.refreshAccountFavorites(api: shelf.api) } }
                    .padding()
                    .frame(maxWidth: .infinity)
                    .heSurface(radius: HETheme.Radius.field)
            } else if store.accountFavoritesLoading && store.accountFavorites.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("同步账号收藏…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .heSurface(radius: HETheme.Radius.field)
            } else if filteredAccountFavorites.isEmpty {
                ContentUnavailableView {
                    Label("账号暂无收藏作者", systemImage: "star")
                } description: {
                    Text("在作者主页或搜索列表中可将作者加入 Pawchive 账号收藏。")
                } actions: {
                    Button("去搜索作者") { selectedTab = .search }
                        .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else {
                if let error = store.accountFavoritesError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .heSurface(radius: HETheme.Radius.control)
                }
                creatorCollection(filteredAccountFavorites, favoriteMode: .account)
            }

            if store.accountConnected {
                Text("此列表实时同步自已连接的 Pawchive 账号，区别于本地收藏。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        }
    }

    @ViewBuilder
    private func creatorCollection(_ list: [PawchiveCreator], favoriteMode: FavoriteToggleMode) -> some View {
        if creatorsDisplayMode.isList {
            LazyVStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.id) { idx, creator in
                    creatorLinkRow(creator, favoriteMode: favoriteMode)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    if idx + 1 < list.count {
                        Divider().padding(.leading, 68)
                    }
                }
            }
            .heSurface(radius: HETheme.Radius.field)
        } else {
            let colCount = creatorsDisplayMode.gridColumns(for: sizeClass)
            let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: colCount)
            LazyVGrid(columns: gridColumns, spacing: 12) {
                ForEach(list) { creator in
                    creatorGridCard(creator, favoriteMode: favoriteMode)
                }
            }
        }
    }

    private func creatorGridCard(_ creator: PawchiveCreator, favoriteMode: FavoriteToggleMode) -> some View {
        let isFav = favoriteMode == .local ? store.isLocalFavorite(creator) : store.isAccountFavorite(creator)
        let busy = favoriteMode == .local
            ? store.busyLocalFavoriteIDs.contains(creator.id)
            : store.busyAccountFavoriteIDs.contains(creator.id)
        return ZStack(alignment: .topTrailing) {
            NavigationLink {
                PawchiveCreatorView(creator: creator, store: store)
            } label: {
                PawchiveCreatorGridCard(
                    creator: creator,
                    isLocalFavorite: store.isLocalFavorite(creator),
                    isAccountFavorite: store.isAccountFavorite(creator)
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pawchive-creator-\(creator.id)")

            Button {
                Task {
                    if favoriteMode == .local {
                        await store.toggleLocalFavorite(creator, api: shelf.api)
                    } else {
                        let ok = await store.toggleAccountFavorite(creator, api: shelf.api)
                        if !ok { showingAccountSheet = true }
                    }
                }
            } label: {
                Group {
                    if busy {
                        ProgressView().controlSize(.mini).tint(.white)
                    } else {
                        Image(systemName: favoriteMode == .local ? (isFav ? "heart.fill" : "heart") : (isFav ? "star.fill" : "star"))
                            .font(.caption.weight(.bold))
                            .foregroundStyle(isFav ? (favoriteMode == .local ? Color.heAccent : Color.orange) : .white)
                    }
                }
                .frame(width: 28, height: 28)
                .background(.black.opacity(0.45), in: Circle())
            }
            .buttonStyle(.borderless)
            .disabled(busy)
            .padding(8)
        }
    }

    private enum FavoriteToggleMode {
        case local, account
    }

    private func creatorLinkRow(_ creator: PawchiveCreator, favoriteMode: FavoriteToggleMode) -> some View {
        HStack(spacing: 10) {
            NavigationLink {
                PawchiveCreatorView(creator: creator, store: store)
            } label: {
                PawchiveCreatorRow(
                    creator: creator,
                    isLocalFavorite: store.isLocalFavorite(creator),
                    isAccountFavorite: store.isAccountFavorite(creator)
                )
            }
            .accessibilityIdentifier("pawchive-creator-\(creator.id)")

            if favoriteMode == .local {
                let isFav = store.isLocalFavorite(creator)
                let busy = store.busyLocalFavoriteIDs.contains(creator.id)
                Button {
                    Task { await store.toggleLocalFavorite(creator, api: shelf.api) }
                } label: {
                    if busy {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: isFav ? "heart.fill" : "heart")
                            .foregroundStyle(isFav ? Color.heAccent : .secondary)
                    }
                }
                .buttonStyle(.borderless)
                .disabled(busy)
                .accessibilityLabel(isFav ? "取消本地收藏 \(creator.displayName)" : "本地收藏 \(creator.displayName)")
            } else {
                let isFav = store.isAccountFavorite(creator)
                let busy = store.busyAccountFavoriteIDs.contains(creator.id)
                Button {
                    Task {
                        let ok = await store.toggleAccountFavorite(creator, api: shelf.api)
                        if !ok { showingAccountSheet = true }
                    }
                } label: {
                    if busy {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: isFav ? "star.fill" : "star")
                            .foregroundStyle(isFav ? Color.orange : .secondary)
                    }
                }
                .buttonStyle(.borderless)
                .disabled(busy)
                .accessibilityLabel(isFav ? "取消账号收藏 \(creator.displayName)" : "账号收藏 \(creator.displayName)")
            }
        }
    }

    private func submitCreatorSearch() {
        searchFocused = false
        let trimmed = searchDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = PawchiveFormatting.parseCreatorReference(trimmed) {
            directCreator = PawchiveCreator(
                service: direct.service,
                creatorId: direct.creatorId,
                creatorName: direct.creatorId,
                sourceUrl: "https://pawchive.pw/\(direct.service)/user/\(direct.creatorId)"
            )
            return
        }
        committedQuery = trimmed
        selectedSort = trimmed.isEmpty ? .popular : .relevance
        Task { await loadDirectory(page: 1) }
    }

    @MainActor
    private func loadDirectory(page targetPage: Int) async {
        let requestID = UUID()
        directoryGeneration = requestID
        directoryRequestedPage = targetPage
        directoryError = nil
        directoryLoading = true
        defer { if directoryGeneration == requestID { directoryLoading = false } }
        do {
            let page = try await shelf.api.pawchiveCreators(
                query: committedQuery,
                service: selectedService,
                sort: selectedSort,
                page: targetPage
            )
            try Task.checkCancellation()
            guard directoryGeneration == requestID else { return }
            directoryItems = page.items
            directoryPage = max(1, page.page)
            directoryTotal = page.total
            directoryPageSize = max(1, page.pageSize)
            directoryServices = page.services
            directoryStale = page.stale
            directoryPopularityAvailable = page.popularityAvailable
            directoryError = nil
            directoryLoadedOnce = true
        } catch {
            guard directoryGeneration == requestID, !Task.isCancelled else { return }
            directoryError = error.localizedDescription
        }
    }

    @MainActor
    private func refreshCurrentTab() async {
        switch selectedTab {
        case .search:
            await loadDirectory(page: 1)
        case .local:
            await store.refreshLocalFavorites(api: shelf.api)
        case .account:
            await store.refreshAccountStatus(api: shelf.api)
        }
    }
}

private struct PawchiveCreatorRow: View {
    let creator: PawchiveCreator
    let isLocalFavorite: Bool
    let isAccountFavorite: Bool

    var body: some View {
        HStack(spacing: 12) {
            PawchiveCreatorAvatar(service: creator.service, creatorId: creator.creatorId, size: 46)
            VStack(alignment: .leading, spacing: 4) {
                Text(creator.displayName)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    HETag(text: creator.serviceTitle, tint: .heAccent)
                    Text(creator.creatorId)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 8) {
                    if let count = creator.favoriteCount {
                        Label("\(count) 收藏", systemImage: "person.2")
                    }
                    if let updated = PawchiveFormatting.shortDate(creator.updatedAt) {
                        Text("更新 \(updated)")
                    }
                    if isLocalFavorite {
                        Text("本地")
                            .foregroundStyle(Color.heAccent)
                    }
                    if isAccountFavorite {
                        Text("账号")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

private struct PawchiveCreatorGridCard: View {
    let creator: PawchiveCreator
    let isLocalFavorite: Bool
    let isAccountFavorite: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                PawchiveCreatorBanner(service: creator.service, creatorId: creator.creatorId)
                    .frame(height: 54)
                    .clipped()
                LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .top, endPoint: .bottom)
                PawchiveCreatorAvatar(service: creator.service, creatorId: creator.creatorId, size: 38)
                    .overlay(RoundedRectangle(cornerRadius: HETheme.Radius.control, style: .continuous).stroke(.white.opacity(0.8), lineWidth: 1.5))
                    .padding(6)
            }
            .clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.control, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(creator.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    HETag(text: creator.serviceTitle, tint: .heAccent)
                    if let count = creator.favoriteCount {
                        Text("\(count) 收藏")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if isLocalFavorite {
                        Image(systemName: "heart.fill")
                            .font(.caption2)
                            .foregroundStyle(Color.heAccent)
                    }
                    if isAccountFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .heSurface(radius: HETheme.Radius.field)
        .contentShape(RoundedRectangle(cornerRadius: HETheme.Radius.field, style: .continuous))
    }
}

struct PawchiveCreatorView: View {
    let creator: PawchiveCreator
    @ObservedObject var store: PawchiveStore
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage("pawchivePostsDisplayMode") private var postsDisplayMode: CollectionDisplayMode = .list

    @State private var resolvedName: String?
    @State private var searchDraft = ""
    @State private var tagDraft = ""
    @State private var appliedQuery = ""
    @State private var appliedTag = ""
    @State private var mediaFilter: PawchiveMediaFilter = .all
    @State private var validationMessage: String?

    @State private var posts: [PawchivePost] = []
    @State private var currentPostPage = 1
    @State private var requestedPostPage = 1
    @State private var postPageCursors = [1: ""]
    @State private var lastPostPage: Int?
    @State private var loadedScopeKey: String?
    @State private var pageNavigationTask: Task<Void, Never>?
    @State private var warnings: [String] = []
    @State private var loading = false
    @State private var loadError: String?
    @State private var generation = UUID()

    @State private var selecting = false
    @State private var selectedPosts: [PawchivePost] = []
    @State private var previewSelections: [PawchiveDownloadSelection]?
    @State private var pendingJobID: String?
    @State private var submittedJobID: String?
    @State private var showingAccountSheet = false
    @FocusState private var fieldFocused: Bool

    private static let maxSelections = 20

    private var activeCreator: PawchiveCreator {
        if let resolvedName, !resolvedName.isEmpty {
            return PawchiveCreator(
                service: creator.service,
                creatorId: creator.creatorId,
                creatorName: resolvedName,
                sourceUrl: creator.sourceUrl,
                updatedAt: creator.updatedAt,
                favoriteCount: creator.favoriteCount,
                createdAt: creator.createdAt
            )
        }
        return creator
    }

    private var scopeKey: String {
        "\(creator.id)|\(appliedQuery)|\(appliedTag)|\(mediaFilter.rawValue)"
    }

    private var availablePostPages: Int {
        lastPostPage ?? max(currentPostPage, postPageCursors.keys.max() ?? 1)
    }

    private var postFeedContext: PawchivePostFeedContext {
        PawchivePostFeedContext(
            creator: activeCreator,
            query: appliedQuery,
            tag: appliedTag,
            mediaFilter: mediaFilter,
            initialPosts: posts,
            initialPage: currentPostPage,
            cursors: postPageCursors,
            lastPage: lastPostPage
        )
    }

    private func postsScrollView(_ scrollProxy: ScrollViewProxy) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                creatorHeader
                    .heSurface(radius: HETheme.Radius.card)
                    .clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.card, style: .continuous))

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        HESearchField(prompt: "搜索作者帖子（至少 3 字符）",
                                      text: $searchDraft,
                                      clearLabel: "清除帖子搜索",
                                      focus: $fieldFocused,
                                      onSubmit: applyPostSearch,
                                      onClear: {
                                          appliedQuery = ""
                                          validationMessage = nil
                                      })
                        Button("搜索") { applyPostSearch() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }

                    if let validationMessage {
                        Text(validationMessage)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    Picker("媒体类型", selection: $mediaFilter) {
                        ForEach(PawchiveMediaFilter.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)

                    if store.capabilities?.supportsCreatorTags == true {
                        Divider()
                        HStack(spacing: 8) {
                            TextField("按作者标签筛选", text: $tagDraft)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.done)
                                .focused($fieldFocused)
                                .onSubmit { appliedTag = tagDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
                            if !tagDraft.isEmpty {
                                Button {
                                    tagDraft = ""
                                    appliedTag = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("清除标签")
                            }
                            Button("应用标签") {
                                fieldFocused = false
                                appliedTag = tagDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
                .padding(12)
                .heSurface(radius: HETheme.Radius.field)

                if !warnings.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(warnings, id: \.self) { warning in
                            Label(warning, systemImage: "info.circle")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .heSurface(radius: HETheme.Radius.field)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Color.clear.frame(height: 0).id("pawchive-posts-top")
                    HESectionHeader(title: "作者作品",
                                    subtitle: posts.isEmpty ? nil : "本页 \(posts.count) 篇") {
                        DisplayModeMenu(mode: $postsDisplayMode, accessibilityID: "pawchive-posts-display-mode")
                    }

                    if let loadError, posts.isEmpty {
                        RetryView(message: loadError) { navigateToPostPage(requestedPostPage) }
                            .padding()
                            .frame(maxWidth: .infinity)
                            .heSurface(radius: HETheme.Radius.field)
                    } else if loading && posts.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在读取作者作品…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .heSurface(radius: HETheme.Radius.field)
                    } else if posts.isEmpty {
                        ContentUnavailableView(
                            "没有符合条件的作品",
                            systemImage: "photo.on.rectangle.angled",
                            description: Text("试试调整搜索词、媒体类型或标签条件。")
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 20)
                    } else {
                        if postsDisplayMode.isList {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(posts.enumerated()), id: \.element.id) { idx, post in
                                    postListItem(post)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                    if idx + 1 < posts.count {
                                        Divider().padding(.leading, 92)
                                    }
                                }
                            }
                            .heSurface(radius: HETheme.Radius.field)
                        } else {
                            let colCount = postsDisplayMode.gridColumns(for: sizeClass)
                            let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: colCount)
                            LazyVGrid(columns: gridColumns, spacing: 14) {
                                ForEach(posts) { post in
                                    postGridItem(post)
                                }
                            }
                        }

                        if let loadError {
                            RetryView(message: loadError) { navigateToPostPage(requestedPostPage) }
                                .frame(maxWidth: .infinity)
                        }
                    }
                    postPagination
                }
            }
            .padding()
        }
        .onChange(of: currentPostPage) { _, _ in
            scrollProxy.scrollTo("pawchive-posts-top", anchor: .top)
        }
    }

    @ViewBuilder
    private var postPagination: some View {
        if availablePostPages > 1 {
            if loading && !posts.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取第 \(requestedPostPage) 页…").font(.footnote)
                    Button("取消") { pageNavigationTask?.cancel() }
                        .frame(minHeight: 44)
                }
                .frame(maxWidth: .infinity)
            } else {
                PaginationBar(currentPage: currentPostPage, totalPages: availablePostPages,
                              totalIsKnown: lastPostPage != nil, allowsUnlistedPages: true,
                              busy: loading, onSelectPage: navigateToPostPage)
            }
        }
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
            postsScrollView(scrollProxy)
        }
        .background(HETheme.page)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(activeCreator.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !posts.isEmpty || selecting {
                    Button(selecting ? "完成" : "选择") {
                        selecting.toggle()
                        selectedPosts.removeAll()
                    }
                    .accessibilityIdentifier("pawchive-select-posts")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if selecting {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("已选 \(selectedPosts.count) / \(Self.maxSelections) 篇帖子")
                            .font(.subheadline.weight(.semibold))
                        Text("将在提交前先预览可下载附件数量")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("预览下载") {
                        let selections = selectedPosts.map {
                            PawchiveDownloadSelection(
                                service: $0.service,
                                creatorId: $0.creatorId,
                                postId: $0.postId,
                                attachmentKeys: nil
                            )
                        }
                        previewSelections = selections
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selectedPosts.isEmpty)
                    .accessibilityIdentifier("pawchive-preview-download")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial)
            }
        }
        .sheet(isPresented: Binding(
            get: { previewSelections != nil },
            set: { if !$0 { previewSelections = nil } }
        ), onDismiss: {
            if let jobID = pendingJobID {
                pendingJobID = nil
                submittedJobID = jobID
            }
        }) {
            if let selections = previewSelections {
                PawchiveDownloadPreviewSheet(
                    selections: selections,
                    capabilities: store.capabilities
                ) { jobID in
                    selecting = false
                    selectedPosts.removeAll()
                    pendingJobID = jobID
                }
            }
        }
        .sheet(isPresented: $showingAccountSheet) {
            PawchiveAccountSheet(store: store)
        }
        .navigationDestination(item: $submittedJobID) { jobID in
            PawchiveDownloadJobDetailView(jobID: jobID)
        }
        .task(id: creator.id) {
            if creator.creatorName == creator.creatorId {
                if let profile = try? await shelf.api.pawchiveCreatorProfile(service: creator.service, creatorId: creator.creatorId),
                   !profile.name.isEmpty {
                    resolvedName = profile.name
                }
            }
        }
        .task(id: scopeKey) {
            guard loadedScopeKey != scopeKey else { return }
            resetPostPages()
            await loadPosts(page: 1)
        }
        .refreshable {
            resetPostPages()
            await loadPosts(page: 1)
        }
        .onDisappear { pageNavigationTask?.cancel() }
    }

    @ViewBuilder
    private func postListItem(_ post: PawchivePost) -> some View {
        if selecting {
            Button {
                togglePostSelection(post)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: selectedPosts.contains(where: { $0.id == post.id }) ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(Color.heAccent)
                        .accessibilityHidden(true)
                    PawchivePostRow(post: post)
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selectedPosts.contains(where: { $0.id == post.id }) ? .isSelected : [])
            .accessibilityIdentifier("pawchive-post-\(post.id)")
        } else {
            NavigationLink {
                PawchivePostDetailView(post: post, store: store, feedContext: postFeedContext)
            } label: {
                HStack(spacing: 8) {
                    PawchivePostRow(post: post)
                    Image(systemName: "chevron.forward")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pawchive-post-\(post.id)")
        }
    }

    @ViewBuilder
    private func postGridItem(_ post: PawchivePost) -> some View {
        if selecting {
            Button {
                togglePostSelection(post)
            } label: {
                PawchivePostGridCard(
                    post: post,
                    selectionState: selectedPosts.contains(where: { $0.id == post.id })
                )
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selectedPosts.contains(where: { $0.id == post.id }) ? .isSelected : [])
            .accessibilityIdentifier("pawchive-post-\(post.id)")
        } else {
            NavigationLink {
                PawchivePostDetailView(post: post, store: store, feedContext: postFeedContext)
            } label: {
                PawchivePostGridCard(post: post, selectionState: nil)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pawchive-post-\(post.id)")
        }
    }

    private var creatorHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .bottomLeading) {
                PawchiveCreatorBanner(service: creator.service, creatorId: creator.creatorId)
                    .frame(height: 112)
                    .clipped()
                LinearGradient(
                    colors: [.clear, .black.opacity(0.6)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                HStack(alignment: .bottom, spacing: 12) {
                    PawchiveCreatorAvatar(service: creator.service, creatorId: creator.creatorId, size: 54)
                        .overlay(RoundedRectangle(cornerRadius: HETheme.Radius.field, style: .continuous).stroke(.white.opacity(0.7), lineWidth: 1.5))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(activeCreator.displayName)
                            .font(.headline)
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        Text("\(activeCreator.serviceTitle) · \(activeCreator.creatorId)")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.88))
                    }
                    Spacer()
                }
                .padding(12)
            }

            HStack(spacing: 10) {
                let localFav = store.isLocalFavorite(activeCreator)
                let localBusy = store.busyLocalFavoriteIDs.contains(activeCreator.id)
                Button {
                    Task { await store.toggleLocalFavorite(activeCreator, api: shelf.api) }
                } label: {
                    Label(localFav ? "已本地收藏" : "本地收藏", systemImage: localFav ? "heart.fill" : "heart")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(localFav ? .heAccent : .secondary)
                .disabled(localBusy)

                let accountFav = store.isAccountFavorite(activeCreator)
                let accountBusy = store.busyAccountFavoriteIDs.contains(activeCreator.id)
                Button {
                    Task {
                        let ok = await store.toggleAccountFavorite(activeCreator, api: shelf.api)
                        if !ok { showingAccountSheet = true }
                    }
                } label: {
                    Label(accountFav ? "已账号收藏" : "账号收藏", systemImage: accountFav ? "star.fill" : "star")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(accountFav ? .orange : .secondary)
                .disabled(accountBusy)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
    }

    private func applyPostSearch() {
        fieldFocused = false
        let trimmed = searchDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed.count < 3 {
            validationMessage = "搜索作者作品时，请输入至少 3 个字符。"
            return
        }
        validationMessage = nil
        appliedQuery = trimmed
    }

    private func togglePostSelection(_ post: PawchivePost) {
        if let index = selectedPosts.firstIndex(where: { $0.id == post.id }) {
            selectedPosts.remove(at: index)
        } else if selectedPosts.count < Self.maxSelections {
            selectedPosts.append(post)
        }
    }

    private func resetPostPages() {
        pageNavigationTask?.cancel()
        currentPostPage = 1
        posts = []
        warnings = []
        postPageCursors = [1: ""]
        lastPostPage = nil
        loadedScopeKey = nil
        selectedPosts.removeAll()
    }

    private func navigateToPostPage(_ target: Int) {
        guard !loading else { return }
        pageNavigationTask = Task { await loadPosts(page: target) }
    }

    @MainActor
    private func loadPosts(page target: Int, retryExpiredCursor: Bool = true) async {
        let request = UUID()
        let scope = scopeKey
        let query = appliedQuery
        let tag = appliedTag
        let filter = mediaFilter
        generation = request
        requestedPostPage = target
        loading = true
        loadError = nil
        defer { if generation == request { loading = false } }

        let destination = min(target, lastPostPage ?? target)
        var pageNumber = postPageCursors.keys.filter { $0 <= destination }.max() ?? 1
        var cursor = postPageCursors[pageNumber] ?? ""
        do {
            while true {
                let page = try await shelf.api.pawchivePosts(
                    query: query, service: creator.service, creatorId: creator.creatorId,
                    tag: tag, mediaType: filter, cursor: cursor
                )
                try Task.checkCancellation()
                guard generation == request, scopeKey == scope else { return }

                let next = page.hasMore ? page.nextCursor.flatMap { $0.isEmpty || $0 == cursor ? nil : $0 } : nil
                if let next {
                    postPageCursors[pageNumber + 1] = next
                    if lastPostPage == pageNumber { lastPostPage = nil }
                } else {
                    lastPostPage = pageNumber
                    postPageCursors = postPageCursors.filter { $0.key <= pageNumber }
                }

                if pageNumber == destination || next == nil {
                    var seen = Set<String>()
                    posts = page.items.filter { seen.insert($0.id).inserted }
                    currentPostPage = pageNumber
                    warnings = page.warnings ?? []
                    loadedScopeKey = scope
                    return
                }
                pageNumber += 1
                cursor = next ?? ""
            }
        } catch {
            guard generation == request, scopeKey == scope, !Task.isCancelled else { return }
            if (error as? PawchiveAPIError)?.code == "INVALID_CURSOR" {
                postPageCursors = [1: ""]
                lastPostPage = nil
                if retryExpiredCursor, !cursor.isEmpty {
                    await loadPosts(page: target, retryExpiredCursor: false)
                    return
                }
            }
            loadError = error.localizedDescription
        }
    }
}

private struct PawchivePostRow: View {
    let post: PawchivePost

    var body: some View {
        HStack(spacing: 12) {
            PawchiveMediaThumbnail(ref: post.previewRef, placeholderIcon: "photo")
                .frame(width: 68, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.thumbnail, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                Text(post.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                HStack(spacing: 8) {
                    if let date = PawchiveFormatting.shortDate(post.publishedAt) {
                        Text(date)
                    }
                    Label(post.mediaSummary, systemImage: post.hasNoSupportedMedia ? "nosign" : "paperclip")
                        .foregroundStyle(post.hasNoSupportedMedia ? .secondary : Color.heAccent)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
    }
}

private struct PawchivePostGridCard: View {
    let post: PawchivePost
    let selectionState: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            PawchiveMediaThumbnail(ref: post.previewRef, placeholderIcon: "photo", maxPixels: 640)
                .aspectRatio(1.0, contentMode: .fit)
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
                    Text(post.mediaSummary)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            (post.hasNoSupportedMedia ? Color.black.opacity(0.65) : Color.heAccent.opacity(0.9)),
                            in: Capsule()
                        )
                        .padding(7)
                }
                .clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.control, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: HETheme.Radius.control, style: .continuous))
            Text(post.displayTitle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
            if let date = PawchiveFormatting.shortDate(post.publishedAt) {
                Text(date)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
    }
}

struct PawchivePostFeedContext: Hashable {
    let creator: PawchiveCreator
    let query: String
    let tag: String
    let mediaFilter: PawchiveMediaFilter
    let initialPosts: [PawchivePost]
    let initialPage: Int
    let cursors: [Int: String]
    let lastPage: Int?
}

private struct PawchiveMediaLaunch: Identifiable {
    let post: PawchivePost
    let attachment: PawchiveAttachment

    var id: String { "\(post.id):\(attachment.id)" }
}

struct PawchivePostDetailView: View {
    let post: PawchivePost
    @ObservedObject var store: PawchiveStore
    var feedContext: PawchivePostFeedContext? = nil
    @EnvironmentObject private var shelf: Shelf

    @AppStorage("pawchiveAttachmentsDisplayMode") private var displayMode: CollectionDisplayMode = .list
    @State private var attachmentPage = 1
    @State private var detail: PawchivePost?
    @State private var loading = false
    @State private var error: String?
    @State private var selectedAttachmentKeys: Set<String> = []
    @State private var mediaPreview: PawchiveMediaLaunch?
    @State private var resumedFeed: PawchivePostFeedContext?
    @State private var previewSelections: [PawchiveDownloadSelection]?
    @State private var pendingJobID: String?
    @State private var submittedJobID: String?

    private static let attachmentPageSize = 36

    private var attachmentPageCount: Int {
        PaginationBar.pageCount(for: attachments.count, pageSize: Self.attachmentPageSize)
    }

    private var visibleAttachments: ArraySlice<PawchiveAttachment> {
        let start = (min(attachmentPage, attachmentPageCount) - 1) * Self.attachmentPageSize
        return attachments.dropFirst(start).prefix(Self.attachmentPageSize)
    }

    private var activePost: PawchivePost { detail ?? post }
    private var attachments: [PawchiveAttachment] { detail?.attachments ?? post.attachments ?? [] }
    private var playableAttachments: [PawchiveAttachment] { attachments.filter(\.isPlayable) }
    private var playableImageAttachments: [PawchiveAttachment] {
        attachments.filter { $0.isPlayable && $0.isImage && ($0.streamRef ?? $0.previewRef) != nil }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: HETheme.Space.stack) {
                    postInfo.id("pawchive-detail-top")
                    attachmentSection
                }
                .padding()
            }
            .onChange(of: attachmentPage) { _, _ in
                proxy.scrollTo("pawchive-attachments-top", anchor: .top)
            }
            .onChange(of: activePost.id) { _, _ in
                proxy.scrollTo("pawchive-detail-top", anchor: .top)
            }
        }
        .background(HETheme.page)
        .onChange(of: attachmentPageCount) { _, count in
            attachmentPage = min(attachmentPage, count)
        }
        .onChange(of: playableAttachments.map(\.id)) { _, ids in
            selectedAttachmentKeys.formIntersection(ids)
        }
        .navigationTitle("帖子详情")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        if !selectedAttachmentKeys.isEmpty {
                            Text("已选 \(selectedAttachmentKeys.count) 个附件")
                                .font(.subheadline.weight(.semibold))
                        } else {
                            Text("整篇帖子（\(playableAttachments.count) 个可下载）")
                                .font(.subheadline.weight(.semibold))
                        }
                        Text(playableAttachments.isEmpty ? "没有受支持的图片或视频" : "点击预览后提交服务器下载")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(selectedAttachmentKeys.isEmpty ? "预览下载整篇" : "预览下载选中") {
                        let keys = selectedAttachmentKeys.isEmpty ? nil : attachments
                            .map(\.attachmentKey)
                            .filter { selectedAttachmentKeys.contains($0) }
                        previewSelections = [
                            PawchiveDownloadSelection(
                                service: activePost.service,
                                creatorId: activePost.creatorId,
                                postId: activePost.postId,
                                attachmentKeys: keys
                            )
                        ]
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(loading && detail == nil)
                    .accessibilityIdentifier("pawchive-preview-download")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .background(.regularMaterial)
        }
        .fullScreenCover(item: $mediaPreview, onDismiss: {
            if let jobID = pendingJobID {
                pendingJobID = nil
                submittedJobID = jobID
            }
        }) { launch in
            PawchiveMediaReaderView(
                initialPost: launch.post,
                initialAttachment: launch.attachment,
                feedContext: resumedFeed ?? feedContext,
                capabilities: store.capabilities,
                onSubmittedJob: { pendingJobID = $0 },
                onClose: { currentPost, context in
                    if currentPost.id != activePost.id {
                        detail = currentPost
                        error = nil
                        attachmentPage = 1
                        selectedAttachmentKeys.removeAll()
                    }
                    resumedFeed = context
                    mediaPreview = nil
                }
            )
            .presentationBackground(.clear)
        }
        .sheet(isPresented: Binding(
            get: { previewSelections != nil },
            set: { if !$0 { previewSelections = nil } }
        ), onDismiss: {
            if let jobID = pendingJobID {
                pendingJobID = nil
                submittedJobID = jobID
            }
        }) {
            if let selections = previewSelections {
                PawchiveDownloadPreviewSheet(
                    selections: selections,
                    capabilities: store.capabilities
                ) { jobID in
                    pendingJobID = jobID
                }
            }
        }
        .navigationDestination(item: $submittedJobID) { jobID in
            PawchiveDownloadJobDetailView(jobID: jobID)
        }
        .task(id: post.id) {
            if detail == nil { await loadDetail() }
        }
        .refreshable {
            await loadDetail()
        }
    }

    private var postInfo: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(activePost.displayTitle)
                .font(.title3.bold())
                .textSelection(.enabled)
            HStack(spacing: 8) {
                Text(PawchiveFormatting.serviceTitle(activePost.service))
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.heAccent.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.heAccent)
                Text(activePost.creatorName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let published = PawchiveFormatting.shortDate(activePost.publishedAt) {
                Label("发布于 \(published)", systemImage: "calendar")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let text = PawchiveFormatting.plainText(from: activePost.content) {
                Text(text)
                    .font(.body)
                    .padding(.top, 4)
                    .textSelection(.enabled)
            }
            if let tags = activePost.tags, !tags.isEmpty {
                Text(tags.map { "#\($0)" }.joined(separator: "  "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .heCard()
    }

    private var attachmentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Color.clear.frame(height: 0).id("pawchive-attachments-top")
            HESectionHeader(title: "附件（\(attachments.count)）") {
                DisplayModeMenu(mode: $displayMode, accessibilityID: "pawchive-attachments-display-mode",
                                options: [.list, .grid2, .grid3, .grid4])
            }

            if !playableAttachments.isEmpty {
                HStack(spacing: 16) {
                    if let firstImage = playableImageAttachments.first {
                        Button("沉浸看图") { openPreview(for: firstImage) }
                            .accessibilityIdentifier("pawchive-open-image-reader")
                    }
                    Button(selectedAttachmentKeys.count == playableAttachments.count ? "取消全选" : "全选可下载") {
                        if selectedAttachmentKeys.count == playableAttachments.count {
                            selectedAttachmentKeys.removeAll()
                        } else {
                            selectedAttachmentKeys = Set(playableAttachments.map(\.id))
                        }
                    }
                }
                .font(.subheadline.weight(.medium))
                .buttonStyle(.bordered)
            }

            if loading && attachments.isEmpty {
                ProgressView("正在读取帖子附件…").frame(maxWidth: .infinity).padding()
            } else if let error, attachments.isEmpty {
                RetryView(message: error) { Task { await loadDetail() } }
            } else if attachments.isEmpty {
                ContentUnavailableView(
                    "此帖子暂无附件",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("没有可预览或可下载的图片与视频附件。")
                )
            } else {
                attachmentCollection
                if attachmentPageCount > 1 {
                    PaginationBar(currentPage: min(attachmentPage, attachmentPageCount), totalPages: attachmentPageCount,
                                  busy: false) { attachmentPage = $0 }
                }
            }
        }
    }

    @ViewBuilder
    private var attachmentCollection: some View {
        if displayMode.isList {
            LazyVStack(spacing: 0) {
                ForEach(visibleAttachments) { attachment in
                    if attachment.id != visibleAttachments.first?.id { Divider().padding(.leading, 88) }
                    attachmentRow(attachment)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
            }
            .heSurface(radius: HETheme.Radius.field)
        } else {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: displayMode.baseColumns)
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(visibleAttachments) { attachment in
                    attachmentTile(attachment)
                }
            }
        }
    }

    private func attachmentRow(_ attachment: PawchiveAttachment) -> some View {
        HStack(spacing: 12) {
            Button { openPreview(for: attachment) } label: {
                HStack(spacing: 12) {
                    attachmentThumbnail(attachment)
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.thumbnail))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(attachment.filename)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        HStack(spacing: 6) {
                            Label(attachment.typeLabel, systemImage: attachment.typeIcon)
                                .foregroundStyle(attachment.isPlayable ? Color.heAccent : .secondary)
                            Text(attachment.isPlayable ? (attachment.isVideo ? "点击播放" : "点击放大") : "暂不支持下载")
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!attachment.isPlayable)
            .accessibilityIdentifier("pawchive-attachment-\(attachment.id)")
            if attachment.isPlayable { attachmentSelectionButton(attachment) }
        }
    }

    private func attachmentTile(_ attachment: PawchiveAttachment) -> some View {
        Button { openPreview(for: attachment) } label: {
            VStack(alignment: .leading, spacing: 5) {
                attachmentThumbnail(attachment)
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.thumbnail))
                Text(attachment.filename)
                    .font(.caption)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .disabled(!attachment.isPlayable)
        .accessibilityIdentifier("pawchive-attachment-\(attachment.id)")
        .overlay(alignment: .topTrailing) {
            if attachment.isPlayable { attachmentSelectionButton(attachment, overImage: true) }
        }
    }

    private func attachmentThumbnail(_ attachment: PawchiveAttachment) -> some View {
        PawchiveMediaThumbnail(
            ref: attachment.previewRef ?? (attachment.isImage ? attachment.streamRef : nil),
            placeholderIcon: attachment.typeIcon
        )
        .overlay {
            if attachment.isVideo {
                Image(systemName: "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
                    .shadow(radius: 3)
            }
        }
        .accessibilityHidden(true)
    }

    private func attachmentSelectionButton(_ attachment: PawchiveAttachment, overImage: Bool = false) -> some View {
        let checked = selectedAttachmentKeys.contains(attachment.id)
        return Button {
            if checked { selectedAttachmentKeys.remove(attachment.id) }
            else { selectedAttachmentKeys.insert(attachment.id) }
        } label: {
            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                .font(.title3.weight(.semibold))
                .foregroundStyle(checked ? Color.heAccent : (overImage ? .white : .secondary))
                .frame(width: 28, height: 28)
                .background(overImage ? .black.opacity(0.65) : .clear, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(checked ? "取消选择附件 \(attachment.filename)" : "选择附件 \(attachment.filename)")
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    private func openPreview(for attachment: PawchiveAttachment) {
        guard attachment.isPlayable, attachment.isImage || attachment.isVideo else { return }
        mediaPreview = PawchiveMediaLaunch(post: activePost, attachment: attachment)
    }

    @MainActor
    private func loadDetail() async {
        let target = activePost
        loading = true
        error = nil
        defer { loading = false }
        do {
            let loaded = try await shelf.api.pawchivePostDetail(
                service: target.service,
                creatorId: target.creatorId,
                postId: target.postId
            )
            try Task.checkCancellation()
            if activePost.id == target.id { detail = loaded }
        } catch {
            if !Task.isCancelled, activePost.id == target.id {
                self.error = error.localizedDescription
            }
        }
    }
}

struct PawchiveDownloadPreviewSheet: View {
    let selections: [PawchiveDownloadSelection]
    let capabilities: PawchiveCapabilities?
    let onSubmitted: (String) -> Void

    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @State private var preview: PawchiveDownloadPreview?
    @State private var loadingPreview = true
    @State private var previewError: String?
    @State private var submitting = false
    @State private var submitError: String?
    @State private var statusNote: String?

    private var downloadDirectoryLabel: String {
        if let dir = preview?.downloadRootPath, !dir.isEmpty { return dir }
        if let dir = capabilities?.downloadRootPath, !dir.isEmpty { return dir }
        return "服务端默认目录（HE_PAWCHIVE_DOWNLOAD_ROOT）"
    }

    var body: some View {
        NavigationStack {
            Form {
                if loadingPreview {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在核对可下载附件…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let previewError {
                    Section {
                        RetryView(message: previewError) { Task { await fetchPreview() } }
                    }
                } else if let preview {
                    Section("下载预览") {
                        LabeledContent("已选帖子", value: "\(preview.selectedPosts) 篇")
                        LabeledContent("受支持附件", value: "\(preview.supported) 个")
                        LabeledContent("本次待下载", value: "\(preview.pendingCount) 个")
                        LabeledContent("已入库 / 跳过", value: "\(preview.alreadyDownloaded) 个")
                        if preview.unsupported > 0 {
                            LabeledContent("不支持的格式", value: "\(preview.unsupported) 个")
                        }
                        if preview.unknownSize > 0 {
                            Text("其中 \(preview.unknownSize) 个附件在提交前文件大小未知，下载时由服务端校验容量。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section("服务器下载目录") {
                        Text(downloadDirectoryLabel)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }

                    if preview.supported == 0 {
                        Section {
                            Label("所选内容没有受支持的图片或视频附件，无法提交下载。", systemImage: "exclamationmark.triangle")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                    } else if preview.pendingCount == 0 {
                        Section {
                            Label("所选附件已全部入库，无需重复下载。", systemImage: "checkmark.circle")
                                .font(.footnote)
                                .foregroundStyle(.green)
                        }
                    }

                    if let statusNote {
                        Section {
                            Text(statusNote)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let submitError {
                        Section {
                            Text(submitError)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }

                    Section {
                        Button {
                            Task { await submitDownload() }
                        } label: {
                            HStack {
                                Spacer()
                                if submitting {
                                    ProgressView()
                                    Text("正在提交…")
                                } else {
                                    Text("确认提交下载")
                                        .fontWeight(.semibold)
                                }
                                Spacer()
                            }
                        }
                        .disabled(submitting || !preview.hasDownloadableAttachments)
                        .accessibilityIdentifier("pawchive-submit-download")
                    }
                }
            }
            .navigationTitle("预览下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(submitting)
                }
            }
        }
        .interactiveDismissDisabled(submitting)
        .task {
            await fetchPreview()
        }
    }

    @MainActor
    private func fetchPreview() async {
        loadingPreview = true
        previewError = nil
        submitError = nil
        statusNote = nil
        defer { loadingPreview = false }
        do {
            preview = try await shelf.api.pawchivePreviewDownload(selections)
        } catch {
            if !Task.isCancelled {
                previewError = error.localizedDescription
            }
        }
    }

    @MainActor
    private func submitDownload() async {
        guard !submitting else { return }
        submitting = true
        submitError = nil
        statusNote = nil
        defer { submitting = false }
        do {
            let reply = try await shelf.api.pawchiveCreateDownload(selections)
            if let jobID = reply.jobId, !jobID.isEmpty {
                dismiss()
                onSubmitted(jobID)
            } else if reply.status == "already_downloaded" {
                statusNote = "所选附件已全部入库。"
            } else if reply.status == "already_queued" {
                statusNote = "所选附件已在下载队列中。"
            } else {
                statusNote = "已处理（排队 \(reply.queued) 个附件）。"
            }
        } catch {
            submitError = error.localizedDescription
        }
    }
}

private struct PawchiveAccountSheet: View {
    @ObservedObject var store: PawchiveStore
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if store.accountConnected {
                    Section("Pawchive 账号") {
                        Label("已连接 Pawchive 账号", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("账号会话保存在服务端数据库中，可同步并管理 Pawchive 账号收藏。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let error {
                        Section { Text(error).foregroundStyle(.red).font(.footnote) }
                    }
                    Section {
                        Button("退出 Pawchive 账号", role: .destructive) {
                            Task { await logout() }
                        }
                        .disabled(busy)
                    }
                } else {
                    Section {
                        TextField("Pawchive 用户名", text: $username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .textContentType(.username)
                        SecureField("Pawchive 密码", text: $password)
                            .textContentType(.password)
                    } header: {
                        Text("登录 Pawchive 账号")
                    } footer: {
                        Text("HE Manager 只在服务器数据库保存 Pawchive 会话，不保存明文密码。发现作者与本地收藏无需登录。")
                    }
                    if let error {
                        Section { Text(error).foregroundStyle(.red).font(.footnote) }
                    }
                    Section {
                        Button {
                            Task { await login() }
                        } label: {
                            HStack {
                                Spacer()
                                if busy {
                                    ProgressView()
                                    Text("正在连接…")
                                } else {
                                    Text("连接账号")
                                        .fontWeight(.semibold)
                                }
                                Spacer()
                            }
                        }
                        .disabled(busy || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                    }
                }
            }
            .navigationTitle("Pawchive 账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .disabled(busy)
                }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    @MainActor
    private func login() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await store.loginAccount(
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                api: shelf.api
            )
            password = ""
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    @MainActor
    private func logout() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await store.logoutAccount(api: shelf.api)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct PawchiveCreatorAvatar: View {
    let service: String
    let creatorId: String
    let size: CGFloat
    @EnvironmentObject private var shelf: Shelf
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.heAccent.opacity(0.14)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "person.fill")
                    .foregroundStyle(Color.heAccent.opacity(0.75))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.control, style: .continuous))
        .accessibilityHidden(true)
        .task(id: "icon/\(service)/\(creatorId)") {
            let key = "pawchive-icon/\(service)/\(creatorId)" as NSString
            if let cached = shelf.covers.object(forKey: key) {
                image = cached
                return
            }
            image = nil
            guard let bytes = try? await shelf.api.pawchiveCreatorImageData(kind: "icons", service: service, creatorId: creatorId),
                  let decoded = try? await decodedImage(bytes, maxPixels: 180),
                  !Task.isCancelled else { return }
            shelf.covers.setObject(decoded, forKey: key, cost: Int(decoded.size.width * decoded.size.height) * 4)
            image = decoded
        }
    }
}

private struct PawchiveCreatorBanner: View {
    let service: String
    let creatorId: String
    @EnvironmentObject private var shelf: Shelf
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [MediaKind.image.ink.opacity(0.85), Color.heAccent.opacity(0.85)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if let image {
                GeometryReader { proxy in
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                }
            }
        }
        .accessibilityHidden(true)
        .task(id: "banner/\(service)/\(creatorId)") {
            let key = "pawchive-banner/\(service)/\(creatorId)" as NSString
            if let cached = shelf.covers.object(forKey: key) {
                image = cached
                return
            }
            image = nil
            guard let bytes = try? await shelf.api.pawchiveCreatorImageData(kind: "banners", service: service, creatorId: creatorId),
                  let decoded = try? await decodedImage(bytes, maxPixels: 640),
                  !Task.isCancelled else { return }
            shelf.covers.setObject(decoded, forKey: key, cost: Int(decoded.size.width * decoded.size.height) * 4)
            image = decoded
        }
    }
}

private struct PawchiveMediaThumbnail: View {
    let ref: String?
    let placeholderIcon: String
    var maxPixels: Int = 320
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
                Image(systemName: placeholderIcon)
                    .foregroundStyle(Color.heAccent.opacity(0.75))
            }
        }
        .task(id: "\(ref ?? "")/\(maxPixels)") {
            guard let ref, !ref.isEmpty else {
                image = nil
                return
            }
            let key = "pawchive-thumb/\(ref)/\(maxPixels)" as NSString
            if let cached = shelf.covers.object(forKey: key) {
                image = cached
                return
            }
            image = nil
            guard let bytes = try? await shelf.api.pawchiveMediaData(ref: ref),
                  let decoded = try? await decodedImage(bytes, maxPixels: maxPixels),
                  !Task.isCancelled else { return }
            shelf.covers.setObject(decoded, forKey: key, cost: Int(decoded.size.width * decoded.size.height) * 4)
            image = decoded
        }
    }
}

private struct PawchiveMediaSlide: Identifiable {
    let post: PawchivePost
    let attachment: PawchiveAttachment
    let indexInPost: Int
    let postMediaCount: Int

    var id: String { "\(post.id):\(attachment.id)" }
    var mediaRef: String? { attachment.streamRef ?? attachment.previewRef }
    var position: String { "\(indexInPost + 1) / \(postMediaCount)" }
}

@MainActor
private final class PawchiveMediaFeedSession: ObservableObject {
    enum Direction: Int {
        case previous = -1
        case next = 1
    }

    private struct Boundary {
        var page: Int
        var posts: [PawchivePost]
        var exhausted = false
    }

    @Published private(set) var slides: [PawchiveMediaSlide]
    @Published private(set) var imageSlides: [PawchiveMediaSlide]
    @Published var currentID: String
    @Published private(set) var loading: Direction?
    @Published private(set) var failedDirection: Direction?

    private let context: PawchivePostFeedContext?
    private var pages: [Int: [PawchivePost]]
    private var cursors: [Int: String]
    private var lastPage: Int?
    private var boundaries: [Direction: Boundary]
    private var examined: Set<String>

    init(initialPost: PawchivePost, initialAttachment: PawchiveAttachment, feedContext: PawchivePostFeedContext?) {
        let page = feedContext?.initialPage ?? 1
        var posts = feedContext?.initialPosts ?? []
        let postIndex: Int
        if let found = posts.firstIndex(where: { $0.id == initialPost.id }) {
            postIndex = found
        } else {
            postIndex = 0
            posts.insert(initialPost, at: 0)
        }

        let items = Self.makeSlides(for: initialPost, filter: feedContext?.mediaFilter ?? .all, opening: initialAttachment)
        slides = items
        imageSlides = items.filter { $0.attachment.isImage }
        currentID = "\(initialPost.id):\(initialAttachment.id)"
        context = feedContext
        pages = [page: posts]
        cursors = feedContext?.cursors ?? [1: ""]
        lastPage = feedContext?.lastPage
        boundaries = [
            .previous: Boundary(page: page, posts: Array(posts.prefix(postIndex).reversed())),
            .next: Boundary(page: page, posts: Array(posts.dropFirst(postIndex + 1)))
        ]
        examined = [initialPost.id]
    }

    var currentSlide: PawchiveMediaSlide? { slides.first { $0.id == currentID } }

    func canLoad(_ direction: Direction) -> Bool {
        guard let boundary = boundaries[direction], !boundary.exhausted else { return false }
        if !boundary.posts.isEmpty { return true }
        guard context != nil else { return false }
        switch direction {
        case .previous: return boundary.page > 1
        case .next: return lastPage.map { boundary.page < $0 } ?? (cursors[boundary.page + 1] != nil)
        }
    }

    var nextImagePostTitle: String? {
        boundaries[.next]?.posts.first { $0.imageCount != 0 && !$0.hasNoSupportedMedia }?.displayTitle
    }

    var canLoadMoreImages: Bool { context?.mediaFilter != .video && canLoad(.next) }

    func context(for post: PawchivePost) -> PawchivePostFeedContext? {
        guard let context, let page = pages.keys.sorted().first(where: { page in
            pages[page]?.contains { $0.id == post.id } == true
        }), let posts = pages[page] else { return context }
        return PawchivePostFeedContext(
            creator: context.creator, query: context.query, tag: context.tag, mediaFilter: context.mediaFilter,
            initialPosts: posts, initialPage: page, cursors: cursors, lastPage: lastPage
        )
    }

    func load(_ direction: Direction, imagesOnly: Bool, api: API) async {
        guard loading == nil, canLoad(direction), var boundary = boundaries[direction], !Task.isCancelled else { return }
        loading = direction
        failedDirection = nil
        defer {
            boundaries[direction] = boundary
            loading = nil
        }

        do {
            while !Task.isCancelled {
                if boundary.posts.isEmpty {
                    let target = boundary.page + direction.rawValue
                    guard target >= 1, let posts = try await loadPage(target, api: api) else {
                        boundary.exhausted = true
                        return
                    }
                    try Task.checkCancellation()
                    boundary.page = target
                    boundary.posts = direction == .next ? posts : Array(posts.reversed())
                    continue
                }

                let candidate = boundary.posts[0]
                if examined.contains(candidate.id) || candidate.hasNoSupportedMedia ||
                    (context?.mediaFilter == .image && candidate.imageCount == 0) ||
                    (context?.mediaFilter == .video && candidate.videoCount == 0) {
                    boundary.posts.removeFirst()
                    continue
                }
                let post: PawchivePost
                if candidate.attachments?.isEmpty == false {
                    post = candidate
                } else {
                    post = try await api.pawchivePostDetail(
                        service: candidate.service, creatorId: candidate.creatorId, postId: candidate.postId
                    )
                    try Task.checkCancellation()
                }
                boundary.posts.removeFirst()
                examined.insert(post.id)
                let items = Self.makeSlides(for: post, filter: context?.mediaFilter ?? .all)
                guard !items.isEmpty else { continue }
                if direction == .next {
                    slides.append(contentsOf: items)
                } else {
                    slides.insert(contentsOf: items, at: 0)
                }
                let images = items.filter { $0.attachment.isImage }
                if !images.isEmpty {
                    if direction == .next { imageSlides.append(contentsOf: images) }
                    else { imageSlides.insert(contentsOf: images, at: 0) }
                }
                if !imagesOnly || !images.isEmpty { return }
            }
        } catch {
            if !Task.isCancelled { failedDirection = direction }
        }
    }

    private func loadPage(_ target: Int, api: API, retryExpiredCursor: Bool = true) async throws -> [PawchivePost]? {
        if let cached = pages[target] { return cached }
        guard let context, target <= (lastPage ?? target) else { return nil }
        let start = cursors.keys.filter { $0 <= target }.max() ?? 1
        var cursor = cursors[start] ?? ""
        do {
            for number in start...target {
                let page = try await api.pawchivePosts(
                    query: context.query, service: context.creator.service, creatorId: context.creator.creatorId,
                    tag: context.tag, mediaType: context.mediaFilter, cursor: cursor
                )
                try Task.checkCancellation()
                pages[number] = page.items
                if page.hasMore, let next = page.nextCursor, !next.isEmpty, next != cursor {
                    cursors[number + 1] = next
                    cursor = next
                } else {
                    lastPage = number
                    cursors = cursors.filter { $0.key <= number }
                    return number == target ? page.items : nil
                }
            }
            return pages[target]
        } catch let error as PawchiveAPIError where error.code == "INVALID_CURSOR" && retryExpiredCursor {
            cursors = [1: ""]
            lastPage = nil
            return try await loadPage(target, api: api, retryExpiredCursor: false)
        }
    }

    private static func makeSlides(for post: PawchivePost, filter: PawchiveMediaFilter,
                                   opening: PawchiveAttachment? = nil) -> [PawchiveMediaSlide] {
        var attachments = (post.attachments ?? []).filter { attachment in
            attachment.isPlayable && (attachment.isImage || attachment.isVideo) &&
                (attachment.id == opening?.id || filter == .all || filter.rawValue == attachment.mediaType)
        }
        if let opening, !attachments.contains(where: { $0.id == opening.id }) {
            let index = attachments.firstIndex { $0.originalIndex > opening.originalIndex } ?? attachments.endIndex
            attachments.insert(opening, at: index)
        }
        return attachments.enumerated().map { index, attachment in
            PawchiveMediaSlide(post: post, attachment: attachment, indexInPost: index, postMediaCount: attachments.count)
        }
    }
}

@MainActor
private final class PawchiveSlideImageCache: ObservableObject {
    private let cache = NSCache<NSString, UIImage>()
    private var loads: [String: (id: UUID, task: Task<UIImage, Error>)] = [:]

    init() {
        cache.totalCostLimit = 96 * 1024 * 1024
        cache.countLimit = 10
    }

    func cached(ref: String) -> UIImage? {
        cache.object(forKey: ref as NSString)
    }

    func image(ref: String, api: API) async throws -> UIImage {
        try Task.checkCancellation()
        let key = ref as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let id: UUID
        let task: Task<UIImage, Error>
        if let existing = loads[ref] {
            (id, task) = existing
        } else {
            id = UUID()
            task = Task {
                let data = try await api.pawchiveMediaData(ref: ref)
                return try await decodedImage(data, maxPixels: 4096, minWidth: 1600)
            }
            loads[ref] = (id, task)
        }

        defer {
            if loads[ref]?.id == id { loads[ref] = nil }
        }
        let decoded = try await task.value
        if loads[ref]?.id == id, let cg = decoded.cgImage {
            cache.setObject(decoded, forKey: key, cost: cg.bytesPerRow * cg.height)
        }
        try Task.checkCancellation()
        return decoded
    }

    func prefetch(refs: [String], api: API) async {
        await withTaskGroup(of: Void.self) { group in
            for ref in refs {
                group.addTask { _ = try? await self.image(ref: ref, api: api) }
            }
        }
    }

    func cancelLoads(keeping refs: Set<String> = []) {
        for key in Array(loads.keys) where !refs.contains(key) {
            loads.removeValue(forKey: key)?.task.cancel()
        }
    }
}

private struct PawchiveMediaReaderView: View {
    private let capabilities: PawchiveCapabilities?
    private let onSubmittedJob: (String) -> Void
    private let onClose: (PawchivePost, PawchivePostFeedContext?) -> Void
    private let startedWithVideo: Bool

    @EnvironmentObject private var shelf: Shelf
    @AppStorage("pawchiveImageReadAsStrip") private var prefersStrip = false
    @ObservedObject private var orientation = OrientationLock.shared
    @StateObject private var session: PawchiveMediaFeedSession
    @StateObject private var slideCache = PawchiveSlideImageCache()
    @StateObject private var motion = StageMotion()

    @State private var stripOverride: Bool?
    @State private var imageChromeVisible = false
    @State private var videoChromeVisible = false
    @State private var videoLocked = false
    @State private var safeInsets = WindowSafeAreaObserver.currentInsets()
    @State private var jump = 0
    @State private var jumpRevision = 0
    @State private var scrubbingIndex: Double?
    @State private var showingIndexInput = false
    @State private var indexInputText = ""
    @State private var downloadTargetPost: PawchivePost?
    @State private var stripTask: Task<Void, Never>?
    @State private var advanceTask: Task<Void, Never>?
    @State private var waitingForNeighborLoad = false
    @State private var neighborLoadRevision = 0
    @State private var toastText: String?
    @State private var toastTask: Task<Void, Never>?

    init(
        initialPost: PawchivePost,
        initialAttachment: PawchiveAttachment,
        feedContext: PawchivePostFeedContext?,
        capabilities: PawchiveCapabilities?,
        onSubmittedJob: @escaping (String) -> Void,
        onClose: @escaping (PawchivePost, PawchivePostFeedContext?) -> Void
    ) {
        _session = StateObject(wrappedValue: PawchiveMediaFeedSession(
            initialPost: initialPost, initialAttachment: initialAttachment, feedContext: feedContext
        ))
        startedWithVideo = initialAttachment.isVideo
        self.capabilities = capabilities
        self.onSubmittedJob = onSubmittedJob
        self.onClose = onClose
    }

    private var isStrip: Bool { stripOverride ?? (!startedWithVideo && prefersStrip) }
    private var currentIsVideo: Bool { session.currentSlide?.attachment.isVideo == true }
    private var chromeVisible: Bool { currentIsVideo ? videoChromeVisible : imageChromeVisible }
    private var canPullDown: Bool { currentIsVideo && !videoLocked && !orientation.isLandscape }
    private var displayedSlides: [PawchiveMediaSlide] { isStrip ? session.imageSlides : session.slides }
    private var currentIndex: Int { displayedSlides.firstIndex { $0.id == session.currentID } ?? 0 }

    private var pillText: String? {
        guard let slide = session.currentSlide else { return nil }
        if isStrip {
            let images = session.imageSlides.filter { $0.post.id == slide.post.id }
            let index = images.firstIndex { $0.id == slide.id } ?? 0
            return "\(index + 1) / \(images.count) · \(slide.post.displayTitle)"
        }
        return "\(slide.position) · \(slide.post.displayTitle)"
    }

    var body: some View {
        GeometryReader { screen in
            ZStack {
                StageBackdrop(motion: motion)
                readerContent
                    .overlay(alignment: .top) { topOverlay }
                    .overlay(alignment: .bottom) { imagePageBar }
                    .frame(width: screen.size.width, height: screen.size.height)
                    .modifier(StageMotionEffect(motion: motion))
                    .simultaneousGesture(
                        motion.pullDownGesture(canDismiss: { canPullDown }, close: finish),
                        including: canPullDown ? .all : .subviews
                    )
            }
            .frame(width: screen.size.width, height: screen.size.height)
            .background(WindowSafeAreaObserver { safeInsets = $0 })
            .onChange(of: screen.size, initial: true) { _, size in
                motion.size = size
                safeInsets = WindowSafeAreaObserver.currentInsets()
            }
        }
        .ignoresSafeArea()
        .statusBarHidden(!chromeVisible)
        .persistentSystemOverlays(chromeVisible ? .automatic : .hidden)
        .environment(\.colorScheme, .dark)
        .onAppear {
            if startedWithVideo { orientation.enterVideoPortrait() }
            withAnimation(.easeOut(duration: 0.22)) { motion.presence = 1 }
        }
        .onChange(of: videoLocked) { _, locked in
            if locked, motion.drag == .pull, !motion.dismissing { motion.settle() }
        }
        .onChange(of: session.currentID) { oldID, _ in
            videoLocked = false
            if !motion.dismissing {
                motion.offset = .zero
                motion.drag = .none
            }
            let old = session.slides.first { $0.id == oldID }
            if let current = session.currentSlide, current.post.id != old?.post.id {
                showPostToast("已切换：\(current.post.displayTitle)")
            }
        }
        .onChange(of: session.loading) { _, loading in
            if loading == nil, waitingForNeighborLoad {
                waitingForNeighborLoad = false
                neighborLoadRevision += 1
            }
        }
        .task(id: "\(session.currentID)/\(isStrip)/\(neighborLoadRevision)") {
            guard !isStrip else { return }
            if session.loading != nil {
                waitingForNeighborLoad = true
                return
            }
            if currentIndex >= session.slides.count - 2 {
                await session.load(.next, imagesOnly: false, api: shelf.api)
            }
            if currentIndex <= 1 {
                await session.load(.previous, imagesOnly: false, api: shelf.api)
            }
        }
        .task(id: "\(session.currentID)/\(session.slides.count)/\(isStrip)") {
            guard !isStrip, session.slides.indices.contains(currentIndex) else { return }
            let current = currentIndex
            let end = min(session.slides.count, current + 3)
            let keepRefs = session.slides[max(0, current - 1)..<end].filter { $0.attachment.isImage }.compactMap(\.mediaRef)
            slideCache.cancelLoads(keeping: Set(keepRefs))
            let ahead = session.slides[(current + 1)..<end].filter { $0.attachment.isImage }.compactMap(\.mediaRef)
            if !ahead.isEmpty { await slideCache.prefetch(refs: ahead, api: shelf.api) }
        }
        .sheet(item: $downloadTargetPost) { target in
            PawchiveDownloadPreviewSheet(
                selections: [PawchiveDownloadSelection(service: target.service, creatorId: target.creatorId,
                                                       postId: target.postId, attachmentKeys: nil)],
                capabilities: capabilities
            ) { jobID in
                onSubmittedJob(jobID)
                dismissViewer()
            }
        }
        .alert(isStrip ? "跳转到指定图片" : "跳转到指定媒体", isPresented: $showingIndexInput) {
            TextField("1–\(displayedSlides.count)", text: $indexInputText)
                .keyboardType(.numberPad)
            Button("取消", role: .cancel) {}
            Button("跳转") {
                if let typed = Int(indexInputText.trimmingCharacters(in: .whitespacesAndNewlines)), !displayedSlides.isEmpty {
                    go(to: min(max(1, typed), displayedSlides.count) - 1, animated: false)
                }
            }
        } message: {
            Text("请输入 1 到 \(displayedSlides.count) 之间的序号。")
        }
        .onDisappear {
            orientation.restoreDefault()
            stripTask?.cancel()
            advanceTask?.cancel()
            toastTask?.cancel()
            slideCache.cancelLoads()
        }
    }

    @ViewBuilder
    private var readerContent: some View {
        if isStrip {
            let images = session.imageSlides
            ComicStrip(
                source: .pawchive(refs: images.compactMap(\.mediaRef)),
                api: shelf.api,
                dimensions: Array(repeating: nil, count: images.count),
                initial: currentIndex,
                jump: jump,
                jumpRevision: jumpRevision,
                itemSpacing: 4,
                hasMoreBottom: session.canLoadMoreImages,
                isLoadingBottom: session.loading == .next,
                bottomPullPrompt: session.nextImagePostTitle.map { "继续上拉加载下一帖：\($0)" } ?? "继续上拉加载下一帖",
                bottomPullReadyPrompt: session.nextImagePostTitle.map { "松手加载下一帖：\($0)" } ?? "松手加载下一帖",
                bottomLoadingPrompt: "正在加载下一帖图片…",
                bottomExhaustedPrompt: "已看完所有含图帖子",
                onPage: { index in
                    if images.indices.contains(index), images[index].id != session.currentID {
                        session.currentID = images[index].id
                    }
                },
                onTapChrome: toggleImageChrome,
                onPullBottomTrigger: { loadFromReader(.next) },
                onSwipeBack: dismissViewer
            )
            .ignoresSafeArea()
        } else {
            let slides = session.slides
            let index = Binding(
                get: { slides.firstIndex { $0.id == session.currentID } ?? 0 },
                set: { if slides.indices.contains($0) { session.currentID = slides[$0].id } }
            )
            HorizontalPager(ids: slides.map(\.id), index: index, accessibilityID: "pawchiveMediaPager",
                            scrollEnabled: !videoLocked) { idx in
                let slide = slides[idx]
                if slide.attachment.isVideo, let ref = slide.mediaRef {
                    videoPage(slide, ref: ref, canAdvance: idx + 1 < slides.count || session.canLoad(.next))
                } else {
                    PawchiveSlidePage(slide: slide, isCurrent: slide.id == session.currentID,
                                     api: shelf.api, cache: slideCache, toggleChrome: toggleImageChrome)
                }
            }
            .ignoresSafeArea()
        }
    }

    private func videoPage(_ slide: PawchiveMediaSlide, ref: String, canAdvance: Bool) -> some View {
        PlayerView(
            videoURL: shelf.api.pawchiveMediaPlaybackURL(ref: ref),
            title: slide.attachment.filename.isEmpty ? slide.post.displayTitle : slide.attachment.filename,
            artist: slide.post.creatorName,
            isActive: slide.id == session.currentID,
            positionText: slide.position,
            safeInsets: safeInsets,
            surfaceAccessibilityID: slide.id == session.currentID ? "pawchiveActiveVideo" : "pawchiveAdjacentVideo",
            onClose: dismissViewer,
            onChromeChange: { visible in
                if slide.id == session.currentID { videoChromeVisible = visible }
            },
            onLockChange: { locked in
                if slide.id == session.currentID { videoLocked = locked }
            },
            onVideoEnded: canAdvance ? { order in advanceAfterVideo(slide.id, order: order) } : nil
        )
        .environmentObject(shelf)
    }

    private var topOverlay: some View {
        VStack(spacing: 10) {
            if !currentIsVideo && imageChromeVisible {
                ReaderTopBar(pillText: pillText, safeInsets: safeInsets, onClose: dismissViewer) {
                    HStack(spacing: 8) {
                        if let post = session.currentSlide?.post {
                            Button { downloadTargetPost = post } label: {
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 40, height: 40)
                                    .background(ReaderChromeStyle.frostedCircle)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("下载当前帖子")
                            .accessibilityIdentifier("pawchive-reader-download-post")
                        }
                        ImageReadingModeMenu(readAsStrip: Binding(get: { isStrip }, set: setStripMode))
                    }
                }
                .transition(.opacity)
            }
            if let toastText {
                Text(toastText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(ReaderChromeStyle.frostedCapsule)
                    .padding(.top, !currentIsVideo && imageChromeVisible ? 0 : safeInsets.top + (chromeVisible ? 65 : 10))
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
            if !videoLocked, let direction = session.failedDirection,
               direction == .next ? currentIndex >= displayedSlides.count - 2 : currentIndex <= 1 {
                Button(direction == .next ? "重试加载下一帖" : "重试加载上一帖") {
                    loadFromReader(direction)
                }
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(ReaderChromeStyle.frostedCapsule)
                .padding(.top, toastText == nil && (currentIsVideo || !imageChromeVisible) ? safeInsets.top + 60 : 0)
            }
        }
    }

    @ViewBuilder
    private var imagePageBar: some View {
        if !currentIsVideo, imageChromeVisible, displayedSlides.count > 1 {
            ReaderPageBar(
                currentPage: currentIndex,
                count: displayedSlides.count,
                rightToLeft: false,
                safeInsets: safeInsets,
                scrubbingPage: $scrubbingIndex,
                onStep: { go(to: currentIndex + $0, animated: true) },
                onJump: { go(to: $0, animated: false) },
                onRequestInput: { activeIndex in
                    indexInputText = "\(activeIndex + 1)"
                    showingIndexInput = true
                }
            )
            .transition(.opacity)
        }
    }

    private func setStripMode(_ enabled: Bool) {
        stripTask?.cancel()
        stripOverride = enabled
        prefersStrip = enabled
        scrubbingIndex = nil
    }

    private func toggleImageChrome() {
        withAnimation(.easeInOut(duration: 0.2)) { imageChromeVisible.toggle() }
    }

    private func loadFromReader(_ direction: PawchiveMediaFeedSession.Direction) {
        guard session.loading == nil else { return }
        stripTask?.cancel()
        stripTask = Task { await session.load(direction, imagesOnly: isStrip, api: shelf.api) }
    }

    private func go(to index: Int, animated: Bool) {
        let slides = displayedSlides
        guard slides.indices.contains(index), slides[index].id != session.currentID else { return }
        if isStrip {
            session.currentID = slides[index].id
            jump = index
            jumpRevision += 1
        } else if animated {
            withAnimation(.easeInOut(duration: 0.25)) { session.currentID = slides[index].id }
        } else {
            session.currentID = slides[index].id
        }
    }

    private func advanceAfterVideo(_ id: String, order: VideoPlaybackOrder) {
        guard session.currentID == id, !videoLocked, motion.drag == .none, !motion.dismissing else { return }
        if order == .shuffle, let index = session.slides.indices.filter({ $0 != currentIndex }).randomElement() {
            go(to: index, animated: true)
        } else if order == .sequential {
            if session.slides.indices.contains(currentIndex + 1) {
                go(to: currentIndex + 1, animated: true)
            } else {
                advanceTask?.cancel()
                advanceTask = Task {
                    await session.load(.next, imagesOnly: false, api: shelf.api)
                    if !Task.isCancelled, session.currentID == id, !motion.dismissing {
                        go(to: currentIndex + 1, animated: true)
                    }
                }
            }
        }
    }

    private func dismissViewer() {
        motion.exit(towards: .trailing, close: finish)
    }

    private func finish() {
        guard let post = session.currentSlide?.post else { return }
        onClose(post, session.context(for: post))
    }

    private func showPostToast(_ text: String) {
        toastTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) { toastText = text }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) { toastText = nil }
        }
    }
}

private struct PawchiveSlidePage: View {
    let slide: PawchiveMediaSlide
    let isCurrent: Bool
    let api: API
    @ObservedObject var cache: PawchiveSlideImageCache
    let toggleChrome: () -> Void

    @State private var loaded: UIImage?
    @State private var error: String?
    @State private var retryTick = 0

    private var image: UIImage? {
        if let loaded { return loaded }
        if let ref = slide.mediaRef { return cache.cached(ref: ref) }
        return nil
    }

    var body: some View {
        ZStack {
            Color.black
            if let image {
                ZoomCanvas(
                    image: image,
                    canTurn: false,
                    rightToLeft: false,
                    isCurrent: isCurrent,
                    move: { _ in },
                    toggleChrome: toggleChrome,
                    onZoomChange: nil
                )
                .accessibilityLabel(slide.attachment.filename)
                .accessibilityIdentifier(isCurrent ? "readerImage" : "readerImage-\(slide.id)")
            } else if let error {
                RetryView(message: error) { retryTick += 1 }
                    .environment(\.colorScheme, .dark)
            } else {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggleChrome)
                    .overlay { ProgressView().tint(.white) }
            }
        }
        .ignoresSafeArea()
        .onDisappear { loaded = nil }
        .task(id: "\(slide.id)/\(retryTick)") {
            guard image == nil, let ref = slide.mediaRef else { return }
            error = nil
            do {
                let decoded = try await cache.image(ref: ref, api: api)
                try Task.checkCancellation()
                loaded = decoded
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
    }
}
