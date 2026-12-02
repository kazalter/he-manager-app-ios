import SwiftUI

struct ServerSettingsView: View {
    @EnvironmentObject private var shelf: Shelf
    @State private var folders: [SettingsFolder]?
    @State private var storage: SettingsStorage?
    @State private var backup: SettingsBackup?
    @State private var metadata: SettingsMetadata?
    @State private var sync: SettingsSync?
    @State private var proxy = ""
    @State private var savedProxy: String?
    @State private var feedback: [Area: String] = [:]
    @State private var errors: [Area: String] = [:]
    @State private var busy: Set<Area> = []
    @State private var loading = false
    @State private var forbidden = false
    @State private var showFolder = false
    @State private var showDefaultModel = false
    @State private var confirmation: Decision?
    @State private var scans: [Int: ScanExpectation] = [:]
    @State private var scanSummary: [Int: String] = [:]
    @State private var scanCycle = 0
    @State private var externalJob: SettingsExternalJob?
    @State private var externalCycle = 0
    @State private var externalScope = "all"
    @State private var externalLimit = 100
    @State private var syncEditor: SettingsSync.Source?

    private enum Area: Hashable { case folders, proxy, sync, storage, backup, metadata, external }
    private enum Decision {
        case remove(SettingsFolder), backup

        var title: String {
            switch self {
            case .remove: "移除媒体库目录？"
            case .backup: "立即备份数据库？"
            }
        }

        var message: String {
            switch self {
            case .remove(let folder): "将从媒体库移除「\(folder.path)」及其中的媒体记录。服务器上的源文件会保留。"
            case .backup: "服务器将创建一份在线数据库备份，并保留最近 7 份。"
            }
        }
    }

    var body: some View {
        Group {
            if forbidden {
                ContentUnavailableView("没有管理权限", systemImage: "lock.shield",
                                       description: Text("请使用管理员账号查看和修改服务器设置。"))
            } else {
                Form {
                    directories
                    network
                    autoSync
                    systemStorage
                    databaseBackup
                    metadataCoverage
                    Section("助手默认模型") {
                        Button("配置默认模型", systemImage: "slider.horizontal.3") {
                            showDefaultModel = true
                        }
                    }
                }
                .refreshable { await reload() }
            }
        }
        .navigationTitle("服务器设置")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("server-settings-view")
        .task { await reload() }
        .task(id: scanCycle) { await pollScans() }
        .task(id: externalCycle) { await pollExternalJob() }
        .sheet(isPresented: $showFolder) {
            SettingsFolderEditor(api: shelf.api) { folder in
                let previous = folders?.first { $0.id == folder.id }
                var next = (folders ?? []).filter { $0.id != folder.id }
                next.append(folder)
                folders = next.sorted { $0.id < $1.id }
                beginTracking([folder.id], previous: previous.map { [$0] } ?? [folder])
            }
        }
        .sheet(isPresented: $showDefaultModel) { SettingsDefaultModel(api: shelf.api) }
        .sheet(item: $syncEditor) { source in
            SettingsSyncEditor(source: source) { interval in
                try await updateSync(source, fields: ["auto_sync_interval_hours": interval])
            }
        }
        .alert(confirmation?.title ?? "", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), presenting: confirmation) { decision in
            switch decision {
            case .remove(let folder):
                Button("移除", role: .destructive) { Task { await removeFolder(folder) } }
            case .backup:
                Button("开始备份") { Task { await runBackup() } }
            }
            Button("取消", role: .cancel) {}
        } message: { decision in
            Text(decision.message)
        }
    }

    private var directories: some View {
        Section {
            if let folders {
                if folders.isEmpty { Text("尚未配置扫描目录").foregroundStyle(.secondary) }
                ForEach(folders) { folder in
                    directoryRow(folder)
                }
            } else if errors[.folders] == nil {
                ProgressView("正在读取目录")
            }
            Button("添加媒体库", systemImage: "folder.badge.plus") { showFolder = true }
                .disabled(folders == nil || busy.contains(.folders))
            Button("全部重新扫描", systemImage: "arrow.clockwise") {
                Task { await scanAll() }
            }
            .accessibilityIdentifier("settings-scan-button")
            .disabled(folders?.isEmpty != false || scansActive || busy.contains(.folders) || loading)
            if !scanSummary.isEmpty {
                let results = scanSummary.values
                let okCount = results.filter { $0 == "扫描完成" }.count
                let failCount = results.filter { $0 != "扫描完成" }.count
                Text("本轮扫描 · 成功 \(okCount) · 异常 \(failCount)")
                    .foregroundStyle(.secondary).font(.footnote)
            }
            feedbackRow(.folders)
        } header: {
            Text("媒体库目录")
        } footer: {
            Text("目录路径由服务器解析。添加目录时会自动排队扫描。")
        }
    }

    private func directoryRow(_ folder: SettingsFolder) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                Text(folder.path).font(.body.monospaced()).textSelection(.enabled)
                Spacer()
                Menu {
                    Button("重新扫描", systemImage: "arrow.clockwise") { Task { await scan(folder) } }
                    Button("移除目录", systemImage: "trash", role: .destructive) { confirmation = .remove(folder) }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                        .frame(minWidth: 44, minHeight: 30)
                }
                .accessibilityLabel("管理目录")
                .disabled(busy.contains(.folders) || scans[folder.id] != nil || folder.status == "scanning")
            }
            if folder.status == "scanning" || scans[folder.id] != nil {
                ProgressView(folder.status == "scanning" ? "扫描中" : "等待扫描").font(.caption)
            }
            Text(folder.details).font(.caption).foregroundStyle(.secondary)
            if let last = folder.lastScannedAt {
                Text("上次扫描 \(adminDate(last))").font(.caption).foregroundStyle(.secondary)
            }
            if let result = scanSummary[folder.id] {
                Text(result).font(.caption).foregroundStyle(result == "扫描完成" ? Color.secondary : .red)
            }
        }
        .padding(.vertical, 3)
    }

    private var network: some View {
        Section {
            TextField("HTTP 代理地址", text: $proxy, prompt: Text("http://127.0.0.1:7890"))
                .keyboardType(.URL).textContentType(.URL)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityLabel("HTTP 代理地址")
            Button("测试连通性", systemImage: "network") { Task { await testProxy() } }
            Button("保存代理", systemImage: "checkmark") { Task { await saveProxy() } }
                .accessibilityIdentifier("settings-save-button")
            feedbackRow(.proxy)
        } header: {
            Text("网络代理")
        } footer: {
            Text("HTTP 与 HTTPS 请求共用此代理。留空表示直连，适用于 WNACG、X 收藏和 Pawchive。")
        }
        .disabled(savedProxy == nil || busy.contains(.proxy) || loading)
    }

    private var autoSync: some View {
        Section("自动同步") {
            if let sync {
                LabeledContent("调度器", value: sync.schedulerRunning ? "运行中" : "已停止")
                if sync.sources.isEmpty { Text("尚未配置可同步的数据源").foregroundStyle(.secondary) }
                ForEach(sync.sources) { source in
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("\(source.sourceName) · \(source.displayType)", isOn: Binding(
                            get: { source.enabled }, set: { enabled in
                                Task { await setSyncEnabled(source, enabled: enabled) }
                            }
                        ))
                        Button("每 \(source.intervalHours) 小时同步") { syncEditor = source }
                            .buttonStyle(.borderless).font(.subheadline)
                        if let next = source.nextRunAt, source.enabled {
                            Text("下次同步 \(adminDate(next))").font(.caption).foregroundStyle(.secondary)
                        }
                        if source.running {
                            ProgressView("正在同步").font(.caption)
                        } else if let message = source.lastMessage, !message.isEmpty {
                            Text(message).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(busy.contains(.sync) || loading)
                }
            } else if errors[.sync] == nil {
                ProgressView("正在读取同步状态")
            }
            feedbackRow(.sync)
        }
    }

    private var systemStorage: some View {
        Section("存储状态") {
            if let storage {
                LabeledContent("服务器平台", value: storage.platform)
                LabeledContent("挂载保护", value: storage.requiresMount ? "启用" : "关闭")
                LabeledContent("存储哨兵文件", value: storage.configuredSentinel ?? "未配置")
            } else if errors[.storage] == nil {
                ProgressView("正在读取存储状态")
            }
            feedbackRow(.storage)
        }
    }

    private var databaseBackup: some View {
        Section("数据库备份") {
            if let backup {
                Label(backup.freshness.healthy ? "备份处于有效期内" : "暂无近期备份",
                      systemImage: backup.freshness.healthy ? "checkmark.circle" : "exclamationmark.circle")
                    .foregroundStyle(backup.freshness.healthy ? Color.green : .orange)
                LabeledContent("备份目录") { Text(backup.backupDir).textSelection(.enabled) }
                LabeledContent("已保留", value: "\(backup.freshness.totalBackups) 份")
                if let latest = backup.backups.first {
                    LabeledContent("最近备份") {
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(latest.name)
                            Text("\(adminDate(latest.modifiedAt)) · \(latest.sizeBytes.formatted(.byteCount(style: .file)))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } else if errors[.backup] == nil {
                ProgressView("正在读取备份状态")
            }
            if busy.contains(.backup) {
                ProgressView("正在创建在线备份")
            } else {
                Button("立即备份", systemImage: "externaldrive.badge.plus") { confirmation = .backup }
                    .accessibilityIdentifier("settings-backup-button")
                    .disabled(loading)
            }
            feedbackRow(.backup)
        }
    }

    @ViewBuilder private var metadataCoverage: some View {
        Section("元数据与标签索引") {
            if let metadata {
                LabeledContent("已打标媒体", value: "\(metadata.taggedMedia) / \(metadata.totalMedia)")
                LabeledContent("已识别作者", value: "\(metadata.withArtist) / \(metadata.totalMedia)")
                LabeledContent("漫画档案", value: "\(metadata.mangaProfiled) / \(metadata.mangaTotal)")
                LabeledContent("WNACG 详情缓存", value: "\(metadata.mangaWnacgWithSidecar) / \(metadata.mangaWnacgTotal)")
                LabeledContent("ASMR 详情缓存", value: "\(metadata.audioWithSidecar) / \(metadata.audioTotal)")
                LabeledContent("有效标签", value: "\(metadata.totalTags)")
            } else if errors[.metadata] == nil {
                ProgressView("正在读取元数据覆盖率")
            }
            if busy.contains(.metadata) {
                ProgressView("服务器正在补充元数据")
            } else {
                Button("补充本地元数据") { Task { await backfill(videoOnly: false) } }
                    .disabled(loading || busy.contains(.external) || externalJob?.active == true)
                Button("补充视频尺寸与时长") { Task { await backfill(videoOnly: true) } }
                    .disabled(loading || busy.contains(.external) || externalJob?.active == true)
            }
            feedbackRow(.metadata)
        }
        Section("外部详情标签") {
            Picker("来源", selection: $externalScope) {
                Text("WNACG + ASMR").tag("all")
                Text("仅 WNACG").tag("wnacg")
                Text("仅 ASMR").tag("asmr")
            }
            .disabled(externalJob?.active == true || busy.contains(.external))
            Picker("单批数量", selection: $externalLimit) {
                ForEach([50, 100, 300], id: \.self) { Text("\($0) 项").tag($0) }
            }
            .disabled(externalJob?.active == true || busy.contains(.external))
            if let job = externalJob, job.active {
                VStack(alignment: .leading, spacing: 6) {
                    if job.total > 0 {
                        ProgressView(value: min(Double(job.completed + job.failed), Double(job.total)),
                                     total: Double(job.total))
                    } else {
                        ProgressView("准备抓取")
                    }
                    Text(job.summary).font(.footnote)
                    if !job.currentTitle.isEmpty { Text(job.currentTitle).font(.caption).foregroundStyle(.secondary) }
                }
                Button("取消抓取", role: .destructive) { Task { await cancelExternal() } }
                    .disabled(busy.contains(.external))
            } else {
                Button("抓取 WNACG / ASMR 详情标签") { Task { await startExternal() } }
                    .disabled(loading || busy.contains(.external) || busy.contains(.metadata))
            }
            feedbackRow(.external)
        }
    }

    @ViewBuilder
    private func feedbackRow(_ area: Area) -> some View {
        if let message = feedback[area] { Text(message).font(.footnote).foregroundStyle(.secondary) }
        if let error = errors[area] {
            Text(error).font(.footnote).foregroundStyle(.red)
            if area != .external {
                Button("重新读取服务器设置") { Task { await reload() } }.disabled(loading)
            }
        }
    }

    private var api: API { shelf.api }
    private var scansActive: Bool { !scans.isEmpty || folders?.contains { $0.status == "scanning" } == true }
    private var proxyBody: [String: Any] { ["proxy": proxy.trimmingCharacters(in: .whitespacesAndNewlines)] }

    private func reload() async {
        guard !loading, busy.isEmpty else { return }
        loading = true
        defer { loading = false }
        do {
            updateFolderStatus(try await api.get([SettingsFolder].self, "folders"))
            forbidden = false
            errors[.folders] = nil
            scanCycle += 1
        } catch {
            if (error as? ServerError)?.status == 403 { forbidden = true; return }
            if !Task.isCancelled { errors[.folders] = adminErrorMessage(error) }
        }
        guard !Task.isCancelled else { return }
        async let proxyResult = read(SettingsProxy.self, "external/proxy", area: .proxy)
        async let syncResult = read(SettingsSync.self, "auto-sync/status", area: .sync)
        async let storageResult = read(SettingsStorage.self, "system/storage/status", area: .storage)
        async let backupResult = read(SettingsBackup.self, "system/backup/status", area: .backup)
        async let metadataResult = read(SettingsMetadata.self, "system/metadata/stats", area: .metadata)
        let (proxyConfig, syncStatus, storageStatus, backupStatus, coverage) =
            await (proxyResult, syncResult, storageResult, backupResult, metadataResult)
        if let proxyConfig {
            let value = proxyConfig.proxy ?? ""
            if savedProxy == nil || proxy == savedProxy { proxy = value }
            savedProxy = value
        }
        if let syncStatus { sync = syncStatus }
        if let storageStatus { storage = storageStatus }
        if let backupStatus { backup = backupStatus }
        if let coverage { metadata = coverage }
    }

    private func read<T: Decodable & Sendable>(_ type: T.Type, _ path: String, area: Area) async -> T? {
        do {
            let value = try await api.get(type, path)
            errors[area] = nil
            return value
        } catch {
            if !Task.isCancelled { errors[area] = adminErrorMessage(error) }
            return nil
        }
    }

    private func perform(_ area: Area, operation: () async throws -> Void) async {
        guard !busy.contains(area) else { return }
        busy.insert(area)
        feedback[area] = nil
        errors[area] = nil
        defer { busy.remove(area) }
        do { try await operation() }
        catch { if !Task.isCancelled { errors[area] = adminErrorMessage(error) } }
    }

    private func saveProxy() async {
        await perform(.proxy) {
            let response = try await api.data("external/proxy", method: "PATCH", body: proxyBody).0
            proxy = try api.decode(SettingsProxy.self, response).proxy ?? ""
            savedProxy = proxy
            feedback[.proxy] = "代理设置已保存。"
        }
    }

    private func testProxy() async {
        await perform(.proxy) {
            let response = try await api.data("external/proxy/test", method: "POST", body: proxyBody).0
            feedback[.proxy] = try api.decode(SettingsMessage.self, response).message
        }
    }

    private func scanAll() async {
        await perform(.folders) {
            let previous = folders ?? []
            let bytes = try await api.data("folders/scan-all", method: "POST").0
            let result = try api.decode(SettingsScanAll.self, bytes)
            scanSummary = [:]
            beginTracking(result.queuedFolderIds, previous: previous)
            feedback[.folders] = "已为 \(result.queuedCount) / \(result.totalCount) 个目录提交扫描。"
        }
    }

    private func scan(_ folder: SettingsFolder) async {
        await perform(.folders) {
            _ = try await api.data("folders/\(folder.id)/scan", method: "POST")
            beginTracking([folder.id], previous: [folder])
        }
    }

    private func removeFolder(_ folder: SettingsFolder) async {
        await perform(.folders) {
            _ = try await api.data("folders/\(folder.id)", method: "DELETE")
            folders?.removeAll { $0.id == folder.id }
            scanSummary[folder.id] = nil
            feedback[.folders] = "已移除目录。"
        }
    }

    private func beginTracking(_ ids: [Int], previous: [SettingsFolder]) {
        for id in ids {
            let baseline = previous.first { $0.id == id }
            scans[id] = ScanExpectation(lastScan: baseline?.lastScannedAt, lastStatus: baseline?.status)
            scanSummary[id] = nil
        }
        scanCycle += 1
    }

    private func pollScans() async {
        while scansActive && !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(2))
                let rows = try await api.get([SettingsFolder].self, "folders")
                try Task.checkCancellation()
                updateFolderStatus(rows)
                errors[.folders] = nil
            } catch {
                guard !Task.isCancelled else { return }
                errors[.folders] = adminErrorMessage(error)
                if (error as? ServerError)?.status == 403 { return }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private func updateFolderStatus(_ rows: [SettingsFolder]) {
        let previous = folders ?? []
        folders = rows
        let scanning = rows.contains { $0.status == "scanning" }
        for folder in rows {
            let id = folder.id
            if folder.status == "scanning" {
                if scans[id] == nil {
                    scans[id] = ScanExpectation(lastScan: folder.lastScannedAt, lastStatus: folder.status)
                    scanSummary[id] = nil
                }
                scans[id]?.started = true
                scans[id]?.idleReads = 0
            } else if var scan = scans[id] {
                let scanned = folder.lastScannedAt != nil && folder.lastScannedAt != scan.lastScan
                let failed = folder.status == "error" && (scan.started || scan.lastStatus != "error")
                scan.idleReads = scanning ? 0 : scan.idleReads + 1
                if scanned || failed || scan.idleReads >= 5 {
                    scans[id] = nil
                    scanSummary[id] = failed ? "扫描出错" : scanned ? "扫描完成" : "服务器未确认扫描完成"
                } else {
                    scans[id] = scan
                }
            } else if previous.contains(where: { $0.id == id && $0.status == "scanning" }) {
                scanSummary[id] = folder.status == "error" ? "扫描出错" : "扫描完成"
            }
        }
        let ids = Set(rows.map(\.id))
        scans = scans.filter { ids.contains($0.key) }
    }

    private func setSyncEnabled(_ source: SettingsSync.Source, enabled: Bool) async {
        await perform(.sync) {
            try await patchSync(source, fields: ["auto_sync_enabled": enabled])
        }
    }

    private func updateSync(_ source: SettingsSync.Source, fields: [String: Any]) async throws {
        guard !busy.contains(.sync) else { throw ServerError("正在保存同步设置，请稍候。") }
        busy.insert(.sync)
        defer { busy.remove(.sync) }
        try await patchSync(source, fields: fields)
    }

    private func patchSync(_ source: SettingsSync.Source, fields: [String: Any]) async throws {
        guard ["wnacg", "x"].contains(source.sourceType) else { throw ServerError("此来源暂不支持自动同步。") }
        let data = try await api.data("auto-sync/\(source.sourceType)/\(source.sourceId)", method: "PATCH", body: fields).0
        let reply = try api.decode(SettingsSync.Update.self, data)
        if let index = sync?.sources.firstIndex(where: { $0.id == source.id }) {
            sync?.sources[index].enabled = reply.autoSyncEnabled
            sync?.sources[index].intervalHours = reply.autoSyncIntervalHours
            sync?.sources[index].nextRunAt = reply.autoSyncNextRunAt
        }
        if let latest = await read(SettingsSync.self, "auto-sync/status", area: .sync) { sync = latest }
    }

    private func runBackup() async {
        await perform(.backup) {
            let data = try await api.data("system/backup/run", method: "POST", timeout: 120).0
            let reply = try api.decode(SettingsBackup.Result.self, data)
            feedback[.backup] = "已创建 \(reply.backupName)，保留 \(reply.keptBackups) 份备份。"
            if let latest = await read(SettingsBackup.self, "system/backup/status", area: .backup) { backup = latest }
        }
    }

    private func backfill(videoOnly: Bool) async {
        await perform(.metadata) {
            let route = videoOnly ? "system/backfill-video-metadata" : "system/backfill-metadata"
            let query = videoOnly ? [] : [URLQueryItem(name: "limit", value: "10000")]
            let data = try await api.data(route, query: query, method: "POST", timeout: 900).0
            let reply = try api.decode(SettingsMetadata.Result.self, data)
            var summary = "已检查 \(reply.checked) 项，更新 \(reply.updated) 项"
            if let skipped = reply.skippedMissing { summary += "，跳过缺失文件 \(skipped) 项" }
            if let tags = reply.tagsAttached { summary += "，新增标签 \(tags) 条" }
            if let artists = reply.artistFilled { summary += "，补充作者 \(artists) 项" }
            if let profiles = reply.mangaProfilesCreated { summary += "，补充漫画档案 \(profiles) 份" }
            if let noise = reply.noiseTagsDeleted, noise > 0 { summary += "，清理噪声标签 \(noise) 个" }
            feedback[.metadata] = summary + "。"
            if let stats = reply.stats { metadata = stats }
            else if let stats = await read(SettingsMetadata.self, "system/metadata/stats", area: .metadata) { metadata = stats }
        }
    }

    private func startExternal() async {
        await perform(.external) {
            let query: [URLQueryItem] = [
                .init(name: "limit", value: String(externalLimit)), .init(name: "delay_seconds", value: "1.0"),
                .init(name: "include_wnacg", value: String(externalScope != "asmr")),
                .init(name: "include_asmr", value: String(externalScope != "wnacg"))
            ]
            let data = try await api.data("system/backfill-external-metadata", query: query, method: "POST").0
            let job = try api.decode(SettingsExternalJob.self, data)
            externalJob = job
            if job.active { externalCycle += 1 }
            else { await finishExternal(job) }
        }
    }

    private func cancelExternal() async {
        guard let job = externalJob, job.active else { return }
        await perform(.external) {
            let data = try await api.data("system/backfill-external-metadata/\(job.jobId)/cancel", method: "POST").0
            let updated = try api.decode(SettingsExternalJob.self, data)
            externalJob = updated
            if !updated.active { await finishExternal(updated) }
        }
    }

    private func pollExternalJob() async {
        while let job = externalJob, job.active, !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(2))
                let updated = try await api.get(SettingsExternalJob.self, "system/backfill-external-metadata/\(job.jobId)")
                guard !Task.isCancelled, externalJob?.jobId == job.jobId, externalJob?.active == true else { return }
                externalJob = updated
                errors[.external] = nil
                if !updated.active { await finishExternal(updated) }
            } catch {
                guard !Task.isCancelled else { return }
                errors[.external] = adminErrorMessage(error)
                if [403, 404].contains((error as? ServerError)?.status ?? 0) {
                    externalJob = nil
                    return
                }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private func finishExternal(_ job: SettingsExternalJob) async {
        feedback[.external] = job.message.isEmpty ? job.summary : "\(job.message) · \(job.summary)"
        if let coverage = await read(SettingsMetadata.self, "system/metadata/stats", area: .metadata) { metadata = coverage }
    }
}

private struct ScanExpectation {
    let lastScan: String?
    let lastStatus: String?
    var started = false
    var idleReads = 0
}

private enum SettingsScanMode: String, CaseIterable {
    case auto, video, image, manga, audio, audioWork = "audio_work"

    var label: String {
        switch self {
        case .auto: "自动"
        case .video: "视频"
        case .image: "杂图"
        case .manga: "漫画"
        case .audio: "音频（单文件）"
        case .audioWork: "音频作品"
        }
    }
}

private struct SettingsFolder: Decodable, Identifiable {
    let id: Int
    let path: String
    let scanMode: String
    let status: String
    let lastScannedAt: String?
    let thumbnailEnabled: Bool
    let thumbnailInterval: Int

    var details: String {
        var labels = [SettingsScanMode(rawValue: scanMode)?.label ?? scanMode]
        if ["video", "auto"].contains(scanMode) {
            labels.append(thumbnailEnabled ? "预览 \(thumbnailInterval) 秒" : "预览关闭")
        }
        if status == "idle" { labels.append("空闲") }
        if status == "error" { labels.append("扫描出错") }
        return labels.joined(separator: " · ")
    }
}

private struct SettingsScanAll: Decodable {
    let queuedCount: Int
    let totalCount: Int
    let queuedFolderIds: [Int]
}

private struct SettingsProxy: Decodable { let proxy: String? }
private struct SettingsMessage: Decodable { let message: String }

private struct SettingsStorage: Decodable {
    let configuredSentinel: String?
    let requireMount: String
    let platform: String

    var requiresMount: Bool { ["1", "true", "on", "yes"].contains(requireMount.lowercased()) }
}

private struct SettingsBackup: Decodable {
    struct Freshness: Decodable {
        let healthy: Bool
        let totalBackups: Int
    }
    struct Entry: Decodable {
        let name: String
        let modifiedAt: String
        let sizeBytes: Int64
    }
    struct Result: Decodable {
        let backupName: String
        let keptBackups: Int
    }
    let backupDir: String
    let freshness: Freshness
    let backups: [Entry]
}

private struct SettingsMetadata: Decodable {
    struct Result: Decodable {
        let checked: Int
        let updated: Int
        let skippedMissing: Int?
        let tagsAttached: Int?
        let artistFilled: Int?
        let mangaProfilesCreated: Int?
        let noiseTagsDeleted: Int?
        let stats: SettingsMetadata?
    }
    let totalMedia: Int
    let taggedMedia: Int
    let totalTags: Int
    let withArtist: Int
    let mangaTotal: Int
    let mangaProfiled: Int
    let mangaWnacgTotal: Int
    let mangaWnacgWithSidecar: Int
    let audioTotal: Int
    let audioWithSidecar: Int
}

private struct SettingsExternalJob: Decodable {
    let jobId: String
    let status: String
    let total: Int
    let completed: Int
    let failed: Int
    let tagsAttached: Int
    let currentTitle: String
    let message: String

    var active: Bool { ["queued", "preparing", "running"].contains(status) }
    var summary: String { "\(completed + failed) / \(total) 项 · 成功 \(completed) · 失败 \(failed) · 新增标签 \(tagsAttached)" }
}

private struct SettingsSync: Decodable {
    struct Source: Decodable, Identifiable {
        let sourceType: String
        let sourceId: Int
        let sourceName: String
        let running: Bool
        let lastMessage: String?
        var enabled: Bool
        var intervalHours: Int
        var nextRunAt: String?

        var id: String { "\(sourceType)/\(sourceId)" }
        var displayType: String { sourceType == "wnacg" ? "WNACG" : sourceType.uppercased() }
    }
    struct Update: Decodable {
        let autoSyncEnabled: Bool
        let autoSyncIntervalHours: Int
        let autoSyncNextRunAt: String?
    }
    let schedulerRunning: Bool
    var sources: [Source]
}

private struct SettingsFolderEditor: View {
    @Environment(\.dismiss) private var dismiss
    let api: API
    let didSave: (SettingsFolder) -> Void
    @State private var path = ""
    @State private var mode = SettingsScanMode.auto
    @State private var thumbnails = true
    @State private var interval = 1
    @State private var busy = false
    @State private var problem: String?
    @State private var lookup = ""
    @State private var matches: [String]?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("服务器上的绝对路径", text: $path)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    DisclosureGroup("在服务器上按目录名查找") {
                        TextField("目录名", text: $lookup).autocorrectionDisabled()
                        Button("查找", systemImage: "magnifyingglass") { Task { await search() } }
                            .disabled(lookup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if let matches {
                            if matches.isEmpty { Text("没有找到匹配目录").foregroundStyle(.secondary) }
                            ForEach(matches, id: \.self) { match in
                                Button(match) { path = match }
                            }
                        }
                    }
                } header: {
                    Text("媒体库目录")
                } footer: {
                    Text("使用服务器可访问的路径。再次添加同一路径会更新其扫描设置。")
                }
                Section("扫描设置") {
                    Picker("扫描类型", selection: $mode) {
                        ForEach(SettingsScanMode.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    if mode == .auto || mode == .video {
                        Toggle("生成视频预览", isOn: $thumbnails)
                        if thumbnails { Stepper("预览间隔 \(interval) 秒", value: $interval, in: 1...60) }
                    }
                }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .navigationTitle("添加媒体库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() }
                    else { Button("添加") { Task { await save() } }.disabled(trimmedPath.isEmpty) }
                }
            }
        }
    }

    private var trimmedPath: String { path.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func search() async {
        struct Results: Decodable { let results: [String] }
        guard !busy else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            let query = [URLQueryItem(name: "name", value: lookup.trimmingCharacters(in: .whitespacesAndNewlines))]
            matches = try await api.get(Results.self, "search-folder", query: query).results
        } catch {
            problem = adminErrorMessage(error)
        }
    }

    private func save() async {
        guard !busy, !trimmedPath.isEmpty else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            let fields: [String: Any] = ["path": trimmedPath, "scan_mode": mode.rawValue,
                                         "thumbnail_enabled": thumbnails, "thumbnail_interval": interval]
            let bytes = try await api.data("folders", method: "POST", body: fields).0
            didSave(try api.decode(SettingsFolder.self, bytes))
            dismiss()
        } catch {
            problem = adminErrorMessage(error)
        }
    }
}

private struct SettingsSyncEditor: View {
    @Environment(\.dismiss) private var dismiss
    let source: SettingsSync.Source
    let onSave: (Int) async throws -> Void
    @State private var interval: Int
    @State private var saving = false
    @State private var problem: String?

    init(source: SettingsSync.Source, onSave: @escaping (Int) async throws -> Void) {
        self.source = source
        self.onSave = onSave
        _interval = State(initialValue: source.intervalHours)
    }

    var body: some View {
        NavigationStack {
            Form {
                Stepper("每 \(interval) 小时同步", value: $interval, in: 1...168).disabled(saving)
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .interactiveDismissDisabled(saving)
            .navigationTitle(source.sourceName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await save() } }.disabled(saving)
                }
            }
        }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            try await onSave(interval)
            dismiss()
        } catch {
            problem = adminErrorMessage(error)
        }
    }
}

private struct SettingsDefaultModel: View {
    private struct Model: Decodable {
        let deepseekConfigured: Bool
        let model: String
        let baseUrl: String
        let keySaved: Bool
        let envKeyPresent: Bool
    }

    @Environment(\.dismiss) private var dismiss
    let api: API
    @State private var config: Model?
    @State private var model = ""
    @State private var address = ""
    @State private var key = ""
    @State private var saving = false
    @State private var confirmClear = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                if let config {
                    LabeledContent("API Key", value: config.envKeyPresent ? "环境变量已配置" :
                                   config.deepseekConfigured ? "已配置" : "未配置")
                    TextField("API 地址", text: $address).keyboardType(.URL)
                    TextField("模型", text: $model)
                    SecureField("API Key（留空保留现有密钥）", text: $key)
                    if config.keySaved {
                        Button("清除保存的 API Key", role: .destructive) { confirmClear = true }
                    }
                } else if problem == nil {
                    ProgressView("正在读取模型配置")
                }
                if let problem {
                    Text(problem).foregroundStyle(.red)
                    if config == nil { Button("重试") { Task { await load() } } }
                }
            }
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .navigationTitle("助手默认模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() }
                    else { Button("保存") { Task { await save(clear: false) } }.disabled(config == nil) }
                }
            }
            .task { await load() }
            .alert("清除保存的 API Key？", isPresented: $confirmClear) {
                Button("清除", role: .destructive) { Task { await save(clear: true) } }
                Button("取消", role: .cancel) {}
            } message: {
                Text("使用默认配置的助手可能暂时无法连接模型。")
            }
        }
    }

    private func load() async {
        do {
            assign(try await api.get(Model.self, "ai/recommendations/status"))
            problem = nil
        } catch where !Task.isCancelled {
            problem = adminErrorMessage(error)
        } catch {}
    }

    private func assign(_ value: Model) {
        config = value
        model = value.model
        address = value.baseUrl
        key = ""
    }

    private func save(clear: Bool) async {
        guard !saving else { return }
        saving = true
        problem = nil
        defer { saving = false }
        var fields: [String: Any] = ["clear_api_key": clear]
        if !clear {
            fields["model"] = model.trimmingCharacters(in: .whitespacesAndNewlines)
            fields["base_url"] = address.trimmingCharacters(in: .whitespacesAndNewlines)
            let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !secret.isEmpty { fields["api_key"] = secret }
        }
        do {
            let data = try await api.data("ai/recommendations/config", method: "PUT", body: fields).0
            assign(try api.decode(Model.self, data))
            dismiss()
        } catch {
            problem = adminErrorMessage(error)
        }
    }
}
