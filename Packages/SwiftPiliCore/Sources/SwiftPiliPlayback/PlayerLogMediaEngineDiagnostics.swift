import SwiftPiliFoundation

@MainActor
public final class PlayerLogMediaEngineDiagnostics: MediaEngineDiagnostics {
	public var isCapturing: Bool { PlayerLog.isCapturing }

	public func log(_ message: @autoclosure () -> String) {
		PlayerLog.log(message())
	}

	public func diagnostic(_ message: @autoclosure () -> String) {
		PlayerLog.diagnostic(message())
	}
}
