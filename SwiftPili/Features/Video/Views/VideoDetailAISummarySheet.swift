import UIKit

extension VideoDetailPartsPage {
	func presentSummary(info: VideoInfo, initialCid: Int, coordinator: AppCoordinator) {
		guard let host, sheet.root == nil, summaryAllowed, PlayerPlaybackPreferences.aiVideoSummaryEnabled,
			  let destination = coordinator.activePlayerDestination else { return }
		let lease = PlayerViewModel.existingShared?.currentOwnerLease
		let permitted = { [weak self] in
			guard self?.summaryAllowed == true, PlayerPlaybackPreferences.aiVideoSummaryEnabled,
				  coordinator.activePlayerDestination == destination,
				  case .video(let base) = destination.route,
				  lease == PlayerViewModel.existingShared?.currentOwnerLease else { return false }
			let live = coordinator.inlineVideoTarget(at: destination.position, baseRoute: coordinator.activeDetailRoute)
			let id = live?.videoID ?? base
			return id == .aid(info.aid) || id == .bvid(info.bvid)
		}
		guard permitted() else { return }
		let session = VideoDetailAISummarySession()
		let page = session.page
		session.update(
			info: info, currentCid: { [info, initialCid] in
				guard let player = PlayerViewModel.existingShared, player.mode == .vod,
					  player.currentAid == info.aid, let cid = player.currentCid,
					  info.pages?.contains(where: { $0.cid == cid }) == true else { return initialCid }
				return cid
			},
			accent: summaryAccent, border: summaryBorder, isCurrent: permitted,
			finish: { [weak self, weak page] _ in
				guard let self, let page, self.sheet.root === page else { return }
				self.sheet.dismiss()
			}
		)
		let shown = sheet.present(page, from: host, form: false, detents: [.medium(), .large()],
								  configure: { [style] nav, regular in
			nav.overrideUserInterfaceStyle = style
			nav.view.tintColor = AccentStore.shared.contentTint.map { UIColor($0) }
			Self.configureList(nav, regular: regular)
		}, cleanup: { session.tearDown() })
		if !shown { session.tearDown() }
	}
}
