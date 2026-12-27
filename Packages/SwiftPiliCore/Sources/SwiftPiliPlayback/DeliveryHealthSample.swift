import Foundation

public enum DeliveryHealthSample {
	public enum Verdict: Equatable {
		case healthy
		case unhealthy(severe: Bool)
	}

	public static let demandMargin = 1.2
	public static let runwayCeiling: TimeInterval = 20
	public static let runwayFloor: TimeInterval = 3
	public static let recoveryTolerance: TimeInterval = 0.5

	public static func verdict(
		goodput: Double,
		requiredBps: Double,
		runway: TimeInterval,
		lastRunway: TimeInterval
	) -> Verdict {
		guard goodput < requiredBps * demandMargin,
			  runway < runwayCeiling,
			  runway <= lastRunway + recoveryTolerance else { return .healthy }
		guard runway < runwayFloor else { return .healthy }
		return .unhealthy(severe: goodput < requiredBps)
	}
}
