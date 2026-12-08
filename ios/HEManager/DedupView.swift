import SwiftUI

private struct DedupSummary: Decodable {
    let pendingPairs: Int
    let strongDuplicate: Int
    let suspectedDuplicate: Int
    let weakSuspected: Int
    let stalePairs: Int
    let checking: Int
    let failed: Int
    let totalMedia: Int
    let fingerprinted: Int
    let unchecked: Int
    let queueSize: Int
    let workerRunning: Bool

    var isScanning: Bool { workerRunning || queueSize > 0 }
}

private enum DedupStatus: String, CaseIterable {
    case pending, resolved, ignored, stale, all

    var label: String {
        switch self {
        case .pending: "待处理"
        case .resolved: "已处理"
        case .ignored: "已忽略"
        case .stale: "已失效"
        case .all: "全部状态"
        }
    }

    var allowsBatch: Bool { self == .pending || self == .all }
}

private enum DedupLevel: String, CaseIterable {
    case strong = "strong_duplicate"
    case suspected = "suspected_duplicate"
    case weak = "weak_suspected"

    var label: String {
        switch self {
        case .strong: "强重复"
        case .suspected: "疑似重复"
        case .weak: "弱疑似"
        }
    }

    var color: Color {
        switch self {
        case .strong: .red
        case .suspected: .orange
        case .weak: .heAccent
        }
    }
}

private enum DedupSort: String, CaseIterable {
    case confidence, newest, oldest

    var label: String {
        switch self {
        case .confidence: "置信度优先"
        case .newest: "最新发现"
        case .oldest: "最早发现"
        }
    }
}

private struct DedupFilters: Equatable {
    var status = DedupStatus.pending
    var level: DedupLevel?
    var kind: MediaKind?
    var sort = DedupSort.confidence

    func query(offset: Int, limit: Int) -> [URLQueryItem] {
        // The server uses exact status matching and stores each resolution separately.
        var items = [
            URLQueryItem(name: "status", value: status == .resolved ? "all" : status.rawValue),
            URLQueryItem(name: "sort", value: sort.rawValue),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        if let level { items.append(URLQueryItem(name: "level", value: level.rawValue)) }
        if let kind { items.append(URLQueryItem(name: "media_type", value: kind.rawValue)) }
        return items
    }
}

private struct DedupMediaSummary: Decodable {
    let id: Int
    let title: String
    let displayPath: String
    let mediaType: String
    let fileSize: Int64?
    let coverPath: String?
    let duration: Int?
    let width: Int?
    let height: Int?
    let pageCount: Int?
    let isMissing: Bool
    let favorite: Bool
    let rating: Int
    let sourceSite: String?

    var kind: MediaKind? { MediaKind(rawValue: mediaType) }
    var dimensions: String {
        guard let width, let height, width > 0, height > 0 else { return "未知" }
        return "\(width) × \(height)"
    }
}

private struct DedupPair: Decodable, Identifiable {
    let id: Int
    let level: String
    let similarity: Int
    let reason: String?
    let status: String
    let resolutionNote: String?
    let existing: DedupMediaSummary
    let candidate: DedupMediaSummary

    var isPending: Bool { status == "pending" }
    var isResolved: Bool { ["merged", "replaced", "kept_both", "resolved"].contains(status) }

    var statusLabel: String {
        switch status {
        case "merged": "已保留现有"
        case "replaced": "已采用候选路径"
        case "kept_both": "已标记非重复"
        default: DedupStatus(rawValue: status)?.label ?? status
        }
    }
}

private struct DedupPage: Decodable {
    let items: [DedupPair]
    let total: Int
    let limit: Int
    let offset: Int
}

private struct DedupRecheckReply: Decodable {
    let queued: Int
    let total: Int
}

private struct DedupBatchReply: Decodable {
    let processed: Int
    let skipped: Int
}

private struct DedupCleanupReply: Decodable {
    let deleted: Int
}

private struct DedupDeleteReply: Decodable {
    let fileDeleted: Bool
    let cleanupStatus: String
    let cleanupError: String?
}

private enum DedupResolution: String, CaseIterable {
    case keepExisting = "keep_existing"
    case replacePath = "replace_path"
    case keepBoth = "keep_both"
    case ignore

    var label: String {
        switch self {
        case .keepExisting: "保留现有（隐藏候选）"
        case .replacePath: "用候选替换现有"
        case .keepBoth: "两者都保留（非重复）"
        case .ignore: "忽略此对比"
        }
    }

    var accessibilityID: String { "dedup-action-" + rawValue.replacingOccurrences(of: "_", with: "-") }
}

struct DedupView: View {
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.scenePhase) private var scenePhase
    @State private var summary: DedupSummary?
    @State private var summaryError: String?
    @State private var summaryRequest = UUID()
    @State private var awaitingScanSummary = false
    @State private var confirmRecheck = false

    @State private var filters = DedupFilters()
    @State private var loadedFilters: DedupFilters?
    @State private var pairs: [DedupPair] = []
    @State private var currentPage = 1
    @State private var total = 0
    @State private var loadingPairs = true
    @State private var pairRequest = UUID()
    @State private var pairError: String?
    @State private var requestedPage = 1

    @State private var batchMode = false
    @State private var selected: Set<Int> = []
    @State private var mutating = false
    @State private var actionError: String?
    @State private var notice: String?

    private var scanActive: Bool { awaitingScanSummary || summary?.isScanning == true }
    private var shouldPoll: Bool { scenePhase == .active && scanActive }
    private var pageSize: Int { filters.status == .resolved ? 100 : 20 }
    private var pageCount: Int { PaginationBar.pageCount(for: total, pageSize: pageSize) }
    private var visiblePairs: [DedupPair] { loadedFilters == filters ? pairs : [] }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                scanSection
                filterSection
                pairSection
            }
            .onChange(of: currentPage) { _, _ in proxy.scrollTo("dedup-results", anchor: .top) }
        }
        .navigationTitle("重复媒体管理")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("dedup-view")
        .task { await loadSummary() }
        .task(id: filters) {
            if loadedFilters != filters { await loadPairs(page: 1) }
        }
        .task(id: shouldPoll) {
            while shouldPoll && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) }
                catch { return }
                await loadSummary()
            }
        }
        .onChange(of: scanActive) { wasActive, isActive in
            if wasActive && !isActive && !mutating {
                Task { await loadPairs(page: 1) }
            }
        }
        .onChange(of: filters) {
            selected.removeAll()
            if !filters.status.allowsBatch { batchMode = false }
        }
        .refreshable { await refresh() }
        .alert("全库重新检测？", isPresented: $confirmRecheck) {
            Button("取消", role: .cancel) {}
            Button("开始检测") { Task { await recheck() } }
        } message: {
            Text("服务器将重新检测全库媒体的指纹和重复候选。检测可能需要一段时间。")
        }
    }

    private var scanSection: some View {
        Section("检测概况") {
            if let summary {
                LibraryBanner(title: "\(summary.pendingPairs) 组待处理",
                              subtitle: "已生成指纹 \(summary.fingerprinted) / \(summary.totalMedia) · 未检测 \(summary.unchecked)",
                              emblem: "square.on.square")
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                VStack(spacing: 8) {
                    LabeledContent("强重复", value: "\(summary.strongDuplicate)")
                    LabeledContent("疑似重复", value: "\(summary.suspectedDuplicate)")
                    LabeledContent("弱疑似", value: "\(summary.weakSuspected)")
                }
                .monospacedDigit()
                if summary.totalMedia > 0 {
                    ProgressView(value: Double(summary.fingerprinted), total: Double(summary.totalMedia)) {
                        Text("指纹覆盖率").font(.caption)
                    }
                    .tint(Color.heAccent)
                }
                VStack(spacing: 8) {
                    LabeledContent("检测进程", value: summary.workerRunning ? "运行中" : "空闲")
                    LabeledContent("排队 / 检测中", value: "\(summary.queueSize) / \(summary.checking)")
                    if summary.failed > 0 { LabeledContent("检测失败", value: "\(summary.failed)") }
                }
                .monospacedDigit()
            } else if summaryError == nil {
                ProgressView("读取检测概况")
            }
            if let summaryError {
                RetryView(message: summaryError) { Task { await loadSummary() } }
            }
            Button { confirmRecheck = true } label: {
                Label("全库重新检测", systemImage: "arrow.clockwise")
            }
            .disabled(mutating || scanActive)
            .accessibilityIdentifier("dedup-recheck-button")
            if let summary, summary.stalePairs > 0 {
                Button { Task { await cleanupStale() } } label: {
                    Label("清理失效条目（\(summary.stalePairs)）", systemImage: "trash")
                }
                .disabled(mutating)
            }
            if mutating { ProgressView("正在处理") }
            if let actionError { Text(actionError).font(.callout).foregroundStyle(.red) }
            if let notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
        }
    }

    private var filterSection: some View {
        Section("筛选与排序") {
            Picker("状态", selection: $filters.status) {
                ForEach(DedupStatus.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("置信等级", selection: $filters.level) {
                Text("全部").tag(nil as DedupLevel?)
                ForEach(DedupLevel.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
            }
            Picker("媒体类型", selection: $filters.kind) {
                Text("全部").tag(nil as MediaKind?)
                ForEach(MediaKind.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
            }
            Picker("排序", selection: $filters.sort) {
                ForEach(DedupSort.allCases, id: \.self) { Text($0.label).tag($0) }
            }
        }
        .pickerStyle(.menu)
    }

    private var pairSection: some View {
        Section {
            if filters.status.allowsBatch && (batchMode || visiblePairs.contains(where: \.isPending)) {
                Button(batchMode ? "结束批量选择" : "批量选择") {
                    batchMode.toggle()
                    selected.removeAll()
                }
                .disabled(mutating)
                if batchMode {
                    Menu("批量处理（\(selected.count) / 100 组）") {
                        Button("两者都保留") { Task { await batchResolve(.keepBoth) } }
                        Button("忽略所选") { Task { await batchResolve(.ignore) } }
                    }
                    .disabled(selected.isEmpty || mutating)
                }
            }
            ForEach(visiblePairs) { pair in
                if batchMode && pair.isPending {
                    Button { toggleSelection(pair.id) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: selected.contains(pair.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(Color.heAccent)
                                .accessibilityHidden(true)
                            pairRow(pair)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(mutating || (selected.count == 100 && !selected.contains(pair.id)))
                    .accessibilityAddTraits(selected.contains(pair.id) ? .isSelected : [])
                    .accessibilityIdentifier("dedup-pair-\(pair.id)")
                } else {
                    NavigationLink {
                        DedupPairDetailView(pair: pair) { message in
                            notice = message
                            actionError = nil
                            selected.remove(pair.id)
                            shelf.revision += 1
                            await refresh()
                        }
                    } label: {
                        pairRow(pair)
                    }
                    .disabled(mutating)
                    .accessibilityIdentifier("dedup-pair-\(pair.id)")
                }
            }
            if let pairError {
                RetryView(message: pairError) { Task { await loadPairs(page: requestedPage) } }
            } else if loadingPairs || loadedFilters != filters {
                ProgressView("读取重复候选")
            } else if visiblePairs.isEmpty {
                ContentUnavailableView("没有匹配的重复候选", systemImage: "square.on.square")
                    .listRowBackground(Color.clear)
            }
            if loadedFilters == filters, pageCount > 1 {
                PaginationBar(currentPage: currentPage, totalPages: pageCount, busy: loadingPairs || mutating) { page in
                    Task { await loadPairs(page: page) }
                }
            }
        } header: {
            Text("重复候选").id("dedup-results")
        }
    }

    private func pairRow(_ pair: DedupPair) -> some View {
        let level = DedupLevel(rawValue: pair.level)
        return HStack(spacing: 12) {
            Cover(name: pair.existing.coverPath, kind: pair.existing.kind)
                .frame(width: 48, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.thumbnail, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(pair.existing.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(pair.candidate.title).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                Text("\(level?.label ?? pair.level) · \(pair.similarity)% · \(pair.statusLabel)")
                    .font(.caption.weight(.medium)).foregroundStyle(level?.color ?? .secondary)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private func loadSummary() async {
        let request = UUID()
        summaryRequest = request
        do {
            let reply = try await shelf.api.get(DedupSummary.self, "dedup/summary")
            guard summaryRequest == request, !Task.isCancelled else { return }
            summary = reply
            summaryError = nil
            awaitingScanSummary = false
        } catch {
            guard summaryRequest == request, !Task.isCancelled else { return }
            summaryError = error.localizedDescription
        }
    }

    private func loadPairs(page target: Int) async {
        guard !Task.isCancelled else { return }
        let current = filters
        let request = UUID()
        pairRequest = request
        requestedPage = target
        if loadedFilters != current {
            loadedFilters = nil
            pairs = []
            currentPage = 1
            total = 0
        }
        loadingPairs = true
        pairError = nil
        defer { if pairRequest == request { loadingPairs = false } }

        let limit = pageSize
        do {
            let page = try await shelf.api.get(DedupPage.self, "dedup/candidates-page",
                                               query: current.query(offset: (target - 1) * limit, limit: limit))
            guard pairRequest == request, current == filters, !Task.isCancelled else { return }
            let lastPage = PaginationBar.pageCount(for: page.total, pageSize: limit)
            if target > lastPage {
                await loadPairs(page: lastPage)
                return
            }
            pairs = current.status == .resolved ? page.items.filter(\.isResolved) : page.items
            total = page.total
            currentPage = target
            loadedFilters = current
            selected.subtract(page.items.lazy.filter { !$0.isPending }.map(\.id))
        } catch {
            guard pairRequest == request, current == filters, !Task.isCancelled else { return }
            pairError = error.localizedDescription
        }
    }

    private func refresh() async {
        async let summaryRead: Void = loadSummary()
        await loadPairs(page: currentPage)
        await summaryRead
    }

    private func recheck() async {
        guard !scanActive else { return }
        await performMutation {
            let bytes = try await shelf.api.data("dedup/recheck", method: "POST").0
            let reply = try shelf.api.decode(DedupRecheckReply.self, bytes)
            awaitingScanSummary = true
            return "已将 \(reply.queued) / \(reply.total) 项媒体加入检测队列。"
        }
    }

    private func cleanupStale() async {
        guard let summary, summary.stalePairs > 0 else { return }
        await performMutation {
            let bytes = try await shelf.api.data("dedup/candidates-cleanup-stale", method: "POST").0
            let reply = try shelf.api.decode(DedupCleanupReply.self, bytes)
            return "已清理 \(reply.deleted) 组失效条目。"
        }
    }

    private func toggleSelection(_ id: Int) {
        if selected.contains(id) { selected.remove(id) }
        else if selected.count < 100 { selected.insert(id) }
    }

    private func batchResolve(_ action: DedupResolution) async {
        guard !selected.isEmpty else { return }
        let ids = selected.sorted()
        await performMutation {
            let bytes = try await shelf.api.data("dedup/candidates-batch-resolve", method: "POST",
                                                 body: ["pair_ids": ids, "action": action.rawValue]).0
            let reply = try shelf.api.decode(DedupBatchReply.self, bytes)
            selected.subtract(ids)
            shelf.revision += 1
            return "已处理 \(reply.processed) 组，跳过 \(reply.skipped) 组。"
        }
    }

    private func performMutation(_ action: () async throws -> String) async {
        guard !mutating else { return }
        mutating = true
        actionError = nil
        notice = nil
        defer { mutating = false }
        do { notice = try await action() }
        catch { actionError = error.localizedDescription }
        await refresh()
    }
}

private struct DedupPairDetailView: View {
    let pair: DedupPair
    let onUpdate: (String) async -> Void
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .body) private var columnWidth = 220
    @State private var confirmDelete = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                let level = DedupLevel(rawValue: pair.level)
                Text("\(level?.label ?? pair.level) · \(pair.similarity)% · \(pair.statusLabel)")
                    .font(.headline).foregroundStyle(level?.color ?? .secondary)
                if let reason = pair.reason, !reason.isEmpty { Text(reason).font(.subheadline) }
                if let note = pair.resolutionNote, !note.isEmpty {
                    Text(note).font(.subheadline).foregroundStyle(.secondary)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        mediaCard(pair.existing, heading: "现有媒体")
                            .frame(minWidth: columnWidth, idealWidth: columnWidth, maxWidth: .infinity)
                        mediaCard(pair.candidate, heading: "候选媒体")
                            .frame(minWidth: columnWidth, idealWidth: columnWidth, maxWidth: .infinity)
                    }
                    VStack(spacing: 12) {
                        mediaCard(pair.existing, heading: "现有媒体")
                        mediaCard(pair.candidate, heading: "候选媒体")
                    }
                }
                if let error { Text(error).font(.callout).foregroundStyle(.red) }
                if pair.isPending { actions }
            }
            .frame(maxWidth: 920, alignment: .leading)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("对比重复媒体")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("删除候选媒体文件？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除并丢弃", role: .destructive) { Task { await deleteCandidate() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("\(pair.candidate.title)\n\(pair.candidate.displayPath)\n此操作将删除本地文件，并阻止后续扫描、同步和下载重新导入此内容。")
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(DedupResolution.allCases, id: \.self) { action in
                Button { Task { await resolve(action) } } label: {
                    Text(action.label).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(action == .replacePath && (!pair.existing.isMissing || pair.candidate.isMissing))
                .accessibilityIdentifier(action.accessibilityID)
            }
            if !pair.existing.isMissing {
                Text("现有文件丢失后才可采用候选文件的路径。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Button(role: .destructive) { confirmDelete = true } label: {
                Label("删除候选文件", systemImage: "trash").frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            if busy { ProgressView("正在处理") }
        }
        .disabled(busy)
    }

    private func mediaCard(_ media: DedupMediaSummary, heading: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(heading).font(.headline)
            NavigationLink {
                MediaDetail(id: media.id)
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    Cover(name: media.coverPath, kind: media.kind)
                        .frame(height: 132)
                        .clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.thumbnail, style: .continuous))
                    HStack(alignment: .firstTextBaseline) {
                        Text(media.title).font(.subheadline.weight(.semibold))
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(busy)
            .accessibilityHint("打开媒体详情")
            Text(media.displayPath).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            if media.favorite { Label("已收藏", systemImage: "heart.fill").foregroundStyle(Color.heAccent) }
            if media.isMissing { Label("文件丢失", systemImage: "exclamationmark.circle").foregroundStyle(.orange) }
            LabeledContent("大小", value: media.fileSize.map {
                ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
            } ?? "未知")
            LabeledContent("尺寸", value: media.dimensions)
            if media.kind == .video || media.kind == .audio {
                LabeledContent("时长", value: media.duration.flatMap { $0 > 0 ? $0.clockTime : nil } ?? "未知")
            }
            if media.kind == .manga || (media.kind == .audio && media.pageCount != nil) {
                LabeledContent(media.kind == .audio ? "音轨" : "页数",
                               value: media.pageCount.flatMap { $0 > 0 ? String($0) : nil } ?? "未知")
            }
            LabeledContent("评分", value: media.rating > 0 ? "\(media.rating) / 5" : "未评分")
            LabeledContent("来源", value: media.sourceSite.flatMap { $0.isEmpty ? nil : $0 } ?? "未知")
        }
        .font(.footnote)
        .padding(HETheme.Inset.row)
        .frame(maxWidth: .infinity, alignment: .leading)
        .heSurface(radius: HETheme.Radius.field)
        .overlay {
            RoundedRectangle(cornerRadius: HETheme.Radius.field, style: .continuous)
                .strokeBorder(HETheme.hairline)
        }
    }

    private func resolve(_ action: DedupResolution) async {
        await submit {
            let bytes = try await shelf.api.data("dedup/candidates/\(pair.id)/resolve", method: "POST",
                                                 body: ["action": action.rawValue]).0
            let updated = try shelf.api.decode(DedupPair.self, bytes)
            return updated.statusLabel
        }
    }

    private func deleteCandidate() async {
        await submit {
            let bytes = try await shelf.api.data("dedup/media/\(pair.candidate.id)/file", method: "DELETE",
                                                 body: ["confirm": true], timeout: 120).0
            let reply = try shelf.api.decode(DedupDeleteReply.self, bytes)
            if reply.cleanupStatus != "completed" {
                let detail = reply.cleanupError ?? "本地文件清理待完成。"
                return "\(detail) 请到丢弃记录重试清理。"
            }
            return reply.fileDeleted ? "已删除候选文件并添加丢弃记录。" : "已添加候选媒体的丢弃记录。"
        }
    }

    private func submit(_ operation: () async throws -> String) async {
        guard !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let message = try await operation()
            await onUpdate(message)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
