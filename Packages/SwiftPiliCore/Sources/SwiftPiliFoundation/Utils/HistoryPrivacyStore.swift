import Foundation
import Observation

public enum HistoryItemKind: String, CaseIterable, Identifiable, Hashable, Sendable {
	case all = ""
	case video = "archive"
	case bangumi = "pgc"
	case live = "live"
	case article = "article"

	public var id: String { rawValue }

	public var label: String {
		switch self {
		case .all: String(localized: "All")
		case .video: String(localized: "Videos")
		case .bangumi: String(localized: "Anime")
		case .live: String(localized: "Live")
		case .article: String(localized: "Articles")
		}
	}

	public static func from(business: String) -> HistoryItemKind {
		switch business.lowercased() {
		case "pgc": return .bangumi
		case "live": return .live
		case "article", "article-list": return .article
		default: return .video
		}
	}
}

@MainActor
@Observable
public final class HistoryPrivacyStore {
	public nonisolated static let defaultsKey = "history_recording_paused"
	public static let shared = HistoryPrivacyStore()

	public private(set) var isPaused: Bool
	public private(set) var isUpdating = false
	public var onError: (@MainActor @Sendable (String) -> Void)?

	private let defaults: UserDefaults

	public init(defaults: UserDefaults = .standard) {
		self.defaults = defaults
		self.isPaused = defaults.bool(forKey: Self.defaultsKey)
	}

	public nonisolated static var isRecordingPausedLocally: Bool {
		UserDefaults.standard.bool(forKey: defaultsKey)
	}

	public func applyLocalState(_ paused: Bool) {
		isPaused = paused
		defaults.set(paused, forKey: Self.defaultsKey)
	}

	public func syncFromCloud() async {
		guard AuthManager.shared.isLoggedIn else { return }
		do {
			let cloudPaused = try await UserAPI.getHistoryPaused()
			applyLocalState(cloudPaused)
		} catch {
			PlayerLog.log("[HistoryPrivacy] cloud sync failed: \(error)")
		}
	}

	@discardableResult
	public func setPaused(_ paused: Bool) async -> Bool {
		guard !isUpdating else { return false }
		let previous = isPaused
		applyLocalState(paused)

		guard AuthManager.shared.isLoggedIn else {
			return true
		}

		isUpdating = true
		defer { isUpdating = false }
		do {
			try await UserAPI.setHistoryPaused(paused)
			return true
		} catch {
			applyLocalState(previous)
			PlayerLog.log("[HistoryPrivacy] setPaused(\(paused)) failed: \(error)")
			onError?(error.localizedDescription)
			return false
		}
	}
}
