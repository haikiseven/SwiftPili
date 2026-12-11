import SwiftData
import SwiftUI

struct SearchView: View {
    @State private var viewModel: SearchViewModel
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(\.modelContext) private var modelContext
    @FocusState private var isSearchFocused: Bool
    @State private var isScreenVisible = false

    private let initialKeyword: String?

    init(initialType: SearchType = .all, initialKeyword: String? = nil) {
        let model = SearchViewModel(initialType: initialType)
        if let initialKeyword, !initialKeyword.isEmpty { model.keyword = initialKeyword }
        _viewModel = State(initialValue: model)
        self.initialKeyword = initialKeyword
    }

    var body: some View {
        VStack(spacing: 0) {
            SearchHeaderBar(viewModel: viewModel, isSearchFocused: $isSearchFocused, onSubmit: runSearch)
                .searchReadableColumn()
            ZStack(alignment: .topLeading) {
                Group {
                    if viewModel.hasSearched {
                        SearchResultsContainer(
                            viewModel: viewModel,
                            coordinator: coordinator,
                            isScreenVisible: isScreenVisible,
                            isSearchFocused: isSearchFocused,
                            onSwitchType: switchSearchType,
                            onRunRequest: performRequest
                        )
                    } else {
                        SearchIdleContentView(
                            viewModel: viewModel,
                            onSelectKeyword: { keyword in
                                viewModel.keyword = keyword
                                runSearch()
                            }
                        )
                    }
                }
                .animation(.easeOut(duration: 0.16), value: viewModel.hasSearched)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                SearchSuggestionsHost(
                    viewModel: viewModel,
                    isSearchFocused: isSearchFocused,
                    onSelectSuggestion: { viewModel.keyword = $0.value; runSearch() },
                    onFillSuggestion: { viewModel.updateKeyword($0.value); isSearchFocused = true }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .guardIPadTopSafeArea()
        .appAmbientBrowseBackground()
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task {
            FeedPerformanceSignposts.screenAdmission(.search)
            async let hotWords: Void = viewModel.loadHotWords()
            async let defaultTerm: Void = viewModel.loadDefaultSearchTerm()
            _ = await (hotWords, defaultTerm)
        }
        .onAppear {
            isScreenVisible = true
            if initialKeyword != nil, !viewModel.hasSearched {
                runSearch()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .appKeyboardFocusSearchRequested)) { _ in
            guard isScreenVisible else { return }
            isSearchFocused = true
        }
        .onDisappear { isScreenVisible = false }
        .onChange(of: isSearchFocused) { _, focused in if !focused { viewModel.clearSuggestions() } }
    }

    // MARK: - Actions

    private func runSearch() { performRequest(viewModel.prepareSearch(modelContext: modelContext)) }
    private func switchSearchType(to type: SearchType) { performRequest(viewModel.prepareTypeChange(to: type)) }
    private func performRequest(_ request: SearchViewModel.PreparedRequest?) {
        isSearchFocused = false
        guard let request else { return }
        let model = viewModel
        Task { await model.perform(request) }
    }

    static func fixScheme(_ pic: String?) -> String {
        guard let pic else { return "" }
        if pic.hasPrefix("//") { return "https:" + pic }
        return pic.replacingOccurrences(of: "http://", with: "https://")
    }
}

// MARK: - Idle: history + trending

private struct SearchIdleContentView: View {
    let viewModel: SearchViewModel
    let onSelectKeyword: (String) -> Void

    @Environment(\.modelContext) private var modelContext
    @Query(sort: \SearchHistoryItem.searchedAt, order: .reverse) private var searchHistory: [SearchHistoryItem]

    var body: some View {
        let keywords = Array(searchHistory.prefix(20).map(\.keyword))
        let hotWords = viewModel.hotWords.prefix(20).map { word in
            UIKitSearchHotWord(
                id: word.id,
                keyword: word.keyword,
                displayTitle: word.showName ?? word.keyword
            )
        }
        UIKitSearchIdleCollectionView(
            historyKeywords: keywords,
            hotWords: hotWords,
            onSelectKeyword: onSelectKeyword,
            onClearHistory: {
                for item in searchHistory { modelContext.delete(item) }
            }
        )
    }
}

// MARK: - Results Container

private struct SearchResultsContainer: View {
    let viewModel: SearchViewModel
    let coordinator: AppCoordinator
    let isScreenVisible: Bool
    let isSearchFocused: Bool
    let onSwitchType: (SearchType) -> Void
    let onRunRequest: (SearchViewModel.PreparedRequest?) -> Void

    private static let tabKeys: [SearchType: String] = [
        .all: "SearchTabAll", .video: "Videos", .bangumi: "Bangumi",
        .mediaFT: "Movies & TV", .liveRoom: "Live", .user: "Users", .article: "Articles",
    ]

    private var showsFilterBar: Bool {
        switch viewModel.selectedType {
        case .all, .video, .user, .article: true
        case .bangumi, .mediaFT, .liveRoom: false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            UIKitPillBar(
                entries: [SearchType.all, .video, .bangumi, .mediaFT, .liveRoom, .user, .article].map { type in
                    let key = Self.tabKeys[type] ?? "SearchTabAll"
                    return .init(id: type, title: String(localized: String.LocalizationValue(key)))
                },
                selection: viewModel.selectedType,
                style: .sectionTabs,
                horizontalInset: AppSpacing.l,
                verticalInset: 0
            ) { type in
                guard viewModel.selectedType != type else { return }
                UISelectionFeedbackGenerator().selectionChanged()
                onSwitchType(type)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, showsFilterBar ? 0 : 8)

            if showsFilterBar {
                SearchFilterBar(viewModel: viewModel, onRunRequest: { onRunRequest($0) })
            }

            if let query = viewModel.submittedQuery {
                let showsEmpty = !viewModel.hasResults && !viewModel.isSearching
                let showsSuggestions = isSearchFocused && viewModel.hasEligibleSuggestions
                ZStack {
                    SearchResultsCollectionView(
                        searchType: query.type,
                        generation: viewModel.resultGeneration,
                        buckets: viewModel.preparedBuckets,
                        items: viewModel.preparedItems,
                        snapshotRevision: viewModel.snapshotRevision,
                        isSearching: viewModel.isSearching,
                        isActive: isScreenVisible && !showsEmpty && !showsSuggestions,
                        isTabSelected: isScreenVisible,
                        scrollToTopTick: coordinator.scrollToTopTick,
                        actions: SearchResultsActions(
                            isCurrentResult: { viewModel.isCurrentResult(generation: $0) },
                            onLoadMore: { onRunRequest(viewModel.prepareLoadMore(generation: $0)) },
                            onSelectVideo: { coordinator.navigateToVideo($0) },
                            onSelectLiveRoom: { coordinator.navigate(to: .liveRoom($0, zoom: .none)) },
                            onSelectUser: { coordinator.navigate(to: .userSpace($0)) },
                            onSelectBangumi: { coordinator.navigate(to: .bangumiDetail($0, zoom: .none)) },
                            onSelectArticle: { coordinator.navigate(to: .articleReader($0)) },
                            onSwitchToType: onSwitchType
                        )
                    )
                    .opacity(showsEmpty ? 0 : 1).allowsHitTesting(!showsEmpty).accessibilityHidden(showsEmpty)
                    if showsEmpty {
                        ContentUnavailableView.search(text: query.term)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
    }
}

private struct SearchSuggestionsHost: View {
    let viewModel: SearchViewModel
    let isSearchFocused: Bool
    let onSelectSuggestion: (SearchSuggestion) -> Void
    let onFillSuggestion: (SearchSuggestion) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasMountedSuggestions = false

    private var isVisible: Bool {
        isSearchFocused && viewModel.hasEligibleSuggestions
    }

    var body: some View {
        Group {
            if hasMountedSuggestions || isVisible {
                SearchSuggestionsOverlay(
                    suggestions: viewModel.suggestions,
                    isVisible: isVisible,
                    onSelectSuggestion: onSelectSuggestion,
                    onFillSuggestion: onFillSuggestion
                )
                .opacity(isVisible ? 1 : 0)
                .allowsHitTesting(isVisible)
                .accessibilityHidden(!isVisible)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isVisible)
            }
        }
        .onChange(of: isVisible, initial: true) { _, visible in
            if visible, !hasMountedSuggestions {
                hasMountedSuggestions = true
            }
        }
    }
}

// MARK: - Readable Column

private extension View {
    func searchReadableColumn() -> some View {
        frame(maxWidth: ReadableWidth.feed).frame(maxWidth: .infinity)
    }
}

// MARK: - Header Bar

private struct SearchHeaderBar: View {
    @Bindable var viewModel: SearchViewModel
    var isSearchFocused: FocusState<Bool>.Binding
    let onSubmit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var keywordBinding: Binding<String> {
        Binding(get: { viewModel.keyword }, set: { viewModel.updateKeyword($0) })
    }

    private var placeholderPrompt: Text {
        if let showName = viewModel.defaultSearchTerm?.showName, !showName.isEmpty { return Text(verbatim: showName) }
        return Text("Search videos, users, live rooms")
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("", text: keywordBinding, prompt: placeholderPrompt)
                    .focused(isSearchFocused).submitLabel(.search).autocorrectionDisabled().onSubmit(onSubmit)
                if !viewModel.keyword.isEmpty {
                    Button { viewModel.clearSearch(); isSearchFocused.wrappedValue = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .padding(.vertical, -9).padding(.trailing, -8).accessibilityLabel(Text("Clear"))
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(Capsule().fill(Color(.tertiarySystemFill)))
            if isSearchFocused.wrappedValue {
                Button("Cancel") { viewModel.cancelEditing(); isSearchFocused.wrappedValue = false }
                    .foregroundStyle(.primary).frame(minHeight: 44)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .clipped()
        .padding(.horizontal, 16).padding(.vertical, 10)
        .animation(reduceMotion ? nil : KeyboardAnimation.current, value: isSearchFocused.wrappedValue)
    }
}

private struct SearchSuggestionsOverlay: View {
    let suggestions: [SearchSuggestion]
    let isVisible: Bool
    let onSelectSuggestion: (SearchSuggestion) -> Void
    let onFillSuggestion: (SearchSuggestion) -> Void

    var body: some View {
        UIKitSearchSuggestionsTableView(
            suggestions: suggestions,
            isVisible: isVisible,
            onSelectSuggestion: onSelectSuggestion,
            onFillSuggestion: onFillSuggestion
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            Color(.systemBackground)
                .ignoresSafeArea(.container, edges: .bottom)
                .allowsHitTesting(false)
        }
    }
}
