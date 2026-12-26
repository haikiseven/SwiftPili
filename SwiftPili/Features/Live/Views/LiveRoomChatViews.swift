import Observation
import SwiftUI
import UIKit

@MainActor
final class LiveRoomChatPanelController: UIViewController {
	private let chat: LiveChatTableViewController
	private let header = UIStackView()
	private let spinner = UIActivityIndicatorView(style: .medium)
	private let divider = UIView()
	let reconnecting = UILabel()
	let strip = LiveRoomSuperChatStrip()
	private weak var source: LiveRoomViewModel?
	private var onSelectUser: ((Int) -> Void)?
	private var observationRevision: UInt64 = 0
	private var mode: LiveChatMode
	private var renderingActive = false
	private var routeActive = true
	var sceneActive = true {
		didSet { if sceneActive != oldValue { updateRendering() } }
	}
	var hasSpace = true {
		didSet { if hasSpace != oldValue { updateRendering() } }
	}

	init(mode: LiveChatMode) {
		self.mode = mode
		chat = LiveChatTableViewController(mode: mode)
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	override func viewDidLoad() {
		super.viewDidLoad()
		view.clipsToBounds = true
		let icon = UIImageView(image: UIImage(systemName: "bubble.left.and.bubble.right.fill",
			withConfiguration: UIImage.SymbolConfiguration(font: LiveRoomTypography.font(.caption1, weight: .semibold))))
		icon.tintColor = .biliAccent
		icon.isAccessibilityElement = false
		icon.setContentHuggingPriority(.required, for: .horizontal)
		icon.adjustsImageSizeForAccessibilityContentSizeCategory = true
		let label = UILabel()
		label.text = String(localized: "Live Chat")
		label.font = LiveRoomTypography.font(.subheadline, weight: .semibold)
		label.adjustsFontForContentSizeCategory = true
		label.textColor = .label.withAlphaComponent(0.9)
		label.setContentHuggingPriority(.defaultLow, for: .horizontal)
		label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		reconnecting.font = LiveRoomTypography.font(.caption2, digits: true)
		reconnecting.adjustsFontForContentSizeCategory = true
		reconnecting.textColor = .secondaryLabel
		spinner.transform = CGAffineTransform(scaleX: 0.65, y: 0.65)
		header.alignment = .center
		header.spacing = AppSpacing.s
		[icon, label, spinner, reconnecting].forEach { header.addArrangedSubview($0) }
		header.setCustomSpacing(4, after: spinner)
		divider.backgroundColor = AppDivider.subtle.color
		[header, divider, strip].forEach { view.addSubview($0) }
		strip.onHeightChange = { [weak self] in
			guard let view = self?.viewIfLoaded else { return }
			view.setNeedsLayout()
			if view.window != nil { view.layoutIfNeeded() }
		}
		addChild(chat)
		view.addSubview(chat.view)
		chat.didMove(toParent: self)
		registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
			self.view.setNeedsLayout()
		}
	}

	func bind(_ model: LiveRoomViewModel, mode: LiveChatMode, active: Bool = true,
			  onSelectUser: @escaping (Int) -> Void) {
		loadViewIfNeeded()
		let changed = source !== model || self.mode != mode
		if source !== model { strip.reset() }
		source = model
		self.onSelectUser = onSelectUser
		self.mode = mode
		routeActive = active
		header.isHidden = mode == .immersive
		divider.isHidden = true
		updateRendering(bindingChanged: changed)
	}

	private func updateRendering(bindingChanged: Bool = false) {
		guard let model = source, let onSelectUser else { return }
		let active = routeActive && sceneActive && hasSpace
		if bindingChanged || renderingActive != active {
			renderingActive = active
			observationRevision &+= 1
			strip.clockEnabled = active
			if active {
				refreshPanel()
			} else {
				spinner.stopAnimating()
			}
		}
		chat.bind(model, mode: mode, active: active, onSelectUser: onSelectUser)
	}

	private func refreshPanel() {
		guard renderingActive, let model = source else { return }
		let (connection, messages) = withObservationTracking {
			(model.connectionState, model.activeSuperChats)
		} onChange: { [weak self, revision = observationRevision] in
			Task { @MainActor in
				guard let self, self.observationRevision == revision else { return }
				self.refreshPanel()
			}
		}
		if case .reconnecting(let attempt) = connection, !header.isHidden {
			reconnecting.text = String(format: String(localized: "Reconnecting (%lld)"), attempt)
			reconnecting.isHidden = false
			spinner.startAnimating()
		} else {
			reconnecting.isHidden = true
			spinner.stopAnimating()
		}
		spinner.isHidden = reconnecting.isHidden
		strip.configure(messages, mode: mode) { [weak self] uid in
			self?.onSelectUser?(uid)
		}
		view.setNeedsLayout()
	}

	func unbind() {
		observationRevision &+= 1
		renderingActive = false
		onSelectUser = nil
		source = nil
		spinner.stopAnimating()
		reconnecting.isHidden = true
		strip.reset()
		chat.unbind()
	}

	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let width = view.bounds.width
		var top: CGFloat = 0
		if case .standard(let wide) = mode {
			let inset: CGFloat = wide ? 18 : 14
			let height = header.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height
			header.frame = CGRect(x: inset, y: wide ? AppSpacing.l : AppSpacing.m,
								  width: max(0, width - inset * 2), height: ceil(height))
			divider.frame = .zero
			top = header.frame.maxY + (wide ? AppSpacing.m : AppSpacing.s)
		}
		let available = max(0, view.bounds.height - top)
		let stripHeight = min(available, strip.sizeThatFits(CGSize(width: width, height: available)).height)
		strip.frame = CGRect(x: 0, y: top, width: width, height: stripHeight)
		chat.view.frame = CGRect(x: 0, y: top + stripHeight, width: width, height: available - stripHeight)
	}
}

enum LiveSuperChatColorPolicy {
	static func accentColor(hex: String?, price: Int) -> Color {
		Color(uiColor: uiColor(hex: hex, price: price))
	}

	static func uiColor(hex: String?, price: Int) -> UIColor {
		if let hex, let parsed = parseHex(hex) {
			return parsed
		}
		switch price {
		case 2000...: return UIColor(red: 0.67, green: 0.11, blue: 0.20, alpha: 1)
		case 1000...: return UIColor(red: 0.88, green: 0.22, blue: 0.21, alpha: 1)
		case 500...: return UIColor(red: 0.88, green: 0.44, blue: 0.15, alpha: 1)
		case 100...: return UIColor(red: 0.89, green: 0.62, blue: 0.11, alpha: 1)
		case 50...: return UIColor(red: 0.26, green: 0.49, blue: 0.62, alpha: 1)
		default: return UIColor(red: 0.16, green: 0.38, blue: 0.68, alpha: 1)
		}
	}

	private static func parseHex(_ raw: String) -> UIColor? {
		let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
			.replacingOccurrences(of: "#", with: "")
		guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
		return UIColor(
			red: CGFloat((value >> 16) & 0xFF) / 255.0,
			green: CGFloat((value >> 8) & 0xFF) / 255.0,
			blue: CGFloat(value & 0xFF) / 255.0, alpha: 1
		)
	}
}
