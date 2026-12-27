import Foundation
import Synchronization

public struct PlayerEqualizerConfiguration: Codable, Equatable, Sendable {
	public struct Preset: Identifiable, Equatable, Sendable {
		public let id: String
		public let name: String
		public let bandGains: [Float]

		public init(id: String, name: String, bandGains: [Float]) {
			self.id = id
			self.name = name
			self.bandGains = bandGains
		}
	}

	public static let currentSchemaVersion = 1
	public static let frequencies: [Float] = [31.25, 62.5, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
	public static let presets: [Preset] = [
		Preset(id: "flat", name: "Flat", bandGains: Array(repeating: 0, count: 10)),
		Preset(id: "bass", name: "Bass", bandGains: [4, 4, 3, 2, 0, 0, 0, 0, 0, 0]),
		Preset(id: "vocal", name: "Vocal", bandGains: [-2, -2, -1, 0, 2, 3, 3, 2, 0, -1]),
		Preset(id: "treble", name: "Treble", bandGains: [0, 0, 0, 0, 0, 0, 1, 2, 3, 4])
	]
	public static let defaults = PlayerEqualizerConfiguration()

	public var schemaVersion: Int = currentSchemaVersion
	public var enabled = false
	public var presetID = "flat"
	public var bandGains: [Float] = Array(repeating: 0, count: 10)
	public var userAttenuation: Float = 0

	public init(
		schemaVersion: Int = currentSchemaVersion,
		enabled: Bool = false,
		presetID: String = "flat",
		bandGains: [Float] = Array(repeating: 0, count: 10),
		userAttenuation: Float = 0
	) {
		self.schemaVersion = schemaVersion
		self.enabled = enabled
		self.presetID = presetID
		self.bandGains = bandGains
		self.userAttenuation = userAttenuation
	}

	public var normalized: Self {
		guard schemaVersion == Self.currentSchemaVersion,
			  bandGains.count == Self.frequencies.count,
			  bandGains.allSatisfy({ $0.isFinite && (-12...12).contains($0) }),
			  userAttenuation.isFinite, (-12...0).contains(userAttenuation) else { return .defaults }
		var result = self
		if presetID != "custom", !Self.presets.contains(where: { $0.id == presetID && $0.bandGains == bandGains }) {
			result.presetID = "custom"
		}
		return result
	}

	public var autoHeadroom: Float { max(0, bandGains.max() ?? 0) }
	public var effectivePreamp: Float { userAttenuation - autoHeadroom }
	public var isBypassed: Bool { !enabled || (bandGains.allSatisfy { $0 == 0 } && effectivePreamp == 0) }

	public func selectingPreset(_ id: String) -> Self {
		guard let preset = Self.presets.first(where: { $0.id == id }) else { return self }
		var result = normalized
		result.enabled = true
		result.presetID = preset.id
		result.bandGains = preset.bandGains
		return result
	}
}

public enum PlayerEqualizerStatus: Equatable, Sendable {
	case retainedNoGraph
	case pendingNativeAccess
	case configuredCurrentGraph
	case bypassed
	case unsupported(String)
	case failed(String)
}

public final class AudioMaintenancePermit: Sendable {
	public struct Ticket: Equatable, Sendable { fileprivate let generation: UInt64 }
	private let revoked = Atomic<Bool>(false)

	public init() {}

	public func ticket() -> Ticket { Ticket(generation: 1) }
	public var isValid: Bool { permits(ticket()) }
	public func permits(_ ticket: Ticket) -> Bool {
		ticket.generation == 1 && !revoked.load(ordering: .acquiring)
	}
	public func revoke() { revoked.store(true, ordering: .releasing) }
}

public enum PlayerEqualizerPreferences {
	public static let defaultsKey = "player_equalizer_configuration_v1"

	public static var equalizerConfiguration: PlayerEqualizerConfiguration {
		get {
			guard let data = UserDefaults.standard.data(forKey: defaultsKey),
				  let value = try? JSONDecoder().decode(PlayerEqualizerConfiguration.self, from: data) else {
				return .defaults
			}
			return value.normalized
		}
		set {
			guard let data = try? JSONEncoder().encode(newValue.normalized) else { return }
			UserDefaults.standard.set(data, forKey: defaultsKey)
		}
	}
}
