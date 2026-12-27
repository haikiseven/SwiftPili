import Foundation

public struct MultiConnectionResponse: Sendable {
	public struct Connection: Sendable, Equatable {
		public let remote: String
		public let localPort: Int
		public let networkProtocol: String
		public let reused: Bool
		public var identity: String { "\(remote):\(localPort)" }
	}
	public let status: Int
	public let contentRange: String?
	public let contentLength: String?
	public let bodyCount: Int
	public let connection: Connection?
}

public struct MultiConnectionFetchOptions: Sendable, Equatable {
	public var lane = 0
	public var priority: Float = URLSessionTask.defaultPriority
}

public struct MultiConnectionPrefix: Sendable {
	public let offset: Int64
	public let data: Data
}

public struct MultiConnectionPrefixBuffer: Sendable {
	private var data = Data()
	private var removedPrefix = false
	public var isEmpty: Bool { data.isEmpty }

	public mutating func append(_ bytes: Data) {
		if data.isEmpty { data = bytes } else { data.append(bytes) }
	}

	public mutating func take() -> Data {
		let count = min(data.count, MultiConnectionPlanner.minimumPieceBytes)
		let prefix = count == data.count && !removedPrefix
			? data : data.withUnsafeBytes { Data($0.prefix(count)) }
		if count == data.count {
			clear()
		} else {
			data.removeFirst(count)
			removedPrefix = true
		}
		return prefix
	}

	public mutating func clear() {
		data = Data()
		removedPrefix = false
	}
}

public struct MultiConnectionFetchRequest: Sendable {
	public let request: URLRequest
	public let range: Range<Int64>
	public let resourceLength: Int64
}

public protocol MultiConnectionTransport: Sendable {
	func fetch(
		_ request: MultiConnectionFetchRequest, quietGate: MultiConnectionQuietGate,
		options: MultiConnectionFetchOptions,
		consume: @escaping @Sendable (MultiConnectionPrefix) async throws -> Void
	) async throws -> MultiConnectionResponse
}

public enum MultiConnectionValidation {
	public static func headers(
		status: Int, contentRange: String?, contentLength: String?,
		range: Range<Int64>, resourceLength: Int64, bodyCount: Int? = nil
	) throws {
		guard status == 206, range.lowerBound >= 0, range.upperBound > range.lowerBound,
			  let count = Int(exactly: range.upperBound - range.lowerBound),
			  let window = PathAHTTPRangeValidator.makeByteWindow(offset: range.lowerBound, count: count),
			  let parsed = try PathAHTTPRangeValidator.validatePartialResponse(
				contentRange, requested: window, bodyCount: bodyCount
			  ), parsed.end == window.endInclusive, parsed.total == resourceLength else {
			throw PathAHTTPMediaSource.SourceError.invalidRange
		}
		if let declared = try PathAHTTPRangeValidator.declaredContentLength(contentLength), declared != window.count64 {
			throw PathAHTTPMediaSource.SourceError.invalidRange
		}
		if let bodyCount {
			try PathAHTTPRangeValidator.validateContentLength(
				contentLength, bodyCount: bodyCount, expectedRangeLength: window.count64
			)
		}
	}
}

public final class MultiConnectionCancellation: @unchecked Sendable {
	private let lock = NSLock()
	private var cancelled = false
	private var tasks: [Task<Void, Never>] = []

	public var isCancelled: Bool { lock.withLock { cancelled } }

	public func insert(_ task: Task<Void, Never>) {
		let shouldCancel = lock.withLock {
			if cancelled { return true }
			tasks.append(task)
			return false
		}
		if shouldCancel { task.cancel() }
	}

	public func cancel() {
		let pending = lock.withLock {
			cancelled = true
			let result = tasks
			tasks = []
			return result
		}
		pending.forEach { $0.cancel() }
	}
}

public final class MultiConnectionURLTransport: MultiConnectionTransport, @unchecked Sendable {
	private let lanes: [(session: URLSession, bridge: MultiConnectionURLBridge)]

	public init(
		configuration: URLSessionConfiguration = .ephemeral, policy: MultiConnectionPolicy? = nil,
		networkBytes: MediaNetworkByteCounter? = nil,
		allowsCellular: Bool? = nil,
		allowsExpensive: Bool? = nil,
		timeoutIntervalForRequest: TimeInterval = 15
	) {
		let resolvedExpensive = allowsExpensive ?? allowsCellular ?? (policy?.allowsExpensive ?? false)
		let resolvedCellular = allowsCellular ?? resolvedExpensive
		configuration.allowsCellularAccess = resolvedCellular
		configuration.allowsConstrainedNetworkAccess = false
		configuration.allowsExpensiveNetworkAccess = resolvedExpensive
		configuration.httpMaximumConnectionsPerHost = max(1, policy?.edgeBound ?? 1)
		configuration.timeoutIntervalForRequest = timeoutIntervalForRequest
		configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
		let count = max(
			1, min(MultiConnectionPolicy.maximumSessionsPerEdge, policy?.sessionsPerEdge ?? 1)
		)
		lanes = (0..<count).map { _ in
			let bridge = MultiConnectionURLBridge(networkBytes: networkBytes)
			return (URLSession(configuration: configuration, delegate: bridge, delegateQueue: nil), bridge)
		}
	}

	deinit { invalidateAndCancel() }

	public func invalidateAndCancel() {
		lanes.forEach { $0.session.invalidateAndCancel() }
	}

	public func fetch(
		_ request: MultiConnectionFetchRequest, quietGate: MultiConnectionQuietGate,
		options: MultiConnectionFetchOptions,
		consume: @escaping @Sendable (MultiConnectionPrefix) async throws -> Void
	) async throws -> MultiConnectionResponse {
		let lane = lanes[max(0, options.lane) % lanes.count]
		let cancellation = MultiConnectionURLCancellation()
		return try await withTaskCancellationHandler {
			try Task.checkCancellation()
			return try await withCheckedThrowingContinuation { continuation in
				let task = lane.session.dataTask(with: request.request)
				task.priority = options.priority
				lane.bridge.register(
					task, range: request.range, resourceLength: request.resourceLength,
					consume: consume, continuation: continuation
				)
				cancellation.install(task, bridge: lane.bridge)
				if !quietGate.withNotQuiet({ task.resume() }) {
					lane.bridge.retire(task, error: MultiConnectionTransportError.quiet)
				}
			}
		} onCancel: {
			cancellation.cancel()
		}
	}
}

private final class MultiConnectionURLCancellation: @unchecked Sendable {
	private let lock = NSLock()
	private var cancelled = false
	private var transfer: (task: URLSessionTask, bridge: MultiConnectionURLBridge)?

	func install(_ task: URLSessionTask, bridge: MultiConnectionURLBridge) {
		let shouldCancel = lock.withLock {
			transfer = (task, bridge)
			return cancelled
		}
		if shouldCancel { bridge.retire(task, error: CancellationError()) }
	}

	func cancel() {
		let current = lock.withLock {
			cancelled = true
			return transfer
		}
		if let current { current.bridge.retire(current.task, error: CancellationError()) }
	}
}
