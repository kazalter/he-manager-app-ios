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
            Color.black.ignoresSafeArea()
            if let bookProblem {
                RetryView(message: bookProblem) { revision += 1 }
                    .environment(\.colorScheme, .dark)
            } else if stripActive, let count {
                ComicStrip(
                    mediaID: media.id,
                    api: shelf.api,
                    dimensions: dimensions,
                    initial: page,
                    jump: jump,
                    jumpRevision: jumpRevision,
                    onPage: { current in
                        page = current
                        shelf.savePosition(media.id, current, status: current == count - 1 ? "viewed" : "viewing")
                    },
                    onTapChrome: toggleChrome
                )
                .ignoresSafeArea()
            } else if let pageProblem, pageProblem.page == page {
                RetryView(message: pageProblem.message) { retry += 1 }
                    .environment(\.colorScheme, .dark)
            } else if let image = (displayed?.page == page ? displayed?.image : nil) ?? (isBook ? images.cached(at: page) : nil) {
                ZoomCanvas(
                    image: image,
                    canTurn: isBook,
                    rightToLeft: rightToLeft,
                    move: turn,
                    toggleChrome: toggleChrome,
                    onZoomChange: onZoomChange
                )
                .id(page)
                .ignoresSafeArea()
                .accessibilityLabel(isBook ? "第 \(page + 1) 页" : media.title)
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
        .onChange(of: page) { _, _ in onZoomChange?(false) }
        .onChange(of: stripActive) { _, active in
            if active { onZoomChange?(false) }
        }
        .task(id: revision) { await loadBook() }
        .task(id: "\(count ?? -1)/\(page)/\(retry)/\(stripActive)") { await loadPage() }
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
            page = min(max(0, target), n - 1)
            jump = page
            count = n
        } catch {
            if !Task.isCancelled { bookProblem = error.localizedDescription }
        }
    }

    private func loadPage() async {
        guard let count else { return }
        if stripActive {
            displayed = nil
            pageProblem = nil
            images.clear()
            return
        }

        let current = page
        images.cancelLoads(except: current)
        displayed = nil
        pageProblem = nil
        do {
            let result: UIImage
            if isBook {
                result = try await images.image(at: current, mediaID: media.id, api: shelf.api)
            } else {
                let bytes = try await shelf.api.data("mobile/stream/\(media.id)").0
                result = try await decodedImage(bytes, maxPixels: 6144)
            }
            try Task.checkCancellation()
            displayed = (current, result)
            if isBook {
                shelf.savePosition(media.id, current, status: current == count - 1 ? "viewed" : "viewing")
                await images.prefetch([current + 1, current - 1].filter { (0..<count).contains($0) },
                                      mediaID: media.id, api: shelf.api)
            } else {
                _ = try? await shelf.api.patch(media.id, ["view_status": "viewed"])
            }
        } catch {
            guard !Task.isCancelled else { return }
            let message = isBook ? "第 \(current + 1) 页载入失败\n\(error.localizedDescription)" : error.localizedDescription
            pageProblem = (current, message)
        }
    }

    private func turn(_ delta: Int) {
        if let count, (0..<count).contains(page + delta) { go(page + delta) }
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
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 5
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
                return try await decodedImage(data, maxPixels: 2800)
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

    func cancelLoads(except page: Int? = nil) {
        for index in Array(loads.keys) where index != page {
            loads.removeValue(forKey: index)?.task.cancel()
        }
    }

    func clear() {
        cancelLoads()
        cache.removeAllObjects()
    }
}

private struct ZoomCanvas: UIViewRepresentable {
    let image: UIImage
    let canTurn: Bool
    let rightToLeft: Bool
    let move: (Int) -> Void
    let toggleChrome: () -> Void
    let onZoomChange: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(canvas: self) }

    func makeUIView(context: Context) -> PageScroll {
        let scroll = PageScroll()
        scroll.backgroundColor = .black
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

        if canTurn {
            for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
                let gesture = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swipe(_:)))
                gesture.direction = direction
                gesture.delegate = context.coordinator
                scroll.addGestureRecognizer(gesture)
                context.coordinator.swipeGestures.append(gesture)
            }
        }
        return scroll
    }

    func updateUIView(_ scroll: PageScroll, context: Context) {
        context.coordinator.canvas = self
        context.coordinator.picture.image = image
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
        var swipeGestures: [UISwipeGestureRecognizer] = []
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
            if swipeGestures.contains(where: { $0 === gestureRecognizer }) {
                guard scroll.zoomScale <= 1.01 else { return false }
                return xInViewport >= leftEdgeBackMargin
            }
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
            if (gestureRecognizer === singleTap || swipeGestures.contains(where: { $0 === gestureRecognizer })),
               otherGestureRecognizer is UIScreenEdgePanGestureRecognizer {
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

        @objc func swipe(_ gesture: UISwipeGestureRecognizer) {
            guard let scroll = gesture.view as? UIScrollView, scroll.zoomScale <= 1.01 else { return }
            let forward = gesture.direction == (canvas.rightToLeft ? .right : .left)
            canvas.move(forward ? 1 : -1)
        }
    }
}
