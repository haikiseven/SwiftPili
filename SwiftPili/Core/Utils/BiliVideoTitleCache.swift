import Foundation
import UIKit

struct TitleLookupLedger: Sendable {
	enum Action: Equatable, Sendable {
		case serve(String)
		case fetch
		case join
		case giveUp
	}

	private static let maxTitles = 512
	private static let maxFailed = 256

	private var titles: [String: String] = [:]
	private var titleOrder: [String] = []
	private var inFlight: Set<String> = []
	private var failed: Set<String> = []
	private var failedOrder: [String] = []

	mutating func request(_ key: String) -> Action {
		if let title = titles[key] {
			titleOrder.removeAll { $0 == key }
			titleOrder.append(key)
			return .serve(title)
		}
		if inFlight.contains(key) { return .join }
		if failed.contains(key) { return .giveUp }
		inFlight.insert(key)
		return .fetch
	}

	mutating func store(_ title: String, for key: String) {
		inFlight.remove(key)
		guard !title.isEmpty else {
			recordFailure(key)
			return
		}
		titles[key] = title
		titleOrder.removeAll { $0 == key }
		titleOrder.append(key)
		while titleOrder.count > Self.maxTitles {
			titles.removeValue(forKey: titleOrder.removeFirst())
		}
	}

	mutating func noteFailure(for key: String) {
		inFlight.remove(key)
		recordFailure(key)
	}

	private mutating func recordFailure(_ key: String) {
		failed.insert(key)
		failedOrder.removeAll { $0 == key }
		failedOrder.append(key)
		while failedOrder.count > Self.maxFailed {
			failed.remove(failedOrder.removeFirst())
		}
	}

	mutating func clearCached() {
		titles.removeAll()
		titleOrder.removeAll()
		failed.removeAll()
		failedOrder.removeAll()
	}

	func cachedTitle(_ key: String) -> String? { titles[key] }
}

actor BiliVideoTitleCache {
	static let shared = BiliVideoTitleCache()

	private var ledger = TitleLookupLedger()
	private var tasks: [String: Task<String?, Never>] = [:]
	private nonisolated(unsafe) var memoryWarningObserver: NSObjectProtocol?

	init() {
		memoryWarningObserver = NotificationCenter.default.addObserver(
			forName: UIApplication.didReceiveMemoryWarningNotification,
			object: nil,
			queue: .main
		) { [weak self] _ in
			Task { await self?.clearCached() }
		}
	}

	deinit {
		if let memoryWarningObserver {
			NotificationCenter.default.removeObserver(memoryWarningObserver)
		}
	}

	func clearCached() {
		ledger.clearCached()
	}

	func title(for id: VideoID) async -> String? {
		let key = id.queryParam
		switch ledger.request(key) {
		case .serve(let title):
			return title
		case .giveUp:
			return nil
		case .join:
			guard let existing = tasks[key] else {
				return ledger.cachedTitle(key)
			}
			return await existing.value
		case .fetch:
			let task = Task<String?, Never> { [weak self] in
				let fetched = try? await VideoAPI.getVideoInfo(id: id)
				await self?.finish(key: key, title: fetched?.title)
				return fetched?.title
			}
			tasks[key] = task
			let result = await task.value
			tasks[key] = nil
			return result
		}
	}

	private func finish(key: String, title: String?) {
		if let title, !title.isEmpty {
			ledger.store(title, for: key)
		} else {
			ledger.noteFailure(for: key)
		}
	}
}
