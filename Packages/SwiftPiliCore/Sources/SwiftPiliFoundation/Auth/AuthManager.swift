import Foundation
import Observation
import os

public struct CapturedLoginCookies: Sendable {
	public let sessData: String?
	public let biliJct: String?
	public let dedeUserID: String?
	public let ckMd5: String?
}

@Observable
public final class AuthManager: @unchecked Sendable {
	public static let shared = AuthManager()

	public private(set) var isLoggedIn = false

	private let sessionIdentity = OSAllocatedUnfairLock(initialState: UUID())
	public var sessionGeneration: UUID { sessionIdentity.withLock { $0 } }

	public enum UserIDCache: Sendable {
		case unread
		case resolved(String?)

		public mutating func resolve(_ read: () -> KeychainService.Lookup) -> String? {
			if case .resolved(let value) = self { return value }
			switch read() {
			case .value(let value):
				self = .resolved(value)
				return value
			case .notFound:
				self = .resolved(nil)
				return nil
			case .unavailable:
				// A locked device or a transient Keychain failure can recover on a later read.
				return nil
			}
		}
	}

	private let cachedSessData = OSAllocatedUnfairLock(initialState: UserIDCache.unread)
	private let cachedBiliJct = OSAllocatedUnfairLock(initialState: UserIDCache.unread)
	private let cachedDedeUserID = OSAllocatedUnfairLock(initialState: UserIDCache.unread)
	private let cachedCkMd5 = OSAllocatedUnfairLock(initialState: UserIDCache.unread)
	private let cookieSyncTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

	public var sessData: String? {
		cachedSessData.withLock { $0.resolve { KeychainService.lookup(key: "SESSDATA") } }
	}
	public var biliJct: String? {
		cachedBiliJct.withLock { $0.resolve { KeychainService.lookup(key: "bili_jct") } }
	}
	public var dedeUserID: String? {
		cachedDedeUserID.withLock { $0.resolve { KeychainService.lookup(key: "DedeUserID") } }
	}
	public var ckMd5: String? {
		cachedCkMd5.withLock { $0.resolve { KeychainService.lookup(key: "DedeUserID__ckMd5") } }
	}

	private func cacheCredentials(sessData: String?, biliJct: String?, dedeUserID: String?, ckMd5: String?) {
		cachedSessData.withLock { $0 = .resolved(sessData) }
		cachedBiliJct.withLock { $0 = .resolved(biliJct) }
		cachedDedeUserID.withLock { $0 = .resolved(dedeUserID) }
		cachedCkMd5.withLock { $0 = .resolved(ckMd5) }
	}

	private init() {
		if let sessData = self.sessData {
			isLoggedIn = true
			let generation = sessionGeneration
			let task = Task.detached(priority: .utility) { [weak self] in
				guard let self, !Task.isCancelled, self.sessionGeneration == generation else { return }
				self.restoreCookies(sessData: sessData, expectedGeneration: generation)
			}
			cookieSyncTask.withLock { $0 = task }
		}
	}

	public func ensureCookiesReady() async {
		let task = cookieSyncTask.withLock { $0 }
		await task?.value
	}

	public var refreshToken: String? {
		KeychainService.get(key: "ac_time_value")
	}

	@MainActor
	public func loginWithCookies(
		sessData: String,
		biliJct: String,
		dedeUserID: String,
		ckMd5: String? = nil,
		refreshToken: String? = nil
	) {
		sessionIdentity.withLock { $0 = UUID() }
		cookieSyncTask.withLock { task in
			task?.cancel()
			task = nil
		}
		KeychainService.set(key: "SESSDATA", value: sessData)
		KeychainService.set(key: "bili_jct", value: biliJct)
		KeychainService.set(key: "DedeUserID", value: dedeUserID)
		if let ckMd5 {
			KeychainService.set(key: "DedeUserID__ckMd5", value: ckMd5)
		} else {
			KeychainService.delete(key: "DedeUserID__ckMd5")
		}
		if let refreshToken, !refreshToken.isEmpty {
			KeychainService.set(key: "ac_time_value", value: refreshToken)
		}
		cacheCredentials(sessData: sessData, biliJct: biliJct, dedeUserID: dedeUserID, ckMd5: ckMd5)
		isLoggedIn = true
		syncCookiesToStorage(sessData: sessData, biliJct: biliJct, dedeUserID: dedeUserID, ckMd5: ckMd5)
		AccountManager.shared.upsert(mid: dedeUserID, sessData: sessData, biliJct: biliJct, ckMd5: ckMd5)
		Task.detached(priority: .utility) {
			await BuvidManager.ensureWebTicket(force: true)
		}
	}

	@MainActor
	public func logout() {
		sessionIdentity.withLock { $0 = UUID() }
		cookieSyncTask.withLock { task in
			task?.cancel()
			task = nil
		}
		KeychainService.delete(key: "SESSDATA")
		KeychainService.delete(key: "bili_jct")
		KeychainService.delete(key: "DedeUserID")
		KeychainService.delete(key: "DedeUserID__ckMd5")
		KeychainService.delete(key: "ac_time_value")
		cacheCredentials(sessData: nil, biliJct: nil, dedeUserID: nil, ckMd5: nil)
		isLoggedIn = false
		clearCookies()
		AccountManager.shared.noteLogout()
	}

	private func restoreCookies(sessData: String, expectedGeneration: UUID) {
		defer {
			cookieSyncTask.withLock { task in
				if self.sessionGeneration == expectedGeneration { task = nil }
			}
		}
		guard let biliJct, let dedeUserID, !Task.isCancelled, sessionGeneration == expectedGeneration else { return }
		syncCookiesToStorage(sessData: sessData, biliJct: biliJct, dedeUserID: dedeUserID, ckMd5: ckMd5)
	}

	private func syncCookiesToStorage(sessData: String, biliJct: String, dedeUserID: String, ckMd5: String?) {
		clearCookies()
		var cookies: [(String, String)] = [
			("SESSDATA", sessData),
			("bili_jct", biliJct),
			("DedeUserID", dedeUserID),
		]
		if let ckMd5 {
			cookies.append(("DedeUserID__ckMd5", ckMd5))
		}

		for (name, value) in cookies {
			let properties: [HTTPCookiePropertyKey: Any] = [
				.name: name,
				.value: value,
				.domain: ".bilibili.com",
				.path: "/",
				.secure: "TRUE",
				.expires: Date.distantFuture,
			]
			if let cookie = HTTPCookie(properties: properties) {
				HTTPCookieStorage.shared.setCookie(cookie)
			}
		}
		PlayerLog.log("[Auth] Cookies synced to HTTPCookieStorage")
	}

	public static func captureLoginCookies(from cookies: [HTTPCookie]) -> CapturedLoginCookies {
		var byName: [String: [String]] = [:]
		for cookie in cookies {
			byName[cookie.name, default: []].append(cookie.value)
		}
		func pick(_ name: String, avoiding active: String?) -> String? {
			guard let values = byName[name], !values.isEmpty else { return nil }
			if values.count > 1, let active,
			   let fresh = values.last(where: { $0 != active }) {
				return fresh
			}
			return values.last
		}
		let active = AuthManager.shared
		let dedeUserID = pick("DedeUserID", avoiding: active.dedeUserID)
		var ckMd5 = pick("DedeUserID__ckMd5", avoiding: active.ckMd5)
		if let dedeUserID, dedeUserID != active.dedeUserID,
		   let capturedCkMd5 = ckMd5, capturedCkMd5 == active.ckMd5 {
			ckMd5 = nil
		}
		return CapturedLoginCookies(
			sessData: pick("SESSDATA", avoiding: active.sessData),
			biliJct: pick("bili_jct", avoiding: active.biliJct),
			dedeUserID: dedeUserID,
			ckMd5: ckMd5
		)
	}

	private func clearCookies() {
		guard let cookies = HTTPCookieStorage.shared.cookies else { return }
		for cookie in cookies where cookie.domain.contains("bilibili.com") {
			if ["SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5"].contains(cookie.name) {
				HTTPCookieStorage.shared.deleteCookie(cookie)
			}
		}
	}
}
