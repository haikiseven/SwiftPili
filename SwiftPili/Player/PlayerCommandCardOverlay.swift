import UIKit

struct CommandCardOverlayLayout: Equatable, Sendable {
	let isCompactPill: Bool
	let isHiddenForControls: Bool
	let leadingPadding: CGFloat
	let trailingPadding: CGFloat
	let topPadding: CGFloat
	let maxWidth: CGFloat

	static func resolve(
		viewportSize: CGSize,
		isFullscreen: Bool,
		isPortraitImmersive: Bool,
		portraitPureViewEnabled: Bool,
		showControls: Bool,
		isPlaybackEnded: Bool,
		hasActiveSubtitle: Bool,
		hasDualSubtitle: Bool,
		chromeInsets: PlayerChromeInsets
	) -> Self {
		let horizontal = max(12, chromeInsets.horizontal + 12)
		let topPadding: CGFloat
		let hiddenForControls: Bool
		if isPortraitImmersive {
			// Sit directly below the 44pt portrait top bar on the trailing side, clear of both the top buttons and lower right rail.
			topPadding = chromeInsets.top + 58
			hiddenForControls = isPlaybackEnded
		} else if isFullscreen {
			topPadding = chromeInsets.top + 16
			hiddenForControls = showControls || isPlaybackEnded
		} else {
			topPadding = chromeInsets.top + 10
			hiddenForControls = showControls || isPlaybackEnded
		}

		let available = max(140, viewportSize.width - horizontal * 2)
		let maxWidth = min(228, available)
		return Self(
			isCompactPill: true,
			isHiddenForControls: hiddenForControls,
			leadingPadding: horizontal,
			trailingPadding: horizontal,
			topPadding: topPadding,
			maxWidth: maxWidth
		)
	}
}

@MainActor
final class PlayerCommandCardOverlayView: UIView {
	private struct Snapshot: Equatable {
		let card: DanmakuCommandCard?
		let submittingID: String?
		let errorMessage: String?
		let expandedCardID: String?
		let showControls: Bool
		let portraitPureView: Bool
		let hasActiveSubtitle: Bool
		let hasDualSubtitle: Bool
		let suppressForInteractiveStory: Bool
	}

	private struct HostConfig: Equatable {
		let chromeInsets: PlayerChromeInsets
		let isFullscreen: Bool
		let isPortraitImmersive: Bool
		let isPlaybackEnded: Bool
		let reduceTransparency: Bool
		let reduceMotion: Bool
	}

	private weak var player: PlayerViewModel?
	private weak var hostController: UIViewController?
	private var hostConfig: HostConfig?
	private var snapshot: Snapshot?
	private let binder = ObservationBinder<Snapshot>()
	private let cardContainer = UIView()
	private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
	private let contentView = CommandCardBodyView(style: .overlay)
	private let pillView = CommandCardPillView()
	private var activeSheet: PlayerCommandCardSheetController?
	private var renderedCardID: String?
	private var preferenceObserver: DanmakuGateObserverToken?
	private var backgroundObserver: DanmakuGateObserverToken?
	private var foregroundObserver: DanmakuGateObserverToken?
	private var isBackgrounded = false

	override init(frame: CGRect) {
		super.init(frame: frame)
		isUserInteractionEnabled = true
		cardContainer.layer.cornerRadius = 14
		cardContainer.layer.cornerCurve = .continuous
		cardContainer.clipsToBounds = true
		cardContainer.layer.borderWidth = 0.5
		cardContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
		cardContainer.isHidden = true
		cardContainer.alpha = 0
		addSubview(cardContainer)

		blurView.frame = cardContainer.bounds
		blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
		cardContainer.addSubview(blurView)
		cardContainer.addSubview(contentView)
		cardContainer.addSubview(pillView)

		contentView.onDismiss = { [weak self] in self?.dismissActiveCard() }
		contentView.onVote = { [weak self] idx in self?.submitVote(idx) }
		contentView.onGrade = { [weak self] score in self?.submitGrade(score) }
		pillView.onOpen = { [weak self] in self?.presentCompactSheet() }
		pillView.onDismiss = { [weak self] in self?.dismissActiveCard() }

		let token = NotificationCenter.default.addObserver(
			forName: UserDefaults.didChangeNotification,
			object: UserDefaults.standard,
			queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated {
				self?.player?.commandCards.notePreferenceChanged()
			}
		}
		preferenceObserver = DanmakuGateObserverToken(token: token)
		let bgToken = NotificationCenter.default.addObserver(
			forName: UIApplication.didEnterBackgroundNotification,
			object: nil,
			queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated {
				guard let self else { return }
				self.isBackgrounded = true
				self.syncObservationActivity()
			}
		}
		backgroundObserver = DanmakuGateObserverToken(token: bgToken)
		let fgToken = NotificationCenter.default.addObserver(
			forName: UIApplication.willEnterForegroundNotification,
			object: nil,
			queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated {
				guard let self else { return }
				self.isBackgrounded = false
				self.syncObservationActivity()
			}
		}
		foregroundObserver = DanmakuGateObserverToken(token: fgToken)
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		syncObservationActivity()
	}

	private func syncObservationActivity() {
		guard binder.isActive else { return }
		let shouldObserve = window != nil && !isBackgrounded && player != nil
		if shouldObserve {
			if binder.isSuspended { binder.resume(forceApply: true) }
		} else if !binder.isSuspended {
			binder.suspend()
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
		guard !cardContainer.isHidden, cardContainer.alpha > 0.01 else { return nil }
		let local = convert(point, to: cardContainer)
		guard cardContainer.bounds.contains(local) else { return nil }
		return cardContainer.hitTest(local, with: event)
	}

	func bind(
		player: PlayerViewModel,
		host: UIViewController,
		chromeInsets: PlayerChromeInsets,
		isFullscreen: Bool,
		isPortraitImmersive: Bool,
		isPlaybackEnded: Bool,
		reduceTransparency: Bool,
		reduceMotion: Bool
	) {
		let nextConfig = HostConfig(
			chromeInsets: chromeInsets,
			isFullscreen: isFullscreen,
			isPortraitImmersive: isPortraitImmersive,
			isPlaybackEnded: isPlaybackEnded,
			reduceTransparency: reduceTransparency,
			reduceMotion: reduceMotion
		)
		let playerChanged = self.player !== player
		self.player = player
		self.hostController = host
		let configChanged = hostConfig != nextConfig
		hostConfig = nextConfig
		applySurfaceMaterial(reduceTransparency: reduceTransparency)

		let shouldSuspend = window == nil || isBackgrounded
		if playerChanged || !binder.isActive {
			binder.start(
				initiallySuspended: shouldSuspend,
				derive: { [weak player] in
					guard let player else {
						return Snapshot(
							card: nil, submittingID: nil, errorMessage: nil, expandedCardID: nil,
							showControls: false, portraitPureView: false, hasActiveSubtitle: false,
							hasDualSubtitle: false, suppressForInteractiveStory: false
						)
					}
					let store = player.commandCards
					let card = store.activeCard(at: (player.clock.mediaTime * 4).rounded(.towardZero) / 4)
					let error = card.flatMap { c in
						store.errorNotice?.cardID == c.id ? store.errorNotice?.message : nil
					}
					let suppress = InteractiveVideoController.shared.isAwaitingEndChoice
					return Snapshot(
						card: card,
						submittingID: store.submittingID,
						errorMessage: error,
						expandedCardID: store.expandedCardID,
						showControls: player.chrome.showControls,
						portraitPureView: player.chrome.portraitPureViewEnabled,
						hasActiveSubtitle: player.hasAnyActiveSubtitle,
						hasDualSubtitle: player.hasDualChoiceSubtitle,
						suppressForInteractiveStory: suppress
					)
				},
				equals: ==,
				apply: { [weak self] next, _ in
					self?.applySnapshot(next)
				}
			)
		} else {
			syncObservationActivity()
			if configChanged {
				if let snapshot { applySnapshot(snapshot) }
				setNeedsLayout()
			}
		}
	}

	func detach() {
		binder.stop()
		dismissCompactSheet(animated: false)
		player = nil
		hostController = nil
		snapshot = nil
		renderedCardID = nil
		cardContainer.isHidden = true
		cardContainer.alpha = 0
	}

	private func applySurfaceMaterial(reduceTransparency: Bool) {
		blurView.isHidden = reduceTransparency
		cardContainer.backgroundColor = reduceTransparency
			? UIColor.black.withAlphaComponent(0.88)
			: UIColor.black.withAlphaComponent(0.32)
	}

	private func applySnapshot(_ next: Snapshot) {
		snapshot = next
		guard let config = hostConfig else { return }
		guard let card = next.card, !next.suppressForInteractiveStory else {
			dismissCompactSheet(animated: !config.reduceMotion)
			hideCard(animated: !config.reduceMotion)
			return
		}

		let layout = resolvedLayout(config: config, snapshot: next)
		if let activeSheet {
			if layout.isCompactPill, next.expandedCardID == card.id {
				activeSheet.update(
					card: card,
					isSubmitting: next.submittingID == card.id,
					errorMessage: next.errorMessage
				)
			} else {
				dismissCompactSheet(animated: !config.reduceMotion)
			}
		}

		let isPill = layout.isCompactPill
		pillView.isHidden = !isPill
		contentView.isHidden = isPill
		cardContainer.layer.cornerRadius = isPill ? 18 : 14

		if isPill {
			pillView.configure(card: card)
		} else {
			contentView.configure(
				card: card,
				isSubmitting: next.submittingID == card.id,
				errorMessage: next.errorMessage
			)
		}

		let cardChanged = renderedCardID != card.id
		renderedCardID = card.id
		layoutCard(using: layout)
		if layout.isHiddenForControls {
			cardContainer.isUserInteractionEnabled = false
			fadeOutForControls(animated: !config.reduceMotion)
		} else {
			cardContainer.isUserInteractionEnabled = true
			showCard(animated: !config.reduceMotion && (cardContainer.isHidden || cardContainer.alpha < 0.99 || cardChanged))
		}
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		guard let config = hostConfig, let snapshot, snapshot.card != nil, !snapshot.suppressForInteractiveStory else {
			return
		}
		let layout = resolvedLayout(config: config, snapshot: snapshot)
		let wantsPill = layout.isCompactPill
		if pillView.isHidden == wantsPill {
			applySnapshot(snapshot)
			return
		}
		layoutCard(using: layout)
	}

	private func resolvedLayout(config: HostConfig, snapshot: Snapshot) -> CommandCardOverlayLayout {
		CommandCardOverlayLayout.resolve(
			viewportSize: bounds.size,
			isFullscreen: config.isFullscreen,
			isPortraitImmersive: config.isPortraitImmersive,
			portraitPureViewEnabled: snapshot.portraitPureView,
			showControls: snapshot.showControls,
			isPlaybackEnded: config.isPlaybackEnded,
			hasActiveSubtitle: snapshot.hasActiveSubtitle,
			hasDualSubtitle: snapshot.hasDualSubtitle,
			chromeInsets: config.chromeInsets
		)
	}

	private func layoutCard(using layout: CommandCardOverlayLayout) {
		guard bounds.width > 0, bounds.height > 0 else { return }
		let fittingSize: CGSize
		if layout.isCompactPill {
			let measured = pillView.systemLayoutSizeFitting(
				CGSize(width: layout.maxWidth, height: UIView.layoutFittingCompressedSize.height),
				withHorizontalFittingPriority: .fittingSizeLevel,
				verticalFittingPriority: .fittingSizeLevel
			)
			fittingSize = CGSize(width: min(layout.maxWidth, ceil(measured.width)), height: max(36, ceil(measured.height)))
			pillView.frame = CGRect(origin: .zero, size: fittingSize)
		} else {
			let measured = contentView.systemLayoutSizeFitting(
				CGSize(width: layout.maxWidth, height: UIView.layoutFittingCompressedSize.height),
				withHorizontalFittingPriority: .required,
				verticalFittingPriority: .fittingSizeLevel
			)
			fittingSize = CGSize(width: layout.maxWidth, height: ceil(measured.height))
			contentView.frame = CGRect(origin: .zero, size: fittingSize)
		}
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		let x = rtl
			? layout.leadingPadding
			: max(layout.leadingPadding, bounds.width - layout.trailingPadding - fittingSize.width)
		let y = min(max(8, layout.topPadding), max(8, bounds.height - fittingSize.height - 8))
		cardContainer.frame = CGRect(x: x, y: y, width: fittingSize.width, height: fittingSize.height)
	}

	private func fadeOutForControls(animated: Bool) {
		guard !cardContainer.isHidden else { return }
		if animated {
			UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
				self.cardContainer.alpha = 0
			} completion: { [weak self] _ in
				guard let self, self.cardContainer.alpha < 0.01 else { return }
				self.cardContainer.isHidden = true
			}
		} else {
			cardContainer.alpha = 0
			cardContainer.isHidden = true
		}
	}

	private func showCard(animated: Bool) {
		guard cardContainer.isHidden || cardContainer.alpha < 0.99 else { return }
		cardContainer.isHidden = false
		if animated {
			UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
				self.cardContainer.alpha = 1
			}
		} else {
			cardContainer.alpha = 1
		}
	}

	private func hideCard(animated: Bool) {
		renderedCardID = nil
		guard !cardContainer.isHidden else { return }
		if animated {
			UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
				self.cardContainer.alpha = 0
			} completion: { [weak self] _ in
				guard let self, self.renderedCardID == nil else { return }
				self.cardContainer.isHidden = true
			}
		} else {
			cardContainer.alpha = 0
			cardContainer.isHidden = true
		}
	}

	private func dismissActiveCard() {
		guard let cardID = snapshot?.card?.id else { return }
		dismissCompactSheet(animated: hostConfig?.reduceMotion != true)
		player?.commandCards.dismiss(cardID)
	}

	private func submitVote(_ optionIdx: Int) {
		guard let player, let cardID = snapshot?.card?.id else { return }
		player.commandCards.submitVote(cardID: cardID, optionIdx: optionIdx, at: player.clock.mediaTime)
	}

	private func submitGrade(_ score: Int) {
		guard let player, let cardID = snapshot?.card?.id else { return }
		player.commandCards.submitGrade(cardID: cardID, score: score, at: player.clock.mediaTime)
	}

	private func presentCompactSheet() {
		guard let player, let host = hostController,
			  let card = snapshot?.card, activeSheet == nil,
			  host.presentedViewController == nil else { return }
		player.commandCards.setExpanded(card.id)
		let sheet = PlayerCommandCardSheetController(
			card: card,
			isSubmitting: snapshot?.submittingID == card.id,
			errorMessage: snapshot?.errorMessage,
			onVote: { [weak self] idx in self?.submitVote(idx) },
			onGrade: { [weak self] score in self?.submitGrade(score) },
			onDismissCard: { [weak self] in self?.dismissActiveCard() },
			onSheetClosed: { [weak self] in
				self?.activeSheet = nil
				self?.player?.commandCards.setExpanded(nil)
			}
		)
		activeSheet = sheet
		host.present(sheet, animated: hostConfig?.reduceMotion != true)
	}

	private func dismissCompactSheet(animated: Bool) {
		guard let sheet = activeSheet else { return }
		activeSheet = nil
		player?.commandCards.setExpanded(nil)
		if sheet.presentingViewController != nil {
			sheet.dismiss(animated: animated)
		}
	}
}

@MainActor
private final class CommandCardPillView: UIView {
	var onOpen: (() -> Void)?
	var onDismiss: (() -> Void)?

	private let openButton = UIButton(type: .custom)
	private let closeButton = UIButton(type: .system)

	override init(frame: CGRect) {
		super.init(frame: frame)
		let stack = UIStackView(arrangedSubviews: [openButton, closeButton])
		stack.axis = .horizontal
		stack.alignment = .center
		stack.spacing = 2
		stack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(stack)

		closeButton.setImage(
			UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)),
			for: .normal
		)
		closeButton.tintColor = UIColor.white.withAlphaComponent(0.75)
		closeButton.accessibilityLabel = String(localized: "Close")
		closeButton.addAction(UIAction { [weak self] _ in self?.onDismiss?() }, for: .touchUpInside)

		openButton.addAction(UIAction { [weak self] _ in self?.onOpen?() }, for: .touchUpInside)
		openButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		NSLayoutConstraint.activate([
			stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
			stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
			stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
			stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
			closeButton.widthAnchor.constraint(equalToConstant: 32),
			closeButton.heightAnchor.constraint(equalToConstant: 32),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(card: DanmakuCommandCard) {
		var config = UIButton.Configuration.plain()
		config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 2, bottom: 6, trailing: 2)
		config.imagePadding = 6
		let symbol: String
		let tint: UIColor
		switch card.payload {
		case .vote:
			symbol = "chart.bar.fill"
			tint = .biliAccent
		case .grade:
			symbol = "star.fill"
			tint = .systemYellow
		}
		config.image = UIImage(
			systemName: symbol,
			withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
		)?.withTintColor(tint, renderingMode: .alwaysOriginal)
		var title = AttributedString(card.title)
		title.font = .systemFont(ofSize: 13, weight: .semibold)
		title.foregroundColor = .white
		config.attributedTitle = title
		config.titleLineBreakMode = .byTruncatingTail
		openButton.configuration = config
	}
}

@MainActor
private final class CommandCardBodyView: UIView {
	enum Style { case overlay, sheet }

	var onVote: ((Int) -> Void)?
	var onGrade: ((Int) -> Void)?
	var onDismiss: (() -> Void)?

	private let style: Style
	private let rootStack = UIStackView()
	private let iconView = UIImageView()
	private let titleLabel = UILabel()
	private let closeButton = UIButton(type: .system)
	private let bodyStack = UIStackView()
	private let errorLabel = UILabel()
	private var renderedState: (DanmakuCommandCard, Bool, String?)?

	init(style: Style) {
		self.style = style
		super.init(frame: .zero)
		rootStack.axis = .vertical
		rootStack.spacing = 10
		rootStack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(rootStack)

		let header = UIStackView(arrangedSubviews: [iconView, titleLabel, closeButton])
		header.axis = .horizontal
		header.alignment = .center
		header.spacing = 6

		iconView.contentMode = .scaleAspectFit
		iconView.setContentHuggingPriority(.required, for: .horizontal)

		titleLabel.font = .systemFont(ofSize: style == .sheet ? 16 : 13.5, weight: .semibold)
		titleLabel.textColor = style == .sheet ? .label : .white
		titleLabel.numberOfLines = 2
		titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		closeButton.setImage(
			UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)),
			for: .normal
		)
		closeButton.tintColor = style == .sheet ? .secondaryLabel : UIColor.white.withAlphaComponent(0.75)
		closeButton.accessibilityLabel = String(localized: "Close")
		closeButton.addAction(UIAction { [weak self] _ in self?.onDismiss?() }, for: .touchUpInside)

		bodyStack.axis = .vertical
		bodyStack.spacing = 6

		errorLabel.font = .systemFont(ofSize: 12, weight: .medium)
		errorLabel.textColor = .systemOrange
		errorLabel.numberOfLines = 2
		errorLabel.isHidden = true

		rootStack.addArrangedSubview(header)
		rootStack.addArrangedSubview(bodyStack)
		rootStack.addArrangedSubview(errorLabel)

		let inset: CGFloat = style == .sheet ? 16 : 12
		NSLayoutConstraint.activate([
			rootStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
			rootStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
			rootStack.topAnchor.constraint(equalTo: topAnchor, constant: inset),
			rootStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset),
			iconView.widthAnchor.constraint(equalToConstant: 16),
			iconView.heightAnchor.constraint(equalToConstant: 16),
			closeButton.widthAnchor.constraint(equalToConstant: 30),
			closeButton.heightAnchor.constraint(equalToConstant: 30),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(card: DanmakuCommandCard, isSubmitting: Bool, errorMessage: String?) {
		if let prev = renderedState, prev.0 == card, prev.1 == isSubmitting, prev.2 == errorMessage {
			return
		}
		renderedState = (card, isSubmitting, errorMessage)
		titleLabel.text = card.title
		errorLabel.text = errorMessage
		errorLabel.isHidden = errorMessage == nil

		bodyStack.arrangedSubviews.forEach {
			bodyStack.removeArrangedSubview($0)
			$0.removeFromSuperview()
		}

		switch card.payload {
		case .vote(let vote):
			iconView.image = UIImage(systemName: "chart.bar.fill")
			iconView.tintColor = .biliAccent
			renderVote(vote, isSubmitting: isSubmitting)
		case .grade(let grade):
			iconView.image = UIImage(systemName: "star.fill")
			iconView.tintColor = .systemYellow
			renderGrade(grade, isSubmitting: isSubmitting)
		}
	}

	private func renderVote(_ vote: DanmakuCommandCard.Vote, isSubmitting: Bool) {
		let total = max(1, vote.totalCount)
		for option in vote.options {
			let isMine = vote.myVote == option.idx
			let fraction = vote.hasVoted ? CGFloat(option.count) / CGFloat(total) : 0
			let row = CommandVoteOptionRow(
				title: option.desc,
				percentageText: vote.hasVoted ? "\(Int((fraction * 100).rounded()))%" : nil,
				fraction: fraction,
				isMine: isMine,
				isResultMode: vote.hasVoted,
				style: style
			)
			row.isEnabled = !vote.hasVoted && !isSubmitting
			row.addAction(UIAction { [weak self] _ in
				UIImpactFeedbackGenerator(style: .light).impactOccurred()
				self?.onVote?(option.idx)
			}, for: .touchUpInside)
			bodyStack.addArrangedSubview(row)
		}
		if vote.hasVoted {
			let footer = UILabel()
			footer.font = .systemFont(ofSize: 11.5, weight: .regular)
			footer.textColor = style == .sheet ? .secondaryLabel : UIColor.white.withAlphaComponent(0.7)
			footer.text = String(localized: "\(vote.totalCount) voted")
			bodyStack.addArrangedSubview(footer)
		}
	}

	private func renderGrade(_ grade: DanmakuCommandCard.Grade, isSubmitting: Bool) {
		let starsRow = UIStackView()
		starsRow.axis = .horizontal
		starsRow.distribution = .fillEqually
		starsRow.alignment = .center
		starsRow.spacing = 4

		for (idx, score) in DanmakuCommandCard.gradeStarScores.enumerated() {
			let starNumber = idx + 1
			let filled = grade.hasGraded && starNumber <= grade.myStars
			let button = UIButton(type: .system)
			let symbol = filled ? "star.fill" : "star"
			button.setImage(
				UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)),
				for: .normal
			)
			button.tintColor = filled
				? .systemYellow
				: (style == .sheet ? .tertiaryLabel : UIColor.white.withAlphaComponent(0.6))
			button.isEnabled = !grade.hasGraded && !isSubmitting
			button.accessibilityLabel = String(localized: "\(score) points")
			button.heightAnchor.constraint(equalToConstant: 36).isActive = true
			button.addAction(UIAction { [weak self] _ in
				UIImpactFeedbackGenerator(style: .light).impactOccurred()
				self?.onGrade?(score)
			}, for: .touchUpInside)
			starsRow.addArrangedSubview(button)
		}
		bodyStack.addArrangedSubview(starsRow)

		if grade.hasGraded {
			let summary = UILabel()
			summary.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
			summary.textColor = style == .sheet ? .secondaryLabel : UIColor.white.withAlphaComponent(0.88)
			let avgText = String(format: "%.1f", grade.averageScore)
			summary.text = String(localized: "Avg \(avgText) (\(grade.count) rated)")
			bodyStack.addArrangedSubview(summary)
		}
	}
}

@MainActor
private final class CommandVoteOptionRow: UIControl {
	private let fillView = UIView()
	private let titleLabel = UILabel()
	private let percentLabel = UILabel()
	private var fillWidthConstraint: NSLayoutConstraint?
	private let fraction: CGFloat

	init(
		title: String,
		percentageText: String?,
		fraction: CGFloat,
		isMine: Bool,
		isResultMode: Bool,
		style: CommandCardBodyView.Style
	) {
		self.fraction = max(0, min(1, fraction))
		super.init(frame: .zero)
		layer.cornerRadius = 9
		layer.cornerCurve = .continuous
		clipsToBounds = true
		backgroundColor = style == .sheet
			? UIColor.tertiarySystemFill
			: UIColor.white.withAlphaComponent(0.14)

		fillView.isUserInteractionEnabled = false
		fillView.backgroundColor = isMine
			? UIColor.biliAccent.withAlphaComponent(style == .sheet ? 0.28 : 0.55)
			: (style == .sheet ? UIColor.secondarySystemFill : UIColor.white.withAlphaComponent(0.16))
		fillView.isHidden = !isResultMode
		fillView.translatesAutoresizingMaskIntoConstraints = false
		addSubview(fillView)

		titleLabel.isUserInteractionEnabled = false
		titleLabel.text = title
		titleLabel.font = .systemFont(ofSize: style == .sheet ? 14.5 : 13, weight: isMine ? .semibold : .medium)
		titleLabel.textColor = style == .sheet ? .label : .white
		titleLabel.numberOfLines = 1
		titleLabel.lineBreakMode = .byTruncatingTail
		titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

		percentLabel.isUserInteractionEnabled = false
		percentLabel.text = percentageText
		percentLabel.font = .monospacedDigitSystemFont(ofSize: style == .sheet ? 13 : 12, weight: .semibold)
		percentLabel.textColor = isMine
			? (style == .sheet ? .biliAccent : .white)
			: (style == .sheet ? .secondaryLabel : UIColor.white.withAlphaComponent(0.8))
		percentLabel.setContentHuggingPriority(.required, for: .horizontal)
		percentLabel.isHidden = percentageText == nil

		let row = UIStackView(arrangedSubviews: [titleLabel, percentLabel])
		row.isUserInteractionEnabled = false
		row.axis = .horizontal
		row.alignment = .center
		row.spacing = 8
		row.translatesAutoresizingMaskIntoConstraints = false
		addSubview(row)

		let fillConstraint = fillView.widthAnchor.constraint(equalTo: widthAnchor, multiplier: max(0.001, self.fraction))
		fillWidthConstraint = fillConstraint
		NSLayoutConstraint.activate([
			heightAnchor.constraint(greaterThanOrEqualToConstant: style == .sheet ? 42 : 34),
			fillView.leadingAnchor.constraint(equalTo: leadingAnchor),
			fillView.topAnchor.constraint(equalTo: topAnchor),
			fillView.bottomAnchor.constraint(equalTo: bottomAnchor),
			fillConstraint,
			row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
			row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
			row.topAnchor.constraint(equalTo: topAnchor, constant: 6),
			row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
		])
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override var isHighlighted: Bool {
		didSet { alpha = isHighlighted ? 0.72 : 1 }
	}
}

@MainActor
private final class PlayerCommandCardSheetController: UIViewController, UISheetPresentationControllerDelegate {
	private let body = CommandCardBodyView(style: .sheet)
	private let onSheetClosed: () -> Void
	private var notifiedClose = false

	init(
		card: DanmakuCommandCard,
		isSubmitting: Bool,
		errorMessage: String?,
		onVote: @escaping (Int) -> Void,
		onGrade: @escaping (Int) -> Void,
		onDismissCard: @escaping () -> Void,
		onSheetClosed: @escaping () -> Void
	) {
		self.onSheetClosed = onSheetClosed
		super.init(nibName: nil, bundle: nil)
		body.onVote = onVote
		body.onGrade = onGrade
		body.onDismiss = { [weak self] in
			onDismissCard()
			self?.dismiss(animated: true)
		}
		body.configure(card: card, isSubmitting: isSubmitting, errorMessage: errorMessage)
		modalPresentationStyle = .pageSheet
		if let sheet = sheetPresentationController {
			sheet.prefersGrabberVisible = true
			let detentID = UISheetPresentationController.Detent.Identifier("commandCard")
			sheet.detents = [
				.custom(identifier: detentID) { [weak self] context in
					guard let self else { return 220 }
					let width = max(280, context.containerTraitCollection.horizontalSizeClass == .regular ? 420 : self.view.bounds.width)
					let size = self.body.systemLayoutSizeFitting(
						CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
						withHorizontalFittingPriority: .required,
						verticalFittingPriority: .fittingSizeLevel
					)
					return min(context.maximumDetentValue, max(160, ceil(size.height) + 20))
				}
			]
			sheet.largestUndimmedDetentIdentifier = nil
			sheet.delegate = self
		}
	}

	private func syncSheetMaterial() {
		guard #available(iOS 26.1, *), !UIAccessibility.isReduceTransparencyEnabled else { return }
		let resolvedStyle = overrideUserInterfaceStyle != .unspecified
			? overrideUserInterfaceStyle
			: traitCollection.userInterfaceStyle
		if resolvedStyle != .unspecified {
			presentationController?.traitOverrides.userInterfaceStyle = resolvedStyle
		}
		let blurStyle: UIBlurEffect.Style = switch resolvedStyle {
		case .dark: .systemThickMaterialDark
		case .light: .systemThickMaterialLight
		default: .systemThickMaterial
		}
		presentationController?.backgroundEffect = UIBlurEffect(style: blurStyle)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = UINavigationController.readingSheetBackgroundColor
		syncSheetMaterial()
		registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: PlayerCommandCardSheetController, _) in
			controller.syncSheetMaterial()
		}
		body.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(body)
		NSLayoutConstraint.activate([
			body.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
			body.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
			body.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
		])
	}

	func update(card: DanmakuCommandCard, isSubmitting: Bool, errorMessage: String?) {
		body.configure(card: card, isSubmitting: isSubmitting, errorMessage: errorMessage)
		sheetPresentationController?.invalidateDetents()
	}

	func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
		notifyClosedOnce()
	}

	override func viewDidDisappear(_ animated: Bool) {
		super.viewDidDisappear(animated)
		if isBeingDismissed { notifyClosedOnce() }
	}

	private func notifyClosedOnce() {
		guard !notifiedClose else { return }
		notifiedClose = true
		onSheetClosed()
	}
}
