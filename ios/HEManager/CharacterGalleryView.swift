import SwiftUI
import UniformTypeIdentifiers
import WebKit

// MARK: - BD2

private enum BD2Kind: String, CaseIterable, Decodable {
    case char, cutscene, illust

    var label: String {
        switch self {
        case .char: "角色立绘"
        case .cutscene: "技能动画"
        case .illust: "插画"
        }
    }
}

private struct BD2Asset: Decodable, Identifiable {
    let id: String
    let assetId: String
    let kind: BD2Kind
    let title: String
    let skeletonUrl: String
    let atlasUrl: String

    // The server combines character and costume metadata into the display title.
    private var titleParts: [String] { title.components(separatedBy: " - ") }

    var character: String {
        let index = titleParts.first == "Cutscene" || titleParts.first == "Illust" ? 1 : 0
        return titleParts.dropFirst(index).first ?? title
    }

    var costume: String? {
        let parts = titleParts
        guard kind != .illust else { return nil }
        let index = parts.first == "Cutscene" ? 2 : 1
        let name = parts.dropFirst(index).joined(separator: " - ")
        return name.isEmpty || name == assetId ? nil : name
    }
}

private struct BD2AssetList: Decodable {
    let root: String
    let assets: [BD2Asset]
}

struct BD2GalleryView: View {
    @EnvironmentObject private var shelf: Shelf
    @State private var assets: [BD2Asset]?
    @State private var root = ""
    @State private var query = ""
    @State private var kind: BD2Kind?
    @State private var problem: String?
    @State private var revision = 0
    @State private var showingDownloads = false

    private var filtered: [BD2Asset] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (assets ?? []).filter { asset in
            (kind == nil || kind == asset.kind) &&
            (term.isEmpty || asset.title.localizedStandardContains(term) || asset.id.localizedStandardContains(term))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            CharacterGallerySearch(query: $query, prompt: "搜索角色、服装或资源 ID", identifier: "bd2-search")
            Picker("资源类型", selection: $kind) {
                Text("全部").tag(nil as BD2Kind?)
                ForEach(BD2Kind.allCases, id: \.self) { kind in
                    Text(kind.label).tag(Optional(kind))
                }
            }
            .pickerStyle(.segmented)
            .padding([.horizontal, .bottom])

            List {
                if let problem {
                    RetryView(message: problem) { revision += 1 }
                } else if let assets {
                    if assets.isEmpty {
                        ContentUnavailableView("尚未配置角色鉴赏资源", systemImage: "figure.dance")
                    } else if filtered.isEmpty {
                        ContentUnavailableView("没有匹配的角色资源", systemImage: "magnifyingglass")
                    } else {
                        ForEach(filtered) { asset in
                            NavigationLink {
                                BD2SpinePlayerView(asset: asset)
                            } label: {
                                CharacterGalleryRow(title: asset.character, subtitle: asset.costume,
                                                    id: asset.assetId, badge: asset.kind.label)
                            }
                            .accessibilityIdentifier("bd2-asset-\(asset.id)")
                        }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .listStyle(.plain)
            .refreshable { await load() }
        }
        .accessibilityIdentifier("bd2-gallery-view")
        .navigationTitle("角色鉴赏")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if shelf.api.identity?.account.isAdmin == true {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingDownloads = true } label: {
                        Label("资源下载", systemImage: "arrow.down.circle")
                    }
                }
            }
        }
        .sheet(isPresented: $showingDownloads, onDismiss: { revision += 1 }) {
            BD2DownloadSheet(root: root)
        }
        .task(id: revision) { await load() }
    }

    private func load() async {
        do {
            let response = try await shelf.api.get(BD2AssetList.self, "bd2/spine")
            guard !Task.isCancelled else { return }
            root = response.root
            assets = response.assets
            problem = nil
        } catch {
            guard !Task.isCancelled else { return }
            if (error as? ServerError)?.status == 404 {
                root = ""
                assets = []
                problem = nil
            } else {
                problem = error.localizedDescription
            }
        }
    }
}

private struct BD2DownloadStatus: Decodable {
    var status: String?
    var step: String?
    var target: String?
    var pct: Int?
    var mb: Double?
    var speedMbS: Double?
    var femaleDirs: Int?
    var error: String?
    var registerError: String?
    var cancelRequested: Bool?

    var active: Bool { ["checking", "cloning", "pulling"].contains(status ?? "") }
    var label: String {
        if active && cancelRequested == true { return "正在取消" }
        switch status {
        case "checking": return "正在检查"
        case "cloning": return "正在下载"
        case "pulling": return "正在更新"
        case "done": return "已完成"
        case "error": return "下载失败"
        case "cancelled": return "已取消"
        default: return "暂无下载任务"
        }
    }

    var stepLabel: String? {
        switch step {
        case "checking": return "检测已有仓库…"
        case "cloning": return "首次拉取（sparse-checkout）…"
        case "fetching": return "拉取远端增量…"
        case "merging": return "重置到远端分支…"
        case "sparse_checkout": return "配置 sparse-checkout…"
        case "checking_out": return "检出工作区…"
        case "checking_out_all": return "全量检出工作区…"
        case let other? where !other.isEmpty: return other
        default: return nil
        }
    }

    var transferSummary: String? {
        guard active else { return nil }
        var parts: [String] = []
        if let mb, mb > 0 { parts.append(String(format: "%.1f MB", mb)) }
        if let speedMbS, speedMbS > 0 { parts.append(String(format: "%.1f MB/s", speedMbS)) }
        if let femaleDirs, femaleDirs > 0 { parts.append("\(femaleDirs) 个目录") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private struct BD2DownloadSheet: View {
    let root: String
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @State private var target = ""
    @State private var status: BD2DownloadStatus?
    @State private var statusError: String?
    @State private var actionError: String?
    @State private var submitting = false
    @State private var revision = 0

    private var targetPath: String { target.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section("下载状态") {
                    if let status {
                        LabeledContent("状态", value: status.label)
                        if status.active, let pct = status.pct {
                            ProgressView(value: Double(min(100, max(0, pct))), total: 100) {
                                Text(status.stepLabel ?? "当前阶段")
                            } currentValueLabel: {
                                Text("\(pct)%")
                            }
                        }
                        if let summary = status.transferSummary {
                            Text(summary).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                        }
                        if let path = status.target { Text(path).font(.footnote).textSelection(.enabled) }
                        if let error = status.error ?? status.registerError {
                            Text(error).font(.footnote).foregroundStyle(.red)
                        }
                    } else if statusError == nil {
                        ProgressView()
                    }
                    if let statusError {
                        RetryView(message: statusError) { revision += 1 }.buttonStyle(.borderless)
                    }
                }
                Section("服务器目标目录") {
                    TextField("输入服务器上的完整路径", text: $target)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(submitting || status?.active == true)
                    if status?.active == true {
                        Button("取消下载", role: .destructive) { Task { await submit(cancel: true) } }
                            .disabled(submitting || status?.cancelRequested == true)
                    } else {
                        Button("开始下载") { Task { await submit(cancel: false) } }
                            .disabled(submitting || targetPath.isEmpty)
                    }
                    if let actionError { Text(actionError).font(.footnote).foregroundStyle(.red) }
                }
            }
            .navigationTitle("角色资源下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.disabled(submitting)
                }
            }
        }
        .interactiveDismissDisabled(submitting)
        .onAppear { if target.isEmpty { target = root } }
        .task(id: revision) { await watchStatus() }
    }

    private func watchStatus() async {
        do {
            repeat {
                let latest = try await shelf.api.get(BD2DownloadStatus.self, "bd2/spine/download/status")
                try Task.checkCancellation()
                status = latest
                statusError = nil
                if !latest.active { return }
                try await Task.sleep(for: .seconds(2))
            } while !Task.isCancelled
        } catch {
            if !Task.isCancelled { statusError = error.localizedDescription }
        }
    }

    private func submit(cancel: Bool) async {
        guard !submitting else { return }
        submitting = true
        defer { submitting = false }
        actionError = nil
        do {
            if cancel {
                _ = try await shelf.api.data("bd2/spine/download/cancel", method: "POST")
                status?.cancelRequested = true
            } else {
                _ = try await shelf.api.data("bd2/spine/download", method: "POST", body: ["target_dir": targetPath])
            }
        } catch {
            actionError = error.localizedDescription
        }
        revision += 1
    }
}

private struct BD2SpinePlayerView: View {
    let asset: BD2Asset

    var body: some View {
        CharacterPlayerView(
            title: asset.costume.map { "\(asset.character) · \($0)" } ?? asset.character,
            badge: asset.kind.label,
            fullscreenIdentifier: "bd2-viewer-fullscreen",
            source: .spine(skeleton: asset.skeletonUrl, atlas: asset.atlasUrl)
        )
    }
}

// MARK: - Live2D

private struct Live2DModel: Decodable, Identifiable {
    let id: String
    let name: String
    let url: String
    let shopId: Int?

    var variant: String? { id.lowercased().hasSuffix("_hx") ? "_hx" : nil }
}

struct Live2DGalleryView: View {
    @EnvironmentObject private var shelf: Shelf
    @State private var models: [Live2DModel]?
    @State private var uninstalled = false
    @State private var problem: String?
    @State private var query = ""
    @State private var revision = 0
    @State private var pickingArchive = false
    @State private var archive: Live2DArchive?
    @State private var selectionError: String?

    private var filtered: [Live2DModel] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return (models ?? []).filter {
            term.isEmpty || $0.name.localizedStandardContains(term) || $0.id.localizedStandardContains(term)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            CharacterGallerySearch(query: $query, prompt: "搜索舰船、皮肤或 ID", identifier: "live2d-search")
            List {
                if uninstalled {
                    ContentUnavailableView("未安装碧蓝航线 Live2D 模型", systemImage: "water.waves")
                } else if let problem {
                    RetryView(message: problem) { revision += 1 }
                } else if let models {
                    if models.isEmpty {
                        ContentUnavailableView("暂无 Live2D 皮肤", systemImage: "water.waves")
                    } else if filtered.isEmpty {
                        ContentUnavailableView("没有匹配的皮肤", systemImage: "magnifyingglass")
                    } else {
                        ForEach(filtered) { model in
                            NavigationLink {
                                Live2DPlayerView(model: model)
                            } label: {
                                CharacterGalleryRow(title: model.name, subtitle: nil, id: model.id, badge: model.variant)
                            }
                            .accessibilityIdentifier("live2d-model-\(model.id)")
                        }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .listStyle(.plain)
            .refreshable { await load() }
        }
        .accessibilityIdentifier("live2d-gallery-view")
        .navigationTitle("碧蓝航线")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if shelf.api.identity?.account.isAdmin == true {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { pickingArchive = true } label: {
                        Label("导入皮肤 ZIP", systemImage: "square.and.arrow.down")
                    }
                }
            }
        }
        .fileImporter(isPresented: $pickingArchive, allowedContentTypes: [.zip]) { result in
            switch result {
            case .success(let url): archive = Live2DArchive(url: url)
            case .failure(let error): selectionError = error.localizedDescription
            }
        }
        .sheet(item: $archive) { archive in
            Live2DImportSheet(archive: archive) { revision += 1 }
        }
        .alert("无法打开 ZIP", isPresented: Binding(
            get: { selectionError != nil },
            set: { if !$0 { selectionError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(selectionError ?? "")
        }
        .task(id: revision) { await load() }
    }

    private func load() async {
        do {
            // The manifest already sorts by descending shop_id, then name and ID.
            let response = try await shelf.api.get([Live2DModel].self, "l2d/models/manifest.json")
            guard !Task.isCancelled else { return }
            models = response
            problem = nil
            uninstalled = false
        } catch {
            guard !Task.isCancelled else { return }
            uninstalled = (error as? ServerError)?.status == 503
            problem = uninstalled ? nil : error.localizedDescription
        }
    }
}

private struct Live2DPlayerView: View {
    let model: Live2DModel
    @State private var webComparison = ProcessInfo.processInfo.arguments.contains("--live2d-web")

    var body: some View {
        if HELive2DRenderer.isAvailable && !webComparison {
            Live2DNativePlayer(title: model.name, badge: model.variant, modelURL: model.url) {
                webComparison = true
            }
        } else {
            CharacterPlayerView(title: model.name, badge: model.variant,
                                fullscreenIdentifier: "live2d-viewer-fullscreen", source: .live2D(id: model.id),
                                openNativeVersion: HELive2DRenderer.isAvailable ? { webComparison = false } : nil)
        }
    }
}

private struct Live2DArchive: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct Live2DImportSheet: View {
    let archive: Live2DArchive
    let imported: () -> Void
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @State private var skinID = ""
    @State private var uploading = false
    @State private var problem: String?

    private var trimmedID: String { skinID.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("ZIP", value: archive.url.lastPathComponent)
                    TextField("皮肤 ID", text: $skinID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(uploading)
                } footer: {
                    Text("皮肤 ID 使用小写字母、数字和下划线，且须与 ZIP 内的模型文件名一致。")
                }
                if uploading { ProgressView("正在导入…") }
                if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
            }
            .navigationTitle("导入 Live2D 皮肤")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(uploading)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") { Task { await upload() } }
                        .disabled(uploading || !Self.valid(trimmedID))
                }
            }
        }
        .interactiveDismissDisabled(uploading)
        .onAppear {
            let guess = archive.url.deletingPathExtension().lastPathComponent
            if skinID.isEmpty && Self.valid(guess) { skinID = guess }
        }
    }

    private static func valid(_ id: String) -> Bool {
        id.wholeMatch(of: /[a-z0-9]+(?:_[a-z0-9]+)*/) != nil
    }

    private func upload() async {
        guard !uploading, Self.valid(trimmedID), let identity = shelf.api.identity else { return }
        uploading = true
        defer { uploading = false }
        problem = nil
        do {
            try await Live2DImportTransport.upload(archive.url, skinID: trimmedID, api: shelf.api)
            imported()
            dismiss()
        } catch {
            if (error as? ServerError)?.status == 401 {
                NotificationCenter.default.post(name: API.expired, object: identity.id)
            }
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }
}

private final class Live2DImportTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func upload(_ archive: URL, skinID: String, api: API) async throws {
        guard let identity = api.identity, identity.account.isAdmin else { throw ServerError("当前账号没有权限。") }
        let boundary = UUID().uuidString
        let body = FileManager.default.temporaryDirectory.appending(path: "l2d-import-\(boundary)")
        defer { try? FileManager.default.removeItem(at: body) }
        try writeMultipart(archive: archive, to: body, boundary: boundary)

        var request = URLRequest(url: api.url("l2d/models/import/\(skinID)"), timeoutInterval: 600)
        request.httpMethod = "POST"
        request.setValue("Bearer " + identity.token, forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        let transport = URLSession(configuration: configuration, delegate: Live2DImportTransport(), delegateQueue: nil)
        defer { transport.finishTasksAndInvalidate() }
        let (data, response) = try await transport.upload(for: request, fromFile: body)
        guard let http = response as? HTTPURLResponse else { throw ServerError("服务器响应无效。") }
        guard http.statusCode == 201 else {
            let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let detail = payload?["detail"] as? String
            throw ServerError(detail ?? "导入失败（HTTP \(http.statusCode)）。", status: http.statusCode)
        }
    }

    private static func writeMultipart(archive: URL, to body: URL, boundary: String) throws {
        let scoped = archive.startAccessingSecurityScopedResource()
        defer { if scoped { archive.stopAccessingSecurityScopedResource() } }
        let source = try FileHandle(forReadingFrom: archive)
        defer { try? source.close() }
        let header = "--\(boundary)\r\nContent-Disposition: form-data; name=\"archive\"; filename=\"model.zip\"\r\nContent-Type: application/zip\r\n\r\n"
        try Data(header.utf8).write(to: body)
        let destination = try FileHandle(forWritingTo: body)
        defer { try? destination.close() }
        try destination.seekToEnd()
        while let chunk = try source.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            try destination.write(contentsOf: chunk)
        }
        try destination.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
    }
}

// MARK: - Native gallery and player chrome

private struct CharacterGallerySearch: View {
    @Binding var query: String
    let prompt: String
    let identifier: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(prompt, text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier(identifier)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

private struct CharacterGalleryRow: View {
    let title: String
    let subtitle: String?
    let id: String
    let badge: String?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                if let subtitle { Text(subtitle).font(.subheadline) }
                if title != id { Text(id).font(.caption.monospaced()).foregroundStyle(.secondary) }
            }
            Spacer()
            if let badge { CharacterGalleryBadge(text: badge) }
        }
        .padding(.vertical, 4)
    }
}

private struct CharacterGalleryBadge: View {
    let text: String

    var body: some View {
        Text(text).font(.caption.weight(.medium))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .foregroundStyle(Color.heAccent)
            .background(Color.heAccent.opacity(0.12), in: Capsule())
    }
}

private struct CharacterPlayerView: View {
    let title: String
    let badge: String?
    let fullscreenIdentifier: String
    let source: CharacterRenderer
    var openNativeVersion: (() -> Void)?
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @StateObject private var playback = CharacterPlayback()
    @State private var fullscreen = false
    @State private var showTiming = ProcessInfo.processInfo.arguments.contains("--measure-live2d")
    @State private var visible = false
    @State private var revision = 0
    @State private var loops = true
    @State private var hideEffectLayers = false
    @State private var selectedAnimation: String?
    @State private var selectedSkin: String?

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            if visible, let session = shelf.api.identity, let url = source.destination(session) {
                CharacterBrowser(url: url, session: session, store: shelf.webStore, source: source, playback: playback)
                    .id(revision)
                    .ignoresSafeArea(.container, edges: fullscreen ? .all : [])
            }
            switch playback.phase {
            case .loading:
                ProgressView("正在载入…").padding(12).background(.regularMaterial, in: Capsule())
                    .allowsHitTesting(false)
            case .ready:
                EmptyView()
            case .failed(let message):
                RetryView(message: message, action: reload)
                    .frame(maxHeight: .infinity).background(Color(.systemBackground))
            case .signIn:
                VStack(spacing: 12) {
                    ContentUnavailableView("请先登录网页端", systemImage: "person.badge.key",
                                           description: Text("当前 API 与网页地址使用不同的端口。"))
                    NavigationLink("打开网页端登录") { WebTool(title: "网页端登录", route: "/") }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemBackground))
            }
        }
        .overlay(alignment: .bottom) {
            if showTiming, let timing = playback.webTiming {
                Text(timing).font(.caption.monospacedDigit())
                    .padding(8)
                    .background(.regularMaterial, in: Capsule())
                    .padding()
                    .accessibilityIdentifier("live2d-timing")
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            if fullscreen {
                HStack(spacing: 0) {
                    Button { dismiss() } label: {
                        Label("返回", systemImage: "chevron.backward")
                            .frame(width: 44, height: 44)
                    }
                    .background(.regularMaterial, in: Circle())
                    Spacer()
                    HStack(spacing: 0) {
                        spineControls
                        webComparisonMenu
                        reloadButton
                        fullscreenButton
                    }
                    .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .labelStyle(.iconOnly)
                .padding(.horizontal, 12)
                .padding(.top, 6)
            }
        }
        .background {
            if !source.isSpine { Live2DNavigationGestures().allowsHitTesting(false) }
        }
        .navigationBarBackButtonHidden(!source.isSpine)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(fullscreen ? .hidden : .visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .statusBarHidden(fullscreen)
        .toolbar {
            if !source.isSpine && !fullscreen {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Label("返回", systemImage: "chevron.backward") }
                }
            }
            if let badge {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 2) {
                        Text(title).font(.headline).lineLimit(1)
                        Text(badge).font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                spineControls
                webComparisonMenu
                reloadButton
                fullscreenButton
            }
        }
        .onAppear {
            visible = true
            playback.phase = shelf.api.identity == nil ? .failed("请重新登录 HE Manager。") : .loading
        }
        .onDisappear {
            visible = false
        }
        .task(id: showTiming) {
            guard !source.isSpine else { return }
            guard showTiming else {
                playback.stopWebTiming()
                return
            }
            while !Task.isCancelled {
                await playback.sampleWebTiming()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        .task(id: revision) {
            try? await Task.sleep(for: .seconds(45))
            if !Task.isCancelled, case .loading = playback.phase {
                playback.phase = .failed("模型载入超时，请重新载入。")
            }
        }
    }

    @ViewBuilder private var webComparisonMenu: some View {
        if let openNativeVersion {
            Menu {
                Toggle("显示绘制耗时", isOn: $showTiming)
                Button("返回原生版", systemImage: "iphone", action: openNativeVersion)
            } label: {
                Label("网页版选项", systemImage: "ellipsis.circle")
                    .frame(minWidth: fullscreen ? 44 : nil, minHeight: fullscreen ? 44 : nil)
            }
            .accessibilityIdentifier("live2d-web-options")
        }
    }

    private var reloadButton: some View {
        Button(action: reload) {
            Label("重新载入", systemImage: "arrow.clockwise")
                .frame(minWidth: fullscreen ? 44 : nil, minHeight: fullscreen ? 44 : nil)
        }
    }

    private var fullscreenButton: some View {
        Button { fullscreen.toggle() } label: {
            Label(fullscreen ? "退出全屏" : "进入全屏",
                  systemImage: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .frame(minWidth: fullscreen ? 44 : nil, minHeight: fullscreen ? 44 : nil)
        }
        .accessibilityIdentifier(fullscreenIdentifier)
    }

    @ViewBuilder private var spineControls: some View {
        if case .ready(let animations, let skins) = playback.phase,
           source.isSpine || !animations.isEmpty || !skins.isEmpty {
            Menu {
                if !animations.isEmpty {
                    Picker("动画", selection: $selectedAnimation) {
                        ForEach(animations, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    Toggle("循环播放", isOn: $loops)
                }
                if !skins.isEmpty {
                    Picker("皮肤", selection: $selectedSkin) {
                        ForEach(skins, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                }
                if source.isSpine {
                    Toggle("隐藏特效层", isOn: $hideEffectLayers)
                }
            } label: {
                Label("动画与皮肤", systemImage: "slider.horizontal.3")
                    .frame(minWidth: fullscreen ? 44 : nil, minHeight: fullscreen ? 44 : nil)
            }
            .onChange(of: selectedAnimation) { _, name in
                if let name { playback.play(name, loop: loops) }
            }
            .onChange(of: loops) { _, loop in
                if let selectedAnimation { playback.play(selectedAnimation, loop: loop) }
            }
            .onChange(of: selectedSkin) { _, name in
                if let name { playback.setSkin(name) }
            }
            .onChange(of: hideEffectLayers) { _, hide in
                playback.setHideEffectLayers(hide)
            }
        }
    }

    private func reload() {
        selectedAnimation = nil
        selectedSkin = nil
        hideEffectLayers = false
        playback.phase = .loading
        playback.webTiming = nil
        revision += 1
    }
}

private enum CharacterRenderer {
    case spine(skeleton: String, atlas: String)
    case live2D(id: String)

    func destination(_ session: LoginSession) -> URL? {
        switch self {
        case .spine(let skeleton, let atlas):
            var route = URLComponents()
            route.path = "/bd2-spine/embed"
            route.queryItems = [URLQueryItem(name: "skeletonUrl", value: skeleton),
                                URLQueryItem(name: "atlasUrl", value: atlas)]
            var base = URLComponents(url: session.webBase, resolvingAgainstBaseURL: false)
            base?.fragment = route.string
            return base?.url
        case .live2D:
            // Live2dView.vue embeds this top-level renderer path.
            return URL(string: "/l2d/", relativeTo: session.webBase)?.absoluteURL
        }
    }

    var modelID: String {
        if case .live2D(let id) = self { return id }
        return ""
    }

    var isSpine: Bool {
        if case .spine = self { return true }
        return false
    }
}

private final class CharacterPlayback: ObservableObject {
    enum Phase {
        case loading
        case ready(animations: [String], skins: [String])
        case failed(String)
        case signIn
    }

    @Published var phase = Phase.loading
    @Published var webTiming: String?
    weak var browser: WKWebView?

    @MainActor func sampleWebTiming() async {
        guard let browser,
              let value = try? await browser.evaluateJavaScript("window.heMeasureLive2D?.(true) ?? ''") as? String,
              !Task.isCancelled, self.browser === browser, !value.isEmpty else { return }
        webTiming = value
    }

    @MainActor func stopWebTiming() {
        webTiming = nil
        browser?.evaluateJavaScript("window.heMeasureLive2D?.(false)")
    }

    @MainActor func play(_ name: String, loop: Bool) {
        browser?.callAsyncJavaScript("window.playAnimation?.(name, loop)", arguments: ["name": name, "loop": loop],
                                     in: nil, in: .page, completionHandler: nil)
    }

    @MainActor func setSkin(_ name: String) {
        browser?.callAsyncJavaScript("window.setSkin?.(name)", arguments: ["name": name],
                                     in: nil, in: .page, completionHandler: nil)
    }

    @MainActor func setHideEffectLayers(_ hide: Bool) {
        browser?.callAsyncJavaScript("window.setHideEffectLayers?.(hide)", arguments: ["hide": hide],
                                     in: nil, in: .page, completionHandler: nil)
    }
}

// MARK: - WebGL renderer host

private struct CharacterBrowser: UIViewRepresentable {
    let url: URL
    let session: LoginSession
    let store: WKWebsiteDataStore
    let source: CharacterRenderer
    let playback: CharacterPlayback

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.allowsInlineMediaPlayback = true
        config.userContentController.add(context.coordinator, name: "characterGallery")
        // Match WebTool's account boundary for legacy deployments with separate API and Web ports.
        if let origin = Self.origin(url),
           let data = try? JSONSerialization.data(withJSONObject: [
               origin, Self.path(url), session.webBase == session.base ? session.token : "", source.modelID,
               !ProcessInfo.processInfo.arguments.contains("--original-live2d-quality")
           ]),
           let args = String(data: data, encoding: .utf8) {
            config.userContentController.addUserScript(WKUserScript(
                source: Self.bootstrap + "(\(args))", injectionTime: .atDocumentStart, forMainFrameOnly: true
            ))
        }
        let browser = WKWebView(frame: .zero, configuration: config)
        browser.navigationDelegate = context.coordinator
        browser.isOpaque = false
        browser.scrollView.bounces = false
        browser.scrollView.contentInsetAdjustmentBehavior = .never
        playback.browser = browser
        browser.load(URLRequest(url: url))
        return browser
    }

    func updateUIView(_ browser: WKWebView, context: Context) {}

    static func dismantleUIView(_ browser: WKWebView, coordinator: Coordinator) {
        if coordinator.host.playback.browser === browser { coordinator.host.playback.browser = nil }
        browser.navigationDelegate = nil
        browser.stopLoading()
        browser.configuration.userContentController.removeScriptMessageHandler(forName: "characterGallery")
        browser.configuration.userContentController.removeAllUserScripts()
        browser.evaluateJavaScript("window.heMeasureLive2D?.(false); window.heReleaseCharacterRenderer?.()") { _, _ in
            browser.loadHTMLString("", baseURL: nil)
        }
    }

    private static func origin(_ url: URL) -> String? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return nil }
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        if (parts.scheme == "https" && parts.port == 443) || (parts.scheme == "http" && parts.port == 80) { parts.port = nil }
        return parts.string
    }

    private static func path(_ url: URL) -> String {
        URLComponents(url: url, resolvingAgainstBaseURL: true)?.percentEncodedPath
            .trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let host: CharacterBrowser

        init(_ host: CharacterBrowser) { self.host = host }

        private func isRenderer(_ url: URL) -> Bool {
            CharacterBrowser.origin(url) == CharacterBrowser.origin(host.url) &&
            CharacterBrowser.path(url) == CharacterBrowser.path(host.url)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.targetFrame?.isMainFrame == true, let url = action.request.url, isRenderer(url) {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if response.isForMainFrame, let http = response.response as? HTTPURLResponse,
               !(200..<300).contains(http.statusCode) || http.mimeType == "application/json" {
                setPhase(.failed("无法打开渲染器（HTTP \(http.statusCode)）。"), in: webView)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            failed(error, in: webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            failed(error, in: webView)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            setPhase(.failed("渲染器已关闭，可以重新载入。"), in: webView)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let url = message.frameInfo.request.url, isRenderer(url),
                  let browser = message.webView, let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }
            switch type {
            case "ready":
                setPhase(.ready(animations: body["animations"] as? [String] ?? [], skins: body["skins"] as? [String] ?? []), in: browser)
            case "error":
                setPhase(.failed(body["message"] as? String ?? "模型载入失败。"), in: browser)
            case "signIn":
                setPhase(.signIn, in: browser)
            default:
                break
            }
        }

        private func failed(_ error: Error, in browser: WKWebView) {
            if (error as NSError).code != NSURLErrorCancelled {
                setPhase(.failed(error.localizedDescription), in: browser)
            }
        }

        private func setPhase(_ phase: CharacterPlayback.Phase, in browser: WKWebView) {
            guard host.playback.browser === browser else { return }
            host.playback.phase = phase
        }
    }

    private static let bootstrap = #"""
    (([origin, path, token, modelID, preferSmoothness]) => {
        const normalizePath = (value) => value.replace(/^\/+|\/+$/g, '');
        if (location.origin !== origin || normalizePath(location.pathname) !== path) return;
        const send = (message) => window.webkit.messageHandlers.characterGallery.postMessage(message);
        const fail = (message) => send({ type: 'error', message });
        if (token) localStorage.setItem('he_manager_token', token);
        if (!localStorage.getItem('he_manager_token')) {
            send({ type: 'signIn' });
            return;
        }

        // Keep gesture coordinates in CSS points. Limit drawing-buffer pixels
        // before the hosted Pixi player reads DPR and creates its WebGL canvas.
        const optimized = Boolean(modelID && preferSmoothness);
        if (optimized) {
            const density = Math.min(window.devicePixelRatio || 1, 2);
            Object.defineProperty(window, 'devicePixelRatio', { configurable: true, get: () => density });
        }
        const contexts = new Set();
        const getContext = HTMLCanvasElement.prototype.getContext;
        HTMLCanvasElement.prototype.getContext = function (type, ...args) {
            const webGL = ['webgl', 'webgl2', 'experimental-webgl'].includes(type);
            if (optimized && webGL) args[0] = { ...args[0], antialias: false };
            const context = getContext.call(this, type, ...args);
            if (context && webGL) contexts.add(context);
            return context;
        };
        window.heReleaseCharacterRenderer = () => {
            for (const context of contexts) {
                if (!context.isContextLost()) context.getExtension('WEBGL_lose_context')?.loseContext();
            }
            contexts.clear();
        };

        if (!modelID) {
            // The Spine embed already exposes this host callback and window.playAnimation / window.setSkin.
            window.Android = {
                onPlayerSuccess: (animations, skins) => send({
                    type: 'ready', animations: JSON.parse(animations), skins: JSON.parse(skins)
                }),
                onPlayerError: fail
            };
            window.addEventListener('load', () => {
                // The SPA clears expired Web credentials while checking the current account.
                const checkLogin = () => {
                    if (!localStorage.getItem('he_manager_token')) {
                        send(token ? { type: 'error', message: '网页会话已失效，请重新载入。' } : { type: 'signIn' });
                    }
                };
                setTimeout(checkLogin, 6000);
            }, { once: true });
            return;
        }

        let stopMeasurement;
        let measuredTiming = '';
        window.heMeasureLive2D = (enabled) => {
            if (!enabled) {
                stopMeasurement?.();
                stopMeasurement = undefined;
                measuredTiming = '';
                return measuredTiming;
            }
            if (stopMeasurement) return measuredTiming;
            const canvasHost = document.querySelector('.canvas-host');
            const renderer = canvasHost?.__pixiApp?.renderer;
            const ticker = canvasHost?.__pixiApp?.ticker;
            const canvas = canvasHost?.querySelector('canvas');
            if (!ticker || !canvas) return '';
            let times = [];
            let touch = null;
            let latency = null;
            const trackInput = (event) => { touch = event.timeStamp; };
            const trackDraw = () => {
                const now = performance.now();
                if (touch !== null) {
                    latency = Math.max(0, now - touch);
                    touch = null;
                }
                times.push(now);
                if (now - times[0] < 1000 || times.length < 2) return;
                const fps = 1000 * (times.length - 1) / (now - times[0]);
                const gaps = times.slice(1).map((t, i) => t - times[i]).sort((a, b) => a - b);
                const p95 = gaps[Math.floor((gaps.length - 1) * 0.95)];
                const input = latency === null ? '' : ` · 触控到绘制 ${latency.toFixed(0)} ms`;
                const aa = renderer?.gl?.getContextAttributes()?.antialias ? 'MSAA' : 'no MSAA';
                measuredTiming = `${fps.toFixed(0)} FPS · P95 ${p95.toFixed(1)} ms · ${renderer.resolution}x · ${aa}${input}`;
                times = [now];
            };
            const events = ['pointerdown', 'pointermove', 'pointerup'];
            for (const event of events) canvas.addEventListener(event, trackInput);
            ticker.add(trackDraw, undefined, -100);
            stopMeasurement = () => {
                for (const event of events) canvas.removeEventListener(event, trackInput);
                ticker.remove(trackDraw);
            };
            return measuredTiming;
        };

        // The HTTP renderer starts with the first manifest model. Its model query is desktop-only.
        const fetch = window.fetch.bind(window);
        window.fetch = async (input, options) => {
            const target = new URL(input instanceof Request ? input.url : input, location.href);
            const manifest = target.origin === origin && target.pathname === '/l2d/models/manifest.json';
            const session = target.origin === origin && target.pathname === '/l2d/models/session';
            try {
                const response = await fetch(input, options);
                if ((session || manifest) && response.status === 401 && !token) {
                    send({ type: 'signIn' });
                } else if ((session || manifest) && !response.ok) {
                    fail(response.status === 503 ? '未安装碧蓝航线 Live2D 模型。' : `无法载入模型（HTTP ${response.status}）。`);
                }
                if (!manifest || !response.ok) return response;
                const selected = (await response.json()).find((model) => model.id === modelID);
                if (!selected) fail('此 Live2D 模型已从服务器移除。');
                return new Response(JSON.stringify(selected ? [selected] : []), {
                    headers: { 'Content-Type': 'application/json' }
                });
            } catch (error) {
                if (session || manifest) fail(error.message || '无法连接模型服务。');
                throw error;
            }
        };

        document.addEventListener('DOMContentLoaded', () => {
            const style = document.createElement('style');
            style.textContent = '.side-tabs { display: none !important; }';
            document.head.append(style);
            const inspect = () => {
                const status = document.querySelector('.stage .status')?.textContent?.trim() || '';
                if (/^(加载失败|舞台初始化失败)/.test(status)) {
                    fail(status);
                } else if (document.querySelector('.canvas-host canvas') && !status) {
                    send({ type: 'ready' });
                } else {
                    return;
                }
                observer.disconnect();
            };
            const observer = new MutationObserver(inspect);
            observer.observe(document.body, { childList: true, subtree: true, characterData: true });
            inspect();
        }, { once: true });
    })
    """#
}

// The navigation controller's content-wide swipe must not steal a character drag on iOS 26.
struct Live2DNavigationGestures: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.restore() }

    final class Controller: UIViewController {
        private var recognizers: [(UIGestureRecognizer, Bool)] = []

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            guard recognizers.isEmpty, let navigationController else { return }
            var candidates = [navigationController.interactivePopGestureRecognizer]
            if #available(iOS 26, *) { candidates.append(navigationController.interactiveContentPopGestureRecognizer) }
            recognizers = candidates.compactMap { $0 }.map { ($0, $0.isEnabled) }
            for (gesture, _) in recognizers { gesture.isEnabled = false }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            restore()
        }

        func restore() {
            for (gesture, enabled) in recognizers { gesture.isEnabled = enabled }
            recognizers.removeAll()
        }
    }
}
