import Foundation
import Observation

/// Collection subscription state shared by the episode drawer and creator pages.
@MainActor
@Observable
public final class SeasonSubscriptionStore {
	public enum NoticeStyle: Sendable {
		case success
		case warning
		case error
	}

	public static let shared = SeasonSubscriptionStore()

	public typealias AccountSource = BlocklistManager.AccountSource

	public private(set) var states: [Int: Bool] = [:]
	public private(set) var pending: Set<Int> = []
	public var onNotice: (@MainActor @Sendable (_ message: String, _ style: NoticeStyle) -> Void)?
	@ObservationIgnored private var resolving: Set<Int> = []
	@ObservationIgnored private var source: AccountSource?

	public init() {}

	/// Pure read; safe inside `ObservationBinder.derive`.
	public func isSubscribed(_ seasonId: Int) -> Bool? {
		states[seasonId]
	}

	public func isPending(_ seasonId: Int) -> Bool {
		pending.contains(seasonId)
	}

	/// Resolves the state lazily from any archive that belongs to the season.
	public func resolve(seasonId: Int, aid: Int) {
		guard seasonId > 0, aid > 0 else { return }
		syncAccount()
		guard let source, states[seasonId] == nil, !resolving.contains(seasonId) else { return }
		resolving.insert(seasonId)
		Task { @MainActor [weak self] in
			let result = try? await UserAPI.archiveRelation(aid: aid)
			guard let self else { return }
			self.resolving.remove(seasonId)
			guard self.currentSource() == source, let subscribed = result?.seasonFav else { return }
			self.states[seasonId] = subscribed
		}
	}

	/// Returns the new state, or nil when the request was rejected or failed.
	@discardableResult
	public func toggle(seasonId: Int) async -> Bool? {
		syncAccount()
		guard let source else {
			onNotice?(String(localized: "Sign in to subscribe"), .warning)
			return nil
		}
		guard !pending.contains(seasonId) else { return nil }
		let target = !(states[seasonId] ?? false)
		pending.insert(seasonId)
		defer { pending.remove(seasonId) }
		do {
			if target {
				try await UserAPI.collectFavoriteSeason(seasonId: seasonId)
			} else {
				try await UserAPI.uncollectFavoriteSeason(seasonId: seasonId)
			}
			guard currentSource() == source else { return nil }
			states[seasonId] = target
			onNotice?(
				target ? String(localized: "Collection subscribed") : String(localized: "Unsubscribed"),
				.success
			)
			return target
		} catch {
			guard currentSource() == source else { return nil }
			onNotice?(error.localizedDescription, .error)
			return nil
		}
	}

	public func record(seasonId: Int, subscribed: Bool) {
		syncAccount()
		guard source != nil else { return }
		states[seasonId] = subscribed
	}

	private func currentSource() -> AccountSource? {
		AccountSource.capture()
	}

	private func syncAccount() {
		let current = currentSource()
		guard current != source else { return }
		source = current
		resolving.removeAll()
		if !states.isEmpty { states.removeAll() }
	}
}
