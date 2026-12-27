import Foundation
import SwiftPiliFoundation

public enum MultiConnectionPreset: String, CaseIterable, Sendable {
	case aggressive, standard, gentle

	public static let defaultsKey = "multi_connection_preset"

	public static func load(defaults: UserDefaults = .standard) -> Self {
		Self(rawValue: defaults.string(forKey: defaultsKey) ?? "") ?? .standard
	}

	public func save(defaults: UserDefaults = .standard) {
		defaults.set(rawValue, forKey: Self.defaultsKey)
	}

	public var label: String {
		switch self {
		case .aggressive: String(localized: "Aggressive")
		case .standard: String(localized: "Standard")
		case .gentle: String(localized: "Gentle")
		}
	}

	public var requestLimits: (start: Int, maximum: Int) {
		switch self {
		case .aggressive: (16, 32)
		case .standard: (8, 32)
		case .gentle: (4, 8)
		}
	}
}

public enum MultiConnectionFeatureGate {
	public static let defaultsKey = "multi_connection_enabled"
	public static let cellularDefaultsKey = "multi_connection_cellular_enabled"
	public static let environmentKey = "PATHA_MULTI_CONNECTION"
	public static let processEnvironment = ProcessInfo.processInfo.environment

	public static func isEnabled(
		defaults: UserDefaults = .standard,
		environment: [String: String] = processEnvironment
	) -> Bool {
		defaults.bool(forKey: defaultsKey)
			&& processEnabled(environment: environment)
	}

	public static func processEnabled(environment: [String: String] = processEnvironment) -> Bool {
		let helperPermitted = environment[environmentKey] != "0"
		let storePermitted = !ExperimentalSettingsPolicy.diagnosticsEnabled || environment["PATHA_BYTE_CACHE"] != "0"
		return helperPermitted && storePermitted
	}

	public static func cellularEnabled(defaults: UserDefaults = .standard) -> Bool {
		defaults.bool(forKey: cellularDefaultsKey)
	}
}
