import UIKit

enum DownloadsRowAction: Equatable {
	case open, select, expand, queue, space, export, redownload, delete, deleteGroup, archive
}

final class DownloadsCompletedCard: UIView, UIContextMenuInteractionDelegate {
	let primary = UIButton(type: .custom)
	let check = UIButton(type: .system)
	let more = ContentActionButton(type: .custom)
	let redownload = UIButton(type: .system)
	private let libraryContent = UIView()
	private lazy var libraryLayout = UIKitVideoRowLayout(in: libraryContent)
	private var configuredWidth: CGFloat?
	private var installedDetails = false
	private lazy var avatar = UIImageView()
	private lazy var initial = UILabel()
	private lazy var avatarButton = UIButton(type: .custom)
	private lazy var stackBack = UIView()
	private lazy var episodeIcon = UIImageView()
	private var avatarRequest: UIKitCoverPipeline.CoverRequest?
	private lazy var cover = UIKitCoverBoxView()
	private lazy var duration = UIKitDurationBadge()
	private lazy var seriesBadge = UIButton(type: .custom)
	private lazy var progress = UIKitWatchProgressBar()
	private lazy var episodeProgress = UIProgressView(progressViewStyle: .default)
	private lazy var progressRow = UIStackView()
	private lazy var heading = UIStackView()
	private(set) lazy var disclosure = UIImageView()
	private lazy var title = UILabel()
	private lazy var subtitle = UILabel()
	private(set) lazy var metadata = UILabel()
	private(set) lazy var missing = UILabel()
	private var badge: UIKitMediaBadgeView?
	private lazy var details = UIStackView()
	private lazy var footer = UIStackView()
	private lazy var footerLine = UIStackView()
	private var row: DownloadsCompletedRow?
	private var presentation: CoverPresentation?
	private var accent: UIColor = .systemBlue
	private var cachedLibraryHeight: (width: CGFloat, height: CGFloat)?
	var onAction: ((DownloadsCompletedRow, DownloadsRowAction) -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		libraryContent.isUserInteractionEnabled = false
		libraryContent.accessibilityElementsHidden = true
		libraryContent.isHidden = true
		addSubview(libraryContent)
		redownload.setImage(UIImage(systemName: "arrow.clockwise"), for: .normal)
		redownload.accessibilityLabel = String(localized: "Re-download")
		redownload.accessibilityIdentifier = "downloads.inlineRedownload"
		for view in [primary, check, more, redownload] { addSubview(view) }
		redownload.isHidden = true
		more.setImage(NavigationButtonStyle.moreImage, for: .normal)
		more.tintColor = .secondaryLabel
		more.showsMenuAsPrimaryAction = true
		more.accessibilityLabel = String(localized: "Download actions")
		primary.addAction(UIAction { [weak self] _ in
			guard let self, let row else { return }
			switch row.kind {
			case .video: send(row.selection == nil ? .open : .select)
			case .group: send(.expand)
			case .archive: send(.archive)
			}
		}, for: .touchUpInside)
		check.addAction(UIAction { [weak self] _ in self?.send(.select) }, for: .touchUpInside)
		redownload.addAction(UIAction { [weak self] _ in self?.send(.redownload) }, for: .touchUpInside)
		addInteraction(UIContextMenuInteraction(delegate: self))
		registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self,
								 UITraitHorizontalSizeClass.self]) { (view: DownloadsCompletedCard, _) in
			if let row = view.row { view.updateStyle(row) }
		}
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private func installDetails() {
		installedDetails = true
		stackBack.backgroundColor = .tertiarySystemFill
		stackBack.layer.cornerRadius = AppRadius.thumbnail
		stackBack.layer.cornerCurve = .continuous
		episodeIcon.contentMode = .scaleAspectFit
		episodeIcon.isAccessibilityElement = false
		cover.configureStyle(cornerRadius: AppRadius.thumbnail, scrim: .none, showsBorder: false)
		cover.addSubview(progress)
		cover.addSubview(duration)
		cover.addSubview(seriesBadge)
		seriesBadge.isUserInteractionEnabled = false
		seriesBadge.translatesAutoresizingMaskIntoConstraints = false
		duration.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			seriesBadge.leadingAnchor.constraint(equalTo: cover.leadingAnchor, constant: 5),
			seriesBadge.topAnchor.constraint(equalTo: cover.topAnchor, constant: 5),
			duration.trailingAnchor.constraint(equalTo: cover.trailingAnchor, constant: -5),
			duration.bottomAnchor.constraint(equalTo: cover.bottomAnchor, constant: -5),
		])
		avatar.layer.cornerRadius = 21
		avatar.clipsToBounds = true
		initial.font = .systemFont(ofSize: 19, weight: .semibold)
		initial.textAlignment = .center
		title.numberOfLines = 2
		heading.isLayoutMarginsRelativeArrangement = true
		heading.insetsLayoutMarginsFromSafeArea = false
		heading.addArrangedSubview(title)
		subtitle.textColor = .secondaryLabel
		metadata.textColor = .secondaryLabel
		missing.textColor = .systemRed
		missing.numberOfLines = 0
		details.axis = .vertical
		details.spacing = AppSpacing.xs
		footer.spacing = 6
		footer.addArrangedSubview(metadata)
		footerLine.addArrangedSubview(footer)
		footerLine.addArrangedSubview(missing)
		heading.alignment = .center
		heading.addArrangedSubview(disclosure)
		heading.addArrangedSubview(UIView())
		disclosure.contentMode = .scaleAspectFit
		disclosure.tintColor = .tertiaryLabel
		disclosure.preferredSymbolConfiguration = .init(textStyle: .caption2)
		disclosure.setContentHuggingPriority(.required, for: .horizontal)
		missing.setContentHuggingPriority(.defaultHigh, for: .horizontal)
		progressRow.addArrangedSubview(episodeProgress)
		progressRow.addArrangedSubview(UIView())
		let preferredWidth = episodeProgress.widthAnchor.constraint(equalToConstant: 140)
		preferredWidth.priority = .defaultHigh
		preferredWidth.isActive = true
		for label in [title, subtitle, metadata] {
			label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		}
		for view in [heading, subtitle, footerLine, progressRow] { details.addArrangedSubview(view) }
		for view in [stackBack, episodeIcon, cover, avatar, initial, details] {
			insertSubview(view, belowSubview: primary)
			view.accessibilityElementsHidden = true
		}
		insertSubview(avatarButton, belowSubview: more)
		avatarButton.accessibilityLabel = String(localized: "View Personal Space")
		avatarButton.addAction(UIAction { [weak self] _ in self?.send(.space) }, for: .touchUpInside)
	}

	func configure(_ row: DownloadsCompletedRow, presentation: CoverPresentation, accent: UIColor) {
		guard self.row != row || self.presentation != presentation || self.accent != accent else { return }
		configuredWidth = nil
		self.row = row
		self.presentation = presentation
		self.accent = accent
		let archive = row.kind == .archive
		let time = row.cover == nil && row.duration > 0 ? FormatUtils.duration(row.duration) : nil
		let meta = [time, DownloadsView.byteString(row.bytes)].compactMap { $0 }.joined(separator: "  ")
		let warning = row.missing == 0 ? nil : String(localized: "Missing files") + (row.isGroup ? ": \(row.missing)" : "")
		let standard = !row.isGroup && !archive && !row.isChild && row.missing == 0
		if !standard {
			if !libraryContent.isHidden { libraryLayout.reset() }
			if !installedDetails { installDetails() }
			details.isHidden = false
			configureDetails(row, archive: archive, meta: meta, accent: accent)
		} else if installedDetails && libraryContent.isHidden {
			for view in [stackBack, episodeIcon, cover, avatar, initial, details, avatarButton] { view.isHidden = true }
			avatarButton.isAccessibilityElement = false
			cover.resetCover()
			UIKitCoverPipeline.cancel(on: avatar, activeRequest: &avatarRequest)
		}
		libraryContent.isHidden = !standard
		check.isHidden = row.selection == nil
		if let selected = row.selection {
			check.setImage(UIImage(systemName: selected ? "checkmark.circle.fill" : "circle",
								   withConfiguration: UIImage.SymbolConfiguration(textStyle: .title3)), for: .normal)
		}
		check.tintColor = row.selection == true ? accent : .tertiaryLabel
		check.isAccessibilityElement = row.isGroup
		check.accessibilityLabel = row.selection == true ? String(localized: "Deselect All") : String(localized: "Select All")
		check.accessibilityValue = row.title
		primary.accessibilityTraits = row.selection == true ? [.button, .selected] : .button
		let toggle = row.expanded ? String(localized: "Collapse") : String(localized: "Expand")
		primary.accessibilityLabel = [row.title, row.subtitle, row.quality, meta, warning,
									  row.cover != nil && row.duration > 0 ? FormatUtils.duration(row.duration) : nil,
									  UIKitWatchProgressBar.spokenProgress(row.progress), row.isGroup ? toggle : nil].compactMap { $0 }.joined(separator: ", ")
		switch row.kind {
		case .video(let file, _): primary.accessibilityIdentifier = "downloads.video.\(file.id)"
		case .group(.series(let id), _): primary.accessibilityIdentifier = "downloads.series.\(id)"
		case .group(.uploader(let id), _): primary.accessibilityIdentifier = "downloads.uploader.\(id)"
		case .archive: primary.accessibilityIdentifier = "downloads.bangumiArchiveEntry"
		}
		let showInlineRedownload = !row.isGroup && !archive && row.missing > 0 && row.selection == nil
		redownload.isHidden = !showInlineRedownload
		more.menu = row.selection == nil && !archive ? menu(for: row) : nil
		more.isHidden = more.menu == nil
		updateStyle(row)
	}

	private func configureDetails(_ row: DownloadsCompletedRow, archive: Bool, meta: String, accent: UIColor) {
		let hasSpace = row.selection == nil && (row.mid ?? 0) > 0
		title.text = row.title
		title.textColor = row.missing > 0 && row.isChild ? .secondaryLabel : .label
		let compact = row.isGroup && row.cover == nil || archive
		let subtitlePlain = compact ? [row.subtitle, DownloadsView.byteString(row.bytes)].compactMap { $0 }.joined(separator: "  ") : row.subtitle
		subtitle.text = subtitlePlain
		subtitle.isHidden = subtitlePlain == nil
		footer.isHidden = compact
		stackBack.isHidden = !row.isGroup || row.cover == nil
		cover.alpha = row.missing > 0 && !row.isGroup ? 0.55 : 1.0
		episodeIcon.isHidden = !row.isChild || row.cover != nil || row.selection != nil
		if !episodeIcon.isHidden {
			episodeIcon.image = UIImage(systemName: row.missing > 0 ? "exclamationmark.triangle.fill" : "play.circle.fill")
		}
		episodeIcon.tintColor = row.missing > 0 ? .systemRed : accent
		metadata.text = meta
		missing.isHidden = row.missing == 0
		disclosure.isHidden = !row.isGroup && !archive
		heading.setCustomSpacing(disclosure.isHidden ? 0 : AppSpacing.s, after: title)
		if !disclosure.isHidden {
			disclosure.image = UIImage(systemName: archive ? "chevron.forward" : row.expanded ? "chevron.up" : "chevron.down")
		}
		footerLine.isHidden = compact && missing.isHidden
		cover.isHidden = row.cover == nil
		if cover.isHidden { cover.resetCover() }
		progress.configure(progress: row.progress)
		let fraction = UIKitWatchProgressBar.fraction(row.progress)
		progressRow.isHidden = row.cover != nil || fraction == nil
		episodeProgress.progressTintColor = accent
		episodeProgress.progress = Float(fraction ?? 0)
		let avatarVisible = archive || (row.isGroup && row.cover == nil)
		avatar.isHidden = !avatarVisible
		avatar.backgroundColor = accent.withAlphaComponent(0.13)
		avatar.tintColor = accent
		initial.text = row.title.first.map { String($0).uppercased() } ?? "U"
		initial.textColor = accent
		initial.isHidden = !avatarVisible || archive || row.avatar != nil
		avatarButton.isHidden = !hasSpace || !avatarVisible
		avatarButton.isAccessibilityElement = hasSpace && avatarVisible
		UIKitCoverPipeline.cancel(on: avatar, activeRequest: &avatarRequest)
		avatar.image = archive ? UIImage(systemName: "tv.and.mediabox") : nil
		avatar.contentMode = archive ? .center : .scaleAspectFill
	}

	private func updateStyle(_ row: DownloadsCompletedRow) {
		backgroundColor = row.selection == true ? accent.withAlphaComponent(0.12) : .clear
		configuredWidth = nil
		cachedLibraryHeight = nil
		if !libraryContent.isHidden {
			setNeedsLayout()
			return
		}
		redownload.tintColor = accent
		stackBack.backgroundColor = UIColor.secondaryLabel.withAlphaComponent(0.22)
		let child = row.isChild
		let accessible = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		details.spacing = AppSpacing.xs
		title.numberOfLines = accessible ? 0 : 2
		metadata.numberOfLines = 0
		subtitle.numberOfLines = accessible ? 0 : 2
		title.font = UIKitFeedFont.font(for: child ? .libraryRowMeta : .libraryRowTitle,
										weight: child ? .medium : .semibold, traitCollection: traitCollection)
		let subtitleFont = UIKitFeedFont.font(for: .libraryRowMeta, monospacedDigit: row.cover == nil || row.resumeSeconds > 0, traitCollection: traitCollection)
		subtitle.font = subtitleFont
		applyFormattedSubtitle(row, font: subtitleFont)
		metadata.font = UIKitFeedFont.font(for: .libraryRowFooter, traitCollection: traitCollection)
		missing.font = metadata.font
		if row.missing > 0 {
			let icon = UIImage(systemName: "exclamationmark.triangle.fill", withConfiguration: UIImage.SymbolConfiguration(font: metadata.font))
			let text = NSMutableAttributedString()
			if episodeIcon.isHidden, let icon {
				text.append(NSAttributedString(attachment: NSTextAttachment(image: icon.withTintColor(.systemRed, renderingMode: .alwaysOriginal))))
				text.append(NSAttributedString(string: " "))
			}
			let label = String(localized: "Missing files") + (row.isGroup ? "\u{00a0}(\(row.missing))" : "")
			text.append(NSAttributedString(string: label))
			missing.attributedText = text
		} else { missing.attributedText = nil }
		if let quality = row.quality, !quality.isEmpty {
			if badge == nil {
				let pill = UIKitMediaBadgeView()
				footer.insertArrangedSubview(pill, at: 0)
				badge = pill
			}
			badge?.configurePill(text: quality, backgroundColor: .tertiarySystemFill,
								textColor: .label, traitCollection: traitCollection)
		} else {
			badge?.removeFromSuperview()
			badge = nil
		}
		let font = UIKitFeedFont.font(for: .overlayBadge, weight: .semibold, monospacedDigit: true, traitCollection: traitCollection)
		duration.configure(duration: row.duration, traits: traitCollection)
		seriesBadge.isHidden = true
		if case .group(.series, let files) = row.kind {
			var config = UIButton.Configuration.filled()
			config.image = UIImage(systemName: row.isBangumiSeason ? "play.square.stack.fill" : "rectangle.stack.fill",
								   withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
			config.imagePadding = 3
			config.attributedTitle = AttributedString(String(files.count), attributes: AttributeContainer([.font: font]))
			config.baseForegroundColor = .white
			config.baseBackgroundColor = MediaBadgeStyle.fill
			config.contentInsets = .init(top: 2, leading: 5, bottom: 2, trailing: 5)
			config.cornerStyle = .fixed
			config.background.cornerRadius = AppRadius.badge
			seriesBadge.configuration = config
			seriesBadge.isHidden = false
		}
		setNeedsLayout()
	}

	private func applyFormattedSubtitle(_ row: DownloadsCompletedRow, font: UIFont) {
		let archive = row.kind == .archive
		let compact = row.isGroup && row.cover == nil || archive
		if let hint = row.resumeEpisodeHint, let full = row.subtitle, !compact {
			let attributed = NSMutableAttributedString(
				string: full,
				attributes: [.font: font, .foregroundColor: UIColor.secondaryLabel]
			)
			let range = (full as NSString).range(of: hint)
			if range.location != NSNotFound {
				attributed.addAttribute(.foregroundColor, value: accent, range: range)
			}
			subtitle.attributedText = attributed
			subtitle.isHidden = false
			return
		}
		let plain = compact ? [row.subtitle, DownloadsView.byteString(row.bytes)].compactMap { $0 }.joined(separator: "  ") : row.subtitle
		subtitle.attributedText = nil
		subtitle.text = plain
		subtitle.textColor = .secondaryLabel
		subtitle.isHidden = plain == nil
	}

	private func menu(for row: DownloadsCompletedRow) -> UIMenu {
		func item(_ action: DownloadsRowAction, _ title: String, _ symbol: String,
				  _ attributes: UIMenuElement.Attributes = []) -> UIAction {
			UIAction(title: title, image: UIImage(systemName: symbol), attributes: attributes) { [weak self] _ in
				guard self?.row == row else { return }
				self?.send(action)
			}
		}
		if row.isGroup {
			var items: [UIAction] = []
			if row.canPlayQueue {
				let title = row.resumeEpisodeHint == nil ? String(localized: "Play Queue") : String(localized: "Resume")
				items.append(item(.queue, title, "play.fill"))
			}
			if (row.mid ?? 0) > 0 { items.append(item(.space, String(localized: "View Personal Space"), "person.crop.circle")) }
			items.append(item(.expand, row.expanded ? String(localized: "Collapse") : String(localized: "Expand"),
							  row.expanded ? "chevron.up" : "chevron.down"))
			items.append(item(.deleteGroup, String(localized: "Delete All"), "trash", .destructive))
			return UIMenu(children: items)
		}
		return UIMenu(children: [
			item(.open, String(localized: "Play"), "play.fill"),
			item(.export, String(localized: "Export video"), "square.and.arrow.up", row.canExport ? [] : .disabled),
			item(.redownload, String(localized: "Re-download"), "arrow.clockwise"),
			item(.delete, String(localized: "Delete"), "trash", .destructive),
		])
	}

	func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
								configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
		guard let menu = more.menu else { return nil }
		return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
	}

	private func send(_ action: DownloadsRowAction) {
		guard let row else { return }
		onAction?(row, action == .expand && row.kind == .archive ? .archive : action)
	}

	func detach() {
		if !libraryContent.isHidden { libraryLayout.reset() }
		configuredWidth = nil
		row = nil
		more.menu = nil
		onAction = nil
		guard installedDetails else { return }
		cover.resetCover()
		UIKitCoverPipeline.cancel(on: avatar, activeRequest: &avatarRequest)
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize { layout(width: size.width, apply: false) }

	override func layoutSubviews() {
		super.layoutSubviews()
		_ = layout(width: bounds.width, apply: true)
	}

	private func layout(width: CGFloat, apply: Bool) -> CGSize {
		guard let row, let presentation, width > 0 else { return .zero }
		let inset = AppSpacing.xs
		let gap = row.isChild ? AppSpacing.s : RowGeometry.coverToTextSpacing
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		func frame(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
			CGRect(x: rtl ? width - x - w : x, y: y, width: w, height: h)
		}
		let start: CGFloat = check.isHidden ? (row.isChild ? (episodeIcon.isHidden ? 24 : 38) : 0) : 44
		if !libraryContent.isHidden {
			let column = max(1, width - start)
			if configuredWidth != column {
				let watched = row.resumeSeconds > 0
					? String(format: String(localized: "Watched %@"), FormatUtils.duration(row.resumeSeconds)) : nil
				let info = [row.quality, row.bytes > 0 ? DownloadsView.byteString(row.bytes) : nil, watched]
					.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ")
				libraryLayout.configure(.init(
					style: .library, title: row.title, sources: VideoCoverSources(widescreen: row.cover ?? ""),
					duration: row.duration, subtitle: .text(row.subtitle), footer: .text(info),
					footerColor: .secondaryLabel, watchProgress: row.progress, reservesMenuSpace: !more.isHidden,
					columnWidth: column, coverPresentation: presentation
				))
				configuredWidth = column
			}
			let height: CGFloat
			if let cached = cachedLibraryHeight, abs(cached.width - column) < 0.5 {
				height = cached.height
			} else {
				let measured = libraryLayout.fittedHeight(for: column)
				cachedLibraryHeight = (column, measured)
				height = measured
			}
			if apply {
				libraryContent.frame = frame(start, inset, column, height)
				libraryLayout.layout(in: CGRect(origin: .zero, size: CGSize(width: column, height: height)))
				check.frame = frame(0, inset, 44, height)
				more.frame = frame(width - 44, inset, 44, 44)
				primary.frame = frame(0, 0, width, height + inset * 2)
			}
			return CGSize(width: width, height: height + inset * 2)
		}
		let overlayMenu = !more.isHidden && row.cover != nil && !row.isChild && redownload.isHidden
		let end: CGFloat = more.isHidden || overlayMenu ? 0 : redownload.isHidden ? 44 : 88
		let available = max(1, width - start - end)
		var image = CGSize.zero
		if !cover.isHidden {
			var w = LibraryRowMetrics.coverWidth(columnWidth: width, isRegularWidth: traitCollection.horizontalSizeClass == .regular)
			w = min(w, available)
			if row.isChild { w = min(96, w) }
			image = presentation.size(width: w)
		} else if !avatar.isHidden { image = CGSize(width: 42, height: 42) }
		let stackOffset: CGFloat = stackBack.isHidden ? 0 : 4
		let menuWidth: CGFloat = overlayMenu ? (disclosure.isHidden ? DownloadsView.trailingMenuTitleInset : 44) : 0
		let vertical = image.width > 0 && (traitCollection.preferredContentSizeCategory.isAccessibilityCategory
			|| available - image.width - gap - menuWidth < 96)
		let offset = vertical || image.width == 0 ? 0 : image.width + gap
		let top = vertical ? image.height + stackOffset + gap : 0
		let textWidth = max(1, available - offset)
		heading.directionalLayoutMargins = .init(top: 0, leading: 0, bottom: 0,
			trailing: vertical ? 0 : menuWidth)
		let badgeWidth = badge.map { $0.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width + footer.spacing } ?? 0
		let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
		let metaWidth = footer.isHidden ? 0 : badgeWidth + ceil(metadata.sizeThatFits(unbounded).width)
		let wrap = badgeWidth > 0 && metaWidth > textWidth
		footer.axis = wrap ? .vertical : .horizontal
		footer.alignment = wrap ? .leading : .center
		let inlineWidth = textWidth - (vertical ? 0 : menuWidth)
		let wrapWarning = !missing.isHidden && (row.isChild || metaWidth + ceil(missing.sizeThatFits(unbounded).width) + 6 > inlineWidth)
		footerLine.axis = wrapWarning ? .vertical : .horizontal
		footerLine.alignment = wrapWarning ? .leading : .center
		footerLine.spacing = wrapWarning ? 3 : 6
		let textHeight = ceil(details.systemLayoutSizeFitting(
			CGSize(width: textWidth, height: 0), withHorizontalFittingPriority: .required,
			verticalFittingPriority: .fittingSizeLevel
		).height)
		let body = max(44, max(image.height + stackOffset, top + textHeight))
		let height = body + inset * 2
		if apply {
			let imageFrame = frame(start, inset + stackOffset, image.width, image.height)
			stackBack.frame = frame(start + 6, inset, max(0, image.width - 12), image.height)
			episodeIcon.frame = frame(AppSpacing.m, inset, 18, 22)
			check.frame = frame(0, inset, 44, body)
			more.frame = frame(width - 44, overlayMenu ? 0 : inset + body / 2 - 22, 44, 44)
			redownload.frame = frame(width - 88, inset + body / 2 - 22, 44, 44)
			primary.frame = frame(0, 0, width, body + 2 * inset)
			let centered = !vertical && image.height > 0 ? (body - textHeight) / 2 : 0
			details.frame = frame(start + offset, inset + top + centered, textWidth, textHeight)
			let displayScale = UIKitCoverPipeline.resolvedDisplayScale(for: self)
			if let url = row.cover {
				cover.frame = imageFrame
				progress.frame = CGRect(x: 0, y: image.height - UIKitWatchProgressBar.height, width: image.width, height: UIKitWatchProgressBar.height)
				cover.setCover(request: UIKitCoverPipeline.request(sources: VideoCoverSources(widescreen: url),
					drawnBox: image, presentation: presentation, scale: displayScale))
			} else if !avatar.isHidden {
				avatar.frame = imageFrame
				avatarButton.frame = imageFrame
				initial.frame = imageFrame
				if let url = row.avatar {
					UIKitCoverPipeline.apply(to: avatar, request: UIKitCoverPipeline.avatarRequest(
						urlString: url, pointSize: 42, scale: displayScale
					), activeRequest: &avatarRequest, placeholderImage: UIImage(systemName: "person.crop.circle.fill"))
				}
			}
		}
		return CGSize(width: width, height: ceil(height))
	}
}
