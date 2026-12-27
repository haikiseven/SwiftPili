#if os(tvOS)
import AVFoundation
import AVKit
import CoreMedia
import Foundation
import UIKit

@MainActor
public final class TVDisplayCriteriaCoordinator {
	public static let matchDisplayCriteriaDefaultsKey = "tv_match_frame_rate_and_dynamic_range"

	private let defaults: UserDefaults
	private weak var boundWindow: UIWindow?
	private var lastFormatDescription: CMVideoFormatDescription?
	private var lastRefreshRate: Float = 0

	public var matchFrameRateAndDynamicRange: Bool {
		didSet {
			defaults.set(matchFrameRateAndDynamicRange, forKey: Self.matchDisplayCriteriaDefaultsKey)
			if matchFrameRateAndDynamicRange {
				applyCurrentCriteriaIfAvailable()
			} else {
				clearWindowCriteria()
			}
		}
	}

	public init(window: UIWindow? = nil, defaults: UserDefaults = .standard) {
		self.defaults = defaults
		self.boundWindow = window
		if defaults.object(forKey: Self.matchDisplayCriteriaDefaultsKey) != nil {
			self.matchFrameRateAndDynamicRange = defaults.bool(forKey: Self.matchDisplayCriteriaDefaultsKey)
		} else {
			self.matchFrameRateAndDynamicRange = true
		}
	}

	public func bind(to window: UIWindow?) {
		if boundWindow !== window {
			clearWindowCriteria()
			boundWindow = window
		}
		if matchFrameRateAndDynamicRange {
			applyCurrentCriteriaIfAvailable()
		}
	}

	public func update(formatDescription: CMVideoFormatDescription, nominalFrameRate: Float) {
		let sanitizedRate = nominalFrameRate.isFinite && nominalFrameRate > 0 ? nominalFrameRate : 0
		lastFormatDescription = formatDescription
		lastRefreshRate = sanitizedRate
		guard matchFrameRateAndDynamicRange else {
			clearWindowCriteria()
			return
		}
		apply(formatDescription: formatDescription, refreshRate: sanitizedRate)
	}

	public func reset() {
		lastFormatDescription = nil
		lastRefreshRate = 0
		clearWindowCriteria()
	}

	private func applyCurrentCriteriaIfAvailable() {
		guard let lastFormatDescription else { return }
		apply(formatDescription: lastFormatDescription, refreshRate: lastRefreshRate)
	}

	private func apply(formatDescription: CMVideoFormatDescription, refreshRate: Float) {
		guard let window = boundWindow else { return }
		window.avDisplayManager.preferredDisplayCriteria = AVDisplayCriteria(
			refreshRate: refreshRate,
			formatDescription: formatDescription
		)
	}

	private func clearWindowCriteria() {
		boundWindow?.avDisplayManager.preferredDisplayCriteria = nil
	}
}
#endif
