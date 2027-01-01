import UIKit

struct PlayerStatsDisplaySnapshot: Equatable {
	let stats: PlaybackStats
	let status: MultiConnectionDisplay
	let mode: PlayerMode
	let enabled: Bool
	let diagnostics: Bool
	let fullscreen: Bool
	let bufferedAhead: TimeInterval?

	init(
		stats: PlaybackStats, status: MultiConnectionDisplay, mode: PlayerMode,
		enabled: Bool, diagnostics: Bool, fullscreen: Bool, bufferedAhead: TimeInterval? = nil
	) {
		self.stats = stats
		self.status = status
		self.mode = mode
		self.enabled = enabled
		self.diagnostics = diagnostics
		self.fullscreen = fullscreen
		self.bufferedAhead = bufferedAhead
	}
}

enum PlayerStatsOverlay {
	nonisolated static func interpolationEngineSummary(
		for enhancement: VideoEnhancementTelemetry,
		configuration: VideoEnhancementConfiguration? = nil
	) -> String? {
		let backendLabel: String?
		if let resolved = enhancement.resolvedFrameInterpolationBackendLabel {
			backendLabel = resolved
		} else if let configuration, configuration.frameInterpolationEnabled {
			backendLabel = configuration.resolvedFrameInterpolationBackend.telemetryLabel
		} else {
			backendLabel = nil
		}
		guard let backendLabel else { return nil }
		if let configuration, configuration.frameInterpolationEnabled {
			return "\(backendLabel) (\(configuration.interpolationRate.shortStatsLabel))"
		}
		return backendLabel
	}
}

extension PlayerStatsDisplaySnapshot {
	func groups(
		showsReceiveRate: Bool, allowsMultiConnection: Bool, showsBuffer: Bool,
		configuration: VideoEnhancementConfiguration? = nil
	) -> [PlayerStatsGroup] {
		let enhanced = stats.videoEnhancement != nil
		var video = PlayerStatsGroup(title: String(localized: "Video"))
		if !stats.qualityDesc.isEmpty { video.add(String(localized: "Quality"), stats.qualityDesc) }
		video.add(enhanced ? String(localized: "Source Res") : String(localized: "Resolution"), stats.resolution)
		video.add(String(localized: "Codec"), stats.codec)
		video.add(String(localized: "Decoder"), stats.decoderType)
		if stats.bitrate > 0 { video.add(String(localized: "Video Bitrate"), "\(stats.bitrate / 1000) kbps") }
		if stats.hasSeparateAudio { video.add(String(localized: "Stream"), String(localized: "DASH (split A/V)")) }
		var groups = [video]
		if !stats.audioCodec.isEmpty {
			var audio = PlayerStatsGroup(title: String(localized: "Audio"))
			audio.add(String(localized: "Track"), stats.audioTrackName)
			audio.add(String(localized: "Bitrate"), stats.audioBitrate > 0 ? "\(stats.audioBitrate / 1000) kbps" : "—")
			groups.append(audio)
		}
		if let enhancement = stats.videoEnhancement {
			var group = PlayerStatsGroup(title: String(localized: "Enhancement"))
			let mode = enhancement.isActive ? activeEnhancementModeText(enhancement)
				: configuration.flatMap(requestedEnhancementModeText)
			if let mode { group.add(String(localized: "Mode"), mode) }
			if let engine = PlayerStatsOverlay.interpolationEngineSummary(for: enhancement, configuration: configuration) {
				group.add(String(localized: "FRC Engine"), engine)
			}
			group.add(String(localized: "Status"), enhancementStatusText(enhancement))
			if enhancement.outputWidth > 0, enhancement.outputHeight > 0 {
				group.add(String(localized: "Output Res"), "\(enhancement.outputWidth)×\(enhancement.outputHeight)")
			}
			if enhancement.outputFPS > 0.5 {
				group.add(String(localized: "Output FPS"), String(format: "%.1f", enhancement.outputFPS))
			}
			if enhancement.smoothedProcessingMs > 0.01 {
				group.add(String(localized: "Latency"), String(format: "%.1f ms", enhancement.smoothedProcessingMs))
			}
			groups.append(group)
		}
		let network = networkGroup(showsReceiveRate: showsReceiveRate, allowsMultiConnection: allowsMultiConnection)
		if !network.rows.isEmpty { groups.append(network) }
		var performance = PlayerStatsGroup(title: String(localized: "Performance"), secondary: true)
		performance.add(enhanced ? String(localized: "Source FPS") : String(localized: "FPS"), String(format: "%.1f", stats.fps))
		performance.add(String(localized: "Dropped"), droppedText(stats))
		if showsBuffer, let seconds = mode.isSeekable ? bufferedAhead : stats.bufferHealth, seconds.isFinite {
			performance.add(String(localized: "Buffer"), String(format: "%.1fs", seconds))
		}
		if diagnostics {
			if !stats.lastStartup.isEmpty { performance.add(String(localized: "TTFF"), stats.lastStartup) }
			if !stats.lastSeek.isEmpty { performance.add(String(localized: "Last Seek"), stats.lastSeek) }
		}
		groups.append(performance)
		return groups
	}

	private func networkGroup(showsReceiveRate: Bool, allowsMultiConnection: Bool) -> PlayerStatsGroup {
		var group = PlayerStatsGroup(title: String(localized: "Network"), secondary: true)
		if mode == .offline {
			group.add(String(localized: "Source"), String(localized: "Downloaded"))
			return group
		}
		if showsReceiveRate { group.add(String(localized: "Total Receive"), stats.networkSpeedText) }
		let source = PlayerCDNSourceDisplay(stats: stats, status: status, enabled: allowsMultiConnection && enabled,
											onlineVOD: mode.usesOnlineVODServices)
		func host(_ label: String, _ authority: String) {
			if !authority.isEmpty {
				group.add(label, PlayerCDNSourceDisplay.formattedAuthority(authority), truncatesMiddle: true)
			}
		}
		if let status = source.multiConnection {
			group.add(String(localized: "CDN"), String(localized: "Multi-connection"))
			group.add(String(localized: "Helper State"), NSLocalizedString(shortState(status.state), comment: ""))
			group.add(String(localized: "Concurrency"), status.requestCountText)
			group.add(String(localized: "Helper Rate"), status.completedPayloadRate.map(MultiConnectionDisplay.rate) ?? "—")
			if source.primaryVideoHost == source.primaryAudioHost {
				host(String(localized: "Main A/V"), source.primaryVideoHost)
			} else {
				host(String(localized: "Main Video"), source.primaryVideoHost)
				host(String(localized: "Main Audio"), source.primaryAudioHost)
			}
			if !source.helperHosts.isEmpty {
				group.add(
					String(localized: "Helpers"),
					source.formattedHelperHosts.joined(separator: "\n"),
					truncatesMiddle: true
				)
			}
		} else {
			if !source.cdnSetting.isEmpty { group.add(String(localized: "CDN"), source.cdnSetting) }
			host(String(localized: "Video Host"), source.primaryVideoHost)
			host(String(localized: "Audio Host"), source.primaryAudioHost)
		}
		return group
	}

	private func activeEnhancementModeText(_ enhancement: VideoEnhancementTelemetry) -> String? {
		func withShare(_ name: String, _ share: Double?) -> String {
			guard let share, share >= 0, share < 0.995 else { return name }
			return "\(name) \(Int((share * 100).rounded()))%"
		}
		let parts = enhancement.activeModeLabel.split(separator: "+").map { segment -> String in
			let token = segment.trimmingCharacters(in: .whitespaces)
			switch token {
			case "VT ML SR": return withShare(String(localized: "VideoToolbox ML"), enhancement.superResolutionShare)
			case "MetalFX SR": return withShare("MetalFX", enhancement.superResolutionShare)
			case "VT FI", "VT System", "Vision FI", "Vision Flow":
				return withShare(String(localized: "Frame Interpolation"), enhancement.interpolationShare)
			default: return token
			}
		}
		return parts.isEmpty ? nil : parts.joined(separator: " + ")
	}

	private func requestedEnhancementModeText(_ config: VideoEnhancementConfiguration) -> String? {
		guard config.isRequested else { return nil }
		var parts: [String] = []
		switch config.superResolutionMode {
		case .off: break
		case .metalFXSpatial: parts.append("MetalFX")
		}
		if config.frameInterpolationEnabled {
			parts.append(String(localized: "Frame Interpolation"))
		}
		return parts.isEmpty ? nil : parts.joined(separator: " + ")
	}

	private func enhancementStatusText(_ enhancement: VideoEnhancementTelemetry) -> String {
		if enhancement.isActive {
			var text = String(localized: "Active")
			if let partial = enhancement.partialReason {
				text += " (" + VideoEnhancementBypassDisplay.shortLabel(for: partial) + ")"
			}
			if let note = enhancement.degradationNote {
				text += " " + String(format: String(localized: "(Reduced: %@)"),
									 VideoEnhancementBypassDisplay.shortLabel(for: note))
			}
			return text
		}
		if let reason = enhancement.bypassReason {
			return VideoEnhancementBypassDisplay.pausedStatsLabel(for: reason)
		}
		return String(localized: "Standby")
	}

	private func droppedText(_ statistics: PlaybackStats) -> String {
		statistics.dropRate > 0.05
			? "\(statistics.droppedFrames) (+\(String(format: "%.1f", statistics.dropRate))/s)"
			: "\(statistics.droppedFrames)"
	}

}

struct PlayerCDNSourceDisplay: Equatable {
	var cdnSetting: String
	var primaryVideoHost: String
	var primaryAudioHost: String
	var multiConnection: MultiConnectionDisplay?
	var helperHosts: [String]

	static func formattedAuthority(_ authority: String) -> String {
		CDNHostDisplay.formatted(authority)
	}

	var formattedHelperHosts: [String] {
		helperHosts.map(Self.formattedAuthority)
	}

	init(stats: PlaybackStats, status: MultiConnectionDisplay, enabled: Bool, onlineVOD: Bool) {
		cdnSetting = stats.cdnSetting
		primaryVideoHost = stats.videoHost
		primaryAudioHost = stats.hasSeparateAudio ? stats.audioHost : ""
		multiConnection = enabled && onlineVOD ? status : nil
		helperHosts = enabled && onlineVOD ? status.activeHelperHosts : []
	}
}

private extension PlayerStatsDisplaySnapshot {
	func shortState(_ state: MultiConnectionDisplay.State) -> String {
		switch state {
		case .experimentDisabled, .processDisabled, .unsupported, .unavailable: "Unavailable"
		case .checking: "Checking"
		case .quiet: "CDN measurement"
		case .suppressed: "Memory pressure"
		case .parked: "Inactive"
		case .coolingDown: "Cooling down"
		case .networkRestricted: "Network restricted"
		default: state.rawValue
		}
	}
}
