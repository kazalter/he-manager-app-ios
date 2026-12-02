import Foundation
import SwiftUI

struct PawchiveAPIError: LocalizedError, Equatable {
    let status: Int?
    let code: String?
    let message: String
    let retryable: Bool
    let retryAfter: String?

    var errorDescription: String? { message }

    var isDisabled: Bool {
        if code == "PROVIDER_DISABLED" { return true }
        return status == 503 && (code == nil || code == "PROVIDER_DISABLED")
    }

    var isAccountAuthRequired: Bool {
        code == "ACCOUNT_AUTH_REQUIRED" || code == "INVALID_ACCOUNT_CREDENTIALS"
    }

    static func friendlyMessage(status: Int?, code: String?, rawMessage: String?) -> String {
        if let rawMessage, !rawMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return rawMessage
        }
        switch code {
        case "PROVIDER_DISABLED":
            return "Pawchive 服务未启用。"
        case "ACCOUNT_AUTH_REQUIRED":
            return "Pawchive 账号未连接或登录已失效，请先登录。"
        case "INVALID_ACCOUNT_CREDENTIALS":
            return "Pawchive 用户名或密码不正确。"
        case "STORAGE_UNAVAILABLE":
            return "服务端 Pawchive 存储目录不可用，请检查服务器配置。"
        case "MEDIA_UNSUPPORTED":
            return "所选内容没有可下载的图片或视频。"
        case "RATE_LIMITED":
            return "来源站点请求过快，请稍后重试。"
        case "ACCESS_RESTRICTED":
            return "来源站点限制访问。"
        case "DIRECTORY_LOADING":
            return "作者目录正在首次同步，请稍后重试。"
        case "INVALID_CURSOR":
            return "分页游标已过期，请刷新列表重试。"
        case "INVALID_REF":
            return "媒体引用已过期，请重新打开帖子。"
        case "JOB_CAPACITY":
            return "当前下载任务过多，请稍后再试。"
        case "NOT_FOUND":
            return "请求的内容或下载任务不存在。"
        default:
            break
        }
        switch status {
        case 401: return "登录已过期，请重新登录。"
        case 403: return "当前账号没有权限访问 Pawchive。"
        case 404: return "服务端未提供 Pawchive 接口或内容不存在。"
        case 429: return "来源站点请求过快，请稍后重试。"
        case 503: return "Pawchive 服务未启用或暂不可用。"
        case let code?: return "服务器返回 HTTP \(code)。"
        case nil: return "暂时无法连接 Pawchive，请检查网络后重试。"
        }
    }
}

struct PawchiveCapabilities: Decodable, Equatable {
    let provider: String?
    let enabled: Bool?
    let search: Bool?
    let creatorScope: Bool?
    let creatorSearch: Bool?
    let creatorSort: [String]?
    let globalTags: Bool?
    let creatorTags: Bool?
    let mediaFilter: String?
    let sort: [String]?
    let image: Bool?
    let video: [String]?
    let pageSize: Int?
    let downloadRootPath: String?

    var isEnabled: Bool { enabled ?? true }
    var supportsCreatorTags: Bool { creatorTags ?? false }
    var supportsCreatorSearch: Bool { creatorSearch ?? true }
    var availableCreatorSorts: [String] { creatorSort ?? ["popular", "updated", "relevance"] }
}

struct PawchiveAccountStatus: Decodable, Equatable {
    let connected: Bool
}

struct PawchiveAccountLoginReply: Decodable {
    let connected: Bool
    let items: [PawchiveCreator]?
}

struct PawchiveAccountFavoriteReply: Decodable {
    let service: String
    let creatorId: String
    let favorite: Bool
}

struct PawchiveCreator: Decodable, Hashable, Identifiable {
    let service: String
    let creatorId: String
    let creatorName: String
    let sourceUrl: String?
    let updatedAt: String?
    let favoriteCount: Int?
    let createdAt: String?
    let bannerUrl: String?
    let iconUrl: String?

    var id: String { "\(service):\(creatorId)" }
    var displayName: String { creatorName.isEmpty ? creatorId : creatorName }
    var serviceTitle: String { PawchiveFormatting.serviceTitle(service) }

    init(service: String, creatorId: String, creatorName: String, sourceUrl: String? = nil,
         updatedAt: String? = nil, favoriteCount: Int? = nil, createdAt: String? = nil,
         bannerUrl: String? = nil, iconUrl: String? = nil) {
        self.service = service
        self.creatorId = creatorId
        self.creatorName = creatorName
        self.sourceUrl = sourceUrl
        self.updatedAt = updatedAt
        self.favoriteCount = favoriteCount
        self.createdAt = createdAt
        self.bannerUrl = bannerUrl
        self.iconUrl = iconUrl
    }
}

struct PawchiveCreatorListResponse: Decodable {
    let items: [PawchiveCreator]
    let source: String?
}

struct PawchiveCreatorPage: Decodable {
    let items: [PawchiveCreator]
    let total: Int
    let page: Int
    let pageSize: Int
    let hasMore: Bool
    let services: [String]
    let appliedSort: String
    let popularityAvailable: Bool
    let fetchedAt: String?
    let stale: Bool

    private enum CodingKeys: String, CodingKey {
        case items, total, page, pageSize, hasMore, services, appliedSort, popularityAvailable, fetchedAt, stale
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([PawchiveCreator].self, forKey: .items) ?? []
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? items.count
        page = try c.decodeIfPresent(Int.self, forKey: .page) ?? 1
        pageSize = try c.decodeIfPresent(Int.self, forKey: .pageSize) ?? 30
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        services = try c.decodeIfPresent([String].self, forKey: .services) ?? []
        appliedSort = try c.decodeIfPresent(String.self, forKey: .appliedSort) ?? "popular"
        popularityAvailable = try c.decodeIfPresent(Bool.self, forKey: .popularityAvailable) ?? true
        fetchedAt = try c.decodeIfPresent(String.self, forKey: .fetchedAt)
        stale = try c.decodeIfPresent(Bool.self, forKey: .stale) ?? false
    }
}

struct PawchiveCreatorProfile: Decodable {
    let service: String
    let creatorId: String
    let name: String
    let sourceUrl: String?
}

struct PawchiveAttachment: Decodable, Hashable, Identifiable {
    let attachmentKey: String
    let originalIndex: Int
    let filename: String
    let mediaType: String
    let mimeType: String?
    let streamRef: String?
    let previewRef: String?
    let availability: String

    var id: String { attachmentKey }
    var isPlayable: Bool { availability == "playable" && streamRef != nil }
    var isImage: Bool { mediaType == "image" }
    var isVideo: Bool { mediaType == "video" }

    var typeLabel: String {
        switch mediaType {
        case "image": "图片"
        case "video": "视频"
        default: "不支持"
        }
    }

    var typeIcon: String {
        switch mediaType {
        case "image": "photo"
        case "video": "film"
        default: "doc"
        }
    }
}

struct PawchivePost: Decodable, Hashable, Identifiable {
    let postKey: String
    let service: String
    let creatorId: String
    let postId: String
    let title: String
    let creatorName: String
    let sourceUrl: String?
    let publishedAt: String?
    let reportedAttachmentCount: Int?
    let playableCount: Int?
    let imageCount: Int?
    let videoCount: Int?
    let previewRef: String?
    let tags: [String]?
    let attachments: [PawchiveAttachment]?
    let content: String?

    var id: String { postKey.isEmpty ? "\(service):\(creatorId):\(postId)" : postKey }
    var displayTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "无标题作品" : title }

    var hasNoSupportedMedia: Bool {
        if let attachments, !attachments.isEmpty {
            return !attachments.contains(where: \.isPlayable)
        }
        if let playableCount { return playableCount == 0 }
        if let imageCount, let videoCount { return imageCount == 0 && videoCount == 0 }
        return false
    }

    var mediaSummary: String {
        if let imageCount, let videoCount {
            if imageCount == 0 && videoCount == 0 { return "无媒体" }
            var parts: [String] = []
            if imageCount > 0 { parts.append("\(imageCount) 图") }
            if videoCount > 0 { parts.append("\(videoCount) 视频") }
            return parts.joined(separator: " · ")
        }
        if let reportedAttachmentCount {
            return "\(reportedAttachmentCount) 个附件"
        }
        return "查看附件"
    }
}

struct PawchivePostPage: Decodable {
    let items: [PawchivePost]
    let nextCursor: String?
    let hasMore: Bool
    let total: Int?
    let appliedFilters: [String: String]?
    let filterScope: String?
    let warnings: [String]?

    private enum CodingKeys: String, CodingKey {
        case items, nextCursor, hasMore, total, appliedFilters, filterScope, warnings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([PawchivePost].self, forKey: .items) ?? []
        nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? (nextCursor?.isEmpty == false)
        total = try c.decodeIfPresent(Int.self, forKey: .total)
        appliedFilters = try c.decodeIfPresent([String: String].self, forKey: .appliedFilters)
        filterScope = try c.decodeIfPresent(String.self, forKey: .filterScope)
        warnings = try c.decodeIfPresent([String].self, forKey: .warnings)
    }
}

struct PawchiveDownloadSelection: Hashable {
    let service: String
    let creatorId: String
    let postId: String
    let attachmentKeys: [String]?

    var jsonBody: [String: Any] {
        var payload: [String: Any] = [
            "service": service,
            "creator_id": creatorId,
            "post_id": postId
        ]
        if let attachmentKeys {
            payload["attachment_keys"] = attachmentKeys
        }
        return payload
    }
}

struct PawchiveDownloadPreview: Decodable, Equatable {
    let selectedPosts: Int
    let supported: Int
    let unsupported: Int
    let alreadyDownloaded: Int
    let unknownSize: Int
    let downloadRootPath: String?

    var pendingCount: Int { max(0, supported - alreadyDownloaded) }
    var hasDownloadableAttachments: Bool { supported > 0 && pendingCount > 0 }

    private enum CodingKeys: String, CodingKey {
        case selectedPosts, supported, unsupported, alreadyDownloaded, unknownSize, downloadRootPath
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        selectedPosts = try c.decodeIfPresent(Int.self, forKey: .selectedPosts) ?? 0
        supported = try c.decodeIfPresent(Int.self, forKey: .supported) ?? 0
        unsupported = try c.decodeIfPresent(Int.self, forKey: .unsupported) ?? 0
        alreadyDownloaded = try c.decodeIfPresent(Int.self, forKey: .alreadyDownloaded) ?? 0
        unknownSize = try c.decodeIfPresent(Int.self, forKey: .unknownSize) ?? max(0, supported - alreadyDownloaded)
        downloadRootPath = try c.decodeIfPresent(String.self, forKey: .downloadRootPath)
    }
}

struct PawchiveDownloadAttachment: Decodable, Equatable, Identifiable {
    let attachmentKey: String
    let filename: String
    let status: String
    let error: String?
    let mediaId: Int?
    let localMediaId: Int?
    let fileSize: Int64?
    let postKey: String?

    var id: String { postKey.map { "\($0):\(attachmentKey)" } ?? attachmentKey }
    var resolvedMediaID: Int? { mediaId ?? localMediaId }
    var phase: PawchiveJobStatus { PawchiveJobStatus(raw: status) }
}

struct PawchiveDownloadSubmitReply: Decodable {
    let jobId: String?
    let status: String
    let queued: Int
    let alreadyDownloaded: [PawchiveDownloadAttachment]?

    private enum CodingKeys: String, CodingKey {
        case jobId, status, queued, alreadyDownloaded
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobId = try c.decodeIfPresent(String.self, forKey: .jobId)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "queued"
        queued = try c.decodeIfPresent(Int.self, forKey: .queued) ?? 0
        alreadyDownloaded = try c.decodeIfPresent([PawchiveDownloadAttachment].self, forKey: .alreadyDownloaded)
    }
}

struct PawchiveDownloadJob: Decodable, Equatable, Identifiable {
    let jobId: String
    let status: String
    let total: Int
    let completed: Int
    let failed: Int
    let canceled: Int
    let message: String
    let attachments: [PawchiveDownloadAttachment]?
    let retryAfter: String?
    let creatorName: String?
    let sourceLabel: String?

    var id: String { jobId }
    var phase: PawchiveJobStatus { PawchiveJobStatus(raw: status) }
    var isTerminal: Bool { phase.isTerminal }
    var canCancel: Bool { phase.canCancel }
    var canRetry: Bool { phase.canRetry }
    var processedCount: Int { completed + failed + canceled }
    var shortID: String { String(jobId.prefix(8)) }
    var headline: String {
        if let creatorName, !creatorName.isEmpty { return creatorName }
        if !message.isEmpty { return message }
        return "Pawchive 任务 \(shortID)"
    }

    private enum CodingKeys: String, CodingKey {
        case jobId, status, total, completed, failed, canceled, message, attachments, retryAfter, creatorName, sourceLabel
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobId = try c.decode(String.self, forKey: .jobId)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "queued"
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? 0
        completed = try c.decodeIfPresent(Int.self, forKey: .completed) ?? 0
        failed = try c.decodeIfPresent(Int.self, forKey: .failed) ?? 0
        canceled = try c.decodeIfPresent(Int.self, forKey: .canceled) ?? 0
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        attachments = try c.decodeIfPresent([PawchiveDownloadAttachment].self, forKey: .attachments)
        if let retryString = try? c.decodeIfPresent(String.self, forKey: .retryAfter) {
            retryAfter = retryString
        } else if let retryInt = try? c.decodeIfPresent(Int.self, forKey: .retryAfter) {
            retryAfter = String(retryInt)
        } else {
            retryAfter = nil
        }
        creatorName = try c.decodeIfPresent(String.self, forKey: .creatorName)
        sourceLabel = try c.decodeIfPresent(String.self, forKey: .sourceLabel)
    }
}

struct PawchiveDownloadListResponse: Decodable {
    let items: [PawchiveDownloadJob]

    private enum CodingKeys: String, CodingKey {
        case items
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decodeIfPresent([PawchiveDownloadJob?].self, forKey: .items) ?? []
        items = raw.compactMap { $0 }
    }
}

enum PawchiveJobStatus: Equatable {
    case queued, preparing, running, downloading, canceling
    case completed, failed, canceled, interrupted, pending, skipped
    case alreadyDownloaded, alreadyQueued
    case unknown(String)

    init(raw: String) {
        switch raw.lowercased() {
        case "queued": self = .queued
        case "preparing": self = .preparing
        case "running": self = .running
        case "downloading": self = .downloading
        case "canceling": self = .canceling
        case "completed", "success": self = .completed
        case "failed": self = .failed
        case "canceled", "cancelled": self = .canceled
        case "interrupted": self = .interrupted
        case "pending": self = .pending
        case "skipped": self = .skipped
        case "already_downloaded": self = .alreadyDownloaded
        case "already_queued": self = .alreadyQueued
        default: self = .unknown(raw)
        }
    }

    var title: String {
        switch self {
        case .queued: "排队中"
        case .preparing: "准备中"
        case .running, .downloading: "下载中"
        case .canceling: "正在取消"
        case .completed: "已完成"
        case .failed: "失败"
        case .canceled: "已取消"
        case .interrupted: "已中断"
        case .pending: "等待中"
        case .skipped: "已跳过"
        case .alreadyDownloaded: "已入库"
        case .alreadyQueued: "已在队列"
        case .unknown(let raw): raw
        }
    }

    var icon: String {
        switch self {
        case .queued, .preparing, .pending: "clock"
        case .running, .downloading: "arrow.down.circle"
        case .canceling, .canceled: "xmark.circle"
        case .completed, .alreadyDownloaded: "checkmark.circle"
        case .failed, .interrupted: "exclamationmark.circle"
        case .skipped: "arrow.uturn.right.circle"
        case .alreadyQueued: "tray.full"
        case .unknown: "info.circle"
        }
    }

    var tint: Color {
        switch self {
        case .completed, .alreadyDownloaded: .green
        case .failed: .red
        case .canceled, .canceling, .interrupted: .orange
        case .running, .downloading, .preparing: .heAccent
        default: .secondary
        }
    }

    var isTerminal: Bool {
        switch self {
        case .completed, .failed, .canceled, .interrupted, .skipped, .alreadyDownloaded: true
        default: false
        }
    }

    var canCancel: Bool {
        switch self {
        case .queued, .preparing, .running, .canceling: true
        default: false
        }
    }

    var canRetry: Bool {
        switch self {
        case .failed, .canceled, .interrupted: true
        default: false
        }
    }
}

enum PawchiveMediaFilter: String, CaseIterable, Identifiable {
    case all, image, video
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: "全部"
        case .image: "图片"
        case .video: "视频"
        }
    }
}

enum PawchiveCreatorSort: String, CaseIterable, Identifiable {
    case popular, updated, relevance
    var id: String { rawValue }
    var label: String {
        switch self {
        case .popular: "站内收藏最多"
        case .updated: "最近更新"
        case .relevance: "相关度"
        }
    }
}

enum PawchiveFormatting {
    static func serviceTitle(_ service: String) -> String {
        switch service.lowercased() {
        case "patreon": "Patreon"
        case "fanbox": "Fanbox"
        case "discord": "Discord"
        case "fantia": "Fantia"
        case "gumroad": "Gumroad"
        case "subscribestar": "SubscribeStar"
        case "boosty": "Boosty"
        case "afdian": "爱发电"
        default: service
        }
    }

    static func parseCreatorReference(_ input: String) -> (service: String, creatorId: String)? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let patterns = [
            #"^https?://(?:www\.)?pawchive\.pw/([A-Za-z0-9_-]{1,100})/user/([A-Za-z0-9_-]{1,100})(?:[/?#]|$)"#,
            #"^([A-Za-z0-9_-]{1,100})\s*/\s*([A-Za-z0-9_-]{1,100})$"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                  let serviceRange = Range(match.range(at: 1), in: trimmed),
                  let idRange = Range(match.range(at: 2), in: trimmed) else { continue }
            return (String(trimmed[serviceRange]), String(trimmed[idRange]))
        }
        return nil
    }

    static func shortDate(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let suffix = raw.count > 19 ? String(raw.dropFirst(19)) : ""
        let normalized = (suffix.contains("+") || suffix.contains("-") || raw.hasSuffix("Z") || raw.count <= 10)
            ? raw : raw + "Z"
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: normalized) {
            return date.formatted(date: .abbreviated, time: .omitted)
        }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: normalized) {
            return date.formatted(date: .abbreviated, time: .omitted)
        }
        iso.formatOptions = [.withFullDate]
        if let date = iso.date(from: String(raw.prefix(10))) {
            return date.formatted(date: .abbreviated, time: .omitted)
        }
        return raw.replacingOccurrences(of: "T", with: " ")
    }

    static func plainText(from raw: String?) -> String? {
        guard let raw else { return nil }
        let stripped = raw
            .replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"</p>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? nil : stripped
    }
}

// Keep redirects disabled to match Server.swift credential hygiene.
private final class PawchiveNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum PawchiveTransport {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 45
        config.urlCache = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: PawchiveNoRedirects(), delegateQueue: nil)
    }()
}

extension API {
    /// Dedicated Pawchive JSON request transport that preserves structured `detail: {code, message}`
    /// payloads and prevents upstream Pawchive 401 responses (`ACCOUNT_AUTH_REQUIRED` /
    /// `INVALID_ACCOUNT_CREDENTIALS`) from logging out the HE Manager session.
    private func pawchiveRequest(_ path: String, query: [URLQueryItem] = [], method: String = "GET",
                                 body: [String: Any]? = nil, timeout: TimeInterval = 45) async throws -> Data {
        var request = URLRequest(url: url(path, query))
        request.timeoutInterval = timeout
        request.httpMethod = method
        if let identity {
            request.setValue("Bearer " + identity.token, forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let bytes: Data
        let response: URLResponse
        do {
            (bytes, response) = try await PawchiveTransport.session.data(for: request)
        } catch let urlError as URLError {
            if urlError.code == .cancelled { throw CancellationError() }
            if urlError.code == .timedOut {
                throw PawchiveAPIError(status: nil, code: "TIMEOUT", message: "读取 Pawchive 超时，请稍后重试。", retryable: true, retryAfter: nil)
            }
            throw PawchiveAPIError(status: nil, code: "NETWORK_ERROR", message: "网络连接中断，请检查网络后重试。", retryable: true, retryAfter: nil)
        }
        guard let http = response as? HTTPURLResponse else {
            throw PawchiveAPIError(status: nil, code: "INVALID_RESPONSE", message: "服务器响应无效。", retryable: false, retryAfter: nil)
        }
        guard (200..<300).contains(http.statusCode) else {
            let parsed = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any]
            let detail = parsed?["detail"]
            let detailObject = detail as? [String: Any]
            let code = detailObject?["code"] as? String
            let rawMessage = (detail as? String) ?? (detailObject?["message"] as? String)
            let retryable = (detailObject?["retryable"] as? Bool) ?? false
            let retryAfter: String? = {
                if let text = detailObject?["retry_after"] as? String { return text }
                if let number = detailObject?["retry_after"] as? NSNumber { return number.stringValue }
                return nil
            }()

            let isPawchiveAccount401 = http.statusCode == 401
                && (code == "ACCOUNT_AUTH_REQUIRED" || code == "INVALID_ACCOUNT_CREDENTIALS")
            if http.statusCode == 401, let identity, !isPawchiveAccount401 {
                await MainActor.run { NotificationCenter.default.post(name: Self.expired, object: identity.id) }
                throw ServerError("登录已过期，请重新登录。", status: 401)
            }
            let message = PawchiveAPIError.friendlyMessage(status: http.statusCode, code: code, rawMessage: rawMessage)
            throw PawchiveAPIError(status: http.statusCode, code: code, message: message, retryable: retryable, retryAfter: retryAfter)
        }
        return bytes
    }

    func pawchiveCapabilities() async throws -> PawchiveCapabilities {
        do {
            let bytes = try await pawchiveRequest("external/pawchive/capabilities", timeout: 20)
            let capabilities = try decode(PawchiveCapabilities.self, bytes)
            if !capabilities.isEnabled {
                throw PawchiveAPIError(status: 503, code: "PROVIDER_DISABLED", message: "Pawchive 服务未启用。", retryable: false, retryAfter: nil)
            }
            return capabilities
        } catch let error as PawchiveAPIError where error.status == 404 || error.status == 503 {
            throw PawchiveAPIError(
                status: error.status,
                code: error.code ?? "PROVIDER_DISABLED",
                message: error.status == 404 ? "当前服务器尚未启用 Pawchive 服务。" : error.message,
                retryable: false,
                retryAfter: error.retryAfter
            )
        }
    }

    func pawchiveAccountStatus() async throws -> PawchiveAccountStatus {
        let bytes = try await pawchiveRequest("external/pawchive/account/status", timeout: 20)
        return try decode(PawchiveAccountStatus.self, bytes)
    }

    func pawchiveAccountLogin(username: String, password: String) async throws -> PawchiveAccountLoginReply {
        let bytes = try await pawchiveRequest(
            "external/pawchive/account/login",
            method: "POST",
            body: ["username": username, "password": password],
            timeout: 45
        )
        return try decode(PawchiveAccountLoginReply.self, bytes)
    }

    func pawchiveAccountLogout() async throws {
        _ = try await pawchiveRequest("external/pawchive/account/session", method: "DELETE", timeout: 20)
    }

    func pawchiveAccountFavorites() async throws -> [PawchiveCreator] {
        let bytes = try await pawchiveRequest("external/pawchive/account/favorites", timeout: 45)
        return try decode(PawchiveCreatorListResponse.self, bytes).items
    }

    func pawchiveSetAccountFavorite(service: String, creatorId: String, favorite: Bool) async throws {
        let method = favorite ? "PUT" : "DELETE"
        _ = try await pawchiveRequest("external/pawchive/account/favorites/\(service)/\(creatorId)", method: method, timeout: 30)
    }

    func pawchiveLocalFavorites() async throws -> [PawchiveCreator] {
        let bytes = try await pawchiveRequest("external/pawchive/favorites", timeout: 20)
        return try decode(PawchiveCreatorListResponse.self, bytes).items
    }

    func pawchiveSaveLocalFavorite(_ creator: PawchiveCreator) async throws -> PawchiveCreator {
        let bytes = try await pawchiveRequest(
            "external/pawchive/favorites",
            method: "PUT",
            body: [
                "service": creator.service,
                "creator_id": creator.creatorId,
                "creator_name": creator.displayName
            ],
            timeout: 20
        )
        return try decode(PawchiveCreator.self, bytes)
    }

    func pawchiveRemoveLocalFavorite(service: String, creatorId: String) async throws {
        _ = try await pawchiveRequest("external/pawchive/favorites/\(service)/\(creatorId)", method: "DELETE", timeout: 20)
    }

    func pawchiveCreators(query: String = "", service: String = "", sort: PawchiveCreatorSort = .popular, page: Int = 1) async throws -> PawchiveCreatorPage {
        var items: [URLQueryItem] = [
            .init(name: "sort", value: sort.rawValue),
            .init(name: "page", value: String(page))
        ]
        if !query.isEmpty { items.append(.init(name: "q", value: query)) }
        if !service.isEmpty { items.append(.init(name: "service", value: service)) }
        let bytes = try await pawchiveRequest("external/pawchive/creators", query: items, timeout: 60)
        return try decode(PawchiveCreatorPage.self, bytes)
    }

    func pawchiveCreatorProfile(service: String, creatorId: String) async throws -> PawchiveCreatorProfile {
        let bytes = try await pawchiveRequest("external/pawchive/creators/\(service)/\(creatorId)", timeout: 45)
        return try decode(PawchiveCreatorProfile.self, bytes)
    }

    func pawchivePosts(query: String = "", service: String = "", creatorId: String = "",
                       tag: String = "", mediaType: PawchiveMediaFilter = .all, cursor: String = "") async throws -> PawchivePostPage {
        var items: [URLQueryItem] = [.init(name: "media_type", value: mediaType.rawValue)]
        if !query.isEmpty { items.append(.init(name: "q", value: query)) }
        if !service.isEmpty { items.append(.init(name: "service", value: service)) }
        if !creatorId.isEmpty { items.append(.init(name: "creator_id", value: creatorId)) }
        if !tag.isEmpty { items.append(.init(name: "tag", value: tag)) }
        if !cursor.isEmpty { items.append(.init(name: "cursor", value: cursor)) }
        let bytes = try await pawchiveRequest("external/pawchive/posts", query: items, timeout: 45)
        return try decode(PawchivePostPage.self, bytes)
    }

    func pawchivePostDetail(service: String, creatorId: String, postId: String) async throws -> PawchivePost {
        let bytes = try await pawchiveRequest("external/pawchive/posts/\(service)/\(creatorId)/\(postId)", timeout: 45)
        return try decode(PawchivePost.self, bytes)
    }

    func pawchiveMediaData(ref: String) async throws -> Data {
        try await data("external/pawchive/media/\(ref)", timeout: 45).0
    }

    func pawchiveCreatorImageData(kind: String, service: String, creatorId: String) async throws -> Data {
        try await data("external/pawchive/creator-image/\(kind)/\(service)/\(creatorId)", timeout: 30).0
    }

    func pawchiveMediaPlaybackURL(ref: String) -> URL {
        playbackURL("external/pawchive/media/\(ref)")
    }

    func pawchivePreviewDownload(_ selections: [PawchiveDownloadSelection]) async throws -> PawchiveDownloadPreview {
        let bytes = try await pawchiveRequest(
            "external/pawchive/downloads/preview",
            method: "POST",
            body: ["selections": selections.map(\.jsonBody)],
            timeout: 45
        )
        return try decode(PawchiveDownloadPreview.self, bytes)
    }

    func pawchiveCreateDownload(_ selections: [PawchiveDownloadSelection]) async throws -> PawchiveDownloadSubmitReply {
        let bytes = try await pawchiveRequest(
            "external/pawchive/downloads",
            method: "POST",
            body: ["selections": selections.map(\.jsonBody)],
            timeout: 45
        )
        return try decode(PawchiveDownloadSubmitReply.self, bytes)
    }

    func pawchiveDownloads(limit: Int = 50) async throws -> [PawchiveDownloadJob] {
        let bytes = try await pawchiveRequest(
            "external/pawchive/downloads",
            query: [.init(name: "limit", value: String(limit))],
            timeout: 20
        )
        return try decode(PawchiveDownloadListResponse.self, bytes).items
    }

    func pawchiveDownloadDetail(jobId: String) async throws -> PawchiveDownloadJob {
        let bytes = try await pawchiveRequest("external/pawchive/downloads/\(jobId)", timeout: 20)
        return try decode(PawchiveDownloadJob.self, bytes)
    }

    func pawchiveCancelDownload(jobId: String) async throws -> PawchiveDownloadJob {
        let bytes = try await pawchiveRequest("external/pawchive/downloads/\(jobId)/cancel", method: "POST", timeout: 20)
        return try decode(PawchiveDownloadJob.self, bytes)
    }

    func pawchiveRetryDownload(jobId: String) async throws -> PawchiveDownloadSubmitReply {
        let bytes = try await pawchiveRequest("external/pawchive/downloads/\(jobId)/retry", method: "POST", timeout: 45)
        return try decode(PawchiveDownloadSubmitReply.self, bytes)
    }
}
