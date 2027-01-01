import SwiftUI
import UIKit

@MainActor
struct UIKitHostEnvironment {
	var isActive: Bool = true
	var isTabSelected: Bool = true
	var sceneID: UUID? = nil
	var scrollToTopTick: Int = 0
	var refreshTick: Int = 0
	var bottomSafeAreaInset: CGFloat = 0
	var keyboardDismissMode: UIScrollView.KeyboardDismissMode = .onDrag
	var onRefresh: (@MainActor () async -> Bool)?
}

@MainActor
protocol UIKitCollectionControllable: UIViewController {
	func applyHostEnvironment(_ environment: UIKitHostEnvironment)
	func didFinishHostUpdate()
	func tearDown()
}

extension UIKitCollectionControllable {
	func didFinishHostUpdate() {}
}

enum CollectionBottomInset {
	static func additional(required: CGFloat, safeArea: CGFloat, applied: CGFloat) -> CGFloat {
		guard required.isFinite, safeArea.isFinite, applied.isFinite else { return 0 }
		let natural = max(0, safeArea - applied)
		return max(0, required - natural)
	}
}

@MainActor
final class ScrollTopFade {
	static let maxHeight: CGFloat = 16

	private weak var hostView: UIView?
	private weak var scrollView: UIScrollView?
	private var layer: CAGradientLayer?
	private var enabled = false
	private var lastColorTraits: (UIUserInterfaceStyle, UIUserInterfaceLevel, UIAccessibilityContrast)?
	private var traitRegistration: (any UITraitChangeRegistration)?
	private nonisolated(unsafe) var reduceTransparencyToken: NSObjectProtocol?

	deinit {
		if let reduceTransparencyToken {
			NotificationCenter.default.removeObserver(reduceTransparencyToken)
		}
	}

	func attach(to hostView: UIView, scrollView: UIScrollView) {
		if let oldHost = self.hostView, let traitRegistration {
			oldHost.unregisterForTraitChanges(traitRegistration)
			self.traitRegistration = nil
		}
		self.hostView = hostView
		self.scrollView = scrollView
		traitRegistration = hostView.registerForTraitChanges([
			UITraitUserInterfaceStyle.self,
			UITraitUserInterfaceLevel.self,
			UITraitAccessibilityContrast.self,
		]) { [weak self] (_: UIView, _) in
			self?.updateColor()
		}
		sync()
	}

	func setEnabled(_ enabled: Bool) {
		guard self.enabled != enabled else { return }
		self.enabled = enabled
		if enabled {
			if reduceTransparencyToken == nil {
				reduceTransparencyToken = NotificationCenter.default.addObserver(
					forName: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
					object: nil,
					queue: .main
				) { [weak self] _ in
					MainActor.assumeIsolated { self?.sync() }
				}
			}
		} else if let reduceTransparencyToken {
			NotificationCenter.default.removeObserver(reduceTransparencyToken)
			self.reduceTransparencyToken = nil
		}
		sync()
	}

	func layout() {
		guard let layer, let hostView else { return }
		let height = min(Self.maxHeight, hostView.bounds.height * 0.08)
		let frame = CGRect(x: 0, y: 0, width: hostView.bounds.width, height: height)
		if layer.frame != frame { layer.frame = frame }
		updateColorIfNeeded()
		if let scrollView { updateOpacity(for: scrollView) }
	}

	func updateColor() {
		lastColorTraits = nil
		updateColorIfNeeded()
	}

	private func updateColorIfNeeded() {
		guard let layer, let hostView else { return }
		let traits = hostView.traitCollection
		let key = (traits.userInterfaceStyle, traits.userInterfaceLevel, traits.accessibilityContrast)
		if let last = lastColorTraits, last == key { return }
		lastColorTraits = key
		let color = UIColor.systemBackground.resolvedColor(with: traits)
		layer.colors = [color.cgColor, color.withAlphaComponent(0).cgColor]
	}

	func updateOpacity(for scrollView: UIScrollView) {
		guard let layer, layer.bounds.height > 0 else { return }
		let offset = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
		let opacity = Float(min(1, max(0, offset / layer.bounds.height)))
		if layer.opacity != opacity { layer.opacity = opacity }
	}

	func tearDown() {
		setEnabled(false)
		if let hostView, let traitRegistration {
			hostView.unregisterForTraitChanges(traitRegistration)
		}
		traitRegistration = nil
		lastColorTraits = nil
		hostView = nil
		scrollView = nil
	}

	private func sync() {
		let active = enabled && !UIAccessibility.isReduceTransparencyEnabled
		guard active, let hostView, let scrollView else {
			layer?.removeFromSuperlayer()
			layer = nil
			lastColorTraits = nil
			return
		}
		if layer == nil {
			let fade = CAGradientLayer()
			fade.actions = ["opacity": NSNull(), "bounds": NSNull(), "position": NSNull(), "colors": NSNull()]
			layer = fade
			lastColorTraits = nil
			hostView.layer.insertSublayer(fade, above: scrollView.layer)
			updateColorIfNeeded()
		}
		layout()
	}
}

@MainActor
class UIKitBaseCollectionViewController: UIViewController,
	UIKitCollectionControllable,
	UICollectionViewDelegate {
	lazy var collectionView: UICollectionView = {
		let view = UICollectionView(frame: .zero, collectionViewLayout: makeCollectionLayout())
		view.backgroundColor = .clear
		view.alwaysBounceVertical = true
		view.delaysContentTouches = true
		view.canCancelContentTouches = true
		view.keyboardDismissMode = .onDrag
		view.delegate = self
		return view
	}()

	let refreshControl = UIRefreshControl()
	let prefetchCoordinator = UIKitPrefetchCoordinator()

	private(set) var currentContentWidth: CGFloat = FeedWidth.seed
	private var hasMeasuredColumn = false
	private(set) var divisionSpan: CGRect?
	private var hasVerticalDivision: Bool { divisionSpan != nil }

	func adaptiveColumns(_ surface: FeedColumnPolicy.Surface, width: CGFloat) -> Int {
		FeedColumnPolicy.homeColumns(surface, width: width, divided: hasVerticalDivision,
									 accessibility: traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
	}

	func adaptivePosters(width: CGFloat) -> Int {
		FeedColumnPolicy.posterColumns(width: width, divided: hasVerticalDivision,
									   accessibility: traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
	}
	var lastReconfiguredWidth: CGFloat = 0

	private(set) var isHostActive = true
	private(set) var isHostTabSelected = true
	private var externalBottomSafeAreaInset: CGFloat = 0
	private var pendingScrollsToTop: Bool?
	private var pendingKeyboardDismissMode: UIScrollView.KeyboardDismissMode?
	private var lastHandledScrollToTopTick = 0
	private var lastHandledRefreshTick = 0
	private var hasAppliedInitialHostState = false

	private var onRefreshHandler: (@MainActor () async -> Bool)?
	private var activeRefreshToken: UUID?
	private var refreshTask: Task<Void, Never>?
	private var pendingScrollToTopAfterRefresh = false
	private var refreshCollapsePending = false
	private var pendingBottomSafeAreaSync = false
	private var pendingDeferredLayoutInvalidation = false
	private var refreshScrollGeneration: UInt64 = 0
	private var refreshScrollTask: Task<Void, Never>?
	private var lastPaginationKey: AnyHashable?
	private let topFade = ScrollTopFade()

	func setTopFadeEnabled(_ enabled: Bool) {
		topFade.setEnabled(enabled)
	}

	var layoutHorizontalInset: CGFloat { UIKitFeedLayoutMetrics.horizontalInset }

	var adaptiveFeedInset: CGFloat {
		guard let view = viewIfLoaded else { return AppSpacing.inset }
		return FeedColumnPolicy.feedMargin(for: view.safeAreaLayoutGuide.layoutFrame.width,
										   divided: view.activeVerticalDivision != nil)
	}
	var allowsSelectionHighlight: Bool { true }

	override func viewDidLoad() {
		super.viewDidLoad()
		edgesForExtendedLayout = .all
		extendedLayoutIncludesOpaqueBars = true
		view.backgroundColor = .clear

		collectionView.translatesAutoresizingMaskIntoConstraints = false
		if let pendingScrollsToTop { collectionView.scrollsToTop = pendingScrollsToTop }
		if let pendingKeyboardDismissMode { collectionView.keyboardDismissMode = pendingKeyboardDismissMode }
		view.addSubview(collectionView)
		NSLayoutConstraint.activate([
			collectionView.topAnchor.constraint(equalTo: view.topAnchor),
			collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])

		refreshControl.addTarget(self, action: #selector(handleRefreshControl), for: .valueChanged)
		syncRefreshControlAttachment()
		setContentScrollView(collectionView, for: .bottom)
		topFade.attach(to: view, scrollView: collectionView)
		registerTraitObservers()
		view.trackDivisionLayout()
		_ = UIKitCoverPipeline.resolvedDisplayScale(for: view)
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		prefetchCoordinator.endScrolling()
	}

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		syncBottomSafeAreaIfNeeded()
	}

	override func viewWillLayoutSubviews() {
		super.viewWillLayoutSubviews()
		// The container already knows its safe width before the first cell is requested.
		// A guessed window width is especially misleading in split panes.
		guard !hasMeasuredColumn else { return }
		let width = view.safeAreaLayoutGuide.layoutFrame.width
		guard width > 1 else { return }
		updateMeasuredWidth(width - layoutHorizontalInset * 2)
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		topFade.layout()
		syncBottomSafeAreaIfNeeded()
		let insetWidth = collectionView.bounds.width
			- collectionView.safeAreaInsets.left
			- collectionView.safeAreaInsets.right
		// Normalize to content coordinates. Scrolling vertically must not trigger a relayout.
		let span = collectionView.activeVerticalDivision.map {
			CGRect(x: $0.minX - collectionView.bounds.minX - collectionView.safeAreaInsets.left,
				   y: 0, width: $0.width, height: collectionView.bounds.height)
		}
		let columnsChanged = span?.minX != divisionSpan?.minX || span?.width != divisionSpan?.width
		divisionSpan = span
		if columnsChanged {
			prefetchCoordinator.cancelAll()
			collectionView.collectionViewLayout.invalidateLayout()
			traitsDidChange()
		}
		let measured = max(0, insetWidth - layoutHorizontalInset * 2)
		if measured > 1 { hasMeasuredColumn = true }
		updateMeasuredWidth(measured)
	}

	private func updateMeasuredWidth(_ measured: CGFloat) {
		guard measured > 1, abs(measured - currentContentWidth) > 0.5 else { return }

		let oldWidth = currentContentWidth
		currentContentWidth = measured
		contentWidthDidChange(from: oldWidth, to: measured)
	}

	func applyHostEnvironment(_ environment: UIKitHostEnvironment) {
		isHostActive = environment.isActive
		isHostTabSelected = environment.isTabSelected
		prefetchCoordinator.sceneID = environment.sceneID
		prefetchCoordinator.isActive = isHostActive && isHostTabSelected
		let targetScrollsToTop = environment.isActive && environment.isTabSelected
		pendingScrollsToTop = targetScrollsToTop
		pendingKeyboardDismissMode = environment.keyboardDismissMode
		if isViewLoaded {
			if collectionView.scrollsToTop != targetScrollsToTop {
				collectionView.scrollsToTop = targetScrollsToTop
			}
			if collectionView.keyboardDismissMode != environment.keyboardDismissMode {
				collectionView.keyboardDismissMode = environment.keyboardDismissMode
			}
		}
		onRefreshHandler = environment.onRefresh
		if isViewLoaded, (environment.onRefresh != nil) != (collectionView.refreshControl != nil) {
			syncRefreshControlAttachment()
		}

		if abs(externalBottomSafeAreaInset - environment.bottomSafeAreaInset) > 0.5 {
			externalBottomSafeAreaInset = environment.bottomSafeAreaInset
			if isViewLoaded { syncBottomSafeAreaIfNeeded() }
		}

		if !hasAppliedInitialHostState {
			lastHandledScrollToTopTick = environment.scrollToTopTick
			lastHandledRefreshTick = environment.refreshTick
			hasAppliedInitialHostState = true
		} else {
			let refreshChanged = environment.refreshTick != lastHandledRefreshTick
			let scrollChanged = environment.scrollToTopTick != lastHandledScrollToTopTick
			lastHandledRefreshTick = environment.refreshTick
			lastHandledScrollToTopTick = environment.scrollToTopTick
			if environment.isActive && environment.isTabSelected {
				if refreshChanged {
					triggerProgrammaticRefresh()
				} else if scrollChanged {
					scrollToTop(animated: !UIAccessibility.isReduceMotionEnabled)
				}
			}
		}
	}

	@objc dynamic func tearDown() {
		topFade.tearDown()
		activeRefreshToken = nil
		refreshTask?.cancel()
		refreshTask = nil
		pendingDeferredLayoutInvalidation = false
		cancelPendingRefreshScrollToTop()
		prefetchCoordinator.isActive = false
	}

	func invalidateLayoutIfIdle() {
		guard isViewLoaded else { return }
		if collectionView.isDragging || collectionView.isDecelerating {
			pendingDeferredLayoutInvalidation = true
			return
		}
		pendingDeferredLayoutInvalidation = false
		UIView.performWithoutAnimation {
			collectionView.collectionViewLayout.invalidateLayout()
		}
	}

	private func flushDeferredLayoutInvalidationIfIdle() {
		guard pendingDeferredLayoutInvalidation, isViewLoaded,
			  !collectionView.isDragging, !collectionView.isDecelerating else { return }
		pendingDeferredLayoutInvalidation = false
		UIView.performWithoutAnimation {
			collectionView.collectionViewLayout.invalidateLayout()
		}
	}

	/// Resting top content offset excluding any temporary `UIRefreshControl` inset expansion.
	var restingTopContentOffsetY: CGFloat {
		-(collectionView.safeAreaInsets.top + collectionView.contentInset.top)
	}

	@objc dynamic func scrollToTop(animated: Bool) {
		prefetchCoordinator.endScrolling()
		cancelPendingRefreshScrollToTop()
		let topOffset = CGPoint(x: -collectionView.adjustedContentInset.left, y: restingTopContentOffsetY)
		collectionView.setContentOffset(topOffset, animated: animated)
	}

	@objc dynamic func triggerProgrammaticRefresh() {
		guard isViewLoaded, onRefreshHandler != nil else { return }
		prefetchCoordinator.endScrolling()
		let animated = !UIAccessibility.isReduceMotionEnabled
		guard activeRefreshToken == nil else {
			scrollToTop(animated: animated)
			return
		}
		cancelPendingRefreshScrollToTop()
		syncRefreshControlAttachment()
		if PlayerPlaybackPreferences.interactionHapticsEnabled {
			UIImpactFeedbackGenerator(style: .light).impactOccurred()
		}
		let refreshHeight = max(refreshControl.bounds.height, 60)
		let targetOffset = CGPoint(
			x: -collectionView.adjustedContentInset.left,
			y: restingTopContentOffsetY - refreshHeight
		)
		refreshControl.beginRefreshing()
		collectionView.setContentOffset(targetOffset, animated: animated)
		handleRefreshControl()
	}

	func didFinishHostUpdate() {
		guard pendingScrollToTopAfterRefresh else { return }
		pendingScrollToTopAfterRefresh = false
		// While the refresh control is collapsing, its completion performs the scroll.
		if !refreshCollapsePending { scrollToRestingTopIfIdle() }
	}

	func resetPaginationGate() {
		lastPaginationKey = nil
	}

	func applyContentRevealTransitionIfNeeded(wasPlaceholderOrEmpty: Bool, hasContent: Bool) {
		guard wasPlaceholderOrEmpty, hasContent else { return }
		collectionView.addContentRevealFade()
	}

	func triggerNearEndPaginationIfNeeded<Key: Hashable>(
		index: Int,
		totalCount: Int,
		key: Key,
		thresholdOffset: Int = 4,
		action: () -> Void
	) {
		guard totalCount > 0 else { return }
		let thresholdIndex = max(0, totalCount - thresholdOffset)
		guard index >= thresholdIndex else { return }
		let boxed = AnyHashable(key)
		guard lastPaginationKey != boxed else { return }
		lastPaginationKey = boxed
		action()
	}

	// MARK: - Subclass Hooks

	@objc dynamic func makeCollectionLayout() -> UICollectionViewLayout {
		UICollectionViewFlowLayout()
	}

	@objc dynamic func contentWidthDidChange(from oldWidth: CGFloat, to newWidth: CGFloat) {}

	@objc dynamic func traitsDidChange() {}

	@objc dynamic func shouldSelectItem(at indexPath: IndexPath) -> Bool { true }

	@objc dynamic func didSelectItem(at indexPath: IndexPath) {}

	@objc dynamic func willDisplayItem(at indexPath: IndexPath) {}

	// MARK: - UICollectionViewDelegate

	func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
		collectionView.deselectItem(at: indexPath, animated: false)
		didSelectItem(at: indexPath)
	}

	func collectionView(
		_ collectionView: UICollectionView,
		shouldSelectItemAt indexPath: IndexPath
	) -> Bool {
		shouldSelectItem(at: indexPath)
	}

	func collectionView(
		_ collectionView: UICollectionView,
		didHighlightItemAt indexPath: IndexPath
	) {
		guard allowsSelectionHighlight,
			  let cell = collectionView.cellForItem(at: indexPath) else { return }
		if UIAccessibility.isReduceMotionEnabled {
			cell.contentView.alpha = 0.82
		} else {
			UIView.animate(withDuration: 0.12) { cell.contentView.alpha = 0.82 }
		}
	}

	func collectionView(
		_ collectionView: UICollectionView,
		didUnhighlightItemAt indexPath: IndexPath
	) {
		guard allowsSelectionHighlight,
			  let cell = collectionView.cellForItem(at: indexPath) else { return }
		if UIAccessibility.isReduceMotionEnabled {
			cell.contentView.alpha = 1.0
		} else {
			UIView.animate(withDuration: 0.16) { cell.contentView.alpha = 1.0 }
		}
	}

	func collectionView(
		_ collectionView: UICollectionView,
		willDisplay cell: UICollectionViewCell,
		forItemAt indexPath: IndexPath
	) {
		willDisplayItem(at: indexPath)
	}

	func scrollViewDidScroll(_ scrollView: UIScrollView) {
		topFade.updateOpacity(for: scrollView)
	}

	func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
								   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
		prefetchCoordinator.willEndDragging(scrollView, velocity: velocity, target: targetContentOffset.pointee)
	}

	func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
		prefetchCoordinator.beginDragging(scrollView)
		cancelPendingRefreshScrollToTop()
	}

	func didEndScrolling() {}

	func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
		if !decelerate {
			prefetchCoordinator.endScrolling()
			didEndScrolling()
			flushPendingBottomSafeAreaSyncIfIdle()
			flushDeferredLayoutInvalidationIfIdle()
		}
	}

	func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
		prefetchCoordinator.endScrolling()
		didEndScrolling()
		flushPendingBottomSafeAreaSyncIfIdle()
		flushDeferredLayoutInvalidationIfIdle()
	}

	func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
		prefetchCoordinator.endScrolling()
		didEndScrolling()
		flushPendingBottomSafeAreaSyncIfIdle()
		flushDeferredLayoutInvalidationIfIdle()
	}

	func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
		prefetchCoordinator.endScrolling()
		didEndScrolling()
		// UIRefreshControl reports the end of its inset collapse through this callback.
		guard refreshCollapsePending else {
			flushPendingBottomSafeAreaSyncIfIdle()
			flushDeferredLayoutInvalidationIfIdle()
			return
		}
		refreshCollapsePending = false
		scrollToRestingTopIfIdle()
		flushDeferredLayoutInvalidationIfIdle()
	}

	// MARK: - Private Helpers

	private func syncRefreshControlAttachment() {
		let wantsRefresh = onRefreshHandler != nil
		if wantsRefresh, collectionView.refreshControl !== refreshControl {
			collectionView.refreshControl = refreshControl
		} else if !wantsRefresh, collectionView.refreshControl != nil {
			activeRefreshToken = nil
			refreshTask?.cancel()
			refreshTask = nil
			refreshControl.endRefreshing()
			collectionView.refreshControl = nil
		}
	}

	@objc
	private func handleRefreshControl() {
		guard let onRefreshHandler else {
			refreshControl.endRefreshing()
			return
		}
		refreshTask?.cancel()
		cancelPendingRefreshScrollToTop()
		let token = UUID()
		let generation = refreshScrollGeneration
		activeRefreshToken = token
		refreshTask = Task { @MainActor [weak self] in
			guard let self else { return }
			let didPublishNewTop = await onRefreshHandler()
			guard !Task.isCancelled, activeRefreshToken == token else { return }
			activeRefreshToken = nil
			refreshControl.endRefreshing()
			if didPublishNewTop, generation == refreshScrollGeneration {
				awaitRefreshCollapse()
			}
		}
	}

	private func cancelPendingRefreshScrollToTop() {
		pendingScrollToTopAfterRefresh = false
		refreshCollapsePending = false
		refreshScrollGeneration &+= 1
		refreshScrollTask?.cancel()
		refreshScrollTask = nil
	}

	/// The refreshed snapshot and the end of the collapse arrive in either order.
	/// Scroll on whichever comes last, so the collapse never fights a prepended section.
	private func awaitRefreshCollapse() {
		refreshScrollGeneration &+= 1
		let generation = refreshScrollGeneration
		pendingScrollToTopAfterRefresh = true
		refreshCollapsePending = true
		refreshScrollTask?.cancel()
		refreshScrollTask = Task { @MainActor [weak self] in
			// The collapse reports no completion when it runs without animation.
			try? await Task.sleep(for: .milliseconds(500))
			guard let self, !Task.isCancelled, self.refreshScrollGeneration == generation else { return }
			self.pendingScrollToTopAfterRefresh = false
			guard self.refreshCollapsePending else { return }
			self.refreshCollapsePending = false
			self.scrollToRestingTopIfIdle()
		}
	}

	private func scrollToRestingTopIfIdle() {
		guard isViewLoaded,
			  view.window != nil,
			  !collectionView.isTracking,
			  !collectionView.isDragging else { return }
		collectionView.layoutIfNeeded()
		let targetY = restingTopContentOffsetY
		guard abs(collectionView.contentOffset.y - targetY) > 0.5 else { return }
		let animated = !UIAccessibility.isReduceMotionEnabled
		collectionView.setContentOffset(CGPoint(x: -collectionView.adjustedContentInset.left, y: targetY), animated: animated)
	}

	private func syncBottomSafeAreaIfNeeded() {
		let desiredAdditional = CollectionBottomInset.additional(
			required: externalBottomSafeAreaInset, safeArea: view.safeAreaInsets.bottom, applied: additionalSafeAreaInsets.bottom
		)
		guard abs(additionalSafeAreaInsets.bottom - desiredAdditional) > 0.5 else {
			pendingBottomSafeAreaSync = false
			return
		}
		if isViewLoaded, (collectionView.isDragging || collectionView.isDecelerating) {
			pendingBottomSafeAreaSync = true
			return
		}
		pendingBottomSafeAreaSync = false
		additionalSafeAreaInsets.bottom = desiredAdditional
	}

	private func flushPendingBottomSafeAreaSyncIfIdle() {
		guard pendingBottomSafeAreaSync else { return }
		syncBottomSafeAreaIfNeeded()
	}

	private func registerTraitObservers() {
		registerForTraitChanges([
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitPreferredContentSizeCategory.self,
			UITraitDisplayScale.self,
			UITraitLegibilityWeight.self,
		]) { (self: UIKitBaseCollectionViewController, _) in
			self.prefetchCoordinator.cancelAll()
			self.collectionView.collectionViewLayout.invalidateLayout()
			self.traitsDidChange()
		}
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: UIKitBaseCollectionViewController, _) in
			self.topFade.updateColor()
		}
	}
}

extension CommentFeedContext {
	func environment(_ values: AppServiceEnvironment, coordinator: AppCoordinator?) -> CommentFeedEnvironment {
		CommentFeedEnvironment(
			snapshot: CommentFeedEnvironmentSnapshot(
				colorScheme: values.colorScheme == .dark ? .dark : .light,
				dynamicTypeSize: UIContentSizeCategory(values.dynamicTypeSize),
				horizontalSizeClass: values.horizontalSizeClass == .regular ? .regular : (values.horizontalSizeClass == .compact ? .compact : .unspecified),
				appSurface: values.appSurface,
				layoutDirection: values.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight,
				displayScale: values.displayScale,
				locale: values.locale,
				accessibilityReduceMotion: values.effectiveReduceMotion,
				accessibilityReduceTransparency: values.effectiveReduceTransparency,
				contentFilterRevision: filterRevision,
				collapseFilteredComments: collapseFiltered,
				cloudBlocklistEnabled: blocklistEnabled,
				cloudBlocklistCount: blocklistCount
			),
			coordinator: coordinator,
			openURL: { url in values.openURL(url) }
		)
	}
}

@MainActor
final class FeedGridInteraction: NSObject, UIGestureRecognizerDelegate {
	private weak var list: UICollectionView?
	private var options: () -> ([Int], Int) = { ([], 0) }
	private var refresh: () -> Void = {}
	private var session: FeedGridProfile?
	private var locate: (IndexPath) -> (() -> IndexPath?)? = { _ in nil }
	private var anchor: (() -> IndexPath?)?
	private var fraction: CGFloat = 0
	private var offset: CGFloat = 0
	private var preview: Int?
	private var saved: (profile: FeedGridProfile, value: Int)?
	private let badge = UILabel()

	func install<Section: Hashable & Sendable, Item: Hashable & Sendable>(on list: UICollectionView,
								source: UICollectionViewDiffableDataSource<Section, Item>?,
								options: @escaping () -> ([Int], Int), refresh: @escaping () -> Void) {
		locate = { [weak source] path in
			guard let id = source?.itemIdentifier(for: path) else { return nil }
			return { [weak source] in source?.indexPath(for: id) }
		}
		self.list = list
		self.options = options
		self.refresh = refresh
		let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handle(_:)))
		pinch.delegate = self
		list.addGestureRecognizer(pinch)
		NotificationCenter.default.addObserver(self, selector: #selector(changed), name: FeedGridProfile.changed, object: UserDefaults.standard)
	}

	func tearDown() {
		NotificationCenter.default.removeObserver(self)
		options = { ([], 0) }
		refresh = {}
		badge.removeFromSuperview()
	}

	@objc private func changed() {
		saved = nil
		guard session == nil else { return }
		refresh()
	}

	func columns(width: CGFloat, pane: CGFloat?, automatic: Int) -> Int {
		guard let list else { return automatic }
		let profile = FeedGridProfile.current(list)
		if saved?.profile != profile { saved = (profile, profile.preferred()) }
		let requested = session == profile ? preview : nil
		return profile.resolve(requested ?? saved?.value ?? 0, automatic: automatic, width: width, pane: pane,
							   accessibility: list.traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
	}

	func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
		guard let list, FeedGridProfile.current(list).supportsPinch,
			  !list.traitCollection.preferredContentSizeCategory.isAccessibilityCategory,
			  UserDefaults.standard.object(forKey: FeedGridProfile.pinchKey) as? Bool ?? true else { return false }
		let (choices, current) = options()
		return choices.contains { $0 != current }
	}

	@objc private func handle(_ pinch: UIPinchGestureRecognizer) {
		guard let list else { return }
		if update(state: pinch.state, scale: pinch.scale, point: pinch.location(in: list)) {
			pinch.scale = 1
		}
	}

	// Consume relative scale only when crossing a step, so reversing feels immediate at a limit.
	@discardableResult
	func update(state: UIGestureRecognizer.State, scale: CGFloat, point: CGPoint) -> Bool {
		guard let list else { return false }
		let profile = FeedGridProfile.current(list)
		switch state {
		case .began:
			session = profile
			let nearest = list.visibleCells.min {
				hypot($0.center.x - point.x, $0.center.y - point.y) < hypot($1.center.x - point.x, $1.center.y - point.y)
			}.flatMap { list.indexPath(for: $0) }
			anchor = nearest.flatMap(locate)
			if let nearest, let frame = list.cellForItem(at: nearest)?.frame {
				fraction = min(1, max(0, (point.y - frame.minY) / max(1, frame.height)))
				offset = frame.minY + fraction * frame.height - list.contentOffset.y
			}
			return true
		case .changed:
			guard session == profile, scale < 0.84 || scale > 1.19 else { return false }
			let (choices, current) = options()
			let next = scale < 1 ? choices.first { $0 > current } : choices.last { $0 < current }
			guard let next else { return true }
			preview = next
			reflow(list)
			UISelectionFeedbackGenerator().selectionChanged()
			show(next, in: list)
			return true
		case .ended, .cancelled, .failed:
			let value = preview
			preview = nil
			if let value, state == .ended, session == profile, !options().0.isEmpty {
				profile.save(value)
			} else if value != nil {
				reflow(list)
			}
			session = nil
			anchor = nil
		default: break
		}
		return false
	}

	private func reflow(_ list: UICollectionView) {
		UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.2,
					   delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
			self.refresh()
			list.layoutIfNeeded()
			guard let path = self.anchor?(), path.section < list.numberOfSections,
				  path.item < list.numberOfItems(inSection: path.section),
				  let frame = list.layoutAttributesForItem(at: path)?.frame else { return }
			let bottom = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
			let y = frame.minY + self.fraction * frame.height - self.offset
			list.contentOffset.y = max(-list.adjustedContentInset.top, min(bottom, y))
		}
	}

	private func show(_ count: Int, in list: UICollectionView) {
		guard let host = list.superview else { return }
		badge.layer.removeAllAnimations()
		badge.text = String(format: String(localized: "%lld columns"), count)
		badge.textAlignment = .center
		badge.backgroundColor = .label.withAlphaComponent(0.85)
		badge.textColor = .systemBackground
		badge.font = .preferredFont(forTextStyle: .headline)
		badge.sizeToFit()
		badge.bounds.size.width += 32
		badge.bounds.size.height += 20
		badge.layer.cornerRadius = 14
		badge.clipsToBounds = true
		badge.center = CGPoint(x: host.bounds.midX, y: host.bounds.midY)
		host.addSubview(badge)
		badge.alpha = 1
		UIView.animate(withDuration: 0.2, delay: 0.55, options: []) {
			self.badge.alpha = 0
		} completion: { finished in
			if finished { self.badge.removeFromSuperview() }
		}
	}
}
