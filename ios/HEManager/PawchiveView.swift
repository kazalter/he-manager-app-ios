import AVKit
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
    @State private var directoryPage = 0
    @State private var directoryTotal = 0
    @State private var directoryHasMore = false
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
                    .background(Color(.systemGroupedBackground))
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
                .background(Color(.systemGroupedBackground))
            case .failed(let message):
                RetryView(message: message) { reloadTick += 1 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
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
                await loadDirectory(reset: true)
            }
        }
    }

    private var enabledContent: some View {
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
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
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
        .background(Color(.systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .refreshable {
            await refreshCurrentTab()
        }
    }

    private var tabSelector: some View {
        HStack(spacing: 6) {
            ForEach(PawchiveTab.allCases) { tab in
                let active = selectedTab == tab
                Button {
                    selectedTab = tab
                    if tab == .search && !directoryLoadedOnce && !directoryLoading {
                        Task { await loadDirectory(reset: true) }
                    }
                } label: {
                    Text(tabLabel(tab))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .foregroundStyle(active ? Color.white : .primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            active ? Color.heAccent : Color(.secondarySystemGroupedBackground),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier(tab.accessibilityID)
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
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("作者名、ID 或粘贴主页链接", text: $searchDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .focused($searchFocused)
                        .onSubmit { submitCreatorSearch() }
                        .accessibilityIdentifier("pawchive-search")
                    if !searchDraft.isEmpty {
                        Button {
                            searchDraft = ""
                            committedQuery = ""
                            if selectedSort == .relevance { selectedSort = .popular }
                            Task { await loadDirectory(reset: true) }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("清除搜索")
                    }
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
                        Task { await loadDirectory(reset: true) }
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
                        Task { await loadDirectory(reset: true) }
                    }
                }
                .labelsHidden()
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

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
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        if !directoryPopularityAvailable && !directoryItems.isEmpty {
            Text("来源暂未提供收藏人数，当前按最近更新排序。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(directorySectionTitle).font(.headline)
                Spacer()
                DisplayModeMenu(mode: $creatorsDisplayMode, accessibilityID: "pawchive-creators-display-mode")
            }

            if let directoryError, directoryItems.isEmpty {
                RetryView(message: directoryError) { Task { await loadDirectory(reset: true) } }
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            } else if directoryLoading && directoryItems.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取作者目录…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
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
                    RetryView(message: directoryError) { Task { await loadDirectory(reset: false) } }
                        .frame(maxWidth: .infinity)
                } else if directoryLoading {
                    ProgressView("载入更多作者…")
                        .frame(maxWidth: .infinity)
                        .padding()
                } else if directoryHasMore {
                    Button("载入更多") {
                        Task { await loadDirectory(reset: false) }
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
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
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("HE Manager 本地收藏").font(.headline)
                Spacer()
                DisplayModeMenu(mode: $creatorsDisplayMode, accessibilityID: "pawchive-creators-display-mode")
            }

            if let error = store.localFavoritesError {
                RetryView(message: error) { Task { await store.refreshLocalFavorites(api: shelf.api) } }
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            } else if store.localFavoritesLoading && store.localFavorites.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("读取本地收藏…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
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
            HStack {
                Text("Pawchive 账号收藏").font(.headline)
                Spacer()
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
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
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
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            } else if store.accountFavoritesLoading && store.accountFavorites.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("同步账号收藏…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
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
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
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
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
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
        Task { await loadDirectory(reset: true) }
    }

    @MainActor
    private func loadDirectory(reset: Bool) async {
        if !reset && directoryLoading { return }
        let requestID = UUID()
        directoryGeneration = requestID
        let targetPage = reset ? 1 : directoryPage + 1
        if reset {
            directoryError = nil
        }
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
            if reset {
                directoryItems = page.items
            } else {
                var seen = Set(directoryItems.map(\.id))
                directoryItems += page.items.filter { seen.insert($0.id).inserted }
            }
            directoryPage = page.page
            directoryTotal = page.total
            directoryHasMore = page.hasMore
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
            await loadDirectory(reset: true)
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
                    Text(creator.serviceTitle)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.heAccent.opacity(0.14), in: Capsule())
                        .foregroundStyle(Color.heAccent)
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
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.8), lineWidth: 1.5))
                    .padding(6)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 4) {
                Text(creator.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(creator.serviceTitle)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.heAccent.opacity(0.14), in: Capsule())
                        .foregroundStyle(Color.heAccent)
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
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(RoundedRectangle(cornerRadius: 12))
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
    @State private var nextCursor: String?
    @State private var hasMore = false
    @State private var warnings: [String] = []
    @State private var loading = false
    @State private var loadingMore = false
    @State private var loadError: String?
    @State private var generation = UUID()

    @State private var selecting = false
    @State private var selectedPostIDs: Set<String> = []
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

    private var selectedPosts: [PawchivePost] {
        posts.filter { selectedPostIDs.contains($0.id) }
    }

    private var postFeedContext: PawchivePostFeedContext {
        PawchivePostFeedContext(
            creator: activeCreator,
            query: appliedQuery,
            tag: appliedTag,
            mediaFilter: mediaFilter,
            initialPosts: posts,
            initialNextCursor: nextCursor,
            initialHasMore: hasMore
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                creatorHeader
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    .clipShape(RoundedRectangle(cornerRadius: 14))

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        TextField("搜索作者帖子（至少 3 字符）", text: $searchDraft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .focused($fieldFocused)
                            .onSubmit { applyPostSearch() }
                        if !searchDraft.isEmpty {
                            Button {
                                searchDraft = ""
                                appliedQuery = ""
                                validationMessage = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("清除帖子搜索")
                        }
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
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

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
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(posts.isEmpty ? "作者作品" : "作者作品（已载入 \(posts.count) 篇）")
                            .font(.headline)
                        Spacer()
                        DisplayModeMenu(mode: $postsDisplayMode, accessibilityID: "pawchive-posts-display-mode")
                    }

                    if let loadError, posts.isEmpty {
                        RetryView(message: loadError) { Task { await loadPosts(reset: true) } }
                            .padding()
                            .frame(maxWidth: .infinity)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                    } else if loading && posts.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在读取作者作品…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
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
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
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
                            RetryView(message: loadError) { Task { await loadPosts(reset: false) } }
                                .frame(maxWidth: .infinity)
                        } else if loadingMore {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("载入更多帖子…")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding()
                        } else if hasMore, nextCursor != nil {
                            Button("载入更多") {
                                Task { await loadPosts(reset: false) }
                            }
                            .buttonStyle(.bordered)
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("pawchive-load-more-posts")
                        }
                    }
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(activeCreator.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !posts.isEmpty {
                    Button(selecting ? "完成" : "选择") {
                        selecting.toggle()
                        selectedPostIDs.removeAll()
                    }
                    .accessibilityIdentifier("pawchive-select-posts")
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if selecting {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("已选 \(selectedPostIDs.count) / \(Self.maxSelections) 篇帖子")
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
                    .disabled(selectedPostIDs.isEmpty)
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
                    selectedPostIDs.removeAll()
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
            await loadPosts(reset: true)
        }
        .refreshable {
            await loadPosts(reset: true)
        }
    }

    @ViewBuilder
    private func postListItem(_ post: PawchivePost) -> some View {
        if selecting {
            Button {
                togglePostSelection(post)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: selectedPostIDs.contains(post.id) ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(Color.heAccent)
                        .accessibilityHidden(true)
                    PawchivePostRow(post: post)
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selectedPostIDs.contains(post.id) ? .isSelected : [])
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
                    selectionState: selectedPostIDs.contains(post.id)
                )
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selectedPostIDs.contains(post.id) ? .isSelected : [])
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
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.7), lineWidth: 1.5))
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
        if selectedPostIDs.contains(post.id) {
            selectedPostIDs.remove(post.id)
        } else if selectedPostIDs.count < Self.maxSelections {
            selectedPostIDs.insert(post.id)
        }
    }

    @MainActor
    private func loadPosts(reset: Bool) async {
        if reset {
            loading = true
            loadError = nil
        } else {
            guard hasMore, let cursor = nextCursor, !cursor.isEmpty, !loadingMore else { return }
            loadingMore = true
            loadError = nil
        }
        let requestID = UUID()
        generation = requestID
        let cursorToSend = reset ? "" : (nextCursor ?? "")
        defer {
            if generation == requestID {
                loading = false
                loadingMore = false
            }
        }
        do {
            let page = try await shelf.api.pawchivePosts(
                query: appliedQuery,
                service: creator.service,
                creatorId: creator.creatorId,
                tag: appliedTag,
                mediaType: mediaFilter,
                cursor: cursorToSend
            )
            try Task.checkCancellation()
            guard generation == requestID else { return }
            if reset {
                posts = page.items
                selectedPostIDs.removeAll()
            } else {
                var existing = Set(posts.map(\.id))
                posts += page.items.filter { existing.insert($0.id).inserted }
            }
            nextCursor = page.nextCursor
            hasMore = page.hasMore
            warnings = page.warnings ?? []
            loadError = nil
        } catch {
            guard generation == requestID, !Task.isCancelled else { return }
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
                .clipShape(RoundedRectangle(cornerRadius: 8))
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
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .contentShape(RoundedRectangle(cornerRadius: 10))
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
    let initialNextCursor: String?
    let initialHasMore: Bool
}

struct PawchivePostDetailView: View {
    let post: PawchivePost
    @ObservedObject var store: PawchiveStore
    var feedContext: PawchivePostFeedContext? = nil
    @EnvironmentObject private var shelf: Shelf

    @State private var detail: PawchivePost?
    @State private var loading = false
    @State private var error: String?
    @State private var selectedAttachmentKeys: Set<String> = []
    @State private var imagePreviewAttachment: PawchiveAttachment?
    @State private var videoPreviewAttachment: PawchiveAttachment?
    @State private var previewSelections: [PawchiveDownloadSelection]?
    @State private var pendingJobID: String?
    @State private var submittedJobID: String?

    private var activePost: PawchivePost { detail ?? post }
    private var attachments: [PawchiveAttachment] { detail?.attachments ?? post.attachments ?? [] }
    private var playableAttachments: [PawchiveAttachment] { attachments.filter(\.isPlayable) }
    private var playableImageAttachments: [PawchiveAttachment] {
        attachments.filter { $0.isPlayable && $0.isImage && ($0.streamRef ?? $0.previewRef) != nil }
    }

    var body: some View {
        List {
            Section {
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
            }

            Section {
                if loading && attachments.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在读取帖子附件…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if let error, attachments.isEmpty {
                    RetryView(message: error) { Task { await loadDetail() } }
                } else if attachments.isEmpty {
                    ContentUnavailableView(
                        "此帖子暂无附件",
                        systemImage: "photo.on.rectangle.angled",
                        description: Text("没有可预览或可下载的图片与视频附件。")
                    )
                } else {
                    ForEach(attachments) { attachment in
                        attachmentRow(attachment)
                    }
                }
            } header: {
                HStack {
                    Text("附件（\(attachments.count)）")
                    Spacer()
                    if let firstImage = playableImageAttachments.first {
                        Button("沉浸看图") {
                            imagePreviewAttachment = firstImage
                        }
                        .font(.caption.weight(.semibold))
                        .accessibilityIdentifier("pawchive-open-image-reader")
                    }
                    if !playableAttachments.isEmpty {
                        Button(selectedAttachmentKeys.count == playableAttachments.count ? "取消全选" : "全选可下载") {
                            if selectedAttachmentKeys.count == playableAttachments.count {
                                selectedAttachmentKeys.removeAll()
                            } else {
                                selectedAttachmentKeys = Set(playableAttachments.map(\.attachmentKey))
                            }
                        }
                        .font(.caption)
                    }
                }
            }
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
                .background(.regularMaterial)
            }
        }
        .fullScreenCover(item: $imagePreviewAttachment) { attachment in
            PawchiveImageReaderView(
                initialPost: activePost,
                initialAttachment: attachment,
                feedContext: feedContext,
                capabilities: store.capabilities
            ) { jobID in
                pendingJobID = jobID
            }
            .onDisappear {
                if let jobID = pendingJobID {
                    pendingJobID = nil
                    submittedJobID = jobID
                }
            }
        }
        .fullScreenCover(item: $videoPreviewAttachment) { attachment in
            PawchiveVideoPreviewSheet(attachment: attachment, postTitle: activePost.displayTitle)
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
            await loadDetail()
        }
        .refreshable {
            await loadDetail()
        }
    }

    private func attachmentRow(_ attachment: PawchiveAttachment) -> some View {
        HStack(spacing: 12) {
            Button {
                openPreview(for: attachment)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        PawchiveMediaThumbnail(
                            ref: attachment.previewRef ?? (attachment.isImage ? attachment.streamRef : nil),
                            placeholderIcon: attachment.typeIcon
                        )
                        if attachment.isVideo {
                            Image(systemName: "play.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.white)
                                .shadow(radius: 3)
                        }
                    }
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(attachment.filename)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        HStack(spacing: 6) {
                            Label(attachment.typeLabel, systemImage: attachment.typeIcon)
                                .font(.caption)
                                .foregroundStyle(attachment.isPlayable ? Color.heAccent : .secondary)
                            if attachment.isPlayable {
                                Text(attachment.isVideo ? "点击播放" : "点击放大")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("暂不支持下载")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)
            .disabled(!attachment.isPlayable)

            if attachment.isPlayable {
                let checked = selectedAttachmentKeys.contains(attachment.attachmentKey)
                Button {
                    if checked { selectedAttachmentKeys.remove(attachment.attachmentKey) }
                    else { selectedAttachmentKeys.insert(attachment.attachmentKey) }
                } label: {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(checked ? Color.heAccent : .secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(checked ? "取消选择附件 \(attachment.filename)" : "选择附件 \(attachment.filename)")
            }
        }
        .padding(.vertical, 2)
    }

    private func openPreview(for attachment: PawchiveAttachment) {
        guard attachment.isPlayable else { return }
        if attachment.isImage {
            imagePreviewAttachment = attachment
        } else if attachment.isVideo {
            videoPreviewAttachment = attachment
        }
    }

    @MainActor
    private func loadDetail() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let loaded = try await shelf.api.pawchivePostDetail(
                service: post.service,
                creatorId: post.creatorId,
                postId: post.postId
            )
            try Task.checkCancellation()
            detail = loaded
        } catch {
            if !Task.isCancelled {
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
        .clipShape(RoundedRectangle(cornerRadius: 10))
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

private struct PawchiveImageSlide: Identifiable, Hashable {
    let post: PawchivePost
    let attachment: PawchiveAttachment
    let imageIndexInPost: Int
    let postImageCount: Int

    var id: String { "\(post.id):\(attachment.attachmentKey)" }
    var mediaRef: String? { attachment.streamRef ?? attachment.previewRef }
}

@MainActor
private final class PawchiveImageFeedSession: ObservableObject {
    @Published var slides: [PawchiveImageSlide]
    @Published var currentIndex: Int
    @Published var loadingNextPost = false
    @Published private(set) var hasMorePosts: Bool
    @Published private(set) var nextPostCandidateTitle: String?

    private var posts: [PawchivePost]
    private var scannedUpToPostIndex: Int
    private var loadedPostKeys: Set<String>
    private var detailCache: [String: PawchivePost] = [:]
    private var nextCursor: String?
    private var feedHasMore: Bool
    private let feedContext: PawchivePostFeedContext?

    init(initialPost: PawchivePost, initialAttachment: PawchiveAttachment, feedContext: PawchivePostFeedContext?) {
        let initialSlides = Self.makeSlides(for: initialPost)
        let startIdx = initialSlides.firstIndex(where: { $0.attachment.attachmentKey == initialAttachment.attachmentKey }) ?? 0
        self.slides = initialSlides
        self.currentIndex = startIdx
        self.loadedPostKeys = [initialPost.id]
        self.detailCache[initialPost.id] = initialPost
        self.feedContext = feedContext
        self.hasMorePosts = false

        if let feedContext {
            var basePosts = feedContext.initialPosts
            if !basePosts.contains(where: { $0.id == initialPost.id }) {
                basePosts.insert(initialPost, at: 0)
            }
            self.posts = basePosts
            self.scannedUpToPostIndex = basePosts.firstIndex(where: { $0.id == initialPost.id }) ?? 0
            self.nextCursor = feedContext.initialNextCursor
            self.feedHasMore = feedContext.initialHasMore
        } else {
            self.posts = [initialPost]
            self.scannedUpToPostIndex = 0
            self.nextCursor = nil
            self.feedHasMore = false
        }
        refreshUpcomingMetadata()
    }

    var currentSlide: PawchiveImageSlide? {
        guard slides.indices.contains(currentIndex) else { return nil }
        return slides[currentIndex]
    }

    @discardableResult
    func loadNextImagePost(api: API) async -> PawchivePost? {
        guard !loadingNextPost, hasMorePosts else { return nil }
        loadingNextPost = true
        defer {
            loadingNextPost = false
            refreshUpcomingMetadata()
        }

        var cursorIndex = scannedUpToPostIndex + 1
        while true {
            if cursorIndex >= posts.count {
                guard await fetchMoreCreatorPosts(api: api) else {
                    break
                }
            }
            while cursorIndex < posts.count {
                let candidate = posts[cursorIndex]
                if loadedPostKeys.contains(candidate.id) {
                    scannedUpToPostIndex = cursorIndex
                    cursorIndex += 1
                    continue
                }
                if let knownCount = candidate.imageCount, knownCount == 0 {
                    scannedUpToPostIndex = cursorIndex
                    cursorIndex += 1
                    continue
                }

                let detailed: PawchivePost
                if let existing = candidate.attachments, !existing.isEmpty {
                    detailed = candidate
                } else if let cached = detailCache[candidate.id] {
                    detailed = cached
                } else {
                    do {
                        let fetched = try await api.pawchivePostDetail(
                            service: candidate.service,
                            creatorId: candidate.creatorId,
                            postId: candidate.postId
                        )
                        try Task.checkCancellation()
                        detailCache[candidate.id] = fetched
                        detailed = fetched
                    } catch {
                        return nil
                    }
                }

                scannedUpToPostIndex = cursorIndex
                cursorIndex += 1

                let newSlides = Self.makeSlides(for: detailed)
                guard !newSlides.isEmpty else { continue }

                loadedPostKeys.insert(detailed.id)
                slides.append(contentsOf: newSlides)
                return detailed
            }
        }
        return nil
    }

    private func fetchMoreCreatorPosts(api: API) async -> Bool {
        guard let feedContext, feedHasMore, let cursor = nextCursor, !cursor.isEmpty else {
            feedHasMore = false
            return false
        }
        do {
            let page = try await api.pawchivePosts(
                query: feedContext.query,
                service: feedContext.creator.service,
                creatorId: feedContext.creator.creatorId,
                tag: feedContext.tag,
                mediaType: feedContext.mediaFilter,
                cursor: cursor
            )
            try Task.checkCancellation()
            var existingIDs = Set(posts.map(\.id))
            let added = page.items.filter { existingIDs.insert($0.id).inserted }
            posts.append(contentsOf: added)
            nextCursor = page.nextCursor
            feedHasMore = page.hasMore && !(page.nextCursor?.isEmpty ?? true)
            return !added.isEmpty
        } catch {
            return false
        }
    }

    private func refreshUpcomingMetadata() {
        if scannedUpToPostIndex + 1 < posts.count {
            for idx in (scannedUpToPostIndex + 1)..<posts.count {
                let candidate = posts[idx]
                if loadedPostKeys.contains(candidate.id) { continue }
                if let knownCount = candidate.imageCount, knownCount == 0 { continue }
                if let attachments = candidate.attachments,
                   !attachments.isEmpty,
                   !attachments.contains(where: { $0.isPlayable && $0.isImage && ($0.streamRef ?? $0.previewRef) != nil }) {
                    continue
                }
                nextPostCandidateTitle = candidate.displayTitle
                hasMorePosts = true
                return
            }
        }
        nextPostCandidateTitle = nil
        hasMorePosts = feedContext != nil && feedHasMore && !(nextCursor?.isEmpty ?? true)
    }

    private static func makeSlides(for post: PawchivePost) -> [PawchiveImageSlide] {
        let images = (post.attachments ?? []).filter {
            $0.isPlayable && $0.isImage && ($0.streamRef ?? $0.previewRef) != nil
        }
        return images.enumerated().map { idx, attachment in
            PawchiveImageSlide(
                post: post,
                attachment: attachment,
                imageIndexInPost: idx,
                postImageCount: images.count
            )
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

private struct PawchiveImageReaderView: View {
    let capabilities: PawchiveCapabilities?
    let onSubmittedJob: (String) -> Void

    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @AppStorage("pawchiveImageReadAsStrip") private var readAsStrip = false
    @StateObject private var session: PawchiveImageFeedSession
    @StateObject private var slideCache = PawchiveSlideImageCache()

    @State private var chromeVisible = false
    @State private var safeInsets = WindowSafeAreaObserver.currentInsets()
    @State private var jump: Int
    @State private var jumpRevision = 0
    @State private var scrubbingIndex: Double?
    @State private var showingIndexInput = false
    @State private var indexInputText = ""
    @State private var downloadTargetPost: PawchivePost?
    @State private var lastObservedPostID: String
    @State private var toastText: String?
    @State private var toastTask: Task<Void, Never>?

    init(
        initialPost: PawchivePost,
        initialAttachment: PawchiveAttachment,
        feedContext: PawchivePostFeedContext?,
        capabilities: PawchiveCapabilities?,
        onSubmittedJob: @escaping (String) -> Void
    ) {
        let initialSession = PawchiveImageFeedSession(
            initialPost: initialPost,
            initialAttachment: initialAttachment,
            feedContext: feedContext
        )
        _session = StateObject(wrappedValue: initialSession)
        _jump = State(initialValue: initialSession.currentIndex)
        _lastObservedPostID = State(initialValue: initialPost.id)
        self.capabilities = capabilities
        self.onSubmittedJob = onSubmittedJob
    }

    private var pillText: String? {
        guard let slide = session.currentSlide else { return nil }
        return "\(slide.imageIndexInPost + 1) / \(slide.postImageCount) · \(slide.post.displayTitle)"
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if readAsStrip {
                ComicStrip(
                    source: .pawchive(refs: session.slides.compactMap(\.mediaRef)),
                    api: shelf.api,
                    dimensions: Array(repeating: nil, count: session.slides.count),
                    initial: session.currentIndex,
                    jump: jump,
                    jumpRevision: jumpRevision,
                    itemSpacing: 4,
                    hasMoreBottom: session.hasMorePosts,
                    isLoadingBottom: session.loadingNextPost,
                    bottomPullPrompt: session.nextPostCandidateTitle.map { "继续上拉加载下一帖：\($0)" } ?? "继续上拉加载下一帖",
                    bottomPullReadyPrompt: session.nextPostCandidateTitle.map { "松手加载下一帖：\($0)" } ?? "松手加载下一帖",
                    bottomLoadingPrompt: "正在加载下一帖图片…",
                    bottomExhaustedPrompt: session.slides.isEmpty ? nil : "已看完所有含图帖子",
                    onPage: { current in
                        if session.slides.indices.contains(current), session.currentIndex != current {
                            session.currentIndex = current
                        }
                    },
                    onTapChrome: toggleChrome,
                    onPullBottomTrigger: {
                        Task { await session.loadNextImagePost(api: shelf.api) }
                    }
                )
                .ignoresSafeArea()
            } else if !session.slides.isEmpty {
                HorizontalPager(ids: session.slides.map(\.id), index: $session.currentIndex, accessibilityID: "pawchiveImagePager") { idx in
                    let slide = session.slides[idx]
                    PawchiveSlidePage(
                        slide: slide,
                        isCurrent: idx == session.currentIndex,
                        api: shelf.api,
                        cache: slideCache,
                        toggleChrome: toggleChrome
                    )
                }
                .ignoresSafeArea()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowSafeAreaObserver { safeInsets = $0 })
        .overlay(alignment: .top) {
            VStack(spacing: 10) {
                if chromeVisible {
                    ReaderTopBar(
                        pillText: pillText,
                        safeInsets: safeInsets,
                        onClose: { dismiss() }
                    ) {
                        HStack(spacing: 8) {
                            if let activePost = session.currentSlide?.post {
                                Button {
                                    downloadTargetPost = activePost
                                } label: {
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
                            ImageReadingModeMenu(readAsStrip: $readAsStrip)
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
                        .padding(.top, chromeVisible ? 0 : safeInsets.top + 10)
                        .transition(.opacity)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if chromeVisible, session.slides.count > 1 {
                ReaderPageBar(
                    currentPage: min(session.currentIndex, session.slides.count - 1),
                    count: session.slides.count,
                    rightToLeft: false,
                    safeInsets: safeInsets,
                    scrubbingPage: $scrubbingIndex,
                    onStep: { go(session.currentIndex + $0, animated: true) },
                    onJump: { go($0, animated: false) },
                    onRequestInput: { activeIndex in
                        indexInputText = "\(activeIndex + 1)"
                        showingIndexInput = true
                    }
                )
                .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .statusBarHidden(!chromeVisible)
        .persistentSystemOverlays(chromeVisible ? .automatic : .hidden)
        .environment(\.colorScheme, .dark)
        .sheet(item: $downloadTargetPost) { target in
            PawchiveDownloadPreviewSheet(
                selections: [
                    PawchiveDownloadSelection(
                        service: target.service,
                        creatorId: target.creatorId,
                        postId: target.postId,
                        attachmentKeys: nil
                    )
                ],
                capabilities: capabilities
            ) { jobID in
                onSubmittedJob(jobID)
                dismiss()
            }
        }
        .alert("跳转到指定图片", isPresented: $showingIndexInput) {
            TextField("1–\(session.slides.count)", text: $indexInputText)
                .keyboardType(.numberPad)
            Button("取消", role: .cancel) {}
            Button("跳转") {
                if let typed = Int(indexInputText.trimmingCharacters(in: .whitespacesAndNewlines)), !session.slides.isEmpty {
                    go(min(max(0, typed - 1), session.slides.count - 1), animated: false)
                }
            }
        } message: {
            Text("请输入 1 到 \(session.slides.count) 之间的序号。")
        }
        .onChange(of: readAsStrip) { _, isStrip in
            if isStrip {
                jump = session.currentIndex
                jumpRevision += 1
            }
        }
        .onChange(of: session.currentIndex) { _, newIdx in
            guard session.slides.indices.contains(newIdx) else { return }
            let post = session.slides[newIdx].post
            if post.id != lastObservedPostID {
                lastObservedPostID = post.id
                showPostToast("已切换：\(post.displayTitle)")
            }
        }
        .task(id: "\(session.currentIndex)/\(session.slides.count)/\(readAsStrip)") {
            guard !readAsStrip else { return }
            if session.currentIndex >= session.slides.count - 2 && session.hasMorePosts && !session.loadingNextPost {
                await session.loadNextImagePost(api: shelf.api)
            }
            let keepRefs = Set(
                (max(0, session.currentIndex - 1)...min(max(0, session.slides.count - 1), session.currentIndex + 2))
                    .compactMap { session.slides[$0].mediaRef }
            )
            slideCache.cancelLoads(keeping: keepRefs)
            let aheadIndices = (session.currentIndex + 1)...min(max(0, session.slides.count - 1), session.currentIndex + 2)
            let prefetchRefs = aheadIndices.compactMap { idx -> String? in
                guard session.slides.indices.contains(idx) else { return nil }
                return session.slides[idx].mediaRef
            }
            if !prefetchRefs.isEmpty {
                await slideCache.prefetch(refs: prefetchRefs, api: shelf.api)
            }
        }
        .onDisappear {
            toastTask?.cancel()
            slideCache.cancelLoads()
        }
    }

    private func toggleChrome() {
        withAnimation(.easeInOut(duration: 0.2)) {
            chromeVisible.toggle()
        }
    }

    private func go(_ target: Int, animated: Bool) {
        guard session.slides.indices.contains(target), target != session.currentIndex else { return }
        if readAsStrip {
            session.currentIndex = target
            jump = target
            jumpRevision += 1
        } else if animated {
            withAnimation(.easeInOut(duration: 0.25)) {
                session.currentIndex = target
            }
        } else {
            session.currentIndex = target
        }
    }

    private func showPostToast(_ text: String) {
        toastTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            toastText = text
        }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.25)) {
                    toastText = nil
                }
            }
        }
    }
}

private struct PawchiveSlidePage: View {
    let slide: PawchiveImageSlide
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

private struct PawchiveVideoPreviewSheet: View {
    let attachment: PawchiveAttachment
    let postTitle: String
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let error {
                    VStack(spacing: 12) {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.85))
                            .multilineTextAlignment(.center)
                        Button("关闭") { dismiss() }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding()
                } else if let player {
                    VideoPlayer(player: player)
                        .ignoresSafeArea(edges: .bottom)
                } else {
                    ProgressView("准备视频播放…")
                        .tint(.white)
                        .foregroundStyle(.white)
                }
            }
            .navigationTitle(attachment.filename.isEmpty ? postTitle : attachment.filename)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .onAppear { startPlayback() }
        .onDisappear { stopPlayback() }
    }

    private func startPlayback() {
        guard let ref = attachment.streamRef else {
            error = "视频播放引用不可用。"
            return
        }
        let url = shelf.api.pawchiveMediaPlaybackURL(ref: ref)
        DispatchQueue.global(qos: .userInitiated).async {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .moviePlayback)
            try? session.setActive(true)
        }
        let newPlayer = AVPlayer(url: url)
        player = newPlayer
        newPlayer.play()
    }

    private func stopPlayback() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}
