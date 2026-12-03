import Observation
import SwiftUI

@MainActor
private final class MainTurnWork {
    let run: @MainActor () -> Void

    init(_ run: @escaping @MainActor () -> Void) {
        self.run = run
    }
}

@MainActor
func scheduleMainRunloopTurn(_ work: @escaping @MainActor () -> Void) {
    let boxed = MainTurnWork(work)
    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            boxed.run()
        }
    }
}

@MainActor
@Observable
final class ComposerAuxiliarySheetState {
    var isPresented = false
}

private struct ComposerAuxiliarySheetStateKey: EnvironmentKey {
    static let defaultValue: ComposerAuxiliarySheetState? = nil
}

extension EnvironmentValues {
    var composerAuxiliarySheetState: ComposerAuxiliarySheetState? {
        get { self[ComposerAuxiliarySheetStateKey.self] }
        set { self[ComposerAuxiliarySheetStateKey.self] = newValue }
    }
}

/// Hosts the resting bottom-right floating pencil launcher (`CommentComposerLauncher`)
/// and presents the expanded comment composer directly from the bottom edge in 120Hz
/// lockstep with the system keyboard via UIKit `UIKeyboardLayoutGuide` (no morph animation,
/// no separate `DockWindow`).
struct CommentComposerMorphContainer<ExpandedComposer: View>: View {
    static var bezelAwareHorizontalPadding: CGFloat { 20 }
    static var bezelAwareBottomFloor: CGFloat { 14 }
    static var bezelAwareRestingExtraSpacing: CGFloat { 6 }

    let isExpanded: Bool
    let hasDraft: Bool
    var sourceIdentity: AnyHashable?
    var ignoresContainerBottomSafeArea = false
    let onExpand: () -> Void
    let expandedComposer: () -> ExpandedComposer

    @State private var auxiliarySheetState = ComposerAuxiliarySheetState()
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppMotion private var motion

    init(
        isExpanded: Bool,
        hasDraft: Bool,
        sourceIdentity: AnyHashable? = nil,
        ignoresContainerBottomSafeArea: Bool = false,
        onExpand: @escaping () -> Void,
        @ViewBuilder expandedComposer: @escaping () -> ExpandedComposer
    ) {
        self.isExpanded = isExpanded
        self.hasDraft = hasDraft
        self.sourceIdentity = sourceIdentity
        self.ignoresContainerBottomSafeArea = ignoresContainerBottomSafeArea
        self.onExpand = onExpand
        self.expandedComposer = expandedComposer
    }

    static func resolvedBottomPadding(
        ignoresContainerBottomSafeArea: Bool,
        physicalBottomSafeArea: CGFloat,
        keyboardEffectiveBottomInset: CGFloat
    ) -> CGFloat {
        guard ignoresContainerBottomSafeArea else {
            return IPadKeyboardComposerLayout.keyboardBottomSpacing
        }
        let physical = max(0, physicalBottomSafeArea)
        if keyboardEffectiveBottomInset > physical + 1 {
            return IPadKeyboardComposerLayout.keyboardBottomSpacing
        }
        return max(physical, bezelAwareBottomFloor) + bezelAwareRestingExtraSpacing
    }

    private var effectiveHorizontalPadding: CGFloat {
        ignoresContainerBottomSafeArea ? Self.bezelAwareHorizontalPadding : AppSpacing.l
    }

    private var restingBottomPadding: CGFloat {
        guard ignoresContainerBottomSafeArea else {
            return IPadKeyboardComposerLayout.keyboardBottomSpacing
        }
        let physical = max(0, AppWindowMetrics.safeAreaInsets.bottom)
        return max(physical, Self.bezelAwareBottomFloor) + Self.bezelAwareRestingExtraSpacing
    }

    var body: some View {
        HStack {
            Spacer(minLength: 0)
            CommentComposerLauncher(
                hasDraft: hasDraft,
                glassNamespace: nil,
                horizontalPadding: effectiveHorizontalPadding,
                bottomPadding: restingBottomPadding,
                action: onExpand
            )
            .opacity(isExpanded ? 0 : 1)
            .allowsHitTesting(!isExpanded)
            .accessibilityHidden(isExpanded)
            .animation(motion.animation(normal: .easeOut(duration: 0.14)), value: isExpanded)
        }
        .frame(maxWidth: .infinity, alignment: .bottomTrailing)
        .background {
            CommentKeyboardAccessoryPresenter(
                isPresented: isExpanded,
                isAuxiliarySheetPresented: auxiliarySheetState.isPresented,
                maxWidth: ReadableWidth.feed
            ) {
                expandedComposer()
                    .composerDockSurface(reduceTransparency: reduceTransparency)
                    .environment(\.composerAuxiliarySheetState, auxiliarySheetState)
            }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

struct CommentComposerLauncherGlyph: View {
    let hasDraft: Bool

    var body: some View {
        Image(systemName: "square.and.pencil")
            .font(.callout.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(
                width: CommentComposerLauncher.diameter,
                height: CommentComposerLauncher.diameter
            )
            .overlay(alignment: .topTrailing) {
                if hasDraft {
                    Circle()
                        .fill(Color.biliAccent)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(Color(.systemBackground), lineWidth: 1.5))
                        .offset(x: -3, y: 3)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

struct CommentComposerLauncher: View {
    static let diameter: CGFloat = 48
    static var radius: CGFloat { diameter * 0.5 }
    let hasDraft: Bool
    var glassNamespace: Namespace.ID?
    var showsSurface = true
    var horizontalPadding: CGFloat = AppSpacing.l
    var bottomPadding: CGFloat = IPadKeyboardComposerLayout.keyboardBottomSpacing
    let action: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        launcherSurface
            .accessibilityLabel(Self.accessibilityTitle(hasDraft: hasDraft))
            .padding(.horizontal, horizontalPadding)
            .padding(.bottom, bottomPadding)
    }

    @ViewBuilder
    private var launcherSurface: some View {
        let baseButton = Button(action: action) {
            CommentComposerLauncherGlyph(hasDraft: hasDraft)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)

        if !showsSurface {
            baseButton
        } else if !reduceTransparency, #available(iOS 26.0, *) {
            baseButton
                .glassEffect(.regular.interactive(), in: Circle())
        } else {
            baseButton
                .composerFallbackPlatter(
                    cornerRadius: Self.radius,
                    reduceTransparency: reduceTransparency
                )
        }
    }

    static func accessibilityTitle(hasDraft: Bool) -> Text {
        hasDraft ? Text("Continue editing comment draft") : Text("Write a comment")
    }
}

private extension View {
    func composerDockSurface(reduceTransparency: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.panel, style: .continuous)
        return floatingGlassInputSurface(in: shape, interactive: true, reduceTransparency: reduceTransparency)
    }

    func composerFallbackPlatter(cornerRadius: CGFloat, reduceTransparency: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return floatingGlassInputSurface(in: shape, interactive: false, reduceTransparency: reduceTransparency)
    }
}
