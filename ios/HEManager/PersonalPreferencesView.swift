import Charts
import SwiftUI

private struct PersonalSnapshot: Decodable {
    struct Day: Decodable {
        let day: String
        let video, manga: Double
    }
    struct Topic: Decodable {
        let name: String
        let seconds: Double
        let works, views: Int
    }
    struct Work: Decodable {
        let id: Int
        let title: String
        let fileSize: Int64?
        let totalSeconds: Double?
        let viewCount, watchDays: Int?
        let mediaType, changedAt, completedAt, lastWatchedAt: String?
        let previous, value: Int?
    }
    let views, works, completions, idleCount: Int
    let idleBytes: Int64
    let trend: [Day]
    let tags, authors: [Topic]
    let favorites, ratings, finished, worth, idle, repeatWorks: [Work]

    enum CodingKeys: String, CodingKey {
        case views, works, completions, idleCount, idleBytes, trend, tags, authors
        case favorites, ratings, finished, worth, idle
        case repeatWorks = "repeat"
    }
}

struct PersonalPreferencesView: View {
    @EnvironmentObject private var shelf: Shelf
    let onOpenLibrary: ((Filter) -> Void)?
    @State private var days = 30
    @State private var data: PersonalSnapshot?
    @State private var error: String?
    @State private var refreshID = UUID()
    @State private var selected: String?
    @State private var history = "收藏"

    var body: some View {
        List {
            Picker("统计时间范围", selection: $days) {
                ForEach([7, 30, 90], id: \.self) { n in Text("\(n) 天").tag(n) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            if let error {
                RetryView(message: error) { Task { await fetch() } }
            } else if let data {
                trend(data)
                recent(data)
                topics("偏好标签", data.tags, isTag: true)
                topics("常看作者", data.authors, isTag: false)
                ranking("反复观看", data.repeatWorks, note: "近 \(days) 天至少看过 2 次")
                ranking("值得收藏", data.worth, note: WorthView.explanation, showWorthLink: true)
                ranking("长期闲置", data.idle, note: "入库满 90 天，近 90 天无有效观看 · \(data.idleCount) 部 · \(size(data.idleBytes))", idle: true)
                Text("仅统计视频和漫画。启用前的观看无法补录，闲置作品仅供参考。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                ProgressView("加载个人偏好")
            }
        }
        .accessibilityIdentifier("personal-preferences")
        .navigationTitle("个人偏好")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: days) { data = nil; selected = nil; await fetch() }
        .refreshable { await fetch() }
    }

    @MainActor private func fetch() async {
        let id = UUID()
        refreshID = id
        error = nil
        do {
            let result = try await shelf.api.get(PersonalSnapshot.self, "stats/preferences",
                                                 query: [.init(name: "days", value: String(days))])
            if !Task.isCancelled && id == refreshID { data = result }
        } catch {
            if !Task.isCancelled && id == refreshID { self.error = error.localizedDescription }
        }
    }

    private func duration(_ seconds: Double) -> String {
        let m = Int(seconds) / 60
        if m == 0 { return "\(Int(seconds.rounded())) 秒" }
        return m >= 60 ? "\(m / 60) 小时 \(m % 60) 分" : "\(m) 分"
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func when(_ value: String?) -> String {
        guard let value else { return "暂无有效记录" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        guard let date = formatter.date(from: String(value.prefix(19))) else { return "" }
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "MM/dd HH:mm"
        return formatter.string(from: date)
    }

    private func trend(_ snapshot: PersonalSnapshot) -> some View {
        let video = snapshot.trend.reduce(0) { $0 + $1.video }
        let manga = snapshot.trend.reduce(0) { $0 + $1.manga }
        let point = snapshot.trend.first { $0.day == selected }
        let percent = Int((100 * Double(snapshot.completions) / Double(max(1, snapshot.views))).rounded())
        return Section {
            LabeledContent("观看时长", value: duration(video + manga))
            LabeledContent("有效观看", value: "\(snapshot.works) 部 · \(snapshot.views) 次")
            LabeledContent("完成率", value: snapshot.views > 0 ? "\(percent)% · 看完 \(snapshot.completions) 次" : "—")
            if snapshot.views > 0 {
                VStack(alignment: .leading, spacing: 10) {
                    Text("\(point?.day ?? "期间合计")　视频 \(duration(point?.video ?? video)) · 漫画 \(duration(point?.manga ?? manga))")
                        .font(.caption).monospacedDigit()
                    Chart(snapshot.trend, id: \.day) { day in
                        BarMark(x: .value("日期", day.day), y: .value("分钟", day.video / 60))
                            .foregroundStyle(by: .value("类型", "视频"))
                        BarMark(x: .value("日期", day.day), y: .value("分钟", day.manga / 60))
                            .foregroundStyle(by: .value("类型", "漫画"))
                    }
                    .chartXSelection(value: $selected)
                    .chartForegroundStyleScale(["视频": Color.indigo, "漫画": Color.teal])
                    .chartXAxis(.hidden)
                    .chartYAxisLabel("分钟")
                    .frame(height: 165)
                    HStack { Text(snapshot.trend.first?.day ?? ""); Spacer(); Text("今天") }
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("这段时间还没有有效观看记录").foregroundStyle(.secondary)
            }
        } header: { Text("观看趋势") } footer: {
            Text("按北京时间统计。有效观看中视频播放跨过 95% 或漫画读到末页计为看完。")
        }
    }

    private func recent(_ snapshot: PersonalSnapshot) -> some View {
        let records = history == "收藏" ? snapshot.favorites : history == "评分" ? snapshot.ratings : snapshot.finished
        return Section {
            Picker("记录类型", selection: $history) {
                ForEach(["收藏", "评分", "看完"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented)
            if records.isEmpty { Text("这段时间暂无此类记录").foregroundStyle(.secondary) }
            ForEach(records.indices, id: \.self) { index in
                let row = records[index]
                work(row, note: action(row) + " · " + when(row.changedAt ?? row.completedAt))
            }
        } header: { Text("最近记录") } footer: { Text("仅显示启用后本账号的最近 5 条记录。") }
    }

    private func action(_ row: PersonalSnapshot.Work) -> String {
        if history == "看完" { return row.mediaType == "video" ? "看完视频" : "读完漫画" }
        if history == "收藏" { return row.value == 1 ? "加入收藏" : "取消收藏" }
        let old = row.previous ?? 0
        let value = row.value ?? 0
        return (old > 0 ? "\(old) 星 → " : "") + (value > 0 ? "\(value) 星" : "取消评分")
    }

    private func topics(_ title: String, _ rows: [PersonalSnapshot.Topic], isTag: Bool) -> some View {
        Section(title) {
            if rows.isEmpty { Text("暂无可统计的记录").foregroundStyle(.secondary) }
            ForEach(rows, id: \.name) { row in
                Button {
                    var filter = Filter()
                    if isTag { filter.include = [row.name] } else { filter.search = row.name }
                    onOpenLibrary?(filter)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(row.name).font(.body).lineLimit(2)
                        Text("\(row.works) 部 · \(row.views) 次 · \(duration(row.seconds))")
                            .font(.caption).foregroundStyle(.secondary)
                        ProgressView(value: row.seconds, total: max(1, rows.first?.seconds ?? 1))
                    }
                }.buttonStyle(.plain).disabled(onOpenLibrary == nil)
            }
        }
    }

    private func ranking(_ title: String, _ rows: [PersonalSnapshot.Work], note: String, idle: Bool = false, showWorthLink: Bool = false) -> some View {
        Section {
            if rows.isEmpty { Text("暂无符合条件的作品").foregroundStyle(.secondary) }
            ForEach(rows, id: \.id) { row in
                work(row, note: idle ? "\(size(row.fileSize ?? 0)) · \(when(row.lastWatchedAt))" :
                        "\(row.viewCount ?? 0) 次 · \(row.watchDays ?? 0) 天 · \(duration(row.totalSeconds ?? 0))")
            }
            if showWorthLink {
                NavigationLink("查看全部值得收藏的作品") { WorthView() }
            }
        } header: { Text(title) } footer: { Text(note) }
    }

    private func work(_ row: PersonalSnapshot.Work, note: String) -> some View {
        NavigationLink {
            MediaDetail(id: row.id)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title).lineLimit(2)
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
