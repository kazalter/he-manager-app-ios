import CryptoKit
import Foundation
import ImageIO
import UIKit

/// Pixel-size buckets for decoded cover thumbnails so scrolling grids never over-decode bitmaps.
enum CoverResolution: Int, CaseIterable, Sendable {
    case thumb = 240
    case compact = 380
    case grid = 520
    case hero = 760

    /// Larger cached resolutions can immediately satisfy smaller slots without a reload or flash.
    var reusableCacheOrder: [CoverResolution] {
        switch self {
        case .thumb: [.thumb, .compact, .grid, .hero]
        case .compact: [.compact, .grid, .hero]
        case .grid: [.grid, .hero]
        case .hero: [.hero]
        }
    }

    static func forGrid(list: Bool, columns: Int, wide: Bool) -> CoverResolution {
        if list { return .thumb }
        if wide || columns <= 1 { return .hero }
        if columns == 2 { return .grid }
        return .compact
    }
}

/// Decodes off the main thread into a display-ready bitmap.
/// `minWidth` keeps very tall pages (webtoon strips) sharp: the long-side limit grows until the
/// width reaches `minWidth` pixels, within a total pixel budget.
func decodedImage(_ data: Data, maxPixels: Int, minWidth: Int? = nil) async throws -> UIImage {
    try Task.checkCancellation()
    let work = Task.detached(priority: .userInitiated) { () throws -> UIImage in
        try Task.checkCancellation()
        return try decodeImageSync(data, maxPixels: maxPixels, minWidth: minWidth)
    }
    return try await withTaskCancellationHandler {
        try await work.value
    } onCancel: {
        work.cancel()
    }
}

private func decodeImageSync(_ data: Data, maxPixels: Int, minWidth: Int? = nil) throws -> UIImage {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
        throw ServerError("无法显示这张图片。")
    }
    var limit = maxPixels
    if let minWidth,
       let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
       var width = properties[kCGImagePropertyPixelWidth] as? Int,
       var height = properties[kCGImagePropertyPixelHeight] as? Int,
       width > 0, height > 0 {
        if let orientation = properties[kCGImagePropertyOrientation] as? Int, orientation >= 5 {
            swap(&width, &height)
        }
        if height > width, height > maxPixels {
            let budget = 8_000_000.0
            let aspect = Double(height) / Double(width)
            let wantedWidth = min(Double(width), Double(minWidth), (budget / aspect).squareRoot())
            limit = max(maxPixels, min(height, Int((wantedWidth * aspect).rounded(.up))))
        }
    }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: limit
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
        throw ServerError("无法显示这张图片。")
    }
    try Task.checkCancellation()
    let uiImage = UIImage(cgImage: cgImage)
    // Pre-decompress into a display-compatible GPU buffer off the main thread for thumbnails/covers.
    if limit <= 1024, let prepared = uiImage.preparingForDisplay() {
        return prepared
    }
    return uiImage
}

/// Async concurrency limiter so fast scrolling never saturates CPU cores with parallel decodes.
private actor ConcurrencyGate {
    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            active = max(0, active - 1)
        }
    }
}

/// Two-tier (L1 RAM + L2 Disk) cover pipeline with bounded concurrency, coalesced downloads,
/// off-main-thread GPU bitmap preparation, and proactive scroll prefetching.
final class CoverImagePipeline: @unchecked Sendable {
    let memoryCache: NSCache<NSString, UIImage>
    private let diskDirectory: URL
    private let worker: Worker

    init(memoryCache: NSCache<NSString, UIImage>, scopeKey: String) {
        self.memoryCache = memoryCache
        let cachesRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let digest = SHA256.hash(data: Data(scopeKey.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        self.diskDirectory = cachesRoot
            .appendingPathComponent("HEManagerCovers", isDirectory: true)
            .appendingPathComponent(digest, isDirectory: true)
        self.worker = Worker(memoryCache: memoryCache, diskDirectory: diskDirectory)
    }

    static func cacheKey(_ name: String, resolution: CoverResolution) -> NSString {
        "\(name)#\(resolution.rawValue)" as NSString
    }

    /// Synchronous L1 lookup safe to call directly during SwiftUI `body` evaluation.
    func cachedImage(for name: String, resolution: CoverResolution) -> UIImage? {
        for candidate in resolution.reusableCacheOrder {
            if let hit = memoryCache.object(forKey: Self.cacheKey(name, resolution: candidate)) {
                return hit
            }
        }
        return memoryCache.object(forKey: name as NSString)
    }

    func load(name: String, resolution: CoverResolution, api: API) async throws -> UIImage {
        if let hit = cachedImage(for: name, resolution: resolution) {
            return hit
        }
        return try await worker.load(name: name, resolution: resolution, api: api, isPrefetch: false)
    }

    func prefetch(names: [String], resolution: CoverResolution, api: API) {
        let missing = names.filter { cachedImage(for: $0, resolution: resolution) == nil }
        guard !missing.isEmpty else { return }
        Task(priority: .utility) { [worker] in
            await worker.prefetch(names: missing, resolution: resolution, api: api)
        }
    }

    func reset() {
        memoryCache.removeAllObjects()
        let dir = diskDirectory
        Task(priority: .utility) { [worker] in
            await worker.reset()
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private actor Worker {
        private let memoryCache: NSCache<NSString, UIImage>
        private let diskDirectory: URL
        private let loadGate = ConcurrencyGate(limit: 8)
        private let prefetchGate = ConcurrencyGate(limit: 2)
        private var inflight: [String: Task<UIImage, Error>] = [:]
        private var prefetchTasks: [String: Task<Void, Never>] = [:]
        private var writesSincePrune = 0
        private var directoryReady = false

        init(memoryCache: NSCache<NSString, UIImage>, diskDirectory: URL) {
            self.memoryCache = memoryCache
            self.diskDirectory = diskDirectory
        }

        func load(name: String, resolution: CoverResolution, api: API, isPrefetch: Bool) async throws -> UIImage {
            let key = CoverImagePipeline.cacheKey(name, resolution: resolution)
            if let hit = memoryCache.object(forKey: key) {
                return hit
            }

            let keyString = key as String
            if let existing = inflight[keyString] {
                return try await existing.value
            }

            let diskFile = diskURL(for: name)
            let gate = loadGate
            let priority: TaskPriority = isPrefetch ? .utility : .userInitiated

            let task = Task.detached(priority: priority) { [weak self] () throws -> UIImage in
                await gate.acquire()
                defer { Task.detached(priority: .userInitiated) { await gate.release() } }
                try Task.checkCancellation()

                if let diskBytes = try? Data(contentsOf: diskFile), !diskBytes.isEmpty {
                    if let decoded = try? decodeImageSync(diskBytes, maxPixels: resolution.rawValue) {
                        Self.storeInMemory(decoded, forKey: key, cache: self?.memoryCache)
                        return decoded
                    } else {
                        // Discard corrupted disk entry and re-fetch cleanly from server.
                        try? FileManager.default.removeItem(at: diskFile)
                    }
                }

                let path = "mobile/thumbnails/" + (name as NSString).lastPathComponent
                let rawData = try await api.thumbnailData(path)
                try Task.checkCancellation()
                if let self {
                    await self.writeDiskCache(rawData, to: diskFile)
                }

                let decoded = try decodeImageSync(rawData, maxPixels: resolution.rawValue)
                Self.storeInMemory(decoded, forKey: key, cache: self?.memoryCache)
                return decoded
            }

            inflight[keyString] = task
            defer { inflight[keyString] = nil }
            return try await task.value
        }

        private static func storeInMemory(_ decoded: UIImage, forKey key: NSString, cache: NSCache<NSString, UIImage>?) {
            guard let cache else { return }
            let cost: Int
            if let cg = decoded.cgImage {
                cost = cg.bytesPerRow * cg.height
            } else {
                cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale) * 4
            }
            cache.setObject(decoded, forKey: key, cost: cost)
        }

        func prefetch(names: [String], resolution: CoverResolution, api: API) {
            for name in names.prefix(14) {
                let key = CoverImagePipeline.cacheKey(name, resolution: resolution)
                let keyString = key as String
                if memoryCache.object(forKey: key) != nil || inflight[keyString] != nil || prefetchTasks[keyString] != nil {
                    continue
                }
                let gate = prefetchGate
                let task = Task(priority: .utility) { [weak self] in
                    await gate.acquire()
                    defer { Task.detached(priority: .userInitiated) { await gate.release() } }
                    guard !Task.isCancelled, let self else { return }
                    _ = try? await self.load(name: name, resolution: resolution, api: api, isPrefetch: true)
                    await self.finishPrefetch(keyString)
                }
                prefetchTasks[keyString] = task
            }
        }

        private func finishPrefetch(_ key: String) {
            prefetchTasks[key] = nil
        }

        func reset() {
            for task in prefetchTasks.values { task.cancel() }
            prefetchTasks.removeAll()
            for task in inflight.values { task.cancel() }
            inflight.removeAll()
            directoryReady = false
            writesSincePrune = 0
        }

        private func diskURL(for name: String) -> URL {
            let fileName = (name as NSString).lastPathComponent
            let digest = SHA256.hash(data: Data(fileName.utf8)).map { String(format: "%02x", $0) }.joined()
            return diskDirectory.appendingPathComponent(digest, isDirectory: false)
        }

        private func writeDiskCache(_ data: Data, to fileURL: URL) {
            guard !data.isEmpty else { return }
            let dir = diskDirectory
            if !directoryReady {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                directoryReady = true
            }
            try? data.write(to: fileURL, options: .atomic)
            writesSincePrune += 1
            if writesSincePrune >= 60 {
                writesSincePrune = 0
                pruneDiskCache(in: dir, maxBytes: 180 * 1024 * 1024)
            }
        }

        private func pruneDiskCache(in directory: URL, maxBytes: Int64) {
            let fm = FileManager.default
            guard let urls = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            var entries: [(url: URL, size: Int64, date: Date)] = []
            var total: Int64 = 0
            for url in urls {
                guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                      let size = values.fileSize else { continue }
                let s = Int64(size)
                total += s
                entries.append((url, s, values.contentModificationDate ?? .distantPast))
            }
            guard total > maxBytes else { return }
            let target = Int64(Double(maxBytes) * 0.75)
            for entry in entries.sorted(by: { $0.date < $1.date }) {
                try? fm.removeItem(at: entry.url)
                total -= entry.size
                if total <= target { break }
            }
        }
    }
}
