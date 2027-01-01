import Foundation
import Observation

enum DynamicsFollowGroupFilterPolicy {
	static let specialFollowTagID = -10

	static func sortedTags(_ tags: [RelationTag]) -> [RelationTag] {
		tags.sorted { lhs, rhs in
			let leftIsSpecial = lhs.tagid == specialFollowTagID
			let rightIsSpecial = rhs.tagid == specialFollowTagID
			if leftIsSpecial != rightIsSpecial {
				return leftIsSpecial
			}
			return (lhs.count ?? 0) > (rhs.count ?? 0)
		}
	}

	static func filter(
		items: [DynamicFeedResult.DynamicItem],
		allowedMIDs: Set<Int>?
	) -> [DynamicFeedResult.DynamicItem] {
		guard let allowedMIDs else { return items }
		return items.filter { item in
			guard let mid = item.modules?.moduleAuthor?.mid else { return false }
			return allowedMIDs.contains(mid)
		}
	}
}

@MainActor
@Observable
final class DynamicsFollowGroupStore {
	private(set) var tags: [RelationTag] = []
	private(set) var selectedTag: RelationTag?
	private(set) var isLoadingTags = false
	private(set) var isLoadingMembers = false

	@ObservationIgnored private var memberCache: [Int: Set<Int>] = [:]
	@ObservationIgnored private var loadedAccountIdentity: UInt64?
	@ObservationIgnored private var selectionRevision: UInt64 = 0
	@ObservationIgnored private var appliedTag: RelationTag?
	var appliedGroupID: Int? { appliedTag?.tagid }

	var activeMemberMIDs: Set<Int>? {
		guard let selectedTag else { return nil }
		return memberCache[selectedTag.tagid]
	}

	var activeGroupTitle: String? {
		guard let selectedTag else { return nil }
		if selectedTag.tagid == DynamicsFollowGroupFilterPolicy.specialFollowTagID {
			return String(localized: "Special Follow")
		}
		return selectedTag.name?.isEmpty == false ? selectedTag.name : String(localized: "Follow Group")
	}

	func reset() {
		selectionRevision &+= 1
		appliedTag = nil
		tags = []
		selectedTag = nil
		memberCache = [:]
		loadedAccountIdentity = nil
		isLoadingTags = false
		isLoadingMembers = false
	}

	func loadTagsIfNeeded(force: Bool = false) async {
		guard AuthManager.shared.isLoggedIn else {
			reset()
			return
		}
		let identity = AccountManager.shared.identityRevision
		if loadedAccountIdentity != identity {
			reset()
		}
		guard force || tags.isEmpty, !isLoadingTags else { return }
		isLoadingTags = true
		defer { isLoadingTags = false }

		do {
			let fetched = try await UserAPI.getRelationTags()
			guard AccountManager.shared.identityRevision == identity else { return }
			tags = DynamicsFollowGroupFilterPolicy.sortedTags(fetched.filter { ($0.count ?? 0) > 0 || $0.tagid == DynamicsFollowGroupFilterPolicy.specialFollowTagID })
			loadedAccountIdentity = identity
		} catch {
			PlayerLog.log("[DynamicsFollowGroup] load tags failed: \(error)")
		}
	}

	func selectTag(
		_ tag: RelationTag?,
		fetch: @MainActor (Int, Int) async throws -> [Int] = { id, page in
			try await UserAPI.getRelationTagMembers(tagid: id, pn: page, ps: 50).map(\.mid)
		},
		apply: (Set<Int>?) -> Void
	) async {
		selectionRevision &+= 1
		let revision = selectionRevision
		let identity = AccountManager.shared.identityRevision
		selectedTag = tag
		isLoadingMembers = false
		guard let tag else {
			appliedTag = nil
			apply(nil)
			return
		}
		if let cached = memberCache[tag.tagid] {
			appliedTag = tag
			apply(cached)
			return
		}
		isLoadingMembers = true
		defer {
			if selectionRevision == revision {
				isLoadingMembers = false
				selectedTag = appliedTag
			}
		}

		var collected: Set<Int> = []
		let maxPages = 5
		for page in 1 ... maxPages {
			do {
				let members = try await fetch(tag.tagid, page)
				guard selectionRevision == revision, AccountManager.shared.identityRevision == identity,
					  !Task.isCancelled else { return }
				collected.formUnion(members)
				if members.count < 50 { break }
			} catch {
				PlayerLog.log("[DynamicsFollowGroup] load members for tag \(tag.tagid) page \(page) failed: \(error)")
				return
			}
		}
		memberCache[tag.tagid] = collected
		appliedTag = tag
		apply(collected)
	}
}
