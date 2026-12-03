import SwiftUI

/// Compact, Apple-native single-row filter bar metrics & chip styling shared across
/// Search, Home Ranking, Home PGC Index, Dynamics Follow Groups, History, My Bangumi, and UP Space.
enum UnifiedFilterBarMetrics {
    static let barHeight: CGFloat = 38
    static let chipVerticalPadding: CGFloat = 6
    static let chipHorizontalPadding: CGFloat = 11
    static let itemSpacing: CGFloat = 8
    static let horizontalInset: CGFloat = AppSpacing.m
}

struct UnifiedFilterChipLabel: View {
    let title: String
    var leadingSystemImage: String?
    var showsChevron: Bool = false
    var badgeCount: Int = 0
    var isSelected: Bool = false
    var isLoading: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @AppMotion private var motion

    var body: some View {
        let tint = AccentStore.shared.semanticAccent
        HStack(spacing: 4) {
            if let leadingSystemImage {
                Image(systemName: leadingSystemImage)
                    .font(.caption2.weight(.semibold))
            }
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .lineLimit(1)
            if badgeCount > 0 {
                Text(verbatim: "\(badgeCount)")
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(isSelected ? tint : .white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(isSelected ? Color.white.opacity(0.92) : tint, in: Capsule())
            }
            if isLoading {
                ProgressView()
                    .controlSize(.mini)
            } else if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .opacity(0.7)
            }
        }
        .foregroundStyle(
            isSelected
                ? AnyShapeStyle(tint)
                : AnyShapeStyle(Color.secondary)
        )
        .padding(.horizontal, UnifiedFilterBarMetrics.chipHorizontalPadding)
        .padding(.vertical, UnifiedFilterBarMetrics.chipVerticalPadding)
        .background(
            isSelected
                ? AnyShapeStyle(tint.opacity(colorScheme == .dark ? 0.22 : 0.13))
                : AnyShapeStyle(AppFill.inset),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .strokeBorder(
                    AppStroke.chipBorder(isSelected: isSelected, tint: tint, colorScheme: colorScheme),
                    lineWidth: AppStroke.hairlineWidth
                )
        }
        .contentShape(Capsule())
        .animation(motion.animation(normal: .smooth(duration: 0.18, extraBounce: 0)), value: isSelected)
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
