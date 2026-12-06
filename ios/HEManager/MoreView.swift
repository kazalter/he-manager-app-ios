import SwiftUI

struct MoreView: View {
    let session: LoginSession
    @EnvironmentObject private var connection: Connection
    @EnvironmentObject private var shelf: Shelf
    @AppStorage("appearance") private var appearance = "system"
    @State private var confirm = false

    /// Row icon in a tinted rounded tile, so every entry lines up and reads as one group.
    private func row(_ title: String, _ icon: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.heAccent)
                .frame(width: 30, height: 30)
                .background(Color.heAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LibraryBanner(title: session.account.username, subtitle: session.account.isAdmin ? "管理员" : "个人账号", emblem: "person.crop.circle")
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    HStack {
                        Label(session.base.absoluteString, systemImage: "server.rack")
                            .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                        Spacer()
                        Button { confirm = true } label: { Image(systemName: "rectangle.portrait.and.arrow.right").frame(width: 44, height: 44) }
                            .buttonStyle(.borderless).accessibilityLabel("退出登录")
                    }
                }
                Section("我的媒体库") {
                    NavigationLink { CreatorsView() } label: { row("创作者", "person.2") }
                    NavigationLink {
                        StatsDashboardView { shelf.openLibrary(with: $0) }
                    } label: { row("数据看板", "chart.bar.xaxis") }
                    NavigationLink {
                        TagsManagementView { shelf.openLibrary(with: $0) }
                    } label: { row("标签管理", "tag") }
                    if session.account.isAdmin {
                        NavigationLink { DownloadCenterView() } label: { row("下载任务", "arrow.down.circle") }
                    }
                }
                Section("图鉴") {
                    NavigationLink {
                        WebTool(title: "BD2 动态", route: "/bd2-spine?embed=true", presentation: .bd2)
                    } label: { row("BD2 动态", "figure.dance") }
                    NavigationLink { Live2DGalleryView() } label: { row("碧蓝航线", "water.waves") }
                }
                if session.account.isAdmin {
                    Section("管理") {
                        NavigationLink { AssistantView() } label: { row("媒体库管家", "sparkles") }
                        NavigationLink { DedupView() } label: { row("重复媒体管理", "square.on.square") }
                        NavigationLink { DiscardedView() } label: { row("丢弃记录", "archivebox") }
                        NavigationLink { UsersManagementView() } label: { row("用户管理", "person.2.badge.gearshape") }
                    }
                }
                Section("设备外观") {
                    Picker("外观", selection: $appearance) {
                        Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark")
                    }
                }
                if session.account.isAdmin {
                    Section("服务器") {
                        NavigationLink { ServerSettingsView() } label: { row("服务器设置", "gearshape.2") }
                    }
                }
            }.navigationTitle("更多").alert("退出当前账号？", isPresented: $confirm) {
                Button("取消", role: .cancel) {}
                Button("退出登录", role: .destructive) { connection.disconnect() }
            }
        }
    }
}
