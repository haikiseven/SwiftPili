import Foundation
import SwiftUI

// MARK: - PGC Index Condition Models

enum PGCIndexSortDirection: String, CaseIterable, Hashable, Sendable {
    case descending = "0"
    case ascending = "1"

    static func normalize(_ raw: String?) -> String {
        guard let raw else { return descending.rawValue }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "asc", "ascending":
            return ascending.rawValue
        default:
            return descending.rawValue
        }
    }

    var toggled: Self {
        self == .descending ? .ascending : .descending
    }

    var label: String {
        switch self {
        case .descending: String(localized: "Descending")
        case .ascending: String(localized: "Ascending")
        }
    }

    var symbolName: String {
        switch self {
        case .descending: "arrow.down"
        case .ascending: "arrow.up"
        }
    }
}

struct PGCIndexOrderOption: Decodable, Equatable, Hashable, Sendable, Identifiable {
    let field: String
    let name: String
    let defaultSort: String?

    var id: String { field }

    enum CodingKeys: String, CodingKey {
        case field
        case name
        case sort
    }

    init(field: String, name: String, defaultSort: String? = nil) {
        self.field = field.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let defaultSort = defaultSort?.trimmingCharacters(in: .whitespacesAndNewlines),
           !defaultSort.isEmpty {
            self.defaultSort = PGCIndexSortDirection.normalize(defaultSort)
        } else {
            self.defaultSort = nil
        }
    }

    init(from decoder: any Decoder) throws {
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

struct PGCIndexFilterValue: Decodable, Equatable, Hashable, Sendable, Identifiable {
    let keyword: String
    let name: String

    var id: String { keyword }
    var isAllOption: Bool {
        keyword.isEmpty || keyword == PGCIndexFilterSelection.allKeyword
    }

    enum CodingKeys: String, CodingKey {
        case keyword
        case id
        case name
    }

    init(keyword: String, name: String) {
        self.keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    init(from decoder: any Decoder) throws {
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

struct PGCIndexFilterGroup: Decodable, Equatable, Hashable, Sendable, Identifiable {
    let field: String
    let name: String
    let values: [PGCIndexFilterValue]

    var id: String { field }

    var allOption: PGCIndexFilterValue? {
        values.first(where: \.isAllOption)
    }

    func value(for keyword: String) -> PGCIndexFilterValue? {
        values.first(where: { $0.keyword == keyword })
    }

    enum CodingKeys: String, CodingKey {
        case field
        case name
        case values
    }

    init(field: String, name: String, values: [PGCIndexFilterValue]) {
        self.field = field.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var seenKeywords: Set<String> = []
        self.values = values.filter { option in
            !option.keyword.isEmpty
                && !option.name.isEmpty
                && seenKeywords.insert(option.keyword).inserted
        }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawField = (try? container.decode(String.self, forKey: .field)) ?? ""
        let rawName = (try? container.decode(String.self, forKey: .name)) ?? ""
        let rawValues = (try? container.decodeIfPresent([PGCIndexFilterValue].self, forKey: .values)) ?? []
        self.init(field: rawField, name: rawName, values: rawValues)
    }
}

struct PGCIndexConditionResult: Decodable, Equatable, Hashable, Sendable {
    let order: [PGCIndexOrderOption]
    let filter: [PGCIndexFilterGroup]

    var defaultOrderOption: PGCIndexOrderOption? { order.first }
    var defaultOrderField: String? { order.first?.field }

    var usableFilterGroups: [PGCIndexFilterGroup] {
        filter.filter { !$0.field.isEmpty && !$0.name.isEmpty && !$0.values.isEmpty }
    }

    var hasOptions: Bool {
        !order.isEmpty || !usableFilterGroups.isEmpty
    }

    func orderOption(for field: String?) -> PGCIndexOrderOption? {
        if let trimmed = field?.trimmingCharacters(in: .whitespacesAndNewlines),
           !trimmed.isEmpty,
           let matched = order.first(where: { $0.field == trimmed }) {
            return matched
        }
        return order.first
    }

    func filterGroup(for field: String) -> PGCIndexFilterGroup? {
        usableFilterGroups.first(where: { $0.field == field })
    }

    enum CodingKeys: String, CodingKey {
        case order
        case filter
    }

    init(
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

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawOrders = (try? container.decodeIfPresent([PGCIndexOrderOption].self, forKey: .order)) ?? []
        let rawFilters = (try? container.decodeIfPresent([PGCIndexFilterGroup].self, forKey: .filter)) ?? []
        self.init(order: rawOrders, filter: rawFilters)
    }
}

// MARK: - Filter Selection State

struct PGCIndexFilterSelection: Equatable, Hashable, Sendable {
    static let defaultSort = PGCIndexSortDirection.descending.rawValue
    static let ascendingSort = PGCIndexSortDirection.ascending.rawValue
    static let allKeyword = "-1"

    var order: String? {
        didSet {
            let trimmed = order?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
            if order != normalized {
                order = normalized
            }
        }
    }

    var sort: String {
        didSet {
            let normalized = PGCIndexSortDirection.normalize(sort)
            if sort != normalized {
                sort = normalized
            }
        }
    }

    var selectedValues: [String: String] {
        didSet {
            let sanitized = Self.sanitizeValues(selectedValues)
            if selectedValues != sanitized {
                selectedValues = sanitized
            }
        }
    }

    init(
        order: String? = nil,
        sort: String = PGCIndexFilterSelection.defaultSort,
        selectedValues: [String: String] = [:]
    ) {
        let trimmedOrder = order?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.order = (trimmedOrder?.isEmpty == false) ? trimmedOrder : nil
        self.sort = PGCIndexSortDirection.normalize(sort)
        self.selectedValues = Self.sanitizeValues(selectedValues)
    }

    var sortDirection: PGCIndexSortDirection {
        PGCIndexSortDirection(rawValue: PGCIndexSortDirection.normalize(sort)) ?? .descending
    }

    var activeFilters: [String: String] {
        Self.sanitizeValues(selectedValues)
    }

    var activeFilterCount: Int {
        activeFilters.count
    }

    var isDefault: Bool {
        order == nil && sortDirection == .descending && activeFilterCount == 0
    }

    var isOrderCustomized: Bool {
        order != nil || sortDirection != .descending
    }

    var effectiveSortForQuery: String? {
        guard order != nil || sortDirection != .descending else { return nil }
        return sortDirection.rawValue
    }

    var queryParameters: [String: String] {
        var params = activeFilters
        if let order, !order.isEmpty {
            params["order"] = order
        }
        if let effectiveSort = effectiveSortForQuery {
            params["sort"] = effectiveSort
        }
        return params
    }

    var cacheKey: String {
        let filterPart = activeFilters
            .sorted(by: { $0.key < $1.key })
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "&")
        return "order=\(order ?? "")&sort=\(sortDirection.rawValue)&filters=\(filterPart)"
    }

    func resolvedOrderForQuery(with condition: PGCIndexConditionResult?) -> String? {
        if let order, !order.isEmpty {
            return order
        }
        if sortDirection != .descending {
            return condition?.defaultOrderField
        }
        return nil
    }

    func selectedValue(for field: String) -> String? {
        let key = field.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        return activeFilters[key]
    }

    mutating func setValue(_ keyword: String?, for field: String) {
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

    mutating func setOrder(_ field: String?, defaultOrder: String? = nil) {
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

    mutating func setSortDirection(_ direction: PGCIndexSortDirection) {
        sort = direction.rawValue
    }

    mutating func toggleSortDirection() {
        sort = sortDirection.toggled.rawValue
    }

    mutating func reset() {
        order = nil
        sort = Self.defaultSort
        selectedValues = [:]
    }

    func reconciled(with condition: PGCIndexConditionResult) -> PGCIndexFilterSelection {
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

enum PGCIndexFilterBarLayout {
    static let quickFieldPriority: [String] = [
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

    static func quickFilterGroups(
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

// MARK: - Compact Horizontal Filter Bar

struct PGCIndexFilterBar: View {
    let condition: PGCIndexConditionResult
    let selection: PGCIndexFilterSelection
    let onSelectionChange: (PGCIndexFilterSelection) -> Void

    @State private var showAllFiltersSheet = false
    @Environment(\.colorScheme) private var colorScheme

    private var quickGroups: [PGCIndexFilterGroup] {
        PGCIndexFilterBarLayout.quickFilterGroups(from: condition, selection: selection)
    }

    var body: some View {
        UnifiedSingleRowFilterBar {
            if !condition.order.isEmpty {
                orderMenu
            }
            ForEach(quickGroups) { group in
                filterGroupMenu(group)
            }
            if !condition.usableFilterGroups.isEmpty {
                allFiltersButton
            }
            if !selection.isDefault {
                resetButton
            }
        }
        .sheet(isPresented: $showAllFiltersSheet) {
            PGCIndexFilterSheet(
                condition: condition,
                selection: selection,
                onApply: onSelectionChange
            )
            .appStandardSheetSurface()
        }
    }

    private var orderMenu: some View {
        let activeOrder = condition.orderOption(for: selection.order)
        let isActive = selection.isOrderCustomized
        return Menu {
            Section(String(localized: "Sort By")) {
                ForEach(condition.order) { option in
                    Button {
                        var next = selection
                        next.setOrder(option.field, defaultOrder: condition.defaultOrderField)
                        onSelectionChange(next)
                    } label: {
                        if activeOrder?.field == option.field {
                            Label(option.name, systemImage: "checkmark")
                        } else {
                            Text(option.name)
                        }
                    }
                }
            }
            Section(String(localized: "Sort Direction")) {
                ForEach(PGCIndexSortDirection.allCases, id: \.self) { direction in
                    Button {
                        var next = selection
                        next.setSortDirection(direction)
                        onSelectionChange(next)
                    } label: {
                        if selection.sortDirection == direction {
                            Label(direction.label, systemImage: "checkmark")
                        } else {
                            Text(direction.label)
                        }
                    }
                }
            }
        } label: {
            chipLabel(
                title: activeOrder?.name ?? String(localized: "Sort"),
                leadingSystemImage: selection.sortDirection.symbolName,
                showsChevron: true,
                isActive: isActive
            )
        }
        .buttonStyle(.appControl)
        .accessibilityLabel(Text(activeOrder?.name ?? String(localized: "Sort")))
    }

    private func filterGroupMenu(_ group: PGCIndexFilterGroup) -> some View {
        let selectedKeyword = selection.selectedValue(for: group.field)
        let selectedOption = selectedKeyword.flatMap { group.value(for: $0) }
        let isActive = selectedOption != nil
        let title = selectedOption?.name ?? group.name

        return Menu {
            ForEach(group.values) { option in
                let isSelected = selectedKeyword == nil
                    ? option.isAllOption
                    : option.keyword == selectedKeyword
                Button {
                    var next = selection
                    next.setValue(option.keyword, for: group.field)
                    onSelectionChange(next)
                } label: {
                    if isSelected {
                        Label(option.name, systemImage: "checkmark")
                    } else {
                        Text(option.name)
                    }
                }
            }
        } label: {
            chipLabel(
                title: title,
                leadingSystemImage: nil,
                showsChevron: true,
                isActive: isActive
            )
        }
        .buttonStyle(.appControl)
        .accessibilityLabel(Text(verbatim: "\(group.name): \(title)"))
    }

    private var allFiltersButton: some View {
        let count = selection.activeFilterCount
        return Button {
            showAllFiltersSheet = true
        } label: {
            UnifiedFilterChipLabel(
                title: String(localized: "Filters"),
                leadingSystemImage: "slider.horizontal.3",
                badgeCount: count,
                isSelected: count > 0
            )
        }
        .buttonStyle(.appControl)
        .accessibilityIdentifier("pgcIndex.allFilters")
    }

    private var resetButton: some View {
        Button {
            var next = selection
            next.reset()
            onSelectionChange(next)
        } label: {
            UnifiedFilterChipLabel(
                title: String(localized: "Reset"),
                leadingSystemImage: "arrow.counterclockwise",
                isSelected: false
            )
        }
        .buttonStyle(.appControl)
        .accessibilityIdentifier("pgcIndex.resetFilters")
    }

    private func chipLabel(
        title: String,
        leadingSystemImage: String?,
        showsChevron: Bool,
        isActive: Bool
    ) -> some View {
        UnifiedFilterChipLabel(
            title: title,
            leadingSystemImage: leadingSystemImage,
            showsChevron: showsChevron,
            isSelected: isActive
        )
    }
}

// MARK: - Full Filter Sheet

struct PGCIndexFilterSheet: View {
    let condition: PGCIndexConditionResult
    let selection: PGCIndexFilterSelection
    let onApply: (PGCIndexFilterSelection) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var draft: PGCIndexFilterSelection
    @State private var didCommit = false

    init(
        condition: PGCIndexConditionResult,
        selection: PGCIndexFilterSelection,
        onApply: @escaping (PGCIndexFilterSelection) -> Void
    ) {
        self.condition = condition
        self.selection = selection
        self.onApply = onApply
        self._draft = State(initialValue: selection)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AppSpacing.l) {
                    if !condition.order.isEmpty {
                        orderSection
                    }
                    ForEach(condition.usableFilterGroups) { group in
                        filterGroupSection(group)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(AppSpacing.l)
            }
            .navigationTitle(String(localized: "All Filters"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(String(localized: "Reset")) {
                        draft.reset()
                    }
                    .disabled(draft.isDefault)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) {
                        commitAndDismiss()
                    }
                }
            }
        }
        .onDisappear {
            if !didCommit, draft != selection {
                didCommit = true
                onApply(draft)
            }
        }
        .appAdaptiveSheet(compactDetents: [.medium, .large], padSizing: .form)
    }

    private var orderSection: some View {
        let activeOrder = condition.orderOption(for: draft.order)
        return VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack {
                Text(String(localized: "Sort"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                sortDirectionToggle
            }

            FlowLayout(spacing: AppSpacing.s) {
                ForEach(condition.order) { option in
                    let isSelected = activeOrder?.field == option.field
                    sheetChip(title: option.name, isSelected: isSelected) {
                        draft.setOrder(option.field, defaultOrder: condition.defaultOrderField)
                    }
                }
            }
        }
    }

    private var sortDirectionToggle: some View {
        HStack(spacing: 4) {
            ForEach(PGCIndexSortDirection.allCases, id: \.self) { direction in
                let isSelected = draft.sortDirection == direction
                Button {
                    draft.setSortDirection(direction)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: direction.symbolName)
                            .font(.caption2.weight(.semibold))
                        Text(direction.label)
                            .font(.caption.weight(isSelected ? .semibold : .medium))
                    }
                    .foregroundStyle(isSelected ? Color.white : Color.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        isSelected ? AccentStore.shared.badgeFill : AppFill.inset,
                        in: Capsule()
                    )
                }
                .buttonStyle(.appControl)
            }
        }
    }

    private func filterGroupSection(_ group: PGCIndexFilterGroup) -> some View {
        let selectedKeyword = draft.selectedValue(for: group.field)
        let selectedName = selectedKeyword.flatMap { group.value(for: $0)?.name }

        return VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack(spacing: AppSpacing.xs) {
                Text(group.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                if let selectedName {
                    Text(selectedName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AccentStore.shared.semanticAccent)
                }
            }

            FlowLayout(spacing: AppSpacing.s) {
                ForEach(group.values) { option in
                    let isSelected = selectedKeyword == nil
                        ? option.isAllOption
                        : option.keyword == selectedKeyword
                    sheetChip(title: option.name, isSelected: isSelected) {
                        if !option.isAllOption && selectedKeyword == option.keyword {
                            draft.setValue(nil, for: group.field)
                        } else {
                            draft.setValue(option.keyword, for: group.field)
                        }
                    }
                }
            }
        }
    }

    private func sheetChip(
        title: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let tint = AccentStore.shared.semanticAccent
        return Button(action: action) {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    isSelected ? AccentStore.shared.badgeFill : AppFill.inset,
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        AppStroke.chipBorder(isSelected: isSelected, tint: tint, colorScheme: colorScheme),
                        lineWidth: AppStroke.hairlineWidth
                    )
                )
        }
        .buttonStyle(.appControl)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func commitAndDismiss() {
        didCommit = true
        if draft != selection {
            onApply(draft)
        }
        dismiss()
    }
}
