import Foundation

struct MultiConnectionDisplay: Equatable {
	enum State: String {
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
	var state: State = .off
	var activeRequests: Int?
	var concurrencyLimit = MultiConnectionPlanner.requestLimit()
	var isThrottled = false
	var activeHelperHosts: [String] = []
	var candidateHosts = 0
	var completedBytes: Int64 = 0
	var completedFragments = 0
	var stagedBytes: Int64 = 0
	var discardedBytes: Int64 = 0
	var completedPayloadRate: Double?

	var requestCountText: String {
		let base = "\(activeRequests.map(String.init) ?? "—")/\(concurrencyLimit)"
		guard isThrottled else { return base }
		return "\(base) (\(String(localized: "Throttled")))"
	}

	struct Context {
		var savedOn = true
		var experimentAllowed = true
		var processEnabled = true
		var supported = true
		var pathAllowed = true
		var measuring = false
		var hasSource = true
		var playing = true

		var override: State? {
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

	static func project(context: Context, telemetry: MultiConnectionTelemetry, rate: Double?) -> Self {
		guard context.hasSource, context.supported else {
			return Self(state: context.override ?? .unsupported, concurrencyLimit: telemetry.concurrencyLimit)
		}
		var result = Self(
			state: context.override ?? runtimeState(telemetry.state, context: context),
			activeRequests: telemetry.identity != nil ? telemetry.activeRequests
				: telemetry.state == .notConfigured ? 0 : nil,
			concurrencyLimit: telemetry.concurrencyLimit,
			isThrottled: telemetry.throttled,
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

extension PlayerViewModel {
	private static let multiConnectionBenchmarkEnabled =
		ProcessInfo.processInfo.environment["PATHA_MULTI_CONNECTION_BENCHMARK"] == "1"

	func resetMultiConnectionRate() {
		multiConnectionPayloadSampler.reset()
		multiConnectionRateResetAt = ProcessInfo.processInfo.systemUptime
	}

	func resetMultiConnectionDisplay() {
		multiConnectionAdmissionAttempted = false
		resetMultiConnectionRate()
		multiConnectionTelemetry = MultiConnectionTelemetry(state: .pending)
		publishMultiConnectionDisplay(rate: nil)
	}

	func sampleMultiConnectionDisplay() {
		let value = backend.dynamicInfo?.multiConnection ?? .unsupported
		if Self.multiConnectionBenchmarkEnabled, ExperimentalSettingsPolicy.isAllowed(.multiConnection) {
			PlayerLog.log("[MultiConnectionBench] identity=\(value.identity?.uuidString ?? "none") " +
						  "epoch=\(value.epoch) sampleUptime=\(String(format: "%.6f", value.observedAt)) " +
						  "activeRequests=\(value.activeRequests) limit=\(value.concurrencyLimit) " +
						  "completedBytes=\(value.completedBytes) completedFragments=\(value.completedFragments) " +
						  "discardedBytes=\(value.discardedBytes) state=\(value.state)")
		}
		multiConnectionTelemetry = value
		let eligible = MultiConnectionFeatureGate.isEnabled() && mode.usesOnlineVODServices
			&& backendKind == .demandPaced
			&& Self.multiConnectionNetworkPath.admits(cellularEnabled: MultiConnectionFeatureGate.cellularEnabled())
			&& !multiConnectionQuietWindows.isQuiet && isPlaying && currentURL != nil
		let rate: Double?
		if eligible, value.observedAt > multiConnectionRateResetAt {
			rate = multiConnectionPayloadSampler.sample(value)
		} else {
			resetMultiConnectionRate()
			rate = nil
		}
		publishMultiConnectionDisplay(rate: rate)
		backend.refreshMultiConnectionTelemetry()
	}

	func publishMultiConnectionDisplay(rate: Double?) {
		let context = MultiConnectionDisplay.Context(
			savedOn: UserDefaults.standard.bool(forKey: MultiConnectionFeatureGate.defaultsKey),
			experimentAllowed: ExperimentalSettingsPolicy.isAllowed(.multiConnection),
			processEnabled: MultiConnectionFeatureGate.processEnabled(),
			supported: mode.usesOnlineVODServices && backendKind == .demandPaced,
			pathAllowed: Self.multiConnectionNetworkPath.admits(
				cellularEnabled: MultiConnectionFeatureGate.cellularEnabled()
			),
			measuring: multiConnectionQuietWindows.isQuiet,
			hasSource: currentURL != nil, playing: isPlaying
		)
		let value = MultiConnectionDisplay.project(context: context, telemetry: multiConnectionTelemetry, rate: rate)
		if multiConnectionDisplay != value { multiConnectionDisplay = value }
	}
}

extension MultiConnectionDisplay {
	static func rate(_ value: Double) -> String {
		guard value.isFinite, value >= 0 else { return "—" }
		if value >= 1024 * 1024 { return String(format: "%.1f MB/s", value / (1024 * 1024)) }
		return String(format: "%.1f KB/s", value / 1024)
	}
}
