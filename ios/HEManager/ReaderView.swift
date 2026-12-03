import SwiftUI

private struct Pages: Decodable {
    let totalPages: Int
    let pageDimensions: [[Int]?]?
}

struct ReaderView: View {
    let media: Media
    var initialPage: Int? = nil
    var positionText: String? = nil
    var onClose: (() -> Void)? = nil
    var onChromeChange: ((Bool) -> Void)? = nil
    var onZoomChange: ((Bool) -> Void)? = nil
    @EnvironmentObject private var shelf: Shelf
    @Environment(\.dismiss) private var dismiss
    @AppStorage("readAsStrip") private var strip = false
    @AppStorage("readRightToLeft") private var rightToLeft = false
    @StateObject private var images = PageImages()
    @State private var dimensions: [[Int]?] = []
    @State private var jump = 0
    @State private var jumpRevision = 0
    @State private var count: Int?
    @State private var page = 0
    @State private var scrubbingPage: Double?
    @State private var showingPageInput = false
    @State private var pageInputText = ""
    @State private var displayed: (page: Int, image: UIImage)?
    @State private var bookProblem: String?
    @State private var pageProblem: (page: Int, message: String)?
    @State private var revision = 0
    @State private var retry = 0
    @State private var chromeVisible = false

    private var isBook: Bool { media.kind == .manga }
    private var stripActive: Bool { strip && isBook }
    private var showChrome: Bool { chromeVisible || bookProblem != nil || pageProblem?.page == page }

    private var topPillText: String? {
        if isBook {
            guard let count else { return nil }
            return "第 \(page + 1) / \(count) 页"
        }
        guard let positionText, !positionText.isEmpty else { return nil }
        return positionText
    }

    var body: some View {
        ZStack {
            // Comic pages sit on black. A single image stays transparent so that pulling it down moves
            // just the picture over the stage's fading backdrop, like Photos.
            (isBook ? Color.black : Color.clear).ignoresSafeArea()
            if let bookProblem {
                RetryView(message: bookProblem) { revision += 1 }
                    .environment(\.colorScheme, .dark)
            } else if stripActive, count != nil {
                ComicStrip(
                    mediaID: media.id,
                    api: shelf.api,
                    dimensions: dimensions,
                    initial: page,
                    jump: jump,
                    jumpRevision: jumpRevision,
                    onPage: { current in page = current },
                    onTapChrome: toggleChrome
                )
                .ignoresSafeArea()
            } else if isBook, let count {
                bookPager(count: count)
            } else if isBook {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggleChrome)
                    .overlay { ProgressView().tint(.white) }
            } else if let pageProblem, pageProblem.page == page {
                RetryView(message: pageProblem.message) { retry += 1 }
                    .environment(\.colorScheme, .dark)
            } else if let image = displayed?.image {
                ZoomCanvas(
                    image: image,
                    canTurn: false,
                    rightToLeft: rightToLeft,
                    isCurrent: true,
                    move: turn,
                    toggleChrome: toggleChrome,
                    onZoomChange: onZoomChange
                )
                .ignoresSafeArea()
                .accessibilityLabel(media.title)
                .accessibilityIdentifier("readerImage")
            } else {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggleChrome)
                    .overlay { ProgressView().tint(.white) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if showChrome {
                topOverlay
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if showChrome, let count, isBook {
                bottomOverlay(count: count)
                    .transition(.opacity)
            }
        }
        .environment(\.colorScheme, .dark)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { onChromeChange?(showChrome) }
        .onChange(of: showChrome) { _, visible in onChromeChange?(visible) }
        .onChange(of: page) { _, current in
            onZoomChange?(false)
            pageChanged(to: current)
        }
        .onChange(of: stripActive) { _, active in
            if active {
                onZoomChange?(false)
                images.clear()
            } else {
                pageChanged(to: page)
            }
        }
        .task(id: revision) { await loadBook() }
        .task(id: "\(count ?? -1)/\(retry)") { await loadImage() }
        .onDisappear {
            images.cancelLoads()
            onZoomChange?(false)
        }
        .alert("跳转到指定页码", isPresented: $showingPageInput) {
            TextField("1–\(count ?? 1)", text: $pageInputText)
                .keyboardType(.numberPad)
            Button("取消", role: .cancel) {}
            Button("跳转") {
                if let count, let typed = Int(pageInputText.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    go(min(max(0, typed - 1), count - 1))
                }
            }
        } message: {
            Text("请输入 1 到 \(count ?? 1) 之间的页码。")
        }
    }

    private var topOverlay: some View {
        HStack(spacing: 12) {
            Button {
                if let onClose { onClose() } else { dismiss() }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(frostedCircle)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("closeViewer")
            .accessibilityLabel("返回")

            Spacer(minLength: 8)

            if let pillText = topPillText {
                Text(pillText)
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(frostedCapsule)
            }

            Spacer(minLength: 8)

            if isBook {
                Menu {
                    Button { strip = false } label: {
                        if !strip { Label("单页翻阅", systemImage: "checkmark") }
                        else { Text("单页翻阅") }
                    }
                    Button { strip = true } label: {
                        if strip { Label("长条滚动", systemImage: "checkmark") }
                        else { Text("长条滚动") }
                    }
                    Toggle("从右往左翻页", isOn: $rightToLeft)
                } label: {
                    Image(systemName: stripActive ? "scroll" : "book.pages")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(frostedCircle)
                        .contentShape(Circle())
                }
                .accessibilityLabel("阅读方式")
            } else {
                Color.clear
                    .frame(width: 40, height: 40)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 18)
        .background(alignment: .top) {
            LinearGradient(
                colors: [.black.opacity(0.65), .black.opacity(0.25), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
    }

    private func bottomOverlay(count: Int) -> some View {
        let activePage = scrubbingPage.map { Int($0.rounded()) } ?? page
        return VStack(spacing: 4) {
            HStack(spacing: 8) {
                pageButton(step: rightToLeft && !stripActive ? 1 : -1, icon: "chevron.left", count: count)
                if count > 1 {
                    Slider(
                        value: Binding(
                            get: { Double(min(max(0, activePage), count - 1)) },
                            set: { scrubbingPage = $0 }
                        ),
                        in: 0...Double(count - 1),
                        step: 1
                    ) { editing in
                        if !editing, let target = scrubbingPage {
                            scrubbingPage = nil
                            go(min(max(0, Int(target.rounded())), count - 1))
                        }
                    }
                    .tint(.white)
                    .environment(\.layoutDirection, rightToLeft && !stripActive ? .rightToLeft : .leftToRight)
                    .accessibilityIdentifier("reader-page-slider")
                    .accessibilityLabel("页码进度")
                } else {
                    Spacer(minLength: 0)
                }
                pageButton(step: rightToLeft && !stripActive ? -1 : 1, icon: "chevron.right", count: count)
            }
            Button {
                pageInputText = "\(activePage + 1)"
                showingPageInput = true
            } label: {
                HStack(spacing: 5) {
                    Text("\(activePage + 1) / \(count)")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    Image(systemName: "pencil")
                        .font(.caption2.weight(.semibold))
                        .opacity(0.75)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("reader-page-input")
            .accessibilityLabel("选择页码")
            .accessibilityHint("点击输入页码跳转")
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.black.opacity(0.36)))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    private func pageButton(step: Int, icon: String, count: Int) -> some View {
        let enabled = (0..<count).contains(page + step)
        return Button { turn(step) } label: {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(enabled ? .white : .white.opacity(0.32))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(step < 0 ? "上一页" : "下一页")
    }

    private var frostedCircle: some View {
        Circle()
            .fill(.ultraThinMaterial)
            .overlay(Circle().fill(Color.black.opacity(0.32)))
            .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
    }

    private var frostedCapsule: some View {
        Capsule()
            .fill(.ultraThinMaterial)
            .overlay(Capsule().fill(Color.black.opacity(0.32)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
    }

    private func toggleChrome() {
        withAnimation(.easeInOut(duration: 0.2)) {
            chromeVisible.toggle()
        }
    }

    private func loadBook() async {
        bookProblem = nil
        do {
            let current = try await shelf.fetchMedia(media.id, recordOpen: true)
            let info = isBook ? try await shelf.api.get(Pages.self, "manga/\(media.id)/pages",
                query: [.init(name: "include_dimensions", value: "true")]) : nil
            try Task.checkCancellation()
            let n = info?.totalPages ?? 1
            guard n > 0 else { throw ServerError("这部作品没有可读取的页面。") }
            dimensions = info?.pageDimensions?.count == n ? (info?.pageDimensions ?? []) : Array(repeating: nil, count: n)
            let target = initialPage ?? current.progress
            let opening = min(max(0, target), n - 1)
            let moved = opening != page
            page = opening
            jump = page
            count = n
            // A moved page reports itself through onChange(of: page); page 0 needs this explicit call.
            if isBook && !moved { pageChanged(to: page) }
        } catch {
            if !Task.isCancelled { bookProblem = error.localizedDescription }
        }
    }

    /// Single image works only. Comic pages load inside their own pager cells.
    private func loadImage() async {
        guard count != nil, !isBook else { return }
        displayed = nil
        pageProblem = nil
        do {
            let bytes = try await shelf.api.data("mobile/stream/\(media.id)").0
            let result = try await decodedImage(bytes, maxPixels: 6144, minWidth: 2048)
            try Task.checkCancellation()
            displayed = (0, result)
            _ = try? await shelf.api.patch(media.id, ["view_status": "viewed"])
        } catch {
            guard !Task.isCancelled else { return }
            pageProblem = (0, error.localizedDescription)
        }
    }

    private func pageChanged(to current: Int) {
        guard isBook, let count, (0..<count).contains(current) else { return }
        shelf.savePosition(media.id, current, status: current == count - 1 ? "viewed" : "viewing")
        guard !stripActive else { return }
        images.cancelLoads(keeping: max(0, current - 1)...min(count - 1, current + 2))
        // The neighbours on either side render (and load) themselves; warm the one after them too.
        let ahead = current + 2
        if ahead < count {
            Task { await images.prefetch([ahead], mediaID: media.id, api: shelf.api) }
        }
    }

    private func bookPager(count: Int) -> some View {
        // Reversing the order makes the pager read right to left: the next page sits on the left.
        let order = rightToLeft ? Array((0..<count).reversed()) : Array(0..<count)
        return TabView(selection: $page) {
            // Every page keeps the same view identity and structure. The pager is lazy, so only pages
            // near the screen exist; swapping placeholders in and out as `page` changes would reshape
            // the pager mid-swipe and make it skip a page.
            ForEach(order, id: \.self) { n in
                BookPage(
                    index: n,
                    mediaID: media.id,
                    api: shelf.api,
                    images: images,
                    rightToLeft: rightToLeft,
                    isCurrent: n == page,
                    move: turn,
                    toggleChrome: toggleChrome,
                    onZoomChange: n == page ? onZoomChange : nil
                )
                .tag(n)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .background(Color.black)
        .ignoresSafeArea()
        .id(rightToLeft)
        .accessibilityIdentifier("bookPager")
    }

    private func turn(_ delta: Int) {
        guard let count, (0..<count).contains(page + delta) else { return }
        if stripActive {
            go(page + delta)
        } else {
            // A one-page turn slides like a swipe; longer jumps (slider, page input) cut directly.
            withAnimation(.easeInOut(duration: 0.28)) { page += delta }
        }
    }

    private func go(_ target: Int) {
        guard target != page else { return }
        page = target
        if stripActive {
            jump = target
            jumpRevision += 1
        }
    }
}

@MainActor
private final class PageImages: ObservableObject {
    private let cache = NSCache<NSNumber, UIImage>()
    private var loads: [Int: (id: UUID, task: Task<UIImage, Error>)] = [:]

    init() {
        // A decoded 2800px page is 10–20 MB. Room for the current page, both neighbours and the
        // prefetched one ahead, so swiping back and forth never re-decodes.
        cache.totalCostLimit = 112 * 1024 * 1024
        cache.countLimit = 7
    }

    func cached(at page: Int) -> UIImage? {
        cache.object(forKey: NSNumber(value: page))
    }

    func image(at page: Int, mediaID: Int, api: API) async throws -> UIImage {
        try Task.checkCancellation()
        let key = NSNumber(value: page)
        if let bitmap = cache.object(forKey: key) { return bitmap }

        let id: UUID
        let task: Task<UIImage, Error>
        if let load = loads[page] {
            (id, task) = load
        } else {
            id = UUID()
            task = Task {
                let data = try await api.data("mobile/manga/\(mediaID)/page/\(page)").0
                return try await decodedImage(data, maxPixels: 2800, minWidth: 1600)
            }
            loads[page] = (id, task)
        }

        defer {
            if loads[page]?.id == id { loads[page] = nil }
        }
        let bitmap = try await task.value
        if loads[page]?.id == id, let pixels = bitmap.cgImage {
            cache.setObject(bitmap, forKey: key, cost: pixels.bytesPerRow * pixels.height)
        }
        try Task.checkCancellation()
        return bitmap
    }

    func prefetch(_ pages: [Int], mediaID: Int, api: API) async {
        await withTaskGroup(of: Void.self) { group in
            for page in pages {
                group.addTask { _ = try? await self.image(at: page, mediaID: mediaID, api: api) }
            }
        }
    }

    func cancelLoads(keeping range: ClosedRange<Int>? = nil) {
        for index in Array(loads.keys) where !(range?.contains(index) ?? false) {
            loads.removeValue(forKey: index)?.task.cancel()
        }
    }

    func clear() {
        cancelLoads()
        cache.removeAllObjects()
    }
}

/// One page of the single-page pager. Shows a cached bitmap on its first frame when there is one.
private struct BookPage: View {
    let index: Int
    let mediaID: Int
    let api: API
    let images: PageImages
    let rightToLeft: Bool
    let isCurrent: Bool
    let move: (Int) -> Void
    let toggleChrome: () -> Void
    let onZoomChange: ((Bool) -> Void)?
    @State private var loaded: UIImage?
    @State private var problem: String?
    @State private var retry = 0

    private var image: UIImage? { loaded ?? images.cached(at: index) }

    var body: some View {
        ZStack {
            Color.black
            if let image {
                ZoomCanvas(
                    image: image,
                    canTurn: true,
                    rightToLeft: rightToLeft,
                    isCurrent: isCurrent,
                    move: move,
                    toggleChrome: toggleChrome,
                    onZoomChange: onZoomChange
                )
                .accessibilityLabel("第 \(index + 1) 页")
                .accessibilityIdentifier(isCurrent ? "readerImage" : "readerImage-\(index)")
            } else if let problem {
                RetryView(message: problem) { retry += 1 }
                    .environment(\.colorScheme, .dark)
            } else {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggleChrome)
                    .overlay { ProgressView().tint(.white) }
            }
        }
        .ignoresSafeArea()
        // Hand the bitmap back to the bounded cache when the page leaves the screen.
        .onDisappear { loaded = nil }
        .task(id: retry) {
            guard image == nil else { return }
            problem = nil
            do {
                let bitmap = try await images.image(at: index, mediaID: mediaID, api: api)
                try Task.checkCancellation()
                loaded = bitmap
            } catch {
                guard !Task.isCancelled else { return }
                problem = "第 \(index + 1) 页载入失败\n\(error.localizedDescription)"
            }
        }
    }
}

private struct ZoomCanvas: UIViewRepresentable {
    let image: UIImage
    let canTurn: Bool
    let rightToLeft: Bool
    var isCurrent = true
    let move: (Int) -> Void
    let toggleChrome: () -> Void
    let onZoomChange: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(canvas: self) }

    func makeUIView(context: Context) -> PageScroll {
        let scroll = PageScroll()
        scroll.backgroundColor = .clear
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 5
        scroll.bouncesZoom = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.panGestureRecognizer.isEnabled = false
        scroll.delegate = context.coordinator

        let picture = context.coordinator.picture
        picture.image = image
        picture.contentMode = .scaleAspectFit
        picture.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(picture)
        NSLayoutConstraint.activate([
            picture.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            picture.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            picture.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            picture.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            picture.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            picture.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor)
        ])

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.zoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        singleTap.require(toFail: doubleTap)
        singleTap.delegate = context.coordinator
        scroll.addGestureRecognizer(doubleTap)
        scroll.addGestureRecognizer(singleTap)
        context.coordinator.singleTap = singleTap

        return scroll
    }

    func updateUIView(_ scroll: PageScroll, context: Context) {
        context.coordinator.canvas = self
        if context.coordinator.picture.image !== image {
            context.coordinator.picture.image = image
        }
        // A page swiped away returns at its fitted size, like Photos.
        if !isCurrent, scroll.zoomScale > scroll.minimumZoomScale {
            scroll.setZoomScale(scroll.minimumZoomScale, animated: false)
        }
    }

    final class PageScroll: UIScrollView {
        private var fittedSize = CGSize.zero
        private(set) var isLayingOut = false

        override func layoutSubviews() {
            isLayingOut = true
            defer { isLayingOut = false }
            let resized = bounds.size != fittedSize
            if resized {
                fittedSize = bounds.size
                if zoomScale != minimumZoomScale {
                    setZoomScale(minimumZoomScale, animated: false)
                }
                panGestureRecognizer.isEnabled = zoomScale > 1.01
            }
            super.layoutSubviews()
            if resized && contentOffset != .zero {
                setContentOffset(.zero, animated: false)
            }
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        let picture = UIImageView()
        var canvas: ZoomCanvas
        weak var singleTap: UITapGestureRecognizer?
        private var reportedZoomed = false
        private let leftEdgeBackMargin: CGFloat = 24

        init(canvas: ZoomCanvas) { self.canvas = canvas }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
            scrollView.panGestureRecognizer.isEnabled = true
            syncZoomState(scrollView, scale: scrollView.zoomScale)
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            scrollView.panGestureRecognizer.isEnabled = scrollView.isZooming || scrollView.zoomScale > 1.01
            syncZoomState(scrollView, scale: scrollView.zoomScale)
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            scrollView.panGestureRecognizer.isEnabled = scale > 1.01
            syncZoomState(scrollView, scale: scale)
        }

        private func syncZoomState(_ scrollView: UIScrollView, scale: CGFloat) {
            let zoomed = scale > 1.01
            guard zoomed != reportedZoomed else { return }
            reportedZoomed = zoomed
            let callback = canvas.onZoomChange
            if (scrollView as? PageScroll)?.isLayingOut == true {
                DispatchQueue.main.async {
                    callback?(zoomed)
                }
            } else {
                callback?(zoomed)
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let scroll = gestureRecognizer.view as? UIScrollView else { return true }
            let xInViewport = touch.location(in: scroll).x - scroll.bounds.minX
            if gestureRecognizer === singleTap, canvas.canTurn, xInViewport < leftEdgeBackMargin {
                return false
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            otherGestureRecognizer is UIScreenEdgePanGestureRecognizer
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === singleTap, otherGestureRecognizer is UIScreenEdgePanGestureRecognizer {
                return true
            }
            return false
        }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard let scroll = gesture.view as? UIScrollView, scroll.bounds.width > 0 else { return }
            guard scroll.zoomScale <= 1.01 else {
                canvas.toggleChrome()
                return
            }
            let xInViewport = gesture.location(in: scroll).x - scroll.bounds.minX
            if canvas.canTurn {
                guard xInViewport >= leftEdgeBackMargin else { return }
                let fraction = xInViewport / scroll.bounds.width
                if fraction < 0.28 {
                    canvas.move(canvas.rightToLeft ? 1 : -1)
                } else if fraction > 0.72 {
                    canvas.move(canvas.rightToLeft ? -1 : 1)
                } else {
                    canvas.toggleChrome()
                }
            } else {
                canvas.toggleChrome()
            }
        }

        @objc func zoom(_ gesture: UITapGestureRecognizer) {
            guard let scroll = gesture.view as? UIScrollView else { return }
            if scroll.zoomScale > 1.01 {
                scroll.setZoomScale(1, animated: true)
                return
            }
            let point = gesture.location(in: picture)
            let width = scroll.bounds.width / 2.5
            let height = scroll.bounds.height / 2.5
            scroll.zoom(to: CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height),
                        animated: true)
        }
    }
}
