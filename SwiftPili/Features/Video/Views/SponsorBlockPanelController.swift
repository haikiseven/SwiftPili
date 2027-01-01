import Observation
import UIKit

@MainActor
final class SponsorBlockPanelController: UIViewController, UITableViewDataSource {
	private let client: any SponsorBlockPanelClient
	private let overlay: Bool
	private var detached = false
	var onClose: (() -> Void)?

	let table = UITableView(frame: .zero, style: .insetGrouped)
	private(set) var done = ContentActionButton(type: .custom)
	let start = SponsorBlockPanelMarkCell(title: String(localized: "Start"))
	let end = SponsorBlockPanelMarkCell(title: String(localized: "End"))
	let category = UIButton(type: .system)
	let behavior = UISegmentedControl(items: SponsorActionType.submittable.map(\.submitLabel))
	let submitButton = UIButton(type: .system)
	private let progress = UIActivityIndicatorView(style: .medium)
	private lazy var categoryCell = SponsorBlockPanelCell(SponsorBlockPanelCell.label(String(localized: "Category")), category)
	private lazy var behaviorCell = SponsorBlockPanelCell(behavior)
	private lazy var submitCell = SponsorBlockPanelCell(submitButton, progress, UIView())
	private var form: [UITableViewCell] = []
	private var segments: [SponsorSegment] = []
	private var loading = false
	private var source: SponsorBlockSource?
	private(set) var draft = SponsorBlockPanelDraft()
	private(set) var voting: String?
	private(set) var voteTask: Task<Void, Never>?
	private(set) var submitTask: Task<Void, Never>?
	private weak var dialog: UIAlertController?
	private(set) var errorMessage: String?

	init(client: any SponsorBlockPanelClient, overlay: Bool) {
		self.client = client
		self.overlay = overlay
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		title = String(localized: "SponsorBlock")
		navigationItem.largeTitleDisplayMode = .never
		table.rowHeight = UITableView.automaticDimension
		table.estimatedRowHeight = 48
		table.register(SponsorBlockPanelSegmentCell.self, forCellReuseIdentifier: "segment")
		table.register(UITableViewCell.self, forCellReuseIdentifier: "unavailable")
		let stack = UIStackView()
		stack.axis = .vertical
		stack.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(stack)
		if overlay {
			overrideUserInterfaceStyle = .dark
			table.backgroundColor = .clear
			table.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 8))
			addHeader(to: stack)
		} else {
			view.backgroundColor = UINavigationController.readingSheetGroupedBackgroundColor
			table.backgroundColor = .clear
			navigationItem.leftBarButtonItem = UIBarButtonItem(
				barButtonSystemItem: .close, target: self, action: #selector(close)
			)
		}
		stack.addArrangedSubview(table)
		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: view.topAnchor),
			stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			stack.bottomAnchor.constraint(equalTo: view.bottomAnchor)
		])
		configureForm()
		table.dataSource = self
		observePlayback()
	}

	private func addHeader(to stack: UIStackView) {
		let header = PlayerDrawerNavigation.makeOverlayHeader(title: title) { [weak self] in
			self?.close()
		}
		done = header.closeButton
		stack.addArrangedSubview(header.container)
	}

	private func configureForm() {
		start.button.addAction(UIAction { [weak self] _ in self?.mark(isStart: true) }, for: .touchUpInside)
		end.button.addAction(UIAction { [weak self] _ in self?.mark(isStart: false) }, for: .touchUpInside)
		category.showsMenuAsPrimaryAction = true
		category.contentHorizontalAlignment = .trailing
		category.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		category.accessibilityLabel = String(localized: "Category")
		behavior.accessibilityLabel = String(localized: "Behavior")
		behavior.selectedSegmentIndex = 0
		behavior.addAction(UIAction { [weak self] _ in
			guard let self, !self.detached else { return }
			let index = self.behavior.selectedSegmentIndex
			guard SponsorActionType.submittable.indices.contains(index) else { return }
			self.draft.actionType = SponsorActionType.submittable[index]
		}, for: .valueChanged)
		submitButton.setTitle(String(localized: "Submit Segment"), for: .normal)
		submitButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
		submitButton.titleLabel?.adjustsFontForContentSizeCategory = true
		submitButton.contentHorizontalAlignment = .leading
		submitButton.addAction(UIAction { [weak self] _ in self?.confirmSubmission() }, for: .touchUpInside)
		updateCategory()
	}

	private func updateCategory() {
		var config = UIButton.Configuration.plain()
		config.title = draft.category.displayName
		config.titleLineBreakMode = .byTruncatingTail
		config.baseForegroundColor = .secondaryLabel
		config.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1))
		config.imagePlacement = .trailing
		config.imagePadding = 6
		config.contentInsets = .zero
		category.configuration = config
		category.accessibilityValue = draft.category.displayName
		category.menu = UIMenu(options: .singleSelection, children: SponsorCategory.submittable.map { item in
			UIAction(title: item.displayName, state: draft.category == item ? .on : .off) { [weak self] _ in
				guard let self, !self.detached else { return }
				self.draft.category = item
				self.updateCategory()
				self.updateForm()
				self.table.reloadData()
			}
		})
		form = [start, end, categoryCell]
		if draft.category != .poiHighlight { form.append(behaviorCell) }
		form.append(submitCell)
	}

	private func observePlayback() {
		guard !detached else { return }
		// Read displayTime only on Set, never on the observation path.
		let (current, rows, isLoading, duration) = withObservationTracking {
			(client.source, client.segments, client.isLoading, client.duration)
		} onChange: { [weak self] in
			Task { @MainActor in self?.observePlayback() }
		}
		if current != source {
			source = current
			draft.clearMarks()
			dismissDialog()
		}
		let next = current == nil ? [] : rows
		let busy = current != nil && isLoading
		if segments != next || loading != busy {
			segments = next
			loading = busy
			table.reloadData()
		}
		updateForm(duration: duration)
	}

	private func mark(isStart: Bool) {
		guard !detached, submitTask == nil, source == client.source else { return }
		draft.mark(isStart: isStart, time: client.displayTime, source: source)
		updateForm()
	}

	private func updateForm(duration: Double? = nil) {
		let enabled = source != nil && submitTask == nil
		start.update(draft.start, enabled: enabled)
		end.update(draft.end, enabled: enabled)
		submitButton.isEnabled = enabled && draft.submission(for: client.source, duration: duration ?? client.duration) != nil
		submitButton.isHidden = submitTask != nil
		if submitTask != nil { progress.startAnimating() } else { progress.stopAnimating() }
	}

	func numberOfSections(in tableView: UITableView) -> Int { 2 }

	func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
		section == 0 ? String(localized: "Segments") : String(localized: "Submit a Segment")
	}

	func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
		section == 0 ? max(1, segments.count) : form.count
	}

	func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		if indexPath.section == 1 {
			guard form.indices.contains(indexPath.row) else {
				return tableView.dequeueReusableCell(withIdentifier: "unavailable", for: indexPath)
			}
			return form[indexPath.row]
		}
		guard !segments.isEmpty else {
			let label = SponsorBlockPanelCell.label(loading ? String(localized: "Loading…") : String(localized: "No segments for this video yet."))
			label.textColor = .secondaryLabel
			return SponsorBlockPanelCell(label)
		}
		let dequeued = tableView.dequeueReusableCell(withIdentifier: "segment", for: indexPath)
		guard let cell = dequeued as? SponsorBlockPanelSegmentCell,
			  segments.indices.contains(indexPath.row) else { return dequeued }
		let segment = segments[indexPath.row]
		cell.configure(segment, voting: voting)
		cell.onJump = { [weak self] in
			guard let self, !self.detached, segment.source == self.client.source else { return }
			self.client.seek(to: segment.start)
			self.close()
		}
		cell.onVote = { [weak self] type in self?.vote(segment, type: type) }
		return cell
	}

	@objc func close() {
		guard !detached else { return }
		let action = onClose
		detach()
		action?()
	}

	func detach() {
		detached = true
		onClose = nil
		dismissDialog()
	}
}

// MARK: - Contributions

extension SponsorBlockPanelController {
	private func vote(_ segment: SponsorSegment, type: Int) {
		guard !detached, voteTask == nil, client.source == segment.source else { return }
		voting = segment.uuid
		voteTask = Task { [weak self, client] in
			defer {
				self?.voting = nil
				self?.voteTask = nil
				self?.refreshVotes()
			}
			guard !Task.isCancelled, client.source == segment.source else { return }
			do {
				try await client.vote(uuid: segment.uuid, type: type)
			} catch {
				self?.report(error, for: segment.source)
			}
		}
		refreshVotes()
	}

	private func refreshVotes() {
		guard !detached else { return }
		for case let cell as SponsorBlockPanelSegmentCell in table.visibleCells {
			guard let path = table.indexPath(for: cell), segments.indices.contains(path.row) else { continue }
			cell.configure(segments[path.row], voting: voting)
		}
	}

	private func confirmSubmission() {
		guard !detached, submitTask == nil, dialog == nil, view.window != nil,
			  let pending = draft.submission(for: client.source, duration: client.duration) else { return }
		let alert = UIAlertController(
			title: String(localized: "Submit this segment to the public SponsorBlock database?"),
			message: nil, preferredStyle: .actionSheet
		)
		alert.addAction(UIAlertAction(title: String(localized: "Submit"), style: .default) { [weak self] _ in
			self?.submit(pending)
		})
		alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
		alert.popoverPresentationController?.sourceView = submitButton
		alert.popoverPresentationController?.sourceRect = submitButton.bounds
		dialog = alert
		present(alert, animated: true)
	}

	func submit(_ pending: SponsorBlockPanelDraft.PendingSubmission) {
		guard !detached, submitTask == nil, client.source == pending.source else { return }
		// A confirmed write may finish after dismissal. Only update a still-attached panel.
		submitTask = Task { [weak self, client] in
			defer {
				self?.submitTask = nil
				if let self, !self.detached { self.updateForm() }
			}
			guard !Task.isCancelled, client.source == pending.source else { return }
			do {
				try await client.submit(pending.payload, source: pending.source)
				if let self, !self.detached, client.source == pending.source, self.draft.source == pending.source {
					self.draft.clearMarks()
				}
			} catch {
				self?.report(error, for: pending.source)
			}
		}
		updateForm()
	}

	private func dismissDialog() {
		errorMessage = nil
		dialog?.dismiss(animated: false)
		dialog = nil
	}

	private func report(_ error: Error, for source: SponsorBlockSource) {
		guard !detached, source == client.source, !Task.isCancelled, !BiliAPIRetryPolicy.isCancellation(error) else { return }
		errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
		// A fast rejection can arrive while the confirmation sheet is animating out.
		if let coordinator = dialog?.transitionCoordinator, dialog?.isBeingDismissed == true,
		   coordinator.animate(alongsideTransition: nil, completion: { [weak self] _ in
			   self?.presentError(for: source)
		   }) { return }
		presentError(for: source)
	}

	private func presentError(for source: SponsorBlockSource) {
		guard !detached, source == client.source, let errorMessage, view.window != nil,
			  presentedViewController == nil else { return }
		let alert = UIAlertController(title: title, message: errorMessage, preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .cancel) { [weak self] _ in
			self?.errorMessage = nil
		})
		dialog = alert
		present(alert, animated: true)
	}
}
