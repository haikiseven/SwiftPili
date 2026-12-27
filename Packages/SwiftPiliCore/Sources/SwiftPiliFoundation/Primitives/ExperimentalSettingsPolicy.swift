import Foundation
import os
import Synchronization

public enum ExperimentalSettingsPolicy {
	private static let effectiveBits = Atomic<UInt32>(ExperimentalSettingsSnapshot().effectiveMask)
	private struct State {
		var overrides = ExperimentalDiagnosticOverrides.stock
		var access: [ExperimentalFeature: ExperimentalAccessReceipt] = [:]
	}
	private static let state = OSAllocatedUnfairLock(initialState: State())

	public static func isAllowed(_ feature: ExperimentalFeature) -> Bool {
		effectiveBits.load(ordering: .acquiring) & feature.mask != 0
	}

	public static var diagnosticsEnabled: Bool { isAllowed(.diagnostics) }
	public static var aiCommentFilterEnabled: Bool { isAllowed(.aiCommentFilter) }
	public static var videoEnhancementEnabled: Bool { isAllowed(.videoEnhancement) }
	public static var diagnosticOverrides: ExperimentalDiagnosticOverrides {
		guard diagnosticsEnabled else { return .stock }
		return state.withLock {
			$0.access[.diagnostics]?.isValid == true ? $0.overrides : .stock
		}
	}

	public static func captureAccess(_ feature: ExperimentalFeature) -> ExperimentalAccessReceipt? {
		guard isAllowed(feature) else { return nil }
		return state.withLock { value in
			guard let receipt = value.access[feature], receipt.isValid else { return nil }
			return receipt
		}
	}

	public static func capturePermit(_ feature: ExperimentalFeature) -> ExperimentalAccessPermit? {
		captureAccess(feature)?.permit
	}

	public static func diagnosticBool(
		key: String, saved: Bool, defaults: UserDefaults = .standard
	) -> Bool {
		guard diagnosticsEnabled else { return true }
		guard defaults.volatileDomain(forName: UserDefaults.argumentDomain)[key] != nil else { return saved }
		return PlayerDefaultBool.resolve(key: key, defaultValue: saved, defaults: defaults)
	}

	@MainActor
	public static func install(
		_ snapshot: ExperimentalSettingsSnapshot, access: [ExperimentalFeature: ExperimentalAccessReceipt]
	) {
		state.withLock {
			$0.overrides = snapshot.diagnosticOverrides
			$0.access = access
		}
		effectiveBits.store(snapshot.effectiveMask, ordering: .releasing)
	}
}

public final class ExperimentalAccessPermit: Sendable {
	private let revoked = Atomic<Bool>(false)

	public init() {}

	public var isValid: Bool { !revoked.load(ordering: .acquiring) }
	public func revoke() { revoked.store(true, ordering: .releasing) }
}

public struct ExperimentalAccessReceipt: Equatable, Sendable {
	public let feature: ExperimentalFeature
	public let id: UUID
	public let permit: ExperimentalAccessPermit

	public init(feature: ExperimentalFeature, id: UUID, permit: ExperimentalAccessPermit) {
		self.feature = feature
		self.id = id
		self.permit = permit
	}

	public static func == (lhs: Self, rhs: Self) -> Bool { lhs.feature == rhs.feature && lhs.id == rhs.id }
	public var isValid: Bool { permit.isValid }
}

public struct ExperimentalAutoVerifyReceipt: Equatable, Sendable {
	public let access: ExperimentalAccessReceipt
	public let id: UUID
	public let permit: ExperimentalAccessPermit

	public init(access: ExperimentalAccessReceipt, id: UUID, permit: ExperimentalAccessPermit) {
		self.access = access
		self.id = id
		self.permit = permit
	}

	public static func == (lhs: Self, rhs: Self) -> Bool { lhs.access == rhs.access && lhs.id == rhs.id }
	public var isValid: Bool { access.isValid && permit.isValid }
}
