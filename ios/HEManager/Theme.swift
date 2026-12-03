import SwiftUI

/// Shared visual language for the app: spacing, corner radii, surfaces and the small controls that
/// every screen repeats (cards, search fields, filter chips, section headers, tags).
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
        static let control: CGFloat = 10
        /// Search fields and compact cards.
        static let field: CGFloat = 12
        /// Standard cards.
        static let card: CGFloat = 14
        /// Hero surfaces (banners, spotlight cards).
        static let hero: CGFloat = 18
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

    /// Accent with enough contrast for white text on top of it.
    static var accentFill: Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.50, green: 0.45, blue: 0.92, alpha: 1)
                : UIColor(red: 0.33, green: 0.26, blue: 0.70, alpha: 1)
        })
    }

    /// Text/icon color that reads on top of `accentFill`.
    static var onAccent: Color { .white }
}

// MARK: - Surfaces

private struct HECardModifier: ViewModifier {
    var padding: CGFloat
    var radius: CGFloat
    var fill: Color

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

extension View {
    /// Standard raised card. Use `padding: 0` when the content manages its own insets.
    func heCard(padding: CGFloat = HETheme.Inset.card,
                radius: CGFloat = HETheme.Radius.card,
                fill: Color = HETheme.card) -> some View {
        modifier(HECardModifier(padding: padding, radius: radius, fill: fill))
    }

    /// Card surface that leaves the view's own insets alone; a drop-in for
    /// `.background(card, in: RoundedRectangle(...))`.
    func heSurface(radius: CGFloat = HETheme.Radius.card, fill: Color = HETheme.card) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    /// Applies an accessibility identifier only when one is given, so shared components can
    /// serve screens that do not need one.
    @ViewBuilder
    func heIdentifier(_ identifier: String?) -> some View {
        if let identifier { accessibilityIdentifier(identifier) } else { self }
    }

    /// Text field surface used by `HESearchField` and standalone inputs.
    func heField() -> some View {
        padding(.horizontal, 12)
            .frame(minHeight: 42)
            .background(HETheme.fill, in: RoundedRectangle(cornerRadius: HETheme.Radius.field, style: .continuous))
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

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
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
                    text = ""
                    focus?.wrappedValue = false
                    onClear?()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(clearLabel)
            }
        }
        .heField()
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
        Button(action: action) {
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
                        .opacity(isActive ? 0.85 : 0.6)
                }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(isActive ? HETheme.onAccent : Color.primary)
            .padding(.horizontal, 13)
            .frame(minHeight: 36)
            .frame(maxWidth: expands ? .infinity : nil)
            .background(
                isActive ? HETheme.accentFill : HETheme.fill,
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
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
            .font(.caption.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.12), in: Capsule())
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
                .font(.headline)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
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
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let retry {
                Button("重试", action: retry)
                    .buttonStyle(.bordered)
            }
        }
        .padding(HETheme.Inset.card)
        .frame(maxWidth: .infinity)
    }
}
