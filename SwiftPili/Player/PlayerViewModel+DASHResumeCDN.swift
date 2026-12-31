import Foundation

struct DemandDASHRouteResume: Sendable {
	static let minimumPosition: TimeInterval = 0.5

	let startAt: TimeInterval
	let track: MediaTrackKind
	let failedHost: String?
}

extension PlayerViewModel {
	private static let resumeProbeFanout = 6

	func pickResumeURL(
		_ urls: [String], resume: DemandDASHRouteResume, rewrittenFromPCDN: Bool = false,
		evidence: StreamProbeEvidence,
		requestAdmission: @escaping @MainActor @Sendable () -> Bool
	) async -> URL? {
		let candidates = resumeCandidates(urls, resume: resume)
		guard !candidates.preference.isEmpty, requestAdmission(), !Task.isCancelled else { return nil }
		let allowProxyTFFallback = candidates.proxyTFOnlyFallback
		let admits: StreamRouteProbe.Admission = { [weak self] url in
			!Task.isCancelled && requestAdmission()
				&& self?.admitsResumeCandidate(
					url, resume: resume, allowProxyTFFallback: allowProxyTFFallback
				) == true
		}
		if !rewrittenFromPCDN, !cdnFallbackActive,
		   let preferred = candidates.preference.first,
		   let host = preferred.host(),
		   SmartCDNSelector.shared.hasSessionPartialRangeEvidence(for: host) {
			logResumeSelection(preferred, track: resume.track, result: "session-cached-partial")
			return preferred
		}
		let quietToken = beginMultiConnectionQuietWindow()
		defer { endMultiConnectionQuietWindow(quietToken) }

		let shortlist = candidates.preference.prefix(Self.resumeProbeFanout)
		let preferenceEvidence = StreamProbeEvidence()
		if let winner = await probeResumeCandidates(
			shortlist, mode: .resume, evidence: preferenceEvidence, admits: admits
		) {
			guard admits(winner.url) else { return nil }
			if let host = winner.url.host() {
				if winner.evidence == .partial {
					SmartCDNSelector.shared.recordMediaPartialRange(host: host)
				} else {
					SmartCDNSelector.shared.recordMediaReachable(host: host)
				}
			}
			evidence.outcomes.append(contentsOf: preferenceEvidence.outcomes)
			let result = winner.evidence == .partial ? "partial" : "compatible-200"
			logResumeSelection(winner.url, track: resume.track, result: result)
			return winner.url
		}

		let reachableCandidates = candidates.compatibility
		for start in stride(from: 0, to: reachableCandidates.count, by: Self.resumeProbeFanout) {
			guard !Task.isCancelled, requestAdmission() else { return nil }
			let end = min(start + Self.resumeProbeFanout, reachableCandidates.count)
			let batch = reachableCandidates[start..<end]
			if let winner = await probeResumeCandidates(
				batch, mode: .reachability, evidence: evidence, admits: admits
			) {
				guard admits(winner.url) else { return nil }
				if let host = winner.url.host() {
					SmartCDNSelector.shared.recordMediaReachable(host: host)
				}
				logResumeSelection(winner.url, track: resume.track, result: "compatible-headers")
				return winner.url
			}
		}
		return nil
	}

	private func logResumeSelection(_ url: URL, track: MediaTrackKind, result: String) {
		let host = CDNHostPolicy.diagnosticHost(url.host())
		PlayerLog.log("[CDN] DASH resume track=\(track.rawValue) host=\(host) evidence=\(result)")
	}

	struct ResumeCandidatePlan {
		let preference: [URL]
		let compatibility: [URL]
		let proxyTFOnlyFallback: Bool
	}

	func resumeCandidates(_ urls: [String], resume: DemandDASHRouteResume) -> ResumeCandidatePlan {
		let api = urls.compactMap { URL(string: $0) }
		guard !api.isEmpty else {
			return ResumeCandidatePlan(preference: [], compatibility: [], proxyTFOnlyFallback: false)
		}
		let rewriteBase = CDNHostPolicy.uposRewriteBase(from: api)
		let smart = SmartCDNSelector.isEnabled
		let selector = SmartCDNSelector.shared
		let ranked = smart ? selector.failoverServices(excluding: resume.failedHost) : []
		let services = Self.rankFallbackServicesByProbe(ranked, probes: videoHostProbes)
		let apiStrings = Set(api.map(\.absoluteString))

		func actualURL(for candidate: URL) -> URL {
			if apiStrings.contains(candidate.absoluteString) { return candidate }
			let host = CDNHostPolicy.canonicalHost(candidate.host())
			return api.first { CDNHostPolicy.canonicalHost($0.host()) == host } ?? candidate
		}
		func admit(_ urls: [URL], allowProxyTFFallback: Bool = false) -> [URL] {
			var seen = Set<String>()
			return urls.filter {
				admitsResumeCandidate($0, resume: resume, allowProxyTFFallback: allowProxyTFFallback)
					&& seen.insert($0.absoluteString).inserted
			}
		}
		let preferred = applyCDN(urls).map { [$0] } ?? []
		let rankedURLs = rewriteBase.map { base in services.compactMap { $0.safeRewriteURL(base) } } ?? []
		let bootstrapMirrors: [URL] = if let base = rewriteBase, !(smart && selector.hasRanking) {
			(Self.fallbackMirrors + Self.extendedFallbackMirrors).compactMap { $0.safeRewriteURL(base) }
		} else {
			[]
		}
		let rankedHead = Array(admit((preferred + rankedURLs).map { actualURL(for: $0) }).prefix(4))
		let preference = admit(rankedHead + api + bootstrapMirrors)
		let compatibility = admit(preferred + Array(admit(rankedURLs).prefix(4)) + api + bootstrapMirrors)
		if !preference.isEmpty || !compatibility.isEmpty {
			return ResumeCandidatePlan(
				preference: preference,
				compatibility: compatibility,
				proxyTFOnlyFallback: false
			)
		}
		let proxyFallback = admit(api.filter(CDNHostPolicy.isProxyTFURL), allowProxyTFFallback: true)
		return ResumeCandidatePlan(
			preference: proxyFallback,
			compatibility: proxyFallback,
			proxyTFOnlyFallback: !proxyFallback.isEmpty
		)
	}

	private func admitsResumeCandidate(
		_ url: URL, resume: DemandDASHRouteResume, allowProxyTFFallback: Bool = false
	) -> Bool {
		guard CDNHostPolicy.allows(url), CDNHostPolicy.admitsVODHost(url),
			  let host = CDNHostPolicy.canonicalHost(url.host()) else { return false }
		if allowProxyTFFallback, CDNHostPolicy.isProxyTFURL(url) {
			return true
		}
		guard host != resume.failedHost, isVideoHostHealthyOrUnknown(host) else { return false }
		return !SmartCDNSelector.isEnabled || !SmartCDNSelector.shared.excludesPrefetchHost(host)
	}

	private func probeResumeCandidates(
		_ candidates: ArraySlice<URL>, mode: StreamRouteProbe.Mode, evidence: StreamProbeEvidence,
		admits: @escaping StreamRouteProbe.Admission
	) async -> (url: URL, evidence: StreamRouteProbeResult.Evidence)? {
		let deadline = ContinuousClock.now + .seconds(mode == .resume ? 2 : 5)
		let preferredEvidence: StreamRouteProbeResult.Evidence = mode == .resume ? .partial : .reachable
		typealias Winner = (url: URL, evidence: StreamRouteProbeResult.Evidence)
		enum GroupEvent: Sendable {
			case result(Int, StreamRouteProbeResult)
			case graceElapsed
		}
		return await withTaskGroup(of: GroupEvent.self, returning: Winner?.self) { group in
			for index in candidates.indices {
				let url = candidates[index]
				group.addTask {
					let result = await StreamRouteProbe.run(url, mode: mode, deadline: deadline, admits: admits)
					return .result(index, result)
				}
			}
			var finished: [Int: StreamRouteProbeResult.Evidence] = [:]
			var graceArmed = false
			for await event in group {
				if Task.isCancelled {
					group.cancelAll()
					return nil
				}
				switch event {
				case .result(let index, let result):
					evidence.outcomes.append(result.outcome)
					if let thirdParty = result.redirectedToThirdPartyHost, let host = candidates[index].host() {
						SmartCDNSelector.shared.recordThirdPartyRedirect(host: host, targetHost: thirdParty)
					}
					finished[index] = result.evidence
					for offset in candidates.indices {
						guard let verdict = finished[offset] else { break }
						let candidate = candidates[offset]
						if verdict == preferredEvidence, admits(candidate) {
							group.cancelAll()
							return (candidate, verdict)
						}
					}
					if !graceArmed, result.evidence == preferredEvidence, admits(candidates[index]) {
						graceArmed = true
						group.addTask {
							try? await Task.sleep(for: .milliseconds(250))
							return .graceElapsed
						}
					}
				case .graceElapsed:
					if let winnerIndex = candidates.indices.first(where: {
						finished[$0] == preferredEvidence && admits(candidates[$0])
					}) {
						group.cancelAll()
						return (candidates[winnerIndex], preferredEvidence)
					}
				}
			}
			return candidates.indices.first {
				finished[$0] == .reachable && admits(candidates[$0])
			}.map { (candidates[$0], .reachable) }
		}
	}
}
