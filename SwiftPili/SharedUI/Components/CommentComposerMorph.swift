import Observation
import SwiftUI
import UIKit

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

/// Hosts the resting bottom-right UIKit floating pencil launcher (`CommentComposerLauncher`)
/// and mounts the pure UIKit comment composer panel directly onto the column-scoped
/// `UIKeyboardLayoutGuide` stage (zero `UIHostingController`).
struct CommentComposerMorphContainer<ExpandedComposer: View>: View {
    static var bezelAwareHorizontalPadding: CGFloat { 20 }
    static var bezelAwareBottomFloor: CGFloat { 14 }
    static var bezelAwareRestingExtraSpacing: CGFloat { 6 }

    let isExpanded: Bool
    let hasDraft: Bool
    var sourceIdentity: AnyHashable?
    var showsLauncher = true
    var ignoresContainerBottomSafeArea = false
    let onExpand: () -> Void
    let expandedComposer: () -> ExpandedComposer

    @State private var dockSlot = CommentComposerDockSlot()
    @AppMotion private var motion

    init(
        isExpanded: Bool,
        hasDraft: Bool,
        sourceIdentity: AnyHashable? = nil,
        showsLauncher: Bool = true,
        ignoresContainerBottomSafeArea: Bool = false,
        onExpand: @escaping () -> Void,
        @ViewBuilder expandedComposer: @escaping () -> ExpandedComposer
    ) {
        self.isExpanded = isExpanded
        self.hasDraft = hasDraft
        self.sourceIdentity = sourceIdentity
        self.showsLauncher = showsLauncher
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
            if showsLauncher {
                CommentComposerLauncher(
                    hasDraft: hasDraft,
                    horizontalPadding: effectiveHorizontalPadding,
                    bottomPadding: restingBottomPadding,
                    action: onExpand
                )
                .opacity(isExpanded ? 0 : 1)
                .allowsHitTesting(!isExpanded)
                .accessibilityHidden(isExpanded)
                .animation(motion.animation(normal: .easeOut(duration: 0.14)), value: isExpanded)
            }
        }
        .frame(maxWidth: .infinity, alignment: .bottomTrailing)
        .background {
            // Spans full container width so `AnchorView` tracks exact column bounds
            // (iPad split-view column vs compact sheet vs full screen).
            CommentKeyboardAccessoryPresenter(
                isPresented: isExpanded,
                maxWidth: ReadableWidth.feed,
                dockSlot: dockSlot,
                keyboardBackdropColor: nil
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .background {
            expandedComposer()
                .environment(\.commentComposerDockSlot, dockSlot)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}

/// Pure UIKit floating circular composer launcher button.
struct CommentComposerLauncher: UIViewRepresentable {
    static let diameter: CGFloat = 48
    static var radius: CGFloat { diameter * 0.5 }

    let hasDraft: Bool
    var horizontalPadding: CGFloat = AppSpacing.l
    var bottomPadding: CGFloat = IPadKeyboardComposerLayout.keyboardBottomSpacing
    let action: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeUIView(context: Context) -> LauncherView {
        LauncherView()
    }

    func updateUIView(_ view: LauncherView, context: Context) {
        view.update(
            hasDraft: hasDraft,
            horizontalPadding: horizontalPadding,
            bottomPadding: bottomPadding,
            reduceTransparency: reduceTransparency,
            action: action
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LauncherView, context: Context) -> CGSize? {
        CGSize(width: Self.diameter + horizontalPadding * 2, height: Self.diameter + bottomPadding)
    }

    @MainActor
    final class LauncherView: UIView {
        private let surfaceView = UIVisualEffectView()
        private let button = UIButton(type: .system)
        private let draftDot = UIView()
        private var action: (() -> Void)?
        private var appliedReduceTransparency: Bool?
        private var horizontalPadding: CGFloat = AppSpacing.l
        private var bottomPadding: CGFloat = IPadKeyboardComposerLayout.keyboardBottomSpacing

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear

            surfaceView.isUserInteractionEnabled = false
            surfaceView.layer.cornerCurve = .continuous

            let symbolConfig = UIImage.SymbolConfiguration(textStyle: .callout, scale: .large)
            button.tintColor = .label
            button.setImage(UIImage(systemName: "square.and.pencil", withConfiguration: symbolConfig), for: .normal)
            button.addAction(UIAction { [weak self] _ in self?.action?() }, for: .touchUpInside)

            draftDot.backgroundColor = UIColor(Color.biliAccent)
            draftDot.layer.cornerRadius = 4.5
            draftDot.layer.borderWidth = 1.5
            draftDot.isUserInteractionEnabled = false
            draftDot.isHidden = true

            addSubview(surfaceView)
            addSubview(button)
            addSubview(draftDot)

            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
                self.draftDot.layer.borderColor = UIColor.systemBackground
                    .resolvedColor(with: self.traitCollection).cgColor
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func update(
            hasDraft: Bool,
            horizontalPadding: CGFloat,
            bottomPadding: CGFloat,
            reduceTransparency: Bool,
            action: @escaping () -> Void
        ) {
            self.horizontalPadding = horizontalPadding
            self.bottomPadding = bottomPadding
            self.action = action

            if appliedReduceTransparency != reduceTransparency {
                appliedReduceTransparency = reduceTransparency
                applySurfaceStyle(reduceTransparency: reduceTransparency)
            }

            draftDot.isHidden = !hasDraft
            draftDot.backgroundColor = UIColor(Color.biliAccent)
            button.accessibilityLabel = hasDraft
                ? String(localized: "Continue editing comment draft")
                : String(localized: "Write a comment")
            setNeedsLayout()
        }

        private func applySurfaceStyle(reduceTransparency: Bool) {
            if reduceTransparency {
                surfaceView.effect = nil
                surfaceView.backgroundColor = .secondarySystemBackground
                surfaceView.layer.cornerRadius = CommentComposerLauncher.radius
                surfaceView.clipsToBounds = true
                layer.shadowOpacity = 0
            } else if #available(iOS 26.0, *) {
                let glass = UIGlassEffect(style: .regular)
                glass.isInteractive = true
                surfaceView.backgroundColor = .clear
                surfaceView.clipsToBounds = false
                surfaceView.cornerConfiguration = .capsule()
                surfaceView.effect = glass
                layer.shadowOpacity = 0
            } else {
                surfaceView.backgroundColor = .clear
                surfaceView.effect = UIBlurEffect(style: .systemMaterial)
                surfaceView.layer.cornerRadius = CommentComposerLauncher.radius
                surfaceView.clipsToBounds = true
                layer.shadowColor = UIColor.black.cgColor
                layer.shadowOpacity = 0.14
                layer.shadowRadius = 12
                layer.shadowOffset = CGSize(width: 0, height: 4)
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let side = CommentComposerLauncher.diameter
            let x = effectiveUserInterfaceLayoutDirection == .rightToLeft
                ? horizontalPadding
                : bounds.width - horizontalPadding - side
            let frame = CGRect(x: x, y: bounds.height - side - bottomPadding, width: side, height: side)
            button.frame = frame
            surfaceView.frame = frame
            draftDot.frame = CGRect(x: frame.maxX - 12, y: frame.minY + 3, width: 9, height: 9)
            draftDot.layer.borderColor = UIColor.systemBackground.resolvedColor(with: traitCollection).cgColor
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                draftDot.layer.borderColor = UIColor.systemBackground.resolvedColor(with: traitCollection).cgColor
            }
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            button.frame.contains(point)
        }
    }
}
