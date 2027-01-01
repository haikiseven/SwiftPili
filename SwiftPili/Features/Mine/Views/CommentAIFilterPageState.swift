import Foundation

@MainActor
protocol CommentAIFilterPageStore: AnyObject {
	var storageError: String? { get }
	var commentAIFilter: CommentAIFilterConfiguration { get }
	func isAllowed(_ feature: ExperimentalFeature) -> Bool
	func captureAccess(_ feature: ExperimentalFeature) -> ExperimentalAccessReceipt?
	func isCurrentAccess(_ receipt: ExperimentalAccessReceipt) -> Bool
	func setGranted(_ granted: Bool, for feature: ExperimentalFeature) -> Bool
	func updateCommentAIFilter(_ mutate: (inout CommentAIFilterConfiguration) -> Void) -> Bool
	func removeCommentAIFilterAllowedAuthor(mid: Int) -> Bool
	func clearCommentAIFilterAllowlist() -> Bool
}

extension ExperimentalSettingsStore: CommentAIFilterPageStore {}

enum CommentAIFilterScreen: Hashable {
	case settings, rules, allowlist

	var title: String {
		switch self {
		case .settings: String(localized: "AI Comment Filter")
		case .rules: String(localized: "Detection Rules")
		case .allowlist: String(localized: "Author Whitelist")
		}
	}
}

enum CommentAIFilterKeyword: CaseIterable {
	case account, content

	var path: WritableKeyPath<CommentAIFilterRuleSet, [String]> {
		switch self {
		case .account: \.customAccountKeywords
		case .content: \.customContentKeywords
		}
	}

	var title: String {
		switch self {
		case .account: String(localized: "Account Keywords")
		case .content: String(localized: "Comment Keywords")
		}
	}

	var placeholder: String {
		switch self {
		case .account: String(localized: "Add username or bio keyword")
		case .content: String(localized: "Add comment text keyword")
		}
	}
}

@MainActor
final class CommentAIFilterPageState {
	enum Row: Equatable {
		case master(Bool), mode(CommentAIFilterMode), sensitivity(CommentAIFilterSensitivityOption), threshold
		case refiner(Bool, available: Bool), link(CommentAIFilterScreen, String)
		case dimension(String, String, WritableKeyPath<CommentAIFilterRuleSet, Bool>, Bool)
		case editor(CommentAIFilterKeyword), keyword(CommentAIFilterKeyword, String), reset
		case author(Int, String?), empty, clear, error(String), disabled
	}

	struct Section: Equatable {
		var title: String?
		var footer: String?
		let rows: [Row]
	}

	let screen: CommentAIFilterScreen
	let store: any CommentAIFilterPageStore
	private let access: ExperimentalAccessReceipt?
	private let availability: () -> CommentAIFilterAvailability
	private(set) var retired = false

	init(screen: CommentAIFilterScreen, access: ExperimentalAccessReceipt?,
		 store: any CommentAIFilterPageStore = ExperimentalSettingsStore.shared,
		 availability: @escaping () -> CommentAIFilterAvailability = { .current }) {
		self.screen = screen
		self.access = access
		self.store = store
		self.availability = availability
	}

	func retire() { retired = true }

	private func current(_ receipt: ExperimentalAccessReceipt) -> Bool {
		receipt.feature == .aiCommentFilter && store.isCurrentAccess(receipt)
	}

	// Only the root can acquire a new grant. Pushed pages keep their original receipt.
	var liveAccess: ExperimentalAccessReceipt? {
		guard !retired, screen == .settings, store.isAllowed(.aiCommentFilter) else { return nil }
		if let access, current(access) { return access }
		return store.captureAccess(.aiCommentFilter)
	}

	var canEdit: Bool {
		guard !retired, store.storageError == nil else { return false }
		switch screen {
		case .settings: return liveAccess != nil
		case .rules: return access.map(current) ?? false
		case .allowlist: return access.map(current) ?? store.isAllowed(.aiCommentFilter)
		}
	}

	var canReset: Bool {
		let rules = store.commentAIFilter.rules
		return canEdit && (rules.activeDimensionCount != CommentAIFilterRuleSet.totalDimensionCount || rules.customKeywordCount > 0)
	}

	var sections: [Section] {
		let config = store.commentAIFilter
		let rules = config.rules
		var groups: [Section] = []
		switch screen {
		case .settings:
			let enabled = store.isAllowed(.aiCommentFilter)
			groups.append(Section(rows: [.master(enabled)]))
			guard enabled else { break }
			var options: [Row] = [.mode(config.mode), .sensitivity(config.sensitivitySelection)]
			if config.sensitivitySelection == .custom { options.append(.threshold) }
			groups.append(Section(rows: options))
			let model = availability()
			groups.append(Section(footer: model.isAvailable ? nil : model.localizedStatusText,
								  rows: [.refiner(model.isAvailable && config.foundationModelsRefinerEnabled,
												  available: model.isAvailable)]))
			if liveAccess != nil {
				var summary = "\(rules.activeDimensionCount)/\(CommentAIFilterRuleSet.totalDimensionCount)"
				if rules.customKeywordCount > 0 { summary += " (+\(rules.customKeywordCount))" }
				groups.append(Section(rows: [.link(.rules, summary), .link(.allowlist, "\(config.allowedAuthorMIDs.count)")]))
			}
		case .rules:
			func dimension(_ title: String, _ symbol: String, _ path: WritableKeyPath<CommentAIFilterRuleSet, Bool>) -> Row {
				.dimension(title, symbol, path, rules[keyPath: path])
			}
			groups.append(Section(title: String(localized: "Built-in Rules"), rows: [
				dimension(String(localized: "Account & Bio"), "person.text.rectangle", \.accountIdentityEnabled),
				dimension(String(localized: "Whale-Blue Avatar"), "photo.circle", \.avatarBlueEnabled),
				dimension(String(localized: "AI Persona & Prompt Leaks"), "text.bubble", \.textPersonaEnabled),
				dimension(String(localized: "Structured Essays & Clichés"), "doc.text.magnifyingglass", \.essayStructureEnabled),
				dimension(String(localized: "Low-Level Boost"), "arrow.up.right.circle", \.lowLevelBoostEnabled)
			]))
			for kind in CommentAIFilterKeyword.allCases {
				let keywords = rules[keyPath: kind.path].map { Row.keyword(kind, $0) }
				groups.append(Section(title: kind.title, rows: [.editor(kind)] + keywords))
			}
			groups.append(Section(rows: [.reset]))
		case .allowlist:
			let authors = config.sortedAllowedAuthors
			if authors.isEmpty {
				groups.append(Section(rows: [.empty]))
			} else {
				groups.append(Section(title: String(localized: "\(authors.count) Whitelisted Authors"),
									  rows: authors.map { .author($0.mid, $0.name) }))
				groups.append(Section(rows: [.clear]))
			}
		}
		if let error = store.storageError {
			groups.append(Section(rows: [.error(error)]))
		} else if screen != .settings, !canEdit {
			groups.append(Section(rows: [.disabled]))
		}
		return groups
	}

	func grant(_ enabled: Bool) -> Bool {
		guard !retired, screen == .settings, store.storageError == nil else { return false }
		return store.setGranted(enabled, for: .aiCommentFilter)
	}

	@discardableResult
	func edit(_ change: (inout CommentAIFilterConfiguration) -> Void) -> Bool {
		guard canEdit else { return false }
		return store.updateCommentAIFilter(change)
	}

	func setRefiner(_ enabled: Bool) -> Bool {
		guard availability().isAvailable else { return false }
		return edit { $0.foundationModelsRefinerEnabled = enabled }
	}

	func setThreshold(_ value: Int) -> Bool {
		guard store.commentAIFilter.sensitivitySelection == .custom else { return false }
		return edit { $0.rules.customThresholdOverride = CommentAIFilterConfiguration.normalizedCustomThreshold(value) }
	}

	func add(_ text: String, to kind: CommentAIFilterKeyword) -> Bool {
		let word = text.trimmingCharacters(in: .whitespacesAndNewlines)
		guard screen == .rules, !word.isEmpty else { return false }
		return edit { config in
			guard !config.rules[keyPath: kind.path].contains(where: { $0.caseInsensitiveCompare(word) == .orderedSame }) else { return }
			config.rules[keyPath: kind.path].append(word)
		}
	}

	func remove(_ row: Row) -> Bool {
		guard canEdit else { return false }
		switch row {
		case .keyword(let kind, let value) where screen == .rules:
			guard store.commentAIFilter.rules[keyPath: kind.path].contains(value) else { return false }
			return edit { $0.rules[keyPath: kind.path].removeAll { $0 == value } }
		case .author(let mid, _) where screen == .allowlist:
			guard store.commentAIFilter.allowedAuthorMIDs.contains(mid) else { return false }
			return store.removeCommentAIFilterAllowedAuthor(mid: mid)
		default: return false
		}
	}

	func confirm(_ row: Row) -> Bool {
		guard canEdit else { return false }
		switch row {
		case .reset where screen == .rules && canReset:
			return edit {
				let threshold = $0.rules.customThresholdOverride
				$0.rules = .default
				$0.rules.customThresholdOverride = threshold
			}
		case .clear where screen == .allowlist && !store.commentAIFilter.allowedAuthorMIDs.isEmpty:
			return store.clearCommentAIFilterAllowlist()
		default: return false
		}
	}
}
