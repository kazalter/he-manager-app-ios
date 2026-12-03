import SwiftUI
import UniformTypeIdentifiers

// MARK: - X Source Main View

struct XSourceView: View {
    private struct PostQuery: Equatable {
        let sourceID: Int?
        let status: XPostStatusFilter
        let reload: Int
    }

    private struct JobNavTarget: Hashable {
        let jobID: String
        let sourceName: String
    }

    @EnvironmentObject private var shelf: Shelf
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage("xPostsDisplayMode") private var postsDisplayMode: CollectionDisplayMode = .list

    @State private var sources: [XImportSource] = []
    @State private var sourceID: Int?
    @State private var stats: XImportStats?
    @State private var loaded = false
    @State private var sourceProblem: String?

    @State private var posts: [XPost] = []
    @State private var totalPostsCount: Int?
    @State private var nextOffset = 0
    @State private var hasMore = false
    @State private var statusFilter: XPostStatusFilter = .all
    @State private var search = ""
    @State private var reloadToken = 0
    @State private var loadingPosts = false
    @State private var postsProblem: String?

    @State private var syncJob: XSyncJob?
    @State private var importJob: XImportJob?
    @State private var lastCompletedPostsCount = 0

    @State private var selecting = false
    @State private var selectedPostIDs: Set<Int> = []
    @State private var showingSettings = false
    @State private var showingAddSource = false
    @State private var showingArchivePicker = false
    @State private var uploadingArchive = false
    @State private var uploadResult: XImportArchiveUploadResponse?

    @State private var importSheetMode: XImportStartMode?
    @State private var actionBusy = false
    @State private var actionError: String?

    @State private var openedPost: XPost?
    @State private var openedJob: JobNavTarget?
    @FocusState private var searching: Bool

    private var source: XImportSource? {
        sources.first { $0.id == sourceID }
    }

    private var postQuery: PostQuery {
        PostQuery(sourceID: sourceID, status: statusFilter, reload: reloadToken)
    }

    private var filteredPosts: [XPost] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return posts }
        return posts.filter { $0.matches(search: needle) }
    }

    private var pollingSyncJobID: String? {
        guard scenePhase == .active, let syncJob, syncJob.needsPolling else { return nil }
        return syncJob.jobId
    }

    private var pollingImportJobID: String? {
        guard scenePhase == .active, let importJob, importJob.needsPolling else { return nil }
        return importJob.jobId
    }

    private var selectedPosts: [XPost] {
        posts.filter { selectedPostIDs.contains($0.id) }
    }

    var body: some View {
        List {
            if let sourceProblem {
                Section {
                    RetryView(message: sourceProblem) {
                        Task { await loadSourcesAndJobs() }
                    }
                }
            }

            if let source {
                sourceOverviewSection(source)

                if let actionError {
                    Section {
                        HStack(alignment: .top, spacing: 10) {
                            Label(actionError, systemImage: "exclamationmark.circle")
                                .font(.footnote)
                                .foregroundStyle(.red)
                            Spacer(minLength: 4)
                            Button {
                                self.actionError = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("关闭错误提示")
                        }
                    }
                }

                if let syncJob {
                    activeSyncSection(syncJob, source: source)
                }

                if let importJob {
                    activeImportSection(importJob, source: source)
                }

                if let uploadResult {
                    Section {
                        HStack(alignment: .top, spacing: 10) {
                            Label(
                                "归档 \(uploadResult.archiveName)：解析 \(uploadResult.parsed) 条，新增 \(uploadResult.newPosts)，已存在 \(uploadResult.existingPosts)",
                                systemImage: "checkmark.circle.fill"
                            )
                            .font(.footnote)
                            .foregroundStyle(.green)
                            Spacer(minLength: 4)
                            Button {
                                self.uploadResult = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("关闭归档提示")
                        }
                    }
                }

                quickActionsSection(source)
                postsSection(source)
            } else if loaded, sourceProblem == nil {
                ContentUnavailableView {
                    Label("尚未配置 X 来源", systemImage: "tray")
                } description: {
                    Text("配置下载目录或保存 Cookie 后，即可同步收藏或导入 X 数据归档。")
                } actions: {
                    Button("配置来源") { showingAddSource = true }
                        .buttonStyle(.borderedProminent)
                }
                .listRowBackground(Color.clear)
            } else if sourceProblem == nil {
                ProgressView("读取 X 来源")
            }
        }
        .accessibilityIdentifier("x-source-view")
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("X")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { sourceToolbar }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if selecting, let source {
                XSelectionActionBar(
                    selectedCount: selectedPostIDs.count,
                    directory: source.downloadRootPath
                ) {
                    importSheetMode = inferredSelectionMode()
                }
            }
        }
        .navigationDestination(item: $openedJob) { target in
            XImportJobDetailView(jobID: target.jobID, sourceName: target.sourceName)
        }
        .navigationDestination(item: $openedPost) { post in
            XPostDetailView(post: post, source: source, stats: stats) { updatedSource, startedJob in
                applyUpdatedSource(updatedSource)
                importJob = startedJob
                lastCompletedPostsCount = startedJob.completedPosts
                XJobHistoryStore.recordImportJob(startedJob, sourceName: updatedSource.name, for: shelf.api)
            }
        }
        .sheet(isPresented: $showingSettings) {
            XSourceSettingsView(source: source, onSave: applyUpdatedSource)
        }
        .sheet(isPresented: $showingAddSource) {
            XSourceSettingsView(source: nil, onSave: applyUpdatedSource)
        }
        .sheet(item: $importSheetMode) { mode in
            if let source {
                XImportConfirmationSheet(
                    source: source,
                    stats: stats,
                    initialMode: mode,
                    selectedCount: selecting ? selectedPostIDs.count : nil
                ) { updatedSource, startedJob in
                    applyUpdatedSource(updatedSource)
                    importJob = startedJob
                    lastCompletedPostsCount = startedJob.completedPosts
                    XJobHistoryStore.recordImportJob(startedJob, sourceName: updatedSource.name, for: shelf.api)
                    selecting = false
                    selectedPostIDs.removeAll()
                    openedJob = JobNavTarget(jobID: startedJob.jobId, sourceName: updatedSource.name)
                }
            }
        }
        .fileImporter(
            isPresented: $showingArchivePicker,
            allowedContentTypes: [.zip],
            allowsMultipleSelection: false
        ) { result in
            handleArchivePick(result)
        }
        .onChange(of: sourceID) { _, newID in
            selecting = false
            selectedPostIDs.removeAll()
            uploadResult = nil
            if let newID {
                Task { await refreshStatsAndActiveJobs(for: newID) }
            }
        }
        .onAppear {
            if loaded, let activeID = sourceID {
                Task { await refreshStatsAndActiveJobs(for: activeID) }
            }
        }
        .task { await loadSourcesAndJobs() }
        .task(id: postQuery) { await loadPosts(for: postQuery, offset: 0) }
        .task(id: pollingSyncJobID) {
            guard let jobID = pollingSyncJobID else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { break }
                let stillActive = await pollSyncOnce(jobID)
                if !stillActive { break }
            }
        }
        .task(id: pollingImportJobID) {
            guard let jobID = pollingImportJobID else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { break }
                let stillActive = await pollImportOnce(jobID)
                if !stillActive { break }
            }
        }
        .refreshable {
            await loadSourcesAndJobs()
            reloadToken += 1
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var sourceToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if source != nil {
                Button(selecting ? "完成" : "选择") {
                    selecting.toggle()
                    selectedPostIDs.removeAll()
                }
                .accessibilityIdentifier("x-select-toggle")
            }
            Menu {
                if let source {
                    Button {
                        Task { await startDirectSync(for: source) }
                    } label: {
                        Label("立即同步", systemImage: "arrow.clockwise")
                    }
                    .disabled(!source.cookieSaved || syncJob?.needsPolling == true || actionBusy)

                    Button {
                        showingArchivePicker = true
                    } label: {
                        Label("导入 ZIP 归档", systemImage: "doc.zipper")
                    }
                    .disabled(uploadingArchive)

                    Divider()

                    Button {
                        showingSettings = true
                    } label: {
                        Label("来源设置", systemImage: "gearshape")
                    }
                }
                Button {
                    showingAddSource = true
                } label: {
                    Label("添加来源", systemImage: "plus")
                }
                NavigationLink {
                    DownloadCenterView()
                } label: {
                    Label("下载任务", systemImage: "arrow.down.circle")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .accessibilityLabel("X 来源操作")
            }
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private func sourceOverviewSection(_ source: XImportSource) -> some View {
        Section {
            if sources.count > 1 {
                Picker("X 来源", selection: $sourceID) {
                    ForEach(sources) { item in
                        Text(item.name).tag(Optional(item.id))
                    }
                }
            } else {
                HStack {
                    Text(source.name).font(.headline)
                    Spacer()
                    Label(
                        source.cookieSaved ? "已保存 Cookie" : "归档模式",
                        systemImage: source.cookieSaved ? "checkmark.seal.fill" : "archivebox"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(source.cookieSaved ? Color.green : Color.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                if sources.count > 1 {
                    Label(
                        source.cookieSaved ? "服务器已保存 Cookie" : "未保存 Cookie（归档模式）",
                        systemImage: source.cookieSaved ? "checkmark.seal.fill" : "archivebox"
                    )
                    .foregroundStyle(source.cookieSaved ? Color.green : Color.secondary)
                }
                if let root = source.downloadRootPath, !root.isEmpty {
                    Label(root, systemImage: "folder")
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Label("未设置服务器下载目录", systemImage: "folder.badge.questionmark")
                        .foregroundStyle(.orange)
                }
                if let lastSync = source.lastSyncAt {
                    Label("上次导入 \(xFormatTimestamp(lastSync))", systemImage: "clock")
                }
                if let archiveAt = source.lastArchiveImportedAt {
                    let archiveLabel = source.lastArchiveName.map { "（\($0)）" } ?? ""
                    Label("归档导入于 \(xFormatTimestamp(archiveAt))\(archiveLabel)", systemImage: "doc.zipper")
                } else {
                    Label("尚未上传归档", systemImage: "doc.zipper")
                }
                if source.autoSyncLastStatus == "running" {
                    Label("自动同步运行中", systemImage: "arrow.clockwise")
                } else if source.autoSyncEnabled {
                    Label("每 \(source.autoSyncIntervalHours) 小时自动同步", systemImage: "calendar.badge.clock")
                    if let next = source.autoSyncNextRunAt {
                        Text("下次同步 \(xFormatTimestamp(next))")
                    }
                }
                if let lastRun = source.autoSyncLastRunAt, source.autoSyncLastStatus == "failed" {
                    Label("上次自动同步失败 \(xFormatTimestamp(lastRun))", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)

            if let stats {
                XStatsGrid(stats: stats)
                    .padding(.vertical, 2)
            }
        }
    }

    @ViewBuilder
    private func activeSyncSection(_ job: XSyncJob, source: XImportSource) -> some View {
        Section("同步进度") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(job.statusTitle, systemImage: job.statusIcon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(xPhaseColor(job.phase))
                    Spacer()
                    if job.needsPolling {
                        ProgressView().controlSize(.small)
                    }
                }
                if !job.message.isEmpty {
                    Text(job.message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Text("扫描 \(job.pagesScanned) 页 · 见到 \(job.postsSeen) 条 · 新增 \(job.newPosts) · 已有 \(job.existingPosts)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                HStack(spacing: 12) {
                    if job.canCancel {
                        Button("取消同步", role: .destructive) {
                            Task { await cancelActiveSync(job.jobId, sourceName: source.name) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else if !job.needsPolling {
                        Button("关闭报告") {
                            syncJob = nil
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func activeImportSection(_ job: XImportJob, source: XImportSource) -> some View {
        Section("导入任务") {
            Button {
                openedJob = JobNavTarget(jobID: job.jobId, sourceName: source.name)
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    XImportJobSummaryContent(sourceName: source.name, job: job, missing: false, error: nil)
                    Image(systemName: "chevron.forward")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            if !job.needsPolling {
                Button("关闭报告") {
                    importJob = nil
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func quickActionsSection(_ source: XImportSource) -> some View {
        Section("同步与导入") {
            Button {
                Task { await startDirectSync(for: source) }
            } label: {
                HStack {
                    Label(
                        syncJob?.needsPolling == true ? "正在同步收藏…" : "立即同步",
                        systemImage: "arrow.clockwise"
                    )
                    Spacer()
                    if syncJob?.needsPolling == true {
                        ProgressView().controlSize(.small)
                    } else if !source.cookieSaved {
                        Text("需先保存 Cookie")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(!source.cookieSaved || syncJob?.needsPolling == true || actionBusy)
            .accessibilityIdentifier("x-sync-button")

            Button {
                showingArchivePicker = true
            } label: {
                HStack {
                    Label(
                        uploadingArchive ? "正在上传并解析归档…" : "导入 ZIP 归档",
                        systemImage: "doc.zipper"
                    )
                    Spacer()
                    if uploadingArchive {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(uploadingArchive)
            .accessibilityIdentifier("x-import-zip-button")

            Button {
                importSheetMode = .pendingAndFailed
            } label: {
                HStack {
                    Label("下载全部待下载", systemImage: "arrow.down.circle.fill")
                    Spacer()
                    if let remaining = stats?.remainingPosts, remaining > 0 {
                        Text("\(remaining) 条")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(importJob?.needsPolling == true || (stats?.totalPosts ?? 0) == 0)

            if let failed = stats?.failedPosts, failed > 0 {
                Button {
                    importSheetMode = .retryFailedOnly
                } label: {
                    HStack {
                        Label("仅重试失败项", systemImage: "exclamationmark.arrow.circlepath")
                        Spacer()
                        Text("\(failed) 条")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.red)
                    }
                }
                .disabled(importJob?.needsPolling == true)
            }

            if let skipped = stats?.skippedPosts, skipped > 0 {
                Button {
                    importSheetMode = .retrySkippedOnly
                } label: {
                    HStack {
                        Label("仅重试跳过项", systemImage: "forward.circle")
                        Spacer()
                        Text("\(skipped) 条")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.orange)
                    }
                }
                .disabled(importJob?.needsPolling == true)
            }
        }
    }

    @ViewBuilder
    private func postsSection(_ source: XImportSource) -> some View {
        Section {
            Picker("状态筛选", selection: $statusFilter) {
                ForEach(XPostStatusFilter.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.menu)

            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("搜索作者、正文或推文 ID", text: $search)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($searching)
                    .onSubmit { searching = false }
                    .accessibilityIdentifier("x-search")
                if !search.isEmpty {
                    Button {
                        search = ""
                        searching = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("清除搜索")
                }
            }

            if postsDisplayMode.isList {
                ForEach(filteredPosts) { post in
                    if selecting {
                        Button {
                            if selectedPostIDs.contains(post.id) {
                                selectedPostIDs.remove(post.id)
                            } else {
                                selectedPostIDs.insert(post.id)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selectedPostIDs.contains(post.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(post.canSelectForImport ? Color.heAccent : Color.secondary.opacity(0.4))
                                    .accessibilityHidden(true)
                                XPostRow(post: post, showExternalLink: false)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(!post.canSelectForImport)
                        .accessibilityAddTraits(selectedPostIDs.contains(post.id) ? .isSelected : [])
                        .accessibilityIdentifier("x-select-\(post.id)")
                    } else {
                        HStack(spacing: 8) {
                            Button {
                                openedPost = post
                            } label: {
                                HStack(spacing: 8) {
                                    XPostRow(post: post, showExternalLink: false)
                                    Image(systemName: "chevron.forward")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("x-post-\(post.id)")

                            if let webURL = post.webURL {
                                Link(destination: webURL) {
                                    Image(systemName: "arrow.up.right.square")
                                        .font(.body)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 30, height: 30)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("打开原帖 \(post.tweetId)")
                            }
                        }
                    }
                }
            } else {
                let columns = postsDisplayMode.gridColumns(for: sizeClass)
                let rowCount = (filteredPosts.count + columns - 1) / max(1, columns)
                ForEach(0..<rowCount, id: \.self) { rowIdx in
                    let start = rowIdx * columns
                    let end = min(filteredPosts.count, start + columns)
                    let rowPosts = Array(filteredPosts[start..<end])
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(rowPosts) { post in
                            xPostGridCell(post)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                        if rowPosts.count < columns {
                            ForEach(0..<(columns - rowPosts.count), id: \.self) { _ in
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                    }
                    .padding(.vertical, 3)
                }
            }

            if let postsProblem {
                RetryView(message: postsProblem) {
                    reloadToken += 1
                }
            } else if loadingPosts {
                ProgressView("读取帖子")
                    .font(.footnote)
            } else if filteredPosts.isEmpty {
                ContentUnavailableView(
                    search.isEmpty ? "暂无帖子记录" : "没有匹配的帖子",
                    systemImage: search.isEmpty ? "tray" : "magnifyingglass",
                    description: Text(search.isEmpty ? "同步最新收藏或上传 X 数据归档后会显示在这里。" : "可以尝试切换状态筛选或载入更多帖子。")
                )
            }

            if hasMore, !loadingPosts {
                Button {
                    let query = postQuery
                    let offset = nextOffset
                    Task { await loadPosts(for: query, offset: offset) }
                } label: {
                    HStack {
                        Text("载入更多")
                        Spacer()
                        if let totalPostsCount {
                            Text("已加载 \(posts.count) / \(totalPostsCount)")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            HStack {
                Text("帖子记录")
                if let totalPostsCount {
                    Text("(\(totalPostsCount))")
                        .monospacedDigit()
                }
                Spacer()
                DisplayModeMenu(mode: $postsDisplayMode, accessibilityID: "x-posts-display-mode")
            }
        }
    }

    @ViewBuilder
    private func xPostGridCell(_ post: XPost) -> some View {
        if selecting {
            Button {
                if selectedPostIDs.contains(post.id) {
                    selectedPostIDs.remove(post.id)
                } else {
                    selectedPostIDs.insert(post.id)
                }
            } label: {
                XPostGridCard(post: post, selectionState: selectedPostIDs.contains(post.id))
            }
            .buttonStyle(.borderless)
            .disabled(!post.canSelectForImport)
            .accessibilityAddTraits(selectedPostIDs.contains(post.id) ? .isSelected : [])
            .accessibilityIdentifier("x-select-\(post.id)")
        } else {
            Button {
                openedPost = post
            } label: {
                XPostGridCard(post: post, selectionState: nil)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("x-post-\(post.id)")
        }
    }

    // MARK: - Actions & Networking

    private func applyUpdatedSource(_ updated: XImportSource) {
        if let index = sources.firstIndex(where: { $0.id == updated.id }) {
            sources[index] = updated
        } else {
            sources.insert(updated, at: 0)
        }
        sourceID = updated.id
        Task { await refreshStatsAndActiveJobs(for: updated.id) }
        reloadToken += 1
    }

    private func inferredSelectionMode() -> XImportStartMode {
        let picked = selectedPosts
        guard !picked.isEmpty else { return .pendingAndFailed }
        if picked.allSatisfy({ $0.status == "failed" }) { return .retryFailedOnly }
        if picked.allSatisfy({ $0.status == "skipped" }) { return .retrySkippedOnly }
        return .pendingAndFailed
    }

    private func loadSourcesAndJobs() async {
        sourceProblem = nil
        do {
            let fetched = try await shelf.api.xSources()
            try Task.checkCancellation()
            sources = fetched
            if !fetched.contains(where: { $0.id == sourceID }) {
                sourceID = fetched.first?.id
            }
            loaded = true
            if let activeID = sourceID {
                await refreshStatsAndActiveJobs(for: activeID)
            }
        } catch {
            if !Task.isCancelled {
                sourceProblem = error.localizedDescription
            }
        }
    }

    private func refreshStatsAndActiveJobs(for id: Int) async {
        async let fetchedStats: XImportStats? = try? shelf.api.xStats(id)
        async let fetchedSync: XSyncJob? = try? shelf.api.xActiveSync(id)
        async let fetchedImport: XImportJob? = try? shelf.api.xActiveImportJob(id)

        let (nextStats, activeSync, activeImport) = await (fetchedStats, fetchedSync, fetchedImport)
        guard !Task.isCancelled, sourceID == id else { return }

        if let nextStats { stats = nextStats }
        let currentSourceName = sources.first(where: { $0.id == id })?.name ?? "X"

        if let activeSync {
            syncJob = activeSync
            XJobHistoryStore.recordSyncJob(activeSync, sourceName: currentSourceName, for: shelf.api)
        } else if syncJob?.sourceId == id, syncJob?.needsPolling == true {
            syncJob = nil
        }

        if let activeImport {
            importJob = activeImport
            lastCompletedPostsCount = activeImport.completedPosts
            XJobHistoryStore.recordImportJob(activeImport, sourceName: currentSourceName, for: shelf.api)
        } else if importJob?.sourceId == id, importJob?.needsPolling == true {
            importJob = nil
        }
    }

    private func loadPosts(for request: PostQuery, offset: Int) async {
        guard let id = request.sourceID else { return }
        if offset == 0 {
            posts.removeAll()
            totalPostsCount = nil
            hasMore = false
        } else if loadingPosts {
            return
        }
        loadingPosts = true
        postsProblem = nil
        defer { if postQuery == request { loadingPosts = false } }

        do {
            let result = try await shelf.api.xPosts(
                id,
                status: request.status.queryValue,
                offset: offset,
                limit: 50
            )
            try Task.checkCancellation()
            guard postQuery == request else { return }
            if offset == 0 {
                posts = result.items
            } else {
                var seen = Set(posts.map(\.id))
                posts += result.items.filter { seen.insert($0.id).inserted }
            }
            for item in result.items where !item.canSelectForImport {
                selectedPostIDs.remove(item.id)
            }
            totalPostsCount = result.total
            nextOffset = offset + result.items.count
            hasMore = result.hasMore
        } catch {
            guard !Task.isCancelled, postQuery == request else { return }
            postsProblem = error.localizedDescription
        }
    }

    private func startDirectSync(for source: XImportSource) async {
        guard !actionBusy else { return }
        actionBusy = true
        actionError = nil
        defer { actionBusy = false }
        do {
            let started = try await shelf.api.startXSync(source.id)
            syncJob = started
            XJobHistoryStore.recordSyncJob(started, sourceName: source.name, for: shelf.api)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func cancelActiveSync(_ jobID: String, sourceName: String) async {
        actionError = nil
        do {
            let updated = try await shelf.api.cancelXSync(jobID)
            syncJob = updated
            XJobHistoryStore.recordSyncJob(updated, sourceName: sourceName, for: shelf.api)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func pollSyncOnce(_ jobID: String) async -> Bool {
        do {
            let latest = try await shelf.api.xSyncJob(jobID)
            guard !Task.isCancelled else { return false }
            syncJob = latest
            let currentName = source?.name ?? "X"
            XJobHistoryStore.recordSyncJob(latest, sourceName: currentName, for: shelf.api)
            if !latest.needsPolling {
                if let currentID = sourceID {
                    if let updatedStats = try? await shelf.api.xStats(currentID) {
                        stats = updatedStats
                    }
                    reloadToken += 1
                }
                return false
            }
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            if (error as? ServerError)?.status == 404 {
                syncJob = nil
                XJobHistoryStore.removeSyncJob(jobID, for: shelf.api)
                return false
            }
            actionError = error.localizedDescription
            return false
        }
    }

    private func pollImportOnce(_ jobID: String) async -> Bool {
        do {
            let latest = try await shelf.api.xImportJob(jobID)
            guard !Task.isCancelled else { return false }
            importJob = latest
            let currentName = source?.name ?? "X"
            XJobHistoryStore.recordImportJob(latest, sourceName: currentName, for: shelf.api)
            if latest.completedPosts > lastCompletedPostsCount {
                lastCompletedPostsCount = latest.completedPosts
                shelf.revision += 1
            }
            if !latest.needsPolling {
                if let currentID = sourceID {
                    if let updatedStats = try? await shelf.api.xStats(currentID) {
                        stats = updatedStats
                    }
                    reloadToken += 1
                }
                return false
            }
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            if (error as? ServerError)?.status == 404 {
                importJob = nil
                XJobHistoryStore.removeImportJob(jobID, for: shelf.api)
                return false
            }
            actionError = error.localizedDescription
            return false
        }
    }

    private func handleArchivePick(_ result: Result<[URL], Error>) {
        guard let source else { return }
        switch result {
        case .failure(let error):
            actionError = error.localizedDescription
        case .success(let urls):
            guard let pickedURL = urls.first else { return }
            uploadingArchive = true
            actionError = nil
            uploadResult = nil
            Task {
                defer { uploadingArchive = false }
                let accessed = pickedURL.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        pickedURL.stopAccessingSecurityScopedResource()
                    }
                }
                do {
                    let response = try await shelf.api.uploadXArchive(
                        source.id,
                        fileURL: pickedURL,
                        downloadRootPath: source.downloadRootPath
                    )
                    uploadResult = response
                    stats = response.stats
                    applyUpdatedSource(response.source)
                } catch {
                    actionError = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - X Import Start Mode & Confirmation Sheet

enum XImportStartMode: String, Identifiable {
    case pendingAndFailed
    case retryFailedOnly
    case retrySkippedOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pendingAndFailed: "导入待下载与失败项"
        case .retryFailedOnly: "仅重试失败项"
        case .retrySkippedOnly: "仅重试跳过项"
        }
    }

    var retryFailedOnly: Bool { self == .retryFailedOnly }
    var retrySkippedOnly: Bool { self == .retrySkippedOnly }
}

private struct XSelectionActionBar: View {
    let selectedCount: Int
    let directory: String?
    let onSubmit: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { summary; Spacer(); action }
            VStack(alignment: .leading, spacing: 8) { summary; action }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("已选 \(selectedCount) 条帖子")
                .font(.subheadline.weight(.semibold))
            Label(
                directory.flatMap { $0.isEmpty ? nil : $0 } ?? "未设置服务器目录",
                systemImage: "folder"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
    }

    private var action: some View {
        Button("服务器下载", action: onSubmit)
            .buttonStyle(.borderedProminent)
            .disabled(selectedCount == 0)
    }
}

private struct XImportConfirmationSheet: View {
    let source: XImportSource
    let stats: XImportStats?
    let selectedCount: Int?
    let onStarted: (XImportSource, XImportJob) -> Void

    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss

    @State private var directory: String
    @State private var mode: XImportStartMode
    @State private var busy = false
    @State private var problem: String?

    init(
        source: XImportSource,
        stats: XImportStats?,
        initialMode: XImportStartMode,
        selectedCount: Int?,
        onStarted: @escaping (XImportSource, XImportJob) -> Void
    ) {
        self.source = source
        self.stats = stats
        self.selectedCount = selectedCount
        self.onStarted = onStarted
        _directory = State(initialValue: source.downloadRootPath ?? "")
        _mode = State(initialValue: initialMode)
    }

    private var trimmedDirectory: String {
        directory.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("来源", value: source.name)
                    if let selectedCount {
                        LabeledContent("本次已选", value: "\(selectedCount) 条帖子")
                    }
                    if let stats {
                        LabeledContent("待下载 / 失败 / 跳过", value: "\(stats.pendingPosts) / \(stats.failedPosts) / \(stats.skippedPosts)")
                    }
                    Picker("导入范围", selection: $mode) {
                        Text(XImportStartMode.pendingAndFailed.title).tag(XImportStartMode.pendingAndFailed)
                        Text(XImportStartMode.retryFailedOnly.title).tag(XImportStartMode.retryFailedOnly)
                        Text(XImportStartMode.retrySkippedOnly.title).tag(XImportStartMode.retrySkippedOnly)
                    }
                } footer: {
                    Text("服务器按该来源的导入范围在后台下载媒体并自动入库，离开页面后任务会继续运行。")
                }

                Section {
                    TextField("服务器下载目录", text: $directory, prompt: Text("/data/downloads"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("服务器下载目录")
                }

                if let problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        submit()
                    } label: {
                        if busy {
                            ProgressView("正在提交")
                        } else {
                            Text("开始服务器导入")
                        }
                    }
                    .disabled(busy || trimmedDirectory.isEmpty)
                }
            }
            .navigationTitle("服务器下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(busy)
                }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private func submit() {
        guard !busy, !trimmedDirectory.isEmpty else { return }
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do {
                var effectiveSource = source
                if source.downloadRootPath != trimmedDirectory {
                    effectiveSource = try await shelf.api.updateXSource(
                        source.id,
                        downloadRootPath: trimmedDirectory
                    )
                }
                let job = try await shelf.api.startXImport(
                    sourceID: effectiveSource.id,
                    retryFailedOnly: mode.retryFailedOnly,
                    retrySkippedOnly: mode.retrySkippedOnly
                )
                onStarted(effectiveSource, job)
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

// MARK: - X Post Row & Detail View

private struct XStatsGrid: View {
    let stats: XImportStats

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            statTile(title: "已发现", value: "\(stats.totalPosts)", subtitle: "条帖子", accent: .primary)
            statTile(title: "已入库", value: "\(stats.completedPosts)", subtitle: "\(stats.downloadedMedia) 个媒体", accent: .green)
            statTile(title: "失败", value: "\(stats.failedPosts)", subtitle: "可重试", accent: stats.failedPosts > 0 ? .red : .primary)
            statTile(title: "待处理", value: "\(stats.remainingPosts)", subtitle: stats.skippedPosts > 0 ? "另有 \(stats.skippedPosts) 跳过" : "下次导入", accent: .heAccent)
        }
    }

    private func statTile(title: String, value: String, subtitle: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(accent)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

private struct XPostRow: View {
    let post: XPost
    var showExternalLink = true

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(post.displayHandle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let authorName = post.authorName, !authorName.isEmpty,
                   authorName != post.authorScreenName {
                    Text(authorName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Label(post.statusLabel, systemImage: post.statusIcon)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(xPostStatusColor(post.phase))
            }

            Text(post.displayText)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(3)

            HStack(spacing: 10) {
                Text(post.tweetId)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                if post.mediaCount > 0 {
                    Label("\(post.mediaCount) 个媒体", systemImage: "photo.on.rectangle")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if showExternalLink, let url = post.webURL {
                    Link(destination: url) {
                        Label("原帖", systemImage: "arrow.up.right")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                }
            }

            if let err = post.errorMessage, !err.isEmpty, post.phase == .failed || post.phase == .skipped {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(post.phase == .failed ? .red : .orange)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

private struct XPostGridCard: View {
    let post: XPost
    let selectionState: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Label(post.statusLabel, systemImage: post.statusIcon)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(xPostStatusColor(post.phase))
                    .lineLimit(1)
                Spacer(minLength: 2)
                if let selected = selectionState {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.subheadline)
                        .foregroundStyle(post.canSelectForImport ? Color.heAccent : Color.secondary.opacity(0.4))
                }
            }
            Text(post.displayHandle)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(post.displayText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            if post.mediaCount > 0 {
                Label("\(post.mediaCount) 个媒体", systemImage: "photo.on.rectangle")
                    .font(.caption2)
                    .foregroundStyle(Color.heAccent)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(RoundedRectangle(cornerRadius: 10))
    }
}

private struct XPostDetailView: View {
    private struct StartedJobTarget: Hashable {
        let jobID: String
        let sourceName: String
    }

    let post: XPost
    let source: XImportSource?
    let stats: XImportStats?
    let onImportStarted: (XImportSource, XImportJob) -> Void

    @EnvironmentObject private var shelf: Shelf
    @State private var importedMedia: [Media] = []
    @State private var loadingMedia = false
    @State private var mediaError: String?
    @State private var importSheetMode: XImportStartMode?
    @State private var startedJob: StartedJobTarget?

    var body: some View {
        List {
            Section("帖子信息") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(post.displayHandle).font(.headline)
                            if let name = post.authorName, !name.isEmpty {
                                Text(name).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Label(post.statusLabel, systemImage: post.statusIcon)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(xPostStatusColor(post.phase))
                    }

                    Text(post.displayText)
                        .font(.body)
                        .textSelection(.enabled)

                    LabeledContent("推文 ID", value: post.tweetId)
                        .font(.footnote)
                    if post.mediaCount > 0 {
                        LabeledContent("媒体数", value: "\(post.mediaCount)")
                            .font(.footnote)
                    }
                    if let postedAt = post.postedAt {
                        LabeledContent("发布时间", value: xFormatTimestamp(postedAt))
                            .font(.footnote)
                    }
                    if let completedAt = post.completedAt {
                        LabeledContent("入库时间", value: xFormatTimestamp(completedAt))
                            .font(.footnote)
                    }
                    if let err = post.errorMessage, !err.isEmpty {
                        Label(err, systemImage: "exclamationmark.circle")
                            .font(.footnote)
                            .foregroundStyle(post.phase == .failed ? .red : .orange)
                    }
                }
                .padding(.vertical, 4)

                if let webURL = post.webURL {
                    Link(destination: webURL) {
                        Label("查看 X 原帖", systemImage: "arrow.up.right.square")
                    }
                }
            }

            if post.phase == .completed {
                Section("已入库媒体") {
                    if loadingMedia {
                        ProgressView("查找本地媒体")
                    } else if let mediaError {
                        RetryView(message: mediaError) {
                            Task { await loadImportedMedia() }
                        }
                    } else if importedMedia.isEmpty {
                        Text("未在媒体库中找到该推文的媒体记录。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(importedMedia) { item in
                            NavigationLink {
                                MediaDetail(id: item.id, neighbors: importedMedia)
                            } label: {
                                GalleryTile(item: item, list: true)
                            }
                        }
                    }
                }
            } else if source != nil, post.canSelectForImport {
                Section("导入操作") {
                    Button {
                        if post.phase == .failed { importSheetMode = .retryFailedOnly }
                        else if post.phase == .skipped { importSheetMode = .retrySkippedOnly }
                        else { importSheetMode = .pendingAndFailed }
                    } label: {
                        Label(
                            post.phase == .failed ? "重试失败项" : post.phase == .skipped ? "重试跳过项" : "开始导入",
                            systemImage: "arrow.down.circle"
                        )
                    }
                }
            }
        }
        .navigationTitle("X 帖子")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $startedJob) { target in
            XImportJobDetailView(jobID: target.jobID, sourceName: target.sourceName)
        }
        .sheet(item: $importSheetMode) { mode in
            if let source {
                XImportConfirmationSheet(
                    source: source,
                    stats: stats,
                    initialMode: mode,
                    selectedCount: 1
                ) { updatedSource, job in
                    onImportStarted(updatedSource, job)
                    startedJob = StartedJobTarget(jobID: job.jobId, sourceName: updatedSource.name)
                }
            }
        }
        .task {
            if post.phase == .completed {
                await loadImportedMedia()
            }
        }
    }

    private func loadImportedMedia() async {
        loadingMedia = true
        mediaError = nil
        defer { loadingMedia = false }
        do {
            let result = try await shelf.api.xMediaForTweet(post.tweetId, limit: 20)
            guard !Task.isCancelled else { return }
            importedMedia = result
        } catch {
            if !Task.isCancelled {
                mediaError = error.localizedDescription
            }
        }
    }
}

// MARK: - X Import Job Detail View

struct XImportJobDetailView: View {
    let jobID: String
    var sourceName: String = "X"

    @EnvironmentObject private var shelf: Shelf
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss

    @State private var job: XImportJob?
    @State private var missing = false
    @State private var loading = true
    @State private var pollError: String?
    @State private var actionProblem: String?
    @State private var actionInProgress = false
    @State private var confirmCancel = false
    @State private var retryTarget: RetryJobTarget?
    @State private var lastCompletedPosts = 0
    @State private var recentMedia: [Media] = []
    @State private var loadedRecentMedia = false

    private struct RetryJobTarget: Hashable {
        let jobID: String
        let sourceName: String
    }

    private var shouldPoll: Bool {
        scenePhase == .active && !missing && (job?.needsPolling ?? true)
    }

    var body: some View {
        List {
            if let job {
                Section {
                    XImportJobSummaryContent(
                        sourceName: sourceName,
                        job: job,
                        missing: missing,
                        error: pollError,
                        statusIdentifier: "x-job-status"
                    )

                    if !job.downloadRoot.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("服务器下载目录")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(job.downloadRoot)
                                .font(.subheadline)
                                .textSelection(.enabled)
                        }
                    }

                    if !job.currentPostId.isEmpty || !job.currentAuthor.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("当前处理")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("@\(job.currentAuthor.isEmpty ? "?" : job.currentAuthor) / \(job.currentPostId)\(job.currentFile.isEmpty ? "" : " · \(job.currentFile)")")
                                .font(.footnote)
                                .monospacedDigit()
                        }
                    }
                }

                Section("统计明细") {
                    LabeledContent("已扫描 Post", value: "\(job.scannedPosts)")
                    LabeledContent("含媒体 Post", value: "\(job.mediaPosts)")
                    LabeledContent("已完成 Post", value: "\(job.completedPosts)")
                    LabeledContent("已跳过 Post", value: "\(job.skippedPosts)")
                    LabeledContent("失败 Post", value: "\(job.failedPosts)")
                    LabeledContent("媒体下载", value: job.mediaTotal > 0 ? "\(job.mediaDownloaded) / \(job.mediaTotal)" : "\(job.mediaDownloaded)")
                    LabeledContent("媒体失败", value: "\(job.mediaFailed)")
                }
                .monospacedDigit()

                if missing {
                    Section {
                        Button("移除本地记录", role: .destructive) {
                            XJobHistoryStore.removeImportJob(jobID, for: shelf.api)
                            dismiss()
                        }
                    }
                } else if job.canPause || job.canResume || job.canCancel || (!job.needsPolling && (job.failedPosts > 0 || job.skippedPosts > 0)) {
                    Section("任务控制") {
                        if job.canPause {
                            Button {
                                runAction {
                                    let updated = try await shelf.api.pauseXImport(jobID)
                                    applyJob(updated)
                                }
                            } label: {
                                Label("暂停任务", systemImage: "pause.circle")
                            }
                            .accessibilityIdentifier("x-job-pause")
                        }

                        if job.canResume {
                            Button {
                                runAction {
                                    let updated = try await shelf.api.resumeXImport(jobID)
                                    applyJob(updated)
                                }
                            } label: {
                                Label("继续任务", systemImage: "play.circle")
                            }
                            .accessibilityIdentifier("x-job-resume")
                        }

                        if job.canCancel {
                            Button(role: .destructive) {
                                confirmCancel = true
                            } label: {
                                Label("取消任务", systemImage: "xmark.circle")
                            }
                            .accessibilityIdentifier("x-job-cancel")
                        }

                        if !job.needsPolling, job.failedPosts > 0 {
                            Button {
                                runAction {
                                    let next = try await shelf.api.startXImport(
                                        sourceID: job.sourceId,
                                        retryFailedOnly: true
                                    )
                                    XJobHistoryStore.recordImportJob(next, sourceName: sourceName, for: shelf.api)
                                    retryTarget = RetryJobTarget(jobID: next.jobId, sourceName: sourceName)
                                }
                            } label: {
                                Label("仅重试失败项（\(job.failedPosts)）", systemImage: "arrow.clockwise")
                            }
                            .accessibilityIdentifier("x-job-retry-failed")
                        }

                        if !job.needsPolling, job.skippedPosts > 0 {
                            Button {
                                runAction {
                                    let next = try await shelf.api.startXImport(
                                        sourceID: job.sourceId,
                                        retrySkippedOnly: true
                                    )
                                    XJobHistoryStore.recordImportJob(next, sourceName: sourceName, for: shelf.api)
                                    retryTarget = RetryJobTarget(jobID: next.jobId, sourceName: sourceName)
                                }
                            } label: {
                                Label("仅重试跳过项（\(job.skippedPosts)）", systemImage: "forward.circle")
                            }
                        }
                    }
                    .disabled(actionInProgress)
                }

                if job.completedPosts > 0 {
                    Section("最近入库的 X 媒体") {
                        if recentMedia.isEmpty {
                            Button("查看已入库媒体") {
                                Task { await loadRecentMedia() }
                            }
                        } else {
                            ForEach(recentMedia) { item in
                                NavigationLink {
                                    MediaDetail(id: item.id, neighbors: recentMedia)
                                } label: {
                                    GalleryTile(item: item, list: true)
                                }
                            }
                        }
                    }
                }

                if !job.errors.isEmpty {
                    Section("错误日志（\(job.errors.count)）") {
                        ForEach(Array(job.errors.reversed())) { err in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    if !err.tweetId.isEmpty {
                                        Text(err.tweetId)
                                            .font(.caption.weight(.semibold))
                                            .monospacedDigit()
                                    }
                                    Spacer()
                                    Text(xFormatTimestamp(err.at))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text(err.message)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            } else if missing {
                Section {
                    Label("服务器已找不到该 X 导入任务（可能已被清理）。", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("x-job-status")
                    Button("移除本地记录", role: .destructive) {
                        XJobHistoryStore.removeImportJob(jobID, for: shelf.api)
                        dismiss()
                    }
                }
            } else if let pollError {
                Section {
                    RetryView(message: pollError) {
                        Task { await refreshOnce() }
                    }
                }
            } else if loading {
                ProgressView("读取 X 导入任务")
            }
        }
        .navigationTitle("X 导入详情")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $retryTarget) { target in
            XImportJobDetailView(jobID: target.jobID, sourceName: target.sourceName)
        }
        .task {
            if let cached = XJobHistoryStore.load(for: shelf.api).importJobs.first(where: { $0.jobId == jobID }) {
                job = cached.job
                lastCompletedPosts = cached.job.completedPosts
                loading = false
            }
            await refreshOnce()
        }
        .task(id: shouldPoll) {
            guard shouldPoll else { return }
            while shouldPoll, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(pollError == nil ? 1500 : 4000))
                guard shouldPoll, !Task.isCancelled else { break }
                await refreshOnce()
            }
        }
        .refreshable {
            await refreshOnce()
            if (job?.completedPosts ?? 0) > 0 {
                await loadRecentMedia()
            }
        }
        .confirmationDialog("取消这个 X 导入任务？", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("取消任务", role: .destructive) {
                runAction {
                    let updated = try await shelf.api.cancelXImport(jobID)
                    applyJob(updated)
                }
            }
            Button("继续导入", role: .cancel) {}
        }
        .alert(
            "X 导入任务",
            isPresented: Binding(get: { actionProblem != nil }, set: { if !$0 { actionProblem = nil } })
        ) {
            Button("好") { actionProblem = nil }
        } message: {
            Text(actionProblem ?? "")
        }
    }

    private func applyJob(_ latest: XImportJob) {
        missing = false
        pollError = nil
        loading = false
        job = latest
        XJobHistoryStore.recordImportJob(latest, sourceName: sourceName, for: shelf.api)
        if latest.completedPosts > lastCompletedPosts {
            lastCompletedPosts = latest.completedPosts
            shelf.revision += 1
        }
        if latest.completedPosts > 0, !loadedRecentMedia {
            loadedRecentMedia = true
            Task { await loadRecentMedia() }
        }
    }

    private func refreshOnce() async {
        do {
            let latest = try await shelf.api.xImportJob(jobID)
            guard !Task.isCancelled else { return }
            applyJob(latest)
        } catch {
            guard !Task.isCancelled else { return }
            loading = false
            if (error as? ServerError)?.status == 404 {
                missing = true
                pollError = nil
            } else {
                pollError = error.localizedDescription
            }
        }
    }

    private func loadRecentMedia() async {
        if let media = try? await shelf.api.xRecentMedia(limit: 12), !Task.isCancelled {
            recentMedia = media
        }
    }

    private func runAction(_ operation: @MainActor @escaping () async throws -> Void) {
        actionInProgress = true
        Task {
            defer { actionInProgress = false }
            do {
                try await operation()
            } catch {
                actionProblem = error.localizedDescription
            }
        }
    }
}

// MARK: - Embeddable DownloadCenterView Section

struct XJobsCenterSection: View {
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.scenePhase) private var scenePhase

    @State private var importJobs: [XStoredImportJob] = []
    @State private var syncJobs: [XStoredSyncJob] = []
    @State private var missingImportIDs: Set<String> = []
    @State private var missingSyncIDs: Set<String> = []
    @State private var jobErrors: [String: String] = [:]
    @State private var loaded = false
    @State private var loadError: String?

    private var activePollKey: String {
        guard scenePhase == .active else { return "" }
        let activeImports = importJobs
            .filter { $0.job.needsPolling && !missingImportIDs.contains($0.jobId) }
            .map(\.jobId)
        let activeSyncs = syncJobs
            .filter { $0.job.needsPolling && !missingSyncIDs.contains($0.jobId) }
            .map(\.jobId)
        return (activeImports + activeSyncs).sorted().joined(separator: ",")
    }

    var body: some View {
        Section("X 同步与导入") {
            if !loaded {
                if let loadError {
                    RetryView(message: loadError) {
                        Task { await refreshAll() }
                    }
                } else {
                    ProgressView("读取 X 任务")
                        .font(.footnote)
                }
            } else {
                if let loadError {
                    Label(loadError, systemImage: "wifi.exclamationmark")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if syncJobs.isEmpty, importJobs.isEmpty {
                    NavigationLink {
                        XSourceView()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("暂无 X 同步或导入任务", systemImage: "tray")
                                .font(.subheadline.weight(.medium))
                            Text("前往 X 来源页面执行直接同步、上传归档或导入媒体。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }

                ForEach(syncJobs) { record in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("\(record.sourceName) · 收藏同步", systemImage: record.job.statusIcon)
                                .font(.headline)
                            Spacer()
                            Text(missingSyncIDs.contains(record.jobId) ? "已清理" : record.job.statusTitle)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(
                                    missingSyncIDs.contains(record.jobId) ? .secondary : xPhaseColor(record.job.phase)
                                )
                        }
                        if !record.job.message.isEmpty {
                            Text(record.job.message)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Text("扫描 \(record.job.pagesScanned) 页 · 见到 \(record.job.postsSeen) 条 · 新增 \(record.job.newPosts) · 已有 \(record.job.existingPosts)")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)

                        if let err = jobErrors[record.jobId], !missingSyncIDs.contains(record.jobId) {
                            Label("更新失败。\(err)", systemImage: "wifi.exclamationmark")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if missingSyncIDs.contains(record.jobId) {
                            Button("移除本地记录", role: .destructive) {
                                XJobHistoryStore.removeSyncJob(record.jobId, for: shelf.api)
                                syncJobs.removeAll { $0.jobId == record.jobId }
                                missingSyncIDs.remove(record.jobId)
                            }
                            .font(.caption)
                        } else if record.job.canCancel {
                            Button("取消同步", role: .destructive) {
                                Task { await cancelSync(record) }
                            }
                            .font(.caption)
                        }
                    }
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("x-sync-job-\(record.jobId)")
                }

                ForEach(importJobs) { record in
                    NavigationLink {
                        XImportJobDetailView(jobID: record.jobId, sourceName: record.sourceName)
                    } label: {
                        XImportJobSummaryContent(
                            sourceName: record.sourceName,
                            job: record.job,
                            missing: missingImportIDs.contains(record.jobId),
                            error: jobErrors[record.jobId]
                        )
                    }
                    .accessibilityIdentifier("x-import-job-\(record.jobId)")
                }
            }
        }
        .onAppear {
            guard loaded else { return }
            let cached = XJobHistoryStore.load(for: shelf.api)
            importJobs = cached.importJobs
            syncJobs = cached.syncJobs
            Task { await pollActiveRecords() }
        }
        .task { await refreshAll() }
        .task(id: activePollKey) {
            guard !activePollKey.isEmpty else { return }
            while !activePollKey.isEmpty, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(jobErrors.isEmpty ? 2 : 5))
                guard !activePollKey.isEmpty, !Task.isCancelled else { break }
                await pollActiveRecords()
            }
        }
    }

    private func refreshAll() async {
        loadError = nil
        let cached = XJobHistoryStore.load(for: shelf.api)
        importJobs = cached.importJobs
        syncJobs = cached.syncJobs

        do {
            let sources = try await shelf.api.xSources()
            try Task.checkCancellation()

            for source in sources {
                if let activeSync = try? await shelf.api.xActiveSync(source.id) {
                    XJobHistoryStore.recordSyncJob(activeSync, sourceName: source.name, for: shelf.api)
                }
                if let activeImport = try? await shelf.api.xActiveImportJob(source.id) {
                    XJobHistoryStore.recordImportJob(activeImport, sourceName: source.name, for: shelf.api)
                }
            }

            let merged = XJobHistoryStore.load(for: shelf.api)
            importJobs = merged.importJobs
            syncJobs = merged.syncJobs
            loaded = true
            await pollActiveRecords()
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
            loaded = true
        }
    }

    private func pollActiveRecords() async {
        let importsToCheck = importJobs.filter { $0.job.needsPolling && !missingImportIDs.contains($0.jobId) }
        for record in importsToCheck {
            guard !Task.isCancelled else { return }
            do {
                let latest = try await shelf.api.xImportJob(record.jobId)
                guard !Task.isCancelled else { return }
                missingImportIDs.remove(record.jobId)
                jobErrors[record.jobId] = nil
                XJobHistoryStore.recordImportJob(latest, sourceName: record.sourceName, for: shelf.api)
                if let idx = importJobs.firstIndex(where: { $0.jobId == record.jobId }) {
                    if latest.completedPosts > importJobs[idx].job.completedPosts {
                        shelf.revision += 1
                    }
                    importJobs[idx].job = latest
                }
            } catch {
                guard !Task.isCancelled else { return }
                if (error as? ServerError)?.status == 404 {
                    missingImportIDs.insert(record.jobId)
                }
                jobErrors[record.jobId] = error.localizedDescription
            }
        }

        let syncsToCheck = syncJobs.filter { $0.job.needsPolling && !missingSyncIDs.contains($0.jobId) }
        for record in syncsToCheck {
            guard !Task.isCancelled else { return }
            do {
                let latest = try await shelf.api.xSyncJob(record.jobId)
                guard !Task.isCancelled else { return }
                missingSyncIDs.remove(record.jobId)
                jobErrors[record.jobId] = nil
                XJobHistoryStore.recordSyncJob(latest, sourceName: record.sourceName, for: shelf.api)
                if let idx = syncJobs.firstIndex(where: { $0.jobId == record.jobId }) {
                    syncJobs[idx].job = latest
                }
            } catch {
                guard !Task.isCancelled else { return }
                if (error as? ServerError)?.status == 404 {
                    missingSyncIDs.insert(record.jobId)
                }
                jobErrors[record.jobId] = error.localizedDescription
            }
        }
    }

    private func cancelSync(_ record: XStoredSyncJob) async {
        do {
            let updated = try await shelf.api.cancelXSync(record.jobId)
            XJobHistoryStore.recordSyncJob(updated, sourceName: record.sourceName, for: shelf.api)
            if let idx = syncJobs.firstIndex(where: { $0.jobId == record.jobId }) {
                syncJobs[idx].job = updated
            }
        } catch {
            jobErrors[record.jobId] = error.localizedDescription
        }
    }
}

// MARK: - Shared Summary & Color Helpers

private struct XImportJobSummaryContent: View {
    let sourceName: String
    let job: XImportJob
    let missing: Bool
    let error: String?
    var statusIdentifier: String? = nil

    private var statusText: String {
        missing ? "服务器已找不到该任务" : job.statusTitle
    }

    private var statusIcon: String {
        missing ? "exclamationmark.circle" : job.statusIcon
    }

    private var statusColor: Color {
        if missing || job.failedPosts > 0 || job.phase == .failed { return .red }
        return xPhaseColor(job.phase)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("\(sourceName) · 媒体导入", systemImage: "square.and.arrow.down")
                .font(.headline)

            statusLabel

            if !job.message.isEmpty {
                Text(job.message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            // Post progress
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Post 进度 \(job.processedPosts) / \(job.totalPosts)")
                    Spacer()
                    if job.totalPosts > 0 {
                        Text("\(job.postProgressPercent)%")
                    }
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)

                if job.totalPosts > 0 {
                    ProgressView(value: job.postProgress, total: 1.0)
                        .accessibilityLabel("帖子导入进度")
                }
            }

            // Media progress
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(job.mediaTotal > 0 ? "媒体下载 \(job.mediaDownloaded) / \(job.mediaTotal)" : "已下载媒体 \(job.mediaDownloaded)")
                    Spacer()
                    if job.mediaTotal > 0 {
                        Text("\(job.mediaProgressPercent)%")
                    }
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)

                if job.mediaTotal > 0 {
                    ProgressView(value: job.mediaProgress, total: 1.0)
                        .accessibilityLabel("媒体下载进度")
                }
            }

            Text("成功 \(job.completedPosts) · 跳过 \(job.skippedPosts) · 失败 \(job.failedPosts)\(job.mediaFailed > 0 ? " · 媒体失败 \(job.mediaFailed)" : "")")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)

            if let error, !missing {
                Label("更新失败。\(error)", systemImage: "wifi.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var statusLabel: some View {
        let label = Label(statusText, systemImage: statusIcon)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(statusColor)
        if let statusIdentifier {
            label.accessibilityIdentifier(statusIdentifier)
        } else {
            label
        }
    }
}

private func xPhaseColor(_ phase: XJobPhase?) -> Color {
    switch phase {
    case .completed: .green
    case .failed: .red
    case .paused, .canceled: .orange
    case .queued, .preparing, .running: .heAccent
    case nil: .secondary
    }
}

private func xPostStatusColor(_ status: XPostStatus?) -> Color {
    switch status {
    case .completed: .green
    case .failed: .red
    case .skipped: .orange
    case .pending, .downloading: .heAccent
    case .fetched, .discarded, nil: .secondary
    }
}
