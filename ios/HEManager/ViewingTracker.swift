import Foundation

/// One cumulative visit per open player. The server handles merging and user identity.
@MainActor
final class ViewingTracker {
    private struct Policy: Decodable {
        let videoSeconds, videoPercent, mangaSeconds, mangaPages, idleSeconds, mergeMinutes: Int
    }
    private struct Settings: Decodable { let rules: Policy }
    private struct Result: Decodable { let accepted: Bool }

    private let api: API
    private let path: String
    private let manga: Bool
    private var rules: Policy?
    private var loading = false
    private var retryAt: TimeInterval = 0
    private var nextLoad: TimeInterval = 0
    private var visit = UUID()
    private var active = 0.0
    private var sent = 0
    private var completed = false
    private var lastActive: TimeInterval?
    private var previousTick: TimeInterval?
    private var position: Double?
    private var duration = 0.0
    private var total = 0
    private var seen = Set<Int>()
    private var visible: Int?
    private var interaction: TimeInterval = 0
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(api: API, id: Int, manga: Bool) {
        self.api = api
        self.path = "stats/viewing/\(id)"
        self.manga = manga
        loadRules()
    }

    private func loadRules() {
        guard rules == nil, !loading, now >= nextLoad else { return }
        loading = true
        Task {
            defer { loading = false }
            do {
                rules = try await api.get(Settings.self, path).rules
                flush(force: true)
            } catch { nextLoad = now + 15 }
        }
    }

    func interrupt() {
        position = nil
        previousTick = nil
        flush(force: true)
    }

    func interact() { interaction = now }

    func video(seconds: Double, length: Double, rate: Double) {
        loadRules()
        let time = now
        defer { previousTick = time; position = seconds }
        guard let previousTick, let position, rate > 0 else { return }
        let elapsed = time - previousTick
        let played = (seconds - position) / rate
        guard elapsed > 0, elapsed <= 2, played > 0, played <= elapsed + 0.18 else { return }
        duration = length
        let threshold = length * 0.95
        add(time, min(elapsed, played), end: position < threshold && seconds >= threshold)
    }

    func page(_ index: Int?, count: Int) {
        loadRules()
        let time = now
        defer { previousTick = time; visible = index }
        if index != nil && visible != index { interact() }
        guard let index, index >= 0, index < count, visible != nil, let previousTick,
              time - interaction <= Double(rules?.idleSeconds ?? 180) else { return }
        let elapsed = time - previousTick
        guard elapsed > 0 && elapsed <= 2 else { return }
        total = count
        add(time, elapsed, end: index == count - 1, page: index)
    }

    private func add(_ time: Double, _ credit: Double, end: Bool, page: Int? = nil) {
        if let lastActive, time - lastActive > Double(rules?.mergeMinutes ?? 30) * 60 {
            flush(force: true)
            visit = UUID()
            active = 0
            sent = 0
            retryAt = 0
            completed = false
            seen.removeAll()
        }
        lastActive = time
        if let page { seen.insert(page) }
        active += credit
        let justFinished = end && !completed
        completed = completed || end
        flush(force: justFinished)
    }

    private func flush(force: Bool) {
        guard let rules else { return }
        let ms = Int(active * 1000)
        guard ms > sent, force || (now >= retryAt && (sent == 0 || ms - sent >= 15000)) else { return }
        if manga {
            guard ms >= rules.mangaSeconds * 1000, seen.count >= min(total, rules.mangaPages) else { return }
        } else {
            let percent = duration > 0 ? duration * Double(rules.videoPercent) / 100 : .infinity
            guard ms >= Int((min(Double(rules.videoSeconds), percent) * 1000).rounded()) else { return }
        }
        let key = visit
        let body: [String: Any] = ["visit": key.uuidString, "active_ms": ms, "pages": seen.count,
                                   "duration": duration, "completed": completed]
        sent = ms
        // Keep the final request alive after the viewer closes. Never read a new account's token.
        Task {
            do {
                let data = try await api.data(path, method: "POST", body: body).0
                if try api.decode(Result.self, data).accepted { return }
            } catch { /* Retry the cumulative value on the next heartbeat. */ }
            if key == visit && sent == ms {
                sent = 0
                retryAt = now + 5
            }
        }
    }
}
