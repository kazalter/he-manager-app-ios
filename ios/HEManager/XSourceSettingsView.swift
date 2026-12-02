import SwiftUI

struct XSourceSettingsView: View {
    let source: XImportSource?
    let onSave: (XImportSource) -> Void

    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var downloadRootPath: String
    @State private var cookie = ""
    @State private var showCookie = false
    @State private var autoSyncEnabled: Bool
    @State private var autoSyncIntervalHours: Int
    @State private var problem: String?
    @State private var notice: String?
    @State private var busy = false
    @State private var confirmClearCookie = false

    init(source: XImportSource?, onSave: @escaping (XImportSource) -> Void) {
        self.source = source
        self.onSave = onSave
        _name = State(initialValue: source?.name ?? "X")
        _downloadRootPath = State(initialValue: source?.downloadRootPath ?? "")
        _autoSyncEnabled = State(initialValue: source?.autoSyncEnabled ?? false)
        _autoSyncIntervalHours = State(initialValue: max(1, min(168, source?.autoSyncIntervalHours ?? 24)))
    }

    private var trimmedName: String { clean(name) }
    private var trimmedDirectory: String { clean(downloadRootPath) }
    private var trimmedCookie: String { clean(cookie) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $name)
                        .accessibilityIdentifier("x-settings-name")
                    TextField("服务器下载目录", text: $downloadRootPath, prompt: Text("/data/downloads"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("x-settings-directory")
                } header: {
                    Text("来源配置")
                } footer: {
                    Text("文件结构：{root}/x/<作者>/<tweet_id>/，每个 Post 目录写入 info.json。")
                }

                Section {
                    HStack(spacing: 8) {
                        if showCookie {
                            TextField(
                                source?.cookieSaved == true ? "替换 Cookie" : "auth_token=...; ct0=...; twid=...",
                                text: $cookie,
                                axis: .vertical
                            )
                            .lineLimit(2...5)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        } else {
                            SecureField(
                                source?.cookieSaved == true ? "替换 Cookie" : "auth_token=...; ct0=...; twid=...",
                                text: $cookie
                            )
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        }
                        Button {
                            showCookie.toggle()
                        } label: {
                            Image(systemName: showCookie ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(showCookie ? "隐藏 Cookie" : "显示 Cookie")
                    }
                    .accessibilityIdentifier("x-settings-cookie")

                    if source?.cookieSaved == true {
                        Button("清除已保存 Cookie", role: .destructive) {
                            confirmClearCookie = true
                        }
                    }
                } header: {
                    HStack {
                        Text("登录 Cookie（可选）")
                        Spacer()
                        if source?.cookieSaved == true {
                            Label("已保存", systemImage: "checkmark.seal.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    }
                } footer: {
                    if source?.cookieSaved == true {
                        Text("服务器已保存 Cookie，留空继续使用。支持原始 Cookie 字符串或浏览器插件导出的 JSON 数组。")
                    } else {
                        Text("提供网页端 Cookie（含 auth_token、ct0、twid）可启用直接同步收藏并访问成人内容，也支持粘贴浏览器插件导出的 JSON 数组。")
                    }
                }

                if let problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.red)
                    }
                }

                if let notice {
                    Section {
                        Label(notice, systemImage: "checkmark.circle")
                            .foregroundStyle(.green)
                    }
                }

                Section {
                    Button {
                        run { try await saveSource() }
                    } label: {
                        if busy {
                            ProgressView("正在保存")
                        } else {
                            Text("保存设置")
                        }
                    }
                    .disabled(trimmedName.isEmpty)
                    .accessibilityIdentifier("x-settings-save")
                }

                if let source {
                    autoSyncSection(source)
                }
            }
            .disabled(busy)
            .navigationTitle(source == nil ? "配置 X 来源" : "X 来源设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(busy)
                }
            }
            .confirmationDialog("清除服务器保存的 Cookie？", isPresented: $confirmClearCookie, titleVisibility: .visible) {
                Button("清除 Cookie", role: .destructive) {
                    run { try await clearCookie() }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("清除后将无法使用直接同步收藏或拉取受限内容，仍可使用 ZIP 归档导入。")
            }
        }
        .interactiveDismissDisabled(busy)
    }

    @ViewBuilder
    private func autoSyncSection(_ source: XImportSource) -> some View {
        let canEnable = source.canEnableAutoSync
        let dirty = autoSyncEnabled != source.autoSyncEnabled || autoSyncIntervalHours != source.autoSyncIntervalHours
        Section {
            Toggle("自动同步与导入", isOn: $autoSyncEnabled)
                .disabled(!canEnable && !autoSyncEnabled)
            if autoSyncEnabled {
                Stepper("每 \(autoSyncIntervalHours) 小时", value: $autoSyncIntervalHours, in: 1...168)
            }
            Button("保存自动同步") {
                run {
                    let updated = try await shelf.api.updateXAutoSync(
                        source.id,
                        enabled: autoSyncEnabled,
                        intervalHours: autoSyncIntervalHours
                    )
                    finish(updated)
                }
            }
            .disabled(!dirty || (autoSyncEnabled && !canEnable))

            if canEnable {
                Button("立即触发自动同步") {
                    run {
                        let message = try await shelf.api.triggerXAutoSync(source.id)
                        notice = message
                    }
                }
            }

            if let status = source.autoSyncLastStatus, !status.isEmpty {
                LabeledContent("上次状态", value: status)
            }
            if let last = source.autoSyncLastRunAt {
                LabeledContent("上次运行", value: xFormatTimestamp(last))
            }
            if source.autoSyncEnabled, let next = source.autoSyncNextRunAt {
                LabeledContent("下次计划", value: xFormatTimestamp(next))
            }
            if let message = source.autoSyncLastMessage, !message.isEmpty {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("自动同步")
        } footer: {
            if !canEnable {
                Text("请先保存 Cookie 并设置服务器下载目录后再启用自动同步。")
            }
        }
    }

    private func saveSource() async throws {
        let targetID: Int
        if let source {
            targetID = source.id
        } else {
            let existing = try await shelf.api.xSources()
            guard let first = existing.first else {
                throw ServerError("服务器未返回可用的 X 来源。")
            }
            targetID = first.id
        }

        let normalizedCookie: String? = trimmedCookie.isEmpty ? nil : xNormalizeCookieInput(trimmedCookie)
        let updated = try await shelf.api.updateXSource(
            targetID,
            name: trimmedName,
            downloadRootPath: trimmedDirectory,
            cookie: normalizedCookie
        )
        finish(updated)
    }

    private func clearCookie() async throws {
        guard let source else { return }
        let updated = try await shelf.api.updateXSource(source.id, cookie: "")
        finish(updated)
    }

    private func run(_ operation: @MainActor @escaping () async throws -> Void) {
        problem = nil
        notice = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                try await operation()
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func finish(_ updated: XImportSource) {
        onSave(updated)
        dismiss()
    }

    private func clean(_ input: String) -> String {
        input.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
