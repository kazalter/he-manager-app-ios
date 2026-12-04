import SwiftUI

extension MediaKind {
    var ink: Color {
        switch self {
        case .video: Color(red: 0.28, green: 0.27, blue: 0.55)
        case .manga: Color(red: 0.24, green: 0.36, blue: 0.43)
        case .image: Color(red: 0.25, green: 0.46, blue: 0.43)
        case .audio: Color(red: 0.48, green: 0.28, blue: 0.40)
        }
    }
}

struct LibraryBanner: View {
    let title: String
    let subtitle: String
    var emblem = "rectangle.stack.fill"
    var body: some View {
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.largeTitle.bold()).tracking(-1.4)
                Text(subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.85))
            }
            Spacer(minLength: 4)
            Image(systemName: emblem).font(.system(size: 40, weight: .light))
                .symbolRenderingMode(.hierarchical).accessibilityHidden(true)
        }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(.white).background {
                ZStack(alignment: .trailing) {
                    LinearGradient(colors: [Color(red: 0.14, green: 0.13, blue: 0.29), Color(red: 0.32, green: 0.28, blue: 0.55)], startPoint: .leading, endPoint: .trailing)
                    Canvas { context, size in
                        for step in 0..<7 {
                            let x = size.width - CGFloat(step * 16) - 10
                            var line = Path()
                            line.move(to: CGPoint(x: x, y: 0))
                            line.addLine(to: CGPoint(x: x - 50, y: size.height))
                            context.stroke(line, with: .color(.white.opacity(0.09)), lineWidth: 1)
                        }
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.hero, style: .continuous))
    }
}

struct GalleryTile: View {
    let item: Media
    let list: Bool
    var wide = false
    private var mark: some View {
        Image(systemName: item.kind?.icon ?? "rectangle.stack")
            .font(.caption2.weight(.bold)).foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(.black.opacity(0.55), in: Circle()).accessibilityHidden(true)
    }
    private var byline: String {
        if item.kind == .manga, let count = item.pageCount, count > 0 { return "\(count) 页" }
        if let duration = item.duration, duration > 0 { return duration.clockTime }
        return item.sourceSite?.uppercased() ?? (item.kind?.label ?? item.mediaType)
    }
    var body: some View {
        if list {
            HStack(spacing: 13) {
                Cover(name: item.coverPath, kind: item.kind)
                    .frame(width: 60, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.thumbnail, style: .continuous))
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title).font(.headline).lineLimit(2)
                    Text(item.artist ?? byline).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if item.favorite { Image(systemName: "heart.fill").foregroundStyle(Color.heAccent) }
                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, HETheme.Inset.row)
            .padding(.vertical, 9)
            .background(HETheme.card, in: RoundedRectangle(cornerRadius: HETheme.Radius.card, style: .continuous))
        } else {
            VStack(alignment: .leading, spacing: 7) {
                Cover(name: item.coverPath, kind: item.kind)
                    .aspectRatio(wide ? 1.45 : 0.84, contentMode: .fit)
                    .overlay(alignment: .topLeading) { mark.padding(7) }
                    .overlay(alignment: .bottom) {
                        HStack {
                            if item.favorite { Image(systemName: "heart.fill") }
                            Spacer()
                            Text(byline).font(.caption2.weight(.semibold)).monospacedDigit()
                        }.padding(8).foregroundStyle(.white)
                            .background(LinearGradient(colors: [.clear, .black.opacity(0.68)], startPoint: .top, endPoint: .bottom))
                    }.clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.control, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: HETheme.Radius.control, style: .continuous))
                Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                if let artist = item.artist, !artist.isEmpty { Text(artist).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }.frame(maxWidth: .infinity, alignment: .topLeading).contentShape(Rectangle())
        }
    }
}

struct ContinueCard: View {
    let item: Media
    let continuing: Bool
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Cover(name: item.coverPath, kind: item.kind)
            LinearGradient(colors: [.black.opacity(0.04), .black.opacity(0.18), .black.opacity(0.86)], startPoint: .topTrailing, endPoint: .bottomLeading)
            VStack(alignment: .leading, spacing: 7) {
                Label(continuing ? "上次打开" : "最近入库", systemImage: continuing ? "clock.arrow.circlepath" : "tray.and.arrow.down")
                    .font(.caption.bold())
                Text(item.title).font(.title2.bold()).lineLimit(2)
                HStack {
                    Text(continuing && item.kind == .manga ? "第 \(item.progress + 1) 页" : item.caption).font(.subheadline)
                    Spacer()
                    Image(systemName: "arrow.up.right.circle.fill").font(.title2)
                }
            }.padding(HETheme.Inset.card).foregroundStyle(.white)
        }.frame(height: 178).clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.hero, style: .continuous))
    }
}

/// Album, page and frame share the same violet palette as the server's HE mark.
struct WelcomeSleeve: View {
    let subtitle: String
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [Color(red: 0.13, green: 0.12, blue: 0.26), Color(red: 0.33, green: 0.29, blue: 0.56)],
                           startPoint: .bottomLeading, endPoint: .topTrailing)
            Canvas { context, size in
                let center = CGPoint(x: size.width * 0.83, y: size.height * 0.20)
                let radius = min(size.height * 0.61, size.width * 0.28)
                let disc = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: disc), with: .linearGradient(
                    Gradient(colors: [Color(red: 0.71, green: 0.7, blue: 0.96), Color(red: 0.37, green: 0.35, blue: 0.7), Color(red: 0.62, green: 0.61, blue: 0.9)]),
                    startPoint: CGPoint(x: disc.minX, y: disc.minY), endPoint: CGPoint(x: disc.maxX, y: disc.maxY)))
                for groove in 1...18 {
                    let inset = radius * CGFloat(groove) / 24
                    context.stroke(Path(ellipseIn: disc.insetBy(dx: inset, dy: inset)), with: .color(.white.opacity(0.20)), lineWidth: 0.7)
                }
                context.fill(Path(ellipseIn: disc.insetBy(dx: radius * 0.75, dy: radius * 0.75)), with: .color(.white.opacity(0.6)))
                context.fill(Path(ellipseIn: CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6)), with: .color(.indigo))
                for i in 0..<5 {
                    let h = CGFloat(i * 6)
                    var edge = Path()
                    edge.move(to: CGPoint(x: size.width * 0.47, y: size.height + h))
                    edge.addLine(to: CGPoint(x: size.width, y: size.height * 0.53 + h))
                    context.stroke(edge, with: .color(.white.opacity(0.18)), lineWidth: 1.2)
                }
            }.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Image("Brand").resizable().frame(width: 47, height: 47)
                    .clipShape(RoundedRectangle(cornerRadius: 11)).accessibilityHidden(true)
                Text("HE Manager").font(.custom("Geist-Bold", size: 36, relativeTo: .largeTitle)).tracking(-1.5)
                Text(subtitle).font(.headline.weight(.medium)).foregroundStyle(.white.opacity(0.85))
            }.padding(23).foregroundStyle(.white)
        }.frame(minHeight: 196).clipShape(RoundedRectangle(cornerRadius: 20))
    }
}

enum CollectionDisplayMode: String, CaseIterable, Identifiable {
    case list
    case grid1
    case grid2
    case grid3
    case grid4

    var id: String { rawValue }

    var label: String {
        switch self {
        case .list: "详细列表"
        case .grid1: "1 列大图"
        case .grid2: "2 列网格"
        case .grid3: "3 列网格"
        case .grid4: "4 列网格"
        }
    }

    var isList: Bool { self == .list }

    var baseColumns: Int {
        switch self {
        case .list, .grid1: 1
        case .grid2: 2
        case .grid3: 3
        case .grid4: 4
        }
    }

    var icon: String {
        switch self {
        case .list: "list.bullet"
        case .grid1: "rectangle.grid.1x2"
        case .grid2, .grid3, .grid4: "square.grid.2x2"
        }
    }

    func gridColumns(for sizeClass: UserInterfaceSizeClass?) -> Int {
        isList ? 1 : min(6, baseColumns + (sizeClass == .regular ? 2 : 0))
    }
}

struct DisplayModeMenu: View {
    @Binding var mode: CollectionDisplayMode
    var accessibilityID: String = "display-mode-menu"

    var body: some View {
        Menu {
            ForEach(CollectionDisplayMode.allCases) { option in
                Button {
                    mode = option
                } label: {
                    if mode == option {
                        Label(option.label, systemImage: "checkmark")
                    } else {
                        Text(option.label)
                    }
                }
            }
        } label: {
            Image(systemName: mode.icon)
                .font(.subheadline.weight(.medium))
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("显示方式")
        .accessibilityIdentifier(accessibilityID)
    }
}

struct PaginationBar: View {
    let currentPage: Int
    let totalPages: Int
    let hasMore: Bool
    let busy: Bool
    let onSelectPage: (Int) -> Void

    @State private var showingPageInput = false
    @State private var pageInput = ""

    private var canGoPrev: Bool { currentPage > 1 && !busy }
    private var canGoNext: Bool { (hasMore || currentPage < totalPages) && !busy }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                onSelectPage(max(1, currentPage - 1))
            } label: {
                Label("上一页", systemImage: "chevron.left")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(HETheme.card, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canGoPrev)
            .opacity(canGoPrev ? 1 : 0.42)
            .accessibilityIdentifier("pagination-prev")

            Spacer(minLength: 4)

            Button {
                pageInput = "\(currentPage)"
                showingPageInput = true
            } label: {
                HStack(spacing: 4) {
                    Text("第 \(currentPage) / \(max(1, totalPages)) 页")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    if totalPages > 1 {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(HETheme.card, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(busy || totalPages <= 1)
            .accessibilityIdentifier("pagination-jump")

            Spacer(minLength: 4)

            Button {
                onSelectPage(currentPage + 1)
            } label: {
                HStack(spacing: 4) {
                    Text("下一页")
                    Image(systemName: "chevron.right")
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(HETheme.card, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canGoNext)
            .opacity(canGoNext ? 1 : 0.42)
            .accessibilityIdentifier("pagination-next")
        }
        .padding(.horizontal)
        .padding(.top, 4)
        .alert("跳转到指定页", isPresented: $showingPageInput) {
            TextField("1–\(max(1, totalPages))", text: $pageInput)
                .keyboardType(.numberPad)
            Button("取消", role: .cancel) {}
            Button("跳转") {
                if let typed = Int(pageInput.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    let clamped = min(max(1, typed), max(1, totalPages))
                    if clamped != currentPage {
                        onSelectPage(clamped)
                    }
                }
            }
        } message: {
            Text("请输入 1 到 \(max(1, totalPages)) 之间的页码。")
        }
    }
}
