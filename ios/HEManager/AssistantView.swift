import SwiftUI

struct AssistantView: View {
    @EnvironmentObject private var shelf: Shelf

    var body: some View {
        AssistantWorkspace(api: shelf.api)
    }
}

private struct AssistantWorkspace: View {
    @StateObject private var state: AssistantWorkspaceState
    @State private var showSessions = false
    @State private var showModel = false
    @State private var proposal: AssistantProposal?
    @State private var section = WorkspaceSection.chat

    private enum WorkspaceSection { case chat, approvals }

    init(api: API) {
        _state = StateObject(wrappedValue: AssistantWorkspaceState(api: api))
    }

    var body: some View {
        VStack(spacing: 0) {
            if let disabled = state.disabled {
                ContentUnavailableView {
                    Label("媒体库管家未启用", systemImage: "sparkles")
                        .accessibilityIdentifier("assistant-disabled")
                } description: {
                    Text(disabled)
                }
            } else if state.capabilities != nil {
                workspace
            } else if let problem = state.startupProblem {
                RetryView(message: problem) { Task { await state.open() } }
            } else {
                ProgressView("正在检查管家状态")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("assistant-view")
        .navigationTitle("媒体库管家")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if state.capabilities != nil, state.disabled == nil {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("会话", systemImage: "text.bubble") { showSessions = true }
                    Button("新建对话", systemImage: "square.and.pencil") {
                        Task { await newSession() }
                    }
                    .accessibilityIdentifier("assistant-new-session")
                    .disabled(state.sessionBusy)
                    Menu {
                        Button("助手模型", systemImage: "slider.horizontal.3") { showModel = true }
                        Button("刷新", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    } label: {
                        Image(systemName: "ellipsis.circle").accessibilityLabel("更多管家操作")
                    }
                }
            }
        }
        .task { await state.open() }
        .task(id: state.selectedId) { await state.loadThread() }
        .task(id: state.activeRunId) { await state.monitorRun() }
        .task(id: state.waitingForServer) { await state.monitorAvailability() }
        .task(id: state.approvalsTab) {
            if section == .approvals { await state.loadApprovals() }
        }
        .sheet(isPresented: $showSessions) {
            AssistantSessionPicker(state: state) { session in
                state.select(session)
                section = .chat
                showSessions = false
            }
        }
        .sheet(isPresented: $showModel) { AssistantModelEditor(api: state.api) }
        .navigationDestination(item: $proposal) { item in
            AssistantProposalDetail(api: state.api, proposal: item) {
                await state.proposalChanged()
            }
        }
    }

    private var workspace: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    section = .chat
                } label: {
                    Label("对话", systemImage: "bubble.left.and.bubble.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(section == .chat ? .heAccent : .secondary)
                .accessibilityAddTraits(section == .chat ? .isSelected : [])
                Button {
                    section = .approvals
                    Task { await state.loadApprovals() }
                } label: {
                    Label(state.pendingCount > 0 ? "操作审批 · \(state.pendingCount)" : "操作审批",
                          systemImage: "checkmark.shield")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(section == .approvals ? .heAccent : .secondary)
                .accessibilityAddTraits(section == .approvals ? .isSelected : [])
                .accessibilityIdentifier("assistant-approvals-tab")
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(.background)

            if section == .chat {
                conversation
            } else {
                approvals
            }
        }
    }

    private var conversation: some View {
        ScrollViewReader { scroll in
            List {
                if let selected = state.selected {
                    Section {
                        if let problem = state.threadProblem {
                            RetryView(message: problem) { Task { await state.loadThread() } }
                        }
                        if state.threadLoading && state.messages.isEmpty {
                            ProgressView("正在读取对话")
                        } else if state.messages.isEmpty {
                            ContentUnavailableView("想从媒体库中发现什么？", systemImage: "sparkles",
                                                   description: Text("可以查找作品、获取推荐，或请管家提出整理建议。"))
                                .listRowBackground(Color.clear)
                        }
                        ForEach(state.messages) { message in
                            AssistantMessageRow(message: message, run: state.run, api: state.api)
                                .id(message.id)
                        }
                    } header: {
                        Text(selected.title)
                    }
                    if !state.threadProposals.isEmpty {
                        Section("本次对话的操作建议") {
                            ForEach(state.threadProposals) { item in proposalRow(item) }
                        }
                    }
                } else {
                    ContentUnavailableView {
                        Label("开始一段对话", systemImage: "bubble.left.and.bubble.right")
                    } description: {
                        Text("新建对话后即可向管家发送消息。")
                    } actions: {
                        Button("新建对话") { Task { await newSession() } }
                            .buttonStyle(.borderedProminent)
                            .disabled(state.sessionBusy)
                    }
                    .listRowBackground(Color.clear)
                }
                if let problem = state.sessionProblem {
                    RetryView(message: problem) { Task { await state.loadSessions() } }
                }
                if let problem = state.runProblem {
                    Text(problem).foregroundStyle(.red).font(.footnote)
                }
                Color.clear.frame(height: 1).id("assistant-thread-end")
                    .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
                    .accessibilityHidden(true)
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await refresh() }
            .onChange(of: state.messages.last?.id) { _, id in
                if id != nil { scroll.scrollTo("assistant-thread-end", anchor: .bottom) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if state.selected != nil || state.activeRunId != nil { composer }
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let runId = state.activeRunId {
                HStack {
                    ProgressView(state.runIsInSelectedSession ? "管家正在处理" : "另一段对话正在运行").font(.caption)
                    Spacer()
                    Button("停止") { Task { await state.stop(runId) } }
                        .buttonStyle(.bordered).disabled(state.stopping)
                }
            } else if state.serverBusy {
                Label("服务器正在结束或处理另一项任务", systemImage: "hourglass")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if state.selected != nil {
                HStack(alignment: .bottom, spacing: 10) {
                    TextField("问问媒体库管家", text: $state.draft, axis: .vertical)
                        .lineLimit(1...5)
                        .padding(10)
                        .heSurface(radius: HETheme.Radius.field)
                        .accessibilityIdentifier("assistant-prompt-field")
                    Button {
                        Task { await state.send() }
                    } label: {
                        Image(systemName: "arrow.up").font(.body.weight(.semibold)).frame(minHeight: 28)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("发送")
                    .accessibilityIdentifier("assistant-send-button")
                    .disabled(!state.canSend)
                }
                .disabled(state.sending)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }

    private var approvals: some View {
        ScrollViewReader { proxy in
            List {
                Picker("审批列表", selection: $state.approvalsTab) {
                    Text("待审批").tag(AssistantApprovalTab.pending)
                    Text("执行记录").tag(AssistantApprovalTab.history)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .id("assistant-approvals-top")

                if let problem = state.approvalsProblem {
                    RetryView(message: problem) { Task { await state.loadApprovals() } }
                }
                let items = state.approvals?.items ?? []
                if items.isEmpty {
                    if state.approvalsLoading {
                        ProgressView("正在读取审批")
                    } else if state.approvalsProblem == nil {
                        ContentUnavailableView(state.approvalsTab == .pending ? "没有待审批操作" : "还没有执行记录",
                                               systemImage: "checkmark.shield")
                            .listRowBackground(Color.clear)
                    }
                }
                ForEach(items) { item in proposalRow(item) }
                if let approvals = state.approvals, approvals.pageCount(from: state.approvalPage) > 1 {
                    PaginationBar(currentPage: state.approvalPage, totalPages: approvals.pageCount(from: state.approvalPage),
                                  totalIsKnown: approvals.totalIsKnown, busy: state.approvalsLoading) { page in
                        Task { await state.loadApprovals(page: page) }
                    }
                }
            }
            .onChange(of: state.approvalPage) { _, _ in proxy.scrollTo("assistant-approvals-top", anchor: .top) }
        }
        .listStyle(.insetGrouped)
        .refreshable { await state.loadApprovals() }
    }

    private func proposalRow(_ item: AssistantProposal) -> some View {
        Button { proposal = item } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.kindLabel).font(.headline)
                    Text(item.targetLabel).foregroundStyle(.secondary)
                    Text(item.sessionTitle.isEmpty ? "影响 \(item.impactCount) 项" :
                         "\(item.sessionTitle) · 影响 \(item.impactCount) 项")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 5) {
                    AssistantStatusBadge(state: item.visibleState)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("查看变更、影响对象和审批操作")
    }

    private func newSession() async {
        if await state.createSession() { section = .chat }
    }

    private func refresh() async {
        await state.open()
        if section == .chat { await state.loadThread() }
        else { await state.loadApprovals() }
    }
}

private enum AssistantApprovalTab: String { case pending, history }

@MainActor
private final class AssistantWorkspaceState: ObservableObject {
    let api: API
    @Published private(set) var capabilities: AssistantCapabilities?
    @Published private(set) var disabled: String?
    @Published private(set) var startupProblem: String?
    @Published private(set) var sessions: [AssistantSession] = []
    @Published private(set) var sessionPage = 1
    @Published private(set) var sessionPageCount = 1
    @Published private(set) var sessionTotalIsKnown = true
    @Published private(set) var selected: AssistantSession?
    @Published private(set) var sessionProblem: String?
    @Published private(set) var sessionBusy = false
    @Published private(set) var messages: [AssistantMessage] = []
    @Published private(set) var threadProposals: [AssistantProposal] = []
    @Published private(set) var threadLoading = false
    @Published private(set) var threadProblem: String?
    @Published private(set) var activeRunId: String?
    @Published private(set) var run: AssistantRun?
    @Published private(set) var serverBusy = false
    @Published private(set) var runProblem: String?
    @Published private(set) var sending = false
    @Published private(set) var stopping = false
    @Published var draft = ""
    @Published var approvalsTab = AssistantApprovalTab.pending {
        didSet {
            guard oldValue != approvalsTab else { return }
            approvals = nil
            approvalPage = 1
            approvalsProblem = nil
            approvalsLoading = false
            approvalsRead = nil
        }
    }
    @Published private(set) var approvals: AssistantPage<AssistantProposal>?
    @Published private(set) var approvalPage = 1
    @Published private(set) var approvalsLoading = false
    @Published private(set) var approvalsProblem: String?
    @Published private(set) var pendingCount = 0

    private var opening = false
    private var threadRead: UUID?
    private var approvalsRead: UUID?
    private var submissions: [String: Submission] = [:]
    private var drafts: [String: String] = [:]

    private struct Submission {
        let input: String
        let id = UUID()
    }

    init(api: API) { self.api = api }

    var selectedId: String? { selected?.id }
    var waitingForServer: Bool { serverBusy && activeRunId == nil && disabled == nil }
    var runIsInSelectedSession: Bool { run?.sessionId == selectedId }
    var canSend: Bool {
        selected != nil && !threadLoading && threadProblem == nil && !sending && !serverBusy && activeRunId == nil &&
            !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func open() async {
        guard !opening else { return }
        opening = true
        defer { opening = false }
        startupProblem = nil
        do {
            let status = try await api.get(AssistantAvailability.self, "assistant/status")
            guard status.enabled else {
                disabled = "此服务器尚未启用媒体库管家。请检查服务器的助手功能开关和模型配置。"
                return
            }
            capabilities = try await api.get(AssistantCapabilities.self, "assistant/capabilities")
            disabled = nil
            await applyAvailability(status)
            await loadSessions()
            await updatePendingCount()
        } catch where !Task.isCancelled {
            switch (error as? ServerError)?.status {
            case 403:
                disabled = "媒体库管家需要管理员权限。请使用管理员账号访问。"
            case 503:
                disabled = "服务器暂时无法提供媒体库管家。请检查助手服务与模型配置。"
            default:
                startupProblem = assistantError(error)
                if capabilities != nil { sessionProblem = startupProblem }
            }
        } catch {}
    }

    func loadSessions(page target: Int? = nil) async {
        guard !sessionBusy else { return }
        let pageNumber = target ?? sessionPage
        sessionBusy = true
        defer { sessionBusy = false }
        sessionProblem = nil
        do {
            let (page, resolvedPage) = try await api.assistantListPage(AssistantSession.self, path: "assistant/sessions", page: pageNumber)
            try Task.checkCancellation()
            sessions = page.items
            sessionPage = resolvedPage
            sessionPageCount = page.pageCount(from: resolvedPage)
            sessionTotalIsKnown = page.totalIsKnown
            if let id = selectedId, let updated = sessions.first(where: { $0.id == id }) {
                selected = updated
            } else if selected == nil {
                select(sessions.first)
            }
        } catch where !Task.isCancelled {
            sessionProblem = assistantError(error)
        } catch {}
    }

    func select(_ session: AssistantSession?) {
        guard session?.id != selectedId else { return }
        if let id = selectedId { drafts[id] = draft }
        selected = session
        draft = session.flatMap { drafts[$0.id] } ?? ""
        threadRead = nil
        threadProblem = nil
        threadLoading = session != nil
        runProblem = nil
        messages = []
        threadProposals = []
    }

    func createSession() async -> Bool {
        guard !sessionBusy else { return false }
        sessionBusy = true
        defer { sessionBusy = false }
        sessionProblem = nil
        do {
            let bytes = try await api.data("assistant/sessions", method: "POST", body: ["title": "新对话"]).0
            let session = try api.decode(AssistantSession.self, bytes)
            sessionBusy = false
            select(session)
            await loadSessions(page: 1)
            return true
        } catch {
            sessionProblem = assistantError(error)
            return false
        }
    }

    func clear(_ session: AssistantSession) async {
        guard !sessionBusy else { return }
        sessionBusy = true
        sessionProblem = nil
        do {
            _ = try await api.data("assistant/sessions/\(session.id)", method: "DELETE")
            sessions.removeAll { $0.id == session.id }
            if selectedId == session.id { select(nil) }
            drafts[session.id] = nil
            submissions[session.id] = nil
        } catch {
            sessionProblem = assistantError(error)
        }
        sessionBusy = false
        if sessionProblem == nil {
            await loadSessions()
            await updatePendingCount()
            if let availability = try? await api.get(AssistantAvailability.self, "assistant/status") {
                await applyAvailability(availability)
            }
        }
    }

    func loadThread() async {
        guard let id = selectedId else { return }
        let token = UUID()
        threadRead = token
        threadLoading = true
        threadProblem = nil
        defer { if threadRead == token { threadLoading = false } }
        do {
            async let history = assistantAllPages(AssistantMessage.self, api: api, path: "assistant/sessions/\(id)/messages", limit: 100)
            async let proposals = assistantAllPages(AssistantProposal.self, api: api, path: "assistant/sessions/\(id)/proposals")
            let (newMessages, newProposals) = try await (history, proposals)
            guard threadRead == token, selectedId == id, !Task.isCancelled else { return }
            messages = newMessages
            threadProposals = newProposals
        } catch where !Task.isCancelled {
            if threadRead == token { threadProblem = assistantError(error) }
        } catch {}
    }

    func send() async {
        guard canSend, let id = selectedId else { return }
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard prompt.unicodeScalars.count <= 8000 else {
            runProblem = "消息最多可输入 8000 个字符。"
            return
        }
        sending = true
        defer { sending = false }
        runProblem = nil
        let request = submissions[id].flatMap { $0.input == prompt ? $0 : nil } ?? Submission(input: prompt)
        submissions[id] = request
        do {
            let body: [String: Any] = ["input": prompt, "client_request_id": request.id.uuidString]
            let data = try await api.data("assistant/sessions/\(id)/runs", method: "POST", body: body, timeout: 45).0
            let accepted = try api.decode(AssistantRun.self, data)
            submissions[id] = nil
            drafts[id] = nil
            if selectedId == id {
                draft = ""
                if !messages.contains(where: { $0.runId == accepted.id }) {
                    messages += [
                        AssistantMessage(id: request.id.uuidString, role: "user", content: prompt, runId: accepted.id, status: accepted.status),
                        AssistantMessage(id: accepted.finalMessageId, role: "assistant", content: accepted.output,
                                         runId: accepted.id, status: accepted.status)
                    ]
                }
            }
            run = accepted
            if accepted.terminal {
                await finish(accepted)
            } else {
                activeRunId = accepted.id
                serverBusy = true
            }
        } catch {
            runProblem = assistantError(error)
            let status = (error as? ServerError)?.status
            if status == nil || status == 409 || status == 503 {
                // A lost response can still correspond to an accepted, idempotent run.
                await reconcileAvailability()
            }
        }
    }

    func stop(_ id: String) async {
        guard !stopping, activeRunId == id else { return }
        stopping = true
        defer { stopping = false }
        runProblem = nil
        do {
            let data = try await api.data("assistant/runs/\(id)/stop", method: "POST").0
            let stopped = try api.decode(AssistantRun.self, data)
            run = stopped
            if stopped.terminal { await finish(stopped) }
        } catch {
            runProblem = assistantError(error)
        }
    }

    func monitorRun() async {
        guard let id = activeRunId else { return }
        var delay = 0
        while activeRunId == id && !Task.isCancelled {
            do {
                try await Task.sleep(for: .milliseconds(delay))
                delay = 1300
                let current = try await api.get(AssistantRun.self, "assistant/runs/\(id)")
                guard activeRunId == id, !Task.isCancelled else { return }
                if stopping { continue }
                run = current
                runProblem = nil
                if current.terminal {
                    await finish(current)
                    return
                }
            } catch where !Task.isCancelled {
                runProblem = assistantError(error)
                if [403, 404].contains((error as? ServerError)?.status ?? 0) {
                    activeRunId = nil
                    serverBusy = false
                    return
                }
                delay = 4000
            } catch { return }
        }
    }

    private func finish(_ terminal: AssistantRun) async {
        let matchingSubmission = submissions[terminal.sessionId]
        if terminal.errorCode != nil || terminal.status != "completed" {
            runProblem = terminal.errorCode.map { assistantError(ServerError($0)) } ?? assistantRunLabel(terminal.status)
        }
        if selectedId == terminal.sessionId { await loadThread() }
        if let matchingSubmission,
           messages.contains(where: { $0.runId == terminal.id && $0.role == "user" && $0.content == matchingSubmission.input }) {
            submissions[terminal.sessionId] = nil
            if selectedId == terminal.sessionId,
               draft.trimmingCharacters(in: .whitespacesAndNewlines) == matchingSubmission.input { draft = "" }
        }
        await loadSessions()
        await updatePendingCount()
        // Clearing the identifier ends the view's polling task.
        activeRunId = nil
        serverBusy = true
    }

    func monitorAvailability() async {
        guard waitingForServer else { return }
        while waitingForServer && !Task.isCancelled {
            await reconcileAvailability()
            guard waitingForServer else { return }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func reconcileAvailability() async {
        do {
            let status = try await api.get(AssistantAvailability.self, "assistant/status")
            try Task.checkCancellation()
            await applyAvailability(status)
        } catch where !Task.isCancelled {
            runProblem = assistantError(error)
            if (error as? ServerError)?.status == 403 {
                disabled = "当前账号需要管理员权限才能使用媒体库管家。"
            }
        } catch {}
    }

    private func applyAvailability(_ value: AssistantAvailability) async {
        guard value.enabled else {
            disabled = "服务器已停用媒体库管家。"
            activeRunId = nil
            serverBusy = false
            return
        }
        if let id = value.activeRunId, id != run?.id || run?.terminal != true {
            if activeRunId == nil {
                activeRunId = id
                if selected != nil { await loadThread() }
            }
        }
        serverBusy = value.busy || activeRunId != nil
    }

    func loadApprovals(page target: Int? = nil) async {
        let pageNumber = target ?? approvalPage
        let token = UUID()
        let tab = approvalsTab
        approvalsRead = token
        approvalsLoading = true
        approvalsProblem = nil
        defer { if approvalsRead == token { approvalsLoading = false } }
        do {
            let (page, resolvedPage) = try await api.assistantListPage(AssistantProposal.self, path: "assistant/approvals",
                                                                      page: pageNumber, query: [.init(name: "tab", value: tab.rawValue)])
            guard approvalsRead == token, approvalsTab == tab, !Task.isCancelled else { return }
            approvals = page
            approvalPage = resolvedPage
            pendingCount = page.pendingCount ?? 0
        } catch where !Task.isCancelled {
            if approvalsRead == token { approvalsProblem = assistantError(error) }
        } catch {}
    }

    func proposalChanged() async {
        async let thread: Void = loadThread()
        async let review: Void = loadApprovals()
        _ = await (thread, review)
    }

    private func updatePendingCount() async {
        let query = assistantPageQuery(limit: 1) + [URLQueryItem(name: "tab", value: "pending")]
        if let page = try? await api.get(AssistantPage<AssistantProposal>.self, "assistant/approvals", query: query) {
            pendingCount = page.pendingCount ?? 0
        }
    }
}

private struct AssistantSessionPicker: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var state: AssistantWorkspaceState
    let onSelect: (AssistantSession) -> Void
    @State private var clearTarget: AssistantSession?

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    if let problem = state.sessionProblem {
                        RetryView(message: problem) { Task { await state.loadSessions() } }
                    }
                    ForEach(Array(state.sessions.enumerated()), id: \.element.id) { index, session in
                        Button { onSelect(session) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(session.title)
                                    if let updated = session.updatedAt {
                                        Text(adminDate(updated)).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if state.selectedId == session.id { Image(systemName: "checkmark").foregroundStyle(Color.heAccent) }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(index == 0 ? "assistant-sessions-top" : session.id)
                        .swipeActions(allowsFullSwipe: false) {
                            Button("清除", systemImage: "trash", role: .destructive) { clearTarget = session }
                        }
                        .contextMenu {
                            Button("清除对话", systemImage: "trash", role: .destructive) { clearTarget = session }
                        }
                    }
                    if state.sessionPageCount > 1 {
                        PaginationBar(currentPage: state.sessionPage, totalPages: state.sessionPageCount,
                                      totalIsKnown: state.sessionTotalIsKnown, busy: state.sessionBusy) { page in
                            Task { await state.loadSessions(page: page) }
                        }
                    }
                    if state.sessionBusy { ProgressView() }
                    if state.sessions.isEmpty && !state.sessionBusy && state.sessionProblem == nil {
                        ContentUnavailableView("还没有对话", systemImage: "text.bubble")
                    }
                }
                .onChange(of: state.sessionPage) { _, _ in proxy.scrollTo("assistant-sessions-top", anchor: .top) }
            }
            .refreshable { await state.loadSessions() }
            .navigationTitle("对话记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .alert("清除对话？", isPresented: Binding(
                get: { clearTarget != nil }, set: { if !$0 { clearTarget = nil } }
            ), presenting: clearTarget) { session in
                Button("清除", role: .destructive) { Task { await state.clear(session) } }
                    .disabled(state.sessionBusy)
                Button("取消", role: .cancel) {}
            } message: { session in
                Text("「\(session.title)」及其聊天记录将从对话列表移除。")
            }
        }
    }
}

private struct AssistantAvailability: Decodable {
    let enabled: Bool
    let busy: Bool
    let activeRunId: String?
}

private struct AssistantCapabilities: Decodable {
    let readTools: [String]
    let proposalTools: [String]
}

private struct AssistantPage<Item: Decodable>: Decodable {
    let items: [Item]
    let hasMore: Bool
    let total: Int?
    let pendingCount: Int?

    var totalIsKnown: Bool { total != nil || !hasMore }

    func pageCount(from currentPage: Int) -> Int {
        total.map { PaginationBar.pageCount(for: $0, pageSize: assistantPageSize) } ?? currentPage + (hasMore ? 1 : 0)
    }
}

private struct AssistantSession: Decodable, Identifiable {
    let id: String
    let title: String
    let updatedAt: String?
}

private struct AssistantMessage: Decodable, Identifiable {
    let id: String
    let role: String
    let content: String
    let runId: String
    let status: String
}

private struct AssistantRun: Decodable {
    let id: String
    let sessionId: String
    let status: String
    let finalMessageId: String
    let output: String
    let errorCode: String?

    var terminal: Bool { assistantRunTerminal(status) }
}

private let assistantPageSize = 50

private extension API {
    func assistantListPage<Item: Decodable>(_ type: Item.Type, path: String, page: Int,
                                            query: [URLQueryItem] = []) async throws -> (AssistantPage<Item>, Int) {
        let result = try await get(AssistantPage<Item>.self, path,
                                   query: query + assistantPageQuery(offset: (page - 1) * assistantPageSize))
        let lastPage = result.pageCount(from: page)
        guard page > lastPage else { return (result, page) }
        return try await assistantListPage(type, path: path, page: lastPage, query: query)
    }
}

private func assistantPageQuery(offset: Int = 0, limit: Int = assistantPageSize) -> [URLQueryItem] {
    [.init(name: "offset", value: String(offset)), .init(name: "limit", value: String(limit))]
}

private func assistantAllPages<Item: Decodable & Sendable>(_ type: Item.Type, api: API, path: String,
                                                           limit: Int = 50) async throws -> [Item] {
    var items: [Item] = []
    while true {
        try Task.checkCancellation()
        let page = try await api.get(AssistantPage<Item>.self, path, query: assistantPageQuery(offset: items.count, limit: limit))
        items.append(contentsOf: page.items)
        if !page.hasMore || page.items.isEmpty { return items }
    }
}

private func assistantRunTerminal(_ status: String) -> Bool {
    ["completed", "failed", "cancelled", "interrupted"].contains(status)
}

private func assistantRunLabel(_ status: String) -> String {
    switch status {
    case "completed": "已完成"
    case "failed": "本轮运行失败"
    case "cancelled": "本轮已停止"
    case "interrupted": "本轮运行中断"
    case "stopping": "正在停止"
    case "submission_unknown", "reconciling": "正在确认服务器状态"
    default: "正在等待回复"
    }
}

private func assistantError(_ error: Error) -> String {
    let message = error.localizedDescription
    let labels = [
        "assistant_disabled": "媒体库管家尚未启用。",
        "assistant_model_unconfigured": "媒体库管家模型尚未配置。",
        "assistant_operation_busy": "相关操作正在执行，请稍后重试。",
        "assistant_proposal_stale": "资料或文件已变化，请重新生成审批。",
        "assistant_proposal_expired": "操作建议已过期，请重新生成。",
        "assistant_proposal_consumed": "此审批已处理，请刷新状态。",
        "assistant_proposal_unavailable": "原对话已停止或失效，请重新提出操作。",
        "assistant_invalid_model": "模型配置无效，请检查模型名与 HTTPS 接口地址。",
        "assistant_file_needs_recovery": "文件操作需要恢复，请核对源路径、目标路径和媒体资料。",
        "upstream_unavailable": "服务器暂时无法连接助手模型。"
    ]
    if let text = labels[message] { return text }
    if let status = (error as? ServerError)?.status {
        if status == 409 { return "服务器状态有变化，请刷新后重试。\n\(message)" }
        if status == 503 { return "助手服务暂时不可用。\n\(message)" }
    }
    return adminErrorMessage(error)
}

private struct AssistantMessageRow: View {
    let message: AssistantMessage
    let run: AssistantRun?
    let api: API

    private var current: AssistantRun? { run.flatMap { $0.id == message.runId ? $0 : nil } }
    private var user: Bool { message.role == "user" }
    private var status: String { current?.status ?? message.status }
    private var content: String { user ? message.content : current?.output ?? message.content }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(user ? "你" : "媒体库管家", systemImage: user ? "person.crop.circle" : "sparkles")
                .font(.caption.weight(.semibold))
                .foregroundStyle(user ? Color.secondary : .heAccent)
            if content.isEmpty {
                Text(status == "completed" ? "本轮没有回复文本" : assistantRunLabel(status))
                    .foregroundStyle(.secondary)
            } else {
                Text(content).textSelection(.enabled)
            }
            if !user && !assistantRunTerminal(status) && !content.isEmpty {
                ProgressView(assistantRunLabel(status)).font(.caption)
            }
            if !user && assistantRunTerminal(status) {
                AssistantToolResults(api: api, runId: message.runId)
            }
        }
        .padding(.vertical, 5)
        .listRowBackground(user ? Color.heAccent.opacity(0.08) : HETheme.card)
    }
}

private struct AssistantToolResults: View {
    @EnvironmentObject private var shelf: Shelf
    let api: API
    let runId: String
    @State private var response: AssistantResults?
    @State private var media: [AssistantMediaReference] = []
    @State private var cards: [Int: AssistantMediaCard] = [:]
    @State private var cardsLoaded = false
    @State private var problem: String?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !media.isEmpty {
                Text("找到的作品").font(.subheadline.weight(.semibold))
                ForEach(media.prefix(expanded ? media.count : 5)) { item in
                    Button { shelf.openMedia(ViewerLaunch(id: item.id)) } label: {
                        mediaCard(item)
                    }
                    .buttonStyle(.plain)
                    .task(id: cardsLoaded) {
                        if cardsLoaded, cards[item.id] == nil {
                            await loadSingleCard(item.id)
                        }
                    }
                }
                if media.count > 5 {
                    Button(expanded ? "收起作品" : "显示全部 \(media.count) 部作品") { expanded.toggle() }
                        .buttonStyle(.borderless).font(.footnote)
                }
            }
            if let response {
                ForEach(response.items) { tool in
                    if let preview = tool.imagePreview {
                        AssistantPreviewImage(api: api, preview: preview)
                    }
                    resultSummary(tool)
                }
                if response.truncated { Text("部分工具结果已截断").font(.caption).foregroundStyle(.secondary) }
            }
            if let problem {
                Text(problem).font(.footnote).foregroundStyle(.secondary)
                Button("重新读取工具结果") { Task { await load() } }.buttonStyle(.borderless).font(.footnote)
            }
        }
        .task(id: runId) { await load() }
    }

    private func mediaCard(_ item: AssistantMediaReference) -> some View {
        let card = cards[item.id]
        let kind = card?.kind ?? item.kind.flatMap(MediaKind.init(rawValue:))
        return HStack(spacing: 10) {
            Cover(name: card?.coverPath, kind: kind)
                .frame(width: 44, height: 50)
                .clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.badge, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(card?.title ?? item.title).font(.subheadline.weight(.medium))
                if let subtitle = card?.caption ?? kind?.label {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .padding(8)
        .heSurface(radius: HETheme.Radius.control, fill: HETheme.page)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func resultSummary(_ tool: AssistantToolResult) -> some View {
        if let text = tool.summary {
            Text(text).font(.footnote).foregroundStyle(.secondary)
        }
        if !tool.details.isEmpty {
            DisclosureGroup(tool.label) {
                AssistantFields(fields: tool.details)
            }
            .font(.subheadline)
        }
    }

    private func loadSingleCard(_ id: Int) async {
        guard let card = try? await api.get(AssistantMediaCard.self, "mobile/media/\(id)"),
              !Task.isCancelled else { return }
        cards[card.id] = card
    }

    private func load() async {
        guard !cardsLoaded else { return }
        do {
            let reply: AssistantResults
            if let response {
                reply = response
            } else {
                reply = try await api.get(AssistantResults.self, "assistant/runs/\(runId)/results")
            }
            try Task.checkCancellation()
            response = reply
            problem = nil
            var references: [Int: AssistantMediaReference] = [:]
            var order: [Int] = []
            for result in reply.items {
                for item in result.media {
                    if references[item.id] == nil { order.append(item.id) }
                    if references[item.id] == nil || item.kind != nil { references[item.id] = item }
                }
            }
            media = order.compactMap { references[$0] }
            // The server limits each card lookup to 60 media IDs.
            for offset in stride(from: 0, to: order.count, by: 60) {
                let query = order.dropFirst(offset).prefix(60).map { URLQueryItem(name: "ids", value: String($0)) }
                if let works = try? await api.get([AssistantMediaCard].self, "assistant/media", query: query) {
                    guard !Task.isCancelled else { return }
                    for work in works { cards[work.id] = work }
                }
            }
            if !Task.isCancelled { cardsLoaded = true }
        } catch where !Task.isCancelled {
            problem = assistantError(error)
        } catch {}
    }
}

private struct AssistantMediaCard: Decodable {
    let id: Int
    let title: String
    let mediaType: String?
    let coverPath: String?
    let artist: String?
    let pageCount: Int?
    let duration: Int?

    var kind: MediaKind? { mediaType.flatMap(MediaKind.init(rawValue:)) }

    var caption: String? {
        if let artist, !artist.isEmpty { return artist }
        if kind == .manga, let pageCount, pageCount > 0 { return "\(pageCount) 页" }
        if let duration, duration > 0 { return duration.clockTime }
        return kind?.label
    }
}

private struct AssistantImagePreview: Equatable {
    let mediaID: Int
    let pageIndex: Int
}

private struct AssistantPreviewImage: View {
    let api: API
    let preview: AssistantImagePreview
    @State private var image: UIImage?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 360)
                    .clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.control))
                    .accessibilityLabel("媒体库管家图片预览")
            } else if failed {
                Button("重新加载图片", systemImage: "arrow.clockwise") { retry += 1 }
                    .font(.footnote)
            } else {
                ProgressView("加载图片预览…").font(.footnote)
            }
        }
        .task(id: retry) {
            failed = false
            do {
                let query = [URLQueryItem(name: "page_index", value: String(preview.pageIndex))]
                let (data, response) = try await api.data("assistant/media/\(preview.mediaID)/preview", query: query)
                guard response.mimeType?.hasPrefix("image/") == true else {
                    throw ServerError("服务器未返回图片。")
                }
                let decoded = try await decodedImage(data, maxPixels: 1200)
                try Task.checkCancellation()
                image = decoded
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

private struct AssistantResults: Decodable {
    let items: [AssistantToolResult]
    let truncated: Bool
}

private struct AssistantToolResult: Decodable, Identifiable {
    let toolCallId: String
    let toolName: String
    let result: [String: AssistantValue]
    var id: String { toolCallId }

    var media: [AssistantMediaReference] {
        switch toolName {
        case "get_media_detail":
            return reference(result).map { [$0] } ?? []
        case "search_media", "recommend_media", "get_creator_detail":
            return (result["items"]?.array ?? []).compactMap { reference($0.object) }
        case "get_media_preview":
            return reference(result, idKey: "media_id").map { [$0] } ?? []
        case "manage_library", "list_directory":
            let items = [result] + (result["items"]?.array ?? []).map(\.object)
            return items.compactMap { reference($0, idKey: "media_id") }
        case "list_duplicate_candidates":
            return (result["items"]?.array ?? []).flatMap { group in
                let ids = group.object["media_ids"]?.array ?? []
                let titles = group.object["titles"]?.array ?? []
                return ids.enumerated().compactMap { index, value -> AssistantMediaReference? in
                    guard let id = value.integer, id > 0 else { return nil }
                    return AssistantMediaReference(id: id, title: index < titles.count ? titles[index].display : "媒体 #\(id)", kind: nil)
                }
            }
        default: return []
        }
    }

    private func reference(_ fields: [String: AssistantValue], idKey: String = "id") -> AssistantMediaReference? {
        guard let id = fields[idKey]?.integer, id > 0 else { return nil }
        let title = fields["title"]?.string ?? fields["name"]?.string ?? "媒体 #\(id)"
        return AssistantMediaReference(id: id, title: title, kind: fields["media_type"]?.string)
    }

    var imagePreview: AssistantImagePreview? {
        guard toolName == "get_media_preview",
              let id = result["media_id"]?.integer, id > 0,
              let type = result["media_type"]?.string, type == "image" || type == "manga" else { return nil }
        return AssistantImagePreview(mediaID: id, pageIndex: max(0, result["page_index"]?.integer ?? 0))
    }

    var summary: String? {
        if result["reason"]?.string == "tool_result_too_large" { return "工具结果超过显示上限。" }
        switch toolName {
        case "search_media":
            guard let total = result["total"]?.integer else { return nil }
            return "共匹配 \(total) 部，管家取回 \(media.count) 部"
        case "recommend_media":
            return result["basis"]?.string
        case "get_media_preview":
            return imagePreview == nil ? result["notice"]?.string : nil
        default: return nil
        }
    }

    var details: [String: AssistantValue] {
        if result["reason"]?.string == "tool_result_too_large" { return [:] }
        if ["search_media", "recommend_media", "get_media_detail", "get_media_preview"].contains(toolName) { return [:] }
        if toolName.hasPrefix("propose_") { return [:] }
        return result
    }

    var label: String {
        [
            "get_library_stats": "媒体库统计", "list_duplicate_candidates": "重复媒体候选",
            "list_tags": "标签", "list_folders": "媒体库目录", "list_creators": "创作者",
            "get_creator_detail": "创作者详情", "list_tasks": "任务列表", "get_task_detail": "任务详情",
            "get_project_status": "服务器状态", "get_project_settings": "服务器设置",
            "list_directory": "目录内容", "read_text": "文件内容", "read_logs": "日志", "manage_library": "执行结果"
        ][toolName] ?? toolName
    }
}

private struct AssistantMediaReference: Identifiable {
    let id: Int
    let title: String
    let kind: String?
}

private struct AssistantProposal: Decodable, Identifiable, Hashable {
    let id: String
    let kind: String
    let targetLabel: String
    let sessionTitle: String
    let state: String
    let reason: String
    let impactCount: Int
    let reversibility: String
    let expiresAt: String
    let payloadHash: String
    let before: [String: AssistantValue]
    let after: [String: AssistantValue]
    let result: AssistantActionResult?

    var kindLabel: String {
        [
            "media_update": "修改媒体资料", "media_batch_update": "批量修改资料", "tag_rename": "标签改名",
            "tag_merge": "合并标签", "scan": "扫描目录", "maintenance": "维护任务", "file_move": "文件改名或移动"
        ][kind] ?? kind
    }

    var visibleState: String {
        guard state == "pending" else { return state }
        return assistantExpiry(expiresAt).map { $0 > Date() } == true ? "pending" : "expired"
    }

    var completePreview: Bool {
        guard kind == "media_update", before["tags_truncated"]?.boolean == true || after["tags_truncated"]?.boolean == true
        else { return true }
        return after["add_tags"]?.array != nil && after["remove_tags"]?.array != nil
    }
}

private struct AssistantActionResult: Decodable, Hashable {
    let state: String
    let items: [[String: AssistantValue]]
    let mediaId: Int?
    let jobId: String?
    let job: AssistantJob?
}

private struct AssistantJob: Decodable, Hashable {
    let jobId: String
    let status: String
    let progress: Double?
    let message: String?
    let finishedAt: String?

    var terminal: Bool {
        finishedAt != nil || ["completed", "failed", "interrupted", "canceled", "needs_recovery"].contains(status)
    }
}

private struct AssistantProposalDetail: View {
    let api: API
    let didChange: () async -> Void
    @State private var proposal: AssistantProposal
    @State private var action: AssistantActionResult?
    @State private var targets: [[String: AssistantValue]] = []
    @State private var loadedTargets = false
    @State private var targetPage = 1
    @State private var targetPageCount = 1
    @State private var targetTotalIsKnown = true
    @State private var targetsLoading = false
    @State private var targetProblem: String?
    @State private var problem: String?
    @State private var jobProblem: String?
    @State private var confirm = false
    @State private var busy = false
    @State private var stale = false
    @State private var job: AssistantJob?
    @State private var jobId: String?

    init(api: API, proposal: AssistantProposal, didChange: @escaping () async -> Void) {
        self.api = api
        self.didChange = didChange
        _proposal = State(initialValue: proposal)
        _action = State(initialValue: proposal.result)
        _job = State(initialValue: proposal.result?.job)
        _jobId = State(initialValue: proposal.result?.jobId ?? proposal.result?.job?.jobId)
    }

    private var visibleState: String { action?.state ?? (stale ? "stale" : proposal.visibleState) }
    private var pending: Bool { visibleState == "pending" }
    private var readyToConfirm: Bool {
        pending && loadedTargets && !busy && proposal.completePreview && proposal.payloadHash.count == 64
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        AssistantStatusBadge(state: visibleState)
                        Text(proposal.targetLabel).font(.title2.weight(.semibold))
                        if !proposal.reason.isEmpty { Text(proposal.reason).foregroundStyle(.secondary) }
                    }
                    LabeledContent("影响范围", value: "\(proposal.impactCount) 项")
                    LabeledContent("可逆性", value: proposal.reversibility)
                    if pending { LabeledContent("有效期至", value: adminDate(proposal.expiresAt)) }
                } header: {
                    Text(proposal.kindLabel)
                }
                if !proposal.before.isEmpty {
                    Section("变更前") { AssistantFields(fields: proposal.before) }
                }
                if !proposal.after.isEmpty {
                    Section("变更后") { AssistantFields(fields: proposal.after) }
                }
                affectedTargets
                decisionSection
                if action != nil || jobId != nil { resultSection }
            }
            .onChange(of: targetPage) { _, _ in proxy.scrollTo("assistant-targets-top", anchor: .top) }
        }
        .navigationTitle("操作建议")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadTargets() }
        .task(id: jobId) { await pollJob() }
        .alert("批准执行此操作？", isPresented: $confirm) {
            Button("批准执行") { Task { await respond(approve: true) } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("\(proposal.kindLabel)将影响 \(proposal.impactCount) 项。服务器将按上面显示的变更执行。")
        }
    }

    private var affectedTargets: some View {
        Section {
            if targetsLoading && targets.isEmpty { ProgressView("正在读取影响对象") }
            if targets.isEmpty && loadedTargets {
                Text("服务器未列出独立对象。").foregroundStyle(.secondary)
            }
            ForEach(targets.indices, id: \.self) { index in
                let target = targets[index]
                let kind = target["type"]?.string
                let title = target["label"]?.string ?? (kind ?? "影响对象")
                if kind == "media", let id = target["id"]?.integer, id > 0 {
                    NavigationLink(title) { MediaDetail(id: id) }
                } else {
                    Text(title)
                }
                if target["before"] != nil || target["after"] != nil {
                    DisclosureGroup("关联变更") {
                        AssistantFields(fields: target.filter { ["before", "after"].contains($0.key) })
                    }
                }
            }
            if targetPageCount > 1 {
                PaginationBar(currentPage: targetPage, totalPages: targetPageCount,
                              totalIsKnown: targetTotalIsKnown, busy: targetsLoading) { page in
                    Task { await loadTargets(page: page) }
                }
            }
            if let targetProblem {
                Text(targetProblem).foregroundStyle(.red).font(.footnote)
                Button("重新读取影响对象") { Task { await loadTargets() } }.disabled(targetsLoading)
            }
        } header: {
            Text("影响对象").id("assistant-targets-top")
        }
    }

    @ViewBuilder
    private var decisionSection: some View {
        if pending || busy || problem != nil {
            Section("审批") {
                if busy { ProgressView("正在提交审批") }
                else if pending {
                    if !proposal.completePreview {
                        Text("标签变更预览不完整，请重新生成建议。").font(.footnote).foregroundStyle(.secondary)
                    }
                    Button("批准执行", systemImage: "checkmark.shield") { confirm = true }
                        .disabled(!readyToConfirm)
                        .accessibilityIdentifier("assistant-proposal-confirm-\(proposal.id)")
                    Button("拒绝", systemImage: "xmark", role: .destructive) { Task { await respond(approve: false) } }
                        .accessibilityIdentifier("assistant-proposal-reject-\(proposal.id)")
                }
                if let problem { Text(problem).foregroundStyle(.red).font(.footnote) }
            }
        }
    }

    private var resultSection: some View {
        Section("执行结果") {
            if let action {
                AssistantStatusBadge(state: action.state)
                if let id = action.mediaId { NavigationLink("查看媒体 #\(id)") { MediaDetail(id: id) } }
                ForEach(action.items.indices, id: \.self) { offset in
                    AssistantFields(fields: action.items[offset])
                }
            }
            if let job {
                LabeledContent("任务状态", value: jobStatus(job.status))
                if let progress = job.progress, !job.terminal {
                    ProgressView(value: min(1, max(0, progress)))
                } else if !job.terminal {
                    ProgressView()
                }
                if let message = job.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            } else if jobId != nil && jobProblem == nil {
                ProgressView("正在读取任务状态")
            }
            if let jobProblem { Text(jobProblem).font(.footnote).foregroundStyle(.red) }
        }
    }

    private func jobStatus(_ status: String) -> String {
        [
            "queued": "等待执行", "running": "正在执行", "completed": "执行完成", "failed": "执行失败",
            "interrupted": "执行中断", "needs_recovery": "需要恢复", "canceled": "已取消"
        ][status] ?? status
    }

    private func loadTargets(page requested: Int? = nil) async {
        guard !targetsLoading else { return }
        targetsLoading = true
        targetProblem = nil
        defer { targetsLoading = false }
        do {
            let (page, resolvedPage) = try await api.assistantListPage([String: AssistantValue].self,
                path: "assistant/proposals/\(proposal.id)/targets", page: requested ?? targetPage)
            try Task.checkCancellation()
            targets = page.items
            targetPage = resolvedPage
            targetPageCount = page.pageCount(from: resolvedPage)
            targetTotalIsKnown = page.totalIsKnown
            loadedTargets = true
        } catch where !Task.isCancelled {
            targetProblem = assistantError(error)
        } catch {}
    }

    private func respond(approve: Bool) async {
        guard !busy, pending, !approve || readyToConfirm else { return }
        busy = true
        defer { busy = false }
        problem = nil
        let path = "assistant/proposals/\(proposal.id)"
        do {
            if approve {
                let data = try await api.data("\(path)/confirm", method: "POST", body: ["payload_hash": proposal.payloadHash]).0
                let result = try api.decode(AssistantActionResult.self, data)
                action = result
                job = result.job
                jobId = result.jobId ?? result.job?.jobId
            } else {
                let data = try await api.data("\(path)/reject", method: "POST").0
                proposal = try api.decode(AssistantProposal.self, data)
            }
            await didChange()
        } catch {
            problem = assistantError(error)
            // Read back the current proposal if the server acted before the response was lost.
            if let latest = try? await api.get(AssistantProposal.self, path) {
                if latest.state != "pending" || latest.payloadHash == proposal.payloadHash { proposal = latest }
                if let result = latest.result {
                    action = result
                    job = result.job
                    jobId = result.jobId ?? result.job?.jobId
                }
                stale = latest.payloadHash != proposal.payloadHash
            }
            if ["assistant_proposal_consumed", "assistant_proposal_stale", "assistant_proposal_unavailable",
                "assistant_proposal_expired"].contains(error.localizedDescription) { stale = true }
            await didChange()
        }
    }

    private func pollJob() async {
        guard let id = jobId else { return }
        while !Task.isCancelled {
            do {
                let updated = try await api.get(AssistantJob.self, "assistant/jobs/\(id)")
                try Task.checkCancellation()
                job = updated
                jobProblem = nil
                if updated.terminal {
                    if let latest = try? await api.get(AssistantProposal.self, "assistant/proposals/\(proposal.id)"),
                       !Task.isCancelled {
                        proposal = latest
                        if let result = latest.result { action = result }
                    }
                    await didChange()
                    return
                }
            } catch where !Task.isCancelled {
                jobProblem = assistantError(error)
                if [403, 404].contains((error as? ServerError)?.status ?? 0) { return }
            } catch { return }
            try? await Task.sleep(for: .seconds(2))
        }
    }
}

private struct AssistantStatusBadge: View {
    let state: String

    private var title: String {
        [
            "pending": "待审批", "applied": "已执行", "queued": "已安排", "rejected": "已拒绝",
            "expired": "已过期", "stale": "已失效", "completed": "执行完成", "failed": "执行失败"
        ][state] ?? state
    }

    private var tint: Color {
        switch state {
        case "pending": .orange
        case "applied", "completed": .green
        case "queued": .heAccent
        case "rejected", "failed": .red
        default: .secondary
        }
    }

    var body: some View {
        Text(title).font(.caption.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(tint.opacity(0.12), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
    }
}

private struct AssistantFields: View {
    let fields: [String: AssistantValue]

    var body: some View {
        ForEach(fields.keys.sorted(), id: \.self) { key in
            if let value = fields[key] {
                VStack(alignment: .leading, spacing: 3) {
                    Text(assistantFieldLabel(key)).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Text(value.display).font(.footnote).textSelection(.enabled)
                }
                .padding(.vertical, 2)
            }
        }
    }
}

private func assistantFieldLabel(_ key: String) -> String {
    [
        "title": "标题", "artist": "作者", "view_status": "阅读或观看状态", "items": "清单",
        "media_id": "媒体编号", "source_path": "源路径", "destination_path": "目标路径",
        "file_count": "文件数", "path_changes": "关联路径变更", "fields": "资料", "before": "变更前", "after": "变更后",
        "affected_media_count": "影响媒体数", "affected_media_ids": "影响媒体编号", "source_tag": "原标签",
        "target_tag": "目标标签", "namespace": "分类", "name": "名称", "media_count": "媒体数", "media_ids": "媒体编号",
        "requested_media_ids": "本次复查媒体", "requested_count": "复查数量", "backup_name": "备份名称",
        "size_bytes": "大小（字节）", "rating": "评分", "favorite": "收藏", "source_url": "来源链接",
        "tags": "标签", "display_name": "目录", "status": "状态", "mode": "扫描范围",
        "add_tags": "新增标签", "remove_tags": "移除标签", "tags_truncated": "标签预览已截断",
        "folder_id": "目录编号", "scan_mode": "扫描范围", "action": "操作", "notice": "说明",
        "total": "总数", "favorite_count": "收藏数", "watched_count": "已看数", "by_type": "媒体类型分布",
        "summary": "摘要", "message": "说明", "text": "内容", "progress": "进度", "label": "名称"
    ][key] ?? key
}

private enum AssistantValue: Decodable, Hashable {
    case null, text(String), flag(Bool), number(Int), decimal(Double)
    case values([AssistantValue]), fields([String: AssistantValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(String.self) { self = .text(value) }
        else if let value = try? container.decode(Bool.self) { self = .flag(value) }
        else if let value = try? container.decode(Int.self) { self = .number(value) }
        else if let value = try? container.decode(Double.self) { self = .decimal(value) }
        else if let value = try? container.decode([AssistantValue].self) { self = .values(value) }
        else { self = .fields(try container.decode([String: AssistantValue].self)) }
    }

    var array: [AssistantValue]? {
        if case .values(let items) = self { return items }
        return nil
    }

    var object: [String: AssistantValue] {
        if case .fields(let items) = self { return items }
        return [:]
    }

    var integer: Int? {
        if case .number(let value) = self { return value }
        return nil
    }

    var boolean: Bool? {
        if case .flag(let value) = self { return value }
        return nil
    }

    var string: String? {
        if case .text(let value) = self { return value }
        return nil
    }

    var display: String {
        switch self {
        case .null: "空"
        case .text(let value): value
        case .flag(let value): value ? "是" : "否"
        case .number(let value): value.formatted()
        case .decimal(let value): value.formatted()
        case .values(let items): items.isEmpty ? "无" : items.map(\.display).joined(separator: "、")
        case .fields(let items):
            items.isEmpty ? "无" : items.keys.sorted().compactMap { key in
                items[key].map { "\(assistantFieldLabel(key))  \($0.display)" }
            }.joined(separator: "\n")
        }
    }
}

private func assistantExpiry(_ value: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    let zoned = value.range(of: "(Z|[+-]\\d{2}:\\d{2})$", options: .regularExpression) == nil ? value + "Z" : value
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: zoned) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: zoned)
}

private struct AssistantModelEditor: View {
    private struct Config: Decodable {
        struct Preset: Decodable, Identifiable {
            let id: String
            let label: String
        }
        let model: String
        let displayModel: String
        let baseUrl: String
        let keyConfigured: Bool
        let thinkingDisabled: Bool
        let presets: [Preset]
    }

    @Environment(\.dismiss) private var dismiss
    let api: API
    @State private var config: Config?
    @State private var name = ""
    @State private var model = ""
    @State private var address = ""
    @State private var key = ""
    @State private var thinkingDisabled = false
    @State private var saving = false
    @State private var problem: String?
    @State private var feedback: String?

    var body: some View {
        NavigationStack {
            Form {
                if let config {
                    if !config.presets.isEmpty {
                        Section {
                            Menu("使用模型预设") {
                                ForEach(config.presets) { preset in
                                    Button(preset.label) { Task { await save(["preset_id": preset.id]) } }
                                }
                            }
                        }
                    }
                    Section("当前模型") {
                        TextField("显示名称", text: $name)
                        TextField("模型 ID", text: $model)
                        TextField("HTTPS 接口地址", text: $address).keyboardType(.URL)
                        LabeledContent("API Key", value: config.keyConfigured ? "已配置" : "未配置")
                        SecureField("API Key（留空保留现有密钥）", text: $key)
                        Toggle("关闭模型思考模式", isOn: $thinkingDisabled)
                    }
                } else if problem == nil {
                    ProgressView("正在读取模型配置")
                }
                if let problem {
                    Text(problem).foregroundStyle(.red)
                    if config == nil { Button("重试") { Task { await load() } } }
                }
                if let feedback { Text(feedback).foregroundStyle(.secondary) }
            }
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .navigationTitle("助手模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() }
                    else { Button("保存") { Task { await saveCustom() } }.disabled(config == nil) }
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        do {
            assign(try await api.get(Config.self, "assistant/model"))
            problem = nil
        } catch where !Task.isCancelled {
            problem = assistantError(error)
        } catch {}
    }

    private func saveCustom() async {
        var fields: [String: Any] = [
            "model": model.trimmingCharacters(in: .whitespacesAndNewlines),
            "display_model": name.trimmingCharacters(in: .whitespacesAndNewlines),
            "base_url": address.trimmingCharacters(in: .whitespacesAndNewlines),
            "thinking_disabled": thinkingDisabled
        ]
        let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !secret.isEmpty { fields["api_key"] = secret }
        await save(fields)
    }

    private func save(_ fields: [String: Any]) async {
        guard !saving else { return }
        saving = true
        problem = nil
        feedback = nil
        defer { saving = false }
        do {
            let data = try await api.data("assistant/model", method: "PUT", body: fields).0
            assign(try api.decode(Config.self, data))
            feedback = "模型配置已保存。"
        } catch {
            problem = assistantError(error)
        }
    }

    private func assign(_ value: Config) {
        config = value
        model = value.model
        name = value.displayModel
        address = value.baseUrl
        thinkingDisabled = value.thinkingDisabled
        key = ""
    }
}
