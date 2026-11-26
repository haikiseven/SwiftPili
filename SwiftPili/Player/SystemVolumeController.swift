import AVFoundation
import MediaPlayer
import UIKit

@MainActor
final class SystemVolumeController {
    static let shared = SystemVolumeController()

    private static let targetVolumeFreshnessWindow: TimeInterval = 0.6

    private let volumeView = MPVolumeView(frame: CGRect(x: -4000, y: -4000, width: 1, height: 1))
    private var slider: UISlider?
    private var pendingTargetVolume: Float?
    private var pendingTargetUpdatedAt: TimeInterval = 0

    private init() {
        volumeView.alpha = 0.0001
        volumeView.isUserInteractionEnabled = false
    }

    var volume: Float {
        let now = ProcessInfo.processInfo.systemUptime
        if let target = pendingTargetVolume,
           now.isFinite,
           pendingTargetUpdatedAt.isFinite,
           now >= pendingTargetUpdatedAt,
           (now - pendingTargetUpdatedAt) < Self.targetVolumeFreshnessWindow {
            return target
        }
        pendingTargetVolume = nil
        return AVAudioSession.sharedInstance().outputVolume
    }

    @discardableResult
    func setVolume(_ value: Float) -> Bool {
        let clamped = min(max(value.isFinite ? value : volume, 0), 1)
        pendingTargetVolume = clamped
        pendingTargetUpdatedAt = ProcessInfo.processInfo.systemUptime
        ensureAttached()
        guard let slider else { return false }
        slider.value = clamped
        return true
    }

    func stepVolume(by delta: Float) -> Float {
        let next = PlayerKeyboardShortcutPolicy.clampedVolume(current: volume, delta: delta)
        _ = setVolume(next)
        return next
    }

    private func ensureAttached() {
        if volumeView.superview == nil, let window = Self.activeWindow {
            window.addSubview(volumeView)
            volumeView.layoutIfNeeded()
        }
        if slider == nil {
            slider = volumeView.subviews.compactMap { $0 as? UISlider }.first
        }
    }

    private static var activeWindow: UIWindow? { AppWindowMetrics.current }
}
