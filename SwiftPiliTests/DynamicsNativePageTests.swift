import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite(.serialized)
struct DynamicsNativePageTests {
	@Test func authorSurvivesArticlesAndCanBeClearedFromEitherControl() {
		var selection = DynamicsAuthorSelection()
		let first = selection.selectAuthor(42)
		#expect(first == .people(authorMID: 42))
		let article = selection.selectTab(.article, from: .all)
		#expect(article == .category(.article))
		let restored = selection.selectTab(.all, from: .article)
		#expect(restored == first)
		let cleared = selection.selectTab(.all, from: .all)
		#expect(cleared == .category(.all) && selection.mid == nil)
		_ = selection.selectAuthor(22)
		let changed = selection.selectAuthor(23)
		#expect(changed == .people(authorMID: 23))
		let repeated = selection.selectAuthor(23)
		#expect(repeated == .category(.all) && selection.mid == nil)
	}

	@Test func feedRetainsRefreshAndRejectsRetiredLinkActions() throws {
		let page = DynamicsPageController()
		let app = AppCoordinator(playbackHookProvider: { nil })
		let account = DynamicsPageAccount.capture()
		let session = DynamicsPageSession(page: page, account: account, coordinator: app)
		let parent = ContentLinkLifetime()
		let url = try #require(URL(string: "https://example.org/post"))
		var opened: [URL] = []
		let env = CommentFeedEnvironment(coordinator: app, openURL: { opened.append($0) })
		page.applyHostEnvironment(.init(isTabSelected: true, scrollToTopTick: 2))
		session.update(env, parentLink: parent.capture(), defersLinks: true, reducesMotion: true)
		let feed = try #require(page.activeFeed)
		#expect(feed.collectionView.refreshControl != nil && feed.collectionView.scrollsToTop)
		session.openURL(url, selection: .category(.article))
		#expect(opened.isEmpty)
		session.openURL(url, selection: .category(.all))
		#expect(opened == [url])
		parent.invalidate()
		session.openURL(url, selection: .category(.all))
		#expect(opened == [url])
		page.applyHostEnvironment(.init(isTabSelected: false, scrollToTopTick: 3))
		session.update(env, parentLink: parent.capture(), defersLinks: true, reducesMotion: true)
		#expect(page.activeFeed === feed && !feed.collectionView.scrollsToTop)
		#expect(feed.collectionView.refreshControl != nil)
		session.stop()
		page.tearDown()
		session.openURL(url, selection: .category(.all))
		#expect(opened == [url] && page.children.isEmpty)
	}

	@Test func staleAccountDoesNotInstallAFeed() {
		let page = DynamicsPageController()
		let app = AppCoordinator(playbackHookProvider: { nil })
		let current = DynamicsPageAccount.capture()
		let stale = DynamicsPageAccount(loggedIn: current.loggedIn, generation: current.generation,
										revision: current.revision &+ 1)
		page.updatePage(account: stale, coordinator: app, environment: .init(coordinator: app),
						parentLink: nil, defersLinks: false, reducesMotion: true)
		#expect(page.activeFeed == nil && page.children.isEmpty)
		page.updatePage(account: current, coordinator: app, environment: .init(coordinator: app),
						parentLink: nil, defersLinks: false, reducesMotion: true)
		#expect(page.activeFeed != nil && page.children.count == 1)
		page.tearDown()
		#expect(page.children.isEmpty)
	}

	@Test func nativeMomentRouteInstallsAndDetachesDetail() throws {
		let input = NativeRouteInput(destination: .moment("native-detail"), coordinator: AppCoordinator(),
									 environment: .init(), motion: .current, bottomInset: 0, scrollTick: 0,
									 covers: CoverPresentationStore.shared.presentation)
		let route = input.makePage()
		route.apply(input, initial: true)
		let page = try #require(route.controller as? MomentDetailPageController)
		#expect(page.dynamicId == "native-detail")
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
		page.view.layoutIfNeeded()
		#expect(page.single != nil)

		route.detach()
		#expect(!page.isCurrent)
		#expect(page.single == nil)
	}

	@Test func resizingKeepsOneDockAndPreservesDraftAndSection() throws {
		let page = MomentDetailPageController(dynamicId: "native-detail", supportsPadSplit: true)
		defer { page.teardown() }
		let app = AppCoordinator(playbackHookProvider: { nil })
		var env = CommentFeedEnvironment(snapshot: .init(horizontalSizeClass: .regular), coordinator: app)
		page.model.item = try item()
		page.composer.commentText = "draft"
		page.composer.commentSelection = NSRange(location: 2, length: 1)
		let draft = page.composer
		func resize(_ width: CGFloat, _ height: CGFloat) {
			page.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
			page.update(environment: env, linkState: nil, reduceMotion: true, dismiss: {})
			page.view.layoutIfNeeded()
		}
		resize(820, 1100)
		let single = try #require(page.single)
		let dock = try #require(single.view.subviews.compactMap { $0 as? MomentBottomDockView }.first)
		resize(830, 1080)
		#expect(page.single === single && dock.superview === single.view)
		resize(1100, 800)
		let split = try #require(page.split)
		#expect(single.parent == nil && dock.superview == nil && page.single == nil)
		#expect(page.children.count == 1 && split.parent === page)
		let panel = try #require(split.header.superview)
		#expect(panel.subviews.filter { $0 is MomentBottomDockView }.count == 1)
		page.selectSection(.forwards)
		env.snapshot.layoutDirection = .rightToLeft
		resize(1200, 800)
		#expect(page.split === split && panel.frame.maxX == split.primary.view.frame.minX)
		env.snapshot.horizontalSizeClass = .compact
		resize(1200, 800)
		#expect(page.split == nil && split.parent == nil && page.single != nil)
		#expect(!panel.subviews.contains { $0 is MomentBottomDockView })
		#expect(page.section == .forwards && page.composer === draft && draft.commentText == "draft")
		#expect(draft.commentSelection == NSRange(location: 2, length: 1))
	}

	@Test(arguments: [320, 740])
	func detailFeedbackFitsBeforeContentArrives(width: Int) throws {
		let page = MomentDetailPageController(dynamicId: "native-detail", supportsPadSplit: false)
		defer { page.teardown() }
		let app = AppCoordinator(playbackHookProvider: { nil })
		page.view.frame = CGRect(x: 0, y: 0, width: CGFloat(width), height: 800)
		func render() {
			page.update(environment: .init(coordinator: app), linkState: nil, reduceMotion: true, dismiss: {})
			page.view.layoutIfNeeded()
		}
		render()
		let single = try #require(page.single)
		let list = try #require(single.view.subviews.compactMap { $0 as? UICollectionView }.first)
		#expect(list.numberOfSections == 0)
		func feedbackHeight() throws -> CGFloat {
			render()
			list.layoutIfNeeded()
			try #require(list.numberOfSections == 1)
			let path = IndexPath(item: 0, section: 0)
			let cell = try #require(list.cellForItem(at: path) as? UIKitCommentFeedCell)
			let attributes = UICollectionViewLayoutAttributes(forCellWith: path)
			attributes.size = CGSize(width: CGFloat(width), height: 1)
			let height = cell.preferredLayoutAttributesFitting(attributes).size.height
			#expect(height > 1 && height < UIView.layoutFittingExpandedSize.height)
			return height
		}
		page.model.isLoading = true
		let loadingHeight = try feedbackHeight()
		page.model.isLoading = false
		page.model.error = String(repeating: "Unable to load. ", count: 8)
		let errorHeight = try feedbackHeight()
		#expect(errorHeight > loadingHeight)
		page.model.error = nil
		render()
		#expect(list.numberOfSections == 0)
	}

	@Test func detailObservesNewContentAndOnlyRemovesOwnedNavigationItems() async throws {
		let owner = UIViewController()
		let navigation = UINavigationController(rootViewController: owner)
		navigation.loadViewIfNeeded()
		let page = MomentDetailPageController(dynamicId: "native-detail", supportsPadSplit: false)
		owner.addChild(page)
		owner.view.addSubview(page.view)
		page.didMove(toParent: owner)
		page.view.frame = CGRect(x: 0, y: 0, width: 1100, height: 800)
		let app = AppCoordinator(playbackHookProvider: { nil })
		page.update(environment: .init(snapshot: .init(horizontalSizeClass: .regular), coordinator: app),
					linkState: nil, reduceMotion: true, dismiss: {})
		page.view.layoutIfNeeded()
		let single = try #require(page.single)
		#expect(owner.navigationItem.titleView is MomentPrincipalTitleUIView)
		let more = try #require(owner.navigationItem.rightBarButtonItem)
		let original = try #require(more.menu)
		page.model.item = try item()
		for _ in 0..<20 where more.menu === original { await Task.yield() }
		let updated = try #require(more.menu)
		#expect(page.single === single && updated !== original)
		#expect(updated.children.contains { $0.title == String(localized: "Copy All") })
		#expect(updated.children.contains { $0.title == String(localized: "Select Text") })
		let replacement = UIView()
		let button = UIBarButtonItem()
		owner.navigationItem.titleView = replacement
		owner.navigationItem.rightBarButtonItem = button
		page.teardown()
		#expect(owner.navigationItem.titleView === replacement && owner.navigationItem.rightBarButtonItem === button)
		#expect(page.children.isEmpty && !page.isCurrent)
		page.selectSection(.likes)
		#expect(page.section == .comments)
	}

	private func item() throws -> DynamicFeedResult.DynamicItem {
		try JSONDecoder().decode(DynamicFeedResult.DynamicItem.self, from: Data("""
		{"id_str":"native-detail","modules":{"module_author":{"mid":42,"name":"Author"},
		"module_dynamic":{"desc":{"text":"Body"}}}}
		""".utf8))
	}
}
