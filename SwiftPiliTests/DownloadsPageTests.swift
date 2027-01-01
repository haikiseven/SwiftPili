import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Downloads page UIKit")
struct DownloadsPageTests {
	@Test func nativePauseOrderSkipsPausedTasks() {
		let tasks = [
			task(.downloadingAudio, id: "running"),
			task(.paused, id: "paused"),
			task(.queued, id: "queued")
		]
		#expect(DownloadsPageModel.pauseOrder(tasks) == ["queued", "running"])
	}

	@Test func nativeSearchAndExpansionLifecycle() {
		let page = DownloadsPageController()
		var updates = 0
		page.bindSelection(ids: ["a"]) { _ in updates += 1 }
		page.select(.begin)
		page.select(.toggle("a"))
		page.updateExpansion(.uploader("42"))
		page.updateExpansion(.series("42"))
		let search = page.toolbar.onSearch
		search?("  title ")
		search?("  title ")
		#expect(updates == 6)
		#expect(page.search == "  title ")
		#expect(page.query == "title")
		page.bindSelection(ids: ["a"]) { _ in updates += 1 }
		page.updateExpansion(.series("42"), collapse: true)
		page.updateExpansion(.series("42"), collapse: true)
		#expect(page.expandedSeriesIDs.isEmpty)
		#expect(page.expandedUploaderIDs == ["42"])
		#expect(page.selection?.orderedIDs == ["a"])
		#expect(updates == 8)
		page.tearDown()
		search?("ignored")
		page.updateExpansion(.uploader("42"))
		#expect(page.query == "title")
		#expect(page.expandedUploaderIDs == ["42"])
		#expect(updates == 8)
	}

	@Test func nativeBatchSelectionLifecycle() {
		let page = DownloadsPageController()
		var updates = 0
		page.bindSelection(ids: ["a", "b", "c"]) { _ in updates += 1 }
		page.select(.begin)
		page.select(.toggle("b"))
		page.select(.group(["a", "b"]))
		page.select(.all(["c"]))
		#expect(page.selection?.orderedIDs == ["b", "a", "c"])
		#expect(updates == 5)
		page.bindSelection(ids: ["c", "b"]) { _ in updates += 1 }
		#expect(page.selection?.orderedIDs == ["b", "c"])
		page.select(.all(["c"]))
		#expect(page.selection?.isEmpty == true)
		page.bindSelection(ids: []) { _ in updates += 1 }
		#expect(page.selection == nil)
		page.tearDown()
		page.select(.begin)
		#expect(page.selection == nil)
		#expect(updates == 8)
	}

	@Test func nativeMaintenanceRejectsStaleScanAndSkipsUnchangedResults() async throws {
		let page = DownloadsPageController()
		defer { page.tearDown() }
		page.loadViewIfNeeded()
		var updates = 0
		page.bindSelection(ids: ["a"]) { _ in updates += 1 }
		page.updateMaintenance(.init(
			files: [], storageKey: 0, metadataKey: "",
			checkFiles: { [weak page] _ in
				page?.onMissing?("a")
				return []
			},
			checkCapacity: { 1024 }, backfill: { _ in }
		))
		let table = try #require(page.view.subviews.compactMap { $0 as? UITableView }.first)
		let refresh = try #require(table.refreshControl)
		for _ in 0..<2 {
			refresh.sendActions(for: .valueChanged)
			let task = try #require(page.refreshTask)
			await task.value
			#expect(page.brokenIDs == ["a"])
			#expect(page.availableCapacityBytes == 1024)
			#expect(updates == 3)
		}
	}

	@Test func pullToRefreshRunsLocalMaintenanceOnceWithInjectedRefresh() async throws {
		let page = DownloadsPageController()
		defer { page.tearDown() }
		page.loadViewIfNeeded()
		var calls: [String] = []
		page.applyHostEnvironment(.init(onRefresh: {
			calls.append("host")
			return true
		}))
		page.updateMaintenance(.init(
			files: [], storageKey: 0, metadataKey: "",
			checkFiles: { _ in calls.append("files"); return [] },
			checkCapacity: { calls.append("capacity"); return nil },
			backfill: { calls.append($0 ? "forced" : "automatic") }
		))
		let table = try #require(page.view.subviews.compactMap { $0 as? UITableView }.first)
		let refresh = try #require(table.refreshControl)
		refresh.sendActions(for: .valueChanged)
		refresh.sendActions(for: .valueChanged)
		let task = try #require(page.refreshTask)
		await task.value
		#expect(calls == ["files", "capacity", "forced"])
		#expect(page.refreshTask == nil)
	}

	@Test func maintenanceFollowsVisibilityAndInputKeys() async {
		let page = DownloadsPageController()
		var checks = 0
		var capacities = 0
		var backfills = 0
		func inputs(_ key: Int64) -> DownloadsPageController.Maintenance {
			.init(files: [], storageKey: key, metadataKey: "",
				  checkFiles: { _ in checks += 1; return [] }, checkCapacity: { capacities += 1; return nil },
				  backfill: { _ in backfills += 1 })
		}
		page.updateMaintenance(inputs(1))
		page.beginAppearanceTransition(true, animated: false)
		page.endAppearanceTransition()
		page.updateMaintenance(inputs(1))
		for _ in 0..<100 where checks == 0 || capacities == 0 || backfills == 0 { await Task.yield() }
		page.updateMaintenance(inputs(2))
		for _ in 0..<100 where capacities < 2 { await Task.yield() }
		#expect(checks == 1 && capacities == 2 && backfills == 1)
		page.beginAppearanceTransition(false, animated: false)
		page.endAppearanceTransition()
		page.updateMaintenance(inputs(3))
		await Task.yield()
		#expect(capacities == 2)
		page.tearDown()
	}

	@Test func retiredPageRejectsUploaderNavigation() {
		let coordinator = AppCoordinator()
		let page = DownloadsPageController()
		page.loadViewIfNeeded()
		page.openUploader(42, coordinator: coordinator)
		let stack = coordinator.stack(for: coordinator.selectedTab)
		#expect(stack.last == .userSpace(42))
		page.tearDown()
		page.openUploader(43, coordinator: coordinator)
		#expect(coordinator.stack(for: coordinator.selectedTab) == stack)
	}

	private let presentation = CoverPresentation(aspect: .sixteenByNine, display: .fill)

	private func task(_ phase: DownloadManager.ActiveDownload.Phase, id: String = "sample") -> DownloadManager.ActiveDownload {
		.init(
			id: id, aid: 1, bvid: "BV1", cid: 2, title: "Sample Video", coverURL: "",
			ownerName: "Uploader", durationSeconds: 65, qualityCode: 80, qualityLabel: "1080P",
			bytesTransferred: 256, expectedBytes: 1024, fraction: 0.25, speedBytesPerSecond: nil,
			fractionIsEstimated: false, phase: phase
		)
	}

	@Test func activeSearchAndActions() {
		let failed = task(.failed("Network error"))
		#expect(failed.matchesDownloadsQuery(""))
		#expect(failed.matchesDownloadsQuery("VIDEO"))
		#expect(failed.matchesDownloadsQuery("upload"))
		#expect(!failed.matchesDownloadsQuery("Network"))
		#expect(failed.downloadsActions == [.retry, .details("Network error"), .cancel])
		#expect(task(.paused).downloadsActions == [.resume, .cancel])
		#expect(task(.queued).downloadsActions == [.pause, .cancel])
	}

	@Test func runningPhasesAndIndeterminateProgress() {
		let running: [DownloadManager.ActiveDownload.Phase] = [
			.preparing, .downloadingVideo, .downloadingAudio, .retryingVideo,
			.retryingAudio, .validating, .committing,
		]
		for phase in running {
			var item = task(phase)
			let known = DownloadsTaskProgress(item)
			#expect(known.left == downloadPercentText(0.25))
			#expect(known.right == downloadPhaseWord(phase))
			#expect(!known.showsSpinner)
			#expect(item.downloadsActions == [.pause, .cancel])
			item.fraction = nil
			item.expectedBytes = nil
			let unknown = DownloadsTaskProgress(item)
			#expect(unknown.showsSpinner)
			#expect(unknown.left == downloadPhaseWord(phase))
			#expect(unknown.right.isEmpty)
			#expect(unknown.bytes == DownloadsView.byteString(256))
		}
	}

	@Test func byteAndSpeedBounds() {
		var item = task(.downloadingAudio)
		item.speedBytesPerSecond = 1023.6
		item.fraction = 1.2
		item.bytesTransferred = 2048
		let expected = DownloadsView.byteString(1024)
		let capped = DownloadsTaskProgress(item)
		#expect(capped.fraction == 1)
		#expect(capped.bytes == "\(expected) / \(expected)")
		#expect(capped.right == "\(expected)/s")
		item.speedBytesPerSecond = .greatestFiniteMagnitude
		#expect(DownloadsTaskProgress(item).right == "\(DownloadsView.byteString(.max))/s")
		item.fraction = .nan
		item.bytesTransferred = -1
		item.expectedBytes = 0
		for speed in [Double.nan, .infinity, -1] {
			item.speedBytesPerSecond = speed
			let state = DownloadsTaskProgress(item)
			#expect(state.fraction == nil)
			#expect(state.showsSpinner)
			#expect(state.bytes == nil)
			#expect(state.right.isEmpty)
		}
		item.phase = .queued
		#expect(DownloadsTaskProgress(item).showsClock)
		#expect(!DownloadsTaskProgress(item).showsSpinner)
		item.phase = .paused
		#expect(!DownloadsTaskProgress(item).showsClock)
		#expect(!DownloadsTaskProgress(item).showsSpinner)
	}

	@Test func taskCardTransitions() throws {
		let card = DownloadsTaskCard()
		var actions: [DownloadsTaskAction] = []
		card.onAction = { id, action in
			#expect(id == "sample")
			actions.append(action)
		}
		var item = task(.downloadingVideo)
		item.fraction = nil
		card.configure(item, presentation: presentation, accent: .systemPink)
		#expect(card.spinner.isAnimating)
		#expect(card.progress.isHidden)
		let runningMenu = try #require(card.more.menu)
		item.speedBytesPerSecond = 128
		item.fraction = 0.5
		card.configure(item, presentation: presentation, accent: .systemPink)
		#expect(!card.spinner.isAnimating)
		#expect(card.progress.progress == 0.5)
		#expect(card.more.menu === runningMenu)
		card.primary.sendActions(for: .touchUpInside)
		card.configure(task(.paused), presentation: presentation, accent: .systemPink)
		#expect(!card.spinner.isAnimating)
		#expect(!card.progress.isHidden)
		#expect(card.progress.progress == 0.25)
		#expect(card.more.menu?.children.count == 2)
		card.primary.sendActions(for: .touchUpInside)
		card.configure(task(.failed("offline")), presentation: presentation, accent: .systemPink)
		#expect(!card.failure.isHidden)
		#expect(card.progress.isHidden)
		let menu = try #require(card.more.menu)
		#expect(menu.children.map(\.title) == task(.failed("offline")).downloadsActions.map(\.title))
		let cancel = try #require(menu.children.last as? UIAction)
		#expect(cancel.attributes.contains(.destructive))
		card.failure.sendActions(for: .touchUpInside)
		card.primary.sendActions(for: .touchUpInside)
		card.configure(task(.queued), presentation: presentation, accent: .systemPink)
		#expect(card.failure.isHidden)
		#expect(card.more.menu?.children.count == 2)
		card.detach()
		card.primary.sendActions(for: .touchUpInside)
		#expect(actions == [.pause, .resume, .details("offline"), .retry])
	}

	@Test(arguments: [260, 350, 712])
	func renderTransferStates(width: Int) throws {
		let section = DownloadsActiveSection()
		defer { section.detach() }
		section.backgroundColor = .systemBackground
		section.traitOverrides.preferredContentSizeCategory = width == 260 ? .accessibilityLarge : .large
		section.updateTraitsIfNeeded()
		var running = task(.downloadingVideo)
		running.fractionIsEstimated = true
		running.bytesTransferred = 128_000_000
		running.expectedBytes = 512_000_000
		running.speedBytesPerSecond = 8_400_000
		let error = "The network connection was lost. Check your connection and try again."
		section.configure([running, task(.failed(error), id: "failed"), task(.paused, id: "paused"),
						   task(.queued, id: "queued")], presentation: presentation, accent: .systemPink)
		section.subviews.forEach { $0.updateTraitsIfNeeded() }
		let size = section.sizeThatFits(CGSize(width: CGFloat(width), height: .greatestFiniteMagnitude))
		section.frame = CGRect(origin: .zero, size: size)
		section.layoutIfNeeded()
		let cards = section.subviews.compactMap { $0 as? DownloadsTaskCard }
		#expect(cards.count == 4)
		for card in cards {
			card.layoutIfNeeded()
			#expect(card.layer.borderWidth == 0)
			let button = card.primary.convert(card.primary.bounds, to: card)
			#expect(button.height >= 44)
			#expect(card.bounds.insetBy(dx: -1, dy: -1).contains(button))
			let status = card.failure.isHidden ? card.progress as UIView : card.failure
			let rect = status.convert(status.bounds, to: card)
			#expect(rect.height > 0 && rect.width > 0)
			#expect(!rect.intersects(button))
		}
		let failed = try #require(cards.first { !$0.failure.isHidden })
		let reason = failed.failureReason
		#expect(reason.text == error)
		#expect(reason.numberOfLines == 0)
		#expect(reason.bounds.width > 0)
		let requiredHeight = reason.sizeThatFits(CGSize(width: reason.bounds.width, height: .greatestFiniteMagnitude)).height
		#expect(reason.bounds.height + 1 >= requiredHeight)
		#expect(failed.failure.accessibilityLabel?.contains(error) == true)
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		let image = UIGraphicsImageRenderer(size: size, format: format).pngData { section.layer.render(in: $0.cgContext) }
		Attachment.record(image, named: "Downloads-Tasks-\(width).png")
	}

	@Test func gridReusesAndRemovesCardsByID() throws {
		let section = DownloadsActiveSection()
		let first = task(.downloadingVideo)
		let second = task(.queued, id: "second")
		section.configure([first, second], presentation: presentation, accent: .systemBlue)
		let compact = section.sizeThatFits(CGSize(width: 350, height: 0))
		let wide = section.sizeThatFits(CGSize(width: 712, height: 0))
		#expect(compact.height > wide.height)
		let cards = section.subviews.compactMap { $0 as? DownloadsTaskCard }
		let firstCard = try #require(cards.first)
		let secondCard = try #require(cards.last)
		section.configure([task(.paused)], presentation: presentation, accent: .systemBlue)
		#expect(firstCard.superview === section)
		#expect(firstCard.primary.accessibilityLabel == DownloadsTaskAction.resume.accessibilityLabel)
		#expect(secondCard.superview == nil)
		#expect(secondCard.more.menu == nil)
		section.configure([], presentation: presentation, accent: .systemBlue)
		#expect(section.sizeThatFits(compact) == .zero)
	}

	@Test func storageAndBrowseControls() {
		let metrics = OfflineStorageOverviewMetrics(offlineBytes: 1, completedCount: 1, availableBytes: 4096)
		#expect(metrics.storageSubtitle.contains(DownloadsView.byteString(4096)))
		let unknown = OfflineStorageOverviewMetrics(offlineBytes: 1, completedCount: 1, availableBytes: nil)
		#expect(!unknown.storageSubtitle.contains(DownloadsView.byteString(4096)))
		let control = DownloadsModeControl()
		var changes: [DownloadBrowseMode] = []
		control.onChange = { changes.append($0) }
		control.select(.series)
		func buttons(in view: UIView) -> [UIButton] {
			if let button = view as? UIButton { return [button] }
			return view.subviews.flatMap { buttons(in: $0) }
		}
		let tabs = buttons(in: control)
		#expect(tabs.count == 3)
		#expect(tabs.first { $0.accessibilityTraits.contains(.selected) }?.accessibilityLabel == DownloadBrowseMode.series.label)
		#expect(changes.isEmpty)
		tabs.first { $0.accessibilityLabel == DownloadBrowseMode.byUploader.label }?.sendActions(for: .touchUpInside)
		#expect(changes == [.byUploader])
	}

	@Test func batchControlsRespectMissingFilesAndSelection() {
		let bar = DownloadsBatchView()
		var actions: [String] = []
		bar.onPlay = { actions.append("play") }
		bar.onDelete = { actions.append("delete") }
		bar.configure(.init(selectedCount: 1, playableCount: 0, selectedBytes: 512), accent: .systemPink)
		#expect(!bar.play.isEnabled)
		#expect(bar.delete.isEnabled)
		#expect(bar.delete.configuration?.subtitle == DownloadsView.byteString(512))
		bar.delete.sendActions(for: .touchUpInside)
		bar.configure(.init(selectedCount: 2, playableCount: 1, selectedBytes: 1024), accent: .systemPink)
		#expect(bar.play.isEnabled)
		bar.play.sendActions(for: .touchUpInside)
		#expect(actions == ["delete", "play"])
		bar.configure(.init(selectedCount: 0, playableCount: 0, selectedBytes: 0), accent: .systemPink)
		#expect(!bar.play.isEnabled)
		#expect(!bar.delete.isEnabled)
		#expect(bar.delete.configuration?.subtitle == nil)
	}

	@Test func oversizedTransferEstimatesDoNotOverflowTheQueueOrActivity() {
		var first = task(.downloadingVideo, id: "first")
		first.expectedBytes = .max
		first.bytesTransferred = Int64.max / 2
		first.fraction = 0.5
		first.speedBytesPerSecond = 0.01
		var second = task(.downloadingVideo, id: "second")
		second.expectedBytes = .max
		second.bytesTransferred = .max
		second.fraction = 1
		let summary = DownloadsActiveSummary([first, second])
		#expect(summary.fraction == 0.75)
		#expect(summary.estimatedRemainingSeconds == nil)
		#expect(!summary.detailText.isEmpty)
		let activity = DownloadActivityState()
		activity.active = [first, second]
		#expect(activity.batchExpectedBytes == nil)
		#expect(activity.batchBytesTransferred == Int64.max)
		#expect(activity.overallProgress == 0.75)

		let manifest = DownloadManifest(contentID: "BV123_1", aid: 1, bvid: "BV123", cid: 1,
										title: "Video", coverURL: "", ownerName: "", durationSeconds: 1,
										requestedQuality: 80, hasSeparateAudio: true,
										expectedBytes: ["video": .max, "audio": 1])
		#expect(manifest.totalExpectedBytes == nil)
		let result = DownloadCompletenessPolicy.verdict(
			stages: [.video, .audio], bytesOnDisk: [.video: .max, .audio: 1], expected: manifest.expectedBytesByStage
		)
		#expect(!result.isVerified)
	}

	@Test func activeSummaryCollapsesMultipleTasksComputesSpeedETAAndTogglesInline() throws {
		var first = task(.downloadingVideo, id: "first")
		first.bytesTransferred = 50_000_000
		first.expectedBytes = 100_000_000
		first.fraction = 0.5
		first.speedBytesPerSecond = 5_000_000
		let failed = task(.failed("Timeout"), id: "failed")

		let summary = DownloadsActiveSummary([first, failed])
		#expect(summary.totalCount == 2)
		#expect(summary.runningCount == 1)
		#expect(summary.failedCount == 1)
		#expect(summary.canPause && summary.canResume)
		#expect(summary.failureBadgeText != nil)
		#expect(summary.estimatedRemainingSeconds == 10)

		let section = DownloadsActiveSection()
		section.collapsesMultipleTasks = true
		var batchActions: [DownloadsActiveBatchAction] = []
		var toggleCount = 0
		section.onBatchAction = { batchActions.append($0) }
		section.onToggleExpanded = { toggleCount += 1 }

		section.configure([first], presentation: presentation, accent: .systemPink)
		#expect(section.summaryCard.isHidden)

		section.configure([first, failed], presentation: presentation, accent: .systemPink)
		#expect(!section.summaryCard.isHidden)
		#expect(!section.isExpanded)
		let collapsedHeight = section.sizeThatFits(CGSize(width: 360, height: CGFloat.greatestFiniteMagnitude)).height

		section.summaryCard.actionButton.sendActions(for: .touchUpInside)
		section.summaryCard.toggleButton.sendActions(for: .touchUpInside)
		#expect(section.isExpanded)
		#expect(toggleCount == 1)
		let expandedHeight = section.sizeThatFits(CGSize(width: 360, height: CGFloat.greatestFiniteMagnitude)).height
		#expect(expandedHeight > collapsedHeight)
		#expect(batchActions == [.pauseAll])
		section.detach()
	}

	@Test func storageCleanupPlanAndLibraryHeaderBar() throws {
		let watched = DownloadedVideo(
			aid: 1, bvid: "BV1", cid: 1, title: "Finished", coverURL: "", ownerName: "UP",
			durationSeconds: 100, qualityCode: 80, qualityLabel: "1080P", codecs: "",
			folderName: "f1", hasSeparateAudio: false, fileSizeBytes: 500_000_000
		)
		watched.resumePositionSeconds = 95
		let huge = DownloadedVideo(
			aid: 2, bvid: "BV2", cid: 2, title: "Huge 4K", coverURL: "", ownerName: "UP",
			durationSeconds: 600, qualityCode: 120, qualityLabel: "4K", codecs: "",
			folderName: "f2", hasSeparateAudio: false, fileSizeBytes: 2_000_000_000
		)
		let missing = DownloadedVideo(
			aid: 3, bvid: "BV3", cid: 3, title: "Broken", coverURL: "", ownerName: "UP",
			durationSeconds: 100, qualityCode: 80, qualityLabel: "1080P", codecs: "",
			folderName: "f3", hasSeparateAudio: false, fileSizeBytes: 100_000_000
		)
		missing.resumePositionSeconds = 99

		let plan = DownloadsStorageCleanupPlan(
			library: [watched, huge, missing],
			brokenIDs: [missing.id],
			availableBytes: 10_000_000_000
		)
		#expect(plan.watchedFiles == [watched.fileSnapshot])
		#expect(plan.watchedBytes == 500_000_000)
		#expect(plan.missingFiles == [missing.fileSnapshot])
		#expect(plan.largestItems.map(\.title) == ["Huge 4K", "Finished", "Broken"])


		let headerBar = DownloadsLibraryHeaderBar()
		var played = 0
		headerBar.onPlayAll = { played += 1 }
		headerBar.configure(count: 3, canPlayAll: true, sort: .largestSize, accent: .systemPink)
		headerBar.playAllButton.sendActions(for: .touchUpInside)
		#expect(played == 1)
		let sortActions = try #require(headerBar.sortButton.menu?.children as? [UIAction])
		#expect(sortActions.filter { $0.state == .on }.map(\.title) == [DownloadSortOption.largestSize.label])
	}

	@Test func progressTicksKeepTaskStructure() {
		let rendered = [task(.downloadingVideo), task(.queued, id: "queued")]
		let structure = rendered.map(\.downloadsStructure)
		var tick = rendered
		tick[0].bytesTransferred = 512
		tick[0].expectedBytes = 2048
		tick[0].fraction = 0.5
		tick[0].speedBytesPerSecond = 4096
		tick[0].fractionIsEstimated = true
		#expect(tick != rendered)
		#expect(DownloadsPageController.isProgressOnly(tick, since: structure))
		#expect(DownloadsPageController.isProgressOnly([], since: []))

		var paused = tick
		paused[0].phase = .paused
		#expect(!DownloadsPageController.isProgressOnly(paused, since: structure))
		var failed = tick
		failed[0].phase = .failed("offline")
		#expect(!DownloadsPageController.isProgressOnly(failed, since: structure))
		var started = tick
		started[1].phase = .preparing
		#expect(!DownloadsPageController.isProgressOnly(started, since: structure))
		var quality = tick
		quality[0].qualityLabel = "720P"
		#expect(!DownloadsPageController.isProgressOnly(quality, since: structure))
		#expect(!DownloadsPageController.isProgressOnly(Array(tick.dropLast()), since: structure))
		#expect(!DownloadsPageController.isProgressOnly(tick + [task(.queued, id: "added")], since: structure))
		#expect(!DownloadsPageController.isProgressOnly(Array(tick.reversed()), since: structure))
	}

	@Test func progressUpdateReusesCardsInPlace() throws {
		let section = DownloadsActiveSection()
		defer { section.detach() }
		var running = task(.downloadingVideo)
		#expect(!section.updateProgress([running]))
		section.configure([running], presentation: presentation, accent: .systemBlue)
		let size = section.sizeThatFits(CGSize(width: 350, height: CGFloat.greatestFiniteMagnitude))
		section.frame = CGRect(origin: .zero, size: size)
		section.layoutIfNeeded()
		let card = try #require(section.subviews.compactMap { $0 as? DownloadsTaskCard }.first)
		#expect(card.progress.progress == 0.25)
		running.fraction = 0.5
		running.bytesTransferred = 512
		#expect(!section.updateProgress([running]))
		#expect(card.superview === section)
		#expect(card.progress.progress == 0.5)
		#expect(section.sizeThatFits(CGSize(width: 350, height: CGFloat.greatestFiniteMagnitude)) == size)
		// A mismatched task list falls back to the full configuration.
		#expect(section.updateProgress([]))
		#expect(card.superview == nil)
	}

	@Test func collapsedCardsCatchUpOnExpand() throws {
		let section = DownloadsActiveSection()
		defer { section.detach() }
		section.collapsesMultipleTasks = true
		var running = task(.downloadingVideo)
		let queued = task(.queued, id: "queued")
		section.configure([running, queued], presentation: presentation, accent: .systemBlue)
		#expect(!section.subviews.contains { $0 is DownloadsTaskCard })
		running.fraction = 0.5
		_ = section.updateProgress([running, queued])
		#expect(!section.subviews.contains { $0 is DownloadsTaskCard })
		section.setExpanded(true)
		let card = try #require(section.subviews.compactMap { $0 as? DownloadsTaskCard }.first)
		#expect(!card.isHidden)
		#expect(card.progress.progress == 0.5)
		section.setExpanded(false)
		running.fraction = 0.75
		_ = section.updateProgress([running, queued])
		#expect(card.isHidden && card.progress.progress == 0.5)
		section.configure([running], presentation: presentation, accent: .systemBlue)
		#expect(!card.isHidden && card.progress.progress == 0.75)
		#expect(section.summaryCard.isHidden)
	}
}
