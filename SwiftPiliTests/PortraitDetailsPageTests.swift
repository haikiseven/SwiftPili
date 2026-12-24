import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Portrait fullscreen details")
struct PortraitDetailsPageTests {
	private typealias State = PortraitDetailsPageState

	private var chapters: [VideoChapter] {
		[VideoChapter(id: "first", title: "First", from: 0, to: 8, imgURL: nil),
		 VideoChapter(id: "second", title: "Second", from: 10, to: 25, imgURL: nil)]
	}

	private func fixture() throws -> VideoDetailViewModel {
		let json = #"""
		{"aid":42,"cid":10,"bvid":"BV1test","title":"Demo","desc":"Intro 00:12 av123",
		 "pic":"","duration":75,"pubdate":1,"owner":{"mid":7,"name":"Creator","face":""},
		 "stat":{"view":10,"danmaku":5,"reply":0,"favorite":0,"coin":0,"share":0,"like":1},
		 "staff":[{"mid":7,"name":"Creator"},{"mid":8,"name":"Editor"}],
		 "pages":[{"cid":10,"page":1,"part":" First ","duration":75},{"cid":20,"page":2,"part":" ","duration":0}],
		 "ugc_season":{"id":4,"title":" ","sections":[{"id":1,"episodes":[
		   {"id":1,"aid":42,"cid":10,"title":"A"},{"id":2,"aid":42,"cid":20,"title":"B"}]}]}}
		"""#
		let info = try JSONDecoder().decode(VideoInfo.self, from: Data(json.utf8))
		let model = VideoDetailViewModel()
		model.videoInfo = info
		model.currentCid = 20
		model.relatedVideos = [VideoCard(aid: 55, bvid: "BV2test", title: "Related", pic: "", cover43: nil,
										 duration: 22, dimension: nil, owner: info.owner, stat: info.stat)]
		let source = model.prepareTags(aid: 42, cid: 20, admits: { true }).source
		model.tagPublication = .init(source: source, tags: [
			VideoTag(tagId: 1, tagName: "Search", tagType: nil, musicId: nil, jumpUrl: nil),
			VideoTag(tagId: 2, tagName: "Track", tagType: "bgm", musicId: "123", jumpUrl: nil),
			VideoTag(tagId: 3, tagName: "Jump", tagType: nil, musicId: nil, jumpUrl: "http://www.bilibili.com/video/av123"),
		])
		return model
	}

	@Test func rowsAndEpisodeSelection() throws {
		let model = try fixture()
		let info = try #require(model.videoInfo)
		let state = State(info: info, model: model, chapters: chapters, summaryCount: 2, followPending: false, pickedCid: nil)
		#expect(state.rows == [.title, .creator, .staff, .chapters, .parts, .description, .tags, .related])
		#expect(state.parts?.progressBadge == "P2/2")
		#expect(state.parts?.currentItemTitle == "P2")
		#expect(state.parts?.durationText == nil)
		#expect(state.collection?.title == String(localized: "Collection"))
		#expect(state.collection?.currentIndex == 2)
		#expect(state.collection?.totalCount == 2)
		#expect(state.season?.progressBadge == "2/2")
		#expect(state.season?.currentItemTitle == "B")
		#expect(state.season?.sectionTitle == String(localized: "Collection"))
		model.relatedVideos = []
		model.retireTags()
		let picked = State(info: info, model: model, chapters: [], summaryCount: nil, followPending: true, pickedCid: 10)
		#expect(picked.rows == [.title, .creator, .staff, .parts, .description])
		#expect(picked.parts?.currentItemTitle == "First")
		#expect(picked.parts?.durationText == FormatUtils.duration(75))
		#expect(picked.collection?.currentIndex == 1)
		#expect(picked.changed(.creator, from: state))
		#expect(picked.changed(.title, from: state))
		#expect(State.partsBar([], cid: nil) == nil)
		let season = try #require(info.ugcSeason)
		#expect(State.seasonBar(season, aid: 42, cid: 99)?.progressBadge == "1/2")
	}

	@Test func portraitCardsKeepIndependentActionsAndReconfigure() throws {
		let model = try fixture()
		let info = try #require(model.videoInfo)
		let page = PortraitDetailsPageController()
		defer { page.tearDown() }
		page.view.frame = CGRect(x: 0, y: 0, width: 375, height: 1600)
		var taps: [String] = []
		for cid in [10, 20] {
			let state = State(info: info, model: model, chapters: [], summaryCount: nil,
							  followPending: false, pickedCid: cid)
			page.update(state: state, toast: nil, accent: .systemPink, animated: false) {
				if case .parts = $0 { taps.append("parts") }
				if case .season = $0 { taps.append("season") }
			}
			page.view.layoutIfNeeded()
			let list = try #require(page.view.subviews.compactMap { $0 as? UICollectionView }.first)
			list.layoutIfNeeded()
			let partsIndex = try #require(state.rows.firstIndex(of: .parts))
			let partsCell = try #require(list.cellForItem(at: IndexPath(item: 0, section: partsIndex)) as? VideoEpisodeCardCell)
			let button = try #require(partsCell.contentView.subviews.compactMap { $0 as? UIButton }.first)
			let bar = try #require(state.parts)
			#expect(bar.iconName == "list.number")
			let texts = descendants(button).compactMap { ($0 as? UILabel)?.text }
			#expect(texts.contains(bar.progressBadge) && texts.contains(bar.currentItemTitle))
			#expect(texts.contains(String(localized: "All")))
			button.sendActions(for: .touchUpInside)

			let titleIndex = try #require(state.rows.firstIndex(of: .title))
			let titleCell = try #require(list.cellForItem(at: IndexPath(item: 0, section: titleIndex)) as? PortraitDetailsPageCell)
			let collectionLine = try #require(descendants(titleCell).compactMap { $0 as? VideoCollectionInlineButton }.first)
			let lineTexts = descendants(collectionLine).compactMap { ($0 as? UILabel)?.text }
			let expected = try #require(state.collection)
			#expect(lineTexts.contains(expected.title) && lineTexts.contains(expected.progressText))
			collectionLine.sendActions(for: .touchUpInside)
		}
		#expect(taps == ["parts", "season", "parts", "season"])
	}

	@Test func chapterLeaseAndPlaybackHighlight() throws {
		let owner = PlayerOwnerLease(owner: "video", generation: 1)
		let replaced = PlayerOwnerLease(owner: "video", generation: 2)
		#expect(State.ownedChapters(lease: nil, current: nil, chapters: chapters).isEmpty)
		#expect(State.ownedChapters(lease: owner, current: replaced, chapters: chapters).isEmpty)
		#expect(State.ownedChapters(lease: owner, current: owner, chapters: chapters) == chapters)
		let cell = PortraitDetailsPageChaptersCell(frame: .zero)
		var selected: [String] = []
		cell.send = { if case .chapter(let chapter) = $0 { selected.append(chapter.id) } }
		cell.configure(chapters, accent: .systemPink)
		let buttons = descendants(cell).compactMap { $0 as? UIButton }
		let first = try #require(buttons.first)
		let second = try #require(buttons.last)
		cell.updateTime(3)
		#expect(first.accessibilityTraits.contains(.selected))
		cell.updateTime(9)
		#expect(!first.accessibilityTraits.contains(.selected))
		cell.updateTime(10)
		#expect(second.accessibilityTraits.contains(.selected))
		second.sendActions(for: .touchUpInside)
		cell.prepareForReuse()
		first.sendActions(for: .touchUpInside)
		#expect(selected == ["second"])
	}

	@Test func tagsKeepSourceAndRouteThroughLatestJump() throws {
		let model = try fixture()
		let tags = State.Tags(model: model)
		#expect(tags.normal.map(\.tagName) == ["Search", "Jump"])
		let old = VideoTag(tagId: 3, tagName: "Jump", tagType: nil, musicId: nil, jumpUrl: nil)
		guard case .url(let jump)? = tags.action(for: old), case .search(let query)? = tags.action(for: tags.normal[0]) else {
			Issue.record("Expected URL and search handoffs")
			return
		}
		#expect(jump.absoluteString == "https://www.bilibili.com/video/av123")
		#expect(query == "Search")
		let destination = try #require(tags.music.first?.destination)
		guard case .music(let tag, let source)? = tags.action(for: destination) else {
			Issue.record("Missing music handoff")
			return
		}
		#expect(model.musicDestination(for: tag, source: source) == destination)
		model.currentCid = 10
		#expect(model.musicDestination(for: tag, source: source) == nil)
		#expect(State.Tags(model: model).music.first?.destination == nil)
	}

	@Test func descriptionIncludesSeekAndVideoLinks() throws {
		let model = try fixture()
		let info = try #require(model.videoInfo)
		let cell = PortraitDetailsPageDescriptionCell(frame: .zero)
		var copied: String?
		cell.send = { if case .copyDescription(let value) = $0 { copied = value } }
		cell.configure(desc: info.desc, links: info.descLinks, accent: .systemPink)
		let copy = try #require(descendants(cell).compactMap { $0 as? UIButton }.first {
			$0.accessibilityLabel == String(localized: "Copy Description")
		})
		copy.sendActions(for: .touchUpInside)
		#expect(copied == info.desc)
		let text = try #require(descendants(cell).compactMap { $0 as? UITextView }.first)
		let desc = info.desc as NSString
		let seek = try #require(text.attributedText.attribute(.link, at: desc.range(of: "00:12").location, effectiveRange: nil) as? URL)
		#expect(EmoteText.seekSeconds(from: seek) == 12)
		let link = text.attributedText.attribute(.link, at: desc.range(of: "av123").location, effectiveRange: nil) as? URL
		#expect(link == info.descLinks["av123"])
	}

	@Test func nativePageLoadingGridAndTearDown() throws {
		#expect(State.columns(width: 599) == 2)
		#expect(State.columns(width: 600) == 3)
		#expect(State.columnWidth(390) == 173)
		let model = try fixture()
		let info = try #require(model.videoInfo)
		let page = PortraitDetailsPageController()
		page.update(state: nil, toast: nil, accent: .systemPink, animated: false) { _ in Issue.record("Stale action") }
		let grid = try #require(page.view.subviews.compactMap { $0 as? UICollectionView }.first)
		let spinner = try #require(page.view.subviews.compactMap { $0 as? UIActivityIndicatorView }.first)
		#expect(spinner.isAnimating)
		let state = State(info: info, model: model, chapters: chapters, summaryCount: nil, followPending: false, pickedCid: nil)
		var picks: [Int] = []
		var collapses = 0
		page.update(state: state, toast: nil, accent: .systemPink, animated: false) {
			if case .related(let video) = $0 { picks.append(video.aid) }
			if case .standardView = $0 { collapses += 1 }
		}
		#expect(!spinner.isAnimating)
		let standard = try #require(page.navigationItem.rightBarButtonItem?.customView as? UIButton)
		#expect(standard.accessibilityIdentifier == "portrait.details.standardView")
		standard.sendActions(for: .touchUpInside)
		#expect(grid.numberOfSections == state.rows.count + 1)
		#expect(grid.numberOfItems(inSection: state.rows.count) == 1)
		let video = IndexPath(item: 0, section: state.rows.count)
		page.collectionView(grid, didSelectItemAt: IndexPath(item: 0, section: 0))
		page.collectionView(grid, didSelectItemAt: video)
		page.tearDown()
		standard.sendActions(for: .touchUpInside)
		page.collectionView(grid, didSelectItemAt: video)
		#expect(collapses == 1)
		#expect(picks == [55])
	}

	private func hosted(height: CGFloat) throws -> (window: UIWindow, page: PortraitDetailsPageController, list: UICollectionView) {
		let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
		let page = PortraitDetailsPageController()
		page.view.frame = CGRect(x: 0, y: 0, width: 375, height: height)
		window.addSubview(page.view)
		window.isHidden = false
		let list = try #require(page.view.subviews.compactMap { $0 as? UICollectionView }.first)
		return (window, page, list)
	}

	@Test func lateRelatedVideosKeepMeasuredRowsAndCells() throws {
		let model = try fixture()
		let info = try #require(model.videoInfo)
		let related = model.relatedVideos
		let host = try hosted(height: 2400)
		defer { host.page.tearDown(); host.window.isHidden = true }
		let list = host.list
		func apply() -> State {
			let state = State(info: info, model: model, chapters: chapters, summaryCount: nil, followPending: false, pickedCid: nil)
			host.page.update(state: state, toast: nil, accent: .systemPink, animated: false) { _ in }
			host.page.view.layoutIfNeeded()
			list.layoutIfNeeded()
			return state
		}
		func frames(_ count: Int) -> [CGRect] {
			(0..<count).compactMap { list.layoutAttributesForItem(at: IndexPath(item: 0, section: $0))?.frame }
		}

		model.relatedVideos = []
		let early = apply()
		#expect(early.rows.last == .tags && list.numberOfSections == early.rows.count)
		let before = frames(early.rows.count)
		let cells = early.rows.indices.compactMap { list.cellForItem(at: IndexPath(item: 0, section: $0)) }
		try #require(before.count == early.rows.count && cells.count == early.rows.count)

		model.relatedVideos = related
		let late = apply()
		#expect(late.rows == early.rows + [.related])
		#expect(list.numberOfSections == late.rows.count + 1)
		#expect(list.numberOfItems(inSection: late.rows.count) == 1)
		#expect(frames(early.rows.count) == before)
		for (index, cell) in cells.enumerated() {
			#expect(list.cellForItem(at: IndexPath(item: 0, section: index)) === cell)
		}
		list.setNeedsLayout()
		list.layoutIfNeeded()
		#expect(frames(early.rows.count) == before)

		let extra = VideoCard(aid: 56, bvid: "BV3test", title: "Another", pic: "", cover43: nil,
							  duration: 30, dimension: nil, owner: info.owner, stat: info.stat)
		model.relatedVideos = related + [extra]
		let more = apply()
		#expect(list.numberOfSections == more.rows.count + 1)
		#expect(list.numberOfItems(inSection: more.rows.count) == 2)
		#expect(frames(early.rows.count) == before)

		model.relatedVideos = []
		let gone = apply()
		#expect(list.numberOfSections == gone.rows.count && gone.rows == early.rows)
		#expect(frames(early.rows.count) == before)
	}

	@Test func rowArrivingAboveScrolledViewportKeepsVisibleContentInPlace() throws {
		let model = try fixture()
		let info = try #require(model.videoInfo)
		let host = try hosted(height: 320)
		defer { host.page.tearDown(); host.window.isHidden = true }
		let list = host.list
		func apply(_ chapters: [VideoChapter]) -> State {
			let state = State(info: info, model: model, chapters: chapters, summaryCount: nil, followPending: false, pickedCid: nil)
			host.page.update(state: state, toast: nil, accent: .systemPink, animated: false) { _ in }
			host.page.view.layoutIfNeeded()
			list.layoutIfNeeded()
			return state
		}
		func top(_ row: State.Row, in state: State) throws -> CGFloat {
			let section = try #require(state.rows.firstIndex(of: row))
			let frame = try #require(list.layoutAttributesForItem(at: IndexPath(item: 0, section: section))?.frame)
			return frame.minY - list.contentOffset.y
		}

		let early = apply([])
		#expect(!early.rows.contains(.chapters))
		let parts = try #require(early.rows.firstIndex(of: .parts))
		let frame = try #require(list.layoutAttributesForItem(at: IndexPath(item: 0, section: parts))?.frame)
		let offset = frame.minY - list.adjustedContentInset.top + 4
		try #require(offset > 0 && offset <= list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height)
		list.contentOffset.y = offset
		list.layoutIfNeeded()
		let before = try top(.parts, in: early)

		let late = apply(chapters)
		#expect(late.rows.firstIndex(of: .chapters) == parts)
		#expect(list.numberOfSections == late.rows.count + 1)
		let moved = try top(.parts, in: late)
		#expect(abs(moved - before) < 1)
		list.setNeedsLayout()
		list.layoutIfNeeded()
		let settled = try top(.parts, in: late)
		#expect(abs(settled - before) < 1)

		let removed = apply([])
		#expect(list.numberOfSections == removed.rows.count + 1)
		let restored = try top(.parts, in: removed)
		#expect(abs(restored - before) < 1)
	}

	private func descendants(_ view: UIView) -> [UIView] {
		view.subviews.flatMap { [$0] + descendants($0) }
	}
}
