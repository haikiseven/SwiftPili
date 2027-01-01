import Foundation

struct DefaultFavoriteFolder: Codable, Equatable, Sendable {
	let id: Int
	let title: String
}

@MainActor
enum DefaultFavoriteFolderStore {
	private static let keyPrefix = "swiftpili.default_favorite_folder."

	private static func storageKey(for mid: String?) -> String? {
		guard let trimmed = mid?.trimmingCharacters(in: .whitespacesAndNewlines),
			  !trimmed.isEmpty else { return nil }
		return keyPrefix + trimmed
	}

	static func current(
		for mid: String? = AuthManager.shared.dedeUserID,
		defaults: UserDefaults = .standard
	) -> DefaultFavoriteFolder? {
		guard let key = storageKey(for: mid),
			  let data = defaults.data(forKey: key),
			  let folder = try? JSONDecoder().decode(DefaultFavoriteFolder.self, from: data),
			  folder.id > 0 else { return nil }
		return folder
	}

	static func set(
		_ folder: DefaultFavoriteFolder?,
		for mid: String? = AuthManager.shared.dedeUserID,
		defaults: UserDefaults = .standard
	) {
		guard let key = storageKey(for: mid) else { return }
		if let folder, folder.id > 0, let data = try? JSONEncoder().encode(folder) {
			defaults.set(data, forKey: key)
		} else {
			defaults.removeObject(forKey: key)
		}
	}

	static func isDefault(
		folderID: Int,
		for mid: String? = AuthManager.shared.dedeUserID,
		defaults: UserDefaults = .standard
	) -> Bool {
		current(for: mid, defaults: defaults)?.id == folderID
	}
}

@MainActor
final class VideoActionSheetFolders {
	typealias Folder = FavFolderListResult.FavFolder
	typealias Metadata = [Int: FavoriteFolderResult.FavoriteFolder]
	typealias Reload = @MainActor () async -> [Folder]

	static func metadataByID(_ list: [FavoriteFolderResult.FavoriteFolder]) -> Metadata {
		Dictionary(list.lazy.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
	}

	private(set) var folders: [Folder]
	private(set) var selection: Set<Int>
	private(set) var metadata: Metadata
	private(set) var defaultFolder: DefaultFavoriteFolder?
	private(set) var isCreating = false
	private(set) var metadataTask: Task<Void, Never>?
	private var retired = false
	private let aid: Int?
	private let current: () -> Bool
	private let saveDefaultFolder: (DefaultFavoriteFolder?) -> Void
	private let fetchMetadata: @MainActor () async -> Metadata?
	private let cache: (Metadata) -> Void
	private let create: @MainActor (String, Bool) async throws -> Void
	private let fetchFolders: @MainActor (Int) async throws -> [Folder]
	var reload: Reload?

	private static var lastMetadata: (session: UUID, revision: UInt64, folders: Metadata)?
	private var refreshSeed = false

	convenience init(folders: [Folder], selection: Set<Int>, aid: Int?) {
		let session = AuthManager.shared.sessionGeneration
		let revision = AccountManager.shared.identityRevision
		let mid = AuthManager.shared.dedeUserID
		let resolvedAid = [aid, VideoDetailViewModel.lastLoadedFavAid, PlayerViewModel.existingShared?.currentAid]
			.compactMap { $0 }.first { $0 > 0 }
		let seed = Self.lastMetadata.flatMap { $0.session == session && $0.revision == revision ? $0.folders : nil }
		self.init(folders: folders, selection: selection, aid: resolvedAid, metadata: seed ?? [:],
				  defaultFolder: DefaultFavoriteFolderStore.current(for: mid),
				  saveDefaultFolder: { DefaultFavoriteFolderStore.set($0, for: mid) },
				  current: { session == AuthManager.shared.sessionGeneration && revision == AccountManager.shared.identityRevision },
				  fetchMetadata: {
					  guard let mid = AuthManager.shared.dedeUserID.flatMap(Int.init), mid > 0,
							let list = try? await UserAPI.getFavorites(mid: mid).list else { return nil }
					  return Self.metadataByID(list)
				  },
				  cache: { Self.lastMetadata = (session, revision, $0) },
				  create: { try await UserAPI.createFavoriteFolder(title: $0, isPrivate: $1) },
				  fetchFolders: { try await VideoAPI.getFavFolders(aid: $0) })
		refreshSeed = seed != nil
	}

	init(folders: [Folder], selection: Set<Int>, aid: Int?, metadata: Metadata,
		 defaultFolder: DefaultFavoriteFolder? = nil,
		 saveDefaultFolder: @escaping (DefaultFavoriteFolder?) -> Void = { _ in },
		 current: @escaping () -> Bool, fetchMetadata: @escaping @MainActor () async -> Metadata?,
		 cache: @escaping (Metadata) -> Void, create: @escaping @MainActor (String, Bool) async throws -> Void,
		 fetchFolders: @escaping @MainActor (Int) async throws -> [Folder]) {
		self.folders = folders
		self.selection = selection
		self.aid = aid
		self.metadata = metadata
		self.defaultFolder = defaultFolder
		self.saveDefaultFolder = saveDefaultFolder
		self.current = current
		self.fetchMetadata = fetchMetadata
		self.cache = cache
		self.create = create
		self.fetchFolders = fetchFolders
	}

	var isCurrent: Bool { !retired && current() }

	func isDefaultSaveFolder(_ id: Int) -> Bool {
		defaultFolder?.id == id
	}

	@discardableResult
	func toggleDefaultSaveFolder(_ folder: Folder) -> DefaultFavoriteFolder? {
		guard isCurrent, !isCreating else { return defaultFolder }
		let next: DefaultFavoriteFolder? = defaultFolder?.id == folder.id
			? nil
			: DefaultFavoriteFolder(id: folder.id, title: folder.title)
		defaultFolder = next
		saveDefaultFolder(next)
		return next
	}

	func tearDown() {
		retired = true
		metadataTask?.cancel()
		metadataTask = nil
		reload = nil
	}

	func toggle(_ id: Int) {
		guard isCurrent, !isCreating else { return }
		if !selection.insert(id).inserted { selection.remove(id) }
	}

	func refreshMetadataIfNeeded(onChange: @escaping () -> Void) {
		guard isCurrent, metadataTask == nil, !isCreating,
			  refreshSeed || metadata.isEmpty || folders.contains(where: { metadata[$0.id] == nil }) else { return }
		refreshSeed = false
		metadataTask = Task { [weak self, fetchMetadata] in
			guard !Task.isCancelled, self?.isCurrent == true else { return }
			let result = await fetchMetadata()
			guard !Task.isCancelled, let self, isCurrent else { return }
			metadataTask = nil
			guard let result else { return }
			metadata = result
			cache(result)
			onChange()
		}
	}

	func createAndSelect(title: String, isPrivate: Bool) async throws {
		let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !name.isEmpty, !isCreating, isCurrent, !Task.isCancelled else { throw CancellationError() }
		isCreating = true
		defer { isCreating = false }
		let previousIDs = Set(folders.map(\.id))
		try await create(name, isPrivate)
		guard isCurrent, !Task.isCancelled else { throw CancellationError() }

		// An older metadata request must not overwrite the post-create privacy/default badges.
		metadataTask?.cancel()
		metadataTask = nil
		async let latest = fetchMetadata()
		let refreshed: [Folder]
		if let reload {
			refreshed = await reload()
		} else if let aid {
			refreshed = try await fetchFolders(aid)
		} else if let result = await latest {
			refreshed = result.values.sorted { $0.id < $1.id }.map {
				Folder(id: $0.id, title: $0.title, mediaCount: $0.mediaCount, favState: 0)
			}
		} else {
			refreshed = folders
		}
		let result = await latest
		guard isCurrent, !Task.isCancelled else { throw CancellationError() }
		if let result {
			metadata = result
			cache(result)
		}
		folders = refreshed
		let created = refreshed.first { !previousIDs.contains($0.id) && $0.title == name }
			?? refreshed.first { !previousIDs.contains($0.id) }
			?? refreshed.first { $0.title == name }
		if let created { selection.insert(created.id) }
	}
}
