import Foundation
import Observation

@MainActor
@Observable
final class MineViewModel {
	var userInfo: UserInfo?
	var userStat: UserStatResult?
	var history: [HistoryResult.HistoryItem] {
		historyAccount == BlocklistManager.AccountSource.capture() ? recentHistory : []
	}
	private var recentHistory: [HistoryResult.HistoryItem] = []
	private(set) var historyAccount: BlocklistManager.AccountSource?
	var favorites: [FavoriteFolderResult.FavoriteFolder] = []
	var isLoading = false

	@ObservationIgnored private var authManager: AuthManager
	@ObservationIgnored private var accountManager: AccountManager
	@ObservationIgnored private var profileRequest: UUID?
	@ObservationIgnored private var historyRequest: UUID?

	init(
		authManager: AuthManager = .shared,
		accountManager: AccountManager = .shared
	) {
		self.authManager = authManager
		self.accountManager = accountManager
	}

	func bind(authManager: AuthManager, accountManager: AccountManager) {
		self.authManager = authManager
		self.accountManager = accountManager
	}

	func load() async {
		guard !Task.isCancelled else { return }
		let request = UUID()
		let session = authManager.sessionGeneration
		let revision = accountManager.identityRevision
		profileRequest = request
		func current() -> Bool {
			!Task.isCancelled && profileRequest == request && authManager.isLoggedIn
				&& authManager.sessionGeneration == session && accountManager.identityRevision == revision
		}
		isLoading = true
		defer { if profileRequest == request { isLoading = false } }

		guard authManager.isLoggedIn else { return }

		let mid = Int(authManager.dedeUserID ?? "0") ?? 0

		async let fetchedStat: UserStatResult? = mid > 0 ? (try? await UserAPI.getStat()) : nil
		var resolvedInfo: UserInfo?
		do {
			let info = try await UserAPI.getMyInfo()
			guard current(), mid == 0 || info.mid == mid else { return }
			resolvedInfo = info
		} catch {
			guard current() else { return }
			PlayerLog.log("[MineVM] getMyInfo failed: \(error), trying getUserInfo with mid=\(mid)")
		}

		if resolvedInfo == nil, userInfo == nil, mid > 0 {
			do {
				let info = try await UserAPI.getUserInfo(mid: mid)
				guard current(), info.mid == mid else { return }
				resolvedInfo = info
			} catch {
				guard current() else { return }
				PlayerLog.log("[MineVM] getUserInfo fallback failed: \(error)")
			}
		}

		let counts = await fetchedStat
		guard current() else { return }
		if let info = resolvedInfo {
			userInfo = info
			accountManager.noteUserInfo(info)
		}
		if let counts { userStat = counts }
	}

	func clearHistory() {
		historyRequest = nil
		recentHistory = []
		historyAccount = nil
	}

	func loadHistory() async {
		guard !Task.isCancelled, let account = BlocklistManager.AccountSource.capture() else { return }
		let request = UUID()
		historyRequest = request
		do {
			let result = try await UserAPI.getHistory()
			guard !Task.isCancelled, historyRequest == request, account == BlocklistManager.AccountSource.capture() else { return }
			recentHistory = result.list ?? []
			historyAccount = account
		} catch {
			guard !Task.isCancelled, !BiliAPIRetryPolicy.isCancellation(error), !error.isCancellation else { return }
			PlayerLog.log("[MineVM] load history failed: \(error)")
		}
	}

	func updateUsername(_ name: String) async throws {
		do {
			_ = try await UserAPI.updateUsername(name)
			PlayerLog.log("[Profile] username updated → \(name) (6 coins deducted)")
			await load()
		} catch {
			PlayerLog.log("[Profile] rename failed: \(error)")
			throw error
		}
	}

	func updateSignature(_ signature: String) async throws {
		do {
			_ = try await UserAPI.updateSignature(signature)
			PlayerLog.log("[Profile] signature updated (\(signature.count) chars)")
			await load()
		} catch {
			PlayerLog.log("[Profile] signature update failed: \(error)")
			throw error
		}
	}

	func updateAvatar(jpegData: Data) async throws {
		do {
			try await UploadAPI.updateAvatar(jpegData)
			await load()
		} catch {
			PlayerLog.log("[Profile] avatar update failed: \(error)")
			throw error
		}
	}
}
