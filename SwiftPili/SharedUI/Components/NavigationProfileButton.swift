import UIKit

@MainActor
final class NativeSidebarProfile {
	enum Action: Equatable {
		case space(Int), accounts, settings
	}

	private weak var tabs: UITabBarController?
	private var binding: Binding?
	private var movingAvatar: UIImageView?
	private var transitionID = 0

	func update(on tabs: UITabBarController, perform: ((Action) -> Void)? = nil, selectMine: @escaping () -> Void) {
		if self.tabs !== tabs { detach() }
		self.tabs = tabs
		let binding = self.binding ?? Binding()
		self.binding = binding
		binding.selectMine = selectMine
		binding.perform = perform
		if !binding.observer.isObserving {
			binding.observe()
		}
		if (tabs.sidebar.headerContentConfiguration as? Header)?.binding !== binding {
			tabs.sidebar.headerContentConfiguration = Header(binding: binding)
		}
	}

	func install(on owner: UIViewController) {
		guard let tabs, let binding else { return }
		let item = owner.navigationItem
		guard item.leftBarButtonItems?.contains(where: { $0.customView is NavigationProfileButton }) != true else { return }
		let button = NavigationProfileButton(.top)
		button.accessibilityIdentifier = "sidebar.profile.top"
		button.navigationOwner = owner
		binding.buttons.add(button)
		binding.configure(button)
		button.alpha = tabs.sidebar.isHidden ? 1 : 0
		let avatar = UIBarButtonItem(customView: button)
		if #available(iOS 26.0, *) {
			avatar.hidesSharedBackground = true
			avatar.sharesBackground = false
		}
		item.leftBarButtonItems = [avatar] + (item.leftBarButtonItems ?? [])
	}

	func detach() {
		guard let binding else { return }
		finishTransition()
		binding.observer.stop()
		binding.selectMine = nil
		binding.perform = nil
		for button in binding.buttons.allObjects {
			button.navigationOwner?.navigationItem.leftBarButtonItems?.removeAll { $0.customView === button }
			button.reset()
		}
		if (tabs?.sidebar.headerContentConfiguration as? Header)?.binding === binding {
			tabs?.sidebar.headerContentConfiguration = nil
		}
		self.binding = nil
		tabs = nil
	}

	private struct Identity: Equatable {
		var name = String(localized: "Log In")
		var url: String?
		var mid: Int?
	}

	@MainActor
	private final class Binding {
		let buttons = NSHashTable<NavigationProfileButton>.weakObjects()
		let observer = ObservationBinder<Identity>()
		var identity = Identity()
		var selectMine: (() -> Void)?
		var perform: ((Action) -> Void)?

		func observe() {
			observer.start(derive: {
				guard let account = AccountManager.shared.activeAccount, AuthManager.shared.isLoggedIn else {
					return Identity()
				}
				return Identity(name: account.name.isEmpty ? String(localized: "Mine") : account.name,
								url: account.avatarURL, mid: Int(account.mid))
			}, apply: { [weak self] identity, _ in
				guard let self else { return }
				self.identity = identity
				for button in buttons.allObjects { configure(button) }
			})
		}

		func configure(_ button: NavigationProfileButton) {
			button.configure(title: identity.name, url: identity.url) { [weak self] in self?.selectMine?() }
			button.menu = identity.mid.map { mid in
				NativeSidebarProfile.menu(mid: mid) { [weak self] action in
					guard self?.identity.mid == mid else { return }
					self?.perform?(action)
				}
			}
		}
	}

	static func menu(mid: Int, perform: @escaping (Action) -> Void) -> UIMenu {
		UIMenu(children: [
			UIAction(title: String(localized: "Personal Space"), image: UIImage(systemName: "person.crop.square")) { _ in
				perform(.space(mid))
			},
			UIAction(title: String(localized: "Switch Account"), image: UIImage(systemName: "person.2")) { _ in
				perform(.accounts)
			},
			UIAction(title: String(localized: "Settings"), image: UIImage(systemName: "gearshape")) { _ in
				perform(.settings)
			},
		])
	}

	func transition(sidebar: UITabBarController.Sidebar, animator: UITabBarController.Sidebar.Animating) {
		guard let binding, let host = tabs?.viewIfLoaded else { return }
		finishTransition()
		let id = transitionID
		let closing = sidebar.isHidden
		let top = binding.buttons.allObjects.first { $0.placement == .top && $0.window != nil }
		let header = binding.buttons.allObjects.first { $0.placement == .sidebar && $0.window != nil }
		let source = closing ? header : top
		let start = source?.avatarFrame(in: host)
		let image = source?.avatar.image
		animator.addAnimations { [weak self, weak host] in
			guard let self, let host, transitionID == id else { return }
			let buttons = binding.buttons.allObjects
			let destination = buttons.first { $0.placement == (closing ? .top : .sidebar) && $0.window != nil }
			for button in buttons where button.placement == .top {
				button.alpha = closing ? 1 : 0
			}
			guard !AppMotionPreferences.current.reducesGeometry,
				  let start, let end = destination?.avatarFrame(in: host), let image,
				  host.bounds.contains(start), host.bounds.contains(end) else { return }
			let copy = UIImageView(image: image)
			UIView.performWithoutAnimation {
				copy.contentMode = .scaleAspectFill
				copy.clipsToBounds = true
				copy.tintColor = source?.avatar.tintColor
				copy.frame = start
				copy.layer.cornerRadius = start.width / 2
				host.addSubview(copy)
				source?.avatar.isHidden = true
				destination?.avatar.isHidden = true
			}
			movingAvatar = copy
			copy.center = CGPoint(x: end.midX, y: end.midY)
			copy.transform = CGAffineTransform(scaleX: end.width / start.width, y: end.height / start.height)
		}
		animator.addCompletion { [weak self] in
			guard let self, transitionID == id else { return }
			finishTransition()
			for button in binding.buttons.allObjects where button.placement == .top {
				button.alpha = sidebar.isHidden ? 1 : 0
			}
		}
	}

	private func finishTransition() {
		transitionID &+= 1
		movingAvatar?.removeFromSuperview()
		movingAvatar = nil
		for button in binding?.buttons.allObjects ?? [] { button.avatar.isHidden = false }
	}

	private struct Header: UIContentConfiguration {
		weak var binding: Binding?

		@MainActor func makeContentView() -> UIView & UIContentView { Content(self) }
		nonisolated func updated(for state: any UIConfigurationState) -> Self { self }
	}

	private final class Content: UIStackView, UIContentView {
		private let button = NavigationProfileButton(.sidebar)
		private var header: Header

		var configuration: any UIContentConfiguration {
			get { header }
			set {
				guard let next = newValue as? Header else { return }
				header.binding?.buttons.remove(button)
				header = next
				applyHeader()
			}
		}

		init(_ header: Header) {
			self.header = header
			super.init(frame: .zero)
			button.accessibilityIdentifier = "sidebar.profile.header"
			addArrangedSubview(button)
			applyHeader()
		}

		@available(*, unavailable)
		required init(coder: NSCoder) { fatalError() }

		private func applyHeader() {
			guard let binding = header.binding else { button.reset(); return }
			binding.buttons.add(button)
			binding.configure(button)
		}
	}
}

final class NavigationProfileButton: UIButton {
	enum Placement { case sidebar, top, chat }
	fileprivate weak var navigationOwner: UIViewController?
	fileprivate let placement: Placement
	fileprivate let avatar = UIImageView()
	private let name = UILabel()
	private var source: String?
	private var request: UIKitCoverPipeline.CoverRequest?
	private var loadGeneration: UInt64 = 0
	private var onTap: (() -> Void)?
	private var diameter: CGFloat {
		switch placement {
		case .sidebar: 56
		case .top: 32
		case .chat: 30
		}
	}

	fileprivate func avatarFrame(in view: UIView) -> CGRect? {
		guard window != nil, window === view.window, !avatar.bounds.isEmpty else { return nil }
		return avatar.convert(avatar.bounds, to: view)
	}

	init(_ placement: Placement) {
		self.placement = placement
		super.init(frame: .zero)
		accessibilityTraits.insert(.button)
		avatar.clipsToBounds = true
		avatar.layer.cornerRadius = diameter / 2
		avatar.isAccessibilityElement = false
		addSubview(avatar)
		if placement == .sidebar {
			name.lineBreakMode = .byTruncatingTail
			name.isAccessibilityElement = false
			addSubview(name)
			updateFont()
		}
		addTarget(self, action: #selector(open), for: .touchUpInside)
		registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self,
								 UITraitPreferredContentSizeCategory.self, UITraitLayoutDirection.self]) {
			(button: NavigationProfileButton, _) in
			button.updateFont()
			button.updateAvatar()
			button.setNeedsLayout()
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(title: String, url: String?, onTap: @escaping () -> Void) {
		self.onTap = onTap
		source = url?.trimmingCharacters(in: .whitespacesAndNewlines)
		name.text = title
		accessibilityLabel = title
		isEnabled = true
		updateAvatar()
		invalidateIntrinsicContentSize()
		setNeedsLayout()
	}

	@objc private func open() { onTap?() }

	private func updateFont() {
		guard placement == .sidebar else { return }
		name.font = UIKitFeedFont.systemFont(textStyle: .title3, weight: .semibold, traitCollection: traitCollection)
		invalidateIntrinsicContentSize()
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		updateAvatar()
	}

	private func updateAvatar() {
		// Both sidebar sizes share the same image during the transition.
		let size = placement == .chat ? diameter : 56
		let next = UIKitCoverPipeline.avatarRequest(urlString: source, pointSize: size,
													scale: traitCollection.displayScale)
		let remote = next.url != nil
		avatar.layer.borderWidth = remote ? 0.5 : 0
		avatar.layer.borderColor = UIColor.label.withAlphaComponent(placement == .sidebar ? 0.17 : 0.1)
			.resolvedColor(with: traitCollection).cgColor
		avatar.backgroundColor = remote ? .secondarySystemBackground : .clear
		guard request != next || window == nil else { return }
		if request != nil {
			loadGeneration &+= 1
			UIKitCoverPipeline.cancel(on: avatar, activeRequest: &request)
		}
		avatar.tintColor = placement == .chat ? nil : .secondaryLabel
		let fallback = UIImage(systemName: placement == .chat ? "person.circle.fill" : "person.crop.circle.fill")
		guard window != nil, remote else {
			avatar.contentMode = .scaleAspectFit
			avatar.image = fallback
			return
		}
		loadGeneration &+= 1
		let generation = loadGeneration
		UIKitCoverPipeline.apply(to: avatar, request: next, activeRequest: &request, setsDefaultBackground: false) {
			[weak self] state in
			guard case .failed = state, let self, self.loadGeneration == generation else { return }
			self.avatar.image = fallback
			self.avatar.contentMode = .scaleAspectFit
		}
	}

	func reset() {
		onTap = nil
		menu = nil
		isEnabled = false
		source = nil
		accessibilityLabel = nil
		name.text = nil
		updateAvatar()
	}

	override var intrinsicContentSize: CGSize {
		if placement != .sidebar { return CGSize(width: 44, height: 44) }
		return CGSize(width: diameter + 12 + name.intrinsicContentSize.width,
					  height: max(diameter, ceil(name.font.lineHeight)) + 16)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		if placement != .sidebar {
			let size: CGFloat = placement == .chat && source?.isEmpty != false ? 22 : diameter
			avatar.frame = CGRect(x: bounds.midX - size / 2, y: bounds.midY - size / 2, width: size, height: size)
			return
		}
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		avatar.frame = CGRect(x: rtl ? bounds.width - diameter : 0, y: bounds.midY - diameter / 2,
							  width: diameter, height: diameter)
		name.frame = CGRect(x: rtl ? 0 : diameter + 12, y: 0,
							width: max(0, bounds.width - diameter - 12), height: bounds.height)
	}
}
