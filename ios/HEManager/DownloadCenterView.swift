import SwiftUI

struct DownloadCenterView: View {
    @EnvironmentObject private var downloads: FavoriteDownloads
    @Environment(\.scenePhase) private var scenePhase
    @State private var loaded = false
    @State private var problem: String?
    @State private var retry = 0
    @State private var checked = false
    @State private var checking = false
    @State private var confirmClear = false
    @State private var refreshTick = 0

    private var pollingIDs: [String] {
        scenePhase == .active ? downloads.records.filter { downloads.shouldPoll($0.id) }.map(\.id) : []
    }

    var body: some View {
        List {
            if !loaded {
                if let problem { RetryView(message: problem) { retry += 1 } }
                else { ProgressView("读取任务") }
            } else {
                if let request = downloads.unconfirmed, !downloads.submitting {
                    Section("待确认的提交") {
                        LabeledContent(request.sourceName, value: "\(request.titles.count) 部作品")
                        Text("服务器可能已接收提交，但 App 没有收到任务编号。请先核对已知任务和媒体库。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("核对已知任务") {
                            Task {
                                checking = true
                                await downloads.refreshAll()
                                checked = true
                                checking = false
                            }
                        }.disabled(checking)
                        if checked {
                            Button("清除待确认记录", role: .destructive) { confirmClear = true }
                        }
                    }
                }
                Section("WNACG / ASMR 下载") {
                    if downloads.records.isEmpty, downloads.unconfirmed == nil {
                        Text("暂无 WNACG 或 ASMR 下载任务")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    ForEach(downloads.records) { record in
                        NavigationLink { DownloadJobView(jobID: record.id) } label: {
                            DownloadSummary(record: record, missing: downloads.missing.contains(record.id),
                                            error: downloads.errors[record.id])
                        }.accessibilityIdentifier("download-job-\(record.id)")
                    }
                }
                XJobsCenterSection().id("x-jobs-\(refreshTick)")
                PawchiveJobsCenterSection(refreshTrigger: refreshTick)
            }
        }
        .navigationTitle("下载任务")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: retry) { await load() }
        .task(id: pollingIDs) {
            while !pollingIDs.isEmpty, !Task.isCancelled {
                await downloads.refreshAll()
                try? await Task.sleep(for: .seconds(downloads.errors.isEmpty ? 2 : 5))
            }
        }
        .refreshable {
            await load()
            await downloads.refreshAll(includingFinished: true)
            refreshTick += 1
        }
        .onChange(of: downloads.unconfirmed != nil) { _, _ in checked = false }
        .alert("清除待确认记录？", isPresented: $confirmClear) {
            Button("保留记录", role: .cancel) {}
            Button("清除记录", role: .destructive) { downloads.clearUnconfirmed() }
        } message: {
            Text("如果服务器已接收原任务，重新提交可能会重复下载。")
        }
    }

    private func load() async {
        guard !loaded else { return }
        problem = nil
        do { try await downloads.load(); loaded = true }
        catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }
}

struct DownloadJobView: View {
    @EnvironmentObject private var shelf: Shelf
    let jobID: String
    @EnvironmentObject private var downloads: FavoriteDownloads
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?
    @State private var actionInProgress = false
    @State private var confirmCancel = false
    @State private var retryJob: String?

    private var polling: Bool { scenePhase == .active && downloads.shouldPoll(jobID) }

    var body: some View {
        List {
            if let record = downloads.record(jobID) {
                let job = record.job
                let missing = downloads.missing.contains(jobID)
                Section {
                    DownloadSummary(record: record, missing: missing, error: downloads.errors[jobID])
                    if !record.request.directory.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("服务器下载目录").font(.caption).foregroundStyle(.secondary)
                            Text(record.request.directory).font(.subheadline).textSelection(.enabled)
                        }
                    }
                    if !job.message.isEmpty {
                        Text(job.message).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if missing {
                    Button("移除本地记录", role: .destructive) {
                        downloads.removeMissing(jobID)
                        dismiss()
                    }
                } else if job.phase?.canCancel == true || (!job.needsPolling && !job.failedIDs.isEmpty) {
                    Section {
                        if job.phase?.canCancel == true {
                            Button("取消下载", role: .destructive) { confirmCancel = true }
                        }
                        if !job.needsPolling, !job.failedIDs.isEmpty {
                            Button("仅重试失败项（\(job.failedIDs.count)）") {
                                run {
                                    retryJob = try await downloads.submit(record.request.subset(job.failedIDs))
                                }
                            }
                        }
                    }.disabled(actionInProgress || downloads.submitting)
                }
                Section("作品明细") {
                    let results = Dictionary(job.results.map { ($0.itemId, $0) }, uniquingKeysWith: { _, latest in latest })
                    let tasks = Dictionary(job.tasks.map { ($0.itemId, $0) }, uniquingKeysWith: { _, latest in latest })
                    ForEach(record.request.titles.keys.sorted(), id: \.self) { id in
                        let result = results[id]
                        let task = tasks[id]
                        let title = record.request.titles[id] ?? "作品 \(id)"
                        if let mediaID = result?.localMediaId {
                            Button { shelf.openMedia(ViewerLaunch(id: mediaID)) } label: {
                                entryRow(title: title, task: task, result: result, job: job, unit: record.request.provider.fileUnit)
                            }
                            .tint(.primary)
                            .accessibilityIdentifier("download-result-\(id)")
                        } else {
                            entryRow(title: title, task: task, result: result, job: job, unit: record.request.provider.fileUnit)
                        }
                    }
                }
            }
        }
        .navigationTitle("下载详情")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $retryJob) { DownloadJobView(jobID: $0) }
        .task(id: polling) {
            guard polling else { return }
            while polling, !Task.isCancelled {
                await downloads.refresh(jobID)
                guard polling, !Task.isCancelled else { break }
                try? await Task.sleep(for: .seconds(downloads.errors[jobID] == nil ? 2 : 5))
            }
        }
        .refreshable { await downloads.refresh(jobID) }
        .confirmationDialog("取消这个下载任务？", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("取消下载", role: .destructive) { run { try await downloads.cancel(jobID) } }
            Button("继续下载", role: .cancel) {}
        }
        .alert("下载任务", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("好") { problem = nil }
        } message: { Text(problem ?? "") }
    }

    private func entryRow(title: String, task: DownloadEntry?, result: DownloadEntry?, job: FavoriteDownloadJob, unit: String) -> some View {
        let entry = result ?? task
        let raw = entry?.status ?? "pending"
        let status = raw == "pending" && [DownloadStatus.canceled, .interrupted].contains(job.phase)
            ? job.phase : DownloadStatus(rawValue: raw)
        return VStack(alignment: .leading, spacing: 5) {
            Text(entry?.title.flatMap { $0.isEmpty ? nil : $0 } ?? title).font(.subheadline.weight(.semibold))
            Label(result?.localMediaId == nil ? status?.title ?? raw : "已入库",
                  systemImage: status?.icon ?? "info.circle")
                .font(.caption).foregroundStyle(.secondary)
            if let count = task?.downloadedPages, let total = task?.totalPages, total > 0 {
                Text("\(count) / \(total) \(unit)").font(.caption).foregroundStyle(.secondary)
            }
            if let error = entry?.error { Text(error).font(.caption).foregroundStyle(.red) }
        }.accessibilityElement(children: .combine)
    }

    private func run(_ operation: @MainActor @escaping () async throws -> Void) {
        actionInProgress = true
        Task {
            defer { actionInProgress = false }
            do { try await operation() }
            catch { problem = error.localizedDescription }
        }
    }
}

private struct DownloadSummary: View {
    let record: DownloadRecord
    let missing: Bool
    let error: String?
    private var job: FavoriteDownloadJob { record.job }
    private var status: String {
        if missing { return "服务器已找不到该任务" }
        if job.phase == .completed, job.failed > 0 { return job.completed > 0 ? "部分失败" : "失败" }
        return job.phase?.title ?? job.status
    }
    private var statusIcon: String {
        if missing || (job.phase == .completed && job.failed > 0) { return "exclamationmark.circle" }
        return job.phase?.icon ?? "info.circle"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(record.request.sourceName, systemImage: record.request.provider == .wnacg ? "book.pages" : "waveform")
                .font(.headline)
            Label(status, systemImage: statusIcon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(job.failed > 0 || missing ? Color.red : Color.heAccent)
                .accessibilityIdentifier("download-status")
            if !job.currentBookTitle.isEmpty { Text(job.currentBookTitle).font(.subheadline) }
            if job.pagesTotal > 0, job.needsPolling {
                ProgressView(value: Double(min(job.pagesTotal, job.pagesDone)), total: Double(job.pagesTotal))
                    .accessibilityLabel("已处理\(record.request.provider.fileUnit)")
            } else if job.total > 0 {
                ProgressView(value: Double(min(job.total, job.completed + job.failed)), total: Double(job.total))
                    .accessibilityLabel("已处理作品")
            }
            Text("完成 \(job.completed) / \(job.total) 部，失败 \(job.failed) 部")
                .font(.footnote).monospacedDigit().foregroundStyle(.secondary)
            if job.pagesDone > 0 || job.pagesTotal > 0 {
                Text(job.pagesTotal > 0
                     ? "\(job.pagesDone) / \(job.pagesTotal) \(record.request.provider.fileUnit)"
                     : "已处理 \(job.pagesDone) \(record.request.provider.fileUnit)")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if job.downloadedBytes > 0 || job.bytesTotalKnown {
                let downloaded = ByteCountFormatter.string(fromByteCount: job.downloadedBytes, countStyle: .file)
                Text(job.bytesTotalKnown
                     ? downloaded + " / " + ByteCountFormatter.string(fromByteCount: job.bytesTotal, countStyle: .file)
                     : "已下载 " + downloaded)
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let error, !missing {
                Label("更新失败。\(error)", systemImage: "wifi.exclamationmark")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 5)
    }
}
