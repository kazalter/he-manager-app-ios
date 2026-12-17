import SwiftUI

struct MoreView: View {
    let session: LoginSession
    @EnvironmentObject private var connection: Connection
    @EnvironmentObject private var shelf: Shelf
    @AppStorage("appearance") private var appearance = "system"
    @State private var confirm = false
    @State private var detailsFilter = Filter()

    /// Row icon in a semantic tinted rounded tile so every section has crisp visual rhythm.
    private func row(_ title: String, _ icon: String, tint: Color = Color.heAccent) -> some View {
        Label {
            Text(title)
                .font(.body)
        } icon: {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(tint.opacity(0.22), lineWidth: 0.5)
                )
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LibraryBanner(title: session.account.username, subtitle: session.account.isAdmin ? "管理员" : "个人账号", emblem: "person.crop.circle")
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    HStack(spacing: 10) {
                        Circle()
                            .fill(.green)
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        Label(session.base.absoluteString, systemImage: "server.rack")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .textSelection(.enabled)
                        Spacer()
                        Button {
                            HEHaptics.light()
                            confirm = true
                        } label: {
                            Image(systemName: "rectangle.portrait.and.arrow.right")
                                .foregroundStyle(.secondary)
                                .frame(width: 40, height: 40)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("退出登录")
                    }
                }
                Section("我的媒体库") {
                    NavigationLink {
                        BrowseView(mode: .details, filter: $detailsFilter)
                    } label: { row("作品详情", "info.circle", tint: .blue) }
                    NavigationLink { WorthView() } label: { row("推荐收藏", "heart", tint: HETheme.rose) }
                    NavigationLink { CreatorsView() } label: { row("创作者", "person.2", tint: .indigo) }
                    NavigationLink {
                        StatsDashboardView { shelf.openLibrary(with: $0) }
                    } label: { row("数据看板", "chart.bar.xaxis", tint: .blue) }
                    NavigationLink {
                        TagsManagementView { shelf.openLibrary(with: $0) }
                    } label: { row("标签管理", "tag", tint: .teal) }
                    if session.account.isAdmin {
                        NavigationLink { DownloadCenterView() } label: { row("下载任务", "arrow.down.circle", tint: .cyan) }
                    }
                }
                Section("Live2D 图鉴") {
                    NavigationLink {
                        WebTool(title: "BD2 动态", route: "/live2d?game=bd2&embed=true", presentation: .bd2)
                    } label: { row("BD2 动态", "figure.dance", tint: .pink) }
                    NavigationLink { Live2DGalleryView() } label: { row("碧蓝航线", "water.waves", tint: .blue) }
                    NavigationLink {
                        WebTool(title: "交错战线", route: "/live2d?game=crosscore&embed=true", presentation: .crossCore)
                    } label: { row("交错战线", "hand.tap", tint: .purple) }
                }
                if session.account.isAdmin {
                    Section("管理") {
                        NavigationLink { AssistantView() } label: { row("媒体库管家", "sparkles", tint: .purple) }
                        NavigationLink { DedupView() } label: { row("重复媒体管理", "square.on.square", tint: .orange) }
                        NavigationLink { DiscardedView() } label: { row("丢弃记录", "archivebox", tint: .brown) }
                        NavigationLink { UsersManagementView() } label: { row("用户管理", "person.2.badge.gearshape", tint: .mint) }
                    }
                }
                Section("设备外观") {
                    Picker("外观", selection: $appearance) {
                        Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark")
                    }
                }
                if session.account.isAdmin {
                    Section("服务器") {
                        NavigationLink { ServerSettingsView() } label: { row("服务器设置", "gearshape.2", tint: .gray) }
                    }
                }
            }
            .heMiniAudioInset()
            .navigationTitle("更多")
            .alert("退出当前账号？", isPresented: $confirm) {
                Button("取消", role: .cancel) {}
                Button("退出登录", role: .destructive) { connection.disconnect() }
            }
        }
    }
}
