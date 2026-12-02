import SwiftUI

@MainActor
final class Connection: ObservableObject {
    @Published private(set) var session: LoginSession?
    @Published var message: String?
    init() {
        do { session = try Vault.read() }
        catch { message = error.localizedDescription }
    }
    func accept(base: URL, reply: LoginReply) throws {
        let login = LoginSession(base: base, token: reply.accessToken, account: reply.user, id: UUID())
        try Vault.save(login)
        UserDefaults.standard.set(base.absoluteString, forKey: "lastServer")
        message = nil
        session = login
    }
    func disconnect(expired: Bool = false) {
        guard let old = session else { return }
        do { try Vault.clear() }
        catch { message = error.localizedDescription; return }
        session = nil
        if expired { message = "登录已过期，请重新登录。" }
        if !expired {
            Task { _ = try? await API(base: old.base, identity: old).data("auth/logout", method: "POST") }
        }
    }
}

@main
struct HEManagerApp: App {
    @StateObject private var connection = Connection()
    var body: some Scene {
        WindowGroup {
            Group {
                if let session = connection.session {
                    LibraryRoot(session: session).id(session.id)
                } else {
                    SignInView()
                }
            }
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

extension Color {
    static let heAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.74, green: 0.71, blue: 1, alpha: 1) : UIColor(red: 0.33, green: 0.26, blue: 0.70, alpha: 1)
    })
}

struct SignInView: View {
    @EnvironmentObject private var connection: Connection
    @State private var address = UserDefaults.standard.string(forKey: "lastServer") ?? "http://192.168.0.101:8010"
    @State private var verified: URL?
    @State private var bootstrap = false
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var problem: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 14) {
                    Image("Brand").resizable().frame(width: 62, height: 62).accessibilityHidden(true)
                    Text("HE Manager").font(.custom("Geist-Bold", size: 38, relativeTo: .largeTitle)).tracking(-1.6)
                    Text(verified == nil ? "连接你的媒体库" : bootstrap ? "创建第一个管理员账号" : "登录你的媒体库")
                        .font(.title3).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 12) {
                    if let verified {
                        Label(verified.absoluteString, systemImage: "server.rack").font(.subheadline).foregroundStyle(.secondary)
                        Button("更换服务器") { self.verified = nil; password = ""; problem = nil }
                            .font(.subheadline)
                        TextField("用户名", text: $username).textContentType(.username)
                            .accessibilityIdentifier("username").fieldStyle()
                        SecureField(bootstrap ? "密码（至少 10 位）" : "密码", text: $password)
                            .textContentType(bootstrap ? .newPassword : .password).accessibilityIdentifier("password").fieldStyle()
                            .onSubmit { submit() }
                    } else {
                        Text("服务器地址").font(.headline)
                        TextField("http://服务器地址:8010", text: $address)
                            .keyboardType(.URL).textContentType(.URL).accessibilityIdentifier("address").fieldStyle().onSubmit { submit() }
                    }
                    if let problem { Text(problem).font(.callout).foregroundStyle(.red).accessibilityIdentifier("problem") }
                    Button(action: submit) {
                        HStack {
                            if busy { ProgressView().tint(.white) }
                            Text(verified == nil ? "连接服务器" : bootstrap ? "创建并登录" : "登录").fontWeight(.semibold)
                        }.frame(maxWidth: .infinity).padding(.vertical, 7)
                    }.buttonStyle(.borderedProminent).disabled(busy || (verified != nil && (username.isEmpty || password.isEmpty)))
                        .accessibilityIdentifier("submit")
                }.disabled(busy)
            }.frame(maxWidth: 430).padding(.horizontal, 28).padding(.top, 56).padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }.scrollDismissesKeyboard(.interactively)
    }
    private func submit() {
        guard !busy else { return }
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do {
                if let verified {
                    let api = API(base: verified, identity: nil)
                    let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
                    if bootstrap && (name.count < 3 || password.count < 10) { throw ServerError("用户名至少 3 位，密码至少 10 位。") }
                    let bytes = try await api.data(bootstrap ? "auth/bootstrap" : "auth/login", method: "POST", body: ["username": name, "password": password]).0
                    try connection.accept(base: verified, reply: api.decode(LoginReply.self, bytes))
                } else {
                    let base = try API.address(address)
                    let status = try await API(base: base, identity: nil).get(ServerStatus.self, "auth/status")
                    bootstrap = !status.hasUsers
                    verified = base
                }
            } catch { problem = error.localizedDescription }
        }
    }
}

private extension View {
    func fieldStyle() -> some View {
        self.textInputAutocapitalization(.never).autocorrectionDisabled().padding(14)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}
