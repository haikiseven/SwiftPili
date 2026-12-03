import Foundation
import Observation
import SwiftUI

enum HomeRankingPartition: String, CaseIterable, Identifiable, Hashable, Sendable {
    case all
    case anime
    case guochuang
    case music
    case dance
    case game
    case knowledge
    case tech
    case sports
    case car
    case life
    case food
    case animal
    case kichiku
    case fashion
    case entertainment
    case cinephile
    case original
    case rookie

    var id: String { rawValue }

    var rid: Int {
        switch self {
        case .all, .original, .rookie: 0
        case .anime: 1
        case .guochuang: 168
        case .music: 3
        case .dance: 129
        case .game: 4
        case .knowledge: 36
        case .tech: 188
        case .sports: 234
        case .car: 223
        case .life: 160
        case .food: 211
        case .animal: 217
        case .kichiku: 119
        case .fashion: 155
        case .entertainment: 5
        case .cinephile: 181
        }
    }

    var apiType: String {
        switch self {
        case .original: "origin"
        case .rookie: "rookie"
        default: "all"
        }
    }

    var label: String {
        switch self {
        case .all: String(localized: "All")
        case .anime: String(localized: "Anime")
        case .guochuang: String(localized: "Guochuang")
        case .music: String(localized: "Music")
        case .dance: String(localized: "Dance")
        case .game: String(localized: "Games")
        case .knowledge: String(localized: "Knowledge")
        case .tech: String(localized: "Tech")
        case .sports: String(localized: "Sports")
        case .car: String(localized: "Auto")
        case .life: String(localized: "Life")
        case .food: String(localized: "Food")
        case .animal: String(localized: "Animals")
        case .kichiku: String(localized: "Kichiku")
        case .fashion: String(localized: "Fashion")
        case .entertainment: String(localized: "Entertainment")
        case .cinephile: String(localized: "Cinephile")
        case .original: String(localized: "Original")
        case .rookie: String(localized: "Rookie")
        }
    }
}

@MainActor
@Observable
final class HomeChannelPreferences {
    static let orderDefaultsKey = "home_section_order_v1"
    static let hiddenDefaultsKey = "home_section_hidden_v1"
    static let shared = HomeChannelPreferences()

    private(set) var orderedSections: [HomeSection]
    private(set) var hiddenSections: Set<HomeSection>

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let loadedOrder = Self.loadOrder(from: defaults)
        let loadedHidden = Self.loadHidden(from: defaults, order: loadedOrder)
        self.orderedSections = loadedOrder
        self.hiddenSections = loadedHidden
    }

    var visibleSections: [HomeSection] {
        let visible = orderedSections.filter { !hiddenSections.contains($0) }
        return visible.isEmpty ? [.recommend] : visible
    }

    func isVisible(_ section: HomeSection) -> Bool {
        !hiddenSections.contains(section)
    }

    func canHide(_ section: HomeSection) -> Bool {
        guard isVisible(section) else { return true }
        return visibleSections.count > 1
    }

    func setVisible(_ visible: Bool, for section: HomeSection) {
        if visible {
            hiddenSections.remove(section)
        } else {
            guard canHide(section) else { return }
            hiddenSections.insert(section)
        }
        persist()
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var next = orderedSections
        next.move(fromOffsets: source, toOffset: destination)
        orderedSections = next
        persist()
    }

    func resetToDefault() {
        orderedSections = HomeSection.allCases
        hiddenSections = []
        persist()
    }

    func reloadFromDefaults() {
        let order = Self.loadOrder(from: defaults)
        orderedSections = order
        hiddenSections = Self.loadHidden(from: defaults, order: order)
    }

    private func persist() {
        defaults.set(orderedSections.map(\.rawValue), forKey: Self.orderDefaultsKey)
        defaults.set(hiddenSections.map(\.rawValue).sorted(), forKey: Self.hiddenDefaultsKey)
    }

    private static func loadOrder(from defaults: UserDefaults) -> [HomeSection] {
        let saved = defaults.stringArray(forKey: orderDefaultsKey) ?? []
        var result: [HomeSection] = []
        var seen: Set<HomeSection> = []
        for raw in saved {
            if let section = HomeSection(rawValue: raw), seen.insert(section).inserted {
                result.append(section)
            }
        }
        for fallback in HomeSection.allCases where seen.insert(fallback).inserted {
            result.append(fallback)
        }
        return result
    }

    private static func loadHidden(
        from defaults: UserDefaults,
        order: [HomeSection]
    ) -> Set<HomeSection> {
        let saved = defaults.stringArray(forKey: hiddenDefaultsKey) ?? []
        var hidden = Set(saved.compactMap(HomeSection.init(rawValue:)))
        if order.allSatisfy({ hidden.contains($0) }) {
            hidden.remove(.recommend)
        }
        return hidden
    }
}

struct HomeChannelCustomizeSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let preferences = HomeChannelPreferences.shared

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(preferences.orderedSections, id: \.self) { section in
                        HStack(spacing: 12) {
                            Image(systemName: section.icon)
                                .foregroundStyle(.biliAccent)
                                .frame(width: 24)
                            Text(section.title)
                                .foregroundStyle(.primary)
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { preferences.isVisible(section) },
                                set: { preferences.setVisible($0, for: section) }
                            ))
                            .labelsHidden()
                            .disabled(preferences.isVisible(section) && !preferences.canHide(section))
                        }
                    }
                    .onMove { offsets, destination in
                        preferences.move(fromOffsets: offsets, toOffset: destination)
                    }
                } header: {
                    Text("Channels & Order")
                } footer: {
                    Text("Drag to reorder channels or toggle them off. At least one channel must remain visible.")
                }

                Section {
                    Button("Reset to Default", role: .destructive) {
                        preferences.resetToDefault()
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Customize Home Channels")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .appStandardSheetSurface()
        .appAdaptiveSheet(compactDetents: [.medium, .large], padSizing: .form)
    }
}
