import Foundation
import Security

struct Account: Codable {
    let id: Int?
    let username: String
    let isAdmin: Bool
    let createdAt: String?
}

struct LoginReply: Decodable {
    let accessToken: String
    let user: Account
}

struct ServerStatus: Decodable { let hasUsers: Bool }

enum MediaKind: String, CaseIterable {
    case video, manga, image, audio
    var label: String {
        switch self { case .video: "视频"; case .manga: "漫画"; case .image: "图片"; case .audio: "音频" }
    }
    var icon: String {
        switch self { case .video: "film"; case .manga: "book.pages"; case .image: "photo"; case .audio: "waveform" }
    }
}

struct Media: Decodable, Identifiable, Equatable {
    struct Tag: Decodable, Identifiable, Equatable {
        let id: Int
        let name: String
        let namespace: String?
    }
    let id: Int
    let title: String
    let mediaType: String
    let coverPath: String?
    let artist: String?
    let pageCount: Int?
    let duration: Int?
    let progress: Int
    var favorite: Bool
    let tags: [Tag]
    let viewStatus: String
    let rating: Int
    let sourceSite: String?
    let sourceUrl: String?
    let relativePath: String?
    let createdAt: String?
    let width: Int?
    let height: Int?
    let `extension`: String?
    let duplicateStatus: String?
    struct ViewingStats: Decodable, Equatable {
        let viewCount, watchDays: Int
    }
    let viewing: ViewingStats?
    let lastOpenedAt: String?
    let fileSize: Int64
    var kind: MediaKind? { MediaKind(rawValue: mediaType) }
    var caption: String {
        if let artist, !artist.isEmpty { return artist }
        if kind == .manga, let pageCount, pageCount > 0 { return "\(pageCount) 页" }
        if let duration, duration > 0 { return duration.clockTime }
        return kind?.label ?? mediaType
    }
}

extension Int {
    var clockTime: String {
        let value = Swift.max(0, self)
        if value >= 3600 { return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) }
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}

struct ServerError: LocalizedError {
    let message: String
    let status: Int?
    let code: String?
    var errorDescription: String? { message }
    init(_ message: String, status: Int? = nil, code: String? = nil) {
        self.message = message
        self.status = status
        self.code = code
    }
}

struct LoginSession: Codable {
    let base: URL
    let token: String
    let account: Account
    let id: UUID
}

enum Vault {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.hemanager.mobile.ios.session",
        kSecAttrAccount as String: "active"
    ]

    static func read() throws -> LoginSession? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var item: CFTypeRef?
        let result = SecItemCopyMatching(lookup as CFDictionary, &item)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = item as? Data else { throw ServerError("无法读取钥匙串，请解锁设备后重试。") }
        return try JSONDecoder().decode(LoginSession.self, from: data)
    }

    static func save(_ session: LoginSession) throws {
        let fields: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(session),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var result = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(query.merging(fields) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw ServerError("无法将登录信息保存到钥匙串。") }
    }

    static func clear() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw ServerError("无法清除钥匙串中的会话。") }
    }
}

// Avoid forwarding account credentials when a configured server redirects.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

struct API {
    let base: URL
    let identity: LoginSession?
    static let expired = Notification.Name("HEManager.sessionExpired")
    private static let transport: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.urlCache = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    /// Dedicated thumbnail/image transport so bulk cover loads never block JSON API calls.
    private static let mediaTransport: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpMaximumConnectionsPerHost = 10
        config.urlCache = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static func address(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlText = trimmed.contains("://") ? trimmed : "http://" + trimmed
        guard var parts = URLComponents(string: urlText), let host = parts.host, !host.isEmpty,
              ["https", "http"].contains(parts.scheme?.lowercased()), parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil else { throw ServerError("请输入完整的 HE Manager 服务地址。") }
        let path = parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        parts.path = path.isEmpty ? "" : "/" + path
        guard let result = parts.url else { throw ServerError("服务器地址无效。") }
        return result
    }

    func url(_ path: String, _ query: [URLQueryItem] = []) -> URL {
        let target = base.appending(path: path)
        return query.isEmpty ? target : target.appending(queryItems: query)
    }

    func playbackURL(_ path: String) -> URL {
        url(path, identity.map { [URLQueryItem(name: "token", value: $0.token)] } ?? [])
    }

    func data(_ path: String, query: [URLQueryItem] = [], method: String = "GET", body: [String: Any]? = nil,
              timeout: TimeInterval = 20) async throws -> (Data, HTTPURLResponse) {
        var request = request(path, query: query, method: method, timeout: timeout)
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return try await send(request, path: path)
    }

    func thumbnailData(_ path: String, query: [URLQueryItem] = []) async throws -> Data {
        let req = request(path, query: query, method: "GET", timeout: 15)
        return try await send(req, path: path, session: Self.mediaTransport).0
    }

    func uploadMultipart(_ path: String, fileField: String, fileName: String, mimeType: String,
                         fileData: Data, fields: [String: String] = [:],
                         timeout: TimeInterval = 120) async throws -> (Data, HTTPURLResponse) {
        let headerValues = [fileField, fileName, mimeType] + Array(fields.keys)
        guard headerValues.allSatisfy({ !$0.isEmpty && $0.rangeOfCharacter(from: .controlCharacters) == nil }) else {
            throw ServerError("上传的文件名或表单字段无效。")
        }
        func quoted(_ value: String) -> String {
            value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        }

        let boundary = "HEManager-\(UUID().uuidString)"
        var body = Data()
        for (name, value) in fields.sorted(by: { $0.key < $1.key }) {
            body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted(name))\"\r\n\r\n\(value)\r\n".utf8)
        }
        body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted(fileField))\"; filename=\"\(quoted(fileName))\"\r\n".utf8)
        body.append(contentsOf: "Content-Type: \(mimeType)\r\n\r\n".utf8)
        body.append(fileData)
        body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)

        var request = request(path, method: "POST", timeout: timeout)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return try await send(request, path: path)
    }

    private func request(_ path: String, query: [URLQueryItem] = [], method: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url(path, query))
        request.timeoutInterval = timeout
        request.httpMethod = method
        if let identity { request.setValue("Bearer " + identity.token, forHTTPHeaderField: "Authorization") }
        return request
    }

    private func send(_ request: URLRequest, path: String, session: URLSession = API.transport) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ServerError("服务器响应无效。") }
        guard (200..<300).contains(http.statusCode) else {
            let detail = (try? JSONSerialization.jsonObject(with: bytes) as? [String: Any])?["detail"]
            let structured = detail as? [String: Any]
            let code = structured?["code"] as? String
            let validation = (detail as? [[String: Any]])?
                .compactMap { ($0["msg"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "；")
            let message = (detail as? String ?? structured?["message"] as? String ?? validation)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let endpoint = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let asmrLogin = endpoint == "external/asmr/sync" && message?.hasPrefix("asmr.one 登录失败") == true
            let pawchiveLogin = endpoint.hasPrefix("external/pawchive/") &&
                (code == "ACCOUNT_AUTH_REQUIRED" || code == "INVALID_ACCOUNT_CREDENTIALS")
            if http.statusCode == 401, let identity, !asmrLogin, !pawchiveLogin {
                await MainActor.run { NotificationCenter.default.post(name: Self.expired, object: identity.id) }
                throw ServerError("登录已过期，请重新登录。", status: 401)
            }
            let fallback = http.statusCode == 403 ? "当前账号没有权限。" : "服务器返回 HTTP \(http.statusCode)。"
            throw ServerError(message.flatMap { $0.isEmpty ? nil : $0 } ?? fallback, status: http.statusCode, code: code)
        }
        return (bytes, http)
    }

    func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(type, from: data) }
        catch { throw ServerError("响应格式与 HE Manager 不符，请检查服务地址。") }
    }

    func get<T: Decodable>(_ type: T.Type, _ path: String, query: [URLQueryItem] = []) async throws -> T {
        try decode(type, await data(path, query: query).0)
    }

    func patch(_ id: Int, _ fields: [String: Any]) async throws -> Media {
        try decode(Media.self, await data("media/\(id)", method: "PATCH", body: fields).0)
    }
}
