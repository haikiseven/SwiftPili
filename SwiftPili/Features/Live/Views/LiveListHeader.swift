import UIKit

extension LiveSection {
	var parentID: Int? {
		if case .area(let parentID, _, _) = self { return parentID }
		return nil
	}
}

/// Soft trailing-edge fade rendered as an overlay gradient strip instead of `CALayer.mask`,
/// avoiding per-frame GPU offscreen passes while the underlying tab strip scrolls.
@MainActor
private final class TrailingEdgeFadeHost: UIView {
	private let edgeOverlay = CAGradientLayer()
	var fadesTrailingEdge = true {
		didSet {
			guard oldValue != fadesTrailingEdge else { return }
			edgeOverlay.isHidden = !fadesTrailingEdge
			if fadesTrailingEdge { setNeedsLayout() }
		}
	}

	override init(frame: CGRect) {
		super.init(frame: frame)
		edgeOverlay.startPoint = CGPoint(x: 0, y: 0.5)
		edgeOverlay.endPoint = CGPoint(x: 1, y: 0.5)
		layer.addSublayer(edgeOverlay)
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (host: TrailingEdgeFadeHost, _) in
			host.updateGradientColors()
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private func updateGradientColors() {
		let bg = UIColor.systemBackground.resolvedColor(with: traitCollection)
		let clear = bg.withAlphaComponent(0).cgColor
		let solid = bg.cgColor
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		if effectiveUserInterfaceLayoutDirection == .rightToLeft {
			edgeOverlay.colors = [solid, clear]
		} else {
			edgeOverlay.colors = [clear, solid]
		}
		CATransaction.commit()
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		if edgeOverlay.superlayer !== layer || layer.sublayers?.last !== edgeOverlay {
			layer.addSublayer(edgeOverlay)
		}
		let width = bounds.width
		guard fadesTrailingEdge, width > 0, bounds.height > 0 else {
			edgeOverlay.isHidden = true
			return
		}
		let fadeWidth = min(20, width * 0.18)
		let x: CGFloat = effectiveUserInterfaceLayoutDirection == .rightToLeft ? 0 : width - fadeWidth
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		edgeOverlay.isHidden = false
		edgeOverlay.frame = CGRect(x: x, y: 0, width: fadeWidth, height: bounds.height)
		CATransaction.commit()
		updateGradientColors()
	}
}

@MainActor
final class LiveListHeader: UIStackView {
	private let tabs = PillBarView<LiveSection>()
	private let tabsHost = TrailingEdgeFadeHost()
	private let paneSpacer = UIView()
	private lazy var tabWidth = tabsHost.widthAnchor.constraint(equalToConstant: 0)
	private let all = GlassCircleButton(type: .system)
	private let subArea = UIButton(type: .system)
	private let row = UIStackView()
	private lazy var height = tabsHost.heightAnchor.constraint(equalToConstant: 44)
	private var reduceTransparency = false
	private var showsInlineAreas = true
	var onSelect: ((LiveSection) -> Void)?
	var onShowAreas: (() -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		trackDivisionLayout()
		axis = .vertical
		spacing = 0
		isLayoutMarginsRelativeArrangement = true
		let inset = UIKitFeedLayoutMetrics.horizontalInset
		directionalLayoutMargins = .init(top: AppSpacing.xs, leading: inset, bottom: AppSpacing.xs, trailing: inset)
		tabs.translatesAutoresizingMaskIntoConstraints = false
		tabsHost.addSubview(tabs)
		NSLayoutConstraint.activate([
			tabs.leadingAnchor.constraint(equalTo: tabsHost.leadingAnchor),
			tabs.trailingAnchor.constraint(equalTo: tabsHost.trailingAnchor),
			tabs.topAnchor.constraint(equalTo: tabsHost.topAnchor),
			tabs.bottomAnchor.constraint(equalTo: tabsHost.bottomAnchor),
		])
		paneSpacer.isHidden = true
		let primary = UIStackView(arrangedSubviews: [tabsHost, paneSpacer, all])
		primary.spacing = AppSpacing.s
		primary.alignment = .center
		all.accessibilityIdentifier = "live.allAreas"
		all.accessibilityLabel = String(localized: "All Tags")
		all.addAction(UIAction { [weak self] _ in self?.onShowAreas?() }, for: .touchUpInside)
		let size = max(44, AppTopBarCircleButton.visualDiameter)
		let buttonWidth = all.widthAnchor.constraint(greaterThanOrEqualToConstant: size)
		buttonWidth.priority = UILayoutPriority(999)
		NSLayoutConstraint.activate([height, buttonWidth, all.heightAnchor.constraint(equalToConstant: size)])
		applyCompactAreasButtonStyle()
		addArrangedSubview(primary)
		subArea.showsMenuAsPrimaryAction = true
		subArea.accessibilityIdentifier = "live.subArea"
		let menuHeight = subArea.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
		menuHeight.priority = UILayoutPriority(999)
		menuHeight.isActive = true
		subArea.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
		subArea.contentHorizontalAlignment = .leading
		subArea.setContentHuggingPriority(.required, for: .horizontal)
		row.addArrangedSubview(subArea)
		row.addArrangedSubview(UIView())
		addArrangedSubview(row)
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (header: LiveListHeader, _) in
			if !header.tabWidth.isActive {
				header.applyCompactAreasButtonStyle()
			}
		}
	}

	required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func layoutSubviews() {
		setFeedMargins(FeedColumnPolicy.feedMargin(for: bounds.width, divided: activeVerticalDivision != nil))
		let panes = LiveFeedCollectionViewController.Panes(
			bounds: bounds, division: activeVerticalDivision,
			rtl: effectiveUserInterfaceLayoutDirection == .rightToLeft
		)
		if let panes {
			if tabWidth.constant != panes.leading { tabWidth.constant = panes.leading }
			if !tabWidth.isActive {
				paneSpacer.isHidden = false
				tabWidth.isActive = true
				all.showsBackdrop = false
				var cfg = UIButton.Configuration.tinted()
				cfg.image = UIImage(systemName: "square.grid.2x2")
				cfg.title = String(localized: "All Tags")
				cfg.imagePadding = 6
				cfg.cornerStyle = .capsule
				cfg.baseForegroundColor = .label
				cfg.baseBackgroundColor = .secondarySystemFill
				cfg.contentInsets = .init(top: 6, leading: 12, bottom: 6, trailing: 12)
				all.configuration = cfg
			}
		} else if tabWidth.isActive {
			tabWidth.isActive = false
			paneSpacer.isHidden = true
			all.showsBackdrop = true
			applyCompactAreasButtonStyle()
		}
		super.layoutSubviews()
	}

	private func applyCompactAreasButtonStyle() {
		all.showsBackdrop = true
		all.applyGlass(
			symbolName: "square.grid.2x2",
			tint: .label,
			reduceTransparency: reduceTransparency
		)
	}

	func configure(
		section: LiveSection,
		areas: [LiveParentArea],
		loggedIn: Bool,
		showsInlineAreas: Bool = true,
		reduceTransparency: Bool = false
	) {
		self.showsInlineAreas = showsInlineAreas
		all.isHidden = !showsInlineAreas
		tabsHost.fadesTrailingEdge = showsInlineAreas
		if self.reduceTransparency != reduceTransparency {
			self.reduceTransparency = reduceTransparency
			if !tabWidth.isActive { applyCompactAreasButtonStyle() }
		}
		var entries: [UIKitPillBar<LiveSection>.Entry] = [.init(id: .recommended, title: String(localized: "Recommended"))]
		if loggedIn { entries.append(.init(id: .follows, title: LiveSection.follows.title)) }
		entries += areas.map { .init(id: .area(parentID: $0.id, areaID: 0, name: $0.name), title: $0.name) }
		let parent = areas.first { $0.id == section.parentID }
		let active = parent.map { LiveSection.area(parentID: $0.id, areaID: 0, name: $0.name) } ?? section
		tabs.configure(entries: entries, selection: active, style: .sectionTabs, verticalInset: 0) { [weak self] in
			self?.choose($0)
		}
		height.constant = tabs.intrinsicBarHeight(for: .sectionTabs, verticalInset: 0)
		guard let parent, !parent.list.isEmpty, case .area(_, let id, _) = section else {
			row.isHidden = true
			subArea.menu = nil
			return
		}
		row.isHidden = false
		var config = UIButton.Configuration.plain()
		config.title = parent.list.first { $0.id == id }?.name ?? String(localized: "All")
		config.image = UIImage(systemName: "chevron.down")
		config.imagePlacement = .trailing
		config.imagePadding = 5
		config.preferredSymbolConfigurationForImage = .init(textStyle: .caption2)
		config.baseForegroundColor = id == 0 ? .secondaryLabel : .biliAccent
		config.contentInsets = .init(top: 9, leading: 2, bottom: 9, trailing: 2)
		config.titleTextAttributesTransformer = .init { incoming in
			var attributes = incoming
			attributes.font = UIFont.preferredFont(forTextStyle: .footnote)
			return attributes
		}
		subArea.configuration = config
		let options = [(0, String(localized: "All"))] + parent.list.map { ($0.id, $0.name) }
		subArea.menu = UIMenu(children: options.map { areaID, name in
			UIAction(title: name, state: id == areaID ? .on : .off) { [weak self] _ in
				guard areaID != id else { return }
				self?.choose(.area(parentID: parent.id, areaID: areaID, name: areaID == 0 ? parent.name : name))
			}
		})
	}

	private func choose(_ section: LiveSection) {
		UISelectionFeedbackGenerator().selectionChanged()
		onSelect?(section)
	}
}
