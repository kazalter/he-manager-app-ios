import SwiftUI

/// One zoom surface for the entire book. Only the visible neighborhood owns image views.
struct ComicStrip: UIViewRepresentable {
    let mediaID: Int
    let api: API
    let dimensions: [[Int]?]
    let initial: Int
    let jump: Int
    let jumpRevision: Int
    let onPage: (Int) -> Void
    func makeUIView(context: Context) -> StripScroll {
        let view = StripScroll()
        view.jumpRevision = jumpRevision
        view.configure(mediaID: mediaID, api: api, dimensions: dimensions, initial: initial)
        return view
    }
    func updateUIView(_ view: StripScroll, context: Context) {
        view.onPage = onPage
        if view.jumpRevision != jumpRevision {
            view.jumpRevision = jumpRevision
            view.go(to: jump)
        }
    }
    static func dismantleUIView(_ uiView: StripScroll, coordinator: ()) { uiView.stop() }
}

final class StripScroll: UIScrollView, UIScrollViewDelegate {
    private let paper = UIView()
    private let cache = NSCache<NSNumber, UIImage>()
    private var api: API?
    private var mediaID = 0
    private var ratios: [CGFloat] = []
    private var edges: [CGFloat] = []
    private var tiles: [Int: UIImageView] = [:]
    private var loads: [Int: Task<Void, Never>] = [:]
    private var pendingPage: Int?
    private var lastWidth: CGFloat = 0
    private var updating = false
    private var reported = -1
    var jumpRevision = 0
    var onPage: ((Int) -> Void)?
    func configure(mediaID: Int, api: API, dimensions: [[Int]?], initial: Int) {
        self.mediaID = mediaID
        self.api = api
        ratios = dimensions.map { pair in
            guard let pair, pair.count == 2, pair[0] > 0, pair[1] > 0 else { return 1.45 }
            return CGFloat(pair[1]) / CGFloat(pair[0])
        }
        pendingPage = initial
        backgroundColor = .black
        delegate = self
        minimumZoomScale = 1; maximumZoomScale = 5; bouncesZoom = false
        contentInsetAdjustmentBehavior = .never
        cache.totalCostLimit = 64 * 1024 * 1024
        cache.countLimit = 18
        addSubview(paper)
        accessibilityIdentifier = "comicStrip"
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard !updating, bounds.width > 0, !ratios.isEmpty else { return }
        if bounds.width != lastWidth {
            updating = true
            let anchor = pendingPage ?? max(0, reported)
            lastWidth = bounds.width
            setZoomScale(1, animated: false)
            edges = [0]
            for ratio in ratios { edges.append(edges[edges.count-1] + max(1, ratio * lastWidth)) }
            paper.frame = CGRect(x: 0, y: 0, width: lastWidth, height: edges[edges.count-1])
            contentSize = paper.bounds.size
            pendingPage = nil
            updating = false
            go(to: anchor)
        }
        render()
    }
    func go(to page: Int) {
        guard edges.count > page, page >= 0 else { pendingPage = page; return }
        let y = min(edges[page] * zoomScale, max(0, contentSize.height - bounds.height))
        setContentOffset(CGPoint(x: 0, y: y), animated: false)
        render()
    }
    private func page(at y: CGFloat) -> Int {
        var lo = 0, hi = ratios.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if edges[mid + 1] <= y { lo = mid + 1 } else { hi = mid }
        }
        return min(lo, ratios.count - 1)
    }
    private func render() {
        guard !updating, edges.count > 1, bounds.height > 0, let api else { return }
        let visible = convert(bounds, to: paper)
        let first = page(at: visible.minY), last = page(at: visible.maxY)
        let focus = page(at: visible.midY)
        let range = max(0, first - 1)...min(ratios.count - 1, last + 1)
        for n in Array(tiles.keys) where !range.contains(n) {
            loads.removeValue(forKey: n)?.cancel()
            tiles.removeValue(forKey: n)?.removeFromSuperview()
        }
        for n in range.sorted(by: { abs($0 - focus) < abs($1 - focus) }) {
            let tile: UIImageView
            if let existing = tiles[n] { tile = existing }
            else {
                tile = UIImageView()
                tile.contentMode = .scaleAspectFit; tile.clipsToBounds = true
                tile.backgroundColor = UIColor(white: 0.075, alpha: 1)
                tile.isUserInteractionEnabled = true
                tile.isAccessibilityElement = true
                tile.accessibilityLabel = "第 \(n + 1) 页"
                tiles[n] = tile; paper.addSubview(tile)
                if let bitmap = cache.object(forKey: NSNumber(value: n)) { tile.image = bitmap }
                else { load(n, into: tile, api: api) }
            }
            tile.frame = CGRect(x: 0, y: edges[n], width: lastWidth, height: edges[n+1] - edges[n])
        }
        if focus != reported, tiles[focus]?.image != nil {
            reported = focus
            // Layout may run from updateUIView. Publish after UIKit finishes this pass.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.reported == focus else { return }; self.onPage?(focus)
            }
        }
    }
    private func load(_ n: Int, into tile: UIImageView, api: API) {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.color = .white; spinner.startAnimating()
        spinner.frame = tile.bounds; spinner.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tile.addSubview(spinner)
        loads[n] = Task { [weak self, weak tile, mediaID] in
            do {
                let data = try await api.data("mobile/manga/\(mediaID)/page/\(n)").0
                let image = try await decodedImage(data, maxPixels: 3200)
                try Task.checkCancellation()
                guard let self, let tile, self.tiles[n] === tile else { return }
                self.cache.setObject(image, forKey: NSNumber(value: n), cost: Int(image.size.width * image.size.height) * 4)
                tile.image = image
                spinner.removeFromSuperview()
                self.loads[n] = nil
                self.render()
            } catch {
                guard !Task.isCancelled, let self, let tile, self.tiles[n] === tile else { return }
                self.loads[n] = nil; spinner.removeFromSuperview()
                let retry = UIButton(type: .system)
                retry.setTitle("第 \(n + 1) 页载入失败 · 重试", for: .normal)
                retry.tintColor = .white; retry.frame = tile.bounds
                retry.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                retry.addAction(UIAction { [weak self, weak tile, weak retry] _ in
                    guard let self, let tile else { return }
                    retry?.removeFromSuperview(); self.load(n, into: tile, api: api)
                }, for: .touchUpInside)
                tile.addSubview(retry)
            }
        }
    }
    func stop() { for task in loads.values { task.cancel() }; loads.removeAll(); onPage = nil }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { paper }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { render() }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { render() }
    @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
        if zoomScale > 1 { setZoomScale(1, animated: true); return }
        let p = gesture.location(in: paper), w = bounds.width / 2, h = bounds.height / 2
        zoom(to: CGRect(x: p.x - w/2, y: p.y - h/2, width: w, height: h), animated: true)
    }
}
