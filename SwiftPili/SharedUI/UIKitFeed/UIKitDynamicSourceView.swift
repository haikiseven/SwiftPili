import UIKit

@MainActor
final class UIKitDynamicSourceContentView: UIView {
	private static var loggedAdditionalTypes = Set<String>()

	private static func logUnhandledAdditional(_ type: String, id: String) {
		guard PlayerLog.isCapturing, loggedAdditionalTypes.insert("\(id)/\(type)").inserted else { return }
		PlayerLog.log("[Vote] unhandled additional type in dynamic \(id): \(type)")
	}

	struct Actions {
		var onOpenPost: (() -> Void)?
		var onOpenProfile: ((Int) -> Void)?
		var onOpenVideo: ((VideoRouteTarget) -> Void)?
		var onOpenArticle: ((Int) -> Void)?
		var onOpenLiveRoom: ((Int) -> Void)?
		var onOpenURL: ((URL) -> Void)?
		var onImageTap: ((ImagePreviewItem) -> Void)?
	}

	private enum Slot: Int {
		case quotedAuthor = 0
		case richText = 1
		case opusTitle = 2
		case opusBody = 3
		case mediaCard = 4
		case drawGrid = 5
		case readArticle = 6
		case fallbackMajor = 7
		case poll = 8
	}

	private let stack = UIStackView()
	private var slotByView: [ObjectIdentifier: Slot] = [:]
	private let richTextView = UIKitDynamicRichTextView()
	private var quotedAuthorButton: UIButton?
	private var opusTitleLabel: UILabel?
	private var opusBodyView: UIKitDynamicRichTextView?
	private var mediaCardView: UIKitDynamicMediaCardView?
	private var drawGridView: UIKitDynamicDrawGridView?
	private var readArticleButton: UIButton?
	private var fallbackMajorLabel: UILabel?
	private var pollView: UIKitVoteCardView?

	var mountedOptionalSubviewCount: Int {
		var count = 0
		if quotedAuthorButton != nil { count += 1 }
		if opusTitleLabel != nil { count += 1 }
		if opusBodyView != nil { count += 1 }
		if mediaCardView != nil { count += 1 }
		if drawGridView != nil { count += 1 }
		if readArticleButton != nil { count += 1 }
		if fallbackMajorLabel != nil { count += 1 }
		if pollView != nil { count += 1 }
		return count
	}

	private var quotedAuthorMID: Int?
	private var articleCvid: Int?
	private var actions = Actions()

	override init(frame: CGRect) {
		super.init(frame: frame)
		setup()
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private func setup() {
		backgroundColor = .clear
		stack.translatesAutoresizingMaskIntoConstraints = false
		stack.axis = .vertical
		stack.alignment = .fill
		stack.spacing = 10
		addSubview(stack)
		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: topAnchor),
			stack.leadingAnchor.constraint(equalTo: leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: trailingAnchor),
			stack.bottomAnchor.constraint(equalTo: bottomAnchor),
		])

		richTextView.isHidden = true
		insert(richTextView, at: .richText)
	}

	private func insert(_ view: UIView, at slot: Slot) {
		let id = ObjectIdentifier(view)
		slotByView[id] = slot
		if let index = stack.arrangedSubviews.firstIndex(where: { (slotByView[ObjectIdentifier($0)]?.rawValue ?? Int.max) > slot.rawValue }) {
			stack.insertArrangedSubview(view, at: index)
		} else {
			stack.addArrangedSubview(view)
		}
	}

	private func ensureQuotedAuthorButton() -> UIButton {
		if let quotedAuthorButton { return quotedAuthorButton }
		let button = UIButton(type: .system)
		button.contentHorizontalAlignment = .leading
		button.addTarget(self, action: #selector(handleQuotedAuthorTap), for: .touchUpInside)
		quotedAuthorButton = button
		insert(button, at: .quotedAuthor)
		return button
	}

	private func ensureOpusTitleLabel() -> UILabel {
		if let opusTitleLabel { return opusTitleLabel }
		let label = UILabel()
		label.numberOfLines = 2
		label.textColor = .label
		label.adjustsFontForContentSizeCategory = true
		opusTitleLabel = label
		insert(label, at: .opusTitle)
		return label
	}

	private func ensureOpusBodyView() -> UIKitDynamicRichTextView {
		if let opusBodyView { return opusBodyView }
		let view = UIKitDynamicRichTextView()
		opusBodyView = view
		insert(view, at: .opusBody)
		return view
	}

	private func ensureMediaCardView() -> UIKitDynamicMediaCardView {
		if let mediaCardView { return mediaCardView }
		let view = UIKitDynamicMediaCardView()
		mediaCardView = view
		insert(view, at: .mediaCard)
		return view
	}

	private func ensureDrawGridView() -> UIKitDynamicDrawGridView {
		if let drawGridView { return drawGridView }
		let view = UIKitDynamicDrawGridView()
		drawGridView = view
		insert(view, at: .drawGrid)
		return view
	}

	private func ensureReadArticleButton() -> UIButton {
		if let readArticleButton { return readArticleButton }
		let button = UIButton(type: .system)
		button.contentHorizontalAlignment = .leading
		button.addTarget(self, action: #selector(handleReadArticleTap), for: .touchUpInside)
		readArticleButton = button
		insert(button, at: .readArticle)
		return button
	}

	private func ensureFallbackMajorLabel() -> UILabel {
		if let fallbackMajorLabel { return fallbackMajorLabel }
		let label = UILabel()
		label.numberOfLines = 0
		label.textColor = .secondaryLabel
		label.adjustsFontForContentSizeCategory = true
		fallbackMajorLabel = label
		insert(label, at: .fallbackMajor)
		return label
	}

	private func detachOptional(_ view: UIView) {
		slotByView.removeValue(forKey: ObjectIdentifier(view))
		stack.removeArrangedSubview(view)
		view.removeFromSuperview()
	}

	func trimUnusedSubtrees() {
		if let view = opusBodyView, view.isHidden {
			view.prepareForReuse()
			detachOptional(view)
			opusBodyView = nil
		}
		if let view = drawGridView, view.isHidden {
			view.prepareForReuse()
			detachOptional(view)
			drawGridView = nil
		}
		if let view = mediaCardView, view.isHidden {
			view.prepareForReuse()
			detachOptional(view)
			mediaCardView = nil
		}
		if let view = opusTitleLabel, view.isHidden {
			detachOptional(view)
			opusTitleLabel = nil
		}
		if let view = readArticleButton, view.isHidden {
			detachOptional(view)
			readArticleButton = nil
		}
		if let view = fallbackMajorLabel, view.isHidden {
			detachOptional(view)
			fallbackMajorLabel = nil
		}
		if let view = quotedAuthorButton, view.isHidden {
			detachOptional(view)
			quotedAuthorButton = nil
		}
	}

	func configure(
		owner: DynamicFeedResult.DynamicItem,
		quoted: Bool,
		expanded: Bool,
		availableWidth: CGFloat,
		actions: Actions
	) {
		self.actions = actions
		quotedAuthorMID = nil
		articleCvid = nil
		resetArrangedVisibility()

		let traits = traitCollection
		let isA11y = traits.preferredContentSizeCategory.isAccessibilityCategory
		let openPost = (expanded || (quoted && actions.onOpenPost == nil)) ? nil : actions.onOpenPost
		stack.spacing = expanded && !quoted ? 14 : 10
		let mediaTitleLimit: Int? = (expanded || openPost == nil || isA11y) ? nil : 2

		if quoted, let name = owner.modules?.moduleAuthor?.name, !name.isEmpty {
			configureQuotedAuthor(name: name, mid: owner.modules?.moduleAuthor?.mid, traits: traits)
		}

		let dynamic = owner.modules?.moduleDynamic
		let opusBody = Self.alternateOpusBody(owner)
		if opusBody == nil, let desc = dynamic?.desc,
		   DynamicRichContent.hasContent(text: desc.text, nodes: desc.richTextNodes) {
			configureRichText(
				richTextView, text: desc.text, nodes: desc.richTextNodes, sourceID: owner.idStr,
				quoted: quoted, expanded: expanded, isSummary: false,
				width: availableWidth, openPost: openPost
			)
		}

		if let major = dynamic?.major {
			configureMajor(
				major, owner: owner, opusBody: opusBody, quoted: quoted, expanded: expanded,
				width: availableWidth, mediaTitleLimit: mediaTitleLimit, openPost: openPost
			)
		}
		configureAdditional(owner)
		isHidden = stack.arrangedSubviews.allSatisfy(\.isHidden)
	}

	func containsInteractivePoll(at view: UIView) -> Bool {
		guard let pollView else { return false }
		return view.isDescendant(of: pollView)
	}

	func prepareForReuse() {
		actions = Actions()
		quotedAuthorMID = nil
		articleCvid = nil
		richTextView.prepareForReuse()
		opusBodyView?.prepareForReuse()
		mediaCardView?.prepareForReuse()
		drawGridView?.prepareForReuse()
		removePoll()
		resetArrangedVisibility()
	}

	@objc private func handleQuotedAuthorTap() {
		if let quotedAuthorMID { actions.onOpenProfile?(quotedAuthorMID) }
	}

	@objc private func handleReadArticleTap() {
		if let articleCvid { actions.onOpenArticle?(articleCvid) }
	}
}

private extension UIKitDynamicSourceContentView {
	func resetArrangedVisibility() {
		richTextView.isHidden = true
		quotedAuthorButton?.isHidden = true
		opusTitleLabel?.isHidden = true
		opusBodyView?.isHidden = true
		mediaCardView?.isHidden = true
		drawGridView?.isHidden = true
		readArticleButton?.isHidden = true
		fallbackMajorLabel?.isHidden = true
	}

	func configureQuotedAuthor(name: String, mid: Int?, traits: UITraitCollection) {
		quotedAuthorMID = (mid ?? 0) > 0 ? mid : nil
		let button = ensureQuotedAuthorButton()
		button.isHidden = false
		button.isEnabled = quotedAuthorMID != nil
		button.accessibilityLabel = quotedAuthorMID != nil
			? String(format: String(localized: "View profile: %@"), name) : nil
		let font = UIKitFeedFont.systemFont(textStyle: .subheadline, weight: .semibold, traitCollection: traits)
		let accent = UIColor.biliAccent
		button.configuration = nil
		button.titleLabel?.font = font
		button.titleLabel?.numberOfLines = 1
		button.titleLabel?.lineBreakMode = .byTruncatingTail
		button.setTitle("@\(name)", for: .normal)
		button.setTitleColor(accent, for: .normal)
		button.setTitleColor(accent.withAlphaComponent(0.75), for: .disabled)
	}

	// swiftlint:disable:next function_parameter_count
	func configureRichText(
		_ target: UIKitDynamicRichTextView,
		text: String?,
		nodes: [DynamicRichContent.Node]?,
		sourceID: String?,
		quoted: Bool,
		expanded: Bool,
		isSummary: Bool,
		width: CGFloat,
		openPost: (() -> Void)?
	) {
		target.isHidden = false
		target.onOpenPost = openPost
		target.onOpenURL = actions.onOpenURL
		target.onImageTap = actions.onImageTap
		let limit: Int? = (expanded || openPost == nil) ? nil : (quoted || isSummary ? 4 : 6)
		let detailTypography = expanded && !quoted
		target.configure(.init(
			text: text,
			nodes: nodes,
			sourceID: sourceID,
			textStyle: detailTypography ? .body : .subheadline,
			lineSpacing: detailTypography ? 4.5 : (quoted ? 1.5 : 2.5),
			lineLimit: limit,
			detectTimestamps: true,
			availableWidth: width
		))
	}

	// swiftlint:disable:next function_parameter_count
	func configureMajor(
		_ major: DynamicFeedResult.DynamicItem.DynamicModules.ModuleDynamic.DynamicMajor,
		owner: DynamicFeedResult.DynamicItem,
		opusBody: DynamicRichContent.Body?,
		quoted: Bool,
		expanded: Bool,
		width: CGFloat,
		mediaTitleLimit: Int?,
		openPost: (() -> Void)?
	) {
		let ownerName = owner.modules?.moduleAuthor?.name
		if let archive = major.archive {
			configureArchive(
				archive, ownerName: ownerName, quoted: quoted, width: width, titleLineLimit: mediaTitleLimit
			)
		} else if let ugc = major.ugcSeason {
			configureArchive(
				.init(aid: ugc.aid.map(String.init), bvid: nil, title: ugc.title,
					  cover: ugc.cover, desc: ugc.desc, durationText: ugc.durationText),
				ownerName: ownerName, quoted: quoted, width: width, titleLineLimit: mediaTitleLimit
			)
		} else if let draw = major.draw, let items = draw.items, !items.isEmpty {
			configureDraw(items, width: width, fullWidthSingleImage: expanded && !quoted)
		} else if let pgc = major.pgc {
			let card = ensureMediaCardView()
			card.isHidden = false
			card.onTap = pgc.resolvedURL.map { url in
				{ [weak self] in self?.actions.onOpenURL?(url) }
			}
			let animeLabel = String(localized: "Anime")
			card.configure(.init(
				title: pgc.title, cover: pgc.cover, kind: .labeled(animeLabel),
				subtitle: quoted ? animeLabel : nil, quoted: quoted,
				titleLineLimit: mediaTitleLimit, availableWidth: width
			))
		} else if let common = major.common {
			let card = ensureMediaCardView()
			card.isHidden = false
			card.onTap = common.resolvedURL.map { url in
				{ [weak self] in self?.actions.onOpenURL?(url) }
			}
			let commonSubtitle = common.desc?.isEmpty == false ? common.desc : (quoted ? common.label : nil)
			card.configure(.init(
				title: common.title, cover: common.cover, kind: .labeled(common.label),
				subtitle: commonSubtitle, quoted: quoted,
				titleLineLimit: mediaTitleLimit, availableWidth: width
			))
		} else if let opus = major.opus {
			configureOpus(
				opus, owner: owner, opusBody: opusBody, quoted: quoted, expanded: expanded,
				width: width, openPost: openPost
			)
		} else if let article = major.article {
			configureArticle(
				article, cvid: owner.articleCvid, quoted: quoted, width: width, titleLineLimit: mediaTitleLimit
			)
		} else if let liveRcmd = major.liveRcmd, liveRcmd.content != nil {
			let parsed = liveRcmd.parsed
			let card = ensureMediaCardView()
			card.isHidden = false
			card.configure(.init(
				title: parsed.title ?? String(localized: "Live"), cover: parsed.cover,
				kind: .live(areaName: parsed.areaName), subtitle: parsed.areaName, quoted: quoted,
				titleLineLimit: mediaTitleLimit, availableWidth: width
			))
			card.onTap = parsed.roomID.flatMap { roomID in
				roomID > 0 ? { [weak self] in self?.actions.onOpenLiveRoom?(roomID) } : nil
			}
		} else if let type = major.type, type != "MAJOR_TYPE_NONE" {
			let label = ensureFallbackMajorLabel()
			label.isHidden = false
			label.text = type.replacingOccurrences(of: "MAJOR_TYPE_", with: "").capitalized
			label.font = UIKitFeedFont.systemFont(textStyle: .footnote, traitCollection: traitCollection)
		}
	}

	func configureArchive(
		_ archive: DynamicFeedResult.DynamicItem.DynamicModules.ModuleDynamic.DynamicMajor.ArchiveInfo,
		ownerName: String?,
		quoted: Bool,
		width: CGFloat,
		titleLineLimit: Int?
	) {
		let card = ensureMediaCardView()
		card.isHidden = false
		let resolvedSubtitle = quoted
			? (archive.formattedStatSubtitle ?? String(localized: "Video"))
			: archive.formattedStatSubtitle
		card.configure(.init(
			title: archive.title, cover: archive.cover, kind: .video(duration: archive.durationText),
			subtitle: resolvedSubtitle, quoted: quoted,
			titleLineLimit: titleLineLimit, availableWidth: width
		))
		let target = VideoRouteTarget.make(
			bvid: archive.bvid, aid: archive.aid.flatMap(Int.init), title: archive.title ?? "",
			coverURL: archive.cover ?? "", ownerName: ownerName ?? "",
			durationSeconds: FormatUtils.parseDurationSeconds(archive.durationText)
		)
		card.onTap = target.map { routeTarget in
			{ [weak self] in self?.actions.onOpenVideo?(routeTarget) }
		}
	}

	func configureArticle(
		_ article: DynamicFeedResult.DynamicItem.DynamicModules.ModuleDynamic.DynamicMajor.ArticleInfo,
		cvid: Int?,
		quoted: Bool,
		width: CGFloat,
		titleLineLimit: Int?
	) {
		let card = ensureMediaCardView()
		card.isHidden = false
		let cover = article.covers?.first.flatMap { $0.isEmpty ? nil : $0 }
		let articleBadge = article.label ?? String(localized: "Article")
		let articleSubtitle = article.desc?.isEmpty == false ? article.desc : (quoted ? articleBadge : nil)
		card.configure(.init(
			title: article.title,
			cover: cover,
			kind: cover != nil ? .labeled(articleBadge) : .live(areaName: article.desc),
			subtitle: articleSubtitle,
			quoted: quoted,
			titleLineLimit: titleLineLimit,
			availableWidth: width
		))
		card.onTap = cvid.flatMap { valid in
			valid > 0 ? { [weak self] in self?.actions.onOpenArticle?(valid) } : nil
		}
	}

	func configureDraw(
		_ items: [DynamicFeedResult.DynamicItem.DynamicModules.ModuleDynamic.DynamicMajor.DrawInfo.DrawItem],
		width: CGFloat,
		fullWidthSingleImage: Bool = false
	) {
		let media = items.compactMap { item -> UIKitDynamicDrawGridView.MediaItem? in
			guard let src = item.src, let url = URL(string: src.httpsURL) else { return nil }
			let size: CGSize? = if let itemWidth = item.width, let itemHeight = item.height,
								   itemWidth > 0, itemHeight > 0 {
				CGSize(width: itemWidth, height: itemHeight)
			} else {
				nil
			}
			return UIKitDynamicDrawGridView.MediaItem(url: url, pixelSize: size)
		}
		guard !media.isEmpty else { return }
		let grid = ensureDrawGridView()
		grid.isHidden = false
		grid.onImageTap = actions.onImageTap
		grid.configure(
			items: media, availableWidth: width, fullWidthSingleImage: fullWidthSingleImage
		)
	}

	// swiftlint:disable:next function_parameter_count
	func configureOpus(
		_ opus: DynamicFeedResult.DynamicItem.DynamicModules.ModuleDynamic.DynamicMajor.OpusInfo,
		owner: DynamicFeedResult.DynamicItem,
		opusBody: DynamicRichContent.Body?,
		quoted: Bool,
		expanded: Bool,
		width: CGFloat,
		openPost: (() -> Void)?
	) {
		let traits = traitCollection
		if let title = opus.title, !title.isEmpty {
			let label = ensureOpusTitleLabel()
			label.isHidden = false
			label.text = title
			let isDetail = expanded && !quoted
			label.font = UIKitFeedFont.systemFont(
				textStyle: isDetail ? .title3 : (expanded ? .headline : .body),
				weight: .semibold,
				traitCollection: traits
			)
			let isA11y = traits.preferredContentSizeCategory.isAccessibilityCategory
			label.numberOfLines = (expanded || openPost == nil || isA11y) ? 0 : 2
		}
		if let opusBody {
			configureRichText(
				ensureOpusBodyView(), text: opusBody.text, nodes: opusBody.nodes, sourceID: owner.idStr,
				quoted: quoted, expanded: expanded, isSummary: true, width: width, openPost: openPost
			)
		} else if let summary = opus.summary,
				  DynamicRichContent.hasContent(text: summary.text, nodes: summary.richTextNodes) {
			configureRichText(
				ensureOpusBodyView(), text: summary.text, nodes: summary.richTextNodes, sourceID: owner.idStr,
				quoted: quoted, expanded: expanded, isSummary: true, width: width, openPost: openPost
			)
		}
		let bodyNodes = opusBody.map { [$0.nodes ?? []] } ?? [
			owner.modules?.moduleDynamic?.desc?.richTextNodes ?? [], opus.summary?.richTextNodes ?? []
		]
		if let pics = opus.pics, !pics.isEmpty, !DynamicRichContent.repeatsGallery(pics, bodies: bodyNodes) {
			let drawItems = pics.compactMap { pic in
				pic.url.map {
					DynamicFeedResult.DynamicItem.DynamicModules.ModuleDynamic.DynamicMajor.DrawInfo.DrawItem(
						src: $0, width: pic.width, height: pic.height
					)
				}
			}
			if !drawItems.isEmpty {
				configureDraw(drawItems, width: width, fullWidthSingleImage: expanded && !quoted)
			}
		}
		if let cvid = owner.articleCvid, cvid > 0 {
			articleCvid = cvid
			let button = ensureReadArticleButton()
			button.isHidden = false
			let accent = UIColor.biliAccent
			let font = UIKitFeedFont.systemFont(textStyle: .footnote, weight: .medium, traitCollection: traits)
			var config = UIButton.Configuration.plain()
			config.image = UIImage(systemName: "doc.richtext")
			config.imagePadding = 6
			config.baseForegroundColor = accent
			config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 12)
			config.attributedTitle = AttributedString(
				String(localized: "Read Article"),
				attributes: AttributeContainer([.font: font, .foregroundColor: accent])
			)
			button.configuration = config
		}
	}

	func configureAdditional(_ owner: DynamicFeedResult.DynamicItem) {
		guard let configuration = owner.pollConfiguration else {
			removePoll()
			if let type = owner.modules?.moduleDynamic?.additional?.type, type != "ADDITIONAL_TYPE_NONE" {
				Self.logUnhandledAdditional(type, id: owner.idStr ?? "?")
			}
			return
		}
		let poll = pollView ?? UIKitVoteCardView()
		poll.onHeightChange = { [weak self, weak poll] in
			guard let self, let poll, self.pollView === poll else { return }
			self.invalidateIntrinsicContentSize()
			var ancestor = self.superview
			while let view = ancestor {
				if let cell = view as? UICollectionViewCell {
					cell.contentView.invalidateIntrinsicContentSize()
					break
				}
				ancestor = view.superview
			}
		}
		poll.configure(configuration)
		if pollView == nil {
			pollView = poll
			insert(poll, at: .poll)
		}
	}

	func removePoll() {
		guard let pollView else { return }
		pollView.prepareForReuse()
		detachOptional(pollView)
		self.pollView = nil
	}

	static func alternateOpusBody(_ owner: DynamicFeedResult.DynamicItem) -> DynamicRichContent.Body? {
		guard let dynamic = owner.modules?.moduleDynamic,
			  let desc = dynamic.desc, let summary = dynamic.major?.opus?.summary else { return nil }
		return DynamicRichContent.alternateBody(
			firstText: desc.text, firstNodes: desc.richTextNodes,
			secondText: summary.text, secondNodes: summary.richTextNodes
		)
	}
}
