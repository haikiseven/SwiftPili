import Observation
import UIKit

/// One presentation, shared by the standalone sheet and the portrait details child.
@MainActor
final class VideoDetailAISummarySession {
	let page = VideoSummaryPageController()
	private let store: VideoAISummaryStore
	private let account = AccountManager.shared.identityRevision
	private var info: VideoInfo?
	private var sourceCid: Int?
	private(set) var selectedCid: Int?
	private var parts: [VideoSummaryPageController.Part] = []
	private var content: VideoSummaryPageController.Content?
	private var active: VideoConclusionResponse.ModelResult.ActiveOutlinePosition?
	private var loadTask: Task<Void, Never>?
	private var observation = 0
	private var accent: UIColor = .biliAccent
	private var border: UIColor = .separator
	private var currentCid: (() -> Int)?
	private var isCurrent: (() -> Bool)?
	private var seek: (@MainActor (TimeInterval, VideoInfo, Int) -> Bool)?
	private var finish: ((Bool) -> Void)?
	private var retired = false

	init(store: VideoAISummaryStore = .shared) {
		self.store = store
	}

	func update(info: VideoInfo, currentCid: @escaping () -> Int,
				accent: UIColor, border: UIColor, isCurrent: @escaping () -> Bool,
				seek: @escaping @MainActor (TimeInterval, VideoInfo, Int) -> Bool = VideoDetailAISummaryPlayback.seek,
				finish: @escaping (_ didSeek: Bool) -> Void) {
		guard !retired else { return }
		if self.info?.aid != info.aid || self.info?.bvid != info.bvid || self.info?.owner.mid != info.owner.mid {
			sourceCid = nil
		}
		self.info = info
		parts = (info.pages ?? []).map(VideoSummaryPageController.Part.init)
		content = nil
		self.currentCid = currentCid
		self.accent = accent
		self.border = border
		self.isCurrent = isCurrent
		self.seek = seek
		self.finish = finish
		refresh()
	}

	private var valid: Bool {
		!retired && account == AccountManager.shared.identityRevision && isCurrent?() == true
	}

	private func refresh() {
		guard !retired, let info else { return }
		observation &+= 1
		let token = observation
		withObservationTracking {
			guard valid, let cid = currentCid?() else {
				// The host may be updating its representable right now.
				Task { @MainActor [weak self] in
					guard let self, observation == token else { return }
					complete(didSeek: false)
				}
				return
			}
			if sourceCid != cid || (selectedCid != cid && info.pages?.contains(where: { $0.cid == selectedCid }) != true) {
				sourceCid = cid
				select(cid, info: info)
			}
			guard let selectedCid else { return }
			let result = store.summary(bvid: info.bvid, cid: selectedCid)
			let loading = loadTask != nil || store.isLoading(bvid: info.bvid, cid: selectedCid)
			let content = result.map(VideoSummaryPageController.Content.summary) ?? (loading ? .loading : .unavailable)
			var active: VideoConclusionResponse.ModelResult.ActiveOutlinePosition?
			if let result, !result.outline.isEmpty, let player = PlayerViewModel.existingShared,
			   player.mode == .vod, player.currentAid == info.aid, player.currentCid == selectedCid,
			   player.currentURL != nil {
				active = result.activeOutlinePosition(at: floor(player.displayTime))
			}
			guard self.content != content || self.active != active else { return }
			self.content = content
			self.active = active
			page.update(bvid: info.bvid, cid: selectedCid, parts: parts,
						content: content, active: active, accent: accent, border: border,
						onPart: { [weak self] part in
				guard let self, valid, currentCid?() == cid, part != selectedCid,
					  info.pages?.contains(where: { $0.cid == part }) == true else { return }
				select(part, info: info)
				refresh()
			}, onSeek: { [weak self] time in
				guard let self, valid, currentCid?() == cid, self.selectedCid == selectedCid, result != nil,
					  store.summary(bvid: info.bvid, cid: selectedCid) == result,
					  seek?(time, info, selectedCid) == true else { return }
				UIImpactFeedbackGenerator(style: .light).impactOccurred()
				complete(didSeek: true)
			}, onDone: { [weak self] in self?.complete(didSeek: false) })
		} onChange: { [weak self] in
			Task { @MainActor in
				guard let self, self.observation == token else { return }
				self.refresh()
			}
		}
	}

	private func select(_ cid: Int, info: VideoInfo) {
		loadTask?.cancel()
		loadTask = nil
		selectedCid = cid
		content = nil
		let bvid = info.bvid
		guard store.summary(bvid: bvid, cid: cid) == nil,
			  !store.isExplicitlyUnavailable(bvid: bvid, cid: cid) else { return }
		loadTask = Task { [weak self, store] in
			guard !Task.isCancelled, self?.valid == true, self?.currentCid?() == self?.sourceCid else { return }
			await store.load(bvid: bvid, cid: cid, upMid: info.owner.mid)
			guard !Task.isCancelled, let self else { return }
			loadTask = nil
			refresh()
		}
	}

	private func complete(didSeek: Bool) {
		let callback = finish
		tearDown()
		callback?(didSeek)
	}

	func tearDown() {
		guard !retired else { return }
		retired = true
		observation &+= 1
		loadTask?.cancel()
		loadTask = nil
		info = nil
		currentCid = nil
		isCurrent = nil
		seek = nil
		finish = nil
		page.tearDown()
	}
}
