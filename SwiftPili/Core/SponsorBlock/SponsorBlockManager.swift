import Foundation
import Observation

/// Central state + settings for the SponsorBlock feature. Mirrors the shape
/// of `BlocklistManager`: an `@Observable` singleton the player and the
/// settings screen both read.
///
/// The player consults `segments`, `action(for:)`, and the skip helpers on
/// its clock tick; the settings screen binds the persisted preferences.
/// `isEnabled` is the single global switch — off means no fetch, no skip,
/// no bar coloring, no submitting.
@MainActor
@Observable
final class SponsorBlockManager {
    static let shared = SponsorBlockManager()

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

    /// The single master button. Off = the whole feature is inert.
    var isEnabled: Bool = UserDefaults.standard.object(forKey: Key.enabled) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Key.enabled)
            guard isEnabled != oldValue else { return }
            reloadRequestedSource()
        }
    }

    // MARK: Preferences

    /// Draw the segments as colored bands on the scrubber.
    var showOnProgressBar: Bool = UserDefaults.standard.object(forKey: Key.showOnBar) as? Bool ?? true {
        didSet { UserDefaults.standard.set(showOnProgressBar, forKey: Key.showOnBar) }
    }

    /// Show a "Skipped …" toast when a segment auto-skips.
    var showSkipNotice: Bool = UserDefaults.standard.object(forKey: Key.showNotice) as? Bool ?? true {
        didSet { UserDefaults.standard.set(showSkipNotice, forKey: Key.showNotice) }
    }

    var serverChoice: SponsorBlockServerChoice {
        didSet {
            guard serverChoice != oldValue else { return }
            UserDefaults.standard.set(serverChoice.rawValue, forKey: Key.serverChoice)
            reloadRequestedSource()
        }
    }

    /// Keep the saved custom address independently of which preset is active.
    var customServer: String {
        didSet {
            guard customServer != oldValue else { return }
            UserDefaults.standard.set(customServer, forKey: Key.server)
            if serverChoice == .custom { reloadRequestedSource() }
        }
    }

    private var server: URL? {
        SponsorBlockServerChoice.endpoint(for: serverChoice.hostname ?? customServer)
    }

    /// Minimum community score a segment needs to be used (drawn / skipped).
    /// The server already withholds anything ≤ −2 (removed), so the useful
    /// range is: −1 = include the server's floor (down-voted), 0 = hide
    /// down-voted, 1 = only up-voted. `locked` (VIP) segments always pass.
    /// Default −1 keeps the pre-setting behavior. Applied at fetch time; a
    /// change refetches the current video so it takes effect immediately.
    var minVotes: Int = UserDefaults.standard.object(forKey: Key.minVotes) as? Int ?? -1 {
        didSet {
            UserDefaults.standard.set(minVotes, forKey: Key.minVotes)
            reloadRequestedSource()
        }
    }

    /// Private user ID — required to submit or vote. Generated lazily so a
    /// user who never contributes never creates one.
    var privateUserID: String = UserDefaults.standard.string(forKey: Key.userID) ?? "" {
        didSet { UserDefaults.standard.set(privateUserID, forKey: Key.userID) }
    }

    // MARK: Per-category actions

    private var actions: [SponsorCategory: SponsorAction] = SponsorBlockManager.loadActions()

    func action(for category: SponsorCategory) -> SponsorAction {
        actions[category] ?? category.defaultAction
    }

    func setAction(_ action: SponsorAction, for category: SponsorCategory) {
        actions[category] = action
        persistActions()
        // A newly enabled/disabled category changes what should be on the
        // bar and skipped — refetch the current video if one is loaded.
        reloadRequestedSource()
    }

    /// Categories that aren't `.disabled` — the set actually fetched/drawn.
    private var activeCategories: [SponsorCategory] {
        SponsorCategory.allCases.filter { action(for: $0) != .disabled }
    }

    // MARK: Stats

    private(set) var skippedCount: Int = UserDefaults.standard.integer(forKey: Key.skipCount)
    private(set) var skippedSeconds: Double = UserDefaults.standard.double(forKey: Key.skipSeconds)

    // MARK: Loaded segments

    /// Exact video/server captured by a submission draft. A lookup result
    /// is optional: an empty or failed GET doesn't prevent contributing.
    private(set) var contributionSource: SponsorBlockSource?

    /// Every segment carries its origin. Replacing the contribution source
    /// clears the previous intervals in the same main-actor operation.
    private(set) var segments: [SponsorSegment] = []
    private(set) var isLoading = false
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

    func reloadFromDefaults() {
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
    func selectPlayback(_ playback: SponsorBlockSource.Playback?) {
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
            // The score threshold never hides a locked segment.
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

    /// A segment to auto-skip past: playback is inside a `.skip` range
    /// (not a POI) we haven't already skipped this session.
    ///
    /// The tail guard is a small fixed 0.3s — just enough to avoid a
    /// pointless micro-seek when the playhead is already at the very end —
    /// NOT the 1.5s the anime OP/ED path uses. A 1.5s guard made short
    /// SponsorBlock segments (2–4s interaction / 三连 reminders, and
    /// anything ≤1.5s) unskippable: their [start, end−1.5) window is tiny
    /// or empty, so a clock tick would routinely miss it. That was the main
    /// cause of "sometimes doesn't skip".
    func autoSkipSegment(at time: Double, excluding skipped: Set<String>) -> SponsorSegment? {
        guard isEnabled else { return nil }
        return segments.first { seg in
            !seg.isPOI
                && action(for: seg.category) == .skip
                && !skipped.contains(seg.uuid)
                && time >= seg.start
                && time < seg.end - 0.3
        }
    }

    /// The `.manual` range currently under the playhead, for the on-screen
    /// "Skip …" button. POIs are markers only, not offered here.
    func manualSegment(at time: Double) -> SponsorSegment? {
        guard isEnabled else { return nil }
        return segments.first { seg in
            !seg.isPOI
                && action(for: seg.category) == .manual
                && time >= seg.start
                && time < seg.end - 0.5
        }
    }

    /// The `.mute` range currently under the playhead. Unlike skip there is
    /// no tail guard — audio stays muted through the whole range, restored
    /// only once playback leaves it.
    func muteSegment(at time: Double) -> SponsorSegment? {
        guard isEnabled else { return nil }
        return segments.first { seg in
            !seg.isPOI
                && action(for: seg.category) == .mute
                && time >= seg.start
                && time < seg.end
        }
    }

    /// Segments to draw on the scrubber (excludes POIs, which are drawn as
    /// point markers via `poiMarkers`).
    var barSegments: [SponsorSegment] {
        guard isEnabled, showOnProgressBar else { return [] }
        return segments.filter { !$0.isPOI }
    }

    var poiMarkers: [SponsorSegment] {
        guard isEnabled, showOnProgressBar else { return [] }
        return segments.filter { $0.isPOI }
    }

    // MARK: Stats + telemetry

    func recordSkip(seconds: Double, uuid: String) {
        skippedCount += 1
        skippedSeconds += max(0, seconds)
        UserDefaults.standard.set(skippedCount, forKey: Key.skipCount)
        UserDefaults.standard.set(skippedSeconds, forKey: Key.skipSeconds)
        reportViewed(uuid: uuid)
    }

    func revertSkip(seconds: Double) {
        let delta = seconds.isFinite ? max(0, seconds) : 0
        skippedCount = max(0, skippedCount - 1)
        skippedSeconds = max(0, skippedSeconds - delta)
        UserDefaults.standard.set(skippedCount, forKey: Key.skipCount)
        UserDefaults.standard.set(skippedSeconds, forKey: Key.skipSeconds)
    }

    /// A mute doesn't shorten the video, so it contributes only a view.
    func recordMute(uuid: String) {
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

    func resetStats() {
        skippedCount = 0
        skippedSeconds = 0
        UserDefaults.standard.set(0, forKey: Key.skipCount)
        UserDefaults.standard.set(0.0, forKey: Key.skipSeconds)
    }

    func setLoadedSegmentsForTesting(source: SponsorBlockSource, segments: [SponsorSegment]) {
        fetchTask?.cancel()
        fetchTask = nil
        requestSerial &+= 1
        requestedPlayback = source.playback
        contributionSource = source
        self.segments = segments.sorted { $0.start < $1.start }
        isLoading = false
    }

    func restoreStatsForTesting(count: Int, seconds: Double) {
        skippedCount = max(0, count)
        skippedSeconds = seconds.isFinite ? max(0, seconds) : 0
        UserDefaults.standard.set(skippedCount, forKey: Key.skipCount)
        UserDefaults.standard.set(skippedSeconds, forKey: Key.skipSeconds)
    }

    // MARK: User ID

    /// Returns the existing private ID, generating and persisting one on
    /// first use. The public leaderboard ID (SHA-256 ×5000) is never needed
    /// client-side, so it isn't computed.
    @discardableResult
    func ensureUserID() -> String {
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
    func submit(_ submission: SponsorBlockSubmission, source: SponsorBlockSource) async throws {
        try Task.checkCancellation()
        guard contributionSource == source else { throw SponsorBlockError.sourceChanged }
        let serial = requestSerial
        try await SponsorBlockService.shared.submit(submission, source: source, userID: ensureUserID())
        // The POST has been accepted even when the view or playback moved on.
        // Only its optional refresh still needs the original load authority.
        guard !Task.isCancelled, requestSerial == serial else { return }
        reloadRequestedSource()
    }

    func vote(uuid: String, type: Int) async throws {
        try Task.checkCancellation()
        guard let segment = publishedSegment(uuid: uuid) else { throw SponsorBlockError.sourceChanged }
        try await SponsorBlockService.shared.vote(segment: segment, userID: ensureUserID(), type: type)
    }
}
