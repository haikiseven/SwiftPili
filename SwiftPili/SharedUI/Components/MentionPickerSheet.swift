import Kingfisher
import UIKit

/// Pure UIKit inline `@mention` tray embedded directly at the top of `CommentComposerPanelView`.
/// Keeps `textView` first responder and the system keyboard open at all times — zero modal sheet,
/// zero focus loss, zero keyboard dismiss/reopen cycle.
@MainActor
final class CommentMentionTrayView: UIView, UITableViewDataSource, UITableViewDelegate {
    private static let pageSize = 30
    private static let maximumPage = 6
    private static let rowHeight: CGFloat = 50
    private static let maxVisibleRows: CGFloat = 3
    private static let tableVerticalPadding: CGFloat = 4
    private static let compactStateHeight: CGFloat = 48

    var isCurrent: (() -> Bool)?
    var onPick: ((String) -> Void)?
    var onClose: (() -> Void)?
    var onLayoutChange: (() -> Void)?

    private let headerView = UIView()
    private let atBadge = UIImageView()
    private let titleLabel = UILabel()
    private let headerSpinner = UIActivityIndicatorView(style: .medium)
    private let closeButton = UIButton(type: .system)
    private let closeCircle = UIView()
    private let closeIcon = UIImageView()

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyBar = UIStackView()
    private let emptySpinner = UIActivityIndicatorView(style: .medium)
    private let emptyLabel = UILabel()
    private let retryButton = UIButton(type: .system)
    private let bottomDivider = UIView()

    private var bodyHeightConstraint: NSLayoutConstraint!

    private var account: CommentEditingPickerReceipt?
    private var followings: [FollowingResult.FollowingItem] = []
    private var activeQuery: String?
    private var nextPage = 1
    private var hasMore = true
    private var hasLoaded = false
    private var loadError: String?
    private var isLoading = false
    private var loadGeneration: UInt64 = 0
    private var searchDebounceTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        backgroundColor = .clear
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        searchDebounceTask?.cancel()
        loadTask?.cancel()
    }

    private var lifetimeIsCurrent: Bool {
        guard let account else { return false }
        let revision = AccountManager.shared.identityRevision
        let mid = AuthManager.shared.dedeUserID.flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
        return account.identityRevision == revision && account.mid == mid && (isCurrent?() ?? true)
    }

    // MARK: - Public API

    func open(account: CommentEditingPickerReceipt, query: String) {
        let accountChanged = self.account?.mid != account.mid
            || self.account?.identityRevision != account.identityRevision
        if accountChanged {
            followings = []
            activeQuery = nil
            hasLoaded = false
        }
        self.account = account
        isHidden = false
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        updateTitle(for: trimmed)
        if accountChanged || activeQuery != trimmed || !hasLoaded {
            scheduleSearch(trimmed, immediate: activeQuery == nil || trimmed.isEmpty)
        } else {
            searchDebounceTask?.cancel()
            searchDebounceTask = nil
            updatePresentationState(animated: false)
        }
    }

    func updateQuery(_ query: String) {
        guard !isHidden, account != nil else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        updateTitle(for: trimmed)
        if activeQuery == trimmed {
            if searchDebounceTask != nil {
                searchDebounceTask?.cancel()
                searchDebounceTask = nil
                updatePresentationState(animated: false)
            }
            return
        }
        scheduleSearch(trimmed, immediate: trimmed.isEmpty)
    }

    func close() {
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
        headerSpinner.stopAnimating()
        emptySpinner.stopAnimating()
        isHidden = true
    }

    // MARK: - Setup

    private func setupViews() {
        // Header bar (34pt compact)
        headerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerView)

        atBadge.image = UIImage(
            systemName: "at",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        )
        atBadge.tintColor = .biliAccent
        atBadge.setContentHuggingPriority(.required, for: .horizontal)
        atBadge.translatesAutoresizingMaskIntoConstraints = false
        headerView.addSubview(atBadge)

        let titleFont = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .systemFont(ofSize: 13, weight: .medium)
        )
        titleLabel.font = titleFont
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = .secondaryLabel
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerView.addSubview(titleLabel)

        headerSpinner.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)
        headerSpinner.hidesWhenStopped = true
        headerSpinner.translatesAutoresizingMaskIntoConstraints = false
        headerView.addSubview(headerSpinner)

        // Tactile circular close pill (24pt visual inside 36pt hit target)
        closeCircle.backgroundColor = .tertiarySystemFill
        closeCircle.layer.cornerRadius = 12
        closeCircle.isUserInteractionEnabled = false
        closeCircle.translatesAutoresizingMaskIntoConstraints = false

        closeIcon.image = UIImage(
            systemName: "xmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)
        )
        closeIcon.tintColor = .secondaryLabel
        closeIcon.isUserInteractionEnabled = false
        closeIcon.translatesAutoresizingMaskIntoConstraints = false

        closeButton.accessibilityLabel = String(localized: "Close")
        closeButton.addAction(UIAction { [weak self] _ in
            self?.onClose?()
        }, for: .touchUpInside)
        closeButton.addSubview(closeCircle)
        closeCircle.addSubview(closeIcon)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        headerView.addSubview(closeButton)

        // Borderless, smooth-scrolling user list
        tableView.backgroundColor = .clear
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = Self.rowHeight
        tableView.separatorStyle = .none
        tableView.keyboardDismissMode = .none
        tableView.showsVerticalScrollIndicator = false
        tableView.contentInset = UIEdgeInsets(
            top: Self.tableVerticalPadding,
            left: 0,
            bottom: Self.tableVerticalPadding,
            right: 0
        )
        tableView.register(MentionTrayUserCell.self, forCellReuseIdentifier: MentionTrayUserCell.reuseIdentifier)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tableView)

        // Compact single-line feedback bar (loading / empty / error)
        emptyBar.axis = .horizontal
        emptyBar.alignment = .center
        emptyBar.spacing = AppSpacing.s
        emptyBar.isHidden = true
        emptyBar.translatesAutoresizingMaskIntoConstraints = false

        emptySpinner.transform = CGAffineTransform(scaleX: 0.85, y: 0.85)
        emptySpinner.hidesWhenStopped = true

        emptyLabel.font = .preferredFont(forTextStyle: .footnote)
        emptyLabel.adjustsFontForContentSizeCategory = true
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.lineBreakMode = .byTruncatingTail

        var retryConfig = UIButton.Configuration.tinted()
        retryConfig.title = String(localized: "Retry")
        retryConfig.cornerStyle = .capsule
        retryConfig.buttonSize = .mini
        retryConfig.baseForegroundColor = .biliAccent
        retryConfig.baseBackgroundColor = .biliAccent
        retryButton.configuration = retryConfig
        retryButton.addAction(UIAction { [weak self] _ in
            self?.loadNextPage(replacingExisting: self?.followings.isEmpty == true)
        }, for: .touchUpInside)

        [emptySpinner, emptyLabel, retryButton].forEach(emptyBar.addArrangedSubview)
        addSubview(emptyBar)

        bottomDivider.backgroundColor = UIColor.separator.withAlphaComponent(0.28)
        bottomDivider.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bottomDivider)

        bodyHeightConstraint = tableView.heightAnchor.constraint(equalToConstant: Self.compactStateHeight)
        bodyHeightConstraint.priority = .defaultHigh
        let bodyMinHeight = tableView.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.compactStateHeight)
        bodyMinHeight.priority = UILayoutPriority(900)
        let headerHeight = headerView.heightAnchor.constraint(equalToConstant: 34)
        headerHeight.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            headerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerHeight,

            atBadge.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: AppSpacing.l),
            atBadge.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: atBadge.trailingAnchor, constant: 5),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            headerSpinner.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            headerSpinner.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -6),
            headerSpinner.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            closeButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -AppSpacing.s),
            closeButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 36),
            closeButton.heightAnchor.constraint(equalToConstant: 36),

            closeCircle.centerXAnchor.constraint(equalTo: closeButton.centerXAnchor),
            closeCircle.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            closeCircle.widthAnchor.constraint(equalToConstant: 24),
            closeCircle.heightAnchor.constraint(equalToConstant: 24),

            closeIcon.centerXAnchor.constraint(equalTo: closeCircle.centerXAnchor),
            closeIcon.centerYAnchor.constraint(equalTo: closeCircle.centerYAnchor),

            tableView.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: trailingAnchor),
            bodyHeightConstraint,
            bodyMinHeight,

            emptyBar.centerXAnchor.constraint(equalTo: tableView.centerXAnchor),
            emptyBar.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),
            emptyBar.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: AppSpacing.l),
            emptyBar.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -AppSpacing.l),

            bottomDivider.topAnchor.constraint(equalTo: tableView.bottomAnchor, constant: 2),
            bottomDivider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: AppSpacing.l),
            bottomDivider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -AppSpacing.l),
            bottomDivider.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomDivider.heightAnchor.constraint(equalToConstant: AppStroke.hairlineWidth),
        ])
    }

    private func updateTitle(for query: String) {
        atBadge.tintColor = .biliAccent
        if query.isEmpty {
            titleLabel.text = String(localized: "Mention")
            titleLabel.textColor = .secondaryLabel
        } else {
            titleLabel.text = query
            titleLabel.textColor = .label
        }
    }

    // MARK: - Search & Pagination

    private func scheduleSearch(_ query: String, immediate: Bool) {
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
        if immediate {
            resetAndLoad(query: query)
            return
        }
        headerSpinner.startAnimating()
        searchDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self, !self.isHidden else { return }
            self.searchDebounceTask = nil
            self.resetAndLoad(query: query)
        }
    }

    private func resetAndLoad(query: String) {
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
        loadError = nil
        activeQuery = query
        nextPage = 1
        hasMore = true
        hasLoaded = false
        loadNextPage(replacingExisting: true)
    }

    private func loadNextPage(replacingExisting: Bool) {
        guard !isLoading, hasMore, lifetimeIsCurrent, let mid = account?.mid, let queryToLoad = activeQuery else {
            updatePresentationState(animated: true)
            return
        }
        guard nextPage <= Self.maximumPage else {
            hasMore = false
            updatePresentationState(animated: true)
            return
        }

        let pageToLoad = nextPage
        isLoading = true
        loadError = nil
        updatePresentationState(animated: false)

        loadGeneration &+= 1
        let generation = loadGeneration
        loadTask = Task { [weak self] in
            defer {
                if let self, self.loadGeneration == generation {
                    self.isLoading = false
                    self.loadTask = nil
                    self.updatePresentationState(animated: true)
                }
            }
            do {
                let result: FollowingResult
                if queryToLoad.isEmpty {
                    result = try await UserAPI.getFollowing(mid: mid, pn: pageToLoad, ps: Self.pageSize)
                } else {
                    result = try await UserAPI.searchFollowings(
                        mid: mid,
                        name: queryToLoad,
                        pn: pageToLoad,
                        ps: Self.pageSize
                    )
                }
                guard let self, !Task.isCancelled, self.loadGeneration == generation, !self.isHidden,
                      self.lifetimeIsCurrent, self.activeQuery == queryToLoad else { return }
                let incoming = result.list ?? []
                if replacingExisting || pageToLoad == 1 {
                    var seen = Set<Int>()
                    self.followings = incoming.filter { seen.insert($0.mid).inserted }
                    if !self.followings.isEmpty {
                        self.tableView.setContentOffset(CGPoint(x: 0, y: -Self.tableVerticalPadding), animated: false)
                    }
                } else {
                    var seen = Set(self.followings.map(\.mid))
                    let unique = incoming.filter { seen.insert($0.mid).inserted }
                    self.followings.append(contentsOf: unique)
                }
                self.hasLoaded = true
                self.nextPage = pageToLoad + 1
                let totalAllowsMore = result.total.map { pageToLoad * Self.pageSize < $0 }
                    ?? (incoming.count == Self.pageSize)
                self.hasMore = !incoming.isEmpty && totalAllowsMore && self.nextPage <= Self.maximumPage
                self.tableView.reloadData()
            } catch {
                guard let self, !Task.isCancelled, self.loadGeneration == generation, !self.isHidden,
                      self.lifetimeIsCurrent, self.activeQuery == queryToLoad else { return }
                if !(error is CancellationError), (error as? BiliError)?.isCancellation != true {
                    self.loadError = error.localizedDescription
                }
            }
        }
    }

    private func updatePresentationState(animated: Bool) {
        let showsRows = !followings.isEmpty
        if isLoading && showsRows {
            headerSpinner.startAnimating()
        } else {
            headerSpinner.stopAnimating()
        }

        if account?.mid == nil {
            emptyBar.isHidden = false
            emptySpinner.stopAnimating()
            emptyLabel.text = String(localized: "Could not identify the current account.")
            emptyLabel.isHidden = false
            retryButton.isHidden = true
            tableView.alpha = 0
        } else if !showsRows, isLoading {
            emptyBar.isHidden = false
            emptySpinner.startAnimating()
            emptyLabel.text = String(localized: "Loading...")
            emptyLabel.isHidden = false
            retryButton.isHidden = true
            tableView.alpha = 0
        } else if !showsRows, let loadError {
            emptyBar.isHidden = false
            emptySpinner.stopAnimating()
            emptyLabel.text = loadError
            emptyLabel.isHidden = false
            retryButton.isHidden = false
            tableView.alpha = 0
        } else if !showsRows, hasLoaded {
            emptyBar.isHidden = false
            emptySpinner.stopAnimating()
            emptyLabel.text = (activeQuery?.isEmpty ?? true)
                ? String(localized: "You are not following anyone yet.")
                : String(localized: "No matching people you follow")
            emptyLabel.isHidden = false
            retryButton.isHidden = true
            tableView.alpha = 0
        } else {
            emptyBar.isHidden = true
            emptySpinner.stopAnimating()
            tableView.alpha = 1
        }

        let desiredHeight: CGFloat
        if showsRows {
            let visibleCount = min(CGFloat(followings.count), Self.maxVisibleRows)
            desiredHeight = ceil(visibleCount * Self.rowHeight + Self.tableVerticalPadding * 2)
        } else {
            desiredHeight = Self.compactStateHeight
        }

        if abs(bodyHeightConstraint.constant - desiredHeight) > 0.5 {
            bodyHeightConstraint.constant = desiredHeight
            if animated {
                onLayoutChange?()
            }
        }
    }

    // MARK: - UITableViewDataSource & Delegate

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        followings.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: MentionTrayUserCell.reuseIdentifier,
            for: indexPath
        ) as? MentionTrayUserCell,
              followings.indices.contains(indexPath.row) else {
            return UITableViewCell()
        }
        cell.configure(user: followings[indexPath.row])
        return cell
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if indexPath.row >= followings.count - 3, hasMore, !isLoading, loadError == nil {
            loadNextPage(replacingExisting: false)
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard lifetimeIsCurrent, followings.indices.contains(indexPath.row) else { return }
        onPick?(followings[indexPath.row].uname)
    }
}

// MARK: - Tray Cell

@MainActor
private final class MentionTrayUserCell: UITableViewCell {
    static let reuseIdentifier = "CommentMentionTrayUserCell"

    private let pillBackground = UIView()
    private let avatarView = UIImageView()
    private let nameLabel = UILabel()
    private let bioLabel = UILabel()
    private let insertIcon = UIImageView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none

        pillBackground.backgroundColor = .clear
        pillBackground.layer.cornerRadius = 12
        pillBackground.layer.cornerCurve = .continuous
        pillBackground.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(pillBackground)

        avatarView.contentMode = .scaleAspectFill
        avatarView.clipsToBounds = true
        avatarView.layer.cornerRadius = 17
        avatarView.layer.borderWidth = AppStroke.hairlineWidth
        avatarView.layer.borderColor = UIColor.separator.withAlphaComponent(0.35).cgColor
        avatarView.backgroundColor = .secondarySystemFill
        avatarView.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .systemFont(ofSize: 15, weight: .medium)
        )
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = .label
        nameLabel.lineBreakMode = .byTruncatingTail

        bioLabel.font = .preferredFont(forTextStyle: .caption1)
        bioLabel.adjustsFontForContentSizeCategory = true
        bioLabel.textColor = .secondaryLabel
        bioLabel.lineBreakMode = .byTruncatingTail

        let textStack = UIStackView(arrangedSubviews: [nameLabel, bioLabel])
        textStack.axis = .vertical
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false

        insertIcon.image = UIImage(
            systemName: "arrow.up.left",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        )
        insertIcon.tintColor = .tertiaryLabel
        insertIcon.setContentHuggingPriority(.required, for: .horizontal)
        insertIcon.translatesAutoresizingMaskIntoConstraints = false

        pillBackground.addSubview(avatarView)
        pillBackground.addSubview(textStack)
        pillBackground.addSubview(insertIcon)

        NSLayoutConstraint.activate([
            pillBackground.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
            pillBackground.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
            pillBackground.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
            pillBackground.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),

            avatarView.leadingAnchor.constraint(equalTo: pillBackground.leadingAnchor, constant: 8),
            avatarView.centerYAnchor.constraint(equalTo: pillBackground.centerYAnchor),
            avatarView.widthAnchor.constraint(equalToConstant: 34),
            avatarView.heightAnchor.constraint(equalToConstant: 34),

            textStack.leadingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 10),
            textStack.trailingAnchor.constraint(equalTo: insertIcon.leadingAnchor, constant: -8),
            textStack.centerYAnchor.constraint(equalTo: pillBackground.centerYAnchor),

            insertIcon.trailingAnchor.constraint(equalTo: pillBackground.trailingAnchor, constant: -10),
            insertIcon.centerYAnchor.constraint(equalTo: pillBackground.centerYAnchor),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.avatarView.layer.borderColor = UIColor.separator.withAlphaComponent(0.35).resolvedColor(with: self.traitCollection).cgColor
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        let targetColor = highlighted ? UIColor.label.withAlphaComponent(0.08) : .clear
        if animated {
            UIView.animate(withDuration: 0.14) {
                self.pillBackground.backgroundColor = targetColor
            }
        } else {
            pillBackground.backgroundColor = targetColor
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatarView.kf.cancelDownloadTask()
        avatarView.image = nil
        nameLabel.text = nil
        bioLabel.text = nil
        pillBackground.backgroundColor = .clear
    }

    func configure(user: FollowingResult.FollowingItem) {
        nameLabel.text = user.uname
        let bio = user.sign?.trimmingCharacters(in: .whitespacesAndNewlines)
        bioLabel.text = bio
        bioLabel.isHidden = bio?.isEmpty ?? true

        if let url = URL(string: user.face.httpsURL) {
            let scale = max(1, traitCollection.displayScale)
            avatarView.kf.setImage(
                with: url,
                options: [
                    .processor(DownsamplingImageProcessor(size: CGSize(width: 34, height: 34))),
                    .scaleFactor(scale),
                    .backgroundDecode,
                ]
            )
        }
    }
}
