import SwiftUI
import UIKit

@MainActor
enum KeyboardAnimation {
    private static let fallbackDuration: TimeInterval = 0.25

    private static var observedDuration: TimeInterval?
    private static var observedCurveRawValue: Int?
    private static var isObserving = false

    static func beginObserving() {
        guard !isObserving else { return }
        isObserving = true
        for name in [
            UIResponder.keyboardWillShowNotification,
            UIResponder.keyboardWillHideNotification,
            UIResponder.keyboardWillChangeFrameNotification,
        ] {
            NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { notification in
                let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
                let curveRawValue = notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int
                MainActor.assumeIsolated {
                    record(duration: duration, curveRawValue: curveRawValue)
                }
            }
        }
    }

    static func record(duration: Double?, curveRawValue: Int?) {
        if let duration,
           duration.isFinite,
           duration > 0 {
            observedDuration = duration
        }
        if let curveRawValue {
            observedCurveRawValue = curveRawValue
        }
    }

    static func animation(from notification: Notification) -> Animation {
        let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
        let curveRaw = notification.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int
        record(duration: duration, curveRawValue: curveRaw)
        return resolveAnimation(
            duration: (duration != nil && duration! > 0) ? duration! : (observedDuration ?? fallbackDuration),
            curveRawValue: curveRaw ?? observedCurveRawValue
        )
    }

    static var current: Animation {
        resolveAnimation(
            duration: observedDuration ?? fallbackDuration,
            curveRawValue: observedCurveRawValue
        )
    }

    private static func resolveAnimation(duration: TimeInterval, curveRawValue: Int?) -> Animation {
        if curveRawValue == 7 {
            // UIKit's native iOS keyboard cubic-bezier curve (rawValue 7)
            return .timingCurve(0.22, 1.0, 0.36, 1.0, duration: duration)
        }
        switch curveRawValue.flatMap(UIView.AnimationCurve.init(rawValue:)) {
        case .easeIn: return .easeIn(duration: duration)
        case .easeInOut: return .easeInOut(duration: duration)
        case .linear: return .linear(duration: duration)
        case .easeOut, .none: return .timingCurve(0.22, 1.0, 0.36, 1.0, duration: duration)
        @unknown default: return .timingCurve(0.22, 1.0, 0.36, 1.0, duration: duration)
        }
    }

    static let panelExpand: Animation = .spring(duration: 0.40, bounce: 0.12)

    static let panelCollapse: Animation = .smooth(duration: 0.32, extraBounce: 0)

    static var panelMorph: Animation { panelExpand }
}
