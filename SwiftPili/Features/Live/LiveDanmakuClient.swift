import Compression
import Foundation
import os

struct LiveDanmakuEvent: Equatable, Sendable {
    let uid: Int
    let uname: String
    let text: String
    let medalName: String?
    let medalLevel: Int?
    let medalColor: Int?
}

struct LiveSuperChatEvent: Identifiable, Equatable, Sendable {
    let id: Int64
    let uid: Int
    let uname: String
    let face: String?
    let message: String
    let price: Int
    let durationSeconds: Int
    let startedAt: Date
    let expiresAt: Date
    let backgroundColorHex: String?
    let backgroundBottomColorHex: String?
    let medalName: String?
    let medalLevel: Int?
    let medalColor: Int?

    func remainingSeconds(at date: Date = .now) -> Int {
        max(0, Int(ceil(expiresAt.timeIntervalSince(date))))
    }

    func remainingProgress(at date: Date = .now) -> Double {
        let total = max(1.0, Double(durationSeconds))
        let remaining = max(0, expiresAt.timeIntervalSince(date))
        return min(1, remaining / total)
    }

    func isExpired(at date: Date = .now) -> Bool {
        expiresAt <= date
    }
}

enum LiveRoomStatusPushEvent: Equatable, Sendable {
    case startedLive
    case preparing
    case onlineCount(Int)
}

enum LiveDanmakuConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case reconnecting(attempt: Int)
}

enum LiveDanmakuParsedCommand: Equatable, Sendable {
    case danmaku(LiveDanmakuEvent)
    case superChat(LiveSuperChatEvent)
    case deleteSuperChat([Int64])
    case roomStatus(LiveRoomStatusPushEvent)
}

enum LiveDanmakuReconnectPolicy {
    static let backoffScheduleSeconds: [TimeInterval] = [1, 2, 4, 8, 15, 30]
    static let tokenRefreshAttemptInterval = 3

    static func delaySeconds(forAttempt attempt: Int) -> TimeInterval {
        guard attempt > 0 else { return backoffScheduleSeconds[0] }
        let index = min(attempt - 1, backoffScheduleSeconds.count - 1)
        return backoffScheduleSeconds[index]
    }

    static func host(atAttempt attempt: Int, hosts: [String], fallback: String) -> String {
        guard !hosts.isEmpty else { return fallback }
        let index = max(0, attempt) % hosts.count
        return hosts[index]
    }

    static func shouldRefreshToken(forAttempt attempt: Int) -> Bool {
        attempt > 0 && attempt % tokenRefreshAttemptInterval == 0
    }
}

struct LiveDanmakuEndpointBundle: Sendable {
    let hosts: [String]
    let token: String
}

final class LiveDanmakuClient: @unchecked Sendable {
    private struct State {
        var webSocket: URLSessionWebSocketTask?
        var session: URLSession?
        var heartbeatTask: Task<Void, Never>?
        var receiveTask: Task<Void, Never>?
        var reconnectTask: Task<Void, Never>?
        var isManuallyDisconnected = false
        var connectionEpoch: UInt64 = 0
        var reconnectAttempt = 0
        var roomID = 0
        var hosts: [String] = []
        var token = ""
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let onMessage: @Sendable (LiveDanmakuEvent) -> Void
    private let onSuperChat: @Sendable (LiveSuperChatEvent) -> Void
    private let onSuperChatDelete: @Sendable ([Int64]) -> Void
    private let onRoomStatus: @Sendable (LiveRoomStatusPushEvent) -> Void
    private let onPopularity: @Sendable (Int) -> Void
    private let onConnectionStateChange: @Sendable (LiveDanmakuConnectionState) -> Void
    private let tokenRefresher: (@Sendable (Int) async throws -> LiveDanmakuEndpointBundle)?

    private static let fallbackHost = "broadcastlv.chat.bilibili.com"

    init(
        onMessage: @escaping @Sendable (LiveDanmakuEvent) -> Void,
        onSuperChat: @escaping @Sendable (LiveSuperChatEvent) -> Void = { _ in },
        onSuperChatDelete: @escaping @Sendable ([Int64]) -> Void = { _ in },
        onRoomStatus: @escaping @Sendable (LiveRoomStatusPushEvent) -> Void = { _ in },
        onPopularity: @escaping @Sendable (Int) -> Void = { _ in },
        onConnectionStateChange: @escaping @Sendable (LiveDanmakuConnectionState) -> Void = { _ in },
        tokenRefresher: (@Sendable (Int) async throws -> LiveDanmakuEndpointBundle)? = nil
    ) {
        self.onMessage = onMessage
        self.onSuperChat = onSuperChat
        self.onSuperChatDelete = onSuperChatDelete
        self.onRoomStatus = onRoomStatus
        self.onPopularity = onPopularity
        self.onConnectionStateChange = onConnectionStateChange
        self.tokenRefresher = tokenRefresher
    }

    deinit {
        disconnect()
    }

    func connect(roomID: Int, token: String, host: String) {
        connect(roomID: roomID, token: token, hosts: [host])
    }

    func connect(roomID: Int, token: String, hosts: [String]) {
        let normalizedHosts = Self.normalizeHosts(hosts)
        let epoch: UInt64 = lock.withLock { state in
            cancelActiveResources(&state)
            state.isManuallyDisconnected = false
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

    func disconnect() {
        let hadConnection: Bool = lock.withLock { state in
            let wasActive = !state.isManuallyDisconnected
                || state.webSocket != nil
                || state.reconnectTask != nil
            state.isManuallyDisconnected = true
            state.connectionEpoch &+= 1
            cancelActiveResources(&state)
            return wasActive
        }
        if hadConnection {
            onConnectionStateChange(.disconnected)
            PlayerLog.log("[DanmakuWS] disconnected")
        }
    }

    private func cancelActiveResources(_ state: inout State) {
        state.reconnectTask?.cancel()
        state.reconnectTask = nil
        state.heartbeatTask?.cancel()
        state.heartbeatTask = nil
        state.receiveTask?.cancel()
        state.receiveTask = nil
        state.webSocket?.cancel(with: .goingAway, reason: nil)
        state.webSocket = nil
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

        let newSession = URLSession(configuration: .default)
        let socket = newSession.webSocketTask(with: url)

        let installed = lock.withLock { state -> Bool in
            guard !state.isManuallyDisconnected, state.connectionEpoch == epoch else { return false }
            state.heartbeatTask?.cancel()
            state.heartbeatTask = nil
            state.receiveTask?.cancel()
            state.receiveTask = nil
            state.webSocket?.cancel(with: .goingAway, reason: nil)
            state.session?.invalidateAndCancel()
            state.session = newSession
            state.webSocket = socket
            return true
        }

        guard installed else {
            socket.cancel(with: .goingAway, reason: nil)
            newSession.invalidateAndCancel()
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
                guard !state.isManuallyDisconnected, state.connectionEpoch == failedEpoch else {
                    return nil
                }
                state.heartbeatTask?.cancel()
                state.heartbeatTask = nil
                state.receiveTask?.cancel()
                state.receiveTask = nil
                state.webSocket?.cancel(with: .goingAway, reason: nil)
                state.webSocket = nil
                state.session?.invalidateAndCancel()
                state.session = nil

                state.connectionEpoch &+= 1
                state.reconnectAttempt += 1
                let attempt = state.reconnectAttempt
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

        let packet = buildPacket(data: jsonData, operation: 7)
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
            while !Task.isCancelled {
                guard let self else { break }
                let stillCurrent = self.lock.withLock { state in
                    !state.isManuallyDisconnected && state.connectionEpoch == epoch
                }
                guard stillCurrent else { break }
                let packet = self.buildPacket(data: Data(), operation: 2)
                do {
                    try await socket.send(.data(packet))
                } catch {
                    if !Task.isCancelled {
                        PlayerLog.log("[DanmakuWS] heartbeat failed: \(error)")
                        self.scheduleReconnect(fromEpoch: epoch)
                    }
                    break
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }

        lock.withLock { state in
            state.heartbeatTask?.cancel()
            if state.connectionEpoch == epoch, !state.isManuallyDisconnected {
                state.heartbeatTask = task
            } else {
                task.cancel()
            }
        }
    }

    private func startReceiving(socket: URLSessionWebSocketTask, epoch: UInt64) {
        let task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    let msg = try await socket.receive()
                    switch msg {
                    case .data(let data):
                        self.parsePacket(data, socket: socket, epoch: epoch)
                    case .string(let str):
                        PlayerLog.log("[DanmakuWS] got string len=\(str.utf8.count)")
                    @unknown default:
                        break
                    }
                } catch {
                    if !Task.isCancelled {
                        PlayerLog.log("[DanmakuWS] receive error: \(error)")
                        self.scheduleReconnect(fromEpoch: epoch)
                    }
                    break
                }
            }
        }

        lock.withLock { state in
            state.receiveTask?.cancel()
            if state.connectionEpoch == epoch, !state.isManuallyDisconnected {
                state.receiveTask = task
            } else {
                task.cancel()
            }
        }
    }

    private func buildPacket(data: Data, operation: Int) -> Data {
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

    private func parsePacket(_ data: Data, socket: URLSessionWebSocketTask, epoch: UInt64) {
        guard data.count >= 16 else { return }

        let packetLen = data.readUInt32BE(at: 0)
        let headerLen = data.readUInt16BE(at: 4)
        let protoVer = data.readUInt16BE(at: 6)
        let operation = data.readUInt32BE(at: 8)

        guard packetLen >= headerLen, packetLen > 0 else { return }

        let bodyData = data.subdata(in: Int(headerLen)..<min(Int(packetLen), data.count))

        switch operation {
        case 8:
            PlayerLog.log("[DanmakuWS] auth success")
            lock.withLock { state in
                if state.connectionEpoch == epoch {
                    state.reconnectAttempt = 0
                }
            }
            onConnectionStateChange(.connected)
            startHeartbeat(socket: socket, epoch: epoch)

        case 3:
            if bodyData.count >= 4 {
                let popularity = Int(bodyData.readUInt32BE(at: 0))
                onPopularity(popularity)
            }

        case 5:
            switch protoVer {
            case 0, 1:
                parseMessages(bodyData)
            case 2:
                if let decompressed = bodyData.zlibDecompress() {
                    parseMultiPackets(decompressed)
                }
            case 3:
                if let decompressed = bodyData.brotliDecompress() {
                    parseMultiPackets(decompressed)
                } else {
                    PlayerLog.log("[DanmakuWS] brotli decompress failed, len=\(bodyData.count)")
                }
            default:
                PlayerLog.log("[DanmakuWS] unknown protoVer=\(protoVer)")
            }

        default:
            break
        }

        let consumed = Int(packetLen)
        if consumed < data.count {
            parsePacket(data.subdata(in: consumed..<data.count), socket: socket, epoch: epoch)
        }
    }

    private func parseMultiPackets(_ data: Data) {
        var offset = 0
        while offset + 16 <= data.count {
            let packetLen = Int(data.readUInt32BE(at: offset))
            let headerLen = Int(data.readUInt16BE(at: offset + 4))
            guard packetLen > headerLen, offset + packetLen <= data.count else { break }

            let body = data.subdata(in: (offset + headerLen)..<(offset + packetLen))
            parseMessages(body)
            offset += packetLen
        }
    }

    private func parseMessages(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let parsed = Self.parseCommandJSON(json) else { return }

        switch parsed {
        case .danmaku(let event):
            onMessage(event)
        case .superChat(let event):
            onSuperChat(event)
        case .deleteSuperChat(let ids):
            onSuperChatDelete(ids)
        case .roomStatus(let status):
            onRoomStatus(status)
        }
    }

    // MARK: - Pure Command Parsing

    static func parseCommandJSON(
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
        var multiplier = initialMultiplier
        let maxBufferSize = 4 * 1024 * 1024
        while true {
            let bufferSize = Swift.min(Swift.max(count * multiplier, 4096), maxBufferSize)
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
            if decodedSize < bufferSize || bufferSize >= maxBufferSize {
                return output.prefix(decodedSize)
            }
            multiplier *= 2
        }
    }
}
