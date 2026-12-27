import UIKit

func downloadPercentText(_ fraction: Double) -> String {
	let epsilon = 1e-9
	let scaled = min(max(fraction, 0), 1) * 100 + epsilon
	let percent = min(max(Int(scaled.rounded(.down)), 0), 100)
	return percent.formatted(.percent)
}

func downloadPhaseWord(_ phase: DownloadManager.ActiveDownload.Phase) -> String {
	switch phase {
	case .queued: String(localized: "Waiting…")
	case .preparing: String(localized: "Preparing…")
	case .downloadingVideo, .downloadingAudio: String(localized: "Downloading")
	case .retryingVideo, .retryingAudio: String(localized: "Retrying…")
	case .validating: String(localized: "Validating…")
	case .committing: String(localized: "Saving…")
	case .paused: String(localized: "Paused")
	case .failed: ""
	}
}

func downloadRowLeftSlot(
	fraction: Double?, phase: DownloadManager.ActiveDownload.Phase
) -> String {
	fraction.map(downloadPercentText) ?? downloadPhaseWord(phase)
}

func downloadRowRightSlot(
	fraction: Double?, phase: DownloadManager.ActiveDownload.Phase, formattedSpeed: String?
) -> String {
	if let formattedSpeed { return formattedSpeed }
	return fraction != nil ? downloadPhaseWord(phase) : ""
}

extension DownloadManager.ActiveDownload {
	var capsuleHeadline: String {
		switch phase {
		case .downloadingVideo, .downloadingAudio:
			capsuleBarFraction.map(downloadPercentText) ?? downloadPhaseWord(phase)
		case .queued, .preparing, .retryingVideo, .retryingAudio, .validating, .committing:
			downloadPhaseWord(phase)
		case .failed, .paused: String(localized: "Downloading")
		}
	}

	var capsuleBarFraction: Double? {
		switch phase {
		case .downloadingVideo, .downloadingAudio:
			guard let fraction, fraction.isFinite else { return nil }
			return min(max(fraction, 0), 1)
		default: return nil
		}
	}

	var capsuleTrimmedTitle: String {
		title.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	@MainActor
	private static let speedFormatter: ByteCountFormatter = {
		let formatter = ByteCountFormatter()
		formatter.countStyle = .file
		return formatter
	}()

	@MainActor
	var capsuleSpeedText: String? {
		switch phase {
		case .downloadingVideo, .downloadingAudio:
			guard let value = speedBytesPerSecond, value.isFinite, value > 0 else { return nil }
			let rounded = value.rounded()
			let readableBytes = rounded >= Double(Int64.max) ? Int64.max : Int64(rounded)
			return "\(Self.speedFormatter.string(fromByteCount: readableBytes))/s"
		default:
			return nil
		}
	}
}

struct DownloadCapsuleSelection {
	let item: DownloadManager.ActiveDownload
	let activeIDs: [String]
	var othersInFlight: Int { activeIDs.count - 1 }

	init?(active: [DownloadManager.ActiveDownload]) {
		let inFlight = active.filter { !$0.phase.isResumable }
		guard let tracked = inFlight.first(where: { $0.phase.isActivelyRunning }) ?? inFlight.first else { return nil }
		item = tracked
		activeIDs = inFlight.map(\.id)
	}

	var accessibilityLabel: String {
		let summary = othersInFlight > 0
			? String(format: String(localized: "%@, and %lld more downloading"), item.capsuleHeadline, othersInFlight)
			: item.capsuleHeadline
		let title = item.capsuleTrimmedTitle
		return title.isEmpty ? summary : "\(title), \(summary)"
	}
}

struct DownloadCapsuleCollapseState: Equatable {
	private(set) var collapsedIDs: Set<String> = []

	func isCollapsed(_ id: String) -> Bool {
		collapsedIDs.contains(id)
	}

	mutating func setCollapsed(_ collapsed: Bool, for id: String) {
		if collapsed {
			collapsedIDs.insert(id)
		} else {
			collapsedIDs.remove(id)
		}
	}

	mutating func purge(activeIDs: [String]) {
		collapsedIDs.formIntersection(activeIDs)
	}
}

final class DownloadProgressCapsule: RootBottomSurface {
	private let showsSurface: Bool
	private let openButton = RootBottomButton(frame: .zero)
	private let collapseButton = RootBottomButton(symbol: "chevron.down", label: String(localized: "Collapse"))
	private let row = UIStackView()
	private let title = UILabel()
	private let headline = UILabel()
	private let speed = UILabel()
	private let divider = UIView()
	private let count = DownloadCountLabel()
	private let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
	private let leadingSpace = UIView()
	private let trailingSpace = UIView()
	private let ring = RootBottomProgressRing(diameter: 22, lineWidth: 2.25, iconSize: 8.5)
	private let spinner = UIActivityIndicatorView(style: .medium)
	private let progress = UIProgressView(progressViewStyle: .default)
	private var minimumHeight: NSLayoutConstraint?
	private var itemID: String?

	init(showsSurface: Bool) {
		self.showsSurface = showsSurface
		let container = UIStackView()
		super.init(content: container, showsSurface: showsSurface)
		container.addArrangedSubview(openButton)
		openButton.setContentHuggingPriority(UILayoutPriority(249), for: .horizontal)
		openButton.accessibilityHint = String(localized: "Open Downloads")
		openButton.capsuleHitArea = !showsSurface
		row.alignment = .center
		row.isUserInteractionEnabled = false
		row.insetsLayoutMarginsFromSafeArea = false
		if showsSurface {
			container.alignment = .center
			container.spacing = 10
			container.isLayoutMarginsRelativeArrangement = true
			container.insetsLayoutMarginsFromSafeArea = false
			container.directionalLayoutMargins = .init(top: 10, leading: 14, bottom: 10, trailing: 14)
			container.addArrangedSubview(collapseButton)
			collapseButton.accessibilityHint = String(localized: "Show a smaller progress indicator")
			let column = UIStackView(arrangedSubviews: [row, progress])
			column.axis = .vertical
			column.spacing = 6
			column.isUserInteractionEnabled = false
			column.pinToBottomControl(openButton)
			spinner.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
			row.addArrangedSubview(spinner)
		} else {
			row.isLayoutMarginsRelativeArrangement = true
			row.pinToBottomControl(openButton)
			minimumHeight = row.heightAnchor.constraint(greaterThanOrEqualToConstant: 40)
			minimumHeight?.isActive = true
			row.addArrangedSubview(ring)
		}

		title.font = UIKitFeedFont.systemFont(textStyle: .footnote, weight: .medium, traitCollection: traitCollection)
		title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		leadingSpace.widthAnchor.constraint(greaterThanOrEqualToConstant: 6).withBottomSpacingPriority()
		trailingSpace.widthAnchor.constraint(greaterThanOrEqualToConstant: 4).withBottomSpacingPriority()
		speed.font = UIKitFeedFont.systemFont(textStyle: .caption, monospacedDigit: true, traitCollection: traitCollection)
		speed.textColor = .secondaryLabel
		speed.setContentCompressionResistancePriority(UILayoutPriority(740), for: .horizontal)
		count.font = UIKitFeedFont.systemFont(textStyle: .caption2, weight: .semibold,
											  monospacedDigit: true, traitCollection: traitCollection)
		count.textColor = .secondaryLabel
		count.setContentCompressionResistancePriority(UILayoutPriority(760), for: .horizontal)
		for label in [title, headline, speed, count] { label.adjustsFontForContentSizeCategory = true }
		chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption2)
			.applying(UIImage.SymbolConfiguration(weight: .bold))
		chevron.tintColor = .tertiaryLabel
		chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
		divider.backgroundColor = AppDivider.standard.color
		AppDivider.constraint(for: divider, vertical: true).withBottomSpacingPriority()
		divider.heightAnchor.constraint(equalToConstant: 10).isActive = true
		for view in [title, leadingSpace, headline, divider, speed, trailingSpace, count, chevron] {
			row.addArrangedSubview(view)
		}
	}

	private struct LayoutStyleKey: Equatable {
		let showsSurface: Bool
		let compact: Bool
		let hasTitle: Bool
		let hasSpeed: Bool
		let hasOthers: Bool
		let category: UIContentSizeCategory
	}

	private var lastLayoutKey: LayoutStyleKey?

	func configure(_ selection: DownloadCapsuleSelection, accent: UIColor, inline: Bool,
				   accessibilitySize: Bool, animated: Bool, open: @escaping () -> Void,
				   collapse: @escaping () -> Void) {
		let item = selection.item
		let compact = !showsSurface && inline
		let text = item.capsuleTrimmedTitle
		let hasTitle = !compact && !text.isEmpty
		let speedText = compact || accessibilitySize ? nil : item.capsuleSpeedText
		let hasSpeed = speedText != nil
		let hasOthers = selection.othersInFlight > 0

		if title.text != text { title.text = text }
		let nextHeadline = item.capsuleHeadline
		if headline.text != nextHeadline { headline.text = nextHeadline }
		if speed.text != speedText { speed.text = speedText }
		let nextCount = "+\(selection.othersInFlight)"
		if count.text != nextCount { count.text = nextCount }

		let layoutKey = LayoutStyleKey(
			showsSurface: showsSurface,
			compact: compact,
			hasTitle: hasTitle,
			hasSpeed: hasSpeed,
			hasOthers: hasOthers,
			category: traitCollection.preferredContentSizeCategory
		)
		if lastLayoutKey != layoutKey {
			lastLayoutKey = layoutKey
			title.isHidden = !hasTitle
			leadingSpace.isHidden = !hasTitle
			trailingSpace.isHidden = hasTitle
			headline.textColor = hasTitle ? .secondaryLabel : .label
			headline.font = UIKitFeedFont.systemFont(
				textStyle: .footnote,
				weight: hasTitle || compact ? .semibold : .medium,
				monospacedDigit: true,
				traitCollection: traitCollection
			)
			speed.isHidden = !hasSpeed
			divider.isHidden = !hasSpeed
			count.isHidden = !hasOthers
			count.badged = !showsSurface && !compact
			row.spacing = showsSurface ? 6 : (compact ? 8 : 10)
			for view in [headline, divider, speed, count] {
				row.setCustomSpacing(hasTitle ? 5 : row.spacing, after: view)
			}
			if !showsSurface {
				let inset: CGFloat = compact ? 10 : 14
				row.directionalLayoutMargins = .init(top: 8, leading: inset, bottom: 8, trailing: inset)
				minimumHeight?.constant = compact ? 36 : 40
			}
		}

		openButton.accessibilityLabel = selection.accessibilityLabel
		if showsSurface {
			spinner.color = accent
			progress.progressTintColor = accent
			if let fraction = item.capsuleBarFraction {
				spinner.stopAnimating()
				progress.setProgress(Float(fraction), animated: animated && itemID == item.id && !progress.isHidden)
				progress.isHidden = false
			} else {
				progress.isHidden = true
				spinner.startAnimating()
			}
			itemID = item.id
			openButton.action = open
			collapseButton.action = collapse
		} else {
			ring.configure(item: item, accent: accent, animated: animated)
			openButton.action = open
		}
	}
}

private final class DownloadCountLabel: UILabel {
	var badged = false {
		didSet {
			guard oldValue != badged else { return }
			backgroundColor = badged ? .tertiarySystemFill : .clear
			clipsToBounds = badged
			invalidateIntrinsicContentSize()
		}
	}

	override var intrinsicContentSize: CGSize {
		let size = super.intrinsicContentSize
		return badged ? CGSize(width: size.width + 10, height: size.height + 4) : size
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		layer.cornerRadius = badged ? bounds.height / 2 : 0
	}

	override func drawText(in rect: CGRect) {
		super.drawText(in: badged ? rect.insetBy(dx: 5, dy: 2) : rect)
	}
}

private extension NSLayoutConstraint {
	func withBottomSpacingPriority() {
		// Hidden arranged subviews get a required zero-width constraint from UIStackView.
		priority = UILayoutPriority(999)
		isActive = true
	}
}
