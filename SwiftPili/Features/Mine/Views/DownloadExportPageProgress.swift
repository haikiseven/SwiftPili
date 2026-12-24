import UIKit

@MainActor
final class DownloadExportPageProgress: UIViewController {
	struct Snapshot: Equatable {
		var status: DownloadExportJobStatus?
		let artifacts: [ExportArtifact]
		let savingID: UUID?
		var hasActiveOperation = false

		var structure: Self {
			var copy = self
			copy.status?.job.progress = status?.progress == nil ? nil : 0
			return copy
		}

		@MainActor static func current(_ exports: DownloadExportCoordinator) -> Self {
			Self(
				status: exports.activeJob.map { DownloadExportJobStatus(job: $0, active: exports.hasActiveOperation) },
				artifacts: exports.artifacts, savingID: exports.savingArtifactID,
				hasActiveOperation: exports.hasActiveOperation
			)
		}
	}

	private let session: DownloadExportPageSession
	private var exports: DownloadExportCoordinator { session.exports }
	var saveToFiles: (ExportArtifact) -> Void
	private let stack = UIStackView()
	private let bar = UIProgressView(progressViewStyle: .default)
	private let percent = UILabel()
	private var layout: Snapshot?
	private var lastError: (id: UUID, message: String)?

	init(session: DownloadExportPageSession = .shared, saveToFiles: @escaping (ExportArtifact) -> Void) {
		self.session = session
		self.saveToFiles = saveToFiles
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func loadView() {
		let card = UIView()
		card.backgroundColor = .secondarySystemGroupedBackground
		card.layer.cornerRadius = AppRadius.card
		card.layer.cornerCurve = .continuous
		stack.axis = .vertical
		stack.spacing = AppSpacing.l
		stack.translatesAutoresizingMaskIntoConstraints = false
		card.addSubview(stack)
		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: card.topAnchor, constant: AppSpacing.m),
			stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: AppSpacing.l),
			stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -AppSpacing.l),
			stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -AppSpacing.m),
		])
		view = card
		percent.font = .preferredFont(forTextStyle: .caption1)
		percent.adjustsFontForContentSizeCategory = true
		percent.textColor = .secondaryLabel
		percent.setContentCompressionResistancePriority(.required, for: .horizontal)
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (page: DownloadExportPageProgress, _) in
			page.layout = nil
			page.render(.current(page.exports))
		}
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		presentJobErrorIfNeeded()
	}

	private func presentJobErrorIfNeeded() {
		guard let status = layout?.status, let message = status.error,
			  lastError?.id != status.job.id || lastError?.message != message,
			  viewIfLoaded?.window != nil, presentedViewController == nil else { return }
		lastError = (status.job.id, message)
		showError(message)
	}

	func render(_ snapshot: Snapshot) {
		loadViewIfNeeded()
		let progress = snapshot.status?.progress
		if let progress {
			percent.text = downloadPercentText(progress)
			bar.progress = Float(progress)
		}
		// Keep menus and VoiceOver focus intact across numeric progress ticks.
		let structure = snapshot.structure
		guard layout != structure else { return }
		layout = structure
		view.tintColor = .biliAccent
		stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
		if let status = snapshot.status {
			stack.addArrangedSubview(jobRow(status))
			presentJobErrorIfNeeded()
		}
		for artifact in snapshot.artifacts {
			stack.addArrangedSubview(artifactRow(artifact, savingID: snapshot.savingID))
		}
		view.invalidateIntrinsicContentSize()
	}

	private func jobRow(_ status: DownloadExportJobStatus) -> UIView {
		let job = status.job
		let state = label(job.state.displayTitle, color: job.state == .failed ? .systemRed : .secondaryLabel)
		let metadata = UIStackView(arrangedSubviews: [state])
		metadata.spacing = AppSpacing.xs
		if status.progress != nil { metadata.addArrangedSubview(percent) }
		let info = heading(job.title, symbol: job.state.symbol, tint: job.state.tint, metadata: metadata)
		let controls = UIStackView()
		controls.spacing = AppSpacing.s
		if status.active {
			let cancel = button(String(localized: "Cancel")) { [weak self] in
				guard let self, exports.activeJob?.id == job.id, exports.activeJob?.state != .stopping else { return }
				exports.cancel()
			}
			cancel.isEnabled = job.state != .stopping
			controls.addArrangedSubview(cancel)
		} else {
			if session.canRetry(job.id) {
				controls.addArrangedSubview(button(String(localized: "Retry")) { [weak self] in
					self?.retry(job.id)
				})
			}
			controls.addArrangedSubview(button(String(localized: "Dismiss"), icon: "xmark") { [weak self] in
				guard let self, exports.activeJob?.id == job.id else { return }
				exports.dismissInactiveJob()
			})
		}
		let row = UIStackView(arrangedSubviews: [adaptiveRow(info, controls)])
		row.axis = .vertical
		row.spacing = AppSpacing.s
		if status.progress != nil {
			row.addArrangedSubview(bar)
		} else if status.active {
			let spinner = UIActivityIndicatorView(style: .medium)
			spinner.color = .biliAccent
			spinner.startAnimating()
			row.addArrangedSubview(spinner)
		}
		if let message = status.error {
			let error = label(message, color: .systemRed)
			error.numberOfLines = 2
			let details = button(String(localized: "Details")) { [weak self] in self?.showError(message) }
			row.addArrangedSubview(adaptiveRow(error, details))
		}
		return row
	}

	private func artifactRow(_ artifact: ExportArtifact, savingID: UUID?) -> UIView {
		let filename = label(artifact.filename)
		filename.numberOfLines = 1
		filename.lineBreakMode = .byTruncatingMiddle
		let size = label(ByteCountFormatter.string(fromByteCount: artifact.fileSizeBytes, countStyle: .file))
		size.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
		let metadata = UIStackView(arrangedSubviews: [filename, size])
		metadata.spacing = AppSpacing.s
		if traitCollection.preferredContentSizeCategory.isAccessibilityCategory { metadata.axis = .vertical }
		let info = heading(artifact.title, symbol: artifact.isAudioOnly ? "music.note" : "film.fill", tint: .biliAccent, metadata: metadata)
		let saving = savingID == artifact.id
		var config = UIButton.Configuration.filled()
		config.buttonSize = .small
		config.cornerStyle = .capsule
		config.showsActivityIndicator = saving
		config.title = saving ? String(localized: "Saving") : String(localized: "Save")
		config.image = saving ? nil : UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(scale: .small))
		config.imagePlacement = .trailing
		config.imagePadding = AppSpacing.xs
		let save = UIButton(configuration: config)
		save.menu = saveMenu(artifact, anchor: save)
		save.showsMenuAsPrimaryAction = true
		save.isEnabled = savingID == nil
		let discard = button(String(localized: "Discard exported file"), icon: "trash") { [weak self] in
			self?.confirmDiscard(artifact.id)
		}
		discard.tintColor = .systemRed
		discard.isEnabled = !saving
		let actions = UIStackView(arrangedSubviews: [save, discard])
		actions.spacing = AppSpacing.s
		return adaptiveRow(info, actions)
	}

	private func saveMenu(_ artifact: ExportArtifact, anchor: UIButton) -> UIMenu {
		var actions: [UIAction] = []
		if !artifact.isAudioOnly {
			actions.append(UIAction(title: String(localized: "Save to Photos"), image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in
				self?.saveToPhotos(artifact.id)
			})
		}
		actions.append(UIAction(title: String(localized: "Save to Files"), image: UIImage(systemName: "folder")) { [weak self] _ in
			guard let self, exports.savingArtifactID == nil, exports.artifacts.contains(artifact) else { return }
			saveToFiles(artifact)
		})
		actions.append(UIAction(title: String(localized: "Share…"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self, weak anchor] _ in
			self?.share(artifact, anchor: anchor)
		})
		return UIMenu(children: actions)
	}

	private func retry(_ id: UUID) {
		Task { [weak self, session] in
			do { try await session.retry(id) }
			catch { self?.showError(error.localizedDescription) }
		}
	}

	private func saveToPhotos(_ id: UUID) {
		guard exports.savingArtifactID == nil else { return }
		Task { [weak self, exports] in
			do { try await exports.saveToPhotoLibrary(id: id) }
			catch { self?.showError(error.localizedDescription) }
		}
	}

	private func share(_ artifact: ExportArtifact, anchor: UIButton?) {
		Task { [weak self, weak anchor, exports] in
			// Let the save menu finish dismissing before presenting a popover.
			try? await Task.sleep(for: .milliseconds(200))
			guard self?.viewIfLoaded?.window != nil, exports.savingArtifactID == nil,
				  exports.artifacts.contains(artifact) else { return }
			guard FileManager.default.fileExists(atPath: artifact.fileURL.path) else {
				self?.showError(ExportFailure.invalidOutput.localizedDescription)
				exports.discard(id: artifact.id)
				return
			}
			ActivitySharePresenter.present(items: [artifact.fileURL], sourceView: anchor) { completed in
				guard completed else { return }
				Task { @MainActor in exports.completeExternalSave(id: artifact.id) }
			}
		}
	}

	private func confirmDiscard(_ id: UUID) {
		guard exports.savingArtifactID != id, presentedViewController == nil else { return }
		let alert = UIAlertController(title: String(localized: "Discard exported file?"), message: nil, preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: String(localized: "Discard"), style: .destructive) { [exports] _ in
			exports.discard(id: id)
		})
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
		present(alert, animated: true)
	}

	private func showError(_ message: String) {
		guard viewIfLoaded?.window != nil, presentedViewController == nil else { return }
		present(downloadExportErrorAlert(message), animated: true)
	}

	private func heading(_ title: String, symbol: String, tint: UIColor, metadata: UIView) -> UIView {
		let icon = UIImageView(image: UIImage(systemName: symbol))
		icon.contentMode = .center
		icon.tintColor = tint
		icon.backgroundColor = tint.withAlphaComponent(0.14)
		icon.layer.cornerRadius = AppRadius.control
		icon.isAccessibilityElement = false
		icon.widthAnchor.constraint(equalToConstant: 36).isActive = true
		icon.heightAnchor.constraint(equalToConstant: 36).isActive = true
		let name = label(title, color: .label)
		name.font = .preferredFont(forTextStyle: .subheadline)
		name.numberOfLines = 2
		let text = UIStackView(arrangedSubviews: [name, metadata])
		text.axis = .vertical
		text.spacing = 2
		let header = UIStackView(arrangedSubviews: [icon, text])
		header.alignment = .center
		header.spacing = AppSpacing.m
		return header
	}

	private func adaptiveRow(_ info: UIView, _ actions: UIView) -> UIStackView {
		let row = UIStackView(arrangedSubviews: [info, actions])
		let vertical = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
		row.axis = vertical ? .vertical : .horizontal
		row.alignment = vertical ? .leading : .center
		row.spacing = vertical ? AppSpacing.s : AppSpacing.m
		if vertical { info.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true }
		return row
	}

	private func label(_ text: String, color: UIColor = .secondaryLabel) -> UILabel {
		let label = UILabel()
		label.font = .preferredFont(forTextStyle: .caption1)
		label.adjustsFontForContentSizeCategory = true
		label.textColor = color
		label.text = text
		label.numberOfLines = 0
		label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		return label
	}

	private func button(_ title: String, icon: String? = nil, action: @escaping () -> Void) -> UIButton {
		var config = UIButton.Configuration.tinted()
		config.buttonSize = .small
		config.cornerStyle = .capsule
		if let icon { config.image = UIImage(systemName: icon) } else { config.title = title }
		let button = UIButton(configuration: config)
		button.accessibilityLabel = title
		button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
		return button
	}
}

private extension ExportJobState {
	var displayTitle: String {
		switch self {
		case .preparing: String(localized: "Preparing export")
		case .exporting: String(localized: "Exporting")
		case .stopping: String(localized: "Stopping export")
		case .cancelled: String(localized: "Export cancelled")
		case .failed: String(localized: "Export failed")
		}
	}

	var symbol: String {
		switch self {
		case .failed: "exclamationmark.triangle.fill"
		case .cancelled: "xmark.circle.fill"
		default: "square.and.arrow.up"
		}
	}

	@MainActor var tint: UIColor {
		switch self {
		case .failed: .systemRed
		case .cancelled: .secondaryLabel
		default: .biliAccent
		}
	}
}
