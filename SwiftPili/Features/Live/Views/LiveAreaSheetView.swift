import SwiftUI

struct LiveAreaSheet: View {
    let areas: [LiveParentArea]
    var initialParentID: Int?
    let selectedSection: LiveSection
    let onSelect: (LiveSection) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var query = ""
    @State private var focusedParentID: Int?

    init(
        areas: [LiveParentArea],
        initialParentID: Int? = nil,
        selectedSection: LiveSection,
        onSelect: @escaping (LiveSection) -> Void
    ) {
        self.areas = areas
        self.initialParentID = initialParentID
        self.selectedSection = selectedSection
        self.onSelect = onSelect
        _focusedParentID = State(initialValue: initialParentID ?? areas.first?.id)
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespaces)
    }

    private var searchMatches: [UIKitLiveAreaSearchMatch] {
        guard !trimmedQuery.isEmpty else { return [] }
        return areas.flatMap { parent in
            parent.list
                .filter { $0.name.localizedStandardContains(trimmedQuery) }
                .map { area in
                    UIKitLiveAreaSearchMatch(
                        parentID: parent.id,
                        parentName: parent.name,
                        areaID: area.id,
                        areaName: area.name,
                        pic: area.pic,
                        isSelected: isSelectedAreaMatch(parentID: parent.id, areaID: area.id)
                    )
                }
        }
    }

    private func isSelectedAreaMatch(parentID: Int, areaID: Int) -> Bool {
        if case let .area(activeParent, activeArea, _) = selectedSection {
            return activeParent == parentID && activeArea == areaID
        }
        return false
    }

    var body: some View {
        accentedBody.accentContentBoundary()
    }

    @ViewBuilder private var accentedBody: some View {
        NavigationStack {
            Group {
                if areas.isEmpty {
                    ContentUnavailableView(
                        "No Categories",
                        systemImage: "tag",
                        description: Text("Could not load the live category list.")
                    )
                } else if !trimmedQuery.isEmpty {
                    searchResults
                } else {
                    categoryBrowser
                }
            }
            .animation(.easeOut(duration: 0.16), value: trimmedQuery.isEmpty)
            .navigationTitle("All Tags")
            .navigationBarTitleDisplayMode(.inline)
            .appAmbientBrowseBackground()
            .searchable(
                text: $query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search categories"
            )
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .modifier(LiveAreaSheetSizing(isRegular: horizontalSizeClass == .regular))
        .onAppear {
            if focusedParentID == nil {
                focusedParentID = initialParentID ?? areas.first?.id
            }
        }
    }

    private var selectedParent: LiveParentArea? {
        areas.first { $0.id == focusedParentID } ?? areas.first
    }

    private var usesSplitBrowser: Bool {
        horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize
    }

    @ViewBuilder
    private var categoryBrowser: some View {
        if usesSplitBrowser {
            splitBrowser
        } else {
            compactBrowser
        }
    }

    private var compactBrowser: some View {
        VStack(spacing: 0) {
            UIKitPillBar(
                entries: areas.map { UIKitPillBar.Entry(id: $0.id, title: $0.name) },
                selection: selectedParent?.id,
                style: .filterChip,
                horizontalInset: AppSpacing.l,
                verticalInset: 6
            ) { parentID in
                focusedParentID = parentID
            }
            Divider()
                .opacity(0.4)
            selectedParentContent
        }
    }

    private var splitBrowser: some View {
        HStack(spacing: 0) {
            UIKitLiveAreaSidebarTableView(
                parents: areas.map { UIKitLiveAreaParentEntry(id: $0.id, name: $0.name) },
                activeParentID: selectedParent?.id,
                onSelectParent: { focusedParentID = $0 }
            )
            .frame(width: 212)
            Divider()
                .opacity(0.4)
            selectedParentContent
        }
    }

    @ViewBuilder
    private var selectedParentContent: some View {
        if let parent = selectedParent {
            let isRegular = horizontalSizeClass == .regular
            UIKitLiveAreaGridCollectionView(
                parentID: parent.id,
                parentName: parent.name,
                isAllSelected: isSelectedAreaMatch(parentID: parent.id, areaID: 0),
                items: parent.list.map { area in
                    UIKitLiveAreaGridItem(
                        parentID: parent.id,
                        areaID: area.id,
                        name: area.name,
                        pic: area.pic,
                        isSelected: isSelectedAreaMatch(parentID: parent.id, areaID: area.id)
                    )
                },
                isRegularWidth: isRegular,
                isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
                onSelectAll: {
                    onSelect(.area(parentID: parent.id, areaID: 0, name: parent.name))
                },
                onSelectArea: { item in
                    onSelect(.area(parentID: item.parentID, areaID: item.areaID, name: item.name))
                }
            )
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        if searchMatches.isEmpty {
            ContentUnavailableView.search(text: trimmedQuery)
        } else {
            UIKitLiveAreaSearchTableView(
                matches: searchMatches,
                isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
            ) { match in
                onSelect(.area(
                    parentID: match.parentID,
                    areaID: match.areaID,
                    name: match.areaName
                ))
            }
        }
    }
}

private struct LiveAreaSheetSizing: ViewModifier {
    let isRegular: Bool

    func body(content: Content) -> some View {
        if isRegular, #available(iOS 18.0, *) {
            content.presentationSizing(.page)
        } else {
            content
        }
    }
}
