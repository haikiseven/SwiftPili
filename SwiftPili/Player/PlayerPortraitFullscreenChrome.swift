import Observation
import SwiftUI
import UIKit

struct PortraitDoubleTapPulse: Equatable {
	let id = UUID()
	let location: CGPoint?
}

enum PlayerPortraitChromePolicy {
	static let interactionFadeOpacity: Double = 0.14
	static let interactionGradientOpacity: Double = 0.35
	static let burstMarginX: CGFloat = 52
	static let burstMarginY: CGFloat = 88
	static let rightRailExtraBottomLift: CGFloat = 18
	static let rightRailItemSpacing: CGFloat = 13
	static let bottomDockHeight: CGFloat = 44
	static let bottomDockHorizontalPadding: CGFloat = 20
	static let bottomDockFallbackFloor: CGFloat = 14
	static let seekBarHorizontalInset: CGFloat = 16
	static let bottomGradientBaseHeight: CGFloat = 240
	static let seekBarHeight: CGFloat = 24
	static let bottomSplitBottomPadding: CGFloat = 8
	static let bottomDockTopPadding: CGFloat = 4
	static let noDanmakuBottomFloor: CGFloat = 12

	static func bottomDockBottomPadding(bottomSafeArea: CGFloat) -> CGFloat {
		let safe = max(0, bottomSafeArea)
		return safe >= 20 ? safe : max(bottomDockFallbackFloor, safe)
	}

	static func seekBarBottom(
		bottomSafeArea: CGFloat,
		showsDanmakuDock: Bool
	) -> CGFloat {
		let safe = max(0, bottomSafeArea)
		guard showsDanmakuDock else { return max(noDanmakuBottomFloor, safe) }
		return bottomDockTopPadding + bottomDockHeight + bottomDockBottomPadding(bottomSafeArea: safe)
	}

	static func metadataBottomClearance(
		bottomSafeArea: CGFloat,
		showsDanmakuDock: Bool,
		seekable: Bool = true
	) -> CGFloat {
		seekBarBottom(bottomSafeArea: bottomSafeArea, showsDanmakuDock: showsDanmakuDock)
			+ (seekable ? seekBarHeight : 0) + bottomSplitBottomPadding
	}

	@MainActor
	static func matchedContext(
		_ candidate: PlayerPortraitFullscreenContext?,
		screenLease: PlayerOwnerLease?
	) -> PlayerPortraitFullscreenContext? {
		guard let screenLease,
			  candidate?.ownerLease == screenLease else {
			return nil
		}
		return candidate
	}

	static func isPureViewActive(
		pureViewEnabled: Bool,
		isPlaybackUnavailable: Bool,
		isPlaybackEnded: Bool
	) -> Bool {
		pureViewEnabled && !isPlaybackUnavailable && !isPlaybackEnded
	}

	static func chromeOpacity(isInteracting: Bool) -> Double {
		isInteracting ? interactionFadeOpacity : 1.0
	}

	static func clampedBurstPosition(_ location: CGPoint?, in size: CGSize) -> CGPoint {
		guard let location,
			  location.x.isFinite, location.y.isFinite,
			  size.width > 1, size.height > 1 else {
			return CGPoint(x: size.width * 0.5, y: size.height * 0.5)
		}
		let x = min(max(location.x, burstMarginX), max(burstMarginX, size.width - burstMarginX))
		let y = min(max(location.y, burstMarginY), max(burstMarginY, size.height - burstMarginY))
		return CGPoint(x: x, y: y)
	}
}

@MainActor
private struct PortraitChromeInputs {
	let player: PlayerViewModel
	let owner: String
	let isCurrentOwner: Bool
	let screenLease: PlayerOwnerLease?
	let presentationReceipt: PlayerPresentationReceipt?
	let fullscreenHostIdentity: UUID?
	let gestureDisplay: PlayerGestureDisplay
	let chromeInsets: PlayerChromeInsets
	let isScrubbingOrFastForwarding: Bool
	let isPlaybackUnavailable: Bool
	let isPlaybackEnded: Bool
	let doubleTapLikePulse: PortraitDoubleTapPulse?
	@Binding var danmakuPanelPresented: Bool
	@Binding var subtitlePanelPresented: Bool
	@Binding var showSponsorBlock: Bool
	@Binding var isDraggingHairlineBar: Bool
	let onOpenComments: (() -> Void)?
	let sceneActive: Bool
	let displayScale: CGFloat
	let highEnergyBarEnabled: Bool
	let speedCapsulePersistenceRaw: String
	let motion: AppMotionPreferences
	let appSceneID: UUID?
	let accent: UIColor
	@Binding var danmakuEnabled: Bool
	let effectiveLoadingDisplayMode: PlayerLoadingDisplayMode
	let sheets: PortraitChromeSheetCoordinator
	var onOpenDanmakuList: (() -> Void)? = nil
	var onOpenChapters: (() -> Void)? = nil

	private var context: PlayerPortraitFullscreenContext? {
		PlayerPortraitChromePolicy.matchedContext(
			player.portraitFullscreenContext,
			screenLease: screenLease
		)
	}

	private var hasDanmakuSupport: Bool {
		player.supportsDanmakuControls
			|| (player.mode == .offline && player.hasRegisteredOfflineDanmaku)
	}

	private var isPureView: Bool {
		PlayerPortraitChromePolicy.isPureViewActive(
			pureViewEnabled: player.portraitPureViewEnabled,
			isPlaybackUnavailable: isPlaybackUnavailable,
			isPlaybackEnded: isPlaybackEnded
		)
	}

	private var shouldFadeChromeForInteraction: Bool {
		isScrubbingOrFastForwarding || isDraggingHairlineBar || gestureDisplay.isSeeking
	}

	private var showsCenterPauseIndicator: Bool {
		isCurrentOwner
			&& !player.isPlaying
			&& !player.isBuffering
			&& !isPlaybackEnded
			&& !isPlaybackUnavailable
			&& !shouldFadeChromeForInteraction
			&& !DanmakuTapCoordinator.shared.hasActiveSelection
	}

	private var resolvedUpName: String? {
		context?.upName.portraitNonEmpty ?? player.nowPlayingMeta?.artist.portraitNonEmpty
	}

	private var resolvedTitle: String? {
		context?.title.portraitNonEmpty ?? player.nowPlayingMeta?.title.portraitNonEmpty
	}

	private var mountsInlineDanmakuComposer: Bool {
		isCurrentOwner
			&& context?.isInRouteImmersiveStage == true
			&& !player.isFullscreen
			&& player.mode.usesOnlineVODServices
			&& player.fullscreenDanmakuComposerPresented
	}

	private var canOpenDetails: Bool {
		(context?.hasExpandableDetails == true && context?.detailsRequest != nil)
			|| context?.onOpenDetailsSheet != nil
	}


	var showsSeekBar: Bool {
		let hasReadyMedia = player.currentURL != nil && player.duration > 0
		let showsLoadingSeekBar = effectiveLoadingDisplayMode == .seekBarCapsule
			&& (player.isBuffering || !player.hasRenderedFirstFrame)
		return !isPlaybackUnavailable
			&& !isPlaybackEnded
			&& !isPureView
			&& isCurrentOwner
			&& player.mode.isSeekable
			&& (hasReadyMedia || showsLoadingSeekBar)
	}

	var chromeContent: PortraitChromeLayoutView.Content {
		let mode: PortraitChromeLayout.Mode = isPureView ? .pure
			: (isPlaybackUnavailable || isPlaybackEnded ? .topOnly : .standard)
		var content = PortraitChromeLayoutView.Content(
			insets: chromeInsets, mode: mode, seekable: player.mode.isSeekable,
			interacting: shouldFadeChromeForInteraction, composing: mountsInlineDanmakuComposer,
			paused: showsCenterPauseIndicator, pulse: doubleTapLikePulse
		)
		if mode == .pure {
			content.trailing = [pureViewExitItem]
		} else {
			(content.leading, content.trailing) = topFeatherItems
		}
		if mode == .standard {
			content.metadata = bottomMetadata
			if let context, player.mode == .vod { content.rail = rightActionRail(context: context) }
			content.dock = bottomDanmakuDock
		}
		return content
	}

	var snapshot: PortraitChromeSheetCoordinator.Snapshot {
		PortraitChromeSheetCoordinator.Snapshot(
			owner: context?.ownerLease, aid: context?.aid, generation: player.loadGeneration,
			loggedIn: AuthManager.shared.isLoggedIn, title: resolvedTitle,
			hasQueue: player.hasDrawerQueue || player.activePlaylistQueue != nil,
			immersive: context?.isInRouteImmersiveStage == true, enabled: danmakuEnabled,
			session: AuthManager.shared.sessionGeneration)
	}

	var request: PortraitDetailsRequest? { context?.detailsRequest }

	func makeActionPanel(_ route: PortraitChromeSheetCoordinator.Route,
								 close: @escaping () -> Void) -> UIViewController? {
		let admit = admitPortraitAction
		let current = sheets.admission(for: route)
		guard current(), admit(), let context else { return nil }
		switch route {
		case .coin:
			return PortraitChromeSheetCoordinator.coinAlert(canGiveTwo: context.canGiveTwoCoins) { count in
				guard current() else { return }
				close()
				guard let count, admit(), count == 1 || context.canGiveTwoCoins else { return }
				sheets.giveCoin(count, context: context, admit: admit)
			}
		case .favorite:
			let model = VideoActionSheetFolders(folders: sheets.favoriteSheetFolders, selection: sheets.favoriteSheetInitialSelection,
												aid: context.aid)
			let page = VideoActionSheetFavoritesController(model: model)
			let navigation = UINavigationController(rootViewController: page)
			navigation.view.tintColor = AccentStore.shared.contentTint.map { UIColor($0) }
			page.update(reload: {
				guard current(), admit() else { return [] }
				return await sheets.reloadFolders(context: context, current: current, admit: admit)
			}, onConfirm: { selected in
				guard current(), admit(), let commit = context.onCommitFavoriteFolders else { return }
				sheets.run(.favorite, admit: admit) { await commit(selected) }
			}, dismiss: close)
			return navigation
		case .share:
			guard let payload = context.sharePayload else { return nil }
			let page = VideoShareStudioController(payload: payload)
			page.update(payload: payload, onShared: {
				guard current() else { return }
				sheets.recordShare(admit: admit, record: context.onRecordShare)
			}, onClose: close)
			return page
		case .playlist, .details:
			return nil
		}
	}

	var inputSession: PortraitChromeSheetCoordinator.Input {
		.init(player: player, lease: screenLease, current: isCurrentOwner,
			  immersive: context?.isInRouteImmersiveStage == true, mounted: mountsInlineDanmakuComposer,
			  panel: $danmakuPanelPresented, dragging: $isDraggingHairlineBar)
	}

	// MARK: - Zone 2: Top Feather Bar & Pure View Pill

	private var admitPortraitAction: @MainActor () -> Bool {
		let host = sheets.inputHostID
		let generation = player.loadGeneration
		let session = AuthManager.shared.sessionGeneration
		let aid = context?.aid
		return {
			guard AuthManager.shared.sessionGeneration == session, context?.aid == aid else { return false }
			guard let host, sheets.inputHostID == host, let screenLease, player.loadGeneration == generation,
				  player.isCurrentOwner(screenLease, in: appSceneID) else { return false }
			guard let presentationReceipt else { return !player.isFullscreen }
			guard let fullscreenHostIdentity, presentationReceipt.context.ownerLease == screenLease else { return false }
			return player.isCurrentPresentationReceipt(presentationReceipt, hostIdentity: fullscreenHostIdentity)
		}
	}

	private var pureViewExitItem: PlayerChromeItem {
		let admit = admitPortraitAction
		return .init(id: "player.portrait.exitPureView", label: String(localized: "Exit Pure View"), symbol: "eye.slash",
					 color: .white.withAlphaComponent(0.88), style: .pureView, canCollapse: false, action: .tap {
			guard admit() else { return }
			player.portraitPureViewEnabled = false
		})
	}

	private var topFeatherItems: ([PlayerChromeItem], [PlayerChromeItem]) {
		let admit = admitPortraitAction
		let back = PlayerChromeItem(id: "player.portrait.back", label: String(localized: "Back"),
									symbol: NavigationButtonStyle.back, style: .portraitBack, canCollapse: false, action: .tap {
			guard admit() else { return }
			if let back = context?.onBackToFeed { back() }
			else { player.requestFullscreenTransition(target: false, source: .button) }
		})
		var trailing = [PlayerChromeItem(id: "player.portrait.collapse", label: String(localized: "Switch to Standard View"),
										 symbol: "rectangle.topthird.inset.filled", title: String(localized: "Standard View"),
										 color: .white.withAlphaComponent(0.95), style: .portraitMode,
										 action: .tap {
			guard admit() else { return }
			collapseToStandardView()
		})]
		if player.hasDrawerQueue, let queue = player.activeDrawerQueue {
			let index = "\(queue.displayIndex)/\(queue.totalCount)"
			trailing.append(.init(id: "player.portrait.playlist", label: queue.isPlaylist ? String(localized: "Playlist") : String(localized: "Episodes"),
								  symbol: "list.bullet.rectangle", title: index, value: index, style: .portraitQueue, action: .tap {
				guard admit(), player.hasDrawerQueue, player.activeDrawerQueue != nil else { return }
				sheets.present(.playlist)
			}))
		}
		let chapters = player.videoChapters
		if !chapters.isEmpty, let onOpenChapters {
			let source = player.chapterSource
			let count = "\(chapters.count)"
			trailing.append(.init(
				id: "player.portrait.chapters",
				label: String(localized: "Chapters"),
				symbol: "list.bullet.indent",
				title: count,
				value: count,
				style: .portraitQueue,
				action: .tap {
					guard admit(), source == player.chapterSource, !player.videoChapters.isEmpty else { return }
					onOpenChapters()
				}
			))
		}
		return ([back], trailing)
	}

	private func collapseToStandardView() {
		if let collapse = context?.onCollapseToDetail {
			collapse()
		} else {
			player.requestFullscreenTransition(target: false, source: .button)
		}
	}

	var topMoreMenu: PlayerMoreControl {
		let admit = admitPortraitAction
		return PlayerMoreControl(
			player: player,
			screenLease: screenLease,
			presentationReceipt: presentationReceipt,
			fullscreenHostIdentity: fullscreenHostIdentity,
			portraitConfig: PlayerMorePortraitConfig(
				canOpenDetails: canOpenDetails,
				onSwitchToStandardView: { if admit() { collapseToStandardView() } },
				onOpenDetails: canOpenDetails ? { if admit() { openDetailsSheet() } } : nil
			),
			onOpenComments: onOpenComments.map { open in { if admit() { open() } } },
			triggerStyle: .portraitFeather,
			onDanmakuSettings: (hasDanmakuSupport && danmakuEnabled) ? {
				guard admit() else { return }
				danmakuPanelPresented = true
				player.setDanmakuSettingsHold(true)
			} : nil,
			onSubtitleSettings: {
				guard admit() else { return }
				subtitlePanelPresented = true
				player.setDanmakuSettingsHold(true)
			},
			onSponsorBlock: (player.mode.usesOnlineVODServices && SponsorBlockManager.shared.isEnabled) ? {
				guard admit() else { return }
				showSponsorBlock = true
			} : nil,
			onCast: player.mode != .offline ? {
				guard admit() else { return }
				PlayerCastingController.shared.presentPicker()
			} : nil,
			onDanmakuList: (hasDanmakuSupport && danmakuEnabled) ? onOpenDanmakuList.map { open in
				{ if admit() { open() } }
			} : nil,
			onOpenChapters: onOpenChapters.map { open in
				{ if admit() { open() } }
			}
		)
	}

	// MARK: - Zone 3: Bottom-Left Metadata + Lower-Right Action Rail

	private var bottomMetadata: PortraitMetadataView.Content {
		let admit = admitPortraitAction
		let author = context?.upMid ?? 0
		var data = PortraitMetadataView.Content(owner: resolvedUpName, avatar: context?.upAvatarURL.portraitNonEmpty ?? "",
												title: resolvedTitle, expanded: sheets.isTitleExpanded)
		data.badge = context?.summaryBadgeText?.portraitNonEmpty
		data.description = context?.descriptionPreview?.portraitNonEmpty
		data.stats = context?.statsSummary?.portraitNonEmpty
		if let tap = context?.onTapOwner {
			data.onOwner = { if admit(), context?.upMid == author { tap() } }
		}
		if let toggle = context?.onToggleFollow {
			data.reserveFollow = context?.isFollowing == nil && AuthManager.shared.isLoggedIn
				&& (author == 0 || String(author) != AuthManager.shared.dedeUserID)
			data.showFollow = context?.isFollowing == false
			if sheets.canStart(.follow) {
				data.onFollow = {
					guard admit(), context?.upMid == author, context?.isFollowing == false, sheets.canStart(.follow) else { return }
					sheets.run(.follow, admit: admit) {
						guard admit(), context?.upMid == author else { return }
						await toggle()
					}
				}
			}
		}
		if canOpenDetails {
			data.onDetails = { if admit() { openDetailsSheet() } }
			data.onTitle = data.onDetails
		} else {
			data.onTitle = {
				guard admit() else { return }
				sheets.isTitleExpanded.toggle()
			}
		}
		return data
	}

	private func rightActionRail(context: PlayerPortraitFullscreenContext) -> PortraitActionRailView.Content {
		let admit = admitPortraitAction
		let identity = PortraitActionRailView.Identity(owner: context.ownerLease, generation: player.loadGeneration,
													   aid: context.aid, session: AuthManager.shared.sessionGeneration)
		var data = PortraitActionRailView.Content(identity: identity, liked: context.isLiked, coined: context.isCoined,
			favorited: context.isFavorited, commentsClosed: context.commentsClosed, likes: context.likeCount,
			coins: context.coinCount, favorites: context.favoriteCount, comments: context.replyCount, shares: context.shareCount)
		if sheets.canStart(.like) {
			if let like = context.onToggleLike {
				data.onLike = {
					sheets.run(.like, admit: admit) { await like() }
				}
			}
			if let triple = context.onTripleCombo, sheets.canStart(.triple) {
				data.onTriple = {
					sheets.run(.triple, admit: admit) { _ = await triple() }
				}
			}
		}
		if sheets.canStart(.coin), context.onGiveCoin != nil {
			data.onCoin = {
				guard admit(), sheets.canStart(.coin) else { return }
				sheets.present(.coin)
			}
		}
		if sheets.canStart(.favorite), context.onRequestFavoriteSheet != nil {
			data.onFavorite = {
				sheets.openFavorite(context: context, admit: admit)
			}
		}
		if let onOpenComments { data.onComments = { if admit() { onOpenComments() } } }
		data.onShare = {
			guard admit() else { return }
			UIImpactFeedbackGenerator(style: .light).impactOccurred()
			if context.sharePayload != nil {
				sheets.present(.share)
			} else if let bvid = context.bvid.portraitNonEmpty, let url = URL(string: "https://www.bilibili.com/video/\(bvid)") {
				let source = SwiftPiliLinkActivityItemSource(url: url, title: resolvedTitle ?? "", uploader: resolvedUpName ?? "",
															 accent: accent)
				ActivitySharePresenter.present(items: [source]) { completed in
					guard completed else { return }
					sheets.recordShare(admit: admit, record: context.onRecordShare)
				}
			}
		}
		return data
	}

	private var bottomDanmakuDock: PortraitChromeLayoutView.Dock? {
		let online = player.mode.usesOnlineVODServices
		guard online || hasDanmakuSupport else { return nil }
		let admit = admitPortraitAction
		return .init(
			online: online, supportsToggle: hasDanmakuSupport, enabled: danmakuEnabled,
			loggedIn: AuthManager.shared.isLoggedIn, draft: sheets.draft.portraitNonEmpty,
			onCompose: {
				guard admit(), player.mode.usesOnlineVODServices else { return }
				if AuthManager.shared.isLoggedIn {
					if !danmakuEnabled { danmakuEnabled = true }
					player.fullscreenDanmakuComposerPresented = true
				} else if player.isFullscreen {
					player.requestLoginFromFullscreen(sceneID: appSceneID)
				} else {
					context?.onRequestLogin?()
				}
			},
			onToggle: {
				guard admit(), hasDanmakuSupport else { return }
				danmakuEnabled.toggle()
			}
		)
	}

	// MARK: - Actions & Enhancement Scope

	private func openDetailsSheet() {
		if context?.detailsRequest != nil {
			guard sheets.present(.details) else { return }
			context?.onOpenDetailsSheet?()
		} else if let onOpen = context?.onOpenDetailsSheet {
			onOpen()
		}
	}

}

@MainActor
@Observable
final class PortraitChromeSheetCoordinator {
	let seekSession = PortraitSeekSession()
	private(set) var inputHostID: UUID?
	private var detachedHostID: UUID?
	// Keep the last applied state across presenter replacement, not the last scheduled update.
	private var appliedSnapshot: Snapshot?

	func needsUpdate(_ snapshot: Snapshot, host: UUID) -> Bool {
		guard inputHostID == host else { return false }
		guard let appliedSnapshot else {
			self.appliedSnapshot = snapshot
			return false
		}
		return appliedSnapshot != snapshot
	}

	func applySnapshot(_ snapshot: Snapshot, host: UUID,
					   onInputChange: (Bool, Bool) -> Void) -> Snapshot? {
		guard inputHostID == host, let previous = appliedSnapshot, previous != snapshot else { return nil }
		appliedSnapshot = snapshot
		applyChange(from: previous, to: snapshot, onInputChange: onInputChange)
		return previous
	}

	func attachHost(_ id: UUID) {
		detachedHostID = nil
		inputHostID = id
	}

	func replaceWindowHost(_ id: UUID) {
		attachHost(id)
		resetVideoScope()
		dismiss(.playlist)
	}

	fileprivate func detachHost(_ id: UUID) {
		guard inputHostID == id else { return }
		inputHostID = nil
		detachedHostID = id
	}

	fileprivate func finishDetach(_ id: UUID, input: Input) {
		guard detachedHostID == id else { return }
		detachedHostID = nil
		disappear(input)
	}

	@MainActor
	struct Input {
		let player: PlayerViewModel
		let lease: PlayerOwnerLease?
		let current: Bool
		let immersive: Bool
		let mounted: Bool
		let panel: Binding<Bool>
		let dragging: Binding<Bool>

		var ownsPlayer: Bool {
			guard current, let lease else { return false }
			return player.isCurrentOwner(lease)
		}
	}

	var draft = ""
	var notice: DanmakuNotice?
	private(set) var sendGate = DanmakuComposerSendGate()
	private var sendID = 0

	func submit(_ input: Input) {
		let player = input.player
		guard input.ownsPlayer, input.immersive, player.mode.usesOnlineVODServices,
			  !player.isFullscreen, player.fullscreenDanmakuComposerPresented, !sendGate.isSending else { return }
		guard let text = sendGate.begin(draft: draft) else {
			dismissInput(input, clearDraft: true)
			return
		}
		let generation = player.loadGeneration
		let session = AuthManager.shared.sessionGeneration
		let id = sendID
		Task { [weak self] in
			guard self?.sendID == id else { return }
			defer { if self?.sendID == id { self?.sendGate.settle() } }
			guard input.ownsPlayer, player.loadGeneration == generation,
				  AuthManager.shared.sessionGeneration == session else { return }
			let message = await player.sendDanmaku(text: text)
			guard let self, sendID == id, input.ownsPlayer, player.loadGeneration == generation,
				  AuthManager.shared.sessionGeneration == session else { return }
			draft = message == nil ? "" : text
			guard !player.isFullscreen else { return }
			player.fullscreenDanmakuComposerPresented = false
			notice = DanmakuNotice(text: message ?? String(localized: "Danmaku sent"))
		}
	}

	func focusLost(_ input: Input) {
		guard input.immersive, !sendGate.isSending, input.player.fullscreenDanmakuComposerPresented else { return }
		dismissInput(input, clearDraft: false)
	}

	func dismissInput(_ input: Input, clearDraft: Bool) {
		if clearDraft && !sendGate.isSending { draft = "" }
		if input.ownsPlayer, !input.player.isFullscreen, input.player.fullscreenDanmakuComposerPresented {
			input.player.fullscreenDanmakuComposerPresented = false
		}
	}

	func resetInput() {
		sendID &+= 1
		sendGate.settle()
		draft = ""
		notice = nil
	}

	func disappear(_ input: Input) {
		input.dragging.wrappedValue = false
		if input.immersive {
			resetInput()
			dismissInput(input, clearDraft: true)
		} else {
			notice = nil
		}
	}

	var isTitleExpanded = false

	struct Snapshot: Equatable {
		let owner: PlayerOwnerLease?
		let aid: Int?
		let generation: Int
		let loggedIn: Bool
		let title: String?
		let hasQueue: Bool
		var immersive = false
		var enabled = false
		var session: UUID? = nil

		func exitedImmersion(since old: Self) -> Bool { old.immersive && !immersive }
		func disabledDanmaku(since old: Self) -> Bool { old.enabled && !enabled }
	}

	func applyChange(from old: Snapshot, to new: Snapshot, onInputChange: (Bool, Bool) -> Void) {
		let videoChanged = old.owner != new.owner || old.aid != new.aid || old.generation != new.generation
		let loginChanged = old.loggedIn != new.loggedIn || old.session != new.session
		if videoChanged || loginChanged {
			resetVideoScope()
			resetInput()
		} else if old.title != new.title {
			isTitleExpanded = false
		}
		if old.hasQueue && !new.hasQueue { dismiss(.playlist) }
		if videoChanged || loginChanged { onInputChange(videoChanged, loginChanged) }
	}

	@discardableResult
	func recordShare(admit: @escaping @MainActor () -> Bool,
					 record: (@MainActor () async -> Void)?) -> Task<Void, Never>? {
		guard let record, admit() else { return nil }
		return Task {
			guard admit() else { return }
			await record()
		}
	}

	enum Request { case follow, like, coin, favorite, triple }
	private var pending: [Request: UUID] = [:]
	private(set) var favoriteSheetFolders: [FavFolderListResult.FavFolder] = []
	private(set) var favoriteSheetInitialSelection: Set<Int> = []

	func canStart(_ request: Request) -> Bool {
		guard pending[request] == nil else { return false }
		switch request {
		case .follow: return true
		case .triple: return pending[.like] == nil && pending[.coin] == nil && pending[.favorite] == nil
		default: return pending[.triple] == nil
		}
	}

	@discardableResult
	func run(_ request: Request, admit: @escaping @MainActor () -> Bool,
			 operation: @escaping @MainActor () async -> Void) -> Task<Void, Never>? {
		guard canStart(request), admit() else { return nil }
		let id = UUID()
		pending[request] = id
		return Task { [weak self] in
			guard let self, pending[request] == id else { return }
			defer {
				if pending[request] == id { pending[request] = nil }
			}
			guard !Task.isCancelled, admit() else { return }
			await operation()
		}
	}

	func giveCoin(_ count: Int, context: PlayerPortraitFullscreenContext, admit: @escaping @MainActor () -> Bool) {
		guard let give = context.onGiveCoin else { return }
		run(.coin, admit: admit) {
			guard count == 1 || context.canGiveTwoCoins else { return }
			await give(count)
		}
	}

	func openFavorite(context: PlayerPortraitFullscreenContext, admit: @escaping @MainActor () -> Bool) {
		guard let fetch = context.onRequestFavoriteSheet else { return }
		let expected = revision
		run(.favorite, admit: admit) { [weak self] in
			if !context.isFavorited, let quick = context.onQuickFavoriteDefault, await quick() {
				UINotificationFeedbackGenerator().notificationOccurred(.success)
				return
			}
			let fetched = await fetch()
			guard let self, admit(), active == nil, revision == expected else { return }
			favoriteSheetFolders = fetched.map {
				.init(id: $0.id, title: $0.title, mediaCount: $0.mediaCount, favState: $0.attr)
			}
			favoriteSheetInitialSelection = Set(favoriteSheetFolders.filter(\.containsVideo).map(\.id))
			present(.favorite, ifUnchangedSince: expected)
		}
	}

	func reloadFolders(context: PlayerPortraitFullscreenContext, current: () -> Bool, admit: @MainActor () -> Bool) async -> [FavFolderListResult.FavFolder] {
		guard admit() else { return [] }
		if let requestFolders = context.onRequestFavoriteSheet {
			let fetched = await requestFolders()
			guard current(), admit() else { return [] }
			let mapped = fetched.map { folder in
				FavFolderListResult.FavFolder(
					id: folder.id,
					title: folder.title,
					mediaCount: folder.mediaCount,
					favState: folder.attr
				)
			}
			favoriteSheetFolders = mapped
			return mapped
		}
		let aid: Int? = context.aid
		if let aid, aid > 0,
		   let fetched = try? await VideoAPI.getFavFolders(aid: aid), current(), admit() {
			favoriteSheetFolders = fetched
			return fetched
		}
		return favoriteSheetFolders
	}

	enum Route { case playlist, details, coin, favorite, share }

	func admission(for route: Route) -> () -> Bool {
		let id = presentationID
		let host = inputHostID
		let generation = revision
		return { [weak self] in
			self?.inputHostID == host && self?.active == route && self?.presentationID == id && self?.revision == generation
		}
	}

	static func coinAlert(canGiveTwo: Bool = true, select: @escaping (Int?) -> Void) -> UIAlertController {
		let alert = UIAlertController(title: String(localized: "Coin this video"), message: nil, preferredStyle: .actionSheet)
		alert.addAction(UIAlertAction(title: String(localized: "Give 1 Coin"), style: .default) { _ in select(1) })
		if canGiveTwo {
			alert.addAction(UIAlertAction(title: String(localized: "Give 2 Coins"), style: .default) { _ in select(2) })
		}
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in select(nil) })
		return alert
	}

	private(set) var active: Route?
	private(set) var revision = 0
	// Unlike request revisions, this stays stable across a retained playlist's video changes.
	private(set) var presentationID = 0

	func closeAction(for route: Route) -> () -> Void {
		let id = presentationID
		let host = inputHostID
		return { [weak self] in
			guard let self, inputHostID == host, presentationID == id else { return }
			dismiss(route)
		}
	}

	@discardableResult
	func present(_ route: Route, ifUnchangedSince expected: Int? = nil) -> Bool {
		guard active == nil, expected == nil || expected == revision else { return false }
		revision += 1
		presentationID += 1
		active = route
		return true
	}

	func dismiss(_ route: Route) {
		if active == route { active = nil }
	}

	func resetVideoScope() {
		isTitleExpanded = false
		invalidatePendingRequests()
		favoriteSheetFolders = []
		favoriteSheetInitialSelection = []
		if let active, active != .playlist { dismiss(active) }
	}

	func binding(_ route: Route) -> Binding<Bool> {
		var id = presentationID
		let host = inputHostID
		return Binding(get: { self.inputHostID == host && self.active == route }, set: { presented in
			guard self.inputHostID == host else { return }
			if presented {
				if self.present(route) { id = self.presentationID }
			} else if id == self.presentationID {
				self.dismiss(route)
			}
		})
	}

	func invalidatePendingRequests() {
		revision += 1
		if !pending.isEmpty { pending.removeAll() }
	}
}

private typealias PortraitActionPanelFactory = @MainActor (PortraitChromeSheetCoordinator.Route, @escaping () -> Void) -> UIViewController?

@MainActor
final class PlayerPortraitChromeController: UIViewController, UIAdaptivePresentationControllerDelegate {
	struct Configuration {
		let player: PlayerViewModel
		let owner: String
		let isCurrentOwner: Bool
		let screenLease: PlayerOwnerLease?
		let presentationReceipt: PlayerPresentationReceipt?
		let fullscreenHostIdentity: UUID?
		let gestureDisplay: PlayerGestureDisplay
		let chromeInsets: PlayerChromeInsets
		let isScrubbingOrFastForwarding: Bool
		let isPlaybackUnavailable: Bool
		let isPlaybackEnded: Bool
		let doubleTapLikePulse: PortraitDoubleTapPulse?
		@Binding var danmakuPanelPresented: Bool
		@Binding var subtitlePanelPresented: Bool
		@Binding var showSponsorBlock: Bool
		@Binding var isDraggingHairlineBar: Bool
		var onOpenComments: (() -> Void)? = nil
		var onOpenDanmakuList: (() -> Void)? = nil
		var onOpenChapters: (() -> Void)? = nil
	}

	private lazy var nativeSheets = PortraitChromeSheetCoordinator()

	/// Reconfigure the same child when the parent's playback, bindings or environment change.
	func configure(_ configuration: Configuration, environment env: AppServiceEnvironment,
				   danmakuEnabled: Binding<Bool>, motion: AppMotionPreferences = .current) {
		let defaults = UserDefaults.standard
		let key = VideoEpisodeDrawerDisplayMode.storageKey
		let display = PlayerControlsDisplay(env, motion: motion)
		let currentWindow = chrome.window.map(ObjectIdentifier.init)
		if sheets != nil, configuredScene != display.sceneID ||
			(currentWindow != nil && attachedWindow != nil && attachedWindow != currentWindow) {
			replaceWindowHost()
		}
		configuredScene = display.sceneID
		attachedWindow = currentWindow
		chrome.onWindowAttached = { [weak self] window in
			guard let self else { return }
			let next = ObjectIdentifier(window)
			let changed = self.attachedWindow.map { $0 != next } ?? false
			self.attachedWindow = next
			guard changed else { return }
			self.replaceWindowHost()
			// Only the parent can supply the destination scene's environment.
			self.chrome.reset()
		}
		let inputs = PortraitChromeInputs(
			player: configuration.player, owner: configuration.owner, isCurrentOwner: configuration.isCurrentOwner,
			screenLease: configuration.screenLease,
			presentationReceipt: configuration.presentationReceipt, fullscreenHostIdentity: configuration.fullscreenHostIdentity,
			gestureDisplay: configuration.gestureDisplay, chromeInsets: configuration.chromeInsets,
			isScrubbingOrFastForwarding: configuration.isScrubbingOrFastForwarding,
			isPlaybackUnavailable: configuration.isPlaybackUnavailable, isPlaybackEnded: configuration.isPlaybackEnded,
			doubleTapLikePulse: configuration.doubleTapLikePulse, danmakuPanelPresented: configuration.$danmakuPanelPresented,
			subtitlePanelPresented: configuration.$subtitlePanelPresented, showSponsorBlock: configuration.$showSponsorBlock,
			isDraggingHairlineBar: configuration.$isDraggingHairlineBar, onOpenComments: configuration.onOpenComments,
			sceneActive: env.isSceneActive, displayScale: display.scale,
			highEnergyBarEnabled: PlayerPlaybackPreferences.highEnergyBarEnabled,
			speedCapsulePersistenceRaw: PlayerPlaybackPreferences.speedCapsulePersistence.rawValue,
			motion: display.motion, appSceneID: display.sceneID, accent: display.accent, danmakuEnabled: danmakuEnabled,
			effectiveLoadingDisplayMode: PlayerPlaybackPreferences.loadingDisplayMode, sheets: nativeSheets,
			onOpenDanmakuList: configuration.onOpenDanmakuList,
			onOpenChapters: configuration.onOpenChapters)
		let animated = !display.motion.reducesGeometry
		let enabled = PlayerPlaybackPreferences.aiVideoSummaryEnabled && display.enabled
		let displayMode = defaults.string(forKey: key).flatMap(VideoEpisodeDrawerDisplayMode.init(rawValue:)) ?? .list
		bind(inputs, reduceMotion: display.motion.reducesGeometry, enabled: display.enabled,
			 accent: display.accent) { host, request in
			let sheets = inputs.sheets
			let player = inputs.player
			let makeActionPanel: PortraitActionPanelFactory = inputs.makeActionPanel
			let route = sheets.active
			let id = sheets.presentationID
			let tint = AccentStore.shared.contentTint.map { UIColor($0) }
			host.update = { [weak host, hostID = host.hostID, player, request, sheets, makeActionPanel] in
				guard let host, host.hostID == hostID, sheets.active == route, sheets.presentationID == id else { return }
				host.sync(route: route, id: id, player: player, request: request, makeActionPanel: makeActionPanel) { controller, request, close in
					controller.applyHostEnvironment(.init(isActive: display.active))
					controller.update(request: request, summaryEnabled: enabled, mode: displayMode,
						style: env.colorScheme == .dark ? .dark : .light, tint: tint,
						accent: display.accent,
						border: env.resolve(AppStroke.cardBorder(for: env.colorScheme)),
						animated: animated, linkContext: env.contentLinkContext,
						openExternal: { env.openURL($0) }, onMode: { defaults.set($0.rawValue, forKey: key) },
						onClose: close)
				}
			}
			host.update?()
		}
	}

	func detach() {
		chrome.onWindowAttached = nil
		attachedWindow = nil
		configuredScene = nil
		update = nil
		endSession()
		hostID = UUID()
		sheets = nil
		retire(animated: false)
		chrome.reset()
		wasPure = nil
	}
	let chrome = PortraitChromeLayoutView()
	weak var sheets: PortraitChromeSheetCoordinator?
	private var observationID = 0

	// Invalidate both one-shot registrations when the parent replaces its inputs.
	@Observable fileprivate final class Revision { var value = 0 }
	private let revision = Revision()
	private var renderControls: (() -> Void)?
	private var renderSeek: (() -> Void)?

	private func bind(_ inputs: PortraitChromeInputs, reduceMotion: Bool, enabled: Bool, accent: UIColor,
					  panels: @escaping (PlayerPortraitChromeController, PortraitDetailsRequest?) -> Void) {
		if self.sheets !== inputs.sheets {
			inputs.sheets.attachHost(hostID)
			self.sheets = inputs.sheets
		}
		revision.value &+= 1
		let token = revision.value
		renderControls = { [weak self] in
			guard let self else { return }
			let (content, more, snapshot, input, request) = withObservationTracking {
				_ = self.revision.value
				_ = inputs.sheets.active
				_ = inputs.sheets.presentationID
				_ = inputs.sheets.notice
				_ = inputs.sheets.draft
				_ = inputs.sheets.sendGate.isSending
				let content = inputs.chromeContent
				return (content, content.mode == .pure ? nil : inputs.topMoreMenu,
						inputs.snapshot, inputs.inputSession, inputs.request)
			} onChange: { [weak self] in
				Task { @MainActor in
					guard let self, self.revision.value == token, self.sheets?.inputHostID == self.hostID else { return }
					self.renderControls?()
				}
			}
			self.chrome.setMoreMenu(more)
			self.chrome.configure(content, reduceMotion: reduceMotion)
			self.observe(snapshot, sheets: inputs.sheets, input: input)
			self.updateComposer(input: input, reduceMotion: reduceMotion)
			panels(self, request)
		}
		renderSeek = { [weak self] in
			guard let self else { return }
			let seek = withObservationTracking {
				_ = self.revision.value
				_ = inputs.sheets.seekSession.scrub.interactionID
				return inputs.showsSeekBar ? inputs.seekSurface : nil
			} onChange: { [weak self] in
				Task { @MainActor in
					guard let self, self.revision.value == token, self.sheets?.inputHostID == self.hostID else { return }
					self.renderSeek?()
				}
			}
			self.updateSeek(seek, enabled: enabled, accent: accent, reduceMotion: reduceMotion)
		}
		renderControls?()
		renderSeek?()
	}

	func observe(_ snapshot: PortraitChromeSheetCoordinator.Snapshot, sheets: PortraitChromeSheetCoordinator,
				 input: PortraitChromeSheetCoordinator.Input) {
		self.input = input
		observationID += 1
		let id = observationID
		guard sheets.needsUpdate(snapshot, host: hostID) else { return }
		// Publish only after the representable update, using the latest mounted host inputs.
		Task { @MainActor [weak self, weak sheets] in
			guard let self, let sheets, self.sheets === sheets, self.observationID == id,
				  sheets.inputHostID == self.hostID else { return }
			guard let previous = sheets.applySnapshot(snapshot, host: self.hostID, onInputChange: { video, login in
				if (video && input.immersive) || (login && input.mounted) {
					sheets.dismissInput(input, clearDraft: true)
				}
			}) else { return }
			let disabled = snapshot.disabledDanmaku(since: previous)
			if disabled {
				input.panel.wrappedValue = false
				if input.ownsPlayer { input.player.setDanmakuSettingsHold(false) }
			}
			if snapshot.exitedImmersion(since: previous) || (disabled && snapshot.immersive) {
				sheets.resetInput()
				sheets.dismissInput(input, clearDraft: true)
			}
		}
	}

	private var input: PortraitChromeSheetCoordinator.Input?
	private var hostID = UUID()
	private var configuredScene: UUID?
	private var attachedWindow: ObjectIdentifier?

	private func replaceWindowHost() {
		revision.value &+= 1
		renderControls = nil
		renderSeek = nil
		hostID = UUID()
		observationID &+= 1
		update = nil
		nativeSheets.replaceWindowHost(hostID)
		chrome.setMoreMenu(nil)
		retire(animated: false)
	}
	private var wasPure: Bool?

	private func updateSeek(_ seek: PortraitSeekSurface?, enabled: Bool, accent: UIColor, reduceMotion: Bool) {
		guard let sheets, sheets.inputHostID == hostID else { return }
		let animated = chrome.window != nil && !reduceMotion
		let pure = chrome.isPure
		chrome.setSeekBar(visible: seek != nil, source: seek?.source,
						  animated: animated && wasPure != nil && wasPure != pure) { bar in
			seek?.apply(to: bar, enabled: enabled, accent: accent)
		}
		wasPure = pure
	}

	private func updateComposer(input: PortraitChromeSheetCoordinator.Input, reduceMotion: Bool) {
		guard let sheets, sheets.inputHostID == hostID else { return }
		let animated = chrome.window != nil && !reduceMotion
		let current = { [weak self, weak sheets, hostID] in
			guard let self, let sheets else { return false }
			return self.sheets === sheets && sheets.inputHostID == hostID
		}
		chrome.setComposer(visible: input.mounted, animated: animated) { field in
			field.configure(draft: sheets.draft, isSending: sheets.sendGate.isSending,
							onEdit: { if current() { sheets.draft = $0 } },
							onSubmit: { if current() { sheets.submit(input) } },
							onClose: { if current() { sheets.dismissInput(input, clearDraft: true) } },
							onDismissKeepingDraft: { if current() { sheets.dismissInput(input, clearDraft: false) } },
							onFocusLost: { if current() { sheets.focusLost(input) } })
		}
		chrome.showNotice(sheets.notice) { expired in
			if current(), sheets.notice == expired { sheets.notice = nil }
		}
	}

	func endSession() {
		revision.value &+= 1
		renderControls = nil
		renderSeek = nil
		observationID &+= 1
		guard let input, let sheets, sheets.inputHostID == hostID else { return }
		sheets.detachHost(hostID)
		sheets.invalidatePendingRequests()
		self.input = nil
		Task { @MainActor [hostID] in
			sheets.finishDetach(hostID, input: input)
		}
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		if presentedViewController == nil, let input, let sheets, sheets.inputHostID == hostID {
			sheets.disappear(input)
		}
	}

	var update: (() -> Void)?
	private var panel: UIViewController?
	private var panelID: Int?
	private var modelID: ObjectIdentifier?
	private var coordinatorID: ObjectIdentifier?
	private var close: (() -> Void)?
	private var dismissing = false

	override func loadView() { view = chrome }

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		update?()
	}

	private func sync(route: PortraitChromeSheetCoordinator.Route?, id: Int, player: PlayerViewModel,
			  request: PortraitDetailsRequest?, makeActionPanel: PortraitActionPanelFactory,
			  configure: (PortraitFullscreenDetailsController, PortraitDetailsRequest, @escaping () -> Void) -> Void) {
		guard !dismissing, let sheets, sheets.inputHostID == hostID else { return }
		guard let route else {
			retire(animated: true)
			return
		}
		let action = sheets.closeAction(for: route)
		if route == .details && request == nil {
			retire(animated: true)
			Task { @MainActor in action() }
			return
		}
		let model = route == .details ? request.map { ObjectIdentifier($0.model) } : nil
		let coordinator = route == .details ? request.map { ObjectIdentifier($0.coordinator) } : nil
		if let panel {
			guard panelID == id, modelID == model, coordinatorID == coordinator else {
				retire(animated: true)
				return
			}
			if let details = panel as? PortraitFullscreenDetailsController, let request, let close {
				configure(details, request, close)
			}
			return
		}
		guard let window = viewIfLoaded?.window else { return }
		guard presentedViewController == nil else {
			Task { @MainActor in action() }
			return
		}
		let navigation: UIViewController
		if route == .details, let request {
			navigation = PortraitFullscreenDetailsController(request: request)
		} else if route == .playlist {
			navigation = PlayerDrawerNavigation.make(root: PlaylistDrawerController(player: player), overlay: false)
		} else if let page = makeActionPanel(route, action) {
			navigation = page
		} else {
			Task { @MainActor in action() }
			return
		}
		panel = navigation
		panelID = id
		modelID = model
		coordinatorID = coordinator
		let finish = { [weak self, weak navigation] in
			guard let navigation, self?.panel === navigation else { return }
			action()
		}
		close = finish
		if let alert = navigation as? UIAlertController {
			if let popover = alert.popoverPresentationController {
				if route == .coin, let button = chrome.visibleCoinButton {
					popover.sourceView = button
					popover.sourceRect = button.bounds
					popover.permittedArrowDirections = .any
				} else {
					popover.sourceView = chrome
					popover.sourceRect = CGRect(x: chrome.bounds.midX, y: chrome.bounds.midY, width: 1, height: 1)
					popover.permittedArrowDirections = []
				}
			}
			alert.presentationController?.delegate = self
			present(alert, animated: true)
			return
		}
		let regular = PageNavigationSheet.usesRegularSizing(
			width: window.traitCollection.horizontalSizeClass,
			supportsPadForm: DeviceCapability.supportsPadFormSheetPresentation)
		navigation.modalPresentationStyle = regular ? .formSheet : .pageSheet
		if let nav = navigation as? UINavigationController, route != .share {
			nav.configureReadingSheet()
		}
		if let sheet = navigation.sheetPresentationController {
			sheet.prefersGrabberVisible = true
			if !regular {
				switch route {
				case .share:
					sheet.detents = [.custom { $0.maximumDetentValue * 0.85 }, .large()]
				case .playlist, .details:
					sheet.detents = [.medium(), .large()]
				case .favorite:
					sheet.detents = [.medium()]
				case .coin: break
				}
				if route == .playlist || route == .details {
					sheet.largestUndimmedDetentIdentifier = nil
					sheet.prefersScrollingExpandsWhenScrolledToEdge = false
				}
			}
		}
		navigation.presentationController?.delegate = self
		if let details = navigation as? PortraitFullscreenDetailsController, let request {
			configure(details, request, finish)
		} else if route == .playlist {
			navigation.view.tintColor = .biliAccent
			((navigation as? UINavigationController)?.viewControllers.first as? PlaylistDrawerController)?.onClose = finish
		}
		present(navigation, animated: true)
	}

	func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
		guard presentationController.presentedViewController === panel else { return }
		close?()
		clearPanel()
	}

	func retire(animated: Bool) {
		guard let panel else { return }
		let presenter = panel.presentingViewController
		clearPanel()
		guard let presenter, presenter.presentedViewController === panel, !panel.isBeingDismissed else { return }
		dismissing = true
		presenter.dismiss(animated: animated) { [weak self] in
			self?.dismissing = false
			self?.update?()
		}
	}

	private func clearPanel() {
		let old = panel
		panel = nil
		close = nil
		old?.presentationController?.delegate = nil
		(old as? PortraitFullscreenDetailsController)?.tearDown()
		(old as? VideoShareStudioController)?.stop()
		let root = (old as? UINavigationController)?.viewControllers.first
		(root as? VideoActionSheetFavoritesController)?.tearDown()
		(root as? PlaylistDrawerController)?.detach()
	}
}

final class PortraitChromeEffectsView: UIView {
	private let shading = UIView()
	private let top = CAGradientLayer()
	private let bottom = PagerBackdropDecoration.bottomGradient()
	private let indicator = UIView()
	private let burst = UIImageView()
	private var insets = PlayerChromeInsets.zero
	private var pulse: PortraitDoubleTapPulse?
	private var playedID: UUID?
	private var reduceMotion = false

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		accessibilityElementsHidden = true
		clipsToBounds = true
		addSubview(shading)
		top.colors = [UIColor.black.withAlphaComponent(0.38).cgColor, UIColor.clear.cgColor]
		shading.layer.addSublayer(top)
		shading.layer.addSublayer(bottom)
		addSubview(indicator)
		indicator.bounds.size = CGSize(width: 64, height: 64)
		indicator.backgroundColor = .clear
		indicator.alpha = 0
		let backdrop = GlassBackdropSurface(frame: indicator.bounds)
		backdrop.overrideUserInterfaceStyle = .dark
		backdrop.apply(.init(
			shape: .capsule,
			interactive: false,
			reduceTransparency: UIAccessibility.isReduceTransparencyEnabled,
			fallbackBlur: .systemUltraThinMaterialDark,
			reducedBackground: UIColor.black.withAlphaComponent(0.68),
			fallbackBorderWidth: 0
		))
		indicator.addSubview(backdrop)
		let play = UIImageView(image: UIImage(
			systemName: "play.fill",
			withConfiguration: UIImage.SymbolConfiguration(pointSize: 28, weight: .semibold)
		))
		play.tintColor = .white
		play.contentMode = .center
		play.frame = CGRect(x: 2, y: 0, width: 64, height: 64)
		indicator.addSubview(play)
		addSubview(burst)
		burst.image = UIImage(systemName: ContentActionKind.like.symbol(active: true), withConfiguration: UIImage.SymbolConfiguration(pointSize: 56, weight: .bold))
		burst.sizeToFit()
		burst.layer.shadowOpacity = 0.45
		burst.layer.shadowRadius = 10
		burst.layer.shadowOffset = CGSize(width: 0, height: 4)
		burst.layer.opacity = 0
	}

	required init?(coder: NSCoder) { fatalError() }

	func configure(insets: PlayerChromeInsets, gradients: Bool, interacting: Bool, paused: Bool,
				   pulse: PortraitDoubleTapPulse?, reduceMotion: Bool) {
		self.insets = insets
		if self.pulse?.id != pulse?.id || self.reduceMotion != reduceMotion {
			burst.layer.removeAnimation(forKey: "like")
		}
		self.pulse = pulse
		self.reduceMotion = reduceMotion
		let alpha: CGFloat = gradients ? (interacting ? PlayerPortraitChromePolicy.interactionGradientOpacity : 1) : 0
		let pauseAlpha: CGFloat = paused ? 1 : 0
		if reduceMotion || window == nil {
			shading.layer.removeAllAnimations()
			indicator.layer.removeAllAnimations()
			shading.alpha = alpha
			indicator.alpha = pauseAlpha
			indicator.transform = .identity
		} else if shading.alpha != alpha || indicator.alpha != pauseAlpha {
			UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
				self.shading.alpha = alpha
				self.indicator.alpha = pauseAlpha
				self.indicator.transform = paused ? .identity : CGAffineTransform(scaleX: 0.84, y: 0.84)
			}
		}
		setNeedsLayout()
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		if window == nil {
			for view in [shading, indicator, burst] { view.layer.removeAllAnimations() }
		} else {
			setNeedsLayout()
		}
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		shading.frame = bounds
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		top.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(100, insets.top + 56))
		bottom.frame = PagerBackdropDecoration.bottomFrame(in: shading.bounds, safeBottom: insets.bottom)
		CATransaction.commit()
		indicator.center = CGPoint(x: bounds.midX, y: bounds.midY)
		guard let pulse, window != nil, bounds.width > 1, bounds.height > 1 else { return }
		burst.center = PlayerPortraitChromePolicy.clampedBurstPosition(pulse.location, in: bounds.size)
		guard pulse.id != playedID else { return }
		playedID = pulse.id
		burst.tintColor = .biliAccent
		let opacity = CAKeyframeAnimation(keyPath: "opacity")
		if reduceMotion {
			opacity.values = [0.95, 0.95]
			opacity.duration = 0.36
			burst.layer.add(opacity, forKey: "like")
			return
		}
		opacity.values = [0, 1, 1, 0]
		opacity.keyTimes = [0, 0.16, 0.43, 1]
		let scale = CAKeyframeAnimation(keyPath: "transform.scale")
		scale.values = [0.45, 1.22, 1.12, 1.24]
		scale.keyTimes = [0, 0.26, 0.43, 1]
		let rise = CAKeyframeAnimation(keyPath: "transform.translation.y")
		rise.values = [0, 0, -24]
		rise.keyTimes = [0, 0.43, 1]
		let group = CAAnimationGroup()
		group.duration = 0.6
		group.animations = [opacity, scale, rise]
		for animation in group.animations ?? [] { animation.duration = group.duration }
		burst.layer.add(group, forKey: "like")
	}
}

// MARK: - Zone 4: Edge-to-Edge Portrait Hairline Seek Bar

final class PortraitHairlineSeekBar: UIView {
	let track = CompactSeekBar()
	let preview = PlayerSeekPreviewView()
	private var previewOffset: CGFloat = 28

	struct Sampling {
		let generation: Int
		let live: String?
		let retain: Bool
		let allowed: Bool
		let interval: (CGFloat) -> TimeInterval?
		let position: (Bool) -> (Double, Double)
		var cancel: () -> Void = {}
		var refreshEnergy: (@MainActor (SeekStripRuntime, Bool) -> Void)? = nil
	}

	private let runtime = SeekStripRuntime()
	private var sampling: Sampling?
	private var base: CompactSeekBar.Configuration?
	private var sampledWidth: CGFloat?
	private var observing = false
	private(set) var energyUpdate: Task<Void, Never>?

	func update(_ config: CompactSeekBar.Configuration, sampling next: Sampling,
				animated: Bool = true, scrubAnimation: Animation? = nil) {
		if sampling?.generation != next.generation { runtime.retainSpeed(nil, allowed: false) }
		sampling = next
		base = config
		scheduleEnergyUpdate()
		render(scrubAnimation: animated ? scrubAnimation : nil)
	}

	private func render(scrubAnimation: Animation? = nil) {
		guard let sampling, var config = base else { return }
		sampledWidth = bounds.width
		let interval = window == nil ? nil : sampling.interval(bounds.width)
		runtime.sample(every: interval)
		runtime.retainSpeed(sampling.live, allowed: window != nil && sampling.retain)
		if window != nil && !observing && sampling.allowed && sampling.live == nil {
			observing = true
			withObservationTracking {
				_ = runtime.retainedSpeed
			} onChange: { [weak self] in
				Task { @MainActor in
					guard let self else { return }
					self.observing = false
					if self.window != nil { self.render() }
				}
			}
		}
		(config.progress, config.buffered) = sampling.position(interval != nil)
		config.speedText = sampling.allowed ? (sampling.live ?? runtime.retainedSpeed) : nil
		config.sampling = interval == nil ? nil : .init(runtime: runtime) { [weak self] in
			self?.sampling?.position(true)
		}
		configure(config, scrubAnimation: scrubAnimation)
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		guard window != nil else { stopSampling(); return }
		scheduleEnergyUpdate()
		render()
	}

	// Defer store writes until after updateUIView, independently of clock ticks.
	private func scheduleEnergyUpdate() {
		guard window != nil, energyUpdate == nil, sampling != nil else { return }
		energyUpdate = Task { @MainActor [weak self] in
			guard !Task.isCancelled, let self else { return }
			self.energyUpdate = nil
			guard self.window != nil, let config = self.base else { return }
			self.sampling?.refreshEnergy?(self.runtime, config.scrubbing)
		}
	}

	private func stopSampling() {
		energyUpdate?.cancel()
		energyUpdate = nil
		runtime.stop()
		sampling?.cancel()
	}

	func reset() {
		stopSampling()
		sampling = nil
		base = nil
		track.reset()
	}

	override init(frame: CGRect) {
		super.init(frame: frame)
		addSubview(track)
		preview.alpha = 0
		preview.isUserInteractionEnabled = false
		addSubview(preview)
	}

	required init?(coder: NSCoder) { return nil }

	func configure(_ config: CompactSeekBar.Configuration, animated: Bool = true,
				   scrubAnimation: Animation? = nil) {
		track.configure(config)
		isUserInteractionEnabled = track.isUserInteractionEnabled
		previewOffset = config.points.count >= 2 ? 34 : 28
		setNeedsLayout()
		let alpha: CGFloat = config.scrubbing ? 1 : 0
		guard preview.alpha != alpha else { return }
		if animated, let scrubAnimation {
			UIView.animate(scrubAnimation) { self.preview.alpha = alpha }
		} else {
			preview.layer.removeAllAnimations()
			UIView.performWithoutAnimation { self.preview.alpha = alpha }
		}
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		if sampledWidth != bounds.width { render() }
		track.frame = bounds
		guard preview.alpha > 0 else { return }
		let size = preview.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude))
		preview.frame = CGRect(x: bounds.midX - size.width / 2,
							   y: bounds.maxY - previewOffset - size.height,
							   width: size.width, height: size.height)
	}
}

@MainActor @Observable
final class PortraitSeekSession {
	private(set) var scrub = PlayerBarScrub()

	func update(_ fraction: Double, source: PlayerBarScrub.Source?, duration: Double,
				display: PlayerGestureDisplay) -> Bool {
		scrub.update(fraction, from: source, duration: duration, display: display)
	}

	func cancel(_ id: UUID, display: PlayerGestureDisplay) -> Bool {
		guard scrub.interactionID == id else { return false }
		_ = scrub.cancelObserved(id, display: display)
		return true
	}

	func finish(_ source: PlayerBarScrub.Source?, current: PlayerBarScrub.Source?,
				display: PlayerGestureDisplay, seek: (TimeInterval) -> Void) -> Bool {
		scrub.finish(from: source, current: current, display: display, seek: seek)
	}
}

@MainActor
private struct PortraitSeekSurface {
	let session: PortraitSeekSession
	let player: PlayerViewModel
	let source: PlayerBarScrub.Source?
	let gestureDisplay: PlayerGestureDisplay
	@Binding var isDraggingBar: Bool
	let chapters: [Double]
	let points: [CGFloat]
	let buffering: Bool
	let reduceMotion: Bool
	let sampling: PortraitHairlineSeekBar.Sampling
	let preview: PlayerScrubPreviewBubble?
	let scrubAnimation: Animation?

	func apply(to view: PortraitHairlineSeekBar, enabled: Bool, accent: UIColor) {
		var config = configuration(session)
		var sampling = self.sampling
		let observedID = session.scrub.interactionID
		sampling.cancel = {
			guard let observedID else { return }
			Task { @MainActor in
				if session.cancel(observedID, display: gestureDisplay) { isDraggingBar = false }
			}
		}
		config.enabled = config.enabled && enabled
		config.accent = accent
		if let p = preview {
			view.preview.configure(style: p.style, target: p.seekTime, duration: p.duration, title: p.title,
								   image: p.image, aspect: p.aspect, fullscreen: p.fullscreen,
								   speed: p.scrubSpeedMultiplier, accent: p.accent)
		}
		view.update(config, sampling: sampling, scrubAnimation: scrubAnimation)
	}


	private var currentSource: PlayerBarScrub.Source? {
		guard let source else { return nil }
		return .current(player: player, owner: source.owner)
	}

	private func configuration(_ session: PortraitSeekSession) -> CompactSeekBar.Configuration {
		CompactSeekBar.Configuration(
			duration: player.duration, reverseBuffered: player.reversePlayback != nil,
			chapters: chapters, points: points, scrubbing: preview != nil, prominent: false,
			buffering: buffering, style: .portrait, reduceMotion: reduceMotion,
			enabled: session.scrub.accepts(source, display: gestureDisplay),
			onScrub: { fraction in
				guard source == currentSource,
					  session.update(fraction, source: source, duration: player.duration, display: gestureDisplay) else { return }
				if !isDraggingBar { isDraggingBar = true }
			},
			onCommit: {
				if session.finish(source, current: currentSource, display: gestureDisplay, seek: player.commitBarSeek) {
					isDraggingBar = false
				}
			},
			onSpeed: { speed in
				guard source == currentSource, session.scrub.accepts(source, display: gestureDisplay) else { return }
				gestureDisplay.scrubSpeedMultiplier = speed
			},
			onTap: { fraction in
				guard let source, source == currentSource, !gestureDisplay.isSeeking, session.scrub.active == nil else { return }
				player.commitBarSeek(to: fraction * player.duration)
			},
			onCancel: {
				guard source == session.scrub.active, let id = session.scrub.interactionID else { return }
				if session.cancel(id, display: gestureDisplay) { isDraggingBar = false }
			}
		)
	}

}

private extension PortraitChromeInputs {
	var isOwner: Bool { isCurrentOwner && player.ownerKey == owner }

	var isActiveScrub: Bool {
		isDraggingHairlineBar || gestureDisplay.isSeeking
	}

	private var isLoadingTrack: Bool {
		player.isBuffering
			|| (effectiveLoadingDisplayMode == .seekBarCapsule && !player.hasRenderedFirstFrame)
	}

	private var effectiveSpeedCapsulePersistence: PlayerSpeedCapsulePersistence {
		PlayerSpeedCapsulePersistence(rawValue: speedCapsulePersistenceRaw) ?? .bufferingOrControlsOnly
	}

	private var isSpeedCapsuleAllowed: Bool {
		PlayerSeekStripPresentationPolicy.shouldExpandThumbSpeedCapsule(
			loadingDisplayMode: effectiveLoadingDisplayMode,
			persistence: effectiveSpeedCapsulePersistence,
			mode: player.mode,
			isCenterBufferingOverlayPresented: player.isCenterBufferingOverlayPresented,
			playbackEnded: player.playbackEnded,
			isLoadingOrBuffering: (player.isBuffering || !player.hasRenderedFirstFrame) && !player.playbackEnded,
			controlsOrScrubActive: isActiveScrub
		)
	}

	private var liveSpeedCapsuleText: String? {
		guard isSpeedCapsuleAllowed else { return nil }
		return PlayerSeekStripPresentationPolicy.liveThumbSpeedText(
			loadingDisplayMode: effectiveLoadingDisplayMode,
			persistence: effectiveSpeedCapsulePersistence,
			mode: player.mode,
			isCenterBufferingOverlayPresented: player.isCenterBufferingOverlayPresented,
			playbackEnded: player.playbackEnded,
			isLoadingOrBuffering: (player.isBuffering || !player.hasRenderedFirstFrame) && !player.playbackEnded,
			controlsOrScrubActive: isActiveScrub,
			networkSpeedBytesPerSecond: player.stats.networkSpeed
		)
	}


	private var scrubAnimation: Animation? {
		motion.animation(normal: .easeInOut(duration: 0.16))
	}

	var seekSurface: PortraitSeekSurface {
		trackStrip(
			chapterFractions: VideoChapter.tickFractions(for: player.videoChapters, duration: player.duration),
			highEnergyPoints: currentHighEnergyPoints
		)
	}

	private var highEnergyKey: PlayerHighEnergyStore.ContentKey? {
		guard highEnergyBarEnabled,
			  let cid = player.currentCid, cid > 0 else {
			return nil
		}
		switch player.mode {
		case .vod:
			guard let aid = player.currentAid, aid > 0 else { return nil }
			return PlayerHighEnergyStore.ContentKey(aid: aid, cid: cid)
		case .offline:
			return PlayerHighEnergyStore.ContentKey(aid: player.currentAid ?? 0, cid: cid)
		case .live:
			return nil
		}
	}

	private var currentHighEnergyPoints: [CGFloat] {
		guard highEnergyBarEnabled, let key = highEnergyKey else { return [] }
		return PlayerHighEnergyStore.shared.points(aid: key.aid, cid: key.cid)
	}


	private func trackStrip(
		chapterFractions: [Double],
		highEnergyPoints: [CGFloat]
	) -> PortraitSeekSurface {
		let source = scrubSource
		let active = sceneActive
		let scale = displayScale
		// Read observable clock eligibility even when UIKit has not measured the bar yet.
		let cadence = samplingCadence(sceneIsActive: active, displayScale: scale)
		let resting = projection(samplingClock: cadence(1) != nil)
		let generation = player.loadGeneration
		let allowed = isSpeedCapsuleAllowed
		let live = allowed ? liveSpeedCapsuleText : nil
		let enabled = highEnergyBarEnabled && isOwner
		let lease = player.currentOwnerLease
		let retain = effectiveLoadingDisplayMode == .seekBarCapsule && player.mode != .offline
		let sampling = PortraitHairlineSeekBar.Sampling(
			generation: generation, live: live,
			retain: retain,
			allowed: allowed, interval: cadence,
			position: { sampling in
				let value = sampling ? projection(samplingClock: true) : resting
				return (value.progress, value.buffered)
			}, refreshEnergy: { [player] runtime, seeking in
				let current = player.loadGeneration == generation && player.currentOwnerLease == lease
				runtime.refresh(player: player, source: source, energyEnabled: enabled && current,
								seeking: seeking, speed: live, allowed: retain)
			})
		return PortraitSeekSurface(session: sheets.seekSession, player: player, source: source,
								   gestureDisplay: gestureDisplay, isDraggingBar: $isDraggingHairlineBar,
								   chapters: chapterFractions, points: highEnergyPoints,
								   buffering: isLoadingTrack, reduceMotion: motion.reducesGeometry,
								   sampling: sampling,
								   preview: isActiveScrub ? scrubPreviewOverlay : nil,
								   scrubAnimation: scrubAnimation)
	}

	private var scrubPreviewOverlay: PlayerScrubPreviewBubble {
		PlayerScrubPreviewBubble(
			player: player, seekTime: gestureDisplay.seekValue,
			scrubSpeedMultiplier: gestureDisplay.scrubSpeedMultiplier, style: .portrait
		)
	}

	// MARK: - Scrubbing State & Projection

	private var scrubSource: PlayerBarScrub.Source? {
		isOwner ? .current(player: player, owner: owner) : nil
	}


	private struct Projection: Equatable {
		let progress: Double
		let buffered: Double
	}

	private func projection(samplingClock: Bool) -> Projection {
		guard isOwner, player.duration.isFinite, player.duration > 0 else {
			return Projection(progress: 0, buffered: 0)
		}
		let position = player.seekStripDisplayPosition(
			gestureDisplay: gestureDisplay,
			samplingClock: samplingClock
		)
		let end = player.seekStripBufferedEnd(samplingClock: samplingClock) ?? 0
		return Projection(progress: position / player.duration, buffered: end / player.duration)
	}

	private func samplingCadence(sceneIsActive: Bool, displayScale: CGFloat) -> (CGFloat) -> TimeInterval? {
		guard sceneIsActive, isOwner, player.mode.isSeekable, player.currentURL != nil,
			  player.duration.isFinite, player.duration > 0, displayScale.isFinite, displayScale > 0 else {
			return { _ in nil }
		}
		let seeking = gestureDisplay.isSeeking
		guard seeking || (player.canSampleSeekStripClock && player.playbackRate.isFinite && player.playbackRate > 0)
		else { return { _ in nil } }
		let duration = player.duration
		let rate = Double(player.playbackRate)
		let process = ProcessInfo.processInfo
		let conserve = process.isLowPowerModeEnabled
			|| process.thermalState == .serious
			|| process.thermalState == .critical
		let minInterval: TimeInterval = conserve ? 0.5 : (1.0 / 15)
		let capInterval: TimeInterval = conserve ? 0.5 : BufferedTimeUIProjection.defaultCadence
		return { width in
			guard width.isFinite, width > 0 else { return nil }
			if seeking { return BufferedTimeUIProjection.defaultCadence }
			let interval = duration / Double(width) / rate
			return min(max(interval, minInterval), capInterval)
		}
	}
}

private extension String {
	var portraitNonEmpty: String? {
		let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
		return trimmed.isEmpty ? nil : trimmed
	}
}
