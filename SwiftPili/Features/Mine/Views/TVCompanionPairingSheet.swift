import AVFoundation
import SwiftPiliCompanion
import UIKit

enum TVCompanionConfigExport {
	static func convertPreferenceValue(_ value: BackupPreferenceValue) -> CompanionJSONValue? {
		switch value {
		case .bool(let flag):
			return .bool(flag)
		case .int(let number):
			return .int(Int64(number))
		case .double(let number):
			return number.isFinite ? .double(number) : nil
		case .string(let text):
			return .string(text)
		case .stringArray(let list):
			return .array(list.map(CompanionJSONValue.string))
		case .data(let raw):
			return .string(raw.base64EncodedString())
		}
	}

	@MainActor
	static func makePayload(
		defaults: UserDefaults = .standard,
		contentFilterStore: LocalContentFilterStore = .shared,
		now: Date = .now
	) throws -> CompanionConfigPushPayload {
		let document = AppConfigurationBackupStore.exportBackup(
			defaults: defaults,
			contentFilterStore: contentFilterStore,
			now: now
		)
		var preferences: [String: CompanionJSONValue] = [:]
		preferences.reserveCapacity(document.preferences.count)
		for (key, value) in document.preferences {
			guard !AppConfigurationBackupStore.forbiddenSensitiveKeys.contains(key),
				  let converted = convertPreferenceValue(value) else {
				continue
			}
			preferences[key] = converted
		}

		try CompanionStorageBudget.validatePreferences(preferences)

		let includesFilterJSON = contentFilterStore.totalRuleCount > 0
			|| !contentFilterStore.isEnabled
			|| contentFilterStore.collapseFilteredComments
		let filterData = includesFilterJSON ? try contentFilterStore.exportJSONData() : nil

		let payload = CompanionConfigPushPayload(
			version: CompanionConfigPushPayload.currentVersion,
			preferences: preferences,
			localFilterJSON: filterData,
			pushedAt: now
		)
		try CompanionStorageBudget.validate(payload)
		return payload
	}
}

enum TVCompanionPairingRoute: Equatable, Sendable {
	case configPush(CompanionPairingDescriptor)
	case gaiaVerify(CompanionPairingDescriptor, CompanionGaiaChallenge)

	static func route(
		for urlString: String,
		client: IOSCompanionClient = IOSCompanionClient()
	) throws -> TVCompanionPairingRoute {
		let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else {
			throw CompanionError.invalidPairingURL
		}
		let descriptor = try client.parsePairingURL(trimmed)
		switch descriptor.action {
		case .configPush:
			return .configPush(descriptor)
		case .gaiaVerify:
			guard let challenge = descriptor.gaiaChallenge else {
				throw CompanionError.invalidPairingDescriptor
			}
			return .gaiaVerify(descriptor, challenge)
		case .remoteInput:
			throw CompanionError.actionMismatch(expected: .configPush, actual: .remoteInput)
		}
	}

	static func makeGaiaPayload(
		from validation: CaptchaValidation,
		expectedChallenge: CompanionGaiaChallenge
	) -> CompanionGaiaValidationPayload {
		let trimmedChallenge = validation.challenge.trimmingCharacters(in: .whitespacesAndNewlines)
		let resolvedChallenge = trimmedChallenge.isEmpty ? expectedChallenge.challenge : trimmedChallenge
		return CompanionGaiaValidationPayload(
			validate: validation.validate,
			seccode: validation.seccode,
			challenge: resolvedChallenge,
			token: expectedChallenge.vtoken
		)
	}
}

struct TVCompanionConfirmation: Equatable, Sendable {
	let destination: String
	let action: CompanionAction
	let preferenceCount: Int
	let includesFilterRules: Bool
	let filterRuleCount: Int
}

@MainActor
final class TVCompanionPairingSheet: UIViewController, UITextFieldDelegate {
	enum PairingStatus: Equatable {
		case idle
		case working(String)
		case success(String)
		case failure(String)
	}

	var onDismiss: (() -> Void)?

	private let client: IOSCompanionClient
	private let defaults: UserDefaults
	private let contentFilterStore: LocalContentFilterStore
	private let confirmDispatch: (@MainActor (TVCompanionConfirmation) async -> Bool)?

	private let scrollView = UIScrollView()
	private let contentStack = UIStackView()
	private let introLabel = UILabel()

	private let scannerContainer = UIView()
	private let scannerPlaceholderStack = UIStackView()
	private let scannerPlaceholderIcon = UIImageView()
	private let scannerPlaceholderTitle = UILabel()
	private let scannerPlaceholderSubtitle = UILabel()
	private let openSettingsButton = UIButton(configuration: .gray())
	private var previewLayer: AVCaptureVideoPreviewLayer?

	private let manualCard = UIView()
	private let manualHeaderLabel = UILabel()
	private let urlField = UITextField()
	private let pasteButton = UIButton(configuration: .gray())
	private let connectButton = UIButton(configuration: .filled())

	private let statusCard = UIView()
	private let statusIconView = UIImageView()
	private let statusSpinner = UIActivityIndicatorView(style: .medium)
	private let statusTitleLabel = UILabel()
	private let statusDetailLabel = UILabel()

	private var scannerRunner: QRScannerRunner?
	private var isConfiguringScanner = false
	private var activeTask: Task<Void, Never>?
	private var activeTaskID: UUID?
	private weak var activeGeetest: GeetestView?
	private var activeCaptchaCancel: (() -> Void)?
	private var activeConfirmationCancel: (() -> Void)?
	private var isBusy = false
	private var tornDown = false
	private var lastHandledQR: String?

	init(
		client: IOSCompanionClient = IOSCompanionClient(),
		defaults: UserDefaults = .standard,
		contentFilterStore: LocalContentFilterStore = .shared,
		confirmDispatch: (@MainActor (TVCompanionConfirmation) async -> Bool)? = nil
	) {
		self.client = client
		self.defaults = defaults
		self.contentFilterStore = contentFilterStore
		self.confirmDispatch = confirmDispatch
		super.init(nibName: nil, bundle: nil)
	}

	required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

	override func viewDidLoad() {
		super.viewDidLoad()
		title = String(localized: "Apple TV Companion")
		navigationItem.largeTitleDisplayMode = .never
		navigationItem.leftBarButtonItem = UIBarButtonItem(
			systemItem: .close,
			primaryAction: UIAction { [weak self] _ in
				self?.dismissSheet()
			}
		)
		view.backgroundColor = .systemGroupedBackground
		configureLayout()
		applyStatus(.idle)
		refreshCameraUI()

		registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (page: TVCompanionPairingSheet, _) in
			page.applyCardBorders()
		}
	}

	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		guard !tornDown else { return }
		startCameraIfAuthorized()
	}

	override func viewWillDisappear(_ animated: Bool) {
		super.viewWillDisappear(animated)
		scannerRunner?.stop()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		previewLayer?.frame = scannerContainer.bounds
	}

	func tearDown() {
		guard !tornDown else { return }
		tornDown = true
		activeTask?.cancel()
		activeTask = nil
		activeTaskID = nil
		let cancelConfirmation = activeConfirmationCancel
		activeConfirmationCancel = nil
		cancelConfirmation?()
		let cancelCaptcha = activeCaptchaCancel
		activeCaptchaCancel = nil
		activeGeetest?.invalidate()
		activeGeetest = nil
		cancelCaptcha?()
		isConfiguringScanner = false
		scannerRunner?.stop()
		scannerRunner = nil
		onDismiss = nil
	}

	private func dismissSheet() {
		let dismissCallback = onDismiss
		tearDown()
		if let dismissCallback {
			dismissCallback()
		} else {
			dismiss(animated: true)
		}
	}

	private func configureLayout() {
		scrollView.keyboardDismissMode = .interactive
		scrollView.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(scrollView)

		contentStack.axis = .vertical
		contentStack.spacing = AppSpacing.l
		contentStack.translatesAutoresizingMaskIntoConstraints = false
		scrollView.addSubview(contentStack)

		let safe = view.safeAreaLayoutGuide
		NSLayoutConstraint.activate([
			scrollView.topAnchor.constraint(equalTo: safe.topAnchor),
			scrollView.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
			scrollView.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
			scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

			contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: AppSpacing.l),
			contentStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: AppSpacing.l),
			contentStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -AppSpacing.l),
			contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -AppSpacing.xl),
		])

		introLabel.text = String(localized: "Scan the QR code on your Apple TV to push settings or complete security verification over local Wi-Fi.")
		introLabel.font = .preferredFont(forTextStyle: .subheadline)
		introLabel.adjustsFontForContentSizeCategory = true
		introLabel.textColor = .secondaryLabel
		introLabel.numberOfLines = 0
		contentStack.addArrangedSubview(introLabel)

		configureScannerCard()
		configureManualCard()
		configureStatusCard()
		applyCardBorders()
	}

	private func configureScannerCard() {
		scannerContainer.backgroundColor = .secondarySystemGroupedBackground
		scannerContainer.layer.cornerRadius = AppRadius.card
		scannerContainer.layer.borderWidth = AppStroke.hairlineWidth
		scannerContainer.clipsToBounds = true
		scannerContainer.translatesAutoresizingMaskIntoConstraints = false

		let height = scannerContainer.heightAnchor.constraint(equalToConstant: 240)
		height.priority = .defaultHigh
		height.isActive = true

		scannerPlaceholderStack.axis = .vertical
		scannerPlaceholderStack.alignment = .center
		scannerPlaceholderStack.spacing = AppSpacing.s
		scannerPlaceholderStack.translatesAutoresizingMaskIntoConstraints = false
		scannerContainer.addSubview(scannerPlaceholderStack)

		let iconConfig = UIImage.SymbolConfiguration(pointSize: 34, weight: .regular)
		scannerPlaceholderIcon.preferredSymbolConfiguration = iconConfig
		scannerPlaceholderIcon.tintColor = .secondaryLabel

		scannerPlaceholderTitle.font = .preferredFont(forTextStyle: .headline)
		scannerPlaceholderTitle.adjustsFontForContentSizeCategory = true
		scannerPlaceholderTitle.textColor = .label
		scannerPlaceholderTitle.textAlignment = .center
		scannerPlaceholderTitle.numberOfLines = 0

		scannerPlaceholderSubtitle.font = .preferredFont(forTextStyle: .footnote)
		scannerPlaceholderSubtitle.adjustsFontForContentSizeCategory = true
		scannerPlaceholderSubtitle.textColor = .secondaryLabel
		scannerPlaceholderSubtitle.textAlignment = .center
		scannerPlaceholderSubtitle.numberOfLines = 0

		openSettingsButton.configuration?.title = String(localized: "Open Settings")
		openSettingsButton.configuration?.cornerStyle = .capsule
		openSettingsButton.addAction(UIAction { _ in
			guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
			UIApplication.shared.open(url)
		}, for: .touchUpInside)

		scannerPlaceholderStack.addArrangedSubview(scannerPlaceholderIcon)
		scannerPlaceholderStack.addArrangedSubview(scannerPlaceholderTitle)
		scannerPlaceholderStack.addArrangedSubview(scannerPlaceholderSubtitle)
		scannerPlaceholderStack.addArrangedSubview(openSettingsButton)

		NSLayoutConstraint.activate([
			scannerPlaceholderStack.centerYAnchor.constraint(equalTo: scannerContainer.centerYAnchor),
			scannerPlaceholderStack.leadingAnchor.constraint(equalTo: scannerContainer.leadingAnchor, constant: AppSpacing.xl),
			scannerPlaceholderStack.trailingAnchor.constraint(equalTo: scannerContainer.trailingAnchor, constant: -AppSpacing.xl),
		])

		contentStack.addArrangedSubview(scannerContainer)
	}

	private func configureManualCard() {
		manualCard.backgroundColor = .secondarySystemGroupedBackground
		manualCard.layer.cornerRadius = AppRadius.card
		manualCard.layer.borderWidth = AppStroke.hairlineWidth

		let stack = UIStackView()
		stack.axis = .vertical
		stack.spacing = AppSpacing.m
		stack.translatesAutoresizingMaskIntoConstraints = false
		manualCard.addSubview(stack)

		NSLayoutConstraint.activate([
			stack.topAnchor.constraint(equalTo: manualCard.topAnchor, constant: AppSpacing.l),
			stack.leadingAnchor.constraint(equalTo: manualCard.leadingAnchor, constant: AppSpacing.l),
			stack.trailingAnchor.constraint(equalTo: manualCard.trailingAnchor, constant: -AppSpacing.l),
			stack.bottomAnchor.constraint(equalTo: manualCard.bottomAnchor, constant: -AppSpacing.l),
		])

		manualHeaderLabel.text = String(localized: "Pairing URL")
		manualHeaderLabel.font = .preferredFont(forTextStyle: .headline)
		manualHeaderLabel.adjustsFontForContentSizeCategory = true
		manualHeaderLabel.textColor = .label

		urlField.placeholder = "swiftpili-companion://pair?..."
		urlField.font = .preferredFont(forTextStyle: .body)
		urlField.adjustsFontForContentSizeCategory = true
		urlField.borderStyle = .roundedRect
		urlField.keyboardType = .URL
		urlField.returnKeyType = .go
		urlField.autocapitalizationType = .none
		urlField.autocorrectionType = .no
		urlField.clearButtonMode = .whileEditing
		urlField.delegate = self
		urlField.accessibilityIdentifier = "companion.urlField"

		pasteButton.configuration?.title = String(localized: "Paste & Connect")
		pasteButton.configuration?.image = UIImage(systemName: "doc.on.clipboard")
		pasteButton.configuration?.imagePadding = AppSpacing.xs
		pasteButton.configuration?.cornerStyle = .capsule
		pasteButton.accessibilityIdentifier = "companion.pasteButton"
		pasteButton.addAction(UIAction { [weak self] _ in
			self?.pasteAndConnect()
		}, for: .touchUpInside)

		connectButton.configuration?.title = String(localized: "Connect")
		connectButton.configuration?.baseBackgroundColor = .biliAccent
		connectButton.configuration?.baseForegroundColor = .white
		connectButton.configuration?.cornerStyle = .capsule
		connectButton.accessibilityIdentifier = "companion.connectButton"
		connectButton.addAction(UIAction { [weak self] _ in
			self?.connectEnteredURL()
		}, for: .touchUpInside)

		let buttons = UIStackView(arrangedSubviews: [pasteButton, connectButton])
		buttons.axis = .horizontal
		buttons.spacing = AppSpacing.s
		buttons.distribution = .fillEqually

		stack.addArrangedSubview(manualHeaderLabel)
		stack.addArrangedSubview(urlField)
		stack.addArrangedSubview(buttons)
		contentStack.addArrangedSubview(manualCard)
	}

	private func configureStatusCard() {
		statusCard.backgroundColor = .secondarySystemGroupedBackground
		statusCard.layer.cornerRadius = AppRadius.card
		statusCard.layer.borderWidth = AppStroke.hairlineWidth

		let row = UIStackView()
		row.axis = .horizontal
		row.alignment = .top
		row.spacing = AppSpacing.m
		row.translatesAutoresizingMaskIntoConstraints = false
		statusCard.addSubview(row)

		NSLayoutConstraint.activate([
			row.topAnchor.constraint(equalTo: statusCard.topAnchor, constant: AppSpacing.l),
			row.leadingAnchor.constraint(equalTo: statusCard.leadingAnchor, constant: AppSpacing.l),
			row.trailingAnchor.constraint(equalTo: statusCard.trailingAnchor, constant: -AppSpacing.l),
			row.bottomAnchor.constraint(equalTo: statusCard.bottomAnchor, constant: -AppSpacing.l),
		])

		let iconBox = UIView()
		iconBox.translatesAutoresizingMaskIntoConstraints = false
		NSLayoutConstraint.activate([
			iconBox.widthAnchor.constraint(equalToConstant: 24),
			iconBox.heightAnchor.constraint(equalToConstant: 24),
		])

		statusIconView.contentMode = .scaleAspectFit
		statusIconView.translatesAutoresizingMaskIntoConstraints = false
		statusSpinner.hidesWhenStopped = true
		statusSpinner.translatesAutoresizingMaskIntoConstraints = false
		iconBox.addSubview(statusIconView)
		iconBox.addSubview(statusSpinner)

		NSLayoutConstraint.activate([
			statusIconView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
			statusIconView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
			statusSpinner.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
			statusSpinner.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
		])

		let textStack = UIStackView()
		textStack.axis = .vertical
		textStack.spacing = AppSpacing.xs
		statusTitleLabel.font = .preferredFont(forTextStyle: .headline)
		statusTitleLabel.adjustsFontForContentSizeCategory = true
		statusTitleLabel.numberOfLines = 0
		statusDetailLabel.font = .preferredFont(forTextStyle: .subheadline)
		statusDetailLabel.adjustsFontForContentSizeCategory = true
		statusDetailLabel.textColor = .secondaryLabel
		statusDetailLabel.numberOfLines = 0

		textStack.addArrangedSubview(statusTitleLabel)
		textStack.addArrangedSubview(statusDetailLabel)
		row.addArrangedSubview(iconBox)
		row.addArrangedSubview(textStack)
		contentStack.addArrangedSubview(statusCard)
	}

	private func applyCardBorders() {
		let border = AppStroke.cardBorder(for: traitCollection).cgColor
		scannerContainer.layer.borderColor = border
		manualCard.layer.borderColor = border
		statusCard.layer.borderColor = border
	}

	private func applyStatus(_ status: PairingStatus) {
		switch status {
		case .idle:
			isBusy = false
			statusSpinner.stopAnimating()
			statusIconView.isHidden = false
			statusIconView.image = UIImage(systemName: "qrcode.viewfinder")
			statusIconView.tintColor = .biliAccent
			statusTitleLabel.text = String(localized: "Ready to Pair")
			statusDetailLabel.text = String(localized: "Point the camera at Apple TV or paste a pairing URL.")
		case .working(let message):
			isBusy = true
			statusIconView.isHidden = true
			statusSpinner.startAnimating()
			statusTitleLabel.text = String(localized: "Apple TV Companion")
			statusDetailLabel.text = message
		case .success(let message):
			isBusy = false
			statusSpinner.stopAnimating()
			statusIconView.isHidden = false
			statusIconView.image = UIImage(systemName: "checkmark.circle.fill")
			statusIconView.tintColor = .systemGreen
			statusTitleLabel.text = String(localized: "Apple TV Companion")
			statusDetailLabel.text = message
		case .failure(let message):
			isBusy = false
			statusSpinner.stopAnimating()
			statusIconView.isHidden = false
			statusIconView.image = UIImage(systemName: "exclamationmark.triangle.fill")
			statusIconView.tintColor = .systemRed
			statusTitleLabel.text = String(localized: "Pairing Failed")
			statusDetailLabel.text = message
		}
		pasteButton.isEnabled = !isBusy
		connectButton.isEnabled = !isBusy
	}

	// MARK: - Camera Scanner

	private var hasCameraHardware: Bool {
		Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil
			&& AVCaptureDevice.default(for: .video) != nil
	}

	private func refreshCameraUI() {
		guard hasCameraHardware else {
			scannerPlaceholderStack.isHidden = false
			scannerPlaceholderIcon.image = UIImage(systemName: "qrcode.viewfinder")
			scannerPlaceholderTitle.text = String(localized: "Camera Unavailable")
			scannerPlaceholderSubtitle.text = String(localized: "Use the pairing URL field below to paste or enter the code manually.")
			openSettingsButton.isHidden = true
			return
		}

		switch AVCaptureDevice.authorizationStatus(for: .video) {
		case .authorized:
			scannerPlaceholderStack.isHidden = true
		case .denied, .restricted:
			scannerPlaceholderStack.isHidden = false
			scannerPlaceholderIcon.image = UIImage(systemName: "camera.fill")
			scannerPlaceholderTitle.text = String(localized: "Camera Access Required")
			scannerPlaceholderSubtitle.text = String(localized: "Allow camera access in Settings to scan the Apple TV QR code, or paste the pairing URL below.")
			openSettingsButton.isHidden = false
		case .notDetermined:
			scannerPlaceholderStack.isHidden = false
			scannerPlaceholderIcon.image = UIImage(systemName: "qrcode.viewfinder")
			scannerPlaceholderTitle.text = String(localized: "Scan QR Code")
			scannerPlaceholderSubtitle.text = String(localized: "Point the camera at Apple TV or paste a pairing URL.")
			openSettingsButton.isHidden = true
		@unknown default:
			scannerPlaceholderStack.isHidden = false
			openSettingsButton.isHidden = true
		}
	}

	private func startCameraIfAuthorized() {
		guard hasCameraHardware else {
			refreshCameraUI()
			return
		}
		let status = AVCaptureDevice.authorizationStatus(for: .video)
		switch status {
		case .authorized:
			configureAndStartScanner()
		case .notDetermined:
			AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
				Task { @MainActor [weak self] in
					guard let self, !self.tornDown else { return }
					self.refreshCameraUI()
					if granted {
						self.configureAndStartScanner()
					}
				}
			}
		case .denied, .restricted:
			refreshCameraUI()
		@unknown default:
			refreshCameraUI()
		}
	}

	private func configureAndStartScanner() {
		if let scannerRunner {
			scannerPlaceholderStack.isHidden = true
			scannerRunner.start()
			return
		}
		guard !isConfiguringScanner else { return }
		isConfiguringScanner = true

		let runner = QRScannerRunner { [weak self] code in
			Task { @MainActor [weak self] in
				self?.handleScannedQRCode(code)
			}
		}
		runner.configureAndStart { [weak self, runner] ok in
			Task { @MainActor [weak self] in
				guard let self else {
					runner.stop()
					return
				}
				self.isConfiguringScanner = false
				guard !self.tornDown, ok else {
					runner.stop()
					if !self.tornDown { self.refreshCameraUI() }
					return
				}
				let layer = AVCaptureVideoPreviewLayer(session: runner.session)
				layer.videoGravity = .resizeAspectFill
				layer.frame = self.scannerContainer.bounds
				self.scannerContainer.layer.insertSublayer(layer, at: 0)
				self.previewLayer = layer
				self.scannerRunner = runner
				self.scannerPlaceholderStack.isHidden = true
			}
		}
	}

	private func handleScannedQRCode(_ raw: String) {
		guard !tornDown, !isBusy, raw != lastHandledQR else { return }
		lastHandledQR = raw
		urlField.text = raw
		processPairingURL(raw)
	}

	// MARK: - Manual / Paste Pairing

	func textFieldShouldReturn(_ textField: UITextField) -> Bool {
		textField.resignFirstResponder()
		connectEnteredURL()
		return true
	}

	private func pasteAndConnect() {
		guard !isBusy else { return }
		guard let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
			  !pasted.isEmpty else {
			applyStatus(.failure(String(localized: "Clipboard does not contain a pairing URL.")))
			return
		}
		urlField.text = pasted
		urlField.resignFirstResponder()
		lastHandledQR = nil
		processPairingURL(pasted)
	}

	private func connectEnteredURL() {
		guard !isBusy else { return }
		urlField.resignFirstResponder()
		let raw = urlField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
		guard !raw.isEmpty else {
			applyStatus(.failure(String(localized: "Enter a pairing URL first.")))
			return
		}
		lastHandledQR = nil
		processPairingURL(raw)
	}

	// MARK: - Companion Dispatch

	func processPairingURL(_ rawURL: String) {
		guard !tornDown, !isBusy, activeTask == nil else { return }
		let route: TVCompanionPairingRoute
		do {
			route = try TVCompanionPairingRoute.route(for: rawURL, client: client)
		} catch CompanionError.actionMismatch(_, .remoteInput) {
			applyStatus(.failure(String(localized: "Remote input QR codes should be opened in Safari or your mobile browser.")))
			return
		} catch CompanionError.untrustedHost(let host) {
			applyStatus(.failure(String(format: String(localized: "Blocked pairing host %@ because it is outside the local network."), host)))
			return
		} catch {
			applyStatus(.failure(error.localizedDescription))
			return
		}

		scannerRunner?.stop()
		let taskID = UUID()
		activeTask = Task { @MainActor [weak self] in
			guard let self else { return }
			defer {
				if self.activeTaskID == taskID {
					self.activeTaskID = nil
					self.activeTask = nil
				}
			}
			await self.executeRoute(route)
		}
		activeTaskID = taskID
	}

	private func executeRoute(_ route: TVCompanionPairingRoute) async {
		switch route {
		case .configPush(let descriptor):
			let payload: CompanionConfigPushPayload
			do {
				payload = try TVCompanionConfigExport.makePayload(
					defaults: defaults,
					contentFilterStore: contentFilterStore
				)
			} catch {
				guard !tornDown, !Task.isCancelled else { return }
				lastHandledQR = nil
				applyStatus(.failure(error.localizedDescription))
				scannerRunner?.start()
				return
			}

			let confirmation = TVCompanionConfirmation(
				destination: "\(descriptor.host):\(descriptor.port)",
				action: .configPush,
				preferenceCount: payload.preferences.count,
				includesFilterRules: payload.localFilterJSON != nil,
				filterRuleCount: contentFilterStore.totalRuleCount
			)
			let approved = await requestConfirmation(confirmation)
			guard !tornDown, !Task.isCancelled else { return }
			guard approved else {
				lastHandledQR = nil
				applyStatus(.idle)
				scannerRunner?.start()
				return
			}

			applyStatus(.working(String(localized: "Pushing settings to Apple TV...")))
			do {
				try await client.pushConfig(payload, to: descriptor)
				guard !tornDown, !Task.isCancelled else { return }
				let count = max(payload.preferences.count, payload.localFilterJSON == nil ? 0 : 1)
				applyStatus(.success(String(format: String(localized: "Sent %lld settings to Apple TV."), count)))
			} catch {
				guard !tornDown, !Task.isCancelled else { return }
				lastHandledQR = nil
				applyStatus(.failure(error.localizedDescription))
				scannerRunner?.start()
			}

		case .gaiaVerify(let descriptor, let challenge):
			let confirmation = TVCompanionConfirmation(
				destination: "\(descriptor.host):\(descriptor.port)",
				action: .gaiaVerify,
				preferenceCount: 0,
				includesFilterRules: false,
				filterRuleCount: 0
			)
			let approved = await requestConfirmation(confirmation)
			guard !tornDown, !Task.isCancelled else { return }
			guard approved else {
				lastHandledQR = nil
				applyStatus(.idle)
				scannerRunner?.start()
				return
			}

			applyStatus(.working(String(localized: "Waiting for security verification...")))
			guard let validation = await presentCaptcha(challenge) else {
				guard !tornDown, !Task.isCancelled else { return }
				lastHandledQR = nil
				applyStatus(.failure(String(localized: "Security verification was cancelled.")))
				scannerRunner?.start()
				return
			}
			applyStatus(.working(String(localized: "Submitting verification to Apple TV...")))
			do {
				let payload = TVCompanionPairingRoute.makeGaiaPayload(
					from: validation,
					expectedChallenge: challenge
				)
				try await client.submitGaiaValidation(payload, to: descriptor)
				guard !tornDown, !Task.isCancelled else { return }
				applyStatus(.success(String(localized: "Security verification sent to Apple TV.")))
			} catch {
				guard !tornDown, !Task.isCancelled else { return }
				lastHandledQR = nil
				applyStatus(.failure(error.localizedDescription))
				scannerRunner?.start()
			}
		}
	}

	private func requestConfirmation(_ confirmation: TVCompanionConfirmation) async -> Bool {
		if let confirmDispatch {
			return await confirmDispatch(confirmation)
		}
		guard !tornDown, presentedViewController == nil else { return false }
		return await withCheckedContinuation { continuation in
			var finished = false
			let resolve: @MainActor (Bool) -> Void = { [weak self] approved in
				guard !finished else { return }
				finished = true
				self?.activeConfirmationCancel = nil
				continuation.resume(returning: approved)
			}
			activeConfirmationCancel = { resolve(false) }

			let title: String
			let message: String
			let confirmTitle: String
			switch confirmation.action {
			case .configPush:
				title = String(localized: "Confirm Settings Push")
				if confirmation.includesFilterRules {
					message = String(
						format: String(localized: "Send %lld app preferences and local content filter rules (%lld rules) over local HTTP to %@? Account credentials are never included."),
						confirmation.preferenceCount,
						confirmation.filterRuleCount,
						confirmation.destination
					)
				} else {
					message = String(
						format: String(localized: "Send %lld app preferences over local HTTP to %@? Account credentials are never included."),
						confirmation.preferenceCount,
						confirmation.destination
					)
				}
				confirmTitle = String(localized: "Send Settings")
			case .gaiaVerify, .remoteInput:
				title = String(localized: "Confirm Security Verification")
				message = String(
					format: String(localized: "Complete security verification and send the verification result over local HTTP to %@?"),
					confirmation.destination
				)
				confirmTitle = String(localized: "Continue")
			}

			let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
			alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in
				Task { @MainActor in resolve(false) }
			})
			alert.addAction(UIAlertAction(title: confirmTitle, style: .default) { _ in
				Task { @MainActor in resolve(true) }
			})
			present(alert, animated: true)
		}
	}

	private func presentCaptcha(_ challenge: CompanionGaiaChallenge) async -> CaptchaValidation? {
		guard !tornDown, presentedViewController == nil else { return nil }
		return await withCheckedContinuation { continuation in
			var finished = false
			let resolve: @MainActor (CaptchaValidation?) -> Void = { [weak self] value in
				guard !finished else { return }
				finished = true
				self?.activeCaptchaCancel = nil
				continuation.resume(returning: value)
			}
			activeCaptchaCancel = { resolve(nil) }

			weak var weakNav: UINavigationController?
			let geetest = GeetestView(
				gt: challenge.gt,
				challenge: challenge.challenge,
				token: challenge.vtoken
			) { [weak self] result in
				Task { @MainActor in
					self?.activeGeetest = nil
					if let nav = weakNav, nav.presentingViewController != nil {
						nav.dismiss(animated: true) { resolve(result) }
					} else {
						resolve(result)
					}
				}
			}
			activeGeetest = geetest
			geetest.navigationItem.leftBarButtonItem = UIBarButtonItem(
				systemItem: .cancel,
				primaryAction: UIAction { [weak self, weak geetest] _ in
					geetest?.invalidate()
					self?.activeGeetest = nil
					if let nav = weakNav, nav.presentingViewController != nil {
						nav.dismiss(animated: true) { resolve(nil) }
					} else {
						resolve(nil)
					}
				}
			)

			let nav = UINavigationController(rootViewController: geetest)
			weakNav = nav
			nav.modalPresentationStyle = .pageSheet
			if let sheet = nav.sheetPresentationController {
				sheet.detents = [.medium(), .large()]
				sheet.prefersGrabberVisible = true
			}
			let dismissDelegate = CompanionGeetestDismissDelegate { [weak self, weak geetest] in
				geetest?.invalidate()
				self?.activeGeetest = nil
				resolve(nil)
			}
			nav.presentationController?.delegate = dismissDelegate
			objc_setAssociatedObject(
				nav,
				&CompanionGeetestDismissDelegate.key,
				dismissDelegate,
				.OBJC_ASSOCIATION_RETAIN_NONATOMIC
			)
			present(nav, animated: true)
		}
	}
}

@MainActor
private final class CompanionGeetestDismissDelegate: NSObject, UIAdaptivePresentationControllerDelegate {
	nonisolated(unsafe) static var key: UInt8 = 0
	private let onDismiss: @MainActor () -> Void

	init(onDismiss: @escaping @MainActor () -> Void) {
		self.onDismiss = onDismiss
	}

	func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
		onDismiss()
	}
}

private final class QRScannerDelegate: NSObject, AVCaptureMetadataOutputObjectsDelegate, Sendable {
	private let onCode: @Sendable (String) -> Void

	init(onCode: @escaping @Sendable (String) -> Void) {
		self.onCode = onCode
	}

	func metadataOutput(
		_ output: AVCaptureMetadataOutput,
		didOutput metadataObjects: [AVMetadataObject],
		from connection: AVCaptureConnection
	) {
		for item in metadataObjects {
			guard let code = item as? AVMetadataMachineReadableCodeObject,
				  code.type == .qr,
				  let value = code.stringValue,
				  !value.isEmpty else {
				continue
			}
			onCode(value)
			break
		}
	}
}

// All AVCaptureSession configuration and start/stop calls execute serially on queue.
private final class QRScannerRunner: @unchecked Sendable {
	let session = AVCaptureSession()
	private let queue = DispatchQueue(label: "com.swiftpili.companion.qr")
	private let delegate: QRScannerDelegate

	init(onCode: @escaping @Sendable (String) -> Void) {
		self.delegate = QRScannerDelegate(onCode: onCode)
	}

	func configureAndStart(completion: @escaping @Sendable (Bool) -> Void) {
		queue.async { [self] in
			guard let device = AVCaptureDevice.default(for: .video),
				  let input = try? AVCaptureDeviceInput(device: device) else {
				completion(false)
				return
			}
			session.beginConfiguration()
			var ok = false
			if session.canAddInput(input) {
				session.addInput(input)
				let output = AVCaptureMetadataOutput()
				if session.canAddOutput(output) {
					session.addOutput(output)
					output.setMetadataObjectsDelegate(delegate, queue: queue)
					if output.availableMetadataObjectTypes.contains(.qr) {
						output.metadataObjectTypes = [.qr]
						ok = true
					}
				}
			}
			session.commitConfiguration()
			if ok, !session.isRunning {
				session.startRunning()
			}
			completion(ok)
		}
	}

	func start() {
		queue.async { [self] in
			guard !session.isRunning else { return }
			session.startRunning()
		}
	}

	func stop() {
		queue.async { [self] in
			guard session.isRunning else { return }
			session.stopRunning()
		}
	}
}
