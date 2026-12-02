import SwiftUI

struct WorkEditor: View {
    private static let commonNamespaces = ["general", "artist", "circle", "character", "parody", "language", "group"]

    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @State private var record: MediaDetailRecord
    @State private var title: String
    @State private var artist: String
    @State private var sourceSite: String
    @State private var sourceUrl: String
    @State private var tagName = ""
    @State private var tagNamespace = ""
    @State private var suggestions: [NamespacedTag] = []
    @State private var suggestionProblem: String?
    @State private var lookingUp = false
    @State private var busy = false
    @State private var problem: String?
    let changed: (MediaDetailRecord) -> Void

    init(record: MediaDetailRecord, changed: @escaping (MediaDetailRecord) -> Void) {
        _record = State(initialValue: record)
        _title = State(initialValue: record.media.title)
        _artist = State(initialValue: record.media.artist ?? "")
        _sourceSite = State(initialValue: record.media.sourceSite ?? "")
        _sourceUrl = State(initialValue: record.sourceUrl ?? "")
        self.changed = changed
    }

    var body: some View {
        NavigationStack {
            Form {
                if let problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    }
                }
                Section("作品名称") {
                    TextField("标题", text: $title, axis: .vertical)
                    Button("保存名称") { Task { await saveTitle() } }
                        .disabled(trimmed(title).isEmpty || trimmed(title) == record.media.title)
                }
                Section("创作者") {
                    TextField("作者", text: $artist)
                    Button("保存作者") { Task { await saveArtist() } }
                        .disabled(trimmed(artist) == (record.media.artist ?? ""))
                }
                Section("状态与评分") {
                    Picker("观看状态", selection: Binding(
                        get: { ViewingStatus(rawValue: record.media.viewStatus) ?? .unviewed },
                        set: { next in
                            guard next.rawValue != record.media.viewStatus else { return }
                            Task { await write(method: "PATCH", body: ["view_status": next.rawValue]) }
                        }
                    )) {
                        ForEach(ViewingStatus.allCases, id: \.self) { status in
                            Text(status.label).tag(status)
                        }
                    }
                    Picker("评分", selection: Binding(
                        get: { record.media.rating },
                        set: { next in
                            guard next != record.media.rating else { return }
                            Task { await write(method: "PATCH", body: ["rating": next]) }
                        }
                    )) {
                        ForEach(0...5, id: \.self) { n in
                            Text(n == 0 ? "未评分" : "\(n) 星").tag(n)
                        }
                    }
                }
                Section("来源信息") {
                    TextField("来源站点（如 wnacg、x、asmr）", text: $sourceSite)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("原始链接（https://...）", text: $sourceUrl)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("保存来源") { Task { await saveSource() } }
                        .disabled(trimmed(sourceSite) == (record.media.sourceSite ?? "")
                                  && trimmed(sourceUrl) == (record.sourceUrl ?? ""))
                }
                Section("作品标签") {
                    ForEach(record.tags) { tag in
                        HStack {
                            Label(tag.label, systemImage: "tag")
                            Spacer()
                            Button(role: .destructive) {
                                Task { await removeTag(tag) }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("移除 \(tag.label)")
                        }
                    }
                    TextField("标签名称（支持 namespace:标签）", text: $tagName)
                    HStack {
                        TextField("命名空间（默认 general）", text: $tagNamespace)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Menu {
                            ForEach(Self.commonNamespaces, id: \.self) { ns in
                                Button(ns) { tagNamespace = ns == "general" ? "" : ns }
                            }
                        } label: {
                            Image(systemName: "list.bullet.circle")
                                .accessibilityLabel("选择命名空间")
                        }
                    }
                    Button("添加标签") {
                        let parsed = parsedTagInput
                        Task { await addTag(name: parsed.name, namespace: parsed.namespace) }
                    }.disabled(parsedTagInput.name.isEmpty)
                }
                if !search.name.isEmpty, lookingUp || !visibleSuggestions.isEmpty || suggestionProblem != nil {
                    Section("已有标签") {
                        if lookingUp { ProgressView() }
                        if let suggestionProblem {
                            Text(suggestionProblem).font(.footnote).foregroundStyle(.secondary)
                        }
                        ForEach(visibleSuggestions) { tag in
                            Button {
                                Task { await addTag(name: tag.name, namespace: tag.namespace ?? "") }
                            } label: {
                                HStack {
                                    Label(tag.label, systemImage: "plus.circle")
                                    Spacer()
                                    if let count = tag.count, count > 0 {
                                        Text("\(count) 项").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .disabled(busy)
            .navigationTitle("整理作品").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() }.disabled(busy) }
            .task(id: search) { await lookup(search) }
        }.interactiveDismissDisabled(busy)
    }

    private struct TagSearch: Equatable {
        let name: String
        let namespace: String
    }

    private var parsedTagInput: TagSearch {
        let rawName = trimmed(tagName)
        let rawNamespace = trimmed(tagNamespace)
        if rawNamespace.isEmpty, let colon = rawName.firstIndex(of: ":") {
            let prefix = trimmed(String(rawName[..<colon]))
            let rest = trimmed(String(rawName[rawName.index(after: colon)...]))
            if !prefix.isEmpty, !rest.isEmpty {
                return TagSearch(name: rest, namespace: prefix)
            }
        }
        return TagSearch(name: rawName, namespace: rawNamespace)
    }

    private var search: TagSearch { parsedTagInput }

    private var visibleSuggestions: [NamespacedTag] {
        let existingIDs = Set(record.tags.map(\.id))
        return suggestions.filter { !existingIDs.contains($0.id) }
    }

    @MainActor private func saveTitle() async {
        let value = trimmed(title)
        if await write(method: "PATCH", body: ["title": value]) { title = record.media.title }
    }

    @MainActor private func saveArtist() async {
        let value = trimmed(artist)
        // Older servers return 200 while ignoring fields outside MediaUpdate.
        let storedValue: Any = value.isEmpty ? NSNull() as Any : value
        if await write(method: "PATCH", body: ["artist": storedValue], artistExpected: value) {
            artist = record.media.artist ?? ""
        }
    }

    @MainActor private func saveSource() async {
        let site = trimmed(sourceSite)
        let url = trimmed(sourceUrl)
        let body: [String: Any] = [
            "source_site": site.isEmpty ? NSNull() as Any : site,
            "source_url": url.isEmpty ? NSNull() as Any : url,
        ]
        if await write(method: "PATCH", body: body) {
            sourceSite = record.media.sourceSite ?? ""
            sourceUrl = record.sourceUrl ?? ""
        }
    }

    @MainActor private func addTag(name: String, namespace: String) async {
        let body = ["name": name, "namespace": namespace.isEmpty ? "general" : namespace]
        if await write(method: "POST", suffix: "/tags", body: body) {
            tagName = ""
        }
    }

    @MainActor private func removeTag(_ tag: NamespacedTag) async {
        await write(method: "DELETE", suffix: "/tags/\(tag.id)")
    }

    @discardableResult
    @MainActor private func write(method: String, suffix: String = "", body: [String: Any]? = nil,
                                  artistExpected: String? = nil) async -> Bool {
        guard !busy else { return false }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            let data = try await shelf.api.data("media/\(record.media.id)" + suffix, method: method, body: body).0
            let updated = try shelf.api.decode(MediaDetailRecord.self, data)
            if let artistExpected, artistExpected != (updated.media.artist ?? "") {
                throw ServerError("服务器未保存作者。当前服务版本可能尚未支持作者编辑。")
            }
            record = updated
            changed(updated)
            shelf.revision += 1
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    @MainActor private func lookup(_ criteria: TagSearch) async {
        suggestions = []
        suggestionProblem = nil
        lookingUp = !criteria.name.isEmpty
        guard lookingUp else { return }
        defer { if !Task.isCancelled { lookingUp = false } }
        do {
            try await Task.sleep(for: .milliseconds(250))
            var query: [URLQueryItem] = [
                .init(name: "q", value: criteria.name),
                .init(name: "sort", value: "count"),
                .init(name: "limit", value: "12"),
            ]
            if !criteria.namespace.isEmpty { query.append(.init(name: "namespace", value: criteria.namespace)) }
            let result = try await shelf.api.get([NamespacedTag].self, "tags", query: query)
            try Task.checkCancellation()
            suggestions = result
        } catch { if !Task.isCancelled { suggestionProblem = error.localizedDescription } }
    }

    private func trimmed(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
}
