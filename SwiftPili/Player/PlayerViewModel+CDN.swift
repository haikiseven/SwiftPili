import Foundation
import UIKit

extension PlayerViewModel {

	static func admittedNetworkURL(_ url: URL, stage: String) -> URL? {
		let decision = CDNHostPolicy.decision(for: url)
		guard decision.isAllowed else {
			PlayerLog.log(
				"[CDN] rejected stage=\(stage) host=\(CDNHostPolicy.diagnosticHost(url.host())) " +
					"reason=\(decision.reason)"
			)
			return nil
		}
		return url
	}

	static func admittedNetworkURLString(_ rawURL: String, stage: String) -> String? {
		guard let url = URL(string: rawURL) else {
			PlayerLog.log("[CDN] rejected stage=\(stage) host=invalid reason=malformed_url")
			return nil
		}
		guard admittedNetworkURL(url, stage: stage) != nil else { return nil }
		return rawURL
	}

	static func diagnosticURL(_ url: URL) -> String {
		let host = CDNHostPolicy.diagnosticHost(url.host())
		let path = String(url.path.prefix(96))
		return path.isEmpty ? host : "\(host)\(path)"
	}

	static func urlStillFresh(_ url: URL) -> Bool {
		if url.isFileURL { return true }
		guard CDNHostPolicy.allows(url) else { return false }
		guard let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?
			.queryItems?.first(where: { $0.name == "deadline" })?.value,
			let deadline = TimeInterval(raw)
		else { return true }
		return Date().timeIntervalSince1970 < deadline - 30
	}

	// MARK: - Reachability probes & URL selection

	func pickReachableURL(_ rawURLs: [String]) async -> URL? {
		await selectReachableURL(rawURLs).url
	}

	func selectReachableURL(
		_ rawURLs: [String],
		resume: DemandDASHRouteResume? = nil,
		failedHost: String? = nil,
		forceProbe: Bool = false,
		requestAdmission: @escaping @MainActor @Sendable () -> Bool = { true }
	) async -> StreamURLSelection {
		let evidence = StreamProbeEvidence()
		let url = await pickReachableURL(
			rawURLs,
			evidence: evidence,
			resume: resume,
			failedHost: failedHost,
			forceProbe: forceProbe,
			requestAdmission: requestAdmission
		)
		let cancelled = Task.isCancelled || !requestAdmission()
		return StreamURLSelection(url: cancelled ? nil : url, outcomes: evidence.outcomes, cancelled: cancelled)
	}

	private func pickReachableURL(
		_ rawURLs: [String],
		evidence: StreamProbeEvidence,
		resume: DemandDASHRouteResume?,
		failedHost: String?,
		forceProbe: Bool,
		requestAdmission: @escaping @MainActor @Sendable () -> Bool
	) async -> URL? {
		guard !Task.isCancelled, requestAdmission(),
			  let admitted = admittedVODCandidates(rawURLs, evidence: evidence) else { return nil }
		let mustProbe = admitted.rewrittenFromPCDN || forceProbe
		let effectiveFailedHost = CDNHostPolicy.canonicalHost(failedHost ?? resume?.failedHost)
		if let resume, resume.startAt > DemandDASHRouteResume.minimumPosition {
			let effectiveResume = effectiveFailedHost == resume.failedHost
				? resume
				: DemandDASHRouteResume(
					startAt: resume.startAt,
					track: resume.track,
					failedHost: effectiveFailedHost
				)
			return await pickResumeURL(
				admitted.urls,
				resume: effectiveResume,
				rewrittenFromPCDN: mustProbe,
				evidence: evidence,
				requestAdmission: requestAdmission
			)
		}
		return await pickLegacyReachableURL(
			admitted.urls,
			failedHost: effectiveFailedHost,
			rewrittenFromPCDN: mustProbe,
			evidence: evidence
		)
	}

	static func resolveLegacyExcludedHost(
		failedHost: String?,
		cdnFallbackActive: Bool,
		statsVideoHost: String
	) -> String? {
		if let failed = CDNHostPolicy.canonicalHost(failedHost) {
			return failed
		}
		guard cdnFallbackActive else { return nil }
		return CDNHostPolicy.canonicalHost(statsVideoHost)
	}

	static func isHardRejectedProbeOutcome(_ outcome: StreamProbeOutcome?) -> Bool {
		guard let outcome, outcome.rejection == nil, let status = outcome.status else { return false }
		return status == 403 || status == 404 || status == 410
	}

	private func admittedVODCandidates(
		_ rawURLs: [String], evidence: StreamProbeEvidence
	) -> (urls: [String], rewrittenFromPCDN: Bool)? {
		let urls = rawURLs.compactMap { raw -> String? in
			guard let admitted = Self.admittedNetworkURLString(raw, stage: "candidate") else {
				evidence.outcomes.append(.init(host: nil, status: nil, failure: nil, rejection: .structural))
				return nil
			}
			return admitted
		}
		guard !urls.isEmpty else {
			PlayerLog.log("[CDN] no admitted candidates stage=candidate")
			return nil
		}
		let parsed = urls.compactMap { URL(string: $0) }
		var dropped: [String] = []
		let trusted = urls.filter { raw in
			let url = URL(string: raw)
			let ok = url.map(CDNHostPolicy.admitsVODHost) ?? false
			if !ok {
				evidence.outcomes.append(.init(host: CDNHostPolicy.canonicalHost(url?.host()),
					status: nil, failure: nil, rejection: .trustPolicy))
				if let url { dropped.append(Self.diagnosticURL(url)) }
			}
			return ok
		}
		if trusted.count < urls.count {
			if !dropped.isEmpty {
				PlayerLog.log("[Player] PCDN candidates skipped: \(dropped.joined(separator: ", "))")
			}
			if trusted.isEmpty {
				if let base = CDNHostPolicy.uposRewriteBase(from: parsed) {
					let rewritten = Self.fallbackMirrors.compactMap {
						$0.safeRewriteURL(base)?.absoluteString
					}
					if !rewritten.isEmpty {
						PlayerLog.log(
							"[Player] all \(urls.count) URLs are PCDN — racing standard mirrors via \(CDNHostPolicy.diagnosticHost(base.host()))"
						)
						return (rewritten, true)
					}
				}
				let proxied = parsed.compactMap { CDNHostPolicy.proxyTFURL(for: $0)?.absoluteString }
				if !proxied.isEmpty {
					PlayerLog.log("[Player] all \(urls.count) URLs are MCDN — falling back to proxy-tf gateway")
					return (proxied, true)
				}
				PlayerLog.log("[Player] all \(urls.count) URLs are PCDN with no rewrite base — keeping original candidates")
				return (urls, true)
			} else {
				PlayerLog.log("[Player] dropped \(urls.count - trusted.count) PCDN candidate(s)")
				return (trusted, false)
			}
		}

		return (urls, false)
	}

	private func pickLegacyReachableURL(
		_ urls: [String],
		failedHost: String?,
		rewrittenFromPCDN: Bool = false,
		evidence: StreamProbeEvidence
	) async -> URL? {
		guard let preferred = applyCDN(urls) else { return nil }
		guard let preferred = Self.admittedNetworkURL(preferred, stage: "preferred") else {
			return nil
		}
		let excluded = Self.resolveLegacyExcludedHost(
			failedHost: failedHost,
			cdnFallbackActive: cdnFallbackActive,
			statsVideoHost: stats.videoHost
		)
		let preferredHost = CDNHostPolicy.canonicalHost(preferred.host())
		let preferredIsExcluded = excluded != nil && preferredHost == excluded
		var failedPreferredHost: String?

		if !cdnFallbackActive, !preferredIsExcluded {
			if !rewrittenFromPCDN, let host = preferred.host(),
			   SmartCDNSelector.shared.hasSessionReachabilityEvidence(for: host) {
				PlayerLog.log(
					"[CDN] pre-open probe skipped — host=\(CDNHostPolicy.diagnosticHost(host)) " +
						"already verified for media this session"
				)
				return preferred
			}
			let beforeCount = evidence.outcomes.count
			if await probeURL(preferred, evidence: evidence) { return preferred }
			guard !Task.isCancelled else { return nil }
			let preferredOutcome = evidence.outcomes.dropFirst(beforeCount).last
			if SmartCDNSelector.isEnabled, let preferredHost {
				if Self.isHardRejectedProbeOutcome(preferredOutcome) {
					SmartCDNSelector.shared.reportPlaybackIssue(
						host: preferredHost, reason: "probe HTTP rejection"
					)
				} else if preferredOutcome?.rejection == nil {
					failedPreferredHost = preferredHost
				}
			}
		}

		func finalizeFallback(_ candidate: URL) -> URL {
			if let failedPreferredHost,
			   SmartCDNSelector.isEnabled,
			   CDNHostPolicy.canonicalHost(candidate.host()) != failedPreferredHost {
				SmartCDNSelector.shared.reportPlaybackIssue(
					host: failedPreferredHost,
					reason: "probe failed while fallback succeeded"
				)
			}
			return candidate
		}

		if SmartCDNSelector.isEnabled {
			if let excluded {
				SmartCDNSelector.shared.reportPlaybackIssue(
					host: excluded, reason: "playback failure/stutter fallback"
				)
			}
			let smartExcluded = excluded ?? preferredHost
			if let smart = await smartRankedFallbackURL(from: urls, excluding: smartExcluded, evidence: evidence) {
				return finalizeFallback(smart)
			}
			if SmartCDNSelector.shared.hasRanking {
				for candidate in urls.compactMap({ URL(string: $0) }) where
					CDNHostPolicy.canonicalHost(candidate.host()) != CDNHostPolicy.canonicalHost(smartExcluded) {
					guard let candidate = Self.admittedNetworkURL(candidate, stage: "ranked-failover"),
						  isVideoHostHealthyOrUnknown(candidate.host()) else {
						continue
					}
					if await probeURL(candidate, evidence: evidence), isVideoHostHealthyOrUnknown(candidate.host()) {
						PlayerLog.log("[SmartCDN] ranking exhausted — using API-provided host=\(CDNHostPolicy.diagnosticHost(candidate.host()))")
						return finalizeFallback(candidate)
					}
				}
				let isOffline = evidence.outcomes.last?.failure?.reason
					== .url(URLError.notConnectedToInternet.rawValue)
				if isOffline || Task.isCancelled {
					PlayerLog.log("[SmartCDN] ranking and API hosts exhausted — no candidate")
					return nil
				}
				PlayerLog.log("[SmartCDN] ranking and API hosts exhausted — racing standard fallback mirrors")
			} else {
				PlayerLog.log("[SmartCDN] no sweep ranking yet — latency race as bootstrap")
			}
		}

		let raceExcluded = excluded ?? (failedPreferredHost != nil ? preferredHost : nil)
		if let best = await lowestLatencyURL(from: urls, excluding: raceExcluded, evidence: evidence) {
			if best.host() != preferred.host() {
				PlayerLog.log("[Player] CDN fallback: \(preferred.host() ?? "") → \(best.host() ?? "")")
			}
			return finalizeFallback(best)
		}
		PlayerLog.log("[Player] no candidate URL probed OK — no reachable stream")
		return nil
	}

	func smartRankedFallbackURL(
		from urls: [String], excluding excludedHost: String?,
		rankedServices: [CDNService]? = nil,
		evidence: StreamProbeEvidence? = nil
	) async -> URL? {
		let parsed = urls.compactMap { URL(string: $0) }.compactMap {
			Self.admittedNetworkURL($0, stage: "ranked-base")
		}
		guard let base = CDNHostPolicy.uposRewriteBase(from: parsed) else { return nil }
		let excludedKey = CDNHostPolicy.canonicalHost(excludedHost)
		var services = (rankedServices ?? SmartCDNSelector.shared.failoverServices(excluding: excludedHost))
			.filter { isVideoHostHealthyOrUnknown($0.host) }
		guard !services.isEmpty else { return nil }
		let probes = videoHostProbes
		if !probes.isEmpty {
			services = Self.rankFallbackServicesByProbe(services, probes: probes)
		}
		for service in services.prefix(6) {
			guard let candidate = service.safeRewriteURL(base),
				  let admitted = Self.admittedNetworkURL(candidate, stage: "ranked-rewrite"),
				  CDNHostPolicy.canonicalHost(admitted.host()) != excludedKey,
				  isVideoHostHealthyOrUnknown(admitted.host())
			else { continue }
			let probeEvidence = evidence ?? StreamProbeEvidence()
			let beforeCount = probeEvidence.outcomes.count
			if await probeURL(admitted, evidence: probeEvidence),
			   isVideoHostHealthyOrUnknown(admitted.host()) {
				PlayerLog.log("[Player] smart failover: \(CDNHostPolicy.diagnosticHost(excludedHost)) → \(CDNHostPolicy.diagnosticHost(admitted.host()) ) (rank order)")
				return admitted
			}
			let outcome = probeEvidence.outcomes.dropFirst(beforeCount).last
			if SmartCDNSelector.isEnabled,
			   let admittedHost = CDNHostPolicy.canonicalHost(admitted.host()),
			   Self.isHardRejectedProbeOutcome(outcome) {
				SmartCDNSelector.shared.reportPlaybackIssue(
					host: admittedHost, reason: "probe HTTP rejection"
				)
			}
			PlayerLog.log("[Player] smart failover host=\(CDNHostPolicy.diagnosticHost(admitted.host())) probe failed — trying next in rank")
		}
		return nil
	}

	static func rankFallbackServicesByProbe(
		_ services: [CDNService],
		probes: [String: VideoHostProbe]
	) -> [CDNService] {
		let maxRamp = services.compactMap { service -> Int? in
			guard let host = service.host, let kbps = probes[host]?.rampKBps, kbps > 0 else { return nil }
			return kbps
		}.max() ?? 0
		return services.enumerated().sorted { lhs, rhs in
			let lhsScore = fallbackProbeScore(lhs.element, probes: probes)
			let rhsScore = fallbackProbeScore(rhs.element, probes: probes)
			if lhsScore != rhsScore { return lhsScore > rhsScore }
			let lhsTier = fallbackRampTier(lhs.element, probes: probes, maxRamp: maxRamp)
			let rhsTier = fallbackRampTier(rhs.element, probes: probes, maxRamp: maxRamp)
			if lhsTier != rhsTier { return lhsTier < rhsTier }
			let lhsRamp = lhs.element.host.flatMap { probes[$0]?.rampKBps } ?? 0
			let rhsRamp = rhs.element.host.flatMap { probes[$0]?.rampKBps } ?? 0
			if lhsRamp > 0, rhsRamp > 0 {
				if lhsRamp * 2 > rhsRamp * 3 { return true }
				if rhsRamp * 2 > lhsRamp * 3 { return false }
			}
			return lhs.offset < rhs.offset
		}.map(\.element)
	}

	private static func fallbackProbeScore(
		_ service: CDNService,
		probes: [String: VideoHostProbe]
	) -> Int {
		guard let host = service.host, let probe = probes[host] else { return 2 }
		if probe.thirdPartyRedirectHost != nil { return 0 }
		if probe.cacheHit == true { return 4 }
		return probe.cacheHit == nil ? 3 : 1
	}

	private static func fallbackRampTier(
		_ service: CDNService,
		probes: [String: VideoHostProbe],
		maxRamp: Int
	) -> Int {
		guard maxRamp > 0, let host = service.host,
			  let kbps = probes[host]?.rampKBps, kbps > 0 else { return 1 }
		if kbps * 3 >= maxRamp * 2 { return 0 }
		return kbps * 2 >= maxRamp ? 1 : 2
	}

	func isVideoHostHealthyOrUnknown(_ host: String?) -> Bool {
		guard let key = CDNHostPolicy.canonicalHost(host), let probe = videoHostProbes[key] else { return true }
		return probe.isHealthyForFailover
	}

	static let fallbackMirrors: [CDNService] = [.ali, .cos, .hw08c]
	static let extendedFallbackMirrors: [CDNService] = [.estgoss, .estgcos, .hw08ct]

	func lowestLatencyURL(
		from urls: [String], excluding excludedHost: String? = nil, evidence: StreamProbeEvidence? = nil
	) async -> URL? {
		let quietToken = beginMultiConnectionQuietWindow()
		defer { endMultiConnectionQuietWindow(quietToken) }
		let parsedCandidates = urls.compactMap { URL(string: $0) }.compactMap {
			Self.admittedNetworkURL($0, stage: "race-candidate")
		}
		let rewriteBase = CDNHostPolicy.uposRewriteBase(from: parsedCandidates)
		var candidates = parsedCandidates
		if let base = rewriteBase {
			for mirror in Self.fallbackMirrors {
				if let rewritten = mirror.safeRewriteURL(base),
				   let admitted = Self.admittedNetworkURL(rewritten, stage: "race-rewrite") {
					candidates.append(admitted)
				}
			}
		}
		var seenKeys = Set<String>()
		candidates = candidates.filter {
			guard let host = CDNHostPolicy.canonicalHost($0.host()) else { return false }
			let key = host == CDNHostPolicy.proxyTFHost ? $0.absoluteString : host
			return seenKeys.insert(key).inserted
		}
		let excludedKey = CDNHostPolicy.canonicalHost(excludedHost)
		if let excludedKey {
			let filtered = candidates.filter { CDNHostPolicy.canonicalHost($0.host()) != excludedKey }
			if !filtered.isEmpty { candidates = filtered }
		}
		guard !candidates.isEmpty else { return nil }

		func race(_ wave: [URL]) async -> URL? {
			let raceStart = CACurrentMediaTime()
			let winner = await withTaskGroup(
				of: (URL, TimeInterval, StreamRouteProbeResult).self, returning: URL?.self
			) { group in
				for url in wave {
					group.addTask {
						let start = CACurrentMediaTime()
						let result = await Self.probeStatus(url, timeout: 4)
						return (url, CACurrentMediaTime() - start, result)
					}
				}
				for await (url, latency, result) in group {
					evidence?.outcomes.append(result.outcome)
					if let thirdParty = result.redirectedToThirdPartyHost, let host = url.host() {
						SmartCDNSelector.shared.recordThirdPartyRedirect(host: host, targetHost: thirdParty)
					}
					let succeeded = result.evidence == .reachable && !Task.isCancelled
					if succeeded {
						group.cancelAll()
						if let host = url.host(), result.redirectedToThirdPartyHost == nil {
							SmartCDNSelector.shared.recordMediaReachable(host: host)
						}
						PlayerLog.log("[Player] CDN race (\(wave.count) hosts): \(url.host() ?? "") won in \(Int(latency * 1000))ms")
						return url
					}
				}
				return nil
			}
			if winner == nil {
				PlayerLog.log("[Player] CDN race: all \(wave.count) hosts failed in \(String(format: "%.1f", CACurrentMediaTime() - raceStart))s")
			}
			return winner
		}

		if let winner = await race(candidates) { return winner }
		guard !Task.isCancelled, let base = rewriteBase else { return nil }
		let extended = Self.extendedFallbackMirrors.compactMap { mirror -> URL? in
			guard let rewritten = mirror.safeRewriteURL(base),
				  let admitted = Self.admittedNetworkURL(rewritten, stage: "race-extended"),
				  let host = CDNHostPolicy.canonicalHost(admitted.host()),
				  host != excludedKey,
				  seenKeys.insert(host).inserted else { return nil }
			return admitted
		}
		guard !extended.isEmpty else { return nil }
		return await race(extended)
	}

	func applyCDN(_ urls: [String]) -> URL? {
		let cdn = CDNService.current
		let parsed = urls.compactMap { URL(string: $0) }
		let rewriteBase = CDNHostPolicy.uposRewriteBase(from: parsed)

		if SmartCDNSelector.isEnabled {
			if let node = SmartCDNSelector.shared.nodeForPlayback(), let base = rewriteBase {
				guard let url = node.service.safeRewriteURL(base),
					  let admitted = Self.admittedNetworkURL(url, stage: "smart-rewrite")
				else { return nil }
				if lastCDNLogGeneration != loadGeneration {
					lastCDNLogGeneration = loadGeneration
					let selector = SmartCDNSelector.shared
					let rampInfo = selector.measuredRamp(for: node.host)
						.map { String(format: " ramp=%.1fMB/s", Double($0) / 1024) } ?? ""
					let ranked = selector.rankedHosts(limit: 5).enumerated().map { (i, h) in
						let marker = h == node.host ? "▶" : " "
						let ewma = selector.measuredRamp(for: h).map { String(format: "%.1fMB/s", Double($0) / 1024) } ?? "—"
						return "\(marker)\(i + 1).\(h.split(separator: ".").first ?? Substring(h))(\(ewma))"
					}.joined(separator: " ")
					PlayerLog.log("[SmartCDN] ▶ stream: \(node.host) bucket=\(node.bucket) lat=\(node.latencyMs)ms\(rampInfo) | ranking: \(ranked)")
				}
				return admitted
			}
			PlayerLog.log("[Player] smart CDN enabled but no ranked node yet — using manual setting (\(cdn.rawValue))")
		}

		switch cdn {
		case .baseUrl:
			return parsed.first.flatMap { Self.admittedNetworkURL($0, stage: "manual-base") }
		case .backupUrl:
			if let standard = parsed.first(where: { $0.port == nil || $0.port == 443 }) {
				return Self.admittedNetworkURL(standard, stage: "manual-backup")
			}
			return parsed.dropFirst(1).first.flatMap {
				Self.admittedNetworkURL($0, stage: "manual-backup")
			} ?? parsed.first.flatMap {
				Self.admittedNetworkURL($0, stage: "manual-backup")
			}
		default:
			if let base = rewriteBase,
			   let rewritten = cdn.safeRewriteURL(base) {
				return Self.admittedNetworkURL(rewritten, stage: "manual-rewrite")
			}
			return parsed.first.flatMap { Self.admittedNetworkURL($0, stage: "manual-fallback") }
		}
	}
}
