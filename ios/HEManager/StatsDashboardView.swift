import Charts
import SwiftUI

private struct DashboardOverview: Decodable {
    let total: Int
    let byType: [String: Int]
    let byTypeSize: [String: Int64]
    let viewStatus: [String: Int]
    let favorites: Int
    let rated: Int
    let missing: Int
    let totalSizeBytes: Int64
    let totalDurationSeconds: Int
    let averageRating: Double
}

private struct DashboardDistribution: Decodable {
    struct Month: Decodable, Identifiable {
        let month: String
        let added: Int
        let cumulative: Int
        var id: String { month }
    }

    let ratingHistogram: [String: Int]
    let bySource: [String: Int]
    let growth: [Month]
}

private struct DashboardActivity: Decodable {
    struct Day: Decodable {
        let date: String
        let count: Int
    }

    let days: Int
    let fromDate: String
    let toDate: String
    let max: Int
    let total: Int
    let buckets: [Day]
    let byType: [String: [Day]]
}

private struct DashboardAttention: Decodable {
    struct Work: Decodable, Identifiable {
        let id: Int
        let title: String
        let coverPath: String?
        let mediaType: String
        let rating: Int
        let viewStatus: String?
        let lastOpenedAt: String?
    }

    let staleDays: Int
    let dusty: [Work]
    let unrated: [Work]
}

private struct DashboardHighlights: Decodable {
    struct Tag: Decodable, Identifiable {
        let name: String
        let namespace: String
        let count: Int
        var id: String { namespace + ":" + name }
    }

    struct Creator: Decodable, Identifiable {
        let key: String
        let kind: String
        let screenName: String?
        let displayName: String
        let mediaCount: Int
        let coverPath: String?
        var id: String { key }
    }

    struct Video: Decodable, Identifiable {
        let id: Int
        let title: String
        let coverPath: String?
        let duration: Int
        let rating: Int
        let fileSize: Int64
        let lastOpenedAt: String?
    }

    let limit: Int
    let topTags: [Tag]
    let topCreators: [Creator]
    let topVideos: [Video]
}

private struct DashboardSnapshot {
    let overview: DashboardOverview
    let distribution: DashboardDistribution
    let activity: DashboardActivity
    let attention: DashboardAttention
    let highlights: DashboardHighlights

    static func load(from api: API) async throws -> Self {
        async let overview = api.get(DashboardOverview.self, "stats/overview")
        async let distribution = api.get(DashboardDistribution.self, "stats/distribution")
        async let activity = api.get(DashboardActivity.self, "stats/activity", query: [.init(name: "days", value: "365")])
        async let attention = api.get(DashboardAttention.self, "stats/attention")
        async let highlights = api.get(DashboardHighlights.self, "stats/highlights", query: [.init(name: "limit", value: "10")])
        return try await Self(overview: overview, distribution: distribution, activity: activity, attention: attention, highlights: highlights)
    }
}

struct StatsDashboardView: View {
    var onOpenLibrary: ((Filter) -> Void)? = nil

    @EnvironmentObject private var shelf: Shelf
    @State private var snapshot: DashboardSnapshot?
    @State private var message: String?
    @State private var reload = 0
    @State private var loading = false

    var body: some View {
        List {
            NavigationLink {
                PersonalPreferencesView(onOpenLibrary: onOpenLibrary)
            } label: {
                Label("个人偏好", systemImage: "chart.bar.xaxis")
            }
            .accessibilityIdentifier("stats-preferences")
            if let message {
                RetryView(message: message) { reload += 1 }
            }
            if let snapshot {
                overview(snapshot.overview)
                assetStructure(snapshot.overview, distribution: snapshot.distribution, attention: snapshot.attention)
                Section("入库趋势") {
                    DashboardGrowthChart(months: snapshot.distribution.growth)
                }
                Section {
                    DashboardHeatmap(activity: snapshot.activity)
                } header: {
                    Text("年度活动热力图").accessibilityIdentifier("stats-section-activity")
                }
                highlights(snapshot.highlights)
                attention(snapshot.attention, overview: snapshot.overview)
            } else if message == nil {
                ProgressView("加载统计")
                    .frame(maxWidth: .infinity)
            }
        }
        .accessibilityIdentifier("stats-dashboard-view")
        .navigationTitle("数据看板")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: reload) { await fetch() }
        .refreshable { await fetch() }
    }

    private func overview(_ data: DashboardOverview) -> some View {
        Section {
            LibraryBanner(title: "\(data.total.formatted()) 部作品",
                          subtitle: ByteCountFormatter.string(fromByteCount: data.totalSizeBytes, countStyle: .file),
                          emblem: "chart.bar.fill")
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            LabeledContent("收藏", value: data.favorites.formatted())
                .monospacedDigit()
            if data.totalDurationSeconds > 0 {
                LabeledContent("视频总时长", value: formatDuration(data.totalDurationSeconds))
                    .monospacedDigit()
            }
            if data.rated > 0 {
                LabeledContent("已评分", value: "\(data.rated.formatted()) 部 · 均分 \(String(format: "%.2f", data.averageRating))")
                    .monospacedDigit()
            }
            ForEach([Viewing.unviewed, .viewing, .viewed], id: \.self) { status in
                drillRow(status.label, value: data.viewStatus[status.rawValue, default: 0].formatted(),
                         key: status.rawValue, filter: Filter(viewing: status))
            }
        }
    }

    @ViewBuilder
    private func assetStructure(_ data: DashboardOverview, distribution: DashboardDistribution,
                                attention: DashboardAttention) -> some View {
        Section {
            ForEach(MediaKind.allCases, id: \.self) { kind in
                let count = data.byType[kind.rawValue, default: 0]
                let bytes = data.byTypeSize[kind.rawValue, default: 0]
                drill(key: kind.rawValue, filter: Filter(kind: kind)) {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent {
                            Text("\(count.formatted()) 部 · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                                .monospacedDigit()
                        } label: {
                            Label(kind.label, systemImage: kind.icon)
                        }
                        ProgressView(value: Double(count), total: Double(max(1, data.total)))
                            .tint(kind.ink)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 3)
                }
            }
        } header: {
            Text("资产结构").accessibilityIdentifier("stats-section-types")
        }

        Section {
            let maxRatingCount = max(1, distribution.ratingHistogram.values.max() ?? 1)
            ForEach(Array((1...5).reversed()), id: \.self) { stars in
                let count = distribution.ratingHistogram[String(stars), default: 0]
                drill(key: "rating-\(stars)", filter: Filter(minRating: stars, sort: .rating)) {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("\(stars) 星", value: count.formatted()).monospacedDigit()
                        ProgressView(value: Double(count), total: Double(maxRatingCount))
                            .tint(.orange)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 2)
                }
                .accessibilityHint("查看 \(stars) 星及以上的作品")
            }
            let unratedCount = distribution.ratingHistogram["0", default: 0]
            NavigationLink {
                DashboardAttentionWorks(title: "看过但尚未评分", works: attention.unrated)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("未评分", value: unratedCount.formatted())
                        .monospacedDigit()
                    ProgressView(value: Double(unratedCount), total: Double(maxRatingCount))
                        .tint(.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 2)
            }
            .accessibilityIdentifier("stats-drill-rating-0")
            .accessibilityHint("查看看过但尚未评分的待整理作品")
        } header: {
            Text("评分分布")
        } footer: {
            Text("星级行按最低评分打开媒体库。")
        }

        Section("来源分布") {
            if distribution.bySource.isEmpty { Text("暂无来源").foregroundStyle(.secondary) }
            ForEach(distribution.bySource.keys.sorted(by: { lhs, rhs in
                let counts = distribution.bySource
                return counts[lhs] == counts[rhs] ? lhs < rhs : counts[lhs, default: 0] > counts[rhs, default: 0]
            }), id: \.self) { key in
                drillRow(sourceName(key), value: distribution.bySource[key, default: 0].formatted(),
                         key: "source-\(key)", filter: Filter(source: key))
            }
        }
    }

    @ViewBuilder
    private func highlights(_ data: DashboardHighlights) -> some View {
        Section("热门标签") {
            if data.topTags.isEmpty { Text("暂无标签").foregroundStyle(.secondary) }
            ForEach(data.topTags) { tag in
                drillRow(tag.name, value: "\(tag.count.formatted()) 部", key: "tag-\(tag.name)",
                         filter: Filter(include: [tag.name]))
            }
        }
        Section("创作者排行") {
            if data.topCreators.isEmpty { Text("暂无创作者").foregroundStyle(.secondary) }
            ForEach(data.topCreators) { creator in
                HStack(spacing: 12) {
                    Cover(name: creator.coverPath, kind: nil)
                        .frame(width: 36, height: 36)
                        .clipShape(Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(creator.displayName)
                        if let handle = creator.screenName, !handle.isEmpty {
                            Text("@\(handle)").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text(creator.kind == "x" ? "X 创作者" : "漫画作者")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Text("\(creator.mediaCount.formatted()) 部").foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        if !data.topVideos.isEmpty {
            Section("最长视频") {
                ForEach(data.topVideos) { video in
                    Button { shelf.openMedia(ViewerLaunch(id: video.id)) } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(video.title).lineLimit(1)
                                Text(ByteCountFormatter.string(fromByteCount: video.fileSize, countStyle: .file))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            Spacer()
                            Text(video.duration.clockTime)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    .tint(.primary)
                }
            }
        }
    }

    private func attention(_ data: DashboardAttention, overview: DashboardOverview) -> some View {
        Section {
            drillRow("未看作品", value: overview.viewStatus["unviewed", default: 0].formatted(),
                     key: "attention-unviewed", filter: Filter(viewing: .unviewed))
            attentionRow("看过但尚未评分", key: "unrated", works: data.unrated)
            attentionRow("尘封高分（\(data.staleDays) 天）", key: "dusty", works: data.dusty,
                         libraryFilter: Filter(minRating: 4, sort: .rating))
            LabeledContent("文件缺失", value: overview.missing.formatted()).monospacedDigit()
        } header: {
            Text("待整理入口").accessibilityIdentifier("stats-section-attention")
        }
    }

    private func attentionRow(_ title: String, key: String, works: [DashboardAttention.Work],
                              libraryFilter: Filter? = nil) -> some View {
        NavigationLink {
            DashboardAttentionWorks(title: title, works: works,
                                    openLibrary: libraryFilter.flatMap { filter in
                                        onOpenLibrary.map { action in { action(filter) } }
                                    })
        } label: {
            LabeledContent(title, value: "\(works.count.formatted()) 部").monospacedDigit()
        }
        .accessibilityIdentifier("stats-drill-attention-\(key)")
    }

    private func drillRow(_ title: String, value: String, key: String, filter: Filter) -> some View {
        drill(key: key, filter: filter) {
            LabeledContent(title, value: value).monospacedDigit()
        }
    }

    @ViewBuilder
    private func drill<Label: View>(key: String, filter: Filter, @ViewBuilder label: () -> Label) -> some View {
        if let onOpenLibrary {
            Button {
                onOpenLibrary(filter)
            } label: {
                HStack(spacing: 10) {
                    label()
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("stats-drill-\(key)")
        } else {
            label().accessibilityIdentifier("stats-drill-\(key)")
        }
    }

    private func sourceName(_ key: String) -> String {
        switch key {
        case "local": "本地"
        case "x": "X"
        case "wnacg": "WNACG"
        case "asmr": "ASMR"
        default: key
        }
    }

    private func formatDuration(_ seconds: Int) -> String {
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        return hours > 0 ? "\(hours.formatted()) 小时 \(minutes) 分" : "\(minutes) 分"
    }

    private func fetch() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        message = nil
        do {
            let result = try await DashboardSnapshot.load(from: shelf.api)
            try Task.checkCancellation()
            snapshot = result
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }
}

private struct DashboardAttentionWorks: View {
    let title: String
    let works: [DashboardAttention.Work]
    var openLibrary: (() -> Void)? = nil

    var body: some View {
        List {
            ForEach(works) { work in
                NavigationLink {
                    MediaDetail(id: work.id)
                } label: {
                    let kind = MediaKind(rawValue: work.mediaType)
                    HStack(spacing: 12) {
                        Cover(name: work.coverPath, kind: kind)
                            .frame(width: 36, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.badge, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(work.title).lineLimit(2)
                            Text("\(work.rating > 0 ? "\(work.rating) 星" : "未评分") · \(relativeOpened(work.lastOpenedAt))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let openLibrary {
                Button("查看全部 4 星及以上作品", action: openLibrary)
                    .accessibilityIdentifier("stats-drill-attention-high-rated")
            }
        }
        .overlay {
            if works.isEmpty && openLibrary == nil {
                ContentUnavailableView("暂无待整理作品", systemImage: "checkmark.circle")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func relativeOpened(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "从未打开" }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = iso.date(from: raw)
            ?? ISO8601DateFormatter().date(from: raw)
            ?? naiveUTCDate(raw)
        guard let date else { return String(raw.prefix(10)) }
        let days = max(0, Int(Date().timeIntervalSince(date) / 86_400))
        if days == 0 { return "今天" }
        if days == 1 { return "昨天" }
        if days < 30 { return "\(days) 天前" }
        if days < 365 { return "\(days / 30) 个月前" }
        return "\(days / 365) 年前"
    }

    private func naiveUTCDate(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for pattern in ["yyyy-MM-dd'T'HH:mm:ss.SSSSSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss"] {
            formatter.dateFormat = pattern
            if let parsed = formatter.date(from: raw) { return parsed }
        }
        return nil
    }
}

private struct DashboardGrowthChart: View {
    let months: [DashboardDistribution.Month]
    @State private var cumulative = false

    var body: some View {
        if months.isEmpty {
            Text("暂无入库记录").foregroundStyle(.secondary)
        } else {
            let recent = Array(months.suffix(12))
            let peak = months.max { $0.added < $1.added }
            let latest = months.last
            VStack(alignment: .leading, spacing: 12) {
                if let peak, let latest {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("最高单月").font(.caption).foregroundStyle(.secondary)
                            Text("\(peak.month) · +\(peak.added.formatted())").font(.subheadline.weight(.medium)).monospacedDigit()
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("最新月份").font(.caption).foregroundStyle(.secondary)
                            Text("\(latest.month) · +\(latest.added.formatted())").font(.subheadline.weight(.medium)).monospacedDigit()
                        }
                    }
                }
                Picker("趋势", selection: $cumulative) {
                    Text("每月新增").tag(false)
                    Text("累计入库").tag(true)
                }
                .pickerStyle(.segmented)
                Chart(recent) { point in
                    if cumulative {
                        AreaMark(x: .value("月份", point.month), y: .value("累计", point.cumulative))
                            .foregroundStyle(Color.heAccent.opacity(0.24))
                        LineMark(x: .value("月份", point.month), y: .value("累计", point.cumulative))
                            .foregroundStyle(Color.heAccent)
                        PointMark(x: .value("月份", point.month), y: .value("累计", point.cumulative))
                            .foregroundStyle(Color.heAccent)
                    } else {
                        BarMark(x: .value("月份", point.month), y: .value("新增", point.added))
                            .foregroundStyle(Color.heAccent)
                            .cornerRadius(3)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: recent.enumerated().compactMap { index, point in
                        (recent.count - 1 - index).isMultiple(of: 3) ? point.month : nil
                    }) { _ in
                        AxisValueLabel()
                    }
                }
                .frame(height: 154)
            }
            .padding(.vertical, 6)
        }
    }
}

private struct DashboardHeatmap: View {
    let activity: DashboardActivity
    @State private var kind: MediaKind?
    private let step: CGFloat = 11

    private var days: [DashboardActivity.Day] {
        guard let kind else { return activity.buckets }
        return activity.byType[kind.rawValue, default: []]
    }

    var body: some View {
        let calendar = utcCalendar
        let format = dayFormatter(calendar)
        let peak = days.max { $0.count < $1.count }
        let peakCount = kind == nil ? activity.max : peak?.count ?? 0
        let total = kind == nil ? activity.total : days.reduce(0) { $0 + $1.count }
        let activeDays = days.filter { $0.count > 0 }.count
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("活跃天数", value: "\(activeDays.formatted()) 天")
            LabeledContent("最近打开过的作品", value: "\(total.formatted()) 部")
            if let peak {
                LabeledContent("最活跃日", value: "\(peak.date) · \(peak.count.formatted()) 部")
            }

            if let start = format.date(from: activity.fromDate), let end = format.date(from: activity.toDate) {
                let interval = calendar.dateComponents([.day], from: start, to: end).day ?? 0
                let weekday = (calendar.component(.weekday, from: start) + 5) % 7
                let counts = Dictionary(days.map { ($0.date, $0.count) }, uniquingKeysWith: +)
                let cells = (0...max(0, interval)).compactMap { index -> Cell? in
                    guard let date = calendar.date(byAdding: .day, value: index, to: start) else { return nil }
                    return Cell(index: index + weekday, month: calendar.component(.month, from: date),
                                startsMonth: index == 0 || calendar.component(.day, from: date) == 1,
                                count: counts[format.string(from: date), default: 0])
                }
                plot(cells, peak: peakCount)
                    .accessibilityLabel("\(activity.fromDate) 至 \(activity.toDate) 的年度活动")
                    .accessibilityValue("\(activeDays) 天有活动，峰值 \(peakCount) 部作品")
            }

            HStack(spacing: 4) {
                Text("少")
                ForEach(0...4, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(ink(level))
                        .frame(width: 9, height: 9)
                }
                Text("多")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)

            Picker("作品类型", selection: $kind) {
                Text("全部作品").tag(nil as MediaKind?)
                ForEach(MediaKind.allCases, id: \.self) { kind in
                    Text(kind.label).tag(Optional(kind))
                }
            }
        }
        .monospacedDigit()
        .padding(.vertical, 6)
    }

    private struct Cell {
        let index: Int
        let month: Int
        let startsMonth: Bool
        let count: Int
    }

    private func plot(_ cells: [Cell], peak: Int) -> some View {
        let columns = (cells.last?.index ?? 0) / 7 + 1
        return ScrollView(.horizontal) {
            Canvas { context, _ in
                var lastHeaderCol = -4
                for cell in cells {
                    let col = cell.index / 7
                    let x = CGFloat(col) * step
                    let y = CGFloat(cell.index % 7) * step + 17
                    if cell.startsMonth && col - lastHeaderCol >= 3 {
                        context.draw(Text("\(cell.month)月").font(.caption2).foregroundStyle(.secondary),
                                     at: CGPoint(x: x, y: 0), anchor: .topLeading)
                        lastHeaderCol = col
                    }
                    let level = cell.count == 0 ? 0 : min(4, Int(ceil(4 * Double(cell.count) / Double(max(1, peak)))))
                    let square = CGRect(x: x, y: y, width: step - 2, height: step - 2)
                    context.fill(Path(roundedRect: square, cornerRadius: 2), with: .color(ink(level)))
                }
            }
            .frame(width: CGFloat(columns) * step + 24, height: 17 + 7 * step)
        }
        .defaultScrollAnchor(.trailing)
        .accessibilityElement(children: .ignore)
    }

    private func ink(_ level: Int) -> Color {
        level == 0 ? HETheme.fill : .heAccent.opacity(Double(level) * 0.20 + 0.16)
    }

    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func dayFormatter(_ calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }
}
