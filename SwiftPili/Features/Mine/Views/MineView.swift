import UIKit

@MainActor
enum MineRootPage {
	static func make(_ input: ShellRootInput) -> ShellRootPage {
		let controller = MinePageController(
			model: MineViewModel(),
			coordinator: input.coordinator,
			auth: input.environment.authManager,
			accounts: input.environment.accountManager,
			bottomTabs: input.bottomTabs
		)
		return ShellRootPage(controller) { page, input in
			let environment = input.environment
			let sidebar = ShellNavigationPolicy.showsSidebar(
				isPad: DeviceCapability.supportsSidebarNavigation,
				isRegularWidth: environment.horizontalSizeClass == .regular
			)
			page.configure(signedIn: environment.authManager.isLoggedIn,
						   hasAccounts: !environment.accountManager.accounts.isEmpty,
						   sidebar: sidebar)
			page.openLink = { [openURL = input.environment.openURL] in openURL($0) }
			let canZoom = !input.motion.reducesGeometry
			page.historySession = canZoom ? input.history : nil
		}
	}
}
