import SwiftUI

struct FilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var shelf: Shelf
    @State private var filter: Filter
    @State private var search = ""
    @State private var tags: [Media.Tag] = []
    @State private var problem: String?
    @State private var retry = 0
    let apply: (Filter) -> Void
    init(selection: Filter, apply: @escaping (Filter) -> Void) {
        _filter = State(initialValue: selection)
        self.apply = apply
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("阅读与播放进度", selection: $filter.viewing) {
                        ForEach(Viewing.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("来源", selection: $filter.source) {
                        Text("全部").tag("")
                        Text("本地").tag("local")
                        Text("X").tag("x")
                        Text("WNACG").tag("wnacg")
                        Text("ASMR").tag("asmr")
                        Text("Pawchive").tag("pawchive")
                    }
                    Picker("最低评分", selection: $filter.minRating) {
                        Text("不限").tag(0)
                        ForEach(1...5, id: \.self) { Text("\($0) 星").tag($0) }
                    }
                    if !filter.tagNamespace.isEmpty {
                        HStack {
                            Text("标签分类")
                            Spacer()
                            Text(namespaceLabel(filter.tagNamespace)).foregroundStyle(.secondary)
                            Button { filter.tagNamespace = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }.buttonStyle(.borderless).accessibilityLabel("清除标签分类")
                        }
                    }
                }
                Section("标签") {
                    Picker("匹配方式", selection: $filter.matchAll) {
                        Text("包含全部").tag(true)
                        Text("包含任一").tag(false)
                    }.pickerStyle(.segmented)
                    TextField("查找标签", text: $search).autocorrectionDisabled()
                    let namespaces = Dictionary(tags.map { ($0.name, $0.namespace) }, uniquingKeysWith: { first, _ in first })
                    let names = filter.include.union(filter.exclude).sorted()
                    ForEach(names, id: \.self) { name in row(name, namespace: namespaces[name] ?? nil) }
                    ForEach(tags.filter { !names.contains($0.name) }, id: \.id) { tag in row(tag.name, namespace: tag.namespace) }
                    if let problem { RetryView(message: problem) { retry += 1 } }
                }
                Section {
                    Button("重置筛选", role: .destructive) {
                        filter = filter.clearingAdvanced()
                        search = ""
                    }.disabled(filter.advancedCount == 0 && filter.matchAll)
                }
            }.navigationTitle("作品筛选").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("应用") { apply(filter); dismiss() } }
            }
            .task(id: "\(retry)/\(search)") {
                problem = nil
                do {
                    if !search.isEmpty { try await Task.sleep(for: .milliseconds(220)) }
                    let result = try await shelf.api.get([Media.Tag].self, "tags", query: [.init(name: "q", value: search), .init(name: "sort", value: "count"), .init(name: "limit", value: "50")])
                    try Task.checkCancellation()
                    tags = result
                } catch { if !Task.isCancelled { problem = error.localizedDescription } }
            }
        }
    }
    private func row(_ name: String, namespace: String? = nil) -> some View {
        HStack(spacing: 8) {
            Text(name)
            if let badge = namespaceBadge(namespace) {
                Text(badge)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(.tertiarySystemFill), in: Capsule())
            }
            Spacer()
            Button {
                filter.exclude.remove(name)
                if !filter.include.insert(name).inserted { filter.include.remove(name) }
            } label: { Image(systemName: filter.include.contains(name) ? "plus.circle.fill" : "plus.circle") }
                .buttonStyle(.borderless).accessibilityLabel("包含\(name)")
            Button {
                filter.include.remove(name)
                if !filter.exclude.insert(name).inserted { filter.exclude.remove(name) }
            } label: { Image(systemName: filter.exclude.contains(name) ? "minus.circle.fill" : "minus.circle") }
                .buttonStyle(.borderless).accessibilityLabel("排除\(name)")
        }
    }

    private func namespaceBadge(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, trimmed.lowercased() != "general" else { return nil }
        return namespaceLabel(trimmed)
    }

    private func namespaceLabel(_ raw: String) -> String {
        switch raw.lowercased() {
        case "general": return "通用"
        case "artist": return "作者"
        case "circle": return "社团"
        case "parody": return "原作"
        case "character": return "角色"
        case "category": return "分类"
        case "language": return "语言"
        case "source": return "来源"
        default: return raw
        }
    }
}
