import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
struct BatchEpisodeDownloadTests {
	@Test func downloadSheetAttachesToEdgeInCompactHeight() throws {
		let session = BatchDownloadSession()
		defer { session.tearDown() }
		let navigation = session.navigation
		#expect(navigation.viewControllers.first === session.page)
		let sheet = try #require(navigation.sheetPresentationController)
		#expect(sheet.prefersEdgeAttachedInCompactHeight)
	}

	private let options = [
		DownloadQualityOption(code: 80, label: "1080P", estimatedBytes: 12345678),
		DownloadQualityOption(code: 64, label: "720P", estimatedBytes: nil)
	]
	private let items = [
		BatchDownloadEpisodeItem(
			aid: 1, bvid: "BV1", cid: 11, indexLabel: "P1", title: "Part", downloadTitle: "Video - P1 Part",
			durationSeconds: 135, coverURL: "cover", ownerName: "UP", ownerMid: 77, ownerAvatarURL: "avatar",
			isBangumi: false, partIndex: 1, partTitle: "Part"
		),
		BatchDownloadEpisodeItem(
			aid: 2, bvid: "ep2", cid: 22, epId: 2, indexLabel: "2", title: "Episode", downloadTitle: "Season - Episode",
			durationSeconds: 0, coverURL: "poster", ownerName: "Season", isBangumi: true, seasonId: 9, seasonTitle: "Season"
		)
	]

	@Test func teardownRejectsLateDownloadSnapshots() async throws {
		let session = BatchDownloadSession()
		let request = BatchDownloadPresentation(title: "Season", items: items, qualities: options)
		func refresh() {
			let snapshot = DownloadFileSnapshot(
				id: items[0].id, folderName: UUID().uuidString, addedAt: .distantPast,
				hasSeparateAudio: false, verifiedByteLength: 10
			)
			session.update(request, inputs: .init(snapshots: [snapshot], active: [],
												  identity: AccountManager.shared.identityRevision),
						   onEnqueued: nil, onCancel: { Issue.record("Unexpected dismissal") })
		}
		refresh()
		let pending = try #require(session.page.validation)
		session.tearDown()
		refresh()
		await pending.value
		#expect(pending.isCancelled)
		#expect(session.page.validation == nil)
	}

	@Test func staleSessionRejectsSubmissionOnce() throws {
		let session = BatchDownloadSession()
		defer { session.tearDown() }
		var closed = 0
		let request = BatchDownloadPresentation(title: "Season", items: [items[1]], qualities: options,
												initialSelectedID: items[1].id)
		session.update(request, inputs: .init(snapshots: [], active: [],
											   identity: AccountManager.shared.identityRevision),
					   isCurrent: { false }, onEnqueued: { _ in Issue.record("Stale submission") },
					   onCancel: { closed += 1 })
		let confirm = try #require(find(UIButton.self, in: session.page.view, id: "batchDownload.confirm"))
		confirm.sendActions(for: .primaryActionTriggered)
		confirm.sendActions(for: .primaryActionTriggered)
		#expect(session.finished)
		#expect(closed == 1)
	}

	@Test func cachedRequiresCurrentVerifiedSnapshotAndTakesPriorityOverProgress() async throws {
		let id = items[0].id
		let snapshot = DownloadFileSnapshot(
			id: id, folderName: UUID().uuidString, addedAt: .distantPast, hasSeparateAudio: true, verifiedByteLength: 10
		)
		let replacement = DownloadFileSnapshot(
			id: id, folderName: snapshot.folderName, addedAt: .distantPast, hasSeparateAudio: true, verifiedByteLength: 20
		)
		let valid = try await DownloadFileSnapshot.validSnapshots(in: [snapshot])
		#expect(valid.isEmpty)
		let missing = BatchDownloadSelectionState.liveStatuses(snapshots: [snapshot], validDownloads: valid, active: [])
		#expect(BatchDownloadSelectionState(items: items, statuses: missing).status(for: id) == .uncached)
		let active: [(String, Double?)] = [(id, 0.6), (items[1].id, nil), (items[1].id, 0.3)]
		let cached = BatchDownloadSelectionState.liveStatuses(snapshots: [snapshot], validDownloads: [snapshot], active: active)
		#expect(cached[id] == .cached)
		#expect(cached[items[1].id] == .downloading(fraction: nil))
		let changed = BatchDownloadSelectionState.liveStatuses(snapshots: [replacement], validDownloads: [snapshot], active: active)
		#expect(changed[id] == .downloading(fraction: 0.6))
	}

	private final class BatchWindowHost: UIViewController {
		var onFirstAppearance: (() -> Void)?

		override func viewDidAppear(_ animated: Bool) {
			super.viewDidAppear(animated)
			onFirstAppearance?()
			onFirstAppearance = nil
		}
	}

	@Test func nativeControlsReconcileLockedRowsAndDoNotReselectOnRefresh() async throws {
		let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
		let scene = try #require(scenes.first { $0.activationState == .foregroundActive }
			?? scenes.first { $0.activationState == .foregroundInactive })
		let window = UIWindow(windowScene: scene)
		let host = BatchWindowHost()
		window.rootViewController = host
		let page = BatchEpisodeDownloadController()
		host.addChild(page)
		page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
		host.view.addSubview(page.view)
		page.didMove(toParent: host)
		defer {
			page.tearDown()
			window.isHidden = true
			page.willMove(toParent: nil)
			page.view.removeFromSuperview()
			page.removeFromParent()
			window.rootViewController = nil
		}
		// Layout alone doesn't finish the root controller's appearance transition.
		await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
			host.onFirstAppearance = { continuation.resume() }
			window.isHidden = false
		}
		func render(_ statuses: [String: BatchDownloadItemStatus]) {
			page.update(
				title: "Video", items: items, qualities: options, initialSelectedID: items[0].id, statuses: statuses,
				onConfirm: { _, _ in Issue.record("No selectable items") }, onCancel: {}
			)
		}
		let table = try #require(find(UITableView.self, in: page.view))
		try #require(table.window === window && !window.isHidden)
		render([:])
		window.layoutIfNeeded()
		try #require(!table.bounds.isEmpty)
		let first = IndexPath(row: 0, section: 0)
		#expect(table.cellForRow(at: first)?.accessibilityTraits.contains(.selected) == true)
		let all = try #require(find(UIButton.self, in: page.view, id: "batchDownload.selectAllUncached"))
		let none = try #require(find(UIButton.self, in: page.view, id: "batchDownload.deselectAll"))
		let confirm = try #require(find(UIButton.self, in: page.view, id: "batchDownload.confirm"))
		#expect(confirm.isEnabled && none.isEnabled && all.isEnabled)
		let second = IndexPath(row: 1, section: 0)
		UIView.performWithoutAnimation {
			all.sendActions(for: .primaryActionTriggered)
			#expect(!all.isEnabled)
			#expect(table.cellForRow(at: second)?.accessibilityTraits.contains(.selected) == true)
			#expect(confirm.configuration?.title == String(format: String(localized: "Cache Selected (%lld)"), 2))
			render([items[0].id: .cached, items[1].id: .downloading(fraction: nil)])
			window.layoutIfNeeded()
			#expect(table.cellForRow(at: first)?.accessibilityTraits.contains(.notEnabled) == true)
			for row in items.indices {
				let path = IndexPath(row: row, section: 0)
				#expect(page.tableView(table, willSelectRowAt: path) == nil)
				page.tableView(table, didSelectRowAt: path)
			}
			#expect(!confirm.isEnabled && !none.isEnabled && !all.isEnabled)
			confirm.sendActions(for: .primaryActionTriggered)
			render([:])
			#expect(!confirm.isEnabled && !none.isEnabled && all.isEnabled)
			#expect(table.cellForRow(at: first)?.accessibilityTraits.contains(.selected) == false)
			#expect(table.cellForRow(at: second)?.accessibilityTraits.contains(.notEnabled) == false)
			page.tableView(table, didSelectRowAt: second)
			#expect(confirm.isEnabled && none.isEnabled)
			#expect(table.cellForRow(at: second)?.accessibilityTraits.contains(.selected) == true)
			none.sendActions(for: .primaryActionTriggered)
			window.layoutIfNeeded()
			#expect(!confirm.isEnabled && !none.isEnabled)
			#expect(table.cellForRow(at: second)?.accessibilityTraits.contains(.selected) == false)
		}
	}

	@Test func menuChoiceAndOrderedMetadataSurviveUpdatesAndSubmitOnce() throws {
		let page = BatchEpisodeDownloadController()
		defer { page.tearDown() }
		page.update(
			title: "Video", items: items, qualities: options, initialSelectedID: nil, statuses: [:],
			onConfirm: { _, _ in Issue.record("Stale callback") }, onCancel: {}
		)
		let menu = try #require(page.navigationItem.rightBarButtonItem?.customView as? UIButton)
		#expect(menu.accessibilityIdentifier == "batchDownload.qualityMenu")
		let actions = try #require(menu.menu?.children as? [UIAction])
		#expect(actions.map(\.title) == options.map(\.label))
		let choice = try #require(actions.first { $0.state == .off })
		let option = try #require(options.first { $0.label == choice.title })
		menu.sendAction(choice)
		#expect(menu.configuration?.title == option.label)
		let all = try #require(find(UIButton.self, in: page.view, id: "batchDownload.selectAllUncached"))
		all.sendActions(for: .primaryActionTriggered)
		var submissions: [[BatchDownloadEpisodeItem]] = []
		var qualities: [Int] = []
		page.update(
			title: "Video", items: items, qualities: options, initialSelectedID: nil, statuses: [:],
			onConfirm: { submissions.append($0); qualities.append($1) }, onCancel: { Issue.record("Unexpected cancel") }
		)
		let confirm = try #require(find(UIButton.self, in: page.view, id: "batchDownload.confirm"))
		confirm.sendActions(for: .primaryActionTriggered)
		confirm.sendActions(for: .primaryActionTriggered)
		#expect(submissions == [items])
		#expect(qualities == [option.code])
	}

	@Test func staleQualityMenuAndDismantledPageCannotAffectNewActions() throws {
		let page = BatchEpisodeDownloadController()
		func render(_ options: [DownloadQualityOption]) {
			page.update(
				title: "Video", items: items, qualities: options, initialSelectedID: items[0].id, statuses: [:],
				onConfirm: { _, _ in Issue.record("Dismantled page submitted") },
				onCancel: { Issue.record("Dismantled page cancelled") }
			)
		}
		render(options)
		let menu = try #require(page.navigationItem.rightBarButtonItem?.customView as? UIButton)
		let actions = try #require(menu.menu?.children as? [UIAction])
		let staleChoice = try #require(actions.first { $0.state == .off })
		let selected = try #require(menu.configuration?.title)
		render(Array(options.reversed()))
		menu.sendAction(staleChoice)
		#expect(menu.configuration?.title == selected)
		let cancel = try #require(page.navigationItem.leftBarButtonItem?.primaryAction)
		let confirm = try #require(find(UIButton.self, in: page.view, id: "batchDownload.confirm"))
		page.tearDown()
		render(options)
		#expect(!confirm.isEnabled)
		confirm.sendActions(for: .primaryActionTriggered)
		UIButton().sendAction(cancel)
	}

	@Test func verificationBlocksSubmissionAndSupersededResultsCannotUnlockActiveRows() async throws {
		let page = BatchEpisodeDownloadController()
		defer { page.tearDown() }
		let id = items[0].id
		let snapshot = DownloadFileSnapshot(
			id: id, folderName: UUID().uuidString, addedAt: .distantPast, hasSeparateAudio: false, verifiedByteLength: 10
		)
		func render(_ snapshots: [DownloadFileSnapshot], active: [(String, Double?)]) {
			page.update(
				title: "Video", items: items, qualities: options, initialSelectedID: id,
				snapshots: snapshots, active: active, identityRevision: AccountManager.shared.identityRevision,
				onConfirm: { _, _ in Issue.record("Cannot submit during validation") }, onCancel: {}
			)
		}
		render([snapshot], active: [])
		let superseded = try #require(page.validation)
		let confirm = try #require(find(UIButton.self, in: page.view, id: "batchDownload.confirm"))
		#expect(!confirm.isEnabled)
		confirm.sendActions(for: .primaryActionTriggered)
		render([], active: [(id, 0.1)])
		await superseded.value
		#expect(superseded.isCancelled)
		let table = try #require(find(UITableView.self, in: page.view))
		#expect(page.tableView(table, willSelectRowAt: .init(row: 0, section: 0)) == nil)
		#expect(!confirm.isEnabled)
		render([], active: [])
		#expect(!confirm.isEnabled)
		page.tableView(table, didSelectRowAt: .init(row: 0, section: 0))
		#expect(confirm.isEnabled)
	}

	@Test func emptyPageHasFallbackMenuAndCancelOnly() throws {
		let page = BatchEpisodeDownloadController()
		var cancellations = 0
		page.update(
			title: "Empty", items: [], qualities: [], initialSelectedID: nil, statuses: [:],
			onConfirm: { _, _ in Issue.record("Empty batch") }, onCancel: { cancellations += 1 }
		)
		let menu = try #require(page.navigationItem.rightBarButtonItem?.customView as? UIButton)
		#expect(menu.menu?.children.map(\.title) == BatchDownloadSelectionState.fallbackQualities().map(\.label))
		let table = try #require(find(UITableView.self, in: page.view))
		#expect(table.backgroundView is UIContentUnavailableView)
		#expect(find(UIButton.self, in: page.view, id: "batchDownload.confirm")?.isEnabled == false)
		let cancel = try #require(page.navigationItem.leftBarButtonItem?.primaryAction)
		UIButton().sendAction(cancel)
		#expect(cancellations == 1)
	}

	@Test func reusedEpisodeRowResetsProgressDurationAndTraits() {
		let cell = BatchEpisodeCell(style: .default, reuseIdentifier: nil)
		let hiddenFractions: [Double?] = [nil, .nan, .infinity, -1, 0]
		for fraction in hiddenFractions {
			cell.configure(item: items[0], status: .downloading(fraction: fraction), selected: false)
			#expect(cell.accessibilityValue == String(localized: "Downloading"))
		}
		cell.configure(item: items[0], status: .downloading(fraction: 1.2), selected: false)
		#expect(cell.accessibilityValue?.hasSuffix("100%") == true)
		#expect(cell.accessibilityLabel?.contains(FormatUtils.duration(135)) == true)
		cell.configure(item: items[0], status: .cached, selected: false)
		#expect(cell.accessibilityValue == String(localized: "Cached"))
		#expect(cell.accessibilityTraits.contains(.notEnabled))
		cell.configure(item: items[1], status: .uncached, selected: true)
		#expect((cell.accessibilityValue ?? "").isEmpty)
		#expect(cell.accessibilityLabel == "2, Episode")
		#expect(cell.accessibilityTraits.contains(.selected))
		#expect(!cell.accessibilityTraits.contains(.notEnabled))
		#expect(find(UIActivityIndicatorView.self, in: cell)?.isAnimating == false)
	}

	@Test func singleQualityShowsOptionalSizeAndLeavesDismissalToCaller() throws {
		let page = DownloadQualityController(style: .insetGrouped)
		var selected: [Int] = []
		var cancellations = 0
		page.update(qualities: options, onSelect: { selected.append($0) }, onCancel: { cancellations += 1 })
		page.loadViewIfNeeded()
		#expect(page.tableView.backgroundColor == UINavigationController.readingSheetGroupedBackgroundColor)
		for row in options.indices {
			let path = IndexPath(row: row, section: 0)
			let cell = page.tableView(page.tableView, cellForRowAt: path)
			let content = try #require(cell.contentConfiguration as? UIListContentConfiguration)
			#expect(content.text == options[row].label)
			#expect(content.secondaryText == options[row].estimatedBytes.map { DownloadStoragePolicy.byteLabel($0) })
		}
		page.tableView(page.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
		#expect(selected == [64])
		#expect(cancellations == 0)
		let cancel = try #require(page.navigationItem.leftBarButtonItem?.primaryAction)
		UIButton().sendAction(cancel)
		#expect(cancellations == 1)
		#expect(selected == [64])
	}

	private func find<T: UIView>(_ type: T.Type, in view: UIView, id: String? = nil) -> T? {
		if let match = view as? T, id == nil || match.accessibilityIdentifier == id { return match }
		for child in view.subviews {
			if let match = find(type, in: child, id: id) { return match }
		}
		return nil
	}
}
