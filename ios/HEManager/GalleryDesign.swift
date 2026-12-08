import SwiftUI

extension MediaKind {
    var ink: Color {
        switch self {
        case .video: Color(red: 0.25, green: 0.24, blue: 0.56)
        case .manga: Color(red: 0.20, green: 0.34, blue: 0.44)
        case .image: Color(red: 0.20, green: 0.44, blue: 0.41)
        case .audio: Color(red: 0.48, green: 0.25, blue: 0.41)
        }
    }

    var badgeTint: Color {
        switch self {
        case .video: Color(red: 0.54, green: 0.50, blue: 1.0)
        case .manga: Color(red: 0.36, green: 0.72, blue: 0.96)
        case .image: Color(red: 0.30, green: 0.80, blue: 0.68)
        case .audio: Color(red: 0.96, green: 0.46, blue: 0.72)
        }
    }
}

struct LibraryBanner: View {
    let title: String
    let subtitle: String
    var emblem = "rectangle.stack.fill"
    var body: some View {
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.largeTitle.bold())
                    .tracking(-1.2)
                    .contentTransition(.numericText())
                Text(subtitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.84))
            }
            Spacer(minLength: 4)
            Image(systemName: emblem)
                .font(.system(size: 38, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.white.opacity(0.92))
                .accessibilityHidden(true)
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white)
        .background {
            ZStack(alignment: .trailing) {
                LinearGradient(
                    colors: [
                        Color(red: 0.13, green: 0.12, blue: 0.29),
                        Color(red: 0.26, green: 0.22, blue: 0.52),
                        Color(red: 0.37, green: 0.30, blue: 0.64)
                    ],
                    startPoint: .bottomLeading,
                    endPoint: .topTrailing
                )
                RadialGradient(
                    colors: [Color(red: 0.65, green: 0.55, blue: 1.0).opacity(0.32), .clear],
                    center: .topTrailing,
                    startRadius: 8,
                    endRadius: 190
                )
                Canvas { context, size in
                    for step in 0..<7 {
                        let x = size.width - CGFloat(step * 18) - 10
                        var line = Path()
                        line.move(to: CGPoint(x: x, y: 0))
                        line.addLine(to: CGPoint(x: x - 54, y: size.height))
                        context.stroke(line, with: .color(.white.opacity(0.08)), lineWidth: 1)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.hero, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: HETheme.Radius.hero, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 0.6)
        )
    }
}

/// High-FPS gallery cell engineered for 120Hz scrolling:
/// Equatable so unchanged cells skip diffing, zero `GeometryReader`, zero per-cell blur passes,
/// and resolution-matched cover decoding.
struct GalleryTile: View, Equatable {
    let item: Media
    let list: Bool
    var wide = false
    var resolution: CoverResolution = .grid

    private var progressFraction: Double? {
        guard item.viewStatus == "viewing", item.progress > 0 else { return nil }
        if item.kind == .manga, let pages = item.pageCount, pages > 1 {
            return min(1, max(0.05, Double(item.progress + 1) / Double(pages)))
        }
        if let duration = item.duration, duration > 0 {
            return min(1, max(0.05, Double(item.progress) / Double(duration)))
        }
        return nil
    }

    private var byline: String {
        if item.kind == .manga, let count = item.pageCount, count > 0 { return "\(count) 页" }
        if let duration = item.duration, duration > 0 { return duration.clockTime }
        return item.sourceSite?.uppercased() ?? (item.kind?.label ?? item.mediaType)
    }

    private var compactBadge: some View {
        Image(systemName: item.kind?.icon ?? "rectangle.stack")
            .font(.system(size: 10.5, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(Color.black.opacity(0.54), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
            .accessibilityHidden(true)
    }

    var body: some View {
        if list {
            listBody
        } else {
            gridBody
        }
    }

    private var listBody: some View {
        HStack(spacing: 13) {
            Cover(name: item.coverPath, kind: item.kind, resolution: .thumb)
                .frame(width: 62, height: 78)
                .overlay(alignment: .bottom) {
                    if let progressFraction {
                        progressBar(progressFraction)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: HETheme.Radius.thumbnail, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: HETheme.Radius.thumbnail, style: .continuous)
                        .strokeBorder(HETheme.border, lineWidth: 0.5)
                )

            VStack(alignment: .leading, spacing: 5) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                HStack(spacing: 6) {
                    if let kind = item.kind {
                        Text(kind.label)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(kind.badgeTint)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(kind.badgeTint.opacity(0.13), in: Capsule())
                    }
                    Text(byline)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                    if item.rating > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "star.fill")
                            Text("\(item.rating)")
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(HETheme.star)
                        .monospacedDigit()
                    }
                }

                if let artist = item.artist, !artist.isEmpty {
                    Text(artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if item.favorite {
                Image(systemName: "heart.fill")
                    .font(.subheadline)
                    .foregroundStyle(HETheme.rose)
            }
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, HETheme.Inset.row)
        .padding(.vertical, 10)
        .heSurface(radius: HETheme.Radius.card)
    }

    private var gridBody: some View {
        let shape = RoundedRectangle(cornerRadius: HETheme.Radius.control, style: .continuous)
        return VStack(alignment: .leading, spacing: 7) {
            Cover(name: item.coverPath, kind: item.kind, resolution: resolution)
                .aspectRatio(wide ? 1.48 : 0.80, contentMode: .fit)
                .overlay(alignment: .topLeading) {
                    compactBadge.padding(7)
                }
                .overlay(alignment: .topTrailing) {
                    if item.rating > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(HETheme.star)
                            Text("\(item.rating)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.56), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
                        .padding(7)
                    }
                }
                .overlay(alignment: .bottom) {
                    VStack(spacing: 0) {
                        HStack(spacing: 6) {
                            if item.favorite {
                                Image(systemName: "heart.fill")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(HETheme.rose)
                            }
                            Spacer(minLength: 4)
                            Text(byline)
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.white.opacity(0.95))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 16)
                        .padding(.bottom, progressFraction == nil ? 7 : 6)
                        .background(
                            LinearGradient(
                                colors: [.clear, .black.opacity(0.74)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                        if let progressFraction {
                            progressBar(progressFraction)
                        }
                    }
                }
                .clipShape(shape)
                .overlay(shape.strokeBorder(HETheme.border, lineWidth: 0.5))

            VStack(alignment: .leading, spacing: 2.5) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let artist = item.artist, !artist.isEmpty {
                    Text(artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
    }

    private func progressBar(_ fraction: Double) -> some View {
        Rectangle()
            .fill(.white.opacity(0.24))
            .frame(height: 3)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(HETheme.accentFill)
                    .scaleEffect(x: CGFloat(fraction), y: 1, anchor: .leading)
            }
    }
}

struct GallerySkeletonTile: View {
    let list: Bool
    var wide = false

    var body: some View {
        if list {
            HStack(spacing: 13) {
                RoundedRectangle(cornerRadius: HETheme.Radius.thumbnail, style: .continuous)
                    .fill(HETheme.fill)
                    .frame(width: 62, height: 78)
                VStack(alignment: .leading, spacing: 8) {
                    RoundedRectangle(cornerRadius: 4).fill(HETheme.fill).frame(height: 14)
                    RoundedRectangle(cornerRadius: 4).fill(HETheme.fill).frame(width: 110, height: 11)
                }
                Spacer()
            }
            .padding(.horizontal, HETheme.Inset.row)
            .padding(.vertical, 10)
            .heSurface(radius: HETheme.Radius.card)
            .heShimmer()
        } else {
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: HETheme.Radius.control, style: .continuous)
                    .fill(HETheme.fill)
                    .aspectRatio(wide ? 1.48 : 0.80, contentMode: .fit)
                RoundedRectangle(cornerRadius: 4).fill(HETheme.fill).frame(height: 13)
                RoundedRectangle(cornerRadius: 4).fill(HETheme.fill).frame(width: 78, height: 10)
            }
            .heShimmer()
        }
    }
}

struct ContinueCard: View {
    let item: Media
    let continuing: Bool

    private var progressFraction: Double? {
        guard continuing, item.progress > 0 else { return nil }
        if item.kind == .manga, let pages = item.pageCount, pages > 1 {
            return min(1, max(0.04, Double(item.progress + 1) / Double(pages)))
        }
        if let duration = item.duration, duration > 0 {
            return min(1, max(0.04, Double(item.progress) / Double(duration)))
        }
        return nil
    }

    private var statusSubtitle: String {
        if continuing {
            if item.kind == .manga {
                if let pages = item.pageCount, pages > 0 {
                    return "第 \(item.progress + 1) / \(pages) 页"
                }
                return "第 \(item.progress + 1) 页"
            }
            if item.progress > 0 {
                if let duration = item.duration, duration > 0 {
                    return "\(item.progress.clockTime) / \(duration.clockTime)"
                }
                return "已播 \(item.progress.clockTime)"
            }
        }
        return item.caption
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HETheme.Radius.hero, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            Cover(name: item.coverPath, kind: item.kind, resolution: .hero)

            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.08), location: 0.0),
                    .init(color: .black.opacity(0.28), location: 0.45),
                    .init(color: .black.opacity(0.88), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Label(
                        continuing ? "上次打开" : "最近入库",
                        systemImage: continuing ? "clock.arrow.circlepath" : "sparkles"
                    )
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.46), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.20), lineWidth: 0.5))

                    if let kind = item.kind {
                        Image(systemName: kind.icon)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white.opacity(0.92))
                            .frame(width: 24, height: 24)
                            .background(Color.black.opacity(0.42), in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
                    }
                    Spacer()
                }

                Spacer(minLength: 8)

                VStack(alignment: .leading, spacing: 8) {
                    Text(item.title)
                        .font(.title3.bold())
                        .lineLimit(2)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)

                    HStack(alignment: .center, spacing: 10) {
                        Text(statusSubtitle)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white.opacity(0.86))
                            .monospacedDigit()
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 28))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, HETheme.accentFill)
                    }

                    if let progressFraction {
                        Capsule()
                            .fill(.white.opacity(0.24))
                            .frame(height: 3.5)
                            .overlay(alignment: .leading) {
                                Capsule()
                                    .fill(Color.white)
                                    .scaleEffect(x: CGFloat(progressFraction), y: 1, anchor: .leading)
                            }
                    }
                }
            }
            .padding(HETheme.Inset.card)
            .foregroundStyle(.white)
        }
        .frame(height: 186)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.15), lineWidth: 0.6))
    }
}

/// Album, page and frame share the same violet palette as the server's HE mark.
struct WelcomeSleeve: View {
    let subtitle: String
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            LinearGradient(
                colors: [
                    Color(red: 0.11, green: 0.10, blue: 0.24),
                    Color(red: 0.25, green: 0.21, blue: 0.49),
                    Color(red: 0.39, green: 0.31, blue: 0.65)
                ],
                startPoint: .bottomLeading,
                endPoint: .topTrailing
            )
            RadialGradient(
                colors: [Color(red: 0.72, green: 0.64, blue: 1.0).opacity(0.30), .clear],
                center: .topTrailing,
                startRadius: 12,
                endRadius: 210
            )
            Canvas { context, size in
                let center = CGPoint(x: size.width * 0.83, y: size.height * 0.22)
                let radius = min(size.height * 0.60, size.width * 0.28)
                let disc = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: disc), with: .linearGradient(
                    Gradient(colors: [Color(red: 0.75, green: 0.73, blue: 0.99), Color(red: 0.38, green: 0.35, blue: 0.74), Color(red: 0.64, green: 0.62, blue: 0.94)]),
                    startPoint: CGPoint(x: disc.minX, y: disc.minY), endPoint: CGPoint(x: disc.maxX, y: disc.maxY)))
                for groove in 1...18 {
                    let inset = radius * CGFloat(groove) / 24
                    context.stroke(Path(ellipseIn: disc.insetBy(dx: inset, dy: inset)), with: .color(.white.opacity(0.20)), lineWidth: 0.7)
                }
                context.fill(Path(ellipseIn: disc.insetBy(dx: radius * 0.75, dy: radius * 0.75)), with: .color(.white.opacity(0.66)))
                context.fill(Path(ellipseIn: CGRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7)), with: .color(.indigo))
                for i in 0..<5 {
                    let h = CGFloat(i * 6)
                    var edge = Path()
                    edge.move(to: CGPoint(x: size.width * 0.47, y: size.height + h))
                    edge.addLine(to: CGPoint(x: size.width, y: size.height * 0.53 + h))
                    context.stroke(edge, with: .color(.white.opacity(0.16)), lineWidth: 1.2)
                }
            }.accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 9) {
                Image("Brand")
                    .resizable()
                    .frame(width: 50, height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(.white.opacity(0.28), lineWidth: 0.8)
                    )
                    .accessibilityHidden(true)
                Text("HE Manager")
                    .font(.custom("Geist-Bold", size: 36, relativeTo: .largeTitle))
                    .tracking(-1.5)
                Text(subtitle)
                    .font(.headline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.86))
            }
            .padding(24)
            .foregroundStyle(.white)
        }
        .frame(minHeight: 204)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.16), lineWidth: 0.7))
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
    var options = CollectionDisplayMode.allCases

    var body: some View {
        Menu {
            ForEach(options) { option in
                Button {
                    HEHaptics.selection()
                    withAnimation(HETheme.Motion.smooth) { mode = option }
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
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .background(HETheme.card, in: Circle())
                .overlay(Circle().strokeBorder(HETheme.border, lineWidth: 0.5))
                .contentShape(Circle())
        }
        .accessibilityLabel("显示方式")
        .accessibilityIdentifier(accessibilityID)
    }
}

struct PaginationBar: View {
    static func pageCount(for total: Int, pageSize: Int) -> Int {
        total > 0 ? (total - 1) / pageSize + 1 : 1
    }

    let currentPage: Int
    let totalPages: Int
    var totalIsKnown = true
    var allowsUnlistedPages = false
    let busy: Bool
    let onSelectPage: (Int) -> Void

    @State private var showingPages = false

    var body: some View {
        HStack(spacing: 12) {
            arrow("chevron.left", label: "上一页", id: "pagination-prev", target: currentPage - 1)

            Button {
                HEHaptics.light()
                showingPages = true
            } label: {
                HStack(spacing: 8) {
                    Text(totalIsKnown ? "第 \(currentPage) / \(totalPages) 页" : "第 \(currentPage) 页")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .frame(minHeight: 44)
                .padding(.horizontal, 16)
                .background(HETheme.card, in: Capsule())
                .overlay(Capsule().strokeBorder(HETheme.border, lineWidth: 0.5))
            }
            .buttonStyle(HETactileButtonStyle(scale: 0.96))
            .disabled(busy || totalPages <= 1)
            .accessibilityHint("展开页码选择和输入")
            .accessibilityIdentifier("pagination-jump")

            arrow("chevron.right", label: "下一页", id: "pagination-next", target: currentPage + 1)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .sheet(isPresented: $showingPages) {
            PagePickerSheet(
                currentPage: currentPage,
                totalPages: totalPages,
                totalIsKnown: totalIsKnown,
                allowsUnlistedPages: allowsUnlistedPages
            ) { page in
                showingPages = false
                select(page)
            }
        }
    }

    private func arrow(_ icon: String, label: String, id: String, target: Int) -> some View {
        let enabled = !busy && (1...max(1, totalPages)).contains(target)
        return Button { select(target) } label: {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(HETheme.card, in: Circle())
                .overlay(Circle().strokeBorder(HETheme.border, lineWidth: 0.5))
        }
        .buttonStyle(HETactileButtonStyle(scale: 0.95))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.42)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func select(_ page: Int) {
        guard !busy, page != currentPage else { return }
        HEHaptics.selection()
        onSelectPage(page)
    }
}

private struct PagePickerSheet: View {
    let currentPage: Int
    let totalPages: Int
    let totalIsKnown: Bool
    let allowsUnlistedPages: Bool
    let onSelect: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var inputFocused: Bool
    @State private var input = ""
    @State private var detent: PresentationDetent = .medium

    private var inputPage: Int? {
        guard let page = Int(input.trimmingCharacters(in: .whitespacesAndNewlines)), page > 0,
              (allowsUnlistedPages && !totalIsKnown) || page <= totalPages else { return nil }
        return page
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("选择页码").font(.headline).accessibilityAddTraits(.isHeader)
                    Text(totalIsKnown ? "共 \(totalPages) 页" : "已知 \(totalPages) 页")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成") { dismiss() }
                    .frame(minWidth: 44, minHeight: 44)
            }

            HStack(spacing: 10) {
                TextField(allowsUnlistedPages && !totalIsKnown ? "输入页码" : "1–\(totalPages)", text: $input)
                    .keyboardType(.numberPad)
                    .focused($inputFocused)
                    .monospacedDigit()
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(HETheme.card, in: RoundedRectangle(cornerRadius: HETheme.Radius.field))
                    .accessibilityLabel("输入页码")
                    .accessibilityIdentifier("pagination-input")
                    .onSubmit(submit)
                Button("前往", action: submit)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(inputPage == nil)
                    .accessibilityIdentifier("pagination-go")
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 8)], spacing: 8) {
                        ForEach(1...max(1, totalPages), id: \.self) { page in
                            Button { onSelect(page) } label: {
                                Text(page.formatted(.number.grouping(.never)))
                                    .font(.subheadline.weight(page == currentPage ? .bold : .medium))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .foregroundStyle(page == currentPage ? Color.heAccent : Color.primary)
                                    .background(page == currentPage ? Color.heAccent.opacity(0.16) : HETheme.card,
                                                in: RoundedRectangle(cornerRadius: HETheme.Radius.field))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("第 \(page) 页")
                            .accessibilityAddTraits(page == currentPage ? .isSelected : [])
                            .accessibilityIdentifier("pagination-page-\(page)")
                        }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .onAppear { proxy.scrollTo(currentPage, anchor: .center) }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 12)
        .background(HETheme.page)
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .onChange(of: inputFocused) { _, focused in
            if focused { detent = .large }
        }
    }

    private func submit() {
        if let inputPage { onSelect(inputPage) }
    }
}
