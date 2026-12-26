import UIKit

@MainActor
final class UIKitDynamicActionBarView: UIView {
	private let topSeparator = UIView()
	private let stack = UIStackView()
	private let repostButton = ContentActionButton(type: .custom)
	private let commentButton = ContentActionButton(type: .custom)
	private let likeButton = ContentActionButton(type: .custom)

	private var item: DynamicFeedResult.DynamicItem?
	private weak var interactionStore: MomentInteractionStore?
	private weak var observedStore: MomentInteractionStore?
	private var likeObserverToken: UUID?
	private var fallbackLikeState: (liked: Bool, count: Int) = (false, 0)
	private var lastRenderedLike: (liked: Bool, count: Int)?
	private var lastButtonKeys: [ObjectIdentifier: RenderedButtonKey] = [:]
	private var onRepost: (() -> Void)?
	private var onComment: (() -> Void)?
	private var onLike: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private func setup() {
		backgroundColor = .clear

		topSeparator.translatesAutoresizingMaskIntoConstraints = false
		topSeparator.backgroundColor = AppDivider.subtle.color
		addSubview(topSeparator)

		stack.translatesAutoresizingMaskIntoConstraints = false
		stack.axis = .horizontal
		stack.spacing = 4
		stack.distribution = .fillEqually
		addSubview(stack)

		NSLayoutConstraint.activate([
			topSeparator.topAnchor.constraint(equalTo: topAnchor, constant: 2),
			topSeparator.leadingAnchor.constraint(equalTo: leadingAnchor),
			topSeparator.trailingAnchor.constraint(equalTo: trailingAnchor),
			AppDivider.constraint(for: topSeparator),
			stack.topAnchor.constraint(equalTo: topSeparator.bottomAnchor, constant: 2),
			stack.leadingAnchor.constraint(equalTo: leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: trailingAnchor),
			stack.bottomAnchor.constraint(equalTo: bottomAnchor),
		])

		for button in [repostButton, commentButton, likeButton] {
			button.translatesAutoresizingMaskIntoConstraints = false
			button.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
			stack.addArrangedSubview(button)
		}
		repostButton.addTarget(self, action: #selector(handleRepost), for: .touchUpInside)
		commentButton.addTarget(self, action: #selector(handleComment), for: .touchUpInside)
		likeButton.addTarget(self, action: #selector(handleLike), for: .touchUpInside)

		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitUserInterfaceStyle.self,
		]) { (self: UIKitDynamicActionBarView, _) in
			self.topSeparator.backgroundColor = AppDivider.subtle.color
			self.refreshAllButtons()
		}
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		if window == nil {
			detachLikeObserver()
		} else {
			attachLikeObserverIfNeeded()
			refreshLikeButton()
		}
	}

	func configure(
		item: DynamicFeedResult.DynamicItem,
		interactionStore: MomentInteractionStore?,
		fallbackLikeState: (liked: Bool, count: Int) = (false, 0),
		onRepost: (() -> Void)?,
		onComment: (() -> Void)?,
		onLike: (() -> Void)?
	) {
		if observedStore !== interactionStore {
			detachLikeObserver()
		}
		self.item = item
		self.interactionStore = interactionStore
		self.fallbackLikeState = fallbackLikeState
		self.onRepost = onRepost
		self.onComment = onComment
		self.onLike = onLike
		self.lastRenderedLike = nil

		refreshAllButtons()
		attachLikeObserverIfNeeded()
	}

	func prepareForReuse() {
		detachLikeObserver()
		item = nil
		interactionStore = nil
		lastRenderedLike = nil
		onRepost = nil
		onComment = nil
		onLike = nil
	}

	private func detachLikeObserver() {
		if let token = likeObserverToken {
			observedStore?.removeLikeObserver(token)
		}
		likeObserverToken = nil
		observedStore = nil
	}

	private func attachLikeObserverIfNeeded() {
		guard window != nil, let store = interactionStore, item != nil else {
			detachLikeObserver()
			return
		}
		if observedStore === store, likeObserverToken != nil { return }
		detachLikeObserver()
		observedStore = store
		likeObserverToken = store.addLikeObserver { [weak self] changedID in
			guard let self, self.item?.id == changedID else { return }
			self.refreshLikeButton()
		}
	}

	private struct ButtonAppearance: Equatable {
		let icon: String
		let title: String
		let count: Int
		let isActive: Bool
		let isEnabled: Bool
	}

	private struct RenderedButtonKey: Equatable {
		let appearance: ButtonAppearance
		let contentSizeCategory: UIContentSizeCategory
		let interfaceStyle: UIUserInterfaceStyle
		let themeKey: String
	}

	private func refreshAllButtons() {
		guard let item else { return }
		let stat = item.modules?.moduleStat
		configureButton(repostButton, appearance: .init(
			icon: ContentActionKind.repost.symbol(), title: ContentActionKind.repost.title,
			count: stat?.forward?.count ?? 0, isActive: false, isEnabled: onRepost != nil
		))
		configureButton(commentButton, appearance: .init(
			icon: "bubble.right", title: String(localized: "Comment"),
			count: stat?.comment?.count ?? 0, isActive: false, isEnabled: onComment != nil
		))
		refreshLikeButton()
	}

	private func refreshLikeButton() {
		guard let item else { return }
		let state = interactionStore?.likeState(for: item) ?? fallbackLikeState
		lastRenderedLike = state
		configureButton(likeButton, appearance: .init(
			icon: ContentActionKind.like.symbol(active: state.liked),
			title: ContentActionKind.like.title,
			count: state.count,
			isActive: state.liked,
			isEnabled: onLike != nil || interactionStore != nil
		))
	}

	private func configureButton(_ button: UIButton, appearance: ButtonAppearance) {
		let traits = traitCollection
		let store = AccentStore.shared
		let renderKey = RenderedButtonKey(
			appearance: appearance,
			contentSizeCategory: traits.preferredContentSizeCategory,
			interfaceStyle: traits.userInterfaceStyle,
			themeKey: "\(store.theme?.rawValue ?? ""):\(store.scope.rawValue)"
		)
		let buttonID = ObjectIdentifier(button)
		guard lastButtonKeys[buttonID] != renderKey else { return }
		lastButtonKeys[buttonID] = renderKey

		let accent = UIColor(store.semanticAccent)
		let foreground: UIColor = appearance.isActive
			? accent
			: UIColor.secondaryLabel.resolvedColor(with: traits)
		let font = UIKitFeedFont.systemFont(
			textStyle: .footnote, weight: appearance.isActive ? .semibold : .medium,
			monospacedDigit: true, traitCollection: traits
		)

		var config = UIButton.Configuration.plain()
		config.baseForegroundColor = foreground
		config.image = UIImage(systemName: appearance.icon)
		config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
			pointSize: 13.5,
			weight: appearance.isActive ? .semibold : .medium
		)
		config.imagePadding = ContentActionStyle.iconSpacing
		config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 6, bottom: 8, trailing: 6)
		let text = appearance.count >= 1 ? FormatUtils.viewCount(appearance.count) : appearance.title
		config.attributedTitle = AttributedString(
			text,
			attributes: AttributeContainer([.font: font, .foregroundColor: foreground])
		)
		button.configuration = config
		button.isEnabled = appearance.isEnabled
		button.accessibilityLabel = appearance.title
		button.accessibilityValue = FormatUtils.viewCount(appearance.count)
		if appearance.isActive {
			button.accessibilityTraits.insert(.selected)
		} else {
			button.accessibilityTraits.remove(.selected)
		}
	}

	@objc private func handleRepost() { onRepost?() }
	@objc private func handleComment() { onComment?() }

	@objc private func handleLike() {
		let wasLiked = lastRenderedLike?.liked ?? false
		if !wasLiked {
			UIImpactFeedbackGenerator(style: .light).impactOccurred()
		}
		if let onLike {
			onLike()
		} else if let item, let store = interactionStore {
			Task { @MainActor in await store.toggleLike(for: item) }
		}
	}
}
