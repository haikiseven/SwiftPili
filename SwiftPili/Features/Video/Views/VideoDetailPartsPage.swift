import SwiftUI
import UIKit

@MainActor
final class VideoDetailPartsPage {
	weak var host: UIViewController?
	var style: UIUserInterfaceStyle = .unspecified
	let sheet = PageNavigationSheet()
	private(set) var actionRevision = 0
	private(set) var actionsEnabled = false
	@MainActor @Observable
	final class Requests {
		enum Action: Hashable { case follow, like, dislike, triple, coin, watchLater, folders, favorite, retry }
		private var pending: [Action: UUID] = [:]
		var following: Bool { pending[.follow] != nil }

		func start(_ action: Action, current: @escaping @MainActor () -> Bool,
				   perform: @escaping @MainActor () async -> Void) {
			guard current(), pending[action] == nil else { return }
			switch action {
			case .like, .dislike, .coin, .folders:
				guard pending[.triple] == nil else { return }
			default: break
			}
			if action == .folders, pending[.favorite] != nil { return }
			let token = UUID()
			pending[action] = token
			Task { @MainActor [weak self] in
				guard let self, pending[action] == token else { return }
				defer { if pending[action] == token { pending[action] = nil } }
				guard current() else { return }
				await perform()
			}
		}

		func invalidate() {
			if !pending.isEmpty { pending.removeAll() }
		}
	}

	let requests = Requests()
	private let preview = CommentPagePreview()

	func showPreview(_ item: ImagePreviewItem) {
		guard let host, item.urls.indices.contains(item.index) else { return }
		preview.show(item, from: host)
	}
	var summaryAllowed = false
	var summaryAccent: UIColor = .biliAccent
	var summaryBorder: UIColor = .separator

	func update(host: UIViewController, environment: AppServiceEnvironment, summaryEnabled: Bool) {
		self.host = host
		actionsEnabled = environment.isEnabled
		style = environment.colorScheme == .dark ? .dark : .light
		summaryAllowed = environment.isEnabled && summaryEnabled
		summaryAccent = environment.resolve(Color.biliAccent)
		let border = AppStroke.cardBorder(for: environment.colorScheme)
		summaryBorder = environment.resolve(border)
		if !summaryAllowed, sheet.root is VideoSummaryPageController { sheet.dismiss() }
		if let navigation = sheet.root?.navigationController {
			navigation.overrideUserInterfaceStyle = style
			navigation.syncReadingSheetSurface()
			navigation.view.tintColor = sheet.root is PlaylistDrawerController
				? .biliAccent : AccentStore.shared.contentTint.map { UIColor($0) }
		}
	}

	static func configureList(_ nav: UINavigationController, regular: Bool) {
		nav.configureReadingSheetBehavior(regular: regular)
	}

	func presentPlaylist(player: PlayerViewModel) {
		guard let host, sheet.root == nil else { return }
		let page = PlaylistDrawerController(player: player)
		page.onClose = { [weak self, weak page] in
			guard let self, let page, self.sheet.root === page else { return }
			self.sheet.dismiss()
		}
		let shown = sheet.present(page, from: host, detents: [.medium(), .large()], configure: { [style] nav, regular in
			nav.overrideUserInterfaceStyle = style
			Self.configureList(nav, regular: regular)
		}, cleanup: { page.detach() })
		if !shown { page.detach() }
	}

	func dismissPlaylist() {
		if sheet.root is PlaylistDrawerController { sheet.dismiss() }
	}

	func presentParts(model: VideoDetailViewModel, current: @escaping @MainActor () -> Bool) {
		guard current(), let pages = model.videoInfo?.pages, let first = pages.first else { return }
		present(source: .parts(pages, currentCid: model.currentCid ?? first.cid)) { [weak model] selection in
			guard case .part(let page) = selection else { return }
			Task { @MainActor [weak model] in
				guard current(), let model, page.cid != model.currentCid,
					  let selected = model.videoInfo?.pages?.first(where: { $0.cid == page.cid }) else { return }
				await model.switchPage(selected)
			}
		}
	}

	func present(source: VideoDetailPartsPageState.Source,
				 onSelect: @escaping (VideoDetailPartsPageState.Selection) -> Void) {
		guard let host, sheet.root == nil else { return }
		let page = VideoDetailPartsPageController()
		let key = VideoEpisodeDrawerDisplayMode.storageKey
		let mode = UserDefaults.standard.string(forKey: key).flatMap(VideoEpisodeDrawerDisplayMode.init(rawValue:))
		page.update(source: source, mode: mode ?? .list, onMode: {
			UserDefaults.standard.set($0.rawValue, forKey: key)
		}, onFinish: { [weak self, weak page] selection in
			guard let self, let page, self.sheet.root === page else { return }
			self.sheet.dismiss()
			if let selection { onSelect(selection) }
		})
		let shown = sheet.present(page, from: host, detents: [.medium(), .large()], configure: { [style] nav, regular in
			nav.overrideUserInterfaceStyle = style
			nav.view.tintColor = AccentStore.shared.contentTint.map { UIColor($0) }
			Self.configureList(nav, regular: regular)
		}, cleanup: { page.tearDown() })
		if !shown { page.tearDown() }
	}

	static func actionDetents(for type: UIViewController.Type, fallback: [UISheetPresentationController.Detent])
		-> [UISheetPresentationController.Detent] {
		if type == VideoShareStudioController.self { return [.custom { $0.maximumDetentValue * 0.85 }, .large()] }
		if type == VideoActionSheetFavoritesController.self { return [.medium()] }
		return fallback
	}

	func presentAction(_ page: UIViewController, detents: [UISheetPresentationController.Detent] = [.large()],
					   cleanup: @escaping () -> Void) {
		guard actionsEnabled, let host, sheet.root == nil else { cleanup(); return }
		let sharing = page is VideoShareStudioController
		let sizes = Self.actionDetents(for: type(of: page), fallback: detents)
		let shown = sheet.present(page, from: host, form: !(page is VideoActionSheetReportController),
								  detents: sizes, configure: { [style] nav, regular in
			nav.overrideUserInterfaceStyle = style
			if !sharing { nav.configureReadingSheetBehavior(regular: regular) }
			nav.setNavigationBarHidden(sharing, animated: false)
			nav.view.tintColor = AccentStore.shared.contentTint.map { UIColor($0) }
		}, cleanup: cleanup)
		if !shown { cleanup() }
	}

	func closeAction(_ page: UIViewController) -> () -> Void {
		{ [weak self, weak page] in
			guard let self, let page, self.sheet.root === page else { return }
			self.sheet.dismiss()
		}
	}

	func dismissVideoActions() {
		preview.dismiss()
		actionRevision &+= 1
		requests.invalidate()
		if !(sheet.root is PlaylistDrawerController) { sheet.dismiss() }
	}

	func detach(from controller: UIViewController) {
		guard host === controller else { return }
		preview.dismiss()
		actionRevision &+= 1
		requests.invalidate()
		actionsEnabled = false
		host = nil
		sheet.dismiss(animated: false)
	}
}
