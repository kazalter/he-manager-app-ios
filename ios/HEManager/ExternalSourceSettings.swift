import SwiftUI

struct ExternalSourceSettings: View {
    let provider: FavoriteProvider
    let source: ExternalSource?
    let onSave: (ExternalSource) -> Void
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var address: String
    @State private var directory: String
    @State private var pages: Int
    @State private var cookie = ""
    @State private var username = ""
    @State private var password = ""
    @State private var updateMirrors: Bool
    @State private var mirrors: String
    @State private var updatePlaylist: Bool
    @State private var playlist: String
    @State private var format: String
    @State private var version: String
    @State private var autoSync: Bool
    @State private var syncInterval: Int
    @State private var problem: String?
    @State private var busy = false

    init(provider: FavoriteProvider, source: ExternalSource?, onSave: @escaping (ExternalSource) -> Void) {
        self.provider = provider
        self.source = source
        self.onSave = onSave
        _name = State(initialValue: source?.name ?? provider.title)
        _address = State(initialValue: source?.favoritesUrl ?? (provider == .wnacg
            ? "https://www.wnacg.com/users-users_fav.html" : "https://api.asmr-200.com"))
        _directory = State(initialValue: source?.downloadRootPath ?? "")
        _pages = State(initialValue: provider == .wnacg ? 30 : 3)
        _updateMirrors = State(initialValue: source == nil || source?.apiMirrors != nil)
        _mirrors = State(initialValue: source?.apiMirrors ?? "")
        _updatePlaylist = State(initialValue: source == nil || source?.playlistUrl != nil)
        _playlist = State(initialValue: source?.playlistUrl ?? "")
        _format = State(initialValue: source == nil ? "all" : source?.audioFormatFilter ?? "")
        _version = State(initialValue: source == nil ? "all" : source?.audioVersionFilter ?? "")
        _autoSync = State(initialValue: source?.autoSyncEnabled ?? false)
        _syncInterval = State(initialValue: source?.autoSyncIntervalHours ?? 24)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("来源") {
                    TextField("名称", text: $name)
                    TextField(provider == .wnacg ? "收藏地址" : "API 地址", text: $address)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("服务器下载目录", text: $directory, prompt: Text("/media/downloads"))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Stepper("同步 \(pages) 页", value: $pages, in: 1...30)
                }
                Section {
                    if provider == .wnacg {
                        SecureField(source?.cookieSaved == true ? "替换 Cookie" : "Cookie", text: $cookie)
                    } else {
                        TextField("ASMR 用户名", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("ASMR 密码", text: $password)
                    }
                } header: {
                    Text("来源凭据")
                } footer: {
                    if source?.cookieSaved == true {
                        Text(provider == .wnacg ? "服务器已保存 Cookie，留空继续使用。" : "服务器已保存登录凭据，留空继续使用。")
                    }
                }
                if provider == .asmr { audioSettings }
                if let problem {
                    Section { Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
                }
                Section {
                    Button {
                        run { try await sync() }
                    } label: {
                        if busy { ProgressView("正在保存或同步") }
                        else { Text("保存并同步收藏") }
                    }.disabled(!canSync)
                    if let source {
                        Button("保存名称和下载目录") { run { try await saveBasics(source) } }
                            .disabled(clean(name).isEmpty)
                    }
                }
                if provider == .wnacg, let source { autoSyncSettings(source) }
            }
            .disabled(busy)
            .navigationTitle(source == nil ? "添加 \(provider.title) 来源" : "\(provider.title) 设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) } }
        }.interactiveDismissDisabled(busy)
    }

    private var canSync: Bool {
        guard !clean(name).isEmpty, let url = URL(string: clean(address)), url.host != nil,
              ["http", "https"].contains(url.scheme?.lowercased()) else { return false }
        if provider == .wnacg { return source?.cookieSaved == true || !clean(cookie).isEmpty }
        guard !format.isEmpty, !version.isEmpty else { return false }
        if !password.isEmpty { return !clean(username).isEmpty || source?.cookieSaved == true }
        return clean(username).isEmpty && source?.cookieSaved == true
    }

    private var audioSettings: some View {
        Section {
            if source != nil, source?.apiMirrors == nil {
                Toggle("替换服务器的镜像列表", isOn: $updateMirrors)
            }
            if updateMirrors {
                TextField("API 镜像地址", text: $mirrors, axis: .vertical).lineLimit(2...4)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            if source != nil, source?.playlistUrl == nil {
                Toggle("替换服务器的播放列表", isOn: $updatePlaylist)
            }
            if updatePlaylist {
                TextField("播放列表地址", text: $playlist).keyboardType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            Picker("音频格式", selection: $format) {
                if format.isEmpty { Text("请选择").tag("") }
                Text("全部格式").tag("all")
                Text("排除 WAV").tag("no_wav")
                Text("仅 MP3").tag("mp3_only")
            }.accessibilityIdentifier("asmr-format")
            Picker("音效版本", selection: $version) {
                if version.isEmpty { Text("请选择").tag("") }
                Text("全部版本").tag("all")
                Text("无音效").tag("no_se")
                Text("有音效").tag("se_only")
            }.accessibilityIdentifier("asmr-version")
        } header: {
            Text("音频与播放列表")
        } footer: {
            if format.isEmpty || version.isEmpty {
                Text("当前服务器未返回原音频筛选值。请确认格式和音效版本后再同步。")
            } else if updatePlaylist {
                Text("播放列表地址留空时同步标记收藏。")
            }
        }
    }

    private func autoSyncSettings(_ source: ExternalSource) -> some View {
        Section {
            Toggle("自动同步", isOn: $autoSync)
            if autoSync {
                Stepper("每 \(syncInterval) 小时", value: $syncInterval, in: 1...168)
            }
            Button("保存自动同步") {
                run {
                    let data = try await shelf.api.data("auto-sync/wnacg/\(source.id)", method: "PATCH", body: [
                        "auto_sync_enabled": autoSync, "auto_sync_interval_hours": syncInterval
                    ]).0
                    finish(try shelf.api.decode(ExternalSource.self, data))
                }
            }.disabled(autoSync == source.autoSyncEnabled && syncInterval == source.autoSyncIntervalHours)
        } header: { Text("自动同步") }
    }

    private func saveBasics(_ source: ExternalSource) async throws {
        let data = try await shelf.api.data("external/sources/\(source.id)", method: "PATCH", body: [
            "name": clean(name), "download_root_path": clean(directory)
        ]).0
        finish(try shelf.api.decode(ExternalSource.self, data))
    }

    private func sync() async throws {
        struct SyncReply: Decodable { let source: ExternalSource }

        var body: [String: Any] = ["name": clean(name), "page_limit": pages, "download_root_path": clean(directory)]
        if let source { body["source_id"] = source.id }
        if provider == .wnacg {
            body["favorites_url"] = clean(address)
            if !clean(cookie).isEmpty { body["cookie"] = clean(cookie) }
        } else {
            body["api_base"] = clean(address)
            body["audio_format_filter"] = format
            body["audio_version_filter"] = version
            if updateMirrors { body["api_mirrors"] = clean(mirrors) }
            if updatePlaylist { body["playlist_url"] = clean(playlist) }
            if !password.isEmpty {
                if !clean(username).isEmpty { body["username"] = clean(username) }
                body["password"] = password
            }
        }
        let data = try await shelf.api.data(provider.endpoint + "/sync", method: "POST", body: body, timeout: 180).0
        finish(try shelf.api.decode(SyncReply.self, data).source)
    }

    private func run(_ operation: @MainActor @escaping () async throws -> Void) {
        problem = nil
        busy = true
        Task {
            defer { busy = false }
            do { try await operation() }
            catch { problem = error.localizedDescription }
        }
    }

    private func finish(_ updated: ExternalSource) {
        onSave(updated)
        dismiss()
    }

    private func clean(_ input: String) -> String {
        input.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
