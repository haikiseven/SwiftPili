import Foundation

@MainActor
public final class SeekCompletionGate {
	private var completion: (@MainActor @Sendable (Bool) -> Void)?
	private var nativePiPRequest: EnginePiPSeekRequest?
	public var timeoutTask: Task<Void, Never>?

	public var hasPendingWork: Bool {
		completion != nil || nativePiPRequest != nil
	}

	public init(
		completion: (@MainActor @Sendable (Bool) -> Void)? = nil,
		nativePiPRequest: EnginePiPSeekRequest? = nil
	) {
		self.completion = completion
		self.nativePiPRequest = nativePiPRequest
	}

	public func settle(_ ok: Bool) {
		timeoutTask?.cancel()
		timeoutTask = nil
		let cb = completion
		let pip = nativePiPRequest
		completion = nil
		nativePiPRequest = nil
		cb?(ok)
		pip?.finish(success: ok)
	}

	isolated deinit {
		timeoutTask?.cancel()
		timeoutTask = nil
		completion?(false)
		nativePiPRequest?.finish(success: false)
	}
}
