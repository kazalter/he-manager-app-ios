import SwiftUI
import UIKit

/// Shared visual language for the app: spacing, corner radii, surfaces, motion curves,
/// haptics and the small controls that every screen repeats.
///
/// Everything here adapts to light and dark mode through system semantic colors, so screens only
/// pick a role ("card", "inset", "chip") instead of hard-coding a color.
enum HETheme {
    // MARK: - Metrics

    enum Radius {
        /// Small overlays on top of artwork (page badges, media marks).
        static let badge: CGFloat = 6
        /// Thumbnails inside rows.
        static let thumbnail: CGFloat = 8
        /// Grid covers and inline controls.
        static let control: CGFloat = 12
        /// Search fields and compact cards.
        static let field: CGFloat = 13
        /// Standard cards.
        static let card: CGFloat = 16
        /// Hero surfaces (banners, spotlight cards).
        static let hero: CGFloat = 20
    }

    enum Inset {
        /// Tight rows and list-like cards.
        static let row: CGFloat = 12
        /// Standard card padding.
        static let card: CGFloat = 16
        /// Hero surfaces.
        static let hero: CGFloat = 20
    }

    enum Space {
        /// Between related labels inside a card.
        static let tight: CGFloat = 6
        /// Between rows inside a card.
        static let row: CGFloat = 10
        /// Between cards in a section.
        static let stack: CGFloat = 14
        /// Between sections on a page.
        static let section: CGFloat = 20
        /// Grid gutters.
        static let gutter: CGFloat = 12
        /// Screen margins.
        static let margin: CGFloat = 16
    }

    // MARK: - Motion

    enum Motion {
        /// Crisp interactive response for chips, toggles, and toolbar controls.
        static let snappy = Animation.spring(response: 0.28, dampingFraction: 0.84)
        /// Smooth structural layout changes (grid column switches, sheets, step transitions).
        static let smooth = Animation.spring(response: 0.38, dampingFraction: 0.86)
        /// Playful spring for favorites, badges, and celebratory feedback.
        static let bouncy = Animation.spring(response: 0.34, dampingFraction: 0.68)
        /// Subtle micro-fade for overlays and press states.
        static let quick = Animation.easeOut(duration: 0.16)
    }

    // MARK: - Colors

    /// Page background behind cards.
    static var page: Color { Color(.systemGroupedBackground) }
    /// Raised card surface on top of `page`.
    static var card: Color { Color(.secondarySystemGroupedBackground) }
    /// Surface nested inside a card (stat tiles, inset controls).
    static var inset: Color { Color(.tertiarySystemGroupedBackground) }
    /// Neutral fill for chips, tags and placeholder blocks.
    static var fill: Color { Color(.tertiarySystemFill) }
    /// Hairline between rows inside a card.
    static var hairline: Color { Color(.separator) }

    /// Crisp adaptive hairline stroke giving cards tactile depth without heavy GPU drop shadows.
    static var border: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.085)
                : UIColor.black.withAlphaComponent(0.065)
        })
    }

    /// Accent with enough contrast for white text on top of it.
    static var accentFill: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.50, green: 0.44, blue: 0.96, alpha: 1)
                : UIColor(red: 0.34, green: 0.27, blue: 0.76, alpha: 1)
        })
    }

    /// Secondary violet stop for subtle accent gradients.
    static var accentDeep: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.38, green: 0.32, blue: 0.84, alpha: 1)
                : UIColor(red: 0.24, green: 0.19, blue: 0.58, alpha: 1)
        })
    }

    /// Warm rose accent for favorites and love reactions.
    static var rose: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 1.0, green: 0.36, blue: 0.52, alpha: 1)
                : UIColor(red: 0.91, green: 0.22, blue: 0.39, alpha: 1)
        })
    }

    /// Warm amber accent for star ratings.
    static var star: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 1.0, green: 0.78, blue: 0.24, alpha: 1)
                : UIColor(red: 0.92, green: 0.60, blue: 0.06, alpha: 1)
        })
    }

    /// Signature accent gradient for primary CTAs and active highlights.
    static var accentGradient: LinearGradient {
        LinearGradient(
            colors: [accentFill, accentDeep],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// Text/icon color that reads on top of `accentFill`.
    static var onAccent: Color { .white }
}

// MARK: - Haptics

@MainActor
enum HEHaptics {
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private static let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private static let softImpact = UIImpactFeedbackGenerator(style: .soft)
    private static let notificationGenerator = UINotificationFeedbackGenerator()

    static func selection() {
        selectionGenerator.selectionChanged()
    }

    static func light() {
        lightImpact.impactOccurred()
    }

    static func medium() {
        mediumImpact.impactOccurred()
    }

    static func soft() {
        softImpact.impactOccurred()
    }

    static func success() {
        notificationGenerator.notificationOccurred(.success)
    }
}

// MARK: - Button Styles

/// Silky tactile press feedback that never interferes with parent ScrollView gestures.
struct HETactileButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.968

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1.0)
            .opacity(configuration.isPressed ? 0.90 : 1.0)
            .animation(HETheme.Motion.quick, value: configuration.isPressed)
    }
}

/// Elevated gradient call-to-action button for primary actions (play, read, connect).
struct HEProminentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(HETheme.onAccent)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background {
                RoundedRectangle(cornerRadius: HETheme.Radius.field, style: .continuous)
                    .fill(HETheme.accentGradient)
                    .overlay(
                        RoundedRectangle(cornerRadius: HETheme.Radius.field, style: .continuous)
                            .strokeBorder(.white.opacity(0.20), lineWidth: 0.5)
                    )
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.88 : 1.0) : 0.45)
            .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
            .animation(HETheme.Motion.quick, value: configuration.isPressed)
    }
}

// MARK: - Surfaces

private struct HECardModifier: ViewModifier {
    var padding: CGFloat
    var radius: CGFloat
    var fill: Color

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(HETheme.border, lineWidth: 0.5))
    }
}

/// Lightweight shimmer animation for skeleton placeholders (honors Reduce Motion).
private struct HEShimmerModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -0.6

    func body(content: Content) -> some View {
        if reduceMotion {
            content.opacity(0.6)
        } else {
            content
                .overlay {
                    GeometryReader { proxy in
                        LinearGradient(
                            colors: [.clear, .white.opacity(0.16), .clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .frame(width: max(80, proxy.size.width * 0.7))
                        .offset(x: phase * proxy.size.width)
                    }
                    .clipped()
                    .allowsHitTesting(false)
                }
                .onAppear {
                    withAnimation(.linear(duration: 1.35).repeatForever(autoreverses: false)) {
                        phase = 1.4
                    }
                }
        }
    }
}

extension View {
    /// Standard raised card with crisp adaptive hairline border.
    func heCard(padding: CGFloat = HETheme.Inset.card,
                radius: CGFloat = HETheme.Radius.card,
                fill: Color = HETheme.card) -> some View {
        modifier(HECardModifier(padding: padding, radius: radius, fill: fill))
    }

    /// Card surface that leaves the view's own insets alone; a drop-in for
    /// `.background(card, in: RoundedRectangle(...))`.
    func heSurface(radius: CGFloat = HETheme.Radius.card, fill: Color = HETheme.card) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(fill, in: shape)
            .overlay(shape.strokeBorder(HETheme.border, lineWidth: 0.5))
    }

    /// Subtle animated shimmer for initial loading skeletons.
    func heShimmer() -> some View {
        modifier(HEShimmerModifier())
    }

    /// Applies an accessibility identifier only when one is given, so shared components can
    /// serve screens that do not need one.
    @ViewBuilder
    func heIdentifier(_ identifier: String?) -> some View {
        if let identifier { accessibilityIdentifier(identifier) } else { self }
    }

    /// Text field surface used by `HESearchField` and standalone inputs.
    func heField(focused: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: HETheme.Radius.field, style: .continuous)
        return padding(.horizontal, 12)
            .frame(minHeight: 42)
            .background(HETheme.fill, in: shape)
            .overlay(
                shape.strokeBorder(
                    focused ? HETheme.accentFill.opacity(0.65) : HETheme.border,
                    lineWidth: focused ? 1.2 : 0.5
                )
            )
            .animation(HETheme.Motion.quick, value: focused)
    }

    /// Overrides the spoken label/value only when one is given, so components can keep the
    /// identifier they were reached by while the visible content stays richer.
    @ViewBuilder
    func heAccessibility(label: String? = nil, value: String? = nil) -> some View {
        if let label {
            accessibilityLabel(label).accessibilityValue(value ?? "")
        } else {
            self
        }
    }
}

// MARK: - Cinema Frosted Glass Chrome (Static / Floating Overlays Only)

/// Shared frosted dark-glass styling for full-screen video player and reader overlays.
enum HECinemaGlass {
    static func circleBackground(tinted: Bool = false) -> some View {
        background(in: Circle(), tinted: tinted)
    }

    static func capsuleBackground(tinted: Bool = false) -> some View {
        background(in: Capsule(), tinted: tinted)
    }

    @ViewBuilder
    private static func background<S: InsettableShape>(in shape: S, tinted: Bool) -> some View {
        if #available(iOS 26.0, *) {
            Color.clear.glassEffect(.regular.tint(tinted ? HETheme.accentFill : .black.opacity(0.24)), in: shape)
        } else {
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(tinted ? HETheme.accentFill.opacity(0.54) : Color.black.opacity(0.50)))
                .overlay(shape.strokeBorder(.white.opacity(tinted ? 0.38 : 0.22), lineWidth: 0.6))
        }
    }

    static func panelBackground(cornerRadius: CGFloat = 20) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return shape
            .fill(.ultraThinMaterial)
            .overlay(shape.fill(Color.black.opacity(0.52)))
            .overlay(shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.6))
    }
}

// MARK: - Search

/// The search field repeated across library, favorites, sources and management screens.
/// The caller can drive focus through `focus` (for example to dismiss the keyboard on submit).
struct HESearchField: View {
    let prompt: String
    @Binding var text: String
    var identifier: String?
    var clearLabel = "清除搜索"
    var focus: FocusState<Bool>.Binding?
    var onSubmit: (() -> Void)?
    var onClear: (() -> Void)?

    @FocusState private var ownFocus: Bool

    private var isFocused: Bool {
        focus?.wrappedValue ?? ownFocus
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isFocused ? Color.heAccent : .secondary)
                .animation(HETheme.Motion.quick, value: isFocused)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused(focus ?? $ownFocus)
                .onSubmit {
                    focus?.wrappedValue = false
                    ownFocus = false
                    onSubmit?()
                }
                .heIdentifier(identifier)
            if !text.isEmpty {
                Button {
                    HEHaptics.light()
                    withAnimation(HETheme.Motion.quick) { text = "" }
                    focus?.wrappedValue = false
                    ownFocus = false
                    onClear?()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .transition(.scale(scale: 0.75).combined(with: .opacity))
                .accessibilityLabel(clearLabel)
            }
        }
        .heField(focused: isFocused)
    }
}

// MARK: - Chips

/// Filter chip used for media kinds, sources and status filters.
struct HEChip: View {
    let title: String
    var systemImage: String?
    var count: Int?
    var isActive: Bool
    var expands = false
    var identifier: String?
    /// Set when the visible title carries extra content (a count) but the plain title should be spoken.
    var accessibilityLabel: String?
    var accessibilityValue: String?
    let action: () -> Void

    var body: some View {
        Button {
            HEHaptics.selection()
            action()
        } label: {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.caption.weight(.semibold))
                }
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if let count {
                    Text(count, format: .number)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .opacity(isActive ? 0.88 : 0.62)
                }
            }
            .font(.subheadline.weight(isActive ? .semibold : .medium))
            .foregroundStyle(isActive ? HETheme.onAccent : Color.primary)
            .padding(.horizontal, 13)
            .frame(minHeight: 36)
            .frame(maxWidth: expands ? .infinity : nil)
            .background {
                if isActive {
                    Capsule()
                        .fill(HETheme.accentGradient)
                        .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
                } else {
                    Capsule()
                        .fill(HETheme.fill)
                        .overlay(Capsule().strokeBorder(HETheme.border, lineWidth: 0.5))
                }
            }
            .animation(HETheme.Motion.snappy, value: isActive)
        }
        .buttonStyle(HETactileButtonStyle(scale: 0.95))
        .heIdentifier(identifier)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .heAccessibility(label: accessibilityLabel, value: accessibilityValue)
    }
}

/// Read-only pill for metadata (namespace, source, status).
struct HETag: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(tint.opacity(0.13), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.22), lineWidth: 0.5))
    }
}

// MARK: - Section header

/// In-page section title with an optional trailing accessory (count, menu, action).
struct HESectionHeader<Accessory: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.headline.weight(.bold))
            if let subtitle {
                Text(subtitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 8)
            accessory()
        }
    }
}

extension HESectionHeader where Accessory == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

// MARK: - Empty / error states

/// Error state with a retry action, shared by every list screen.
struct HEErrorState: View {
    let message: String
    var retry: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundStyle(.orange)
                .frame(width: 48, height: 48)
                .background(.orange.opacity(0.14), in: Circle())
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let retry {
                Button {
                    HEHaptics.light()
                    retry()
                } label: {
                    Label("重试", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .clipShape(Capsule())
            }
        }
        .padding(HETheme.Inset.hero)
        .frame(maxWidth: .infinity)
    }
}
