import Foundation
import SwiftPiliFoundation

public enum StreamSource: Equatable, Sendable {
	case ugc
	case pgc(epId: Int)
}

@MainActor
public final class StreamRecoveryCycle {
	public struct Installed {
		public let backend: ObjectIdentifier
		public let generation: UInt64
		public var readySession: UInt64?

		public init(backend: ObjectIdentifier, generation: UInt64, readySession: UInt64? = nil) {
			self.backend = backend
			self.generation = generation
			self.readySession = readySession
		}
	}

	public let id = UUID()
	public let owner: PlayerOwnerLease
	public let budgetID: UUID
	public let aid: Int
	public let cid: Int
	public let source: StreamSource
	public let quality: Int
	public let audio: AudioQualityTier?
	public let requestAdmission: (@MainActor @Sendable () -> Bool)?
	public var loadGeneration: Int
	public var target: TimeInterval
	public var failure: StreamTransportFailure
	public var requestID: UUID?
	public var attemptSerial = 0
	public var issued = false
	public var ticket: UInt64?
	public var installed: Installed?
	public var outputSession: UInt64?
	public var lastProgress: TimeInterval?
	public var recovering = true
	public var suspended = false
	public var operation: Task<Void, Never>?
	public var deadline: Task<Void, Never>?

	public init(owner: PlayerOwnerLease, budgetID: UUID, aid: Int, cid: Int,
		 source: StreamSource, quality: Int, audio: AudioQualityTier?,
		 requestAdmission: (@MainActor @Sendable () -> Bool)?, loadGeneration: Int,
		 target: TimeInterval, failure: StreamTransportFailure) {
		self.owner = owner
		self.budgetID = budgetID
		self.aid = aid
		self.cid = cid
		self.source = source
		self.quality = quality
		self.audio = audio
		self.requestAdmission = requestAdmission
		self.loadGeneration = loadGeneration
		self.target = target
		self.failure = failure
	}
}
