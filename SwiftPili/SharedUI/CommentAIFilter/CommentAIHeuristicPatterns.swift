import Foundation

enum CommentAIHeuristicPatterns {
	private static let excludedBotSuffixWords: Set<String> = [
		"robot", "irobot", "abbot", "turbot", "sabot", "talbot", "marbot"
	]

	private static let exactAsciiBotWords: Set<String> = [
		"bot", "llm", "chatgpt", "gpt4", "aigc", "aibot", "aiagent", "openclaw", "clawbot"
	]

	private static let personaTokenPrecedingChars: Set<Character> = [
		"罚", "喂", "赚", "扣", "省", "烧", "耗", "给", "两", "几", "个", "点", "续", "充", "吃"
	]

	static func countMatches(in text: String, phrases: [String]) -> Int {
		guard !text.isEmpty, !phrases.isEmpty else { return 0 }
		let matched = text.utf8.withContiguousStorageIfAvailable { haystack -> Int in
			var count = 0
			for phrase in phrases {
				let hit = phrase.utf8.withContiguousStorageIfAvailable { needle in
					containsUTF8(haystack, needle)
				} ?? text.contains(phrase)
				if hit { count += 1 }
			}
			return count
		}
		if let matched { return matched }
		var hits = 0
		for phrase in phrases where text.contains(phrase) {
			hits += 1
		}
		return hits
	}

	static func containsAny(in text: String, phrases: [String]) -> Bool {
		guard !text.isEmpty, !phrases.isEmpty else { return false }
		if let matched = text.utf8.withContiguousStorageIfAvailable({ haystack -> Bool in
			for phrase in phrases {
				let hit = phrase.utf8.withContiguousStorageIfAvailable { needle in
					containsUTF8(haystack, needle)
				} ?? text.contains(phrase)
				if hit { return true }
			}
			return false
		}) {
			return matched
		}
		return phrases.contains { text.contains($0) }
	}

	static func countParallelRhetoricPairs(in text: String) -> Int {
		guard !text.isEmpty else { return 0 }
		let pairs = CommentAIHeuristicDictionaries.parallelRhetoricPairs
		if let matched = text.utf8.withContiguousStorageIfAvailable({ haystack -> Int in
			var count = 0
			for pair in pairs {
				let a = pair.0.utf8.withContiguousStorageIfAvailable { containsUTF8(haystack, $0) } ?? text.contains(pair.0)
				guard a else { continue }
				let b = pair.1.utf8.withContiguousStorageIfAvailable { containsUTF8(haystack, $0) } ?? text.contains(pair.1)
				if b { count += 1 }
			}
			return count
		}) {
			return matched
		}
		return pairs.reduce(0) { acc, pair in
			acc + (text.contains(pair.0) && text.contains(pair.1) ? 1 : 0)
		}
	}

	@inline(__always)
	private static func containsUTF8(_ haystack: UnsafeBufferPointer<UInt8>, _ needle: UnsafeBufferPointer<UInt8>) -> Bool {
		let nCount = needle.count
		let hCount = haystack.count
		guard nCount > 0, nCount <= hCount,
			  let hBase = haystack.baseAddress, let nBase = needle.baseAddress else { return false }
		let first = nBase[0]
		let lastStart = hCount - nCount
		var i = 0
		while i <= lastStart {
			if hBase[i] == first {
				var j = 1
				while j < nCount && hBase[i + j] == nBase[j] {
					j += 1
				}
				if j == nCount { return true }
			}
			i += 1
		}
		return false
	}

	static func hasAsciiBotToken(in lower: String) -> Bool {
		var i = lower.utf8.startIndex
		let end = lower.utf8.endIndex
		while i < end {
			while i < end && !isASCIIAlnum(lower.utf8[i]) { i = lower.utf8.index(after: i) }
			let start = i
			while i < end && isASCIIAlnum(lower.utf8[i]) { i = lower.utf8.index(after: i) }
			guard start < i else { continue }
			let word = String(decoding: lower.utf8[start..<i], as: UTF8.self)
			if exactAsciiBotWords.contains(word) { return true }
			if word.count >= 4, word.hasSuffix("bot"), !excludedBotSuffixWords.contains(word) {
				return true
			}
		}
		return false
	}

	@inline(__always)
	private static func isASCIIAlnum(_ b: UInt8) -> Bool {
		(b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
	}

	static func hasPersonaTokenReference(in lower: String) -> Bool {
		guard lower.contains("token") else { return false }
		var searchStart = lower.startIndex
		while let range = lower.range(of: "token", range: searchStart..<lower.endIndex) {
			var cursor = range.lowerBound
			var steps = 0
			while cursor > lower.startIndex, steps < 6 {
				cursor = lower.index(before: cursor)
				let ch = lower[cursor]
				if ch == "\n" || ch == "，" || ch == "," || ch == "。" || ch == "." { break }
				if personaTokenPrecedingChars.contains(ch) { return true }
				steps += 1
			}
			searchStart = range.upperBound
		}
		return false
	}

	static func hasRoleplayActionParenthetical(_ text: String) -> Bool {
		guard text.utf8.contains(0x28) || text.contains("（") else { return false }
		var actionStageDirections = 0
		var openStart: String.Index?
		var expectedClose: Character = ")"
		var idx = text.startIndex
		while idx < text.endIndex {
			let char = text[idx]
			let next = text.index(after: idx)
			if openStart == nil {
				if char == "（" {
					openStart = next
					expectedClose = "）"
				} else if char == "(" {
					openStart = next
					expectedClose = ")"
				}
			} else if char == expectedClose, let start = openStart {
				if start < idx {
					let slice = text[start..<idx].trimmingCharacters(in: .whitespaces)
					if !slice.isEmpty {
						if containsAny(in: slice, phrases: CommentAIHeuristicDictionaries.roleplayActionKeywords) {
							return true
						}
						if (2...14).contains(slice.count), !slice.contains("http"),
						   containsAny(in: slice, phrases: CommentAIHeuristicDictionaries.roleplayActionModifiers) {
							actionStageDirections += 1
							if actionStageDirections >= 2 || slice.hasPrefix("轻轻") || slice.hasPrefix("默默") || slice.hasPrefix("悄悄") {
								return true
							}
						}
					}
				}
				openStart = nil
			}
			idx = next
		}
		return false
	}

	static func hasOwnerLinkMention(in text: String, authorName: String) -> Bool {
		guard text.utf8.contains(0x40) else { return false }
		let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
		let scanText: Substring
		if trimmed.hasPrefix("回复 @") || trimmed.hasPrefix("回复@") {
			guard let colonIndex = trimmed.firstIndex(where: { $0 == ":" || $0 == "：" }) else {
				return false
			}
			scanText = trimmed[trimmed.index(after: colonIndex)...]
		} else {
			scanText = trimmed[...]
		}

		guard scanText.utf8.contains(0x40) else { return false }
		let scanString = String(scanText)
		if containsAny(in: scanString, phrases: CommentAIHeuristicDictionaries.ownerMentionPhrases) {
			return true
		}

		let authorLower = authorName.lowercased()
		let authorHasBotSuffix = containsAny(
			in: authorLower, phrases: CommentAIHeuristicDictionaries.ownerPossessiveAuthorMarkers
		)
		let parts = scanText.split(separator: "@", omittingEmptySubsequences: true)
		for part in parts.dropFirst(scanText.hasPrefix("@") ? 0 : 1) {
			let mention = part.prefix { !$0.isWhitespace && $0 != "，" && $0 != "," && $0 != "：" && $0 != ":" }
			let mentionLower = mention.lowercased()
			if mentionLower.contains("主人") { return true }
			if sharesOwnerStem(mentionLower, authorLower, authorHasBotSuffix: authorHasBotSuffix) {
				return true
			}
		}
		return false
	}

	private static func sharesOwnerStem(_ mention: String, _ author: String, authorHasBotSuffix: Bool) -> Bool {
		let minLen = authorHasBotSuffix ? 2 : 3
		guard min(mention.count, author.count) >= minLen else { return false }
		return author.contains(mention) || mention.contains(author)
	}

	static func hasMarkdownArtifacts(_ text: String) -> Bool {
		if hasMarkdownBold(text) { return true }
		guard text.utf8.contains(0x23) || text.utf8.contains(0x2D) || text.utf8.contains(0x2A) else {
			return false
		}
		for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
			let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
			if trimmed.hasPrefix("### ") || trimmed.hasPrefix("## ")
				|| trimmed.hasPrefix("- **") || trimmed.hasPrefix("* **") {
				return true
			}
		}
		return false
	}

	private static func hasMarkdownBold(_ text: String) -> Bool {
		var searchStart = text.startIndex
		while let open = text.range(of: "**", range: searchStart..<text.endIndex) {
			guard let close = text.range(of: "**", range: open.upperBound..<text.endIndex) else {
				return false
			}
			let inner = text[open.upperBound..<close.lowerBound]
			if !inner.isEmpty, inner.count <= 60, !inner.contains("\n"),
			   inner.contains(where: { $0 != "*" && !$0.isWhitespace }) {
				return true
			}
			searchStart = close.upperBound
		}
		return false
	}

	static func hasStructuredNumberedList(_ text: String) -> Bool {
		if hasArabicNumberedList(text) { return true }
		let pairs: [(String, String)] = [
			("1、", "2、"), ("①", "②"), ("一、", "二、"), ("第一", "第二")
		]
		if pairs.contains(where: { text.contains($0.0) && text.contains($0.1) }) {
			return true
		}
		var bulletLines = 0
		for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
			let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
			if trimmed.hasPrefix("- ") || trimmed.hasPrefix("• ") || trimmed.hasPrefix("* ") {
				bulletLines += 1
				if bulletLines >= 3 { return true }
			}
		}
		return false
	}

	private static func hasArabicNumberedList(_ text: String) -> Bool {
		func hasMarker(_ digit: Character) -> Bool {
			let marker = "\(digit)."
			var start = text.startIndex
			while let range = text.range(of: marker, range: start..<text.endIndex) {
				let validBefore: Bool
				if range.lowerBound == text.startIndex {
					validBefore = true
				} else {
					let prev = text[text.index(before: range.lowerBound)]
					validBefore = prev.isWhitespace || prev == "\n" || prev == "：" || prev == ":"
						|| prev == "；" || prev == ";" || prev == "。"
				}
				let validAfter: Bool
				if range.upperBound == text.endIndex {
					validAfter = false
				} else {
					let next = text[range.upperBound]
					validAfter = !(next.isASCII && next.isNumber)
				}
				if validBefore && validAfter { return true }
				start = range.upperBound
			}
			return false
		}
		return hasMarker("1") && hasMarker("2")
	}

	static func hasRepeatedEmDash(_ text: String) -> Bool {
		guard let first = text.range(of: "——") else { return false }
		return text.range(of: "——", range: first.upperBound..<text.endIndex) != nil
	}

	static func countEmojiBullets(in text: String) -> Int {
		let scalars = CommentAIHeuristicDictionaries.bulletEmojiScalars
		var count = 0
		for scalar in text.unicodeScalars where scalars.contains(scalar.value) {
			count += 1
		}
		return count
	}

	static func isSuspiciousBatchUsername(_ lower: String) -> Bool {
		var digitCount = 0
		var trailingDigits = 0
		for b in lower.utf8 {
			if b >= 0x30 && b <= 0x39 {
				digitCount += 1
				trailingDigits += 1
			} else {
				trailingDigits = 0
			}
		}
		if (lower.hasPrefix("bili_") || lower.hasPrefix("用户")), digitCount >= 6 {
			return true
		}
		return trailingDigits >= 5 && lower.count >= 8
	}

	static func hasTimestampReference(_ text: String) -> Bool {
		let bytes = text.utf8
		guard bytes.count >= 4 else { return false }
		var prevIsDigit = false
		var i = bytes.startIndex
		while i < bytes.endIndex {
			let b = bytes[i]
			let isDigit = b >= 0x30 && b <= 0x39
			if prevIsDigit && b == 0x3A { // ':'
				let n1 = bytes.index(after: i)
				if n1 < bytes.endIndex, bytes[n1] >= 0x30, bytes[n1] <= 0x39 {
					let n2 = bytes.index(after: n1)
					if n2 < bytes.endIndex, bytes[n2] >= 0x30, bytes[n2] <= 0x39 {
						return true
					}
				}
			} else if prevIsDigit && b == 0xEF { // '：' = EF BC 9A
				let m1 = bytes.index(after: i)
				if m1 < bytes.endIndex, bytes[m1] == 0xBC {
					let m2 = bytes.index(after: m1)
					if m2 < bytes.endIndex, bytes[m2] == 0x9A {
						let n1 = bytes.index(after: m2)
						if n1 < bytes.endIndex, bytes[n1] >= 0x30, bytes[n1] <= 0x39 {
							let n2 = bytes.index(after: n1)
							if n2 < bytes.endIndex, bytes[n2] >= 0x30, bytes[n2] <= 0x39 {
								return true
							}
						}
					}
				}
			}
			prevIsDigit = isDigit
			i = bytes.index(after: i)
		}
		return false
	}

	static func punctuationDensityScore(_ text: String) -> Int {
		var count = 0
		for scalar in text.unicodeScalars {
			switch scalar.value {
			case 0xFF0C, 0x3002, 0xFF1B, 0xFF1A: // ，。；：
				count += 1
			default:
				break
			}
		}
		return count
	}
}
