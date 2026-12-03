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
            }.clipShape(RoundedRectangle(cornerRadius: 18))
    }
}

struct GalleryTile: View {
    let item: Media
    let list: Bool
    var wide = false
    private var mark: some View {
        Image(systemName: item.kind?.icon ?? "rectangle.stack")
            .font(.caption.bold()).foregroundStyle(.white).padding(6)
            .background(.black.opacity(0.58), in: Circle()).accessibilityHidden(true)
    }
    private var byline: String {
        if item.kind == .manga, let count = item.pageCount, count > 0 { return "\(count) 页" }
        if let duration = item.duration, duration > 0 { return duration.clockTime }
        return item.sourceSite?.uppercased() ?? (item.kind?.label ?? item.mediaType)
    }
    var body: some View {
        if list {
            HStack(spacing: 13) {
                Cover(name: item.coverPath, kind: item.kind).frame(width: 60, height: 72).clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title).font(.headline).lineLimit(2)
                    Text(item.artist ?? byline).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if item.favorite { Image(systemName: "heart.fill").foregroundStyle(Color.heAccent) }
                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.tertiary)
            }.padding(.vertical, 5)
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
                    }.clipShape(RoundedRectangle(cornerRadius: 10))
                    .contentShape(RoundedRectangle(cornerRadius: 10))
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
            }.padding(16).foregroundStyle(.white)
        }.frame(height: 178).clipShape(RoundedRectangle(cornerRadius: 16))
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
