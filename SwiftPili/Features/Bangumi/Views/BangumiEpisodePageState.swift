import UIKit

@MainActor
struct BangumiEpisodePageState {
	typealias Episode = PGCSeasonInfo.Episode
	typealias Section = BangumiViewModel.ExtraSection

	struct Row {
		let item: UIKitVideoEpisodeItem
		let episode: Episode
	}

	struct Snapshot {
		let rows: [Row]
		let columns: Int
		let activeID: String?
		let contextKey: String
	}

	let sections: [Section]
	let selectedEpisodeId: Int?
	let selector: UIKitVideoDockedEpisodeBar.Model
	private(set) var section: Section
	private(set) var query = ""
	var canSearch: Bool { section.episodes.count >= 8 }

	init?(mainEpisodes: [Episode], extraSections: [Section], selectedEpisodeId: Int?) {
		var groups: [Section] = []
		if !mainEpisodes.isEmpty {
			groups.append(Section(id: "main", title: String(localized: "Episodes"), episodes: mainEpisodes))
		}
		for extra in extraSections where !extra.episodes.isEmpty {
			groups.append(Section(id: "extra-\(extra.id)", title: extra.title, episodes: extra.episodes))
		}
		guard let first = groups.first else { return nil }
		sections = groups
		self.selectedEpisodeId = selectedEpisodeId
		// A missing selection previews the first episode without marking it as playing.
		let current = groups.first { group in group.episodes.contains { $0.id == selectedEpisodeId } } ?? first
		section = current
		let index = current.episodes.firstIndex { $0.id == selectedEpisodeId } ?? 0
		let episode = current.episodes[index]
		selector = .init(actionTitle: String(localized: "Episodes"), sectionTitle: current.title,
						 progressBadge: "\(index + 1)/\(current.episodes.count)",
						 durationText: Self.trimmed(episode.badge), currentItemTitle: episode.displayTitle,
						 horizontalInset: 0)
	}

	mutating func selectSection(_ id: String) {
		guard let next = sections.first(where: { $0.id == id }) else { return }
		section = next
		if !canSearch { query = "" }
	}

	mutating func search(_ text: String) {
		query = canSearch ? text : ""
	}

	func snapshot(mode: VideoEpisodeDrawerDisplayMode, regular: Bool) -> Snapshot {
		let episodes = section.episodes
		// Layout and scroll target belong to the whole section, not just its search results.
		let covers = episodes.contains { Self.trimmed($0.cover) != nil }
		let subtitles = episodes.contains { Self.trimmed($0.longTitle) != nil }
		let columns = covers || subtitles ? (regular ? 3 : 2) : (regular ? 5 : 4)
		let activeID = episodes.first { $0.id == selectedEpisodeId }.map { String($0.id) }
		let term = Self.trimmed(query)
		let rows = episodes.compactMap { episode -> Row? in
			let label = episode.indexLabel
			if let term, !episode.displayTitle.localizedCaseInsensitiveContains(term),
			   !label.localizedCaseInsensitiveContains(term),
			   episode.title?.localizedCaseInsensitiveContains(term) != true,
			   episode.longTitle?.localizedCaseInsensitiveContains(term) != true { return nil }

			let badge = Self.trimmed(episode.badge)
			let subtitle = Self.trimmed(episode.longTitle)
			let kind: UIKitVideoEpisodeItem.Kind
			if covers {
				kind = .seasonEpisode(badge: label, title: subtitle ?? label, metaText: badge ?? label,
									  coverURL: Self.trimmed(episode.cover)?.httpsURL, durationText: nil)
			} else {
				kind = .part(badge: label, title: episode.displayTitle, subtitle: subtitle ?? "",
							 showsGridSubtitle: subtitles, durationText: badge)
			}
			let item = UIKitVideoEpisodeItem(id: String(episode.id), isCurrent: episode.id == selectedEpisodeId,
											 kind: kind)
			return Row(item: item, episode: episode)
		}
		return Snapshot(rows: rows, columns: columns, activeID: activeID,
						contextKey: "\(mode.rawValue)-\(section.id)-\(term == nil)")
	}

	private static func trimmed(_ value: String?) -> String? {
		guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
		return text
	}
}
