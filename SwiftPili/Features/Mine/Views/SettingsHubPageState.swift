import Foundation

enum SettingsHubDestination: Hashable {
	case category(SettingsCategory)
	case detail(SettingsDetail)
}

struct SettingsHubExperimentState {
	let snapshot: ExperimentalSettingsSnapshot
	let storageError: String?

	var canEdit: Bool { storageError == nil }
	var canEditProbe: Bool { canEdit && snapshot.masterEnabled }
	var probeGranted: Bool { snapshot.grants[.http2Probe] == true }

	#if DEBUG
	var canEditEngine: Bool { canEdit && snapshot.isAllowed(.diagnostics) }
	#endif
}

struct SettingsHubPageState {
	enum Row: Hashable {
		case category(SettingsCategory)
		case overlay(SettingsOverlayShortcut)
		case result(SettingsSearchEntry)

		var destination: SettingsHubDestination {
			switch self {
			case .category(let category): .category(category)
			case .overlay(let shortcut): .detail(shortcut.detail)
			case .result(let entry): entry.destination
			}
		}
	}

	struct Section {
		let title: String
		let rows: [Row]
	}

	static let mainSections = [
		Section(title: String(localized: "Interface & Interaction"), rows: [
			.category(.appearanceLayout),
		]),
		Section(title: String(localized: "Viewing Experience"), rows: [
			.category(.playbackBehavior),
			.category(.mediaAudio),
			.overlay(.danmaku),
			.overlay(.subtitles),
			.overlay(.sponsorBlock),
		]),
		Section(title: String(localized: "Content & System"), rows: [
			.category(.communityPrivacy),
			.category(.networkStorage),
			.category(.diagnosticsAbout),
		]),
	]

	private(set) var query = ""
	private(set) var sections = mainSections

	mutating func search(_ text: String) {
		let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
		guard query != trimmed else { return }
		query = trimmed
		guard !query.isEmpty else {
			sections = Self.mainSections
			return
		}
		let rows = SettingsSearchCatalog.search(query).map(Row.result)
		sections = rows.isEmpty ? [] : [Section(title: String(localized: "Matching Settings"), rows: rows)]
	}
}
