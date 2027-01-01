import Foundation
import Observation
import UIKit
import os

enum LiveSection: Equatable, Hashable {
	case recommended
	case follows
	case area(parentID: Int, areaID: Int, name: String)

	var title: String {
		switch self {
		case .recommended: String(localized: "Live")
		case .follows: String(localized: "My Follows")
		case .area(_, _, let name): name
		}
	}

	var icon: String {
		switch self {
		case .recommended: "sparkles"
		case .follows: "heart"
		case .area: "square.grid.2x2"
		}
	}
}

@MainActor
@Observable
final class LiveListViewModel {
	typealias Page = (cards: [LiveListResult.LiveCard], hasMore: Bool)
	typealias PageLoader = @MainActor (Int, LiveSection) async throws -> Page
	private let fetchPage: PageLoader
	private let fetchAreas: @MainActor () async throws -> [LiveParentArea]

	init(fetchPage: @escaping PageLoader = { try await LiveListViewModel.requestPage($0, section: $1) },
		 fetchAreas: @escaping @MainActor () async throws -> [LiveParentArea] = { try await LiveAPI.getAreaList() }) {
		self.fetchPage = fetchPage
		self.fetchAreas = fetchAreas
		memoryWarningObserver = NotificationCenter.default.addObserver(
			forName: UIApplication.didReceiveMemoryWarningNotification,
			object: nil,
			queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated {
				self?.purgeInactiveSectionStates()
			}
		}
	}

	deinit {
		if let memoryWarningObserver {
			NotificationCenter.default.removeObserver(memoryWarningObserver)
		}
	}

	@MainActor
	@Observable
	final class SectionState {
		var cards: [LiveListResult.LiveCard] = [] {
			didSet { cardsRevision &+= 1 }
		}
		@ObservationIgnored private(set) var cardsRevision: UInt64 = 0
		var page = 1
		var hasMore = true
		var hasLoadedPage = false
		var isLoading = false
		var loadFailure: LoadFailure?
	}

	var section: LiveSection = .recommended
	var areas: [LiveParentArea] = []

	struct LoadFailure: Equatable {
		let id = UUID()
		let message: String
		let retriesRefresh: Bool
	}

	var liveCards: [LiveListResult.LiveCard] {
		get { state(for: section).cards }
		set { state(for: section).cards = newValue }
	}

	var isLoading: Bool {
		get { state(for: section).isLoading }
		set { state(for: section).isLoading = newValue }
	}

	var hasLoadedPage: Bool { state(for: section).hasLoadedPage }
	var loadFailure: LoadFailure? { state(for: section).loadFailure }

	private var loadGeneration: UInt64 = 0
	@ObservationIgnored private var sectionStates: [LiveSection: SectionState] = [
		.recommended: SectionState(),
	]
	@ObservationIgnored private var areaSectionOrder: [LiveSection] = []
	@ObservationIgnored private var warmTasks: [LiveSection: (id: UUID, task: Task<Void, Never>)] = [:]
	@ObservationIgnored private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?
	private static let maxCachedAreaSections = 5

	var paginationAdmissionCursor: String { "page:\(state(for: section).page)" }

	func state(for target: LiveSection) -> SectionState {
		if let existing = sectionStates[target] {
			touchAreaSection(target)
			return existing
		}
		let created = SectionState()
		sectionStates[target] = created
		touchAreaSection(target)
		return created
	}

	private func touchAreaSection(_ target: LiveSection) {
		guard case .area = target else { return }
		areaSectionOrder.removeAll { $0 == target }
		areaSectionOrder.append(target)
		while areaSectionOrder.count > Self.maxCachedAreaSections {
			let evicted = areaSectionOrder.removeFirst()
			if evicted != section {
				warmTasks.removeValue(forKey: evicted)?.task.cancel()
				sectionStates.removeValue(forKey: evicted)
			}
		}
	}

	func purgeInactiveSectionStates() {
		let inactive = sectionStates.keys.filter { $0 != section && $0 != .recommended && $0 != .follows }
		for key in inactive {
			warmTasks.removeValue(forKey: key)?.task.cancel()
			sectionStates.removeValue(forKey: key)
		}
		areaSectionOrder.removeAll { $0 != section }
	}

	/// Returns true only when the page controller needs to start a new first-page request.
	func selectSection(_ new: LiveSection) -> Bool {
		guard new != section else { return false }
		let previousState = state(for: section)
		if previousState.isLoading {
			previousState.isLoading = false
		}
		loadGeneration &+= 1
		section = new
		let targetState = state(for: new)
		targetState.loadFailure = nil
		if targetState.hasLoadedPage {
			targetState.isLoading = false
			return false
		}
		if warmTasks[new] != nil {
			targetState.isLoading = true
			return false
		}
		return true
	}

	func cancelLoads() {
		loadGeneration &+= 1
		for warm in warmTasks.values { warm.task.cancel() }
		warmTasks.removeAll()
		isLoading = false
	}

	func warmAdjacentSections(isLoggedIn: Bool) {
		if isLoggedIn {
			warmSectionIfNeeded(.follows)
		} else if let firstArea = areas.first {
			warmSectionIfNeeded(.area(parentID: firstArea.id, areaID: 0, name: firstArea.name))
		}
	}

	private func warmSectionIfNeeded(_ target: LiveSection) {
		guard target != section else { return }
		let targetState = state(for: target)
		guard !targetState.hasLoadedPage, warmTasks[target] == nil else { return }
		let warmID = UUID()
		let task = Task { [weak self] in
			guard let self else { return }
			defer {
				if self.warmTasks[target]?.id == warmID {
					self.warmTasks.removeValue(forKey: target)
				}
			}
			do {
				let (cards, more) = try await self.fetchPage(1, target)
				guard !Task.isCancelled,
					  self.warmTasks[target]?.id == warmID,
					  !targetState.hasLoadedPage else { return }
				targetState.cards = FeedCollectionPolicy.replaceDeduplicated(cards, id: \.id)
				targetState.hasMore = more
				targetState.page = 2
				targetState.hasLoadedPage = true
				targetState.loadFailure = nil
				targetState.isLoading = false
			} catch {
				guard !Task.isCancelled,
					  self.warmTasks[target]?.id == warmID,
					  !targetState.hasLoadedPage else { return }
				targetState.isLoading = false
				if self.section == target, !Self.isCancellationError(error) {
					targetState.loadFailure = LoadFailure(
						message: error.localizedDescription,
						retriesRefresh: false
					)
				}
			}
		}
		warmTasks[target] = (id: warmID, task: task)
	}

	func loadAreas() async {
		guard !Task.isCancelled, areas.isEmpty else { return }
		do {
			let result = try await fetchAreas()
			guard !Task.isCancelled else { return }
			areas = result
		} catch {
			PlayerLog.log("[LiveVM] area list failed: \(error)")
		}
	}

	private static func requestPage(
		_ page: Int, section requestedSection: LiveSection
	) async throws(BiliError) -> (cards: [LiveListResult.LiveCard], hasMore: Bool) {
		switch requestedSection {
		case .recommended:
			let result = try await LiveAPI.getLiveList(page: page)
			guard let cards = result.list else { throw missingListError() }
			return (cards, (result.hasMore ?? 0) == 1)
		case .follows:
			let result = try await LiveAPI.getFollowingLive(page: page)
			guard let list = result.list else { throw missingListError() }
			let cards = list.sorted { ($0.liveStatus == 1 ? 0 : 1) < ($1.liveStatus == 1 ? 0 : 1) }
			return (cards, page < (result.totalPage ?? 1))
		case .area(let parentID, let areaID, _):
			let cards = try await LiveAPI.getAreaRooms(parentAreaID: parentID, areaID: areaID, page: page)
			return (cards, cards.count >= LiveAPI.areaRoomsPageSize)
		}
	}

	private enum CatalogueCodingKey: String, CodingKey { case list }

	private static func missingListError() -> BiliError {
		.decodingFailed(DecodingError.keyNotFound(
			CatalogueCodingKey.list,
			.init(codingPath: [], debugDescription: "Live catalogue response has no usable list")
		))
	}

	@discardableResult
	func load() async -> Bool {
		let requested = section
		let targetState = state(for: requested)
		guard !Task.isCancelled, targetState.hasMore, !targetState.isLoading else { return false }
		let requestedPage = targetState.page
		let generation = loadGeneration
		beginRequest(on: targetState)
		defer { endRequest(on: targetState, generation: generation) }
		do {
			let (cards, more) = try await fetchPage(requestedPage, requested)
			guard !Task.isCancelled, generation == loadGeneration, section == requested else { return false }
			FeedCollectionPolicy.appendDeduplicated(
				to: &targetState.cards,
				incoming: cards,
				id: \.id
			)
			targetState.hasMore = more
			targetState.page = max(targetState.page, requestedPage + 1)
			targetState.hasLoadedPage = true
			return true
		} catch {
			guard !Task.isCancelled, generation == loadGeneration, section == requested else { return false }
			guard !Self.isCancellationError(error) else { return false }
			targetState.loadFailure = LoadFailure(message: error.localizedDescription, retriesRefresh: false)
			PlayerLog.log("[LiveVM] load failed: \(error)")
			return false
		}
	}

	@discardableResult
	func refresh() async -> Bool {
		guard !Task.isCancelled else { return false }
		loadGeneration &+= 1
		let generation = loadGeneration
		let requested = section
		if let warm = warmTasks.removeValue(forKey: requested) {
			warm.task.cancel()
		}
		let targetState = state(for: requested)
		beginRequest(on: targetState)
		defer { endRequest(on: targetState, generation: generation) }
		do {
			let (cards, more) = try await fetchPage(1, requested)
			guard !Task.isCancelled, generation == loadGeneration, section == requested else { return false }
			targetState.cards = FeedCollectionPolicy.replaceDeduplicated(cards, id: \.id)
			targetState.hasMore = more
			targetState.page = 2
			targetState.hasLoadedPage = true
			return true
		} catch {
			guard !Task.isCancelled, generation == loadGeneration, section == requested else { return false }
			guard !Self.isCancellationError(error) else { return false }
			targetState.loadFailure = LoadFailure(message: error.localizedDescription, retriesRefresh: true)
			PlayerLog.log("[LiveVM] refresh failed (keeping current cards): \(error)")
			return false
		}
	}

	private static func isCancellationError(_ error: any Error) -> Bool {
		BiliAPIRetryPolicy.isCancellation(error) || (error as? BiliError)?.isCancellation == true
	}

	func canRetry(_ failure: LoadFailure) -> Bool {
		!isLoading && loadFailure == failure
	}

	private func beginRequest(on targetState: SectionState) {
		targetState.loadFailure = nil
		targetState.isLoading = true
	}

	private func endRequest(on targetState: SectionState, generation: UInt64) {
		guard generation == loadGeneration else { return }
		targetState.isLoading = false
	}
}

struct ChatMessage: Identifiable {
	let id: UUID
	let uid: Int
	let uname: String
	let text: String
	let isSystem: Bool
	let medalName: String?
	let medalLevel: Int?
	let medalColor: Int?
	let superChatPrice: Int?
	let superChatAccentHex: String?

	init(
		uid: Int = 0,
		uname: String,
		text: String,
		isSystem: Bool = false,
		medalName: String? = nil,
		medalLevel: Int? = nil,
		medalColor: Int? = nil,
		superChatPrice: Int? = nil,
		superChatAccentHex: String? = nil
	) {
		self.id = UUID()
		self.uid = uid
		self.uname = uname
		self.text = text
		self.isSystem = isSystem
		self.medalName = medalName
		self.medalLevel = medalLevel
		self.medalColor = medalColor
		self.superChatPrice = superChatPrice
		self.superChatAccentHex = superChatAccentHex
	}
}

enum LiveDanmakuFilterPolicy {
	@MainActor
	static func shouldHideMessage(
		uid: Int,
		text: String,
		danmakuPreferences: DanmakuRenderPreferences = .load(),
		contentFilterStore: LocalContentFilterStore = .shared,
		includeCloudBlocklist: Bool = true
	) -> Bool {
		if danmakuPreferences.blocks(text) {
			return true
		}
		return contentFilterStore.matchComment(
			mid: uid,
			content: text,
			includeCloudBlocklist: includeCloudBlocklist
		) != nil
	}
}

struct LiveQuality: Sendable {
	let qn: Int
	let label: String
}

enum LiveNowPlayingPublicationPolicy {
	static func allows(
		callerLease: PlayerOwnerLease?,
		currentLease: PlayerOwnerLease?
	) -> Bool {
		guard let callerLease, let currentLease else { return false }
		return callerLease == currentLease
	}
}

@MainActor
final class LiveRoomGeometryCache {
	struct Entry: Codable, Equatable {
		let isPortrait: Bool
		let aspectRatio: Double?
		let updatedAt: TimeInterval
	}

	static let shared = LiveRoomGeometryCache()
	nonisolated private static let storageKey = "live_room_geometry_cache_v1"
	private static let maxEntries = 64

	private static let persistQueue = DispatchQueue(
		label: "com.swiftpili.live-room-geometry-persist",
		qos: .utility
	)

	private var entries: [Int: Entry] = [:]
	private var loaded = false

	private func loadIfNeeded() {
		guard !loaded else { return }
		loaded = true
		guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
			  let decoded = try? JSONDecoder().decode([Int: Entry].self, from: data) else { return }
		entries = decoded
	}

	func entry(for roomID: Int) -> Entry? {
		guard roomID > 0 else { return nil }
		loadIfNeeded()
		return entries[roomID]
	}

	func record(roomID: Int, isPortrait: Bool, aspectRatio: CGFloat? = nil) {
		guard roomID > 0 else { return }
		loadIfNeeded()
		let normalizedAspect = DetailPlayerGeometry.normalizedAspect(aspectRatio).map(Double.init)
		let existing = entries[roomID]
		let resolvedAspect = normalizedAspect ?? (existing?.isPortrait == isPortrait ? existing?.aspectRatio : nil)
		if let existing, existing.isPortrait == isPortrait, existing.aspectRatio == resolvedAspect {
			return
		}
		entries[roomID] = Entry(isPortrait: isPortrait, aspectRatio: resolvedAspect, updatedAt: Date().timeIntervalSince1970)
		if entries.count > Self.maxEntries {
			let sorted = entries.sorted { $0.value.updatedAt > $1.value.updatedAt }
			entries = Dictionary(uniqueKeysWithValues: sorted.prefix(Self.maxEntries).map { ($0.key, $0.value) })
		}
		let snapshot = entries
		Self.persistQueue.async {
			if let data = try? JSONEncoder().encode(snapshot) {
				UserDefaults.standard.set(data, forKey: Self.storageKey)
			}
		}
	}

	func clear() {
		loaded = true
		entries.removeAll()
		Self.persistQueue.async {
			UserDefaults.standard.removeObject(forKey: Self.storageKey)
		}
	}
}

@MainActor
@Observable
final class LiveRoomViewModel {
	var roomInfo: LiveRoomInfo?
	var isPortraitHint: Bool?
	var cachedAspectRatio: CGFloat?
	var hasResolvedInitialOrientation = false
	var playbackState: LiveRoomPlaybackState?
	var streamUnavailable: LiveRoomStatusPolicy.Refusal?
	var isLoading = false
	var error: String?
	var currentQuality = 400
	var chatMessages: [ChatMessage] = []
	var activeSuperChats: [LiveSuperChatEvent] = []
	var connectionState: LiveDanmakuConnectionState = .disconnected
	var availableQualities: [LiveQuality] = []
	var popularity: Int = 0
	private(set) var broadcaster: UserInfo?
	private(set) var anchor: LiveAnchorInfo?
	private(set) var isFollowingBroadcaster: Bool?
	private(set) var followRequestInFlight = false

	private var danmakuClient: LiveDanmakuClient?
	private var danmakuConnectionGeneration: UInt64 = 0
	@ObservationIgnored private var connectingGeneration: UInt64?
	private var superChatPruneTask: Task<Void, Never>?
	private var hasConnectedChatOnce = false
	private(set) var playerOwnerLease: PlayerOwnerLease?
	private var committedRoomID: Int?
	@ObservationIgnored private var loadRequestSerial: UInt64 = 0
	@ObservationIgnored private var broadcasterLoadGeneration: UInt64 = 0
	@ObservationIgnored private var activeRoomIDForStatusReload: Int?
	@ObservationIgnored private var activeRequestAdmission: (@MainActor () -> Bool)?

	private static let fallbackQualities: [LiveQuality] = [
		LiveQuality(qn: 10000, label: String(localized: "Original")),
		LiveQuality(qn: 400, label: String(localized: "Blu-ray")),
		LiveQuality(qn: 150, label: String(localized: "HD")),
		LiveQuality(qn: 80, label: String(localized: "SD")),
	]

	private static let systemSender = String(localized: "System (live)")

	func load(roomID: Int, requestAdmission: (@MainActor () -> Bool)? = nil,
			  restartingStream: Bool = false) async {
		guard !Task.isCancelled, requestAdmission?() ?? true else { return }
		activeRoomIDForStatusReload = roomID
		activeRequestAdmission = requestAdmission
		if !restartingStream, committedRoomID == roomID, roomInfo != nil, error == nil, streamUnavailable == nil,
		   PlayerViewModel.shared.isAlreadyLivePresentation(
			   lease: playerOwnerLease, source: .live(roomID: roomID)
		   ) {
			// Route departure disconnects chat even when the player retains the same stream.
			if danmakuClient == nil {
				pruneExpiredSuperChats()
				scheduleSuperChatPruneIfNeeded()
				await connectDanmaku(roomID: roomID, generation: danmakuConnectionGeneration)
			}
			return
		}
		if roomInfo?.roomId != roomID, committedRoomID != roomID {
			seedCachedGeometry(roomID: roomID)
		}
		loadRequestSerial &+= 1
		let requestSerial = loadRequestSerial
		PlayerLog.log("[LiveRoomVM] loading roomID=\(roomID)")
		isLoading = true
		defer { if loadRequestSerial == requestSerial { isLoading = false } }

		error = nil
		let publication = RoomLoadPublication()

		disconnect()
		activeSuperChats = []
		let danmakuGeneration = danmakuConnectionGeneration

		async let roomInfo: Void = loadRoomInfo(
			roomID: roomID, requestSerial: requestSerial,
			requestAdmission: requestAdmission, publication: publication
		)
		async let danmaku: Void = connectDanmaku(
			roomID: roomID,
			generation: danmakuGeneration
		)

		do {
			let playInfo = try await LiveAPI.getPlayInfo(roomID: roomID, quality: currentQuality)
			try requireCurrentLoad(requestSerial, requestAdmission: requestAdmission)
			if let isPortrait = playInfo.isPortrait {
				isPortraitHint = isPortrait
				LiveRoomGeometryCache.shared.record(roomID: roomID, isPortrait: isPortrait)
			}
			hasResolvedInitialOrientation = true
			let preloadedCurrentQn = updateQualities(from: playInfo)
			let decision = LiveRoomStatusPolicy.decide(
				liveStatus: playInfo.liveStatus,
				hasStream: playInfo.hasPlayableStream
			)
			playbackState = playInfo.liveStatus.map { LiveRoomStatusPolicy.state(liveStatus: $0) }
			if case .refuse(let refusal) = decision {
				PlayerLog.log(
					"[LiveRoomVM] no playback attempt — status=" +
						"\(playInfo.liveStatus.map(String.init) ?? "nil") refusal=\(refusal)"
				)
				streamUnavailable = refusal
				error = nil
				// Keep the status subscription alive in an offline room to receive LIVE.
				await roomInfo
				await danmaku
				return
			}
			streamUnavailable = nil
			error = nil
			PlayerLog.log("[LiveRoomVM] qualities: \(availableQualities.map { "\($0.qn):\($0.label)" }) current=\(currentQuality)")
			let lease = PlayerViewModel.shared.claimOwnerLease(
				owner: PlayerViewModel.liveOwner(roomID)
			)
			playerOwnerLease = lease
			committedRoomID = roomID
			let preloadedPlayInfo: LivePlayInfo? =
				(preloadedCurrentQn == nil || preloadedCurrentQn == currentQuality)
				? playInfo
				: nil
			let selectedQuality = await PlayerViewModel.shared.loadLive(
				roomID: roomID,
				quality: currentQuality,
				playInfo: preloadedPlayInfo,
				owner: lease.owner,
				ownerLease: lease
			)
			try requireCurrentLoad(requestSerial, requestAdmission: requestAdmission)
			publication.lease = lease
			if let room = publication.roomInfo {
				publishRoomInfo(room, publicationLease: lease)
			}
			if let selectedQuality {
				let requestedQuality = currentQuality
				currentQuality = selectedQuality
				announceQualityFallback(
					requested: requestedQuality,
					actual: selectedQuality
				)
			}
		} catch {
			guard admitsLoad(requestSerial, requestAdmission: requestAdmission),
				  !BiliAPIRetryPolicy.isCancellation(error) else { return }
			hasResolvedInitialOrientation = true
			self.error = error.localizedDescription
			PlayerLog.log("[LiveRoomVM] play info failed: \(error)")
		}

		await roomInfo
		await danmaku
	}

	private func admitsLoad(_ requestSerial: UInt64, requestAdmission: (@MainActor () -> Bool)?) -> Bool {
		!Task.isCancelled && loadRequestSerial == requestSerial && (requestAdmission?() ?? true)
	}

	private func requireCurrentLoad(
		_ requestSerial: UInt64,
		requestAdmission: (@MainActor () -> Bool)?
	) throws {
		guard admitsLoad(requestSerial, requestAdmission: requestAdmission) else {
			throw CancellationError()
		}
	}

	func seedCachedGeometry(roomID: Int) {
		if let cached = LiveRoomGeometryCache.shared.entry(for: roomID) {
			isPortraitHint = cached.isPortrait
			cachedAspectRatio = cached.aspectRatio.map { CGFloat($0) }
			hasResolvedInitialOrientation = true
		} else {
			isPortraitHint = nil
			cachedAspectRatio = nil
			hasResolvedInitialOrientation = false
		}
	}

	private func publishRoomInfo(_ room: LiveRoomInfo, publicationLease: PlayerOwnerLease?) {
		isPortraitHint = room.isPortrait
		hasResolvedInitialOrientation = true
		LiveRoomGeometryCache.shared.record(roomID: room.roomId, isPortrait: room.isPortrait)
		roomInfo = room
		PlayerLog.log("[LiveRoomVM] room info loaded: \(room.title)")
		guard publicationLease != nil else { return }
		let player = PlayerViewModel.shared
		guard LiveNowPlayingPublicationPolicy.allows(
			callerLease: publicationLease,
			currentLease: player.currentOwnerLease
		) else {
			PlayerLog.log("[LiveRoomVM] Now Playing publication rejected — stale or missing caller lease")
			return
		}
		player.setNowPlaying(
			title: room.title,
			artist: room.areaName,
			cover: room.coverURL(for: .roomPoster)
		)
	}

	func retryAdmission(current: @escaping @MainActor () -> Bool) -> @MainActor () -> Bool {
		let serial = loadRequestSerial
		let lease = playerOwnerLease
		let failure = error
		return { [weak self] in
			guard let self, let failure, current() else { return false }
			return self.loadRequestSerial == serial && self.playerOwnerLease == lease
				&& self.error == failure && !self.isLoading && self.streamUnavailable == nil
		}
	}

	func revokeLoadForRouteDeparture() {
		loadRequestSerial &+= 1
		activeRoomIDForStatusReload = nil
		activeRequestAdmission = nil
		if isLoading { isLoading = false }
		disconnect()
	}

	func disconnect() {
		danmakuConnectionGeneration &+= 1
		superChatPruneTask?.cancel()
		superChatPruneTask = nil
		hasConnectedChatOnce = false
		connectionState = .disconnected
		danmakuClient?.disconnect()
		danmakuClient = nil
	}

	@discardableResult
	func endPlayback() -> PlayerOwnerExitOutcome {
		guard let playerOwnerLease else { return .ownershipEnded }
		let outcome = PlayerViewModel.shared.endOwnerPlayback(lease: playerOwnerLease)
		guard outcome == .ownershipEnded else { return outcome }
		self.playerOwnerLease = nil
		committedRoomID = nil
		disconnect()
		return outcome
	}

	func switchQuality(roomID: Int, quality: Int) async {
		guard quality != currentQuality else { return }
		guard let lease = playerOwnerLease,
			  lease.owner == PlayerViewModel.liveOwner(roomID),
			  committedRoomID == roomID, PlayerViewModel.shared.isCurrentOwner(lease) else { return }
		currentQuality = quality
		let label = availableQualities.first(where: { $0.qn == quality })?.label ?? "\(quality)"
		appendChat(ChatMessage(
			uname: Self.systemSender,
			text: String(format: String(localized: "Switched to %@"), label),
			isSystem: true
		))
		let selectedQuality = await PlayerViewModel.shared.loadLive(
			roomID: roomID,
			quality: quality,
			preservePlayState: true,
			owner: lease.owner,
			ownerLease: lease
		)
		if let selectedQuality {
			currentQuality = selectedQuality
			announceQualityFallback(requested: quality, actual: selectedQuality)
		}
	}

	private func announceQualityFallback(requested: Int, actual: Int) {
		guard requested != actual else { return }
		appendChat(ChatMessage(
			uname: Self.systemSender,
			text: String(
				format: String(localized: "%1$@ is unavailable — playing %2$@ instead"),
				qualityLabel(requested),
				qualityLabel(actual)
			),
			isSystem: true
		))
	}

	private func qualityLabel(_ qn: Int) -> String {
		availableQualities.first { $0.qn == qn }?.label
			?? LiveQualityDescription.fallbackText(for: qn)
			?? "\(qn)"
	}

	func sendDanmaku(roomID: Int, message: String) async {
		do {
			let result = try await LiveAPI.sendDanmaku(roomID: roomID, message: message)
			PlayerLog.log(
				"[LiveRoomVM] send result received modeInfo=\(result.modeInfo == nil ? "none" : "present")"
			)
		} catch {
			if Task.isCancelled { return }
			PlayerLog.log("[LiveRoomVM] send danmaku failed: \(error)")
			appendChat(ChatMessage(
				uname: Self.systemSender,
				text: String(format: String(localized: "Send failed: %@"), error.localizedDescription),
				isSystem: true
			))
		}
	}

	// MARK: - WebSocket

	private func connectDanmaku(roomID: Int, generation: UInt64) async {
		guard generation == danmakuConnectionGeneration, connectingGeneration != generation else { return }
		connectingGeneration = generation
		defer { if connectingGeneration == generation { connectingGeneration = nil } }
		do {
			let danmuInfo = try await LiveAPI.getDanmuInfo(roomID: roomID)
			guard !Task.isCancelled, generation == danmakuConnectionGeneration else {
				return
			}
			let hosts = danmuInfo.hostList?.map(\.host).filter { !$0.isEmpty } ?? []
			let token = danmuInfo.token

			let client = LiveDanmakuClient(
				onCommands: { [weak self] commands in
					await self?.receiveCommands(commands, roomID: roomID, generation: generation)
				},
				onPopularity: { [weak self] pop in
					Task { @MainActor [weak self] in
						guard let self,
							  self.danmakuConnectionGeneration == generation else {
							return
						}
						self.popularity = pop
					}
				},
				onConnectionStateChange: { [weak self] newState in
					Task { @MainActor [weak self] in
						guard let self,
							  self.danmakuConnectionGeneration == generation else {
							return
						}
						self.handleConnectionStateChange(newState)
					}
				},
				tokenRefresher: { targetRoomID in
					let refreshed = try await LiveAPI.getDanmuInfo(roomID: targetRoomID)
					let refreshedHosts = refreshed.hostList?.map(\.host).filter { !$0.isEmpty } ?? []
					return LiveDanmakuEndpointBundle(hosts: refreshedHosts, token: refreshed.token)
				}
			)
			client.connect(roomID: roomID, token: token, hosts: hosts)
			guard generation == danmakuConnectionGeneration else {
				client.disconnect()
				return
			}
			danmakuClient?.disconnect()
			danmakuClient = client
		} catch {
			guard !Task.isCancelled, generation == danmakuConnectionGeneration else {
				return
			}
			connectionState = .disconnected
			PlayerLog.log("[LiveRoomVM] getDanmuInfo failed: \(error)")
			appendChat(ChatMessage(
				uname: Self.systemSender,
				text: String(localized: "Chat connection failed"),
				isSystem: true
			))
		}
	}

	private func handleConnectionStateChange(_ newState: LiveDanmakuConnectionState) {
		let previous = connectionState
		connectionState = newState
		switch newState {
		case .connected:
			if !hasConnectedChatOnce {
				hasConnectedChatOnce = true
				appendChat(ChatMessage(
					uname: Self.systemSender,
					text: String(localized: "Chat connected"),
					isSystem: true
				))
			} else if case .reconnecting = previous {
				appendChat(ChatMessage(
					uname: Self.systemSender,
					text: String(localized: "Chat reconnected"),
					isSystem: true
				))
			}
		case .reconnecting(let attempt) where attempt == 1:
			appendChat(ChatMessage(
				uname: Self.systemSender,
				text: String(localized: "Chat disconnected, reconnecting..."),
				isSystem: true
			))
		case .connecting, .reconnecting, .disconnected:
			break
		}
	}

	private func receiveCommands(_ commands: [LiveDanmakuParsedCommand], roomID: Int, generation: UInt64) async {
		guard generation == danmakuConnectionGeneration, !Task.isCancelled else { return }
		let opID = FeedPerformanceSignposts.isEnabled ? FeedPerformanceSignposts.nextOperationID() : 0
		let snapshot = LocalContentFilterStore.shared.snapshot
		let preferences = DanmakuRenderPreferences.load()
		let blocklist = BlocklistManager.shared.filterSnapshot
		let (filtered, waitTrace) = await Self.filterBatch(
			commands, snapshot: snapshot, preferences: preferences, blocklist: blocklist, opID: opID
		)
		FeedPerformanceSignposts.finish("LiveMainWait", waitTrace, stage: .mainActorWait)
		guard generation == danmakuConnectionGeneration, !Task.isCancelled else { return }
		let blocklistCurrent = blocklist.isEnabled == BlocklistManager.shared.isEnabled
			&& blocklist.receipt == BlocklistManager.shared.membershipReceipt
			&& (!blocklist.isEnabled || blocklist.mids == BlocklistManager.shared.blockedMids)
		if snapshot.revision == LocalContentFilterStore.shared.revision, preferences == .load(), blocklistCurrent {
			handleCommands(filtered, roomID: roomID, filteredLocally: true, opID: opID)
		} else {
			handleCommands(commands, roomID: roomID, opID: opID)
		}
	}

	@concurrent private static func filterBatch(
		_ commands: [LiveDanmakuParsedCommand], snapshot: LocalContentFilterStore.CompiledSnapshot,
		preferences: DanmakuRenderPreferences, blocklist: BlocklistManager.FilterSnapshot, opID: UInt64
	) async -> ([LiveDanmakuParsedCommand], OSSignpostID?) {
		let result = await filterMessages(commands, snapshot: snapshot, preferences: preferences, blocklist: blocklist, opID: opID)
		return (result, FeedPerformanceSignposts.start("LiveMainWait", stage: .mainActorWait, opID: opID))
	}

	@concurrent static func filterMessages(
		_ commands: [LiveDanmakuParsedCommand],
		snapshot: LocalContentFilterStore.CompiledSnapshot,
		preferences: DanmakuRenderPreferences,
		blocklist: BlocklistManager.FilterSnapshot = .init(isEnabled: false, mids: [], receipt: nil),
		opID: UInt64 = 0
	) async -> [LiveDanmakuParsedCommand] {
		let bg = FeedPerformanceSignposts.start("LiveFilter", stage: .background, opID: opID, count: commands.count)
		let result = commands.filter { command in
			guard case .danmaku(let event) = command else { return true }
			return !blocklist.isBlocked(event.uid)
				&& !preferences.blocks(event.text)
				&& snapshot.matchLocalComment(mid: event.uid, content: event.text) == nil
		}
		FeedPerformanceSignposts.finish("LiveFilter", bg, stage: .background, count: result.count)
		return result
	}

	func handleCommands(_ commands: [LiveDanmakuParsedCommand], roomID: Int, filteredLocally: Bool = false, opID: UInt64 = 0) {
		let trace = FeedPerformanceSignposts.start("LiveCommands", stage: .ui, opID: opID, count: commands.count)
		defer { FeedPerformanceSignposts.finish("LiveCommands", trace, stage: .ui, count: commands.count) }
		var pending: [ChatMessage] = []
		func flush() {
			guard !pending.isEmpty else { return }
			chatMessages.append(contentsOf: pending)
			trimChatHistory()
			pending.removeAll(keepingCapacity: true)
		}
		for command in commands {
			switch command {
			case .danmaku(let event):
				if !filteredLocally, LiveDanmakuFilterPolicy.shouldHideMessage(uid: event.uid, text: event.text) {
					continue
				}
				pending.append(ChatMessage(
					uid: event.uid, uname: event.uname, text: event.text,
					medalName: event.medalName, medalLevel: event.medalLevel, medalColor: event.medalColor
				))
			case .superChat(let event):
				flush()
				handleIncomingSuperChat(event)
			case .deleteSuperChat(let ids):
				removeSuperChats(ids: ids)
			case .roomStatus(let status):
				flush()
				handleRoomStatusPush(status, roomID: roomID)
			}
		}
		flush()
	}

	func handleIncomingSuperChat(_ event: LiveSuperChatEvent, now: Date = .now) {
		guard !LiveDanmakuFilterPolicy.shouldHideMessage(uid: event.uid, text: event.message) else {
			return
		}
		upsertSuperChat(event, now: now)
		appendChat(ChatMessage(
			uid: event.uid,
			uname: event.uname,
			text: event.message,
			medalName: event.medalName,
			medalLevel: event.medalLevel,
			medalColor: event.medalColor,
			superChatPrice: event.price,
			superChatAccentHex: event.backgroundBottomColorHex ?? event.backgroundColorHex
		))
	}

	func upsertSuperChat(_ event: LiveSuperChatEvent, now: Date = .now) {
		pruneExpiredSuperChats(at: now)
		guard !event.isExpired(at: now) else { return }
		if let idx = activeSuperChats.firstIndex(where: { $0.id == event.id }) {
			activeSuperChats[idx] = event
		} else {
			activeSuperChats.insert(event, at: 0)
			if activeSuperChats.count > 20 {
				activeSuperChats.removeLast(activeSuperChats.count - 20)
			}
		}
		scheduleSuperChatPruneIfNeeded(now: now)
	}

	func removeSuperChats(ids: [Int64]) {
		guard !ids.isEmpty else { return }
		let removed = Set(ids)
		activeSuperChats.removeAll { removed.contains($0.id) }
		if activeSuperChats.isEmpty {
			superChatPruneTask?.cancel()
			superChatPruneTask = nil
		}
	}

	func pruneExpiredSuperChats(at date: Date = .now) {
		activeSuperChats.removeAll { $0.isExpired(at: date) }
		if activeSuperChats.isEmpty {
			superChatPruneTask?.cancel()
			superChatPruneTask = nil
		}
	}

	private func scheduleSuperChatPruneIfNeeded(now: Date = .now) {
		superChatPruneTask?.cancel()
		guard let soonestExpiry = activeSuperChats.map(\.expiresAt).min() else {
			superChatPruneTask = nil
			return
		}
		let delay = Self.superChatPruneDelay(until: soonestExpiry, now: now)
		let generation = danmakuConnectionGeneration
		superChatPruneTask = Task { [weak self] in
			do { try await Task.sleep(for: delay) } catch { return }
			guard !Task.isCancelled, let self,
				  self.danmakuConnectionGeneration == generation else { return }
			self.pruneExpiredSuperChats()
			self.scheduleSuperChatPruneIfNeeded()
		}
	}

	static func superChatPruneDelay(until expiry: Date, now: Date) -> Duration {
		// A malformed server timestamp must never overflow the timer. Recheck distant events daily.
		let seconds = expiry.timeIntervalSince(now) + 0.2
		return .seconds(seconds.isFinite ? min(86_400, max(0.5, seconds)) : 86_400)
	}

	func handleRoomStatusPush(_ event: LiveRoomStatusPushEvent, roomID: Int) {
		switch event {
		case .onlineCount(let count):
			if count > 0 {
				popularity = count
			}
		case .startedLive:
			let wasUnavailable = streamUnavailable != nil || playbackState != .live
			playbackState = .live
			if wasUnavailable {
				streamUnavailable = nil
				appendChat(ChatMessage(
					uname: Self.systemSender,
					text: String(localized: "Streamer is now live"),
					isSystem: true
				))
				if activeRoomIDForStatusReload == roomID {
					let admission = activeRequestAdmission
					let generation = danmakuConnectionGeneration
					Task { [weak self] in
						guard let self, self.danmakuConnectionGeneration == generation,
							  self.playbackState == .live else { return }
						await self.load(roomID: roomID, requestAdmission: admission, restartingStream: true)
					}
				}
			}
		case .preparing:
			let wasLive = playbackState == .live || streamUnavailable == nil
			playbackState = .offline
			streamUnavailable = .roomOffline
			if wasLive {
				appendChat(ChatMessage(
					uname: Self.systemSender,
					text: String(localized: "Stream ended"),
					isSystem: true
				))
			}
		}
	}

	private func appendChat(_ msg: ChatMessage) {
		chatMessages.append(msg)
		trimChatHistory()
	}

	private func trimChatHistory() {
		if chatMessages.count > 500 {
			chatMessages.removeFirst(chatMessages.count - 500)
		}
	}
}

private extension LiveRoomViewModel {
	// MARK: - Quality

	@discardableResult
	func updateQualities(from playInfo: LivePlayInfo) -> Int? {
		let protocolOrder = ["http_hls", "http_stream"]
		let formatOrder = ["fmp4", "ts", "flv"]
		let codecOrder = ["avc", "hevc", "av1"]

		func normalizedCodecName(_ raw: String) -> String {
			let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
			if value.hasPrefix("avc") || value.hasPrefix("h264") { return "avc" }
			if value.hasPrefix("hev") || value.hasPrefix("hvc") || value.hasPrefix("dvh") { return "hevc" }
			if value.hasPrefix("av01") || value.hasPrefix("av1") { return "av1" }
			return value
		}

		var orderedCodecs: [LivePlayInfo.PlayurlInfo.Playurl.StreamInfo.FormatInfo.CodecInfo] = []
		if let streams = playInfo.playurlInfo?.playurl?.stream {
			let sortedStreams = streams.enumerated().sorted { lhs, rhs in
				let left = protocolOrder.firstIndex(of: lhs.element.protocolName.lowercased()) ?? protocolOrder.count
				let right = protocolOrder.firstIndex(of: rhs.element.protocolName.lowercased()) ?? protocolOrder.count
				return left == right ? lhs.offset < rhs.offset : left < right
			}
			for (_, stream) in sortedStreams {
				let sortedFormats = stream.format.enumerated().sorted { lhs, rhs in
					let left = formatOrder.firstIndex(of: lhs.element.formatName.lowercased()) ?? formatOrder.count
					let right = formatOrder.firstIndex(of: rhs.element.formatName.lowercased()) ?? formatOrder.count
					return left == right ? lhs.offset < rhs.offset : left < right
				}
				for (_, format) in sortedFormats {
					let sortedCodecs = format.codec.enumerated().sorted { lhs, rhs in
						let left = codecOrder.firstIndex(of: normalizedCodecName(lhs.element.codecName)) ?? codecOrder.count
						let right = codecOrder.firstIndex(of: normalizedCodecName(rhs.element.codecName)) ?? codecOrder.count
						return left == right ? lhs.offset < rhs.offset : left < right
					}
					orderedCodecs.append(contentsOf: sortedCodecs.map(\.element))
				}
			}
		}

		let primaryCodec = orderedCodecs.first { codec in
			!(codec.urlInfo ?? []).isEmpty || !codec.baseUrl.isEmpty
		} ?? orderedCodecs.first

		let acceptQn: [Int] = {
			if let primaryAccept = primaryCodec?.acceptQn?.filter({ $0 > 0 }), !primaryAccept.isEmpty {
				return primaryAccept
			}
			for codec in orderedCodecs {
				if let values = codec.acceptQn?.filter({ $0 > 0 }), !values.isEmpty {
					return values
				}
			}
			return []
		}()

		let apiCurrentQn: Int? = {
			if let qn = primaryCodec?.currentQn, qn > 0 {
				return qn
			}
			for codec in orderedCodecs {
				if let qn = codec.currentQn, qn > 0 {
					return qn
				}
			}
			return nil
		}()

		if let apiCurrentQn {
			currentQuality = apiCurrentQn
		}

		let options = LiveQualityDescription.options(
			accepted: acceptQn, advertised: playInfo.playurlInfo?.playurl?.gQnDesc ?? []
		)
		availableQualities = options.isEmpty ? Self.fallbackQualities
			: options.map { LiveQuality(qn: $0.qn, label: $0.desc) }
		return apiCurrentQn
	}
}

extension LiveRoomViewModel {
	var broadcasterName: String {
		if let name = broadcaster?.name, !name.isEmpty {
			return name
		}
		if let name = anchor?.uname, !name.isEmpty {
			return name
		}
		return String(localized: "Streamer")
	}

	var broadcasterFace: String? {
		if let face = broadcaster?.face, !face.isEmpty { return face }
		if let face = anchor?.face, !face.isEmpty { return face }
		return nil
	}

	func loadBroadcaster(uid: Int?, authManager: AuthManager = .shared) async {
		broadcasterLoadGeneration &+= 1
		let generation = broadcasterLoadGeneration
		broadcaster = nil
		anchor = nil
		isFollowingBroadcaster = nil
		followRequestInFlight = false
		guard let uid, uid > 0 else { return }
		let canQueryRelation = authManager.isLoggedIn && String(uid) != authManager.dedeUserID
		async let userInfo = try? UserAPI.getUserInfo(mid: uid)
		async let anchorInfo = try? LiveAPI.getAnchorInfo(uid: uid)
		async let relation: RelationResult? = canQueryRelation
			? (try? await UserAPI.getRelation(mid: uid))
			: nil
		let resolvedUser = await userInfo
		let resolvedAnchor = await anchorInfo
		let resolvedRelation = await relation
		guard !Task.isCancelled, broadcasterLoadGeneration == generation else { return }
		broadcaster = resolvedUser
		anchor = resolvedAnchor
		isFollowingBroadcaster = resolvedRelation?.isFollowing
	}

	func toggleFollowBroadcaster(mid: Int) async {
		guard mid > 0, !followRequestInFlight, let following = isFollowingBroadcaster else { return }
		let generation = broadcasterLoadGeneration
		followRequestInFlight = true
		defer {
			if broadcasterLoadGeneration == generation {
				followRequestInFlight = false
			}
		}
		do {
			if following {
				try await UserAPI.unfollow(mid: mid)
			} else {
				try await UserAPI.follow(mid: mid)
			}
			guard !Task.isCancelled, broadcasterLoadGeneration == generation else { return }
			isFollowingBroadcaster = !following
		} catch {
			PlayerLog.log("[LiveRoom] follow toggle failed: \(error)")
			guard !Task.isCancelled, broadcasterLoadGeneration == generation,
				  !BiliAPIRetryPolicy.isCancellation(error), !error.isCancellation else { return }
			AppNoticeCenter.shared.showError(String(localized: "Follow failed"))
		}
	}
}

private extension LiveRoomViewModel {
	@MainActor
	private final class RoomLoadPublication {
		var lease: PlayerOwnerLease?
		var roomInfo: LiveRoomInfo?
	}

	private func loadRoomInfo(
		roomID: Int, requestSerial: UInt64,
		requestAdmission: (@MainActor () -> Bool)?, publication: RoomLoadPublication
	) async {
		if let existing = roomInfo, existing.roomId == roomID {
			publication.roomInfo = existing
			publishRoomInfo(existing, publicationLease: publication.lease)
			return
		}
		do {
			let room = try await LiveAPI.getRoomInfo(roomID: roomID)
			try requireCurrentLoad(requestSerial, requestAdmission: requestAdmission)
			publication.roomInfo = room
			publishRoomInfo(room, publicationLease: publication.lease)
		} catch {
			guard admitsLoad(requestSerial, requestAdmission: requestAdmission),
				  !BiliAPIRetryPolicy.isCancellation(error) else { return }
			if roomInfo == nil, streamUnavailable == nil, publication.lease == nil, playerOwnerLease == nil {
				self.error = error.localizedDescription
			}
			PlayerLog.log("[LiveRoomVM] room info failed: \(error)")
		}
	}
}
