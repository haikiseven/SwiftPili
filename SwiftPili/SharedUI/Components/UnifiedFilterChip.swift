import SwiftUI

/// Compact, Apple-native single-row filter bar metrics & chip styling shared across
/// Search, Home Ranking, Home PGC Index, Dynamics Follow Groups, History, My Bangumi, and UP Space.
enum UnifiedFilterBarMetrics {
    static let barHeight: CGFloat = 36
    static let chipVerticalPadding: CGFloat = 6
    static let chipHorizontalPadding: CGFloat = 2
    static let itemSpacing: CGFloat = 16
    static let horizontalInset: CGFloat = AppSpacing.l
}

enum UnifiedFilterChipSurface {
    case inline
    case sheetOption
}

struct UnifiedFilterChipLabel: View {
    let title: String
    var leadingSystemImage: String?
    var showsChevron: Bool = false
    var badgeCount: Int = 0
    var isSelected: Bool = false
    var isLoading: Bool = false
    var surface: UnifiedFilterChipSurface = .inline

    @Environment(\.colorScheme) private var colorScheme
    @AppMotion private var motion

    var body: some View {
        let tint = AccentStore.shared.semanticAccent
        let isDark = colorScheme == .dark

        if surface == .sheetOption {
            HStack(spacing: 5) {
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                }
                Text(title)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? AnyShapeStyle(tint) : AnyShapeStyle(Color.primary.opacity(0.76)))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                isSelected
                    ? AnyShapeStyle(tint.opacity(isDark ? 0.16 : 0.09))
                    : AnyShapeStyle(Color.clear),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(Rectangle())
            .animation(motion.animation(normal: .smooth(duration: 0.16, extraBounce: 0)), value: isSelected)
        } else {
            HStack(spacing: 4) {
                if let leadingSystemImage {
                    Image(systemName: leadingSystemImage)
                        .font(.caption2.weight(isSelected ? .semibold : .medium))
                }
                Text(title)
                    .font(.footnote.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
                if badgeCount > 0 {
                    Text(verbatim: "· \(badgeCount)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                }
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                } else if showsChevron {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .opacity(0.6)
                }
            }
            .foregroundStyle(isSelected ? AnyShapeStyle(tint) : AnyShapeStyle(Color.secondary))
            .padding(.horizontal, UnifiedFilterBarMetrics.chipHorizontalPadding)
            .padding(.vertical, UnifiedFilterBarMetrics.chipVerticalPadding)
            .frame(minHeight: 32)
            .contentShape(Rectangle())
            .animation(motion.animation(normal: .smooth(duration: 0.16, extraBounce: 0)), value: isSelected)
        }
    }
}

struct UnifiedSingleRowFilterBar<Content: View>: View {
    var horizontalInset: CGFloat = UnifiedFilterBarMetrics.horizontalInset
    var showsBottomHairline: Bool = false
    var scrollTargetID: AnyHashable? = nil
    var selectionHapticTrigger: Int = 0
    @ViewBuilder let content: () -> Content

    @AppMotion private var motion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: UnifiedFilterBarMetrics.itemSpacing) {
                    content()
                }
                .padding(.horizontal, horizontalInset)
                .frame(minHeight: UnifiedFilterBarMetrics.barHeight)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onChange(of: scrollTargetID) { _, target in
                guard let target else { return }
                withAnimation(motion.animation(normal: .spring(AppTransitionMotion.contentSpring))) {
                    proxy.scrollTo(target, anchor: .center)
                }
            }
        }
        .frame(height: UnifiedFilterBarMetrics.barHeight)
        .overlay(alignment: .bottom) {
            if showsBottomHairline {
                Divider().opacity(0.24)
            }
        }
        .appSelectionHaptic(userPicks: selectionHapticTrigger)
    }
}
