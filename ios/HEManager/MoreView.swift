import SwiftUI

struct MoreView: View {
    let session: LoginSession
    @EnvironmentObject private var connection: Connection
    @AppStorage("appearance") private var appearance = "system"
    @State private var confirm = false
    var body: some View {
        NavigationStack {
            List {
                Section {
                    LibraryBanner(title: session.account.username, subtitle: session.account.isAdmin ? "管理员" : "个人账号", emblem: "person.crop.circle")
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    HStack {
                        Text(session.base.absoluteString).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                        Spacer()
                        Button { confirm = true } label: { Image(systemName: "rectangle.portrait.and.arrow.right").frame(width: 44, height: 44) }
                            .buttonStyle(.borderless).accessibilityLabel("退出登录")
                    }
                }
                Section("我的媒体库") {
                    NavigationLink { CreatorsView() } label: { Label("创作者", systemImage: "person.2") }
                    NavigationLink { StatsView() } label: { Label("数据看板", systemImage: "chart.bar.xaxis") }
                    tool("标签管理", "tag", "/tags")
                    if session.account.isAdmin {
                        NavigationLink { DownloadCenterView() } label: { Label("下载任务", systemImage: "arrow.down.circle") }
                    }
                }
                Section("图鉴") {
                    tool("角色鉴赏", "figure.dance", "/bd2-spine")
                    tool("碧蓝航线", "water.waves", "/live2d")
                }
                if session.account.isAdmin {
                    Section("管理") {
                        tool("媒体库管家", "bubble.left.and.sparkles", "/assistant")
                        tool("重复媒体管理", "square.on.square", "/dedup")
                        tool("丢弃记录", "archivebox", "/discarded")
                        tool("用户管理", "person.2.badge.gearshape", "/users")
                    }
                }
                Section("设置") {
                    Picker("外观", selection: $appearance) {
                        Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark")
                    }
                    tool("服务器设置", "gearshape.2", "/settings")
                }
            }.navigationTitle("更多").alert("退出当前账号？", isPresented: $confirm) {
                Button("取消", role: .cancel) {}
                Button("退出登录", role: .destructive) { connection.disconnect() }
            }
        }
    }
    private func tool(_ title: String, _ symbol: String, _ route: String) -> some View {
        NavigationLink { WebTool(title: title, route: route) } label: { Label(title, systemImage: symbol) }
    }
}

struct StatsView: View {
    struct Overview: Decodable {
        let total: Int
        let favorites: Int
        let byType: [String: Int]
        let viewStatus: [String: Int]
        let totalSizeBytes: Int64
    }
    @EnvironmentObject private var shelf: Shelf
    @State private var stats: Overview?
    @State private var problem: String?
    @State private var retry = 0
    var body: some View {
        List {
            if let stats {
                LibraryBanner(title: "\(stats.total) 部作品", subtitle: "已索引 " + ByteCountFormatter.string(fromByteCount: stats.totalSizeBytes, countStyle: .file), emblem: "chart.bar.fill")
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                Section("类型分布") {
                    ForEach(MediaKind.allCases, id: \.self) { kind in
                        let count = stats.byType[kind.rawValue] ?? 0
                        VStack(spacing: 8) {
                            LabeledContent { Text("\(count)").monospacedDigit() } label: { Label(kind.label, systemImage: kind.icon) }
                            ProgressView(value: Double(count), total: Double(max(1, stats.total))).tint(kind.ink)
                        }.padding(.vertical, 3)
                    }
                }
                Section("浏览记录") {
                    LabeledContent("收藏", value: "\(stats.favorites)")
                    LabeledContent("进行中", value: "\(stats.viewStatus["viewing"] ?? 0)")
                    LabeledContent("已看完", value: "\(stats.viewStatus["viewed"] ?? 0)")
                }
                NavigationLink("查看完整统计") { WebTool(title: "统计", route: "/stats") }
            } else if let problem { RetryView(message: problem) { retry += 1 } }
            else { ProgressView() }
        }.navigationTitle("数据看板").navigationBarTitleDisplayMode(.inline)
            .task(id: retry) { await fetch() }.refreshable { await fetch() }
    }
    private func fetch() async {
        do { stats = try await shelf.api.get(Overview.self, "stats/overview"); problem = nil }
        catch { if !Task.isCancelled { stats = nil; problem = error.localizedDescription } }
    }
}
