import Darwin
import Foundation
import os

struct DLNADevice: Identifiable, Equatable, Sendable {
    let id: String
    let friendlyName: String
    let modelName: String?
    let manufacturer: String?
    let locationURL: URL
    let avTransportControlURL: URL
    let renderingControlURL: URL?
}

struct SSDPResponse: Equatable, Sendable {
    let location: URL
    let usn: String?
    let searchTarget: String?
    let server: String?
}

final class DLNADeviceDiscovery: @unchecked Sendable {
    static let multicastHost = "239.255.255.250"
    static let multicastPort: UInt16 = 1900
    static let avTransportTarget = "urn:schemas-upnp-org:service:AVTransport:1"
    static let mediaRendererTarget = "urn:schemas-upnp-org:device:MediaRenderer:1"
    static let searchTargets: [String] = [
        avTransportTarget,
        mediaRendererTarget,
    ]

    private let queue = DispatchQueue(label: "com.swiftpili.dlna.ssdp", qos: .utility)
    private let urlSession: URLSession

    private var readSource: DispatchSourceRead?
    private var scanStopWorkItem: DispatchWorkItem?
    private var resendWorkItems: [DispatchWorkItem] = []
    private var fetchTasks: [Task<Void, Never>] = []
    private var seenLocations: Set<String> = []
    private var devicesByID: [String: DLNADevice] = [:]
    private var scanGeneration: UInt64 = 0
    private var isActive = false

    var onDevicesChanged: (@MainActor @Sendable ([DLNADevice]) -> Void)?
    var onScanningChanged: (@MainActor @Sendable (Bool) -> Void)?

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4.0
        config.timeoutIntervalForResource = 6.0
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.urlSession = URLSession(configuration: config)
    }

    deinit {
        scanStopWorkItem?.cancel()
        for item in resendWorkItems { item.cancel() }
        for task in fetchTasks { task.cancel() }
        readSource?.cancel()
        urlSession.invalidateAndCancel()
    }

    func start(scanDuration: TimeInterval = 6.0, clearExisting: Bool = false) {
        queue.async { [weak self] in
            self?.startOnQueue(scanDuration: scanDuration, clearExisting: clearExisting)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopOnQueue(notifyScanningStopped: true)
        }
    }

    // MARK: - Pure Parsers & Builders (Testable)

    static func buildMSearchMessage(searchTarget: String, mx: Int = 3) -> String {
        let clampedMX = min(max(mx, 1), 5)
        return [
            "M-SEARCH * HTTP/1.1",
            "HOST: \(multicastHost):\(multicastPort)",
            "MAN: \"ssdp:discover\"",
            "MX: \(clampedMX)",
            "ST: \(searchTarget)",
            "USER-AGENT: iOS/18.0 UPnP/1.1 SwiftPili/1.0",
            "",
            "",
        ].joined(separator: "\r\n")
    }

    static func parseSSDPResponse(_ raw: String) -> SSDPResponse? {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        guard let firstLine = lines.first?.trimmingCharacters(in: .whitespacesAndNewlines),
              !firstLine.isEmpty
        else { return nil }

        let upperFirst = firstLine.uppercased()
        let isOKResponse = upperFirst.hasPrefix("HTTP/") && upperFirst.contains("200")
        let isNotify = upperFirst.hasPrefix("NOTIFY ")
        guard isOKResponse || isNotify else { return nil }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { break }
            guard let colonIndex = trimmed.firstIndex(of: ":") else { continue }
            let key = trimmed[..<colonIndex]
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            let value = trimmed[trimmed.index(after: colonIndex)...]
                .trimmingCharacters(in: .whitespaces)
            if !key.isEmpty && headers[key] == nil {
                headers[key] = value
            }
        }

        if let nts = headers["nts"]?.lowercased(), nts.contains("byebye") {
            return nil
        }

        guard let locationString = headers["location"],
              !locationString.isEmpty,
              let locationURL = URL(string: locationString),
              let scheme = locationURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              locationURL.host != nil
        else { return nil }

        return SSDPResponse(
            location: locationURL,
            usn: headers["usn"],
            searchTarget: headers["st"] ?? headers["nt"],
            server: headers["server"]
        )
    }

    static func deduplicateResponses(_ responses: [SSDPResponse]) -> [SSDPResponse] {
        var seenKeys: Set<String> = []
        var unique: [SSDPResponse] = []
        for response in responses {
            let locationKey = response.location.absoluteString
            if seenKeys.insert(locationKey).inserted {
                unique.append(response)
            }
        }
        return unique
    }

    static func resolveControlURL(
        _ rawControlURL: String,
        urlBase: String?,
        locationURL: URL
    ) -> URL? {
        let trimmed = rawControlURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return URL(string: trimmed)
        }

        let baseURL: URL = {
            if let rawBase = urlBase?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawBase.isEmpty,
               let parsedBase = URL(string: rawBase),
               parsedBase.scheme != nil,
               parsedBase.host != nil {
                return parsedBase
            }
            return locationURL
        }()

        if trimmed.hasPrefix("/") {
            var origin = URLComponents()
            origin.scheme = baseURL.scheme
            origin.host = baseURL.host
            origin.port = baseURL.port
            if let originURL = origin.url {
                return URL(string: trimmed, relativeTo: originURL)?.absoluteURL
            }
            return URL(string: trimmed, relativeTo: baseURL)?.absoluteURL
        }

        let normalizedBase: URL
        if baseURL.path.isEmpty, var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: true) {
            comps.path = "/"
            normalizedBase = comps.url ?? baseURL
        } else {
            normalizedBase = baseURL
        }
        return URL(string: trimmed, relativeTo: normalizedBase)?.absoluteURL
    }

    static func parseDeviceDescription(xmlData: Data, locationURL: URL) -> DLNADevice? {
        let delegate = UPnPDeviceXMLParserDelegate()
        let parser = XMLParser(data: xmlData)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else { return nil }
        return delegate.buildDevice(locationURL: locationURL)
    }

    // MARK: - Private SSDP Socket Session

    private func startOnQueue(scanDuration: TimeInterval, clearExisting: Bool) {
        stopOnQueue(notifyScanningStopped: false)

        scanGeneration &+= 1
        let generation = scanGeneration
        seenLocations.removeAll()
        if clearExisting {
            devicesByID.removeAll()
            notifyDevices([])
        }
        isActive = true

        notifyScanning(true)

        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            PlayerLog.log("[DLNA] Failed to create SSDP UDP socket errno=\(errno)")
            isActive = false
            notifyScanning(false)
            return
        }

        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var ttl: UInt8 = 4
        _ = setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))

        if let localIP = CastLocalStreamProxy.localWiFiIPv4Address() {
            var ifaceAddr = in_addr()
            if inet_pton(AF_INET, localIP, &ifaceAddr) == 1 {
                _ = setsockopt(
                    fd,
                    IPPROTO_IP,
                    IP_MULTICAST_IF,
                    &ifaceAddr,
                    socklen_t(MemoryLayout<in_addr>.size)
                )
            }
        }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var bindAddr = sockaddr_in()
        bindAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        bindAddr.sin_family = sa_family_t(AF_INET)
        bindAddr.sin_port = 0
        bindAddr.sin_addr = in_addr(s_addr: INADDR_ANY)

        let bindResult = withUnsafePointer(to: &bindAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            PlayerLog.log("[DLNA] Failed to bind SSDP socket errno=\(errno)")
            Darwin.close(fd)
            isActive = false
            notifyScanning(false)
            return
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.drainIncomingDatagrams(fd: fd, generation: generation)
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        readSource = source
        source.resume()

        sendMSearchBurst(fd: fd)

        for delay in [0.8, 2.2] where delay < scanDuration {
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.isActive, self.scanGeneration == generation else { return }
                self.sendMSearchBurst(fd: fd)
            }
            resendWorkItems.append(item)
            queue.asyncAfter(deadline: .now() + delay, execute: item)
        }

        let stopItem = DispatchWorkItem { [weak self] in
            guard let self, self.scanGeneration == generation else { return }
            self.stopOnQueue(notifyScanningStopped: true)
        }
        scanStopWorkItem = stopItem
        queue.asyncAfter(deadline: .now() + max(scanDuration, 1.0), execute: stopItem)
    }

    private func stopOnQueue(notifyScanningStopped: Bool) {
        let wasActive = isActive
        isActive = false
        scanStopWorkItem?.cancel()
        scanStopWorkItem = nil
        for item in resendWorkItems { item.cancel() }
        resendWorkItems.removeAll()
        for task in fetchTasks { task.cancel() }
        fetchTasks.removeAll()
        if let source = readSource {
            readSource = nil
            source.cancel()
        }
        if notifyScanningStopped && wasActive {
            notifyScanning(false)
        }
    }

    private func sendMSearchBurst(fd: Int32) {
        var destAddr = sockaddr_in()
        destAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destAddr.sin_family = sa_family_t(AF_INET)
        destAddr.sin_port = Self.multicastPort.bigEndian
        guard inet_pton(AF_INET, Self.multicastHost, &destAddr.sin_addr) == 1 else { return }

        for target in Self.searchTargets {
            let payload = Self.buildMSearchMessage(searchTarget: target)
            guard let data = payload.data(using: .utf8) else { continue }
            data.withUnsafeBytes { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress else { return }
                withUnsafePointer(to: &destAddr) { addrPtr in
                    addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        _ = Darwin.sendto(
                            fd,
                            baseAddress,
                            data.count,
                            0,
                            sockPtr,
                            socklen_t(MemoryLayout<sockaddr_in>.size)
                        )
                    }
                }
            }
        }
    }

    private func drainIncomingDatagrams(fd: Int32, generation: UInt64) {
        guard isActive, scanGeneration == generation else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)

        while true {
            let received = Darwin.recvfrom(fd, &buffer, buffer.count, 0, nil, nil)
            if received <= 0 {
                break
            }
            let data = Data(buffer[..<received])
            let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
            guard let text, let response = Self.parseSSDPResponse(text) else { continue }
            let locationKey = response.location.absoluteString
            guard seenLocations.insert(locationKey).inserted else { continue }
            fetchDeviceDescription(from: response.location, generation: generation)
        }
    }

    private func fetchDeviceDescription(from locationURL: URL, generation: UInt64) {
        let session = urlSession
        let task = Task { [weak self] in
            do {
                var request = URLRequest(url: locationURL)
                request.timeoutInterval = 4.0
                request.setValue("close", forHTTPHeaderField: "Connection")
                let (data, response) = try await session.data(for: request)
                guard !Task.isCancelled else { return }
                if let http = response as? HTTPURLResponse,
                   !(200...299).contains(http.statusCode) {
                    return
                }
                guard let device = Self.parseDeviceDescription(
                    xmlData: data,
                    locationURL: locationURL
                ) else { return }
                self?.recordDiscoveredDevice(device, generation: generation)
            } catch {
                // Ignore unreachable or non-renderer UPnP devices silently.
            }
        }
        fetchTasks.append(task)
    }

    private func recordDiscoveredDevice(_ device: DLNADevice, generation: UInt64) {
        queue.async { [weak self] in
            guard let self, self.scanGeneration == generation else { return }
            self.devicesByID[device.id] = device
            let sorted = self.devicesByID.values.sorted { lhs, rhs in
                let cmp = lhs.friendlyName.localizedCaseInsensitiveCompare(rhs.friendlyName)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.id < rhs.id
            }
            self.notifyDevices(sorted)
        }
    }

    private func notifyDevices(_ devices: [DLNADevice]) {
        guard let handler = onDevicesChanged else { return }
        Task { @MainActor in
            handler(devices)
        }
    }

    private func notifyScanning(_ scanning: Bool) {
        guard let handler = onScanningChanged else { return }
        Task { @MainActor in
            handler(scanning)
        }
    }
}

// MARK: - UPnP Device Description XML Parser

private final class UPnPDeviceXMLParserDelegate: NSObject, XMLParserDelegate {
    private struct ServiceEntry {
        var serviceType = ""
        var controlURL = ""
    }

    private struct DeviceEntry {
        var deviceType = ""
        var friendlyName = ""
        var modelName = ""
        var manufacturer = ""
        var udn = ""
        var services: [ServiceEntry] = []
    }

    private var urlBase: String?
    private var deviceStack: [DeviceEntry] = []
    private var completedDevices: [DeviceEntry] = []
    private var currentService: ServiceEntry?
    private var currentText = ""

    private static func localName(_ elementName: String) -> String {
        if let colon = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: colon)...])
        }
        return elementName
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let name = Self.localName(elementName)
        currentText = ""

        if name == "device" {
            deviceStack.append(DeviceEntry())
        } else if name == "service" {
            currentService = ServiceEntry()
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let name = Self.localName(elementName)
        let value = currentText.trimmingCharacters(in: .whitespacesAndNewlines)

        if name == "URLBase", !value.isEmpty {
            urlBase = value
        } else if var service = currentService {
            switch name {
            case "serviceType":
                service.serviceType = value
                currentService = service
            case "controlURL":
                service.controlURL = value
                currentService = service
            case "service":
                if !deviceStack.isEmpty {
                    deviceStack[deviceStack.count - 1].services.append(service)
                }
                currentService = nil
            default:
                break
            }
        } else if !deviceStack.isEmpty {
            let idx = deviceStack.count - 1
            switch name {
            case "deviceType":
                if deviceStack[idx].deviceType.isEmpty { deviceStack[idx].deviceType = value }
            case "friendlyName":
                if deviceStack[idx].friendlyName.isEmpty { deviceStack[idx].friendlyName = value }
            case "modelName":
                if deviceStack[idx].modelName.isEmpty { deviceStack[idx].modelName = value }
            case "manufacturer":
                if deviceStack[idx].manufacturer.isEmpty { deviceStack[idx].manufacturer = value }
            case "UDN":
                if deviceStack[idx].udn.isEmpty { deviceStack[idx].udn = value }
            case "device":
                let finished = deviceStack.removeLast()
                completedDevices.append(finished)
            default:
                break
            }
        }

        currentText = ""
    }

    func buildDevice(locationURL: URL) -> DLNADevice? {
        let rootDevice = completedDevices.last

        guard let targetDevice = completedDevices.first(where: { device in
            device.services.contains {
                $0.serviceType.lowercased().contains("urn:schemas-upnp-org:service:avtransport:")
            }
        }) else {
            return nil
        }

        guard let avService = targetDevice.services.first(where: {
            $0.serviceType.lowercased() == "urn:schemas-upnp-org:service:avtransport:1"
        }) ?? targetDevice.services.first(where: {
            $0.serviceType.lowercased().contains("urn:schemas-upnp-org:service:avtransport:")
        }) else {
            return nil
        }

        guard let avControlURL = DLNADeviceDiscovery.resolveControlURL(
            avService.controlURL,
            urlBase: urlBase,
            locationURL: locationURL
        ) else {
            return nil
        }

        let renderingService = targetDevice.services.first(where: {
            $0.serviceType.lowercased() == "urn:schemas-upnp-org:service:renderingcontrol:1"
        }) ?? targetDevice.services.first(where: {
            $0.serviceType.lowercased().contains("urn:schemas-upnp-org:service:renderingcontrol:")
        }) ?? rootDevice?.services.first(where: {
            $0.serviceType.lowercased().contains("urn:schemas-upnp-org:service:renderingcontrol:")
        })

        let renderingControlURL = renderingService.flatMap {
            DLNADeviceDiscovery.resolveControlURL(
                $0.controlURL,
                urlBase: urlBase,
                locationURL: locationURL
            )
        }

        let rawUDN = nonEmpty(targetDevice.udn) ?? nonEmpty(rootDevice?.udn)
        let id = rawUDN ?? locationURL.absoluteString

        let modelName = nonEmpty(targetDevice.modelName) ?? nonEmpty(rootDevice?.modelName)
        let manufacturer = nonEmpty(targetDevice.manufacturer) ?? nonEmpty(rootDevice?.manufacturer)
        let friendlyName = nonEmpty(targetDevice.friendlyName)
            ?? nonEmpty(rootDevice?.friendlyName)
            ?? modelName
            ?? locationURL.host
            ?? "DLNA TV"

        return DLNADevice(
            id: id,
            friendlyName: friendlyName,
            modelName: modelName,
            manufacturer: manufacturer,
            locationURL: locationURL,
            avTransportControlURL: avControlURL,
            renderingControlURL: renderingControlURL
        )
    }

    private func nonEmpty(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
