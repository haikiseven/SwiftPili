import Kingfisher
import SwiftUI
import UIKit

// MARK: - Normalized Models

struct UIKitMessageCategoryRowModel: Equatable {
    let tab: MessageTab
    let title: String
    let icon: String
    let tint: UIColor
    let unreadCount: Int
    let isSelected: Bool
}

struct UIKitMessageSessionRowModel: Equatable {
    let talkerID: Int
    let displayName: String
    let face: String?
    let timeText: String?
    let previewText: String
    let unreadCount: Int
    let isSelected: Bool
    let isClickable: Bool
}

struct UIKitMessageNotificationRowModel: Equatable {
    let id: String
    let avatarURL: String?
    let hasAvatarSlot: Bool
    let avatarUID: Int?
    let fallbackIcon: String?
    let fallbackTint: UIColor?
    let title: String
    let timeText: String?
    let bodyText: String?
    let bodyIsSecondary: Bool
    let bodyLineLimit: Int
    let quoteText: String?
    let actionLabel: String?
    let isInteractive: Bool

    init(
        id: String,
        avatarURL: String?,
        hasAvatarSlot: Bool,
        avatarUID: Int?,
        fallbackIcon: String? = nil,
        fallbackTint: UIColor? = nil,
        title: String,
        timeText: String?,
        bodyText: String?,
        bodyIsSecondary: Bool,
        bodyLineLimit: Int,
        quoteText: String?,
        actionLabel: String?,
        isInteractive: Bool
    ) {
        self.id = id
        self.avatarURL = avatarURL
        self.hasAvatarSlot = hasAvatarSlot
        self.avatarUID = avatarUID
        self.fallbackIcon = fallbackIcon
        self.fallbackTint = fallbackTint
        self.title = title
        self.timeText = timeText
        self.bodyText = bodyText
        self.bodyIsSecondary = bodyIsSecondary
        self.bodyLineLimit = bodyLineLimit
        self.quoteText = quoteText
        self.actionLabel = actionLabel
        self.isInteractive = isInteractive
    }
}

@MainActor
private final class MessageScrollFriendlyTableView: UITableView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
        true
    }
}

// MARK: - Sidebar Table View (Categories + Direct Message Sessions)

struct UIKitMessageSidebarTableView: View {
    enum SessionsState: Equatable {
        case signedOut
        case loading
        case error(String)
        case empty
        case loaded
    }

    let categories: [UIKitMessageCategoryRowModel]
    let sessions: [UIKitMessageSessionRowModel]
    let sessionsState: SessionsState
    let usesSplit: Bool
    let onSelectCategory: (MessageTab) -> Void
    let onSelectSession: (UIKitMessageSessionRowModel) -> Void
    let onTapAvatar: (Int) -> Void
    let onRetrySessions: () -> Void
    let onRefresh: @MainActor () async -> Void

    @State private var bottomSafeAreaInset: CGFloat = 0

    var body: some View {
        ZStack {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { updateBottomInset(proxy.safeAreaInsets.bottom) }
                    .onChange(of: proxy.safeAreaInsets.bottom) { _, inset in
                        updateBottomInset(inset)
                    }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            MessageSidebarTableRepresentable(
                categories: categories,
                sessions: sessions,
                sessionsState: sessionsState,
                usesSplit: usesSplit,
                bottomSafeAreaInset: bottomSafeAreaInset,
                onSelectCategory: onSelectCategory,
                onSelectSession: onSelectSession,
                onTapAvatar: onTapAvatar,
                onRetrySessions: onRetrySessions,
                onRefresh: onRefresh
            )
            .ignoresSafeArea(.container, edges: .bottom)
        }
    }

    private func updateBottomInset(_ inset: CGFloat) {
        let clamped = max(0, inset)
        if abs(bottomSafeAreaInset - clamped) > 0.5 {
            bottomSafeAreaInset = clamped
        }
    }
}

private struct MessageSidebarTableRepresentable: UIViewControllerRepresentable {
    let categories: [UIKitMessageCategoryRowModel]
    let sessions: [UIKitMessageSessionRowModel]
    let sessionsState: UIKitMessageSidebarTableView.SessionsState
    let usesSplit: Bool
    let bottomSafeAreaInset: CGFloat
    let onSelectCategory: (MessageTab) -> Void
    let onSelectSession: (UIKitMessageSessionRowModel) -> Void
    let onTapAvatar: (Int) -> Void
    let onRetrySessions: () -> Void
    let onRefresh: @MainActor () async -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var sizeClass

    func makeUIViewController(context: Context) -> MessageSidebarTableViewController {
        MessageSidebarTableViewController()
    }

    func updateUIViewController(_ controller: MessageSidebarTableViewController, context: Context) {
        controller.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        controller.update(
            categories: categories,
            sessions: sessions,
            sessionsState: sessionsState,
            usesSplit: usesSplit,
            isRegularWidth: sizeClass == .regular,
            bottomSafeAreaInset: bottomSafeAreaInset,
            onSelectCategory: onSelectCategory,
            onSelectSession: onSelectSession,
            onTapAvatar: onTapAvatar,
            onRetrySessions: onRetrySessions,
            onRefresh: onRefresh
        )
    }
}

@MainActor
final class MessageSidebarTableViewController: UIViewController,
    UITableViewDataSource,
    UITableViewDelegate,
    UITableViewDataSourcePrefetching
{
    private let tableView = MessageScrollFriendlyTableView(frame: .zero, style: .plain)
    private let refreshControl = UIRefreshControl()
    private let prefetchCoordinator = UIKitPrefetchCoordinator()

    private var categories: [UIKitMessageCategoryRowModel] = []
    private var sessions: [UIKitMessageSessionRowModel] = []
    private var sessionsState: UIKitMessageSidebarTableView.SessionsState = .loading
    private var usesSplit = false
    private var isRegularWidth = false
    private var desiredBottomSafeAreaInset: CGFloat = 0

    private var onSelectCategory: ((MessageTab) -> Void)?
    private var onSelectSession: ((UIKitMessageSessionRowModel) -> Void)?
    private var onTapAvatar: ((Int) -> Void)?
    private var onRetrySessions: (() -> Void)?
    private var onRefresh: (@MainActor () async -> Void)?
    private var refreshTask: Task<Void, Never>?
    private var activeRefreshToken: UUID?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.canCancelContentTouches = true
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 68
        tableView.sectionHeaderTopPadding = 0
        tableView.contentInset = UIEdgeInsets(top: AppSpacing.l, left: 0, bottom: AppSpacing.l, right: 0)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.prefetchDataSource = self
        tableView.translatesAutoresizingMaskIntoConstraints = false

        tableView.register(MessageCategoryCardCell.self, forCellReuseIdentifier: MessageCategoryCardCell.reuseIdentifier)
        tableView.register(MessageChatsHeaderCell.self, forCellReuseIdentifier: MessageChatsHeaderCell.reuseIdentifier)
        tableView.register(MessageSessionTableCell.self, forCellReuseIdentifier: MessageSessionTableCell.reuseIdentifier)
        tableView.register(MessageStatusPlaceholderCell.self, forCellReuseIdentifier: MessageStatusPlaceholderCell.reuseIdentifier)

        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        tableView.refreshControl = refreshControl

        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: MessageSidebarTableViewController, _) in
            UIView.performWithoutAnimation {
                self.tableView.reloadData()
            }
        }
        syncAdditionalSafeAreaInsets()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        syncAdditionalSafeAreaInsets()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        syncAdditionalSafeAreaInsets()
    }

    deinit {
        refreshTask?.cancel()
    }

    private func syncAdditionalSafeAreaInsets() {
        guard isViewLoaded else { return }
        let naturalBottom = max(0, view.safeAreaInsets.bottom - additionalSafeAreaInsets.bottom)
        let desiredAdditional = max(0, desiredBottomSafeAreaInset - naturalBottom)
        if abs(additionalSafeAreaInsets.bottom - desiredAdditional) > 0.5 {
            additionalSafeAreaInsets.bottom = desiredAdditional
        }
    }

    func update(
        categories: [UIKitMessageCategoryRowModel],
        sessions: [UIKitMessageSessionRowModel],
        sessionsState: UIKitMessageSidebarTableView.SessionsState,
        usesSplit: Bool,
        isRegularWidth: Bool,
        bottomSafeAreaInset: CGFloat,
        onSelectCategory: @escaping (MessageTab) -> Void,
        onSelectSession: @escaping (UIKitMessageSessionRowModel) -> Void,
        onTapAvatar: @escaping (Int) -> Void,
        onRetrySessions: @escaping () -> Void,
        onRefresh: @escaping @MainActor () async -> Void
    ) {
        self.onSelectCategory = onSelectCategory
        self.onSelectSession = onSelectSession
        self.onTapAvatar = onTapAvatar
        self.onRetrySessions = onRetrySessions
        self.onRefresh = onRefresh
        self.desiredBottomSafeAreaInset = bottomSafeAreaInset
        syncAdditionalSafeAreaInsets()

        let categoriesChanged = self.categories != categories
        let hadCategories = !self.categories.isEmpty
        let sessionsOrLayoutChanged = self.sessions != sessions
            || self.sessionsState != sessionsState
            || self.usesSplit != usesSplit
            || self.isRegularWidth != isRegularWidth

        self.categories = categories
        self.sessions = sessions
        self.sessionsState = sessionsState
        self.usesSplit = usesSplit
        self.isRegularWidth = isRegularWidth

        guard categoriesChanged || sessionsOrLayoutChanged else { return }

        if categoriesChanged,
           !sessionsOrLayoutChanged,
           hadCategories,
           !categories.isEmpty,
           let cardCell = tableView.cellForRow(at: IndexPath(row: 0, section: 0)) as? MessageCategoryCardCell
        {
            cardCell.configure(
                categories: categories,
                usesSplit: usesSplit,
                isRegularWidth: isRegularWidth,
                onSelect: { [weak self] tab in self?.onSelectCategory?(tab) }
            )
            return
        }

        prefetchCoordinator.cancelAll()
        UIView.performWithoutAnimation {
            tableView.reloadData()
        }
    }

    // MARK: - UITableViewDataSourcePrefetching

    func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        prefetchCoordinator.prefetch(at: indexPaths) { [weak self] indexPath in
            guard let self, indexPath.section == 1, indexPath.row >= 1 else { return nil }
            let sessionIndex = indexPath.row - 1
            guard sessionIndex < self.sessions.count,
                  let face = self.sessions[sessionIndex].face,
                  !face.isEmpty else { return nil }
            return UIKitCoverPipeline.avatarRequest(urlString: face.httpsURL, pointSize: 48, scale: scale)
        }
    }

    func tableView(_ tableView: UITableView, cancelPrefetchingForRowsAt indexPaths: [IndexPath]) {
        prefetchCoordinator.cancelPrefetching(at: indexPaths)
    }

    @objc private func handleRefresh() {
        refreshTask?.cancel()
        let token = UUID()
        activeRefreshToken = token
        refreshTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.activeRefreshToken == token {
                    self.activeRefreshToken = nil
                    self.refreshControl.endRefreshing()
                }
            }
            guard let self else { return }
            await self.onRefresh?()
        }
    }

    // MARK: - UITableViewDataSource

    func numberOfSections(in tableView: UITableView) -> Int {
        2
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 {
            return categories.isEmpty ? 0 : 1
        }
        // Section 1: 1 header row + session rows + optional status/error row
        let needsStatusRow: Bool = {
            switch sessionsState {
            case .signedOut, .error: return true
            case .loading, .empty: return sessions.isEmpty
            case .loaded: return false
            }
        }()
        return 1 + sessions.count + (needsStatusRow ? 1 : 0)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: MessageCategoryCardCell.reuseIdentifier,
                for: indexPath
            ) as? MessageCategoryCardCell else {
                return UITableViewCell()
            }
            cell.configure(
                categories: categories,
                usesSplit: usesSplit,
                isRegularWidth: isRegularWidth,
                onSelect: { [weak self] tab in self?.onSelectCategory?(tab) }
            )
            return cell
        }

        if indexPath.row == 0 {
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: MessageChatsHeaderCell.reuseIdentifier,
                for: indexPath
            ) as? MessageChatsHeaderCell else {
                return UITableViewCell()
            }
            cell.configure(usesSplit: usesSplit)
            return cell
        }

        let sessionIndex = indexPath.row - 1
        if sessionIndex < sessions.count {
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: MessageSessionTableCell.reuseIdentifier,
                for: indexPath
            ) as? MessageSessionTableCell else {
                return UITableViewCell()
            }
            let model = sessions[sessionIndex]
            cell.configure(
                model: model,
                usesSplit: usesSplit,
                isRegularWidth: isRegularWidth,
                onTapAvatar: { [weak self] in self?.onTapAvatar?(model.talkerID) }
            )
            return cell
        }

        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: MessageStatusPlaceholderCell.reuseIdentifier,
            for: indexPath
        ) as? MessageStatusPlaceholderCell else {
            return UITableViewCell()
        }
        cell.configure(
            state: sessionsState,
            usesSplit: usesSplit,
            onRetry: { [weak self] in self?.onRetrySessions?() }
        )
        return cell
    }

    // MARK: - UITableViewDelegate

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1, indexPath.row >= 1 else { return }
        let sessionIndex = indexPath.row - 1
        guard sessionIndex < sessions.count else { return }
        let session = sessions[sessionIndex]
        guard session.isClickable else { return }
        onSelectSession?(session)
    }
}

// MARK: - Notification List Table View (Replies / Mentions / Likes / System)

struct UIKitMessageNotificationTableView: View {
    let items: [UIKitMessageNotificationRowModel]
    let isLoading: Bool
    let isRefreshing: Bool
    let hasMore: Bool
    let attempted: Bool
    let loaded: Bool
    let failureMessage: String?
    let emptyTitle: String
    let emptyIcon: String
    let onSelectRow: (Int) -> Void
    let onTapAvatar: (Int) -> Void
    let onRefresh: @MainActor () async -> Void
    let onLoadMore: @MainActor () async -> Void
    let onRetry: @MainActor () async -> Void

    @State private var bottomSafeAreaInset: CGFloat = 0

    var body: some View {
        ZStack {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { updateBottomInset(proxy.safeAreaInsets.bottom) }
                    .onChange(of: proxy.safeAreaInsets.bottom) { _, inset in
                        updateBottomInset(inset)
                    }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            MessageNotificationTableRepresentable(
                items: items,
                isLoading: isLoading,
                isRefreshing: isRefreshing,
                hasMore: hasMore,
                attempted: attempted,
                loaded: loaded,
                failureMessage: failureMessage,
                emptyTitle: emptyTitle,
                emptyIcon: emptyIcon,
                bottomSafeAreaInset: bottomSafeAreaInset,
                onSelectRow: onSelectRow,
                onTapAvatar: onTapAvatar,
                onRefresh: onRefresh,
                onLoadMore: onLoadMore,
                onRetry: onRetry
            )
            .ignoresSafeArea(.container, edges: .bottom)
        }
    }

    private func updateBottomInset(_ inset: CGFloat) {
        let clamped = max(0, inset)
        if abs(bottomSafeAreaInset - clamped) > 0.5 {
            bottomSafeAreaInset = clamped
        }
    }
}

private struct MessageNotificationTableRepresentable: UIViewControllerRepresentable {
    let items: [UIKitMessageNotificationRowModel]
    let isLoading: Bool
    let isRefreshing: Bool
    let hasMore: Bool
    let attempted: Bool
    let loaded: Bool
    let failureMessage: String?
    let emptyTitle: String
    let emptyIcon: String
    let bottomSafeAreaInset: CGFloat
    let onSelectRow: (Int) -> Void
    let onTapAvatar: (Int) -> Void
    let onRefresh: @MainActor () async -> Void
    let onLoadMore: @MainActor () async -> Void
    let onRetry: @MainActor () async -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var sizeClass

    func makeUIViewController(context: Context) -> MessageNotificationTableViewController {
        MessageNotificationTableViewController()
    }

    func updateUIViewController(_ controller: MessageNotificationTableViewController, context: Context) {
        controller.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        controller.update(
            items: items,
            isLoading: isLoading,
            isRefreshing: isRefreshing,
            hasMore: hasMore,
            attempted: attempted,
            loaded: loaded,
            failureMessage: failureMessage,
            emptyTitle: emptyTitle,
            emptyIcon: emptyIcon,
            isRegularWidth: sizeClass == .regular,
            bottomSafeAreaInset: bottomSafeAreaInset,
            onSelectRow: onSelectRow,
            onTapAvatar: onTapAvatar,
            onRefresh: onRefresh,
            onLoadMore: onLoadMore,
            onRetry: onRetry
        )
    }
}

@MainActor
final class MessageNotificationTableViewController: UIViewController,
    UITableViewDataSource,
    UITableViewDelegate,
    UITableViewDataSourcePrefetching
{
    private struct FooterState: Equatable {
        let hasItems: Bool
        let isLoading: Bool
        let failureMessage: String?
        let hasMore: Bool
        let isRegularWidth: Bool
        let sizeCategory: UIContentSizeCategory
    }

    private let tableView = MessageScrollFriendlyTableView(frame: .zero, style: .plain)
    private let refreshControl = UIRefreshControl()
    private let prefetchCoordinator = UIKitPrefetchCoordinator()
    private let footerView = MessageNotificationFooterView()
    private let overlayStateView = MessageNotificationOverlayView()
    private var lastFooterState: FooterState?

    private var items: [UIKitMessageNotificationRowModel] = []
    private var isLoading = false
    private var isRefreshing = false
    private var hasMore = false
    private var attempted = false
    private var loaded = false
    private var failureMessage: String?
    private var emptyTitle = ""
    private var emptyIcon = ""
    private var isRegularWidth = false
    private var desiredBottomSafeAreaInset: CGFloat = 0
    private var lastLayoutWidth: CGFloat = 0
    private var isPaginationInFlight = false
    private var lastPaginatedKey: (count: Int, lastID: String?)?

    private var onSelectRow: ((Int) -> Void)?
    private var onTapAvatar: ((Int) -> Void)?
    private var onRefresh: (@MainActor () async -> Void)?
    private var onLoadMore: (@MainActor () async -> Void)?
    private var onRetry: (@MainActor () async -> Void)?
    private var refreshTask: Task<Void, Never>?
    private var activeRefreshToken: UUID?
    private var loadMoreTask: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.canCancelContentTouches = true
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 96
        tableView.sectionHeaderTopPadding = 0
        tableView.contentInset = UIEdgeInsets(top: AppSpacing.m, left: 0, bottom: AppSpacing.m, right: 0)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.prefetchDataSource = self
        tableView.translatesAutoresizingMaskIntoConstraints = false

        tableView.register(MessageNotificationTableCell.self, forCellReuseIdentifier: MessageNotificationTableCell.reuseIdentifier)

        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        tableView.refreshControl = refreshControl

        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: MessageNotificationTableViewController, _) in
            self.lastFooterState = nil
            UIView.performWithoutAnimation {
                self.tableView.reloadData()
            }
            self.updateFooterState()
        }
        syncAdditionalSafeAreaInsets()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        syncAdditionalSafeAreaInsets()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        syncAdditionalSafeAreaInsets()
        let width = tableView.bounds.width
        if width > 0, abs(width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = width
            layoutFooterIfNeeded()
        }
    }

    deinit {
        refreshTask?.cancel()
        loadMoreTask?.cancel()
    }

    private func syncAdditionalSafeAreaInsets() {
        guard isViewLoaded else { return }
        let naturalBottom = max(0, view.safeAreaInsets.bottom - additionalSafeAreaInsets.bottom)
        let desiredAdditional = max(0, desiredBottomSafeAreaInset - naturalBottom)
        if abs(additionalSafeAreaInsets.bottom - desiredAdditional) > 0.5 {
            additionalSafeAreaInsets.bottom = desiredAdditional
        }
    }

    func update(
        items: [UIKitMessageNotificationRowModel],
        isLoading: Bool,
        isRefreshing: Bool,
        hasMore: Bool,
        attempted: Bool,
        loaded: Bool,
        failureMessage: String?,
        emptyTitle: String,
        emptyIcon: String,
        isRegularWidth: Bool,
        bottomSafeAreaInset: CGFloat,
        onSelectRow: @escaping (Int) -> Void,
        onTapAvatar: @escaping (Int) -> Void,
        onRefresh: @escaping @MainActor () async -> Void,
        onLoadMore: @escaping @MainActor () async -> Void,
        onRetry: @escaping @MainActor () async -> Void
    ) {
        self.onSelectRow = onSelectRow
        self.onTapAvatar = onTapAvatar
        self.onRefresh = onRefresh
        self.onLoadMore = onLoadMore
        self.onRetry = onRetry
        self.desiredBottomSafeAreaInset = bottomSafeAreaInset
        syncAdditionalSafeAreaInsets()

        let wasEmpty = self.items.isEmpty
        if self.items.count != items.count || self.items.last?.id != items.last?.id {
            lastPaginatedKey = nil
        }
        let itemsChanged = self.items != items || self.isRegularWidth != isRegularWidth
        self.items = items
        self.isLoading = isLoading
        self.isRefreshing = isRefreshing
        self.hasMore = hasMore
        self.attempted = attempted
        self.loaded = loaded
        self.failureMessage = failureMessage
        self.emptyTitle = emptyTitle
        self.emptyIcon = emptyIcon
        self.isRegularWidth = isRegularWidth

        if itemsChanged {
            prefetchCoordinator.cancelAll()
            if wasEmpty && !items.isEmpty && !UIAccessibility.isReduceMotionEnabled {
                let transition = CATransition()
                transition.type = .fade
                transition.duration = 0.2
                transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
                tableView.layer.add(transition, forKey: "messageNotifFade")
            }
            UIView.performWithoutAnimation {
                tableView.reloadData()
            }
        }

        updateOverlayState()
        updateFooterState()
    }

    // MARK: - UITableViewDataSourcePrefetching

    func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        prefetchCoordinator.prefetch(at: indexPaths) { [weak self] indexPath in
            guard let self, indexPath.row >= 0, indexPath.row < self.items.count else { return nil }
            let item = self.items[indexPath.row]
            guard item.hasAvatarSlot, let avatarURL = item.avatarURL, !avatarURL.isEmpty else { return nil }
            return UIKitCoverPipeline.avatarRequest(urlString: avatarURL.httpsURL, pointSize: 42, scale: scale)
        }
    }

    func tableView(_ tableView: UITableView, cancelPrefetchingForRowsAt indexPaths: [IndexPath]) {
        prefetchCoordinator.cancelPrefetching(at: indexPaths)
    }

    private func updateOverlayState() {
        guard items.isEmpty else {
            tableView.backgroundView = nil
            return
        }
        if isLoading || !attempted {
            overlayStateView.configureLoading()
        } else if !loaded {
            overlayStateView.configureFailure(message: failureMessage) { [weak self] in
                self?.lastPaginatedKey = nil
                Task { @MainActor in await self?.onRetry?() }
            }
        } else {
            overlayStateView.configureEmpty(title: emptyTitle, icon: emptyIcon)
        }
        tableView.backgroundView = overlayStateView
    }

    private func updateFooterState() {
        let nextState = FooterState(
            hasItems: !items.isEmpty,
            isLoading: isLoading && !isRefreshing,
            failureMessage: failureMessage,
            hasMore: hasMore,
            isRegularWidth: isRegularWidth,
            sizeCategory: traitCollection.preferredContentSizeCategory
        )
        guard lastFooterState != nextState else { return }
        lastFooterState = nextState

        guard nextState.hasItems else {
            tableView.tableFooterView = nil
            return
        }
        footerView.configure(
            isLoading: nextState.isLoading,
            failureMessage: nextState.failureMessage,
            hasMore: nextState.hasMore,
            isRegularWidth: nextState.isRegularWidth,
            onLoadMore: { [weak self] in
                guard let self, !self.isPaginationInFlight else { return }
                self.isPaginationInFlight = true
                self.loadMoreTask = Task { @MainActor [weak self] in
                    defer { self?.isPaginationInFlight = false }
                    await self?.onLoadMore?()
                }
            },
            onRetry: { [weak self] in
                self?.lastPaginatedKey = nil
                Task { @MainActor in await self?.onRetry?() }
            }
        )
        layoutFooterIfNeeded()
    }

    private func layoutFooterIfNeeded() {
        let width = tableView.bounds.width
        guard width > 0 else { return }
        guard !items.isEmpty, footerView.hasVisibleContent else {
            if tableView.tableFooterView != nil {
                tableView.tableFooterView = nil
            }
            return
        }
        let targetSize = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
        let fitting = footerView.systemLayoutSizeFitting(
            targetSize,
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        let height = ceil(fitting.height)
        if tableView.tableFooterView !== footerView
            || abs(footerView.frame.height - height) > 0.5
            || abs(footerView.frame.width - width) > 0.5
        {
            footerView.frame = CGRect(x: 0, y: 0, width: width, height: height)
            tableView.tableFooterView = footerView
        }
    }

    @objc private func handleRefresh() {
        refreshTask?.cancel()
        lastPaginatedKey = nil
        let token = UUID()
        activeRefreshToken = token
        refreshTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.activeRefreshToken == token {
                    self.activeRefreshToken = nil
                    self.refreshControl.endRefreshing()
                }
            }
            guard let self else { return }
            await self.onRefresh?()
        }
    }

    // MARK: - UITableViewDataSource

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        items.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: MessageNotificationTableCell.reuseIdentifier,
            for: indexPath
        ) as? MessageNotificationTableCell else {
            return UITableViewCell()
        }
        let item = items[indexPath.row]
        cell.configure(
            item: item,
            isRegularWidth: isRegularWidth,
            onTapAvatar: { [weak self] in
                if let uid = item.avatarUID {
                    self?.onTapAvatar?(uid)
                }
            }
        )
        return cell
    }

    // MARK: - UITableViewDelegate

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard hasMore, !isLoading, !isPaginationInFlight, failureMessage == nil, !items.isEmpty else { return }
        guard indexPath.row >= max(0, items.count - 3) else { return }
        let key = (count: items.count, lastID: items.last?.id)
        if let last = lastPaginatedKey, last.count == key.count, last.lastID == key.lastID {
            return
        }
        lastPaginatedKey = key
        isPaginationInFlight = true
        loadMoreTask = Task { @MainActor [weak self] in
            defer {
                self?.isPaginationInFlight = false
            }
            await self?.onLoadMore?()
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < items.count, items[indexPath.row].isInteractive else { return }
        onSelectRow?(indexPath.row)
    }
}

// MARK: - Shared Pure-UIKit Subviews

@MainActor
private final class UIKitMessageUnreadBadgeView: UIView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .biliAccent
        layer.cornerCurve = .continuous
        clipsToBounds = true

        label.font = UIKitFeedFont.font(
            for: .overlayBadge,
            weight: .bold,
            monospacedDigit: true,
            traitCollection: traitCollection
        )
        label.textColor = .white
        label.textAlignment = .center
        label.numberOfLines = 1
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 20),
            widthAnchor.constraint(greaterThanOrEqualTo: heightAnchor),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2.5),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2.5),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        let textSize = label.intrinsicContentSize
        let height = max(20, ceil(textSize.height) + 5)
        let width = max(height, ceil(textSize.width) + 12)
        return CGSize(width: width, height: height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    func configure(count: Int) {
        backgroundColor = .biliAccent
        label.font = UIKitFeedFont.font(
            for: .overlayBadge,
            weight: .bold,
            monospacedDigit: true,
            traitCollection: traitCollection
        )
        label.text = count > 99 ? "99+" : "\(count)"
        invalidateIntrinsicContentSize()
    }
}

@MainActor
private final class UIKitMessageAvatarView: UIView {
    private let imageView = UIImageView()
    private let fallbackIcon = UIImageView()
    private let size: CGFloat
    private var activeAvatarRequest: UIKitCoverPipeline.CoverRequest?
    private var onTap: (() -> Void)?

    init(size: CGFloat) {
        self.size = size
        super.init(frame: .zero)
        backgroundColor = .tertiarySystemFill
        layer.cornerRadius = size / 2
        clipsToBounds = true
        translatesAutoresizingMaskIntoConstraints = false

        imageView.contentMode = .scaleAspectFill
        imageView.backgroundColor = .clear
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        fallbackIcon.image = UIImage(
            systemName: "person.fill",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .callout)
        )
        fallbackIcon.tintColor = .secondaryLabel
        fallbackIcon.contentMode = .scaleAspectFit
        fallbackIcon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(fallbackIcon)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size),
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            fallbackIcon.centerXAnchor.constraint(equalTo: centerXAnchor),
            fallbackIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func cancelLoad() {
        UIKitCoverPipeline.cancel(on: imageView, activeRequest: &activeAvatarRequest)
        fallbackIcon.isHidden = false
        onTap = nil
    }

    func configure(
        urlString: String?,
        fallbackIcon iconName: String? = nil,
        fallbackTint: UIColor? = nil,
        onTap: (() -> Void)?
    ) {
        self.onTap = onTap
        isUserInteractionEnabled = onTap != nil

        if let fallbackTint {
            backgroundColor = fallbackTint.withAlphaComponent(0.15)
            fallbackIcon.tintColor = fallbackTint
            let config = UIImage.SymbolConfiguration(textStyle: .callout)
                .applying(UIImage.SymbolConfiguration(weight: .semibold))
            fallbackIcon.image = UIImage(systemName: iconName ?? "person.fill", withConfiguration: config)
        } else {
            backgroundColor = .tertiarySystemFill
            fallbackIcon.tintColor = .secondaryLabel
            fallbackIcon.image = UIImage(
                systemName: iconName ?? "person.fill",
                withConfiguration: UIImage.SymbolConfiguration(textStyle: .callout)
            )
        }

        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        let request = UIKitCoverPipeline.avatarRequest(
            urlString: urlString?.httpsURL,
            pointSize: size,
            scale: scale
        )
        fallbackIcon.isHidden = request.url != nil
        UIKitCoverPipeline.apply(
            to: imageView,
            request: request,
            activeRequest: &activeAvatarRequest
        )
    }

    @objc private func handleTap() {
        onTap?()
    }
}

// MARK: - Sidebar Cells

@MainActor
private final class MessageCategoryCardCell: UITableViewCell {
    static let reuseIdentifier = "MessageCategoryCardCell"

    private let columnContainer = UIView()
    private let cardView = UIView()
    private let rowsStack = UIStackView()
    private var rowControls: [MessageCategoryRowControl] = []
    private var columnMaxWidth: NSLayoutConstraint!
    private var columnLeading: NSLayoutConstraint!
    private var columnTrailing: NSLayoutConstraint!
    private var columnFullWidth: NSLayoutConstraint!
    private var stackTop: NSLayoutConstraint!
    private var stackBottom: NSLayoutConstraint!

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        columnContainer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(columnContainer)

        columnLeading = columnContainer.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: AppSpacing.l)
        columnLeading.priority = UILayoutPriority(999)
        columnTrailing = columnContainer.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -AppSpacing.l)
        columnTrailing.priority = UILayoutPriority(999)
        columnMaxWidth = columnContainer.widthAnchor.constraint(lessThanOrEqualToConstant: ReadableWidth.feed)
        columnMaxWidth.priority = UILayoutPriority(999)
        columnFullWidth = columnContainer.widthAnchor.constraint(equalTo: contentView.widthAnchor, constant: -2 * AppSpacing.l)
        columnFullWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            columnContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
            columnContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -AppSpacing.xl),
            columnContainer.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            columnLeading,
            columnTrailing,
            columnMaxWidth,
            columnFullWidth,
        ])

        cardView.backgroundColor = .secondarySystemBackground
        cardView.layer.cornerRadius = AppRadius.panel
        cardView.layer.cornerCurve = .continuous
        cardView.clipsToBounds = true
        cardView.translatesAutoresizingMaskIntoConstraints = false
        columnContainer.addSubview(cardView)

        rowsStack.axis = .vertical
        rowsStack.alignment = .fill
        rowsStack.spacing = 0
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(rowsStack)

        stackTop = rowsStack.topAnchor.constraint(equalTo: cardView.topAnchor)
        stackBottom = rowsStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: columnContainer.topAnchor),
            cardView.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor),
            cardView.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor),

            stackTop,
            stackBottom,
            rowsStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        categories: [UIKitMessageCategoryRowModel],
        usesSplit: Bool,
        isRegularWidth: Bool,
        onSelect: @escaping (MessageTab) -> Void
    ) {
        let hPad = usesSplit ? AppSpacing.m : AppSpacing.l
        columnLeading.constant = hPad
        columnTrailing.constant = -hPad
        columnFullWidth.constant = -2 * hPad
        columnMaxWidth.constant = usesSplit ? 10_000 : ReadableWidth.feed
        stackTop.constant = usesSplit ? 4 : 0
        stackBottom.constant = usesSplit ? -4 : 0

        if rowControls.count != categories.count {
            rowControls.forEach {
                rowsStack.removeArrangedSubview($0)
                $0.removeFromSuperview()
            }
            rowControls = categories.map { _ in
                let control = MessageCategoryRowControl()
                rowsStack.addArrangedSubview(control)
                return control
            }
        }

        for (index, item) in categories.enumerated() {
            let nextSelected = index + 1 < categories.count && categories[index + 1].isSelected
            let showDivider = index < categories.count - 1 && !item.isSelected && !nextSelected
            rowControls[index].configure(
                model: item,
                usesSplit: usesSplit,
                showDivider: showDivider,
                onTap: { onSelect(item.tab) }
            )
        }
    }
}

@MainActor
private final class MessageCategoryRowControl: UIControl {
    private let highlightBg = UIView()
    private let iconBg = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let unreadBadge = UIKitMessageUnreadBadgeView()
    private let chevron = UIImageView()
    private let divider = UIView()

    private var bgLeading: NSLayoutConstraint!
    private var bgTrailing: NSLayoutConstraint!
    private var stackLeading: NSLayoutConstraint!
    private var stackTrailing: NSLayoutConstraint!
    private var dividerLeading: NSLayoutConstraint!

    private var currentIconName: String?
    private var onTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        highlightBg.layer.cornerRadius = AppRadius.card
        highlightBg.layer.cornerCurve = .continuous
        highlightBg.isUserInteractionEnabled = false
        highlightBg.translatesAutoresizingMaskIntoConstraints = false
        addSubview(highlightBg)

        iconBg.layer.cornerRadius = 20
        iconBg.isUserInteractionEnabled = false
        iconBg.translatesAutoresizingMaskIntoConstraints = false

        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBg.addSubview(iconView)

        titleLabel.numberOfLines = 1
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        unreadBadge.isUserInteractionEnabled = false
        chevron.image = UIImage(
            systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)
        )
        chevron.isUserInteractionEnabled = false
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)

        let hStack = UIStackView(arrangedSubviews: [iconBg, titleLabel, unreadBadge, chevron])
        hStack.axis = .horizontal
        hStack.alignment = .center
        hStack.spacing = 12
        hStack.isUserInteractionEnabled = false
        hStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hStack)

        divider.backgroundColor = .separator.withAlphaComponent(0.35)
        divider.isUserInteractionEnabled = false
        divider.translatesAutoresizingMaskIntoConstraints = false
        addSubview(divider)

        bgLeading = highlightBg.leadingAnchor.constraint(equalTo: leadingAnchor)
        bgTrailing = highlightBg.trailingAnchor.constraint(equalTo: trailingAnchor)
        stackLeading = hStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14)
        stackTrailing = hStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
        dividerLeading = divider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 66)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 62),
            iconBg.widthAnchor.constraint(equalToConstant: 40),
            iconBg.heightAnchor.constraint(equalToConstant: 40),
            iconView.centerXAnchor.constraint(equalTo: iconBg.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBg.centerYAnchor),

            highlightBg.topAnchor.constraint(equalTo: topAnchor),
            highlightBg.bottomAnchor.constraint(equalTo: bottomAnchor),
            bgLeading,
            bgTrailing,

            hStack.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            hStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11),
            stackLeading,
            stackTrailing,

            divider.heightAnchor.constraint(equalToConstant: 0.5),
            dividerLeading,
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        addTarget(self, action: #selector(handleTouchUp), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        model: UIKitMessageCategoryRowModel,
        usesSplit: Bool,
        showDivider: Bool,
        onTap: @escaping () -> Void
    ) {
        self.onTap = onTap

        highlightBg.backgroundColor = model.isSelected
            ? UIColor.biliAccent.withAlphaComponent(0.14)
            : .clear

        iconBg.backgroundColor = model.tint.withAlphaComponent(model.isSelected ? 0.22 : 0.15)
        if currentIconName != model.icon {
            currentIconName = model.icon
            iconView.image = UIImage(
                systemName: model.icon,
                withConfiguration: UIImage.SymbolConfiguration(textStyle: .callout, scale: .medium)
            )
        }
        iconView.tintColor = model.tint

        titleLabel.font = UIKitFeedFont.font(
            for: .messageTitle,
            weight: .semibold,
            traitCollection: traitCollection
        )
        titleLabel.textColor = model.isSelected ? .biliAccent : .label
        titleLabel.text = model.title

        if model.unreadCount > 0 {
            unreadBadge.isHidden = false
            unreadBadge.configure(count: model.unreadCount)
            chevron.isHidden = true
        } else {
            unreadBadge.isHidden = true
            chevron.isHidden = false
            chevron.tintColor = model.isSelected ? .biliAccent : .tertiaryLabel
        }

        let bgInset: CGFloat = usesSplit ? 6 : 0
        bgLeading.constant = bgInset
        bgTrailing.constant = -bgInset
        stackLeading.constant = 14 + bgInset
        stackTrailing.constant = -(14 + bgInset)

        divider.isHidden = !showDivider
        dividerLeading.constant = usesSplit ? 70 : 66
    }

    override var isHighlighted: Bool {
        didSet {
            let targetAlpha: CGFloat = isHighlighted ? 0.68 : 1.0
            if UIAccessibility.isReduceMotionEnabled {
                alpha = targetAlpha
            } else {
                UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.alpha = targetAlpha
                }
            }
        }
    }

    @objc private func handleTouchUp() {
        onTap?()
    }
}

@MainActor
private final class MessageChatsHeaderCell: UITableViewCell {
    static let reuseIdentifier = "MessageChatsHeaderCell"

    private let columnContainer = UIView()
    private let titleLabel = UILabel()
    private var columnMaxWidth: NSLayoutConstraint!
    private var columnLeading: NSLayoutConstraint!
    private var columnTrailing: NSLayoutConstraint!
    private var columnFullWidth: NSLayoutConstraint!
    private var labelLeading: NSLayoutConstraint!

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        columnContainer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(columnContainer)

        columnLeading = columnContainer.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: AppSpacing.l)
        columnLeading.priority = UILayoutPriority(999)
        columnTrailing = columnContainer.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -AppSpacing.l)
        columnTrailing.priority = UILayoutPriority(999)
        columnMaxWidth = columnContainer.widthAnchor.constraint(lessThanOrEqualToConstant: ReadableWidth.feed)
        columnMaxWidth.priority = UILayoutPriority(999)
        columnFullWidth = columnContainer.widthAnchor.constraint(equalTo: contentView.widthAnchor, constant: -2 * AppSpacing.l)
        columnFullWidth.priority = .defaultHigh

        titleLabel.text = String(localized: "Chats")
        titleLabel.font = UIKitFeedFont.systemFont(
            textStyle: .subheadline,
            weight: .semibold,
            traitCollection: traitCollection
        )
        titleLabel.textColor = .secondaryLabel
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        columnContainer.addSubview(titleLabel)

        labelLeading = titleLabel.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor, constant: 4)
        NSLayoutConstraint.activate([
            columnContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
            columnContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            columnContainer.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            columnLeading,
            columnTrailing,
            columnMaxWidth,
            columnFullWidth,

            titleLabel.topAnchor.constraint(equalTo: columnContainer.topAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor, constant: -AppSpacing.s),
            labelLeading,
            titleLabel.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor, constant: -4),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(usesSplit: Bool) {
        let hPad = usesSplit ? AppSpacing.m : AppSpacing.l
        columnLeading.constant = hPad
        columnTrailing.constant = -hPad
        columnFullWidth.constant = -2 * hPad
        columnMaxWidth.constant = usesSplit ? 10_000 : ReadableWidth.feed
        labelLeading.constant = usesSplit ? 10 : 4
        titleLabel.font = UIKitFeedFont.systemFont(
            textStyle: .subheadline,
            weight: .semibold,
            traitCollection: traitCollection
        )
    }
}

@MainActor
private final class MessageSessionTableCell: UITableViewCell {
    static let reuseIdentifier = "MessageSessionTableCell"

    private let columnContainer = UIView()
    private let selectionBg = UIView()
    private let avatarView = UIKitMessageAvatarView(size: 48)
    private let nameLabel = UILabel()
    private let timeLabel = UILabel()
    private let previewLabel = UILabel()
    private let unreadBadge = UIKitMessageUnreadBadgeView()
    private let divider = UIView()

    private var columnMaxWidth: NSLayoutConstraint!
    private var columnLeading: NSLayoutConstraint!
    private var columnTrailing: NSLayoutConstraint!
    private var columnFullWidth: NSLayoutConstraint!
    private var rowLeading: NSLayoutConstraint!
    private var rowTrailing: NSLayoutConstraint!
    private var dividerLeading: NSLayoutConstraint!
    private var isRowSelected = false
    private var isRowClickable = true

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        columnContainer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(columnContainer)

        columnLeading = columnContainer.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: AppSpacing.l)
        columnLeading.priority = UILayoutPriority(999)
        columnTrailing = columnContainer.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -AppSpacing.l)
        columnTrailing.priority = UILayoutPriority(999)
        columnMaxWidth = columnContainer.widthAnchor.constraint(lessThanOrEqualToConstant: ReadableWidth.feed)
        columnMaxWidth.priority = UILayoutPriority(999)
        columnFullWidth = columnContainer.widthAnchor.constraint(equalTo: contentView.widthAnchor, constant: -2 * AppSpacing.l)
        columnFullWidth.priority = .defaultHigh

        selectionBg.layer.cornerRadius = AppRadius.card
        selectionBg.layer.cornerCurve = .continuous
        selectionBg.translatesAutoresizingMaskIntoConstraints = false
        columnContainer.addSubview(selectionBg)

        nameLabel.numberOfLines = 1
        nameLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        timeLabel.textColor = .tertiaryLabel
        timeLabel.numberOfLines = 1
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let topRow = UIStackView(arrangedSubviews: [nameLabel, timeLabel])
        topRow.axis = .horizontal
        topRow.alignment = .firstBaseline
        topRow.spacing = 8

        previewLabel.textColor = .secondaryLabel
        previewLabel.numberOfLines = 1
        previewLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        previewLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let bottomRow = UIStackView(arrangedSubviews: [previewLabel, unreadBadge])
        bottomRow.axis = .horizontal
        bottomRow.alignment = .center
        bottomRow.spacing = 8

        let textStack = UIStackView(arrangedSubviews: [topRow, bottomRow])
        textStack.axis = .vertical
        textStack.spacing = 3

        let mainRow = UIStackView(arrangedSubviews: [avatarView, textStack])
        mainRow.axis = .horizontal
        mainRow.alignment = .center
        mainRow.spacing = 12
        mainRow.translatesAutoresizingMaskIntoConstraints = false
        columnContainer.addSubview(mainRow)

        divider.backgroundColor = .separator.withAlphaComponent(0.35)
        divider.translatesAutoresizingMaskIntoConstraints = false
        columnContainer.addSubview(divider)

        rowLeading = mainRow.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor)
        rowTrailing = mainRow.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor)
        dividerLeading = divider.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor, constant: 60)

        NSLayoutConstraint.activate([
            columnContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
            columnContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            columnContainer.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            columnLeading,
            columnTrailing,
            columnMaxWidth,
            columnFullWidth,

            selectionBg.topAnchor.constraint(equalTo: columnContainer.topAnchor),
            selectionBg.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor),
            selectionBg.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor),
            selectionBg.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor),

            mainRow.topAnchor.constraint(equalTo: columnContainer.topAnchor, constant: 12),
            mainRow.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor, constant: -12),
            rowLeading,
            rowTrailing,

            divider.heightAnchor.constraint(equalToConstant: 0.5),
            dividerLeading,
            divider.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatarView.cancelLoad()
        isRowSelected = false
        isRowClickable = true
        columnContainer.alpha = 1.0
        selectionBg.backgroundColor = .clear
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        guard isRowClickable else { return }
        let targetAlpha: CGFloat = highlighted ? 0.72 : 1.0
        let targetBg: UIColor = if highlighted {
            isRowSelected
                ? UIColor.biliAccent.withAlphaComponent(0.20)
                : UIColor.tertiarySystemFill.withAlphaComponent(0.6)
        } else {
            isRowSelected
                ? UIColor.biliAccent.withAlphaComponent(0.14)
                : .clear
        }
        let apply = {
            self.columnContainer.alpha = targetAlpha
            self.selectionBg.backgroundColor = targetBg
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: apply)
        } else {
            apply()
        }
    }

    func configure(
        model: UIKitMessageSessionRowModel,
        usesSplit: Bool,
        isRegularWidth: Bool,
        onTapAvatar: @escaping () -> Void
    ) {
        let hPad = usesSplit ? AppSpacing.m : AppSpacing.l
        columnLeading.constant = hPad
        columnTrailing.constant = -hPad
        columnFullWidth.constant = -2 * hPad
        columnMaxWidth.constant = usesSplit ? 10_000 : ReadableWidth.feed
        rowLeading.constant = usesSplit ? 10 : 0
        rowTrailing.constant = usesSplit ? -10 : 0
        dividerLeading.constant = usesSplit ? 70 : 60

        isRowSelected = model.isSelected
        isRowClickable = model.isClickable
        columnContainer.alpha = 1.0
        selectionBg.backgroundColor = model.isSelected
            ? UIColor.biliAccent.withAlphaComponent(0.14)
            : .clear
        divider.isHidden = model.isSelected

        nameLabel.font = UIKitFeedFont.font(
            for: .messageTitle,
            weight: model.isSelected ? .semibold : .medium,
            traitCollection: traitCollection
        )
        nameLabel.textColor = model.isSelected ? .biliAccent : .label
        nameLabel.text = model.displayName

        timeLabel.font = UIKitFeedFont.font(
            for: .messageMeta,
            traitCollection: traitCollection
        )
        timeLabel.text = model.timeText
        timeLabel.isHidden = (model.timeText ?? "").isEmpty

        previewLabel.font = UIKitFeedFont.font(
            for: .messageBody,
            traitCollection: traitCollection
        )
        previewLabel.text = model.previewText

        if model.unreadCount > 0 {
            unreadBadge.isHidden = false
            unreadBadge.configure(count: model.unreadCount)
        } else {
            unreadBadge.isHidden = true
        }

        avatarView.configure(urlString: model.face, onTap: onTapAvatar)
    }
}

@MainActor
private final class MessageStatusPlaceholderCell: UITableViewCell {
    static let reuseIdentifier = "MessageStatusPlaceholderCell"

    private let stack = UIStackView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let retryButton = UIButton(type: .system)
    private var onRetry: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        iconView.tintColor = .secondaryLabel
        iconView.contentMode = .scaleAspectFit

        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center

        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .secondaryLabel
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 0

        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = .biliAccent
        cfg.baseForegroundColor = .white
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20)
        let retryFont = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
        cfg.attributedTitle = AttributedString(String(localized: "Retry"), attributes: AttributeContainer([.font: retryFont]))
        retryButton.configuration = cfg
        retryButton.addTarget(self, action: #selector(handleRetry), for: .touchUpInside)

        spinner.hidesWhenStopped = true

        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.addArrangedSubview(spinner)
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(detailLabel)
        stack.addArrangedSubview(retryButton)
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        let retryMinHeight = retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        retryMinHeight.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 28),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -28),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),
            retryMinHeight,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        state: UIKitMessageSidebarTableView.SessionsState,
        usesSplit: Bool,
        onRetry: @escaping () -> Void
    ) {
        self.onRetry = onRetry
        let symbolCfg = UIImage.SymbolConfiguration(pointSize: 32, weight: .regular)

        switch state {
        case .signedOut:
            spinner.stopAnimating()
            iconView.isHidden = false
            iconView.image = UIImage(systemName: "person.crop.circle.badge.exclamationmark", withConfiguration: symbolCfg)
            titleLabel.isHidden = false
            titleLabel.text = String(localized: "Sign In Required")
            detailLabel.isHidden = true
            retryButton.isHidden = true
        case .loading:
            spinner.startAnimating()
            iconView.isHidden = true
            titleLabel.isHidden = true
            detailLabel.isHidden = true
            retryButton.isHidden = true
        case .error(let message):
            spinner.stopAnimating()
            iconView.isHidden = false
            iconView.image = UIImage(systemName: "exclamationmark.triangle", withConfiguration: symbolCfg)
            titleLabel.isHidden = false
            titleLabel.text = String(localized: "Load Failed")
            detailLabel.isHidden = message.isEmpty
            detailLabel.text = message
            retryButton.isHidden = false
        case .empty:
            spinner.stopAnimating()
            iconView.isHidden = false
            iconView.image = UIImage(systemName: "bubble.left.and.bubble.right", withConfiguration: symbolCfg)
            titleLabel.isHidden = false
            titleLabel.text = String(localized: "No Messages")
            detailLabel.isHidden = true
            retryButton.isHidden = true
        case .loaded:
            spinner.stopAnimating()
            iconView.isHidden = true
            titleLabel.isHidden = true
            detailLabel.isHidden = true
            retryButton.isHidden = true
        }
    }

    @objc private func handleRetry() {
        onRetry?()
    }
}

// MARK: - Notification Cell / Footer / Overlay

@MainActor
private final class MessageNotificationTableCell: UITableViewCell {
    static let reuseIdentifier = "MessageNotificationTableCell"

    private let columnContainer = UIView()
    private let mainRow = UIStackView()
    private let avatarView = UIKitMessageAvatarView(size: 42)
    private let titleLabel = UILabel()
    private let timeLabel = UILabel()
    private let bodyLabel = UILabel()
    private let quoteContainer = UIView()
    private let quoteLabel = UILabel()
    private let actionRow = UIStackView()
    private let actionLabel = UILabel()
    private let actionChevron = UIImageView()
    private let divider = UIView()

    private var columnLeading: NSLayoutConstraint!
    private var columnTrailing: NSLayoutConstraint!
    private var columnFullWidth: NSLayoutConstraint!
    private var dividerLeading: NSLayoutConstraint!
    private var isRowInteractive = true

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        columnContainer.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(columnContainer)

        columnLeading = columnContainer.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: AppSpacing.l)
        columnLeading.priority = UILayoutPriority(999)
        columnTrailing = columnContainer.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -AppSpacing.l)
        columnTrailing.priority = UILayoutPriority(999)
        let maxColWidth = columnContainer.widthAnchor.constraint(lessThanOrEqualToConstant: ReadableWidth.feed)
        maxColWidth.priority = UILayoutPriority(999)
        columnFullWidth = columnContainer.widthAnchor.constraint(equalTo: contentView.widthAnchor, constant: -2 * AppSpacing.l)
        columnFullWidth.priority = .defaultHigh

        titleLabel.textColor = .label
        titleLabel.numberOfLines = 1
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        timeLabel.textColor = .tertiaryLabel
        timeLabel.numberOfLines = 1
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let headerRow = UIStackView(arrangedSubviews: [titleLabel, timeLabel])
        headerRow.axis = .horizontal
        headerRow.alignment = .firstBaseline
        headerRow.spacing = 8

        bodyLabel.numberOfLines = 3

        quoteContainer.backgroundColor = .quaternarySystemFill
        quoteContainer.layer.cornerRadius = AppRadius.control
        quoteContainer.layer.cornerCurve = .continuous
        quoteLabel.textColor = .secondaryLabel
        quoteLabel.numberOfLines = 2
        quoteLabel.translatesAutoresizingMaskIntoConstraints = false
        quoteContainer.addSubview(quoteLabel)
        NSLayoutConstraint.activate([
            quoteLabel.topAnchor.constraint(equalTo: quoteContainer.topAnchor, constant: 10),
            quoteLabel.bottomAnchor.constraint(equalTo: quoteContainer.bottomAnchor, constant: -10),
            quoteLabel.leadingAnchor.constraint(equalTo: quoteContainer.leadingAnchor, constant: 10),
            quoteLabel.trailingAnchor.constraint(equalTo: quoteContainer.trailingAnchor, constant: -10),
        ])

        actionLabel.textColor = .biliAccent
        actionLabel.numberOfLines = 1
        actionChevron.image = UIImage(
            systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2)
        )
        actionChevron.tintColor = .biliAccent
        actionChevron.setContentHuggingPriority(.required, for: .horizontal)

        let actionSpacer = UIView()
        actionSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        actionRow.axis = .horizontal
        actionRow.alignment = .center
        actionRow.spacing = AppSpacing.xs
        actionRow.addArrangedSubview(actionLabel)
        actionRow.addArrangedSubview(actionChevron)
        actionRow.addArrangedSubview(actionSpacer)

        let contentStack = UIStackView(arrangedSubviews: [headerRow, bodyLabel, quoteContainer, actionRow])
        contentStack.axis = .vertical
        contentStack.alignment = .fill
        contentStack.spacing = 6

        mainRow.axis = .horizontal
        mainRow.alignment = .top
        mainRow.spacing = 12
        mainRow.addArrangedSubview(avatarView)
        mainRow.addArrangedSubview(contentStack)
        mainRow.translatesAutoresizingMaskIntoConstraints = false
        columnContainer.addSubview(mainRow)

        divider.backgroundColor = .separator.withAlphaComponent(0.35)
        divider.translatesAutoresizingMaskIntoConstraints = false
        columnContainer.addSubview(divider)

        dividerLeading = divider.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor, constant: 54)

        NSLayoutConstraint.activate([
            columnContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
            columnContainer.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            columnContainer.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            columnLeading,
            columnTrailing,
            maxColWidth,
            columnFullWidth,

            mainRow.topAnchor.constraint(equalTo: columnContainer.topAnchor, constant: 12),
            mainRow.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor, constant: -12),
            mainRow.leadingAnchor.constraint(equalTo: columnContainer.leadingAnchor),
            mainRow.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor),

            divider.heightAnchor.constraint(equalToConstant: 0.5),
            dividerLeading,
            divider.trailingAnchor.constraint(equalTo: columnContainer.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: columnContainer.bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatarView.cancelLoad()
        isRowInteractive = true
        contentView.backgroundColor = .clear
        columnContainer.alpha = 1.0
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        guard isRowInteractive else { return }
        let targetAlpha: CGFloat = highlighted ? 0.72 : 1.0
        let targetBg: UIColor = highlighted ? UIColor.tertiarySystemFill.withAlphaComponent(0.5) : .clear
        let apply = {
            self.columnContainer.alpha = targetAlpha
            self.contentView.backgroundColor = targetBg
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.14, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: apply)
        } else {
            apply()
        }
    }

    func configure(
        item: UIKitMessageNotificationRowModel,
        isRegularWidth: Bool,
        onTapAvatar: @escaping () -> Void
    ) {
        let hPad = isRegularWidth ? AppSpacing.xl : AppSpacing.l
        columnLeading.constant = hPad
        columnTrailing.constant = -hPad
        columnFullWidth.constant = -2 * hPad
        dividerLeading.constant = item.hasAvatarSlot ? 54 : 0

        isRowInteractive = item.isInteractive
        contentView.backgroundColor = .clear
        columnContainer.alpha = 1.0

        avatarView.isHidden = !item.hasAvatarSlot
        if item.hasAvatarSlot {
            avatarView.configure(
                urlString: item.avatarURL,
                fallbackIcon: item.fallbackIcon,
                fallbackTint: item.fallbackTint,
                onTap: item.avatarUID != nil ? onTapAvatar : nil
            )
        } else {
            avatarView.cancelLoad()
        }

        titleLabel.font = UIKitFeedFont.font(
            for: .messageTitle,
            weight: .semibold,
            traitCollection: traitCollection
        )
        titleLabel.text = item.title

        timeLabel.font = UIKitFeedFont.font(
            for: .messageMeta,
            traitCollection: traitCollection
        )
        timeLabel.text = item.timeText
        timeLabel.isHidden = (item.timeText ?? "").isEmpty

        if let body = item.bodyText, !body.isEmpty {
            bodyLabel.isHidden = false
            bodyLabel.font = UIKitFeedFont.font(
                for: .messageBody,
                traitCollection: traitCollection
            )
            bodyLabel.textColor = item.bodyIsSecondary ? .secondaryLabel : .label
            bodyLabel.numberOfLines = item.bodyLineLimit
            bodyLabel.text = body
        } else {
            bodyLabel.isHidden = true
        }

        if let quote = item.quoteText, !quote.isEmpty {
            quoteContainer.isHidden = false
            quoteLabel.font = UIKitFeedFont.font(
                for: .messageMeta,
                traitCollection: traitCollection
            )
            quoteLabel.text = quote
        } else {
            quoteContainer.isHidden = true
        }

        if let action = item.actionLabel, !action.isEmpty {
            actionRow.isHidden = false
            actionLabel.font = UIKitFeedFont.font(
                for: .messageMeta,
                traitCollection: traitCollection
            )
            actionLabel.text = action
        } else {
            actionRow.isHidden = true
        }
    }
}

@MainActor
private final class MessageNotificationFooterView: UIView {
    private let stack = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let errorTitle = UILabel()
    private let errorDetail = UILabel()
    private let retryButton = UIButton(type: .system)
    private let moreButton = UIButton(type: .system)

    private var onLoadMore: (() -> Void)?
    private var onRetry: (() -> Void)?
    private(set) var hasVisibleContent = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        spinner.hidesWhenStopped = true

        errorTitle.text = String(localized: "Load Failed")
        errorTitle.textColor = .label
        errorTitle.textAlignment = .center

        errorDetail.textColor = .secondaryLabel
        errorDetail.textAlignment = .center
        errorDetail.numberOfLines = 0

        var retryCfg = UIButton.Configuration.filled()
        retryCfg.cornerStyle = .capsule
        retryCfg.baseBackgroundColor = .biliAccent
        retryCfg.baseForegroundColor = .white
        retryCfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20)
        let retryFont = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
        retryCfg.attributedTitle = AttributedString(String(localized: "Retry"), attributes: AttributeContainer([.font: retryFont]))
        retryButton.configuration = retryCfg
        retryButton.addTarget(self, action: #selector(handleRetry), for: .touchUpInside)

        var moreCfg = UIButton.Configuration.gray()
        moreCfg.cornerStyle = .capsule
        moreCfg.baseBackgroundColor = .tertiarySystemFill
        moreCfg.baseForegroundColor = .secondaryLabel
        moreCfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16)
        let moreFont = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .medium)
        moreCfg.attributedTitle = AttributedString(String(localized: "More"), attributes: AttributeContainer([.font: moreFont]))
        moreButton.configuration = moreCfg
        moreButton.addTarget(self, action: #selector(handleLoadMore), for: .touchUpInside)

        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.addArrangedSubview(spinner)
        stack.addArrangedSubview(errorTitle)
        stack.addArrangedSubview(errorDetail)
        stack.addArrangedSubview(retryButton)
        stack.addArrangedSubview(moreButton)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        let retryMinHeight = retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        retryMinHeight.priority = UILayoutPriority(999)
        let moreMinHeight = moreButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        moreMinHeight.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            retryMinHeight,
            moreMinHeight,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        isLoading: Bool,
        failureMessage: String?,
        hasMore: Bool,
        isRegularWidth: Bool,
        onLoadMore: @escaping () -> Void,
        onRetry: @escaping () -> Void
    ) {
        self.onLoadMore = onLoadMore
        self.onRetry = onRetry

        errorTitle.font = UIKitFeedFont.font(
            for: .messageTitle,
            weight: .medium,
            traitCollection: traitCollection
        )
        errorDetail.font = UIKitFeedFont.font(
            for: .messageMeta,
            traitCollection: traitCollection
        )
        let moreFont = UIKitFeedFont.font(
            for: .controlLabel,
            weight: .medium,
            traitCollection: traitCollection
        )
        if var moreCfg = moreButton.configuration {
            moreCfg.attributedTitle = AttributedString(
                String(localized: "More"),
                attributes: AttributeContainer([.font: moreFont])
            )
            moreButton.configuration = moreCfg
        }

        if isLoading {
            spinner.startAnimating()
            errorTitle.isHidden = true
            errorDetail.isHidden = true
            retryButton.isHidden = true
            moreButton.isHidden = true
            hasVisibleContent = true
        } else if let failureMessage {
            spinner.stopAnimating()
            errorTitle.isHidden = false
            errorDetail.isHidden = failureMessage.isEmpty
            errorDetail.text = failureMessage
            retryButton.isHidden = false
            moreButton.isHidden = true
            hasVisibleContent = true
        } else if hasMore {
            spinner.stopAnimating()
            errorTitle.isHidden = true
            errorDetail.isHidden = true
            retryButton.isHidden = true
            moreButton.isHidden = false
            hasVisibleContent = true
        } else {
            spinner.stopAnimating()
            errorTitle.isHidden = true
            errorDetail.isHidden = true
            retryButton.isHidden = true
            moreButton.isHidden = true
            hasVisibleContent = false
        }
    }

    @objc private func handleLoadMore() {
        onLoadMore?()
    }

    @objc private func handleRetry() {
        onRetry?()
    }
}

@MainActor
private final class MessageNotificationOverlayView: UIView {
    private let stack = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private var onRetry: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        spinner.hidesWhenStopped = true
        iconView.tintColor = .secondaryLabel
        iconView.contentMode = .scaleAspectFit

        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center

        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .secondaryLabel
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 0

        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.baseBackgroundColor = .biliAccent
        cfg.baseForegroundColor = .white
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20)
        let retryFont = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
        cfg.attributedTitle = AttributedString(String(localized: "Retry"), attributes: AttributeContainer([.font: retryFont]))
        retryButton.configuration = cfg
        retryButton.addTarget(self, action: #selector(handleRetry), for: .touchUpInside)

        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 10
        stack.addArrangedSubview(spinner)
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(detailLabel)
        stack.addArrangedSubview(retryButton)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        let centerY = stack.centerYAnchor.constraint(equalTo: safeAreaLayoutGuide.centerYAnchor)
        centerY.priority = UILayoutPriority(999)
        let retryMinHeight = retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        retryMinHeight.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.centerXAnchor),
            centerY,
            stack.topAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -24),
            retryMinHeight,
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configureLoading() {
        spinner.startAnimating()
        iconView.isHidden = true
        titleLabel.isHidden = true
        detailLabel.isHidden = true
        retryButton.isHidden = true
    }

    func configureFailure(message: String?, onRetry: @escaping () -> Void) {
        self.onRetry = onRetry
        spinner.stopAnimating()
        iconView.isHidden = false
        iconView.image = UIImage(
            systemName: "exclamationmark.triangle",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .regular)
        )
        titleLabel.isHidden = false
        titleLabel.text = String(localized: "Load Failed")
        detailLabel.isHidden = (message ?? "").isEmpty
        detailLabel.text = message
        retryButton.isHidden = false
    }

    func configureEmpty(title: String, icon: String) {
        spinner.stopAnimating()
        iconView.isHidden = false
        iconView.image = UIImage(
            systemName: icon,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .regular)
        )
        titleLabel.isHidden = false
        titleLabel.text = title
        detailLabel.isHidden = true
        retryButton.isHidden = true
    }

    @objc private func handleRetry() {
        onRetry?()
    }
}
