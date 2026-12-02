import SwiftUI

struct UsersManagementView: View {
    @EnvironmentObject private var shelf: Shelf
    @State private var users: [ManagedUser]?
    @State private var editor: UserEditorDestination?
    @State private var deleteTarget: ManagedUser?
    @State private var queuedDelete: ManagedUser?
    @State private var loading = false
    @State private var deleting = false
    @State private var forbidden = false
    @State private var problem: String?

    var body: some View {
        Group {
            if forbidden {
                ContentUnavailableView("没有管理权限", systemImage: "person.badge.shield.exclamationmark",
                                       description: Text("请使用管理员账号管理用户。"))
            } else {
                List {
                    if let problem {
                        RetryView(message: problem) { Task { await load() } }
                    }
                    if let users {
                        Section("账号 · \(users.count)") {
                            if users.isEmpty {
                                Text("还没有用户").foregroundStyle(.secondary)
                            }
                            ForEach(users) { user in
                                Button {
                                    editor = UserEditorDestination(user: user)
                                } label: {
                                    userRow(user)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("user-row-\(user.username)")
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    if !isCurrent(user) {
                                        Button("删除", systemImage: "trash", role: .destructive) {
                                            deleteTarget = user
                                        }
                                        .disabled(deleting)
                                    }
                                }
                            }
                        }
                    } else if problem == nil {
                        ProgressView("正在读取用户")
                    }
                }
                .refreshable { await load() }
            }
        }
        .navigationTitle("用户管理")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("users-management-view")
        .toolbar {
            if !forbidden {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("创建用户", systemImage: "person.badge.plus") {
                        editor = UserEditorDestination(user: nil)
                    }
                    .disabled(users == nil || deleting)
                    .accessibilityIdentifier("users-add-button")
                }
            }
        }
        .sheet(item: $editor, onDismiss: {
            deleteTarget = queuedDelete
            queuedDelete = nil
        }) { destination in
            UserEditor(api: shelf.api, user: destination.user,
                       isCurrent: destination.user.map(isCurrent) ?? false) { saved in
                var rows = (users ?? []).filter { $0.id != saved.id }
                rows.append(saved)
                users = rows.sorted { $0.id < $1.id }
                editor = nil
                await load()
            } onDelete: { user in
                queuedDelete = user
                editor = nil
            }
        }
        .alert("删除用户？", isPresented: Binding(
            get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }
        ), presenting: deleteTarget) { user in
            Button("删除", role: .destructive) { Task { await remove(user) } }
            Button("取消", role: .cancel) {}
        } message: { user in
            Text("删除「\(user.username)」后，该用户将失去登录权限。")
        }
        .task { await load() }
    }

    private func userRow(_ user: ManagedUser) -> some View {
        HStack(spacing: 12) {
            Image(systemName: user.isAdmin ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                .font(.title2)
                .foregroundStyle(Color.heAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(user.username).font(.body.weight(.semibold))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { userBadges(user) }
                    VStack(alignment: .leading, spacing: 4) { userBadges(user) }
                }
                Text("创建于 \(adminDate(user.createdAt, dateOnly: true))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func userBadges(_ user: ManagedUser) -> some View {
        badge(user.isAdmin ? "管理员" : "普通用户", color: user.isAdmin ? .heAccent : .secondary)
        badge(user.isActive ? "启用" : "停用", color: user.isActive ? .secondary : .red)
        if isCurrent(user) { badge("当前账号", color: .heAccent) }
    }

    private func badge(_ label: String, color: Color) -> some View {
        Text(label)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
    }

    private func isCurrent(_ user: ManagedUser) -> Bool {
        guard let account = shelf.api.identity?.account else { return false }
        return account.id.map { user.id == $0 } ?? (user.username == account.username)
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            users = try await shelf.api.get([ManagedUser].self, "users")
            problem = nil
            forbidden = false
        } catch where !Task.isCancelled {
            if (error as? ServerError)?.status == 403 { forbidden = true }
            problem = adminErrorMessage(error)
        } catch {}
    }

    private func remove(_ user: ManagedUser) async {
        guard !deleting, !isCurrent(user) else { return }
        deleting = true
        defer { deleting = false }
        do {
            _ = try await shelf.api.data("users/\(user.id)", method: "DELETE")
            users?.removeAll { $0.id == user.id }
            await load()
        } catch {
            problem = adminErrorMessage(error)
        }
    }
}

private struct ManagedUser: Decodable, Identifiable {
    let id: Int
    let username: String
    let isAdmin: Bool
    let isActive: Bool
    let createdAt: String
}

private struct UserEditorDestination: Identifiable {
    let id = UUID()
    let user: ManagedUser?
}

private struct UserEditor: View {
    @Environment(\.dismiss) private var dismiss
    let api: API
    let user: ManagedUser?
    let isCurrent: Bool
    let onSave: (ManagedUser) async -> Void
    let onDelete: (ManagedUser) -> Void
    @State private var username: String
    @State private var password = ""
    @State private var isAdmin: Bool
    @State private var isActive: Bool
    @State private var saving = false
    @State private var problem: String?

    init(api: API, user: ManagedUser?, isCurrent: Bool,
         onSave: @escaping (ManagedUser) async -> Void, onDelete: @escaping (ManagedUser) -> Void) {
        self.api = api
        self.user = user
        self.isCurrent = isCurrent
        self.onSave = onSave
        self.onDelete = onDelete
        _username = State(initialValue: user?.username ?? "")
        _isAdmin = State(initialValue: user?.isAdmin ?? false)
        _isActive = State(initialValue: user?.isActive ?? true)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("用户名", text: $username)
                        .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField(user == nil ? "密码" : "新密码（选填）", text: $password)
                        .textContentType(.newPassword)
                } header: {
                    Text("登录信息")
                } footer: {
                    Text(user == nil ? "用户名 3–40 位，密码 10–128 位。" :
                         "用户名 3–40 位。新密码 10–128 位，留空保留原密码。")
                }
                Section("账号权限") {
                    Toggle("管理员", isOn: $isAdmin).disabled(isCurrent)
                    if user != nil { Toggle("启用账号", isOn: $isActive).disabled(isCurrent) }
                    if isCurrent {
                        Text("当前账号必须保留管理员权限和启用状态。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let problem { Text(problem).foregroundStyle(.red) }
                if let user {
                    Button("删除用户", role: .destructive) { onDelete(user) }.disabled(isCurrent)
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .navigationTitle(user == nil ? "创建用户" : "编辑用户")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() }
                    else { Button("保存") { Task { await save() } } }
                }
            }
        }
    }

    private func save() async {
        guard !saving else { return }
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...40).contains(name.unicodeScalars.count) else {
            problem = "用户名须为 3–40 位。"
            return
        }
        guard (user != nil && password.isEmpty) || (10...128).contains(password.unicodeScalars.count) else {
            problem = "密码须为 10–128 位。"
            return
        }
        saving = true
        problem = nil
        defer { saving = false }
        var fields: [String: Any] = ["username": name]
        if !password.isEmpty { fields["password"] = password }
        if !isCurrent {
            fields["is_admin"] = isAdmin
            if user != nil { fields["is_active"] = isActive }
        }
        let path = user.map { "users/\($0.id)" } ?? "users"
        do {
            let data = try await api.data(path, method: user == nil ? "POST" : "PUT", body: fields).0
            let saved = try api.decode(ManagedUser.self, data)
            password = ""
            await onSave(saved)
        } catch {
            problem = adminErrorMessage(error)
        }
    }
}

func adminErrorMessage(_ error: Error) -> String {
    if (error as? ServerError)?.status == 403 { return "此操作需要管理员权限。" }
    return error.localizedDescription
}

func adminDate(_ value: String, dateOnly: Bool = false) -> String {
    let readable = value.replacingOccurrences(of: "T", with: " ")
    return String(readable.prefix(dateOnly ? 10 : 16))
}
