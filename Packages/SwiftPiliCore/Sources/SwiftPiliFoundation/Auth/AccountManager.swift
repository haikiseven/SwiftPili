import Foundation
import Observation

public struct StoredAccount: Codable, Identifiable, Equatable {
	public let mid: String
	public var name: String
	public var avatarURL: String?
	public var sessData: String
	public var biliJct: String
	public var ckMd5: String?
	public var sessionExpired: Bool?

	public var id: String { mid }

	public init(
		mid: String,
		name: String,
		avatarURL: String?,
		sessData: String,
		biliJct: String,
		ckMd5: String?,
		sessionExpired: Bool? = nil
	) {
		self.mid = mid
		self.name = name
		self.avatarURL = avatarURL
		self.sessData = sessData
		self.biliJct = biliJct
		self.ckMd5 = ckMd5
		self.sessionExpired = sessionExpired
	}
}

@MainActor
@Observable
public final class AccountManager {
	public static let shared = AccountManager()

	public private(set) var accounts: [StoredAccount] = []
	public private(set) var activeMid: String?
	public private(set) var identityRevision: UInt64 = 0

	public var activeAccount: StoredAccount? {
		guard let activeMid else { return nil }
		return accounts.first { $0.mid == activeMid }
	}

	public var expiredSessionAlert: String?

	private static let rosterKey = "accounts.v1"

	private init() {
		accounts = Self.loadRoster()
		activeMid = AuthManager.shared.dedeUserID
		if accounts.isEmpty,
		   let mid = activeMid,
		   let sessData = AuthManager.shared.sessData,
		   let biliJct = AuthManager.shared.biliJct {
			let jarCkMd5 = AuthManager.shared.ckMd5 ?? HTTPCookieStorage.shared.cookies?
				.first(where: { $0.name == "DedeUserID__ckMd5" && $0.domain.contains("bilibili.com") })?.value
			accounts = [
				StoredAccount(
					mid: mid,
					name: "",
					avatarURL: nil,
					sessData: sessData,
					biliJct: biliJct,
					ckMd5: jarCkMd5
				),
			]
			persist()
		}
	}

	public func upsert(mid: String, sessData: String, biliJct: String, ckMd5: String?) {
		identityRevision &+= 1
		if let index = accounts.firstIndex(where: { $0.mid == mid }) {
			accounts[index].sessData = sessData
			accounts[index].biliJct = biliJct
			if let ckMd5 {
				accounts[index].ckMd5 = ckMd5
			}
		} else {
			accounts.append(
				StoredAccount(
					mid: mid,
					name: "",
					avatarURL: nil,
					sessData: sessData,
					biliJct: biliJct,
					ckMd5: ckMd5
				)
			)
		}
		activeMid = mid
		persist()
		Task { await validateActiveSession() }
	}

	public func validateActiveSession() async {
		guard let expected = activeMid else { return }
		let revision = identityRevision
		guard let identity = try? await AuthAPI.sessionIdentity() else { return }
		guard !Task.isCancelled, identityRevision == revision, activeMid == expected else { return }
		let valid = identity.isLogin && identity.mid.map(String.init) == expected
		if let index = accounts.firstIndex(where: { $0.mid == expected }) {
			let flaggedExpired = accounts[index].sessionExpired == true
			if flaggedExpired == valid {
				accounts[index].sessionExpired = valid ? nil : true
				persist()
			}
		}
		if valid {
			PlayerLog.log("[Account] session validated: mid=\(expected)")
		} else {
			let name = accounts.first(where: { $0.mid == expected })?.name ?? ""
			let midDescription = identity.mid.map(String.init) ?? "nil"
			PlayerLog.log(
				"[Account] ⚠️ session for \(name.isEmpty ? expected : name) is DEAD "
					+ "(isLogin=\(identity.isLogin) mid=\(midDescription)) — re-login required"
			)
			expiredSessionAlert = name.isEmpty ? "UID \(expected)" : name
		}
	}

	public func noteUserInfo(_ user: UserInfo) {
		guard let index = accounts.firstIndex(where: { $0.mid == String(user.mid) }),
			  accounts[index].name != user.name || accounts[index].avatarURL != user.face else { return }
		accounts[index].name = user.name
		accounts[index].avatarURL = user.face
		persist()
	}

	public func switchTo(_ mid: String) {
		guard mid != activeMid,
			  let account = accounts.first(where: { $0.mid == mid }) else { return }
		PlayerLog.log("[Account] switching to \(account.name.isEmpty ? mid : account.name)")
		AuthManager.shared.loginWithCookies(
			sessData: account.sessData,
			biliJct: account.biliJct,
			dedeUserID: account.mid,
			ckMd5: account.ckMd5
		)
	}

	public func remove(_ mid: String) {
		if mid == activeMid {
			AuthManager.shared.logout()
			return
		}
		accounts.removeAll { $0.mid == mid }
		persist()
	}

	public func noteLogout() {
		identityRevision &+= 1
		if let mid = activeMid {
			accounts.removeAll { $0.mid == mid }
			persist()
		}
		activeMid = nil
	}

	private func persist() {
		if let data = try? JSONEncoder().encode(accounts),
		   let json = String(data: data, encoding: .utf8) {
			KeychainService.set(key: Self.rosterKey, value: json)
		}
	}

	private static func loadRoster() -> [StoredAccount] {
		guard let json = KeychainService.get(key: rosterKey),
			  let data = json.data(using: .utf8),
			  let list = try? JSONDecoder().decode([StoredAccount].self, from: data) else { return [] }
		return list
	}
}
