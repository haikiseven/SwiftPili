import SwiftUI
import UIKit

/// Single visual & layout specification shared across every bottom input bar in SwiftPili
/// (comments, live chat, fullscreen danmaku, and private messages).
enum UnifiedComposerMetrics {
    static let barMinHeight: CGFloat = 46
    static let collapsedCornerRadius: CGFloat = 23
    static let expandedCornerRadius: CGFloat = 20
    static let horizontalInset: CGFloat = AppSpacing.m
    static let fieldHorizontalPadding: CGFloat = 14
    static let fieldVerticalPadding: CGFloat = 10
    static let keyboardGap: CGFloat = 8
    static let restingBottomPadding: CGFloat = 8
    static let bezelBottomFloor: CGFloat = 14
    static let bezelExtraSpacing: CGFloat = 6
    static let sendButtonDiameter: CGFloat = 32
    static let hitTargetSize: CGFloat = 44

    static func cornerRadius(isExpanded: Bool) -> CGFloat {
        isExpanded ? expandedCornerRadius : collapsedCornerRadius
    }

    static func resolvedRestingBottomPadding(
        ignoresContainerBottomSafeArea: Bool,
        physicalBottomSafeArea: CGFloat,
        isKeyboardVisible: Bool
    ) -> CGFloat {
        guard ignoresContainerBottomSafeArea else {
            return isKeyboardVisible ? keyboardGap : restingBottomPadding
        }
        if isKeyboardVisible {
            return keyboardGap
        }
        return max(max(0, physicalBottomSafeArea), bezelBottomFloor) + bezelExtraSpacing
    }
}

/// Pure policy deciding whether an input bar should collapse its expanded toolbar when
/// the system keyboard hides or focus drops.
enum UnifiedComposerDismissPolicy {
    static func shouldCollapseOnKeyboardHide(
        isExpanded: Bool,
        isSending: Bool,
        isPresentingAuxiliarySheet: Bool
    ) -> Bool {
        isExpanded && !isSending && !isPresentingAuxiliarySheet
    }

    static func shouldTreatFocusLossAsDismiss(
        hasAcquiredFocusOnce: Bool,
        isSending: Bool
    ) -> Bool {
        hasAcquiredFocusOnce && !isSending
    }
}

struct UnifiedComposerSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    var isImmersive: Bool = false
    var isInteractive: Bool = true

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .floatingGlassInputSurface(
                in: shape,
                interactive: isInteractive,
                reduceTransparency: reduceTransparency
            )
            .overlay {
                if !isImmersive {
                    shape
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    func unifiedComposerSurface(
        cornerRadius: CGFloat = UnifiedComposerMetrics.collapsedCornerRadius,
        isImmersive: Bool = false,
        isInteractive: Bool = true
    ) -> some View {
        modifier(
            UnifiedComposerSurfaceModifier(
                cornerRadius: cornerRadius,
                isImmersive: isImmersive,
                isInteractive: isInteractive
            )
        )
    }

    /// Observes system keyboard show/hide transitions without overriding native keyboard safe area.
    func onSystemKeyboardVisibilityChange(
        onWillShow: (() -> Void)? = nil,
        onWillHide: (() -> Void)? = nil
    ) -> some View {
        modifier(
            SystemKeyboardVisibilityModifier(
                onWillShow: onWillShow,
                onWillHide: onWillHide
            )
        )
    }
}

private struct SystemKeyboardVisibilityModifier: ViewModifier {
    let onWillShow: (() -> Void)?
    let onWillHide: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .onReceive(
                NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)
            ) { _ in
                onWillShow?()
            }
            .onReceive(
                NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
            ) { _ in
                onWillHide?()
            }
    }
}
