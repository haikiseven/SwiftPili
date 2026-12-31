import Foundation

enum CDNHostPolicy {
	// MARK: - Structural validity (shared by every CDN path)

	enum RejectionReason: String, Equatable, Sendable {
		case malformedURL = "malformed_url"
		case unsupportedScheme = "unsupported_scheme"
		case missingHost = "missing_host"
		case malformedHost = "malformed_host"
	}

	struct Decision: Equatable, Sendable {
		let canonicalHost: String?
		let rejection: RejectionReason?

		var isAllowed: Bool { canonicalHost != nil && rejection == nil }
		var reason: String { rejection?.rawValue ?? "allowed" }
	}

	private static let comparisonLocale = Locale(identifier: "en_US_POSIX")

	static func decision(for url: URL) -> Decision {
		guard let scheme = url.scheme else {
			return Decision(canonicalHost: nil, rejection: .unsupportedScheme)
		}
		let normalizedScheme = scheme.lowercased(with: comparisonLocale)
		guard normalizedScheme == "http" || normalizedScheme == "https" else {
			return Decision(canonicalHost: nil, rejection: .unsupportedScheme)
		}
		guard let host = url.host(), !host.isEmpty else {
			return Decision(canonicalHost: nil, rejection: .missingHost)
		}
		return decision(forHost: host)
	}

	static func decision(for urlString: String) -> Decision {
		guard let url = URL(string: urlString) else {
			return Decision(canonicalHost: nil, rejection: .malformedURL)
		}
		return decision(for: url)
	}

	static func decision(forHost host: String?) -> Decision {
		guard let canonical = canonicalHost(host) else {
			return Decision(canonicalHost: nil, rejection: host == nil ? .missingHost : .malformedHost)
		}
		return Decision(canonicalHost: canonical, rejection: nil)
	}

	static func allows(_ url: URL) -> Bool {
		decision(for: url).isAllowed
	}

	static func allows(_ urlString: String) -> Bool {
		decision(for: urlString).isAllowed
	}

	static func allowsHost(_ host: String?) -> Bool {
		decision(forHost: host).isAllowed
	}

	static func canonicalHost(_ host: String?) -> String? {
		guard var value = host?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
			return nil
		}

		let forbiddenScalars: Set<Unicode.Scalar> = ["/", "?", "#", "@", "\n", "\r", "\t"]
		guard !value.unicodeScalars.contains(where: { scalar in
			scalar.properties.isWhitespace || scalar.value < 0x20 || forbiddenScalars.contains(scalar)
		}) else {
			return nil
		}

		value = value.lowercased(with: comparisonLocale)
		while value.hasSuffix(".") {
			value.removeLast()
		}
		return value.isEmpty ? nil : value
	}

	static func diagnosticHost(_ host: String?) -> String {
		guard let canonical = canonicalHost(host) else { return "invalid" }
		return String(canonical.prefix(96))
	}

	static func diagnosticReason(_ raw: String) -> String {
		let value = raw.lowercased(with: comparisonLocale)
		if value.contains("probe") { return "probe" }
		if value.contains("dns") { return "dns" }
		if value.contains("seed") { return "seed" }
		if value.contains("cache") { return "cache" }
		if value.contains("ramp") { return "ramp" }
		if value.contains("black") { return "blacklist" }
		if value.contains("fail") || value.contains("fallback") { return "failover" }
		return "admission"
	}

	static func replacingAuthority(
		of originalURL: URL,
		withHost host: String,
		scheme: String? = nil
	) -> URL? {
		guard decision(for: originalURL).isAllowed,
			  let replacementHost = canonicalHost(host),
			  let delimiter = originalURL.absoluteString.range(of: "://")
		else { return nil }

		let raw = originalURL.absoluteString
		let authorityStart = delimiter.upperBound
		let authorityEnd = raw[authorityStart...].firstIndex { character in
			character == "/" || character == "?" || character == "#"
		} ?? raw.endIndex
		let authority = String(raw[authorityStart..<authorityEnd])
		let userInfo: String
		if let at = authority.lastIndex(of: "@") {
			userInfo = String(authority[...at])
		} else {
			userInfo = ""
		}

		let originalScheme = String(raw[..<delimiter.lowerBound])
		let replacementScheme = scheme ?? originalScheme
		let suffix = String(raw[authorityEnd...])
		return URL(string: "\(replacementScheme)://\(userInfo)\(replacementHost)\(suffix)")
	}

	// MARK: - VOD CDN trust (VOD playback only — never a general host check)

	static var blockPCDN: Bool {
		get { UserDefaults.standard.object(forKey: "block_pcdn") as? Bool ?? true }
		set { UserDefaults.standard.set(newValue, forKey: "block_pcdn") }
	}

	private static let trustedVODCDNDomains = [
		"bilivideo.com", "bilivideo.cn", "bilibili.com", "hdslb.com",
	]

	static func admitsVODHost(_ url: URL) -> Bool {
		guard decision(for: url).isAllowed else { return false }
		return !blockPCDN || admitsTrustedVODHost(url)
	}

	static let proxyTFHost = "proxy-tf-all-ws.bilivideo.com"

	static func admitsTrustedVODHost(_ url: URL) -> Bool {
		guard let host = decision(for: url).canonicalHost else { return false }
		guard !host.contains("mcdn.bilivideo") else { return false }
		return trustedVODCDNDomains.contains { host == $0 || host.hasSuffix(".\($0)") }
	}

	static func isMCDNURL(_ url: URL) -> Bool {
		guard let host = decision(for: url).canonicalHost else { return false }
		return host.contains("mcdn.bilivideo") || url.path.hasPrefix("/v1/resource/")
	}

	static func isUPOSRewriteEligible(_ url: URL) -> Bool {
		guard let host = decision(for: url).canonicalHost else { return false }
		return host != proxyTFHost && !isMCDNURL(url)
	}

	/// Pick the best URL to rewrite onto a UPOS mirror: prefer a trusted UPOS host,
	/// then any non-MCDN URL (such as edge PCDN with `/upgcxcode/`). Never pick
	/// `/v1/resource/` or `mcdn.bilivideo` (UPOS rejects them with 403) or `proxy-tf`.
	static func uposRewriteBase(from urls: [URL]) -> URL? {
		urls.first(where: { admitsTrustedVODHost($0) && isUPOSRewriteEligible($0) })
			?? urls.first(where: { allows($0) && isUPOSRewriteEligible($0) })
	}

	static func proxyTFURL(for originalURL: URL) -> URL? {
		guard let host = decision(for: originalURL).canonicalHost,
			  host.contains("mcdn.bilivideo") else { return nil }
		var allowed = CharacterSet.alphanumerics
		allowed.insert(charactersIn: "-._~")
		guard let encoded = originalURL.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) else {
			return nil
		}
		return URL(string: "https://\(proxyTFHost)/?url=\(encoded)")
	}

	static func isProxyTFURL(_ url: URL) -> Bool {
		decision(for: url).canonicalHost == proxyTFHost
	}

	static func isThirdPartyRedirect(_ targetURL: URL, from sourceHost: String?) -> Bool {
		guard let source = canonicalHost(sourceHost),
			  !source.contains("mcdn.bilivideo"),
			  trustedVODCDNDomains.contains(where: { source == $0 || source.hasSuffix(".\($0)") })
		else { return false }
		return !admitsTrustedVODHost(targetURL)
	}

	static func maxEdgeConcurrency(forHost host: String) -> Int? {
		guard let canonical = canonicalHost(host) else { return nil }
		if canonical == proxyTFHost || canonical.contains("mcdn.bilivideo") {
			return 4
		}
		if canonical.contains("upcdnbda")
			|| canonical.contains("mirrorbd")
			|| canonical.contains("mirrorbos") {
			return 4
		}
		return nil
	}

	static func parseCacheHit(from response: HTTPURLResponse) -> Bool? {
		var normalized: [String: String] = [:]
		for (key, value) in response.allHeaderFields {
			guard let name = key as? String, let text = value as? String else { continue }
			normalized[name.lowercased(with: comparisonLocale)] = text
		}
		return parseCacheHit(headers: normalized)
	}

	/// Parse CDN cache hit/miss across Alibaba, Tencent, Huawei, Baidu, Telecom, and EdgeOne.
	/// Multi-hop chain headers (`Via`, `Cache-Status`, `Ctl-Cache-Status`) are evaluated on
	/// the outermost edge hop (earliest token) so an upstream HIT never masks an edge MISS.
	static func parseCacheHit(headers rawHeaders: [String: String]) -> Bool? {
		var headers: [String: String] = [:]
		headers.reserveCapacity(rawHeaders.count)
		for (key, value) in rawHeaders {
			headers[key.lowercased(with: comparisonLocale)] = value
		}

		func earliestHitOrMiss(_ raw: String) -> Bool? {
			let lowered = raw.lowercased(with: comparisonLocale)
			let hitRange = lowered.range(of: "hit")
			let missRange = lowered.range(of: "miss")
			switch (hitRange, missRange) {
			case (let h?, let m?):
				return h.lowerBound < m.lowerBound
			case (.some, nil):
				return true
			case (nil, .some):
				return false
			case (nil, nil):
				return nil
			}
		}

		for key in ["x-cache-lookup", "eo-cache-status", "x-cache-status", "x-cache", "x-hit"] {
			if let value = headers[key], let verdict = earliestHitOrMiss(value) {
				return verdict
			}
		}
		for key in ["cache-status", "ctl-cache-status", "via"] {
			if let value = headers[key], let verdict = earliestHitOrMiss(value) {
				return verdict
			}
		}
		if let timing = headers["server-timing"]?.lowercased(with: comparisonLocale),
		   timing.contains("cdn-cache") {
			if timing.contains("desc=hit") { return true }
			if timing.contains("desc=miss") { return false }
		}
		return nil
	}

	private static let mcdnResourcePrefix = "/v1/resource/upgcxcode/"
	private static let defaultRecoveredUPOSHost = "upos-sz-mirrorcos.bilivideo.com"

	/// Extract the shared 32-char request trid from any non-MCDN URL in the same
	/// playurl response and normalize it to the 36-char `0000`-prefixed form that
	/// `os=mcdn` signatures expect.
	static func extractMCDNTRID(from rawURLs: [String]) -> String? {
		for raw in rawURLs {
			guard let comps = URLComponents(string: raw),
				  let value = comps.queryItems?.first(where: { $0.name == "trid" })?.value,
				  !value.isEmpty
			else { continue }
			if value.hasPrefix("0000"), value.count == 36 {
				return value
			}
			if value.count == 32 {
				return "0000" + value
			}
		}
		return nil
	}

	/// Reconstruct a UPOS-compatible URL from a `/v1/resource/upgcxcode/` MCDN URL
	/// using the sibling `trid` from the same playurl response.
	static func reconstructUPOSURL(
		from mcdnURL: URL,
		trid: String,
		host: String = defaultRecoveredUPOSHost
	) -> URL? {
		guard isMCDNURL(mcdnURL),
			  let targetHost = canonicalHost(host),
			  !trid.isEmpty,
			  var comps = URLComponents(url: mcdnURL, resolvingAgainstBaseURL: false),
			  comps.path.hasPrefix(mcdnResourcePrefix),
			  let encodedItems = comps.percentEncodedQueryItems,
			  let decodedItems = comps.queryItems,
			  decodedItems.contains(where: { $0.name == "upsig" && !($0.value ?? "").isEmpty }),
			  let uparams = decodedItems.first(where: { $0.name == "uparams" })?.value,
			  uparams.split(separator: ",").contains("trid")
		else { return nil }

		let normalizedTRID: String
		if trid.hasPrefix("0000"), trid.count == 36 {
			normalizedTRID = trid
		} else if trid.count == 32 {
			normalizedTRID = "0000" + trid
		} else {
			return nil
		}

		comps.scheme = "https"
		comps.host = targetHost
		comps.port = nil
		comps.path = String(comps.path.dropFirst("/v1/resource".count))
		var kept = encodedItems.filter {
			$0.name != "traceid" && $0.name != "sign" && $0.name != "trid"
		}
		kept.append(URLQueryItem(name: "trid", value: normalizedTRID))
		comps.percentEncodedQueryItems = kept
		guard let rebuilt = comps.url,
			  admitsTrustedVODHost(rebuilt),
			  isUPOSRewriteEligible(rebuilt)
		else { return nil }
		return rebuilt
	}

	static func resolveTrackURLs(
		_ rawURLs: [String],
		sharedMCDNTRID: String?,
		blockPCDN: Bool = CDNHostPolicy.blockPCDN
	) -> (urls: [String], recoveredFromMCDN: Bool) {
		guard blockPCDN,
			  let trid = sharedMCDNTRID,
			  isPureMCDN(rawURLs)
		else {
			return (rawURLs, false)
		}
		var seen: Set<String> = []
		let recovered = rawURLs.compactMap { raw -> String? in
			guard let url = URL(string: raw),
				  let rebuilt = reconstructUPOSURL(from: url, trid: trid)?.absoluteString,
				  seen.insert(rebuilt).inserted
			else { return nil }
			return rebuilt
		}
		guard !recovered.isEmpty else { return (rawURLs, false) }
		return (recovered + rawURLs, true)
	}

	/// Order VOD candidate URLs for secondary consumers (casting, GIF export):
	/// recover pure-MCDN tracks using sibling `trid`, prefer trusted UPOS hosts,
	/// rewrite PCDN `/upgcxcode/` onto standard mirrors, fall back to `proxy-tf`
	/// for MCDN, and keep original untrusted URLs last.
	static func orderedVODCandidateURLs(
		_ rawURLs: [String],
		sharedMCDNTRID: String? = nil,
		blockPCDN: Bool = CDNHostPolicy.blockPCDN
	) -> [URL] {
		let resolved = resolveTrackURLs(rawURLs, sharedMCDNTRID: sharedMCDNTRID, blockPCDN: blockPCDN)
		var seen: Set<String> = []
		let parsed: [URL] = resolved.urls.compactMap { raw in
			let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !trimmed.isEmpty,
				  let url = URL(string: trimmed),
				  allows(url),
				  seen.insert(url.absoluteString).inserted
			else { return nil }
			return url
		}
		guard !parsed.isEmpty else { return [] }
		guard blockPCDN else { return parsed }

		let trusted = parsed.filter { admitsTrustedVODHost($0) }
		let untrusted = parsed.filter { !admitsTrustedVODHost($0) }
		var ordered: [URL] = []
		var outSeen: Set<String> = []
		func appendUnique(_ url: URL) {
			if outSeen.insert(url.absoluteString).inserted {
				ordered.append(url)
			}
		}

		for url in trusted { appendUnique(url) }
		if trusted.isEmpty, let base = uposRewriteBase(from: untrusted) {
			for mirror in [CDNService.ali, .cos, .hw08c] {
				if let rewritten = mirror.safeRewriteURL(base) {
					appendUnique(rewritten)
				}
			}
		}
		if trusted.isEmpty || resolved.recoveredFromMCDN {
			for url in untrusted {
				if let proxied = proxyTFURL(for: url) {
					appendUnique(proxied)
				}
			}
		}
		for url in untrusted { appendUnique(url) }
		return ordered
	}

	static let pureMCDNMaxRefetchAttempts = 2
	static let pureMCDNRefetchDelay: Duration = .milliseconds(150)

	static func isPureMCDN(_ rawURLs: [String]) -> Bool {
		let parsed = rawURLs.compactMap { URL(string: $0) }.filter(allows)
		return !parsed.isEmpty && parsed.allSatisfy(isMCDNURL)
	}

	static func pureMCDNScore(videoURLs: [String], audioURLs: [String]? = nil) -> Int {
		var score = isPureMCDN(videoURLs) ? 2 : 0
		if let audioURLs, isPureMCDN(audioURLs) {
			score += 1
		}
		return score
	}

	static func refetchIfPureMCDN<T>(
		isolation: isolated (any Actor)? = #isolation,
		initial: T,
		blockPCDN: Bool = CDNHostPolicy.blockPCDN,
		maxAttempts: Int = pureMCDNMaxRefetchAttempts,
		retryDelay: Duration = pureMCDNRefetchDelay,
		score: (T) -> Int,
		shouldContinue: () -> Bool = { true },
		fetch: () async throws -> T?,
		sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
	) async -> (result: T, attempts: Int, initialScore: Int, finalScore: Int) {
		let initialScore = score(initial)
		guard blockPCDN, maxAttempts > 0, initialScore > 0 else {
			return (initial, 0, initialScore, initialScore)
		}
		var best = initial
		var bestScore = initialScore
		var attempts = 0
		while attempts < maxAttempts, bestScore > 0, !Task.isCancelled, shouldContinue() {
			if retryDelay > .zero {
				do {
					try await sleep(retryDelay)
				} catch {
					break
				}
			}
			guard !Task.isCancelled, shouldContinue() else { break }
			attempts += 1
			do {
				guard let candidate = try await fetch() else { continue }
				let candidateScore = score(candidate)
				if candidateScore < bestScore {
					best = candidate
					bestScore = candidateScore
				}
			} catch {
				break
			}
		}
		return (best, attempts, initialScore, bestScore)
	}
}
