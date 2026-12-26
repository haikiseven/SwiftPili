import Kingfisher
import UIKit

final class PortraitAvatarImageView: UIImageView {
	private var request: UIKitCoverPipeline.CoverRequest?

	override init(frame: CGRect) {
		super.init(frame: frame)
		clipsToBounds = true
		layer.borderWidth = 0.5
		layer.borderColor = UIColor.white.withAlphaComponent(0.25).cgColor
		backgroundColor = .white.withAlphaComponent(0.18)
		tintColor = .white.withAlphaComponent(0.84)
		isAccessibilityElement = false
	}

	required init?(coder: NSCoder) { fatalError() }

	func configure(url: String, size: CGFloat, scale: CGFloat) {
		let next = UIKitCoverPipeline.avatarRequest(urlString: url, pointSize: size, scale: scale)
		guard next != request else { return }
		cancel()
		layer.cornerRadius = size / 2
		if next.url == nil {
			request = next
			contentMode = .center
			image = UIImage(systemName: "person.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
		} else {
			UIKitCoverPipeline.apply(to: self, request: next, activeRequest: &request, setsDefaultBackground: false)
		}
	}

	func cancel() {
		UIKitCoverPipeline.cancel(on: self, activeRequest: &request)
	}
}

enum PagerBackdropDecoration {
	static let width: CGFloat = 64
	static let box = CGSize(width: width, height: 128)
	static let blurRadius: CGFloat = 2

	static func scale(from box: CGSize, toCover page: CGSize) -> CGFloat {
		guard box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0,
			  page.width.isFinite, page.height.isFinite, page.width > 0, page.height > 0
		else { return 1 }
		return max(page.width / box.width, page.height / box.height)
	}

	static func bottomGradient() -> CAGradientLayer {
		let layer = CAGradientLayer()
		layer.colors = [0, 0.32, 0.58].map { UIColor.black.withAlphaComponent($0).cgColor }
		layer.locations = [0, 0.55, 1]
		return layer
	}

	static func bottomFrame(in bounds: CGRect, safeBottom: CGFloat) -> CGRect {
		let height = PlayerPortraitChromePolicy.bottomGradientBaseHeight + max(0, safeBottom - 12)
		return CGRect(x: bounds.minX, y: bounds.maxY - height, width: bounds.width, height: height)
	}
}

final class PortraitPagerCoverView: UIView {
	struct Metadata: Equatable {
		let title: String
		let owner: String
		let avatar: String
		let showsDock: Bool
	}

	private let fill = UIImageView()
	private let artwork = UIImageView()
	private let gradient = PagerBackdropDecoration.bottomGradient()
	private let avatar = PortraitAvatarImageView(frame: .zero)
	private let owner = UILabel()
	private let title = UILabel()
	private var metadata: Metadata?
	private var request: UIKitCoverPipeline.CoverRequest?
	private var pending: UIKitCoverPipeline.CoverRequest?
	private var displayScale: CGFloat = 1
	private var retired = false

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = false
		clipsToBounds = true
		backgroundColor = .black
		addSubview(fill)
		addSubview(artwork)
		layer.addSublayer(gradient)
		addSubview(avatar)
		title.numberOfLines = 2
		for label in [owner, title] {
			addSubview(label)
			let font = UIFont.systemFont(ofSize: 15, weight: label === owner ? .semibold : .medium)
			label.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: font)
			label.adjustsFontForContentSizeCategory = true
			label.textColor = .white.withAlphaComponent(label === owner ? 1 : 0.95)
			label.layer.shadowColor = UIColor.black.cgColor
			label.layer.shadowOpacity = 0.45
			label.layer.shadowRadius = 2
			label.layer.shadowOffset = CGSize(width: 0, height: 1)
		}
	}

	required init?(coder: NSCoder) { fatalError() }

	func configure(url: String, pageSize: CGSize, budget: CGSize, scale: CGFloat, metadata: Metadata?) {
		guard !retired else { return }
		displayScale = scale
		self.metadata = metadata
		let name = metadata?.owner ?? ""
		owner.text = name.isEmpty || name.hasPrefix("@") ? name : "@\(name)"
		title.text = metadata?.title
		avatar.isHidden = name.isEmpty
		owner.isHidden = name.isEmpty
		title.isHidden = metadata?.title.isEmpty != false
		gradient.isHidden = metadata == nil
		accessibilityElementsHidden = metadata == nil
		if !url.isEmpty, [pageSize.width, pageSize.height, budget.width, budget.height].allSatisfy({ $0.isFinite && $0 > 1 }) {
			pending = UIKitCoverPipeline.request(urlString: url, drawnBox: budget, displayMode: .entire, scale: scale)
		} else {
			pending = nil
		}
		syncImages()
		setNeedsLayout()
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		syncImages()
	}

	func detach() {
		retired = true
		pending = nil
		metadata = nil
		syncImages()
	}

	private func syncImages() {
		let active = window != nil && !retired
		if active, let metadata, !metadata.owner.isEmpty {
			avatar.configure(url: metadata.avatar, size: 28, scale: displayScale)
		} else {
			avatar.cancel()
		}
		let next = active ? pending : nil
		guard next != request else { return }
		let changedSource = next?.sourceURL != request?.sourceURL
		UIKitCoverPipeline.cancel(on: artwork, activeRequest: &request)
		if changedSource {
			fill.kf.cancelDownloadTask()
			fill.kf.setImage(with: nil as URL?)
		}
		guard let next, next.url != nil else { return }
		UIKitCoverPipeline.apply(to: artwork, request: next, activeRequest: &request, setsDefaultBackground: false)
		guard changedSource else { return }
		let box = PagerBackdropDecoration.box
		let background = UIKitCoverPipeline.request(urlString: next.sourceURL, drawnBox: box, scale: 1)
		let processor = AmbientImageProcessor(tile: nil, radius: PagerBackdropDecoration.blurRadius, box: box, saturation: 1)
		fill.kf.setImage(with: background.url, options: [
			.processor(processor), .cacheSerializer(UIKitCoverPipeline.CoverSerializer.shared),
			.scaleFactor(1), .onlyLoadFirstFrame,
		])
	}

	override func safeAreaInsetsDidChange() {
		super.safeAreaInsetsDidChange()
		setNeedsLayout()
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let box = PagerBackdropDecoration.box
		let scale = PagerBackdropDecoration.scale(from: box, toCover: bounds.size)
		fill.bounds.size = CGSize(width: box.width * scale, height: box.height * scale)
		fill.center = CGPoint(x: bounds.midX, y: bounds.midY)
		artwork.frame = bounds
		guard let metadata else { return }
		let bottom = window?.safeAreaInsets.bottom ?? safeAreaInsets.bottom
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		gradient.frame = PagerBackdropDecoration.bottomFrame(in: bounds, safeBottom: bottom)
		CATransaction.commit()
		let clearance = PlayerPortraitChromePolicy.metadataBottomClearance(bottomSafeArea: bottom, showsDanmakuDock: metadata.showsDock)
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		let width = max(0, bounds.width - 92)
		let x: CGFloat = rtl ? 76 : 16
		var y = bounds.maxY - clearance - 24
		if !title.isHidden {
			let height = ceil(title.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
			y -= height + 8
			title.frame = CGRect(x: x, y: y, width: width, height: height)
		}
		let ownerHeight = max(28, ceil(owner.font.lineHeight))
		y -= ownerHeight + 8
		avatar.frame = CGRect(x: rtl ? x + width - 28 : x, y: y + (ownerHeight - 28) / 2, width: 28, height: 28)
		owner.frame = CGRect(x: rtl ? x : x + 35, y: y, width: max(0, width - 35), height: ownerHeight)
	}
}
