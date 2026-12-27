import Foundation
import Security

public enum KeychainService {
	private static let service = "com.swiftpili.app"

	nonisolated(unsafe) private static let accessibility =
		kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

	@discardableResult
	public static func set(key: String, value: String) -> OSStatus {
		guard let data = value.data(using: .utf8) else { return errSecParam }

		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: key,
		]

		let deleteStatus = SecItemDelete(query as CFDictionary)
		if deleteStatus != errSecSuccess && deleteStatus != errSecItemNotFound {
			#if DEBUG
			print("[Keychain] delete before set key=\(key) status=\(deleteStatus)")
			#endif
		}

		var newItem = query
		newItem[kSecValueData as String] = data
		newItem[kSecAttrAccessible as String] = accessibility
		let addStatus = SecItemAdd(newItem as CFDictionary, nil)
		if addStatus != errSecSuccess {
			#if DEBUG
			print("[Keychain] set key=\(key) status=\(addStatus)")
			#endif
		}
		return addStatus
	}

	public enum Lookup: Sendable {
		case value(String)
		case notFound
		case unavailable
	}

	public static func get(key: String) -> String? {
		guard case .value(let value) = lookup(key: key) else { return nil }
		return value
	}

	public static func lookup(key: String) -> Lookup {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: key,
			kSecReturnData as String: true,
			kSecMatchLimit as String: kSecMatchLimitOne,
		]

		var result: AnyObject?
		let status = SecItemCopyMatching(query as CFDictionary, &result)

		if status == errSecItemNotFound { return .notFound }
		guard status == errSecSuccess, let data = result as? Data,
			  let value = String(data: data, encoding: .utf8) else {
			#if DEBUG
			print("[Keychain] get key=\(key) status=\(status)")
			#endif
			return .unavailable
		}
		return .value(value)
	}

	@discardableResult
	public static func delete(key: String) -> OSStatus {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: service,
			kSecAttrAccount as String: key,
		]
		let status = SecItemDelete(query as CFDictionary)
		if status != errSecSuccess && status != errSecItemNotFound {
			#if DEBUG
			print("[Keychain] delete key=\(key) status=\(status)")
			#endif
		}
		return status
	}
}
