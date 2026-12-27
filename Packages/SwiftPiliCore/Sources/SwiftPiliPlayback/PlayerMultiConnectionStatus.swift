import Foundation

public struct MultiConnectionDisplay: Equatable, Sendable {
	public enum State: String, Sendable {
		case off = "Off"
		case experimentDisabled = "Experimental feature disabled"
		case unsupported = "Unavailable for this source"
		case processDisabled = "Disabled by playback configuration"
		case waitingWiFi = "Waiting for Wi-Fi"
		case checking = "Checking download status"
		case unavailable = "Unavailable for this video"
		case idle = "Standby"
		case downloading = "Downloading"
		case quiet = "Paused for CDN measurement"
		case parked = "Playback inactive"
		case suppressed = "Paused after memory pressure"
		case paused = "Playback paused"
		case coolingDown = "Nodes cooling down"
		case networkRestricted = "Network restricted"
	}

	public var state: State = .off
	public var activeRequests: Int?
	public var concurrencyLimit = MultiConnectionPlanner.requestLimit()
	public var activeHelperHosts: [String] = []
	public var candidateHosts = 0
	public var completedBytes: Int64 = 0
	public var completedFragments = 0
	public var stagedBytes: Int64 = 0
	public var discardedBytes: Int64 = 0
	public var completedPayloadRate: Double?

	public init(
		state: State = .off,
		activeRequests: Int? = nil,
		concurrencyLimit: Int = MultiConnectionPlanner.requestLimit(),
		activeHelperHosts: [String] = [],
		candidateHosts: Int = 0,
		completedBytes: Int64 = 0,
		completedFragments: Int = 0,
		stagedBytes: Int64 = 0,
		discardedBytes: Int64 = 0,
		completedPayloadRate: Double? = nil
	) {
		self.state = state
		self.activeRequests = activeRequests
		self.concurrencyLimit = concurrencyLimit
		self.activeHelperHosts = activeHelperHosts
		self.candidateHosts = candidateHosts
		self.completedBytes = completedBytes
		self.completedFragments = completedFragments
		self.stagedBytes = stagedBytes
		self.discardedBytes = discardedBytes
		self.completedPayloadRate = completedPayloadRate
	}

	public var requestCountText: String {
		"\(activeRequests.map(String.init) ?? "—")/\(concurrencyLimit)"
	}

	public struct Context: Sendable {
		public var savedOn = true
		public var experimentAllowed = true
		public var processEnabled = true
		public var supported = true
		public var pathAllowed = true
		public var measuring = false
		public var hasSource = true
		public var playing = true

		public init(
			savedOn: Bool = true,
			experimentAllowed: Bool = true,
			processEnabled: Bool = true,
			supported: Bool = true,
			pathAllowed: Bool = true,
			measuring: Bool = false,
			hasSource: Bool = true,
			playing: Bool = true
		) {
			self.savedOn = savedOn
			self.experimentAllowed = experimentAllowed
			self.processEnabled = processEnabled
			self.supported = supported
			self.pathAllowed = pathAllowed
			self.measuring = measuring
			self.hasSource = hasSource
			self.playing = playing
		}

		public var override: State? {
			if !experimentAllowed { return .experimentDisabled }
			if !hasSource { return savedOn ? .parked : .off }
			if !savedOn { return .off }
			if !processEnabled { return .processDisabled }
			if !supported { return .unsupported }
			if !pathAllowed { return .waitingWiFi }
			if measuring { return .quiet }
			return nil
		}
	}

	public static func project(context: Context, telemetry: MultiConnectionTelemetry, rate: Double?) -> Self {
		guard context.hasSource, context.supported else {
			return Self(state: context.override ?? .unsupported, concurrencyLimit: telemetry.concurrencyLimit)
		}
		var result = Self(
			state: context.override ?? runtimeState(telemetry.state, context: context),
			activeRequests: telemetry.identity != nil ? telemetry.activeRequests
				: telemetry.state == .notConfigured ? 0 : nil,
			concurrencyLimit: telemetry.concurrencyLimit,
			activeHelperHosts: activeHosts(telemetry),
			candidateHosts: telemetry.candidateHosts,
			completedBytes: telemetry.completedBytes, completedFragments: telemetry.completedFragments,
			stagedBytes: telemetry.stagedBytes, discardedBytes: telemetry.discardedBytes
		)
		if result.state == .idle || result.state == .downloading { result.completedPayloadRate = rate }
		return result
	}

	private static func activeHosts(_ telemetry: MultiConnectionTelemetry) -> [String] {
		guard telemetry.identity != nil, telemetry.activeRequests > 0 else { return [] }
		switch telemetry.state {
		case .idle, .downloading, .quiet:
			return Array(Set(telemetry.activeHelperHosts.filter { host in
				host.contains(".") && host.contains(where: \.isLetter)
					&& host.unicodeScalars.allSatisfy { scalar in
						scalar.isASCII
							&& (CharacterSet.alphanumerics.contains(scalar) || scalar == "." || scalar == "-")
					}
			}).sorted().prefix(min(telemetry.concurrencyLimit, MultiConnectionPlanner.maximumConcurrentRequests)))
		default: return []
		}
	}

	private static func runtimeState(_ state: MultiConnectionTelemetry.State, context: Context) -> State {
		switch state {
		case .unsupported: .unsupported
		case .pending: .checking
		case .notConfigured, .unavailable: .unavailable
		case .idle: context.playing ? .idle : .paused
		case .downloading: context.playing ? .downloading : .paused
		case .quiet: .quiet
		case .parked: .parked
		case .suppressed: .suppressed
		case .coolingDown: .coolingDown
		case .networkRestricted: .networkRestricted
		}
	}
}

extension MultiConnectionDisplay {
	public static func rate(_ value: Double) -> String {
		guard value.isFinite, value >= 0 else { return "—" }
		if value >= 1024 * 1024 { return String(format: "%.1f MB/s", value / (1024 * 1024)) }
		return String(format: "%.1f KB/s", value / 1024)
	}
}
