import SwiftUI

enum StripSource: Equatable {
    case manga(mediaID: Int)
    case images(mediaIDs: [Int])
    case pawchive(refs: [String])
}

/// One zoom surface for the entire book or image lineup. Only the visible neighborhood owns image views.
struct ComicStrip: UIViewRepresentable {
    let source: StripSource
    let api: API
    let dimensions: [[Int]?]
    let initial: Int
    let jump: Int
    let jumpRevision: Int
    var itemSpacing: CGFloat = 0
    var hasMoreBottom: Bool = false
    var isLoadingBottom: Bool = false
    var bottomPullPrompt: String? = nil
    var bottomPullReadyPrompt: String? = nil
    var bottomLoadingPrompt: String? = nil
    var bottomExhaustedPrompt: String? = nil
    let onPage: (Int) -> Void
    var onDisplayedPage: ((Int?) -> Void)? = nil
    var onReadingInteraction: (() -> Void)? = nil
    var onTapChrome: (() -> Void)? = nil
    var onNearEnd: (() -> Void)? = nil
    var onPullBottomTrigger: (() -> Void)? = nil
    var onSwipeBack: (() -> Void)? = nil

    func makeUIView(context: Context) -> StripScroll {
        let view = StripScroll()
        view.jumpRevision = jumpRevision
        view.onPage = onPage
        view.onDisplayedPage = onDisplayedPage
        view.onReadingInteraction = onReadingInteraction
        view.onTapChrome = onTapChrome
        view.onNearEnd = onNearEnd
        view.onPullBottomTrigger = onPullBottomTrigger
        view.onSwipeBack = onSwipeBack
        view.updateBottomPull(
            hasMore: hasMoreBottom,
            isLoading: isLoadingBottom,
            pullPrompt: bottomPullPrompt,
            readyPrompt: bottomPullReadyPrompt,
            loadingPrompt: bottomLoadingPrompt,
            exhaustedPrompt: bottomExhaustedPrompt
        )
        view.configure(source: source, api: api, dimensions: dimensions, initial: initial, itemSpacing: itemSpacing)
        return view
    }

    func updateUIView(_ view: StripScroll, context: Context) {
        view.onPage = onPage
        view.onDisplayedPage = onDisplayedPage
        view.onReadingInteraction = onReadingInteraction
        view.onTapChrome = onTapChrome
        view.onNearEnd = onNearEnd
        view.onPullBottomTrigger = onPullBottomTrigger
        view.onSwipeBack = onSwipeBack
        view.updateBottomPull(
            hasMore: hasMoreBottom,
            isLoading: isLoadingBottom,
            pullPrompt: bottomPullPrompt,
            readyPrompt: bottomPullReadyPrompt,
            loadingPrompt: bottomLoadingPrompt,
            exhaustedPrompt: bottomExhaustedPrompt
        )

        if view.currentSource != source {
            switch (view.currentSource, source) {
            case let (.images(oldIDs), .images(newIDs)) where newIDs.count > oldIDs.count && newIDs.starts(with: oldIDs):
                view.append(source: source, addedDimensions: Array(dimensions.dropFirst(oldIDs.count)))
            case let (.pawchive(oldRefs), .pawchive(newRefs)) where newRefs.count > oldRefs.count && newRefs.starts(with: oldRefs):
                view.append(source: source, addedDimensions: Array(dimensions.dropFirst(oldRefs.count)))
            default:
                view.jumpRevision = jumpRevision
                view.reconfigure(source: source, api: api, dimensions: dimensions, initial: initial, itemSpacing: itemSpacing)
            }
            return
        }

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
    private let footerView = UIView()
    private let footerSpinner = UIActivityIndicatorView(style: .medium)
    private let footerArrow = UIImageView(image: UIImage(systemName: "arrow.up.circle"))
    private let footerLabel = UILabel()
    private let pullHaptic = UIImpactFeedbackGenerator(style: .medium)
    private let cache = NSCache<NSNumber, UIImage>()
    private var api: API?
    private(set) var currentSource: StripSource = .manga(mediaID: 0)
    private var itemSpacing: CGFloat = 0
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
    private var zoomAnimationToken: UUID?
    private var reported = -1
    private var reportedNearEndCount = -1
    private var singleTapGesture: UITapGestureRecognizer?
    private lazy var backGesture: UIScreenEdgePanGestureRecognizer = {
        let gesture = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleSwipeBack(_:)))
        gesture.edges = .left
        gesture.delegate = self
        return gesture
    }()

    private var hasMoreBottom = false
    private var isLoadingBottom = false
    private var bottomPullPrompt: String?
    private var bottomPullReadyPrompt: String?
    private var bottomLoadingPrompt: String?
    private var bottomExhaustedPrompt: String?
    private var pullReady = false
    private let pullThreshold: CGFloat = 78

    var jumpRevision = 0
    var onPage: ((Int) -> Void)?
    var onDisplayedPage: ((Int?) -> Void)?
    var onReadingInteraction: (() -> Void)?
    var onTapChrome: (() -> Void)?
    var onNearEnd: (() -> Void)?
    var onPullBottomTrigger: (() -> Void)?
    var onSwipeBack: (() -> Void)? {
        didSet {
            if onSwipeBack != nil, backGesture.view == nil {
                addGestureRecognizer(backGesture)
                panGestureRecognizer.require(toFail: backGesture)
            } else if oldValue != nil, onSwipeBack == nil {
                removeGestureRecognizer(backGesture)
            }
        }
    }

    private var isImageStrip: Bool {
        switch currentSource {
        case .images, .pawchive: return true
        case .manga: return false
        }
    }

    func configure(source: StripSource, api: API, dimensions: [[Int]?], initial: Int, itemSpacing: CGFloat = 0) {
        self.currentSource = source
        self.itemSpacing = max(0, itemSpacing)
        self.api = api
        ratios = dimensions.map { pair in
            guard let pair, pair.count == 2, pair[0] > 0, pair[1] > 0 else { return nil }
            return CGFloat(pair[1]) / CGFloat(pair[0])
        }
        let clampedInitial = dimensions.isEmpty ? 0 : max(0, min(initial, dimensions.count - 1))
        anchor = Anchor(page: clampedInitial)
        reportedNearEndCount = -1
        backgroundColor = .black
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 5
        bouncesZoom = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        alwaysBounceVertical = hasMoreBottom && onPullBottomTrigger != nil
        cache.totalCostLimit = 96 * 1024 * 1024
        cache.countLimit = 18
        if paper.superview == nil {
            addSubview(paper)
        }
        setupFooterIfNeeded()
        accessibilityIdentifier = isImageStrip ? "imageStrip" : "comicStrip"

        if singleTapGesture == nil {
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
        updateFooterAppearanceAndFrame()
    }

    func reconfigure(source: StripSource, api: API, dimensions: [[Int]?], initial: Int, itemSpacing: CGFloat = 0) {
        for task in loads.values { task.cancel() }
        loads.removeAll()
        for tile in tiles.values { tile.removeFromSuperview() }
        tiles.removeAll()
        failedPages.removeAll()
        cache.removeAllObjects()
        edges.removeAll()
        pinnedOffset = nil
        lastSize = .zero
        geometryDirty = false
        animatingZoom = false
        zoomAnimationToken = nil
        reported = -1
        reportedNearEndCount = -1
        pullReady = false
        setZoomScale(minimumZoomScale, animated: false)
        configure(source: source, api: api, dimensions: dimensions, initial: initial, itemSpacing: itemSpacing)
        setNeedsLayout()
    }

    func append(source: StripSource, addedDimensions: [[Int]?]) {
        currentSource = source
        guard !addedDimensions.isEmpty else { return }
        let oldCount = ratios.count
        let addedRatios: [CGFloat?] = addedDimensions.map { pair in
            guard let pair, pair.count == 2, pair[0] > 0, pair[1] > 0 else { return nil }
            return CGFloat(pair[1]) / CGFloat(pair[0])
        }
        ratios.append(contentsOf: addedRatios)
        reportedNearEndCount = -1

        guard zoomScale <= minimumZoomScale + 0.001, lastSize.width > 0, edges.count == oldCount + 1 else {
            geometryDirty = true
            updateFooterAppearanceAndFrame()
            setNeedsLayout()
            return
        }

        if oldCount > 0 {
            edges[oldCount] += itemSpacing
        }
        for i in 0..<addedRatios.count {
            let globalIdx = oldCount + i
            let gap = globalIdx + 1 < ratios.count ? itemSpacing : 0
            edges.append(edges[edges.count - 1] + max(1, (addedRatios[i] ?? 1.45) * lastSize.width) + gap)
        }

        updating = true
        paper.frame = CGRect(x: 0, y: 0, width: lastSize.width, height: edges[edges.count - 1])
        contentSize = paper.bounds.size
        updateVerticalInset()
        updating = false
        updateFooterAppearanceAndFrame()
        render()
    }

    func updateBottomPull(
        hasMore: Bool,
        isLoading: Bool,
        pullPrompt: String?,
        readyPrompt: String?,
        loadingPrompt: String?,
        exhaustedPrompt: String?
    ) {
        let changed = hasMoreBottom != hasMore
            || isLoadingBottom != isLoading
            || bottomPullPrompt != pullPrompt
            || bottomPullReadyPrompt != readyPrompt
            || bottomLoadingPrompt != loadingPrompt
            || bottomExhaustedPrompt != exhaustedPrompt
        hasMoreBottom = hasMore
        isLoadingBottom = isLoading
        bottomPullPrompt = pullPrompt
        bottomPullReadyPrompt = readyPrompt
        bottomLoadingPrompt = loadingPrompt
        bottomExhaustedPrompt = exhaustedPrompt
        if !hasMore || isLoading {
            pullReady = false
        }
        alwaysBounceVertical = hasMoreBottom && onPullBottomTrigger != nil
        if changed {
            if !updating && edges.count > 1 {
                updating = true
                updateVerticalInset()
                updating = false
            }
            updateFooterAppearanceAndFrame()
        }
    }

    private func setupFooterIfNeeded() {
        guard footerView.superview == nil else { return }
        footerView.isUserInteractionEnabled = false
        footerView.backgroundColor = .clear
        footerView.accessibilityIdentifier = "strip-bottom-footer"

        footerSpinner.color = .white
        footerSpinner.hidesWhenStopped = true

        footerArrow.tintColor = UIColor.white.withAlphaComponent(0.75)
        footerArrow.contentMode = .scaleAspectFit

        footerLabel.font = .preferredFont(forTextStyle: .footnote)
        footerLabel.textColor = UIColor.white.withAlphaComponent(0.78)
        footerLabel.textAlignment = .center
        footerLabel.numberOfLines = 2
        footerLabel.lineBreakMode = .byTruncatingTail

        footerView.addSubview(footerSpinner)
        footerView.addSubview(footerArrow)
        footerView.addSubview(footerLabel)
        addSubview(footerView)
    }

    private func baseVerticalInset() -> CGFloat {
        guard bounds.height > 0, edges.count > 1 else { return 0 }
        let scaledHeight = (edges.last ?? 0) * zoomScale
        return max(0, (bounds.height - scaledHeight) / 2)
    }

    private func updateFooterAppearanceAndFrame() {
        guard footerView.superview != nil else { return }
        let width = bounds.width
        let height = bounds.height
        guard zoomScale <= 1.01, width > 0, height > 0, edges.count > 1 else {
            footerView.isHidden = true
            footerLabel.isAccessibilityElement = false
            return
        }

        let activeText: String?
        if isLoadingBottom {
            activeText = bottomLoadingPrompt ?? "正在加载下一帖…"
            footerSpinner.startAnimating()
            footerArrow.isHidden = true
        } else if hasMoreBottom, onPullBottomTrigger != nil {
            footerSpinner.stopAnimating()
            footerArrow.isHidden = false
            let iconName = pullReady ? "checkmark.circle" : "arrow.up.circle"
            if footerArrow.image?.accessibilityIdentifier != iconName {
                let img = UIImage(systemName: iconName)
                img?.accessibilityIdentifier = iconName
                footerArrow.image = img
            }
            footerArrow.tintColor = pullReady ? .white : UIColor.white.withAlphaComponent(0.72)
            activeText = pullReady ? (bottomPullReadyPrompt ?? "松手加载下一帖") : (bottomPullPrompt ?? "继续上拉加载下一帖")
            footerLabel.textColor = pullReady ? .white : UIColor.white.withAlphaComponent(0.76)
        } else if isLoadingBottom == false, let exhausted = bottomExhaustedPrompt, !exhausted.isEmpty {
            footerSpinner.stopAnimating()
            footerArrow.isHidden = true
            activeText = exhausted
            footerLabel.textColor = UIColor.white.withAlphaComponent(0.5)
        } else {
            footerSpinner.stopAnimating()
            footerArrow.isHidden = true
            activeText = nil
        }

        guard let activeText, !activeText.isEmpty else {
            footerView.isHidden = true
            footerLabel.isAccessibilityElement = false
            return
        }

        footerView.isHidden = false
        footerLabel.text = activeText
        footerLabel.isAccessibilityElement = true
        footerLabel.accessibilityLabel = activeText

        let baseInset = baseVerticalInset()
        let footerY: CGFloat = (isLoadingBottom && baseInset > 0)
            ? (contentSize.height + 10)
            : (contentSize.height + baseInset)
        footerView.frame = CGRect(x: 0, y: footerY, width: width, height: 68)

        let centerY: CGFloat = 34
        let iconWidth: CGFloat = footerArrow.isHidden && !footerSpinner.isAnimating ? 0 : 24
        let maxTextWidth = max(80, width - 48 - iconWidth)
        let textSize = footerLabel.sizeThatFits(CGSize(width: maxTextWidth, height: 48))
        let totalWidth = iconWidth + textSize.width
        let startX = max(16, (width - totalWidth) / 2)
        if !footerArrow.isHidden {
            footerArrow.frame = CGRect(x: startX, y: centerY - 9, width: 18, height: 18)
        } else if footerSpinner.isAnimating {
            footerSpinner.center = CGPoint(x: startX + 9, y: centerY)
        }
        footerLabel.frame = CGRect(x: startX + iconWidth, y: centerY - textSize.height / 2, width: textSize.width, height: textSize.height)
    }

    override func layoutSubviews() {
        guard !updating, bounds.width > 0, bounds.height > 0, !ratios.isEmpty else {
            super.layoutSubviews()
            updateFooterAppearanceAndFrame()
            return
        }
        let resized = bounds.size != lastSize
        if resized {
            animatingZoom = false
            zoomAnimationToken = nil
        }
        let rebuild = resized || (!animatingZoom && !isZooming && geometryDirty && zoomScale == minimumZoomScale)
        if rebuild { updating = true }
        super.layoutSubviews()
        if rebuild {
            lastSize = bounds.size
            if resized { setZoomScale(minimumZoomScale, animated: false) }
            edges = [0]
            for (idx, ratio) in ratios.enumerated() {
                let gap = idx + 1 < ratios.count ? itemSpacing : 0
                edges.append(edges[edges.count - 1] + max(1, (ratio ?? 1.45) * lastSize.width) + gap)
            }
            paper.frame = CGRect(x: 0, y: 0, width: lastSize.width, height: edges[edges.count - 1])
            contentSize = paper.bounds.size
            updateVerticalInset()
            geometryDirty = false
            restoreAnchor()
            updating = false
        }
        updateFooterAppearanceAndFrame()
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

    private func updateVerticalInset() {
        guard bounds.height > 0, edges.count > 1 else {
            if contentInset != .zero { contentInset = .zero }
            return
        }
        let baseInset = baseVerticalInset()
        let showRestingFooter = zoomScale <= 1.01 && (isLoadingBottom || (bottomExhaustedPrompt?.isEmpty == false && !hasMoreBottom))
        let bottomExtra: CGFloat = (showRestingFooter && baseInset == 0) ? 68 : 0
        let target = UIEdgeInsets(top: baseInset, left: 0, bottom: max(baseInset, baseInset + bottomExtra), right: 0)
        if abs(contentInset.top - target.top) > 0.5 || abs(contentInset.bottom - target.bottom) > 0.5 {
            contentInset = target
        }
    }

    private func restoreAnchor() {
        let n = anchor.page
        let point = edges[n] + anchor.fraction * (edges[n + 1] - edges[n])
        let y = point * zoomScale - bounds.height * anchor.viewportFraction
        let minY = -contentInset.top
        let maxY = max(minY, contentSize.height - bounds.height + contentInset.bottom)
        setContentOffset(CGPoint(x: 0, y: max(minY, min(y, maxY))), animated: false)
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
        let minY = -contentInset.top
        let maxY = contentSize.height - bounds.height + contentInset.bottom
        let viewportFraction: CGFloat
        if contentOffset.y <= minY { viewportFraction = 0 }
        else if maxY > minY, contentOffset.y >= maxY - 0.5 { viewportFraction = 1 }
        else { viewportFraction = 0.5 }
        let y = visible.minY + viewportFraction * visible.height
        let n = page(at: y)
        let span = max(1, edges[n + 1] - edges[n])
        let fraction = (y - edges[n]) / span
        anchor = Anchor(page: n, fraction: max(0, min(1, fraction)), viewportFraction: viewportFraction)
    }

    private func render() {
        guard !updating, !animatingZoom, lastSize == bounds.size, edges.count > 1, let api else { return }
        let visible = convert(bounds, to: paper)
        trackAnchor(in: visible)
        let focus = anchor.page
        let first = page(at: visible.minY)
        let last = page(at: visible.maxY)
        // Keep enough tiles for the full 1x viewport even when zoomed in so zooming back out never flashes black.
        let keepHeight = max(visible.height, bounds.height)
        let keepMinY = max(0, visible.midY - keepHeight / 2)
        let keepMaxY = min(edges[edges.count - 1], visible.midY + keepHeight / 2)
        let keepFirst = page(at: keepMinY)
        let keepLast = page(at: keepMaxY)
        // Look further ahead in the reading direction than behind, so pages are ready before they scroll in.
        let loadRange = max(0, first - 1)...min(ratios.count - 1, last + 2)
        let keepRange = max(0, keepFirst - 2)...min(ratios.count - 1, keepLast + 3)
        for n in Array(tiles.keys) where !keepRange.contains(n) {
            loads.removeValue(forKey: n)?.cancel()
            tiles.removeValue(forKey: n)?.removeFromSuperview()
        }
        ensureTiles(in: loadRange, focus: focus, visible: visible, api: api)
        if onNearEnd != nil, !ratios.isEmpty, last >= ratios.count - 4, reportedNearEndCount != ratios.count {
            reportedNearEndCount = ratios.count
            DispatchQueue.main.async { [weak self] in
                self?.onNearEnd?()
            }
        }
        onDisplayedPage?(tiles[focus]?.picture.image == nil ? nil : focus)
        if focus != reported {
            reported = focus
            // updateUIView can jump here, so publish after SwiftUI finishes its update.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.reported == focus else { return }
                self.onPage?(focus)
            }
        }
    }

    private func ensureTiles(in range: ClosedRange<Int>, focus: Int, visible: CGRect, api: API) {
        let imageMode = isImageStrip
        UIView.performWithoutAnimation {
            for n in range.sorted(by: { abs($0 - focus) < abs($1 - focus) }) {
                let tile: Tile
                if let existing = tiles[n] {
                    tile = existing
                } else {
                    tile = Tile(page: n, isImage: imageMode)
                    tiles[n] = tile
                    paper.addSubview(tile)
                }
                let gap = n + 1 < ratios.count ? itemSpacing : 0
                let tileHeight = max(1, edges[n + 1] - edges[n] - gap)
                let targetFrame = CGRect(x: 0, y: edges[n], width: lastSize.width, height: tileHeight)
                if tile.frame != targetFrame {
                    tile.frame = targetFrame
                }
                tile.layoutIfNeeded()
                if tile.picture.image == nil && loads[n] == nil {
                    if failedPages.contains(n) {
                        tile.showRetry(page: n, isImage: imageMode) { [weak self, weak tile] in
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
    }

    private func requestInfo(for index: Int) -> (path: String, timeout: TimeInterval)? {
        switch currentSource {
        case .manga(let mediaID):
            return ("mobile/manga/\(mediaID)/page/\(index)", 30)
        case .images(let mediaIDs):
            guard mediaIDs.indices.contains(index) else { return nil }
            return ("mobile/stream/\(mediaIDs[index])", 30)
        case .pawchive(let refs):
            guard refs.indices.contains(index) else { return nil }
            return ("external/pawchive/media/\(refs[index])", 45)
        }
    }

    private func load(_ n: Int, into tile: Tile, api: API) {
        guard let info = requestInfo(for: n) else { return }
        tile.spinner.startAnimating()
        loads[n] = Task { [weak self, weak tile] in
            do {
                let data = try await api.data(info.path, timeout: info.timeout).0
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
        zoomAnimationToken = nil
        animatingZoom = false
        onPage = nil
        onDisplayedPage = nil
        onReadingInteraction = nil
        onTapChrome = nil
        onNearEnd = nil
        onPullBottomTrigger = nil
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { paper }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if isDragging || isDecelerating { onReadingInteraction?() }
        render()
        evaluateBottomPull()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if animatingZoom {
            finishProgrammaticZoom()
        }
        if hasMoreBottom && onPullBottomTrigger != nil && !isLoadingBottom {
            pullHaptic.prepare()
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard pullReady, hasMoreBottom, !isLoadingBottom, zoomScale <= 1.01, let trigger = onPullBottomTrigger else {
            return
        }
        pullReady = false
        isLoadingBottom = true
        updating = true
        updateVerticalInset()
        updating = false
        updateFooterAppearanceAndFrame()
        trigger()
    }

    private func evaluateBottomPull() {
        guard !updating, !animatingZoom, zoomScale <= 1.01,
              hasMoreBottom, onPullBottomTrigger != nil, !isLoadingBottom,
              bounds.height > 0, edges.count > 1 else {
            if pullReady {
                pullReady = false
                updateFooterAppearanceAndFrame()
            }
            return
        }
        guard isDragging else { return }
        let maxOffsetY = max(-contentInset.top, contentSize.height - bounds.height + contentInset.bottom)
        let overscroll = contentOffset.y - maxOffsetY
        let ready = overscroll >= pullThreshold
        if ready != pullReady {
            pullReady = ready
            if ready {
                pullHaptic.impactOccurred()
            }
            updateFooterAppearanceAndFrame()
        }
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        updateVerticalInset()
        updateFooterAppearanceAndFrame()
        guard !updating, !animatingZoom else { return }
        if !isZooming, zoomScale == minimumZoomScale, geometryDirty { setNeedsLayout() }
        render()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        if animatingZoom {
            finishProgrammaticZoom()
            return
        }
        updateVerticalInset()
        updateFooterAppearanceAndFrame()
        if scale == minimumZoomScale, geometryDirty { setNeedsLayout() }
        render()
    }

    private func beginProgrammaticZoom() {
        animatingZoom = true
        let token = UUID()
        zoomAnimationToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.zoomAnimationToken == token else { return }
            self.finishProgrammaticZoom()
        }
    }

    private func finishProgrammaticZoom() {
        guard animatingZoom else { return }
        animatingZoom = false
        zoomAnimationToken = nil
        updateVerticalInset()
        updateFooterAppearanceAndFrame()
        if zoomScale == minimumZoomScale, geometryDirty {
            setNeedsLayout()
        }
        render()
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

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let edgePan = gestureRecognizer as? UIScreenEdgePanGestureRecognizer else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        let velocity = edgePan.velocity(in: self)
        let movement = velocity == .zero ? edgePan.translation(in: self) : velocity
        return movement.x > abs(movement.y) * 1.2
    }

    @objc private func handleSwipeBack(_ gesture: UIScreenEdgePanGestureRecognizer) {
        guard gesture.state == .ended else { return }
        let distance = gesture.translation(in: self).x
        let velocity = gesture.velocity(in: self).x
        if distance >= min(100, bounds.width * 0.25) || (distance > 24 && velocity > 500) {
            onSwipeBack?()
        }
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        onTapChrome?()
    }

    @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
        guard !animatingZoom, bounds.width > 0, bounds.height > 0, edges.count > 1 else { return }
        if isDecelerating {
            setContentOffset(contentOffset, animated: false)
        }
        if zoomScale > 1.01 {
            let currentVisible = convert(bounds, to: paper)
            let totalHeight = edges[edges.count - 1]
            let targetY = max(0, min(currentVisible.midY - bounds.height / 2, max(0, totalHeight - bounds.height)))
            let targetRect = CGRect(x: 0, y: targetY, width: lastSize.width, height: bounds.height)
            // Pre-populate tiles that will become visible at 1x without implicit animations so zooming out never flashes.
            if let api {
                let first = page(at: targetY)
                let last = page(at: min(totalHeight, targetY + bounds.height))
                let targetRange = max(0, first - 1)...min(ratios.count - 1, last + 2)
                UIView.performWithoutAnimation {
                    ensureTiles(in: targetRange, focus: anchor.page, visible: targetRect, api: api)
                    paper.layoutIfNeeded()
                }
            }
            beginProgrammaticZoom()
            if totalHeight <= bounds.height {
                setZoomScale(minimumZoomScale, animated: true)
            } else {
                zoom(to: targetRect, animated: true)
            }
            return
        }
        let point = gesture.location(in: paper)
        let width = bounds.width / 2
        let height = bounds.height / 2
        let zoomRect = CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
        beginProgrammaticZoom()
        zoom(to: zoomRect, animated: true)
    }

    private final class Tile: UIView {
        let picture = UIImageView()
        let spinner = UIActivityIndicatorView(style: .medium)
        private var retryButton: UIButton?

        init(page: Int, isImage: Bool) {
            super.init(frame: .zero)
            backgroundColor = UIColor(white: 0.075, alpha: 1)
            clipsToBounds = true
            picture.contentMode = .scaleAspectFit
            picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            picture.isAccessibilityElement = true
            picture.accessibilityLabel = isImage ? "第 \(page + 1) 张" : "第 \(page + 1) 页"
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

        func showRetry(page: Int, isImage: Bool, action: @escaping () -> Void) {
            guard retryButton == nil else { return }
            let button = UIButton(type: .system)
            button.setTitle(isImage ? "第 \(page + 1) 张载入失败 · 重试" : "第 \(page + 1) 页载入失败 · 重试", for: .normal)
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
