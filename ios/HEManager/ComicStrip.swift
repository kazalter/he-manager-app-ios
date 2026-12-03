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
    var onTapChrome: (() -> Void)? = nil

    func makeUIView(context: Context) -> StripScroll {
        let view = StripScroll()
        view.jumpRevision = jumpRevision
        view.onPage = onPage
        view.onTapChrome = onTapChrome
        view.configure(mediaID: mediaID, api: api, dimensions: dimensions, initial: initial)
        return view
    }

    func updateUIView(_ view: StripScroll, context: Context) {
        view.onPage = onPage
        view.onTapChrome = onTapChrome
        if view.jumpRevision != jumpRevision {
            view.jumpRevision = jumpRevision
            view.go(to: jump)
        }
    }

    static func dismantleUIView(_ uiView: StripScroll, coordinator: ()) { uiView.stop() }
}

final class StripScroll: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private struct Anchor {
        let page: Int
        var fraction: CGFloat = 0
        var viewportFraction: CGFloat = 0
    }

    private let paper = UIView()
    private let cache = NSCache<NSNumber, UIImage>()
    private var api: API?
    private var mediaID = 0
    private var ratios: [CGFloat?] = []
    private var edges: [CGFloat] = []
    private var tiles: [Int: Tile] = [:]
    private var loads: [Int: Task<Void, Never>] = [:]
    private var failedPages: Set<Int> = []
    private var anchor = Anchor(page: 0)
    private var pinnedOffset: CGPoint?
    private var lastSize = CGSize.zero
    private var geometryDirty = false
    private var updating = false
    private var animatingZoom = false
    private var reported = -1
    private var singleTapGesture: UITapGestureRecognizer?
    var jumpRevision = 0
    var onPage: ((Int) -> Void)?
    var onTapChrome: (() -> Void)?

    func configure(mediaID: Int, api: API, dimensions: [[Int]?], initial: Int) {
        self.mediaID = mediaID
        self.api = api
        ratios = dimensions.map { pair in
            guard let pair, pair.count == 2, pair[0] > 0, pair[1] > 0 else { return nil }
            return CGFloat(pair[1]) / CGFloat(pair[0])
        }
        anchor = Anchor(page: initial)
        backgroundColor = .black
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 5
        bouncesZoom = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        cache.totalCostLimit = 96 * 1024 * 1024
        cache.countLimit = 18
        addSubview(paper)
        accessibilityIdentifier = "comicStrip"

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        singleTap.delegate = self
        addGestureRecognizer(doubleTap)
        addGestureRecognizer(singleTap)
        singleTapGesture = singleTap
    }

    override func layoutSubviews() {
        guard !updating, bounds.width > 0, bounds.height > 0, !ratios.isEmpty else {
            super.layoutSubviews()
            return
        }
        let resized = bounds.size != lastSize
        let rebuild = resized || (!animatingZoom && geometryDirty && zoomScale == minimumZoomScale)
        if rebuild { updating = true }
        super.layoutSubviews()
        if rebuild {
            lastSize = bounds.size
            if resized { setZoomScale(minimumZoomScale, animated: false) }
            edges = [0]
            for ratio in ratios { edges.append(edges[edges.count - 1] + max(1, (ratio ?? 1.45) * lastSize.width)) }
            paper.frame = CGRect(x: 0, y: 0, width: lastSize.width, height: edges[edges.count - 1])
            contentSize = paper.bounds.size
            geometryDirty = false
            restoreAnchor()
            updating = false
        }
        render()
    }

    func go(to page: Int) {
        guard ratios.indices.contains(page) else { return }
        anchor = Anchor(page: page)
        guard edges.count > page + 1 else { return }
        updating = true
        restoreAnchor()
        updating = false
        render()
    }

    private func restoreAnchor() {
        let n = anchor.page
        let point = edges[n] + anchor.fraction * (edges[n + 1] - edges[n])
        let y = point * zoomScale - bounds.height * anchor.viewportFraction
        setContentOffset(CGPoint(x: 0, y: max(0, min(y, contentSize.height - bounds.height))), animated: false)
        // With short pages, a clamped offset can represent several different page jumps.
        pinnedOffset = contentOffset
    }

    private func page(at y: CGFloat) -> Int {
        var low = 0
        var high = ratios.count
        while low < high {
            let middle = (low + high) / 2
            if edges[middle + 1] <= y { low = middle + 1 } else { high = middle }
        }
        return min(low, ratios.count - 1)
    }

    private func trackAnchor(in visible: CGRect) {
        guard pinnedOffset != contentOffset else { return }
        pinnedOffset = nil
        let maxY = contentSize.height - bounds.height
        let viewportFraction: CGFloat
        if contentOffset.y <= 0 { viewportFraction = 0 }
        else if maxY > 0, contentOffset.y >= maxY - 0.5 { viewportFraction = 1 }
        else { viewportFraction = 0.5 }
        let y = visible.minY + viewportFraction * visible.height
        let n = page(at: y)
        let fraction = (y - edges[n]) / (edges[n + 1] - edges[n])
        anchor = Anchor(page: n, fraction: max(0, min(1, fraction)), viewportFraction: viewportFraction)
    }

    private func render() {
        guard !updating, lastSize == bounds.size, edges.count > 1, let api else { return }
        let visible = convert(bounds, to: paper)
        if !animatingZoom {
            trackAnchor(in: visible)
        }
        let focus = anchor.page
        let first = page(at: visible.minY)
        let last = page(at: visible.maxY)
        // Look further ahead in the reading direction than behind, so pages are ready before they scroll in.
        let loadRange = max(0, first - 1)...min(ratios.count - 1, last + 2)
        let keepRange = max(0, first - 2)...min(ratios.count - 1, last + 3)
        if !animatingZoom {
            for n in Array(tiles.keys) where !keepRange.contains(n) {
                loads.removeValue(forKey: n)?.cancel()
                tiles.removeValue(forKey: n)?.removeFromSuperview()
            }
        }
        ensureTiles(in: loadRange, focus: focus, visible: visible, api: api)
        if !animatingZoom, focus != reported {
            reported = focus
            // updateUIView can jump here, so publish after SwiftUI finishes its update.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.reported == focus else { return }
                self.onPage?(focus)
            }
        }
    }

    private func ensureTiles(in range: ClosedRange<Int>, focus: Int, visible: CGRect, api: API) {
        for n in range.sorted(by: { abs($0 - focus) < abs($1 - focus) }) {
            let tile: Tile
            if let existing = tiles[n] {
                tile = existing
            } else {
                tile = Tile(page: n)
                tiles[n] = tile
                paper.addSubview(tile)
            }
            tile.frame = CGRect(x: 0, y: edges[n], width: lastSize.width, height: edges[n + 1] - edges[n])
            if tile.picture.image == nil && loads[n] == nil {
                if failedPages.contains(n) {
                    tile.showRetry(page: n) { [weak self, weak tile] in
                        guard let self, let tile else { return }
                        self.failedPages.remove(n)
                        tile.hideRetry()
                        self.load(n, into: tile, api: api)
                        self.render()
                    }
                } else if let image = cache.object(forKey: NSNumber(value: n)) {
                    tile.show(image)
                } else if loads.count < 3 {
                    load(n, into: tile, api: api)
                }
            }
            tile.placeStatus(in: visible.offsetBy(dx: -tile.frame.minX, dy: -tile.frame.minY))
        }
    }

    private func load(_ n: Int, into tile: Tile, api: API) {
        tile.spinner.startAnimating()
        loads[n] = Task { [weak self, weak tile, mediaID] in
            do {
                let data = try await api.data("mobile/manga/\(mediaID)/page/\(n)").0
                let image = try await decodedImage(data, maxPixels: 2800, minWidth: 1600)
                try Task.checkCancellation()
                guard let self, let tile, self.tiles[n] === tile else { return }
                self.loads[n] = nil
                if let pixels = image.cgImage {
                    self.cache.setObject(image, forKey: NSNumber(value: n), cost: pixels.bytesPerRow * pixels.height)
                }
                if self.ratios[n] == nil, image.size.width > 0 {
                    self.ratios[n] = image.size.height / image.size.width
                    self.geometryDirty = true
                    self.setNeedsLayout()
                }
                tile.show(image)
                self.render()
            } catch {
                guard !Task.isCancelled, let self, let tile, self.tiles[n] === tile else { return }
                self.loads[n] = nil
                tile.spinner.stopAnimating()
                self.failedPages.insert(n)
                self.render()
            }
        }
    }

    func stop() {
        for task in loads.values { task.cancel() }
        loads.removeAll()
        onPage = nil
        onTapChrome = nil
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { paper }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { render() }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        if !updating, !animatingZoom, zoomScale == minimumZoomScale, geometryDirty { setNeedsLayout() }
        render()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        if !animatingZoom {
            if scale == minimumZoomScale, geometryDirty { setNeedsLayout() }
            render()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === singleTapGesture {
            var current: UIView? = touch.view
            while let view = current {
                if view is UIControl { return false }
                current = view.superview
            }
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer === singleTapGesture && otherGestureRecognizer is UIScreenEdgePanGestureRecognizer
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        onTapChrome?()
    }

    @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
        guard !animatingZoom else { return }
        if zoomScale > 1.01 {
            // Pre-populate tiles that will become visible at 1x so zooming out never flashes black.
            if edges.count > 1, let api {
                let currentVisible = convert(bounds, to: paper)
                let centerY = currentVisible.midY
                let targetMinY = max(0, centerY - bounds.height / 2)
                let targetMaxY = min(edges[edges.count - 1], centerY + bounds.height / 2)
                let first = page(at: targetMinY)
                let last = page(at: targetMaxY)
                let targetRange = max(0, first - 1)...min(ratios.count - 1, last + 1)
                let targetRect = CGRect(x: 0, y: targetMinY, width: lastSize.width, height: bounds.height)
                ensureTiles(in: targetRange, focus: anchor.page, visible: targetRect, api: api)
            }
            let currentCenterY = convert(bounds, to: paper).midY
            let targetY = max(0, min(currentCenterY - bounds.height / 2, max(0, paper.bounds.height - bounds.height)))
            animatingZoom = true
            UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
                self.zoomScale = 1
                self.contentOffset = CGPoint(x: 0, y: targetY)
            } completion: { [weak self] _ in
                guard let self else { return }
                self.animatingZoom = false
                if self.geometryDirty { self.setNeedsLayout() }
                self.render()
            }
            return
        }
        let point = gesture.location(in: paper)
        let width = bounds.width / 2
        let height = bounds.height / 2
        animatingZoom = true
        UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
            self.zoom(to: CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height), animated: false)
        } completion: { [weak self] _ in
            guard let self else { return }
            self.animatingZoom = false
            self.render()
        }
    }

    private final class Tile: UIView {
        let picture = UIImageView()
        let spinner = UIActivityIndicatorView(style: .medium)
        private var retryButton: UIButton?

        init(page: Int) {
            super.init(frame: .zero)
            backgroundColor = UIColor(white: 0.075, alpha: 1)
            clipsToBounds = true
            picture.contentMode = .scaleAspectFit
            picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            picture.isAccessibilityElement = true
            picture.accessibilityLabel = "第 \(page + 1) 页"
            picture.isHidden = true
            addSubview(picture)
            spinner.color = .white
            addSubview(spinner)
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            picture.frame = bounds
        }

        func show(_ image: UIImage) {
            hideRetry()
            picture.image = image
            picture.isHidden = false
            spinner.stopAnimating()
        }

        func showRetry(page: Int, action: @escaping () -> Void) {
            guard retryButton == nil else { return }
            let button = UIButton(type: .system)
            button.setTitle("第 \(page + 1) 页载入失败 · 重试", for: .normal)
            button.tintColor = .white
            button.addAction(UIAction { _ in action() }, for: .touchUpInside)
            addSubview(button)
            retryButton = button
        }

        func hideRetry() {
            retryButton?.removeFromSuperview()
            retryButton = nil
        }

        func placeStatus(in visible: CGRect) {
            let area = bounds.intersection(visible)
            guard !area.isNull, !area.isEmpty else { return }
            spinner.center = CGPoint(x: area.midX, y: area.midY)
            let height = min(bounds.height, 44)
            let y = min(max(0, area.midY - height / 2), bounds.height - height)
            retryButton?.frame = CGRect(x: area.minX, y: y, width: area.width, height: height)
        }
    }
}
