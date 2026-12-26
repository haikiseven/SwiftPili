import UIKit

final class VideoShareStudioPreview: UIView, UIContextMenuInteractionDelegate {
	let poster = UIImageView()
	private let shadow = UIView()
	private let loading = UIActivityIndicatorView(style: .medium)
	private let refresh = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
	private let spinner = UIActivityIndicatorView(style: .medium)
	var posterMenu: (() -> UIMenu?)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		shadow.layer.shadowColor = UIColor.black.cgColor
		shadow.layer.shadowOpacity = 0.20
		shadow.layer.shadowRadius = 18
		shadow.layer.shadowOffset = CGSize(width: 0, height: 8)
		addSubview(shadow)
		poster.contentMode = .scaleAspectFit
		poster.layer.cornerRadius = 20
		poster.layer.cornerCurve = .continuous
		poster.clipsToBounds = true
		poster.layer.borderWidth = 0.5
		poster.isUserInteractionEnabled = true
		poster.addInteraction(UIContextMenuInteraction(delegate: self))
		shadow.addSubview(poster)
		addSubview(loading)
		refresh.clipsToBounds = true
		refresh.layer.cornerRadius = 16
		refresh.isUserInteractionEnabled = false
		spinner.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
		refresh.contentView.addSubview(spinner)
		addSubview(refresh)
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in
			view.poster.layer.borderColor = UIColor.label.withAlphaComponent(0.08).resolvedColor(with: view.traitCollection).cgColor
		}
		update(image: nil, rendering: true)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func layoutSubviews() {
		super.layoutSubviews()
		loading.center = CGPoint(x: bounds.midX, y: bounds.midY)
		let x = effectiveUserInterfaceLayoutDirection == .rightToLeft ? 10 : bounds.width - 42
		refresh.frame = CGRect(x: x, y: 10, width: 32, height: 32)
		spinner.center = CGPoint(x: 16, y: 16)
		guard let size = poster.image?.size, size.width > 0, size.height > 0 else { return }
		let scale = min(bounds.width / size.width, max(0, bounds.height - 8) / size.height)
		shadow.bounds.size = CGSize(width: size.width * scale, height: size.height * scale)
		shadow.center = loading.center
		poster.frame = shadow.bounds
		poster.layer.borderColor = UIColor.label.withAlphaComponent(0.08).resolvedColor(with: traitCollection).cgColor
	}

	func update(image: UIImage?, rendering: Bool) {
		let firstImage = poster.image == nil && image != nil
		poster.image = image
		shadow.isHidden = image == nil
		if image == nil && rendering { loading.startAnimating() } else { loading.stopAnimating() }
		refresh.isHidden = image == nil || !rendering
		if refresh.isHidden { spinner.stopAnimating() } else { spinner.startAnimating() }
		setNeedsLayout()
		guard firstImage, !AppMotionPreferences.current.reducesGeometry else { return }
		shadow.alpha = 0
		shadow.transform = CGAffineTransform(scaleX: 0.98, y: 0.98)
		UIView.animate(springDuration: 0.28) {
			self.shadow.alpha = 1
			self.shadow.transform = .identity
		}
	}

	func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
								configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
		guard poster.image != nil, let menu = posterMenu?() else { return nil }
		return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
	}
}
