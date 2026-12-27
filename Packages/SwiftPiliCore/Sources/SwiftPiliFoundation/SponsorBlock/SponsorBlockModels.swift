import Foundation

// MARK: - Server and source

public enum SponsorBlockServerChoice: String, CaseIterable, Identifiable, Sendable {
	case primary
	case alternate
	case custom

	public var id: Self { self }

	public var hostname: String? {
		switch self {
		case .primary: "bsb.prts.cc"
		case .alternate: "bsb.mugendaimewtype.com"
		case .custom: nil
		}
	}

	public static func migrate(legacyAddress: String) -> Self {
		guard !legacyAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .primary }
		if let url = endpoint(for: legacyAddress), url.path.isEmpty, url.port == nil {
			if url.host == "bsbsb.top" { return .primary }
			if url.scheme == "https" {
				if url.host == Self.primary.hostname { return .primary }
				if url.host == Self.alternate.hostname { return .alternate }
			}
		}
		return .custom
	}

	public static func endpoint(for address: String) -> URL? {
		let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { return nil }
		let absolute = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
		guard var components = URLComponents(string: absolute),
			  let host = components.host, !host.isEmpty,
			  let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
			  components.user == nil, components.password == nil,
			  components.query == nil, components.fragment == nil else { return nil }
		components.scheme = scheme
		components.host = host.lowercased()
		while components.percentEncodedPath.hasSuffix("/") { components.percentEncodedPath.removeLast() }
		return components.url
	}
}

/// Identifies one continuous selection of a video part and server. A switch
/// away and back creates a new source even if the URL and video match again.
public struct SponsorBlockSource: Equatable, Sendable {
	public struct Playback: Equatable, Sendable {
		public let owner: PlayerOwnerLease
		public let videoID: String
		public let cid: Int

		public init(owner: PlayerOwnerLease, videoID: String, cid: Int) {
			self.owner = owner
			self.videoID = videoID
			self.cid = cid
		}
	}

	public let id = UUID()
	public let playback: Playback
	public let server: URL

	public var videoID: String { playback.videoID }
	public var cid: Int { playback.cid }

	public init(playback: Playback, server: URL) {
		self.playback = playback
		self.server = server
	}
}

// MARK: - Categories

/// Segment categories keyed by API strings. Colors and default actions follow the upstream extension's `config.ts`;
/// unknown server categories are dropped at decode time.
public enum SponsorCategory: String, CaseIterable, Codable, Identifiable, Sendable {
	case sponsor
	case selfpromo
	case interaction
	case intro
	case outro
	case preview
	case musicOfftopic = "music_offtopic"
	case filler
	case poiHighlight = "poi_highlight"
	case exclusiveAccess = "exclusive_access"

	public var id: String { rawValue }

	public var apiValue: String { rawValue }

	/// Bar RGB hex colors from the extension's default `barTypes`.
	public var colorHex: UInt32 {
		switch self {
		case .sponsor: 0x00d400
		case .selfpromo: 0xffff00
		case .interaction: 0xcc00ff
		case .intro: 0x00ffff
		case .outro: 0x0202ed
		case .preview: 0x008fd6
		case .musicOfftopic: 0xff9900
		case .filler: 0x7300ff
		case .poiHighlight: 0xff1684
		case .exclusiveAccess: 0x008a5c
		}
	}

	public var displayName: String {
		switch self {
		case .sponsor: String(localized: "Sponsor")
		case .selfpromo: String(localized: "Unpaid/Self Promotion")
		case .interaction: String(localized: "Interaction Reminder")
		case .intro: String(localized: "Intro/Intermission")
		case .outro: String(localized: "Endcards/Credits")
		case .preview: String(localized: "Preview/Recap")
		case .musicOfftopic: String(localized: "Non-Music Section")
		case .filler: String(localized: "Filler Tangent")
		case .poiHighlight: String(localized: "Highlight")
		case .exclusiveAccess: String(localized: "Exclusive Access")
		}
	}

	/// Same defaults as the extension: sponsors auto-skip, softer categories get a manual button, filler and exclusive access start off.
	public var defaultAction: SponsorAction {
		switch self {
		case .sponsor, .selfpromo, .interaction, .musicOfftopic: .skip
		case .intro, .outro, .preview, .poiHighlight: .manual
		case .filler, .exclusiveAccess: .disabled
		}
	}

	/// Time-range categories for the submit picker; whole-video labels are not submitted here.
	public static var submittable: [SponsorCategory] {
		[.sponsor, .selfpromo, .interaction, .intro, .outro, .preview, .musicOfftopic, .filler, .poiHighlight]
	}
}

// MARK: - Actions

public enum SponsorAction: String, CaseIterable, Codable, Identifiable, Sendable {
	/// Not fetched or drawn.
	case disabled
	case skip
	/// Silence the audio for the segment without seeking.
	case mute
	/// Draw it and offer a skip button; never auto-seek.
	case manual

	public var id: String { rawValue }

	public var label: String {
		switch self {
		case .disabled: String(localized: "Disabled")
		case .skip: String(localized: "Skip Automatically")
		case .mute: String(localized: "Mute Audio")
		case .manual: String(localized: "Show Skip Button")
		}
	}
}

/// API `actionType`. The player supports skip, mute and POI.
public enum SponsorActionType: String, Codable, Identifiable, Sendable {
	case skip
	case mute
	case poi
	case full
	case chapter

	public var id: String { rawValue }

	public static var submittable: [SponsorActionType] { [.skip, .mute] }

	public var submitLabel: String {
		switch self {
		case .skip: String(localized: "Skip")
		case .mute: String(localized: "Mute")
		case .poi: String(localized: "Highlight")
		case .full: String(localized: "Full Video")
		case .chapter: String(localized: "Chapter")
		}
	}
}

// MARK: - Segment

public struct SponsorSegment: Identifiable, Equatable, Sendable {
	/// App identity used by rows, playback deduplication, and write admission.
	/// Scope it to this selection so even a UUID mirrored by a second server
	/// cannot authorize a stale row or skip callback on the new source.
	public let uuid: String
	public let serverUUID: String
	public let source: SponsorBlockSource
	public let category: SponsorCategory
	public let actionType: SponsorActionType
	/// Seconds. A POI has start == end.
	public let start: Double
	public let end: Double
	public let videoDuration: Double
	public let locked: Bool
	public let votes: Int
	/// The BiliBili `cid` the segment was submitted against, if the server
	/// scoped it to a part (multi-P videos share a BVID).
	public let cid: String?

	public var id: String { uuid }

	public var isPOI: Bool { actionType == .poi || category == .poiHighlight }

	public var duration: Double { max(0, end - start) }

	public init(
		uuid: String,
		serverUUID: String,
		source: SponsorBlockSource,
		category: SponsorCategory,
		actionType: SponsorActionType,
		start: Double,
		end: Double,
		videoDuration: Double,
		locked: Bool,
		votes: Int,
		cid: String?
	) {
		self.uuid = uuid
		self.serverUUID = serverUUID
		self.source = source
		self.category = category
		self.actionType = actionType
		self.start = start
		self.end = end
		self.videoDuration = videoDuration
		self.locked = locked
		self.votes = votes
		self.cid = cid
	}
}

public struct SponsorBlockSubmission: Sendable {
	public let start: Double
	public let end: Double
	public let category: SponsorCategory
	public let actionType: SponsorActionType
	public let videoDuration: Double

	public init(
		start: Double,
		end: Double,
		category: SponsorCategory,
		actionType: SponsorActionType,
		videoDuration: Double
	) {
		self.start = start
		self.end = end
		self.category = category
		self.actionType = actionType
		self.videoDuration = videoDuration
	}
}

// MARK: - Errors

public enum SponsorBlockError: LocalizedError, Sendable {
	case sourceChanged
	case invalidServer
	case badResponse
	case http(Int)
	case rejected(String)
	case duplicate
	case rateLimited

	public var errorDescription: String? {
		switch self {
		case .sourceChanged:
			String(localized: "The SponsorBlock video or server changed. Try again with the current selection.")
		case .invalidServer:
			String(localized: "Enter a valid SponsorBlock server URL.")
		case .badResponse:
			String(localized: "The SponsorBlock server returned an unexpected response.")
		case let .http(code):
			String(format: String(localized: "SponsorBlock server error (%lld)."), code)
		case let .rejected(message):
			message.isEmpty
				? String(localized: "The submission was rejected.")
				: message
		case .duplicate:
			String(localized: "This segment has already been submitted.")
		case .rateLimited:
			String(localized: "Too many submissions. Try again later.")
		}
	}
}
