import SwiftUI

struct PawchiveJobsCenterSection: View {
    var refreshTrigger: Int = 0
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.scenePhase) private var scenePhase
    @State private var state: ServiceState = .loading
    @State private var jobs: [PawchiveDownloadJob] = []
    @State private var loadingJobs = false
    @State private var jobsError: String?
    @State private var reloadTick = 0

    private enum ServiceState: Equatable {
        case loading
        case enabled
        case disabled(String)
        case failed(String)
    }

    private var hasActiveJobs: Bool {
        scenePhase == .active && state == .enabled && jobs.contains { !$0.isTerminal }
    }

    var body: some View {
        Section {
            switch state {
            case .loading:
                HStack(spacing: 10) {
                    ProgressView()
                    Text("检查 Pawchive 下载服务")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            case .disabled(let reason):
                VStack(alignment: .leading, spacing: 6) {
                    Label("Pawchive 服务未启用", systemImage: "pawprint")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                .accessibilityIdentifier("pawchive-disabled")
            case .failed(let message):
                RetryView(message: message) { reloadTick += 1 }
            case .enabled:
                if let jobsError, jobs.isEmpty {
                    RetryView(message: jobsError) { Task { await loadJobs() } }
                } else if loadingJobs && jobs.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("读取 Pawchive 任务")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if jobs.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("暂无 Pawchive 下载任务", systemImage: "arrow.down.circle")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("在 Pawchive 作者作品中勾选帖子或附件后提交下载。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    if let jobsError {
                        Label("刷新失败：\(jobsError)", systemImage: "wifi.exclamationmark")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(jobs) { job in
                        NavigationLink {
                            PawchiveDownloadJobDetailView(jobID: job.id)
                        } label: {
                            PawchiveJobSummaryRow(job: job)
                        }
                        .accessibilityIdentifier("pawchive-job-\(job.id)")
                    }
                }
            }
        } header: {
            HStack {
                Text("Pawchive 下载")
                Spacer()
                if state == .enabled {
                    Button {
                        Task { await loadJobs() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.footnote)
                            .accessibilityLabel("刷新 Pawchive 下载任务")
                    }
                    .disabled(loadingJobs)
                }
            }
        }
        .task(id: "\(refreshTrigger)-\(reloadTick)") {
            await bootstrap()
        }
        .task(id: hasActiveJobs) {
            guard hasActiveJobs else { return }
            while hasActiveJobs, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(jobsError == nil ? 2.5 : 5))
                guard hasActiveJobs, !Task.isCancelled else { break }
                await loadJobs(silent: true)
            }
        }
    }

    @MainActor
    private func bootstrap() async {
        if case .enabled = state {
            await loadJobs()
            return
        }
        state = .loading
        do {
            _ = try await shelf.api.pawchiveCapabilities()
            try Task.checkCancellation()
            state = .enabled
            await loadJobs()
        } catch let error as PawchiveAPIError where error.isDisabled {
            if !Task.isCancelled {
                state = .disabled(error.message)
                jobs = []
            }
        } catch {
            if !Task.isCancelled {
                state = .failed(error.localizedDescription)
            }
        }
    }

    @MainActor
    private func loadJobs(silent: Bool = false) async {
        if !silent { loadingJobs = true }
        defer { if !silent { loadingJobs = false } }
        do {
            let fetched = try await shelf.api.pawchiveDownloads()
            try Task.checkCancellation()
            jobs = fetched
            jobsError = nil
        } catch let error as PawchiveAPIError where error.isDisabled {
            if !Task.isCancelled {
                state = .disabled(error.message)
                jobs = []
            }
        } catch {
            if !Task.isCancelled {
                jobsError = error.localizedDescription
            }
        }
    }
}

struct PawchiveDownloadsView: View {
    @State private var refreshTrigger = 0

    var body: some View {
        List {
            PawchiveJobsCenterSection(refreshTrigger: refreshTrigger)
        }
        .navigationTitle("Pawchive 下载任务")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            refreshTrigger += 1
        }
    }
}

struct PawchiveDownloadJobDetailView: View {
    let jobID: String
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.scenePhase) private var scenePhase
    @State private var job: PawchiveDownloadJob?
    @State private var loading = false
    @State private var loadError: String?
    @State private var actionError: String?
    @State private var actionNotice: String?
    @State private var actionBusy = false
    @State private var confirmCancel = false
    @State private var retryJobID: String?
    @State private var knownMediaIDs: Set<Int> = []

    private var shouldPoll: Bool {
        scenePhase == .active && job != nil && job?.isTerminal == false
    }

    var body: some View {
        List {
            if let job {
                Section {
                    PawchiveJobSummaryRow(job: job, showShortID: true)
                    if !job.message.isEmpty {
                        Text(job.message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let retryAfter = job.retryAfter, !retryAfter.isEmpty {
                        Label("建议等待 \(retryAfter) 秒后重试", systemImage: "hourglass")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    if let loadError {
                        Label("状态更新失败：\(loadError)", systemImage: "wifi.exclamationmark")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if let actionNotice {
                    Section {
                        Label(actionNotice, systemImage: "checkmark.circle")
                            .font(.footnote)
                            .foregroundStyle(.green)
                    }
                }

                if job.canCancel || job.canRetry {
                    Section {
                        if job.canCancel {
                            Button("取消下载", role: .destructive) {
                                confirmCancel = true
                            }
                            .accessibilityIdentifier("pawchive-job-cancel")
                        }
                        if job.canRetry {
                            Button {
                                Task { await retryFailed() }
                            } label: {
                                if actionBusy {
                                    HStack(spacing: 8) {
                                        ProgressView()
                                        Text("正在重新排队")
                                    }
                                } else {
                                    Label("重试失败附件", systemImage: "arrow.clockwise")
                                }
                            }
                            .accessibilityIdentifier("pawchive-job-retry")
                        }
                    }
                    .disabled(actionBusy)
                }

                Section("附件明细") {
                    let attachments = job.attachments ?? []
                    if attachments.isEmpty {
                        Text(job.isTerminal ? "服务端未返回附件明细。" : "任务准备中，正在获取附件列表…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(attachments) { attachment in
                            if let mediaID = attachment.resolvedMediaID {
                                NavigationLink {
                                    MediaDetail(id: mediaID)
                                } label: {
                                    PawchiveAttachmentStatusRow(attachment: attachment)
                                }
                                .accessibilityIdentifier("pawchive-attachment-media-\(mediaID)")
                            } else {
                                PawchiveAttachmentStatusRow(attachment: attachment)
                            }
                        }
                    }
                }
            } else if let loadError {
                RetryView(message: loadError) { Task { await refresh(silent: false) } }
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("读取任务详情")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("任务详情")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $retryJobID) { nextID in
            PawchiveDownloadJobDetailView(jobID: nextID)
        }
        .task(id: jobID) {
            await refresh(silent: false)
        }
        .task(id: shouldPoll) {
            guard shouldPoll else { return }
            while shouldPoll, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(loadError == nil ? 2 : 5))
                guard shouldPoll, !Task.isCancelled else { break }
                await refresh(silent: true)
            }
        }
        .refreshable {
            await refresh(silent: false)
        }
        .confirmationDialog("取消这个 Pawchive 下载任务？", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("取消下载", role: .destructive) {
                Task { await cancelJob() }
            }
            Button("继续下载", role: .cancel) {}
        }
        .alert("下载任务", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("好") { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    @MainActor
    private func refresh(silent: Bool) async {
        if !silent { loading = true }
        defer { if !silent { loading = false } }
        do {
            let fetched = try await shelf.api.pawchiveDownloadDetail(jobId: jobID)
            try Task.checkCancellation()
            let updatedMediaIDs = Set((fetched.attachments ?? []).compactMap(\.resolvedMediaID))
            if !knownMediaIDs.isEmpty && updatedMediaIDs != knownMediaIDs {
                shelf.revision += 1
            } else if knownMediaIDs.isEmpty && !updatedMediaIDs.isEmpty && job != nil {
                shelf.revision += 1
            }
            knownMediaIDs = updatedMediaIDs
            job = fetched
            loadError = nil
        } catch {
            if !Task.isCancelled {
                loadError = error.localizedDescription
            }
        }
    }

    @MainActor
    private func cancelJob() async {
        guard !actionBusy else { return }
        actionBusy = true
        actionNotice = nil
        defer { actionBusy = false }
        do {
            let updated = try await shelf.api.pawchiveCancelDownload(jobId: jobID)
            job = updated
            await refresh(silent: true)
        } catch {
            actionError = error.localizedDescription
        }
    }

    @MainActor
    private func retryFailed() async {
        guard !actionBusy else { return }
        actionBusy = true
        actionNotice = nil
        defer { actionBusy = false }
        do {
            let reply = try await shelf.api.pawchiveRetryDownload(jobId: jobID)
            if let nextID = reply.jobId, !nextID.isEmpty, nextID != jobID {
                retryJobID = nextID
            } else if reply.queued == 0 {
                actionNotice = "所有附件均已健康入库，无需重试。"
                await refresh(silent: true)
            } else {
                actionNotice = "已重新排队 \(reply.queued) 个附件。"
                await refresh(silent: true)
            }
        } catch {
            actionError = error.localizedDescription
        }
    }
}

private struct PawchiveJobSummaryRow: View {
    let job: PawchiveDownloadJob
    var showShortID = false

    private var summaryTitle: String {
        if let sourceLabel = job.sourceLabel, !sourceLabel.isEmpty { return sourceLabel }
        if let creatorName = job.creatorName, !creatorName.isEmpty { return creatorName }
        return "Pawchive · \(job.shortID)"
    }

    private var statusTitle: String {
        if job.phase == .completed, job.failed > 0 {
            return job.completed > 0 ? "部分失败" : "失败"
        }
        return job.phase.title
    }

    private var statusColor: Color {
        if job.failed > 0 { return .red }
        return job.phase.tint
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label(summaryTitle, systemImage: "pawprint")
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if showShortID {
                    Text(job.shortID)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            Label(statusTitle, systemImage: job.phase.icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(statusColor)

            if !job.message.isEmpty, !showShortID {
                Text(job.message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if job.total > 0 {
                ProgressView(value: Double(min(job.total, job.processedCount)), total: Double(job.total))
                    .accessibilityLabel("下载进度")
            }

            HStack(spacing: 10) {
                Text("完成 \(job.completed) / \(job.total)")
                if job.failed > 0 {
                    Text("失败 \(job.failed)").foregroundStyle(.red)
                }
                if job.canceled > 0 {
                    Text("取消 \(job.canceled)").foregroundStyle(.orange)
                }
            }
            .font(.footnote)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private struct PawchiveAttachmentStatusRow: View {
    let attachment: PawchiveDownloadAttachment

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(attachment.filename)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            HStack(spacing: 8) {
                Label(
                    attachment.resolvedMediaID == nil ? attachment.phase.title : "已入库 · 打开本地媒体",
                    systemImage: attachment.resolvedMediaID == nil ? attachment.phase.icon : "checkmark.circle.fill"
                )
                .font(.caption)
                .foregroundStyle(attachment.resolvedMediaID == nil ? attachment.phase.tint : .green)
                if let size = attachment.fileSize, size > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let error = attachment.error, !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}
