import Foundation
import os

public enum BiliTimestampLinkParser {
	private static let timestampRegex = try? NSRegularExpression(
		pattern: "(?<![A-Za-z0-9:.])(?:([0-9]{1,2}):([0-5][0-9]):([0-5][0-9])|([0-5]?[0-9]):([0-5][0-9]))(?![A-Za-z0-9:]|\\.[0-9])"
	)

	private static let timestampCache = OSAllocatedUnfairLock(
		initialState: [String: [String: URL]]()
	)

	private static func hasDigitColonDigit(_ text: String) -> Bool {
		var prevIsDigit = false
		var sawDigitColon = false
		for byte in text.utf8 {
			let isDigit = byte >= 0x30 && byte <= 0x39
			if sawDigitColon, isDigit { return true }
			sawDigitColon = prevIsDigit && byte == 0x3A // ':'
			prevIsDigit = isDigit
		}
		return false
	}

	public static func timestampLinks(in text: String) -> [String: URL] {
		guard hasDigitColonDigit(text) else { return [:] }
		if let cached = timestampCache.withLock({ $0[text] }) { return cached }
		guard let regex = timestampRegex else { return [:] }
		var found: [String: URL] = [:]
		let ns = text as NSString
		for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
			let token = ns.substring(with: match.range)
			let seconds: Int
			if match.range(at: 1).location != NSNotFound {
				let hours = Int(ns.substring(with: match.range(at: 1))) ?? 0
				let minutes = Int(ns.substring(with: match.range(at: 2))) ?? 0
				let secs = Int(ns.substring(with: match.range(at: 3))) ?? 0
				seconds = hours * 3600 + minutes * 60 + secs
			} else {
				let minutes = Int(ns.substring(with: match.range(at: 4))) ?? 0
				let secs = Int(ns.substring(with: match.range(at: 5))) ?? 0
				seconds = minutes * 60 + secs
			}
			found[token] = URL(string: "swiftpili://seek?t=\(seconds)")
		}
		let links = found
		timestampCache.withLock {
			if $0.count >= 1024 { $0.removeAll(keepingCapacity: true) }
			$0[text] = links
		}
		return links
	}

	public static func seekSeconds(from url: URL) -> TimeInterval? {
		guard url.scheme?.lowercased() == "swiftpili",
			  url.host()?.lowercased() == "seek" else { return nil }
		if let rawQuery = URLComponents(url: url, resolvingAgainstBaseURL: false)?
			.queryItems?
			.first(where: { $0.name == "t" })?
			.value,
		   let seconds = Double(rawQuery),
		   seconds.isFinite,
		   seconds >= 0 {
			return seconds
		}
		let last = url.lastPathComponent
		if !last.isEmpty, last != "/",
		   let seconds = Double(last),
		   seconds.isFinite,
		   seconds >= 0 {
			return seconds
		}
		return nil
	}
}
