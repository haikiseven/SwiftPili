import Foundation

public enum VideoScaleMode: String, CaseIterable, Sendable, Identifiable {
	case fit
	case fill
	case stretch

	public var id: String { rawValue }
}
