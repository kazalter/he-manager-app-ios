import SwiftUI

struct MoreView: View {
    let session: LoginSession
    @EnvironmentObject private var connection: Connection
    @EnvironmentObject private var shelf: Shelf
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
                    NavigationLink {
                        StatsDashboardView { shelf.openLibrary(with: $0) }
                    } label: { Label("数据看板", systemImage: "chart.bar.xaxis") }
                    NavigationLink {
                        TagsManagementView { shelf.openLibrary(with: $0) }
                    } label: { Label("标签管理", systemImage: "tag") }
                    if session.account.isAdmin {
                        NavigationLink { DownloadCenterView() } label: { Label("下载任务", systemImage: "arrow.down.circle") }
                    }
                }
                Section("图鉴") {
                    NavigationLink { BD2GalleryView() } label: { Label("角色鉴赏", systemImage: "figure.dance") }
                    NavigationLink { Live2DGalleryView() } label: { Label("碧蓝航线", systemImage: "water.waves") }
                }
                if session.account.isAdmin {
                    Section("管理") {
                        NavigationLink { AssistantView() } label: { Label("媒体库管家", systemImage: "bubble.left.and.sparkles") }
                        NavigationLink { DedupView() } label: { Label("重复媒体管理", systemImage: "square.on.square") }
                        NavigationLink { DiscardedView() } label: { Label("丢弃记录", systemImage: "archivebox") }
                        NavigationLink { UsersManagementView() } label: { Label("用户管理", systemImage: "person.2.badge.gearshape") }
                    }
                }
                Section("设备外观") {
                    Picker("外观", selection: $appearance) {
                        Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark")
                    }
                }
                if session.account.isAdmin {
                    Section("服务器") {
                        NavigationLink { ServerSettingsView() } label: { Label("服务器设置", systemImage: "gearshape.2") }
                    }
                }
            }.navigationTitle("更多").alert("退出当前账号？", isPresented: $confirm) {
                Button("取消", role: .cancel) {}
                Button("退出登录", role: .destructive) { connection.disconnect() }
            }
        }
    }
}
