import SwiftUI
import UIKit

struct DanmakuComposerSendGate: Equatable, Sendable {
    private(set) var isSending = false

    mutating func begin(draft: String) -> String? {
        guard !isSending else { return nil }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        isSending = true
        return text
    }

    mutating func settle() {
        isSending = false
    }
}

struct DanmakuSendingIndicator: View {
    var tint: Color = .secondary

    var body: some View {
        ProgressView()
            .controlSize(.small)
            .tint(tint)
            .accessibilityLabel(Text("Sending…"))
    }
}

struct DanmakuNotice: Equatable, Sendable {
    let text: String
    let id = UUID()
}

extension View {
    func danmakuNoticeToast(_ notice: Binding<DanmakuNotice?>) -> some View {
        modifier(DanmakuNoticeToast(notice: notice))
    }
}

private struct DanmakuNoticeToast: ViewModifier {
    static let duration: Duration = .seconds(3)

    @Binding var notice: DanmakuNotice?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content
            .overlay {
                if let notice {
                    Text(notice.text)
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, IPadKeyboardComposerLayout.pillHorizontalPadding)
                        .padding(.vertical, IPadKeyboardComposerLayout.pillVerticalPadding)
                        .floatingGlassInputSurface(
                            in: Capsule(),
                            interactive: false,
                            reduceTransparency: reduceTransparency
                        )
                        .environment(\.colorScheme, .dark)
                        .padding(.horizontal, AppSpacing.l)
                        .offset(y: -76)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .task(id: notice) {
                guard let shown = notice else { return }
                try? await Task.sleep(for: Self.duration)
                guard !Task.isCancelled, notice == shown else { return }
                notice = nil
            }
    }
}

struct FullscreenDanmakuComposer: View {
    @Binding var draft: String
    var notice: String?
    var isSending = false
    var keyboardFrame: CGRect?
    var onSubmit: () -> Void
    var onClose: () -> Void
    var onFocusLost: () -> Void

    static let horizontalPortraitMargin: CGFloat = 20
    static let restingBottomFloor: CGFloat = 14
    static let restingExtraBottomSpacing: CGFloat = 6

    @State private var hasAcquiredFocusOnce = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let safeInsets = AppWindowMetrics.safeAreaInsets
        let screenFrame = AppWindowMetrics.frameInScreen ?? .zero
        let isPortraitViewport = screenFrame.height >= screenFrame.width
        let horizontalMargin = isPortraitViewport ? Self.horizontalPortraitMargin : AppSpacing.l
        field
            .frame(maxWidth: Self.maxFieldWidth)
            .frame(maxWidth: .infinity)
            .padding(.leading, max(0, safeInsets.left) + horizontalMargin)
            .padding(.trailing, max(0, safeInsets.right) + horizontalMargin)
            .padding(.bottom, bottomInset)
            .animation(reduceMotion ? nil : KeyboardAnimation.current, value: bottomInset)
            .ignoresSafeArea()
    }

    private static var maxFieldWidth: CGFloat {
        DeviceCapability.supportsPadKeyboardDock ? IPadKeyboardComposerLayout.maxWidth : .infinity
    }

    private var canSend: Bool {
        !isSending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var bottomInset: CGFloat {
        let physical = max(0, AppWindowMetrics.safeAreaInsets.bottom)
        let inset = LivePortraitKeyboardLayout.effectiveBottomInset(
            physicalBottomInset: physical,
            keyboardFrame: keyboardFrame,
            containerFrame: AppWindowMetrics.frameInScreen ?? .zero
        )
        if inset > physical {
            return inset + IPadKeyboardComposerLayout.keyboardBottomSpacing
        }
        return max(physical, Self.restingBottomFloor) + Self.restingExtraBottomSpacing
    }

    private var field: some View {
        HStack(spacing: 0) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(
                        width: IPadKeyboardComposerLayout.hitTargetSize,
                        height: IPadKeyboardComposerLayout.hitTargetSize
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.appControl)
            .accessibilityLabel(Text("Close"))
            .padding(.leading, 1)
            .padding(.vertical, 1)

            DanmakuUIKitTextField(
                text: $draft,
                placeholder: String(localized: "Send danmaku"),
                isDisabled: isSending,
                onSubmit: {
                    guard !isSending else { return }
                    onSubmit()
                },
                onFocusAcquired: {
                    hasAcquiredFocusOnce = true
                },
                onFocusLost: {
                    guard UnifiedComposerDismissPolicy.shouldTreatFocusLossAsDismiss(
                        hasAcquiredFocusOnce: hasAcquiredFocusOnce,
                        isSending: isSending
                    ) else { return }
                    onFocusLost()
                }
            )
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .padding(.trailing, AppSpacing.xs)
            .onSystemKeyboardVisibilityChange(onWillHide: {
                guard UnifiedComposerDismissPolicy.shouldTreatFocusLossAsDismiss(
                    hasAcquiredFocusOnce: hasAcquiredFocusOnce,
                    isSending: isSending
                ) else { return }
                onFocusLost()
            })

            FloatingComposerSendButton(
                canSend: canSend,
                isBusy: isSending,
                isSendingWithoutCancel: true,
                onSend: {
                    guard !isSending else { return }
                    onSubmit()
                }
            )
            .padding(.trailing, 1)
            .padding(.vertical, 1)
        }
        .frame(minHeight: UnifiedComposerMetrics.barMinHeight)
        .floatingGlassInputSurface(
            in: Capsule(),
            interactive: true,
            reduceTransparency: reduceTransparency
        )
        .environment(\.colorScheme, .dark)
        .overlay {
            if let notice {
                Text(notice)
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, IPadKeyboardComposerLayout.pillHorizontalPadding)
                    .frame(maxWidth: .infinity, minHeight: IPadKeyboardComposerLayout.pillHeight)
                    .floatingGlassInputSurface(
                        in: Capsule(),
                        interactive: false,
                        reduceTransparency: reduceTransparency
                    )
                    .environment(\.colorScheme, .dark)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Pure UIKit UITextField wrapper so focusing the danmaku composer never triggers
/// SwiftUI's `_UIHostingView` keyboard-avoidance scrolling on the player behind it.
private struct DanmakuUIKitTextField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let isDisabled: Bool
    let onSubmit: () -> Void
    let onFocusAcquired: () -> Void
    let onFocusLost: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> AutoFocusDanmakuTextField {
        let tf = AutoFocusDanmakuTextField()
        tf.delegate = context.coordinator
        tf.textColor = .white
        tf.tintColor = UIColor.biliAccent
        tf.font = .preferredFont(forTextStyle: .callout)
        tf.adjustsFontForContentSizeCategory = true
        tf.returnKeyType = .send
        tf.enablesReturnKeyAutomatically = false
        tf.keyboardAppearance = .dark
        tf.borderStyle = .none
        tf.backgroundColor = .clear
        tf.attributedPlaceholder = NSAttributedString(
            string: placeholder,
            attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.55)]
        )
        tf.setContentHuggingPriority(.defaultLow, for: .horizontal)
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tf.addTarget(context.coordinator, action: #selector(Coordinator.textDidChange(_:)), for: .editingChanged)
        tf.text = text
        tf.isEnabled = !isDisabled
        return tf
    }

    func updateUIView(_ uiView: AutoFocusDanmakuTextField, context: Context) {
        context.coordinator.parent = self
        uiView.isEnabled = !isDisabled
        if uiView.markedTextRange == nil, uiView.text != text {
            uiView.text = text
        }
        if !isDisabled, !uiView.hasRequestedInitialFocus, uiView.window != nil {
            uiView.requestInitialFocusIfNeeded()
        }
    }

    final class AutoFocusDanmakuTextField: UITextField {
        var hasRequestedInitialFocus = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                requestInitialFocusIfNeeded()
            }
        }

        func requestInitialFocusIfNeeded() {
            guard !hasRequestedInitialFocus, isEnabled, window != nil else { return }
            hasRequestedInitialFocus = true
            if !isFirstResponder {
                becomeFirstResponder()
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, self.isEnabled, !self.isFirstResponder else { return }
                self.becomeFirstResponder()
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: DanmakuUIKitTextField

        init(parent: DanmakuUIKitTextField) {
            self.parent = parent
        }

        @objc func textDidChange(_ sender: UITextField) {
            let next = sender.text ?? ""
            if parent.text != next {
                parent.text = next
            }
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            parent.onFocusAcquired()
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            parent.onFocusLost()
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            parent.onSubmit()
            return false
        }
    }
}

/// Hosts an overlay view inside a child `UIHostingController` whose `.keyboard` safeAreaRegion
/// is removed so keyboard transitions never reflow or shift the parent view hierarchy.
struct KeyboardIsolatedOverlayHost<Content: View>: UIViewControllerRepresentable {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    func makeUIViewController(context: Context) -> UIHostingController<Content> {
        let controller = UIHostingController(rootView: content)
        controller.safeAreaRegions.remove(.keyboard)
        controller.view.backgroundColor = .clear
        return controller
    }

    func updateUIViewController(_ uiViewController: UIHostingController<Content>, context: Context) {
        uiViewController.safeAreaRegions.remove(.keyboard)
        uiViewController.rootView = content
    }
}

/// Self-contained inline portrait danmaku overlay so keyboard frame updates never trigger
/// re-evaluation or layout passes in `PlayerPortraitFullscreenChrome` behind it.
struct PortraitInlineDanmakuComposerOverlayBody: View {
    @Binding var draft: String
    let isSending: Bool
    let onSubmit: () -> Void
    let onClose: () -> Void
    let onDismissKeepingDraft: () -> Void
    let onFocusLost: () -> Void

    @State private var keyboardFrame: CGRect?

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.white.opacity(0.001)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismissKeepingDraft)
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .onEnded { _ in onDismissKeepingDraft() }
                )

            FullscreenDanmakuComposer(
                draft: $draft,
                notice: nil,
                isSending: isSending,
                keyboardFrame: keyboardFrame,
                onSubmit: onSubmit,
                onClose: onClose,
                onFocusLost: onFocusLost
            )
        }
        .ignoresSafeArea(.all, edges: .all)
        .modifier(LiveKeyboardFrameTracker(frame: $keyboardFrame))
    }
}
