import SwiftUI

private struct DiscardedRecord: Decodable, Identifiable {
    let id: String
    let title: String
    let sourceType: String
    let discardedAt: String
    let mediaCount: Int
    let fileSize: Int64
    let mediaIds: [Int]
    let cleanupStatus: String
    let cleanupError: String?

    var cleanupCompleted: Bool { cleanupStatus == "completed" }

    var sourceName: String {
        switch sourceType.lowercased() {
        case "wnacg": "WNACG"
        case "asmr": "ASMR"
        case "x": "X"
        case "local": "本地"
        case "pawchive": "Pawchive"
        default: sourceType
        }
    }

    var cleanupLabel: String {
        switch cleanupStatus {
        case "completed": "已完成清理"
        case "partial": "部分清理完成"
        case "failed": "清理失败"
        case "pending": "等待清理"
        default: cleanupStatus
        }
    }

    var displayedDate: String {
        // The server's stored UTC timestamps may omit an explicit offset.
        let hasOffset = discardedAt.range(of: #"(?:Z|[+-]\d{2}:?\d{2})$"#, options: .regularExpression) != nil
        let timestamp = hasOffset ? discardedAt : discardedAt + "Z"
        let date = Self.fractionalTimestamp.date(from: timestamp) ?? Self.timestamp.date(from: timestamp)
        return date?.formatted(date: .abbreviated, time: .shortened) ?? discardedAt
    }

    private static let timestamp = ISO8601DateFormatter()
    private static let fractionalTimestamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

private struct DiscardedPage: Decodable {
    let items: [DiscardedRecord]
    let total: Int
}

private struct DiscardAllowReply: Decodable {
    let allowed: Bool
    let message: String
}

struct DiscardedView: View {
    @EnvironmentObject private var shelf: Shelf
    @State private var search = ""
    @State private var loadedSearch: String?
    @State private var records: [DiscardedRecord] = []
    @State private var total = 0
    @State private var nextOffset = 0
    @State private var loading = true
    @State private var requestID = UUID()
    @State private var loadError: String?
    @State private var retryFromStart = true
    @State private var forbidden = false

    @State private var pendingAllow: DiscardedRecord?
    @State private var confirmAllow = false
    @State private var busyID: String?
    @State private var actionError: String?
    @State private var notice: String?

    private static let pageSize = 30
    private static let permissionMessage = "需要管理员权限才能查看或管理丢弃记录。"
    private var visibleRecords: [DiscardedRecord] { loadedSearch == search ? records : [] }

    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("搜索丢弃记录", text: $search)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("discarded-search")
                }
                .disabled(forbidden)
            } footer: {
                Text("后续扫描、同步和下载会跳过这些内容。")
            }
            recordSection
        }
        .navigationTitle("丢弃记录")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("discarded-view")
        .task(id: search) {
            let query = search
            guard loadedSearch != query else { return }
            if !query.isEmpty {
                do { try await Task.sleep(for: .milliseconds(300)) }
                catch { return }
            }
            await load(reset: true, query: query)
        }
        .onChange(of: search) { loadError = nil }
        .refreshable { await load(reset: true, query: search) }
        .alert("恢复下载资格？", isPresented: $confirmAllow, presenting: pendingAllow) { record in
            Button("取消", role: .cancel) { pendingAllow = nil }
            Button("恢复下载资格") { Task { await allowDownload(record) } }
        } message: { record in
            Text("「\(record.title)」将重新允许导入和下载。已删除的文件需要通过同步或手动下载重新获取。")
        }
    }

    private var recordSection: some View {
        Section {
            if let actionError { Text(actionError).font(.callout).foregroundStyle(.red) }
            if let notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
            ForEach(visibleRecords) { record in row(record) }
            if forbidden {
                ContentUnavailableView("需要管理员权限", systemImage: "lock", description: Text(Self.permissionMessage))
                    .listRowBackground(Color.clear)
            } else if let loadError {
                RetryView(message: loadError) { Task { await load(reset: retryFromStart, query: search) } }
            } else if loading || loadedSearch != search {
                ProgressView("读取丢弃记录")
            } else if nextOffset < total {
                Button("载入更多") { Task { await load(reset: false, query: search) } }
                    .disabled(busyID != nil)
            } else if visibleRecords.isEmpty {
                ContentUnavailableView(search.isEmpty ? "没有丢弃记录" : "没有匹配的丢弃记录",
                                       systemImage: "archivebox")
                    .listRowBackground(Color.clear)
            }
        }
    }

    private func row(_ record: DiscardedRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(record.title).font(.headline)
            Text("\(record.sourceName) · \(record.displayedDate)")
                .font(.subheadline).foregroundStyle(.secondary)
            Label(record.cleanupLabel, systemImage: record.cleanupCompleted ? "checkmark.circle" : "exclamationmark.circle")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(record.cleanupCompleted ? Color.secondary : .orange)
            if let detail = record.cleanupError, !detail.isEmpty {
                Text(detail).font(.footnote).foregroundStyle(.orange)
            }
            Text("\(record.mediaCount) 项媒体 · \(ByteCountFormatter.string(fromByteCount: record.fileSize, countStyle: .file))")
                .font(.footnote).foregroundStyle(.secondary)
            if !record.mediaIds.isEmpty {
                Text("媒体编号 \(record.mediaIds.map(String.init).joined(separator: "、"))")
                    .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if busyID == record.id {
                ProgressView("正在处理")
            } else if record.cleanupCompleted {
                Button("恢复下载资格") {
                    pendingAllow = record
                    confirmAllow = true
                }
                .buttonStyle(.bordered)
                .disabled(busyID != nil)
                .accessibilityIdentifier("discarded-allow-\(record.id)")
            } else {
                Button("重试清理") { Task { await retryCleanup(record) } }
                    .buttonStyle(.bordered)
                    .disabled(busyID != nil)
                    .accessibilityIdentifier("discarded-retry-\(record.id)")
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("discarded-row-\(record.id)")
    }

    private func load(reset: Bool, query: String) async {
        guard query == search, !Task.isCancelled else { return }
        guard reset || (!loading && loadedSearch == query && nextOffset < total) else { return }
        let request = UUID()
        let offset = reset ? 0 : nextOffset
        requestID = request
        loading = true
        loadError = nil
        defer { if requestID == request { loading = false } }

        do {
            let page = try await shelf.api.get(DiscardedPage.self, "discard", query: [
                URLQueryItem(name: "search", value: query),
                URLQueryItem(name: "offset", value: String(offset)),
                URLQueryItem(name: "limit", value: String(Self.pageSize)),
            ])
            guard requestID == request, query == search, !Task.isCancelled else { return }
            var ids = Set(reset ? [] : records.map(\.id))
            let unique = page.items.filter { ids.insert($0.id).inserted }
            records = reset ? unique : records + unique
            nextOffset = offset + Self.pageSize
            total = page.total
            loadedSearch = query
            forbidden = false
        } catch {
            guard requestID == request, query == search, !Task.isCancelled else { return }
            if (error as? ServerError)?.status == 403 {
                denyAccess()
            } else {
                retryFromStart = reset
                loadError = error.localizedDescription
            }
        }
    }

    private func retryCleanup(_ record: DiscardedRecord) async {
        await performAction(for: record) {
            let bytes = try await shelf.api.data("discard/\(record.id)/retry", method: "POST", timeout: 120).0
            let reply = try shelf.api.decode(DiscardedRecord.self, bytes)
            if let index = records.firstIndex(where: { $0.id == record.id }) { records[index] = reply }
            return reply.cleanupCompleted ? "本地文件已清理完成。" : reply.cleanupError ?? reply.cleanupLabel
        }
    }

    private func allowDownload(_ record: DiscardedRecord) async {
        pendingAllow = nil
        await performAction(for: record) {
            let bytes = try await shelf.api.data("discard/\(record.id)/allow-download", method: "POST",
                                                 body: ["confirm": true]).0
            let reply = try shelf.api.decode(DiscardAllowReply.self, bytes)
            guard reply.allowed else { throw ServerError(reply.message) }
            if records.contains(where: { $0.id == record.id }) {
                records.removeAll { $0.id == record.id }
                nextOffset -= 1
                total -= 1
            }
            return reply.message
        }
    }

    private func performAction(for record: DiscardedRecord, _ action: () async throws -> String) async {
        guard busyID == nil, !forbidden else { return }
        busyID = record.id
        actionError = nil
        notice = nil
        defer { busyID = nil }
        do {
            notice = try await action()
        } catch {
            if (error as? ServerError)?.status == 403 {
                denyAccess()
                return
            }
            actionError = error.localizedDescription
        }
        await load(reset: true, query: search)
    }

    private func denyAccess() {
        forbidden = true
        requestID = UUID()
        loading = false
        records = []
        nextOffset = 0
        total = 0
        notice = nil
        actionError = nil
    }
}
