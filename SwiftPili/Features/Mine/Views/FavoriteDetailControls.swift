import UIKit

@MainActor
final class FavoritePartitionBar: UIScrollView {
	private let stack = UIStackView()
	private var partitions: [FavoritePartitionCount] = []
	private var previousSelection: Int?
	private var previousSize: UIContentSizeCategory?
	private var previousAccent: UIColor?
	var onSelect: ((Int) -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		showsHorizontalScrollIndicator = false
		scrollsToTop = false
		contentInsetAdjustmentBehavior = .never
		stack.spacing = 8
		stack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(stack)
		let guide = contentLayoutGuide
		let height = stack.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor, constant: -12)
		height.priority = .init(999)
		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 6),
			stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
			stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
			stack.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -6),
			height,
		])
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(_ values: [FavoritePartitionCount], selected: Int, enabled: Bool) {
		isHidden = values.isEmpty && selected == 0
		guard !isHidden else { return }
		// Keep the all-partitions escape hatch if the last item in the active partition was removed.
		let all = FavoritePartitionCount(tid: 0, name: String(localized: "All Partitions"), count: 0)
		let next = [all] + values.filter { $0.tid != 0 }
		let accent = UIColor.biliAccent
		let size = traitCollection.preferredContentSizeCategory
		let rebuild = next != partitions
		let restyle = rebuild || previousAccent != accent || previousSize != size
		defer {
			previousSelection = selected
			previousAccent = accent
			previousSize = size
		}
		if rebuild {
			partitions = next
			stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
			for value in next {
				let button = UIButton(type: .system)
				button.accessibilityIdentifier = "favoriteDetail.partition.\(value.tid)"
				button.addAction(UIAction { [weak self] _ in
					UISelectionFeedbackGenerator().selectionChanged()
					self?.onSelect?(value.tid)
				}, for: .touchUpInside)
				stack.addArrangedSubview(button)
			}
		}
		for (value, view) in zip(partitions, stack.arrangedSubviews) {
			guard let button = view as? UIButton else { continue }
			if button.isEnabled != enabled { button.isEnabled = enabled }
			let active = value.tid == selected
			guard restyle || active != (value.tid == previousSelection) else { continue }
			var config: UIButton.Configuration = active ? .tinted() : .plain()
			config.cornerStyle = .capsule
			config.contentInsets = .init(top: 9, leading: 12, bottom: 9, trailing: 12)
			config.baseBackgroundColor = .biliAccent
			config.baseForegroundColor = active ? .biliAccent : .secondaryLabel
			config.title = value.tid == 0 ? value.name : "\(value.name)  \(value.count)"
			config.titleTextAttributesTransformer = .init { incoming in
				var result = incoming
				result.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
					for: .systemFont(ofSize: 15, weight: active ? .semibold : .regular)
				)
				return result
			}
			button.configuration = config
			button.accessibilityTraits = active ? [.button, .selected] : .button
		}
	}
}

@MainActor
final class FavoriteSelectionBar: UIVisualEffectView {
	enum Command { case organize, toggleAll, move, copy, later, remove }
	var onCommand: ((Command, UIButton) -> Void)?
	private let organize = UIButton(type: .system)
	private let toggle = UIButton(type: .system)
	private let count = UILabel()
	private let spinner = UIActivityIndicatorView(style: .medium)
	private let move = UIButton(type: .system)
	private let copyButton = UIButton(type: .system)
	private let later = UIButton(type: .system)
	private let remove = UIButton(type: .system)

	override init(effect: UIVisualEffect?) {
		super.init(effect: UIBlurEffect(style: .systemMaterial))
		let header = UIStackView(arrangedSubviews: [toggle, UIView(), count, spinner])
		header.alignment = .center
		header.spacing = 8
		let actions = UIStackView(arrangedSubviews: [move, copyButton, later, remove])
		actions.distribution = .fillEqually
		let stack = UIStackView(arrangedSubviews: [organize, header, actions])
		stack.axis = .vertical
		stack.spacing = 4
		stack.translatesAutoresizingMaskIntoConstraints = false
		contentView.addSubview(stack)
		let width = stack.widthAnchor.constraint(equalTo: safeAreaLayoutGuide.widthAnchor, constant: -24)
		width.priority = .defaultHigh
		let bottom = stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6)
		bottom.priority = .init(999)
		NSLayoutConstraint.activate([
			stack.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.centerXAnchor),
			stack.widthAnchor.constraint(lessThanOrEqualToConstant: LibraryRowMetrics.maximumContentWidth),
			width, stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8), bottom,
		])
		count.font = .preferredFont(forTextStyle: .subheadline)
		count.adjustsFontForContentSizeCategory = true
		count.textColor = .secondaryLabel
		count.numberOfLines = 0
		spinner.hidesWhenStopped = true
		configure(organize, .organize, String(localized: "Smart Batch Organize"), "slider.horizontal.3")
		configure(toggle, .toggleAll, String(localized: "Select All"), nil)
		configure(move, .move, String(localized: "Move"), "folder")
		configure(copyButton, .copy, String(localized: "Copy"), "doc.on.doc")
		configure(later, .later, String(localized: "Watch Later"), "clock")
		configure(remove, .remove, String(localized: "Remove"), "trash")
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private func configure(_ button: UIButton, _ command: Command, _ title: String, _ symbol: String?) {
		var config: UIButton.Configuration = command == .organize ? .tinted() : .plain()
		config.title = title
		config.image = symbol.flatMap { UIImage(systemName: $0) }
		config.imagePadding = 5
		config.titleAlignment = .center
		config.titleLineBreakMode = .byWordWrapping
		config.contentInsets = .init(top: 6, leading: 2, bottom: 6, trailing: 2)
		if command == .organize || command == .toggleAll {
			config.baseForegroundColor = .biliAccent
		} else {
			config.imagePlacement = .top
			config.baseForegroundColor = command == .remove ? .systemRed : .label
			config.titleTextAttributesTransformer = .init { incoming in
				var result = incoming
				result.font = .preferredFont(forTextStyle: .caption1)
				return result
			}
		}
		button.configuration = config
		button.accessibilityIdentifier = "favoriteDetail.\(command)"
		button.addAction(UIAction { [weak self, weak button] _ in
			guard let button else { return }
			self?.onCommand?(command, button)
		}, for: .touchUpInside)
	}

	func update(total: Int, selected: Int, hasPlayable: Bool, busy: Bool) {
		count.text = String(format: String(localized: "%lld selected"), selected)
		toggle.configuration?.title = total > 0 && total == selected
			? String(localized: "Deselect All") : String(localized: "Select All")
		count.isHidden = busy
		if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
		organize.isEnabled = !busy
		toggle.isEnabled = !busy && total > 0
		for button in [move, copyButton, later] { button.isEnabled = !busy && hasPlayable }
		remove.isEnabled = !busy && selected > 0
	}
}
