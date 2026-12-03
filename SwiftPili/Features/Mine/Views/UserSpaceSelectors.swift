import SwiftUI

enum UserSpaceTab: String, CaseIterable {
    case home = "Home"
    case dynamic = "Moments"
    case video = "Submissions"
    case favorite = "Favorites"
    case coins = "Recent Coins"
    case likes = "Recent Likes"
    case bangumi = "Anime"
}

struct UserSpaceTabSelector: View {
    let tabs: [UserSpaceTab]
    @Binding var selection: UserSpaceTab
    var horizontalPadding: CGFloat = AppSpacing.l

    var body: some View {
        VStack(spacing: 0) {
            SectionTabBar(
                values: tabs,
                selection: selection,
                isScrollable: true,
                enablesSelectionHaptic: true,
                label: { Text(LocalizedStringKey($0.rawValue)) },
                onSelect: { selection = $0 }
            )
            .padding(.horizontal, horizontalPadding)

            Divider()
                .opacity(0.28)
        }
    }
}

struct UserSpaceSubmissionFilter: View {
    @Binding var showsArticles: Bool
    var videoOrder: UserSpaceVideoOrder = .pubdate
    @Binding var searchQuery: String
    var activeSubmittedQuery: String = ""
    var collectionCount: Int = 0
    var onSelectOrder: ((UserSpaceVideoOrder) -> Void)?
    var onSubmitSearch: (() -> Void)?
    var onClearSearch: (() -> Void)?
    var onOpenCollections: (() -> Void)?

    @AppMotion private var motion
    @State private var userPicks = 0
    @State private var isSearchFieldVisible = false
    @FocusState private var isSearchFocused: Bool
    @Namespace private var indicator

    private var showsSearchField: Bool {
        !showsArticles && onSubmitSearch != nil
            && (isSearchFieldVisible || !searchQuery.isEmpty || !activeSubmittedQuery.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            HStack(spacing: AppSpacing.s) {
                HStack(spacing: AppSpacing.s) {
                    chip(Text("Videos"), isArticles: false, active: !showsArticles) { select(articles: false) }
                    chip(Text("Articles"), isArticles: true, active: showsArticles) { select(articles: true) }
                }
                .background {
                    Capsule()
                        .fill(Color.biliAccent.opacity(0.14))
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.biliAccent.opacity(0.24), lineWidth: AppStroke.hairlineWidth)
                        )
                        .matchedGeometryEffect(id: showsArticles, in: indicator, isSource: false)
                        .animation(motion.animation(normal: .snappy(duration: 0.2, extraBounce: 0)), value: showsArticles)
                }

                Spacer(minLength: 4)

                if !showsArticles {
                    if let onOpenCollections {
                        Button {
                            onOpenCollections()
                        } label: {
                            UnifiedFilterChipLabel(
                                title: collectionCount > 0 ? "\(String(localized: "Collections")) \(collectionCount)" : String(localized: "Collections"),
                                leadingSystemImage: "rectangle.stack.badge.play",
                                isSelected: false
                            )
                        }
                        .buttonStyle(.appControl)
                    }

                    if let onSelectOrder {
                        Menu {
                            ForEach(UserSpaceVideoOrder.allCases) { order in
                                Button {
                                    onSelectOrder(order)
                                } label: {
                                    Label {
                                        Text(order.label)
                                    } icon: {
                                        Image(systemName: videoOrder == order ? "checkmark" : order.systemImage)
                                    }
                                }
                            }
                        } label: {
                            UnifiedFilterChipLabel(
                                title: videoOrder.label,
                                leadingSystemImage: "arrow.up.arrow.down",
                                isSelected: videoOrder != .pubdate
                            )
                        }
                    }

                    if onSubmitSearch != nil {
                        Button {
                            withAnimation(motion.animation(normal: .snappy(duration: 0.22))) {
                                if showsSearchField {
                                    isSearchFieldVisible = false
                                    isSearchFocused = false
                                    if !searchQuery.isEmpty || !activeSubmittedQuery.isEmpty {
                                        onClearSearch?()
                                    }
                                } else {
                                    isSearchFieldVisible = true
                                    isSearchFocused = true
                                }
                            }
                        } label: {
                            Image(systemName: showsSearchField ? "xmark" : "magnifyingglass")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(showsSearchField ? AnyShapeStyle(AccentStore.shared.semanticAccent) : AnyShapeStyle(Color.secondary))
                                .frame(width: 30, height: 30)
                                .background(
                                    showsSearchField
                                        ? AnyShapeStyle(AccentStore.shared.semanticAccent.opacity(0.14))
                                        : AnyShapeStyle(AppFill.inset),
                                    in: Circle()
                                )
                        }
                        .buttonStyle(.appControl)
                        .accessibilityLabel(Text("Search creator's videos"))
                    }
                }
            }

            if showsSearchField, let onSubmitSearch {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(String(localized: "Search creator's videos"), text: $searchQuery)
                        .font(.subheadline)
                        .focused($isSearchFocused)
                        .submitLabel(.search)
                        .onSubmit { onSubmitSearch() }
                    if !searchQuery.isEmpty || !activeSubmittedQuery.isEmpty {
                        Button {
                            onClearSearch?()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.appControl)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(AppFill.inset, in: Capsule())
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .appSelectionHaptic(userPicks: userPicks)
    }

    private func chip(_ label: Text, isArticles: Bool, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            label
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .hidden()
                .overlay {
                    label
                        .font(.footnote.weight(active ? .semibold : .regular))
                        .foregroundStyle(active ? AnyShapeStyle(.biliAccent) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }
                .padding(.horizontal, AppSpacing.m)
                .padding(.vertical, 6)
                .matchedGeometryEffect(id: isArticles, in: indicator)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.appControl)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func select(articles: Bool) {
        guard showsArticles != articles else { return }
        userPicks &+= 1
        showsArticles = articles
    }
}
