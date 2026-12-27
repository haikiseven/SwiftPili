import Compression
import Foundation
import os
import SwiftPiliFoundation
import UIKit

public struct LiveDanmakuEvent: Equatable, Sendable {
	public let uid: Int
	public let uname: String
	public let text: String
	public let medalName: String?
	public let medalLevel: Int?
	public let medalColor: Int?

	public init(
		uid: Int,
		uname: String,
		text: String,
		medalName: String? = nil,
		medalLevel: Int? = nil,
		medalColor: Int? = nil
	) {
		self.uid = uid
		self.uname = uname
		self.text = text
		self.medalName = medalName
		self.medalLevel = medalLevel
		self.medalColor = medalColor
	}
}

public struct LiveSuperChatEvent: Identifiable, Equatable, Sendable {
	public let id: Int64
	public let uid: Int
	public let uname: String
	public let face: String?
	public let message: String
	public let price: Int
	public let durationSeconds: Int
	public let startedAt: Date
	public let expiresAt: Date
	public let backgroundColorHex: String?
	public let backgroundBottomColorHex: String?
	public let medalName: String?
	public let medalLevel: Int?
	public let medalColor: Int?

	public init(
		id: Int64,
		uid: Int,
		uname: String,
		face: String?,
		message: String,
		price: Int,
		durationSeconds: Int,
		startedAt: Date,
		expiresAt: Date,
		backgroundColorHex: String?,
		backgroundBottomColorHex: String?,
		medalName: String?,
		medalLevel: Int?,
		medalColor: Int?
	) {
		self.id = id
		self.uid = uid
		self.uname = uname
		self.face = face
		self.message = message
		self.price = price
		self.durationSeconds = durationSeconds
		self.startedAt = startedAt
		self.expiresAt = expiresAt
		self.backgroundColorHex = backgroundColorHex
		self.backgroundBottomColorHex = backgroundBottomColorHex
		self.medalName = medalName
		self.medalLevel = medalLevel
		self.medalColor = medalColor
	}

	public func remainingSeconds(at date: Date = .now) -> Int {
		let remaining = ceil(expiresAt.timeIntervalSince(date))
		guard remaining.isFinite, remaining > 0 else { return 0 }
		return Int(exactly: remaining) ?? Int.max
	}

	public func remainingProgress(at date: Date = .now) -> Double {
		let total = max(1.0, Double(durationSeconds))
		let remaining = max(0, expiresAt.timeIntervalSince(date))
		return min(1, remaining / total)
	}

	public func isExpired(at date: Date = .now) -> Bool {
		expiresAt <= date
	}
}

public enum LiveRoomStatusPushEvent: Equatable, Sendable {
	case startedLive
	case preparing
	case onlineCount(Int)
}

public enum LiveDanmakuConnectionState: Equatable, Sendable {
	case disconnected
	case connecting
	case connected
	case reconnecting(attempt: Int)
}

public enum LiveDanmakuParsedCommand: Equatable, Sendable {
	case danmaku(LiveDanmakuEvent)
	case superChat(LiveSuperChatEvent)
	case deleteSuperChat([Int64])
	case roomStatus(LiveRoomStatusPushEvent)
}

public enum LiveDanmakuReconnectPolicy {
	public static let backoffScheduleSeconds: [TimeInterval] = [1, 2, 4, 8, 15, 30]
	public static let tokenRefreshAttemptInterval = 3

	public static func delaySeconds(forAttempt attempt: Int) -> TimeInterval {
		guard attempt > 0 else { return backoffScheduleSeconds[0] }
		let index = min(attempt - 1, backoffScheduleSeconds.count - 1)
		return backoffScheduleSeconds[index]
	}

	public static func host(atAttempt attempt: Int, hosts: [String], fallback: String) -> String {
		guard !hosts.isEmpty else { return fallback }
		let index = max(0, attempt) % hosts.count
		return hosts[index]
	}

	public static func shouldRefreshToken(forAttempt attempt: Int) -> Bool {
		attempt > 0 && attempt % tokenRefreshAttemptInterval == 0
	}
}

public struct LiveDanmakuEndpointBundle: Sendable {
	public let hosts: [String]
	public let token: String

	public init(hosts: [String], token: String) {
		self.hosts = hosts
		self.token = token
	}
}

/// A WebSocket message and a decompressed payload can both contain multiple frames.
/// Slices share storage, so processing a long batch never copies its remaining tail.
public struct LiveDanmakuPacket: Sendable {
	public let operation: UInt32
	public let version: UInt16
	public let body: Data

	public init(operation: UInt32, version: UInt16, body: Data) {
		self.operation = operation
		self.version = version
		self.body = body
	}

	public static func forEach(in data: Data, _ visit: (LiveDanmakuPacket) -> Bool) {
		var offset = 0
		while data.count - offset >= 16 {
			let length = Int(data.readUInt32BE(at: offset))
			let header = Int(data.readUInt16BE(at: offset + 4))
			guard header >= 16, header <= length, length <= data.count - offset else { return }
			let start = data.startIndex + offset
			let packet = Self(
				operation: data.readUInt32BE(at: offset + 8),
				version: data.readUInt16BE(at: offset + 6),
				body: data[(start + header)..<(start + length)]
			)
			guard visit(packet) else { return }
			offset += length
		}
	}
}

public final class LiveDanmakuClient: @unchecked Sendable {
	private struct State {
		var webSocket: URLSessionWebSocketTask?
		var session: URLSession?
		var heartbeatTask: Task<Void, Never>?
		var receiveTask: Task<Void, Never>?
		var reconnectTask: Task<Void, Never>?
		var isManuallyDisconnected = false
		var isSuspendedForBackground = false
		var connectionEpoch: UInt64 = 0
		var reconnectAttempt = 0
		var roomID = 0
		var hosts: [String] = []
		var token = ""
	}

	private static let maxReconnectAttempts = 10
	private let lock = OSAllocatedUnfairLock(initialState: State())
	private var lifecycleObservers: [NSObjectProtocol] = []
	private let onCommands: @Sendable ([LiveDanmakuParsedCommand]) async -> Void
	private let onPopularity: @Sendable (Int) -> Void
	private let onConnectionStateChange: @Sendable (LiveDanmakuConnectionState) -> Void
	private let tokenRefresher: (@Sendable (Int) async throws -> LiveDanmakuEndpointBundle)?

	private static let fallbackHost = "broadcastlv.chat.bilibili.com"

	public init(
		onCommands: @escaping @Sendable ([LiveDanmakuParsedCommand]) async -> Void,
		onPopularity: @escaping @Sendable (Int) -> Void = { _ in },
		onConnectionStateChange: @escaping @Sendable (LiveDanmakuConnectionState) -> Void = { _ in },
		tokenRefresher: (@Sendable (Int) async throws -> LiveDanmakuEndpointBundle)? = nil
	) {
		self.onCommands = onCommands
		self.onPopularity = onPopularity
		self.onConnectionStateChange = onConnectionStateChange
		self.tokenRefresher = tokenRefresher
		let center = NotificationCenter.default
		let bgToken = center.addObserver(
			forName: UIApplication.didEnterBackgroundNotification,
			object: nil,
			queue: nil
		) { [weak self] _ in
			self?.suspendForBackground()
		}
		let fgToken = center.addObserver(
			forName: UIApplication.didBecomeActiveNotification,
			object: nil,
			queue: nil
		) { [weak self] _ in
			self?.resumeFromBackground()
		}
		lifecycleObservers = [bgToken, fgToken]
	}

	deinit {
		for observer in lifecycleObservers {
			NotificationCenter.default.removeObserver(observer)
		}
		disconnect()
	}

	public func suspendForBackground() {
		let suspended: Bool = lock.withLock { state in
			guard !state.isManuallyDisconnected, state.roomID != 0, !state.isSuspendedForBackground else {
				return false
			}
			state.isSuspendedForBackground = true
			state.connectionEpoch &+= 1
			cancelSocketAndTasks(&state)
			return true
		}
		if suspended {
			PlayerLog.log("[DanmakuWS] suspended for background")
		}
	}

	public func resumeFromBackground() {
		let resumePlan: (epoch: UInt64, roomID: Int, hosts: [String], token: String)? = lock.withLock { state in
			guard !state.isManuallyDisconnected, state.isSuspendedForBackground, state.roomID != 0 else {
				return nil
			}
			state.isSuspendedForBackground = false
			state.reconnectAttempt = 0
			state.connectionEpoch &+= 1
			return (state.connectionEpoch, state.roomID, state.hosts, state.token)
		}
		guard let plan = resumePlan else { return }
		onConnectionStateChange(.connecting)
		let host = plan.hosts.first ?? Self.fallbackHost
		openSocket(roomID: plan.roomID, token: plan.token, host: host, epoch: plan.epoch)
	}

	public func connect(roomID: Int, token: String, host: String) {
		connect(roomID: roomID, token: token, hosts: [host])
	}

	public func connect(roomID: Int, token: String, hosts: [String]) {
		let normalizedHosts = Self.normalizeHosts(hosts)
		let epoch: UInt64 = lock.withLock { state in
			cancelSocketAndTasks(&state)
			state.isManuallyDisconnected = false
			state.isSuspendedForBackground = false
			state.connectionEpoch &+= 1
			state.reconnectAttempt = 0
			state.roomID = roomID
			state.hosts = normalizedHosts
			state.token = token
			return state.connectionEpoch
		}
		onConnectionStateChange(.connecting)
		openSocket(roomID: roomID, token: token, host: normalizedHosts[0], epoch: epoch)
	}

	public func disconnect() {
		let hadConnection: Bool = lock.withLock { state in
			let wasActive = !state.isManuallyDisconnected
				|| state.webSocket != nil
				|| state.reconnectTask != nil
			state.isManuallyDisconnected = true
			state.isSuspendedForBackground = false
			state.connectionEpoch &+= 1
			cancelActiveResources(&state)
			return wasActive
		}
		if hadConnection {
			onConnectionStateChange(.disconnected)
			PlayerLog.log("[DanmakuWS] disconnected")
		}
	}

	private func cancelSocketAndTasks(_ state: inout State) {
		state.reconnectTask?.cancel()
		state.reconnectTask = nil
		state.heartbeatTask?.cancel()
		state.heartbeatTask = nil
		state.receiveTask?.cancel()
		state.receiveTask = nil
		state.webSocket?.cancel(with: .goingAway, reason: nil)
		state.webSocket = nil
	}

	private func cancelActiveResources(_ state: inout State) {
		cancelSocketAndTasks(&state)
		state.session?.invalidateAndCancel()
		state.session = nil
	}

	private static func normalizeHosts(_ hosts: [String]) -> [String] {
		var result: [String] = []
		var seen: Set<String> = []
		for raw in hosts {
			let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
			result.append(trimmed)
		}
		if result.isEmpty {
			result.append(fallbackHost)
		}
		return result
	}

	private func openSocket(roomID: Int, token: String, host: String, epoch: UInt64) {
		let urlStr = "wss://\(host)/sub"
		guard let url = URL(string: urlStr) else {
			PlayerLog.log("[DanmakuWS] invalid endpoint: \(urlStr)")
			scheduleReconnect(fromEpoch: epoch)
			return
		}

		let socket: URLSessionWebSocketTask? = lock.withLock { state in
			guard !state.isManuallyDisconnected, !state.isSuspendedForBackground, state.connectionEpoch == epoch else {
				return nil
			}
			state.heartbeatTask?.cancel()
			state.heartbeatTask = nil
			state.receiveTask?.cancel()
			state.receiveTask = nil
			state.webSocket?.cancel(with: .goingAway, reason: nil)
			let session = state.session ?? URLSession(configuration: .default)
			state.session = session
			var wsRequest = URLRequest(url: url)
			wsRequest.setValue(BiliAPIClient.defaultUserAgent, forHTTPHeaderField: "User-Agent")
			wsRequest.setValue("https://live.bilibili.com", forHTTPHeaderField: "Origin")
			wsRequest.setValue(BiliAPIClient.defaultAcceptLanguage, forHTTPHeaderField: "Accept-Language")
			let task = session.webSocketTask(with: wsRequest)
			state.webSocket = task
			return task
		}

		guard let socket else {
			return
		}

		socket.resume()
		PlayerLog.log("[DanmakuWS] connecting host=\(host) room=\(roomID)")

		sendAuth(socket: socket, roomID: roomID, token: token, epoch: epoch)
		startReceiving(socket: socket, epoch: epoch)
	}

	private func scheduleReconnect(fromEpoch failedEpoch: UInt64) {
		let plan: (nextEpoch: UInt64, attempt: Int, delay: TimeInterval, roomID: Int, hosts: [String], token: String)? =
			lock.withLock { state in
				guard !state.isManuallyDisconnected,
					  !state.isSuspendedForBackground,
					  state.connectionEpoch == failedEpoch else {
					return nil
				}
				cancelSocketAndTasks(&state)

				state.connectionEpoch &+= 1
				state.reconnectAttempt += 1
				let attempt = state.reconnectAttempt
				guard attempt <= Self.maxReconnectAttempts else {
					state.isSuspendedForBackground = true
					return nil
				}
				let delay = LiveDanmakuReconnectPolicy.delaySeconds(forAttempt: attempt)
				return (
					nextEpoch: state.connectionEpoch,
					attempt: attempt,
					delay: delay,
					roomID: state.roomID,
					hosts: state.hosts,
					token: state.token
				)
			}

		guard let plan else { return }
		onConnectionStateChange(.reconnecting(attempt: plan.attempt))
		PlayerLog.log("[DanmakuWS] scheduling reconnect attempt=\(plan.attempt) in \(plan.delay)s")

		let task = Task { [weak self] in
			let nanoseconds = UInt64(plan.delay * 1_000_000_000)
			try? await Task.sleep(nanoseconds: nanoseconds)
			guard !Task.isCancelled, let self else { return }

			var targetHosts = plan.hosts
			var targetToken = plan.token

			if LiveDanmakuReconnectPolicy.shouldRefreshToken(forAttempt: plan.attempt),
			   let refresher = self.tokenRefresher
			{
				if let refreshed = try? await refresher(plan.roomID) {
					let normalized = Self.normalizeHosts(refreshed.hosts)
					targetHosts = normalized
					targetToken = refreshed.token
					self.lock.withLock { state in
						guard state.connectionEpoch == plan.nextEpoch else { return }
						state.hosts = normalized
						state.token = refreshed.token
					}
				}
			}

			guard !Task.isCancelled else { return }
			let stillValid = self.lock.withLock { state in
				!state.isManuallyDisconnected && state.connectionEpoch == plan.nextEpoch
			}
			guard stillValid else { return }

			let nextHost = LiveDanmakuReconnectPolicy.host(
				atAttempt: plan.attempt,
				hosts: targetHosts,
				fallback: Self.fallbackHost
			)
			self.openSocket(
				roomID: plan.roomID,
				token: targetToken,
				host: nextHost,
				epoch: plan.nextEpoch
			)
		}

		lock.withLock { state in
			if state.connectionEpoch == plan.nextEpoch, !state.isManuallyDisconnected {
				state.reconnectTask = task
			} else {
				task.cancel()
			}
		}
	}

	// MARK: - Protocol

	private func sendAuth(
		socket: URLSessionWebSocketTask,
		roomID: Int,
		token: String,
		epoch: UInt64
	) {
		let uid = Int(AuthManager.shared.dedeUserID ?? "0") ?? 0
		let buvid = BuvidManager.getBuvid() ?? ""
		let auth: [String: Any] = [
			"uid": uid,
			"roomid": roomID,
			"protover": 3,
			"buvid": buvid,
			"platform": "web",
			"type": 2,
			"key": token,
		]

		guard let jsonData = try? JSONSerialization.data(withJSONObject: auth) else {
			PlayerLog.log("[DanmakuWS] failed to serialize auth")
			return
		}

		let packet = Self.buildPacket(data: jsonData, operation: 7)
		socket.send(.data(packet)) { [weak self] error in
			if let error {
				PlayerLog.log("[DanmakuWS] auth send error: \(error)")
				self?.scheduleReconnect(fromEpoch: epoch)
			} else {
				PlayerLog.log("[DanmakuWS] auth sent for room \(roomID)")
			}
		}
	}

	private func startHeartbeat(socket: URLSessionWebSocketTask, epoch: UInt64) {
		let task = Task { [weak self] in
			let packet = Self.buildPacket(data: Data(), operation: 2)
			while !Task.isCancelled, self?.isCurrent(epoch) == true {
				do {
					try await socket.send(.data(packet))
				} catch {
					if !Task.isCancelled {
						PlayerLog.log("[DanmakuWS] heartbeat failed: \(error)")
						self?.scheduleReconnect(fromEpoch: epoch)
					}
					break
				}
				try? await Task.sleep(for: .seconds(30))
			}
		}

		lock.withLock { state in
			if state.connectionEpoch == epoch, !state.isManuallyDisconnected {
				state.heartbeatTask?.cancel()
				state.heartbeatTask = task
			} else {
				task.cancel()
			}
		}
	}

	private func isCurrent(_ epoch: UInt64) -> Bool {
		lock.withLock { !$0.isManuallyDisconnected && $0.connectionEpoch == epoch }
	}

	private func startReceiving(socket: URLSessionWebSocketTask, epoch: UInt64) {
		let task = Task { [weak self] in
			while !Task.isCancelled {
				do {
					let msg = try await socket.receive()
					guard let self, !Task.isCancelled, self.isCurrent(epoch) else { break }
					switch msg {
					case .data(let data):
						await self.parsePacket(data, socket: socket, epoch: epoch)
					case .string(let str):
						PlayerLog.log("[DanmakuWS] got string len=\(str.utf8.count)")
					@unknown default:
						break
					}
				} catch {
					if !Task.isCancelled {
						PlayerLog.log("[DanmakuWS] receive error: \(error)")
						self?.scheduleReconnect(fromEpoch: epoch)
					}
					break
				}
			}
		}

		lock.withLock { state in
			if state.connectionEpoch == epoch, !state.isManuallyDisconnected {
				state.receiveTask?.cancel()
				state.receiveTask = task
			} else {
				task.cancel()
			}
		}
	}

	private static func buildPacket(data: Data, operation: Int) -> Data {
		let headerLen = 16
		let packetLen = headerLen + data.count
		var packet = Data(capacity: packetLen)

		var pLen = UInt32(packetLen).bigEndian
		var hLen = UInt16(headerLen).bigEndian
		var ver = UInt16(1).bigEndian
		var op = UInt32(operation).bigEndian
		var seq = UInt32(1).bigEndian

		packet.append(Data(bytes: &pLen, count: 4))
		packet.append(Data(bytes: &hLen, count: 2))
		packet.append(Data(bytes: &ver, count: 2))
		packet.append(Data(bytes: &op, count: 4))
		packet.append(Data(bytes: &seq, count: 4))
		packet.append(data)

		return packet
	}

	private func parsePacket(_ data: Data, socket: URLSessionWebSocketTask, epoch: UInt64) async {
		var pending: [LiveDanmakuParsedCommand] = []
		func enqueue(_ body: Data) {
			guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
				  let command = Self.parseCommandJSON(json) else { return }
			pending.append(command)
		}
		LiveDanmakuPacket.forEach(in: data) { packet in
			guard !Task.isCancelled, isCurrent(epoch) else { return false }
			handle(packet, socket: socket, epoch: epoch, enqueue: enqueue)
			return true
		}
		for start in stride(from: 0, to: pending.count, by: 128) {
			guard !Task.isCancelled, isCurrent(epoch) else { return }
			await onCommands(Array(pending[start..<min(start + 128, pending.count)]))
		}
	}

	private func handle(_ packet: LiveDanmakuPacket, socket: URLSessionWebSocketTask,
						epoch: UInt64, enqueue: (Data) -> Void) {
		let bodyData = packet.body
		switch packet.operation {
		case 8:
			if let response = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
			   let code = response["code"] as? Int, code != 0 {
				PlayerLog.log("[DanmakuWS] auth rejected: \(code)")
				scheduleReconnect(fromEpoch: epoch)
				return
			}
			let connected = lock.withLock { state in
				guard state.connectionEpoch == epoch, !state.isManuallyDisconnected else { return false }
				state.reconnectAttempt = 0
				return true
			}
			guard connected else { return }
			PlayerLog.log("[DanmakuWS] auth success")
			onConnectionStateChange(.connected)
			startHeartbeat(socket: socket, epoch: epoch)

		case 3:
			if bodyData.count >= 4 {
				let popularity = Int(bodyData.readUInt32BE(at: 0))
				onPopularity(popularity)
			}

		case 5:
			switch packet.version {
			case 0, 1:
				enqueue(bodyData)
			case 2:
				if let decompressed = bodyData.zlibDecompress() {
					parseMultiPackets(decompressed, epoch: epoch, enqueue: enqueue)
				}
			case 3:
				if let decompressed = bodyData.brotliDecompress() {
					parseMultiPackets(decompressed, epoch: epoch, enqueue: enqueue)
				} else {
					PlayerLog.log("[DanmakuWS] brotli decompress failed, len=\(bodyData.count)")
				}
			default:
				PlayerLog.log("[DanmakuWS] unknown protoVer=\(packet.version)")
			}

		default:
			break
		}

	}

	private func parseMultiPackets(_ data: Data, epoch: UInt64, enqueue: (Data) -> Void) {
		LiveDanmakuPacket.forEach(in: data) { packet in
			guard !Task.isCancelled, isCurrent(epoch) else { return false }
			if packet.operation == 5 { enqueue(packet.body) }
			return true
		}
	}

	// MARK: - Pure Command Parsing

	public static func parseCommandJSON(
		_ json: [String: Any],
		now: Date = .now
	) -> LiveDanmakuParsedCommand? {
		guard let cmd = json["cmd"] as? String else { return nil }

		if cmd == "DANMU_MSG" || cmd.hasPrefix("DANMU_MSG:") {
			guard let info = json["info"] as? [Any],
				  info.count > 2,
				  let text = info[1] as? String,
				  let userInfo = info[2] as? [Any],
				  userInfo.count > 1,
				  let uname = userInfo[1] as? String else { return nil }
			let uid = (userInfo[0] as? NSNumber)?.intValue ?? 0
			var medalName: String?
			var medalLevel: Int?
			var medalColor: Int?
			if info.count > 3, let medal = info[3] as? [Any], medal.count > 4 {
				medalLevel = (medal[0] as? NSNumber)?.intValue
				medalName = medal[1] as? String
				medalColor = (medal[4] as? NSNumber)?.intValue
			}
			return .danmaku(LiveDanmakuEvent(
				uid: uid,
				uname: uname,
				text: text,
				medalName: medalName,
				medalLevel: medalLevel,
				medalColor: medalColor
			))
		}

		if cmd == "SUPER_CHAT_MESSAGE" || cmd == "SUPER_CHAT_MESSAGE_JPN" {
			guard let data = json["data"] as? [String: Any],
				  let rawMessage = (data["message"] as? String) ?? (data["message_jpn"] as? String) else {
				return nil
			}
			let message = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !message.isEmpty else { return nil }

			let id = (data["id"] as? NSNumber)?.int64Value
				?? Int64(data["id"] as? String ?? "")
				?? Int64(now.timeIntervalSince1970 * 1000)
			let uid = (data["uid"] as? NSNumber)?.intValue ?? 0
			let userInfo = data["user_info"] as? [String: Any]
			let uname = (userInfo?["uname"] as? String) ?? "User"
			let face = userInfo?["face"] as? String
			let price = (data["price"] as? NSNumber)?.intValue ?? 0
			let duration = max(10, (data["time"] as? NSNumber)?.intValue ?? 60)

			let startTimestamp = (data["start_time"] as? NSNumber)?.doubleValue
			let endTimestamp = (data["end_time"] as? NSNumber)?.doubleValue
			let startedAt = startTimestamp.map { Date(timeIntervalSince1970: $0) } ?? now
			let expiresAt: Date
			if let endTimestamp, endTimestamp > now.timeIntervalSince1970 {
				expiresAt = Date(timeIntervalSince1970: endTimestamp)
			} else {
				expiresAt = now.addingTimeInterval(TimeInterval(duration))
			}

			let bgColor = data["background_color"] as? String
			let bgBottomColor = data["background_bottom_color"] as? String

			let medalInfo = data["medal_info"] as? [String: Any]
			let medalName = (medalInfo?["medal_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
			let medalLevel = (medalInfo?["medal_level"] as? NSNumber)?.intValue
			let medalColor = (medalInfo?["medal_color"] as? NSNumber)?.intValue
				?? (medalInfo?["medal_color"] as? String).flatMap { Self.parseHexInt($0) }

			return .superChat(LiveSuperChatEvent(
				id: id,
				uid: uid,
				uname: uname,
				face: face,
				message: message,
				price: price,
				durationSeconds: duration,
				startedAt: startedAt,
				expiresAt: expiresAt,
				backgroundColorHex: bgColor,
				backgroundBottomColorHex: bgBottomColor,
				medalName: medalName,
				medalLevel: medalLevel,
				medalColor: medalColor
			))
		}

		if cmd == "SUPER_CHAT_MESSAGE_DELETE" {
			guard let data = json["data"] as? [String: Any],
				  let rawIDs = data["ids"] as? [Any] else { return nil }
			let ids = rawIDs.compactMap { ($0 as? NSNumber)?.int64Value }
			guard !ids.isEmpty else { return nil }
			return .deleteSuperChat(ids)
		}

		if cmd == "LIVE" {
			return .roomStatus(.startedLive)
		}

		if cmd == "PREPARING" {
			return .roomStatus(.preparing)
		}

		if cmd == "ONLINE_RANK_COUNT" {
			if let data = json["data"] as? [String: Any],
			   let count = (data["count"] as? NSNumber)?.intValue,
			   count > 0
			{
				return .roomStatus(.onlineCount(count))
			}
		}

		return nil
	}

	private static func parseHexInt(_ hex: String) -> Int? {
		let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
			.replacingOccurrences(of: "#", with: "")
		return Int(cleaned, radix: 16)
	}
}

// MARK: - Data Helpers

private extension Data {
	func readUInt32BE(at offset: Int) -> UInt32 {
		guard offset + 4 <= count else { return 0 }
		let i = startIndex + offset
		return UInt32(self[i]) << 24
			| UInt32(self[i + 1]) << 16
			| UInt32(self[i + 2]) << 8
			| UInt32(self[i + 3])
	}

	func readUInt16BE(at offset: Int) -> UInt16 {
		guard offset + 2 <= count else { return 0 }
		let i = startIndex + offset
		return UInt16(self[i]) << 8
			| UInt16(self[i + 1])
	}

	func zlibDecompress() -> Data? {
		decompress(algorithm: COMPRESSION_ZLIB, initialMultiplier: 12)
	}

	func brotliDecompress() -> Data? {
		decompress(algorithm: COMPRESSION_BROTLI, initialMultiplier: 24)
	}

	private func decompress(algorithm: compression_algorithm, initialMultiplier: Int) -> Data? {
		guard !isEmpty else { return nil }
		let maxBufferSize = 4 * 1024 * 1024
		var bufferSize = Swift.min(Swift.max(count * initialMultiplier, 4096), maxBufferSize)
		while true {
			var output = Data(count: bufferSize)
			let decodedSize = output.withUnsafeMutableBytes { outPtr in
				self.withUnsafeBytes { inPtr in
					let srcPtr = inPtr.bindMemory(to: UInt8.self)
					let dstPtr = outPtr.bindMemory(to: UInt8.self)
					return compression_decode_buffer(
						dstPtr.baseAddress!, bufferSize,
						srcPtr.baseAddress!, count,
						nil, algorithm
					)
				}
			}
			if decodedSize == 0 {
				return nil
			}
			if decodedSize < bufferSize {
				return output.prefix(decodedSize)
			}
			guard bufferSize < maxBufferSize else { return nil }
			bufferSize = Swift.min(bufferSize * 2, maxBufferSize)
		}
	}
}
