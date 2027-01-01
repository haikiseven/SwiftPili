import UIKit

extension PortraitFullscreenDetailsController {
	enum Destination {
		case parts, season(Int), music(MusicDestination), summary(VideoDetailAISummarySession)
	}

	func presentChild(_ destination: Destination) {
		guard isCurrent, childSheet.root == nil, let info = request.model.videoInfo else { return }
		let root: UIViewController
		let cleanup: () -> Void
		switch destination {
		case .summary(let session):
			let cid = request.model.currentCid ?? info.cid
			guard summaryEnabled, state?.summaryCount != nil,
				  summaries.summary(bvid: info.bvid, cid: cid) != nil else { return }
			root = session.page
			cleanup = { session.tearDown() }
		case .parts, .season:
			guard source(for: destination, info: info) != nil else { return }
			let parts = VideoDetailPartsPageController()
			root = parts
			cleanup = { parts.tearDown() }
		case .music(let music):
			let aid = info.aid
			let page = MusicDetailPageController(
				destination: music, model: MusicDetailViewModel(reference: music.reference),
				navigate: { [weak self] route in
					guard let self, isCurrent, request.model.videoInfo?.aid == aid else { return }
					request.coordinator.navigate(to: route)
				}, play: { [weak self] target in
					guard let self, isCurrent, request.model.videoInfo?.aid == aid else { return false }
					return request.coordinator.navigateToVideo(target)
				}
			)
			root = page
			cleanup = { page.tearDown() }
		}

		cancelLinks()
		let isSummary = root is VideoSummaryPageController
		guard childSheet.present(root, from: self, form: !isSummary && DeviceCapability.supportsPadFormSheetPresentation,
								 detents: [.medium(), .large()], configure: { [style = overrideUserInterfaceStyle] nav, regular in
			nav.overrideUserInterfaceStyle = style
			nav.configureReadingSheetBehavior(regular: regular)
		}, cleanup: { [weak self] in
			self?.childDestination = nil
			cleanup()
		}) else { return }
		childRevision &+= 1
		childDestination = (info.aid, destination)
		if isSummary { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
		updateChild()
	}

	func updateChild() {
		guard let (aid, destination) = childDestination, let root = childSheet.root else { return }
		guard isCurrent, let info = request.model.videoInfo, info.aid == aid else {
			childSheet.dismiss()
			return
		}
		root.navigationController?.overrideUserInterfaceStyle = overrideUserInterfaceStyle
		switch destination {
		case .summary(let session):
			guard root === session.page, summaryEnabled else {
				childSheet.dismiss()
				return
			}
			root.navigationController?.view.tintColor = view.tintColor
			let revision = childRevision
			session.update(info: info, currentCid: { [weak self] in
				self?.request.model.currentCid ?? info.cid
			}, accent: accent, border: border, isCurrent: { [weak self, weak root] in
				guard let self, let root, childSheet.root === root, summaryEnabled,
					  let current = request.model.videoInfo else { return false }
				return current.aid == aid && current.bvid == info.bvid
			}, finish: { [weak self, weak root] didSeek in
				guard let self, let root, childSheet.root === root else { return }
				childSheet.dismiss { [weak self] in
					guard didSeek, let self, childRevision == revision, isCurrent,
						  request.model.videoInfo?.aid == aid else { return }
					close()
				}
			})
		case .parts, .season:
			guard let page = root as? VideoDetailPartsPageController,
				  let source = source(for: destination, info: info) else {
				childSheet.dismiss()
				return
			}
			page.navigationController?.view.tintColor = view.tintColor
			page.update(source: source, mode: mode, onMode: { [weak self, weak page] mode in
				guard let self, let page, childSheet.root === page, isCurrent else { return }
				onMode?(mode)
			}, onFinish: { [weak self, weak page] selection in
				guard let self, let page, childSheet.root === page else { return }
				childSheet.dismiss()
				guard let selection, request.model.videoInfo?.aid == aid else { return }
				select(selection, from: destination)
			})
		case .music(let music):
			guard let page = root as? MusicDetailPageController else { return }
			let revision = childRevision
			page.navigationController?.view.tintColor = .biliAccent
			page.update(destination: music, covers: CoverPresentationStore.shared.presentation,
						onNavigateAway: { [weak self, weak page] in
				guard let self, let page, childSheet.root === page else { return }
				childSheet.dismiss { [weak self] in
					guard let self, childRevision == revision, request.model.videoInfo?.aid == aid else { return }
					close()
				}
			}, dismiss: { [weak self, weak page] in
				guard let self, let page, childSheet.root === page else { return }
				childSheet.dismiss()
			})
		}
	}

	private func source(for destination: Destination, info: VideoInfo) -> VideoDetailPartsPageState.Source? {
		switch destination {
		case .parts:
			guard let pages = info.pages, let first = pages.first else { return nil }
			return .parts(pages, currentCid: pickedCid ?? request.model.currentCid ?? first.cid)
		case .season(let id):
			guard let season = info.ugcSeason, season.id == id else { return nil }
			return .season(season, currentAid: info.aid, currentCid: request.model.currentCid, owner: info.owner.name)
		case .music, .summary: return nil
		}
	}

	func select(_ selection: VideoDetailPartsPageState.Selection, from destination: Destination) {
		guard isCurrent, let info = request.model.videoInfo else { return }
		switch (destination, selection) {
		case (.parts, .part(let part)): switchPart(part)
		case (.season(let id), .episode(let episode)):
			guard let season = info.ugcSeason, season.id == id,
				  let current = season.allEpisodes.first(where: {
					  $0.id == episode.id && $0.aid == episode.aid && $0.cid == episode.cid
				  }) else { return }
			request.onSelectSeasonEpisode(current, season, info.owner.name)
		default: break
		}
	}
}
