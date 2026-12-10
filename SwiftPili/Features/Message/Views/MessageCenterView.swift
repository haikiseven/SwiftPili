import SwiftUI

@MainActor
private enum MessageCommentNavigation {
    static func open(
        uri: String?,
        nativeURI: String?,
        payload: MessageCommentAnchorPayload,
        coordinator: AppCoordinator,
        context: ContentLinkContext?
    ) {
        guard context?.isCurrent() != false else { return }
        coordinator.contentLinks.cancel()
        if let anchor = payload.commentAnchor {
            coordinator.navigate(to: anchor)
            return
        }
        let candidates = [nativeURI, uri]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .compactMap { raw -> URL? in
                let normalized = raw.hasPrefix("//") ? "https:" + raw : raw
                return URL(string: normalized) ?? URL(string: normalized, encodingInvalidCharacters: true)
            }
        if let nativeMatch = candidates.first(where: { BiliURLParser.parse($0) != nil }) {
            coordinator.handle(url: nativeMatch, context: context)
        } else if let webMatch = candidates.first(where: { BiliLinkHostPolicy.isSupportedScheme($0.scheme) }) {
            coordinator.handle(url: webMatch, context: context)
        } else if let first = candidates.first {
            coordinator.handle(url: first, context: context)
        }
    }
}

enum MessageSelection: Hashable {
    case category(MessageTab)
    case chat(talkerId: Int, name: String, face: String?)

    var talkerId: Int? {
        if case .chat(let talkerId, _, _) = self { talkerId } else { nil }
    }
}

enum MessageTab: String, CaseIterable {
    case reply = "Replies"
    case at = "Mentions"
    case like = "Likes"
    case system = "System"

    var title: LocalizedStringKey { LocalizedStringKey(rawValue) }

    var icon: String {
        switch self {
        case .reply: "arrowshape.turn.up.left.fill"
        case .at: "at"
        case .like: "heart.fill"
        case .system: "bell.fill"
        }
    }

    var localizedTitle: String { String(localized: String.LocalizationValue(rawValue)) }

    var uiTint: UIColor {
        switch self {
        case .reply: .systemBlue
        case .at: .systemOrange
        case .like: .systemPink
        case .system: .systemPurple
        }
    }

    var tint: Color {
        switch self {
        case .reply: .blue
        case .at: .orange
        case .like: .pink
        case .system: .purple
        }
    }
}

struct MessageCenterView: View {
    @State private var viewModel = MessageCenterViewModel()
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var selection: MessageSelection?
    @State private var compactNavigationTab: MessageTab?
    @State private var containerSize = WindowMetricsFallback.currentSize

    private var usesSplit: Bool {
        DetailSplitPolicy.usesSplit(
            isRegularWidth: horizontalSizeClass == .regular,
            containerSize: containerSize
        )
    }

    var body: some View {
        Group {
            if usesSplit {
                HStack(spacing: 0) {
                    MessageSidebarView(
                        viewModel: viewModel,
                        coordinator: coordinator,
                        usesSplit: true,
                        selection: $selection,
                        compactNavigationTab: $compactNavigationTab
                    )
                    .frame(width: Self.sidebarWidth(for: containerSize.width))
                    Divider()
                        .opacity(0.45)
                    MessageSplitDetailView(
                        selection: selection,
                        viewModel: viewModel,
                        coordinator: coordinator
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                MessageSidebarView(
                    viewModel: viewModel,
                    coordinator: coordinator,
                    usesSplit: false,
                    selection: $selection,
                    compactNavigationTab: $compactNavigationTab
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationDestination(item: $compactNavigationTab) { tab in
            MessageTabDestinationView(tab: tab, viewModel: viewModel, coordinator: coordinator)
                .contentLinks()
        }
        .onChange(of: usesSplit) { _, isSplit in
            if isSplit {
                compactNavigationTab = nil
            }
        }
        .detailContainerSize { size in
            if containerSize != size { containerSize = size }
        }
        .appAmbientBrowseBackground()
        .navigationTitle("Messages")
        .navigationBarTitleDisplayMode(.inline)
        .task { await viewModel.loadInitial() }
    }

    private static func sidebarWidth(for containerWidth: CGFloat) -> CGFloat {
        guard containerWidth.isFinite, containerWidth > 0 else { return 352 }
        return min(max((containerWidth * 0.30).rounded(), 340), 360)
    }
}

private struct MessageSidebarView: View {
    let viewModel: MessageCenterViewModel
    let coordinator: AppCoordinator
    let usesSplit: Bool
    @Binding var selection: MessageSelection?
    @Binding var compactNavigationTab: MessageTab?

    var body: some View {
        UIKitMessageSidebarTableView(
            categories: categoryModels,
            sessions: sessionModels,
            sessionsState: sessionsState,
            usesSplit: usesSplit,
            onSelectCategory: { tab in
                if usesSplit {
                    selection = .category(tab)
                } else {
                    compactNavigationTab = tab
                }
            },
            onSelectSession: { session in
                if usesSplit {
                    selection = .chat(
                        talkerId: session.talkerID,
                        name: session.displayName,
                        face: session.face
                    )
                } else {
                    coordinator.navigate(to: .chat(
                        talkerId: session.talkerID,
                        name: session.displayName,
                        face: session.face
                    ))
                }
            },
            onTapAvatar: { talkerID in
                coordinator.navigate(to: .userSpace(talkerID))
            },
            onRetrySessions: {
                Task { await viewModel.retrySessions() }
            },
            onRefresh: {
                await viewModel.loadInitial()
            }
        )
    }

    private var categoryModels: [UIKitMessageCategoryRowModel] {
        MessageTab.allCases.map { tab in
            UIKitMessageCategoryRowModel(
                tab: tab,
                title: tab.localizedTitle,
                icon: tab.icon,
                tint: tab.uiTint,
                unreadCount: unreadCount(for: tab),
                isSelected: usesSplit && selection == .category(tab)
            )
        }
    }

    private var sessionModels: [UIKitMessageSessionRowModel] {
        guard AuthManager.shared.isLoggedIn else { return [] }
        let selectedTalkerID = usesSplit ? selection?.talkerId : nil
        return viewModel.chatSessions.map { session in
            let resolved = viewModel.sessionUsers[session.talkerId]
            let face = session.accountInfo?.face
                ?? resolved?.face
                ?? session.groupCover
            let name = session.accountInfo?.name
                ?? resolved?.name
                ?? session.groupName
            let displayName = name ?? String(localized: "User \(session.talkerId)")
            let ts = sessionTimestamp(session)
            return UIKitMessageSessionRowModel(
                talkerID: session.talkerId,
                displayName: displayName,
                face: face,
                timeText: ts.map { FormatUtils.timeAgo(from: $0) },
                previewText: session.lastMsg?.displayContent ?? "",
                unreadCount: session.unreadCount ?? 0,
                isSelected: usesSplit && selectedTalkerID == session.talkerId,
                isClickable: (session.sessionType ?? 1) == 1
            )
        }
    }

    private var sessionsState: UIKitMessageSidebarTableView.SessionsState {
        if !AuthManager.shared.isLoggedIn {
            return .signedOut
        }
        if let error = viewModel.sessionLoadError {
            return .error(error)
        }
        if viewModel.chatSessions.isEmpty {
            return (viewModel.sessionsLoaded && !viewModel.isLoadingSessions) ? .empty : .loading
        }
        return .loaded
    }

    private func unreadCount(for tab: MessageTab) -> Int {
        switch tab {
        case .reply: viewModel.unread?.reply ?? 0
        case .at: viewModel.unread?.at ?? 0
        case .like: viewModel.unread?.like ?? 0
        case .system: viewModel.unread?.sysMsg ?? 0
        }
    }

    private func sessionTimestamp(_ session: SessionListResult.SessionItem) -> Int? {
        guard let ts = session.lastMsg?.timestamp ?? session.sessionTs else { return nil }
        return ts > 4_000_000_000 ? ts / 1_000_000 : ts
    }
}

private struct MessageSplitDetailView: View {
    let selection: MessageSelection?
    let viewModel: MessageCenterViewModel
    let coordinator: AppCoordinator

    var body: some View {
        switch selection {
        case .category(let tab):
            VStack(spacing: 0) {
                splitCategoryHeader(tab)
                MessageTabDestinationView(tab: tab, viewModel: viewModel, coordinator: coordinator)
                    .contentLinks()
                    .id(tab)
            }
        case .chat(let talkerId, let name, let face):
            VStack(spacing: 0) {
                splitChatHeader(talkerId: talkerId, name: name, face: face)
                ChatView(talkerId: talkerId, name: name, face: face)
                    .contentLinks()
                    .id(talkerId)
            }
        case nil:
            splitEmptyState
        }
    }

    private var splitEmptyState: some View {
        VStack(spacing: AppSpacing.m) {
            Circle()
                .fill(AppFill.nested)
                .frame(width: 68, height: 68)
                .overlay {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.title2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            Text("Select a conversation or notification")
                .appFont(.screenTitle)
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
            Text("Choose a notification category or direct message from the sidebar.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, AppSpacing.xl)
        .frame(maxWidth: 380)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private func splitCategoryHeader(_ tab: MessageTab) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: AppSpacing.m) {
                Circle()
                    .fill(tab.tint.opacity(0.15))
                    .frame(width: 30, height: 30)
                    .overlay {
                        Image(systemName: tab.icon)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(tab.tint)
                    }
                Text(tab.title)
                    .appFont(.sectionTitle)
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.horizontal, AppSpacing.xl)
            .padding(.vertical, AppSpacing.m)
            Divider()
                .opacity(0.45)
        }
    }

    private func splitChatHeader(talkerId: Int, name: String, face: String?) -> some View {
        VStack(spacing: 0) {
            Button {
                coordinator.navigate(to: .userSpace(talkerId))
            } label: {
                HStack(spacing: 10) {
                    if let urlString = face, !urlString.isEmpty {
                        AvatarImage(urlString: urlString, size: 32)
                    } else {
                        Circle()
                            .fill(AppFill.inset)
                            .frame(width: 32, height: 32)
                            .overlay {
                                Image(systemName: "person.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                    }
                    Text(name)
                        .appFont(.sectionTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .padding(.horizontal, AppSpacing.xl)
                .padding(.vertical, 10)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.appControl)
            Divider()
                .opacity(0.45)
        }
    }
}

private struct MessageTabDestinationView: View {
    let tab: MessageTab
    let viewModel: MessageCenterViewModel
    let coordinator: AppCoordinator

    var body: some View {
        switch tab {
        case .reply:
            ReplyListView(viewModel: viewModel, coordinator: coordinator)
                .appAmbientBrowseBackground()
                .navigationTitle("Replies")
                .navigationBarTitleDisplayMode(.inline)
        case .at:
            AtListView(viewModel: viewModel, coordinator: coordinator)
                .appAmbientBrowseBackground()
                .navigationTitle("Mentions")
                .navigationBarTitleDisplayMode(.inline)
        case .like:
            LikeListView(viewModel: viewModel, coordinator: coordinator)
                .appAmbientBrowseBackground()
                .navigationTitle("Likes")
                .navigationBarTitleDisplayMode(.inline)
        case .system:
            SystemListView(viewModel: viewModel, coordinator: coordinator)
                .appAmbientBrowseBackground()
                .navigationTitle("System")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

// MARK: - Reply List

private struct ReplyListView: View {
    @Environment(\.contentLinkContext) private var linkContext
    let viewModel: MessageCenterViewModel
    let coordinator: AppCoordinator

    var body: some View {
        let page = viewModel.replyPage
        let rows = page.items.map { item -> UIKitMessageNotificationRowModel in
            let quote = item.item?.targetReplyContent ?? item.item?.title
            return UIKitMessageNotificationRowModel(
                id: String(describing: item.id),
                avatarURL: item.user?.avatarURL,
                hasAvatarSlot: true,
                avatarUID: item.user?.mid,
                title: item.user?.displayName ?? "",
                timeText: item.replyTime.map { FormatUtils.timeAgo(from: $0) },
                bodyText: item.item?.sourceContent ?? String(localized: "replied to you"),
                bodyIsSecondary: false,
                bodyLineLimit: 3,
                quoteText: (quote ?? "").isEmpty ? nil : quote,
                actionLabel: nil,
                isInteractive: true
            )
        }
        UIKitMessageNotificationTableView(
            items: rows,
            isLoading: page.isLoading,
            isRefreshing: page.isRefreshing,
            hasMore: page.hasMore,
            attempted: page.attempted,
            loaded: page.loaded,
            failureMessage: page.failure?.message,
            emptyTitle: String(localized: "No Replies"),
            emptyIcon: "arrowshape.turn.up.left",
            onSelectRow: { index in
                guard index < page.items.count else { return }
                navigateToSource(page.items[index])
            },
            onTapAvatar: { mid in
                coordinator.navigate(to: .userSpace(mid))
            },
            onRefresh: { await viewModel.refreshReplies() },
            onLoadMore: { await viewModel.loadMoreReplies() },
            onRetry: {
                if let failure = page.failure {
                    await viewModel.retryReplies(failure)
                } else {
                    await viewModel.loadReplies()
                }
            }
        )
        .task { await viewModel.loadReplies() }
    }

    private func navigateToSource(_ item: ReplyMessageResult.ReplyMsgItem) {
        let message = item.item
        MessageCommentNavigation.open(
            uri: message?.uri,
            nativeURI: message?.nativeUri,
            payload: MessageCommentAnchorPayload(
                uri: message?.uri,
                nativeURI: message?.nativeUri,
                subjectID: message?.subjectId,
                rootID: message?.rootId,
                sourceID: message?.sourceId,
                targetID: message?.targetId,
                businessID: message?.businessId,
                business: message?.business,
                source: "reply"
            ),
            coordinator: coordinator, context: linkContext
        )
    }
}

// MARK: - At List

private struct AtListView: View {
    @Environment(\.contentLinkContext) private var linkContext
    let viewModel: MessageCenterViewModel
    let coordinator: AppCoordinator

    var body: some View {
        let page = viewModel.atPage
        let rows = page.items.map { item -> UIKitMessageNotificationRowModel in
            let quote = item.item?.title
            return UIKitMessageNotificationRowModel(
                id: String(describing: item.id),
                avatarURL: item.user?.avatarURL,
                hasAvatarSlot: true,
                avatarUID: item.user?.mid,
                title: item.user?.displayName ?? "",
                timeText: item.atTime.map { FormatUtils.timeAgo(from: $0) },
                bodyText: item.item?.sourceContent ?? String(localized: "mentioned you"),
                bodyIsSecondary: false,
                bodyLineLimit: 3,
                quoteText: (quote ?? "").isEmpty ? nil : quote,
                actionLabel: nil,
                isInteractive: true
            )
        }
        UIKitMessageNotificationTableView(
            items: rows,
            isLoading: page.isLoading,
            isRefreshing: page.isRefreshing,
            hasMore: page.hasMore,
            attempted: page.attempted,
            loaded: page.loaded,
            failureMessage: page.failure?.message,
            emptyTitle: String(localized: "No Mentions"),
            emptyIcon: "at",
            onSelectRow: { index in
                guard index < page.items.count else { return }
                navigateToSource(page.items[index])
            },
            onTapAvatar: { mid in
                coordinator.navigate(to: .userSpace(mid))
            },
            onRefresh: { await viewModel.refreshAt() },
            onLoadMore: { await viewModel.loadMoreAt() },
            onRetry: {
                if let failure = page.failure {
                    await viewModel.retryAt(failure)
                } else {
                    await viewModel.loadAt()
                }
            }
        )
        .task { await viewModel.loadAt() }
    }

    private func navigateToSource(_ item: AtMessageResult.AtMsgItem) {
        let message = item.item
        MessageCommentNavigation.open(
            uri: message?.uri,
            nativeURI: message?.nativeUri,
            payload: MessageCommentAnchorPayload(
                uri: message?.uri,
                nativeURI: message?.nativeUri,
                subjectID: message?.subjectId,
                rootID: message?.rootId,
                sourceID: message?.sourceId,
                targetID: message?.targetId,
                businessID: message?.businessId,
                business: message?.business,
                source: "mention"
            ),
            coordinator: coordinator, context: linkContext
        )
    }
}

// MARK: - Like List

private struct LikeListView: View {
    @Environment(\.contentLinkContext) private var linkContext
    let viewModel: MessageCenterViewModel
    let coordinator: AppCoordinator

    var body: some View {
        let page = viewModel.likePage
        let rows = page.items.map { item -> UIKitMessageNotificationRowModel in
            let firstUser = item.users?.first
            let names = (item.users ?? []).prefix(3).map { $0.displayName }
            let extra = (item.counts ?? 0) - names.count
            let titleText = names.joined(separator: ", ") + (extra > 0 ? " +\(extra)" : "")
            let quote = item.item?.title ?? item.item?.desc
            let business = item.item?.business ?? String(localized: "content")
            return UIKitMessageNotificationRowModel(
                id: String(describing: item.id),
                avatarURL: firstUser?.avatarURL,
                hasAvatarSlot: true,
                avatarUID: firstUser?.mid,
                title: titleText,
                timeText: item.likeTime.map { FormatUtils.timeAgo(from: $0) },
                bodyText: String(localized: "liked your \(business)"),
                bodyIsSecondary: true,
                bodyLineLimit: 2,
                quoteText: (quote ?? "").isEmpty ? nil : quote,
                actionLabel: nil,
                isInteractive: true
            )
        }
        UIKitMessageNotificationTableView(
            items: rows,
            isLoading: page.isLoading,
            isRefreshing: page.isRefreshing,
            hasMore: page.hasMore,
            attempted: page.attempted,
            loaded: page.loaded,
            failureMessage: page.failure?.message,
            emptyTitle: String(localized: "No Likes"),
            emptyIcon: "heart",
            onSelectRow: { index in
                guard index < page.items.count else { return }
                navigateToSource(page.items[index])
            },
            onTapAvatar: { mid in
                coordinator.navigate(to: .userSpace(mid))
            },
            onRefresh: { await viewModel.refreshLikes() },
            onLoadMore: { await viewModel.loadMoreLikes() },
            onRetry: {
                if let failure = page.failure {
                    await viewModel.retryLikes(failure)
                } else {
                    await viewModel.loadLikes()
                }
            }
        )
        .task { await viewModel.loadLikes() }
    }

    private func navigateToSource(_ item: LikeMessageResult.LikeMsgItem) {
        let message = item.item
        MessageCommentNavigation.open(
            uri: message?.uri,
            nativeURI: message?.nativeUri,
            payload: MessageCommentAnchorPayload(
                uri: message?.uri,
                nativeURI: message?.nativeUri,
                business: message?.business,
                source: "like"
            ),
            coordinator: coordinator, context: linkContext
        )
    }
}

// MARK: - System List

private struct SystemListView: View {
    @Environment(\.contentLinkContext) private var linkContext
    let viewModel: MessageCenterViewModel
    let coordinator: AppCoordinator

    var body: some View {
        let page = viewModel.systemPage
        let rows = page.items.map { item -> UIKitMessageNotificationRowModel in
            UIKitMessageNotificationRowModel(
                id: String(describing: item.id),
                avatarURL: item.avatarURL,
                hasAvatarSlot: true,
                avatarUID: nil,
                fallbackIcon: "bell.badge.fill",
                fallbackTint: .systemPurple,
                title: item.displayTitle,
                timeText: item.timestampText,
                bodyText: item.displayContent.isEmpty ? nil : item.displayContent,
                bodyIsSecondary: true,
                bodyLineLimit: 5,
                quoteText: nil,
                actionLabel: item.actionURL != nil
                    ? (item.linkLabel ?? String(localized: "View Details"))
                    : nil,
                isInteractive: item.actionURL != nil
            )
        }
        UIKitMessageNotificationTableView(
            items: rows,
            isLoading: page.isLoading,
            isRefreshing: page.isRefreshing,
            hasMore: page.hasMore,
            attempted: page.attempted,
            loaded: page.loaded,
            failureMessage: page.failure?.message,
            emptyTitle: String(localized: "No Notifications"),
            emptyIcon: "bell.slash",
            onSelectRow: { index in
                guard index < page.items.count, let url = page.items[index].actionURL else { return }
                coordinator.handle(url: url, context: linkContext)
            },
            onTapAvatar: { _ in },
            onRefresh: { await viewModel.refreshSystem() },
            onLoadMore: { await viewModel.loadMoreSystem() },
            onRetry: {
                if let failure = page.failure {
                    await viewModel.retrySystem(failure)
                } else {
                    await viewModel.loadSystem()
                }
            }
        )
        .task { await viewModel.loadSystem() }
    }
}

struct MessageLoadFailureView: View {
    let message: String?
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Load Failed", systemImage: "exclamationmark.triangle")
        } description: {
            if let message { Text(message) }
        } actions: {
            Button("Retry", action: retry)
                .buttonStyle(.borderedProminent)
                .frame(minHeight: 44)
        }
    }
}
