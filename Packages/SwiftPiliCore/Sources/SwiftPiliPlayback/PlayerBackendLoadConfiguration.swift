import Foundation
import SwiftPiliFoundation

public struct PlayerBackendLoadConfiguration {
	public let url: URL
	public let audioURL: URL?
	public let headers: [String: String]
	public let startPosition: TimeInterval
	public let playbackRate: Float
	public let hardwareDecode: Bool
	public let networkCaching: TimeInterval
	public let maxBuffer: TimeInterval
	public let preferNativeVideoToolbox: Bool
	public let alternateVideoURLs: [URL]
	public let alternateAudioURLs: [URL]
	public let readAheadSeconds: TimeInterval?
	public let multiConnectionPolicy: MultiConnectionPolicy?
	public let liveSource: DemandLiveSource?

	public init(
		url: URL,
		audioURL: URL? = nil,
		headers: [String: String] = [:],
		startPosition: TimeInterval = 0,
		playbackRate: Float = 1,
		hardwareDecode: Bool = true,
		networkCaching: TimeInterval = 2,
		maxBuffer: TimeInterval = 30,
		preferNativeVideoToolbox: Bool = true,
		alternateVideoURLs: [URL] = [],
		alternateAudioURLs: [URL] = [],
		readAheadSeconds: TimeInterval? = nil,
		multiConnectionPolicy: MultiConnectionPolicy? = nil,
		liveSource: DemandLiveSource? = nil
	) {
		self.url = url
		self.audioURL = audioURL
		self.headers = headers
		self.startPosition = startPosition
		self.playbackRate = playbackRate
		self.hardwareDecode = hardwareDecode
		self.networkCaching = networkCaching
		self.maxBuffer = maxBuffer
		self.preferNativeVideoToolbox = preferNativeVideoToolbox
		self.alternateVideoURLs = alternateVideoURLs
		self.alternateAudioURLs = alternateAudioURLs
		self.readAheadSeconds = readAheadSeconds
		self.multiConnectionPolicy = multiConnectionPolicy
		self.liveSource = liveSource
	}

	@MainActor
	public func load(using backend: any PlayerBackend) {
		backend.load(
			url: url,
			audioURL: audioURL,
			headers: headers,
			startPosition: startPosition,
			playbackRate: playbackRate,
			hardwareDecode: hardwareDecode,
			networkCaching: networkCaching,
			maxBuffer: maxBuffer,
			preferNativeVideoToolbox: preferNativeVideoToolbox,
			alternateVideoURLs: alternateVideoURLs,
			alternateAudioURLs: alternateAudioURLs,
			readAheadSeconds: readAheadSeconds,
			multiConnectionPolicy: multiConnectionPolicy,
			liveSource: liveSource
		)
	}
}

extension PlayerBackendLoadConfiguration {
	public static let biliHeaders: [String: String] = [
		"Referer": BiliAPIClient.defaultReferer,
		"User-Agent": BiliAPIClient.defaultUserAgent,
	]

	public static let liveHeaders: [String: String] = [
		"Referer": BiliAPIClient.liveReferer,
		"Origin": "https://live.bilibili.com",
		"User-Agent": BiliAPIClient.defaultUserAgent,
	]

	private static let vodStartupCacheSeconds: TimeInterval = 2

	public static func networkCaching(for mode: PlayerMode) -> TimeInterval {
		mode == .vod ? vodStartupCacheSeconds : (mode == .offline ? 1 : 5)
	}

	public static func openPosition(
		_ startAt: TimeInterval,
		useAbsoluteVLCSeek: Bool
	) -> TimeInterval {
		useAbsoluteVLCSeek ? 0 : startAt
	}

	public static func maxBufferDuration(
		for mode: PlayerMode,
		configured: TimeInterval,
		nominalBitrate: Int
	) -> TimeInterval {
		var seconds = mode == .offline ? 5 : configured
		if mode != .live, nominalBitrate > 0 {
			let capBytes = 500.0 * 1024 * 1024
			let secondsAtCap = capBytes / (Double(nominalBitrate) / 8)
			seconds = min(seconds, max(secondsAtCap, 10))
		}
		return seconds
	}

	public static func transportURLs(
		video: URL,
		audio: URL?,
		useVLCTransport: Bool
	) -> (video: URL, audio: URL?) {
		let videoURL = useVLCTransport ? (vlcTransportURL(video) ?? video) : video
		let audioURL = useVLCTransport ? vlcTransportURL(audio) : audio
		return (videoURL, audioURL)
	}

	private static func vlcTransportURL(_ url: URL?) -> URL? {
		guard let url,
			  url.scheme == "https",
			  url.host()?.contains("bilivideo") == true
		else { return url }
		let string = url.absoluteString
		guard string.hasPrefix("https://") else { return url }
		return URL(string: "http://" + string.dropFirst("https://".count)) ?? url
	}
}
