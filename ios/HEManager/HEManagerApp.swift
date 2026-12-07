import SwiftUI

@MainActor
final class Connection: ObservableObject {
    @Published private(set) var session: LoginSession?
    @Published private(set) var restoring = false
    @Published var message: String?
    init() {
        do {
            if let saved = try Vault.read() {
                session = LoginSession(base: saved.base, token: saved.token, account: saved.account, id: UUID())
                restoring = true
            }
        } catch { message = error.localizedDescription }
    }

    func validateRestoredSession() async throws {
        guard restoring, let saved = session else { return }
        let account: Account
        do {
            account = try await API(base: saved.base, identity: saved).get(Account.self, "auth/me")
        } catch let error as ServerError where error.status == 401 {
            if session?.id == saved.id { disconnect(expired: true) }
            return
        }
        try Task.checkCancellation()
        guard session?.id == saved.id else { return }
        let updated = LoginSession(base: saved.base, token: saved.token, account: account, id: saved.id)
        try? Vault.save(updated)
        session = updated
        restoring = false
    }

    func accept(base: URL, reply: LoginReply) throws {
        let login = LoginSession(base: base, token: reply.accessToken, account: reply.user, id: UUID())
        try Vault.save(login)
        UserDefaults.standard.set(base.absoluteString, forKey: "lastServer")
        URLCache.shared.removeAllCachedResponses()
        message = nil
        session = login
        restoring = false
    }
    func disconnect(expired: Bool = false) {
        guard let old = session else { return }
        URLCache.shared.removeAllCachedResponses()
        session = nil
        restoring = false
        message = expired ? "登录已过期，请重新登录。" : nil
        do { try Vault.clear() }
        catch { message = error.localizedDescription }
        if !expired {
            Task { _ = try? await API(base: old.base, identity: old).data("auth/logout", method: "POST") }
        }
    }
}

@main
struct HEManagerApp: App {
    @UIApplicationDelegateAdaptor(AppOrientationDelegate.self) private var appDelegate
    @StateObject private var connection = Connection()
    @AppStorage("appearance") private var appearance = "system"
    var body: some Scene {
        WindowGroup {
            Group {
                if connection.restoring {
                    RestoreSessionView()
                } else if let session = connection.session {
                    LibraryRoot(session: session).id(session.id)
                } else {
                    SignInView()
                }
            }
            .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
            .environmentObject(connection)
            .tint(Color.heAccent)
            .onReceive(NotificationCenter.default.publisher(for: API.expired)) { notice in
                if let id = notice.object as? UUID, id == connection.session?.id { connection.disconnect(expired: true) }
            }
            .alert("连接提示", isPresented: Binding(get: { connection.message != nil }, set: { if !$0 { connection.message = nil } })) {
                Button("好") { connection.message = nil }
            } message: { Text(connection.message ?? "") }
        }
    }
}

private struct RestoreSessionView: View {
    @EnvironmentObject private var connection: Connection
    @State private var problem: String?
    @State private var retry = 0

    var body: some View {
        VStack(spacing: 18) {
            if let problem {
                RetryView(message: problem) { retry += 1 }
                Button("更换服务器") { connection.disconnect() }
                    .font(.subheadline.weight(.medium))
            } else {
                VStack(spacing: 16) {
                    Image("Brand")
                        .resizable()
                        .frame(width: 58, height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(HETheme.border, lineWidth: 0.8)
                        )
                    ProgressView("正在验证登录状态…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
                .heCard(padding: 24, radius: HETheme.Radius.hero)
                .frame(maxWidth: 280)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HETheme.page)
        .task(id: retry) {
            problem = nil
            do { try await connection.validateRestoredSession() }
            catch { if !Task.isCancelled { problem = connectionProblem(error) } }
        }
    }
}

extension Color {
    static let heAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.74, green: 0.71, blue: 1, alpha: 1) : UIColor(red: 0.33, green: 0.26, blue: 0.70, alpha: 1)
    })
}

struct SignInView: View {
    @EnvironmentObject private var connection: Connection
    @State private var address = UserDefaults.standard.string(forKey: "lastServer") ?? "http://192.168.0.101:8011"
    @State private var verified: URL?
    @State private var bootstrap = false
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var problem: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                WelcomeSleeve(subtitle: verified == nil ? "连接你的媒体库" : bootstrap ? "创建第一个管理员账号" : "登录你的媒体库")
                VStack(alignment: .leading, spacing: 14) {
                    if let verified {
                        HStack(spacing: 8) {
                            Label(verified.absoluteString, systemImage: "server.rack")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Button("更换服务器") {
                                HEHaptics.light()
                                withAnimation(HETheme.Motion.smooth) {
                                    self.verified = nil
                                    username = ""
                                    password = ""
                                    problem = nil
                                    bootstrap = false
                                }
                            }
                            .font(.caption.weight(.semibold))
                        }
                        TextField("用户名", text: $username).textContentType(.username)
                            .accessibilityIdentifier("username").fieldStyle()
                        SecureField(bootstrap ? "密码（至少 10 位）" : "密码", text: $password)
                            .textContentType(bootstrap ? .newPassword : .password).accessibilityIdentifier("password").fieldStyle()
                            .onSubmit { submit() }
                    } else {
                        Text("服务器地址").font(.headline)
                        TextField("http://服务器地址:8011", text: $address)
                            .keyboardType(.URL).textContentType(.URL).accessibilityIdentifier("address").fieldStyle().onSubmit { submit() }
                    }
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("problem")
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    Button(action: submit) {
                        HStack(spacing: 8) {
                            if busy { ProgressView().tint(.white) }
                            Text(verified == nil ? "连接服务器" : bootstrap ? "创建并登录" : "登录")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(HEProminentButtonStyle())
                    .disabled(busy || (verified != nil && (trimmedUsername.isEmpty || password.isEmpty)))
                    .accessibilityIdentifier("submit")
                }
                .heCard(padding: 18, radius: HETheme.Radius.hero)
                .disabled(busy)
                .animation(HETheme.Motion.smooth, value: verified != nil)
            }.frame(maxWidth: 430).padding(.horizontal, 20).padding(.top, 32).padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }.background(HETheme.page).scrollDismissesKeyboard(.interactively)
    }
    private var trimmedUsername: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func submit() {
        guard !busy, verified == nil || (!trimmedUsername.isEmpty && !password.isEmpty) else { return }
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do {
                if let verified {
                    let api = API(base: verified, identity: nil)
                    let name = trimmedUsername
                    if bootstrap && (!(3...40).contains(name.unicodeScalars.count) || !(10...128).contains(password.unicodeScalars.count)) {
                        throw ServerError("用户名需为 3 至 40 位，密码需为 10 至 128 位。")
                    }
                    let bytes = try await api.data(bootstrap ? "auth/bootstrap" : "auth/login", method: "POST", body: ["username": name, "password": password]).0
                    try connection.accept(base: verified, reply: api.decode(LoginReply.self, bytes))
                } else {
                    let base = try API.address(address)
                    let status = try await API(base: base, identity: nil).get(ServerStatus.self, "auth/status")
                    bootstrap = !status.hasUsers
                    verified = base
                }
            } catch let error as ServerError where verified != nil && error.status == 401 {
                problem = "用户名或密码错误。"
            } catch let error as ServerError where verified != nil && error.status == 429 {
                problem = "登录失败次数过多，请稍后再试。"
            } catch let error as ServerError where bootstrap && error.status == 409 {
                bootstrap = false
                password = ""
                problem = "服务器已创建管理员账号，请直接登录。"
            } catch { problem = connectionProblem(error) }
        }
    }
}

private func connectionProblem(_ error: Error) -> String {
    switch (error as? URLError)?.code {
    case .timedOut: return "连接服务器超时，请检查地址和网络后重试。"
    case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet:
        return "无法连接服务器，请检查地址和网络后重试。"
    default: return error.localizedDescription
    }
}

private extension View {
    /// Sign-in inputs: no auto-capitalisation or autocorrect, on the shared field surface.
    func fieldStyle() -> some View {
        textInputAutocapitalization(.never).autocorrectionDisabled().padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(HETheme.inset, in: RoundedRectangle(cornerRadius: HETheme.Radius.field, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: HETheme.Radius.field, style: .continuous)
                    .strokeBorder(HETheme.border, lineWidth: 0.6)
            )
    }
}
