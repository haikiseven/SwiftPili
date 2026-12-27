import Foundation

// MARK: - PGC Index Condition Models

public enum PGCIndexSortDirection: String, CaseIterable, Hashable, Sendable {
	case descending = "0"
	case ascending = "1"

	public static func normalize(_ raw: String?) -> String {
		guard let raw else { return descending.rawValue }
		switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
		case "1", "asc", "ascending":
			return ascending.rawValue
		default:
			return descending.rawValue
		}
	}

	public var toggled: Self {
		self == .descending ? .ascending : .descending
	}

	public var label: String {
		switch self {
		case .descending: String(localized: "Descending")
		case .ascending: String(localized: "Ascending")
		}
	}

	public var symbolName: String {
		switch self {
		case .descending: "arrow.down"
		case .ascending: "arrow.up"
		}
	}
}

public struct PGCIndexOrderOption: Decodable, Equatable, Hashable, Sendable, Identifiable {
	public let field: String
	public let name: String
	public let defaultSort: String?

	public var id: String { field }

	enum CodingKeys: String, CodingKey {
		case field
		case name
		case sort
	}

	public init(field: String, name: String, defaultSort: String? = nil) {
		self.field = field.trimmingCharacters(in: .whitespacesAndNewlines)
		self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
		if let defaultSort = defaultSort?.trimmingCharacters(in: .whitespacesAndNewlines),
		   !defaultSort.isEmpty {
			self.defaultSort = PGCIndexSortDirection.normalize(defaultSort)
		} else {
			self.defaultSort = nil
		}
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		let rawField = Self.decodeFlexibleString(in: container, forKey: .field) ?? ""
		let rawName = (try? container.decode(String.self, forKey: .name)) ?? ""
		let rawSort = Self.decodeFlexibleString(in: container, forKey: .sort)
		self.init(field: rawField, name: rawName, defaultSort: rawSort)
	}

	private static func decodeFlexibleString(
		in container: KeyedDecodingContainer<CodingKeys>,
		forKey key: CodingKeys
	) -> String? {
		if let stringValue = try? container.decodeIfPresent(String.self, forKey: key) {
			return stringValue
		}
		if let intValue = try? container.decodeIfPresent(Int.self, forKey: key) {
			return String(intValue)
		}
		return nil
	}
}

public struct PGCIndexFilterValue: Decodable, Equatable, Hashable, Sendable, Identifiable {
	public let keyword: String
	public let name: String

	public var id: String { keyword }
	public var isAllOption: Bool {
		keyword.isEmpty || keyword == PGCIndexFilterSelection.allKeyword
	}

	enum CodingKeys: String, CodingKey {
		case keyword
		case id
		case name
	}

	public init(keyword: String, name: String) {
		self.keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
		self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		let rawKeyword = Self.decodeFlexibleString(in: container, forKey: .keyword)
			?? Self.decodeFlexibleString(in: container, forKey: .id)
			?? ""
		let rawName = (try? container.decode(String.self, forKey: .name)) ?? ""
		self.init(keyword: rawKeyword, name: rawName)
	}

	private static func decodeFlexibleString(
		in container: KeyedDecodingContainer<CodingKeys>,
		forKey key: CodingKeys
	) -> String? {
		if let stringValue = try? container.decodeIfPresent(String.self, forKey: key) {
			return stringValue
		}
		if let intValue = try? container.decodeIfPresent(Int.self, forKey: key) {
			return String(intValue)
		}
		return nil
	}
}

public struct PGCIndexFilterGroup: Decodable, Equatable, Hashable, Sendable, Identifiable {
	public let field: String
	public let name: String
	public let values: [PGCIndexFilterValue]

	public var id: String { field }

	public var allOption: PGCIndexFilterValue? {
		values.first(where: \.isAllOption)
	}

	public func value(for keyword: String) -> PGCIndexFilterValue? {
		values.first(where: { $0.keyword == keyword })
	}

	enum CodingKeys: String, CodingKey {
		case field
		case name
		case values
	}

	public init(field: String, name: String, values: [PGCIndexFilterValue]) {
		self.field = field.trimmingCharacters(in: .whitespacesAndNewlines)
		self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
		var seenKeywords: Set<String> = []
		self.values = values.filter { option in
			!option.keyword.isEmpty
				&& !option.name.isEmpty
				&& seenKeywords.insert(option.keyword).inserted
		}
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		let rawField = (try? container.decode(String.self, forKey: .field)) ?? ""
		let rawName = (try? container.decode(String.self, forKey: .name)) ?? ""
		let rawValues = (try? container.decodeIfPresent([PGCIndexFilterValue].self, forKey: .values)) ?? []
		self.init(field: rawField, name: rawName, values: rawValues)
	}
}

public struct PGCIndexConditionResult: Decodable, Equatable, Hashable, Sendable {
	public let order: [PGCIndexOrderOption]
	public let filter: [PGCIndexFilterGroup]

	public var defaultOrderOption: PGCIndexOrderOption? { order.first }
	public var defaultOrderField: String? { order.first?.field }

	public var usableFilterGroups: [PGCIndexFilterGroup] {
		filter.filter { !$0.field.isEmpty && !$0.name.isEmpty && !$0.values.isEmpty }
	}

	public var hasOptions: Bool {
		!order.isEmpty || !usableFilterGroups.isEmpty
	}

	public func orderOption(for field: String?) -> PGCIndexOrderOption? {
		if let trimmed = field?.trimmingCharacters(in: .whitespacesAndNewlines),
		   !trimmed.isEmpty,
		   let matched = order.first(where: { $0.field == trimmed }) {
			return matched
		}
		return order.first
	}

	public func filterGroup(for field: String) -> PGCIndexFilterGroup? {
		usableFilterGroups.first(where: { $0.field == field })
	}

	enum CodingKeys: String, CodingKey {
		case order
		case filter
	}

	public init(
		order: [PGCIndexOrderOption] = [],
		filter: [PGCIndexFilterGroup] = []
	) {
		var seenOrders: Set<String> = []
		self.order = order.filter { option in
			!option.field.isEmpty
				&& !option.name.isEmpty
				&& seenOrders.insert(option.field).inserted
		}
		var seenFields: Set<String> = []
		self.filter = filter.filter { group in
			!group.field.isEmpty
				&& !group.name.isEmpty
				&& !group.values.isEmpty
				&& seenFields.insert(group.field).inserted
		}
	}

	public init(from decoder: any Decoder) throws {
		let container = try decoder.container(keyedBy: CodingKeys.self)
		let rawOrders = (try? container.decodeIfPresent([PGCIndexOrderOption].self, forKey: .order)) ?? []
		let rawFilters = (try? container.decodeIfPresent([PGCIndexFilterGroup].self, forKey: .filter)) ?? []
		self.init(order: rawOrders, filter: rawFilters)
	}
}

// MARK: - Filter Selection State

public struct PGCIndexFilterSelection: Equatable, Hashable, Sendable {
	public static let defaultSort = PGCIndexSortDirection.descending.rawValue
	public static let ascendingSort = PGCIndexSortDirection.ascending.rawValue
	public static let allKeyword = "-1"

	public var order: String? {
		didSet {
			let trimmed = order?.trimmingCharacters(in: .whitespacesAndNewlines)
			let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
			if order != normalized {
				order = normalized
			}
		}
	}

	public var sort: String {
		didSet {
			let normalized = PGCIndexSortDirection.normalize(sort)
			if sort != normalized {
				sort = normalized
			}
		}
	}

	public var selectedValues: [String: String] {
		didSet {
			let sanitized = Self.sanitizeValues(selectedValues)
			if selectedValues != sanitized {
				selectedValues = sanitized
			}
		}
	}

	public init(
		order: String? = nil,
		sort: String = PGCIndexFilterSelection.defaultSort,
		selectedValues: [String: String] = [:]
	) {
		let trimmedOrder = order?.trimmingCharacters(in: .whitespacesAndNewlines)
		self.order = (trimmedOrder?.isEmpty == false) ? trimmedOrder : nil
		self.sort = PGCIndexSortDirection.normalize(sort)
		self.selectedValues = Self.sanitizeValues(selectedValues)
	}

	public var sortDirection: PGCIndexSortDirection {
		PGCIndexSortDirection(rawValue: PGCIndexSortDirection.normalize(sort)) ?? .descending
	}

	public var activeFilters: [String: String] {
		Self.sanitizeValues(selectedValues)
	}

	public var activeFilterCount: Int {
		activeFilters.count
	}

	public var isDefault: Bool {
		order == nil && sortDirection == .descending && activeFilterCount == 0
	}

	public var isOrderCustomized: Bool {
		order != nil || sortDirection != .descending
	}

	public var effectiveSortForQuery: String? {
		guard order != nil || sortDirection != .descending else { return nil }
		return sortDirection.rawValue
	}

	public var queryParameters: [String: String] {
		var params = activeFilters
		if let order, !order.isEmpty {
			params["order"] = order
		}
		if let effectiveSort = effectiveSortForQuery {
			params["sort"] = effectiveSort
		}
		return params
	}

	public var cacheKey: String {
		let filterPart = activeFilters
			.sorted(by: { $0.key < $1.key })
			.map { "\($0.key)=\($0.value)" }
			.joined(separator: "&")
		return "order=\(order ?? "")&sort=\(sortDirection.rawValue)&filters=\(filterPart)"
	}

	public func resolvedOrderForQuery(with condition: PGCIndexConditionResult?) -> String? {
		if let order, !order.isEmpty {
			return order
		}
		if sortDirection != .descending {
			return condition?.defaultOrderField
		}
		return nil
	}

	public func selectedValue(for field: String) -> String? {
		let key = field.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !key.isEmpty else { return nil }
		return activeFilters[key]
	}

	public mutating func setValue(_ keyword: String?, for field: String) {
		let key = field.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !key.isEmpty else { return }
		guard let trimmed = keyword?.trimmingCharacters(in: .whitespacesAndNewlines),
			  !trimmed.isEmpty,
			  trimmed != Self.allKeyword else {
			selectedValues.removeValue(forKey: key)
			return
		}
		selectedValues[key] = trimmed
	}

	public mutating func setOrder(_ field: String?, defaultOrder: String? = nil) {
		let trimmed = field?.trimmingCharacters(in: .whitespacesAndNewlines)
		guard let trimmed, !trimmed.isEmpty else {
			order = nil
			return
		}
		if let defaultOrder = defaultOrder?.trimmingCharacters(in: .whitespacesAndNewlines),
		   trimmed == defaultOrder {
			order = nil
		} else {
			order = trimmed
		}
	}

	public mutating func setSortDirection(_ direction: PGCIndexSortDirection) {
		sort = direction.rawValue
	}

	public mutating func toggleSortDirection() {
		sort = sortDirection.toggled.rawValue
	}

	public mutating func reset() {
		order = nil
		sort = Self.defaultSort
		selectedValues = [:]
	}

	public func reconciled(with condition: PGCIndexConditionResult) -> PGCIndexFilterSelection {
		var next = self
		if !condition.order.isEmpty, let currentOrder = next.order {
			let validOrderFields = Set(condition.order.map(\.field))
			if !validOrderFields.contains(currentOrder) || currentOrder == condition.defaultOrderField {
				next.order = nil
			}
		}
		let groupsByField = Dictionary(
			uniqueKeysWithValues: condition.usableFilterGroups.map { ($0.field, $0) }
		)
		if !groupsByField.isEmpty {
			var retained: [String: String] = [:]
			for (field, keyword) in next.activeFilters {
				if let group = groupsByField[field],
				   group.values.contains(where: { $0.keyword == keyword && !$0.isAllOption }) {
					retained[field] = keyword
				}
			}
			next.selectedValues = retained
		}
		return next
	}

	private static func sanitizeValues(_ raw: [String: String]) -> [String: String] {
		var cleaned: [String: String] = [:]
		cleaned.reserveCapacity(raw.count)
		for (rawKey, rawValue) in raw {
			let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
			let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !key.isEmpty, !value.isEmpty, value != allKeyword else { continue }
			cleaned[key] = value
		}
		return cleaned
	}
}

// MARK: - Quick Filter Prioritization

public enum PGCIndexFilterBarLayout {
	public static let quickFieldPriority: [String] = [
		"is_finish",
		"year",
		"release_date",
		"style_id",
		"area",
		"season_status",
		"season_version",
		"season_month",
		"spoken_language_type",
		"copyright",
	]

	public static func quickFilterGroups(
		from condition: PGCIndexConditionResult,
		selection: PGCIndexFilterSelection,
		maxCount: Int = 5
	) -> [PGCIndexFilterGroup] {
		let groups = condition.usableFilterGroups
		guard maxCount > 0 else { return [] }
		guard groups.count > maxCount else { return groups }

		let priorityIndex: [String: Int] = Dictionary(
			uniqueKeysWithValues: quickFieldPriority.enumerated().map { ($1, $0) }
		)
		let sorted = groups.enumerated().sorted { lhs, rhs in
			let lhsActive = selection.selectedValue(for: lhs.element.field) != nil
			let rhsActive = selection.selectedValue(for: rhs.element.field) != nil
			if lhsActive != rhsActive { return lhsActive }

			let lhsRank = priorityIndex[lhs.element.field] ?? Int.max
			let rhsRank = priorityIndex[rhs.element.field] ?? Int.max
			if lhsRank != rhsRank { return lhsRank < rhsRank }

			return lhs.offset < rhs.offset
		}
		return Array(sorted.prefix(maxCount).map(\.element))
	}
}
