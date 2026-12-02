import SwiftUI

struct WorkEditor: View {
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @State private var work: Media
    @State private var name: String
    @State private var newTag = ""
    @State private var busy = false
    @State private var problem: String?
    let changed: (Media) -> Void

    init(item: Media, changed: @escaping (Media) -> Void) {
        _work = State(initialValue: item)
        _name = State(initialValue: item.title)
        self.changed = changed
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("作品名称") {
                    TextField("标题", text: $name, axis: .vertical)
                    Button("保存名称") {
                        Task { await write { try await shelf.api.patch(work.id, ["title": trimmedName]) } }
                    }.disabled(trimmedName.isEmpty || trimmedName == work.title)
                }
                Section("作品标签") {
                    ForEach(work.tags) { tag in
                        HStack {
                            Label(tag.name, systemImage: "tag"); Spacer()
                            Button { Task { await tagRequest(method: "DELETE", suffix: "/\(tag.id)") } } label: {
                                Image(systemName: "minus.circle").foregroundStyle(.red)
                            }.accessibilityLabel("移除\(tag.name)")
                        }
                    }
                    HStack {
                        TextField("添加标签", text: $newTag)
                        Button("添加") {
                            Task { await tagRequest(method: "POST", suffix: "", name: newTag.trimmingCharacters(in: .whitespacesAndNewlines)) }
                        }.disabled(newTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                if let problem { Text(problem).foregroundStyle(.red) }
            }.disabled(busy).navigationTitle("整理作品").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { dismiss() }.disabled(busy) }
        }.interactiveDismissDisabled(busy)
    }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func tagRequest(method: String, suffix: String, name: String? = nil) async {
        await write {
            let body = name.map { ["name": $0] }
            let data = try await shelf.api.data("media/\(work.id)/tags" + suffix, method: method, body: body).0
            let result = try shelf.api.decode(Media.self, data)
            if method == "POST" { newTag = "" }
            return result
        }
    }
    @MainActor private func write(_ operation: () async throws -> Media) async {
        guard !busy else { return }
        busy = true; problem = nil
        defer { busy = false }
        do { work = try await operation(); changed(work) }
        catch { problem = error.localizedDescription }
    }
}
