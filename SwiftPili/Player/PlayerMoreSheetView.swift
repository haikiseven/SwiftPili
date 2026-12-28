import UIKit

// MARK: - Pure Policy & Menu Structure Types

struct PlayerMoreSheetContext: Equatable, Sendable {
	var mode: PlayerMode
	var isPortraitFullscreen: Bool = false
	var canOpenDetails: Bool = false
	var canOpenComments: Bool = false
	var canCreateGIF: Bool = false
	var canCaptureFrame: Bool = false
	var canMirror: Bool = false
	var canLoopSegment: Bool = false
	var canSaveLiveReplay: Bool = false
	var hasAvailableQualities: Bool = false
	var hasVideoChapters: Bool = false
	var showsAnimeOptions: Bool = false
	var hasDanmakuSettings: Bool = false
	var hasSponsorBlock: Bool = false
	var hasDanmakuList: Bool = false
	var isVideoEnhancementAllowed: Bool = false
	var isVideoEnhancementEligible: Bool = false
	var hasVideoEnhancementPresentation: Bool = true
	var isEqualizerAllowed: Bool = false
	var hasEqualizerPresentation: Bool = true
	var hasDownload: Bool = false
	var hasHideVideo: Bool = false
	var hasBlockOwner: Bool = false
	var hasReport: Bool = false
	var omitsExpandedToolbarDuplicates: Bool = false
}

enum PlayerMorePortraitShortcut: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
	case switchToStandardView
	case detailsAndEpisodes
	case comments
	case pureView

	var id: String { rawValue }
}

enum PlayerMoreTopAction: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
	case castToTV
	case download
	case createGIF
	case screenshot
	case saveLiveReplay

	var id: String { rawValue }
}

enum PlayerMorePlaybackItem: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
	case playbackSpeed
	case playbackOrder
	case audioBoost
	case resolution
	case subtitles
	case chapters
	case abLoop
	case displayAndAudio
	case danmakuSettings
	case danmakuList
	case sponsorBlock
	case sleepTimer

	var id: String { rawValue }
}

enum PlayerMoreDisplayAudioFeature: String, CaseIterable, Identifiable, Equatable, Sendable {
	case aspectMode
	case mirror
	case videoEnhancement
	case equalizer
	case dynamicVideoHaptics

	var id: String { rawValue }
}

enum PlayerMoreFeedbackItem: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
	case hideVideo
	case blockOwner
	case report

	var id: String { rawValue }
}

enum PlayerMoreSheetPolicy {
	static func playbackRates(canReverse: Bool, defaults: UserDefaults = .standard) -> [Float] {
		PlaybackRateOptions.rates(defaults: defaults).filter { $0 > 0 || (canReverse && $0 == -1) }
	}

	static func portraitShortcuts(for context: PlayerMoreSheetContext) -> [PlayerMorePortraitShortcut] {
		guard context.isPortraitFullscreen else { return context.canOpenComments ? [.comments] : [] }
		var items: [PlayerMorePortraitShortcut] = [.switchToStandardView]
		if context.canOpenDetails {
			items.append(.detailsAndEpisodes)
		}
		if context.canOpenComments { items.append(.comments) }
		items.append(.pureView)
		return items
	}

	static func topActions(for context: PlayerMoreSheetContext) -> [PlayerMoreTopAction] {
		var actions: [PlayerMoreTopAction] = []
		if context.mode != .offline, !context.omitsExpandedToolbarDuplicates {
			actions.append(.castToTV)
		}
		if context.hasDownload {
			actions.append(.download)
		}
		if context.canCreateGIF {
			actions.append(.createGIF)
		}
		if context.canCaptureFrame {
			actions.append(.screenshot)
		}
		if context.canSaveLiveReplay, context.mode == .live {
			actions.append(.saveLiveReplay)
		}
		return actions
	}

	static func playbackItems(for context: PlayerMoreSheetContext) -> [PlayerMorePlaybackItem] {
		var items: [PlayerMorePlaybackItem] = []
		if context.mode.supportsPlaybackRate {
			items.append(.playbackSpeed)
		}
		if context.mode != .live {
			items.append(.playbackOrder)
		}
		items.append(.audioBoost)
		if context.isPortraitFullscreen,
		   context.mode.usesOnlineVODServices,
		   context.hasAvailableQualities {
			items.append(.resolution)
		}
		if context.mode != .live, !context.omitsExpandedToolbarDuplicates {
			items.append(.subtitles)
		}
		if context.hasVideoChapters {
			items.append(.chapters)
		}
		if context.canLoopSegment, context.mode.isSeekable {
			items.append(.abLoop)
		}
		items.append(.displayAndAudio)
		if context.hasDanmakuSettings, !context.omitsExpandedToolbarDuplicates {
			items.append(.danmakuSettings)
		}
		if context.hasDanmakuList {
			items.append(.danmakuList)
		}
		if context.hasSponsorBlock, !context.omitsExpandedToolbarDuplicates {
			items.append(.sponsorBlock)
		}
		items.append(.sleepTimer)
		return items
	}

	static func displayAudioFeatures(for context: PlayerMoreSheetContext) -> [PlayerMoreDisplayAudioFeature] {
		var features: [PlayerMoreDisplayAudioFeature] = [.aspectMode]
		if context.canMirror {
			features.append(.mirror)
		}
		if context.isVideoEnhancementAllowed,
		   context.isVideoEnhancementEligible,
		   context.hasVideoEnhancementPresentation {
			features.append(.videoEnhancement)
		}
		if context.isEqualizerAllowed, context.hasEqualizerPresentation {
			features.append(.equalizer)
		}
		if context.mode != .live {
			features.append(.dynamicVideoHaptics)
		}
		return features
	}

	static func feedbackItems(for context: PlayerMoreSheetContext) -> [PlayerMoreFeedbackItem] {
		var items: [PlayerMoreFeedbackItem] = []
		if context.hasHideVideo {
			items.append(.hideVideo)
		}
		if context.hasBlockOwner {
			items.append(.blockOwner)
		}
		if context.hasReport {
			items.append(.report)
		}
		return items
	}

	static func sleepTimerOptions(for mode: PlayerMode) -> [PlayerSleepTimerOption] {
		PlayerSleepTimerOption.options(allowsEndOfVideo: mode != .live)
	}

	static func nextScaleMode(after current: VideoScaleMode) -> VideoScaleMode {
		let all = VideoScaleMode.allCases
		guard let index = all.firstIndex(of: current), !all.isEmpty else {
			return .fit
		}
		return all[(index + 1) % all.count]
	}

	static func shouldHoldControls(
		isMenuPresented: Bool = false,
		hasActiveOwnedSubSheet: Bool
	) -> Bool {
		isMenuPresented || hasActiveOwnedSubSheet
	}
}

// MARK: - Shared Presentation Models

struct PlayerMorePortraitConfig {
	let canOpenDetails: Bool
	let onSwitchToStandardView: () -> Void
	let onOpenDetails: (() -> Void)?
}

struct PlayerMoreGIFCreatorRequest: Identifiable {
	let id = UUID()
	let source: VideoGIFSource
	let initialTime: TimeInterval
	let totalDuration: TimeInterval
	let initialPreviewImage: UIImage?

	@MainActor
	static func capture(from player: PlayerViewModel) -> PlayerMoreGIFCreatorRequest? {
		guard let source = VideoGIFSource.fromCurrentPlayer(player) else { return nil }
		let currentTime = player.displayTime.isFinite ? max(0, player.displayTime) : 0
		let duration = player.duration.isFinite ? max(0, player.duration) : 0
		let preview = player.backend.currentAmbientSampleImage(
			targetSize: CGSize(width: 640, height: 360)
		)
		return PlayerMoreGIFCreatorRequest(
			source: source,
			initialTime: currentTime,
			totalDuration: duration,
			initialPreviewImage: preview
		)
	}
}

struct PlayerVideoEnhancementScope: Equatable {
	let screenLease: PlayerOwnerLease
	let receipt: PlayerPresentationReceipt?
	let hostIdentity: UUID?
	let surfaceLease: PlayerSurfaceLease?
	let source: DecoderRecoveryAdmission.Source?
	let loadGeneration: Int
	let backend: ObjectIdentifier
	let backendGeneration: UInt64
	let access: ExperimentalAccessReceipt
}

struct PlayerVideoEnhancementPresentation: Identifiable {
	let id = UUID()
	let scope: PlayerVideoEnhancementScope
}

// MARK: - Snapshot UIKit UIMenu Builder (Zero Live Observation Mutation While Open)

struct PlayerMoreMenuActions {
	var onSwitchToStandardView: (() -> Void)?
	var onOpenDetails: (() -> Void)?
	var onOpenComments: (() -> Void)?
	var onCast: (() -> Void)?
	var onDownload: (() -> Void)?
	var onCreateGIF: (() -> Void)?
	var onScreenshot: (() -> Void)?
	var onSaveLiveReplay: (() -> Void)?
	var onOpenSubtitleSettings: () -> Void
	var onOpenVideoEnhancement: () -> Void
	var onSelectEqualizerPreset: (String?) -> Void
	var onOpenEqualizer: () -> Void
	var onOpenDanmakuSettings: (() -> Void)?
	var onOpenSponsorBlock: (() -> Void)?
	var onOpenDanmakuList: (() -> Void)?
	var onOpenChapters: (() -> Void)?
	var onHideVideo: (() -> Void)?
	var onBlockOwner: (() -> Void)?
	var onReport: (() -> Void)?
}

@MainActor
enum PlayerMoreUIMenuBuilder {
	static func buildElements(
		player: PlayerViewModel,
		policyContext: PlayerMoreSheetContext,
		actionAdmission: @escaping @MainActor () -> Bool,
		actions: PlayerMoreMenuActions
	) -> [UIMenuElement] {
		var sections: [UIMenuElement] = []

		let portraitShortcuts = PlayerMoreSheetPolicy.portraitShortcuts(for: policyContext)
		if !portraitShortcuts.isEmpty {
			let children = portraitShortcuts.map {
				portraitShortcutAction($0, player: player, actionAdmission: actionAdmission, actions: actions)
			}
			sections.append(UIMenu(title: "", options: .displayInline, children: children))
		}

		let topActions = PlayerMoreSheetPolicy.topActions(for: policyContext)
		if topActions.count >= 2 {
			let children = topActions.map {
				topActionElement($0, actionAdmission: actionAdmission, actions: actions)
			}
			let topGroup = UIMenu(title: "", options: .displayInline, children: children)
			topGroup.preferredElementSize = .medium
			sections.append(topGroup)
		} else if let single = topActions.first {
			sections.append(
				UIMenu(
					title: "",
					options: .displayInline,
					children: [topActionElement(single, actionAdmission: actionAdmission, actions: actions)]
				)
			)
		}

		let playbackItems = PlayerMoreSheetPolicy.playbackItems(for: policyContext)
		if !playbackItems.isEmpty {
			let children = playbackItems.map {
				playbackElement(
					$0,
					player: player,
					policyContext: policyContext,
					actionAdmission: actionAdmission,
					actions: actions
				)
			}
			sections.append(UIMenu(title: "", options: .displayInline, children: children))
		}

		var bottomChildren: [UIMenuElement] = [
			UIAction(
				title: String(localized: "Playback Info"),
				image: UIImage(systemName: "info.circle"),
				state: player.showStats ? .on : .off
			) { _ in
				guard actionAdmission() else { return }
				player.showStats.toggle()
			}
		]

		let feedbackItems = PlayerMoreSheetPolicy.feedbackItems(for: policyContext)
		if feedbackItems.count == 1, let single = feedbackItems.first {
			bottomChildren.append(feedbackAction(single, actionAdmission: actionAdmission, actions: actions))
		} else if feedbackItems.count > 1 {
			let feedbackChildren = feedbackItems.map {
				feedbackAction($0, actionAdmission: actionAdmission, actions: actions)
			}
			bottomChildren.append(
				UIMenu(
					title: String(localized: "Feedback & Filter"),
					image: UIImage(systemName: "hand.raised"),
					children: feedbackChildren
				)
			)
		}

		sections.append(UIMenu(title: "", options: .displayInline, children: bottomChildren))
		return sections
	}

	// MARK: - Portrait Shortcuts

	private static func portraitShortcutAction(
		_ shortcut: PlayerMorePortraitShortcut,
		player: PlayerViewModel,
		actionAdmission: @escaping @MainActor () -> Bool,
		actions: PlayerMoreMenuActions
	) -> UIMenuElement {
		switch shortcut {
		case .switchToStandardView:
			return UIAction(
				title: String(localized: "Standard View"),
				image: UIImage(systemName: "rectangle.compress.vertical")
			) { _ in
				guard actionAdmission() else { return }
				actions.onSwitchToStandardView?()
			}

		case .detailsAndEpisodes:
			return UIAction(
				title: String(localized: "Details & Episodes"),
				image: UIImage(systemName: "list.bullet.below.rectangle")
			) { _ in
				guard actionAdmission() else { return }
				actions.onOpenDetails?()
			}

		case .comments:
			return UIAction(
				title: String(localized: "Comments"), image: UIImage(systemName: "text.bubble")
			) { _ in
				guard actionAdmission() else { return }
				actions.onOpenComments?()
			}

		case .pureView:
			return UIAction(
				title: String(localized: "Pure View"),
				image: UIImage(systemName: player.portraitPureViewEnabled ? "eye.slash.fill" : "eye.slash"),
				state: player.portraitPureViewEnabled ? .on : .off
			) { _ in
				guard actionAdmission() else { return }
				player.portraitPureViewEnabled.toggle()
			}
		}
	}

	// MARK: - Top Actions

	private static func topActionElement(
		_ action: PlayerMoreTopAction,
		actionAdmission: @escaping @MainActor () -> Bool,
		actions: PlayerMoreMenuActions
	) -> UIMenuElement {
		let isCasting = PlayerCastingController.shared.isActiveCasting
		switch action {
		case .castToTV:
			return UIAction(
				title: isCasting ? String(localized: "Casting") : String(localized: "Cast"),
				image: UIImage(systemName: isCasting ? "tv.fill" : "airplayvideo")
			) { _ in
				guard actionAdmission() else { return }
				actions.onCast?()
			}

		case .download:
			return UIAction(
				title: String(localized: "Download"),
				image: UIImage(systemName: "arrow.down.circle")
			) { _ in
				guard actionAdmission() else { return }
				actions.onDownload?()
			}

		case .createGIF:
			return UIAction(
				title: String(localized: "Create GIF"),
				image: UIImage(systemName: "photo.badge.plus")
			) { _ in
				guard actionAdmission() else { return }
				actions.onCreateGIF?()
			}

		case .screenshot:
			return UIAction(
				title: String(localized: "Screenshot"),
				image: UIImage(systemName: "camera")
			) { _ in
				guard actionAdmission() else { return }
				actions.onScreenshot?()
			}

		case .saveLiveReplay:
			return UIAction(
				title: String(localized: "Save Replay"),
				image: UIImage(systemName: "gobackward")
			) { _ in
				guard actionAdmission() else { return }
				actions.onSaveLiveReplay?()
			}
		}
	}

	// MARK: - Core Playback Elements

	private static func playbackElement(
		_ item: PlayerMorePlaybackItem,
		player: PlayerViewModel,
		policyContext: PlayerMoreSheetContext,
		actionAdmission: @escaping @MainActor () -> Bool,
		actions: PlayerMoreMenuActions
	) -> UIMenuElement {
		switch item {
		case .playbackSpeed:
			return speedMenu(player: player, actionAdmission: actionAdmission)

		case .playbackOrder:
			return playbackOrderMenu(player: player, actionAdmission: actionAdmission)

		case .audioBoost:
			return audioBoostMenu(player: player, actionAdmission: actionAdmission)

		case .resolution:
			return resolutionMenu(player: player, actionAdmission: actionAdmission)

		case .subtitles:
			return buildSubtitleSubmenu(
				player: player,
				actionAdmission: actionAdmission,
				onOpenSubtitleSettings: actions.onOpenSubtitleSettings
			)

		case .chapters:
			let source = player.chapterSource
			let chapters = player.videoChapters
			let active = VideoChapter.activeChapter(at: player.displayTime, in: chapters)
			if let onOpenChapters = actions.onOpenChapters {
				return UIAction(
					title: String(localized: "Chapters"),
					subtitle: active?.title ?? "\(chapters.count)",
					image: UIImage(systemName: "list.bullet.indent")
				) { _ in
					guard actionAdmission(), source == player.chapterSource, !player.videoChapters.isEmpty else { return }
					onOpenChapters()
				}
			}
			let activeID = active?.id
			let children = chapters.map { chapter in
				UIAction(
					title: "\(FormatUtils.duration(Int(chapter.from)))  \(chapter.title)",
					state: chapter.id == activeID ? .on : .off
				) { _ in
					guard actionAdmission(), source == player.chapterSource else { return }
					player.jumpToChapter(chapter)
				}
			}
			return UIMenu(
				title: String(localized: "Chapters"),
				subtitle: "\(chapters.count)",
				image: UIImage(systemName: "list.bullet.indent"),
				children: children
			)

		case .abLoop:
			return abLoopMenu(player: player, actionAdmission: actionAdmission)

		case .displayAndAudio:
			return buildDisplayAndAudioElement(
				player: player,
				policyContext: policyContext,
				actionAdmission: actionAdmission,
				actions: actions
			)

		case .danmakuSettings:
			return UIAction(
				title: String(localized: "Danmaku Settings…"),
				image: UIImage(systemName: "slider.horizontal.3")
			) { _ in
				guard actionAdmission() else { return }
				actions.onOpenDanmakuSettings?()
			}

		case .danmakuList:
			return UIAction(
				title: String(localized: "Danmaku List"),
				image: UIImage(systemName: "list.bullet.rectangle.portrait")
			) { _ in
				guard actionAdmission() else { return }
				actions.onOpenDanmakuList?()
			}

		case .sponsorBlock:
			return UIAction(
				title: String(localized: "SponsorBlock…"),
				image: UIImage(systemName: "shield.lefthalf.filled")
			) { _ in
				guard actionAdmission() else { return }
				actions.onOpenSponsorBlock?()
			}

		case .sleepTimer:
			return sleepMenu(player: player, actionAdmission: actionAdmission)
		}
	}

	static func abLoopMenu(player: PlayerViewModel, actionAdmission: @escaping @MainActor () -> Bool) -> UIMenuElement {
		let practice = player.practice
		let loop = practice.loop
		let subtitle: String? = loop.map { loop in
			let start = FormatUtils.duration(Int(loop.start))
			guard let end = loop.end else { return "A \(start)" }
			return "\(start) - \(FormatUtils.duration(Int(end)))"
		}
		let title: String = switch practice.nextLoopStep {
		case .setStart: String(localized: "Set Loop Start (A)")
		case .setEnd: String(localized: "Set Loop End (B)")
		case .clear: String(localized: "Clear A-B Loop")
		}
		var children: [UIMenuElement] = [
			UIAction(
				title: title,
				image: UIImage(systemName: practice.nextLoopStep == .clear ? "xmark.circle" : "flag"),
				attributes: practice.nextLoopStep == .clear ? .destructive : []
			) { _ in
				guard actionAdmission() else { return }
				player.advanceABLoop()
			},
		]
		if loop?.isComplete == false {
			children.append(UIAction(title: String(localized: "Cancel"), image: UIImage(systemName: "xmark")) { _ in
				guard actionAdmission() else { return }
				practice.clearLoop()
			})
		}
		return UIMenu(
			title: String(localized: "A-B Loop"),
			subtitle: subtitle,
			image: UIImage(systemName: "repeat.circle"),
			children: children
		)
	}

	/// "Remember for <creator/series>" actions, shown only when the subject is known.
	static func playbackMemoryMenu(player: PlayerViewModel,
								   actionAdmission: @escaping @MainActor () -> Bool) -> UIMenu? {
		let store = PlaybackMemoryStore.shared
		guard store.mode != .off, player.mode.usesOnlineVODServices, let subject = player.playbackMemorySubject else {
			return nil
		}
		let rate = player.playbackRate
		var children: [UIMenuElement] = []
		if rate > 0 {
			let quality = store.includesQuality ? player.currentQuality : nil
			let detail = [speedLabel(Double(rate)), quality.flatMap { PlayerViewModel.qualityMap[$0] }]
				.compactMap { $0 }.formatted(.list(type: .and))
			let remember = UIAction(
				title: String(localized: "Remember for \(subject.title)"),
				subtitle: detail,
				image: UIImage(systemName: "pin")
			) { _ in
				guard actionAdmission(), player.playbackMemorySubject == subject else { return }
				store.save(subject, speed: player.playbackRate, quality: quality)
				store.appliedKey = subject.key
				player.showNotice(String(localized: "Saved playback preference for \(subject.title)"))
			}
			children.append(remember)
		}
		if store.rule(for: subject) != nil {
			children.append(UIAction(title: String(localized: "Forget Saved Preference"),
									 image: UIImage(systemName: "pin.slash"), attributes: .destructive) { _ in
				guard actionAdmission() else { return }
				store.forget(subject)
				player.applyPlaybackMemory()
			})
		}
		return children.isEmpty ? nil : UIMenu(options: .displayInline, children: children)
	}

	static func speedLabel(_ rate: Double) -> String {
		String(format: "%.3g×", rate)
	}

	static func speedMenu(player: PlayerViewModel, showsCurrent: Bool = true,
						  actionAdmission: @escaping @MainActor () -> Bool) -> UIMenu {
		let current = Double(player.playbackRate)
		let rates = PlayerMoreSheetPolicy.playbackRates(canReverse: player.canReversePlayback)
		let children = rates.map { rate in
			let label = speedLabel(Double(rate))
			let reverse = rate == -1
			return UIAction(
				title: label,
				state: abs(current - Double(rate)) < 0.01 ? .on : .off
			) { _ in
				// A menu can outlive the current media or a change to the allowed range.
				guard actionAdmission(), player.mode.supportsPlaybackRate,
					  PlayerMoreSheetPolicy.playbackRates(canReverse: player.canReversePlayback).contains(rate)
				else { return }
				if reverse {
					player.setRate(-1)
				} else {
					player.setRate(rate, flushPipeline: true)
					player.noteUserChosenPlaybackRate(rate)
				}
			}
		}
		var elements: [UIMenuElement] = children
		if let memory = playbackMemoryMenu(player: player, actionAdmission: actionAdmission) {
			elements.append(memory)
		}
		return UIMenu(
			title: String(localized: "Speed"),
			subtitle: showsCurrent ? speedLabel(current) : nil,
			image: UIImage(systemName: "speedometer"),
			options: .singleSelection,
			children: elements
		)
	}

	static func playbackOrderMenu(player: PlayerViewModel,
								  actionAdmission: @escaping @MainActor () -> Bool) -> UIMenu {
		let current = player.playbackOrder
		let children = PlaybackOrder.allCases.map { order in
			UIAction(
				title: order.label,
				image: UIImage(systemName: order.icon),
				state: order == current ? .on : .off
			) { _ in
				guard actionAdmission(), player.mode != .live else { return }
				player.playbackOrder = order
			}
		}
		return UIMenu(
			title: String(localized: "When Playback Ends"),
			subtitle: current.label,
			image: UIImage(systemName: current.icon),
			options: .singleSelection,
			children: children
		)
	}

	static func audioBoostMenu(player: PlayerViewModel,
							   actionAdmission: @escaping @MainActor () -> Bool) -> UIMenu {
		let current = player.audioBoost
		let children = PlayerAudioBoost.allCases.map { level in
			UIAction(
				title: level.label,
				state: level == current ? .on : .off
			) { _ in
				guard actionAdmission() else { return }
				player.audioBoost = level
			}
		}
		return UIMenu(
			title: String(localized: "Volume Boost"),
			subtitle: current.label,
			image: UIImage(systemName: current.isBoosted ? "speaker.wave.3.fill" : "speaker.wave.2"),
			options: .singleSelection,
			children: children
		)
	}

	static func resolutionMenu(player: PlayerViewModel, showsCurrent: Bool = true,
							   actionAdmission: @escaping @MainActor () -> Bool) -> UIMenu {
		let currentLabel = PlayerViewModel.qualityMap[player.currentQuality] ?? "\(player.currentQuality)"
		let children = player.availableQualities.map { quality in
			UIAction(
				title: quality.desc,
				state: quality.id == player.currentQuality ? .on : .off
			) { _ in
				Task { @MainActor in
					guard actionAdmission() else { return }
					await player.switchQuality(quality.id)
				}
			}
		}
		return UIMenu(
			title: String(localized: "Resolution"),
			subtitle: showsCurrent ? currentLabel : nil,
			image: UIImage(systemName: "rectangle.on.rectangle"),
			options: .singleSelection,
			children: children
		)
	}

	static func sleepMenu(player: PlayerViewModel, actionAdmission: @escaping @MainActor () -> Bool) -> UIMenu {
		let children = PlayerMoreSheetPolicy.sleepTimerOptions(for: player.mode).map { option in
			UIAction(
				title: option.label,
				state: option == player.sleepTimerOption ? .on : .off
			) { _ in
				guard actionAdmission() else { return }
				player.setSleepTimer(option)
			}
		}
		return UIMenu(
			title: String(localized: "Sleep Timer"),
			subtitle: player.sleepTimerMenuBadge,
			image: UIImage(systemName: player.sleepTimerOption == .off ? "moon.zzz" : "moon.zzz.fill"),
			children: children
		)
	}

	static func buildSubtitleSubmenu(
		player: PlayerViewModel,
		actionAdmission: @escaping @MainActor () -> Bool,
		onOpenSubtitleSettings: @escaping () -> Void
	) -> UIMenu {
		var elements: [UIMenuElement] = [
			UIAction(
				title: String(localized: "Off"),
				state: !player.hasAnyActiveSubtitle ? .on : .off
			) { _ in
				guard actionAdmission() else { return }
				player.turnOffAllSubtitles()
			}
		]

		if !player.availableSubtitles.isEmpty {
			var cloudChildren: [UIMenuElement] = player.availableSubtitles.map { item in
				let isSelected = item.lan != nil
					&& (item.lan == player.activeSubtitleLan || item.lan == player.secondarySubtitleLan)
				return UIAction(
					title: item.menuDisplayTitle,
					state: isSelected ? .on : .off
				) { _ in
					guard actionAdmission() else { return }
					Task { await player.selectSubtitle(item) }
				}
			}

			if player.availableSubtitles.count >= 2 {
				var secondaryChildren: [UIMenuElement] = [
					UIAction(
						title: String(localized: "Off"),
						state: player.secondarySubtitleLan == nil ? .on : .off
					) { _ in
						guard actionAdmission() else { return }
						Task { await player.selectSecondarySubtitleTrack(id: nil) }
					}
				]
				for item in player.availableSubtitles {
					if let lan = item.lan, lan != player.activeSubtitleLan {
						secondaryChildren.append(
							UIAction(
								title: item.menuDisplayTitle,
								state: lan == player.secondarySubtitleLan ? .on : .off
							) { _ in
								guard actionAdmission() else { return }
								Task { await player.selectSecondarySubtitleTrack(id: lan) }
							}
						)
					}
				}
				cloudChildren.append(
					UIMenu(
						title: String(localized: "Secondary Subtitle (Bilingual)"),
						image: UIImage(systemName: "captions.bubble"),
						children: secondaryChildren
					)
				)
			}

			elements.append(
				UIMenu(
					title: String(localized: "Bilibili Cloud Subtitles"),
					options: .displayInline,
					children: cloudChildren
				)
			)
		}

		if !player.importedSubtitleTracks.isEmpty {
			let localChildren = player.importedSubtitleTracks.map { track in
				let isSelected = track.id == player.activeSubtitleLan || track.id == player.secondarySubtitleLan
				return UIAction(
					title: track.displayName,
					state: isSelected ? .on : .off
				) { _ in
					guard actionAdmission() else { return }
					Task { await player.selectPrimarySubtitleTrack(id: track.id) }
				}
			}
			elements.append(
				UIMenu(
					title: String(localized: "Local Subtitle File (.srt or .vtt)"),
					options: .displayInline,
					children: localChildren
				)
			)
		}

		var speechAndTranslate: [UIMenuElement] = []
		if (player.activeSubtitleLan != nil || player.isAutoTranslationEnabled),
		   player.supportsAutoSubtitleTranslation {
			let title = "\(String(localized: "Offline Translation")) (\(player.subtitleTranslationTargetLanguage.shortLabel))"
			speechAndTranslate.append(
				UIAction(
					title: title,
					image: UIImage(systemName: "translate"),
					state: player.isAutoTranslationEnabled ? .on : .off
				) { _ in
					guard actionAdmission() else { return }
					player.setAutoSubtitleTranslationEnabled(!player.isAutoTranslationEnabled)
				}
			)
		}

		if player.supportsSystemSpeechSubtitles {
			speechAndTranslate.append(
				UIAction(
					title: String(localized: "Live Speech"),
					image: UIImage(systemName: "waveform"),
					state: player.isSpeechSubtitleEnabled ? .on : .off
				) { _ in
					guard actionAdmission() else { return }
					player.setSystemSpeechSubtitlesEnabled(!player.isSpeechSubtitleEnabled)
				}
			)
		}

		if !speechAndTranslate.isEmpty {
			elements.append(UIMenu(title: "", options: .displayInline, children: speechAndTranslate))
		}

		elements.append(
			UIMenu(
				title: "",
				options: .displayInline,
				children: [
					UIAction(
						title: String(localized: "Subtitle Settings & Bilingual…"),
						image: UIImage(systemName: "slider.horizontal.3")
					) { _ in
						guard actionAdmission() else { return }
						onOpenSubtitleSettings()
					}
				]
			)
		)

		return UIMenu(
			title: String(localized: "Subtitles"),
			subtitle: player.activeSubtitleSummaryLabel,
			image: UIImage(systemName: player.hasAnyActiveSubtitle ? "captions.bubble.fill" : "captions.bubble"),
			children: elements
		)
	}

	private static func buildDisplayAndAudioElement(
		player: PlayerViewModel,
		policyContext: PlayerMoreSheetContext,
		actionAdmission: @escaping @MainActor () -> Bool,
		actions: PlayerMoreMenuActions
	) -> UIMenuElement {
		let features = PlayerMoreSheetPolicy.displayAudioFeatures(for: policyContext)
		let aspectChildren = VideoScaleMode.allCases.map { mode in
			UIAction(
				title: mode.label,
				state: mode == player.scaleMode ? .on : .off
			) { _ in
				guard actionAdmission() else { return }
				player.scaleMode = mode
			}
		}

		if features == [.aspectMode] {
			return UIMenu(
				title: String(localized: "Aspect Mode"),
				subtitle: player.scaleMode.label,
				image: UIImage(systemName: "aspectratio"),
				options: .singleSelection,
				children: aspectChildren
			)
		}

		var children: [UIMenuElement] = [
			UIMenu(
				title: String(localized: "Aspect Mode"),
				options: [.displayInline, .singleSelection],
				children: aspectChildren
			)
		]

		if features.contains(.mirror) {
			let mirrored = player.practice.isMirrored
			children.append(
				UIMenu(
					title: "",
					options: .displayInline,
					children: [
						UIAction(
							title: String(localized: "Mirror Video"),
							image: UIImage(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right"),
							state: mirrored ? .on : .off
						) { _ in
							guard actionAdmission() else { return }
							player.practice.setMirrored(!mirrored)
						},
					]
				)
			)
		}

		if features.contains(.videoEnhancement) {
			let unavailable = player.videoEnhancementUnavailableDisplayReason != nil
			let attrs: UIMenuElement.Attributes = unavailable ? [.disabled] : []
			let enhancementChildren: [UIMenuElement] = [
				UIAction(
					title: String(localized: "MetalFX Spatial"),
					image: UIImage(systemName: "wand.and.stars"),
					attributes: attrs,
					state: player.videoSuperResolutionMode == .metalFXSpatial ? .on : .off
				) { _ in
					guard actionAdmission(), !unavailable else { return }
					let next: VideoSuperResolutionMode = player.videoSuperResolutionMode == .metalFXSpatial ? .off : .metalFXSpatial
					player.setVideoSuperResolutionMode(next)
				},
				UIAction(
					title: String(localized: "Frame Interpolation"),
					image: UIImage(systemName: "film.stack"),
					attributes: attrs,
					state: player.videoFrameInterpolationEnabled ? .on : .off
				) { _ in
					guard actionAdmission(), !unavailable else { return }
					player.setVideoFrameInterpolationEnabled(!player.videoFrameInterpolationEnabled)
				},
				UIAction(
					title: String(localized: "Video Enhancement Settings…"),
					image: UIImage(systemName: "slider.horizontal.3"),
					attributes: attrs
				) { _ in
					guard actionAdmission(), !unavailable else { return }
					actions.onOpenVideoEnhancement()
				},
			]
			children.append(
				UIMenu(
					title: String(localized: "Video Enhancement"),
					options: .displayInline,
					children: enhancementChildren
				)
			)
		}

		if features.contains(.equalizer) {
			let eq = player.equalizerConfiguration
			var eqChildren: [UIMenuElement] = [
				UIAction(
					title: String(localized: "Off"),
					state: !eq.enabled ? .on : .off
				) { _ in
					guard actionAdmission() else { return }
					actions.onSelectEqualizerPreset(nil)
				}
			]
			for preset in PlayerEqualizerConfiguration.presets {
				eqChildren.append(
					UIAction(
						title: PlayerEqualizerDisplay.presetLabel(preset.id),
						state: (eq.enabled && eq.presetID == preset.id) ? .on : .off
					) { _ in
						guard actionAdmission() else { return }
						actions.onSelectEqualizerPreset(preset.id)
					}
				)
			}
			eqChildren.append(
				UIAction(
					title: String(localized: "Custom Equalizer…"),
					image: UIImage(systemName: "slider.vertical.3"),
					state: eq.enabled && eq.presetID == "custom" ? .on : .off
				) { _ in
					guard actionAdmission() else { return }
					actions.onOpenEqualizer()
				}
			)
			children.append(
				UIMenu(
					title: String(localized: "Equalizer"),
					options: .displayInline,
					children: eqChildren
				)
			)
		}

		if features.contains(.dynamicVideoHaptics) {
			let isOn = PlayerHapticsManager.shared.dynamicVideoHapticsEnabled
			children.append(
				UIMenu(
					title: "",
					options: .displayInline,
					children: [
						UIAction(
							title: String(localized: "Dynamic Video Haptics"),
							image: UIImage(systemName: "waveform.path"),
							state: isOn ? .on : .off
						) { _ in
							guard actionAdmission() else { return }
							let nextValue = !PlayerHapticsManager.shared.dynamicVideoHapticsEnabled
							PlayerPlaybackPreferences.dynamicVideoHapticsEnabled = nextValue
							PlayerHapticsManager.shared.dynamicVideoHapticsEnabled = nextValue
							PlayerHapticsManager.shared.syncPlaybackState(player: player)
						}
					]
				)
			)
		}

		return UIMenu(
			title: String(localized: "Display & Audio"),
			image: UIImage(systemName: "sparkles.tv"),
			children: children
		)
	}

	private static func feedbackAction(
		_ item: PlayerMoreFeedbackItem,
		actionAdmission: @escaping @MainActor () -> Bool,
		actions: PlayerMoreMenuActions
	) -> UIMenuElement {
		switch item {
		case .hideVideo:
			return UIAction(
				title: String(localized: "Locally Hide Video"),
				image: UIImage(systemName: "eye.slash")
			) { _ in
				guard actionAdmission() else { return }
				actions.onHideVideo?()
			}

		case .blockOwner:
			return UIAction(
				title: String(localized: "Locally Block UP"),
				image: UIImage(systemName: "person.slash")
			) { _ in
				guard actionAdmission() else { return }
				actions.onBlockOwner?()
			}

		case .report:
			return UIAction(
				title: String(localized: "Report"),
				image: UIImage(systemName: "exclamationmark.triangle"),
				attributes: .destructive
			) { _ in
				guard actionAdmission() else { return }
				actions.onReport?()
			}
		}
	}
}
