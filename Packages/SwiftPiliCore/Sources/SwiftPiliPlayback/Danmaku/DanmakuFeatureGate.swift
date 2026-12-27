import Foundation

public enum DanmakuFeatureGate {
	public static let defaultsKey = "danmaku_enabled"

	public static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
		defaults.bool(forKey: defaultsKey)
	}
}
