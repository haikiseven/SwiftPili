import SwiftUI
import UIKit

@MainActor
enum BangumiDetailColumnStyle {
	static func card(_ view: UIView, radius: CGFloat, cinematic: Bool, reduced: Bool) {
		view.layer.cornerCurve = .continuous
		view.layer.cornerRadius = radius
		view.backgroundColor = cinematic
			? (reduced ? UIColor(white: 0.11, alpha: 1) : UIColor.white.withAlphaComponent(0.075))
			: .secondarySystemGroupedBackground
		let scheme: ColorScheme = view.traitCollection.userInterfaceStyle == .dark ? .dark : .light
		view.layer.borderWidth = AppStroke.hairlineWidth
		view.layer.borderColor = UIColor(AppStroke.cardBorder(for: scheme, surface: cinematic ? .cinematic : .standard))
			.resolvedColor(with: view.traitCollection).cgColor
	}

	static func stack(_ views: [UIView], spacing: CGFloat, vertical: Bool = false) -> UIStackView {
		let stack = UIStackView(arrangedSubviews: views)
		stack.axis = vertical ? .vertical : .horizontal
		stack.alignment = vertical ? .fill : .center
		stack.spacing = spacing
		return stack
	}
}

@MainActor
final class BangumiDetailColumnHeader: UIView, UIContextMenuInteractionDelegate {
	private typealias Style = BangumiDetailColumnStyle
	private typealias Header = BangumiDetailColumnState.Header

	private struct Parts {
		var title: UILabel?, episode: UILabel?, score: UILabel?, ratingCount: UILabel?
		var progress: UILabel?, tags: UILabel?, views: UILabel?, favorites: UILabel?
		var follow: UIButton?, comments: UIButton?
	}

	private let cover = UIKitCoverBoxView()
	private let coverSize = CGSize(width: 104, height: 140)
	private let root = UIStackView()
	private var model: BangumiDetailColumnState.Header?
	private var hero = false
	private var cinematic = false
	private var reduced = false
	private var accent: UIColor?
	private var parts = Parts()
	var actions: BangumiDetailColumn.Actions?

	override init(frame: CGRect) {
		super.init(frame: frame)
		cover.configureStyle(cornerRadius: AppRadius.thumbnail, scrim: .none, showsBorder: false)
		cover.imageView.backgroundColor = UIColor.secondaryLabel.withAlphaComponent(0.18)
		root.translatesAutoresizingMaskIntoConstraints = false
		root.isLayoutMarginsRelativeArrangement = true
		root.insetsLayoutMarginsFromSafeArea = false
		addSubview(root)
		NSLayoutConstraint.activate([
			root.leadingAnchor.constraint(equalTo: leadingAnchor), root.trailingAnchor.constraint(equalTo: trailingAnchor),
			root.topAnchor.constraint(equalTo: topAnchor), root.bottomAnchor.constraint(equalTo: bottomAnchor),
			cover.widthAnchor.constraint(equalToConstant: coverSize.width),
			cover.heightAnchor.constraint(equalToConstant: coverSize.height),
		])
		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitUserInterfaceStyle.self,
			UITraitLegibilityWeight.self,
		]) { (view: BangumiDetailColumnHeader, _) in
			view.render()
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(_ next: BangumiDetailColumnState.Header?, hero: Bool, cinematic: Bool, reduced: Bool) {
		let color = UIColor.biliAccent
		guard model != next || self.hero != hero || self.cinematic != cinematic || self.reduced != reduced
				|| accent != color else { return }
		let sameStyle = self.hero == hero && self.cinematic == cinematic && self.reduced == reduced && accent == color
		let previous = model
		self.hero = hero
		self.cinematic = cinematic
		self.reduced = reduced
		accent = color
		model = next
		// Rebuilding for a busy flag or a new count replaces every control, including one being pressed.
		if sameStyle, let previous, let next, previous.seasonID == next.seasonID, shape(previous) == shape(next) {
			refresh(from: previous, to: next)
		} else { render() }
	}

	/// The optional pieces the tree is built from; changes inside one shape reuse it.
	private func shape(_ header: Header) -> [Bool] {
		let optional: [String?] = [header.episode, header.score, header.ratingCount, header.views,
								   header.favorites, header.heroComments]
		let progress = header.progress ?? ""
		return optional.map { $0 != nil } + [hero && header.canFollow, hero && header.shareURL != nil, !progress.isEmpty, !header.tags.isEmpty]
	}

	private func refresh(from old: Header, to next: Header) {
		func set(_ label: UILabel?, _ text: String?) {
			if let label, label.text != text { label.text = text }
		}
		set(parts.title, next.title)
		set(parts.episode, next.episode)
		set(parts.score, next.score)
		set(parts.ratingCount, next.ratingCount)
		set(parts.progress, next.progress)
		set(parts.tags, next.tags)
		set(parts.views, next.views)
		set(parts.favorites, next.favorites)
		if !hero, old.cover != next.cover { showCover(next.cover) }
		if let comments = parts.comments, let count = next.heroComments, old.heroComments != count {
			var config = comments.configuration
			config?.title = count
			UIView.performWithoutAnimation {
				comments.configuration = config
				comments.layoutIfNeeded()
			}
			comments.accessibilityValue = count
		}
		guard let follow = parts.follow else { return }
		if old.followed != next.followed || old.status != next.status {
			// The menu and the tap action differ per state, so only this button is replaced.
			guard let row = follow.superview as? UIStackView,
				  let index = row.arrangedSubviews.firstIndex(of: follow) else { return render() }
			row.insertArrangedSubview(followButton(next), at: index)
			follow.removeFromSuperview()
		} else if old.updating != next.updating {
			follow.isEnabled = !next.updating
		}
	}

	private func showCover(_ url: String?) {
		if let url, !url.isEmpty {
			cover.setCover(request: UIKitCoverPipeline.request(
				urlString: url.httpsURL, drawnBox: coverSize, requestsServerCrop: true,
				scale: UIKitCoverPipeline.resolvedDisplayScale(for: self)))
		} else { cover.resetCover() }
	}

	private func render() {
		root.arrangedSubviews.forEach { $0.removeFromSuperview() }
		parts = Parts()
		guard let model else { cover.resetCover(); return }
		let title = label(model.title, .editorialTitle, weight: .bold, color: .label)
		title.numberOfLines = hero ? 1 : 2
		title.accessibilityTraits.insert(.header)
		title.accessibilityIdentifier = "bangumi.title"
		title.isUserInteractionEnabled = true
		title.addInteraction(UIContextMenuInteraction(delegate: self))
		parts.title = title
		var metadata: [UIView] = []
		if let episode = model.episode {
			let current = label(episode, .controlLabel, weight: .medium, color: .label)
			parts.episode = current
			metadata.append(Style.stack([icon("play.fill", .caption2, .biliAccent), current], spacing: 5))
		}
		var progress: [UIView] = []
		if let score = model.score {
			let value = label(score, .controlLabel, weight: .semibold, color: .systemOrange)
			parts.score = value
			let star = icon("star.fill", .caption1, .systemOrange)
			RatingBadge.configure(star: star, label: value, traits: traitCollection)
			let rating = Style.stack([star, value], spacing: MediaBadgeStyle.spacing)
			if !hero, let count = model.ratingCount {
				let total = label(count)
				parts.ratingCount = total
				rating.addArrangedSubview(total)
			}
			progress.append(rating)
		}
		if let text = model.progress, !text.isEmpty {
			let update = label(text)
			update.numberOfLines = hero ? 1 : 0
			parts.progress = update
			progress.append(update)
		}
		if hero {
			cover.resetCover()
			Style.card(self, radius: AppRadius.panel, cinematic: cinematic, reduced: reduced)
			root.axis = .vertical
			root.alignment = .fill
			root.spacing = AppSpacing.s
			root.directionalLayoutMargins = .init(top: AppSpacing.m, leading: AppSpacing.l,
												  bottom: AppSpacing.m, trailing: AppSpacing.l)
			root.addArrangedSubview(title)
			if !progress.isEmpty { metadata.append(Style.stack(progress, spacing: 10)) }
			let leading = Style.stack(metadata, spacing: 3, vertical: true)
			let controls = Style.stack([], spacing: 8)
			if model.canFollow { controls.addArrangedSubview(followButton(model)) }
			if model.shareURL != nil { controls.addArrangedSubview(shareButton()) }
			if let count = model.heroComments {
				let comments = capsule("text.bubble", text: count, large: true)
				comments.accessibilityIdentifier = "bangumi.comments"
				comments.accessibilityLabel = String(localized: "Comments")
				comments.accessibilityValue = count
				comments.addAction(UIAction { [weak self] _ in
					guard let self, self.model?.heroComments != nil else { return }
					self.actions?.onComments()
				}, for: .touchUpInside)
				parts.comments = comments
				controls.addArrangedSubview(comments)
			}
			root.addArrangedSubview(Style.stack([leading, UIView(), controls], spacing: AppSpacing.m))
		} else {
			backgroundColor = .clear
			layer.borderWidth = 0
			root.axis = .horizontal
			root.alignment = .top
			root.spacing = 14
			root.directionalLayoutMargins = .zero
			showCover(model.cover)
			root.addArrangedSubview(cover)
			let details = Style.stack([title] + metadata + progress, spacing: 6, vertical: true)
			if !model.tags.isEmpty {
				let tags = label(model.tags)
				parts.tags = tags
				details.addArrangedSubview(tags)
			}
			if let views = model.views {
				let plays = label(views)
				parts.views = plays
				let stats = Style.stack([icon("play.fill", .caption1, .secondaryLabel), plays], spacing: 4)
				if let favorites = model.favorites {
					let hearts = label(favorites)
					parts.favorites = hearts
					stats.setCustomSpacing(10, after: stats.arrangedSubviews[1])
					stats.addArrangedSubview(icon("heart", .caption1, .secondaryLabel))
					stats.addArrangedSubview(hearts)
				}
				stats.addArrangedSubview(UIView())
				details.addArrangedSubview(stats)
			}
			root.addArrangedSubview(details)
		}
	}

	private func label(_ text: String, _ role: AppTextRole = .screenStat, weight: UIFont.Weight? = nil,
					   color: UIColor = .secondaryLabel) -> UILabel {
		let label = UILabel()
		label.font = UIKitFeedFont.font(for: role, weight: weight, traitCollection: traitCollection)
		label.textColor = color
		label.text = text
		label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		return label
	}

	private func icon(_ name: String, _ style: UIFont.TextStyle, _ color: UIColor) -> UIImageView {
		let image = UIImageView(image: UIImage(systemName: name))
		image.preferredSymbolConfiguration = .init(textStyle: style)
		image.tintColor = color
		image.setContentHuggingPriority(.required, for: .horizontal)
		image.isAccessibilityElement = false
		return image
	}

	private func capsule(_ symbol: String, text: String? = nil, large: Bool = false, tinted: Bool = false) -> UIButton {
		let button = UIButton(type: .system)
		var config = UIButton.Configuration.plain()
		config.title = text
		config.titleLineBreakMode = .byTruncatingTail
		let font = UIKitFeedFont.systemFont(textStyle: large ? .subheadline : .caption,
			weight: large ? .medium : .semibold, monospacedDigit: true, traitCollection: traitCollection)
		config.titleTextAttributesTransformer = .init { incoming in
			var result = incoming
			result.font = font
			return result
		}
		let imageFont = UIKitFeedFont.systemFont(textStyle: large ? .body : .subheadline,
			weight: large ? .regular : .medium, traitCollection: traitCollection)
		let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: imageFont))
		config.image = tinted ? image?.withTintColor(.biliAccent, renderingMode: .alwaysOriginal) : image
		config.imagePadding = large ? 6 : 4
		let pad: CGFloat = text == nil ? 0 : (large ? 14 : 8)
		config.contentInsets = .init(top: 0, leading: pad, bottom: 0, trailing: pad)
		config.baseForegroundColor = .label
		config.cornerStyle = .capsule
		config.background.backgroundColor = .tertiarySystemFill
		config.background.strokeWidth = AppStroke.hairlineWidth
		let scheme: ColorScheme = traitCollection.userInterfaceStyle == .dark ? .dark : .light
		config.background.strokeColor = UIColor(AppStroke.chipBorder(isSelected: false, tint: .biliAccent, colorScheme: scheme))
		button.configuration = config
		button.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
		if text == nil { button.widthAnchor.constraint(equalToConstant: 36).isActive = true }
		button.setContentHuggingPriority(.required, for: .horizontal)
		return button
	}

	private func shareButton() -> UIButton {
		let button = capsule(ContentActionKind.share.symbol())
		button.accessibilityIdentifier = "bangumi.share"
		button.accessibilityLabel = ContentActionKind.share.title
		button.addAction(UIAction { [weak self, weak button] _ in
			guard let url = self?.model?.shareURL, let button, button.window != nil else { return }
			ActivitySharePresenter.present(items: [url], sourceView: button)
		}, for: .touchUpInside)
		return button
	}

	private func followButton(_ header: BangumiDetailColumnState.Header) -> UIButton {
		let seasonID = header.seasonID
		let button: UIButton
		if header.followed {
			button = capsule(header.status?.systemImage ?? "heart.fill",
							 text: header.status?.label ?? String(localized: "Followed"), tinted: true)
			button.accessibilityIdentifier = "bangumi.followMenu"
			let statuses = BangumiFollowStatus.allCases.map { status in
				UIAction(title: status.label, image: UIImage(systemName: status.systemImage),
						 state: header.status == status ? .on : .off) { [weak self] _ in
					self?.followActions(for: seasonID, followed: true)?.onStatus(status)
				}
			}
			let unfollow = UIAction(title: String(localized: "Unfollow"), image: UIImage(systemName: "heart.slash"),
									attributes: .destructive) { [weak self] _ in
				self?.followActions(for: seasonID, followed: true)?.onUnfollow()
			}
			button.menu = UIMenu(children: [UIMenu(options: .displayInline, children: statuses), unfollow])
			button.showsMenuAsPrimaryAction = true
		} else {
			button = capsule("heart", text: String(localized: "Chase"))
			button.accessibilityIdentifier = "bangumi.followButton"
			button.addAction(UIAction { [weak self] _ in
				self?.followActions(for: seasonID, followed: false)?.onFollow()
			}, for: .touchUpInside)
		}
		button.isEnabled = !header.updating
		parts.follow = button
		return button
	}

	private func followActions(for seasonID: Int, followed: Bool) -> BangumiDetailColumn.Actions? {
		guard let model, model.seasonID == seasonID, model.canFollow, !model.updating,
			  model.followed == followed else { return nil }
		return actions
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		configurationForMenuAtLocation location: CGPoint
	) -> UIContextMenuConfiguration? {
		guard let title = model?.title, !title.isEmpty, let label = parts.title else { return nil }
		return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
			UIMenu(children: TextCopyMenu.actions(text: title, sourceView: label))
		}
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
	) -> UITargetedPreview? {
		guard let label = parts.title else { return nil }
		return TextContextMenuPreview.makePreview(for: label)
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction,
		previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
	) -> UITargetedPreview? {
		guard let label = parts.title else { return nil }
		return TextContextMenuPreview.makePreview(for: label)
	}
}
