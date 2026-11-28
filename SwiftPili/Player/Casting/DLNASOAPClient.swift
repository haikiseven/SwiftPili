import Foundation

enum DLNASOAPError: Error, LocalizedError, Equatable, Sendable {
    case invalidResponse
    case httpError(statusCode: Int, body: String)
    case soapFault(code: String?, description: String?)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return String(localized: "Invalid response from TV")
        case .httpError(let statusCode, _):
            return String(localized: "TV returned HTTP \(statusCode)")
        case .soapFault(let code, let description):
            if let description, !description.isEmpty {
                return description
            }
            if let code, !code.isEmpty {
                return String(localized: "UPnP error \(code)")
            }
            return String(localized: "TV rejected the playback command")
        case .network(let message):
            return message
        }
    }
}

enum DLNATransportState: String, Equatable, Sendable {
    case playing = "PLAYING"
    case paused = "PAUSED_PLAYBACK"
    case stopped = "STOPPED"
    case transitioning = "TRANSITIONING"
    case noMediaPresent = "NO_MEDIA_PRESENT"
    case unknown = "UNKNOWN"

    init(rawState: String) {
        let normalized = rawState.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self = DLNATransportState(rawValue: normalized) ?? .unknown
    }
}

struct DLNAPositionInfo: Equatable, Sendable {
    let trackDuration: TimeInterval
    let relTime: TimeInterval
    let trackURI: String?
}

final class DLNASOAPClient: Sendable {
    static let avTransportService = "urn:schemas-upnp-org:service:AVTransport:1"
    static let renderingControlService = "urn:schemas-upnp-org:service:RenderingControl:1"

    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 6.0
            config.timeoutIntervalForResource = 10.0
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: config)
        }
    }

    // MARK: - Pure Builders & Parsers (Testable)

    static func xmlEscape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for char in text {
            switch char {
            case "&": result.append("&amp;")
            case "<": result.append("&lt;")
            case ">": result.append("&gt;")
            case "\"": result.append("&quot;")
            case "'": result.append("&apos;")
            default: result.append(char)
            }
        }
        return result
    }

    static func buildDIDLLiteMetadata(
        title: String,
        uri: String,
        mimeType: String = "video/mp4",
        isLive: Bool = false
    ) -> String {
        let safeTitle = xmlEscape(title.isEmpty ? "SwiftPili Video" : title)
        let safeURI = xmlEscape(uri)
        let safeMime = xmlEscape(mimeType.isEmpty ? "*" : mimeType)
        let dlnaOp = isLive ? "00" : "01"
        let protocolInfo = "http-get:*:\(safeMime):DLNA.ORG_OP=\(dlnaOp);DLNA.ORG_FLAGS=01700000000000000000000000000000"
        return """
        <DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/"><item id="0" parentID="-1" restricted="1"><dc:title>\(safeTitle)</dc:title><upnp:class>object.item.videoItem</upnp:class><res protocolInfo="\(protocolInfo)">\(safeURI)</res></item></DIDL-Lite>
        """
    }

    static func buildSOAPEnvelope(
        serviceType: String,
        action: String,
        arguments: [(name: String, value: String)]
    ) -> String {
        let bodyArguments = arguments.map { arg in
            "<\(arg.name)>\(xmlEscape(arg.value))</\(arg.name)>"
        }.joined()
        return """
        <?xml version="1.0" encoding="utf-8"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:\(action) xmlns:u="\(serviceType)">\(bodyArguments)</u:\(action)></s:Body></s:Envelope>
        """
    }

    static func buildSetAVTransportURIEnvelope(
        uri: String,
        metadata: String
    ) -> String {
        buildSOAPEnvelope(
            serviceType: avTransportService,
            action: "SetAVTransportURI",
            arguments: [
                ("InstanceID", "0"),
                ("CurrentURI", uri),
                ("CurrentURIMetaData", metadata),
            ]
        )
    }

    static func buildSetAVTransportURIEnvelope(
        uri: String,
        title: String,
        mimeType: String = "video/mp4",
        isLive: Bool = false
    ) -> String {
        let didlLite = buildDIDLLiteMetadata(
            title: title,
            uri: uri,
            mimeType: mimeType,
            isLive: isLive
        )
        return buildSetAVTransportURIEnvelope(uri: uri, metadata: didlLite)
    }

    static func soapActionHeader(serviceType: String, action: String) -> String {
        "\"\(serviceType)#\(action)\""
    }

    static func formatRelTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "00:00:00" }
        let totalSeconds = Int(seconds.rounded(.down))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d:%02d", hours, minutes, secs)
    }

    static func parseRelTime(_ string: String) -> TimeInterval? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.uppercased().contains("NOT_IMPLEMENTED"),
              !trimmed.hasPrefix("-")
        else { return nil }

        let parts = trimmed.split(separator: ":")
        guard parts.count == 3 || parts.count == 2 else { return nil }

        if parts.count == 3 {
            guard let hours = Double(parts[0]),
                  let minutes = Double(parts[1]),
                  let seconds = Double(parts[2]),
                  hours >= 0, minutes >= 0, seconds >= 0,
                  hours.isFinite, minutes.isFinite, seconds.isFinite
            else { return nil }
            return hours * 3600 + minutes * 60 + seconds
        } else {
            guard let minutes = Double(parts[0]),
                  let seconds = Double(parts[1]),
                  minutes >= 0, seconds >= 0,
                  minutes.isFinite, seconds.isFinite
            else { return nil }
            return minutes * 60 + seconds
        }
    }

    static func parseSOAPValues(from xmlData: Data) -> [String: String] {
        let delegate = SOAPResponseXMLParserDelegate()
        let parser = XMLParser(data: xmlData)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else { return [:] }
        return delegate.values
    }

    static func parsePositionInfo(from xmlData: Data) -> DLNAPositionInfo? {
        let values = parseSOAPValues(from: xmlData)
        let relRaw = values["RelTime"]
        let durRaw = values["TrackDuration"]
        guard relRaw != nil || durRaw != nil else { return nil }

        let relTime = relRaw.flatMap(parseRelTime) ?? 0
        let trackDuration = durRaw.flatMap(parseRelTime) ?? 0
        let trackURI = values["TrackURI"].flatMap { $0.isEmpty ? nil : $0 }
        return DLNAPositionInfo(
            trackDuration: trackDuration,
            relTime: relTime,
            trackURI: trackURI
        )
    }

    static func parseTransportState(from xmlData: Data) -> DLNATransportState {
        let values = parseSOAPValues(from: xmlData)
        guard let raw = values["CurrentTransportState"] else { return .unknown }
        return DLNATransportState(rawState: raw)
    }

    static func parseVolume(from xmlData: Data) -> Int? {
        let values = parseSOAPValues(from: xmlData)
        guard let raw = values["CurrentVolume"],
              let volume = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return nil }
        return min(max(volume, 0), 100)
    }

    static func parseSOAPFault(from xmlData: Data) -> (code: String?, description: String?)? {
        let values = parseSOAPValues(from: xmlData)
        let errorCode = values["errorCode"] ?? values["faultcode"]
        let errorDescription = values["errorDescription"] ?? values["faultstring"]
        guard errorCode != nil || errorDescription != nil else { return nil }
        return (errorCode, errorDescription)
    }

    // MARK: - AVTransport:1 Actions

    func setAVTransportURI(
        controlURL: URL,
        uri: String,
        title: String,
        mimeType: String = "video/mp4",
        isLive: Bool = false
    ) async throws {
        let envelope = Self.buildSetAVTransportURIEnvelope(
            uri: uri,
            title: title,
            mimeType: mimeType,
            isLive: isLive
        )
        do {
            _ = try await sendSOAPRequest(
                controlURL: controlURL,
                serviceType: Self.avTransportService,
                action: "SetAVTransportURI",
                envelope: envelope
            )
        } catch let error as DLNASOAPError {
            switch error {
            case .soapFault, .httpError:
                PlayerLog.log("[DLNA] SetAVTransportURI with DIDL-Lite failed (\(error.localizedDescription)); retrying with empty metadata")
                let fallbackEnvelope = Self.buildSetAVTransportURIEnvelope(uri: uri, metadata: "")
                _ = try await sendSOAPRequest(
                    controlURL: controlURL,
                    serviceType: Self.avTransportService,
                    action: "SetAVTransportURI",
                    envelope: fallbackEnvelope
                )
            case .invalidResponse, .network:
                throw error
            }
        }
    }

    func play(controlURL: URL, speed: String = "1") async throws {
        let envelope = Self.buildSOAPEnvelope(
            serviceType: Self.avTransportService,
            action: "Play",
            arguments: [
                ("InstanceID", "0"),
                ("Speed", speed),
            ]
        )
        _ = try await sendSOAPRequest(
            controlURL: controlURL,
            serviceType: Self.avTransportService,
            action: "Play",
            envelope: envelope
        )
    }

    func pause(controlURL: URL) async throws {
        let envelope = Self.buildSOAPEnvelope(
            serviceType: Self.avTransportService,
            action: "Pause",
            arguments: [
                ("InstanceID", "0"),
            ]
        )
        _ = try await sendSOAPRequest(
            controlURL: controlURL,
            serviceType: Self.avTransportService,
            action: "Pause",
            envelope: envelope
        )
    }

    func stop(controlURL: URL) async throws {
        let envelope = Self.buildSOAPEnvelope(
            serviceType: Self.avTransportService,
            action: "Stop",
            arguments: [
                ("InstanceID", "0"),
            ]
        )
        _ = try await sendSOAPRequest(
            controlURL: controlURL,
            serviceType: Self.avTransportService,
            action: "Stop",
            envelope: envelope
        )
    }

    func seek(controlURL: URL, to seconds: TimeInterval) async throws {
        let envelope = Self.buildSOAPEnvelope(
            serviceType: Self.avTransportService,
            action: "Seek",
            arguments: [
                ("InstanceID", "0"),
                ("Unit", "REL_TIME"),
                ("Target", Self.formatRelTime(seconds)),
            ]
        )
        _ = try await sendSOAPRequest(
            controlURL: controlURL,
            serviceType: Self.avTransportService,
            action: "Seek",
            envelope: envelope
        )
    }

    func getPositionInfo(controlURL: URL) async throws -> DLNAPositionInfo {
        let envelope = Self.buildSOAPEnvelope(
            serviceType: Self.avTransportService,
            action: "GetPositionInfo",
            arguments: [
                ("InstanceID", "0"),
            ]
        )
        let data = try await sendSOAPRequest(
            controlURL: controlURL,
            serviceType: Self.avTransportService,
            action: "GetPositionInfo",
            envelope: envelope
        )
        guard let info = Self.parsePositionInfo(from: data) else {
            throw DLNASOAPError.invalidResponse
        }
        return info
    }

    func getTransportInfo(controlURL: URL) async throws -> DLNATransportState {
        let envelope = Self.buildSOAPEnvelope(
            serviceType: Self.avTransportService,
            action: "GetTransportInfo",
            arguments: [
                ("InstanceID", "0"),
            ]
        )
        let data = try await sendSOAPRequest(
            controlURL: controlURL,
            serviceType: Self.avTransportService,
            action: "GetTransportInfo",
            envelope: envelope
        )
        return Self.parseTransportState(from: data)
    }

    // MARK: - RenderingControl:1 Actions

    func getVolume(controlURL: URL) async throws -> Int {
        let envelope = Self.buildSOAPEnvelope(
            serviceType: Self.renderingControlService,
            action: "GetVolume",
            arguments: [
                ("InstanceID", "0"),
                ("Channel", "Master"),
            ]
        )
        let data = try await sendSOAPRequest(
            controlURL: controlURL,
            serviceType: Self.renderingControlService,
            action: "GetVolume",
            envelope: envelope
        )
        guard let volume = Self.parseVolume(from: data) else {
            throw DLNASOAPError.invalidResponse
        }
        return volume
    }

    func setVolume(controlURL: URL, volume: Int) async throws {
        let clamped = min(max(volume, 0), 100)
        let envelope = Self.buildSOAPEnvelope(
            serviceType: Self.renderingControlService,
            action: "SetVolume",
            arguments: [
                ("InstanceID", "0"),
                ("Channel", "Master"),
                ("DesiredVolume", String(clamped)),
            ]
        )
        _ = try await sendSOAPRequest(
            controlURL: controlURL,
            serviceType: Self.renderingControlService,
            action: "SetVolume",
            envelope: envelope
        )
    }

    // MARK: - HTTP Transport

    private func sendSOAPRequest(
        controlURL: URL,
        serviceType: String,
        action: String,
        envelope: String
    ) async throws -> Data {
        var request = URLRequest(url: controlURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 6.0
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.soapActionHeader(serviceType: serviceType, action: action), forHTTPHeaderField: "SOAPACTION")
        request.setValue("close", forHTTPHeaderField: "Connection")
        request.httpBody = Data(envelope.utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw DLNASOAPError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw DLNASOAPError.invalidResponse
        }

        if !(200...299).contains(http.statusCode) {
            if let fault = Self.parseSOAPFault(from: data) {
                throw DLNASOAPError.soapFault(code: fault.code, description: fault.description)
            }
            let body = String(data: data.prefix(512), encoding: .utf8) ?? ""
            throw DLNASOAPError.httpError(statusCode: http.statusCode, body: body)
        }

        return data
    }
}

// MARK: - SOAP Response XML Parser

private final class SOAPResponseXMLParserDelegate: NSObject, XMLParserDelegate {
    var values: [String: String] = [:]
    private var currentElement = ""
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
        currentElement = Self.localName(elementName)
        currentText = ""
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
        if name == currentElement {
            let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, values[name] == nil || !trimmed.isEmpty {
                values[name] = trimmed
            }
        }
        currentElement = ""
        currentText = ""
    }
}
