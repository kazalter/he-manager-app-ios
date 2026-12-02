import SwiftUI

private struct Creator: Decodable, Identifiable {
    let key: String
    let displayName: String
    let mediaCount: Int
    let coverPath: String?
    var id: String { key }
}

struct CreatorsView: View {
    @EnvironmentObject private var shelf: Shelf
    @State private var creators: [Creator] = []
    @State private var search = ""
    @State private var message: String?
    @State private var busy = false
    @State private var retry = 0
    var body: some View {
        NavigationStack {
            List(creators) { creator in
                NavigationLink {
                    CreatorWorks(creator: creator)
                } label: {
                    HStack(spacing: 14) {
                        Cover(name: creator.coverPath, kind: nil).frame(width: 54, height: 54).clipShape(Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(creator.displayName).font(.headline)
                            Text("\(creator.mediaCount) 部作品").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .overlay {
                if let message { RetryView(message: message) { retry += 1 } }
                else if busy { ProgressView() }
                else if creators.isEmpty { ContentUnavailableView("没有找到创作者", systemImage: "person.2") }
            }.listStyle(.plain).navigationTitle("创作者").searchable(text: $search, prompt: "搜索创作者")
            .task(id: "\(retry)|\(search)") {
                busy = true
                message = nil
                do {
                    if !search.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
                    let result = try await shelf.api.get([Creator].self, "mobile/creators", query: [.init(name: "search", value: search)])
                    try Task.checkCancellation()
                    creators = result
                } catch { if !Task.isCancelled { message = error.localizedDescription; creators = [] } }
                if !Task.isCancelled { busy = false }
            }
        }
    }
}

private struct WorksReply: Decodable {
    struct Work: Decodable, Identifiable {
        let id: Int
        let title: String
        let coverPath: String?
        let mediaType: String
    }
    let media: [Work]
}

private struct CreatorWorks: View {
    let creator: Creator
    @EnvironmentObject private var shelf: Shelf
    @State private var works: [WorksReply.Work]?
    @State private var message: String?
    @State private var retry = 0
    var body: some View {
        List(works ?? []) { item in
            NavigationLink { MediaDetail(id: item.id) } label: {
                HStack(spacing: 14) {
                    Cover(name: item.coverPath, kind: MediaKind(rawValue: item.mediaType))
                        .frame(width: 48, height: 60).clipShape(RoundedRectangle(cornerRadius: 6))
                    Text(item.title)
                }
            }
        }
        .navigationTitle(creator.displayName).navigationBarTitleDisplayMode(.inline)
        .overlay {
            if let message { RetryView(message: message) { retry += 1 } }
            else if works == nil { ProgressView() }
        }
        .task(id: retry) {
            message = nil
            do { works = try await shelf.api.get(WorksReply.self, "mobile/creators/detail", query: [.init(name: "key", value: creator.key)]).media }
            catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }
}
