import UIKit

@MainActor
final class MusicDetailHeaderCell: UICollectionViewCell, UIContextMenuInteractionDelegate {
	typealias Action = MusicDetailPageController.Action

	/// Everything the header renders from, so equal content can keep its built views.
	struct Content: Equatable {
		enum Feedback: Equatable { case loading, failed(String?) }

		struct Song: Equatable {
			let title: String
			let cover, album, source, rank, artistText: String?
			let artists: [MusicDetail.Artist]
			let mv: VideoID?
			let uses: Int?

			init(_ detail: MusicDetail) {
				title = detail.cleanTitle
				cover = detail.mvCover
				album = detail.album
				source = detail.musicSource
				rank = detail.cleanRank
				artistText = detail.artistText
				artists = detail.displayArtists
				mv = detail.mvVideoID
				uses = detail.listenPv
			}
		}

		let destination: MusicDestination
		let song: Song?
		let feedback: Feedback?
		let heroGap: CGFloat?
		let isSheet: Bool
		var showsVideos: Bool

		@MainActor
		init(destination: MusicDestination, model: MusicDetailViewModel, heroGap: CGFloat?, isSheet: Bool = false) {
			let song = model.detail.map { Song($0) }
			self.destination = destination
			self.song = song
			if song != nil {
				feedback = nil
			} else {
				feedback = !model.hasAttemptedLoad || model.loadTask != nil ? .loading : .failed(model.failure)
			}
			self.heroGap = heroGap
			self.isSheet = isSheet
			showsVideos = song != nil && !model.recommendedVideos.isEmpty
		}
	}

	private let content = UIStackView()
	private let artwork = UIKitCoverBoxView()
	private let actions = UIStackView()
	private var splitHero = false
	private let copyButton = UIButton(type: .system)
	private var contextMenus: [ObjectIdentifier: UIMenu] = [:]
	private var send: ((Action) -> Void)?
	private var revision = 0
	private var rendered: Content?
	private var renderedTraits: UITraitCollection?
	private var videosHeading: UIView?

	override init(frame: CGRect) {
		super.init(frame: frame)
		content.axis = .vertical
		content.spacing = 20
		content.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(content)
		artwork.configureStyle(cornerRadius: 18, scrim: .none, showsBorder: true)
		artwork.imageView.tintColor = .secondaryLabel
		artwork.accessibilityIdentifier = "music.artwork"
		actions.spacing = 10
		copyButton.showsMenuAsPrimaryAction = true
		copyButton.setContentHuggingPriority(.required, for: .horizontal)
		NSLayoutConstraint.activate([
			content.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
			content.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
			content.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
			content.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
			artwork.widthAnchor.constraint(equalToConstant: 156),
			artwork.heightAnchor.constraint(equalToConstant: 156),
		])
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func prepareForReuse() {
		super.prepareForReuse()
		revision &+= 1
		rendered = nil
		contextMenus.removeAll()
		copyButton.menu = nil
		artwork.resetCover()
		send = nil
	}

	func configure(destination: MusicDestination, model: MusicDetailViewModel, copied: Bool, heroGap: CGFloat? = nil,
				   isSheet: Bool = false, send: @escaping (Action) -> Void) {
		self.send = send
		let next = Content(destination: destination, model: model, heroGap: heroGap, isSheet: isSheet)
		let detail = model.detail
		let seed = nonblank(destination.cleanedTitleSeed)
		let title = nonblank(detail?.cleanTitle) ?? seed ?? String(localized: "Music")
		let keyword = detail?.inAppSearchKeyword ?? seed ?? destination.reference.musicID
		let search = Action.route(.search(.all, keyword: keyword))
		// Rebuilding drops loaded artwork and avatars, so equal content keeps its views and
		// arriving recommendations only toggle the trailing heading.
		if var shown = rendered, renderedTraits == traitCollection {
			shown.showsVideos = next.showsVideos
			if shown == next {
				setVideosHeading(next.showsVideos, search: search)
				rendered = next
				setCopied(copied)
				return
			}
		}
		revision &+= 1
		rendered = next
		renderedTraits = traitCollection
		contextMenus.removeAll()
		content.arrangedSubviews.forEach { $0.removeFromSuperview() }
		actions.arrangedSubviews.forEach { $0.removeFromSuperview() }
		videosHeading = nil
		let cover = nonblank(detail?.mvCover)?.httpsURL
		configureHero(title: title, cover: cover, detail: detail, search: search)
		configureActions(title: title, cover: cover, detail: detail, search: search, url: destination.officialURL)
		setCopied(copied)
		for case let button as UIButton in actions.arrangedSubviews {
			button.titleLabel?.adjustsFontSizeToFitWidth = true
			button.titleLabel?.minimumScaleFactor = 0.85
		}
		splitHero = heroGap != nil
		if let heroGap, let hero = content.arrangedSubviews.first {
			hero.removeFromSuperview()
			actions.axis = .vertical
			let pair = UIStackView(arrangedSubviews: [hero, actions])
			pair.alignment = .center
			pair.distribution = .fillEqually
			pair.spacing = heroGap
			content.addArrangedSubview(pair)
		} else {
			content.addArrangedSubview(actions)
		}

		guard let detail else {
			content.addArrangedSubview(feedback(next.feedback ?? .loading))
			return
		}
		let artists = detail.displayArtists
		if !artists.isEmpty {
			let heading = sectionTitle(String(localized: "Artists"))
			content.addArrangedSubview(heading)
			content.setCustomSpacing(8, after: heading)
			content.addArrangedSubview(card(artists.map { artistRow($0) }, dividerInset: 64, isSheet: isSheet))
		}
		var metadata: [UIView] = []
		if let album = nonblank(detail.album) {
			metadata.append(metadataRow(String(localized: "Album"), value: album, icon: "opticaldisc"))
		}
		if let source = nonblank(detail.musicSource) {
			metadata.append(metadataRow(String(localized: "Music Source"), value: source, icon: "waveform"))
		}
		if !metadata.isEmpty { content.addArrangedSubview(card(metadata, dividerInset: 44, isSheet: isSheet)) }
		setVideosHeading(next.showsVideos, search: search)
	}

	private func setVideosHeading(_ shows: Bool, search: Action) {
		guard shows != (videosHeading != nil) else { return }
		guard shows else {
			videosHeading?.removeFromSuperview()
			videosHeading = nil
			return
		}
		let heading = sectionTitle(String(localized: "Videos Using This Music"))
		let more = link(String(localized: "Search More Videos"), style: .footnote, action: search)
		more.setContentHuggingPriority(.required, for: .horizontal)
		let row = UIStackView(arrangedSubviews: [heading, more])
		row.alignment = .center
		row.spacing = 8
		if traitCollection.preferredContentSizeCategory.isAccessibilityCategory { row.axis = .vertical }
		content.addArrangedSubview(row)
		videosHeading = row
	}

	private func configureHero(title: String, cover: String?, detail: MusicDetail?, search: Action) {
		if let cover {
			artwork.setCover(request: UIKitCoverPipeline.request(
				urlString: cover, drawnBox: CGSize(width: 156, height: 156), requestsServerCrop: true,
				scale: UIKitCoverPipeline.resolvedDisplayScale(for: self)
			))
		} else {
			artwork.resetCover()
			artwork.imageView.contentMode = .center
			artwork.imageView.image = UIImage(systemName: "music.note", withConfiguration: UIImage.SymbolConfiguration(
				pointSize: 38, weight: .medium
			))
		}
		let hero = UIStackView(arrangedSubviews: [artwork])
		hero.axis = .vertical
		hero.alignment = .center
		hero.spacing = 6
		hero.isLayoutMarginsRelativeArrangement = true
		hero.directionalLayoutMargins = .init(top: 0, leading: 8, bottom: 0, trailing: 8)
		let name = label(title, style: .title3, weight: .bold)
		name.textAlignment = .center
		name.accessibilityTraits.insert(.header)
		var menu = titleActions(title, detail: detail, icon: "doc.on.doc")
		menu.append(menuAction(String(localized: "Search in App"), icon: "magnifyingglass", action: search))
		attachMenu(UIMenu(children: menu), to: name)
		hero.addArrangedSubview(name)
		hero.setCustomSpacing(14, after: artwork)
		content.addArrangedSubview(hero)
		guard let detail else { return }
		if let text = detail.artistText {
			let artists = detail.displayArtists
			let mid = artists.count == 1 ? artists.first?.mid : nil
			hero.addArrangedSubview(link(text, style: .subheadline, action: artistAction(mid: mid, name: text)))
		}
		let badges = UIStackView()
		badges.spacing = 8
		badges.alignment = .center
		if let rank = detail.cleanRank {
			let badge = label(rank, style: .caption2, weight: .semibold, color: .biliAccent)
			badge.numberOfLines = 1
			badge.setContentHuggingPriority(.required, for: .horizontal)
			badge.setContentCompressionResistancePriority(.required, for: .horizontal)
			let pill = UIStackView(arrangedSubviews: [badge])
			pill.isLayoutMarginsRelativeArrangement = true
			pill.insetsLayoutMarginsFromSafeArea = false
			pill.directionalLayoutMargins = .init(top: 3, leading: 8, bottom: 3, trailing: 8)
			pill.setContentHuggingPriority(.required, for: .horizontal)
			pill.backgroundColor = UIColor.biliAccent.withAlphaComponent(0.12)
			pill.layer.cornerRadius = ceil(badge.font.lineHeight / 2) + 3
			badges.addArrangedSubview(pill)
		}
		if let count = detail.listenPv, count > 0 {
			let text = String(format: String(localized: "%@ uses"), FormatUtils.viewCount(count))
			let uses = label(text, style: .footnote, color: .secondaryLabel)
			uses.numberOfLines = 1
			uses.setContentHuggingPriority(.required, for: .horizontal)
			uses.font = UIKitFeedFont.systemFont(textStyle: .footnote, monospacedDigit: true, traitCollection: traitCollection)
			badges.addArrangedSubview(uses)
		}
		if !badges.arrangedSubviews.isEmpty {
			if let last = hero.arrangedSubviews.last { hero.setCustomSpacing(8, after: last) }
			hero.addArrangedSubview(badges)
		}
	}

	// MARK: - Playback, search and copy

	private func configureActions(title: String, cover: String?, detail: MusicDetail?, search: Action, url: URL) {
		if let detail, let id = detail.mvVideoID {
			let preview = PortraitPagingPreview(title: title, coverURL: cover ?? "", ownerName: detail.artistText ?? "")
			let mv = button(.video(.init(videoID: id, preview: preview)))
			mv.configuration = capsule(String(localized: "Watch MV"), icon: "play.fill", primary: true)
			actions.addArrangedSubview(mv)
		}
		let find = button(search)
		find.configuration = capsule(String(localized: "Search in App"), icon: "magnifyingglass", primary: detail?.mvVideoID == nil)
		if detail?.mvVideoID != nil { find.setContentHuggingPriority(.required, for: .horizontal) }
		actions.addArrangedSubview(find)
		var menu = titleActions(title, detail: detail, icon: "music.note")
		if let album = nonblank(detail?.album) {
			menu.append(menuAction(String(localized: "Copy Album"), icon: "opticaldisc", action: .copy(album)))
		}
		let copyURL = menuAction(String(localized: "Copy Music Link"), icon: "link", action: .copy(url.absoluteString))
		copyButton.menu = UIMenu(children: [UIMenu(options: .displayInline, children: menu), copyURL])
		actions.addArrangedSubview(copyButton)
	}

	func setCopied(_ copied: Bool) {
		copyButton.configuration = capsule(copied ? String(localized: "Copied") : String(localized: "Copy"),
										   icon: copied ? "checkmark" : "doc.on.doc", primary: false)
		setNeedsLayout()
	}

	override func preferredLayoutAttributesFitting(_ layoutAttributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
		let width = layoutAttributes.size.width
		guard width.isFinite, width > 1 else { return layoutAttributes }
		let required = actions.arrangedSubviews.reduce(CGFloat.zero) { $0 + $1.intrinsicContentSize.width }
			+ CGFloat(max(0, actions.arrangedSubviews.count - 1)) * actions.spacing
		let stackButtons = splitHero || required > width || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		actions.axis = stackButtons ? .vertical : .horizontal
		let size = contentView.systemLayoutSizeFitting(CGSize(width: width, height: 0),
													   withHorizontalFittingPriority: .required,
													   verticalFittingPriority: .fittingSizeLevel)
		guard size.height.isFinite, size.height > 0 else { return layoutAttributes }
		layoutAttributes.size.height = ceil(size.height)
		return layoutAttributes
	}

	private func capsule(_ text: String, icon: String, primary: Bool) -> UIButton.Configuration {
		var config: UIButton.Configuration = primary ? .filled() : .tinted()
		config.cornerStyle = .capsule
		config.contentInsets = .init(top: 12, leading: 9, bottom: 12, trailing: 9)
		config.title = text
		config.image = UIImage(systemName: icon)
		config.imagePadding = 4
		let font = UIKitFeedFont.systemFont(textStyle: .subheadline, weight: primary ? .semibold : .medium,
											traitCollection: traitCollection)
		config.preferredSymbolConfigurationForImage = .init(font: font)
		config.titleTextAttributesTransformer = .init { incoming in
			var result = incoming
			result.font = font
			return result
		}
		return config
	}

	private func link(_ text: String, style: AppTextStyle, action: Action) -> UIButton {
		let control = button(action)
		var config = UIButton.Configuration.plain()
		config.contentInsets = .zero
		config.image = UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(
			textStyle: .caption2, scale: .small
		))
		config.imagePadding = 4
		config.imagePlacement = .trailing
		let font = UIKitFeedFont.systemFont(textStyle: style, weight: .medium, traitCollection: traitCollection)
		config.attributedTitle = AttributedString(text, attributes: AttributeContainer([.font: font]))
		config.titleLineBreakMode = .byTruncatingTail
		control.configuration = config
		return control
	}

	private func titleActions(_ title: String, detail: MusicDetail?, icon: String) -> [UIAction] {
		var menu = [menuAction(String(localized: "Copy Song Title"), icon: icon, action: .copy(title))]
		if let detail, detail.artistText != nil {
			menu.append(menuAction(String(localized: "Copy Artist & Title"), icon: "person.text.rectangle",
								   action: .copy(detail.formattedArtistAndTitle)))
		}
		return menu
	}

	private func menuAction(_ title: String, icon: String, action: Action) -> UIAction {
		UIAction(title: title, image: UIImage(systemName: icon), handler: handler(action))
	}

	private func handler(_ action: Action) -> UIActionHandler {
		{ [weak self, revision] _ in
			guard let self, self.revision == revision else { return }
			send?(action)
		}
	}

	private func attachMenu(_ menu: UIMenu, to view: UIView) {
		contextMenus[ObjectIdentifier(view)] = menu
		view.isUserInteractionEnabled = true
		view.addInteraction(UIContextMenuInteraction(delegate: self))
	}

	func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
								configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
		guard let view = interaction.view, let menu = contextMenus[ObjectIdentifier(view)] else { return nil }
		return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
	}

	private func valueMenu(_ text: String) -> UIMenu {
		UIMenu(children: [
			menuAction(String(localized: "Copy"), icon: "doc.on.doc", action: .copy(text)),
			menuAction(String(localized: "Search in App"), icon: "magnifyingglass", action: .route(.search(.all, keyword: text))),
		])
	}

	private func button(_ action: Action) -> UIButton {
		let control = UIButton(type: .system)
		control.addAction(UIAction(handler: handler(action)), for: .primaryActionTriggered)
		return control
	}

	private func nonblank(_ value: String?) -> String? {
		let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
		return trimmed?.isEmpty == false ? trimmed : nil
	}
}

private extension MusicDetailHeaderCell {
	func artistAction(mid: Int?, name: String) -> Action {
		if let mid, mid > 0 { return .route(.userSpace(mid)) }
		return .route(.search(.all, keyword: name))
	}

	func artistRow(_ artist: MusicDetail.Artist) -> UIView {
		let name = nonblank(artist.name) ?? ""
		let control = button(artistAction(mid: artist.mid, name: name))
		control.accessibilityLabel = [name, artist.cleanIdentity].compactMap { $0 }.joined(separator: ", ")
		let face = UIKitCoverBoxView()
		face.configureStyle(cornerRadius: 20, scrim: .none, showsBorder: false)
		face.imageView.tintColor = .tertiaryLabel
		face.setCover(request: UIKitCoverPipeline.avatarRequest(urlString: artist.face, pointSize: 40,
															   scale: UIKitCoverPipeline.resolvedDisplayScale(for: self)),
					  placeholderImage: UIImage(systemName: "person.crop.circle.fill"))
		let owner = label(name, style: .subheadline)
		owner.font = UIKitFeedFont.font(for: .screenOwner, traitCollection: traitCollection)
		let text = UIStackView(arrangedSubviews: [owner])
		text.axis = .vertical
		text.spacing = 2
		if let identity = artist.cleanIdentity {
			text.addArrangedSubview(label(identity, style: .caption, color: .secondaryLabel))
		}
		let icon = (artist.mid ?? 0) > 0 ? "chevron.right" : "magnifyingglass"
		let accessory = UIImageView(image: UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(
			textStyle: .caption1, scale: .medium
		)))
		accessory.tintColor = .tertiaryLabel
		accessory.setContentHuggingPriority(.required, for: .horizontal)
		let row = UIStackView(arrangedSubviews: [face, text, accessory])
		row.isUserInteractionEnabled = false
		row.spacing = 12
		row.alignment = .center
		row.translatesAutoresizingMaskIntoConstraints = false
		control.addSubview(row)
		NSLayoutConstraint.activate([
			face.widthAnchor.constraint(equalToConstant: 40),
			face.heightAnchor.constraint(equalToConstant: 40),
			row.leadingAnchor.constraint(equalTo: control.leadingAnchor, constant: 14),
			row.trailingAnchor.constraint(equalTo: control.trailingAnchor, constant: -14),
			row.topAnchor.constraint(equalTo: control.topAnchor, constant: 10),
			row.bottomAnchor.constraint(equalTo: control.bottomAnchor, constant: -10),
		])
		attachMenu(valueMenu(name), to: control)
		return control
	}

	func metadataRow(_ title: String, value: String, icon: String) -> UIView {
		let symbol = UIImageView(image: UIImage(systemName: icon))
		symbol.contentMode = .scaleAspectFit
		symbol.tintColor = .secondaryLabel
		symbol.widthAnchor.constraint(equalToConstant: 22).isActive = true
		let key = label(title, style: .subheadline, color: .secondaryLabel)
		key.setContentHuggingPriority(.defaultHigh, for: .horizontal)
		let detail = label(value, style: .subheadline, weight: .medium)
		detail.textAlignment = effectiveUserInterfaceLayoutDirection == .rightToLeft ? .left : .right
		detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		let row = UIStackView(arrangedSubviews: [symbol, key, detail])
		row.spacing = 10
		row.setCustomSpacing(12, after: key)
		row.alignment = .center
		row.isLayoutMarginsRelativeArrangement = true
		row.directionalLayoutMargins = .init(top: 12, leading: 14, bottom: 12, trailing: 14)
		row.isAccessibilityElement = true
		row.accessibilityLabel = title
		row.accessibilityValue = value
		attachMenu(valueMenu(value), to: row)
		return row
	}

	func card(_ rows: [UIView], dividerInset: CGFloat, isSheet: Bool) -> UIView {
		let stack = UIStackView()
		stack.axis = .vertical
		let dark = traitCollection.userInterfaceStyle == .dark
		if isSheet && UINavigationController.usesTranslucentReadingSheet {
			stack.backgroundColor = UIColor.label.withAlphaComponent(dark ? 0.07 : 0.05)
		} else {
			stack.backgroundColor = .secondarySystemBackground
		}
		stack.layer.cornerRadius = AppRadius.card
		stack.layer.cornerCurve = .continuous
		stack.layer.borderWidth = AppStroke.hairlineWidth
		stack.layer.borderColor = UIColor.label.withAlphaComponent(dark ? 0.09 : 0.07)
			.resolvedColor(with: traitCollection).cgColor
		for (index, row) in rows.enumerated() {
			if index > 0 {
				let divider = UIView()
				divider.backgroundColor = AppDivider.standard.color
				AppDivider.constraint(for: divider).isActive = true
				let wrapper = UIStackView(arrangedSubviews: [divider])
				wrapper.isLayoutMarginsRelativeArrangement = true
				wrapper.directionalLayoutMargins = .init(top: 0, leading: dividerInset, bottom: 0, trailing: 0)
				stack.addArrangedSubview(wrapper)
			}
			stack.addArrangedSubview(row)
		}
		return stack
	}

	func sectionTitle(_ text: String) -> UIView {
		let title = label(text, style: .footnote, weight: .semibold, color: .secondaryLabel)
		title.accessibilityTraits.insert(.header)
		let wrapper = UIStackView(arrangedSubviews: [title])
		wrapper.isLayoutMarginsRelativeArrangement = true
		wrapper.directionalLayoutMargins = .init(top: 0, leading: 4, bottom: 0, trailing: 4)
		return wrapper
	}

	func label(_ text: String, style: AppTextStyle, weight: UIFont.Weight = .regular, color: UIColor = .label) -> UILabel {
		let label = UILabel()
		label.text = text
		label.numberOfLines = 0
		label.font = UIKitFeedFont.systemFont(textStyle: style, weight: weight, traitCollection: traitCollection)
		label.adjustsFontForContentSizeCategory = true
		label.textColor = color
		return label
	}

	func feedback(_ state: Content.Feedback) -> UIView {
		guard case .failed(let failure) = state else {
			let spinner = UIActivityIndicatorView(style: .medium)
			spinner.isAccessibilityElement = true
			spinner.accessibilityLabel = String(localized: "Loading music information")
			spinner.heightAnchor.constraint(equalToConstant: 76).isActive = true
			spinner.startAnimating()
			return spinner
		}
		var config = UIContentUnavailableConfiguration.empty()
		config.image = UIImage(systemName: "exclamationmark.triangle")
		config.text = String(localized: "Load Failed")
		config.secondaryText = failure
		config.button = .filled()
		config.button.title = String(localized: "Retry")
		config.buttonProperties.primaryAction = UIAction(handler: handler(.retry))
		let feedback = UIContentUnavailableView(configuration: config)
		feedback.heightAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
		return feedback
	}
}
