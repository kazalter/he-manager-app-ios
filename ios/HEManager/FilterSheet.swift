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
                    }
                    Picker("最低评分", selection: $filter.minRating) {
                        Text("不限").tag(0)
                        ForEach(1...5, id: \.self) { Text("\($0) 星").tag($0) }
                    }
                }
                Section("标签") {
                    Picker("匹配方式", selection: $filter.matchAll) {
                        Text("包含全部").tag(true)
                        Text("包含任一").tag(false)
                    }.pickerStyle(.segmented)
                    TextField("查找标签", text: $search).autocorrectionDisabled()
                    let names = filter.include.union(filter.exclude).sorted()
                    ForEach(names, id: \.self) { name in row(name) }
                    ForEach(tags.filter { !names.contains($0.name) }, id: \.id) { tag in row(tag.name) }
                    if let problem { RetryView(message: problem) { retry += 1 } }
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
    private func row(_ name: String) -> some View {
        HStack {
            Text(name)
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
}
