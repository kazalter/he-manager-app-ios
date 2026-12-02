import SwiftUI

private struct Pages: Decodable {
    let totalPages: Int
    let pageDimensions: [[Int]?]?
}

struct ReaderView: View {
    let media: Media
    @EnvironmentObject private var shelf: Shelf
    @AppStorage("readAsStrip") private var strip = false
    @AppStorage("readRightToLeft") private var rightToLeft = false
    @StateObject private var images = PageImages()
    @State private var dimensions: [[Int]?] = []
    @State private var jump = 0
    @State private var jumpRevision = 0
    @State private var count: Int?
    @State private var page = 0
    @State private var displayed: (page: Int, image: UIImage)?
    @State private var bookProblem: String?
    @State private var pageProblem: (page: Int, message: String)?
    @State private var revision = 0
    @State private var retry = 0
    @State private var chromeVisible = true

    private var isBook: Bool { media.kind == .manga }
    private var stripActive: Bool { strip && isBook }
    private var showChrome: Bool { chromeVisible || stripActive || bookProblem != nil || pageProblem?.page == page }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if let bookProblem {
                    RetryView(message: bookProblem) { revision += 1 }.environment(\.colorScheme, .dark)
                } else if stripActive, let count {
                    ComicStrip(mediaID: media.id, api: shelf.api, dimensions: dimensions, initial: page,
                               jump: jump, jumpRevision: jumpRevision) { current in
                        page = current
                        shelf.savePosition(media.id, current, status: current == count - 1 ? "viewed" : "viewing")
                    }
                } else if let pageProblem, pageProblem.page == page {
                    RetryView(message: pageProblem.message) { retry += 1 }.environment(\.colorScheme, .dark)
                } else if let image = (displayed?.page == page ? displayed?.image : nil) ?? (isBook ? images.cached(at: page) : nil) {
                    ZoomCanvas(image: image, canTurn: isBook, rightToLeft: rightToLeft, move: turn) {
                        chromeVisible.toggle()
                    }
                    .id(page)
                    .accessibilityLabel(isBook ? "第 \(page + 1) 页" : media.title)
                    .accessibilityIdentifier("readerImage")
                } else {
                    ProgressView().tint(.white)
                }
            }
            if showChrome, let count, isBook {
                pageBar(count: count)
            }
        }
        .toolbar(showChrome ? .automatic : .hidden, for: .navigationBar)
        .toolbar {
            if isBook {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("单页翻阅") { strip = false }
                        Button("长条滚动") { strip = true }
                        Toggle("从右往左翻页", isOn: $rightToLeft)
                    } label: {
                        Image(systemName: stripActive ? "scroll" : "book.pages").accessibilityLabel("阅读方式")
                    }
                }
            }
        }
        .task(id: revision) { await loadBook() }
        .task(id: "\(count ?? -1)/\(page)/\(retry)/\(stripActive)") { await loadPage() }
        .onDisappear { images.cancelLoads() }
    }

    private func pageBar(count: Int) -> some View {
        HStack {
            pageButton(step: rightToLeft && !stripActive ? 1 : -1, icon: "chevron.left", count: count)
            Spacer()
            Menu {
                ForEach(Array(stride(from: 0, to: count, by: 50)), id: \.self) { start in
                    Menu("\(start + 1)–\(min(start + 50, count))") {
                        ForEach(start..<min(start + 50, count), id: \.self) { n in
                            Button("第 \(n + 1) 页") { go(n) }
                        }
                    }
                }
            } label: {
                Text("\(page + 1) / \(count)").monospacedDigit()
            }.accessibilityLabel("选择页码")
            Spacer()
            pageButton(step: rightToLeft && !stripActive ? -1 : 1, icon: "chevron.right", count: count)
        }.padding(.horizontal).frame(minHeight: 50)
    }

    private func pageButton(step: Int, icon: String, count: Int) -> some View {
        Button { turn(step) } label: {
            Image(systemName: icon).frame(minWidth: 44, minHeight: 44)
        }
        .disabled(!(0..<count).contains(page + step))
        .accessibilityLabel(step < 0 ? "上一页" : "下一页")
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
            page = min(max(0, current.progress), n - 1)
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

    func makeCoordinator() -> Coordinator { Coordinator(canvas: self) }

    func makeUIView(context: Context) -> PageScroll {
        let scroll = PageScroll()
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 5
        scroll.bouncesZoom = false
        scroll.contentInsetAdjustmentBehavior = .never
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
        scroll.addGestureRecognizer(doubleTap)
        scroll.addGestureRecognizer(singleTap)

        if canTurn {
            for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
                let gesture = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swipe(_:)))
                gesture.direction = direction
                scroll.addGestureRecognizer(gesture)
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

        override func layoutSubviews() {
            let resized = bounds.size != fittedSize
            if resized {
                fittedSize = bounds.size
                if zoomScale != minimumZoomScale {
                    setZoomScale(minimumZoomScale, animated: false)
                }
            }
            super.layoutSubviews()
            if resized && contentOffset != .zero {
                setContentOffset(.zero, animated: false)
            }
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        let picture = UIImageView()
        var canvas: ZoomCanvas

        init(canvas: ZoomCanvas) { self.canvas = canvas }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard let scroll = gesture.view as? UIScrollView, scroll.zoomScale <= 1.01, scroll.bounds.width > 0 else { return }
            let fraction = (gesture.location(in: scroll).x - scroll.bounds.minX) / scroll.bounds.width
            if canvas.canTurn, fraction < 0.28 {
                canvas.move(canvas.rightToLeft ? 1 : -1)
            } else if canvas.canTurn, fraction > 0.72 {
                canvas.move(canvas.rightToLeft ? -1 : 1)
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
