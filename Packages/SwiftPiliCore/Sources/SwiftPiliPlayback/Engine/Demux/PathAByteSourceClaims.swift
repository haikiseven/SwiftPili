import Foundation

public final class PathAByteSourceClaims: @unchecked Sendable {
	private let lock = NSLock()
	private var tokens: [MediaByteRangeStore.ClaimToken: MediaByteRangeStore] = [:]

	public func insert(_ token: MediaByteRangeStore.ClaimToken?, store: MediaByteRangeStore) {
		guard let token else { return }
		lock.lock()
		tokens[token] = store
		lock.unlock()
	}

	public func release(_ token: MediaByteRangeStore.ClaimToken?) {
		guard let token else { return }
		lock.lock()
		let store = tokens.removeValue(forKey: token)
		lock.unlock()
		store?.release(token)
	}

	public func releaseAll() {
		lock.lock()
		let held = tokens
		tokens.removeAll()
		lock.unlock()
		for (token, store) in held { store.release(token) }
	}

	deinit { releaseAll() }
}
