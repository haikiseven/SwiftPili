import ObjectiveC
import UIKit

private nonisolated(unsafe) var readingSheetObserverKey: UInt8 = 0

extension UINavigationController {
	static var usesTranslucentReadingSheet: Bool {
		if #available(iOS 26.1, *) {
			return !UIAccessibility.isReduceTransparencyEnabled
		}
		return false
	}

	static var readingSheetBackgroundColor: UIColor {
		usesTranslucentReadingSheet ? .clear : .systemBackground
	}

	static var readingSheetGroupedBackgroundColor: UIColor {
		usesTranslucentReadingSheet ? .clear : .systemGroupedBackground
	}

	/// Keep a stable translucent reading surface behind the navigation bar, search and rows
	/// while a playing video changes brightness behind the sheet.
	func configureReadingSheet() {
		syncReadingSheetSurface()
		if objc_getAssociatedObject(self, &readingSheetObserverKey) == nil {
			let token = registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (nav: UINavigationController, _) in
				nav.syncReadingSheetSurface()
			}
			objc_setAssociatedObject(self, &readingSheetObserverKey, token, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
		}
	}

	func syncReadingSheetSurface() {
		let resolvedStyle = overrideUserInterfaceStyle != .unspecified
			? overrideUserInterfaceStyle
			: traitCollection.userInterfaceStyle
		if #available(iOS 26.1, *), !UIAccessibility.isReduceTransparencyEnabled {
			view.backgroundColor = .clear
			if resolvedStyle != .unspecified {
				presentationController?.traitOverrides.userInterfaceStyle = resolvedStyle
			} else {
				presentationController?.traitOverrides.remove(UITraitUserInterfaceStyle.self)
			}
			let blurStyle: UIBlurEffect.Style = switch resolvedStyle {
			case .dark: .systemThickMaterialDark
			case .light: .systemThickMaterialLight
			default: .systemThickMaterial
			}
			presentationController?.backgroundEffect = UIBlurEffect(style: blurStyle)
		} else {
			view.backgroundColor = .systemBackground
			if #available(iOS 26.1, *) {
				presentationController?.backgroundEffect = nil
			}
		}
	}

	func configureReadingSheetBehavior(regular: Bool, undimmedAtMedium: Bool = false, scrollingExpands: Bool = false) {
		configureReadingSheet()
		guard !regular, let sheet = sheetPresentationController else { return }
		sheet.prefersGrabberVisible = true
		sheet.prefersScrollingExpandsWhenScrolledToEdge = scrollingExpands
		sheet.largestUndimmedDetentIdentifier = undimmedAtMedium ? .medium : nil
	}
}

extension UIViewController {
	var libraryNavigationOwner: UIViewController? {
		var current: UIViewController? = self
		while let candidate = current {
			if let navigation = candidate.parent as? UINavigationController,
			   navigation.viewControllers.contains(where: { $0 === candidate }) { return candidate }
			current = candidate.parent
		}
		return nil
	}

	/// The navigation owner once pushed, or the hosting `LibraryPageHostController` before the push starts,
	/// so title, search and bar buttons exist on the first frame of the transition.
	var libraryChromeOwner: UIViewController? {
		if let owner = libraryNavigationOwner { return owner }
		var current: UIViewController? = self
		while let candidate = current {
			if candidate is LibraryPageHostController { return candidate }
			current = candidate.parent
		}
		return nil
	}

	func bindBottomScrollView(_ scrollView: UIScrollView?) {
		if contentScrollView(for: .bottom) !== scrollView {
			setContentScrollView(scrollView, for: .bottom)
		}
		if let owner = libraryChromeOwner, owner !== self,
		   owner.contentScrollView(for: .bottom) !== scrollView {
			owner.setContentScrollView(scrollView, for: .bottom)
		}
	}
}

@MainActor
final class PageNavigationSheet: NSObject, UIAdaptivePresentationControllerDelegate {
	private var navigation: UINavigationController?
	private var cleanup: (() -> Void)?
	var root: UIViewController? { navigation?.viewControllers.first }

	static func usesRegularSizing(width: UIUserInterfaceSizeClass, supportsPadForm: Bool) -> Bool {
		supportsPadForm && width == .regular
	}

	@discardableResult
	func present(_ root: UIViewController, from host: UIViewController, form: Bool = true,
				 detents: [UISheetPresentationController.Detent],
				 configure: ((UINavigationController, Bool) -> Void)? = nil,
				 cleanup: @escaping () -> Void) -> Bool {
		guard navigation == nil, let window = host.viewIfLoaded?.window,
			  host.presentedViewController == nil, host.libraryNavigationOwner?.presentedViewController == nil else { return false }
		let nav = UINavigationController(rootViewController: root)
		let regular = Self.usesRegularSizing(width: window.traitCollection.horizontalSizeClass,
											supportsPadForm: DeviceCapability.supportsPadFormSheetPresentation)
		nav.modalPresentationStyle = regular && form ? .formSheet : .pageSheet
		nav.view.tintColor = .biliAccent
		if !regular { nav.sheetPresentationController?.detents = detents }
		nav.sheetPresentationController?.prefersGrabberVisible = true
		configure?(nav, regular)
		nav.presentationController?.delegate = self
		navigation = nav
		self.cleanup = cleanup
		host.present(nav, animated: true)
		return true
	}

	@discardableResult
	func dismiss(animated: Bool = true, completion: (() -> Void)? = nil) -> Bool {
		guard let navigation else { return false }
		let presenter = navigation.presentingViewController
		finish()
		guard let presenter, presenter.presentedViewController === navigation else { return false }
		presenter.dismiss(animated: animated, completion: completion)
		return true
	}

	func dismissThen(animated: Bool = true, _ action: @escaping @MainActor () -> Void) {
		if !dismiss(animated: animated, completion: action) {
			action()
		}
	}

	func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
		guard presentationController.presentedViewController === navigation else { return }
		finish()
	}

	private func finish() {
		navigation = nil
		let cleanup = self.cleanup
		self.cleanup = nil
		cleanup?()
	}
}

@MainActor
final class PageTrailingButton {
	private weak var owner: UIViewController?
	private var items: [UIBarButtonItem] = []

	func update(_ next: UIBarButtonItem?, from host: UIViewController) {
		update(next.map { [$0] } ?? [], from: host)
	}

	func update(_ next: [UIBarButtonItem], from host: UIViewController) {
		let candidate = next.isEmpty ? nil : host.libraryNavigationOwner
		let sameItems = items.count == next.count && zip(items, next).allSatisfy { $0 === $1 }
		if owner !== candidate || !sameItems {
			if !items.isEmpty,
			   let current = owner?.navigationItem.rightBarButtonItems,
			   current.count == items.count,
			   zip(current, items).allSatisfy({ $0 === $1 }) {
				owner?.navigationItem.rightBarButtonItems = nil
			}
			owner = candidate
			items = next
		}
		guard !next.isEmpty else { return }
		let current = owner?.navigationItem.rightBarButtonItems ?? []
		if current.count != next.count || !zip(current, next).allSatisfy({ $0 === $1 }) {
			owner?.navigationItem.rightBarButtonItems = next
		}
	}
}
