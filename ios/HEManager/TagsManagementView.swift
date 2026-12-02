import SwiftUI

private enum TagNamespace {
    static let standard: [String] = [
        "general", "artist", "circle", "parody", "character", "category", "language", "source", "series"
    ]

    static func displayName(_ raw: String) -> String {
        switch raw {
        case "general": "通用"
        case "artist": "作者"
        case "circle": "社团"
        case "parody": "原作"
        case "character": "角色"
        case "category": "分类"
        case "language": "语言"
        case "source": "来源"
        case "series": "系列"
        default: raw
        }
    }

    static func ordered(_ values: Set<String>) -> [String] {
        let known = standard.filter { values.contains($0) }
        let extra = values.filter { !standard.contains($0) }.sorted()
        return known + extra
    }
}

private struct ManagedTag: Decodable, Identifiable {
    let id: Int
    let name: String
    let namespace: String
    let count: Int?

    var displayNamespace: String { TagNamespace.displayName(namespace) }
    var qualifiedName: String { "\(displayNamespace) · \(name)" }
}

private enum ManagedTagSort: String, CaseIterable {
    case count, name

    var title: String {
        switch self {
        case .count: "引用次数"
        case .name: "名称"
        }
    }
}

private struct ManagedTagQuery: Equatable {
    let namespace: String
    let search: String
    let sort: ManagedTagSort

    static let catalog = Self(namespace: "", search: "", sort: .count)

    var parameters: [URLQueryItem] {
        var items = [URLQueryItem(name: "sort", value: sort.rawValue)]
        if !namespace.isEmpty { items.append(.init(name: "namespace", value: namespace)) }
        if !search.isEmpty { items.append(.init(name: "q", value: search)) }
        return items
    }

    func fetch(from api: API) async throws -> [ManagedTag] {
        try await api.get([ManagedTag].self, "tags", query: parameters)
    }
}

struct TagsManagementView: View {
    var onOpenLibrary: ((Filter) -> Void)? = nil

    @EnvironmentObject private var shelf: Shelf
    @State private var catalog: [ManagedTag]?
    @State private var needsCatalog = true
    @State private var results: [ManagedTag] = []
    @State private var loadedQuery: ManagedTagQuery?
    @State private var requestID = UUID()
    @State private var reload = 0
    @State private var loadError: String?
    @State private var search = ""
    @State private var namespace = ""
    @State private var sort = ManagedTagSort.count
    @State private var edit: Edit?
    @State private var confirmation: Confirmation?
    @State private var notice: String?
    @State private var mutating = false

    private var canManageTags: Bool { shelf.api.identity != nil }
    private var namespaces: [String] { TagNamespace.ordered(Set((catalog ?? []).map(\.namespace))) }
    private var zeroCount: Int? { catalog?.filter { ($0.count ?? 0) == 0 }.count }
    private var query: ManagedTagQuery {
        ManagedTagQuery(namespace: namespace, search: search.trimmingCharacters(in: .whitespacesAndNewlines), sort: sort)
    }

    var body: some View {
        List {
            controls
            if let loadError {
                RetryView(message: loadError) { reload += 1 }
            }
            if loadedQuery == query {
                if results.isEmpty && loadError == nil {
                    ContentUnavailableView("没有找到标签", systemImage: "tag")
                        .listRowBackground(Color.clear)
                }
                ForEach(results) { tag in
                    row(tag)
                }
            } else if loadError == nil {
                ProgressView("加载标签").frame(maxWidth: .infinity)
            }
        }
        .accessibilityIdentifier("tags-management-view")
        .navigationTitle("标签管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if canManageTags {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        let candidates = Set((catalog ?? []).filter { ($0.count ?? 0) == 0 }.map(\.id))
                        if !candidates.isEmpty { confirmation = .cleanup(candidates) }
                    } label: {
                        Text("清理 \((zeroCount ?? 0).formatted())")
                    }
                    .accessibilityLabel("清理零引用标签")
                    .accessibilityIdentifier("tags-cleanup-zero")
                    .accessibilityValue(zeroCount.map { "\($0) 个零引用标签" } ?? "正在加载")
                    .disabled(mutating || needsCatalog || (zeroCount ?? 0) == 0)
                }
            }
        }
        .task(id: LoadKey(query: query, reload: reload)) { await load(query, debounce: true) }
        .refreshable { await load(query, refreshCatalog: true) }
        .sheet(item: $edit) { edit in
            switch edit {
            case let .rename(tag):
                RenameManagedTag(tag: tag, knownNamespaces: namespaces) { name, namespace in
                    try await mutate {
                        let reply = try await shelf.api.data("tags/\(tag.id)", method: "PATCH",
                                                             body: ["name": name, "namespace": namespace])
                        _ = try shelf.api.decode(ManagedTag.self, reply.0)
                    }
                }
            case let .merge(tag):
                MergeManagedTag(source: tag, tags: catalog ?? []) { target in
                    try await mutate {
                        let reply = try await shelf.api.data("tags/\(tag.id)/merge", method: "POST",
                                                             body: ["target_id": target.id])
                        _ = try shelf.api.decode(TagMergeReply.self, reply.0)
                    }
                }
            }
        }
        .confirmationDialog(confirmation?.action ?? "删除标签", isPresented: confirmationPresented, presenting: confirmation) { choice in
            Button(choice.action, role: .destructive) {
                Task { await remove(choice) }
            }
            Button("取消", role: .cancel) {}
        } message: { choice in
            Text(choice.message)
        }
        .alert("标签管理", isPresented: noticePresented) {
            Button("好", role: .cancel) {}
        } message: {
            Text(notice ?? "")
        }
    }

    private var controls: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("搜索标签", text: $search)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("tags-search")
                if !search.isEmpty {
                    Button {
                        search = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("清除搜索")
                }
            }
            Picker("命名空间", selection: $namespace) {
                Text("全部").tag("")
                if !namespace.isEmpty && !namespaces.contains(namespace) {
                    Text(TagNamespace.displayName(namespace)).tag(namespace)
                }
                ForEach(namespaces, id: \.self) { value in
                    Text(TagNamespace.displayName(value)).tag(value)
                }
            }
            .accessibilityIdentifier("tags-namespace-picker")
            Picker("排序", selection: $sort) {
                ForEach(ManagedTagSort.allCases, id: \.self) { value in
                    Text(value.title).tag(value)
                }
            }
            if let zeroCount, canManageTags {
                Text("\(zeroCount.formatted()) 个零引用标签")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ tag: ManagedTag) -> some View {
        Group {
            if onOpenLibrary != nil {
                Button {
                    open(tag)
                } label: {
                    HStack {
                        ManagedTagLabel(tag: tag)
                        Image(systemName: "chevron.forward")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                ManagedTagLabel(tag: tag)
            }
        }
        .accessibilityIdentifier("tag-row-\(tag.name)")
        .contextMenu {
            if onOpenLibrary != nil {
                Button("查看作品", systemImage: "rectangle.stack") { open(tag) }
            }
            if canManageTags {
                Button("重命名标签", systemImage: "pencil") { edit = .rename(tag) }.disabled(mutating)
                Button("合并标签", systemImage: "arrow.triangle.merge") { edit = .merge(tag) }.disabled(mutating)
                Button("删除标签", systemImage: "trash", role: .destructive) { confirmation = .delete(tag) }
                    .disabled(mutating)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if canManageTags && !mutating {
                Button("删除标签", systemImage: "trash", role: .destructive) { confirmation = .delete(tag) }
                Button("重命名标签", systemImage: "pencil") { edit = .rename(tag) }.tint(.heAccent)
                Button("合并标签", systemImage: "arrow.triangle.merge") { edit = .merge(tag) }.tint(.indigo)
            }
        }
    }

    private func open(_ tag: ManagedTag) {
        onOpenLibrary?(Filter(include: [tag.name]))
    }

    private struct LoadKey: Equatable {
        let query: ManagedTagQuery
        let reload: Int
    }

    private func load(_ query: ManagedTagQuery, debounce: Bool = false, refreshCatalog: Bool = false) async {
        let request = UUID()
        requestID = request
        if refreshCatalog { needsCatalog = true }
        loadError = nil
        do {
            if debounce && !query.search.isEmpty && loadedQuery != query {
                try await Task.sleep(for: .milliseconds(250))
            }
            if needsCatalog {
                let fresh = try await ManagedTagQuery.catalog.fetch(from: shelf.api)
                guard request == requestID, !Task.isCancelled else { return }
                catalog = fresh
                needsCatalog = false
            }
            let tags: [ManagedTag]
            if query == .catalog, let catalog {
                tags = catalog
            } else {
                tags = try await query.fetch(from: shelf.api)
            }
            guard request == requestID, !Task.isCancelled else { return }
            results = tags
            loadedQuery = query
        } catch {
            if request == requestID && !Task.isCancelled { loadError = error.localizedDescription }
        }
    }

    private enum Edit: Identifiable {
        case rename(ManagedTag), merge(ManagedTag)

        var id: String {
            switch self {
            case let .rename(tag): "rename-\(tag.id)"
            case let .merge(tag): "merge-\(tag.id)"
            }
        }
    }

    private enum Confirmation {
        case delete(ManagedTag)
        case cleanup(Set<Int>)

        var action: String {
            switch self {
            case .delete: "删除标签"
            case .cleanup: "清理零引用标签"
            }
        }

        var message: String {
            switch self {
            case let .delete(tag):
                "删除「\(tag.qualifiedName)」并移除它与作品的关联？"
            case let .cleanup(ids):
                "确认删除这 \(ids.count.formatted()) 个零引用标签？"
            }
        }
    }

    private var confirmationPresented: Binding<Bool> {
        Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } })
    }

    private var noticePresented: Binding<Bool> {
        Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })
    }

    private struct TagMergeReply: Decodable {
        let message: String
        let sourceId: Int
        let targetId: Int
    }

    private struct TagDeleteReply: Decodable {
        let message: String
        let id: Int
    }

    private func mutate(alwaysRefresh: Bool = false, _ action: () async throws -> Void) async throws {
        guard canManageTags, !mutating else { throw ServerError("暂时无法执行标签操作。") }
        mutating = true
        var shouldRefresh = alwaysRefresh
        defer {
            mutating = false
            if shouldRefresh {
                requestID = UUID()
                needsCatalog = true
                loadedQuery = nil
                reload += 1
                shelf.revision += 1
            }
        }
        try await action()
        shouldRefresh = true
    }

    private func remove(_ choice: Confirmation) async {
        var deleted = 0
        let isCleanup: Bool
        if case .cleanup = choice { isCleanup = true } else { isCleanup = false }
        do {
            try await mutate(alwaysRefresh: isCleanup) {
                switch choice {
                case let .delete(tag):
                    try await delete(tag.id)
                case let .cleanup(confirmed):
                    // The backend exposes single-tag deletion. Recheck each candidate's
                    // reference count from a fresh catalog before starting the batch.
                    let fresh = try await ManagedTagQuery.catalog.fetch(from: shelf.api)
                    for tag in fresh where confirmed.contains(tag.id) && (tag.count ?? 0) == 0 {
                        do {
                            try await delete(tag.id)
                            deleted += 1
                        } catch let error as ServerError where error.status == 404 {
                            continue
                        }
                    }
                }
            }
            if isCleanup { notice = "已清理 \(deleted.formatted()) 个零引用标签。" }
        } catch {
            if isCleanup {
                notice = "已清理 \(deleted.formatted()) 个零引用标签。\(error.localizedDescription)"
            } else {
                notice = error.localizedDescription
            }
        }
    }

    private func delete(_ id: Int) async throws {
        let reply = try await shelf.api.data("tags/\(id)", method: "DELETE")
        _ = try shelf.api.decode(TagDeleteReply.self, reply.0)
    }
}

private struct ManagedTagLabel: View {
    let tag: ManagedTag

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(tag.name).font(.body.weight(.medium))
                Text(tag.displayNamespace)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color(.tertiarySystemFill), in: Capsule())
            }
            Spacer(minLength: 5)
            Text("\((tag.count ?? 0).formatted()) 部作品")
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

private struct RenameManagedTag: View {
    let tag: ManagedTag
    let knownNamespaces: [String]
    let save: (String, String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var namespace: String
    @State private var saving = false
    @State private var error: String?

    init(tag: ManagedTag, knownNamespaces: [String], save: @escaping (String, String) async throws -> Void) {
        self.tag = tag
        self.knownNamespaces = knownNamespaces
        self.save = save
        _name = State(initialValue: tag.name)
        _namespace = State(initialValue: tag.namespace)
    }

    private var namespaceChoices: [String] {
        var set = Set(TagNamespace.standard)
        set.formUnion(knownNamespaces)
        if !tag.namespace.isEmpty { set.insert(tag.namespace) }
        return TagNamespace.ordered(set)
    }

    private var cleanedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var cleanedNamespace: String {
        let value = namespace.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "general" : value
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("标签名称") {
                    TextField("标签名称", text: $name)
                }
                Section("命名空间") {
                    Picker("预设类别", selection: Binding(
                        get: { namespaceChoices.contains(cleanedNamespace) ? cleanedNamespace : "" },
                        set: { if !$0.isEmpty { namespace = $0 } }
                    )) {
                        ForEach(namespaceChoices, id: \.self) { value in
                            Text("\(TagNamespace.displayName(value)) (\(value))").tag(value)
                        }
                        if !namespaceChoices.contains(cleanedNamespace) {
                            Text("自定义").tag("")
                        }
                    }
                    TextField("自定义命名空间", text: $namespace)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .disabled(saving)
            .navigationTitle("重命名标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await submit() } }
                        .disabled(saving || cleanedName.isEmpty || (cleanedName == tag.name && cleanedNamespace == tag.namespace))
                }
            }
            .interactiveDismissDisabled(saving)
        }
    }

    private func submit() async {
        guard !saving else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            try await save(cleanedName, cleanedNamespace)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct MergeManagedTag: View {
    let source: ManagedTag
    let tags: [ManagedTag]
    let merge: (ManagedTag) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var target: ManagedTag?
    @State private var confirming = false
    @State private var saving = false
    @State private var error: String?

    private var candidates: [ManagedTag] {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return tags.filter { tag in
            tag.id != source.id && (text.isEmpty || tag.name.localizedCaseInsensitiveContains(text)
                || tag.displayNamespace.localizedCaseInsensitiveContains(text)
                || tag.namespace.localizedCaseInsensitiveContains(text))
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("来源标签") { ManagedTagLabel(tag: source) }
                if let error { Text(error).foregroundStyle(.red) }
                Section("选择目标标签") {
                    TextField("搜索目标标签", text: $search)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if candidates.isEmpty {
                        Text("没有找到目标标签").foregroundStyle(.secondary)
                    }
                    ForEach(candidates) { tag in
                        Button {
                            target = tag
                        } label: {
                            HStack {
                                ManagedTagLabel(tag: tag)
                                if target?.id == tag.id {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.heAccent)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(target?.id == tag.id ? .isSelected : [])
                    }
                }
            }
            .disabled(saving)
            .navigationTitle("合并标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("合并") { confirming = true }.disabled(saving || target == nil)
                }
            }
            .interactiveDismissDisabled(saving)
            .confirmationDialog("合并标签", isPresented: $confirming, presenting: target) { target in
                Button("合并标签", role: .destructive) { Task { await submit(target) } }
                Button("取消", role: .cancel) {}
            } message: { target in
                Text("将「\(source.qualifiedName)」的作品关联移到「\(target.qualifiedName)」，然后删除来源标签？")
            }
        }
    }

    private func submit(_ target: ManagedTag) async {
        guard !saving else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            try await merge(target)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
