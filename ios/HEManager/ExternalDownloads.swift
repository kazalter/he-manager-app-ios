import CryptoKit
import Foundation

enum FavoriteProvider: String, Codable {
    case wnacg, asmr

    var title: String { rawValue.uppercased() }
    var fileUnit: String { self == .wnacg ? "页" : "文件" }
    var endpoint: String { "external/\(rawValue)" }
}

struct ExternalSource: Decodable, Identifiable {
    let id: Int
    let sourceType: String
    let name: String
    let favoritesUrl: String
    let downloadRootPath: String?
    let cookieSaved: Bool
    let status: String
    let lastSyncedAt: String?
    let lastError: String?
    let autoSyncEnabled: Bool
    let autoSyncIntervalHours: Int
    let autoSyncLastRunAt: String?
    let autoSyncNextRunAt: String?
    let autoSyncLastStatus: String?
    let autoSyncLastMessage: String?
    let audioFormatFilter: String?
    let audioVersionFilter: String?
    let playlistUrl: String?
    let apiMirrors: String?
}

struct ExternalWork: Decodable, Hashable, Identifiable {
    let id: Int
    let sourceId: Int
    let title: String
    let url: String
    let categoryName: String?
    let localMediaId: Int?
    let coverUrl: String?
    let status: String

    var canDownload: Bool { localMediaId == nil && status != "discarded" }
    var libraryStatus: String {
        if status == "discarded" { return "已丢弃" }
        return localMediaId == nil ? "待下载" : "已入库"
    }
}

extension API {
    func externalSources(_ provider: FavoriteProvider) async throws -> [ExternalSource] {
        try await get([ExternalSource].self, "external/sources").filter { $0.sourceType == provider.rawValue }
    }

    func externalFavorites(_ provider: FavoriteProvider, source: Int? = nil, search: String = "",
                           offset: Int, limit: Int) async throws -> (items: [ExternalWork], total: Int?, hasMore: Bool) {
        var query: [URLQueryItem] = [
            .init(name: "source_type", value: provider.rawValue),
            .init(name: "offset", value: String(offset)),
            .init(name: "limit", value: String(limit))
        ]
        if let source { query.append(.init(name: "source_id", value: String(source))) }
        if !search.isEmpty { query.append(.init(name: "search", value: search)) }
        let (bytes, response) = try await data("external/favorites", query: query)
        let items = try decode([ExternalWork].self, bytes)
        let total = response.value(forHTTPHeaderField: "X-Total-Count").flatMap(Int.init)
        return (items, total, !items.isEmpty && (total.map { offset + items.count < $0 } ?? (items.count == limit)))
    }
}

enum DownloadStatus: String {
    case pending, queued, preparing, running, downloading, paused, canceling, canceled
    case completed, success, failed, interrupted, discarded

    var title: String {
        switch self {
        case .pending, .queued: "排队中"
        case .preparing: "准备中"
        case .running, .downloading: "下载中"
        case .paused: "已暂停"
        case .canceling: "正在取消"
        case .canceled: "已取消"
        case .completed, .success: "已完成"
        case .failed: "失败"
        case .interrupted: "已中断"
        case .discarded: "已丢弃"
        }
    }

    var icon: String {
        switch self {
        case .completed, .success: "checkmark.circle"
        case .failed, .interrupted: "exclamationmark.circle"
        case .canceled, .canceling: "xmark.circle"
        case .paused: "pause.circle"
        case .pending, .queued, .preparing: "clock"
        case .discarded: "archivebox"
        case .running, .downloading: "arrow.down.circle"
        }
    }

    var terminal: Bool {
        switch self {
        case .completed, .success, .failed, .canceled, .interrupted, .discarded: true
        default: false
        }
    }

    var canCancel: Bool {
        switch self {
        case .pending, .queued, .preparing, .running, .downloading, .paused: true
        default: false
        }
    }
}

struct DownloadEntry: Codable, Equatable, Identifiable {
    let itemId: Int
    let title: String?
    let status: String
    let totalPages: Int?
    let downloadedPages: Int?
    let error: String?
    let localMediaId: Int?

    var id: Int { itemId }
}

struct FavoriteDownloadJob: Codable, Equatable {
    let jobId: String
    let status: String
    let total: Int
    let completed: Int
    let failed: Int
    let message: String
    let pagesTotal: Int
    let pagesDone: Int
    let bytesTotal: Int64
    let downloadedBytes: Int64
    let bytesTotalKnown: Bool
    let currentBookTitle: String
    let tasks: [DownloadEntry]
    let results: [DownloadEntry]

    var phase: DownloadStatus? { DownloadStatus(rawValue: status) }
    var needsPolling: Bool { phase?.terminal != true }

    var failedIDs: Set<Int> {
        let canceled = Set(results.filter { $0.status == "canceled" }.map(\.itemId))
        return Set((tasks + results).filter { $0.status == "failed" }.map(\.itemId)).subtracting(canceled)
    }
}

struct DownloadRequest: Codable {
    let provider: FavoriteProvider
    let sourceName: String
    let directory: String
    let titles: [Int: String]

    func subset(_ ids: Set<Int>) -> Self {
        Self(provider: provider, sourceName: sourceName, directory: directory, titles: titles.filter { ids.contains($0.key) })
    }
}

struct DownloadRecord: Codable, Identifiable {
    let id: String
    let request: DownloadRequest
    var job: FavoriteDownloadJob
}

@MainActor
final class FavoriteDownloads: ObservableObject {
    private struct History: Codable {
        var records: [DownloadRecord] = []
        var unconfirmed: DownloadRequest?
    }

    let api: API
    @Published private var history = History()
    @Published private(set) var updating: Set<String> = []
    @Published private(set) var missing: Set<String> = []
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var submitting = false
    @Published private(set) var libraryRevision = 0
    private var storageKey: String?

    var records: [DownloadRecord] { history.records }
    var unconfirmed: DownloadRequest? { history.unconfirmed }

    init(api: API) { self.api = api }

    func load() async throws {
        guard storageKey == nil else { return }
        guard let account = api.identity?.account, account.isAdmin else {
            throw ServerError("下载任务需要管理员权限。", status: 403)
        }
        let current = account.id != nil && account.createdAt != nil ? account : try await api.get(Account.self, "auth/me")
        guard current.isAdmin else { throw ServerError("下载任务需要管理员权限。", status: 403) }
        guard let accountID = current.id else {
            throw ServerError("服务器未返回账号编号，无法恢复下载记录。")
        }
        try Task.checkCancellation()
        guard storageKey == nil else { return }
        let scope = "\(api.base.absoluteString)\n\(accountID)\n\(current.createdAt ?? current.username)"
        let digest = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        let key = "favorite-downloads.v1." + digest
        if let data = UserDefaults.standard.data(forKey: key) {
            history = try JSONDecoder().decode(History.self, from: data)
        }
        storageKey = key
    }

    func record(_ id: String) -> DownloadRecord? { records.first { $0.id == id } }

    func submit(_ request: DownloadRequest) async throws -> String {
        guard !submitting else { throw ServerError("正在提交下载任务。") }
        submitting = true
        defer { submitting = false }
        try await load()
        guard unconfirmed == nil else {
            throw ServerError("上次提交的结果待确认。打开下载任务检查后再提交。")
        }
        let ids = Set(request.titles.keys)
        guard !request.directory.isEmpty, !ids.isEmpty else { throw ServerError("请选择作品并填写服务器下载目录。") }
        // Recheck any overlapping record after a relaunch before allowing another submission.
        let overlapping = records.filter {
            $0.job.needsPolling && !missing.contains($0.id) && !ids.isDisjoint(with: $0.request.titles.keys)
        }
        for record in overlapping { await refresh(record.id) }
        try Task.checkCancellation()
        guard !overlapping.contains(where: { record($0.id)?.job.needsPolling == true && !missing.contains($0.id) }) else {
            throw ServerError("所选作品已有未结束的任务。请打开下载任务查看。")
        }

        history.unconfirmed = request
        persist()
        do {
            let job = try api.decode(FavoriteDownloadJob.self, await api.data(request.provider.endpoint + "/downloads", method: "POST", body: [
                "item_ids": ids.sorted(), "download_root_path": request.directory
            ]).0)
            history.records.insert(DownloadRecord(id: job.jobId, request: request, job: job), at: 0)
            history.unconfirmed = nil
            persist()
            return job.jobId
        } catch {
            if let status = (error as? ServerError)?.status, (400..<500).contains(status), status != 408 {
                history.unconfirmed = nil
                persist()
                throw error
            }
            throw ServerError("无法确认服务器是否已接收任务。请打开下载任务核对，避免重复提交。")
        }
    }

    func clearUnconfirmed() {
        guard !submitting else { return }
        history.unconfirmed = nil
        persist()
    }

    func removeMissing(_ id: String) {
        guard missing.contains(id) else { return }
        history.records.removeAll { $0.id == id }
        missing.remove(id)
        errors[id] = nil
        persist()
    }

    func refreshAll(includingFinished: Bool = false) async {
        let ids = records.filter { includingFinished || shouldPoll($0.id) }.map(\.id)
        await withTaskGroup(of: Void.self) { group in
            for id in ids { group.addTask { await self.refresh(id) } }
        }
    }

    func shouldPoll(_ id: String) -> Bool {
        record(id)?.job.needsPolling == true && !missing.contains(id)
    }

    func refresh(_ id: String) async {
        guard record(id) != nil, updating.insert(id).inserted else { return }
        defer { updating.remove(id) }
        do {
            let job = try await api.get(FavoriteDownloadJob.self, "external/downloads/\(id)")
            try Task.checkCancellation()
            update(id, job: job)
        } catch {
            guard !Task.isCancelled else { return }
            if (error as? ServerError)?.status == 404 { missing.insert(id) }
            errors[id] = error.localizedDescription
        }
    }

    func cancel(_ id: String) async throws {
        guard record(id)?.job.phase?.canCancel == true, !missing.contains(id) else { return }
        // Wait for a read that began before cancellation to avoid overwriting the cancel response.
        while updating.contains(id) { try await Task.sleep(for: .milliseconds(100)) }
        guard record(id)?.job.phase?.canCancel == true, !missing.contains(id) else { return }
        updating.insert(id)
        defer { updating.remove(id) }
        let job = try api.decode(FavoriteDownloadJob.self, await api.data("external/downloads/\(id)/cancel", method: "POST").0)
        update(id, job: job)
    }

    private func update(_ id: String, job: FavoriteDownloadJob) {
        guard let index = records.firstIndex(where: { $0.id == id }), job.jobId == id else { return }
        missing.remove(id)
        errors[id] = nil
        let previous = records[index].job
        guard previous != job else { return }
        history.records[index].job = job
        if previous.results.compactMap(\.localMediaId) != job.results.compactMap(\.localMediaId) {
            libraryRevision += 1
        }
        persist()
    }

    private func persist() {
        guard let storageKey, let data = try? JSONEncoder().encode(history) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}
