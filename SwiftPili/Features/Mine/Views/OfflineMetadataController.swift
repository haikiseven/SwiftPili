import UIKit

struct OfflineDiscoveryItem: Equatable, Sendable {
	let id: String
	let title: String
	let subtitle: String
	let durationSeconds: Int
	let fileSizeBytes: Int64
	let coverURL: String
	var quality: String = ""
	var progress: Double?
}

@MainActor
struct OfflineMetadata {
	let title: String
	let ownerName: String
	let qualityLabel: String
	let fileSizeBytes: Int64
	var isBangumi = false
	var isSplit = false
	var ownerAvatarURL: String? = nil
	var ownerMid: Int? = nil
	var codecs: String = ""
	var videoWidth: Int? = nil
	var videoHeight: Int? = nil
	var addedAt: Date? = nil
	var bvid: String = ""
	var partTitle: String? = nil
	var seasonTitle: String? = nil
	var hasOfflineDanmaku = false
	var hasOfflineSubtitles = false
	var onOpenOwner: (() -> Void)? = nil
	var onOpenOriginal: (() -> Void)?
	var canExport = false
	var onExport: (() -> Void)?
	var sleepTimerOption: PlayerSleepTimerOption = .off
	var sleepTimerBadge: String?
	var onSelectSleepTimer: ((PlayerSleepTimerOption) -> Void)?
	var deleteAfterWatching = false
	var onToggleDeleteAfterWatching: (() -> Void)?
	var canDeleteLocal = false
	var onDeleteLocal: (() -> Void)? = nil
	var playlistQueue: PlaybackQueueContext?
	var isPlaying = false
	var orderOption: OfflinePlaylistOrderOption = .sequential
	var onSelectOrderOption: ((OfflinePlaylistOrderOption) -> Void)?
	var otherDownloads: [OfflineDiscoveryItem] = []
	var onSelectOtherDownload: ((String) -> Void)?

	var presentation: DetailStagePresentation?
	var onScroll: ((CGFloat) -> Void)?
	var onHeroHeight: ((CGFloat) -> Void)?
	var onOpenQueue: (() -> Void)?
	var onRedownload: (() -> Void)?
	var onOpenEpisodes: (() -> Void)?
	var chapters: [VideoChapter] = []
	var onSelectChapter: ((VideoChapter) -> Void)?
	var snapshot: OfflineDetailSnapshot?
	var localAvatarURL: URL?
	var currentCID = 0
	var downloadID = ""
	var columnLayout: VideoDetailColumnController.Layout?
	var relatedOnly = false

	var identityKey: String {
		if !downloadID.isEmpty { return downloadID }
		return "\(bvid)|\(currentCID)|\(title)|\(fileSizeBytes)|\(partTitle ?? "")"
	}
}

/// Equality here is limited to visible state. Callbacks are read from the current payload.
struct OfflineCreatorRow: Equatable {
	let identity: String
	let title: UIKitVideoTitleStatsCell.Model
	let columnWidth: CGFloat
	let ownerName: String
	let avatar: URL?
	let isBangumi: Bool
	let timer: PlayerSleepTimerOption
	let badge: String?
	let order: OfflinePlaylistOrderOption
	let deleteAfter: Bool
	let canExport: Bool
	let canDelete: Bool
	let hasOriginal: Bool
	let hasOwner: Bool
	let hasTimer: Bool
	let hasOrder: Bool
	let hasDeleteAfter: Bool
	let hasExport: Bool
	let hasDelete: Bool
	let canRedownload: Bool
	var hidesInlineActions: Bool = false
}

struct OfflineDetailActions {
	let configureCreator: (UIKitVideoCreatorActionsCell, OfflineCreatorRow) -> Void
	let onToggleDescription: () -> Void
	let onOpenEpisodes: (() -> Void)?
	var onSelectChapter: ((VideoChapter) -> Void)? = nil
	let onSelectDownload: ((String) -> Void)?
}

@MainActor
final class OfflineMetadataController: UIViewController {
	private let column = VideoDetailCollectionViewController()
	private var data: OfflineMetadata?
	private var lastWidth: CGFloat = 0
	private var scrollRevision = 0
	private(set) var isDetailsExpanded = false

	var collectionView: UICollectionView {
		loadViewIfNeeded()
		return column.collectionView
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		overrideUserInterfaceStyle = .dark
		view.backgroundColor = .clear
		addChild(column)
		column.view.frame = view.bounds
		column.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		view.addSubview(column.view)
		column.didMove(toParent: self)
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		guard view.bounds.width > 0, abs(lastWidth - view.bounds.width) > 0.5 else { return }
		render()
	}

	func update(_ next: OfflineMetadata) {
		loadViewIfNeeded()
		if let current = data, current.identityKey != next.identityKey {
			isDetailsExpanded = false
			scrollRevision &+= 1
		}
		if next.relatedOnly && next.otherDownloads.isEmpty {
			if collectionView.backgroundView == nil {
				let hint = UILabel()
				hint.text = String(localized: "No other downloaded videos")
				hint.font = .preferredFont(forTextStyle: .subheadline)
				hint.adjustsFontForContentSizeCategory = true
				hint.textColor = .secondaryLabel
				hint.textAlignment = .center
				hint.numberOfLines = 0
				collectionView.backgroundView = hint
			}
		} else if collectionView.backgroundView != nil {
			collectionView.backgroundView = nil
		}
		data = next
		render()
	}

	func applyGeometry(_ layout: VideoDetailColumnController.Layout) {
		data?.columnLayout = layout
		column.applyGeometry(topInset: layout.topInset, fadeTopInset: layout.fadeTopInset, animated: false)
	}

	func toggleDetailsExpanded(animated: Bool = false) {
		isDetailsExpanded.toggle()
		if animated { render() }
		else { UIView.performWithoutAnimation { render() } }
	}

	private func render() {
		guard let data else { return }
		lastWidth = view.bounds.width
		let layout = data.columnLayout
		let mode = data.relatedOnly ? nil : data.presentation
		let inset = layout?.horizontalInset ?? 16
		let snapshot = data.snapshot
		let description = snapshot?.desc ?? ""
		let tags = (snapshot?.tags ?? []).map {
			VideoTag(tagId: 0, tagName: $0, tagType: nil, musicId: nil, jumpUrl: nil)
		}
		let offline = OfflineDetailActions(
			configureCreator: { [weak self] cell, row in self?.configureCreator(cell, row: row) },
			onToggleDescription: { [weak self] in self?.toggleDetailsExpanded(animated: true) },
			onOpenEpisodes: data.onOpenEpisodes,
			onSelectChapter: data.onSelectChapter,
			onSelectDownload: data.onSelectOtherDownload
		)
		let payload = UIKitVideoDetailHeaderPayload(
			info: nil, cid: data.currentCID, staff: [], desc: description, descLinks: [:],
			musicTags: [], normalTags: tags, canChooseTwoCoins: false, offline: offline
		)
		let rows = data.relatedOnly ? [] : headerRows(for: data, description: description, tags: tags, inset: inset)
		let gap = data.relatedOnly ? 0 : DetailPlayerGeometry.contentTopGap
		column.update(
			presentation: mode, onHeroHeight: { [weak self] in self?.data?.onHeroHeight?($0) },
			topInset: layout?.topInset ?? gap, fadeTopInset: layout?.fadeTopInset ?? gap,
			bottomSpacer: layout?.bottomSpacer ?? (VideoDetailLayoutMetrics.contentBottomPadding + view.safeAreaInsets.bottom),
			horizontalInset: inset, scrollToTopTrigger: scrollRevision,
			headerRows: rows, headerPayload: payload,
			relatedState: data.otherDownloads.isEmpty ? .empty : .offline(data.otherDownloads),
			coverPresentation: CoverPresentationStore.shared.presentation,
			onScrollOffset: { [weak self] in self?.data?.onScroll?($0) },
			onSelectVideo: nil, actions: nil
		)
	}

	private func headerRows(
		for data: OfflineMetadata, description: String, tags: [VideoTag], inset: CGFloat
	) -> [UIKitVideoDetailHeaderRow] {
		let hero = data.presentation == .hero
		let snapshot = data.snapshot
		let title = UIKitVideoTitleStatsCell.Model(
			title: data.title, canExpand: !data.title.isEmpty || !description.isEmpty || !tags.isEmpty,
			isExpanded: isDetailsExpanded,
			playsText: snapshot?.view.map { String(localized: "\(FormatUtils.viewCount($0)) plays") } ?? String(localized: "Offline"),
			danmakuText: snapshot?.danmaku.map { String(localized: "\(FormatUtils.viewCount($0)) danmaku") } ?? data.qualityLabel,
			onlineText: nil,
			timeAgoText: snapshot?.pubdate.map { FormatUtils.timeAgo(from: $0) } ?? "",
			aiSummarySectionCount: nil, horizontalInset: inset, showsTitle: !hero, isOffline: true
		)
		let row = OfflineCreatorRow(
			identity: data.identityKey, title: title, columnWidth: lastWidth,
			ownerName: data.ownerName, avatar: data.localAvatarURL, isBangumi: data.isBangumi,
			timer: data.sleepTimerOption, badge: data.sleepTimerBadge, order: data.orderOption,
			deleteAfter: data.deleteAfterWatching, canExport: data.canExport, canDelete: data.canDeleteLocal,
			hasOriginal: data.onOpenOriginal != nil, hasOwner: data.onOpenOwner != nil,
			hasTimer: data.onSelectSleepTimer != nil, hasOrder: data.onSelectOrderOption != nil,
			hasDeleteAfter: data.onToggleDeleteAfterWatching != nil, hasExport: data.onExport != nil,
			hasDelete: data.onDeleteLocal != nil, canRedownload: data.onRedownload != nil,
			hidesInlineActions: data.columnLayout?.usesCoverSideRail == true
		)
		var rows: [UIKitVideoDetailHeaderRow] = hero
			? [.offlineActions(row), .titleStats(title)] : [.titleStats(title), .offlineActions(row)]
		if isDetailsExpanded && ((!description.isEmpty && description != "-") || !tags.isEmpty) {
			rows.append(.description(
				descSignature: description, descLinks: [:], musicTags: [],
				tags: tags.map(UIKitVideoDetailHeaderRow.TagSignature.init), horizontalInset: inset
			))
		}
		if !data.chapters.isEmpty {
			rows.append(.chapters(data.chapters, horizontalInset: inset))
		}
		if let episodes = snapshot?.episodes, episodes.count > 1, data.onOpenEpisodes != nil {
			let current = episodes.firstIndex { $0.cid == data.currentCID || $0.downloadID == data.identityKey }
			let episode = current.map { episodes[$0] }
			rows.append(.partsBar(.init(
				iconName: "list.number",
				sectionTitle: data.seasonTitle ?? (data.isBangumi ? String(localized: "Episodes") : String(localized: "Parts")),
				progressBadge: current.map { "\($0 + 1)/\(episodes.count)" } ?? "\(episodes.count)",
				durationText: episode.flatMap { $0.durationSeconds > 0 ? FormatUtils.duration($0.durationSeconds) : nil },
				currentItemTitle: episode?.title ?? data.partTitle ?? data.title, horizontalInset: inset
			)))
		}
		return rows
	}

	func configureSideRail(_ rail: OfflineCoverActionRailView) {
		guard let data else {
			rail.reset()
			return
		}
		let prepared = preparedActionPayload(for: data)
		rail.configure(
			data: prepared.data,
			sleepMenu: prepared.sleep,
			orderMenu: prepared.order,
			moreMenu: prepared.more
		)
	}

	private func preparedActionPayload(for source: OfflineMetadata) -> (
		data: OfflineMetadata, sleep: UIMenu, order: UIMenu, more: UIMenu
	) {
		var data = source
		let key = data.identityKey
		if data.onToggleDeleteAfterWatching != nil {
			data.onToggleDeleteAfterWatching = { [weak self] in self?.current(key)?.onToggleDeleteAfterWatching?() }
		}
		if data.onOpenOriginal != nil {
			data.onOpenOriginal = { [weak self] in self?.current(key)?.onOpenOriginal?() }
		}
		if data.onOpenOwner != nil {
			data.onOpenOwner = { [weak self] in self?.current(key)?.onOpenOwner?() }
		}
		let timers = data.onSelectSleepTimer != nil ? PlayerMoreSheetPolicy.sleepTimerOptions(for: .offline) : []
		let sleep = UIMenu(title: String(localized: "Sleep Timer"), options: .singleSelection,
						   children: timers.map { option in
			UIAction(title: option.label, state: option == data.sleepTimerOption ? .on : .off) { [weak self] _ in
				self?.current(key)?.onSelectSleepTimer?(option)
			}
		})
		let modes = data.onSelectOrderOption != nil ? OfflinePlaylistOrderOption.allCases : []
		let order = UIMenu(title: String(localized: "Playback Order"), options: .singleSelection,
						   children: modes.map { option in
			UIAction(title: option.label, image: UIImage(systemName: option.systemImage),
					 state: option == data.orderOption ? .on : .off) { [weak self] _ in
				self?.current(key)?.onSelectOrderOption?(option)
			}
		})
		return (data, sleep, order, moreMenu(for: data))
	}

	private func configureCreator(_ cell: UIKitVideoCreatorActionsCell, row: OfflineCreatorRow) {
		guard let data, row.identity == data.identityKey else { return }
		let prepared = preparedActionPayload(for: data)
		cell.configureOffline(
			data: prepared.data, row: row, sleepMenu: prepared.sleep, orderMenu: prepared.order,
			moreMenu: prepared.more, hidesInlineActions: row.hidesInlineActions
		) { [weak self] in self?.toggleDetailsExpanded(animated: true) }
	}

	private func current(_ key: String) -> OfflineMetadata? {
		guard let data, data.identityKey == key else { return nil }
		return data
	}

	private func moreMenu(for data: OfflineMetadata) -> UIMenu {
		let key = data.identityKey
		var actions: [UIMenuElement] = []
		if data.onExport != nil {
			actions.append(UIAction(title: String(localized: "Export"), image: UIImage(systemName: "square.and.arrow.up"),
									attributes: data.canExport ? [] : .disabled) { [weak self] _ in
				guard let data = self?.current(key), data.canExport else { return }
				data.onExport?()
			})
		}
		actions.append(UIAction(title: String(localized: "File Details"), image: UIImage(systemName: "info.circle")) { [weak self] _ in
			guard let self, let data = current(key) else { return }
			let entries = buildSpecEntries(for: data)
			let alert = UIAlertController(title: String(localized: "File Details"),
										  message: entries.map { "\($0.0)  \($0.1)" }.joined(separator: "\n"),
										  preferredStyle: .alert)
			alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
			present(alert, animated: true)
		})
		if data.onRedownload != nil {
			actions.append(UIAction(title: String(localized: "Re-download"), image: UIImage(systemName: "arrow.down.circle")) { [weak self] _ in
				self?.current(key)?.onRedownload?()
			})
		}
		if data.onDeleteLocal != nil {
			actions.append(UIAction(title: String(localized: "Delete Local File"), image: UIImage(systemName: "trash"),
									attributes: data.canDeleteLocal ? .destructive : [.disabled, .destructive]) { [weak self] _ in
				self?.confirmDeleteLocal(key)
			})
		}
		return UIMenu(children: actions)
	}

	private func confirmDeleteLocal(_ key: String) {
		guard let data = current(key), data.canDeleteLocal else { return }
		let alert = UIAlertController(title: String(localized: "Delete Offline Video?"),
									  message: String(localized: "This local copy will be removed from your device."),
									  preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: String(localized: "Delete Local File"), style: .destructive) { [weak self] _ in
			guard let data = self?.current(key), data.canDeleteLocal else { return }
			data.onDeleteLocal?()
		})
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
		present(alert, animated: true)
	}

	func tearDown() {
		data = nil
		column.detach()
		guard column.isViewLoaded else { return }
		collectionView.delegate = nil
		collectionView.prefetchDataSource = nil
		collectionView.dataSource = nil
	}

	private func buildSpecEntries(for data: OfflineMetadata) -> [(String, String)] {
		var rows: [(String, String)] = []
		if let season = data.seasonTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !season.isEmpty {
			rows.append((String(localized: "Series"), season))
		}
		if let part = data.partTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !part.isEmpty, part != data.title {
			rows.append((String(localized: "Part"), part))
		}
		if let width = data.videoWidth, let height = data.videoHeight, width > 0, height > 0 {
			let text = data.qualityLabel.isEmpty ? "\(width) × \(height)" : "\(data.qualityLabel) (\(width) × \(height))"
			rows.append((String(localized: "Resolution"), text))
		} else if !data.qualityLabel.isEmpty {
			rows.append((String(localized: "Quality"), data.qualityLabel))
		}
		let codec = Self.displayCodec(data.codecs)
		if !codec.isEmpty {
			rows.append((String(localized: "Codec"), codec))
		}
		if data.fileSizeBytes > 0 {
			rows.append((String(localized: "File Size"), DownloadsView.byteString(data.fileSizeBytes)))
		}
		var extras: [String] = []
		if data.hasOfflineDanmaku { extras.append(String(localized: "Local Danmaku")) }
		if data.hasOfflineSubtitles { extras.append(String(localized: "Local Subtitles")) }
		if !extras.isEmpty {
			rows.append((String(localized: "Offline Tracks"), ListFormatter.localizedString(byJoining: extras)))
		}
		if let addedAt = data.addedAt {
			rows.append((String(localized: "Downloaded"), addedAt.formatted(date: .abbreviated, time: .shortened)))
		}
		if !data.bvid.isEmpty {
			rows.append(("BV", data.bvid))
		}
		return rows
	}

	private static func displayCodec(_ raw: String) -> String {
		let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { return "" }
		let lower = trimmed.lowercased()
		if lower.contains("av01") || lower.contains("av1") { return "AV1" }
		if lower.contains("hev") || lower.contains("hvc") || lower.contains("hevc") || lower.contains("h265") { return "HEVC" }
		if lower.contains("avc") || lower.contains("h264") { return "H.264" }
		return trimmed
	}
}
