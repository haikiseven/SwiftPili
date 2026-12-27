import Foundation
import Observation

/// SponsorBlock state shared by the player and settings. With `isEnabled` off nothing is fetched, skipped, drawn or submitted.
@MainActor
@Observable
public final class SponsorBlockManager {
	public static let shared = SponsorBlockManager()

	private enum Key {
		static let enabled = "sponsorblock_enabled"
		static let actions = "sponsorblock_category_actions"
		static let server = "sponsorblock_server"
		static let serverChoice = "sponsorblock_server_choice"
		static let showOnBar = "sponsorblock_show_on_bar"
		static let showNotice = "sponsorblock_show_notice"
		static let userID = "sponsorblock_user_id"
		static let skipCount = "sponsorblock_skip_count"
		static let skipSeconds = "sponsorblock_skip_seconds"
		static let minVotes = "sponsorblock_min_votes"
	}

	// MARK: Global switch

	public var isEnabled: Bool = UserDefaults.standard.object(forKey: Key.enabled) as? Bool ?? true {
		didSet {
			UserDefaults.standard.set(isEnabled, forKey: Key.enabled)
			guard isEnabled != oldValue else { return }
			reloadRequestedSource()
		}
	}

	// MARK: Preferences

	public var showOnProgressBar: Bool = UserDefaults.standard.object(forKey: Key.showOnBar) as? Bool ?? true {
		didSet { UserDefaults.standard.set(showOnProgressBar, forKey: Key.showOnBar) }
	}

	public var showSkipNotice: Bool = UserDefaults.standard.object(forKey: Key.showNotice) as? Bool ?? true {
		didSet { UserDefaults.standard.set(showSkipNotice, forKey: Key.showNotice) }
	}

	public var serverChoice: SponsorBlockServerChoice {
		didSet {
			guard serverChoice != oldValue else { return }
			UserDefaults.standard.set(serverChoice.rawValue, forKey: Key.serverChoice)
			reloadRequestedSource()
		}
	}

	/// Keep the saved custom address independently of which preset is active.
	public var customServer: String {
		didSet {
			guard customServer != oldValue else { return }
			UserDefaults.standard.set(customServer, forKey: Key.server)
			if serverChoice == .custom { reloadRequestedSource() }
		}
	}

	private var server: URL? {
		SponsorBlockServerChoice.endpoint(for: serverChoice.hostname ?? customServer)
	}

	/// Minimum vote score for a segment to be used. The server already drops scores of -2 and below; locked segments always pass.
	/// Changing it refetches the current video.
	public var minVotes: Int = UserDefaults.standard.object(forKey: Key.minVotes) as? Int ?? -1 {
		didSet {
			UserDefaults.standard.set(minVotes, forKey: Key.minVotes)
			reloadRequestedSource()
		}
	}

	/// Needed to submit or vote; created lazily so people who never contribute never get one.
	public var privateUserID: String = UserDefaults.standard.string(forKey: Key.userID) ?? "" {
		didSet { UserDefaults.standard.set(privateUserID, forKey: Key.userID) }
	}

	// MARK: Per-category actions

	private var actions: [SponsorCategory: SponsorAction] = SponsorBlockManager.loadActions()

	public func action(for category: SponsorCategory) -> SponsorAction {
		actions[category] ?? category.defaultAction
	}

	public func setAction(_ action: SponsorAction, for category: SponsorCategory) {
		actions[category] = action
		persistActions()
		// Category changes alter what is drawn and skipped, so refetch the current video.
		reloadRequestedSource()
	}

	private var activeCategories: [SponsorCategory] {
		SponsorCategory.allCases.filter { action(for: $0) != .disabled }
	}

	// MARK: Stats

	public private(set) var skippedCount: Int = UserDefaults.standard.integer(forKey: Key.skipCount)
	public private(set) var skippedSeconds: Double = UserDefaults.standard.double(forKey: Key.skipSeconds)

	// MARK: Loaded segments

	/// Exact video/server captured by a submission draft. A lookup result
	/// is optional: an empty or failed GET doesn't prevent contributing.
	public private(set) var contributionSource: SponsorBlockSource?

	/// Every segment carries its origin. Replacing the contribution source
	/// clears the previous intervals in the same main-actor operation.
	public private(set) var segments: [SponsorSegment] = []
	public private(set) var isLoading = false
	@ObservationIgnored private var requestedPlayback: SponsorBlockSource.Playback?
	@ObservationIgnored private var fetchTask: Task<Void, Never>?
	@ObservationIgnored private var requestSerial: UInt64 = 0

	private init() {
		let defaults = UserDefaults.standard
		let savedServer = defaults.string(forKey: Key.server) ?? ""
		customServer = savedServer
		let savedChoice = defaults.string(forKey: Key.serverChoice).flatMap(SponsorBlockServerChoice.init(rawValue:))
		let choice = savedChoice ?? SponsorBlockServerChoice.migrate(legacyAddress: savedServer)
		serverChoice = choice
		if savedChoice == nil { defaults.set(choice.rawValue, forKey: Key.serverChoice) }
	}

	public func reloadFromDefaults() {
		let defaults = UserDefaults.standard
		let savedServer = defaults.string(forKey: Key.server) ?? ""
		actions = Self.loadActions()
		serverChoice = defaults.string(forKey: Key.serverChoice).flatMap(SponsorBlockServerChoice.init(rawValue:))
			?? SponsorBlockServerChoice.migrate(legacyAddress: savedServer)
		customServer = savedServer
		minVotes = defaults.object(forKey: Key.minVotes) as? Int ?? -1
		showOnProgressBar = defaults.object(forKey: Key.showOnBar) as? Bool ?? true
		showSkipNotice = defaults.object(forKey: Key.showNotice) as? Bool ?? true
		isEnabled = defaults.object(forKey: Key.enabled) as? Bool ?? true
	}

	// MARK: Loading

	/// Called by the player when it installs an admitted online VOD source.
	/// A same-source backend reload keeps any in-flight or published lookup.
	public func selectPlayback(_ playback: SponsorBlockSource.Playback?) {
		guard requestedPlayback != playback else { return }
		requestedPlayback = playback
		reloadRequestedSource()
	}

	private func reloadRequestedSource() {
		fetchTask?.cancel()
		fetchTask = nil
		requestSerial &+= 1
		if isEnabled, let playback = requestedPlayback, let server {
			if contributionSource?.playback != playback || contributionSource?.server != server {
				contributionSource = SponsorBlockSource(playback: playback, server: server)
				segments = []
			}
		} else {
			contributionSource = nil
			segments = []
		}

		let categories = activeCategories
		guard let source = contributionSource, !categories.isEmpty else {
			segments = []
			isLoading = false
			return
		}

		let serial = requestSerial
		let minimumScore = minVotes
		isLoading = true
		fetchTask = Task { [weak self] in
			guard let self else { return }
			await self.fetch(source: source, categories: categories, minimumScore: minimumScore, serial: serial)
		}
	}

	private func fetch(
		source: SponsorBlockSource, categories: [SponsorCategory], minimumScore: Int, serial: UInt64
	) async {
		defer {
			if requestSerial == serial {
				isLoading = false
				fetchTask = nil
			}
		}
		do {
			let result = try await SponsorBlockService.shared.fetchSegments(source: source, categories: categories)
			guard !Task.isCancelled, requestSerial == serial else { return }
			let kept = result.filter { $0.locked || $0.votes >= minimumScore }
			segments = kept.sorted { $0.start < $1.start }
			logSegments(for: source, dropped: result.count - kept.count, minimumScore: minimumScore)
		} catch {
			guard !Task.isCancelled, !BiliAPIRetryPolicy.isCancellation(error),
				  requestSerial == serial else { return }
			PlayerLog.log("[SponsorBlock] fetch failed for \(source.videoID): \((error as NSError).code)")
			segments = []
		}
	}

	private func logSegments(for source: SponsorBlockSource, dropped: Int, minimumScore: Int) {
		let scores = dropped > 0 ? " (\(dropped) below score \(minimumScore))" : ""
		let server = source.server.host ?? "-"
		let part = source.cid
		let details = segments.map { segment in
			let action = action(for: segment.category).rawValue
			let locked = segment.locked ? ",locked" : ""
			let poi = segment.isPOI ? " POI" : ""
			let range = "\(segment.start)-\(segment.end)s"
			return "\(segment.category.apiValue)[\(action),v\(segment.votes)\(locked)] \(range)\(poi)"
		}.joined(separator: ", ")
		PlayerLog.log(
			"[SponsorBlock] \(segments.count) segment(s) for \(source.videoID) cid=\(part) "
				+ "server=\(server)\(scores): \(details)"
		)
	}

	// MARK: Skip evaluation (called from the player tick)

	/// A `.skip` segment under the playhead that has not been skipped this session.
	/// The tail guard is 0.3 s. The 1.5 s OP/ED guard made short segments unskippable because ticks missed their window.
	public func autoSkipSegment(at time: Double, excluding skipped: Set<String>) -> SponsorSegment? {
		guard isEnabled else { return nil }
		return segments.first { seg in
			!seg.isPOI
				&& action(for: seg.category) == .skip
				&& !skipped.contains(seg.uuid)
				&& time >= seg.start
				&& time < seg.end - 0.3
		}
	}

	/// The `.manual` range under the playhead, for the Skip button. POIs are markers only.
	public func manualSegment(at time: Double) -> SponsorSegment? {
		guard isEnabled else { return nil }
		return segments.first { seg in
			!seg.isPOI
				&& action(for: seg.category) == .manual
				&& time >= seg.start
				&& time < seg.end - 0.5
		}
	}

	/// The `.mute` range under the playhead. There is no tail guard: audio stays muted for the whole range.
	public func muteSegment(at time: Double) -> SponsorSegment? {
		guard isEnabled else { return nil }
		return segments.first { seg in
			!seg.isPOI
				&& action(for: seg.category) == .mute
				&& time >= seg.start
				&& time < seg.end
		}
	}

	/// Scrubber segments. POIs are drawn separately by `poiMarkers`.
	public var barSegments: [SponsorSegment] {
		guard isEnabled, showOnProgressBar else { return [] }
		return segments.filter { !$0.isPOI }
	}

	public var poiMarkers: [SponsorSegment] {
		guard isEnabled, showOnProgressBar else { return [] }
		return segments.filter { $0.isPOI }
	}

	// MARK: Stats + telemetry

	public func recordSkip(seconds: Double, uuid: String) {
		skippedCount += 1
		skippedSeconds += max(0, seconds)
		UserDefaults.standard.set(skippedCount, forKey: Key.skipCount)
		UserDefaults.standard.set(skippedSeconds, forKey: Key.skipSeconds)
		reportViewed(uuid: uuid)
	}

	public func revertSkip(seconds: Double) {
		let delta = seconds.isFinite ? max(0, seconds) : 0
		skippedCount = max(0, skippedCount - 1)
		skippedSeconds = max(0, skippedSeconds - delta)
		UserDefaults.standard.set(skippedCount, forKey: Key.skipCount)
		UserDefaults.standard.set(skippedSeconds, forKey: Key.skipSeconds)
	}

	/// A mute doesn't shorten the video, so it contributes only a view.
	public func recordMute(uuid: String) {
		reportViewed(uuid: uuid)
	}

	private func reportViewed(uuid: String) {
		guard let segment = publishedSegment(uuid: uuid) else { return }
		Task { [weak self] in
			guard self?.contributionSource == segment.source else { return }
			await SponsorBlockService.shared.reportViewed(segment: segment)
		}
	}

	private func publishedSegment(uuid: String) -> SponsorSegment? {
		segments.first { $0.uuid == uuid }
	}

	public func resetStats() {
		skippedCount = 0
		skippedSeconds = 0
		UserDefaults.standard.set(0, forKey: Key.skipCount)
		UserDefaults.standard.set(0.0, forKey: Key.skipSeconds)
	}

	public func setLoadedSegmentsForTesting(source: SponsorBlockSource, segments: [SponsorSegment]) {
		fetchTask?.cancel()
		fetchTask = nil
		requestSerial &+= 1
		requestedPlayback = source.playback
		contributionSource = source
		self.segments = segments.sorted { $0.start < $1.start }
		isLoading = false
	}

	public func restoreStatsForTesting(count: Int, seconds: Double) {
		skippedCount = max(0, count)
		skippedSeconds = seconds.isFinite ? max(0, seconds) : 0
		UserDefaults.standard.set(skippedCount, forKey: Key.skipCount)
		UserDefaults.standard.set(skippedSeconds, forKey: Key.skipSeconds)
	}

	// MARK: User ID

	/// Returns the private ID, creating it on first use. The public leaderboard ID is never needed on device.
	@discardableResult
	public func ensureUserID() -> String {
		if privateUserID.count >= 30 { return privateUserID }
		// 40 hex chars — comfortably over the 30-char server minimum.
		let bytes = (0..<20).map { _ in UInt8.random(in: .min ... .max) }
		privateUserID = bytes.map { String(format: "%02x", $0) }.joined()
		return privateUserID
	}

	// MARK: Persistence helpers

	private static func loadActions() -> [SponsorCategory: SponsorAction] {
		guard let raw = UserDefaults.standard.dictionary(forKey: Key.actions) as? [String: String] else { return [:] }
		var result: [SponsorCategory: SponsorAction] = [:]
		for (key, value) in raw {
			if let cat = SponsorCategory(rawValue: key), let act = SponsorAction(rawValue: value) {
				result[cat] = act
			}
		}
		return result
	}

	private func persistActions() {
		let raw = actions.reduce(into: [String: String]()) { $0[$1.key.rawValue] = $1.value.rawValue }
		UserDefaults.standard.set(raw, forKey: Key.actions)
	}
}

// MARK: - Contributions

extension SponsorBlockManager {
	public func submit(_ submission: SponsorBlockSubmission, source: SponsorBlockSource) async throws {
		try Task.checkCancellation()
		guard contributionSource == source else { throw SponsorBlockError.sourceChanged }
		let serial = requestSerial
		try await SponsorBlockService.shared.submit(submission, source: source, userID: ensureUserID())
		// The POST has been accepted even when the view or playback moved on.
		// Only its optional refresh still needs the original load authority.
		guard !Task.isCancelled, requestSerial == serial else { return }
		reloadRequestedSource()
	}

	public func vote(uuid: String, type: Int) async throws {
		try Task.checkCancellation()
		guard let segment = publishedSegment(uuid: uuid) else { throw SponsorBlockError.sourceChanged }
		try await SponsorBlockService.shared.vote(segment: segment, userID: ensureUserID(), type: type)
	}
}
