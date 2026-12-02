import SwiftUI

private struct Pages: Decodable { let totalPages: Int; let pageDimensions: [[Int]?]? }

struct ReaderView: View {
    let media: Media
    @EnvironmentObject private var shelf: Shelf
    @AppStorage("readAsStrip") private var strip = false
    @State private var dimensions: [[Int]?] = []
    @State private var jump = 0
    @State private var jumpRevision = 0
    @State private var count: Int?
    @State private var page = 0
    @State private var image: UIImage?
    @State private var problem: String?
    @State private var revision = 0
    @State private var retry = 0
    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if let problem { RetryView(message: problem) { if count == nil { revision += 1 } else { retry += 1 } }.preferredColorScheme(.dark) }
                else if strip, media.kind == .manga, let count {
                    ComicStrip(mediaID: media.id, api: shelf.api, dimensions: dimensions, initial: page, jump: jump, jumpRevision: jumpRevision) { current in
                        page = current
                        shelf.savePosition(media.id, current, status: current == count - 1 ? "viewed" : "viewing")
                    }
                } else if let image {
                    ZoomCanvas(image: image) { delta in turn(delta) }.id(page)
                        .accessibilityLabel(media.kind == .manga ? "第 \(page + 1) 页" : media.title)
                        .accessibilityIdentifier("readerImage")
                }
                else { ProgressView().tint(.white) }
            }
            if let count, media.kind == .manga, count > 0 {
                HStack {
                    Button { turn(-1) } label: { Image(systemName: "chevron.left") }
                        .disabled(page == 0).accessibilityLabel("上一页").frame(minWidth: 44)
                    Spacer()
                    Menu {
                        // Group long books so jumping to a distant page stays practical.
                        ForEach(Array(stride(from: 0, to: count, by: 50)), id: \.self) { start in
                            Menu("\(start + 1)–\(min(start + 50, count))") {
                                ForEach(start..<min(start + 50, count), id: \.self) { n in
                                    Button("第 \(n + 1) 页") { go(n) }
                                }
                            }
                        }
                    } label: { Text("\(page + 1) / \(count)").monospacedDigit() }.accessibilityLabel("选择页码")
                    Spacer()
                    Button { turn(1) } label: { Image(systemName: "chevron.right") }
                        .disabled(page >= count - 1).accessibilityLabel("下一页").frame(minWidth: 44)
                }.padding(.horizontal).frame(minHeight: 50)
            }
        }
        .toolbar {
            if media.kind == .manga {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("单页翻阅") { strip = false }
                        Button("长条滚动") { strip = true }
                    } label: { Image(systemName: strip ? "scroll" : "book.pages").accessibilityLabel("阅读方式") }
                }
            }
        }
        .task(id: revision) {
            problem = nil
            do {
                let current = try await shelf.fetchMedia(media.id, recordOpen: true)
                let info = media.kind == .manga ? try await shelf.api.get(Pages.self, "manga/\(media.id)/pages", query: [.init(name: "include_dimensions", value: "true")]) : nil
                let n = info?.totalPages ?? 1
                dimensions = info?.pageDimensions?.count == n ? (info?.pageDimensions ?? []) : Array(repeating: nil, count: n)
                guard n > 0 else { throw ServerError("这部作品没有可读取的页面。") }
                page = min(max(0, current.progress), n - 1)
                jump = page
                count = n
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
        .task(id: "\(count ?? -1)/\(page)/\(retry)/\(strip)") {
            guard let count, !(strip && media.kind == .manga) else { return }
            image = nil
            problem = nil
            do {
                let isBook = media.kind == .manga
                let path = isBook ? "mobile/manga/\(media.id)/page/\(page)" : "mobile/stream/\(media.id)"
                let bytes = try await shelf.api.data(path).0
                let result = try await decodedImage(bytes, maxPixels: 6144)
                try Task.checkCancellation()
                image = result
                if isBook { shelf.savePosition(media.id, page, status: page == count - 1 ? "viewed" : "viewing") }
                else { _ = try await shelf.api.patch(media.id, ["view_status": "viewed"]) }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
    private func turn(_ delta: Int) { go(min(max(0, page + delta), max(0, (count ?? 1) - 1))) }
    private func go(_ target: Int) {
        if strip { jump = target; jumpRevision += 1 }
        else { page = target }
    }
}

private struct ZoomCanvas: UIViewRepresentable {
    let image: UIImage
    let move: (Int) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(move: move) }
    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 5
        scroll.bouncesZoom = false
        scroll.delegate = context.coordinator
        let view = context.coordinator.picture
        view.image = image
        view.contentMode = .scaleAspectFit
        view.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(view)
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            view.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            view.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            view.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            view.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor)
        ])
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let gesture = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swipe(_:)))
            gesture.direction = direction
            scroll.addGestureRecognizer(gesture)
        }
        return scroll
    }
    func updateUIView(_ scroll: UIScrollView, context: Context) { context.coordinator.move = move }
    final class Coordinator: NSObject, UIScrollViewDelegate {
        let picture = UIImageView()
        var move: (Int) -> Void
        init(move: @escaping (Int) -> Void) { self.move = move }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        @objc func swipe(_ sender: UISwipeGestureRecognizer) {
            guard let scroll = sender.view as? UIScrollView, scroll.zoomScale <= 1.01 else { return }
            move(sender.direction == .left ? 1 : -1)
        }
    }
}
