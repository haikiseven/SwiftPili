import Foundation
import Testing
import UIKit
@testable import SwiftPili

@Suite("Favorite Smart Batch Organizer")
struct FavoriteBatchOrganizerTests {

	private actor Recorder {
		var fastIDCalls = 0
		var deepPages: [(page: Int, order: String, tid: Int, keyword: String?)] = []
		var createdFolders: [(title: String, intro: String, isPrivate: Bool)] = []
		var transferredChunks: [(aids: [Int], targetID: Int, operation: UserAPI.FavoriteTransfer)] = []
		var removedChunks: [[Int]] = []
		var watchLaterAIDs: [Int] = []
		var mutationOutcomes: [FavoriteBatchOrganizerViewModel.ExecutionOutcome] = []
		private var nextFolderID = 9000

		func recordFastID() { fastIDCalls += 1 }

		func recordDeepPage(page: Int, order: String, tid: Int, keyword: String?) {
			deepPages.append((page, order, tid, keyword))
		}

		func recordCreateFolder(
			title: String,
			intro: String,
			isPrivate: Bool
		) -> FavoriteFolderResult.FavoriteFolder {
			createdFolders.append((title, intro, isPrivate))
			nextFolderID += 1
			return FavoriteFolderResult.FavoriteFolder(
				id: nextFolderID,
				title: title,
				mediaCount: 0,
				attr: isPrivate ? 23 : 22,
				intro: intro
			)
		}

		func recordTransfer(aids: [Int], targetID: Int, operation: UserAPI.FavoriteTransfer) {
			transferredChunks.append((aids, targetID, operation))
		}

		func recordRemove(aids: [Int]) {
			removedChunks.append(aids)
		}

		func recordWatchLater(aid: Int) {
			watchLaterAIDs.append(aid)
		}

		func recordOutcome(_ outcome: FavoriteBatchOrganizerViewModel.ExecutionOutcome) {
			mutationOutcomes.append(outcome)
		}
	}

	// MARK: - API Models & Helpers

	@Test("FavoriteResourceBrief decodes both bvid and bv_id and defaults missing type to 2")
	func resourceBriefDecoding() throws {
		let json = """
		[
		  { "id": 1001, "type": 2, "bvid": "BV1aa" },
		  { "id": 1002, "type": 2, "bv_id": "BV1bb" },
		  { "id": 1003, "type": 2, "bvid": "", "bv_id": "BV1cc" },
		  { "id": 1004 },
		  { "id": 1005, "type": 12, "bvid": "AU123" }
		]
		"""
		let decoded = try JSONDecoder().decode([FavoriteResourceBrief].self, from: Data(json.utf8))
		#expect(decoded.count == 5)
		#expect(decoded[0] == FavoriteResourceBrief(id: 1001, type: 2, bvid: "BV1aa"))
		#expect(decoded[1] == FavoriteResourceBrief(id: 1002, type: 2, bvid: "BV1bb"))
		#expect(decoded[2] == FavoriteResourceBrief(id: 1003, type: 2, bvid: "BV1cc"))
		#expect(decoded[3] == FavoriteResourceBrief(id: 1004, type: 2, bvid: nil))
		#expect(decoded[3].isVideo == true)
		#expect(decoded[4].isVideo == false)
		#expect(decoded[4].resourceKey == "12:1005")
	}

	@Test("FavoriteFolderCreateResponse resolves complete/partial payloads and rejects invalid IDs")
	func folderCreateResponseResolution() throws {
		let fullJSON = """
		{
		  "id": 777123,
		  "title": "Archive 2026",
		  "media_count": 0,
		  "attr": 23,
		  "mid": 42,
		  "intro": "Old videos"
		}
		"""
		let full = try JSONDecoder().decode(FavoriteFolderCreateResponse.self, from: Data(fullJSON.utf8))
		let resolvedFull = try #require(
			full.resolvedFolder(fallbackTitle: "Fallback", fallbackIntro: "", fallbackIsPrivate: false)
		)
		#expect(resolvedFull.id == 777123)
		#expect(resolvedFull.title == "Archive 2026")
		#expect(resolvedFull.isPrivate == true)
		#expect(resolvedFull.isDefault == false)
		#expect(resolvedFull.intro == "Old videos")

		let partialJSON = """
		{ "id": 888456 }
		"""
		let partial = try JSONDecoder().decode(FavoriteFolderCreateResponse.self, from: Data(partialJSON.utf8))
		let resolvedPartial = try #require(
			partial.resolvedFolder(
				fallbackTitle: "Private Vault",
				fallbackIntro: "Secret",
				fallbackIsPrivate: true
			)
		)
		#expect(resolvedPartial.id == 888456)
		#expect(resolvedPartial.title == "Private Vault")
		#expect(resolvedPartial.isPrivate == true)
		#expect(resolvedPartial.isDefault == false)
		#expect(resolvedPartial.intro == "Secret")

		let invalidJSON = """
		{ "id": 0, "title": "Invalid" }
		"""
		let invalid = try JSONDecoder().decode(FavoriteFolderCreateResponse.self, from: Data(invalidJSON.utf8))
		#expect(invalid.resolvedFolder(fallbackTitle: "Fallback", fallbackIntro: "", fallbackIsPrivate: false) == nil)
	}

	@Test("matchCreatedFavoriteFolder prefers matching title, privacy, and highest folder ID")
	func matchCreatedFavoriteFolderFallback() {
		let folders = [
			FavoriteFolderResult.FavoriteFolder(id: 100, title: "Archive", attr: 22),
			FavoriteFolderResult.FavoriteFolder(id: 200, title: "Archive", attr: 23),
			FavoriteFolderResult.FavoriteFolder(id: 300, title: "Archive", attr: 23),
			FavoriteFolderResult.FavoriteFolder(id: 400, title: "Other", attr: 23),
		]
		let privateMatch = UserAPI.matchCreatedFavoriteFolder(
			in: folders,
			title: " Archive ",
			isPrivate: true
		)
		#expect(privateMatch?.id == 300)

		let publicMatch = UserAPI.matchCreatedFavoriteFolder(
			in: folders,
			title: "Archive",
			isPrivate: false
		)
		#expect(publicMatch?.id == 100)

		#expect(UserAPI.matchCreatedFavoriteFolder(in: folders, title: "Missing", isPrivate: false) == nil)
	}

	@Test("chunkFavoriteAIDs deduplicates, filters invalid IDs, and splits by chunkSize")
	func chunkFavoriteAIDsBehavior() async throws {
		let input = [0, -5, 1, 2, 2, 3, 4, 5, 6, 7]
		let chunks = UserAPI.chunkFavoriteAIDs(input, chunkSize: 3)
		#expect(chunks == [[1, 2, 3], [4, 5, 6], [7]])

		let largeInput = Array(1 ... 65)
		let defaultChunks = UserAPI.chunkFavoriteAIDs(largeInput)
		#expect(defaultChunks.count == 3)
		#expect(defaultChunks[0].count == 30)
		#expect(defaultChunks[1].count == 30)
		#expect(defaultChunks[2].count == 5)

		let recorder = Recorder()
		try await UserAPI.runChunkedFavoriteAIDs(
			Array(1 ... 7),
			chunkSize: 3,
			throttle: .zero
		) { chunk in
			await recorder.recordRemove(aids: chunk)
		}
		let recorded = await recorder.removedChunks
		#expect(recorded == [[1, 2, 3], [4, 5, 6], [7]])
	}

	// MARK: - Pure Rule Engine & Slicing

	@Test("FavoriteBatchSliceRule applies first, last, 1-based closed range, and all")
	func sliceRuleEvaluation() {
		let items = [10, 20, 30, 40, 50]
		#expect(FavoriteBatchSliceRule.first(2).apply(to: items) == [10, 20])
		#expect(FavoriteBatchSliceRule.first(0).apply(to: items) == [])
		#expect(FavoriteBatchSliceRule.last(2).apply(to: items) == [40, 50])
		#expect(FavoriteBatchSliceRule.range(start: 2, end: 4).apply(to: items) == [20, 30, 40])
		#expect(FavoriteBatchSliceRule.range(start: 0, end: 2).apply(to: items) == [10, 20])
		#expect(FavoriteBatchSliceRule.range(start: 4, end: 99).apply(to: items) == [40, 50])
		#expect(FavoriteBatchSliceRule.range(start: 6, end: 10).apply(to: items) == [])
		#expect(FavoriteBatchSliceRule.range(start: 4, end: 2).apply(to: items) == [])
		#expect(FavoriteBatchSliceRule.all.apply(to: items) == items)
	}

	@Test("Fast ID channel eligibility switches to deep scan on deep filters, sort, or preview")
	func fastChannelRoutingMatrix() {
		var rule = FavoriteBatchFilterRule()
		#expect(rule.canUseFastIDChannel(wantsDetailedPreview: false) == true)

		rule.sortBasis = .oldestAdded
		#expect(rule.canUseFastIDChannel(wantsDetailedPreview: false) == true)
		#expect(rule.canUseFastIDChannel(wantsDetailedPreview: true) == false)

		rule.sortBasis = .mostViewed
		#expect(rule.canUseFastIDChannel(wantsDetailedPreview: false) == false)

		rule.sortBasis = .newestPublished
		#expect(rule.canUseFastIDChannel(wantsDetailedPreview: false) == false)

		rule = FavoriteBatchFilterRule(tid: 36)
		#expect(rule.canUseFastIDChannel(wantsDetailedPreview: false) == false)

		rule = FavoriteBatchFilterRule(keyword: "Swift")
		#expect(rule.canUseFastIDChannel(wantsDetailedPreview: false) == false)

		rule = FavoriteBatchFilterRule(duration: .underFiveMinutes)
		#expect(rule.canUseFastIDChannel(wantsDetailedPreview: false) == false)

		rule = FavoriteBatchFilterRule(availability: .playableOnly)
		#expect(rule.canUseFastIDChannel(wantsDetailedPreview: false) == false)
	}

	@Test("FavoriteBatchRuleEngine filters by keyword, duration, availability, oldestAdded, exclusions, and action caps")
	func ruleEngineFilteringAndActions() {
		let candidates: [FavoriteBatchCandidate] = [
			FavoriteBatchCandidate(aid: 1, title: "Swift Concurrency", upperName: "Alice", duration: 240, isPlayable: true),
			FavoriteBatchCandidate(aid: 2, title: "Metal Shaders", upperName: "Bob", duration: 900, isPlayable: true),
			FavoriteBatchCandidate(aid: 3, title: "Deleted Video", upperName: "Alice", duration: 600, isPlayable: false),
			FavoriteBatchCandidate(aid: 4, title: "Long Talk", upperName: "Charlie", duration: 2400, isPlayable: true),
			FavoriteBatchCandidate(aid: 5, type: 12, title: "Audio Track", upperName: "Alice", duration: 180, isPlayable: false),
		]

		// Oldest first reverses order before taking first 2
		let oldestRule = FavoriteBatchFilterRule(sortBasis: .oldestAdded, slice: .first(2))
		let oldestSummary = FavoriteBatchRuleEngine.evaluate(
			candidates: candidates,
			rule: oldestRule,
			action: .moveToFolder
		)
		#expect(oldestSummary.matchedCandidates.map(\.aid) == [5, 4])
		#expect(oldestSummary.executableCandidates.map(\.aid) == [4])
		#expect(oldestSummary.skippedUnavailableCount == 1)

		// Keyword matches title or uploader case-insensitively
		let keywordRule = FavoriteBatchFilterRule(slice: .all, keyword: "alice")
		let keywordMoveSummary = FavoriteBatchRuleEngine.evaluate(
			candidates: candidates,
			rule: keywordRule,
			action: .moveToFolder
		)
		#expect(keywordMoveSummary.matchedCandidates.map(\.aid) == [1, 3, 5])
		#expect(keywordMoveSummary.executableCandidates.map(\.aid) == [1])
		#expect(keywordMoveSummary.skippedUnavailableCount == 2)

		// Remove allows invalid videos (type == 2) while skipping non-video (type == 12)
		let keywordRemoveSummary = FavoriteBatchRuleEngine.evaluate(
			candidates: candidates,
			rule: keywordRule,
			action: .removeFromCurrent
		)
		#expect(keywordRemoveSummary.executableCandidates.map(\.aid) == [1, 3])
		#expect(keywordRemoveSummary.skippedUnavailableCount == 1)

		// Duration filters
		let midDurationRule = FavoriteBatchFilterRule(slice: .all, duration: .fiveToThirtyMinutes)
		let midDurationSummary = FavoriteBatchRuleEngine.evaluate(
			candidates: candidates,
			rule: midDurationRule,
			action: .removeFromCurrent
		)
		#expect(midDurationSummary.matchedCandidates.map(\.aid) == [2, 3])

		let customDurationRule = FavoriteBatchFilterRule(
			slice: .all,
			duration: .custom(minMinutes: 30, maxMinutes: 60)
		)
		let customDurationSummary = FavoriteBatchRuleEngine.evaluate(
			candidates: candidates,
			rule: customDurationRule,
			action: .moveToFolder
		)
		#expect(customDurationSummary.matchedCandidates.map(\.aid) == [4])

		// Availability filter: invalidOnly
		let invalidOnlyRule = FavoriteBatchFilterRule(slice: .all, availability: .invalidOnly)
		let invalidOnlySummary = FavoriteBatchRuleEngine.evaluate(
			candidates: candidates,
			rule: invalidOnlyRule,
			action: .removeFromCurrent
		)
		#expect(invalidOnlySummary.matchedCandidates.map(\.aid) == [3])
		#expect(invalidOnlySummary.executableCandidates.map(\.aid) == [3])

		// Manual exclusions
		let excludedSummary = FavoriteBatchRuleEngine.evaluate(
			candidates: candidates,
			rule: FavoriteBatchFilterRule(slice: .all),
			action: .moveToFolder,
			excludedResourceKeys: ["2:1", "2:4"]
		)
		#expect(excludedSummary.excludedCount == 2)
		#expect(excludedSummary.executableCandidates.map(\.aid) == [2])

		// Watch Later truncates to 100 items
		let manyCandidates = (1 ... 135).map {
			FavoriteBatchCandidate(aid: $0, title: "Video \($0)", isPlayable: true)
		}
		let watchLaterSummary = FavoriteBatchRuleEngine.evaluate(
			candidates: manyCandidates,
			rule: FavoriteBatchFilterRule(slice: .all),
			action: .addToWatchLater
		)
		#expect(watchLaterSummary.executableCandidates.count == 100)
		#expect(watchLaterSummary.truncatedWatchLaterCount == 35)
	}

	// MARK: - 1,000-Item Volume Overflow Planner

	@Test("FavoriteBatchVolumePlanner splits overflow across existing and newly created volumes")
	func volumePlannerSplittingAndCaps() {
		let aids = Array(1 ... 120)

		// Existing folder with 950 / 1000 items -> 50 remaining, 70 overflow into "Vault 2"
		let splitPlan = FavoriteBatchVolumePlanner.plan(
			aids: aids,
			destination: .existingFolder(id: 500, title: "Vault", existingCount: 950, isPrivate: true),
			autoSplitOverflow: true,
			capacity: 1000
		)
		#expect(splitPlan.droppedOverflowCount == 0)
		#expect(splitPlan.totalPlannedCount == 120)
		#expect(splitPlan.segments.count == 2)
		#expect(splitPlan.segments[0].target == .existingFolder(id: 500, title: "Vault", isPrivate: true))
		#expect(splitPlan.segments[0].count == 50)
		#expect(splitPlan.segments[1].target == .newFolder(title: "Vault 2", intro: "", isPrivate: true))
		#expect(splitPlan.segments[1].count == 70)

		// Same existing folder with autoSplitOverflow == false -> drops 70
		let cappedPlan = FavoriteBatchVolumePlanner.plan(
			aids: aids,
			destination: .existingFolder(id: 500, title: "Vault", existingCount: 950, isPrivate: true),
			autoSplitOverflow: false,
			capacity: 1000
		)
		#expect(cappedPlan.segments.count == 1)
		#expect(cappedPlan.totalPlannedCount == 50)
		#expect(cappedPlan.droppedOverflowCount == 70)

		// Existing folder already full (1000 / 1000) -> skips existing and creates "Vault 2"
		let fullPlan = FavoriteBatchVolumePlanner.plan(
			aids: Array(1 ... 25),
			destination: .existingFolder(id: 500, title: "Vault", existingCount: 1000, isPrivate: false),
			autoSplitOverflow: true,
			capacity: 1000
		)
		#expect(fullPlan.segments.count == 1)
		#expect(fullPlan.segments[0].volumeIndex == 2)
		#expect(fullPlan.segments[0].target == .newFolder(title: "Vault 2", intro: "", isPrivate: false))
		#expect(fullPlan.segments[0].count == 25)

		// New folder multi-volume split: 2500 items with capacity 1000 -> 3 volumes
		let multiNewPlan = FavoriteBatchVolumePlanner.plan(
			aids: Array(1 ... 2500),
			destination: .createNewFolder(title: "Archive", intro: "Batch", isPrivate: true),
			autoSplitOverflow: true,
			capacity: 1000
		)
		#expect(multiNewPlan.segments.count == 3)
		#expect(multiNewPlan.segments.map(\.target.title) == ["Archive", "Archive 2", "Archive 3"])
		#expect(multiNewPlan.segments.map(\.count) == [1000, 1000, 500])
		let allPrivate = multiNewPlan.segments.allSatisfy(\.target.isPrivate)
		#expect(allPrivate)
		#expect(multiNewPlan.newFoldersToCreateCount == 3)
	}

	@Test("defaultArchiveFolderTitle includes source title and YYYY-MM-DD date")
	func defaultArchiveTitleFormat() throws {
		var calendar = Calendar(identifier: .gregorian)
		calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
		let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 5)))
		let title = FavoriteBatchVolumePlanner.defaultArchiveFolderTitle(
			sourceTitle: "Default",
			date: date,
			calendar: calendar
		)
		#expect(title.contains("Default"))
		#expect(title.contains("2026-11-05"))
	}

	// MARK: - ViewModel State Machine (Fast/Deep Channels, Overflow & Mid-Batch Stop)

	@MainActor
	@Test("ViewModel uses fast ID channel by default, switches to deep scan for preview, and creates overflow volumes")
	func viewModelFastDeepAndVolumeExecution() async {
		let recorder = Recorder()
		let briefs = (1 ... 12).map { FavoriteResourceBrief(id: $0, type: 2, bvid: "BV\($0)") }
		let dependencies = FavoriteBatchOrganizerViewModel.Dependencies(
			fetchResourceIDs: { _ in
				await recorder.recordFastID()
				return briefs
			},
			fetchContentPage: { _, pn, _, keyword, order, tid in
				await recorder.recordDeepPage(page: pn, order: order, tid: tid, keyword: keyword)
				let slice: [Int] = pn == 1 ? [1, 2] : [3]
				let medias = slice.map { idx in
					FavoriteContentResult.FavoriteMedia(
						id: idx,
						type: 2,
						attr: 0,
						title: "Video \(idx)",
						cover: nil,
						intro: nil,
						page: 1,
						duration: 120,
						dimension: nil,
						upper: FavoriteContentResult.FavoriteMedia.Upper(mid: 1, name: "UP", face: nil),
						cntInfo: nil,
						bvid: "BV\(idx)"
					)
				}
				return FavoriteContentResult(info: nil, medias: medias, hasMore: pn == 1)
			},
			fetchFolders: { _ in
				[
					FavoriteFolderResult.FavoriteFolder(id: 500, title: "Overflow Target", mediaCount: 8, attr: 23),
				]
			},
			createFolder: { title, intro, isPrivate in
				await recorder.recordCreateFolder(title: title, intro: intro, isPrivate: isPrivate)
			},
			transferChunk: { aids, _, targetID, _, operation in
				await recorder.recordTransfer(aids: aids, targetID: targetID, operation: operation)
			},
			removeChunk: { aids, _ in
				await recorder.recordRemove(aids: aids)
			},
			addToWatchLater: { aid in
				await recorder.recordWatchLater(aid: aid)
			},
			chunkSize: 3,
			throttle: .zero,
			deepScanThrottle: .zero,
			folderCapacity: 10
		)

		let vm = FavoriteBatchOrganizerViewModel(
			sourceMediaID: 100,
			sourceTitle: "Main",
			sourceOwnerMid: 42,
			accountID: "42",
			dependencies: dependencies,
			onDidCompleteMutation: { outcome in await recorder.recordOutcome(outcome) }
		)

		// Default fast scan
		vm.rule.slice = .first(6)
		await vm.prepareInitialData()
		#expect(vm.scanState == .ready(usedFastChannel: true, totalScanned: 12))
		#expect(await recorder.fastIDCalls == 1)
		#expect(vm.summary.executableCandidates.map(\.aid) == [1, 2, 3, 4, 5, 6])

		// Moving 6 items into existing folder (8/10 -> 2 slots left) splits 2 + 4 into "Overflow Target 2"
		vm.action = .moveToFolder
		vm.destinationMode = .existing
		vm.selectedExistingFolderID = 500
		vm.autoSplitOverflow = true
		await vm.executeAndAwait()

		let created = await recorder.createdFolders
		#expect(created.count == 1)
		#expect(created[0].title == "Overflow Target 2")
		#expect(created[0].isPrivate == true)

		let transfers = await recorder.transferredChunks
		#expect(transfers.count == 3)
		#expect(transfers[0].aids == [1, 2])
		#expect(transfers[0].targetID == 500)
		#expect(transfers[1].aids == [3, 4, 5])
		#expect(transfers[2].aids == [6])

		if case .finished(let outcome) = vm.executionPhase {
			#expect(outcome.completedCount == 6)
			#expect(outcome.totalCount == 6)
			#expect(outcome.stoppedEarly == false)
			#expect(outcome.createdFolderTitles == ["Overflow Target 2"])
			#expect(outcome.targetFolderIDs == Set(transfers.map(\.targetID)))
		} else {
			Issue.record("Expected finished execution phase")
		}
		#expect(await recorder.mutationOutcomes.count == 1)

		// Enabling detailed preview triggers deep paginated scan
		vm.resetExecutionState()
		await vm.enableDetailedPreviewAndScan()
		#expect(vm.scanState == .ready(usedFastChannel: false, totalScanned: 3))
		#expect(await recorder.deepPages.count == 2)
	}

	@MainActor
	private final class ViewModelBox {
		weak var value: FavoriteBatchOrganizerViewModel?
		var current = true
	}

	@MainActor
	private func makeOrganizer(_ recorder: Recorder, account: ViewModelBox? = nil) -> FavoriteBatchOrganizerViewModel {
		let dependencies = FavoriteBatchOrganizerViewModel.Dependencies(
			fetchResourceIDs: { _ in (1...3).map { FavoriteResourceBrief(id: $0, type: 2, bvid: nil) } },
			fetchContentPage: { _, pn, _, keyword, order, tid in
				await recorder.recordDeepPage(page: pn, order: order, tid: tid, keyword: keyword)
				return FavoriteContentResult(info: nil, medias: [], hasMore: false)
			},
			fetchFolders: { _ in [] },
			createFolder: { _, _, _ in throw CancellationError() },
			transferChunk: { _, _, _, _, _ in },
			removeChunk: { aids, _ in
				await recorder.recordRemove(aids: aids)
				await MainActor.run { account?.current = false }
			},
			addToWatchLater: { aid in await recorder.recordWatchLater(aid: aid) },
			chunkSize: 2, throttle: .zero, deepScanThrottle: .zero
		)
		return FavoriteBatchOrganizerViewModel(
			sourceMediaID: 1, sourceTitle: "Source", sourceOwnerMid: 42, accountID: "42",
			dependencies: dependencies, isCurrent: { account?.current ?? true }
		) { outcome in await recorder.recordOutcome(outcome) }
	}

	@MainActor
	@Test("Starting a rescan immediately disallows the old selection, including after cancellation")
	func invalidateOldSelection() async {
		let vm = makeOrganizer(Recorder())
		await vm.scanIfNeeded()
		#expect(vm.canStartExecution)
		vm.rule.keyword = "new"
		vm.triggerScan()
		#expect(vm.isScanning)
		#expect(!vm.canStartExecution)
		#expect(vm.summary == .empty)
		vm.cancelScan()
		await Task.yield()
		#expect(vm.scanState == .cancelled)
		#expect(!vm.canStartExecution)
	}

	@MainActor
	@Test("A batch freezes the submitted IDs and rejects double taps and replay after completion")
	func freezeSubmittedSelection() async throws {
		let recorder = Recorder()
		let vm = makeOrganizer(recorder)
		vm.action = .removeFromCurrent
		await vm.scanIfNeeded()
		let work = try #require(vm.startExecution())
		#expect(vm.isExecuting)
		#expect(vm.startExecution() == nil)
		vm.rule.slice = .first(1)
		vm.action = .addToWatchLater
		await work.value
		#expect(await recorder.removedChunks == [[1, 2], [3]])
		#expect(await recorder.watchLaterAIDs.isEmpty)
		#expect(!vm.canStartExecution)
	}

	@MainActor
	@Test("Changing accounts after the first chunk stops writes and suppresses stale callbacks")
	func accountChangeStopsBatch() async {
		let account = ViewModelBox()
		let recorder = Recorder()
		let vm = makeOrganizer(recorder, account: account)
		vm.action = .removeFromCurrent
		await vm.scanIfNeeded()
		await vm.executeAndAwait()
		#expect(await recorder.removedChunks == [[1, 2]])
		#expect(await recorder.mutationOutcomes.isEmpty)
		#expect(!vm.isCurrentAccount)
		#expect(!vm.canStartExecution)
	}

	@MainActor
	private func find(_ id: String, in view: UIView) -> UIView? {
		if view.accessibilityIdentifier == id { return view }
		for child in view.subviews {
			if let result = find(id, in: child) { return result }
		}
		return nil
	}

	@MainActor
	@Test("Narrow layout retains new-folder drafts and dismissal cancels pending search")
	func destinationDraftAndDismissal() async throws {
		let recorder = Recorder()
		let vm = makeOrganizer(recorder)
		let controller = FavoriteSmartBatchController(organizer: vm)
		let view = try #require(controller.view)
		view.frame = CGRect(x: 0, y: 0, width: 320, height: 568)
		let scroll = try #require(view.subviews.compactMap { $0 as? UIScrollView }.first)
		let title = try #require(find("favoriteBatch.folderTitle", in: view) as? UITextField)
		let mode = try #require(find("favoriteBatch.destination", in: view) as? UISegmentedControl)
		title.text = "草稿"
		title.sendActions(for: .editingChanged)
		for index in [0, 1] {
			mode.selectedSegmentIndex = index
			mode.sendActions(for: .valueChanged)
			await Task.yield()
			view.layoutIfNeeded()
			#expect(scroll.contentSize.width <= 320)
			#expect(scroll.contentSize.height > 568)
			#expect(vm.destinationMode == (index == 0 ? .existing : .createNew))
		}
		#expect(vm.newFolderTitle == "草稿")
		#expect(find("favoriteBatch.folderTitle", in: view) === title)
		let keyword = try #require(find("favoriteBatch.keyword", in: view) as? UITextField)
		keyword.text = "pending"
		keyword.sendActions(for: .editingChanged)
		let close = try #require(controller.navigationItem.leftBarButtonItem?.primaryAction)
		UIButton().sendAction(close)
		try await Task.sleep(for: .milliseconds(500))
		#expect(vm.rule.keyword.isEmpty)
		#expect(await recorder.deepPages.isEmpty)
	}

	@MainActor
	@Test("A pending keyword disables execution, keeps the field mounted and commits only the latest draft")
	func pendingKeyword() async throws {
		let recorder = Recorder()
		let vm = makeOrganizer(recorder)
		let controller = FavoriteSmartBatchController(organizer: vm)
		controller.loadViewIfNeeded()
		func enabled() -> Bool {
			(find("favoriteBatch.execute", in: controller.view) as? UIButton)?.isEnabled == true
		}
		let field = try #require(find("favoriteBatch.keyword", in: controller.view) as? UITextField)
		for _ in 0..<100 where !enabled() { try await Task.sleep(for: .milliseconds(10)) }
		try #require(enabled())
		for draft in ["旧", " 新词 "] {
			field.text = draft
			field.sendActions(for: .editingChanged)
			#expect(!enabled())
			#expect(vm.rule.keyword.isEmpty)
		}
		for _ in 0..<150 where vm.rule.keyword.isEmpty || !vm.isScanReady { try await Task.sleep(for: .milliseconds(10)) }
		#expect(vm.rule.keyword == "新词")
		#expect(await recorder.deepPages.map(\.keyword) == ["新词"])
		#expect(find("favoriteBatch.keyword", in: controller.view) === field)
		#expect(field.text == " 新词 ")
		field.text = ""
		field.sendActions(for: .editingChanged)
		#expect(vm.rule.keyword.isEmpty)
		vm.cancelAllWork()
	}

	@MainActor
	@Test("iPad batch preview returns to the same organizer and retains the selection")
	func previewFormReturn() async throws {
		let vm = makeOrganizer(Recorder())
		let organizer = FavoriteSmartBatchController(organizer: vm)
		guard let window = try await presentTestFolderForm(organizer) else { return }
		defer { window.rootViewController?.dismiss(animated: false); window.isHidden = true }
		let form = try #require(organizer.navigationController)
		let preview = FavoriteSmartBatchPreviewController(organizer: vm)
		organizer.presentFolderSheet(preview)
		await waitForFolderTransition(form)
		try #require(form.topViewController === preview)
		try #require(preview.tableView.numberOfRows(inSection: 0) == 3)
		preview.tableView(preview.tableView, didSelectRowAt: .init(row: 1, section: 0))
		let done = try #require(preview.navigationItem.rightBarButtonItem?.primaryAction)
		UIButton().sendAction(done)
		await waitForFolderTransition(form)
		#expect(form.topViewController === organizer)
		#expect(vm.summary.excludedCount == 1)
	}

	@MainActor
	@Test("Preview exclusions update the shared selection and can be restored")
	func previewExclusions() async throws {
		let vm = makeOrganizer(Recorder())
		await vm.scanIfNeeded()
		let preview = FavoriteSmartBatchPreviewController(organizer: vm)
		preview.loadViewIfNeeded()
		let path = IndexPath(row: 1, section: 0)
		let table = try #require(preview.tableView)
		#expect(preview.tableView(table, numberOfRowsInSection: 0) == 3)
		preview.tableView(table, didSelectRowAt: path)
		#expect(vm.summary.executableCandidates.map(\.aid) == [1, 3])
		let cell = preview.tableView(table, cellForRowAt: path)
		#expect(!cell.accessibilityTraits.contains(.selected))
		let restore = try #require(preview.navigationItem.leftBarButtonItem?.primaryAction)
		UIButton().sendAction(restore)
		#expect(vm.summary.excludedCount == 0)
		#expect(vm.effectiveExecutionCount == 3)
		#expect(preview.navigationItem.leftBarButtonItem == nil)
	}

	@Test("Extreme custom durations do not overflow seconds")
	func extremeDuration() {
		#expect(!FavoriteBatchDurationFilter.custom(minMinutes: .max, maxMinutes: nil).matches(durationSeconds: 100))
		#expect(FavoriteBatchDurationFilter.custom(minMinutes: nil, maxMinutes: .max).matches(durationSeconds: 100))
	}

	@MainActor
	@Test("stopAfterCurrentBatch stops cleanly after active chunk and reports partial completion")
	func viewModelStopAfterCurrentBatch() async {
		let recorder = Recorder()
		let briefs = (1 ... 9).map { FavoriteResourceBrief(id: $0, type: 2, bvid: "BV\($0)") }

		let vmBox = ViewModelBox()
		let dependencies = FavoriteBatchOrganizerViewModel.Dependencies(
			fetchResourceIDs: { _ in briefs },
			fetchContentPage: { _, _, _, _, _, _ in
				FavoriteContentResult(info: nil, medias: [], hasMore: false)
			},
			fetchFolders: { _ in [] },
			createFolder: { title, intro, isPrivate in
				await recorder.recordCreateFolder(title: title, intro: intro, isPrivate: isPrivate)
			},
			transferChunk: { _, _, _, _, _ in },
			removeChunk: { aids, _ in
				await recorder.recordRemove(aids: aids)
				await MainActor.run {
					vmBox.value?.stopAfterCurrentBatch()
				}
			},
			addToWatchLater: { _ in },
			chunkSize: 3,
			throttle: .zero,
			deepScanThrottle: .zero,
			folderCapacity: 1000
		)

		let vm = FavoriteBatchOrganizerViewModel(
			sourceMediaID: 100,
			sourceTitle: "Main",
			sourceOwnerMid: 42,
			accountID: "42",
			dependencies: dependencies,
			onDidCompleteMutation: { outcome in await recorder.recordOutcome(outcome) }
		)
		vmBox.value = vm

		vm.action = .removeFromCurrent
		vm.rule.slice = .all
		await vm.scanIfNeeded()
		await vm.executeAndAwait()

		let removed = await recorder.removedChunks
		#expect(removed == [[1, 2, 3]])
		if case .finished(let outcome) = vm.executionPhase {
			#expect(outcome.completedCount == 3)
			#expect(outcome.totalCount == 9)
			#expect(outcome.stoppedEarly == true)
		} else {
			Issue.record("Expected finished execution phase with stoppedEarly == true")
		}
		#expect(await recorder.mutationOutcomes.count == 1)
	}
}
