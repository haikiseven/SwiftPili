import Observation
import UIKit
import UniformTypeIdentifiers

@MainActor @Observable
private final class SubtitleFormState {
	var downloading = false
	var importFailure: String?
}

final class PlayerSubtitleFormController: PlayerSettingsFormController, UIDocumentPickerDelegate {
	static func configurePresentation(_ nav: UINavigationController) {
		guard let sheet = nav.sheetPresentationController else { return }
		sheet.detents = [.medium(), .large()]
		sheet.prefersGrabberVisible = true
		sheet.largestUndimmedDetentIdentifier = nil
		sheet.prefersScrollingExpandsWhenScrolledToEdge = false
	}

	private var measuredRowWidth: CGFloat = 0

	static func fittedSize(content: CGSize, available: CGSize) -> CGSize {
		CGSize(width: min(available.width, ceil(content.width)),
			   height: min(available.height, ceil(content.height)))
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		guard #available(iOS 18.0, *), !overlay, let nav = navigationController, nav.modalPresentationStyle == .formSheet,
			  let window = view.window,
			  PageNavigationSheet.usesRegularSizing(width: window.traitCollection.horizontalSizeClass,
													supportsPadForm: DeviceCapability.supportsPadFormSheetPresentation) else { return }
		let height = tableView.contentSize.height + nav.navigationBar.bounds.height
		let available = window.safeAreaLayoutGuide.layoutFrame.size
		guard height > 0, available.height > 0, available.width > 0, measuredRowWidth > 0 else { return }
		let margins = tableView.directionalLayoutMargins
		let width = measuredRowWidth + margins.leading + margins.trailing
		let size = Self.fittedSize(content: CGSize(width: width, height: height), available: available)
		if nav.preferredContentSize != size { nav.preferredContentSize = size }
	}

	private let player: PlayerViewModel
	private let overlay: Bool
	private let owner: PlayerOwnerLease?
	private let generation: Int
	private var detached = false
	private weak var picker: UIDocumentPickerViewController?
	private let state = SubtitleFormState()

	init(player: PlayerViewModel, overlay: Bool) {
		self.player = player
		self.overlay = overlay
		owner = player.currentOwnerLease
		generation = player.loadGeneration
		super.init()
		installNavigation(title: String(localized: "Subtitles"), showsCancel: !overlay)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		refresh()
	}

	private var current: Bool {
		!detached && player.currentOwnerLease == owner && player.loadGeneration == generation
	}

	var canHostTranslation: Bool {
		current && !overlay && viewIfLoaded?.window != nil && navigationController?.visibleViewController === self
	}

	override func detach() {
		detached = true
		picker?.delegate = nil
		picker = nil
		super.detach()
	}

	private func refresh() {
		guard !detached else { return }
		guard current else {
			let close = onClose
			picker?.dismiss(animated: false)
			detach()
			close?()
			return
		}
		let sections = withObservationTracking {
			_ = player.currentOwnerLease
			_ = player.loadGeneration
			return makeSections()
		} onChange: { [weak self] in
			Task { @MainActor in self?.refresh() }
		}
		if #available(iOS 18.0, *), !overlay {
			let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
			// Measure all rows so scrolling does not change the sheet width.
			measuredRowWidth = sections.flatMap(\.rows).reduce(CGFloat.zero) { widest, row in
				let detail: String?
				switch row.control {
				case .menu(let choices): detail = choices.first(where: \.selected)?.label
				case .text(let value, _), .progress(let value): detail = value
				case .adjustment(let value, _, _, _, let format, _): detail = format(value)
				default: detail = nil
				}
				let label = row.title + (detail.map { "  " + $0 } ?? "")
				let textWidth = (label as NSString).size(withAttributes: [.font: font]).width
				// Reserve the trailing control and the optional leading symbol.
				return max(widest, textWidth + (row.symbol == nil ? 44 : 88))
			}
			view.setNeedsLayout()
		}
		configure(sections, overlay: overlay) { [weak self] in self?.current == true }
	}

	private func openPicker() {
		guard current, presentedViewController == nil else { return }
		state.importFailure = nil
		let types = ["srt", "vtt"].compactMap { UTType(filenameExtension: $0) } + [.plainText, .data]
		let controller = UIDocumentPickerViewController(forOpeningContentTypes: types)
		controller.allowsMultipleSelection = false
		controller.delegate = self
		picker = controller
		present(controller, animated: true)
	}

	func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
		guard controller === picker, current, let url = urls.first else { return }
		picker = nil
		do { _ = try player.importLocalSubtitle(from: url) }
		catch { state.importFailure = error.localizedDescription }
	}

	func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
		if controller === picker { picker = nil }
	}

	private struct Track {
		let id: String
		let title: String
		let identifier: String
		var symbol: String?
		var removable = false
	}

	static var emptyCloudRow: PlayerFormRow {
		.init(title: String(localized: "No Bilibili cloud subtitles for this video"),
			  symbol: "captions.bubble", control: .text(nil, .secondaryLabel))
	}

	private func makeSections() -> [PlayerFormSection] {
		let prefs = SubtitleStylePreferences.shared
		var tracks = player.availableSubtitles.compactMap { item -> Track? in
			guard let id = item.lan, !id.isEmpty else { return nil }
			return Track(id: id, title: item.menuDisplayTitle, identifier: "player.subtitles.primary.cloud.\(id)")
		}
		tracks += player.importedSubtitleTracks.map {
			Track(id: $0.id, title: $0.displayName, identifier: "player.subtitles.primary.local.\($0.id)",
				  symbol: "doc.text", removable: true)
		}
		if player.supportsSystemSpeechSubtitles {
			tracks.append(Track(id: PlayerSubtitleTrackID.systemSpeech, title: String(localized: "Live Speech"),
								identifier: "player.subtitles.primary.speech", symbol: "waveform"))
		}
		var primary = [PlayerFormRow(title: String(localized: "Off"), identifier: "player.subtitles.primary.off",
			control: .track(selected: !player.hasAnyActiveSubtitle, remove: nil) { [player] in
				UIImpactFeedbackGenerator(style: .light).impactOccurred()
				player.turnOffAllSubtitles()
			})]
		for track in tracks {
			let selected = player.activeSubtitleLan == track.id
			let remove: (() -> Void)? = track.removable ? { [player] in
				UIImpactFeedbackGenerator(style: .light).impactOccurred()
				player.removeImportedSubtitleTrack(id: track.id)
			} : nil
			primary.append(.init(title: track.title, symbol: track.symbol, identifier: track.identifier,
				control: .track(selected: selected, remove: remove) { [weak self] in
					guard !selected else { return }
					UIImpactFeedbackGenerator(style: .light).impactOccurred()
					Task { @MainActor [weak self] in
						guard let self, self.current else { return }
						await self.player.selectPrimarySubtitleTrack(id: track.id)
					}
				}))
		}
		if tracks.isEmpty && player.mode.usesOnlineVODServices {
			primary.append(Self.emptyCloudRow)
		}
		var sections = [PlayerFormSection(title: String(localized: "Primary Language"), rows: primary)]
		if player.hasAnyActiveSubtitle || player.isAutoTranslationEnabled || player.isSpeechSubtitleEnabled {
			sections.append(.init(rows: languageRows(tracks.filter { $0.id != player.activeSubtitleLan })))
		}
		var actions: [PlayerFormRow] = [
			.init(title: String(localized: "Import Local Subtitle (.srt or .vtt)"), symbol: "doc.badge.plus",
				  identifier: "player.subtitles.importButton", control: .button { [weak self] in self?.openPicker() }),
			.init(title: String(localized: "Auto Cloud Subtitles"), symbol: "captions.bubble",
				  control: .toggle(prefs.autoEnableCloudSubtitles) { prefs.autoEnableCloudSubtitles = $0 })
		]
		if let message = state.importFailure {
			actions.append(.init(title: message, symbol: "exclamationmark.triangle.fill", control: .text(nil, .systemRed)))
		}
		sections.append(.init(rows: actions))
		sections.append(.subtitleAppearance(preferences: prefs, inPlayer: true))
		return sections
	}

	private enum Secondary: Equatable {
		case off, translate, track(String)
	}

	private func languageRows(_ tracks: [Track]) -> [PlayerFormRow] {
		var choices: [(Secondary, String)] = [(.off, String(localized: "Off"))]
		if player.supportsAutoSubtitleTranslation {
			choices.append((.translate, String(localized: "Offline Translation")))
		}
		choices += tracks.map { (.track($0.id), $0.title) }
		let selected: Secondary
		if let id = player.secondarySubtitleLan, tracks.contains(where: { $0.id == id }) {
			selected = .track(id)
		} else {
			selected = player.isAutoTranslationEnabled && player.supportsAutoSubtitleTranslation ? .translate : .off
		}
		let menu = choices.map { value, label in
			PlayerFormRow.Choice(label: label, selected: value == selected, enabled: true) { [weak self] in
				self?.selectSecondary(value)
			}
		}
		let enabled = player.activeSubtitleLan != nil || player.isAutoTranslationEnabled || player.secondarySubtitleLan != nil
		var rows = [PlayerFormRow(title: String(localized: "Secondary Subtitle"), symbol: "captions.bubble.fill",
			identifier: "player.subtitles.secondaryPicker", enabled: enabled, control: .menu(menu))]
		if player.isAutoTranslationEnabled {
			rows.append(.menu(String(localized: "Target Language"), symbol: "translate",
				identifier: "player.subtitles.translationTargetPicker", values: SubtitleTranslationTargetLanguage.allCases,
				selected: player.subtitleTranslationTargetLanguage, label: \.label,
				enabled: player.supportsAutoSubtitleTranslation) { [player] in player.setSubtitleTranslationTargetLanguage($0) })
			rows += translationRows(player.subtitleTranslationStatus)
		}
		if player.isSpeechSubtitleEnabled {
			rows.append(.menu(String(localized: "Recognition Language"), symbol: "mic",
				identifier: "player.subtitles.speechLocalePicker", values: SpeechSubtitleLocale.allCases,
				selected: player.speechSubtitleLocale, label: \.label,
				enabled: player.supportsSystemSpeechSubtitles) { [player] in player.setSpeechSubtitleLocale($0) })
			rows += speechRows(player.speechSubtitleStatus)
			if player.speechSubtitleCanDownloadModel {
				let download = PlayerFormRow.Control.button { [weak self] in self?.downloadModel() }
				rows.append(.init(title: String(localized: "Download Offline Speech Model"), symbol: "arrow.down.circle",
								  control: state.downloading ? .progress(nil) : download))
			}
		}
		return rows
	}

	private func selectSecondary(_ selection: Secondary) {
		guard current else { return }
		UIImpactFeedbackGenerator(style: .light).impactOccurred()
		player.setAutoSubtitleTranslationEnabled(selection == .translate)
		guard selection != .translate else { return }
		Task { @MainActor [weak self] in
			guard let self, self.current, !self.player.isAutoTranslationEnabled else { return }
			if case let .track(id) = selection {
				guard id != self.player.activeSubtitleLan else { return }
				await self.player.selectSecondarySubtitleTrack(id: id)
			} else {
				await self.player.selectSecondarySubtitleTrack(id: nil)
			}
		}
	}

	private func downloadModel() {
		guard current, !state.downloading, player.speechSubtitleCanDownloadModel else { return }
		state.downloading = true
		Task { @MainActor [weak self] in
			guard let self, self.current else { return }
			defer { self.state.downloading = false }
			_ = await self.player.downloadSpeechAnalyzerModel()
		}
	}

	private func translationRows(_ status: SubtitleTranslationStatus) -> [PlayerFormRow] {
		switch status {
		case .idle: return []
		case .waitingForPrimaryTrack:
			return [.init(title: String(localized: "Select a primary subtitle track to begin auto-translation."),
						  symbol: "info.circle", control: .text(nil, .secondaryLabel))]
		case .preparing:
			return [.init(title: String(localized: "Preparing offline translation…"), control: .progress(nil))]
		case let .translating(done, total):
			let value = String(format: String(localized: "Translating %lld / %lld cues…"), done, total)
			return [.init(title: String(localized: "Status"), control: .progress(value))]
		case let .ready(done, total):
			let value = String(format: String(localized: "Translated %lld / %lld cues"), done, total)
			return [.init(title: value, symbol: "checkmark.circle.fill", control: .text(nil, .systemGreen))]
		case .liveActive:
			return [.init(title: String(localized: "Translating live speech on-device"),
						  symbol: "checkmark.circle.fill", control: .text(nil, .systemGreen))]
		case .sameLanguage:
			return [.init(title: String(localized: "Primary subtitle already matches the target language."),
						  symbol: "info.circle", control: .text(nil, .systemOrange))]
		case .unsupportedPair:
			return [.init(title: String(localized: "Selected language pair is not supported on this device."),
						  symbol: "exclamationmark.triangle", control: .text(nil, .systemOrange))]
		case .failed(let reason):
			return [.init(title: reason, symbol: "exclamationmark.triangle", control: .text(nil, .systemRed)),
					.init(title: String(localized: "Retry"), control: .button { [player] in player.retrySubtitleTranslation() })]
		}
	}

	private func speechRows(_ status: SpeechSubtitleStatus) -> [PlayerFormRow] {
		switch status {
		case .idle: return []
		case .preparing:
			return [.init(title: String(localized: "Preparing speech recognizer…"), control: .progress(nil))]
		case .downloadingModel:
			return [.init(title: String(localized: "Downloading offline speech model…"), control: .progress(nil))]
		case let .active(engine, locale):
			return [.init(title: String(localized: "Speech Engine"), control: .text("\(engine.displayLabel) (\(locale))"))]
		case .unsupportedBackend:
			return [.init(title: String(localized: "Unavailable on current playback engine"),
						  symbol: "exclamationmark.triangle", control: .text(nil, .secondaryLabel))]
		case .permissionDenied:
			return [.init(title: String(localized: "Speech recognition permission denied"), symbol: "lock.slash",
						  control: .text(nil, .systemOrange)),
					.init(title: String(localized: "Open Settings"), control: .button {
						if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
					})]
		case .failed(let reason):
			return [.init(title: reason, symbol: "exclamationmark.triangle", control: .text(nil, .systemRed))]
		}
	}
}
