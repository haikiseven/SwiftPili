import UIKit

extension HomeFeedMargins {
	@MainActor
	func searchGroup(width: CGFloat, count: Int, height: CGFloat, rtl: Bool) -> NSCollectionLayoutGroup {
		let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(height))
		let items = (0..<count).map { index in
			let column = homeColumn(width: width, count: count, item: index, rtl: rtl)
			let item = NSCollectionLayoutItem(layoutSize: .init(
				widthDimension: .absolute(column), heightDimension: .uniformAcrossSiblings(estimate: height)))
			if index < count - 1 {
				let gap = index == count / 2 - 1 ? spacing : AppSpacing.column
				item.edgeSpacing = .init(leading: nil, top: nil, trailing: .fixed(gap), bottom: nil)
			}
			return item
		}
		return .horizontal(layoutSize: size, subitems: items)
	}
}

// MARK: - 1. Pure UIKit Search Idle View (History + Trending Hot Words)

struct UIKitSearchHotWord: Equatable {
	let id: String
	let keyword: String
	let displayTitle: String
}

@MainActor
final class SearchIdleCollectionViewController: UIViewController,
	UICollectionViewDataSource, UICollectionViewDelegate
{
	private enum Section: Int {
		case history = 0
		case trending = 1
	}

	private var collectionView: UICollectionView!
	private var historyKeywords: [String] = []
	private var hotWords: [UIKitSearchHotWord] = []
	private var onSelectKeyword: ((String) -> Void)?
	private var onClearHistory: (() -> Void)?
	private var lastLayoutWidth: CGFloat = 0
	private var desiredBottomSafeAreaInset: CGFloat = 0
	private var hasRenderedOnce = false
	private let topFade = ScrollTopFade()

	func setTopFadeEnabled(_ enabled: Bool) {
		topFade.setEnabled(enabled)
	}

	func tearDown() {
		topFade.tearDown()
	}

	func setScrollsToTop(_ enabled: Bool) {
		collectionView?.scrollsToTop = enabled
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.trackDivisionLayout()
		view.backgroundColor = .clear

		collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
		collectionView.backgroundColor = .clear
		collectionView.alwaysBounceVertical = true
		collectionView.keyboardDismissMode = .interactive
		collectionView.clipsToBounds = true
		collectionView.registerUnavailableCell()
		collectionView.dataSource = self
		collectionView.delegate = self
		collectionView.translatesAutoresizingMaskIntoConstraints = false

		collectionView.register(
			SearchHistoryFlowCell.self,
			forCellWithReuseIdentifier: SearchHistoryFlowCell.reuseIdentifier
		)
		collectionView.register(
			SearchTrendingWordCell.self,
			forCellWithReuseIdentifier: SearchTrendingWordCell.reuseIdentifier
		)
		collectionView.register(
			SearchIdleSectionHeaderView.self,
			forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
			withReuseIdentifier: SearchIdleSectionHeaderView.reuseIdentifier
		)

		view.addSubview(collectionView)
		NSLayoutConstraint.activate([
			collectionView.topAnchor.constraint(equalTo: view.topAnchor),
			collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])
		setContentScrollView(collectionView, for: .bottom)
		topFade.attach(to: view, scrollView: collectionView)

		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
		]) { (self: Self, _) in
			self.collectionView.collectionViewLayout.invalidateLayout()
			self.collectionView.reloadData()
		}
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
			self.topFade.updateColor()
		}
	}

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		syncAdditionalSafeAreaInsets()
	}

	private var margins = HomeFeedMargins(width: 0, division: nil)

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		topFade.layout()
		syncAdditionalSafeAreaInsets()
		let width = collectionView.safeAreaLayoutGuide.layoutFrame.width
		let inset = FeedColumnPolicy.feedMargin(for: width, divided: collectionView.activeVerticalDivision != nil)
		let next = HomeFeedMargins(in: collectionView, width: width - 2 * inset, inset: inset)
		if width > 1, abs(width - lastLayoutWidth) > 0.5 || next != margins {
			margins = next
			lastLayoutWidth = width
			UIView.performWithoutAnimation {
				collectionView.collectionViewLayout.invalidateLayout()
			}
		}
	}

	private func syncAdditionalSafeAreaInsets() {
		guard isViewLoaded else { return }
		let desiredAdditional = CollectionBottomInset.additional(
			required: desiredBottomSafeAreaInset, safeArea: view.safeAreaInsets.bottom, applied: additionalSafeAreaInsets.bottom
		)
		if abs(additionalSafeAreaInsets.bottom - desiredAdditional) > 0.5 {
			additionalSafeAreaInsets.bottom = desiredAdditional
		}
	}

	func update(
		historyKeywords: [String],
		hotWords: [UIKitSearchHotWord],
		bottomSafeAreaInset: CGFloat,
		onSelectKeyword: @escaping (String) -> Void,
		onClearHistory: @escaping () -> Void
	) {
		loadViewIfNeeded()
		self.desiredBottomSafeAreaInset = max(0, bottomSafeAreaInset)
		syncAdditionalSafeAreaInsets()
		self.onSelectKeyword = onSelectKeyword
		self.onClearHistory = onClearHistory

		let historyChanged = self.historyKeywords != historyKeywords
		let hotWordsChanged = self.hotWords != hotWords
		guard historyChanged || hotWordsChanged || !hasRenderedOnce else { return }

		let shouldAnimate = hasRenderedOnce && !UIAccessibility.isReduceMotionEnabled
		self.historyKeywords = historyKeywords
		self.hotWords = hotWords
		hasRenderedOnce = true

		if shouldAnimate {
			let transition = CATransition()
			transition.type = .fade
			transition.duration = 0.18
			transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
			collectionView.layer.add(transition, forKey: "idleDataFade")
		}

		UIView.performWithoutAnimation {
			collectionView.reloadData()
		}
	}

	static func trendingColumns(width: CGFloat, divided: Bool, accessibility: Bool) -> Int {
		if width < 320 { return 1 }
		if divided { return 2 }
		if accessibility { return 1 }
		return 2
	}

	private func horizontalMargin(for containerWidth: CGFloat) -> CGFloat {
		let divided = collectionView.activeVerticalDivision != nil
		let inset = FeedColumnPolicy.feedMargin(for: containerWidth, divided: divided)
		guard !divided else { return inset }
		return max(inset, (containerWidth - ReadableWidth.feed) / 2)
	}

	private func makeLayout() -> UICollectionViewCompositionalLayout {
		UICollectionViewCompositionalLayout { [weak self] sectionIndex, env in
			guard let self, let section = Section(rawValue: sectionIndex) else { return nil }
			let containerWidth = max(1, env.container.effectiveContentSize.width)
			let hMargin = self.horizontalMargin(for: containerWidth)
			let availableWidth = max(1, containerWidth - hMargin * 2)

			switch section {
			case .history:
				guard !self.historyKeywords.isEmpty else {
					let emptySize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(0.01))
					let emptyItem = NSCollectionLayoutItem(layoutSize: emptySize)
					return NSCollectionLayoutSection(group: .vertical(layoutSize: emptySize, subitems: [emptyItem]))
				}
				// Deterministic exact height prevents any frame-1 collapse or overlap with Trending.
				let exactHeight = SearchKeywordFlowView.measureHeight(
					keywords: self.historyKeywords,
					maxWidth: availableWidth,
					traitCollection: env.traitCollection
				)
				let itemSize = NSCollectionLayoutSize(
					widthDimension: .fractionalWidth(1.0),
					heightDimension: .absolute(max(SearchKeywordFlowView.minPillHeight, exactHeight))
				)
				let item = NSCollectionLayoutItem(layoutSize: itemSize)
				let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
				let layoutSection = NSCollectionLayoutSection(group: group)
				layoutSection.contentInsets = NSDirectionalEdgeInsets(
					top: AppSpacing.xs,
					leading: hMargin,
					bottom: AppSpacing.l,
					trailing: hMargin
				)
				let headerSize = NSCollectionLayoutSize(
					widthDimension: .fractionalWidth(1.0),
					heightDimension: .estimated(40)
				)
				layoutSection.boundarySupplementaryItems = [
					NSCollectionLayoutBoundarySupplementaryItem(
						layoutSize: headerSize,
						elementKind: UICollectionView.elementKindSectionHeader,
						alignment: .top
					)
				]
				return layoutSection

			case .trending:
				guard !self.hotWords.isEmpty else {
					let emptySize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(0.01))
					let emptyItem = NSCollectionLayoutItem(layoutSize: emptySize)
					return NSCollectionLayoutSection(group: .vertical(layoutSize: emptySize, subitems: [emptyItem]))
				}
				let count = Self.trendingColumns(width: margins.contentWidth(availableWidth), divided: margins.divided,
					accessibility: env.traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
				let itemSize = NSCollectionLayoutSize(
					widthDimension: .fractionalWidth(1.0 / CGFloat(count)),
					heightDimension: .uniformAcrossSiblings(estimate: 38)
				)
				let item = NSCollectionLayoutItem(layoutSize: itemSize)
				let groupSize = NSCollectionLayoutSize(
					widthDimension: .fractionalWidth(1.0),
					heightDimension: .estimated(38)
				)
				let rtl = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
				let group = margins.divided
					? margins.searchGroup(width: availableWidth, count: count, height: 38, rtl: rtl)
					: NSCollectionLayoutGroup.horizontal(
					layoutSize: groupSize,
					repeatingSubitem: item,
					count: count
				)
				if !margins.divided { group.interItemSpacing = .fixed(margins.spacing) }
				let layoutSection = NSCollectionLayoutSection(group: group)
				layoutSection.interGroupSpacing = AppSpacing.xs
				layoutSection.contentInsets = NSDirectionalEdgeInsets(
					top: AppSpacing.xs,
					leading: hMargin + (margins.divided ? 0 : (rtl ? margins.right : margins.left)),
					bottom: AppSpacing.m,
					trailing: hMargin + (margins.divided ? 0 : (rtl ? margins.left : margins.right))
				)
				let trendingTopInset: CGFloat = self.historyKeywords.isEmpty ? AppSpacing.s : 0
				let headerSize = NSCollectionLayoutSize(
					widthDimension: .fractionalWidth(1.0),
					heightDimension: .estimated(28 + trendingTopInset)
				)
				layoutSection.boundarySupplementaryItems = [
					NSCollectionLayoutBoundarySupplementaryItem(
						layoutSize: headerSize,
						elementKind: UICollectionView.elementKindSectionHeader,
						alignment: .top
					)
				]
				return layoutSection
			}
		}
	}

	func numberOfSections(in collectionView: UICollectionView) -> Int {
		2
	}

	func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
		guard let sec = Section(rawValue: section) else { return 0 }
		switch sec {
		case .history: return historyKeywords.isEmpty ? 0 : 1
		case .trending: return hotWords.count
		}
	}

	func collectionView(
		_ collectionView: UICollectionView,
		cellForItemAt indexPath: IndexPath
	) -> UICollectionViewCell {
		guard let sec = Section(rawValue: indexPath.section) else { return collectionView.dequeueUnavailableCell(at: indexPath) }
		switch sec {
		case .history:
			let dequeued = collectionView.dequeueReusableCell(
				withReuseIdentifier: SearchHistoryFlowCell.reuseIdentifier,
				for: indexPath
			)
			guard let cell = dequeued as? SearchHistoryFlowCell else { return dequeued }
			cell.configure(keywords: historyKeywords) { [weak self] keyword in
				self?.onSelectKeyword?(keyword)
			}
			return cell

		case .trending:
			guard hotWords.indices.contains(indexPath.item) else {
				return collectionView.dequeueUnavailableCell(at: indexPath)
			}
			let dequeued = collectionView.dequeueReusableCell(
				withReuseIdentifier: SearchTrendingWordCell.reuseIdentifier,
				for: indexPath
			)
			guard let cell = dequeued as? SearchTrendingWordCell else { return dequeued }
			cell.configure(rank: indexPath.item + 1, title: hotWords[indexPath.item].displayTitle)
			return cell
		}
	}

	func collectionView(
		_ collectionView: UICollectionView,
		viewForSupplementaryElementOfKind kind: String,
		at indexPath: IndexPath
	) -> UICollectionReusableView {
		let dequeued = collectionView.dequeueReusableSupplementaryView(
			ofKind: kind, withReuseIdentifier: SearchIdleSectionHeaderView.reuseIdentifier, for: indexPath
		)
		guard let header = dequeued as? SearchIdleSectionHeaderView,
			  let sec = Section(rawValue: indexPath.section) else { return dequeued }
		switch sec {
		case .history:
			header.configureHistory { [weak self] in self?.onClearHistory?() }
		case .trending:
			header.configureTrending(topInset: historyKeywords.isEmpty ? AppSpacing.s : 0)
		}
		return header
	}

	func scrollViewDidScroll(_ scrollView: UIScrollView) {
		topFade.updateOpacity(for: scrollView)
	}

	func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
		guard indexPath.section == Section.trending.rawValue,
			  indexPath.item < hotWords.count else { return }
		onSelectKeyword?(hotWords[indexPath.item].keyword)
	}
}

// MARK: - 2. Pure UIKit Live Search Suggestions Table View

@MainActor
final class SearchSuggestionsTableViewController: UIViewController,
	UITableViewDataSource, UITableViewDelegate
{
	private let tableView = UITableView(frame: .zero, style: .plain)
	private var tableLeading: NSLayoutConstraint!
	private var tableTrailing: NSLayoutConstraint!
	private var desiredBottomSafeAreaInset: CGFloat = 0

	private var suggestions: [SearchSuggestion] = []
	private var onSelectSuggestion: ((SearchSuggestion) -> Void)?
	private var onFillSuggestion: ((SearchSuggestion) -> Void)?
	private let topFade = ScrollTopFade()

	func setTopFadeEnabled(_ enabled: Bool) {
		topFade.setEnabled(enabled)
	}

	func tearDown() {
		topFade.tearDown()
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.trackDivisionLayout()
		view.backgroundColor = .clear

		tableView.backgroundColor = .clear
		tableView.separatorStyle = .none
		tableView.keyboardDismissMode = .interactive
		tableView.scrollsToTop = false
		tableView.rowHeight = UITableView.automaticDimension
		tableView.estimatedRowHeight = 46
		tableView.contentInset = UIEdgeInsets(top: 4, left: 0, bottom: 12, right: 0)
		tableView.dataSource = self
		tableView.delegate = self
		tableView.translatesAutoresizingMaskIntoConstraints = false
		tableView.register(
			SearchSuggestionTableCell.self,
			forCellReuseIdentifier: SearchSuggestionTableCell.reuseIdentifier
		)

		view.addSubview(tableView)
		tableLeading = tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor)
		tableTrailing = tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
		NSLayoutConstraint.activate([
			tableView.topAnchor.constraint(equalTo: view.topAnchor),
			tableLeading,
			tableTrailing,
			tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
		])
		setContentScrollView(tableView, for: .bottom)
		topFade.attach(to: view, scrollView: tableView)

		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
		]) { (self: Self, _) in
			self.tableView.reloadData()
		}
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
			self.topFade.updateColor()
		}
	}

	override func viewSafeAreaInsetsDidChange() {
		super.viewSafeAreaInsetsDidChange()
		syncAdditionalSafeAreaInsets()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		topFade.layout()
		syncAdditionalSafeAreaInsets()
		let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
		let column = SearchPageController.searchColumn(in: view.bounds, division: view.activeVerticalDivision, rtl: rtl)
		let left = column.minX - view.bounds.minX
		let right = view.bounds.maxX - column.maxX
		let leading = rtl ? right : left
		let trailing = rtl ? left : right
		if tableLeading.constant != leading || tableTrailing.constant != -trailing {
			tableLeading.constant = leading
			tableTrailing.constant = -trailing
		}
	}

	private func syncAdditionalSafeAreaInsets() {
		guard isViewLoaded else { return }
		let desiredAdditional = CollectionBottomInset.additional(
			required: desiredBottomSafeAreaInset, safeArea: view.safeAreaInsets.bottom, applied: additionalSafeAreaInsets.bottom
		)
		if abs(additionalSafeAreaInsets.bottom - desiredAdditional) > 0.5 {
			additionalSafeAreaInsets.bottom = desiredAdditional
		}
	}

	func update(
		suggestions: [SearchSuggestion],
		isVisible: Bool,
		bottomSafeAreaInset: CGFloat,
		onSelectSuggestion: @escaping (SearchSuggestion) -> Void,
		onFillSuggestion: @escaping (SearchSuggestion) -> Void
	) {
		loadViewIfNeeded()
		self.desiredBottomSafeAreaInset = max(0, bottomSafeAreaInset)
		syncAdditionalSafeAreaInsets()
		self.onSelectSuggestion = onSelectSuggestion
		self.onFillSuggestion = onFillSuggestion

		tableView.scrollsToTop = isVisible
		// Never cross-fade two sets of text while the user is typing.
		guard self.suggestions != suggestions else { return }
		let old = self.suggestions
		let sameResults = old.elementsEqual(suggestions, by: { $0.id == $1.id })
		let loadedCount = tableView.numberOfRows(inSection: 0)
		UIView.performWithoutAnimation {
			if !sameResults {
				let top = -tableView.adjustedContentInset.top
				if abs(tableView.contentOffset.y - top) > 0.5 {
					tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: top), animated: false)
				}
			}
			self.suggestions = suggestions
			if old.count == suggestions.count, loadedCount == old.count {
				let paths = suggestions.indices.compactMap { old[$0] == suggestions[$0] ? nil : IndexPath(row: $0, section: 0) }
				tableView.reconfigureRows(at: paths)
			} else {
				tableView.reloadData()
			}
		}
	}

	func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		suggestions.count
	}

	func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		guard indexPath.row < suggestions.count,
			  let cell = tableView.dequeueReusableCell(
				  withIdentifier: SearchSuggestionTableCell.reuseIdentifier,
				  for: indexPath
			  ) as? SearchSuggestionTableCell else {
			return UITableViewCell()
		}
		let suggestion = suggestions[indexPath.row]
		cell.configure(
			suggestion: suggestion,
			showsDivider: indexPath.row < suggestions.count - 1,
			onFill: { [weak self] in self?.onFillSuggestion?(suggestion) }
		)
		return cell
	}

	func scrollViewDidScroll(_ scrollView: UIScrollView) {
		topFade.updateOpacity(for: scrollView)
	}

	func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		tableView.deselectRow(at: indexPath, animated: true)
		guard indexPath.row < suggestions.count else { return }
		onSelectSuggestion?(suggestions[indexPath.row])
	}
}

// MARK: - Supporting Pure-UIKit Cells & Headers

@MainActor
private final class SearchIdleSectionHeaderView: UICollectionReusableView {
	static let reuseIdentifier = "SearchIdleSectionHeaderView"

	private let stack = UIStackView()
	private let iconView = UIImageView()
	private let titleLabel = UILabel()
	private let clearButton = UIButton(type: .system)
	private var topConstraint: NSLayoutConstraint!
	private var onClear: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear

		iconView.image = UIImage(
			systemName: "flame.fill",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .subheadline)
		)
		iconView.tintColor = .systemOrange
		iconView.setContentHuggingPriority(.required, for: .horizontal)

		titleLabel.textColor = .label
		let spacer = UIView()
		spacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)

		clearButton.setImage(
			UIImage(
				systemName: "trash",
				withConfiguration: UIImage.SymbolConfiguration(textStyle: .subheadline)
			),
			for: .normal
		)
		clearButton.tintColor = .secondaryLabel
		clearButton.accessibilityLabel = String(localized: "Clear")
		clearButton.addTarget(self, action: #selector(handleClear), for: .touchUpInside)
		clearButton.addAction(UIAction { [weak clearButton] _ in
			guard let clearButton else { return }
			if UIAccessibility.isReduceMotionEnabled {
				clearButton.alpha = 0.65
				return
			}
			UIView.animate(
				withDuration: 0.08,
				delay: 0,
				options: [.beginFromCurrentState, .allowUserInteraction]
			) {
				clearButton.transform = CGAffineTransform(scaleX: 0.90, y: 0.90)
				clearButton.alpha = 0.72
			}
		}, for: [.touchDown, .touchDragEnter])
		clearButton.addAction(UIAction { [weak clearButton] _ in
			guard let clearButton else { return }
			if UIAccessibility.isReduceMotionEnabled {
				clearButton.alpha = 1.0
				return
			}
			UIView.animate(
				withDuration: 0.2,
				delay: 0,
				usingSpringWithDamping: 0.8,
				initialSpringVelocity: 0.3,
				options: [.beginFromCurrentState, .allowUserInteraction]
			) {
				clearButton.transform = .identity
				clearButton.alpha = 1.0
			}
		}, for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
		clearButton.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			clearButton.widthAnchor.constraint(equalToConstant: 44),
			clearButton.heightAnchor.constraint(equalToConstant: 36),
		])

		stack.axis = .horizontal
		stack.alignment = .center
		stack.spacing = 6
		stack.addArrangedSubview(iconView)
		stack.addArrangedSubview(titleLabel)
		stack.addArrangedSubview(spacer)
		stack.addArrangedSubview(clearButton)
		stack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(stack)

		topConstraint = stack.topAnchor.constraint(equalTo: topAnchor, constant: AppSpacing.s)
		NSLayoutConstraint.activate([
			topConstraint,
			stack.bottomAnchor.constraint(equalTo: bottomAnchor),
			stack.leadingAnchor.constraint(equalTo: leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: trailingAnchor),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		onClear = nil
		clearButton.transform = .identity
		clearButton.alpha = 1.0
	}

	func configureHistory(onClear: @escaping () -> Void) {
		self.onClear = onClear
		topConstraint.constant = AppSpacing.s
		iconView.isHidden = true
		clearButton.isHidden = false
		titleLabel.font = UIKitFeedFont.font(for: .sectionTitle, weight: .semibold, traitCollection: traitCollection)
		titleLabel.text = String(localized: "History")
	}

	func configureTrending(topInset: CGFloat) {
		self.onClear = nil
		topConstraint.constant = topInset
		iconView.isHidden = false
		clearButton.isHidden = true
		titleLabel.font = UIKitFeedFont.font(for: .sectionTitle, weight: .semibold, traitCollection: traitCollection)
		titleLabel.text = String(localized: "Trending")
	}

	@objc private func handleClear() {
		onClear?()
	}
}

@MainActor
private final class SearchHistoryFlowCell: UICollectionViewCell {
	static let reuseIdentifier = "SearchHistoryFlowCell"

	private let flowView = SearchKeywordFlowView()

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		clipsToBounds = true
		contentView.clipsToBounds = true

		flowView.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(flowView)
		NSLayoutConstraint.activate([
			flowView.topAnchor.constraint(equalTo: contentView.topAnchor),
			flowView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			flowView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			flowView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	func configure(keywords: [String], onSelect: @escaping (String) -> Void) {
		flowView.configure(keywords: keywords, onSelect: onSelect)
	}
}

@MainActor
final class SearchKeywordFlowView: UIView {
	private struct TraitSignature: Equatable {
		let fontPointSize: CGFloat
		let contentSizeCategory: UIContentSizeCategory
		let horizontalSizeClass: UIUserInterfaceSizeClass
	}

	private static let horizontalPadding: CGFloat = AppSpacing.m
	private static let verticalPadding: CGFloat = AppSpacing.tight
	private static let spacing: CGFloat = AppSpacing.s
	static let minPillHeight: CGFloat = 34

	private var buttons: [UIButton] = []
	private var keywords: [String] = []
	private var lastTraitSignature: TraitSignature?
	private var onSelect: ((String) -> Void)?

	/// Deterministic flow measurement shared by `UICollectionViewCompositionalLayout` and `layoutSubviews()`.
	static func measureLayout(
		keywords: [String],
		maxWidth: CGFloat,
		traitCollection: UITraitCollection
	) -> (frames: [CGRect], totalHeight: CGFloat) {
		guard !keywords.isEmpty, maxWidth > 1 else { return ([], 0) }
		let font = UIKitFeedFont.font(for: .messageTitle, traitCollection: traitCollection)
		let textHeight = ceil(font.lineHeight)
		let pillHeight = max(minPillHeight, textHeight + verticalPadding * 2)

		var frames: [CGRect] = []
		frames.reserveCapacity(keywords.count)
		var x: CGFloat = 0
		var y: CGFloat = 0

		for keyword in keywords {
			let textWidth = ceil((keyword as NSString).size(withAttributes: [.font: font]).width)
			let w = min(maxWidth, max(minPillHeight, textWidth + horizontalPadding * 2 + 2))
			if x > 0, x + w > maxWidth {
				x = 0
				y += pillHeight + spacing
			}
			frames.append(CGRect(x: x, y: y, width: w, height: pillHeight))
			x += w + spacing
		}
		return (frames, y + pillHeight)
	}

	static func measureHeight(
		keywords: [String],
		maxWidth: CGFloat,
		traitCollection: UITraitCollection
	) -> CGFloat {
		measureLayout(keywords: keywords, maxWidth: maxWidth, traitCollection: traitCollection).totalHeight
	}

	func configure(keywords: [String], onSelect: @escaping (String) -> Void) {
		self.onSelect = onSelect
		let font = UIKitFeedFont.font(for: .messageTitle, traitCollection: traitCollection)
		let signature = TraitSignature(
			fontPointSize: font.pointSize,
			contentSizeCategory: traitCollection.preferredContentSizeCategory,
			horizontalSizeClass: traitCollection.horizontalSizeClass
		)

		if self.keywords == keywords, !buttons.isEmpty {
			if lastTraitSignature != signature {
				lastTraitSignature = signature
				for button in buttons {
					button.titleLabel?.font = font
				}
				setNeedsLayout()
			}
			return
		}
		self.keywords = keywords
		self.lastTraitSignature = signature

		buttons.forEach { $0.removeFromSuperview() }
		buttons.removeAll(keepingCapacity: true)

		for keyword in keywords {
			let button = SearchHistoryPillButton(title: keyword, font: font)
			button.addAction(UIAction { [weak self] _ in
				self?.onSelect?(keyword)
			}, for: .touchUpInside)
			addSubview(button)
			buttons.append(button)
		}
		setNeedsLayout()
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let maxWidth = bounds.width
		guard maxWidth > 1, !keywords.isEmpty else { return }
		let font = UIKitFeedFont.font(for: .messageTitle, traitCollection: traitCollection)
		let signature = TraitSignature(
			fontPointSize: font.pointSize,
			contentSizeCategory: traitCollection.preferredContentSizeCategory,
			horizontalSizeClass: traitCollection.horizontalSizeClass
		)
		if lastTraitSignature != signature {
			lastTraitSignature = signature
			for button in buttons {
				button.titleLabel?.font = font
			}
		}
		let measured = Self.measureLayout(
			keywords: keywords,
			maxWidth: maxWidth,
			traitCollection: traitCollection
		)
		for (button, frame) in zip(buttons, measured.frames) {
			button.frame = frame
			button.layer.cornerRadius = frame.height * 0.5
		}
	}
}

@MainActor
private final class SearchHistoryPillButton: UIButton {
	init(title: String, font: UIFont) {
		super.init(frame: .zero)
		backgroundColor = .quaternarySystemFill
		layer.cornerCurve = .continuous
		clipsToBounds = true
		setTitle(title, for: .normal)
		setTitleColor(.label, for: .normal)
		titleLabel?.font = font
		titleLabel?.lineBreakMode = .byTruncatingTail
		titleLabel?.numberOfLines = 1
		titleLabel?.textAlignment = .center
		contentHorizontalAlignment = .center
		accessibilityLabel = title
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func titleRect(forContentRect contentRect: CGRect) -> CGRect {
		contentRect.insetBy(dx: 12, dy: 0)
	}

	override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
		let dy = min(0, (bounds.height - 44) * 0.5)
		return bounds.insetBy(dx: -2, dy: dy).contains(point)
	}

	override var isHighlighted: Bool {
		didSet {
			guard !UIAccessibility.isReduceMotionEnabled else {
				alpha = isHighlighted ? 0.72 : 1.0
				return
			}
			UIView.animate(
				withDuration: isHighlighted ? 0.08 : 0.2,
				delay: 0,
				usingSpringWithDamping: 0.82,
				initialSpringVelocity: 0.3,
				options: [.beginFromCurrentState, .allowUserInteraction]
			) {
				self.transform = self.isHighlighted
					? CGAffineTransform(scaleX: 0.95, y: 0.95)
					: .identity
				self.alpha = self.isHighlighted ? 0.76 : 1.0
			}
		}
	}
}

@MainActor
private final class SearchTrendingWordCell: UICollectionViewCell {
	static let reuseIdentifier = "SearchTrendingWordCell"

	private let rankLabel = UILabel()
	private lazy var rankWidth = rankLabel.widthAnchor.constraint(equalToConstant: 18)
	private let titleLabel = UILabel()

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = .clear
		contentView.backgroundColor = .clear

		rankLabel.textAlignment = .natural
		rankLabel.translatesAutoresizingMaskIntoConstraints = false
		rankWidth.isActive = true
		rankLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

		titleLabel.textColor = .label
		titleLabel.numberOfLines = 1
		titleLabel.lineBreakMode = .byTruncatingTail
		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)

		let row = UIStackView(arrangedSubviews: [rankLabel, titleLabel])
		row.axis = .horizontal
		row.alignment = .center
		row.spacing = 8
		row.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(row)

		NSLayoutConstraint.activate([
			contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 38),
			row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5),
			row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5),
			row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
		])
	}

	override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
		let dy = min(0, (bounds.height - 44) * 0.5)
		return bounds.insetBy(dx: 0, dy: dy).contains(point)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		transform = .identity
		alpha = 1.0
		contentView.transform = .identity
		contentView.alpha = 1.0
		contentView.backgroundColor = .clear
	}

	override var isHighlighted: Bool {
		didSet {
			guard !UIAccessibility.isReduceMotionEnabled else {
				contentView.alpha = isHighlighted ? 0.6 : 1.0
				return
			}
			UIView.animate(
				withDuration: isHighlighted ? 0.08 : 0.18,
				delay: 0,
				usingSpringWithDamping: 0.85,
				initialSpringVelocity: 0,
				options: [.beginFromCurrentState, .allowUserInteraction]
			) {
				self.contentView.transform = self.isHighlighted
					? CGAffineTransform(scaleX: 0.98, y: 0.98)
					: .identity
				self.contentView.alpha = self.isHighlighted ? 0.65 : 1.0
			}
		}
	}

	func configure(rank: Int, title: String) {
		let traits = traitCollection
		rankLabel.font = UIKitFeedFont.font(
			for: .messageMeta,
			weight: .bold,
			monospacedDigit: true,
			traitCollection: traits
		)
		rankLabel.textColor = rank <= 3 ? .systemOrange : .secondaryLabel
		rankLabel.text = "\(rank)"
		rankWidth.constant = max(18, ceil(("88" as NSString).size(withAttributes: [.font: rankLabel.font!]).width))

		titleLabel.numberOfLines = traits.preferredContentSizeCategory.isAccessibilityCategory ? 0 : 2
		titleLabel.font = DeviceCapability.isExpandedRegularCanvas(for: traits)
			? .preferredFont(forTextStyle: .body, compatibleWith: traits)
			: UIKitFeedFont.font(for: .messageTitle, traitCollection: traits)
		titleLabel.text = title
	}
}

@MainActor
private final class SearchSuggestionTableCell: UITableViewCell {
	static let reuseIdentifier = "SearchSuggestionTableCell"

	private let iconView = UIImageView()
	private let titleLabel = UILabel()
	private let fillButton = UIButton(type: .system)
	private let divider = UIView()
	private var onFill: (() -> Void)?

	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		backgroundColor = .clear
		contentView.backgroundColor = .clear
		selectionStyle = .none

		iconView.image = UIImage(
			systemName: "magnifyingglass",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .subheadline)
		)
		iconView.tintColor = .secondaryLabel
		iconView.setContentHuggingPriority(.required, for: .horizontal)
		iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

		titleLabel.numberOfLines = 1
		titleLabel.lineBreakMode = .byTruncatingTail
		titleLabel.adjustsFontForContentSizeCategory = true
		titleLabel.setContentCompressionResistancePriority(.required, for: .vertical)

		fillButton.setImage(
			UIImage(
				systemName: "arrow.up.left",
				withConfiguration: UIImage.SymbolConfiguration(textStyle: .subheadline)
			),
			for: .normal
		)
		fillButton.tintColor = .secondaryLabel
		fillButton.accessibilityLabel = String(localized: "Fill search term")
		fillButton.addTarget(self, action: #selector(handleFill), for: .touchUpInside)
		fillButton.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			fillButton.widthAnchor.constraint(equalToConstant: 44),
			fillButton.heightAnchor.constraint(equalToConstant: 44),
		])

		let row = UIStackView(arrangedSubviews: [iconView, titleLabel, fillButton])
		row.axis = .horizontal
		row.alignment = .center
		row.spacing = 12
		row.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(row)

		divider.backgroundColor = AppDivider.standard.color
		divider.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(divider)

		NSLayoutConstraint.activate([
			row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 1),
			row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -1),
			row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
			row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),
			row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

			AppDivider.constraint(for: divider),
			divider.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 44),
			divider.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			divider.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func prepareForReuse() {
		super.prepareForReuse()
		onFill = nil
		transform = .identity
		alpha = 1.0
		contentView.transform = .identity
		contentView.alpha = 1.0
		contentView.backgroundColor = .clear
	}

	override func setHighlighted(_ highlighted: Bool, animated: Bool) {
		super.setHighlighted(highlighted, animated: animated)
		let targetBg: UIColor = highlighted ? .quaternarySystemFill : .clear
		if animated && !UIAccessibility.isReduceMotionEnabled {
			UIView.animate(withDuration: 0.14) {
				self.contentView.backgroundColor = targetBg
			}
		} else {
			contentView.backgroundColor = targetBg
		}
	}

	func configure(suggestion: SearchSuggestion, showsDivider: Bool, onFill: @escaping () -> Void) {
		self.onFill = onFill
		let regularFont = UIKitFeedFont.font(for: .messageTitle, weight: .regular, traitCollection: traitCollection)
		let semiboldFont = UIKitFeedFont.font(for: .messageTitle, weight: .semibold, traitCollection: traitCollection)
		let attributed = NSMutableAttributedString()
		for segment in suggestion.segments {
			attributed.append(
				NSAttributedString(
					string: segment.text,
					attributes: [
						.font: segment.isHighlighted ? semiboldFont : regularFont,
						.foregroundColor: segment.isHighlighted ? UIColor.biliAccent : UIColor.label,
					]
				)
			)
		}
		let accessible = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		titleLabel.numberOfLines = accessible ? 0 : 1
		titleLabel.lineBreakMode = accessible ? .byWordWrapping : .byTruncatingTail
		titleLabel.attributedText = attributed
		divider.isHidden = !showsDivider
	}

	@objc private func handleFill() {
		onFill?()
	}
}
