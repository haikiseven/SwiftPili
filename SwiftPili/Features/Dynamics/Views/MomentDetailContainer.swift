import UIKit

struct MomentDetailSplitLayout {
	static let primaryInset = DetailStageLayout.outerMargin + AppSpacing.xs
	static let panelInset: CGFloat = 20
	let primary: CGRect
	let panel: CGRect

	static func panelWidth(_ width: CGFloat) -> CGFloat {
		guard width.isFinite, width > 0 else { return 360 }
		return min(400, max(360, (width * DetailSplitPolicy.companionPreferredFraction).rounded()))
	}

	init(bounds: CGRect, showsPanel: Bool, rightToLeft: Bool, division: CGRect? = nil) {
		if let panes = DetailSplitPolicy.panes(in: bounds, division: division, rtl: rightToLeft) {
			primary = panes.primary
			panel = showsPanel ? panes.companion.insetBy(dx: AppSpacing.l, dy: AppSpacing.l) : .zero
			return
		}
		guard showsPanel else {
			primary = bounds
			panel = .zero
			return
		}
		let margin = DetailStageLayout.outerMargin
		let width = min(Self.panelWidth(bounds.width), max(0, bounds.width - margin))
		let reserved = width + margin
		primary = CGRect(x: bounds.minX + (rightToLeft ? reserved : 0), y: bounds.minY,
						 width: max(0, bounds.width - reserved), height: bounds.height)
		panel = CGRect(x: rightToLeft ? bounds.minX + margin : bounds.maxX - reserved,
					   y: bounds.minY + AppSpacing.l, width: width,
					   height: max(0, bounds.height - margin - AppSpacing.l))
	}
}

@MainActor
final class MomentDetailSplitController: UIViewController {
	struct Environment {
		var linkState: ContentLinkStateKey?
	}
	let primary = MomentDetailCollectionViewController(splitPrimary: true)
	let feed = UIKitCommentFeedViewController()
	let header = MomentDetailStickyHeaderView(companionWidth: MomentDetailSplitLayout.panelWidth(0))
	private let panel = UIView()
	private let dock = MomentDockMount()
	private var rightToLeft = false

	override func viewDidLoad() {
		super.viewDidLoad()
		view.trackDivisionLayout()
		view.backgroundColor = .systemBackground
		addChild(primary)
		view.addSubview(primary.view)
		primary.didMove(toParent: self)

		panel.backgroundColor = .secondarySystemGroupedBackground
		panel.layer.cornerRadius = AppRadius.panel
		panel.layer.cornerCurve = .continuous
		panel.layer.borderWidth = 0.5
		panel.clipsToBounds = true
		panel.isHidden = true
		view.addSubview(panel)
		panel.addSubview(header)
		addChild(feed)
		panel.addSubview(feed.view)
		feed.didMove(toParent: self)
		registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) {
			(self: MomentDetailSplitController, _) in self.view.setNeedsLayout()
		}
	}

	func apply(_ content: MomentDetailCollectionView, environment: Environment,
			   feedEnvironment: CommentFeedEnvironment) {
		loadViewIfNeeded()
		rightToLeft = feedEnvironment.snapshot.layoutDirection == .rightToLeft
		overrideUserInterfaceStyle = feedEnvironment.snapshot.colorScheme
		primary.apply(view: content, hostEnvironment: feedEnvironment,
					  linkState: environment.linkState, externalBottomSafeAreaInset: 0)
		panel.isHidden = content.item == nil
		dock.update(panel.isHidden ? nil : content.dock, in: panel, style: overrideUserInterfaceStyle)
		if !panel.isHidden {
			header.configure(
				fingerprint: content.input.headerFingerprint, horizontalInset: MomentDetailSplitLayout.panelInset,
				cinematic: feedEnvironment.snapshot.appSurface == .cinematic,
				onSelectSection: content.actions.onSelectSection,
				onSelectCommentSort: content.actions.onSelectCommentSort
			)
		}
		feed.apply(config: panel.isHidden ? .init() : content.companionConfiguration(),
				   environment: feedEnvironment, externalBottomSafeAreaInset: 0)
		view.setNeedsLayout()
	}

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		// The split is decided by geometry alone, so the primary column keeps its final width while loading.
		let layout = MomentDetailSplitLayout(bounds: view.bounds, showsPanel: true,
											 rightToLeft: rightToLeft, division: view.activeVerticalDivision)
		primary.view.frame = layout.primary
		guard !panel.isHidden, layout.panel.width > 0 else { return }
		panel.frame = layout.panel
		dock.layout(in: panel.bounds)
		panel.layer.borderColor = UIColor.label.resolvedColor(with: traitCollection).withAlphaComponent(0.06).cgColor
		let height = header.companionHeight
		header.frame = CGRect(x: 0, y: 0, width: panel.bounds.width, height: height)
		feed.view.frame = CGRect(x: 0, y: height, width: panel.bounds.width, height: max(0, panel.bounds.height - height))
	}

	func tearDown() {
		dock.tearDown()
		primary.tearDown()
		feed.tearDown()
	}
}

extension MomentDetailCollectionView {
	private struct FooterKey: Hashable, Sendable {
		let state: MomentDetailSnapshotInput.FooterFingerprint
		let context: MomentDetailSnapshotInput.CommentContext
	}

	func companionConfiguration() -> UIKitCommentFeedConfiguration {
		let footer = input.footerFingerprint
		let nativeFooter: (@MainActor () -> UIView)? = footer.map { state in
			{ @MainActor [actions] in actions.makeFooterView(state) }
		}
		return UIKitCommentFeedConfiguration(
			items: companionItems(), nativeFooter: nativeFooter,
			footerFingerprint: footer.map { AnyHashableSendable(FooterKey(state: $0, context: input.commentContext)) },
			skeletonCount: input.skeletonCount, showsItemDividers: true, dividerLeadingInset: 48,
			itemSpacing: AppSpacing.l, horizontalInset: MomentDetailSplitLayout.panelInset,
			topInset: AppSpacing.m, bottomClearance: max(76, input.composerClearance + 4), keyboardDismissMode: .interactive,
			thresholdOffset: 4, onRefresh: actions.onRefresh,
			onWillDisplayItemAt: { [section = input.section, actions] _ in
				switch section {
				case .comments: actions.onLoadMoreComments()
				case .forwards: actions.onLoadMoreForwards()
				case .likes: actions.onLoadMoreReactions()
				}
			}
		)
	}

	private func companionItems() -> [UIKitCommentFeedItem] {
		switch input.section {
		case .comments:
			let extra = AnyHashableSendable(input.commentContext)
			return comments.map { comment in
				UIKitCommentFeedItem(comment: comment, extraFingerprint: extra,
											nativeRow: { [actions] in actions.makeCommentRow(comment) })
			}
		case .forwards:
			return input.forwardRows.map { row in
				UIKitCommentFeedItem(id: row.id, fingerprint: row, nativeView: { [actions] in row.makeView(actions: actions) })
			}
		case .likes:
			var items: [UIKitCommentFeedItem] = []
			if input.showsReactionBanner {
				items.append(UIKitCommentFeedItem(id: "reaction-banner", fingerprint: 0, nativeView: {
					MomentInteractionFeedback.banner()
				}))
			}
			items += input.reactionRows.map { row in
				UIKitCommentFeedItem(id: row.id, fingerprint: row, nativeView: { [actions] in row.makeView(actions: actions) })
			}
			return items
		}
	}
}
