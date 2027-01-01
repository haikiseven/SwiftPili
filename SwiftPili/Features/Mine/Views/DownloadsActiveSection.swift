import UIKit

enum DownloadsTaskAction: Equatable {
	case pause, resume, retry, details(String), cancel

	var title: String {
		switch self {
		case .pause: String(localized: "Pause")
		case .resume: String(localized: "Resume")
		case .retry: String(localized: "Retry")
		case .details: String(localized: "View Details")
		case .cancel: String(localized: "Cancel")
		}
	}

	var accessibilityLabel: String {
		switch self {
		case .pause: String(localized: "Pause download")
		case .resume: String(localized: "Resume download")
		case .retry: String(localized: "Retry download")
		case .details, .cancel: title
		}
	}

	var symbol: String {
		switch self {
		case .pause: "pause.fill"
		case .resume: "play.fill"
		case .retry: "arrow.clockwise"
		case .details: "exclamationmark.circle"
		case .cancel: "xmark"
		}
	}
}

struct DownloadsTaskProgress {
	let fraction: Double?
	let left: String
	let right: String
	let bytes: String?
	let showsSpinner: Bool
	let showsClock: Bool
	let error: String?

	@MainActor
	init(_ task: DownloadManager.ActiveDownload) {
		if case .failed(let message) = task.phase { error = message } else { error = nil }
		fraction = error == nil ? task.fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil } : nil
		showsClock = task.phase == .queued
		showsSpinner = fraction == nil && task.phase.isActivelyRunning
		left = downloadRowLeftSlot(fraction: fraction, phase: task.phase)
		let speed: String?
		if task.phase.isActivelyRunning, let value = task.speedBytesPerSecond, value.isFinite, value >= 0 {
			let rounded = value.rounded()
			let readable = rounded >= Double(Int64.max) ? Int64.max : Int64(rounded)
			speed = "\(DownloadsView.byteString(readable))/s"
		} else {
			speed = nil
		}
		right = downloadRowRightSlot(fraction: fraction, phase: task.phase, formattedSpeed: speed)
		let transferred = max(0, task.bytesTransferred)
		if error != nil {
			bytes = nil
		} else if let expected = task.expectedBytes, expected > 0 {
			bytes = "\(DownloadsView.byteString(min(transferred, expected))) / \(DownloadsView.byteString(expected))"
		} else {
			bytes = transferred > 0 ? DownloadsView.byteString(transferred) : nil
		}
	}
}

extension DownloadManager.ActiveDownload {
	func matchesDownloadsQuery(_ query: String) -> Bool {
		query.isEmpty || title.localizedCaseInsensitiveContains(query)
			|| ownerName.localizedCaseInsensitiveContains(query)
	}

	/// The task without the transfer numbers that every progress tick republishes.
	var downloadsStructure: DownloadManager.ActiveDownload {
		var structure = self
		structure.bytesTransferred = 0
		structure.expectedBytes = nil
		structure.fraction = nil
		structure.speedBytesPerSecond = nil
		structure.fractionIsEstimated = false
		return structure
	}

	var downloadsActions: [DownloadsTaskAction] {
		switch phase {
		case .failed(let message): [.retry, .details(message), .cancel]
		case .paused: [.resume, .cancel]
		default: [.pause, .cancel]
		}
	}
}

final class DownloadsTaskCard: UIView, UIContextMenuInteractionDelegate {
	private let cover = UIKitCoverBoxView()
	private let duration = UIKitDurationBadge()
	private let title = UILabel()
	private let owner = UILabel()
	private let clock = UIImageView(image: UIImage(systemName: "clock"))
	private let left = UILabel()
	private let right = UILabel()
	private let bytes = UILabel()
	private let status = UIStackView()
	private let metadata = UIStackView()
	private let details = UIStackView()
	private let heading = UIStackView()
	private let transfer = UIStackView()
	let progress = UIProgressView(progressViewStyle: .default)
	let spinner = UIActivityIndicatorView(style: .medium)
	let failure = UIButton(type: .system)
	private let failureTitle = UILabel()
	let failureReason = UILabel()
	let primary = UIButton(type: .system)
	let more = ContentActionButton(type: .custom)
	private var task: DownloadManager.ActiveDownload?
	private var presentation: CoverPresentation?
	private var accent: UIColor?
	private var measuredLayout: CardLayout?
	var onAction: ((String, DownloadsTaskAction) -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		cover.configureStyle(cornerRadius: AppRadius.thumbnail, scrim: .none, showsBorder: false)
		duration.translatesAutoresizingMaskIntoConstraints = false
		cover.addSubview(duration)
		addSubview(cover)
		addSubview(heading)
		addSubview(details)
		addSubview(more)
		title.numberOfLines = 2
		title.lineBreakMode = .byTruncatingTail
		owner.textColor = .secondaryLabel
		clock.tintColor = .secondaryLabel
		clock.isAccessibilityElement = false
		clock.setContentHuggingPriority(.required, for: .horizontal)
		left.textColor = .label
		right.textColor = .secondaryLabel
		right.setContentHuggingPriority(.defaultHigh, for: .horizontal)
		bytes.textColor = .secondaryLabel
		for label in [left, right, bytes] { label.numberOfLines = 0 }
		left.accessibilityIdentifier = "downloads.task.progress"
		right.accessibilityIdentifier = "downloads.task.rateOrPhase"
		bytes.accessibilityIdentifier = "downloads.task.bytes"
		progress.isAccessibilityElement = false
		spinner.hidesWhenStopped = true
		spinner.setContentHuggingPriority(.required, for: .horizontal)
		status.spacing = AppSpacing.xs
		status.alignment = .center
		status.addArrangedSubview(left)
		status.addArrangedSubview(right)
		metadata.spacing = AppSpacing.xs
		metadata.alignment = .center
		metadata.addArrangedSubview(clock)
		metadata.addArrangedSubview(spinner)
		metadata.addArrangedSubview(status)
		heading.axis = .vertical
		heading.spacing = AppSpacing.xs
		heading.addArrangedSubview(title)
		heading.addArrangedSubview(owner)
		transfer.axis = .vertical
		transfer.spacing = AppSpacing.tight
		for view in [metadata, progress, bytes, failure] { transfer.addArrangedSubview(view) }
		details.addArrangedSubview(transfer)
		details.addArrangedSubview(primary)
		primary.setContentHuggingPriority(.init(999), for: .horizontal)
		primary.setContentCompressionResistancePriority(.init(999), for: .horizontal)
		let minimumFailureHeight = failure.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
		minimumFailureHeight.priority = .init(999)
		NSLayoutConstraint.activate([
			primary.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
			primary.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
			minimumFailureHeight,
			duration.trailingAnchor.constraint(equalTo: cover.trailingAnchor, constant: -5),
			duration.bottomAnchor.constraint(equalTo: cover.bottomAnchor, constant: -5),
		])
		more.setImage(NavigationButtonStyle.moreImage, for: .normal)
		more.tintColor = .secondaryLabel
		more.accessibilityLabel = String(localized: "Download actions")
		more.showsMenuAsPrimaryAction = true
		addInteraction(UIContextMenuInteraction(delegate: self))
		primary.addAction(UIAction { [weak self] _ in
			guard let self, let action = self.task?.downloadsActions.first else { return }
			self.performAction(action)
		}, for: .touchUpInside)
		failureTitle.text = String(localized: "Download Failed")
		failureTitle.textColor = .systemRed
		failureReason.textColor = .secondaryLabel
		for label in [failureTitle, failureReason] {
			label.numberOfLines = 0
			label.isAccessibilityElement = false
		}
		let warning = UIImageView(image: UIImage(systemName: "exclamationmark.circle.fill"))
		warning.tintColor = .systemRed
		warning.setContentHuggingPriority(.required, for: .horizontal)
		let headline = UIStackView(arrangedSubviews: [warning, failureTitle])
		headline.spacing = AppSpacing.xs
		headline.alignment = .center
		let message = UIStackView(arrangedSubviews: [headline, failureReason])
		message.axis = .vertical
		message.spacing = AppSpacing.xs
		message.isUserInteractionEnabled = false
		message.translatesAutoresizingMaskIntoConstraints = false
		failure.addSubview(message)
		// The transfer stack collapses this button to zero height for healthy tasks.
		let messageBottom = message.bottomAnchor.constraint(equalTo: failure.bottomAnchor)
		messageBottom.priority = .init(999)
		NSLayoutConstraint.activate([
			message.leadingAnchor.constraint(equalTo: failure.leadingAnchor),
			message.trailingAnchor.constraint(equalTo: failure.trailingAnchor),
			message.topAnchor.constraint(equalTo: failure.topAnchor),
			messageBottom,
		])
		failure.accessibilityHint = String(localized: "View Details")
		failure.addAction(UIAction { [weak self] _ in
			guard let self, case .failed(let message) = self.task?.phase else { return }
			self.performAction(.details(message))
		}, for: .touchUpInside)
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitHorizontalSizeClass.self,
								 UITraitUserInterfaceStyle.self]) { (view: DownloadsTaskCard, _) in
			view.updateStyle()
		}
		updateStyle()
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	private func updateStyle() {
		title.font = UIKitFeedFont.font(for: .libraryRowTitle, weight: .semibold, traitCollection: traitCollection)
		title.numberOfLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 0 : 2
		owner.numberOfLines = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 0 : 2
		owner.font = UIKitFeedFont.font(for: .libraryRowMeta, traitCollection: traitCollection)
		clock.preferredSymbolConfiguration = .init(textStyle: .caption2)
		left.font = UIKitFeedFont.font(for: .libraryRowMeta, weight: .semibold, monospacedDigit: true, traitCollection: traitCollection)
		right.font = UIKitFeedFont.font(for: .libraryRowMeta, monospacedDigit: true, traitCollection: traitCollection)
		bytes.font = UIKitFeedFont.font(for: .libraryRowFooter, monospacedDigit: true, traitCollection: traitCollection)
		failureTitle.font = UIKitFeedFont.font(for: .libraryRowMeta, weight: .semibold, traitCollection: traitCollection)
		failureReason.font = UIKitFeedFont.font(for: .libraryRowMeta, traitCollection: traitCollection)
		if let task { updateBadges(task) }
		measuredLayout = nil
		setNeedsLayout()
	}

	private func updateBadges(_ task: DownloadManager.ActiveDownload) {
		duration.configure(duration: task.durationSeconds, traits: traitCollection)
		owner.text = [task.qualityLabel, task.ownerName].filter { !$0.isEmpty }.joined(separator: "  ")
		owner.isHidden = owner.text?.isEmpty != false
	}

	func configure(_ item: DownloadManager.ActiveDownload, presentation: CoverPresentation, accent: UIColor) {
		let previous = task
		let tintChanged = self.accent != accent
		guard previous != item || self.presentation != presentation || tintChanged else { return }
		task = item
		self.presentation = presentation
		self.accent = accent
		if previous?.title != item.title { title.text = item.title }
		if previous?.qualityLabel != item.qualityLabel || previous?.durationSeconds != item.durationSeconds ||
			previous?.ownerName != item.ownerName {
			updateBadges(item)
		}
		let state = DownloadsTaskProgress(item)
		progress.isHidden = state.fraction == nil
		progress.progress = Float(state.fraction ?? 0)
		progress.progressTintColor = item.phase.isActivelyRunning ? accent : .secondaryLabel
		progress.trackTintColor = .tertiarySystemFill
		spinner.color = accent
		if state.showsSpinner { spinner.startAnimating() } else { spinner.stopAnimating() }
		clock.isHidden = !state.showsClock
		metadata.isHidden = state.error != nil
		left.text = item.fractionIsEstimated && state.fraction != nil ? "≈ " + state.left : state.left
		left.accessibilityLabel = left.text
		left.accessibilityValue = state.fraction != nil && state.right != downloadPhaseWord(item.phase)
			? downloadPhaseWord(item.phase) : nil
		right.text = state.right
		right.isHidden = state.right.isEmpty
		bytes.text = state.bytes
		bytes.isHidden = state.bytes == nil
		if previous?.downloadsActions != item.downloadsActions || previous?.id != item.id || tintChanged {
			updateActions(item, accent: accent, error: state.error)
		}
		measuredLayout = nil
		setNeedsLayout()
	}

	private func updateActions(_ item: DownloadManager.ActiveDownload, accent: UIColor, error: String?) {
		let actions = item.downloadsActions
		guard let action = actions.first else { return }
		var config = UIButton.Configuration.plain()
		config.contentInsets = .zero
		config.baseForegroundColor = accent
		config.image = UIImage(systemName: action.symbol)
		primary.configuration = config
		primary.accessibilityLabel = action.accessibilityLabel
		failure.isHidden = error == nil
		failureReason.text = error
		failure.accessibilityLabel = error.map { [String(localized: "Download Failed"), $0].joined(separator: ", ") }
		let id = item.id
		more.menu = UIMenu(children: actions.map { action in
			let entry = UIAction(title: action.title, image: UIImage(systemName: action.symbol),
								 attributes: action == .cancel ? .destructive : []) { [weak self] _ in
				guard self?.task?.id == id else { return }
				self?.performAction(action)
			}
			entry.accessibilityLabel = action.accessibilityLabel
			return entry
		})
	}

	private func performAction(_ action: DownloadsTaskAction) {
		guard let task, task.downloadsActions.contains(action) else { return }
		onAction?(task.id, action)
	}

	func contextMenuInteraction(
		_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
	) -> UIContextMenuConfiguration? {
		UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in self?.more.menu }
	}

	func detach() {
		task = nil
		onAction = nil
		more.menu = nil
		spinner.stopAnimating()
		cover.resetCover()
	}

	private struct CardLayout {
		let size: CGSize
		let cover: CGRect
		let heading: CGRect
		let details: CGRect
	}

	private func layout(width: CGFloat) -> CardLayout {
		if let measuredLayout, measuredLayout.size.width == width { return measuredLayout }
		let inset = AppSpacing.xs
		let content = width
		let titleArea = max(1, content - DownloadsView.trailingMenuTitleInset)
		let accessible = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		let gap = RowGeometry.coverToTextSpacing
		let coverWidth = min(titleArea, LibraryRowMetrics.coverWidth(
			columnWidth: content, isRegularWidth: traitCollection.horizontalSizeClass == .regular))
		let image = presentation?.size(width: coverWidth) ?? .zero
		let vertical = accessible || titleArea - image.width - gap < 96
		let textOffset = vertical ? 0 : image.width + gap
		let textWidth = vertical ? content : max(1, titleArea - textOffset)
		func height(_ view: UIView, _ width: CGFloat) -> CGFloat {
			ceil(view.systemLayoutSizeFitting(CGSize(width: width, height: 0),
				withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height)
		}
		let textHeight = height(heading, textWidth)
		let textTop = vertical ? image.height + AppSpacing.s : 0
		let inline = !vertical && content - textOffset >= 194
		let detailsWidth = inline ? content - textOffset : content
		let bodyTop = inset + (inline ? textHeight : max(image.height, textTop + textHeight)) + AppSpacing.xs
		let actionWidth = max(44, primary.intrinsicContentSize.width)
		let stacked = accessible || detailsWidth - actionWidth - AppSpacing.m < 130
		details.axis = stacked ? .vertical : .horizontal
		details.spacing = stacked ? AppSpacing.s : AppSpacing.m
		details.alignment = stacked ? .fill : .center
		let available = stacked ? detailsWidth : detailsWidth - actionWidth - details.spacing
		let iconWidth: CGFloat = clock.isHidden && !spinner.isAnimating ? 0 : 24
		let wrap = !right.isHidden && left.intrinsicContentSize.width + right.intrinsicContentSize.width
			+ status.spacing + iconWidth > available
		status.axis = wrap ? .vertical : .horizontal
		status.alignment = wrap ? .leading : .center
		let transferHeight = height(details, detailsWidth)
		let result = CardLayout(
			size: CGSize(width: width, height: ceil(max(inset + image.height, bodyTop + transferHeight) + inset)),
			cover: CGRect(origin: CGPoint(x: 0, y: inset), size: image),
			heading: CGRect(x: textOffset, y: inset + textTop, width: textWidth, height: textHeight),
			details: CGRect(x: content - detailsWidth, y: bodyTop, width: detailsWidth, height: transferHeight)
		)
		measuredLayout = result
		return result
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize { layout(width: size.width).size }

	override func layoutSubviews() {
		super.layoutSubviews()
		guard let task, let presentation, bounds.width > 0 else { return }
		let geometry = layout(width: bounds.width)
		let image = geometry.cover.size
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		func frame(_ rect: CGRect) -> CGRect {
			guard rtl else { return rect }
			return CGRect(x: bounds.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
		}
		cover.frame = frame(geometry.cover)
		heading.frame = frame(geometry.heading)
		details.frame = frame(geometry.details)
		more.frame = CGRect(x: rtl ? 0 : bounds.width - 44, y: 0, width: 44, height: 44)
		cover.setCover(request: UIKitCoverPipeline.request(
			sources: VideoCoverSources(widescreen: task.coverURL), drawnBox: image,
			presentation: presentation, scale: traitCollection.displayScale
		))
	}
}

enum DownloadsActiveBatchAction: Equatable {
	case pauseAll, resumeAll
}

struct DownloadsActiveSummary: Equatable {
	let totalCount: Int
	let runningCount: Int
	let pausedCount: Int
	let failedCount: Int
	let fraction: Double?
	let speedBytesPerSecond: Double?
	let estimatedRemainingSeconds: TimeInterval?
	let canPause: Bool
	let canResume: Bool

	@MainActor
	init(_ tasks: [DownloadManager.ActiveDownload]) {
		totalCount = tasks.count
		var running = 0
		var paused = 0
		var failed = 0
		var speedSum: Double = 0
		var knownExpected = 0.0
		var knownTransferred = 0.0
		var fractionSum: Double = 0
		var fractionCount = 0
		var pauseable = false
		var resumable = false

		for task in tasks {
			if !task.phase.isResumable { pauseable = true }
			if task.phase.isResumable { resumable = true }
			switch task.phase {
			case .failed:
				failed += 1
			case .paused:
				paused += 1
			case .queued:
				break
			default:
				if task.phase.isActivelyRunning {
					running += 1
					if let speed = task.speedBytesPerSecond, speed.isFinite, speed > 0 {
						speedSum += speed
					}
				}
			}
			if case .failed = task.phase { continue }
			if let expected = task.expectedBytes, expected > 0 {
				knownExpected += Double(expected)
				knownTransferred += Double(min(max(0, task.bytesTransferred), expected))
			}
			if let value = task.fraction, value.isFinite {
				fractionSum += min(1, max(0, value))
				fractionCount += 1
			}
		}

		runningCount = running
		pausedCount = paused
		failedCount = failed
		canPause = pauseable
		canResume = resumable
		speedBytesPerSecond = speedSum.isFinite && speedSum > 0 ? speedSum : nil
		if knownExpected > 0 {
			fraction = min(1, max(0, knownTransferred / knownExpected))
			let remainingBytes = max(0, knownExpected - knownTransferred)
			if speedSum > 0, remainingBytes > 0, speedSum.isFinite {
				let estimate = remainingBytes / speedSum
				// The localized ETA uses 32-bit format arguments. Fall back to progress when unrepresentable.
				estimatedRemainingSeconds = estimate <= Double(Int32.max) ? estimate : nil
			} else {
				estimatedRemainingSeconds = nil
			}
		} else if fractionCount > 0 {
			fraction = fractionSum / Double(fractionCount)
			estimatedRemainingSeconds = nil
		} else {
			fraction = nil
			estimatedRemainingSeconds = nil
		}
	}

	var headline: String {
		if runningCount > 0 {
			return String(format: String(localized: "Downloading %lld videos"), totalCount)
		}
		if failedCount == totalCount && totalCount > 0 {
			return String(format: String(localized: "%lld downloads failed"), failedCount)
		}
		if pausedCount > 0 {
			return String(format: String(localized: "Paused %lld downloads"), totalCount)
		}
		return String(format: String(localized: "Queued %lld downloads"), totalCount)
	}

	var failureBadgeText: String? {
		guard failedCount > 0, failedCount < totalCount else { return nil }
		return String(format: String(localized: "%lld failed"), failedCount)
	}

	@MainActor
	var detailText: String {
		var parts: [String] = []
		if let speed = speedBytesPerSecond, speed.isFinite, speed > 0 {
			let rounded = speed.rounded()
			let readable = rounded >= Double(Int64.max) ? Int64.max : Int64(rounded)
			parts.append("\(DownloadsView.byteString(readable))/s")
		}
		if let eta = estimatedRemainingSeconds, eta.isFinite, eta >= 1 {
			parts.append(Self.formatETA(eta))
		} else if let fraction {
			parts.append(downloadPercentText(fraction))
		}
		if parts.isEmpty {
			if failedCount == totalCount {
				return String(localized: "Tap to inspect or retry")
			}
			return String(localized: "Tap to view queue")
		}
		return parts.joined(separator: "  ")
	}

	private static func formatETA(_ seconds: TimeInterval) -> String {
		let total = Int(seconds.rounded(.up))
		if total < 60 {
			return String(format: String(localized: "About %ds left"), max(1, total))
		}
		let minutes = (total + 59) / 60
		if minutes < 60 {
			return String(format: String(localized: "About %d min left"), minutes)
		}
		let hours = minutes / 60
		let remMinutes = minutes % 60
		if remMinutes == 0 {
			return String(format: String(localized: "About %dh left"), hours)
		}
		return String(format: String(localized: "About %dh %dm left"), hours, remMinutes)
	}
}

final class DownloadsActiveSummaryCard: UIView {
	let toggleButton = UIButton(type: .custom)
	let actionButton = UIButton(type: .system)
	private let ringTrack = CAShapeLayer()
	private let ringFill = CAShapeLayer()
	private let titleLabel = UILabel()
	private let failureBadge = UIKitMediaBadgeView()
	private let detailLabel = UILabel()
	private let chevron = UIImageView()
	private let titleRow = UIStackView()
	private let textStack = UIStackView()
	private var summary: DownloadsActiveSummary?
	private var accent: UIColor = .biliAccent
	private var isExpanded = false
	var onToggleExpanded: (() -> Void)?
	var onBatchAction: ((DownloadsActiveBatchAction) -> Void)?

	override init(frame: CGRect) {
		super.init(frame: frame)
		accessibilityIdentifier = "downloads.activeSummary"
		ringTrack.fillColor = UIColor.clear.cgColor
		ringTrack.lineWidth = 2.75
		ringFill.fillColor = UIColor.clear.cgColor
		ringFill.lineWidth = 2.75
		ringFill.lineCap = .round
		actionButton.layer.addSublayer(ringTrack)
		actionButton.layer.addSublayer(ringFill)
		actionButton.accessibilityIdentifier = "downloads.activeSummary.batchAction"
		actionButton.addAction(UIAction { [weak self] _ in
			guard let self, let summary else { return }
			if summary.canPause {
				onBatchAction?(.pauseAll)
			} else if summary.canResume {
				onBatchAction?(.resumeAll)
			}
		}, for: .touchUpInside)

		titleLabel.numberOfLines = 1
		titleLabel.lineBreakMode = .byTruncatingTail
		titleLabel.textColor = .label
		detailLabel.numberOfLines = 1
		detailLabel.lineBreakMode = .byTruncatingTail
		detailLabel.textColor = .secondaryLabel
		failureBadge.setContentHuggingPriority(.required, for: .horizontal)
		failureBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

		titleRow.spacing = AppSpacing.xs
		titleRow.alignment = .center
		titleRow.addArrangedSubview(titleLabel)
		titleRow.addArrangedSubview(failureBadge)

		textStack.axis = .vertical
		textStack.spacing = 2
		textStack.isUserInteractionEnabled = false
		textStack.addArrangedSubview(titleRow)
		textStack.addArrangedSubview(detailLabel)

		chevron.tintColor = .tertiaryLabel
		chevron.contentMode = .scaleAspectFit
		chevron.isUserInteractionEnabled = false

		toggleButton.accessibilityIdentifier = "downloads.activeSummary.toggle"
		toggleButton.addAction(UIAction { [weak self] _ in self?.onToggleExpanded?() }, for: .touchUpInside)

		addSubview(toggleButton)
		addSubview(actionButton)
		addSubview(textStack)
		addSubview(chevron)

		registerForTraitChanges([
			UITraitUserInterfaceStyle.self,
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitVerticalSizeClass.self,
		]) { (view: DownloadsActiveSummaryCard, _) in
			view.updateStyle()
		}
		updateStyle()
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func configure(_ summary: DownloadsActiveSummary, expanded: Bool, accent: UIColor) {
		self.summary = summary
		self.isExpanded = expanded
		self.accent = accent
		titleLabel.text = summary.headline
		detailLabel.text = summary.detailText
		if let badgeText = summary.failureBadgeText {
			failureBadge.isHidden = false
			failureBadge.configurePill(
				text: badgeText,
				backgroundColor: UIColor.systemRed.withAlphaComponent(0.14),
				textColor: .systemRed,
				traitCollection: traitCollection
			)
		} else {
			failureBadge.isHidden = true
		}
		let symbolName: String
		let symbolTint: UIColor
		if summary.canPause {
			symbolName = "pause.fill"
			symbolTint = accent
			actionButton.accessibilityLabel = String(localized: "Pause All")
		} else if summary.failedCount > 0 && summary.pausedCount == 0 {
			symbolName = "arrow.clockwise"
			symbolTint = .systemRed
			actionButton.accessibilityLabel = String(localized: "Resume All")
		} else {
			symbolName = "play.fill"
			symbolTint = accent
			actionButton.accessibilityLabel = String(localized: "Resume All")
		}
		let symbolConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
		actionButton.setImage(UIImage(systemName: symbolName, withConfiguration: symbolConfig), for: .normal)
		actionButton.tintColor = symbolTint
		actionButton.isEnabled = summary.canPause || summary.canResume
		chevron.image = UIImage(systemName: expanded ? "chevron.up" : "chevron.down",
								withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
		toggleButton.accessibilityLabel = [summary.headline, summary.failureBadgeText, summary.detailText]
			.compactMap { $0 }.joined(separator: ", ")
		toggleButton.accessibilityHint = expanded
			? String(localized: "Collapse active downloads")
			: String(localized: "Expand active downloads")
		updateRingColors()
		setNeedsLayout()
	}

	func setExpanded(_ expanded: Bool) {
		guard isExpanded != expanded else { return }
		isExpanded = expanded
		chevron.image = UIImage(systemName: expanded ? "chevron.up" : "chevron.down",
								withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
		toggleButton.accessibilityHint = expanded
			? String(localized: "Collapse active downloads")
			: String(localized: "Expand active downloads")
	}

	private func updateStyle() {
		let accessible = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		titleLabel.numberOfLines = accessible ? 0 : 1
		detailLabel.numberOfLines = accessible ? 0 : 1
		titleLabel.font = UIKitFeedFont.font(for: .libraryRowTitle, weight: .semibold, traitCollection: traitCollection)
		detailLabel.font = UIKitFeedFont.font(for: .libraryRowMeta, monospacedDigit: true, traitCollection: traitCollection)
		updateRingColors()
		setNeedsLayout()
	}

	private func updateRingColors() {
		ringTrack.strokeColor = UIColor.tertiaryLabel.withAlphaComponent(0.24).resolvedColor(with: traitCollection).cgColor
		let isAllFailed = (summary?.failedCount ?? 0) > 0 && (summary?.runningCount ?? 0) == 0 && (summary?.pausedCount ?? 0) == 0
		ringFill.strokeColor = (isAllFailed ? UIColor.systemRed : accent).resolvedColor(with: traitCollection).cgColor
		ringFill.strokeEnd = CGFloat(summary?.fraction ?? (summary?.runningCount ?? 0 > 0 ? 0.15 : 0))
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize {
		let inset = AppSpacing.m
		let ringSize: CGFloat = 38
		let chevronWidth: CGFloat = 16
		let textWidth = max(1, size.width - inset * 2 - ringSize - AppSpacing.m - chevronWidth - AppSpacing.s)
		let textHeight = ceil(textStack.systemLayoutSizeFitting(
			CGSize(width: textWidth, height: 0),
			withHorizontalFittingPriority: .required,
			verticalFittingPriority: .fittingSizeLevel
		).height)
		return CGSize(width: size.width, height: max(62, textHeight + inset * 2))
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let inset = AppSpacing.m
		let ringSize: CGFloat = 38
		let chevronSize: CGFloat = 16
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		toggleButton.frame = bounds
		let ringX = rtl ? bounds.width - inset - ringSize : inset
		let ringY = (bounds.height - ringSize) / 2
		actionButton.frame = CGRect(x: ringX, y: ringY, width: ringSize, height: ringSize)
		let ringRect = actionButton.bounds.insetBy(dx: 2, dy: 2)
		let ringPath = UIBezierPath(
			arcCenter: CGPoint(x: ringRect.midX, y: ringRect.midY),
			radius: min(ringRect.width, ringRect.height) / 2,
			startAngle: -.pi / 2,
			endAngle: 1.5 * .pi,
			clockwise: true
		).cgPath
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		ringTrack.path = ringPath
		ringFill.path = ringPath
		CATransaction.commit()

		let chevronX = rtl ? inset : bounds.width - inset - chevronSize
		chevron.frame = CGRect(x: chevronX, y: (bounds.height - chevronSize) / 2, width: chevronSize, height: chevronSize)

		let textX = rtl ? inset + chevronSize + AppSpacing.s : inset + ringSize + AppSpacing.m
		let textWidth = max(1, bounds.width - inset * 2 - ringSize - AppSpacing.m - chevronSize - AppSpacing.s)
		let textHeight = ceil(textStack.systemLayoutSizeFitting(
			CGSize(width: textWidth, height: 0),
			withHorizontalFittingPriority: .required,
			verticalFittingPriority: .fittingSizeLevel
		).height)
		textStack.frame = CGRect(x: textX, y: (bounds.height - textHeight) / 2, width: textWidth, height: textHeight)
	}
}

/// A non-scrolling grid: the downloads page owns scrolling and pull-to-refresh.
final class DownloadsActiveSection: UIView {
	var columnGap = DownloadsView.gridHorizontalHalfGap * 2 {
		didSet { if columnGap != oldValue { setNeedsLayout() } }
	}
	var columnCount: Int? {
		didSet { if oldValue != columnCount { setNeedsLayout() } }
	}
	var collapsesMultipleTasks = false {
		didSet {
			if oldValue != collapsesMultipleTasks, let presentation {
				configure(tasks, presentation: presentation, accent: accent)
			}
		}
	}
	private(set) var isExpanded = false
	private var installedSummary: DownloadsActiveSummaryCard?
	var summaryCard: DownloadsActiveSummaryCard {
		if let installedSummary { return installedSummary }
		let card = DownloadsActiveSummaryCard()
		card.isHidden = true
		card.onToggleExpanded = { [weak self] in self?.toggleExpanded() }
		card.onBatchAction = { [weak self] action in self?.onBatchAction?(action) }
		addSubview(card)
		installedSummary = card
		return card
	}
	private let heading = UILabel()
	private let count = UILabel()
	private var cards: [String: DownloadsTaskCard] = [:]
	private var ordered: [DownloadsTaskCard] = []
	private var tasks: [DownloadManager.ActiveDownload] = []
	private var presentation: CoverPresentation?
	private var accent: UIColor = .biliAccent
	var onAction: ((String, DownloadsTaskAction) -> Void)?
	var onBatchAction: ((DownloadsActiveBatchAction) -> Void)?
	var onToggleExpanded: (() -> Void)?

	private var usesSummaryBar: Bool {
		collapsesMultipleTasks && tasks.count >= 2
	}

	private var showsTaskCards: Bool {
		!usesSummaryBar || isExpanded
	}

	override init(frame: CGRect) {
		super.init(frame: frame)
		heading.text = String(localized: "Downloading")
		heading.accessibilityTraits.insert(.header)
		heading.textColor = .label
		count.textColor = .secondaryLabel
		addSubview(heading)
		addSubview(count)
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitHorizontalSizeClass.self]) {
			(view: DownloadsActiveSection, _) in view.updateFonts()
		}
		updateFonts()
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	func setExpanded(_ expanded: Bool) {
		guard isExpanded != expanded else { return }
		isExpanded = expanded
		installedSummary?.setExpanded(expanded)
		if expanded { configureCards() }
		updateVisibility()
		invalidateIntrinsicContentSize()
		setNeedsLayout()
		onToggleExpanded?()
	}

	private func toggleExpanded() {
		setExpanded(!isExpanded)
	}

	private func updateFonts() {
		heading.font = UIKitFeedFont.font(for: .libraryRowTitle, weight: .semibold, traitCollection: traitCollection)
		count.font = UIKitFeedFont.font(for: .libraryRowMeta, weight: .semibold,
									  monospacedDigit: true, traitCollection: traitCollection)
		invalidateIntrinsicContentSize()
		setNeedsLayout()
	}

	private func updateVisibility() {
		let usesSummary = usesSummaryBar
		let showsCards = showsTaskCards
		installedSummary?.isHidden = !usesSummary
		heading.isHidden = usesSummary || tasks.isEmpty
		count.isHidden = usesSummary || tasks.isEmpty
		for card in ordered {
			card.isHidden = !showsCards
		}
	}

	func configure(_ tasks: [DownloadManager.ActiveDownload], presentation: CoverPresentation, accent: UIColor) {
		let ids = Set(tasks.map(\.id))
		for (id, card) in cards where !ids.contains(id) {
			card.detach()
			card.removeFromSuperview()
			cards[id] = nil
		}
		self.tasks = tasks
		self.presentation = presentation
		self.accent = accent
		if tasks.count < 2 { isExpanded = false }
		if showsTaskCards {
			configureCards()
		} else {
			ordered = tasks.compactMap { cards[$0.id] }
		}
		count.text = String(tasks.count)
		if usesSummaryBar {
			summaryCard.configure(DownloadsActiveSummary(tasks), expanded: isExpanded, accent: accent)
		}
		isHidden = tasks.isEmpty
		updateVisibility()
		invalidateIntrinsicContentSize()
		setNeedsLayout()
	}

	private func configureCards() {
		guard let presentation else { return }
		ordered = tasks.map { task in
			let card = cards[task.id] ?? DownloadsTaskCard()
			if card.superview == nil {
				cards[task.id] = card
				addSubview(card)
				card.onAction = { [weak self] id, action in self?.onAction?(id, action) }
			}
			card.configure(task, presentation: presentation, accent: accent)
			return card
		}
	}

	/// Applies a tick that kept the same tasks and phases. Returns whether the section needs a new layout.
	func updateProgress(_ tasks: [DownloadManager.ActiveDownload]) -> Bool {
		guard let presentation else { return false }
		guard tasks.elementsEqual(self.tasks, by: { $0.id == $1.id }) else {
			configure(tasks, presentation: presentation, accent: accent)
			return true
		}
		self.tasks = tasks
		var resized = false
		if usesSummaryBar {
			summaryCard.configure(DownloadsActiveSummary(tasks), expanded: isExpanded, accent: accent)
			resized = Self.heightChanged(summaryCard)
		}
		guard showsTaskCards else { return resized }
		for (task, card) in zip(tasks, ordered) {
			card.configure(task, presentation: presentation, accent: accent)
			if Self.heightChanged(card) { resized = true }
		}
		return resized
	}

	private static func heightChanged(_ view: UIView) -> Bool {
		let size = view.bounds.size
		guard size.width > 0 else { return true }
		return view.sizeThatFits(CGSize(width: size.width, height: .greatestFiniteMagnitude)).height != size.height
	}

	func detach() {
		onAction = nil
		onBatchAction = nil
		onToggleExpanded = nil
		for card in ordered { card.detach() }
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize {
		layout(width: size.width, apply: false)
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		_ = layout(width: bounds.width, apply: true)
	}

	private func layout(width: CGFloat, apply: Bool) -> CGSize {
		guard width > 0, !tasks.isEmpty else { return .zero }
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		var y: CGFloat = 0
		if usesSummaryBar {
			let summarySize = summaryCard.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
			if apply {
				summaryCard.frame = CGRect(x: 0, y: 0, width: width, height: summarySize.height)
			}
			y = summarySize.height
			guard showsTaskCards else {
				return CGSize(width: width, height: y)
			}
			y += AppSpacing.s
		} else {
			let titleWidth = min(heading.intrinsicContentSize.width, max(1, width - count.intrinsicContentSize.width - AppSpacing.s))
			let headerHeight = ceil(heading.font.lineHeight)
			if apply {
				let tail = count.intrinsicContentSize.width
				heading.frame = CGRect(x: rtl ? width - titleWidth : 0, y: 0, width: titleWidth, height: headerHeight)
				let offset = titleWidth + AppSpacing.s
				count.frame = CGRect(x: rtl ? width - offset - tail : offset, y: 0, width: tail, height: headerHeight)
			}
			y = headerHeight + AppSpacing.s
		}
		let gap = columnGap
		let columns = columnCount ?? FeedColumnPolicy.columnCount(.videoRow, availableWidth: width + gap)
		let column = FeedColumnPolicy.columnWidth(availableWidth: width, count: columns, spacing: gap)
		var rowHeight: CGFloat = 0
		for (index, card) in ordered.enumerated() {
			let slot = index % columns
			if slot == 0, index > 0 {
				y += rowHeight + DownloadsView.gridVerticalHalfGap * 2
				rowHeight = 0
			}
			let size = card.sizeThatFits(CGSize(width: column, height: .greatestFiniteMagnitude))
			if apply {
				let x = CGFloat(rtl ? columns - 1 - slot : slot) * (column + gap)
				card.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
			}
			rowHeight = max(rowHeight, size.height)
		}
		return CGSize(width: width, height: y + rowHeight)
	}
}
