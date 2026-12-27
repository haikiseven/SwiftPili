import Foundation
import SwiftPiliFoundation

@MainActor
public enum ExperimentalDiagnosticsRuntime {
	public static var additionalPolicyAppliers: [@MainActor () -> Void] = []

	public static func activateScene() {
		applyPolicy()
	}

	public static func applyPolicy() {
		PlayerLog.applyExperimentalPolicy()
		let cacheOptionsChanged = ImagePipelinePolicy.applyExperimentalPolicy()
		for applier in additionalPolicyAppliers {
			applier()
		}
		if cacheOptionsChanged { CacheManager.apply() }
	}
}
