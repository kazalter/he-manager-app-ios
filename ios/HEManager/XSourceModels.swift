import CryptoKit
import Foundation

// MARK: - X (Twitter) Source & Job Models

struct XImportSource: Codable, Equatable, Identifiable {
    let id: Int
    let name: String
    let downloadRootPath: String?
    let lastArchiveName: String?
    let lastArchiveImportedAt: String?
    let lastSyncAt: String?
    let cookieSaved: Bool
    let autoSyncEnabled: Bool
    let autoSyncIntervalHours: Int
    let autoSyncLastRunAt: String?
    let autoSyncNextRunAt: String?
    let autoSyncLastStatus: String?
    let autoSyncLastMessage: String?

    enum CodingKeys: String, CodingKey {
        case id, name, downloadRootPath, lastArchiveName, lastArchiveImportedAt, lastSyncAt
        case cookieSaved, autoSyncEnabled, autoSyncIntervalHours
        case autoSyncLastRunAt, autoSyncNextRunAt, autoSyncLastStatus, autoSyncLastMessage
    }

    init(
        id: Int,
        name: String,
        downloadRootPath: String? = nil,
        lastArchiveName: String? = nil,
        lastArchiveImportedAt: String? = nil,
        lastSyncAt: String? = nil,
        cookieSaved: Bool = false,
        autoSyncEnabled: Bool = false,
        autoSyncIntervalHours: Int = 24,
        autoSyncLastRunAt: String? = nil,
        autoSyncNextRunAt: String? = nil,
        autoSyncLastStatus: String? = nil,
        autoSyncLastMessage: String? = nil
    ) {
        self.id = id
        self.name = name
        self.downloadRootPath = downloadRootPath
        self.lastArchiveName = lastArchiveName
        self.lastArchiveImportedAt = lastArchiveImportedAt
        self.lastSyncAt = lastSyncAt
        self.cookieSaved = cookieSaved
        self.autoSyncEnabled = autoSyncEnabled
        self.autoSyncIntervalHours = autoSyncIntervalHours
        self.autoSyncLastRunAt = autoSyncLastRunAt
        self.autoSyncNextRunAt = autoSyncNextRunAt
        self.autoSyncLastStatus = autoSyncLastStatus
        self.autoSyncLastMessage = autoSyncLastMessage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        downloadRootPath = try container.decodeIfPresent(String.self, forKey: .downloadRootPath)
        lastArchiveName = try container.decodeIfPresent(String.self, forKey: .lastArchiveName)
        lastArchiveImportedAt = try container.decodeIfPresent(String.self, forKey: .lastArchiveImportedAt)
        lastSyncAt = try container.decodeIfPresent(String.self, forKey: .lastSyncAt)
        cookieSaved = try container.decodeIfPresent(Bool.self, forKey: .cookieSaved) ?? false
        autoSyncEnabled = try container.decodeIfPresent(Bool.self, forKey: .autoSyncEnabled) ?? false
        autoSyncIntervalHours = try container.decodeIfPresent(Int.self, forKey: .autoSyncIntervalHours) ?? 24
        autoSyncLastRunAt = try container.decodeIfPresent(String.self, forKey: .autoSyncLastRunAt)
        autoSyncNextRunAt = try container.decodeIfPresent(String.self, forKey: .autoSyncNextRunAt)
        autoSyncLastStatus = try container.decodeIfPresent(String.self, forKey: .autoSyncLastStatus)
        autoSyncLastMessage = try container.decodeIfPresent(String.self, forKey: .autoSyncLastMessage)
    }

    var canEnableAutoSync: Bool {
        cookieSaved && !(downloadRootPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
}

struct XImportStats: Codable, Equatable {
    let totalPosts: Int
    let completedPosts: Int
    let failedPosts: Int
    let skippedPosts: Int
    let pendingPosts: Int
    let totalMedia: Int
    let downloadedMedia: Int

    enum CodingKeys: String, CodingKey {
        case totalPosts, completedPosts, failedPosts, skippedPosts, pendingPosts, totalMedia, downloadedMedia
    }

    init(
        totalPosts: Int = 0,
        completedPosts: Int = 0,
        failedPosts: Int = 0,
        skippedPosts: Int = 0,
        pendingPosts: Int = 0,
        totalMedia: Int = 0,
        downloadedMedia: Int = 0
    ) {
        self.totalPosts = totalPosts
        self.completedPosts = completedPosts
        self.failedPosts = failedPosts
        self.skippedPosts = skippedPosts
        self.pendingPosts = pendingPosts
        self.totalMedia = totalMedia
        self.downloadedMedia = downloadedMedia
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        totalPosts = try container.decodeIfPresent(Int.self, forKey: .totalPosts) ?? 0
        completedPosts = try container.decodeIfPresent(Int.self, forKey: .completedPosts) ?? 0
        failedPosts = try container.decodeIfPresent(Int.self, forKey: .failedPosts) ?? 0
        skippedPosts = try container.decodeIfPresent(Int.self, forKey: .skippedPosts) ?? 0
        pendingPosts = try container.decodeIfPresent(Int.self, forKey: .pendingPosts) ?? 0
        totalMedia = try container.decodeIfPresent(Int.self, forKey: .totalMedia) ?? 0
        downloadedMedia = try container.decodeIfPresent(Int.self, forKey: .downloadedMedia) ?? 0
    }

    var remainingPosts: Int { pendingPosts + failedPosts }
}

struct XImportArchiveUploadResponse: Decodable {
    let source: XImportSource
    let archiveName: String
    let parsed: Int
    let newPosts: Int
    let existingPosts: Int
    let stats: XImportStats
}

enum XPostStatus: String, CaseIterable, Identifiable {
    case pending
    case fetched
    case downloading
    case completed
    case failed
    case skipped
    case discarded

    var id: String { rawValue }

    var label: String {
        switch self {
        case .pending: "待下载"
        case .fetched: "已获取"
        case .downloading: "下载中"
        case .completed: "已入库"
        case .failed: "失败"
        case .skipped: "已跳过"
        case .discarded: "已丢弃"
        }
    }

    var icon: String {
        switch self {
        case .pending: "arrow.down.circle"
        case .fetched: "doc.text"
        case .downloading: "arrow.down.circle.fill"
        case .completed: "checkmark.circle"
        case .failed: "exclamationmark.circle"
        case .skipped: "forward.circle"
        case .discarded: "archivebox"
        }
    }
}

enum XPostStatusFilter: String, CaseIterable, Identifiable {
    case all
    case pending
    case completed
    case failed
    case skipped
    case discarded

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "全部"
        case .pending: "待下载"
        case .completed: "已入库"
        case .failed: "失败"
        case .skipped: "已跳过"
        case .discarded: "已丢弃"
        }
    }

    var queryValue: String? {
        self == .all ? nil : rawValue
    }
}

struct XPost: Codable, Hashable, Identifiable {
    let id: Int
    let sourceId: Int
    let tweetId: String
    let url: String
    let authorScreenName: String?
    let authorName: String?
    let postedAt: String?
    let fullText: String?
    let mediaCount: Int
    let hasMedia: Bool
    let status: String
    let errorMessage: String?
    let lastAttemptAt: String?
    let completedAt: String?
    let discoveredAt: String?

    enum CodingKeys: String, CodingKey {
        case id, sourceId, tweetId, url, authorScreenName, authorName, postedAt
        case fullText, mediaCount, hasMedia, status, errorMessage
        case lastAttemptAt, completedAt, discoveredAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        sourceId = try container.decode(Int.self, forKey: .sourceId)
        tweetId = try container.decode(String.self, forKey: .tweetId)
        url = try container.decode(String.self, forKey: .url)
        authorScreenName = try container.decodeIfPresent(String.self, forKey: .authorScreenName)
        authorName = try container.decodeIfPresent(String.self, forKey: .authorName)
        postedAt = try container.decodeIfPresent(String.self, forKey: .postedAt)
        fullText = try container.decodeIfPresent(String.self, forKey: .fullText)
        mediaCount = try container.decodeIfPresent(Int.self, forKey: .mediaCount) ?? 0
        hasMedia = try container.decodeIfPresent(Bool.self, forKey: .hasMedia) ?? false
        status = try container.decode(String.self, forKey: .status)
        errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage)
        lastAttemptAt = try container.decodeIfPresent(String.self, forKey: .lastAttemptAt)
        completedAt = try container.decodeIfPresent(String.self, forKey: .completedAt)
        discoveredAt = try container.decodeIfPresent(String.self, forKey: .discoveredAt)
    }

    var phase: XPostStatus? { XPostStatus(rawValue: status) }
    var statusLabel: String { phase?.label ?? status }
    var statusIcon: String { phase?.icon ?? "info.circle" }
    var canSelectForImport: Bool { status != "completed" && status != "discarded" }

    var displayHandle: String {
        if let handle = authorScreenName?.trimmingCharacters(in: .whitespacesAndNewlines), !handle.isEmpty {
            return handle.hasPrefix("@") ? handle : "@\(handle)"
        }
        if let name = authorName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return "@x"
    }

    var displayText: String {
        if let text = fullText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return text
        }
        return "\(displayHandle) · \(tweetId)"
    }

    var webURL: URL? {
        guard let link = URL(string: url),
              let scheme = link.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return nil }
        return link
    }

    func matches(search needle: String) -> Bool {
        let query = needle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        let fields = [authorScreenName, authorName, fullText, tweetId, url, errorMessage]
        return fields.contains { $0?.localizedCaseInsensitiveContains(query) == true }
    }
}

enum XJobPhase: String, Codable {
    case queued
    case preparing
    case running
    case paused
    case completed
    case failed
    case canceled

    var isTerminal: Bool {
        switch self {
        case .completed, .failed, .canceled: true
        default: false
        }
    }

    var canPause: Bool {
        self == .preparing || self == .running
    }

    var canResume: Bool {
        self == .paused
    }

    var canCancel: Bool {
        !isTerminal
    }

    var icon: String {
        switch self {
        case .queued, .preparing: "clock"
        case .running: "arrow.down.circle"
        case .paused: "pause.circle"
        case .completed: "checkmark.circle"
        case .failed: "exclamationmark.circle"
        case .canceled: "xmark.circle"
        }
    }

    func title(isSync: Bool) -> String {
        switch self {
        case .queued: "排队中"
        case .preparing: "准备中"
        case .running: isSync ? "同步中" : "导入中"
        case .paused: "已暂停"
        case .completed: "已完成"
        case .failed: "失败"
        case .canceled: "已取消"
        }
    }
}

struct XSyncJob: Codable, Equatable, Identifiable {
    let jobId: String
    let sourceId: Int
    let status: String
    let message: String
    let startedAt: String?
    let finishedAt: String?
    let pagesScanned: Int
    let postsSeen: Int
    let newPosts: Int
    let existingPosts: Int
    let cancelRequested: Bool
    let stopReason: String?

    var id: String { jobId }

    enum CodingKeys: String, CodingKey {
        case jobId, sourceId, status, message, startedAt, finishedAt
        case pagesScanned, postsSeen, newPosts, existingPosts, cancelRequested, stopReason
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        jobId = try container.decode(String.self, forKey: .jobId)
        sourceId = try container.decode(Int.self, forKey: .sourceId)
        status = try container.decode(String.self, forKey: .status)
        message = try container.decodeIfPresent(String.self, forKey: .message) ?? ""
        startedAt = try container.decodeIfPresent(String.self, forKey: .startedAt)
        finishedAt = try container.decodeIfPresent(String.self, forKey: .finishedAt)
        pagesScanned = try container.decodeIfPresent(Int.self, forKey: .pagesScanned) ?? 0
        postsSeen = try container.decodeIfPresent(Int.self, forKey: .postsSeen) ?? 0
        newPosts = try container.decodeIfPresent(Int.self, forKey: .newPosts) ?? 0
        existingPosts = try container.decodeIfPresent(Int.self, forKey: .existingPosts) ?? 0
        cancelRequested = try container.decodeIfPresent(Bool.self, forKey: .cancelRequested) ?? false
        stopReason = try container.decodeIfPresent(String.self, forKey: .stopReason)
    }

    var phase: XJobPhase? { XJobPhase(rawValue: status) }
    var needsPolling: Bool { phase?.isTerminal != true }
    var canCancel: Bool { (phase?.canCancel ?? false) && !cancelRequested }

    var statusTitle: String {
        if cancelRequested && needsPolling { return "正在取消" }
        return phase?.title(isSync: true) ?? status
    }

    var statusIcon: String {
        if status == "running" { return "arrow.clockwise" }
        return phase?.icon ?? "info.circle"
    }
}

struct XImportJobError: Codable, Equatable, Hashable, Identifiable {
    let tweetId: String
    let message: String
    let at: String

    var id: String { "\(at)-\(tweetId)-\(message)" }
}

struct XImportJob: Codable, Equatable, Identifiable {
    let jobId: String
    let sourceId: Int
    let downloadRoot: String
    let status: String
    let message: String
    let startedAt: String?
    let finishedAt: String?
    let totalPosts: Int
    let scannedPosts: Int
    let mediaPosts: Int
    let completedPosts: Int
    let skippedPosts: Int
    let failedPosts: Int
    let mediaTotal: Int
    let mediaDownloaded: Int
    let mediaFailed: Int
    let currentAuthor: String
    let currentPostId: String
    let currentFile: String
    let pauseRequested: Bool
    let cancelRequested: Bool
    let errors: [XImportJobError]

    var id: String { jobId }

    enum CodingKeys: String, CodingKey {
        case jobId, sourceId, downloadRoot, status, message, startedAt, finishedAt
        case totalPosts, scannedPosts, mediaPosts, completedPosts, skippedPosts, failedPosts
        case mediaTotal, mediaDownloaded, mediaFailed
        case currentAuthor, currentPostId, currentFile
        case pauseRequested, cancelRequested, errors
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        jobId = try container.decode(String.self, forKey: .jobId)
        sourceId = try container.decode(Int.self, forKey: .sourceId)
        downloadRoot = try container.decodeIfPresent(String.self, forKey: .downloadRoot) ?? ""
        status = try container.decode(String.self, forKey: .status)
        message = try container.decodeIfPresent(String.self, forKey: .message) ?? ""
        startedAt = try container.decodeIfPresent(String.self, forKey: .startedAt)
        finishedAt = try container.decodeIfPresent(String.self, forKey: .finishedAt)
        totalPosts = try container.decodeIfPresent(Int.self, forKey: .totalPosts) ?? 0
        scannedPosts = try container.decodeIfPresent(Int.self, forKey: .scannedPosts) ?? 0
        mediaPosts = try container.decodeIfPresent(Int.self, forKey: .mediaPosts) ?? 0
        completedPosts = try container.decodeIfPresent(Int.self, forKey: .completedPosts) ?? 0
        skippedPosts = try container.decodeIfPresent(Int.self, forKey: .skippedPosts) ?? 0
        failedPosts = try container.decodeIfPresent(Int.self, forKey: .failedPosts) ?? 0
        mediaTotal = try container.decodeIfPresent(Int.self, forKey: .mediaTotal) ?? 0
        mediaDownloaded = try container.decodeIfPresent(Int.self, forKey: .mediaDownloaded) ?? 0
        mediaFailed = try container.decodeIfPresent(Int.self, forKey: .mediaFailed) ?? 0
        currentAuthor = try container.decodeIfPresent(String.self, forKey: .currentAuthor) ?? ""
        currentPostId = try container.decodeIfPresent(String.self, forKey: .currentPostId) ?? ""
        currentFile = try container.decodeIfPresent(String.self, forKey: .currentFile) ?? ""
        pauseRequested = try container.decodeIfPresent(Bool.self, forKey: .pauseRequested) ?? false
        cancelRequested = try container.decodeIfPresent(Bool.self, forKey: .cancelRequested) ?? false
        errors = try container.decodeIfPresent([XImportJobError].self, forKey: .errors) ?? []
    }

    var phase: XJobPhase? { XJobPhase(rawValue: status) }
    var needsPolling: Bool { phase?.isTerminal != true }
    var processedPosts: Int { completedPosts + skippedPosts + failedPosts }

    var postProgress: Double {
        guard totalPosts > 0 else { return 0 }
        return min(1.0, Double(processedPosts) / Double(totalPosts))
    }

    var postProgressPercent: Int {
        Int((postProgress * 100).rounded())
    }

    var mediaProgress: Double {
        guard mediaTotal > 0 else { return 0 }
        return min(1.0, Double(mediaDownloaded) / Double(mediaTotal))
    }

    var mediaProgressPercent: Int {
        Int((mediaProgress * 100).rounded())
    }

    var canPause: Bool {
        (phase?.canPause ?? false) && !pauseRequested && !cancelRequested
    }

    var canResume: Bool {
        phase == .paused && !cancelRequested
    }

    var canCancel: Bool {
        (phase?.canCancel ?? false) && !cancelRequested
    }

    var statusTitle: String {
        if cancelRequested && needsPolling { return "正在取消" }
        if pauseRequested && phase != .paused && needsPolling { return "正在暂停" }
        if phase == .completed, failedPosts > 0 { return completedPosts > 0 ? "部分失败" : "失败" }
        return phase?.title(isSync: false) ?? status
    }

    var statusIcon: String {
        if phase == .completed, failedPosts > 0 { return "exclamationmark.circle" }
        return phase?.icon ?? "info.circle"
    }
}

// MARK: - Formatting & Cookie Normalization Helpers

func xFormatTimestamp(_ value: String) -> String {
    let suffix = value.dropFirst(19)
    let timestamp = suffix.contains("+") || suffix.contains("-") || value.hasSuffix("Z") ? value : value + "Z"
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = parser.date(from: timestamp) {
        return date.formatted(date: .abbreviated, time: .shortened)
    }
    parser.formatOptions = [.withInternetDateTime]
    return parser.date(from: timestamp)?.formatted(date: .abbreviated, time: .shortened)
        ?? value.replacingOccurrences(of: "T", with: " ")
}

func xNormalizeCookieInput(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("["), trimmed.hasSuffix("]"), let data = trimmed.data(using: .utf8),
          let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
        return trimmed
    }
    let pairs = array.compactMap { entry -> String? in
        guard let name = entry["name"] as? String, !name.isEmpty,
              let value = entry["value"] as? String else { return nil }
        return "\(name)=\(value)"
    }
    guard !pairs.isEmpty else { return trimmed }
    return pairs.joined(separator: "; ") + ";"
}

// MARK: - Private Multipart Upload Transport (keeps Server.swift untouched)

private final class XMultipartNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private enum XMultipartTransport {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 180
        config.urlCache = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: XMultipartNoRedirects(), delegateQueue: nil)
    }()

    static func buildBodyFile(
        boundary: String,
        fields: [String: String],
        fileFieldName: String,
        fileURL: URL,
        fileName: String,
        mimeType: String
    ) throws -> URL {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("he-x-upload-\(UUID().uuidString).multipart")
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        let writer = try FileHandle(forWritingTo: tempURL)
        defer { try? writer.close() }

        let safeFileName = fileName
            .replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")

        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            let part = "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n"
            try writer.write(contentsOf: Data(part.utf8))
        }

        let fileHeader = "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(fileFieldName)\"; filename=\"\(safeFileName)\"\r\nContent-Type: \(mimeType)\r\n\r\n"
        try writer.write(contentsOf: Data(fileHeader.utf8))

        let reader = try FileHandle(forReadingFrom: fileURL)
        defer { try? reader.close() }
        let chunkSize = 256 * 1024
        while true {
            let chunk = try reader.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            try writer.write(contentsOf: chunk)
        }

        let footer = "\r\n--\(boundary)--\r\n"
        try writer.write(contentsOf: Data(footer.utf8))
        return tempURL
    }
}

// MARK: - X API Extension

extension API {
    private func decodeOptional<T: Decodable>(_ type: T.Type, from data: Data) throws -> T? {
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if text.isEmpty || text == "null" { return nil }
        return try decode(type, data)
    }

    func xSources() async throws -> [XImportSource] {
        try await get([XImportSource].self, "x/sources")
    }

    func updateXSource(
        _ sourceID: Int,
        name: String? = nil,
        downloadRootPath: String? = nil,
        cookie: String? = nil
    ) async throws -> XImportSource {
        var body: [String: Any] = [:]
        if let name { body["name"] = name }
        if let downloadRootPath { body["download_root_path"] = downloadRootPath }
        if let cookie { body["cookie"] = cookie }
        let bytes = try await data("x/sources/\(sourceID)", method: "PATCH", body: body).0
        return try decode(XImportSource.self, bytes)
    }

    func xStats(_ sourceID: Int) async throws -> XImportStats {
        try await get(XImportStats.self, "x/sources/\(sourceID)/stats")
    }

    func xPosts(
        _ sourceID: Int,
        status: String? = nil,
        offset: Int = 0,
        limit: Int = 50
    ) async throws -> (items: [XPost], total: Int?, hasMore: Bool) {
        var query: [URLQueryItem] = [
            .init(name: "offset", value: String(max(0, offset))),
            .init(name: "limit", value: String(min(200, max(1, limit))))
        ]
        if let status, !status.isEmpty {
            query.append(.init(name: "status", value: status))
        }
        let (bytes, response) = try await data("x/sources/\(sourceID)/posts", query: query)
        let items = try decode([XPost].self, bytes)
        let total = response.value(forHTTPHeaderField: "X-Total-Count").flatMap(Int.init)
        let hasMore = !items.isEmpty && (total.map { offset + items.count < $0 } ?? (items.count == limit))
        return (items, total, hasMore)
    }

    func uploadXArchive(
        _ sourceID: Int,
        fileURL: URL,
        downloadRootPath: String? = nil,
        timeout: TimeInterval = 180
    ) async throws -> XImportArchiveUploadResponse {
        let boundary = "Boundary-\(UUID().uuidString)"
        var fields: [String: String] = [:]
        if let root = downloadRootPath?.trimmingCharacters(in: .whitespacesAndNewlines), !root.isEmpty {
            fields["download_root_path"] = root
        }
        let fileName = fileURL.lastPathComponent.isEmpty ? "archive.zip" : fileURL.lastPathComponent
        let multipartFile = try XMultipartTransport.buildBodyFile(
            boundary: boundary,
            fields: fields,
            fileFieldName: "file",
            fileURL: fileURL,
            fileName: fileName,
            mimeType: "application/zip"
        )
        defer { try? FileManager.default.removeItem(at: multipartFile) }

        var request = URLRequest(url: url("x/sources/\(sourceID)/archive"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if let identity {
            request.setValue("Bearer " + identity.token, forHTTPHeaderField: "Authorization")
        }

        let (bytes, response) = try await XMultipartTransport.session.upload(for: request, fromFile: multipartFile)
        guard let http = response as? HTTPURLResponse else {
            throw ServerError("服务器响应无效。")
        }
        guard (200..<300).contains(http.statusCode) else {
            let detail = (try? JSONSerialization.jsonObject(with: bytes) as? [String: Any])?["detail"]
            let message = detail as? String ?? (detail as? [String: Any])?["message"] as? String
            if http.statusCode == 401, let identity {
                await MainActor.run { NotificationCenter.default.post(name: API.expired, object: identity.id) }
                throw ServerError("登录已过期，请重新登录。", status: 401)
            }
            let fallback = http.statusCode == 403 ? "当前账号没有权限。" : "服务器返回 HTTP \(http.statusCode)。"
            throw ServerError(message ?? fallback, status: http.statusCode)
        }
        return try decode(XImportArchiveUploadResponse.self, bytes)
    }

    func startXSync(_ sourceID: Int) async throws -> XSyncJob {
        let bytes = try await data("x/sources/\(sourceID)/sync", method: "POST", timeout: 120).0
        return try decode(XSyncJob.self, bytes)
    }

    func xSyncJob(_ jobID: String) async throws -> XSyncJob {
        try await get(XSyncJob.self, "x/syncs/\(jobID)")
    }

    func xActiveSync(_ sourceID: Int) async throws -> XSyncJob? {
        let bytes = try await data("x/sources/\(sourceID)/active-sync").0
        return try decodeOptional(XSyncJob.self, from: bytes)
    }

    func cancelXSync(_ jobID: String) async throws -> XSyncJob {
        let bytes = try await data("x/syncs/\(jobID)/cancel", method: "POST").0
        return try decode(XSyncJob.self, bytes)
    }

    func startXImport(
        sourceID: Int,
        retryFailedOnly: Bool = false,
        retrySkippedOnly: Bool = false
    ) async throws -> XImportJob {
        let body: [String: Any] = [
            "source_id": sourceID,
            "retry_failed_only": retryFailedOnly,
            "retry_skipped_only": retrySkippedOnly
        ]
        let bytes = try await data("x/imports", method: "POST", body: body, timeout: 60).0
        return try decode(XImportJob.self, bytes)
    }

    func xImportJob(_ jobID: String) async throws -> XImportJob {
        try await get(XImportJob.self, "x/imports/\(jobID)")
    }

    func xActiveImportJob(_ sourceID: Int) async throws -> XImportJob? {
        let bytes = try await data("x/sources/\(sourceID)/active-job").0
        return try decodeOptional(XImportJob.self, from: bytes)
    }

    func pauseXImport(_ jobID: String) async throws -> XImportJob {
        let bytes = try await data("x/imports/\(jobID)/pause", method: "POST").0
        return try decode(XImportJob.self, bytes)
    }

    func resumeXImport(_ jobID: String) async throws -> XImportJob {
        let bytes = try await data("x/imports/\(jobID)/resume", method: "POST").0
        return try decode(XImportJob.self, bytes)
    }

    func cancelXImport(_ jobID: String) async throws -> XImportJob {
        let bytes = try await data("x/imports/\(jobID)/cancel", method: "POST").0
        return try decode(XImportJob.self, bytes)
    }

    func updateXAutoSync(_ sourceID: Int, enabled: Bool, intervalHours: Int) async throws -> XImportSource {
        let bytes = try await data("auto-sync/x/\(sourceID)", method: "PATCH", body: [
            "auto_sync_enabled": enabled,
            "auto_sync_interval_hours": intervalHours
        ]).0
        return try decode(XImportSource.self, bytes)
    }

    func triggerXAutoSync(_ sourceID: Int) async throws -> String {
        struct TriggerReply: Decodable { let message: String }
        let bytes = try await data("auto-sync/x/\(sourceID)/trigger", method: "POST").0
        return try decode(TriggerReply.self, bytes).message
    }

    func xMediaForTweet(_ tweetID: String, limit: Int = 20) async throws -> [Media] {
        try await get([Media].self, "media", query: [
            .init(name: "source_site", value: "x"),
            .init(name: "search", value: tweetID),
            .init(name: "is_missing", value: "false"),
            .init(name: "limit", value: String(limit))
        ])
    }

    func xRecentMedia(limit: Int = 12) async throws -> [Media] {
        try await get([Media].self, "media", query: [
            .init(name: "source_site", value: "x"),
            .init(name: "sort", value: "date"),
            .init(name: "is_missing", value: "false"),
            .init(name: "limit", value: String(limit))
        ])
    }
}

// MARK: - Per-Server & Per-Account X Job Persistence

struct XStoredImportJob: Codable, Equatable, Identifiable {
    let jobId: String
    let sourceId: Int
    var sourceName: String
    var job: XImportJob
    var updatedAt: Date

    var id: String { jobId }
}

struct XStoredSyncJob: Codable, Equatable, Identifiable {
    let jobId: String
    let sourceId: Int
    var sourceName: String
    var job: XSyncJob
    var updatedAt: Date

    var id: String { jobId }
}

struct XJobHistory: Codable, Equatable {
    var importJobs: [XStoredImportJob] = []
    var syncJobs: [XStoredSyncJob] = []
}

@MainActor
enum XJobHistoryStore {
    private static let maxImportJobs = 20
    private static let maxSyncJobs = 10

    private static func storageKey(for api: API) -> String? {
        guard let account = api.identity?.account else { return nil }
        let accountScope = "\(account.id.map(String.init) ?? account.username)\n\(account.createdAt ?? account.username)"
        let scope = "\(api.base.absoluteString)\n\(accountScope)"
        let digest = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        return "x-jobs.v1." + digest
    }

    static func load(for api: API) -> XJobHistory {
        guard let key = storageKey(for: api),
              let data = UserDefaults.standard.data(forKey: key),
              let history = try? JSONDecoder().decode(XJobHistory.self, from: data) else {
            return XJobHistory()
        }
        return history
    }

    private static func save(_ history: XJobHistory, for api: API) {
        guard let key = storageKey(for: api),
              let data = try? JSONEncoder().encode(history) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func recordImportJob(_ job: XImportJob, sourceName: String, for api: API) {
        var history = load(for: api)
        let entry = XStoredImportJob(
            jobId: job.jobId,
            sourceId: job.sourceId,
            sourceName: sourceName,
            job: job,
            updatedAt: Date()
        )
        history.importJobs.removeAll { $0.jobId == job.jobId }
        history.importJobs.insert(entry, at: 0)
        if history.importJobs.count > maxImportJobs {
            history.importJobs = Array(history.importJobs.prefix(maxImportJobs))
        }
        save(history, for: api)
    }

    static func recordSyncJob(_ job: XSyncJob, sourceName: String, for api: API) {
        var history = load(for: api)
        let entry = XStoredSyncJob(
            jobId: job.jobId,
            sourceId: job.sourceId,
            sourceName: sourceName,
            job: job,
            updatedAt: Date()
        )
        history.syncJobs.removeAll { $0.jobId == job.jobId }
        history.syncJobs.insert(entry, at: 0)
        if history.syncJobs.count > maxSyncJobs {
            history.syncJobs = Array(history.syncJobs.prefix(maxSyncJobs))
        }
        save(history, for: api)
    }

    static func removeImportJob(_ jobID: String, for api: API) {
        var history = load(for: api)
        history.importJobs.removeAll { $0.jobId == jobID }
        save(history, for: api)
    }

    static func removeSyncJob(_ jobID: String, for api: API) {
        var history = load(for: api)
        history.syncJobs.removeAll { $0.jobId == jobID }
        save(history, for: api)
    }
}
