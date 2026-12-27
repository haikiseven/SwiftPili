import Foundation

public struct MultiConnectionTelemetry: Sendable, Equatable {
	public enum State: Sendable, Equatable {
		case unsupported, pending, notConfigured, unavailable, idle, downloading, quiet, parked, suppressed
		case coolingDown, networkRestricted
	}
	public var identity: UUID?
	public var epoch: UInt64 = 0
	public var observedAt: TimeInterval = 0
	public var state: State = .unsupported
	public var activeRequests = 0
	public var concurrencyLimit = MultiConnectionPlanner.requestLimit()
	public var level = MultiConnectionPlanner.requestLimit()
	public var activeHelperHosts: [String] = []
	public var candidateHosts = 0
	public var completedBytes: Int64 = 0
	public var completedFragments = 0
	public var stagedBytes: Int64 = 0
	public var discardedBytes: Int64 = 0
	public static let unsupported = Self()
}

public struct MultiConnectionPayloadSampler {
	private var previous: MultiConnectionTelemetry?
	public mutating func reset() { previous = nil }
	public mutating func sample(_ value: MultiConnectionTelemetry) -> Double? {
		guard value.identity != nil, value.state == .idle || value.state == .downloading else {
			reset()
			return nil
		}
		let last = previous
		previous = value
		guard let last, last.identity == value.identity, last.epoch == value.epoch,
			  value.completedBytes >= last.completedBytes,
			  value.observedAt.isFinite, last.observedAt.isFinite,
			  value.observedAt > last.observedAt else { return nil }
		let rate = Double(value.completedBytes - last.completedBytes) / (value.observedAt - last.observedAt)
		return rate.isFinite ? rate : nil
	}
}

@MainActor
public final class MultiConnectionTelemetryRefresh {
	public private(set) var value = MultiConnectionTelemetry.unsupported
	private var epoch: UInt64 = 0
	public private(set) var inFlight = false

	public func invalidate(_ state: MultiConnectionTelemetry.State = .unsupported) {
		epoch &+= 1
		value = MultiConnectionTelemetry(state: state)
	}

	public func invalidateKeepingValue() { epoch &+= 1 }

	public func request(
		generation: Int,
		currentGeneration: @escaping @MainActor () -> Int,
		query: @escaping @Sendable () async -> MultiConnectionTelemetry
	) {
		guard !inFlight, generation == currentGeneration() else { return }
		inFlight = true
		let fence = epoch
		Task { [weak self] in
			let result = await query()
			guard let self else { return }
			self.inFlight = false
			guard self.epoch == fence, generation == currentGeneration() else { return }
			self.value = result
		}
	}
}
