import Foundation
import Observation
import UIKit

/// Collection subscription state shared by the episode drawer and creator pages.
@MainActor
@Observable
final class SeasonSubscriptionStore {
	static let shared = SeasonSubscriptionStore()
	private static let maxCachedStates = 512

	typealias AccountSource = BlocklistManager.AccountSource

	private(set) var states: [Int: Bool] = [:]
	private(set) var pending: Set<Int> = []
	@ObservationIgnored private var stateOrder: [Int] = []
	@ObservationIgnored private var resolving: Set<Int> = []
	@ObservationIgnored private var source: AccountSource?
	@ObservationIgnored private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?

	init() {
		memoryWarningObserver = NotificationCenter.default.addObserver(
			forName: UIApplication.didReceiveMemoryWarningNotification,
			object: nil,
			queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated {
				self?.purgeCachedStates()
			}
		}
	}

	deinit {
		if let memoryWarningObserver {
			NotificationCenter.default.removeObserver(memoryWarningObserver)
		}
	}

	func purgeCachedStates() {
		guard !states.isEmpty else { return }
		states.removeAll()
		stateOrder.removeAll()
	}

	private func storeState(_ subscribed: Bool, for seasonId: Int) {
		states[seasonId] = subscribed
		stateOrder.removeAll { $0 == seasonId }
		stateOrder.append(seasonId)
		while stateOrder.count > Self.maxCachedStates {
			states.removeValue(forKey: stateOrder.removeFirst())
		}
	}

	/// Pure read; safe inside `ObservationBinder.derive`.
	func isSubscribed(_ seasonId: Int) -> Bool? {
		states[seasonId]
	}

	func isPending(_ seasonId: Int) -> Bool {
		pending.contains(seasonId)
	}

	/// Resolves the state lazily from any archive that belongs to the season.
	func resolve(seasonId: Int, aid: Int) {
		guard seasonId > 0, aid > 0 else { return }
		syncAccount()
		guard let source, states[seasonId] == nil, !resolving.contains(seasonId) else { return }
		resolving.insert(seasonId)
		Task { @MainActor [weak self] in
			let result = try? await UserAPI.archiveRelation(aid: aid)
			guard let self else { return }
			self.resolving.remove(seasonId)
			guard self.currentSource() == source, let subscribed = result?.seasonFav else { return }
			self.storeState(subscribed, for: seasonId)
		}
	}

	/// Returns the new state, or nil when the request was rejected or failed.
	@discardableResult
	func toggle(seasonId: Int) async -> Bool? {
		syncAccount()
		guard let source else {
			AppNoticeCenter.shared.show(String(localized: "Sign in to subscribe"), style: .warning)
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
			storeState(target, for: seasonId)
			AppNoticeCenter.shared.show(
				target ? String(localized: "Collection subscribed") : String(localized: "Unsubscribed"),
				style: .success
			)
			return target
		} catch {
			guard currentSource() == source else { return nil }
			AppNoticeCenter.shared.showError(error.localizedDescription)
			return nil
		}
	}

	func record(seasonId: Int, subscribed: Bool) {
		syncAccount()
		guard source != nil else { return }
		storeState(subscribed, for: seasonId)
	}

	private func currentSource() -> AccountSource? {
		AccountSource.capture()
	}

	private func syncAccount() {
		let current = currentSource()
		guard current != source else { return }
		source = current
		resolving.removeAll()
		stateOrder.removeAll()
		if !states.isEmpty { states.removeAll() }
	}
}
