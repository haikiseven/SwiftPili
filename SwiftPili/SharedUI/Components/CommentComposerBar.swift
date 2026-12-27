import PhotosUI
import UIKit

struct CommentEditingPickerReceipt: Equatable, Identifiable {
	let id = UUID()
	let mid: Int?
	let identityRevision: UInt64
}

enum CommentComposerBar {
	static func replyPlaceholder(to name: String) -> String {
		String(format: String(localized: "Reply to %@..."), name)
	}

	static func replyBannerText(for name: String) -> String {
		String(format: String(localized: "Replying to %@"), name)
	}
}

// MARK: - Panel Configuration

@MainActor
struct CommentComposerPanelConfiguration {
	let text: String
	let pictures: [ComposedPicture]
	let placeholder: String
	let replyBanner: String?
	let isSending: Bool
	let sendError: String?
	let sendFeedback: CommentComposerDraft.SendFeedback?
	let cooldownDeadline: Date?
	let focusCommand: CommentComposerFocus.Command?
	let autoFocusOnAppear: Bool
	let reduceTransparency: Bool
	let uploadScope: CommentComposerUploadScope?
	let isInteractionCurrent: () -> Bool
	let savedSelection: NSRange?
	let readPictures: () -> [ComposedPicture]
	let onTextChange: (String) -> Void
	let onPicturesChange: ([ComposedPicture]) -> Void
	let onSelectionChange: (NSRange) -> Void
	let onCancelReply: (() -> Void)?
	let onCollapse: () -> Void
	let onSend: () -> Void
	let onCheckDelivery: (() -> Void)?

	var isCoolingDown: Bool { cooldownDeadline.map { $0 > .now } ?? false }

	var presentedFailure: CommentSendFailure? {
		if isSending { return nil }
		if sendFeedback?.failure == .unconfirmed { return .unconfirmed }
		return isCoolingDown ? .rateLimited : sendFeedback?.failure
	}
}

// MARK: - Pure UIKit Composer Panel

@MainActor
final class CommentComposerPanelView: UIView, UITextViewDelegate, UIGestureRecognizerDelegate {
	private static let minimumLines = 2
	private static let maximumLines = 6

	weak var dockSlot: CommentComposerDockSlot? {
		didSet {
			dockSlot?.onKeyboardWillHide = { [weak self] in
				self?.handleKeyboardWillHide()
			}
		}
	}

	private(set) var hasStartedEditing = false
	var isShowingEmoteInput: Bool { dockSlot?.isShowingEmotePanel == true }

	private var config: CommentComposerPanelConfiguration?
	private var cooldownTask: Task<Void, Never>?
	private var scheduledDeadline: Date?
	private var appliedReduceTransparency: Bool?
	private var lastContext: CommentComposerUploadOwner.Context?
	private var lastFocusCommandID: UUID?
	private var lastAutoFocus = false
	private var pendingFocus = false
	private var focusRetryTask: Task<Void, Never>?
	private var isSynchronizingText = false
	private var savedSelection: NSRange?
	private var legacyIsUploading = false
	private var legacyUploadTask: Task<Void, Never>?
	private var legacyUploadID: UUID?

	private var emotePanelView: CommentEmotePanelView?
	private var emoteLoadTasks: [String: Task<Void, Never>] = [:]
	private var activePhotoPicker: CommentPhotoPickerSession?
	private var activeModalSession: CommentModalSheetSession?
	private var dismissedMentionLocation: Int?
	private var lastMeasuredTextWidth: CGFloat = 0
	private nonisolated(unsafe) var windowKeyObserver: NSObjectProtocol?

	private let backdropView = GlassBackdropSurface()
	private let contentStack = UIStackView()

	// Inline mention tray, created lazily so the keyboard stays open.
	private var mentionTray: CommentMentionTrayView?
	private var isMentionTrayVisible: Bool { mentionTray?.isHidden == false }

	private let replyContainer = UIView()
	private let replyIcon = UIImageView()
	private let replyLabel = UILabel()
	private let cancelReplyButton = UIButton(type: .system)
	private let replyDivider = UIView()

	private let photoStrip = CommentPhotoStripView()

	private let editorContainer = UIView()
	let textView = CommentInputTextView()
	private let placeholderLabel = UILabel()
	private var editorTopConstraint: NSLayoutConstraint!
	private var textViewHeightConstraint: NSLayoutConstraint!

	private let statusContainer = UIView()
	private let statusIcon = UIImageView()
	private let statusLabel = UILabel()
	private let checkDeliveryButton = UIButton(type: .system)

	private let toolbarStack = UIStackView()
	private let emoteButton = UIButton(type: .system)
	private let mentionButton = UIButton(type: .system)
	private let photoButton = UIButton(type: .system)
	private let collapseButton = UIButton(type: .system)
	private let sendButton = UIButton(type: .system)
	private let sendCircle = UIView()
	private let sendArrow = UIImageView()
	private let sendSpinner = UIActivityIndicatorView(style: .medium)

	override init(frame: CGRect) {
		super.init(frame: frame)
		accessibilityIdentifier = "commentComposer.panel"
		setupHierarchy()
		observeWindowKey()
		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitUserInterfaceStyle.self,
		]) { (self: CommentComposerPanelView, _) in
			self.refreshTypographyAfterTraitChange()
		}
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	deinit {
		cooldownTask?.cancel()
		legacyUploadTask?.cancel()
		if let windowKeyObserver {
			NotificationCenter.default.removeObserver(windowKeyObserver)
		}
	}

	// MARK: - Setup (Once)

	private func setupHierarchy() {
		backgroundColor = .clear

		backdropView.translatesAutoresizingMaskIntoConstraints = false
		addSubview(backdropView)

		contentStack.axis = .vertical
		contentStack.spacing = 0
		contentStack.translatesAutoresizingMaskIntoConstraints = false
		addSubview(contentStack)

		NSLayoutConstraint.activate([
			backdropView.leadingAnchor.constraint(equalTo: leadingAnchor),
			backdropView.trailingAnchor.constraint(equalTo: trailingAnchor),
			backdropView.topAnchor.constraint(equalTo: topAnchor),
			backdropView.bottomAnchor.constraint(equalTo: bottomAnchor),

			contentStack.leadingAnchor.constraint(equalTo: leadingAnchor),
			contentStack.trailingAnchor.constraint(equalTo: trailingAnchor),
			contentStack.topAnchor.constraint(equalTo: topAnchor),
			contentStack.bottomAnchor.constraint(equalTo: bottomAnchor),
		])

		setupReplyBanner()
		setupPhotoStrip()
		setupEditor()
		setupStatusBanner()
		setupToolbar()

		contentStack.addArrangedSubview(replyContainer)
		contentStack.addArrangedSubview(photoStrip)
		contentStack.addArrangedSubview(editorContainer)
		contentStack.addArrangedSubview(statusContainer)
		contentStack.addArrangedSubview(toolbarStack)
	}

	private func ensureMentionTray() -> CommentMentionTrayView {
		if let mentionTray { return mentionTray }
		let tray = CommentMentionTrayView()
		tray.isCurrent = { [weak self] in
			self?.canInteract == true
		}
		tray.onPick = { [weak self] username in
			self?.applyMentionPick(username)
		}
		tray.onClose = { [weak self] in
			self?.dismissMentionTrayByUser()
		}
		tray.onLayoutChange = { [weak self] in
			self?.animatePanelLayoutChange()
		}
		contentStack.insertArrangedSubview(tray, at: 0)
		mentionTray = tray
		return tray
	}

	private func animatePanelLayoutChange() {
		guard let host = superview, window != nil else { return }
		if UIAccessibility.isReduceMotionEnabled {
			host.layoutIfNeeded()
			return
		}
		UIView.animate(
			withDuration: 0.22,
			delay: 0,
			options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
		) {
			host.layoutIfNeeded()
		}
	}

	private func setupReplyBanner() {
		replyContainer.isHidden = true

		replyIcon.image = UIImage(
			systemName: "arrowshape.turn.up.left.fill",
			withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2, scale: .medium)
		)
		replyIcon.tintColor = .biliAccent
		replyIcon.setContentHuggingPriority(.required, for: .horizontal)
		replyIcon.translatesAutoresizingMaskIntoConstraints = false

		replyLabel.font = .preferredFont(forTextStyle: .footnote)
		replyLabel.adjustsFontForContentSizeCategory = true
		replyLabel.textColor = .secondaryLabel
		replyLabel.lineBreakMode = .byTruncatingTail
		replyLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		replyLabel.translatesAutoresizingMaskIntoConstraints = false

		cancelReplyButton.tintColor = .tertiaryLabel
		cancelReplyButton.setImage(
			UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(textStyle: .subheadline)),
			for: .normal
		)
		cancelReplyButton.accessibilityLabel = String(localized: "Cancel reply")
		cancelReplyButton.addAction(UIAction { [weak self] _ in
			guard let self, self.config?.isInteractionCurrent() == true else { return }
			self.config?.onCancelReply?()
		}, for: .touchUpInside)
		cancelReplyButton.translatesAutoresizingMaskIntoConstraints = false

		replyDivider.backgroundColor = AppDivider.subtle.color
		replyDivider.translatesAutoresizingMaskIntoConstraints = false

		[replyIcon, replyLabel, cancelReplyButton, replyDivider].forEach(replyContainer.addSubview)

		let replyHeight = replyContainer.heightAnchor.constraint(equalToConstant: 44)
		replyHeight.priority = UILayoutPriority(999)

		NSLayoutConstraint.activate([
			replyHeight,
			replyIcon.leadingAnchor.constraint(equalTo: replyContainer.leadingAnchor, constant: AppSpacing.l),
			replyIcon.centerYAnchor.constraint(equalTo: replyContainer.centerYAnchor),

			replyLabel.leadingAnchor.constraint(equalTo: replyIcon.trailingAnchor, constant: AppSpacing.s),
			replyLabel.trailingAnchor.constraint(equalTo: cancelReplyButton.leadingAnchor, constant: -AppSpacing.xs),
			replyLabel.centerYAnchor.constraint(equalTo: replyContainer.centerYAnchor),

			cancelReplyButton.trailingAnchor.constraint(equalTo: replyContainer.trailingAnchor, constant: -AppSpacing.xs),
			cancelReplyButton.centerYAnchor.constraint(equalTo: replyContainer.centerYAnchor),
			cancelReplyButton.widthAnchor.constraint(equalToConstant: 44),
			cancelReplyButton.heightAnchor.constraint(equalToConstant: 44),

			replyDivider.leadingAnchor.constraint(equalTo: replyContainer.leadingAnchor, constant: AppSpacing.l),
			replyDivider.trailingAnchor.constraint(equalTo: replyContainer.trailingAnchor, constant: -AppSpacing.l),
			replyDivider.bottomAnchor.constraint(equalTo: replyContainer.bottomAnchor),
			AppDivider.constraint(for: replyDivider),
		])
	}

	private func setupPhotoStrip() {
		photoStrip.isHidden = true
		photoStrip.onRemove = { [weak self] index in
			self?.removePicture(at: index)
		}
		photoStrip.onPreview = { [weak self] picture in
			self?.presentPhotoPreview(picture)
		}
	}

	private func setupEditor() {
		textView.delegate = self
		textView.backgroundColor = .clear
		textView.font = .preferredFont(forTextStyle: .body)
		textView.adjustsFontForContentSizeCategory = true
		textView.textColor = .label
		textView.textContainerInset = .zero
		textView.textContainer.lineFragmentPadding = 0
		textView.isScrollEnabled = false
		textView.alwaysBounceVertical = false
		textView.showsVerticalScrollIndicator = false
		textView.translatesAutoresizingMaskIntoConstraints = false
		textView.onCommandReturn = { [weak self] in self?.triggerSend() }
		textView.onReadinessChange = { [weak self] in
			scheduleMainRunloopTurn { [weak self] in self?.fulfillFocusIfReady() }
		}
		textView.onPastePlainText = { [weak self] pasted in
			self?.insertAtCaret(pasted)
		}
		textView.onCutSelection = { [weak self] in
			self?.deleteBackwardAtCaret()
		}
		textView.typingAttributes = defaultTypingAttributes

		let tap = UITapGestureRecognizer(target: self, action: #selector(handleTextViewTap))
		tap.cancelsTouchesInView = false
		tap.delegate = self
		textView.addGestureRecognizer(tap)

		placeholderLabel.font = .preferredFont(forTextStyle: .body)
		placeholderLabel.adjustsFontForContentSizeCategory = true
		placeholderLabel.textColor = .placeholderText
		placeholderLabel.numberOfLines = 1
		placeholderLabel.isUserInteractionEnabled = false
		placeholderLabel.isAccessibilityElement = false
		placeholderLabel.translatesAutoresizingMaskIntoConstraints = false

		editorContainer.addSubview(textView)
		editorContainer.addSubview(placeholderLabel)

		let lineHeight = currentBodyFont.lineHeight
		editorTopConstraint = textView.topAnchor.constraint(equalTo: editorContainer.topAnchor, constant: 14)
		textViewHeightConstraint = textView.heightAnchor.constraint(
			equalToConstant: ceil(lineHeight * CGFloat(Self.minimumLines))
		)

		NSLayoutConstraint.activate([
			editorTopConstraint,
			textView.leadingAnchor.constraint(equalTo: editorContainer.leadingAnchor, constant: AppSpacing.l),
			textView.trailingAnchor.constraint(equalTo: editorContainer.trailingAnchor, constant: -AppSpacing.l),
			textView.bottomAnchor.constraint(equalTo: editorContainer.bottomAnchor, constant: -AppSpacing.xs),
			textViewHeightConstraint,

			placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
			placeholderLabel.trailingAnchor.constraint(equalTo: textView.trailingAnchor),
			placeholderLabel.topAnchor.constraint(equalTo: textView.topAnchor),
		])
	}

	private func setupStatusBanner() {
		statusContainer.isHidden = true

		statusIcon.image = UIImage(systemName: "exclamationmark.circle")
		statusIcon.tintColor = .systemRed
		statusIcon.setContentHuggingPriority(.required, for: .horizontal)

		statusLabel.font = .preferredFont(forTextStyle: .footnote)
		statusLabel.adjustsFontForContentSizeCategory = true
		statusLabel.textColor = .label
		statusLabel.numberOfLines = 0

		let topRow = UIStackView(arrangedSubviews: [statusIcon, statusLabel])
		topRow.axis = .horizontal
		topRow.alignment = .top
		topRow.spacing = AppSpacing.xs

		checkDeliveryButton.setTitle(String(localized: "View comments"), for: .normal)
		checkDeliveryButton.setTitleColor(.biliAccent, for: .normal)
		checkDeliveryButton.titleLabel?.font = .preferredFont(forTextStyle: .callout)
		checkDeliveryButton.contentHorizontalAlignment = .leading
		checkDeliveryButton.accessibilityIdentifier = "commentComposer.checkDelivery"
		checkDeliveryButton.addAction(UIAction { [weak self] _ in
			guard let self, self.canInteract, self.config?.presentedFailure == .unconfirmed else { return }
			self.commitMarkedText()
			self.config?.onCheckDelivery?()
		}, for: .touchUpInside)

		let stack = UIStackView(arrangedSubviews: [topRow, checkDeliveryButton])
		stack.axis = .vertical
		stack.alignment = .leading
		stack.spacing = AppSpacing.xs
		stack.translatesAutoresizingMaskIntoConstraints = false
		statusContainer.addSubview(stack)

		NSLayoutConstraint.activate([
			stack.leadingAnchor.constraint(equalTo: statusContainer.leadingAnchor, constant: AppSpacing.l),
			stack.trailingAnchor.constraint(equalTo: statusContainer.trailingAnchor, constant: -AppSpacing.l),
			stack.topAnchor.constraint(equalTo: statusContainer.topAnchor),
			stack.bottomAnchor.constraint(equalTo: statusContainer.bottomAnchor, constant: -AppSpacing.xs),
		])
	}

	private func setupToolbar() {
		toolbarStack.axis = .horizontal
		toolbarStack.alignment = .center
		toolbarStack.spacing = 2
		toolbarStack.isLayoutMarginsRelativeArrangement = true
		toolbarStack.insetsLayoutMarginsFromSafeArea = false
		// Align the 32pt circular send button (centered inside a 44pt hit target) to textView's 16pt trailing margin.
		toolbarStack.directionalLayoutMargins = NSDirectionalEdgeInsets(
			top: 2, leading: AppSpacing.xs, bottom: AppSpacing.xs, trailing: 10
		)

		configureToolButton(emoteButton, symbol: "face.smiling", label: String(localized: "Stickers")) { [weak self] in
			self?.toggleEmoteInput()
		}
		emoteButton.accessibilityIdentifier = "commentComposer.toggleEmotes"

		configureToolButton(mentionButton, symbol: "at", label: String(localized: "Mention user")) { [weak self] in
			self?.toggleMentionTray()
		}
		mentionButton.accessibilityIdentifier = "commentComposer.mention"

		configureToolButton(photoButton, symbol: "photo", label: String(localized: "Add image")) { [weak self] in
			self?.presentPhotoPicker()
		}
		photoButton.accessibilityIdentifier = "commentComposer.addImage"

		configureToolButton(collapseButton, symbol: "keyboard.chevron.compact.down", label: String(localized: "Collapse editor and keep draft")) { [weak self] in
			self?.requestCollapseFromOverlay()
		}

		let diameter = IPadKeyboardComposerLayout.sendButtonVisualDiameter
		sendCircle.isUserInteractionEnabled = false
		sendCircle.layer.cornerRadius = diameter / 2
		sendCircle.translatesAutoresizingMaskIntoConstraints = false

		sendArrow.image = UIImage(
			systemName: "arrow.up",
			withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)
		)
		sendArrow.isUserInteractionEnabled = false
		sendArrow.translatesAutoresizingMaskIntoConstraints = false

		sendSpinner.hidesWhenStopped = true
		sendSpinner.isUserInteractionEnabled = false
		sendSpinner.translatesAutoresizingMaskIntoConstraints = false

		sendButton.addSubview(sendCircle)
		sendCircle.addSubview(sendArrow)
		sendCircle.addSubview(sendSpinner)
		sendButton.accessibilityIdentifier = "commentComposer.send"
		sendButton.addAction(UIAction { [weak self] _ in self?.triggerSend() }, for: .touchUpInside)

		NSLayoutConstraint.activate([
			sendButton.widthAnchor.constraint(equalToConstant: 44),
			sendButton.heightAnchor.constraint(equalToConstant: 44),
			sendCircle.widthAnchor.constraint(equalToConstant: diameter),
			sendCircle.heightAnchor.constraint(equalToConstant: diameter),
			sendCircle.centerXAnchor.constraint(equalTo: sendButton.centerXAnchor),
			sendCircle.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
			sendArrow.centerXAnchor.constraint(equalTo: sendCircle.centerXAnchor),
			sendArrow.centerYAnchor.constraint(equalTo: sendCircle.centerYAnchor),
			sendSpinner.centerXAnchor.constraint(equalTo: sendCircle.centerXAnchor),
			sendSpinner.centerYAnchor.constraint(equalTo: sendCircle.centerYAnchor),
		])

		let spacer = UIView()
		spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

		[emoteButton, mentionButton, photoButton, spacer, collapseButton, sendButton]
			.forEach(toolbarStack.addArrangedSubview)
	}

	private func configureToolButton(
		_ button: UIButton,
		symbol: String,
		label: String,
		action: @escaping () -> Void
	) {
		let icon = UIImage(
			systemName: symbol,
			withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
		)
		button.tintColor = .secondaryLabel
		button.setImage(icon, for: .normal)
		button.accessibilityLabel = label
		button.addAction(UIAction { _ in action() }, for: .touchUpInside)
		NSLayoutConstraint.activate([
			button.widthAnchor.constraint(equalToConstant: 44),
			button.heightAnchor.constraint(equalToConstant: 44),
		])
	}

	private func applySurfaceStyle(reduceTransparency: Bool) {
		backdropView.apply(.init(
			shape: .fixed(AppRadius.panel),
			interactive: false,
			reduceTransparency: reduceTransparency,
			fallbackBlur: .systemMaterial,
			reducedBackground: .secondarySystemBackground
		))
		if reduceTransparency {
			layer.shadowOpacity = 0
		} else if #available(iOS 26.0, *) {
			layer.shadowOpacity = 0
		} else {
			layer.shadowColor = UIColor.black.cgColor
			layer.shadowOpacity = 0.14
			layer.shadowRadius = 12
			layer.shadowOffset = CGSize(width: 0, height: 4)
		}
	}

	// MARK: - State Application

	func apply(_ next: CommentComposerPanelConfiguration) {
		let isFirstConfiguration = config == nil
		let feedbackChanged = config?.sendFeedback?.id != next.sendFeedback?.id
		let contextChanged = lastContext != next.uploadScope?.context
		let focusCommandChanged = lastFocusCommandID != next.focusCommand?.id
		let autoFocusChanged = lastAutoFocus != next.autoFocusOnAppear

		// End the old IME composition before installing another draft's callbacks.
		if contextChanged, textView.markedTextRange != nil {
			isSynchronizingText = true
			textView.unmarkText()
			isSynchronizingText = false
		}
		self.config = next
		self.lastContext = next.uploadScope?.context
		self.lastFocusCommandID = next.focusCommand?.id
		self.lastAutoFocus = next.autoFocusOnAppear

		if appliedReduceTransparency != next.reduceTransparency {
			appliedReduceTransparency = next.reduceTransparency
			applySurfaceStyle(reduceTransparency: next.reduceTransparency)
		}

		if contextChanged {
			handleContextChange(next)
		}

		replyContainer.isHidden = next.replyBanner == nil
		replyLabel.text = next.replyBanner
		replyIcon.tintColor = .biliAccent

		let uploading = isUploading
		photoStrip.update(pictures: next.pictures, isUploading: uploading, isEnabled: canInteract)
		updateEditorTopSpacing()

		placeholderLabel.text = next.placeholder
		textView.accessibilityLabel = next.placeholder
		let editable = next.isInteractionCurrent() && !next.isSending
		let becameEditable = editable && !textView.isEditable
		if textView.isEditable != editable {
			textView.isEditable = editable
		}
		if textView.markedTextRange == nil, isFirstConfiguration || contextChanged || currentPlainText() != next.text {
			setPlainTextFromExternal(
				next.text,
				plainSelection: isFirstConfiguration || contextChanged
					? (next.savedSelection ?? NSRange(location: (next.text as NSString).length, length: 0))
					: nil
			)
		}
		updatePlaceholderVisibility()

		refreshDeliveryState()
		if !isFirstConfiguration, !contextChanged, feedbackChanged, window != nil,
		   next.isInteractionCurrent(), next.uploadScope?.isCurrent() ?? true,
		   let feedback = next.sendFeedback {
			UIAccessibility.post(notification: .announcement, argument: String(localized: feedback.failure.message))
		}

		if focusCommandChanged {
			switch next.focusCommand?.action {
			case .request:
				requestFocus()
			case .dismiss:
				dismissInput()
			case nil:
				break
			}
		} else if autoFocusChanged {
			if next.autoFocusOnAppear {
				requestFocus()
			} else if !next.isInteractionCurrent() {
				dismissInput()
			} else {
				pendingFocus = false
			}
		} else if becameEditable {
			fulfillFocusIfReady()
		}
	}

	override func didMoveToWindow() {
		super.didMoveToWindow()
		refreshDeliveryState()
	}

	private func refreshDeliveryState() {
		guard let config else { return }
		let deadline = window == nil ? nil : config.cooldownDeadline
		if deadline != scheduledDeadline {
			cooldownTask?.cancel()
			cooldownTask = nil
			scheduledDeadline = deadline
			if let deadline, deadline > .now {
				cooldownTask = Task { [weak self] in
					while deadline > .now {
						do { try await Task.sleep(for: .seconds(min(60, max(0, deadline.timeIntervalSinceNow)))) }
						catch { return }
					}
					guard !Task.isCancelled, let self, self.window != nil,
						  self.config?.cooldownDeadline == deadline else { return }
					self.cooldownTask = nil
					self.refreshDeliveryState()
				}
			}
		}
		let failure = config.presentedFailure
		let message = failure.map { String(localized: $0.message) } ?? config.sendError
		statusContainer.isHidden = message == nil
		statusLabel.text = message
		checkDeliveryButton.isHidden = failure != .unconfirmed || config.onCheckDelivery == nil
		checkDeliveryButton.isEnabled = canInteract
		checkDeliveryButton.setTitleColor(.biliAccent, for: .normal)
		updateToolbarButtons()
	}

	private func handleContextChange(_ next: CommentComposerPanelConfiguration) {
		cancelLegacyUpload()
		cancelModals(resumeKeyboard: next.autoFocusOnAppear)
		closeMentionTray()
		dismissedMentionLocation = nil
		cancelEmoteLoads()
		dockSlot?.hideEmotePanel(animated: false)
		emotePanelView?.cancelLoading()
		emotePanelView = nil
		savedSelection = nil
		if next.autoFocusOnAppear {
			requestFocus()
		} else {
			dismissInput()
		}
	}

	private func updateEditorTopSpacing() {
		let showsTopHeader = isMentionTrayVisible
			|| config?.replyBanner != nil
			|| !(config?.pictures.isEmpty ?? true)
			|| isUploading
		editorTopConstraint.constant = showsTopHeader ? AppSpacing.s : 14
	}

	private var isUploading: Bool {
		config?.uploadScope?.owner.isUploading ?? legacyIsUploading
	}

	private var canInteract: Bool {
		guard let config else { return false }
		return config.isInteractionCurrent()
			&& (config.uploadScope?.isCurrent() ?? true)
			&& !config.isSending
			&& activePhotoPicker == nil
			&& activeModalSession == nil
	}

	private var canSend: Bool {
		guard let config, canInteract else { return false }
		let hasText = !currentPlainText().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		return (hasText || !config.pictures.isEmpty)
			&& !isUploading
			&& !config.isCoolingDown
			&& config.presentedFailure != .unconfirmed
			&& config.presentedFailure != .authentication
	}

	private func updateToolbarButtons() {
		let interactive = canInteract
		let picturesCount = config?.pictures.count ?? 0
		let busy = (config?.isSending == true) || isUploading
		let readyToSend = canSend
		let accent = UIColor.biliAccent

		emoteButton.isEnabled = interactive
		mentionButton.isEnabled = interactive
		mentionButton.tintColor = isMentionTrayVisible ? accent : .secondaryLabel
		photoButton.isEnabled = interactive && picturesCount < 9 && !isUploading
		collapseButton.isEnabled = config?.isInteractionCurrent() == true

		let symbol = isShowingEmoteInput ? "keyboard" : "face.smiling"
		emoteButton.setImage(
			UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)),
			for: .normal
		)
		emoteButton.accessibilityLabel = isShowingEmoteInput
			? String(localized: "Switch to Keyboard")
			: String(localized: "Stickers")

		sendButton.isEnabled = !busy && readyToSend
		sendCircle.backgroundColor = (config?.isSending == true)
			? accent.withAlphaComponent(0.65)
			: readyToSend ? accent : .secondarySystemFill
		if busy {
			sendArrow.isHidden = true
			sendSpinner.color = (config?.isSending == true) ? .white : .secondaryLabel
			sendSpinner.startAnimating()
		} else {
			sendSpinner.stopAnimating()
			sendArrow.isHidden = false
			sendArrow.tintColor = readyToSend ? .white : .tertiaryLabel
		}
		sendButton.accessibilityLabel = busy
			? String(localized: "Sending…")
			: (config?.presentedFailure == .offline || config?.presentedFailure == .rateLimited)
				? String(localized: "Retry")
				: String(localized: "Send")
	}

	// MARK: - Focus & Keyboard

	func requestCollapseFromOverlay() {
		commitMarkedText()
		dismissInput()
		config?.onCollapse()
	}

	func requestFocus(restoring selection: NSRange? = nil) {
		guard canInteract, config?.autoFocusOnAppear == true else { return }
		if BuvidManager.cachedShumengToken() == nil {
			Task.detached(priority: .utility) {
				await BuvidManager.warmShumengTokenIfLoggedIn()
			}
		}
		if let selection {
			savedSelection = selection
		}
		pendingFocus = true
		fulfillFocusIfReady()
		guard pendingFocus else { return }
		focusRetryTask?.cancel()
		focusRetryTask = Task { @MainActor [weak self] in
			for _ in 0..<20 {
				try? await Task.sleep(for: .milliseconds(30))
				guard !Task.isCancelled, let self, self.pendingFocus else { return }
				self.fulfillFocusIfReady()
				if !self.pendingFocus { return }
			}
		}
	}

	func fulfillFocusIfReady() {
		guard pendingFocus, canInteract, textView.isEditable,
			  let window = textView.window, window.isKeyWindow else { return }
		if let saved = savedSelection {
			textView.selectedRange = CommentInputTextView.clampedRange(
				saved,
				length: textView.textStorage.length
			)
			savedSelection = nil
		}
		if textView.isFirstResponder || textView.becomeFirstResponder() {
			pendingFocus = false
			focusRetryTask?.cancel()
			focusRetryTask = nil
			PerfLog.firstTime("comment field focus")
		}
	}

	func dismissInput() {
		pendingFocus = false
		focusRetryTask?.cancel()
		focusRetryTask = nil
		hasStartedEditing = false
		cancelModals()
		closeMentionTray()
		dismissedMentionLocation = nil
		dockSlot?.hideEmotePanel(animated: false)
		textView.resignFirstResponder()
	}

	func tearDown() {
		cooldownTask?.cancel()
		cooldownTask = nil
		scheduledDeadline = nil
		config = nil
		lastContext = nil
		lastFocusCommandID = nil
		lastAutoFocus = false
		savedSelection = nil
		if dockSlot?.panel !== self { dockSlot = nil }
		cancelLegacyUpload()
		dismissInput()
		cancelEmoteLoads()
		emotePanelView?.cancelLoading()
		emotePanelView = nil
		dockSlot?.detach(self)
		dockSlot = nil
		removeFromSuperview()
	}

	private func handleKeyboardWillHide() {
		guard hasStartedEditing,
			  let config,
			  UnifiedComposerDismissPolicy.shouldCollapseOnKeyboardHide(
				isExpanded: config.autoFocusOnAppear,
				isSending: config.isSending,
				isPresentingAuxiliarySheet: dockSlot?.isPresentingModalPicker == true
					|| dockSlot?.isShowingEmotePanel == true
			  ) else { return }
		hasStartedEditing = false
		pendingFocus = false
		dockSlot?.hideEmotePanel(animated: false)
		config.onCollapse()
	}

	private func observeWindowKey() {
		windowKeyObserver = NotificationCenter.default.addObserver(
			forName: UIWindow.didBecomeKeyNotification,
			object: nil,
			queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated {
				self?.fulfillFocusIfReady()
			}
		}
	}

	// MARK: - Stage-Docked Emote Panel

	private func toggleEmoteInput() {
		guard canInteract else { return }
		if isShowingEmoteInput {
			switchToSystemKeyboard(reloadIfFocused: true)
			return
		}
		commitMarkedText()
		closeMentionTray()
		savedSelection = textView.selectedRange
		let account = captureAccountReceipt()
		let panel: CommentEmotePanelView
		if let existing = emotePanelView, existing.matches(account: account) {
			panel = existing
		} else {
			emotePanelView?.cancelLoading()
			panel = CommentEmotePanelView(
				account: account,
				isCurrent: { [weak self] in self?.canInteract == true },
				onPick: { [weak self] token, imageURL, previewImage in
					self?.insertEmote(token: token, imageURL: imageURL, previewImage: previewImage)
				},
				onDelete: { [weak self] in self?.deleteBackwardAtCaret() }
			)
			emotePanelView = panel
		}
		dockSlot?.showEmotePanel(panel)
		textView.resignFirstResponder()
		panel.loadCatalogIfNeeded()
		updateToolbarButtons()
		PerfLog.firstTime("emote picker open")
	}

	private func switchToSystemKeyboard(reloadIfFocused: Bool) {
		guard isShowingEmoteInput else { return }
		if reloadIfFocused {
			dockSlot?.beginReturningFromEmoteToKeyboard()
			if !textView.isFirstResponder {
				if let saved = savedSelection {
					textView.selectedRange = CommentInputTextView.clampedRange(
						saved,
						length: textView.textStorage.length
					)
				}
				_ = textView.becomeFirstResponder()
			}
		} else {
			dockSlot?.hideEmotePanel(animated: false)
		}
		updateToolbarButtons()
	}

	@objc private func handleTextViewTap() {
		if isShowingEmoteInput {
			switchToSystemKeyboard(reloadIfFocused: true)
		}
	}

	func gestureRecognizer(
		_ gestureRecognizer: UIGestureRecognizer,
		shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
	) -> Bool {
		true
	}

	// MARK: - Inline Mention Tray

	private func toggleMentionTray() {
		guard canInteract else { return }
		if isMentionTrayVisible {
			dismissMentionTrayByUser()
			return
		}
		switchToSystemKeyboard(reloadIfFocused: true)
		if !textView.isFirstResponder {
			_ = textView.becomeFirstResponder()
		}
		commitMarkedText()
		dismissedMentionLocation = nil

		if activeMentionMatch() == nil {
			let current = textView.textStorage.string as NSString
			let clamped = CommentInputTextView.clampedRange(
				savedSelection ?? textView.selectedRange,
				length: current.length
			)
			let needsLeadingSpace: Bool
			if clamped.location > 0 {
				let prevScalar = current.substring(with: NSRange(location: clamped.location - 1, length: 1))
				needsLeadingSpace = CommentComposerRichTextRules.isEmailLikePrecedingCharacter(prevScalar)
			} else {
				needsLeadingSpace = false
			}
			insertAtCaret(needsLeadingSpace ? " @" : "@")
		}

		let query = activeMentionMatch()?.query ?? ""
		ensureMentionTray().open(account: captureAccountReceipt(), query: query)
		updateEditorTopSpacing()
		updateToolbarButtons()
		animatePanelLayoutChange()
	}

	private func dismissMentionTrayByUser() {
		dismissedMentionLocation = activeMentionMatch()?.range.location
		closeMentionTray()
	}

	private func closeMentionTray() {
		guard let mentionTray, !mentionTray.isHidden else { return }
		mentionTray.close()
		updateEditorTopSpacing()
		updateToolbarButtons()
		animatePanelLayoutChange()
	}

	private func syncMentionTrayWithCaret() {
		guard canInteract, textView.isFirstResponder, textView.markedTextRange == nil, !isShowingEmoteInput else {
			return
		}
		guard let match = activeMentionMatch() else {
			dismissedMentionLocation = nil
			closeMentionTray()
			return
		}
		if dismissedMentionLocation == match.range.location {
			return
		}
		dismissedMentionLocation = nil
		if !isMentionTrayVisible {
			ensureMentionTray().open(account: captureAccountReceipt(), query: match.query)
			updateEditorTopSpacing()
			updateToolbarButtons()
			animatePanelLayoutChange()
		} else {
			mentionTray?.updateQuery(match.query)
		}
	}

	private func activeMentionMatch() -> (range: NSRange, query: String)? {
		guard textView.markedTextRange == nil else { return nil }
		let selection = textView.selectedRange
		guard selection.location != NSNotFound, selection.length == 0 else { return nil }
		let fullText = textView.textStorage.string as NSString
		guard selection.location <= fullText.length, selection.location > 0 else { return nil }

		let prefix = fullText.substring(to: selection.location) as NSString
		let searchStart = max(0, prefix.length - 25)
		let searchRange = NSRange(location: searchStart, length: prefix.length - searchStart)
		let atRange = prefix.range(of: "@", options: .backwards, range: searchRange)
		guard atRange.location != NSNotFound else { return nil }

		if atRange.location > 0 {
			let preceding = prefix.substring(with: NSRange(location: atRange.location - 1, length: 1))
			if CommentComposerRichTextRules.isEmailLikePrecedingCharacter(preceding) {
				return nil
			}
		}

		let queryStart = atRange.location + atRange.length
		let queryLength = prefix.length - queryStart
		let query = prefix.substring(with: NSRange(location: queryStart, length: queryLength))
		if query.rangeOfCharacter(from: CommentComposerRichTextRules.mentionStopCharacters) != nil {
			return nil
		}
		return (NSRange(location: atRange.location, length: prefix.length - atRange.location), query)
	}

	private func applyMentionPick(_ username: String) {
		guard config?.isInteractionCurrent() == true, config?.uploadScope?.isCurrent() ?? true else { return }
		commitMarkedText()
		let snippet = "@\(username) "
		if let match = activeMentionMatch() {
			let clamped = CommentInputTextView.clampedRange(match.range, length: textView.textStorage.length)
			replaceDisplayRange(clamped, with: NSAttributedString(string: snippet, attributes: defaultTypingAttributes))
		} else {
			insertAtCaret(snippet)
		}
		dismissedMentionLocation = nil
		closeMentionTray()
		if !textView.isFirstResponder {
			_ = textView.becomeFirstResponder()
		}
		updateToolbarButtons()
	}

	// MARK: - Photo Picker & Preview

	private func resolveModalPresenter() -> UIViewController? {
		if let overlay = dockSlot?.modalPresenter,
		   overlay.viewIfLoaded?.window != nil,
		   !overlay.isBeingDismissed,
		   overlay.presentedViewController == nil {
			return overlay
		}
		guard let window, var presenter = window.rootViewController else { return nil }
		while let presented = presenter.presentedViewController {
			guard !presented.isBeingDismissed else { return nil }
			presenter = presented
		}
		guard presenter.viewIfLoaded?.window === window, !presenter.isBeingDismissed else { return nil }
		return presenter
	}

	private func presentPhotoPicker() {
		let count = config?.pictures.count ?? 0
		guard canInteract, !isUploading, count < 9, let presenter = resolveModalPresenter() else { return }
		commitMarkedText()
		closeMentionTray()
		let selectionSnapshot = textView.selectedRange
		savedSelection = selectionSnapshot
		let origin = config?.uploadScope?.context

		hasStartedEditing = false
		dockSlot?.beginModalPicker()
		switchToSystemKeyboard(reloadIfFocused: false)
		textView.resignFirstResponder()

		let session = CommentPhotoPickerSession(selectionLimit: 9 - count)
		activePhotoPicker = session
		session.present(from: presenter) { [weak self, weak session] results in
			guard let self, let session, self.activePhotoPicker === session else { return }
			self.activePhotoPicker = nil
			self.dockSlot?.endModalPicker()
			guard self.config?.uploadScope?.context == origin else { return }
			if !results.isEmpty {
				self.startPhotoUpload(results, origin: origin)
			}
			if self.config?.autoFocusOnAppear == true {
				self.requestFocus(restoring: selectionSnapshot)
			}
			self.updateToolbarButtons()
		}
		updateToolbarButtons()
		PerfLog.firstTime("photo picker open")
	}

	private func presentPhotoPreview(_ picture: ComposedPicture) {
		guard canInteract, let presenter = resolveModalPresenter() else { return }
		closeMentionTray()
		let selectionSnapshot = textView.selectedRange
		savedSelection = selectionSnapshot
		let origin = config?.uploadScope?.context

		hasStartedEditing = false
		dockSlot?.beginModalPicker()
		switchToSystemKeyboard(reloadIfFocused: false)
		textView.resignFirstResponder()

		let session = CommentModalSheetSession()
		activeModalSession = session
		let preview = CommentPhotoPreviewController(url: URL(string: picture.imgSrc.httpsURL)) { [weak session] in
			session?.dismiss()
		} onRemove: { [weak self, weak session] in
			if let index = self?.config?.pictures.firstIndex(of: picture) {
				self?.removePicture(at: index)
			}
			session?.dismiss()
		}
		let nav = UINavigationController(rootViewController: preview)
		session.present(nav, from: presenter) { [weak self, weak session] in
			guard let self, let session, self.activeModalSession === session else { return }
			self.activeModalSession = nil
			self.dockSlot?.endModalPicker()
			guard self.config?.uploadScope?.context == origin else { return }
			if self.config?.autoFocusOnAppear == true {
				self.requestFocus(restoring: selectionSnapshot)
			}
			self.updateToolbarButtons()
		}
		updateToolbarButtons()
	}

	private func removePicture(at index: Int) {
		guard let config, config.isInteractionCurrent(), !config.isSending,
			  config.uploadScope?.isCurrent() ?? true,
			  config.pictures.indices.contains(index) else { return }
		var updated = config.pictures
		updated.remove(at: index)
		config.onPicturesChange(updated)
	}

	@MainActor
	private final class UploadPictureTarget {
		private let read: () -> [ComposedPicture]
		private let write: ([ComposedPicture]) -> Void
		private let isStillCurrent: () -> Bool

		init(
			read: @escaping () -> [ComposedPicture],
			write: @escaping ([ComposedPicture]) -> Void,
			isStillCurrent: @escaping () -> Bool
		) {
			self.read = read
			self.write = write
			self.isStillCurrent = isStillCurrent
		}

		var count: Int { read().count }
		var canContinue: Bool { isStillCurrent() }

		func append(_ picture: ComposedPicture) {
			var updated = read()
			guard updated.count < 9 else { return }
			updated.append(picture)
			write(updated)
		}
	}

	private func syncPhotoStrip() {
		photoStrip.update(
			pictures: config?.pictures ?? [],
			isUploading: isUploading,
			isEnabled: canInteract
		)
		updateEditorTopSpacing()
	}

	private func cancelLegacyUpload() {
		legacyUploadID = nil
		legacyUploadTask?.cancel()
		legacyUploadTask = nil
		if legacyIsUploading {
			legacyIsUploading = false
			syncPhotoStrip()
			updateToolbarButtons()
		}
	}

	private func startPhotoUpload(_ results: [PHPickerResult], origin: CommentComposerUploadOwner.Context?) {
		guard let config, config.isInteractionCurrent(), !isUploading else { return }
		let providers = results.map { CommentUploadImage.SendableProvider($0.itemProvider) }
		let target = UploadPictureTarget(
			read: config.readPictures,
			write: config.onPicturesChange,
			isStillCurrent: config.isInteractionCurrent
		)
		if let scope = config.uploadScope {
			guard let origin, let batch = scope.prepare(origin: origin) else { return }
			let task = Task { @MainActor [weak self] in
				defer {
					scope.owner.finish(batch)
					self?.syncPhotoStrip()
					self?.updateToolbarButtons()
				}
				await Self.uploadProviders(
					providers,
					target: target,
					admitted: { scope.admits(batch) }
				) { message in
					scope.owner.setError(message, for: batch)
					self?.presentErrorAlert(message)
				}
			}
			scope.owner.attach(task, to: batch)
		} else {
			legacyUploadTask?.cancel()
			let uploadID = UUID()
			legacyUploadID = uploadID
			legacyIsUploading = true
			syncPhotoStrip()
			updateToolbarButtons()
			legacyUploadTask = Task { @MainActor [weak self] in
				defer {
					if let self, self.legacyUploadID == uploadID {
						self.legacyUploadID = nil
						self.legacyUploadTask = nil
						self.legacyIsUploading = false
						self.syncPhotoStrip()
						self.updateToolbarButtons()
					}
				}
				await Self.uploadProviders(
					providers,
					target: target,
					admitted: { [weak self] in
						guard let self, self.legacyUploadID == uploadID else { return false }
						return target.canContinue
					}
				) { message in
					self?.presentErrorAlert(message)
				}
			}
		}
		updateToolbarButtons()
	}

	private static func uploadProviders(
		_ providers: [CommentUploadImage.SendableProvider],
		target: UploadPictureTarget,
		admitted: () -> Bool,
		onError: (String) -> Void
	) async {
		for provider in providers {
			guard !Task.isCancelled, admitted(), target.count < 9 else { return }
			do {
				let data = try await CommentUploadImage.read(provider)
				guard !Task.isCancelled, admitted() else { return }
				let prepared = try await CommentUploadImage.prepare(data)
				guard !Task.isCancelled, admitted() else { return }
				let result = try await UploadAPI.uploadImage(prepared.data)
				guard !Task.isCancelled, admitted(), target.count < 9 else { return }
				target.append(ComposedPicture(
					imgSrc: result.imageUrl,
					width: result.imageWidth ?? prepared.width,
					height: result.imageHeight ?? prepared.height
				))
			} catch {
				guard !Task.isCancelled, admitted(),
					  !(error is CancellationError),
					  (error as? BiliError)?.isCancellation != true else { return }
				PlayerLog.log("[Composer] image upload failed: \(error)")
				onError(String(format: String(localized: "Image upload failed: %@"), error.localizedDescription))
				return
			}
		}
	}

	private func presentErrorAlert(_ message: String) {
		guard let presenter = resolveModalPresenter() else { return }
		let alert = UIAlertController(
			title: String(localized: "Operation Failed"),
			message: message,
			preferredStyle: .alert
		)
		alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
		presenter.present(alert, animated: true)
	}

	private func cancelModals(resumeKeyboard: Bool = false) {
		let hadModal = activePhotoPicker != nil || activeModalSession != nil
		activePhotoPicker?.cancel()
		activePhotoPicker = nil
		activeModalSession?.cancel()
		activeModalSession = nil
		if hadModal {
			dockSlot?.endModalPicker(resumeKeyboard: resumeKeyboard)
		}
	}

	private func captureAccountReceipt() -> CommentEditingPickerReceipt {
		let mid = AuthManager.shared.dedeUserID.flatMap(Int.init)
		return CommentEditingPickerReceipt(
			mid: mid.flatMap { $0 > 0 ? $0 : nil },
			identityRevision: AccountManager.shared.identityRevision
		)
	}

	// MARK: - Rich Text Rendering & Editing Helpers

	private var currentBodyFont: UIFont {
		UIFont.preferredFont(forTextStyle: .body)
	}

	private var defaultTypingAttributes: [NSAttributedString.Key: Any] {
		[
			.font: currentBodyFont,
			.foregroundColor: UIColor.label,
		]
	}

	private func currentPlainText() -> String {
		CommentInputTextView.serializedPlainText(from: textView.textStorage)
	}

	private func cancelEmoteLoads() {
		for task in emoteLoadTasks.values {
			task.cancel()
		}
		emoteLoadTasks.removeAll()
	}

	private func refreshTypographyAfterTraitChange() {
		let font = currentBodyFont
		let full = NSRange(location: 0, length: textView.textStorage.length)
		if full.length > 0 {
			textView.textStorage.enumerateAttribute(.attachment, in: full, options: []) { value, _, _ in
				if let emote = value as? CommentEmoteAttachment {
					emote.updateFont(font)
				}
			}
		}
		applyRichFormattingIfNeeded()
		updateTextViewHeight()
	}

	private func setPlainTextFromExternal(_ plainText: String, plainSelection: NSRange?) {
		isSynchronizingText = true
		textView.attributedText = NSAttributedString(string: plainText, attributes: defaultTypingAttributes)
		textView.typingAttributes = defaultTypingAttributes
		isSynchronizingText = false

		applyRichFormattingIfNeeded()

		let displayRange: NSRange
		if let plainSelection {
			displayRange = CommentInputTextView.displayRange(for: plainSelection, in: textView.textStorage)
		} else {
			displayRange = NSRange(location: textView.textStorage.length, length: 0)
		}
		isSynchronizingText = true
		textView.selectedRange = CommentInputTextView.clampedRange(displayRange, length: textView.textStorage.length)
		isSynchronizingText = false
		savedSelection = textView.selectedRange
		updateTextViewHeight()
	}

	private func makeEmoteAttributedString(
		token: String,
		imageURL: String,
		image: UIImage
	) -> NSAttributedString {
		let attachment = CommentEmoteAttachment(token: token, imageURL: imageURL, image: image, font: currentBodyFont)
		let mutable = NSMutableAttributedString(attachment: attachment)
		mutable.addAttributes(defaultTypingAttributes, range: NSRange(location: 0, length: mutable.length))
		return mutable
	}

	private func insertEmote(token: String, imageURL: String?, previewImage: UIImage?) {
		guard config?.isInteractionCurrent() == true, config?.uploadScope?.isCurrent() ?? true else { return }
		commitMarkedText()
		guard let imageURL, !imageURL.isEmpty else {
			insertAtCaret(token)
			return
		}
		CommentEmoteCatalog.shared.register(token: token, url: imageURL)

		let boxHeight = currentBodyFont.emoteBoxHeight
		let readyImage = EmoteImageLoader.shared.residentImage(
			for: imageURL,
			height: boxHeight,
			source: .original
		) ?? previewImage

		if let readyImage {
			let clamped = CommentInputTextView.clampedRange(
				savedSelection ?? textView.selectedRange,
				length: textView.textStorage.length
			)
			let piece = makeEmoteAttributedString(token: token, imageURL: imageURL, image: readyImage)
			replaceDisplayRange(clamped, with: piece)
		} else {
			insertAtCaret(token)
			scheduleEmoteImageLoad(url: imageURL, height: boxHeight)
		}
	}

	private func replaceDisplayRange(_ range: NSRange, with replacement: NSAttributedString) {
		let clamped = CommentInputTextView.clampedRange(range, length: textView.textStorage.length)
		let nextCaret = NSRange(location: clamped.location + replacement.length, length: 0)

		isSynchronizingText = true
		textView.textStorage.beginEditing()
		textView.textStorage.replaceCharacters(in: clamped, with: replacement)
		textView.textStorage.endEditing()
		textView.selectedRange = CommentInputTextView.clampedRange(nextCaret, length: textView.textStorage.length)
		textView.typingAttributes = defaultTypingAttributes
		isSynchronizingText = false

		applyRichFormattingIfNeeded()

		savedSelection = textView.selectedRange
		textView.scrollRangeToVisible(textView.selectedRange)
		updatePlaceholderVisibility()
		updateTextViewHeight()

		let plain = currentPlainText()
		let plainSel = CommentInputTextView.plainRange(for: textView.selectedRange, in: textView.textStorage)
		config?.onTextChange(plain)
		config?.onSelectionChange(plainSel)
		updateToolbarButtons()
	}

	func insertAtCaret(_ snippet: String) {
		guard config?.isInteractionCurrent() == true, config?.uploadScope?.isCurrent() ?? true else { return }
		commitMarkedText()
		let rawRange = savedSelection ?? textView.selectedRange
		let clamped = CommentInputTextView.clampedRange(rawRange, length: textView.textStorage.length)
		replaceDisplayRange(clamped, with: NSAttributedString(string: snippet, attributes: defaultTypingAttributes))
	}

	func deleteBackwardAtCaret() {
		guard config?.isInteractionCurrent() == true, config?.uploadScope?.isCurrent() ?? true else { return }
		commitMarkedText()
		let current = textView.textStorage.string
		let ns = current as NSString
		let rawRange = savedSelection ?? textView.selectedRange
		let clamped = CommentInputTextView.clampedRange(rawRange, length: ns.length)

		let deleteRange: NSRange
		if clamped.length > 0 {
			deleteRange = clamped
		} else if clamped.location > 0 {
			deleteRange = ns.rangeOfComposedCharacterSequence(at: clamped.location - 1)
		} else {
			return
		}

		replaceDisplayRange(deleteRange, with: NSAttributedString())
	}

	private func applyRichFormattingIfNeeded() {
		guard textView.markedTextRange == nil else { return }
		let storage = textView.textStorage
		let font = currentBodyFont
		let boxHeight = font.emoteBoxHeight
		let accent = UIColor.biliAccent

		var selected = textView.selectedRange
		var needsCatalogPreload = false
		var urlsToLoad: [String] = []

		isSynchronizingText = true
		storage.beginEditing()

		let rawString = storage.string
		if rawString.contains("["), rawString.contains("]"), let emoteRegex = CommentComposerRichTextRules.emoteTokenRegex {
			let fullRange = NSRange(location: 0, length: storage.length)
			let matches = emoteRegex.matches(in: rawString, range: fullRange)
			let ns = rawString as NSString
			for match in matches.reversed() {
				let token = ns.substring(with: match.range)
				if let url = CommentEmoteCatalog.shared.url(for: token) {
					if let image = EmoteImageLoader.shared.residentImage(
						for: url,
						height: boxHeight,
						source: .original
					) {
						let piece = makeEmoteAttributedString(token: token, imageURL: url, image: image)
						storage.replaceCharacters(in: match.range, with: piece)
						let delta = match.range.length - piece.length
						if selected.location != NSNotFound {
							let matchEnd = match.range.location + match.range.length
							if selected.location >= matchEnd {
								selected.location = max(0, selected.location - delta)
							} else if selected.location > match.range.location {
								selected.location = match.range.location + piece.length
								selected.length = 0
							}
						}
					} else {
						urlsToLoad.append(url)
					}
				} else {
					needsCatalogPreload = true
				}
			}
		}

		let updatedFull = NSRange(location: 0, length: storage.length)
		if updatedFull.length > 0 {
			storage.addAttributes([.font: font, .foregroundColor: UIColor.label], range: updatedFull)
			let text = storage.string
			let ns = text as NSString

			if text.contains("@"), let mentionRegex = CommentComposerRichTextRules.mentionHighlightRegex {
				for match in mentionRegex.matches(in: text, range: updatedFull) {
					if match.range.location > 0 {
						let prev = ns.substring(with: NSRange(location: match.range.location - 1, length: 1))
						if CommentComposerRichTextRules.isEmailLikePrecedingCharacter(prev) { continue }
					}
					storage.addAttribute(.foregroundColor, value: accent, range: match.range)
				}
			}

			if text.contains("#"), let topicRegex = CommentComposerRichTextRules.topicHighlightRegex {
				for match in topicRegex.matches(in: text, range: updatedFull) {
					storage.addAttribute(.foregroundColor, value: accent, range: match.range)
				}
			}

			if text.contains(":"), let timestampRegex = CommentComposerRichTextRules.timestampHighlightRegex {
				for match in timestampRegex.matches(in: text, range: updatedFull) {
					storage.addAttribute(.foregroundColor, value: accent, range: match.range)
				}
			}
		}

		storage.endEditing()
		if selected.location != NSNotFound {
			let clamped = CommentInputTextView.clampedRange(selected, length: storage.length)
			if textView.selectedRange != clamped {
				textView.selectedRange = clamped
			}
			savedSelection = textView.selectedRange
		}
		textView.typingAttributes = defaultTypingAttributes
		isSynchronizingText = false

		for url in Set(urlsToLoad) {
			scheduleEmoteImageLoad(url: url, height: boxHeight)
		}
		if needsCatalogPreload {
			let account = captureAccountReceipt()
			CommentEmoteCatalog.shared.preloadIfNeeded(account: account) { [weak self] in
				guard let self, self.textView.markedTextRange == nil else { return }
				self.applyRichFormattingIfNeeded()
				self.updateTextViewHeight()
			}
		}
	}

	private func scheduleEmoteImageLoad(url: String, height: CGFloat) {
		guard emoteLoadTasks[url] == nil else { return }
		let scale = max(1, traitCollection.displayScale)
		emoteLoadTasks[url] = Task { @MainActor [weak self] in
			defer { self?.emoteLoadTasks[url] = nil }
			let image = await EmoteImageLoader.shared.image(
				for: url,
				height: height,
				scale: scale,
				source: .original
			)
			guard !Task.isCancelled, image != nil, let self, self.textView.markedTextRange == nil else { return }
			self.applyRichFormattingIfNeeded()
			self.updateTextViewHeight()
		}
	}

	func commitMarkedText() {
		guard textView.markedTextRange != nil else { return }
		textView.unmarkText()
		applyRichFormattingIfNeeded()
		publishTextChange()
	}

	private func triggerSend() {
		guard config?.isInteractionCurrent() == true else { return }
		commitMarkedText()
		closeMentionTray()
		guard canSend else { return }
		config?.onSend()
	}

	private func updatePlaceholderVisibility() {
		let hasText = textView.textStorage.length > 0 || textView.markedTextRange != nil
		placeholderLabel.isHidden = hasText
	}

	private func updateTextViewHeight() {
		let width = textView.bounds.width > 1 ? textView.bounds.width : max(1, bounds.width - AppSpacing.l * 2)
		lastMeasuredTextWidth = width
		let lineHeight = currentBodyFont.lineHeight
		let minHeight = ceil(lineHeight * CGFloat(Self.minimumLines))
		let maxHeight = ceil(lineHeight * CGFloat(Self.maximumLines))
		let fitting = ceil(textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
		let targetHeight = min(maxHeight, max(minHeight, fitting))
		let shouldScroll = fitting > maxHeight + 1
		if textView.isScrollEnabled != shouldScroll {
			textView.isScrollEnabled = shouldScroll
		}
		if abs(textViewHeightConstraint.constant - targetHeight) > 0.5 {
			textViewHeightConstraint.constant = targetHeight
			invalidateIntrinsicContentSize()
		}
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let width = textView.bounds.width > 1 ? textView.bounds.width : max(1, bounds.width - AppSpacing.l * 2)
		if abs(width - lastMeasuredTextWidth) > 0.5 {
			updateTextViewHeight()
		}
	}

	func textViewDidBeginEditing(_ textView: UITextView) {
		hasStartedEditing = true
		if isShowingEmoteInput {
			dockSlot?.beginReturningFromEmoteToKeyboard()
			updateToolbarButtons()
		}
		updatePlaceholderVisibility()
	}

	func textViewDidChange(_ textView: UITextView) {
		updatePlaceholderVisibility()
		guard !isSynchronizingText else {
			updateTextViewHeight()
			return
		}
		applyRichFormattingIfNeeded()
		updateTextViewHeight()
		if textView.markedTextRange != nil {
			updateToolbarButtons()
		} else {
			publishTextChange()
		}
		syncMentionTrayWithCaret()
	}

	func textViewDidChangeSelection(_ textView: UITextView) {
		guard textView.isFirstResponder, textView.markedTextRange == nil, !isSynchronizingText else { return }
		savedSelection = textView.selectedRange
		textView.typingAttributes = defaultTypingAttributes
		let plainSel = CommentInputTextView.plainRange(for: textView.selectedRange, in: textView.textStorage)
		config?.onSelectionChange(plainSel)
		syncMentionTrayWithCaret()
	}

	private func publishTextChange() {
		guard textView.markedTextRange == nil, !isSynchronizingText else { return }
		let value = currentPlainText()
		savedSelection = textView.selectedRange
		let plainSel = CommentInputTextView.plainRange(for: textView.selectedRange, in: textView.textStorage)
		config?.onTextChange(value)
		config?.onSelectionChange(plainSel)
		updateToolbarButtons()
	}
}
