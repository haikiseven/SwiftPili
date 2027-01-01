import Foundation
import Observation
import Testing
import UIKit
@testable import SwiftPili

private final class DivisionFeedSpy: UIKitBaseCollectionViewController {
	private(set) var passes = 0

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		passes += 1
	}
}

@MainActor
@Suite(.serialized)
struct HomePageTests {
	@Test func adaptiveMarginsAndFoldedGutters() {
		for (width, margin): (CGFloat, CGFloat) in [(390, 16), (679, 16), (680, 20), (834, 20), (999, 20), (1000, 24), (1366, 24)] {
			#expect(FeedColumnPolicy.feedMargin(for: width, divided: false) == margin)
			#expect(FeedColumnPolicy.feedMargin(for: width, divided: true) == 16)
			let columns = DynamicsWaterfallCollectionLayout.columns(width: width, division: nil, accessibility: false)
			#expect(columns.origins.first == margin)
			#expect((columns.origins.last ?? 0) + columns.width <= width - margin)
			#expect(FeedColumnPolicy.scheduleMargin(for: width, divided: false) == max(margin, (width - 1040) / 2))
		}
		#expect(LibraryRowMetrics.contentWidth(for: 1366) == 1240)
		#expect(LibraryRowMetrics.contentWidth(for: 834) == 794)
		for width: CGFloat in [669, 834, 951, 1024, 1366] {
			for x: CGFloat in [70, width / 2 - 20, width - 130] {
				let fold = CGRect(x: x, y: 0, width: 40, height: 740)
				for large in [false, true] {
					let layout = DynamicsWaterfallCollectionLayout.columns(width: width, division: fold, accessibility: large)
					for origin in layout.origins {
						#expect(origin >= 0 && origin + layout.width <= width)
						#expect(origin + layout.width <= fold.minX || origin >= fold.maxX)
					}
				}
			}
		}
	}

	@Test func dividerIsOnePhysicalPixel() {
		for scale: CGFloat in [2, 3] {
			let traits = UITraitCollection(displayScale: scale)
			#expect(AppDivider.thickness(traits) * scale == 1)
		}
		let high = UITraitCollection(accessibilityContrast: .high)
		#expect(AppDivider.subtle.color.resolvedColor(with: high).cgColor.alpha >= 0.6)
	}

	@Test func skeletonAndLoadedCoversShareGeometry() throws {
		let skeleton = UIKitGridSkeletonCell(frame: .zero)
		skeleton.configurePoster(columnWidth: 120, accessibilityLabel: nil)
		let poster = UIKitPosterCardCell(frame: .zero)
		let cover = try #require(poster.contentView.subviews.compactMap { $0 as? UIKitCoverBoxView }.first)
		#expect(cover.imageView.layer.cornerRadius == VideoCardMetrics.posterRadius)
		#expect(skeleton.contentView.subviews.contains { $0.layer.cornerRadius == cover.imageView.layer.cornerRadius })
		for style: UIKitRowVideoCell.RowStyle in [.feed, .library] {
			let row = UIKitRowSkeletonCell(frame: .zero)
			row.configure(style: style, columnWidth: 350, coverPresentation: .init(aspect: .current, display: .current),
						  accessibilityLabel: nil)
			#expect(row.contentView.subviews.contains { $0.layer.cornerRadius == style.coverRadius })
		}
	}

	@Test func gridSettingUpdatesBothFeedsAndLeavesRowsAlone() {
		let home = HomeFeedCollectionViewController()
		let live = LiveFeedCollectionViewController()
		home.loadViewIfNeeded()
		live.loadViewIfNeeded()
		let profile = FeedGridProfile.current(home.collectionView)
		let old = profile.preferred()
		defer {
			home.tearDown()
			live.tearDown()
			profile.save(old)
		}
		profile.save(2)
		#expect(home.columns(for: 1040) == 2)
		#expect(live.columns(for: 1040) == 2)
		profile.save(3)
		#expect(home.columns(for: 1040) == 3)
		#expect(live.columns(for: 1040) == 3)
		home.layoutMode = .list
		#expect(home.columns(for: 1040) == 2)
		profile.save(0)
		#expect(live.columns(for: 1040) >= 4)
	}

	@Test func pinchStepsPreviewCancelAndCommit() {
		let list = UICollectionView(frame: CGRect(x: 0, y: 0, width: 1000, height: 700),
									collectionViewLayout: UICollectionViewFlowLayout())
		let source = UICollectionViewDiffableDataSource<Int, Int>(collectionView: list) { _, _, _ in nil }
		let profile = FeedGridProfile.current(list)
		let old = profile.preferred()
		defer { profile.save(old) }
		profile.save(0)
		let interaction = FeedGridInteraction()
		defer { interaction.tearDown() }
		var current = 2
		interaction.install(on: list, source: source, options: { ([2, 3, 4], current) }, refresh: {
			current = interaction.columns(width: 1000, pane: nil, automatic: 2)
		})
		interaction.update(state: .began, scale: 1, point: .zero)
		#expect(!interaction.update(state: .changed, scale: 0.95, point: .zero))
		interaction.update(state: .changed, scale: 0.8, point: .zero)
		#expect(current == 3)
		#expect(profile.preferred() == 0)
		interaction.update(state: .cancelled, scale: 1, point: .zero)
		#expect(current == 2)
		interaction.update(state: .began, scale: 1, point: .zero)
		interaction.update(state: .changed, scale: 0.8, point: .zero)
		interaction.update(state: .changed, scale: 1.3, point: .zero)
		#expect(current == 2)
		interaction.update(state: .changed, scale: 0.8, point: .zero)
		interaction.update(state: .ended, scale: 1, point: .zero)
		#expect(profile.preferred() == 3)
	}

	@Test func columnSettingsPreviewAndChoices() {
		let settings = FeedGridSettingsController(style: .insetGrouped)
		settings.loadViewIfNeeded()
		settings.view.layoutIfNeeded()
		let table = settings.tableView!
		let profile = FeedGridProfile.current(table)
		let old = profile.preferred()
		defer { profile.save(old) }
		#expect(settings.tableView(table, numberOfRowsInSection: 1) == profile.choices.count + 1)
		let path = IndexPath(row: 1, section: 1)
		settings.tableView(table, didSelectRowAt: path)
		#expect(profile.preferred() == 2)
		#expect(settings.tableView(table, cellForRowAt: path).accessoryType == .checkmark)
		settings.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1))
		#expect(profile.preferred() == 0)
	}

	@Test func manualGridKeepsPreferencesAcrossWindowChanges() throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let profile = FeedGridProfile.padLandscape
		profile.save(8, in: defaults)
		#expect(FeedGridProfile.padPortrait.preferred(in: defaults) == 0)
		let saved = profile.preferred(in: defaults)
		#expect(profile.resolve(saved, automatic: 2, width: 420, pane: nil, accessibility: false) == 2)
		#expect(profile.resolve(saved, automatic: 6, width: 1300, pane: nil, accessibility: false) == 8)
		#expect(profile.resolve(saved, automatic: 2, width: 1300, pane: nil, accessibility: true) == 2)
		profile.save(0, in: defaults)
		#expect(profile.preferred(in: defaults) == 0)
	}

	@Test func foldingGridUsesEvenColumnsAndFitsBothPanes() {
		let profile = FeedGridProfile.unfolded
		#expect(profile.allowed(width: 1300, pane: 430) == [2, 4])
		#expect(profile.allowed(width: 1300, pane: 432) == [2, 4, 6])
		#expect(profile.allowed(width: 1300, pane: 580) == [2, 4, 6, 8])
		let margins = HomeFeedMargins(width: 1300, division: CGRect(x: 610, y: 0, width: 40, height: 800))
		for count in [6, 8] {
			let widths = (0..<count).map { margins.homeColumn(width: 1300, count: count, item: $0, rtl: false) }
			let total = widths.reduce(0, +) + CGFloat(count - 2) * AppSpacing.column + margins.spacing
			#expect(abs(total - 1300) < 0.001)
		}
		#expect(!FeedGridProfile.cover.supportsPinch)
		#expect(FeedGridProfile.unfolded.supportsPinch)
	}

	@Test func feedRelayoutsWhenOnlyTheDivisionChanges() throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = DivisionTrackingWindow(windowScene: scene)
		let feed = DivisionFeedSpy()
		defer { feed.tearDown() }
		window.rootViewController = feed
		window.isHidden = false
		defer { window.isHidden = true }
		window.layoutIfNeeded()
		feed.view.layoutIfNeeded()
		let collection = feed.collectionView
		let initialWidth = feed.currentContentWidth
		let book = CGRect(x: 397, y: 0, width: 40, height: 669)
		for division: CGRect? in [book, nil] {
			let baseline = feed.passes
			window.publishDivisionChange(division)
			window.updateTraitsIfNeeded()
			feed.view.updateTraitsIfNeeded()
			feed.view.layoutIfNeeded()
			#expect(feed.passes > baseline)
			#expect(feed.collectionView === collection)
			#expect(feed.currentContentWidth == initialWidth)
		}
	}

	@Test func gridFollowsContainerWidthWithoutRequiringPadIdiom() {
		let feed = HomeFeedCollectionViewController()
		feed.loadViewIfNeeded()
		defer { feed.tearDown() }
		feed.traitOverrides.horizontalSizeClass = .regular
		feed.updateTraitsIfNeeded()
		#expect(feed.columns(for: 835) == 4)
		#expect(feed.columns(for: 760) == 3)
		feed.traitOverrides.horizontalSizeClass = .compact
		feed.updateTraitsIfNeeded()
		#expect(feed.columns(for: 434) == 2)
		feed.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
		feed.updateTraitsIfNeeded()
		#expect(feed.columns(for: 434) == 1)
	}

	@Test func flatPortraitGridFitsBetweenSystemBarsAndRetainsTheSameFeed() {
		let feed = HomeFeedCollectionViewController()
		feed.loadViewIfNeeded()
		defer { feed.tearDown() }
		feed.traitOverrides.preferredContentSizeCategory = .large
		let collection = feed.collectionView
		let layouts: [(width: CGFloat, bar: CGFloat, regular: Bool, columns: Int)] = [
			(466, 0, false, 2), (951, 84, true, 4), (669, 84, true, 3),
			(669, 0, true, 3), (466, 0, false, 2), (300, 0, false, 1),
		]
		for layout in layouts {
			feed.traitOverrides.horizontalSizeClass = layout.regular ? .regular : .compact
			feed.updateTraitsIfNeeded()
			let safeWidth = layout.width - layout.bar
			let width = safeWidth - 2 * FeedColumnPolicy.horizontalMargin(for: safeWidth)
			#expect(feed.columns(for: width) == layout.columns)
			#expect(feed.usesWideHero(width: width) == (layout.columns >= 3))
			#expect(feed.collectionView === collection)
		}
		feed.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
		feed.updateTraitsIfNeeded()
		#expect(feed.columns(for: 553) == 1)
		#expect(!feed.usesWideHero(width: 553))
	}

	@Test func homeChannelsFadeTracksScrollingWithoutMovingTheHeader() throws {
		let sections: [HomeSection] = [.recommend, .popular, .ranking, .anime, .movies]
		let page = HomePageController(model: model { _, _ in .init(item: []) },
									  selection: .init(visible: sections), openMessages: {},
									  openVideo: { _ in }, navigate: { _ in }, playAll: { _, _ in })
		defer { page.tearDown() }
		page.applyHostEnvironment(.init(isActive: true, isTabSelected: true))
		var header = HomePageHeader(visible: sections, regular: false, loggedIn: false, badge: nil)
		page.update(header: header, layout: .grid)
		page.view.frame = CGRect(x: 0, y: 0, width: 951, height: 669)
		page.view.layoutIfNeeded()
		let feed = try #require(page.recommendation?.list)
		let list = feed.collectionView
		let frame = feed.view.frame
		let gradient = try #require(feed.view.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.first)
		#expect(gradient.opacity == 0 && gradient.frame.width == frame.width)
		#expect(gradient.frame.height == ScrollTopFade.maxHeight)
		for y: CGFloat in [-30, 8, 100, 0] {
			list.contentOffset.y = y - list.adjustedContentInset.top
			let expected = Float(min(1, max(0, y / gradient.bounds.height)))
			#expect(abs(gradient.opacity - expected) < 0.01)
			#expect(gradient.frame.minY == 0 && feed.view.frame == frame)
		}

		for section in [HomeSection.popular, .ranking, .anime, .movies] {
			page.select(section)
			page.view.layoutIfNeeded()
			let activeChild = try #require(page.children.first { !$0.view.isHidden })
			let childFeed = try #require(
				activeChild.children.compactMap { $0 as? UIKitBaseCollectionViewController }.first
			)
			let childGradient = try #require(
				childFeed.view.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.first
			)
			#expect(childGradient.frame.height == ScrollTopFade.maxHeight)
		}

		header.reduceTransparency = true
		page.update(header: header, layout: .grid)
		#expect(gradient.superlayer == nil && page.recommendation?.list === feed)
		let currentChild = try #require(page.children.first { !$0.view.isHidden })
		let currentFeed = try #require(
			currentChild.children.compactMap { $0 as? UIKitBaseCollectionViewController }.first
		)
		#expect(currentFeed.view.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.isEmpty == true)
	}

	@Test func scrollTopFadeMatchesDarkWindowWhenChildMountsAfterAddChild() throws {
		let sections: [HomeSection] = [.recommend, .popular, .ranking, .anime, .movies]
		let page = HomePageController(model: model { _, _ in .init(item: []) },
									  selection: .init(visible: sections), openMessages: {},
									  openVideo: { _ in }, navigate: { _ in }, playAll: { _, _ in })
		let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
		window.overrideUserInterfaceStyle = .dark
		window.rootViewController = page
		window.isHidden = false
		defer {
			page.tearDown()
			window.isHidden = true
			window.rootViewController = nil
		}
		page.applyHostEnvironment(.init(isActive: true, isTabSelected: true))
		let header = HomePageHeader(visible: sections, regular: false, loggedIn: false, badge: nil)
		page.update(header: header, layout: .grid)
		page.select(.popular)
		window.layoutIfNeeded()
		page.view.layoutIfNeeded()

		let charts = try #require(page.children.first { !$0.view.isHidden })
		let popularFeed = try #require(
			charts.children.compactMap { $0 as? UIKitBaseCollectionViewController }.first
		)
		let gradient = try #require(
			popularFeed.view.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.first
		)
		func topColor(of layer: CAGradientLayer) throws -> UIColor {
			let colors = try #require(layer.colors as? [CGColor])
			return UIColor(cgColor: try #require(colors.first))
		}
		let expectedDark = UIColor.systemBackground.resolvedColor(with: popularFeed.view.traitCollection)
		var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
		var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
		try topColor(of: gradient).getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
		expectedDark.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
		#expect(popularFeed.view.traitCollection.userInterfaceStyle == .dark)
		#expect(abs(r1 - r2) < 0.01 && abs(g1 - g2) < 0.01 && abs(b1 - b2) < 0.01)

		window.overrideUserInterfaceStyle = .light
		window.updateTraitsIfNeeded()
		popularFeed.view.updateTraitsIfNeeded()
		let expectedLight = UIColor.systemBackground.resolvedColor(with: popularFeed.view.traitCollection)
		try topColor(of: gradient).getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
		expectedLight.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
		#expect(popularFeed.view.traitCollection.userInterfaceStyle == .light)
		#expect(abs(r1 - r2) < 0.01 && abs(g1 - g2) < 0.01 && abs(b1 - b2) < 0.01)
	}

	@Test func scrollToTopPreservesLeadingSystemInset() {
		let feed = DivisionFeedSpy()
		feed.loadViewIfNeeded()
		defer { feed.tearDown() }
		let collection = feed.collectionView
		collection.contentInset = .init(top: 0, left: 84, bottom: 0, right: 0)
		collection.contentOffset = .init(x: -84, y: 200)
		feed.scrollToTop(animated: false)
		#expect(collection.contentOffset.x == -collection.adjustedContentInset.left)
		#expect(collection.contentOffset.y == feed.restingTopContentOffsetY)
	}

	@Test func asymmetricHomeUsesFullSafeWidthAndMirrorsReadingOrder() {
		let margins = HomeFeedMargins(width: 835, division: CGRect(x: 439.5, y: 0, width: 40, height: 669))
		let width = margins.homeWidth(835)
		#expect(width == 835)
		let cards = (0..<4).map { margins.homeColumn(width: width, count: 4, item: $0, rtl: false) }
		#expect(cards == [212.75, 212.75, 170.75, 170.75])
		#expect(cards.reduce(0, +) + 2 * AppSpacing.column + margins.spacing == width)
		#expect(margins.homePane(width: width, leading: false, rtl: false) == 353.5)
		#expect(margins.homeColumn(width: width, count: 2, item: 0, rtl: false) == 437.5)
		#expect(margins.homeColumn(width: width, count: 4, item: 0, rtl: true) == cards[3])
		#expect(margins.contentWidth(835) == 751)
	}

	@Test func posterGridRespectsDivisionAndContentSize() {
		#expect(FeedColumnPolicy.posterColumns(width: 900, divided: false, accessibility: false) == 5)
		#expect(FeedColumnPolicy.posterColumns(width: 900, divided: true, accessibility: false) == 4)
		#expect(FeedColumnPolicy.posterColumns(width: 900, divided: true, accessibility: true) == 2)
		#expect(FeedColumnPolicy.posterColumns(width: 358, divided: false, accessibility: true) == 1)
	}

	@Test(arguments: [288, 358, 434, 620, 675, 676, 720, 920, 1080])
	func liveGridSpacing(width: Int) {
		let available = CGFloat(width)
		let gap = UIKitFeedLayoutMetrics.gridColumnSpacing
		let count = FeedColumnPolicy.homeColumns(.liveGrid, width: available, divided: true, accessibility: false)
		let card = FeedColumnPolicy.columnWidth(availableWidth: available, count: count, spacing: gap)
		#expect(count.isMultiple(of: 2))
		#expect(card * CGFloat(count) + gap * CGFloat(count - 1) == available)
		if count == 4 { #expect(card >= 160) }
		#expect(FeedColumnPolicy.homeColumns(.liveGrid, width: available, divided: true, accessibility: true) == 2)
	}

	@Test func gridAndHeroAlignAroundOffsetDivision() {
		for x: CGFloat in [350, 390, 430] {
			let division = CGRect(x: x, y: 0, width: 20, height: 900)
			let margins = HomeFeedMargins(width: 800, division: division)
			let width = margins.contentWidth(800)
			let fraction = HomeHeroLayoutMetrics.wideCoverFraction(width: width, divided: true, gutter: margins.spacing)
			let card = margins.columnWidth(width: width, count: 4)
			#expect(margins.divided)
			#expect(abs(card * 2 + AppSpacing.column - fraction * width) < 0.01)
			#expect(margins.left + width * fraction <= division.minX)
			#expect(800 - margins.right - width * fraction >= division.maxX)
		}
	}

	@Test func duoUsesOnlyOneExpandedGutter() {
		let margins = HomeFeedMargins(width: 835, division: CGRect(x: 439.5, y: 0, width: 40, height: 669))
		let width = margins.contentWidth(835)
		#expect(margins.spacing == 44)
		#expect(margins.columnWidth(width: width, count: 4) == 170.75)
		#expect(margins.columnWidth(width: width, count: 2) == 353.5)
	}

	@Test func heroReservesGridGutterOnDividedDisplays() {
		let width: CGFloat = 720
		let cover = width * HomeHeroLayoutMetrics.wideCoverFraction(width: width, divided: true)
		let title = HomeHeroLayoutMetrics.textWidth(width: width, coverWidth: cover, divided: true)
		#expect(title == cover)
		#expect(title + AppSpacing.column + cover == width)
		let regular = width * HomeHeroLayoutMetrics.wideCoverFraction(width: width, divided: false)
		#expect(HomeHeroLayoutMetrics.textWidth(width: width, coverWidth: regular, divided: false) + regular < width)
	}

	@Test func homeGridRespondsToDisplayDivisionAndLargerText() {
		#expect(FeedColumnPolicy.homeColumns(.videoGrid, width: 720, divided: false, accessibility: false) == 3)
		#expect(FeedColumnPolicy.homeColumns(.videoGrid, width: 720, divided: true, accessibility: false) == 4)
		#expect(FeedColumnPolicy.homeColumns(.videoGrid, width: 675, divided: true, accessibility: false) == 2)
		#expect(FeedColumnPolicy.homeColumns(.videoGrid, width: 720, divided: true, accessibility: true) == 2)
		#expect(FeedColumnPolicy.homeColumns(.videoGrid, width: 350, divided: false, accessibility: true) == 1)
	}

	@MainActor @Observable
	fileprivate final class Account {
		var loggedIn = false
		var badge: String?
	}

	private let snapshot = HomeFeedSnapshotStore(fileURL: FileManager.default.temporaryDirectory
		.appendingPathComponent("home-page-\(UUID().uuidString).json"))

	private func model(_ fetch: @escaping @MainActor (Int, Int) async throws -> RecommendResult) -> HomeViewModel {
		let id = UUID().uuidString
		let filters = LocalContentFilterStore(
			storageURL: FileManager.default.temporaryDirectory.appendingPathComponent("filters-\(id).json"),
			keyPrefix: id, observesCloudBlocklist: false
		)
		return HomeViewModel(fetchRecommendations: fetch, contentFilterStore: filters,
							 snapshotStore: snapshot, snapshotAccountScope: { "home-page-tests" })
	}

	private static func item(_ id: Int) -> RecommendResult.RecommendItem {
		.init(id: id, bvid: "BVHome\(id)", title: "Video \(id)", pic: "", pic4By3: nil,
			  cover43: nil, duration: 123, owner: .init(mid: 99, name: "Author", face: ""),
			  stat: .init(view: 42, like: nil, danmaku: nil), goto: "av", uri: nil, roomId: nil)
	}

	@Test func recentChannelsKeepRecommendationsAndEvictLeastRecentlyUsed() {
		var selection = HomeChannelSelection(visible: HomeSection.allCases)
		selection.select(.popular)
		selection.select(.ranking)
		selection.select(.popular)
		selection.select(.anime)
		#expect(selection.selected == .anime)
		#expect(selection.recent == [.recommend, .popular, .anime])
	}

	@Test func observesTabChannelsAndLayoutWithoutReloadingTheCurrentList() async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let channels = HomeChannelPreferences(defaults: defaults)
		let coordinator = AppCoordinator(playbackHookProvider: { nil })
		coordinator.selectedTab = .mine
		let observation = HomePageObservation(coordinator: coordinator, channels: channels, defaults: defaults,
											  isLoggedIn: { false })
		var requests = 0
		let page = HomePageController(model: model { _, _ in
			requests += 1
			throw URLError(.notConnectedToInternet)
		}, selection: .init(visible: channels.visibleSections), observation: observation,
		   openMessages: {}, openVideo: { _ in }, navigate: { _ in }, playAll: { _, _ in })
		defer { page.tearDown() }
		page.applyHostEnvironment(.init())
		let feed = try #require(page.recommendation)
		#expect(!feed.list.isHostTabSelected && feed.loadTask == nil)
		channels.move(fromOffsets: [0], toOffset: 2)
		defaults.set(HomeLayoutMode.list.rawValue, forKey: HomeLayoutMode.storageKey)
		coordinator.selectedTab = .home
		for _ in 0..<100 where requests == 0 { await Task.yield() }
		await feed.loadTask?.value
		#expect(feed.list.layoutMode == .list && feed.list.isHostTabSelected)
		#expect(requests == 1 && page.selection.selected == .recommend)
		defaults.set("unknown", forKey: HomeLayoutMode.storageKey)
		NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)
		for _ in 0..<100 where feed.list.layoutMode != .grid { await Task.yield() }
		#expect(feed.list.layoutMode == .grid && page.recommendation === feed)
		page.applyHostEnvironment(.init(bottomSafeAreaInset: 34))
		#expect(requests == 1 && feed.loadTask == nil)
		coordinator.selectedTab = .mine
		channels.setVisible(false, for: .recommend)
		for _ in 0..<100 where page.recommendation != nil { await Task.yield() }
		#expect(page.selection.selected == .popular && feed.list.parent == nil)
		#expect(page.children.count == 1 && page.children.first is HomeChartsPageController)
	}

	@Test func observesBadgeLoginAndWidthAndRejectsRetiredEvents() async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let channels = HomeChannelPreferences(defaults: defaults)
		let account = Account()
		let observation = HomePageObservation(coordinator: AppCoordinator(playbackHookProvider: { nil }),
											  channels: channels, defaults: defaults,
											  isLoggedIn: { account.loggedIn }, badge: { account.badge })
		var opens = 0
		let page = HomePageController(model: model { _, _ in throw URLError(.notConnectedToInternet) },
									  selection: .init(visible: channels.visibleSections), observation: observation,
									  openMessages: { opens += 1 }, openVideo: { _ in }, navigate: { _ in }, playAll: { _, _ in })
		let owner = UIViewController()
		let nav = UINavigationController(rootViewController: owner)
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		window.rootViewController = nav
		defer { page.tearDown(); window.isHidden = true }
		page.traitOverrides.horizontalSizeClass = .compact
		owner.addChild(page)
		page.view.frame = owner.view.bounds
		owner.view.addSubview(page.view)
		page.didMove(toParent: owner)
		page.applyHostEnvironment(.init())
		window.isHidden = false
		let feed = try #require(page.recommendation)
		let header = try #require(page.view.subviews.compactMap { $0 as? UIStackView }.first)
		let bell = try #require(header.arrangedSubviews.last as? UIButton)
		#expect(bell.isHidden)
		account.badge = "4"
		account.loggedIn = true
		for _ in 0..<100 where bell.isHidden { await Task.yield() }
		#expect(!bell.isHidden && bell.accessibilityValue == "4")
		account.badge = "99+"
		for _ in 0..<100 where bell.accessibilityValue != "99+" { await Task.yield() }
		#expect(bell.accessibilityValue == "99+")
		page.traitOverrides.horizontalSizeClass = .regular
		page.updateTraitsIfNeeded()
		// A regular phone still has its inline bell. Only iPad uses the sidebar.
		if UIDevice.current.userInterfaceIdiom == .pad {
			let wide = try #require(owner.navigationItem.rightBarButtonItem?.customView as? UIButton)
			#expect(bell.isHidden && wide.accessibilityValue == "99+")
			wide.sendActions(for: .touchUpInside)
		} else {
			#expect(!bell.isHidden && bell.accessibilityValue == "99+")
			#expect(owner.navigationItem.rightBarButtonItem == nil)
			bell.sendActions(for: .touchUpInside)
		}
		page.traitOverrides.horizontalSizeClass = .compact
		page.updateTraitsIfNeeded()
		#expect(!bell.isHidden && owner.navigationItem.rightBarButtonItem == nil && feed === page.recommendation)
		account.loggedIn = false
		bell.sendActions(for: .touchUpInside)
		for _ in 0..<100 where !bell.isHidden { await Task.yield() }
		#expect(opens == 1 && bell.isHidden && bell.accessibilityValue == nil)
		account.loggedIn = true
		page.tearDown()
		channels.setVisible(false, for: .recommend)
		page.applyHostEnvironment(.init())
		await Task.yield()
		#expect(page.children.isEmpty && bell.isHidden && owner.navigationItem.rightBarButtonItem == nil)
	}

	@Test func nativeChannelsEvictAndDetach() throws {
		let page = HomePageController(model: model { _, _ in .init(item: []) }, selection: .init(visible: HomeSection.allCases),
									  openMessages: {}, openVideo: { _ in }, navigate: { _ in }, playAll: { _, _ in })
		page.applyHostEnvironment(.init(isTabSelected: false))
		page.update(header: .init(visible: HomeSection.allCases, regular: false, loggedIn: false, badge: nil), layout: .grid)
		page.select(.popular)
		let popular = try #require(page.children.first { $0 is HomeChartsPageController })
		page.select(.ranking)
		page.select(.anime)
		#expect(popular.parent == nil)
		page.select(.movies)
		#expect(page.children.count == 3)
		#expect(page.children.compactMap { $0 as? HomePGCPageController }.count == 2)
		#expect(page.children.filter { !$0.view.isHidden }.count == 1)
		page.update(header: .init(visible: [.recommend], regular: true, loggedIn: false, badge: nil), layout: .list)
		#expect(page.selection.recent == [.recommend])
		#expect(page.children.count == 1)
		page.tearDown()
		#expect(page.children.isEmpty)
	}

	@Test func nativeEditorMovesDownAndProtectsLastChannel() throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let preferences = HomeChannelPreferences(defaults: defaults)
		let editor = HomeChannelEditor(preferences: preferences)
		editor.loadViewIfNeeded()
		let table = try #require(editor.tableView)
		editor.tableView(table, moveRowAt: .init(row: 0, section: 0), to: .init(row: 3, section: 0))
		#expect(preferences.orderedSections == [.popular, .ranking, .anime, .recommend, .movies])
		for row in 0..<5 {
			let cell = editor.tableView(table, cellForRowAt: .init(row: row, section: 0))
			let toggle = try #require(cell.editingAccessoryView as? UISwitch)
			#expect(toggle.isEnabled == (row < 4))
			toggle.isOn = false
			toggle.sendActions(for: .valueChanged)
		}
		#expect(HomeChannelPreferences(defaults: defaults).visibleSections == [.movies])
		editor.tableView(table, didSelectRowAt: .init(row: 0, section: 1))
		#expect(preferences.visibleSections == HomeSection.allCases)
	}

	@Test func growingPopularRefreshReplacesChangedMiddleAndUpdatedMetadata() async throws {
		let model = model { _, _ in .init(item: []) }
		func card(_ id: Int, title: String = "Clip") -> VideoCard {
			VideoCard(aid: id, bvid: "BVTest\(id)", title: title, pic: "", cover43: nil, duration: 90,
					  dimension: nil, owner: .init(mid: 3, name: "UP", face: ""),
					  stat: .init(view: 12, danmaku: 0, reply: 0, favorite: 0, coin: 0, share: 0, like: 1))
		}
		model.popularItems = [card(1), card(2), card(3)]
		let feed = HomeVideoFeedController(feed: .popular, model: model, openVideo: { _ in })
		defer { feed.tearDown() }
		feed.update(environment: .init(), layout: .grid)
		model.popularItems = [card(1, title: "Edited"), card(4), card(3), card(5)]
		for _ in 0..<100 where feed.list.orderedItemIDs.count < 4 { await Task.yield() }
		#expect(feed.list.orderedItemIDs == [.int(1), .int(4), .int(3), .int(5)])
		#expect(feed.list.itemByID[.int(1)]?.title == "Edited")
		#expect(feed.list.itemByID[.int(2)] == nil)
	}

	@Test func popularTabsPreserveRowsAndQueue() throws {
		let model = model { _, _ in .init(item: []) }
		let card = VideoCard(aid: 42, bvid: "BVTest42", title: "Clip", pic: "", cover43: nil, duration: 90,
							 dimension: nil, owner: .init(mid: 3, name: "UP", face: ""),
							 stat: .init(view: 12, danmaku: 0, reply: 0, favorite: 0, coin: 0, share: 0, like: 1))
		model.popularItems = [card]
		model.weeklyItems = [.init(card: card, rcmdReason: "editorial")]
		model.classicsItems = [.init(card: card, achievement: "badge")]
		model.classicsTitle = "  Classics  "
		var names: [String] = []
		let page = HomeChartsPageController(model: model, ranking: false, openVideo: { _ in }) { name, entries in
			names.append(name)
			#expect(entries.map(\.aid) == [42])
		}
		defer { page.tearDown() }
		page.update(environment: .init(), layout: .grid)
		func current() throws -> HomeFeedCollectionViewController {
			try #require(page.children.compactMap { $0 as? HomeFeedCollectionViewController }.first { !$0.view.isHidden })
		}
		let initial = try current()
		page.select(.weekly)
		let weekly = try current()
		#expect(!initial.collectionView.scrollsToTop)
		#expect(weekly.itemByID[.int(42)]?.editorialNote == "editorial")
		let button = try #require(page.view.subviews.flatMap(\.subviews).flatMap(\.subviews).compactMap { $0 as? UIButton }
			.first { $0.accessibilityIdentifier == "weeklySeries.playAll" })
		button.sendActions(for: .touchUpInside)
		page.select(.classics)
		#expect(try current().itemByID[.int(42)]?.achievementBadge == "badge")
		button.sendActions(for: .touchUpInside)
		page.select(.weekly)
		#expect(try current() === weekly)
		page.update(environment: .init(isActive: false), layout: .list)
		button.sendActions(for: .touchUpInside)
		#expect(names == [String(localized: "Weekly Must-Watch"), "Classics"])
		#expect(!weekly.collectionView.scrollsToTop)
	}

	@Test func chartHeadersStayCompactAndKeepActionsOnNarrowWidths() throws {
		let model = model { _, _ in .init(item: []) }
		model.weeklyIssues = [.init(number: 321, subject: "", status: 1, name: "")]
		let page = HomeChartsPageController(model: model, ranking: false, openVideo: { _ in }, playAll: { _, _ in })
		defer { page.tearDown() }
		page.update(environment: .init(), layout: .grid)
		page.view.frame = CGRect(x: 0, y: 0, width: 920, height: 600)
		page.view.layoutIfNeeded()
		let controls = page.view.subviews.flatMap(\.subviews).flatMap(\.subviews)
		let tabs = try #require(controls.compactMap { $0 as? PillBarView<HomeVideoFeed> }.first)
		#expect(tabs.frame.maxX < 600 && tabs.frame.width > 0)
		let normalHeight = tabs.bounds.height
		let weekly = try #require(tabs.viewWithTag(1) as? UIButton)
		weekly.sendActions(for: .touchUpInside)
		#expect(page.selected == .weekly)
		page.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
		page.updateTraitsIfNeeded()
		page.view.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
		page.view.layoutIfNeeded()
		let issue = try #require(controls.compactMap { $0 as? UIButton }.first { $0.menu != nil })
		#expect(issue.menu?.children.count == 1)
		#expect(!issue.isHidden && issue.frame.maxX <= 320)
		#expect(tabs.bounds.height > normalHeight)
		#expect(tabs.bounds.width > 0 && tabs.bounds.width < tabs.idealContentWidth)
		#expect(tabs.frame.maxX <= issue.frame.minX)
	}

	@Test func chartHeaderIsRebuiltOnlyWhenItsInputsChange() async throws {
		let model = model { _, _ in .init(item: []) }
		func card(_ aid: Int) -> VideoCard {
			VideoCard(aid: aid, bvid: "BVTest\(aid)", title: "Clip", pic: "", cover43: nil, duration: 90,
					  dimension: nil, owner: .init(mid: 3, name: "UP", face: ""),
					  stat: .init(view: 12, danmaku: 0, reply: 0, favorite: 0, coin: 0, share: 0, like: 1))
		}
		model.weeklyIssues = [.init(number: 321, subject: "", status: 1, name: "")]
		model.weeklyItems = [.init(card: card(42), rcmdReason: "editorial")]
		let page = HomeChartsPageController(model: model, ranking: false, openVideo: { _ in }, playAll: { _, _ in })
		defer { page.tearDown() }
		page.update(environment: .init(), layout: .grid)
		page.select(.weekly)
		let controls = page.view.subviews.flatMap(\.subviews).flatMap(\.subviews)
		let issue = try #require(controls.compactMap { $0 as? UIButton }.first { $0.menu != nil })
		let menu = try #require(issue.menu)
		// Another page of the feed leaves the header inputs unchanged.
		model.weeklyItems.append(.init(card: card(43), rcmdReason: "editorial"))
		for _ in 0..<10 { await Task.yield() }
		#expect(issue.menu === menu)
		model.weeklyIssues.append(.init(number: 322, subject: "", status: 1, name: ""))
		for _ in 0..<10 { await Task.yield() }
		#expect(issue.menu !== menu && issue.menu?.children.count == 2)
	}

	@Test func rankingMovesPartitionMenuIntoHomeTopBarWithoutSecondaryHeader() throws {
		let owner = UIViewController()
		let nav = UINavigationController(rootViewController: owner)
		nav.loadViewIfNeeded()
		let model = model { _, _ in .init(item: []) }
		let page = HomePageController(
			model: model,
			selection: .init(visible: [.recommend, .ranking]),
			openMessages: {}, openVideo: { _ in }, navigate: { _ in }, playAll: { _, _ in }
		)
		defer { page.tearDown() }
		owner.addChild(page)
		owner.view.addSubview(page.view)
		page.didMove(toParent: owner)
		page.applyHostEnvironment(.init())
		page.update(header: .init(visible: [.recommend, .ranking], regular: false, loggedIn: true, badge: nil), layout: .grid)
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
		page.view.layoutIfNeeded()
		let header = try #require(page.view.subviews.compactMap { $0 as? UIStackView }.first)
		let compactFilter = try #require(header.arrangedSubviews.first { $0.accessibilityIdentifier == "home.rankingPartition" } as? UIButton)
		#expect(compactFilter.isHidden)

		page.select(.ranking)
		page.view.layoutIfNeeded()
		#expect(!compactFilter.isHidden)
		#expect(compactFilter.menu?.children.map(\.title) == HomeRankingPartition.allCases.map(\.label))
		let ranking = try #require(page.children.first { $0 is HomeChartsPageController })
		let rankingButtons = ranking.view.subviews.flatMap(\.subviews).compactMap { $0 as? UIButton }
		#expect(rankingButtons.isEmpty)

		page.update(header: .init(visible: [.recommend, .ranking], regular: true, loggedIn: true, badge: nil), layout: .grid)
		#expect(compactFilter.isHidden)
		#expect(owner.navigationItem.rightBarButtonItems?.count == 2)
		let navFilter = try #require(owner.navigationItem.rightBarButtonItems?.last)
		#expect(navFilter.menu?.children.map(\.title) == HomeRankingPartition.allCases.map(\.label))

		page.select(.recommend)
		#expect(owner.navigationItem.rightBarButtonItems?.count == 1)
	}

	@Test func rankingPartitionSupersedesOutstandingLoadAndReusesCache() async throws {
		var pending: CheckedContinuation<RankingResult, Never>?
		var calls: [HomeRankingPartition] = []
		let result = try JSONDecoder().decode(RankingResult.self, from: Data(#"{"list":[{"aid":42,"bvid":"BVTest42","title":"Track","pic":""}]}"#.utf8))
		let model = HomeViewModel(fetchRanking: { partition in
			calls.append(partition)
			if partition == .all { return await withCheckedContinuation { pending = $0 } }
			return result
		}, snapshotStore: snapshot)
		let old = Task { await model.loadRanking() }
		for _ in 0..<100 where pending == nil { await Task.yield() }
		let continuation = try #require(pending)
		await model.selectRankingPartition(.music)
		continuation.resume(returning: RankingResult(list: [], note: nil))
		let accepted = await old.value
		#expect(!accepted && model.rankingItems.map(\.aid) == [42])
		await model.selectRankingPartition(.sports)
		await model.selectRankingPartition(.music)
		#expect(calls == [.all, .music, .sports])
		let controller = HomeVideoFeedController(feed: .ranking, model: model, openVideo: { _ in })
		defer { controller.tearDown() }
		controller.update(environment: .init(), layout: .grid)
		#expect(controller.list.layoutMode == .list)
		#expect(controller.list.itemByID[.int(42)]?.rank == 1)
		#expect(controller.list.heroBadge == HomeRankingPartition.music.label)
		controller.list.onLastAppear()
		#expect(controller.loadTask == nil)
	}

	@Test func preferencesReconcileWithoutStartingHiddenRecommendations() throws {
		let model = model { _, _ in
			Issue.record("An unselected or retired page must not fetch")
			return .init(item: [])
		}
		let page = HomePageController(model: model, selection: .init(visible: [.ranking, .popular]),
									  openMessages: {}, openVideo: { _ in }, navigate: { _ in }, playAll: { _, _ in })
		page.applyHostEnvironment(.init(isTabSelected: false))
		defer { page.tearDown() }
		func update(_ visible: [HomeSection]) {
			page.update(header: .init(visible: visible, regular: false, loggedIn: false, badge: nil), layout: .grid)
		}
		update([.popular, .ranking])
		page.select(.recommend)
		#expect(page.selection.selected == .ranking)
		update([.movies, .popular])
		#expect(page.selection.selected == .movies)
		#expect(page.recommendation == nil)
		page.applyHostEnvironment(.init(isTabSelected: false, scrollToTopTick: 3))
		update([.recommend, .popular])
		let controller = try #require(page.recommendation)
		#expect(controller.loadTask == nil)
		#expect(controller.list.parent === page)
		page.select(.popular)
		#expect(!controller.list.isHostActive)
		#expect(!controller.list.collectionView.scrollsToTop)
		#expect(controller.list.view.accessibilityElementsHidden && controller.list.view.isHidden)
		page.select(.recommend)
		#expect(page.recommendation === controller)
		#expect(page.children.count == 2)
		#expect(page.children.filter { !$0.view.isHidden }.count == 1)
		#expect(page.children.contains { $0 is HomeChartsPageController })
	}

	@Test func unreadButtonTracksAccountWidthBadgeAndNavigationOwner() throws {
		let owner = UIViewController()
		let nav = UINavigationController(rootViewController: owner)
		nav.loadViewIfNeeded()
		defer { withExtendedLifetime(nav) {} }
		var opens = 0
		let page = HomePageController(model: model { _, _ in .init(item: []) }, selection: .init(visible: [.ranking]),
									  openMessages: { opens += 1 }, openVideo: { _ in }, navigate: { _ in }, playAll: { _, _ in })
		owner.addChild(page)
		owner.view.addSubview(page.view)
		page.didMove(toParent: owner)
		func render(regular: Bool, loggedIn: Bool, badge: String?) {
			page.update(header: .init(visible: [.ranking], regular: regular, loggedIn: loggedIn, badge: badge), layout: .grid)
		}
		render(regular: true, loggedIn: true, badge: "99+")
		let item = try #require(owner.navigationItem.rightBarButtonItem)
		let button = try #require(item.customView as? UIButton)
		#expect(button.accessibilityValue == "99+")
		button.sendActions(for: .touchUpInside)
		render(regular: false, loggedIn: true, badge: "2")
		#expect(owner.navigationItem.rightBarButtonItem == nil)
		let header = try #require(page.view.subviews.compactMap { $0 as? UIStackView }.first)
		let compact = try #require(header.arrangedSubviews.last as? UIButton)
		#expect(!compact.isHidden && compact.accessibilityValue == "2")
		let dot = try #require(compact.subviews.compactMap { $0 as? UILabel }.first { $0.backgroundColor == .systemRed })
		compact.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
		compact.layoutIfNeeded()
		#expect(!dot.isHidden && compact.bounds.contains(dot.frame) && dot.bounds.width >= 14)
		render(regular: false, loggedIn: true, badge: "0")
		#expect(dot.isHidden && compact.accessibilityValue == nil)
		compact.sendActions(for: .touchUpInside)
		button.sendActions(for: .touchUpInside)
		render(regular: false, loggedIn: false, badge: "2")
		#expect(compact.isHidden && compact.accessibilityValue == nil)
		compact.sendActions(for: .touchUpInside)
		#expect(opens == 2)
		render(regular: true, loggedIn: true, badge: nil)
		#expect(owner.navigationItem.rightBarButtonItem === item)
		let unrelated = UIBarButtonItem()
		owner.navigationItem.rightBarButtonItem = unrelated
		page.tearDown()
		#expect(owner.navigationItem.rightBarButtonItem === unrelated)
	}

	@Test func gridResizeKeepsVisibleVideoAcrossColumnCounts() async throws {
		snapshot.save((1...24).map { Self.item($0) }, forAccountScope: "home-page-tests")
		defer { snapshot.clear() }
		let controller = HomeVideoFeedController(model: model { _, _ in .init(item: []) },
												 openVideo: { _ in }, preloadPopular: {})
		defer { controller.tearDown() }
		controller.update(environment: .init(), layout: .grid, showsHero: false)
		let list = controller.list
		let source = try #require(list.dataSource)
		func resize(_ width: CGFloat) async {
			list.view.frame = CGRect(x: 0, y: 0, width: width, height: 540)
			list.view.layoutIfNeeded()
			await Task.yield()
			list.collectionView.layoutIfNeeded()
			let available = list.view.safeAreaLayoutGuide.layoutFrame.width
			let inset = FeedColumnPolicy.horizontalMargin(for: available)
			#expect(list.currentContentWidth == available - 2 * inset)
			let first = list.collectionView.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))
			#expect(first?.frame.minX == inset)
		}
		await resize(420)
		let path = try #require(source.indexPath(for: .gridCard(.int(9))))
		list.collectionView.scrollToItem(at: path, at: .top, animated: false)
		list.collectionView.layoutIfNeeded()
		await resize(1060)
		#expect(list.collectionView.indexPathsForVisibleItems.contains(path))
		await resize(420)
		#expect(list.collectionView.indexPathsForVisibleItems.contains(path))
	}

	@Test func heroToggleKeepsFirstVideoAndOrder() throws {
		snapshot.save([Self.item(1), Self.item(2)], forAccountScope: "home-page-tests")
		defer { snapshot.clear() }
		let model = model { _, _ in .init(item: []) }
		let controller = HomeVideoFeedController(model: model, openVideo: { _ in }, preloadPopular: {})
		defer { controller.tearDown() }
		controller.update(environment: .init(), layout: .grid)
		let source = try #require(controller.list.dataSource)
		#expect(source.snapshot().itemIdentifiers == [.hero(.int(1)), .gridCard(.int(2))])
		controller.update(environment: .init(), layout: .grid, showsHero: false)
		#expect(source.snapshot().itemIdentifiers == [.gridCard(.int(1)), .gridCard(.int(2))])
		controller.update(environment: .init(), layout: .list, showsHero: false)
		#expect(source.snapshot().itemIdentifiers == [.rowCard(.int(1)), .rowCard(.int(2))])
		controller.update(environment: .init(), layout: .list, showsHero: true)
		#expect(source.snapshot().itemIdentifiers == [.hero(.int(1)), .rowCard(.int(2))])
	}

	@Test func cachedFeedRevalidatesOnceAndHiddenFeedRejectsInput() async throws {
		snapshot.save([Self.item(1)], forAccountScope: "home-page-tests")
		defer { snapshot.clear() }
		var pages: [Int] = []
		let model = model { page, _ in
			pages.append(page)
			return .init(item: [Self.item(page + 1)])
		}
		var video: VideoRouteTarget?
		var preloads = 0
		let controller = HomeVideoFeedController(model: model, openVideo: { video = $0 }, canPreload: { true }, preloadPopular: { preloads += 1 })
		defer { controller.tearDown() }
		let list = controller.list
		controller.update(environment: .init(), layout: .grid)
		#expect(list.orderedItemIDs == [.int(1)])
		#expect(list.placeholderCount == 0)
		#expect(list.collectionView.refreshControl === list.refreshControl)
		let initial = try #require(controller.loadTask)
		controller.update(environment: .init(), layout: .grid)
		await initial.value
		#expect(pages == [1])
		#expect(list.orderedItemIDs == [.int(2)])
		let target = try #require(list.itemByID[.int(2)]?.routeTarget)
		#expect(target.videoID == .bvid("BVHome2"))
		#expect(target.preview.durationSeconds == 123)
		controller.update(environment: .init(isActive: false, scrollToTopTick: 2), layout: .list)
		list.onLastAppear()
		list.onSelectVideo(target)
		#expect(video == nil && controller.loadTask == nil)
		#expect(controller.preloadTask == nil && preloads == 0)
		#expect(list.layoutMode == .grid)
		let refreshed = await controller.refresh()
		#expect(!refreshed)
		controller.update(environment: .init(scrollToTopTick: 2), layout: .list)
		#expect(list.layoutMode == .list)
		list.onSelectVideo(target)
		#expect(video == target)
		list.onLastAppear()
		list.onLastAppear()
		await controller.loadTask?.value
		#expect(pages == [1, 2])
		#expect(list.orderedItemIDs == [.int(2), .int(3)])
		await controller.preloadTask?.value
		#expect(preloads == 1)
	}

	@Test func failureRetryRejectsOldReceiptAndRendersEmptySuccess() async throws {
		var attempts = 0
		let model = model { _, _ in
			attempts += 1
			if attempts <= 2 { throw URLError(.notConnectedToInternet) }
			return .init(item: [])
		}
		let controller = HomeVideoFeedController(model: model, openVideo: { _ in }, preloadPopular: {})
		defer { controller.tearDown() }
		let list = controller.list
		controller.update(environment: .init(), layout: .grid)
		#expect(list.placeholderCount == HomeFeedPlaceholder.count)
		await controller.loadTask?.value
		let first = try #require(model.feedback(for: .recommended).failure)
		#expect(list.placeholderCount == 0)
		#expect(list.collectionView.backgroundView is UIContentUnavailableView)
		controller.retry(first)
		await controller.loadTask?.value
		let next = try #require(model.feedback(for: .recommended).failure)
		#expect(first.receipt != next.receipt)
		controller.retry(first)
		#expect(controller.loadTask == nil)
		controller.retry(next)
		await controller.loadTask?.value
		#expect(attempts == 3)
		#expect(model.feedback(for: .recommended).hasSucceeded)
		#expect(list.placeholderCount == 0)
		#expect(list.collectionView.backgroundView is UIContentUnavailableView)
	}

	@Test func refreshOnlySignalsNewTopForPublishedGeneration() async {
		defer { snapshot.clear() }
		var calls = 0
		let model = model { _, _ in
			calls += 1
			switch calls {
			case 1: return .init(item: [Self.item(1)])
			case 2: return .init(item: [])
			case 3: return .init(item: (2...14).map { Self.item($0) })
			default: throw URLError(.timedOut)
			}
		}
		let controller = HomeVideoFeedController(model: model, openVideo: { _ in }, preloadPopular: {})
		defer { controller.tearDown() }
		controller.update(environment: .init(), layout: .grid)
		await controller.loadTask?.value
		let empty = await controller.refresh()
		#expect(!empty)
		let published = await controller.refresh()
		#expect(published)
		let sections = controller.list.rawSections
		#expect(sections.map(\.id) == [2, 1])
		#expect(sections.map(\.items.count) == [13, 1])
		let failed = await controller.refresh()
		#expect(!failed)
		#expect(model.feedback(for: .recommended).failure?.token.kind == .refresh)
		#expect(controller.list.rawSections == sections)
		#expect(controller.list.collectionView.backgroundView == nil)
	}

	@Test func teardownCancelsPendingWorkAndBlocksReactivation() async throws {
		var requests = 0
		let model = model { _, _ in
			requests += 1
			return .init(item: [])
		}
		let controller = HomeVideoFeedController(model: model, openVideo: { _ in }, preloadPopular: {})
		controller.update(environment: .init(), layout: .grid)
		let task = try #require(controller.loadTask)
		controller.tearDown()
		controller.update(environment: .init(), layout: .list)
		await task.value
		#expect(task.isCancelled)
		#expect(controller.loadTask == nil)
		#expect(requests == 0)
	}
}

private final class RefreshFeedSpy: UIKitBaseCollectionViewController, UICollectionViewDataSource {
	override func viewDidLoad() {
		super.viewDidLoad()
		collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "cell")
		collectionView.dataSource = self
	}

	func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { 60 }

	func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
		collectionView.dequeueReusableCell(withReuseIdentifier: "cell", for: indexPath)
	}
}

@MainActor
struct FeedRefreshScrollTests {
	@Test func draggingDuringRefreshCancelsTheAutomaticReturnToTop() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let controller = RefreshFeedSpy()
		window.rootViewController = UINavigationController(rootViewController: controller)
		window.isHidden = false
		defer { controller.tearDown(); window.isHidden = true }
		let layout = try #require(controller.collectionView.collectionViewLayout as? UICollectionViewFlowLayout)
		layout.itemSize = CGSize(width: 160, height: 180)
		var finish: CheckedContinuation<Bool, Never>?
		controller.applyHostEnvironment(.init(onRefresh: {
			await withCheckedContinuation { finish = $0 }
		}))
		window.layoutIfNeeded()
		let list = controller.collectionView
		controller.refreshControl.beginRefreshing()
		controller.refreshControl.sendActions(for: .valueChanged)
		for _ in 0..<100 where finish == nil { await Task.yield() }
		let response = try #require(finish)
		controller.scrollViewWillBeginDragging(list)
		let target = controller.restingTopContentOffsetY + 240
		list.contentOffset.y = target
		controller.scrollViewDidEndDragging(list, willDecelerate: false)
		response.resume(returning: true)
		try await Task.sleep(for: .milliseconds(900))
		#expect(!controller.refreshControl.isRefreshing)
		#expect(abs(list.contentOffset.y - target) < 1)
	}

	@Test func refreshSettlesAtTopAndDropsStaleSnapshotRequest() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let controller = RefreshFeedSpy()
		window.rootViewController = UINavigationController(rootViewController: controller)
		window.isHidden = false
		defer { controller.tearDown(); window.isHidden = true }
		controller.applyHostEnvironment(.init(onRefresh: { true }))
		window.layoutIfNeeded()
		let list = controller.collectionView
		let top = controller.restingTopContentOffsetY

		controller.refreshControl.beginRefreshing()
		controller.refreshControl.sendActions(for: .valueChanged)
		try await Task.sleep(for: .milliseconds(900))
		#expect(!controller.refreshControl.isRefreshing)
		#expect(abs(list.contentOffset.y - top) < 1)

		// A later host update belongs to pagination, not to the finished refresh.
		list.setContentOffset(CGPoint(x: 0, y: top + 240), animated: false)
		controller.didFinishHostUpdate()
		try await Task.sleep(for: .milliseconds(100))
		#expect(abs(list.contentOffset.y - (top + 240)) < 1)
	}
}
