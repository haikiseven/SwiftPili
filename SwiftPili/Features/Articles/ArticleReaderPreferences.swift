import CoreGraphics
import Foundation
import Observation
import SwiftUI

enum ArticleTypographyPreset: String, CaseIterable, Identifiable, Sendable, Hashable {
    case compact
    case standard
    case comfortable
    case large

    var id: String { rawValue }

    var fontScale: Double {
        switch self {
        case .compact: 0.90
        case .standard: 1.00
        case .comfortable: 1.15
        case .large: 1.30
        }
    }

    var lineSpacing: Double {
        switch self {
        case .compact: 5.0
        case .standard: 7.0
        case .comfortable: 9.0
        case .large: 11.0
        }
    }

    var titleKey: LocalizedStringKey {
        switch self {
        case .compact: "Compact"
        case .standard: "Standard"
        case .comfortable: "Comfortable"
        case .large: "Large"
        }
    }

    static func matching(fontScale: Double, lineSpacing: Double) -> Self? {
        allCases.first {
            abs($0.fontScale - fontScale) < 0.015 && abs($0.lineSpacing - lineSpacing) < 0.25
        }
    }
}

struct ArticleTypographySnapshot: Equatable, Hashable, Sendable {
    let fontScale: Double
    let lineSpacing: Double

    init(
        fontScale: Double = ArticleReaderPreferences.defaultFontScale,
        lineSpacing: Double = ArticleReaderPreferences.defaultLineSpacing
    ) {
        self.fontScale = ArticleReaderPreferences.clampFontScale(fontScale)
        self.lineSpacing = ArticleReaderPreferences.clampLineSpacing(lineSpacing)
    }

    var headingPointSize: CGFloat {
        CGFloat((20.0 * fontScale).rounded())
    }

    var bodyPointSize: CGFloat {
        CGFloat((17.0 * fontScale).rounded())
    }

    var quotePointSize: CGFloat {
        CGFloat((16.0 * fontScale).rounded())
    }

    var captionPointSize: CGFloat {
        CGFloat((12.0 * fontScale).rounded())
    }

    var paragraphLineSpacing: CGFloat {
        CGFloat(lineSpacing)
    }

    var quoteLineSpacing: CGFloat {
        CGFloat(max(3.0, lineSpacing - 1.5))
    }

    var listItemLineSpacing: CGFloat {
        CGFloat(max(3.0, lineSpacing - 1.0))
    }

    var activePreset: ArticleTypographyPreset? {
        ArticleTypographyPreset.matching(fontScale: fontScale, lineSpacing: lineSpacing)
    }

    var isDefault: Bool {
        abs(fontScale - ArticleReaderPreferences.defaultFontScale) < 0.005
            && abs(lineSpacing - ArticleReaderPreferences.defaultLineSpacing) < 0.05
    }
}

@MainActor
@Observable
final class ArticleReaderPreferences {
    static let shared = ArticleReaderPreferences()

    nonisolated static let fontScaleKey = "article_reader_font_scale_v1"
    nonisolated static let lineSpacingKey = "article_reader_line_spacing_v1"

    nonisolated static let fontScaleRange: ClosedRange<Double> = 0.85 ... 1.45
    nonisolated static let lineSpacingRange: ClosedRange<Double> = 4.0 ... 14.0

    nonisolated static let defaultFontScale: Double = 1.0
    nonisolated static let defaultLineSpacing: Double = 7.0

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var isNormalizing = false

    var fontScale: Double {
        didSet {
            guard !isNormalizing else { return }
            let clamped = Self.clampFontScale(fontScale)
            if clamped != fontScale {
                isNormalizing = true
                fontScale = clamped
                isNormalizing = false
            }
            defaults.set(fontScale, forKey: Self.fontScaleKey)
        }
    }

    var lineSpacing: Double {
        didSet {
            guard !isNormalizing else { return }
            let clamped = Self.clampLineSpacing(lineSpacing)
            if clamped != lineSpacing {
                isNormalizing = true
                lineSpacing = clamped
                isNormalizing = false
            }
            defaults.set(lineSpacing, forKey: Self.lineSpacingKey)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let storedScale: Double = if defaults.object(forKey: Self.fontScaleKey) != nil {
            defaults.double(forKey: Self.fontScaleKey)
        } else {
            Self.defaultFontScale
        }
        let storedSpacing: Double = if defaults.object(forKey: Self.lineSpacingKey) != nil {
            defaults.double(forKey: Self.lineSpacingKey)
        } else {
            Self.defaultLineSpacing
        }
        fontScale = Self.clampFontScale(storedScale)
        lineSpacing = Self.clampLineSpacing(storedSpacing)
    }

    var snapshot: ArticleTypographySnapshot {
        ArticleTypographySnapshot(fontScale: fontScale, lineSpacing: lineSpacing)
    }

    var activePreset: ArticleTypographyPreset? {
        ArticleTypographyPreset.matching(fontScale: fontScale, lineSpacing: lineSpacing)
    }

    var isDefault: Bool {
        snapshot.isDefault
    }

    func apply(_ preset: ArticleTypographyPreset) {
        fontScale = preset.fontScale
        lineSpacing = preset.lineSpacing
    }

    func reset() {
        fontScale = Self.defaultFontScale
        lineSpacing = Self.defaultLineSpacing
    }

    func reloadFromDefaults() {
        let storedScale: Double = if defaults.object(forKey: Self.fontScaleKey) != nil {
            defaults.double(forKey: Self.fontScaleKey)
        } else {
            Self.defaultFontScale
        }
        let storedSpacing: Double = if defaults.object(forKey: Self.lineSpacingKey) != nil {
            defaults.double(forKey: Self.lineSpacingKey)
        } else {
            Self.defaultLineSpacing
        }
        isNormalizing = true
        fontScale = Self.clampFontScale(storedScale)
        lineSpacing = Self.clampLineSpacing(storedSpacing)
        isNormalizing = false
    }

    nonisolated static func clampFontScale(_ value: Double) -> Double {
        guard value.isFinite else { return defaultFontScale }
        let clamped = min(fontScaleRange.upperBound, max(fontScaleRange.lowerBound, value))
        return (clamped * 100).rounded() / 100
    }

    nonisolated static func clampLineSpacing(_ value: Double) -> Double {
        guard value.isFinite else { return defaultLineSpacing }
        let clamped = min(lineSpacingRange.upperBound, max(lineSpacingRange.lowerBound, value))
        return (clamped * 10).rounded() / 10
    }

    nonisolated static func formattedFontScale(_ scale: Double) -> String {
        let percent = Int((clampFontScale(scale) * 100).rounded())
        return "\(percent)%"
    }

    nonisolated static func formattedLineSpacing(_ spacing: Double) -> String {
        let clamped = clampLineSpacing(spacing)
        if abs(clamped - clamped.rounded()) < 0.05 {
            return "\(Int(clamped.rounded())) pt"
        }
        return String(format: "%.1f pt", clamped)
    }
}
