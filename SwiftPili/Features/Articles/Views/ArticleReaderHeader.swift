import UIKit

struct ArticleReaderHeader {
	struct Content: Hashable, Sendable {
		var title: String?
		var banner: ArticlePicture?
		var author: DetailAuthor?
		var reads: Int?
	}

	let content: Content
	let relationship: DetailAuthorRelationship.Presentation
	let onAuthor: () -> Void
	let onFollow: () -> Void
	let onRetry: () -> Void
	var onBanner: (() -> Void)?

	@MainActor
	func makeNativeView(accessibilitySize: Bool) -> UIView {
		let stack = UIStackView()
		stack.axis = .vertical
		stack.spacing = AppSpacing.l

		if let title = content.title, !title.isEmpty {
			let font = UIKitFeedFont.systemFont(textStyle: .title1, weight: .bold, traitCollection: stack.traitCollection)
			let titleLabel = ArticleTextView(AttributedString(title), font: font, spacing: AppSpacing.xs)
			titleLabel.accessibilityTraits.insert(.header)
			stack.addArrangedSubview(titleLabel)
		}
		if let author = content.author {
			stack.addArrangedSubview(makeAuthorRow(author, vertical: accessibilitySize))
		} else if let views = content.reads {
			stack.addArrangedSubview(readCount(views))
		}
		if let banner = content.banner {
			stack.addArrangedSubview(NativeArticleImage(picture: banner, fallbackAspect: 2.5, openImage: onBanner))
		}
		return stack
	}

	@MainActor
	private func readCount(_ views: Int) -> UILabel {
		let reads = UILabel()
		reads.text = String(localized: "\(FormatUtils.viewCount(views)) reads")
		reads.font = UIKitFeedFont.font(for: .cardMeta, traitCollection: reads.traitCollection)
		reads.textColor = .secondaryLabel
		reads.adjustsFontForContentSizeCategory = true
		reads.registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitLegibilityWeight.self,
		]) { (label: UILabel, _) in
			label.font = UIKitFeedFont.font(for: .cardMeta, traitCollection: label.traitCollection)
		}
		return reads
	}

	@MainActor
	private func makeAuthorRow(_ author: DetailAuthor, vertical: Bool) -> UIView {
		let profile = UIControl()
		profile.addAction(UIAction { _ in onAuthor() }, for: .touchUpInside)
		profile.isAccessibilityElement = true
		profile.accessibilityTraits = .button
		profile.accessibilityLabel = author.name
		profile.isEnabled = author.mid > 0
		let avatar = UIImageView()
		avatar.layer.cornerRadius = 20
		avatar.clipsToBounds = true
		avatar.contentMode = .scaleAspectFill
		avatar.tintColor = .tertiaryLabel
		let request = UIKitCoverPipeline.avatarRequest(
			urlString: author.avatarURL, pointSize: 40, scale: UIKitCoverPipeline.resolvedDisplayScale(for: avatar)
		)
		var activeRequest: UIKitCoverPipeline.CoverRequest?
		UIKitCoverPipeline.apply(to: avatar, request: request, activeRequest: &activeRequest,
								 placeholderImage: UIImage(systemName: "person.crop.circle"))
		let name = UILabel()
		name.text = author.name
		name.font = UIKitFeedFont.font(for: .screenOwner, weight: .medium, traitCollection: name.traitCollection)
		name.textColor = .label
		name.numberOfLines = 0
		name.adjustsFontForContentSizeCategory = true
		name.registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitLegibilityWeight.self,
		]) { (label: UILabel, _) in
			label.font = UIKitFeedFont.font(for: .screenOwner, weight: .medium, traitCollection: label.traitCollection)
		}
		let byline = UIStackView(arrangedSubviews: [name])
		byline.axis = .vertical
		byline.spacing = AppSpacing.xs
		if let views = content.reads {
			let reads = readCount(views)
			byline.addArrangedSubview(reads)
			profile.accessibilityValue = reads.text
		}
		let profileStack = UIStackView(arrangedSubviews: [avatar, byline])
		profileStack.isUserInteractionEnabled = false
		profileStack.spacing = 10
		profileStack.alignment = .center
		profile.addSubview(profileStack)
		profileStack.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			profileStack.leadingAnchor.constraint(equalTo: profile.leadingAnchor),
			profileStack.trailingAnchor.constraint(equalTo: profile.trailingAnchor),
			profileStack.topAnchor.constraint(equalTo: profile.topAnchor),
			profileStack.bottomAnchor.constraint(equalTo: profile.bottomAnchor),
			avatar.widthAnchor.constraint(equalToConstant: 40), avatar.heightAnchor.constraint(equalToConstant: 40),
			profile.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
		])
		var config = UIButton.Configuration.plain()
		let action: () -> Void
		let enabled: Bool
		switch relationship {
		case .hidden:
			return profile
		case .failed:
			config.image = UIImage(systemName: "arrow.clockwise")
			config.imagePadding = 6
			let font = UIKitFeedFont.font(for: .controlLabel, weight: .semibold, traitCollection: profile.traitCollection)
			config.attributedTitle = AttributedString(String(localized: "Retry"), attributes: AttributeContainer([.font: font]))
			action = onRetry
			enabled = true
		case .ready(let following, let isMutating):
			config = FollowButtonStyle(following: following, traits: profile.traitCollection).configuration
			action = onFollow
			enabled = !isMutating
		}
		let row = UIStackView(arrangedSubviews: [profile])
		row.axis = vertical ? .vertical : .horizontal
		row.alignment = vertical ? .leading : .center
		row.spacing = vertical ? AppSpacing.xs : 10
		if vertical { profile.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true }
		let button = ContentActionButton(configuration: config)
		button.addAction(UIAction { _ in action() }, for: .touchUpInside)
		button.isEnabled = enabled
		button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
		button.setContentHuggingPriority(.required, for: .horizontal)
		button.setContentCompressionResistancePriority(UILayoutPriority(751), for: .horizontal)
		let rel = relationship
		button.registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
			UITraitLegibilityWeight.self,
		]) { (btn: ContentActionButton, _) in
			switch rel {
			case .hidden:
				break
			case .failed:
				var updated = UIButton.Configuration.plain()
				updated.image = UIImage(systemName: "arrow.clockwise")
				updated.imagePadding = 6
				let font = UIKitFeedFont.font(for: .controlLabel, weight: .semibold, traitCollection: btn.traitCollection)
				updated.attributedTitle = AttributedString(String(localized: "Retry"), attributes: AttributeContainer([.font: font]))
				btn.configuration = updated
			case .ready(let following, _):
				btn.configuration = FollowButtonStyle(following: following, traits: btn.traitCollection).configuration
			}
		}
		row.addArrangedSubview(button)
		return row
	}
}
