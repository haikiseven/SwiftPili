import Foundation

public enum CDNHostPolicy {
	// MARK: - Structural validity (shared by every CDN path)

	public enum RejectionReason: String, Equatable, Sendable {
		case malformedURL = "malformed_url"
		case unsupportedScheme = "unsupported_scheme"
		case missingHost = "missing_host"
		case malformedHost = "malformed_host"
	}

	public struct Decision: Equatable, Sendable {
		public let canonicalHost: String?
		public let rejection: RejectionReason?

		public var isAllowed: Bool { canonicalHost != nil && rejection == nil }
		public var reason: String { rejection?.rawValue ?? "allowed" }
	}

	private static let comparisonLocale = Locale(identifier: "en_US_POSIX")

	public static func decision(for url: URL) -> Decision {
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

	public static func decision(for urlString: String) -> Decision {
		guard let url = URL(string: urlString) else {
			return Decision(canonicalHost: nil, rejection: .malformedURL)
		}
		return decision(for: url)
	}

	public static func decision(forHost host: String?) -> Decision {
		guard let canonical = canonicalHost(host) else {
			return Decision(canonicalHost: nil, rejection: host == nil ? .missingHost : .malformedHost)
		}
		return Decision(canonicalHost: canonical, rejection: nil)
	}

	public static func allows(_ url: URL) -> Bool {
		decision(for: url).isAllowed
	}

	public static func allows(_ urlString: String) -> Bool {
		decision(for: urlString).isAllowed
	}

	public static func allowsHost(_ host: String?) -> Bool {
		decision(forHost: host).isAllowed
	}

	public static func canonicalHost(_ host: String?) -> String? {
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

	public static func diagnosticHost(_ host: String?) -> String {
		guard let canonical = canonicalHost(host) else { return "invalid" }
		return String(canonical.prefix(96))
	}

	public static func diagnosticReason(_ raw: String) -> String {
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

	public static func replacingAuthority(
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

	public static var blockPCDN: Bool {
		get { UserDefaults.standard.object(forKey: "block_pcdn") as? Bool ?? true }
		set { UserDefaults.standard.set(newValue, forKey: "block_pcdn") }
	}

	private static let trustedVODCDNDomains = [
		"bilivideo.com", "bilivideo.cn", "bilibili.com", "hdslb.com",
	]

	public static func admitsVODHost(_ url: URL) -> Bool {
		guard decision(for: url).isAllowed else { return false }
		return !blockPCDN || admitsTrustedVODHost(url)
	}

	public static let proxyTFHost = "proxy-tf-all-ws.bilivideo.com"

	public static func admitsTrustedVODHost(_ url: URL) -> Bool {
		guard let host = decision(for: url).canonicalHost else { return false }
		guard !host.contains("mcdn.bilivideo") else { return false }
		return trustedVODCDNDomains.contains { host == $0 || host.hasSuffix(".\($0)") }
	}

	public static func isMCDNURL(_ url: URL) -> Bool {
		guard let host = decision(for: url).canonicalHost else { return false }
		return host.contains("mcdn.bilivideo") || url.path.hasPrefix("/v1/resource/")
	}

	public static func isUPOSRewriteEligible(_ url: URL) -> Bool {
		guard let host = decision(for: url).canonicalHost else { return false }
		return host != proxyTFHost && !isMCDNURL(url)
	}

	/// Pick the best URL to rewrite onto a UPOS mirror: prefer a trusted UPOS host,
	/// then any non-MCDN URL (such as edge PCDN with `/upgcxcode/`). Never pick
	/// `/v1/resource/` or `mcdn.bilivideo` (UPOS rejects them with 403) or `proxy-tf`.
	public static func uposRewriteBase(from urls: [URL]) -> URL? {
		urls.first(where: { admitsTrustedVODHost($0) && isUPOSRewriteEligible($0) })
			?? urls.first(where: { allows($0) && isUPOSRewriteEligible($0) })
	}

	public static func proxyTFURL(for originalURL: URL) -> URL? {
		guard let host = decision(for: originalURL).canonicalHost,
			  host.contains("mcdn.bilivideo") else { return nil }
		var allowed = CharacterSet.alphanumerics
		allowed.insert(charactersIn: "-._~")
		guard let encoded = originalURL.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) else {
			return nil
		}
		return URL(string: "https://\(proxyTFHost)/?url=\(encoded)")
	}

	public static let pureMCDNMaxRefetchAttempts = 2
	public static let pureMCDNRefetchDelay: Duration = .milliseconds(150)

	public static func isPureMCDN(_ rawURLs: [String]) -> Bool {
		let parsed = rawURLs.compactMap { URL(string: $0) }.filter(allows)
		return !parsed.isEmpty && parsed.allSatisfy(isMCDNURL)
	}

	public static func pureMCDNScore(videoURLs: [String], audioURLs: [String]? = nil) -> Int {
		var score = isPureMCDN(videoURLs) ? 2 : 0
		if let audioURLs, isPureMCDN(audioURLs) {
			score += 1
		}
		return score
	}

	public static func refetchIfPureMCDN<T>(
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
