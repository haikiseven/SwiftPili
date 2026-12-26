import PhotosUI
import UIKit

@MainActor
final class ComposeMomentController: UIViewController, UITextViewDelegate {
	private static let emotePanelHeight: CGFloat = 276

	private let session: ComposeMomentSession
	var onPost: ComposeMomentSession.Post
	var onClose: () -> Void
	var accent: UIColor = .biliAccent {
		didSet {
			guard isViewLoaded, accent != oldValue else { return }
			view.tintColor = accent
			updateToolbarButtons()
			applyInlineHighlighting()
		}
	}

	let editor = UITextView()
	private let placeholder = UILabel()
	private let grid = UIStackView()
	private var displayedPhotoKey: [UUID] = []
	private let statusLabel = UILabel()
	private let progress = UIActivityIndicatorView(style: .medium)
	private let progressRow = UIStackView()

	private let dockContainer = UIView()
	private let dockStack = UIStackView()
	private var mentionTray: CommentMentionTrayView?
	private var isMentionTrayVisible: Bool { mentionTray?.isHidden == false }
	private var dismissedMentionLocation: Int?

	private let toolbarView = UIView()
	private let toolbarDivider = UIView()
	private let photoButton = UIButton(type: .system)
	private let emoteButton = UIButton(type: .system)
	private let mentionButton = UIButton(type: .system)
	private let topicButton = UIButton(type: .system)
	private let loading = UIActivityIndicatorView(style: .medium)
	private let counter = UILabel()
	private let clearButton = UIButton(type: .system)

	private let emoteSlot = UIView()
	private var emoteSlotHeight: NSLayoutConstraint!
	private var emotePanel: CommentEmotePanelView?
	private var isEmotePanelVisible = false
	private var dockKeyboardBottom: NSLayoutConstraint!
	private var dockSafeBottom: NSLayoutConstraint!

	private let posting = UIActivityIndicatorView(style: .medium)
	private lazy var postingItem = UIBarButtonItem(customView: posting)
	private lazy var postItem = UIBarButtonItem(
		title: String(localized: "Post"), style: .done, target: self, action: #selector(submit)
	)
	private var picker: CommentPhotoPickerSession?
	private var loadTask: Task<Void, Never>?
	private var postTask: Task<Void, Never>?
	private var isApplyingHighlights = false

	init(session: ComposeMomentSession, onPost: @escaping ComposeMomentSession.Post, onClose: @escaping () -> Void) {
		self.session = session
		self.onPost = onPost
		self.onClose = onClose
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = .systemBackground
		view.tintColor = accent
		title = String(localized: "New Moment")
		navigationItem.largeTitleDisplayMode = .never
		navigationItem.leftBarButtonItem = UIBarButtonItem(
			title: String(localized: "Cancel"), style: .plain, target: self, action: #selector(cancel)
		)
		let command = UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(submit))
		command.discoverabilityTitle = postItem.title
		addKeyCommand(command)

		setupLayout()
		updateFonts()
		registerForTraitChanges([
			UITraitPreferredContentSizeCategory.self,
			UITraitHorizontalSizeClass.self,
			UITraitUserInterfaceStyle.self,
		]) { (controller: ComposeMomentController, _: UITraitCollection) in
			controller.updateFonts()
			controller.applyInlineHighlighting()
		}
		// Restore only once. Representable updates must not reset selection, marked text or undo history.
		editor.text = session.text
		editor.delegate = self
		applyInlineHighlighting()
		session.onChange = { [weak self] in self?.render() }
		render()
	}

	private func setupLayout() {
		editor.backgroundColor = .clear
		editor.textColor = .label
		editor.isScrollEnabled = false
		editor.textContainerInset = UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
		editor.textContainer.lineFragmentPadding = 0
		editor.accessibilityLabel = String(localized: "Share what's on your mind...")

		placeholder.text = editor.accessibilityLabel
		placeholder.textColor = .tertiaryLabel
		placeholder.numberOfLines = 0
		placeholder.isAccessibilityElement = false
		placeholder.isUserInteractionEnabled = false
		placeholder.translatesAutoresizingMaskIntoConstraints = false
		editor.addSubview(placeholder)

		grid.axis = .vertical
		grid.spacing = 8

		statusLabel.textColor = .secondaryLabel
		statusLabel.numberOfLines = 0
		progressRow.spacing = 8
		progressRow.alignment = .center
		progressRow.addArrangedSubview(progress)
		progressRow.addArrangedSubview(statusLabel)

		let content = UIStackView(arrangedSubviews: [editor, grid, progressRow])
		content.axis = .vertical
		content.spacing = 16
		content.alignment = .center

		let scroll = UIScrollView()
		scroll.contentInsetAdjustmentBehavior = .never
		scroll.keyboardDismissMode = .interactive
		scroll.alwaysBounceVertical = true

		setupDock()

		for item in [scroll, dockContainer] {
			view.addSubview(item)
			item.translatesAutoresizingMaskIntoConstraints = false
		}
		scroll.addSubview(content)
		content.translatesAutoresizingMaskIntoConstraints = false

		let safe = view.safeAreaLayoutGuide
		let guide = scroll.contentLayoutGuide
		dockKeyboardBottom = dockContainer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
		dockSafeBottom = dockContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor)
		dockSafeBottom.isActive = false

		NSLayoutConstraint.activate([
			dockContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			dockContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			dockKeyboardBottom,

			scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			scroll.topAnchor.constraint(equalTo: safe.topAnchor),
			scroll.bottomAnchor.constraint(equalTo: dockContainer.topAnchor),

			content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
			content.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
			content.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
			content.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
			content.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -20),

			editor.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -32),
			editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
			placeholder.topAnchor.constraint(equalTo: editor.topAnchor, constant: 10),
			placeholder.leadingAnchor.constraint(equalTo: editor.leadingAnchor),
			placeholder.trailingAnchor.constraint(equalTo: editor.trailingAnchor),
			grid.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -32),
			progressRow.widthAnchor.constraint(equalTo: grid.widthAnchor),
		])
	}

	private func setupDock() {
		dockContainer.backgroundColor = .secondarySystemBackground
		dockStack.axis = .vertical
		dockStack.alignment = .fill
		dockStack.spacing = 0
		dockStack.translatesAutoresizingMaskIntoConstraints = false
		dockContainer.addSubview(dockStack)

		toolbarDivider.backgroundColor = AppDivider.subtle.color
		toolbarDivider.translatesAutoresizingMaskIntoConstraints = false
		dockContainer.addSubview(toolbarDivider)

		photoButton.accessibilityIdentifier = "composeMoment.photo"
		photoButton.accessibilityLabel = String(localized: "Add photos")
		photoButton.addTarget(self, action: #selector(pickPhotos), for: .touchUpInside)

		emoteButton.accessibilityIdentifier = "composeMoment.emote"
		emoteButton.accessibilityLabel = String(localized: "Emotes")
		emoteButton.addTarget(self, action: #selector(toggleEmotes), for: .touchUpInside)

		mentionButton.accessibilityIdentifier = "composeMoment.mention"
		mentionButton.accessibilityLabel = String(localized: "Mention user")
		mentionButton.addTarget(self, action: #selector(toggleMention), for: .touchUpInside)

		topicButton.accessibilityIdentifier = "composeMoment.topic"
		topicButton.accessibilityLabel = String(localized: "Add Topic")
		topicButton.addTarget(self, action: #selector(insertTopic), for: .touchUpInside)

		loading.hidesWhenStopped = true
		loading.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)

		clearButton.accessibilityIdentifier = "composeMoment.clear"
		clearButton.accessibilityLabel = String(localized: "Clear")
		clearButton.showsMenuAsPrimaryAction = true
		clearButton.menu = UIMenu(children: [
			UIAction(
				title: String(localized: "Clear"),
				image: UIImage(systemName: "trash"),
				attributes: .destructive
			) { [weak self] _ in
				self?.clear()
			},
		])

		let spacer = UIView()
		spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

		let bar = UIStackView(arrangedSubviews: [
			photoButton, emoteButton, mentionButton, topicButton, loading, spacer, counter, clearButton,
		])
		bar.alignment = .center
		bar.spacing = 6
		bar.setCustomSpacing(10, after: counter)
		bar.translatesAutoresizingMaskIntoConstraints = false
		toolbarView.addSubview(bar)

		let safe = toolbarView.safeAreaLayoutGuide
		NSLayoutConstraint.activate([
			bar.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
			bar.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
			bar.topAnchor.constraint(equalTo: toolbarView.topAnchor, constant: 6),
			bar.bottomAnchor.constraint(equalTo: toolbarView.bottomAnchor, constant: -6),
			photoButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
			emoteButton.widthAnchor.constraint(equalToConstant: 38),
			emoteButton.heightAnchor.constraint(equalToConstant: 36),
			mentionButton.widthAnchor.constraint(equalToConstant: 38),
			mentionButton.heightAnchor.constraint(equalToConstant: 36),
			topicButton.widthAnchor.constraint(equalToConstant: 38),
			topicButton.heightAnchor.constraint(equalToConstant: 36),
			clearButton.widthAnchor.constraint(equalToConstant: 36),
			clearButton.heightAnchor.constraint(equalToConstant: 36),
		])

		emoteSlot.clipsToBounds = true
		emoteSlot.isHidden = true
		emoteSlotHeight = emoteSlot.heightAnchor.constraint(equalToConstant: 0)
		emoteSlotHeight.priority = UILayoutPriority(999)
		emoteSlotHeight.isActive = true

		dockStack.addArrangedSubview(toolbarView)
		dockStack.addArrangedSubview(emoteSlot)

		NSLayoutConstraint.activate([
			AppDivider.constraint(for: toolbarDivider),
			toolbarDivider.topAnchor.constraint(equalTo: dockContainer.topAnchor),
			toolbarDivider.leadingAnchor.constraint(equalTo: dockContainer.leadingAnchor),
			toolbarDivider.trailingAnchor.constraint(equalTo: dockContainer.trailingAnchor),

			dockStack.topAnchor.constraint(equalTo: dockContainer.topAnchor),
			dockStack.leadingAnchor.constraint(equalTo: dockContainer.leadingAnchor),
			dockStack.trailingAnchor.constraint(equalTo: dockContainer.trailingAnchor),
			dockStack.bottomAnchor.constraint(equalTo: dockContainer.bottomAnchor),
		])
	}

	private func currentPickerReceipt() -> CommentEditingPickerReceipt {
		let mid = AuthManager.shared.dedeUserID.flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
		return CommentEditingPickerReceipt(mid: mid, identityRevision: AccountManager.shared.identityRevision)
	}

	private func ensureMentionTray() -> CommentMentionTrayView {
		if let mentionTray { return mentionTray }
		let tray = CommentMentionTrayView()
		tray.isCurrent = { [weak self] in
			guard let self else { return false }
			return !self.session.isPosting
		}
		tray.onPickUser = { [weak self] user in
			self?.applyMentionPick(user)
		}
		tray.onClose = { [weak self] in
			self?.dismissMentionTray(byUser: true)
		}
		tray.onLayoutChange = { [weak self] in
			self?.animateDockLayout()
		}
		dockStack.insertArrangedSubview(tray, at: 0)
		mentionTray = tray
		return tray
	}

	private func ensureEmotePanel() -> CommentEmotePanelView {
		let receipt = currentPickerReceipt()
		if let emotePanel, emotePanel.matches(account: receipt) {
			return emotePanel
		}
		emotePanel?.cancelLoading()
		emotePanel?.removeFromSuperview()
		let panel = CommentEmotePanelView(
			account: receipt,
			isCurrent: { [weak self] in
				guard let self else { return false }
				return !self.session.isPosting
			},
			onPick: { [weak self] token, _, _ in
				self?.insertTextAtCursor(token)
			},
			onDelete: { [weak self] in
				self?.deleteBackward()
			}
		)
		panel.translatesAutoresizingMaskIntoConstraints = false
		emoteSlot.addSubview(panel)
		NSLayoutConstraint.activate([
			panel.leadingAnchor.constraint(equalTo: emoteSlot.leadingAnchor),
			panel.trailingAnchor.constraint(equalTo: emoteSlot.trailingAnchor),
			panel.topAnchor.constraint(equalTo: emoteSlot.topAnchor),
			panel.bottomAnchor.constraint(equalTo: emoteSlot.bottomAnchor),
		])
		emotePanel = panel
		return panel
	}

	private func animateDockLayout() {
		guard viewIfLoaded?.window != nil else { return }
		if UIAccessibility.isReduceMotionEnabled {
			view.layoutIfNeeded()
			return
		}
		UIView.animate(
			withDuration: 0.22,
			delay: 0,
			options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]
		) {
			self.view.layoutIfNeeded()
		}
	}

	private func updateFonts() {
		editor.font = UIKitFeedFont.font(for: .messageBody, traitCollection: traitCollection)
		placeholder.font = editor.font
		statusLabel.font = .preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
		counter.font = UIKitFeedFont.font(for: .messageMeta, monospacedDigit: true, traitCollection: traitCollection)
		updateToolbarButtons()
	}

	private func updateToolbarButtons() {
		let iconConfig = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
		let count = session.photos.count
		let photosFull = session.remaining == 0

		var photoConfig = UIButton.Configuration.plain()
		photoConfig.image = UIImage(systemName: count > 0 ? "photo.fill.on.rectangle.fill" : "photo.on.rectangle.angled")
		photoConfig.preferredSymbolConfigurationForImage = iconConfig
		photoConfig.baseForegroundColor = count > 0 ? (photosFull ? .secondaryLabel : accent) : .secondaryLabel
		photoConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
		if count > 0 {
			photoConfig.title = "\(count)/\(ComposeMomentSession.maxImages)"
			photoConfig.imagePadding = 5
			let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
			photoConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
				var out = incoming
				out.font = .monospacedDigitSystemFont(ofSize: caption.pointSize, weight: .medium)
				return out
			}
		}
		photoButton.configuration = photoConfig

		var emoteConfig = UIButton.Configuration.plain()
		emoteConfig.image = UIImage(systemName: isEmotePanelVisible ? "keyboard" : "face.smiling")
		emoteConfig.preferredSymbolConfigurationForImage = iconConfig
		emoteConfig.baseForegroundColor = isEmotePanelVisible ? accent : .secondaryLabel
		emoteConfig.contentInsets = .zero
		emoteButton.configuration = emoteConfig

		var mentionConfig = UIButton.Configuration.plain()
		mentionConfig.image = UIImage(systemName: "at")
		mentionConfig.preferredSymbolConfigurationForImage = iconConfig
		mentionConfig.baseForegroundColor = isMentionTrayVisible ? accent : .secondaryLabel
		mentionConfig.contentInsets = .zero
		mentionButton.configuration = mentionConfig

		var topicConfig = UIButton.Configuration.plain()
		topicConfig.image = UIImage(systemName: "number")
		topicConfig.preferredSymbolConfigurationForImage = iconConfig
		topicConfig.baseForegroundColor = .secondaryLabel
		topicConfig.contentInsets = .zero
		topicButton.configuration = topicConfig

		var clearConfig = UIButton.Configuration.plain()
		clearConfig.image = UIImage(systemName: "trash")
		clearConfig.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)
		clearConfig.baseForegroundColor = .tertiaryLabel
		clearConfig.contentInsets = .zero
		clearButton.configuration = clearConfig
	}

	private func render() {
		placeholder.isHidden = !session.text.isEmpty
		counter.text = session.count > 0 ? String(session.count) : nil
		counter.isHidden = session.count == 0
		counter.textColor = .secondaryLabel
		clearButton.isHidden = !session.hasContent
		clearButton.isEnabled = !session.isPosting
		navigationItem.leftBarButtonItem?.isEnabled = !session.isPosting
		postItem.isEnabled = session.canSubmit
		let right = session.isPosting ? postingItem : postItem
		if navigationItem.rightBarButtonItem !== right { navigationItem.rightBarButtonItem = right }
		session.isPosting ? posting.startAnimating() : posting.stopAnimating()
		session.isLoading ? loading.startAnimating() : loading.stopAnimating()
		progressRow.isHidden = !session.isPosting
		session.isPosting ? progress.startAnimating() : progress.stopAnimating()
		statusLabel.text = session.status
		updateGrid()
		let interactive = !session.isPosting
		photoButton.isEnabled = session.remaining > 0 && interactive && !session.isLoading
		emoteButton.isEnabled = interactive
		mentionButton.isEnabled = interactive
		topicButton.isEnabled = interactive
		updateToolbarButtons()
	}

	private func updateGrid() {
		let ids = session.photos.map(\.id)
		grid.isHidden = ids.isEmpty
		grid.isUserInteractionEnabled = !session.isPosting
		guard displayedPhotoKey != ids else { return }
		displayedPhotoKey = ids
		grid.arrangedSubviews.forEach { $0.removeFromSuperview() }
		guard !ids.isEmpty else { return }
		let showsAddTile = session.remaining > 0
		let totalSlots = ids.count + (showsAddTile ? 1 : 0)
		for start in stride(from: 0, to: totalSlots, by: 3) {
			let row = UIStackView()
			row.spacing = 8
			row.distribution = .fillEqually
			for index in start..<(start + 3) {
				if index < ids.count {
					row.addArrangedSubview(tile(session.photos[index]))
				} else if index == ids.count && showsAddTile {
					row.addArrangedSubview(makeAddPhotoTile())
				} else {
					row.addArrangedSubview(UIView())
				}
			}
			grid.addArrangedSubview(row)
		}
	}

	private func tile(_ photo: ComposeMomentPhoto) -> UIView {
		let image = UIImageView(image: photo.image)
		image.isUserInteractionEnabled = true
		image.contentMode = .scaleAspectFill
		image.clipsToBounds = true
		image.layer.cornerRadius = 12
		image.layer.cornerCurve = .continuous
		image.layer.borderWidth = AppStroke.hairlineWidth
		image.layer.borderColor = UIColor.separator.withAlphaComponent(0.25).resolvedColor(with: traitCollection).cgColor
		image.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: UIImageView, _) in
			view.layer.borderColor = UIColor.separator.withAlphaComponent(0.25).resolvedColor(with: view.traitCollection).cgColor
		}
		image.heightAnchor.constraint(equalTo: image.widthAnchor).isActive = true

		let button = UIButton(primaryAction: UIAction { [weak self, id = photo.id] _ in
			guard let self else { return }
			UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.2) {
				self.session.remove(id)
				self.view.layoutIfNeeded()
			}
		})
		let palette = UIImage.SymbolConfiguration(paletteColors: [.white, .black.withAlphaComponent(0.65)])
		let symbol = UIImage(systemName: "xmark.circle.fill", withConfiguration: palette)
		button.setImage(symbol, for: .normal)
		button.setPreferredSymbolConfiguration(.init(pointSize: 18, weight: .semibold), forImageIn: .normal)
		button.accessibilityLabel = String(localized: "Remove Photo")
		button.translatesAutoresizingMaskIntoConstraints = false
		image.addSubview(button)
		NSLayoutConstraint.activate([
			button.topAnchor.constraint(equalTo: image.topAnchor, constant: 2),
			button.trailingAnchor.constraint(equalTo: image.trailingAnchor, constant: -2),
			button.widthAnchor.constraint(equalToConstant: 32),
			button.heightAnchor.constraint(equalTo: button.widthAnchor),
		])
		return image
	}

	private func makeAddPhotoTile() -> UIView {
		let button = UIButton(type: .system)
		var config = UIButton.Configuration.filled()
		config.baseBackgroundColor = .tertiarySystemFill
		config.baseForegroundColor = .secondaryLabel
		config.image = UIImage(
			systemName: "plus",
			withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)
		)
		config.background.cornerRadius = 12
		button.configuration = config
		button.accessibilityLabel = String(localized: "Add photos")
		button.heightAnchor.constraint(equalTo: button.widthAnchor).isActive = true
		button.addTarget(self, action: #selector(pickPhotos), for: .touchUpInside)
		return button
	}

	// MARK: - Inline Highlighting & Mention Detection

	private func applyInlineHighlighting() {
		guard !isApplyingHighlights, editor.markedTextRange == nil else { return }
		let text = editor.text ?? ""
		let font = editor.font ?? UIKitFeedFont.font(for: .messageBody, traitCollection: traitCollection)
		let storage = editor.textStorage
		let fullRange = NSRange(location: 0, length: storage.length)
		guard fullRange.length > 0 else {
			editor.typingAttributes = [.font: font, .foregroundColor: UIColor.label]
			return
		}
		isApplyingHighlights = true
		defer { isApplyingHighlights = false }
		storage.beginEditing()
		storage.addAttributes([.font: font, .foregroundColor: UIColor.label], range: fullRange)
		if text.contains("@"), let mentionRegex = CommentComposerRichTextRules.mentionHighlightRegex {
			for match in mentionRegex.matches(in: text, range: fullRange) {
				storage.addAttribute(.foregroundColor, value: accent, range: match.range)
			}
		}
		if text.contains("#"), let topicRegex = CommentComposerRichTextRules.topicHighlightRegex {
			for match in topicRegex.matches(in: text, range: fullRange) {
				storage.addAttribute(.foregroundColor, value: accent, range: match.range)
			}
		}
		storage.endEditing()
		editor.typingAttributes = [.font: font, .foregroundColor: UIColor.label]
	}

	private func activeMentionMatch() -> (atLocation: Int, query: String)? {
		guard editor.markedTextRange == nil else { return nil }
		let selection = editor.selectedRange
		guard selection.length == 0 else { return nil }
		let nsText = (editor.text ?? "") as NSString
		guard selection.location <= nsText.length else { return nil }
		let prefix = nsText.substring(to: selection.location)
		guard let atIndex = prefix.lastIndex(of: "@") else { return nil }
		let atLocation = (prefix[..<atIndex] as Substring).utf16.count
		let afterAt = prefix.index(after: atIndex)
		let query = String(prefix[afterAt...])
		guard query.count <= 24,
			  query.rangeOfCharacter(from: CommentComposerRichTextRules.mentionStopCharacters) == nil else {
			return nil
		}
		return (atLocation, query)
	}

	private func syncMentionTrayForCursor() {
		guard !session.isPosting else {
			dismissMentionTray(byUser: false)
			return
		}
		guard let match = activeMentionMatch() else {
			dismissedMentionLocation = nil
			if isMentionTrayVisible { dismissMentionTray(byUser: false) }
			return
		}
		if dismissedMentionLocation == match.atLocation { return }
		if isMentionTrayVisible {
			mentionTray?.updateQuery(match.query)
		} else {
			setEmotePanelVisible(false)
			let tray = ensureMentionTray()
			tray.open(account: currentPickerReceipt(), query: match.query)
			updateToolbarButtons()
			animateDockLayout()
		}
	}

	private func dismissMentionTray(byUser: Bool) {
		if byUser, let match = activeMentionMatch() {
			dismissedMentionLocation = match.atLocation
		}
		guard isMentionTrayVisible else { return }
		mentionTray?.close()
		updateToolbarButtons()
		animateDockLayout()
	}

	private func applyMentionPick(_ user: FollowingResult.FollowingItem) {
		session.registerMention(name: user.uname, mid: user.mid)
		let insertion = "@\(user.uname) "
		let selection = editor.selectedRange
		let nsText = (editor.text ?? "") as NSString
		let replaceRange: NSRange
		if let match = activeMentionMatch(), match.atLocation <= selection.location, selection.location <= nsText.length {
			replaceRange = NSRange(location: match.atLocation, length: selection.location - match.atLocation)
		} else {
			replaceRange = selection
		}
		replaceText(in: replaceRange, with: insertion)
		dismissedMentionLocation = nil
		dismissMentionTray(byUser: false)
	}

	private func setEmotePanelVisible(_ visible: Bool) {
		guard isEmotePanelVisible != visible else { return }
		isEmotePanelVisible = visible
		if visible {
			dismissMentionTray(byUser: false)
			_ = ensureEmotePanel()
			editor.resignFirstResponder()
			dockKeyboardBottom.isActive = false
			dockSafeBottom.isActive = true
			emoteSlot.isHidden = false
			emoteSlotHeight.constant = Self.emotePanelHeight
		} else {
			emoteSlotHeight.constant = 0
			emoteSlot.isHidden = true
			dockSafeBottom.isActive = false
			dockKeyboardBottom.isActive = true
		}
		updateToolbarButtons()
		animateDockLayout()
	}

	private func insertTextAtCursor(_ text: String, cursorOffsetFromStart: Int? = nil) {
		let range = editor.selectedRange
		replaceText(in: range, with: text, cursorOffsetFromStart: cursorOffsetFromStart)
	}

	private func replaceText(in range: NSRange, with replacement: String, cursorOffsetFromStart: Int? = nil) {
		let current = (editor.text ?? "") as NSString
		let safeLocation = min(max(0, range.location), current.length)
		let safeLength = min(max(0, range.length), current.length - safeLocation)
		let safeRange = NSRange(location: safeLocation, length: safeLength)
		let updated = current.replacingCharacters(in: safeRange, with: replacement)
		editor.text = updated
		let offset = cursorOffsetFromStart ?? (replacement as NSString).length
		editor.selectedRange = NSRange(location: safeLocation + offset, length: 0)
		session.edit(updated)
		applyInlineHighlighting()
	}

	private func deleteBackward() {
		let current = (editor.text ?? "") as NSString
		let selection = editor.selectedRange
		guard current.length > 0, selection.location != NSNotFound else { return }
		if selection.length > 0 {
			guard NSMaxRange(selection) <= current.length else { return }
			replaceText(in: selection, with: "")
			return
		}
		guard selection.location > 0, selection.location <= current.length else { return }
		let charRange = current.rangeOfComposedCharacterSequence(at: selection.location - 1)
		replaceText(in: charRange, with: "")
	}

	// MARK: - UITextViewDelegate

	func textViewDidBeginEditing(_ textView: UITextView) {
		if isEmotePanelVisible {
			setEmotePanelVisible(false)
		}
	}

	func textViewDidChange(_ textView: UITextView) {
		session.edit(textView.text)
		applyInlineHighlighting()
		syncMentionTrayForCursor()
	}

	func textViewDidChangeSelection(_ textView: UITextView) {
		guard !isApplyingHighlights else { return }
		syncMentionTrayForCursor()
	}

	// MARK: - Actions

	@objc private func toggleEmotes() {
		guard !session.isPosting else { return }
		if isEmotePanelVisible {
			setEmotePanelVisible(false)
			editor.becomeFirstResponder()
		} else {
			setEmotePanelVisible(true)
		}
	}

	@objc private func toggleMention() {
		guard !session.isPosting else { return }
		if isMentionTrayVisible {
			dismissMentionTray(byUser: true)
			return
		}
		setEmotePanelVisible(false)
		if !editor.isFirstResponder {
			editor.becomeFirstResponder()
		}
		if activeMentionMatch() == nil {
			insertTextAtCursor("@")
		}
		dismissedMentionLocation = nil
		let query = activeMentionMatch()?.query ?? ""
		let tray = ensureMentionTray()
		tray.open(account: currentPickerReceipt(), query: query)
		updateToolbarButtons()
		animateDockLayout()
	}

	@objc private func insertTopic() {
		guard !session.isPosting else { return }
		setEmotePanelVisible(false)
		if !editor.isFirstResponder {
			editor.becomeFirstResponder()
		}
		let selection = editor.selectedRange
		let current = (editor.text ?? "") as NSString
		if selection.length > 0, selection.location + selection.length <= current.length {
			let selected = current.substring(with: selection)
			let wrapped = "#\(selected)#"
			replaceText(in: selection, with: wrapped)
		} else {
			insertTextAtCursor("##", cursorOffsetFromStart: 1)
		}
	}

	@objc private func pickPhotos() {
		guard photoButton.isEnabled, picker == nil, presentedViewController == nil else { return }
		setEmotePanelVisible(false)
		dismissMentionTray(byUser: false)
		let restoreFocus = editor.isFirstResponder
		editor.resignFirstResponder()
		let selection = editor.selectedRange
		let picker = CommentPhotoPickerSession(selectionLimit: session.remaining)
		self.picker = picker
		picker.present(from: self) { [weak self, weak picker] results in
			guard let self, let picker, self.picker === picker else { return }
			self.picker = nil
			if restoreFocus {
				self.editor.becomeFirstResponder()
				self.editor.selectedRange = selection
			}
			guard !results.isEmpty else { return }
			let providers = results.map { CommentUploadImage.SendableProvider($0.itemProvider) }
			self.loadTask = Task { [session = self.session] in
				await session.loadPhotos(count: providers.count) { index in
					try? await CommentUploadImage.read(providers[index])
				}
			}
		}
	}

	@objc private func clear() {
		guard !session.isPosting else { return }
		loadTask?.cancel()
		dismissMentionTray(byUser: false)
		editor.text = ""
		session.clear()
		applyInlineHighlighting()
	}

	@objc func submit() {
		guard postTask == nil, picker == nil, presentedViewController == nil, session.canSubmit else { return }
		setEmotePanelVisible(false)
		dismissMentionTray(byUser: false)
		editor.unmarkText()
		postTask = Task { [weak self, session, onPost] in
			let outcome = await session.submit(onPost)
			guard let self, !Task.isCancelled else { return }
			self.postTask = nil
			switch outcome {
			case .posted:
				self.onClose()
			case .failed(let message):
				let alert = UIAlertController(title: String(localized: "Operation Failed"), message: message, preferredStyle: .alert)
				alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel))
				self.present(alert, animated: true)
			case .cancelled:
				break
			}
		}
	}

	@objc func cancel() {
		guard !session.isPosting else { return }
		stop()
		onClose()
	}

	func stop() {
		session.onChange = nil
		picker?.cancel()
		picker = nil
		mentionTray?.close()
		emotePanel?.cancelLoading()
		loadTask?.cancel()
		postTask?.cancel()
	}
}
