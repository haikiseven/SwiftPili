import Foundation
import Observation

@MainActor
@Observable
public final class FullscreenLoginHandoff {
	public static let shared = FullscreenLoginHandoff()

	@ObservationIgnored private var awaitingExit = false
	@ObservationIgnored private var pendingSceneID: UUID?
	public private(set) var targetSceneID: UUID?
	public private(set) var isReady = false

	public func arm(sceneID: UUID? = nil) {
		awaitingExit = true
		pendingSceneID = sceneID
		isReady = false
		targetSceneID = nil
	}

	public func cancel() {
		awaitingExit = false
		pendingSceneID = nil
	}

	public func release() {
		guard awaitingExit else { return }
		awaitingExit = false
		targetSceneID = pendingSceneID
		pendingSceneID = nil
		isReady = true
	}

	public func consume(for sceneID: UUID? = nil) -> Bool {
		guard isReady else { return false }
		if let targetSceneID, targetSceneID != sceneID {
			return false
		}
		isReady = false
		targetSceneID = nil
		return true
	}
}
