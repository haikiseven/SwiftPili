import UIKit

enum UserSpaceSectionKey: Hashable, Sendable {
	case profileHeader, submissionFilter, dynamicFilter
	case shelfHeader(UserSpaceShelfKind)
	case shelfVideos, shelfMoments, shelfFavorites
	case videoGrid, posterGrid, dynamicWaterfall, favoriteList, footer
}

enum UserSpaceShelfKind: Hashable, Sendable { case submissions, moments, favorites }

enum UserSpaceCellKey: Hashable, Sendable {
	enum SkeletonKind: Hashable, Sendable { case video, poster, row, dynamic }
	case profileIdentity, profileBio, profileMetadata, profileStatsAndTabs
	case submissionFilter, dynamicFilter
	case shelfHeader(UserSpaceShelfKind)
	case video(String), dynamic(String)
	case bangumi(Int)
	case favoriteFolder(id: Int, showsDivider: Bool)
	case skeleton(SkeletonKind, Int)
	case paginationSpinner
	case feedback(UserSpaceFeedbackKind)
}

enum UserSpaceFeedbackKind: Hashable, Sendable {
	case homeFailed, homeEmpty, dynamicsFailed, dynamicsEmpty, dynamicsFilterEmpty
	case videosFailed, videosEmpty, videosSearchEmpty, articlesFailed, articlesEmpty
	case coinsEmpty, likesEmpty, favoritesFailed, favoritesEmpty, bangumiEmpty
}

enum UserSpaceVideoAction { case video(VideoRouteTarget?), article(Int) }

struct UserSpaceProfileState: Equatable {
	let mid: Int
	let name, face, officialTitle: String?
	let personalVerification: Bool?
	let liveRoomID: Int?
	let liveTitle: String?
	let showsControls, blocked, locallyBlocked, following, followingBusy, blockingBusy: Bool
	let bio: UIKitUserSpaceBioModel
	let metadata: UIKitUserSpaceMetadataModel?
	let stats: [Int?]
	let loadingStats: Bool
	let tabs: [UserSpaceTab]
}

@MainActor
struct UserSpaceFeedActions {
	let onInlineTitleChange: (Bool) -> Void
	let onSelectVideo: (VideoRouteTarget) -> Void
	let onNavigate: (Route) -> Void
	let onOpenURL: (URL) -> Void
	let onPreviewImages: (ImagePreviewItem) -> Void
	let onCommentDynamic: (DynamicFeedResult.DynamicItem) -> Void
	let onRepostDynamic: (DynamicFeedResult.DynamicItem) -> Void
	let onSelectDynamicFilter: (UserSpaceDynamicFilter) -> Void
	let isOwnProfile: Bool
	let interactionStore: MomentInteractionStore
	let onToggleFollow, onUnblock, onUnblockLocally, onOpenCollections: () -> Void
	var onOpenVideoSearch: () -> Void = {}
}

struct UserSpaceDynamicFingerprint: Equatable {
	let interaction: DynamicsItemFingerprint
	let summary: DynamicsWaterfallSummary

	@MainActor init(_ item: DynamicFeedResult.DynamicItem) {
		interaction = DynamicsItemFingerprint(item)
		summary = DynamicsWaterfallPrewarmCache.summary(for: item.payloadRevision)
			?? DynamicsWaterfallSummary.extract(from: item)
	}

	static func == (lhs: Self, rhs: Self) -> Bool {
		let a = lhs.summary, b = rhs.summary
		guard lhs.interaction == rhs.interaction, a.postID == b.postID,
			  a.coverURL == b.coverURL, a.coverAspectRatio == b.coverAspectRatio,
			  a.topBadge == b.topBadge, a.bottomDuration == b.bottomDuration,
			  a.repostHeader == b.repostHeader, a.headlineText == b.headlineText,
			  a.bodyText == b.bodyText, a.pollTitle == b.pollTitle,
			  a.authorName == b.authorName, a.authorFace == b.authorFace, a.authorMID == b.authorMID else {
			return false
		}
		switch (a.primaryTarget, b.primaryTarget) {
		case (.post, .post): return true
		case let (.video(x), .video(y)): return x == y
		case let (.article(x), .article(y)), let (.liveRoom(x), .liveRoom(y)): return x == y
		case let (.url(x), .url(y)): return x == y
		default: return false
		}
	}
}

struct UserSpaceFeedTrigger: Equatable {
	let profile: UserSpaceProfileState
	let identity: UserSpaceViewModel.LoadIdentity
	let theme: AccentTheme?
	let scope: AccentScope
	let generation: UInt64
	let collectionCount, submissionCount, favoriteCount: Int
	let videoOrder: UserSpaceVideoOrder
	let submittedQuery: String
	let selectedTab: UserSpaceTab
	let showsArticles: Bool
	let dynamicFilter: UserSpaceDynamicFilter
	let dynamicFingerprints: [UserSpaceDynamicFingerprint]
	let videoRevision, articleRevision, coinRevision, likeRevision: UInt64
	let bangumiRevision, favoriteRevision, dynamicRevision: UInt64
	let loadingMask: Int
	let coverPresentation: CoverPresentation

	private struct DynamicFingerprintCacheKey: Equatable {
		let owner: ObjectIdentifier
		let tab: UserSpaceTab
		let revision: UInt64
		let count: Int
	}

	@MainActor private static var cachedDynamicsKey: DynamicFingerprintCacheKey?
	@MainActor private static var cachedDynamicsFingerprints: [UserSpaceDynamicFingerprint] = []
	@MainActor private static var memoryWarningInstalled = false

	@MainActor private static func installMemoryWarningObserverIfNeeded() {
		guard !memoryWarningInstalled else { return }
		memoryWarningInstalled = true
		NotificationCenter.default.addObserver(
			forName: UIApplication.didReceiveMemoryWarningNotification,
			object: nil,
			queue: .main
		) { _ in
			MainActor.assumeIsolated {
				cachedDynamicsKey = nil
				cachedDynamicsFingerprints = []
			}
		}
	}

	@MainActor
	init(
		identity: UserSpaceViewModel.LoadIdentity,
		viewModel: UserSpaceViewModel,
		profile: UserSpaceProfileState,
		coverPresentation: CoverPresentation
	) {
		Self.installMemoryWarningObserverIfNeeded()
		self.profile = profile
		self.identity = identity
		theme = AccentStore.shared.theme
		scope = AccentStore.shared.scope
		generation = viewModel.loadGeneration
		collectionCount = viewModel.userCollections.count
		submissionCount = viewModel.totalVideoCount ?? viewModel.userVideos.count
		favoriteCount = viewModel.userFavorites.count
		videoOrder = viewModel.videoOrder
		submittedQuery = viewModel.submittedVideoQuery
		selectedTab = viewModel.selectedTab
		showsArticles = viewModel.showsArticles
		dynamicFilter = viewModel.dynamicFilter
		// Only the Moments tab needs the full list. Home renders the first four posts.
		let limit = selectedTab == .dynamic ? viewModel.userDynamics.count : (selectedTab == .home ? 4 : 0)
		let cacheKey = DynamicFingerprintCacheKey(
			owner: ObjectIdentifier(viewModel),
			tab: selectedTab,
			revision: viewModel.dynamicRevision,
			count: min(limit, viewModel.userDynamics.count)
		)
		if Self.cachedDynamicsKey == cacheKey {
			dynamicFingerprints = Self.cachedDynamicsFingerprints
		} else {
			let built = viewModel.userDynamics.prefix(limit).map(UserSpaceDynamicFingerprint.init)
			Self.cachedDynamicsKey = cacheKey
			Self.cachedDynamicsFingerprints = built
			dynamicFingerprints = built
		}
		videoRevision = viewModel.videoRevision
		articleRevision = viewModel.articleRevision
		coinRevision = viewModel.coinRevision
		likeRevision = viewModel.likeRevision
		bangumiRevision = viewModel.bangumiRevision
		favoriteRevision = viewModel.favoriteRevision
		dynamicRevision = viewModel.dynamicRevision
		let flags = [
			viewModel.isLoadingVideos, viewModel.attemptedVideos, viewModel.videosLoadFailed, viewModel.videosHaveMore,
			viewModel.isLoadingArticles, viewModel.attemptedArticles, viewModel.articlesLoadFailed,
			viewModel.articlesHaveMore, viewModel.isLoadingDynamics, viewModel.attemptedDynamics,
			viewModel.dynamicsLoadFailed, viewModel.dynamicsHasMore, viewModel.isLoadingFavorites,
			viewModel.attemptedFavorites, viewModel.favoritesLoadFailed, viewModel.loadedCoins,
			viewModel.loadedLikes, viewModel.loadedBangumi
		]
		var mask = 0
		for (idx, flag) in flags.enumerated() where flag { mask |= (1 << idx) }
		loadingMask = mask
		self.coverPresentation = coverPresentation
	}

	func hasVideoEntriesDifference(from previous: Self?) -> Bool {
		guard let previous else { return true }
		return videoRevision != previous.videoRevision
			|| articleRevision != previous.articleRevision
			|| coinRevision != previous.coinRevision
			|| likeRevision != previous.likeRevision
			|| coverPresentation != previous.coverPresentation
	}

	func needsRefresh(_ key: UserSpaceCellKey, from old: Self, dynamicsChanged: Bool) -> Bool {
		switch key {
		case .profileIdentity: return profile != old.profile
		case .profileBio: return profile.bio != old.profile.bio
		case .profileMetadata: return profile.metadata != old.profile.metadata
		case .profileStatsAndTabs:
			return profile.stats != old.profile.stats || profile.loadingStats != old.profile.loadingStats
				|| profile.tabs != old.profile.tabs || selectedTab != old.selectedTab
		case .submissionFilter:
			return showsArticles != old.showsArticles || videoOrder != old.videoOrder
				|| submittedQuery != old.submittedQuery || collectionCount != old.collectionCount
				|| generation != old.generation
		case .dynamicFilter: return dynamicFilter != old.dynamicFilter
		case .shelfHeader: return submissionCount != old.submissionCount || favoriteCount != old.favoriteCount
		case .video:
			// Pagination appends new items (configured fresh by diffable data source);
			// only refresh existing items when layout presentation or query/sort/generation changed.
			return coverPresentation != old.coverPresentation
				|| videoOrder != old.videoOrder
				|| submittedQuery != old.submittedQuery
				|| showsArticles != old.showsArticles
				|| generation != old.generation
				|| coinRevision != old.coinRevision
				|| likeRevision != old.likeRevision
		case .dynamic: return dynamicsChanged
		case .bangumi:
			return generation != old.generation || coverPresentation != old.coverPresentation
		case .favoriteFolder:
			return favoriteRevision != old.favoriteRevision || generation != old.generation
				|| coverPresentation != old.coverPresentation
		case .feedback: return loadingMask != old.loadingMask
		case .skeleton: return coverPresentation != old.coverPresentation
		case .paginationSpinner: return false
		}
	}

	func dynamicsChanged(from old: Self) -> Bool {
		dynamicRevision != old.dynamicRevision || dynamicFilter != old.dynamicFilter
			|| dynamicFingerprints != old.dynamicFingerprints
	}

	@MainActor
	func buildSections(
		viewModel: UserSpaceViewModel, videoCols: Int, posterCols: Int
	) -> [(UserSpaceSectionKey, [UserSpaceCellKey])] {
		if viewModel.selectedTab == .home { return buildHomeSections(viewModel: viewModel, videoCols: videoCols) }
		var result: [(UserSpaceSectionKey, [UserSpaceCellKey])] = []
		if viewModel.selectedTab == .video {
			result.append((.submissionFilter, [.submissionFilter]))
		} else if viewModel.selectedTab == .dynamic, !viewModel.userDynamics.isEmpty {
			result.append((.dynamicFilter, [.dynamicFilter]))
		}
		let spec = currentTabSpec(viewModel: viewModel, videoCols: videoCols, posterCols: posterCols)
		if !spec.keys.isEmpty {
			result.append((spec.section, spec.keys))
			if spec.allowsSpinner && spec.isLoading { result.append((.footer, [.paginationSpinner])) }
		} else if !spec.attempted || spec.isLoading {
			result.append((spec.section, spec.skeletonKeys))
		} else {
			result.append((.footer, [.feedback(spec.failed ? spec.failedKind : spec.emptyKind)]))
		}
		return result
	}

	@MainActor
	private func buildHomeSections(
		viewModel: UserSpaceViewModel, videoCols: Int
	) -> [(UserSpaceSectionKey, [UserSpaceCellKey])] {
		var list: [(UserSpaceSectionKey, [UserSpaceCellKey])] = []
		if !viewModel.userVideos.isEmpty {
			list.append((.shelfHeader(.submissions), [.shelfHeader(.submissions)]))
			let items = viewModel.userVideos.prefix(max(4, videoCols * 2)).map { UserSpaceCellKey.video("v:\($0.aid)") }
			list.append((.shelfVideos, items))
		}
		if !viewModel.userDynamics.isEmpty {
			list.append((.shelfHeader(.moments), [.shelfHeader(.moments)]))
			let items = dynamicFingerprints.map { UserSpaceCellKey.dynamic($0.interaction.stableID) }
			list.append((.shelfMoments, items))
		}
		if !viewModel.userFavorites.isEmpty {
			list.append((.shelfHeader(.favorites), [.shelfHeader(.favorites)]))
			let items = viewModel.userFavorites.prefix(2)
				.map { UserSpaceCellKey.favoriteFolder(id: $0.id, showsDivider: false) }
			list.append((.shelfFavorites, items))
		}
		guard list.isEmpty else { return list }
		let loading = !viewModel.attemptedVideos || !viewModel.attemptedDynamics || !viewModel.attemptedFavorites
			|| viewModel.isLoadingVideos || viewModel.isLoadingDynamics || viewModel.isLoadingFavorites
		if loading { return [(.videoGrid, (0..<max(4, videoCols * 2)).map { .skeleton(.video, $0) })] }
		let kind: UserSpaceFeedbackKind =
			(viewModel.videosLoadFailed || viewModel.dynamicsLoadFailed) ? .homeFailed : .homeEmpty
		return [(.footer, [.feedback(kind)])]
	}

	private struct TabSpec {
		let section: UserSpaceSectionKey
		let keys, skeletonKeys: [UserSpaceCellKey]
		let isLoading, attempted: Bool
		var failed = false
		var allowsSpinner = false
		let failedKind, emptyKind: UserSpaceFeedbackKind
	}
	@MainActor
	private func currentTabSpec(viewModel: UserSpaceViewModel, videoCols: Int, posterCols: Int) -> TabSpec {
		let videoSk = (0..<max(6, videoCols * 2)).map { UserSpaceCellKey.skeleton(.video, $0) }
		switch viewModel.selectedTab {
		case .dynamic:
			let filtered = viewModel.filteredDynamics
			let isFilteredEmpty = viewModel.dynamicFilter != .all && filtered.isEmpty && !viewModel.userDynamics.isEmpty
			return TabSpec(
				section: .dynamicWaterfall, keys: filtered.map { .dynamic(DynamicsViewModel.stableItemID($0)) },
				skeletonKeys: (0..<6).map { .skeleton(.dynamic, $0) }, isLoading: viewModel.isLoadingDynamics,
				attempted: viewModel.attemptedDynamics, failed: viewModel.dynamicsLoadFailed, allowsSpinner: true,
				failedKind: .dynamicsFailed, emptyKind: isFilteredEmpty ? .dynamicsFilterEmpty : .dynamicsEmpty
			)
		case .video where viewModel.showsArticles:
			return TabSpec(
				section: .videoGrid, keys: viewModel.userArticles.map { .video("a:\($0.id)") },
				skeletonKeys: videoSk, isLoading: viewModel.isLoadingArticles, attempted: viewModel.attemptedArticles,
				failed: viewModel.articlesLoadFailed, allowsSpinner: true,
				failedKind: .articlesFailed, emptyKind: .articlesEmpty
			)
		case .video, .home:
			let isFilteredEmpty = viewModel.selectedTab == .video && !viewModel.submittedVideoQuery.isEmpty
			return TabSpec(
				section: .videoGrid, keys: viewModel.userVideos.map { .video("v:\($0.aid)") }, skeletonKeys: videoSk,
				isLoading: viewModel.isLoadingVideos, attempted: viewModel.attemptedVideos,
				failed: viewModel.videosLoadFailed, allowsSpinner: true,
				failedKind: .videosFailed, emptyKind: isFilteredEmpty ? .videosSearchEmpty : .videosEmpty
			)
		case .favorite:
			return TabSpec(
				section: .favoriteList, keys: viewModel.userFavorites.map { .favoriteFolder(id: $0.id, showsDivider: true) },
				skeletonKeys: (0..<3).map { .skeleton(.row, $0) }, isLoading: viewModel.isLoadingFavorites,
				attempted: viewModel.attemptedFavorites, failed: viewModel.favoritesLoadFailed,
				failedKind: .favoritesFailed, emptyKind: .favoritesEmpty
			)
		case .coins, .likes:
			let isCoins = viewModel.selectedTab == .coins
			let keys = (isCoins ? viewModel.userCoins : viewModel.userLikes)
				.map { UserSpaceCellKey.video("\(isCoins ? "c" : "l"):\($0.aid)") }
			let loaded = isCoins ? viewModel.loadedCoins : viewModel.loadedLikes
			let emptyKind: UserSpaceFeedbackKind = isCoins ? .coinsEmpty : .likesEmpty
			return TabSpec(
				section: .videoGrid, keys: keys, skeletonKeys: videoSk,
				isLoading: !loaded, attempted: loaded, failedKind: emptyKind, emptyKind: emptyKind
			)
		case .bangumi:
			return TabSpec(
				section: .posterGrid, keys: viewModel.userBangumi.map { .bangumi($0.seasonId) },
				skeletonKeys: (0..<max(6, posterCols * 2)).map { .skeleton(.poster, $0) },
				isLoading: !viewModel.loadedBangumi, attempted: viewModel.loadedBangumi,
				failedKind: .bangumiEmpty, emptyKind: .bangumiEmpty
			)
		}
	}

	@MainActor
	func buildVideoEntries(
		viewModel: UserSpaceViewModel, colWidth: CGFloat
	) -> [String: (UIKitGridVideoCell.Model, UserSpaceVideoAction)] {
		var entries: [String: (UIKitGridVideoCell.Model, UserSpaceVideoAction)] = [:]
		func add(
			_ key: String, title: String, sources: VideoCoverSources, duration: Int = 0, durationText: String? = nil,
			owner: String = "", views: Int, publishedAt: Int? = nil, action: UserSpaceVideoAction
		) {
			entries[key] = (
				UIKitGridVideoCell.Model(
					title: title, sources: sources, duration: duration, durationText: durationText,
					ownerName: owner, viewCount: views, publishedAt: publishedAt,
					columnWidth: colWidth, coverPresentation: coverPresentation
				),
				action
			)
		}
		for item in viewModel.userVideos {
			let pic = item.pic ?? ""
			let secs = FormatUtils.parseDurationSeconds(item.length)
			let target = VideoRouteTarget.make(
				bvid: item.bvid, aid: item.aid, title: item.title, coverURL: pic, durationSeconds: secs
			)
			add("v:\(item.aid)", title: item.title, sources: VideoCoverSources(widescreen: pic),
				durationText: item.length, views: item.play ?? 0, publishedAt: item.created, action: .video(target))
		}
		for item in viewModel.userArticles {
			let pic = item.bannerUrl ?? item.imageUrls?.first ?? ""
			add("a:\(item.id)", title: item.title ?? "", sources: .singleUnclassified(pic),
				views: item.stats?.view ?? 0, publishedAt: item.publishTime, action: .article(item.id))
		}
		for (prefix, list) in [("c", viewModel.userCoins), ("l", viewModel.userLikes)] {
			for item in list {
				let pic = item.pic ?? "", owner = item.owner?.name ?? ""
				let title = item.title ?? "", secs = item.duration ?? 0
				let target = VideoRouteTarget.make(
					bvid: item.bvid,
					aid: item.aid,
					title: title,
					coverURL: pic,
					ownerName: owner,
					durationSeconds: secs,
					isPortraitHint: item.dimension?.isPortrait,
					aspectRatioHint: item.dimension?.effectiveAspectRatio
				)
				add("\(prefix):\(item.aid)", title: title, sources: VideoCoverSources(widescreen: pic),
					duration: secs, owner: owner, views: item.stat?.view ?? 0, action: .video(target))
			}
		}
		return entries
	}
}

extension UserSpacePage {
	var profileState: UserSpaceProfileState {
		let info = viewModel.userInfo
		let seed = viewModel.seedProfile
		let busy = BlocklistManager.shared.isMutating(mid: mid)
		let live = info?.liveRoom
		func first(_ values: String?...) -> String? {
			values.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
		}
		return UserSpaceProfileState(
			mid: mid, name: first(info?.name, seed?.name), face: first(info?.face, seed?.face),
			officialTitle: info?.official?.displayTitle,
			personalVerification: (info?.official?.verificationTier).map { $0 == .personal },
			liveRoomID: live?.isLive == true ? live?.activeRoomId : nil, liveTitle: first(live?.title),
			showsControls: showsRelationControls, blocked: relation.isBlocked,
			locallyBlocked: !isOwnProfile && isLocallyBlocked, following: relation.isFollowing,
			followingBusy: relation.isFollowingInFlight || busy, blockingBusy: busy,
			bio: makeBioModel(horizontalInset: 0, isExpanded: false), metadata: makeMetadataModel(horizontalInset: 0),
			stats: [viewModel.relationStat?.following ?? info?.cardFollowing,
					viewModel.relationStat?.follower ?? info?.cardFollowers,
					viewModel.upStat?.likes ?? info?.cardLikes, viewModel.upStat?.archive?.view],
			loadingStats: viewModel.isLoadingStats, tabs: viewModel.visibleTabs
		)
	}

	func toggleLocalBlock(blocked: Bool) {
		guard isCurrent, !isOwnProfile, blocked != isLocallyBlocked else { return }
		let store = LocalContentFilterStore.shared
		let rawName = viewModel.userInfo?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		let displayName = rawName.isEmpty ? "UID \(mid)" : rawName
		let face = viewModel.userInfo?.face
		let targetMid = mid
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		if blocked {
			store.blockUP(mid: targetMid, name: displayName, face: face)
			ContentFilterUndoToastCenter.shared.show(
				message: String(format: String(localized: "Locally blocked UP \"%@\""), displayName),
				systemImage: "person.slash"
			) {
				store.unblockUP(mid: targetMid)
			}
		} else {
			store.unblockUP(mid: targetMid)
			ContentFilterUndoToastCenter.shared.show(
				message: String(format: String(localized: "Unblocked UP \"%@\" locally"), displayName),
				systemImage: "person.crop.circle.badge.checkmark"
			) {
				store.blockUP(mid: targetMid, name: displayName, face: face)
			}
		}
	}

	private func makeBioModel(horizontalInset: CGFloat, isExpanded: Bool) -> UIKitUserSpaceBioModel {
		let info = viewModel.userInfo
		let trimmed = info?.sign?.trimmingCharacters(in: .whitespacesAndNewlines)
		return UIKitUserSpaceBioModel(
			isPlaceholder: info == nil,
			sign: trimmed?.isEmpty == false ? trimmed : nil,
			isExpanded: isExpanded,
			horizontalInset: horizontalInset,
			isBanned: info?.isBanned ?? false,
			notice: info?.notice
		)
	}

	private func makeMetadataModel(horizontalInset: CGFloat) -> UIKitUserSpaceMetadataModel? {
		guard let info = viewModel.userInfo else { return nil }
		var metaParts = ["UID \(mid)"]
		if let level = info.level {
			metaParts.append("LV\(level)")
		}
		var membership: String?
		if let vip = info.vip, vip.status == 1,
		   let label = vip.label?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
		   !label.isEmpty {
			membership = label
		}
		if let ipLocation = info.ipLocation?.trimmingCharacters(in: .whitespacesAndNewlines),
		   !ipLocation.isEmpty {
			metaParts.append("IP \(ipLocation)")
		}
		if let birthday = info.birthday?.trimmingCharacters(in: .whitespacesAndNewlines),
		   !birthday.isEmpty, birthday != "0000-00-00" {
			metaParts.append(birthday)
		}
		return UIKitUserSpaceMetadataModel(
			mid: mid,
			summary: metaParts.joined(separator: "  "),
			horizontalInset: horizontalInset, membership: membership
		)
	}

	func refreshSpace() async -> Bool {
		guard isCurrent else { return false }
		async let space: () = viewModel.refresh(mid: mid)
		async let rel: () = relation.load(mid: mid)
		_ = await (space, rel)
		return false
	}
}
