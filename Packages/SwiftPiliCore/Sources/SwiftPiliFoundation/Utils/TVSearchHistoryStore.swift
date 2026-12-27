import Foundation
import Observation

@MainActor
@Observable
public final class TVSearchHistoryStore {
	public struct Entry: Codable, Equatable, Hashable, Sendable, Identifiable {
		public let keyword: String
		public let searchedAt: Date

		public var id: String { keyword }

		public init(keyword: String, searchedAt: Date = .now) {
			self.keyword = keyword
			self.searchedAt = searchedAt
		}
	}

	public static let shared = TVSearchHistoryStore()

	public private(set) var entries: [Entry]
	public var keywords: [String] { entries.map(\.keyword) }

	private let storageURL: URL
	private let maxEntries: Int
	private let fileManager: FileManager

	public init(
		storageURL: URL = TVSearchHistoryStore.defaultStorageURL(),
		maxEntries: Int = 50,
		fileManager: FileManager = .default
	) {
		self.storageURL = storageURL
		self.maxEntries = max(1, maxEntries)
		self.fileManager = fileManager
		self.entries = Self.load(from: storageURL, fileManager: fileManager, maxEntries: max(1, maxEntries))
	}

	public static func defaultStorageURL() -> URL {
		#if os(tvOS)
		let directory: FileManager.SearchPathDirectory = .cachesDirectory
		#else
		let directory: FileManager.SearchPathDirectory = .applicationSupportDirectory
		#endif
		let base = FileManager.default.urls(for: directory, in: .userDomainMask).first
			?? FileManager.default.temporaryDirectory
		return base
			.appendingPathComponent("SwiftPili", isDirectory: true)
			.appendingPathComponent("tv_search_history_v1.json", isDirectory: false)
	}

	public func record(_ keyword: String, at date: Date = .now) {
		let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { return }
		entries.removeAll { $0.keyword == trimmed }
		entries.insert(Entry(keyword: trimmed, searchedAt: date), at: 0)
		if entries.count > maxEntries {
			entries.removeLast(entries.count - maxEntries)
		}
		save()
	}

	public func remove(_ keyword: String) {
		let before = entries.count
		entries.removeAll { $0.keyword == keyword }
		if entries.count != before {
			save()
		}
	}

	public func clear() {
		guard !entries.isEmpty else { return }
		entries.removeAll()
		save()
	}

	public func reload() {
		entries = Self.load(from: storageURL, fileManager: fileManager, maxEntries: maxEntries)
	}

	private func save() {
		do {
			let encoder = JSONEncoder()
			encoder.dateEncodingStrategy = .iso8601
			let data = try encoder.encode(entries)
			let parent = storageURL.deletingLastPathComponent()
			if !fileManager.fileExists(atPath: parent.path) {
				try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
			}
			try data.write(to: storageURL, options: [.atomic])
		} catch {
			PlayerLog.log("[TVSearchHistory] failed to save: \(error)")
		}
	}

	private static func load(
		from storageURL: URL,
		fileManager: FileManager,
		maxEntries: Int
	) -> [Entry] {
		guard fileManager.fileExists(atPath: storageURL.path),
			  let data = try? Data(contentsOf: storageURL) else {
			return []
		}
		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .iso8601
		guard let decoded = try? decoder.decode([Entry].self, from: data) else {
			return []
		}
		var seen: Set<String> = []
		var cleaned: [Entry] = []
		for entry in decoded {
			let keyword = entry.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !keyword.isEmpty, seen.insert(keyword).inserted else { continue }
			cleaned.append(Entry(keyword: keyword, searchedAt: entry.searchedAt))
			if cleaned.count >= maxEntries { break }
		}
		return cleaned
	}
}
