import Foundation
import Network
import Testing
import os
@testable import SwiftPili

@Suite("Casting & Favorites Enrichment")
struct CastingAndFavoritesEnrichmentTests {

    // MARK: - DLNA SSDP Discovery & Deduplication

    @Test("SSDP M-SEARCH request includes required UPnP headers and clamps MX")
    func ssdpMSearchMessageFormat() {
        let message = DLNADeviceDiscovery.buildMSearchMessage(
            searchTarget: DLNADeviceDiscovery.avTransportTarget,
            mx: 10
        )
        #expect(message.hasPrefix("M-SEARCH * HTTP/1.1\r\n"))
        #expect(message.contains("HOST: 239.255.255.250:1900\r\n"))
        #expect(message.contains("MAN: \"ssdp:discover\"\r\n"))
        #expect(message.contains("MX: 5\r\n"))
        #expect(message.contains("ST: urn:schemas-upnp-org:service:AVTransport:1\r\n"))
        #expect(message.hasSuffix("\r\n\r\n"))

        let minMXMessage = DLNADeviceDiscovery.buildMSearchMessage(
            searchTarget: DLNADeviceDiscovery.mediaRendererTarget,
            mx: 0
        )
        #expect(minMXMessage.contains("MX: 1\r\n"))
    }

    @Test("SSDP HTTP-U response parser extracts case-insensitive headers and ignores byebye/non-HTTP")
    func ssdpResponseParsing() {
        let validResponse = [
            "HTTP/1.1 200 OK",
            "CACHE-CONTROL: max-age=1800",
            "Location: http://192.168.1.42:49152/description.xml",
            "ST: urn:schemas-upnp-org:service:AVTransport:1",
            "USN: uuid:tv-living-room::urn:schemas-upnp-org:service:AVTransport:1",
            "SERVER: Linux/5.10 UPnP/1.1 MiniDLNA/1.3",
            "",
            "",
        ].joined(separator: "\r\n")

        let parsed = DLNADeviceDiscovery.parseSSDPResponse(validResponse)
        #expect(parsed != nil)
        #expect(parsed?.location.absoluteString == "http://192.168.1.42:49152/description.xml")
        #expect(parsed?.usn == "uuid:tv-living-room::urn:schemas-upnp-org:service:AVTransport:1")
        #expect(parsed?.searchTarget == "urn:schemas-upnp-org:service:AVTransport:1")
        #expect(parsed?.server == "Linux/5.10 UPnP/1.1 MiniDLNA/1.3")

        let notifyAlive = [
            "NOTIFY * HTTP/1.1",
            "HOST: 239.255.255.250:1900",
            "LOCATION: http://192.168.1.55:8200/rootDesc.xml",
            "NT: urn:schemas-upnp-org:device:MediaRenderer:1",
            "NTS: ssdp:alive",
            "",
        ].joined(separator: "\r\n")
        let parsedNotify = DLNADeviceDiscovery.parseSSDPResponse(notifyAlive)
        #expect(parsedNotify?.location.absoluteString == "http://192.168.1.55:8200/rootDesc.xml")
        #expect(parsedNotify?.searchTarget == "urn:schemas-upnp-org:device:MediaRenderer:1")

        let notifyByeBye = [
            "NOTIFY * HTTP/1.1",
            "LOCATION: http://192.168.1.55:8200/rootDesc.xml",
            "NTS: ssdp:byebye",
            "",
        ].joined(separator: "\r\n")
        #expect(DLNADeviceDiscovery.parseSSDPResponse(notifyByeBye) == nil)

        let invalidMethod = "M-SEARCH * HTTP/1.1\r\nLOCATION: http://192.168.1.55:8200/root.xml\r\n"
        #expect(DLNADeviceDiscovery.parseSSDPResponse(invalidMethod) == nil)

        let badScheme = "HTTP/1.1 200 OK\r\nLOCATION: ftp://192.168.1.55/root.xml\r\n"
        #expect(DLNADeviceDiscovery.parseSSDPResponse(badScheme) == nil)
    }

    @Test("SSDP response deduplication preserves first occurrence per location URL")
    func ssdpResponseDeduplication() throws {
        let locA = try #require(URL(string: "http://192.168.1.10:49152/desc.xml"))
        let locB = try #require(URL(string: "http://192.168.1.20:8080/upnp/desc.xml"))
        let responses = [
            SSDPResponse(location: locA, usn: "uuid:a::1", searchTarget: "st1", server: "s1"),
            SSDPResponse(location: locA, usn: "uuid:a::2", searchTarget: "st2", server: "s1"),
            SSDPResponse(location: locB, usn: "uuid:b::1", searchTarget: "st1", server: "s2"),
            SSDPResponse(location: locB, usn: "uuid:b::2", searchTarget: "st2", server: "s2"),
        ]

        let deduped = DLNADeviceDiscovery.deduplicateResponses(responses)
        #expect(deduped.count == 2)
        #expect(deduped[0].location == locA)
        #expect(deduped[0].usn == "uuid:a::1")
        #expect(deduped[1].location == locB)
        #expect(deduped[1].usn == "uuid:b::1")
    }

    // MARK: - UPnP Device XML & Relative controlURL Resolution

    @Test("resolveControlURL handles absolute, root-relative, directory-relative, and URLBase paths")
    func resolveControlURLVariants() throws {
        let location = try #require(URL(string: "http://192.168.1.42:49152/upnp/device/desc.xml"))

        let absolute = DLNADeviceDiscovery.resolveControlURL(
            "http://192.168.1.99:9000/ctl/AVTransport",
            urlBase: nil,
            locationURL: location
        )
        #expect(absolute?.absoluteString == "http://192.168.1.99:9000/ctl/AVTransport")

        let rootRelative = DLNADeviceDiscovery.resolveControlURL(
            "/upnp/control/AVTransport1",
            urlBase: nil,
            locationURL: location
        )
        #expect(rootRelative?.absoluteString == "http://192.168.1.42:49152/upnp/control/AVTransport1")

        let dirRelative = DLNADeviceDiscovery.resolveControlURL(
            "control/AVTransport",
            urlBase: nil,
            locationURL: location
        )
        #expect(dirRelative?.absoluteString == "http://192.168.1.42:49152/upnp/device/control/AVTransport")

        let withURLBase = DLNADeviceDiscovery.resolveControlURL(
            "AVTransport/control",
            urlBase: "http://192.168.1.42:8200/base/",
            locationURL: location
        )
        #expect(withURLBase?.absoluteString == "http://192.168.1.42:8200/base/AVTransport/control")

        let urlBaseWithoutTrailingPath = DLNADeviceDiscovery.resolveControlURL(
            "ctl/AVTransport",
            urlBase: "http://192.168.1.42:8200",
            locationURL: location
        )
        #expect(urlBaseWithoutTrailingPath?.absoluteString == "http://192.168.1.42:8200/ctl/AVTransport")

        #expect(DLNADeviceDiscovery.resolveControlURL("   ", urlBase: nil, locationURL: location) == nil)
    }

    @Test("UPnP Device XML parser extracts friendlyName, metadata, and relative AVTransport/RenderingControl URLs")
    func upnpDeviceDescriptionParsing() throws {
        let location = try #require(URL(string: "http://192.168.1.88:49152/xml/device_description.xml"))
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <root xmlns="urn:schemas-upnp-org:device-1-0">
          <URLBase>http://192.168.1.88:49152/dlna/</URLBase>
          <device>
            <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
            <friendlyName>Living Room OLED TV</friendlyName>
            <manufacturer>Sony</manufacturer>
            <modelName>BRAVIA XR</modelName>
            <UDN>uuid:550e8400-e29b-41d4-a716-446655440000</UDN>
            <serviceList>
              <service>
                <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
                <controlURL>control/AVTransport1</controlURL>
              </service>
              <service>
                <serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
                <controlURL>/upnp/control/RenderingControl1</controlURL>
              </service>
            </serviceList>
          </device>
        </root>
        """

        let device = try #require(
            DLNADeviceDiscovery.parseDeviceDescription(
                xmlData: Data(xml.utf8),
                locationURL: location
            )
        )
        #expect(device.id == "uuid:550e8400-e29b-41d4-a716-446655440000")
        #expect(device.friendlyName == "Living Room OLED TV")
        #expect(device.manufacturer == "Sony")
        #expect(device.modelName == "BRAVIA XR")
        #expect(device.locationURL == location)
        #expect(device.avTransportControlURL.absoluteString == "http://192.168.1.88:49152/dlna/control/AVTransport1")
        #expect(device.renderingControlURL?.absoluteString == "http://192.168.1.88:49152/upnp/control/RenderingControl1")
    }

    @Test("UPnP Device XML without AVTransport service returns nil")
    func upnpDeviceWithoutAVTransportIsIgnored() throws {
        let location = try #require(URL(string: "http://192.168.1.1:5000/rootDesc.xml"))
        let routerXML = """
        <?xml version="1.0"?>
        <root xmlns="urn:schemas-upnp-org:device-1-0">
          <device>
            <deviceType>urn:schemas-upnp-org:device:InternetGatewayDevice:1</deviceType>
            <friendlyName>Home Router</friendlyName>
            <UDN>uuid:router-1</UDN>
            <serviceList>
              <service>
                <serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType>
                <controlURL>/ctl/IPConn</controlURL>
              </service>
            </serviceList>
          </device>
        </root>
        """
        #expect(
            DLNADeviceDiscovery.parseDeviceDescription(
                xmlData: Data(routerXML.utf8),
                locationURL: location
            ) == nil
        )
    }

    // MARK: - DLNA SOAP 1.1 Envelope, Double Escaping & Response Parsing

    @Test("SetAVTransportURI SOAP envelope double-escapes special XML chars inside DIDL-Lite metadata")
    func soapSetAVTransportURIDoubleEscaping() {
        let title = "Rock & Roll <Live> \"HD\" '2026'"
        let uri = "http://192.168.1.10:54321/cast/abc123.mp4?a=1&b=2"

        let envelope = DLNASOAPClient.buildSetAVTransportURIEnvelope(
            uri: uri,
            title: title,
            mimeType: "video/mp4",
            isLive: false
        )

        // Envelope structure & action header
        #expect(envelope.contains("<u:SetAVTransportURI xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:1\">"))
        #expect(envelope.contains("<InstanceID>0</InstanceID>"))
        #expect(
            DLNASOAPClient.soapActionHeader(
                serviceType: DLNASOAPClient.avTransportService,
                action: "SetAVTransportURI"
            ) == "\"urn:schemas-upnp-org:service:AVTransport:1#SetAVTransportURI\""
        )

        // CurrentURI is single-escaped once for SOAP XML
        #expect(envelope.contains("<CurrentURI>http://192.168.1.10:54321/cast/abc123.mp4?a=1&amp;b=2</CurrentURI>"))

        // CurrentURIMetaData contains escaped DIDL-Lite tags AND double-escaped title/uri chars
        #expect(envelope.contains("&lt;DIDL-Lite"))
        #expect(envelope.contains("&lt;dc:title&gt;Rock &amp;amp; Roll &amp;lt;Live&amp;gt; &amp;quot;HD&amp;quot; &amp;apos;2026&amp;apos;&lt;/dc:title&gt;"))
        #expect(envelope.contains("http://192.168.1.10:54321/cast/abc123.mp4?a=1&amp;amp;b=2&lt;/res&gt;"))

        // Verify the entire SOAP envelope is valid XML and unescaping CurrentURIMetaData yields valid DIDL-Lite XML
        let outerValues = DLNASOAPClient.parseSOAPValues(from: Data(envelope.utf8))
        #expect(outerValues["CurrentURI"] == uri)
        let innerDIDL = outerValues["CurrentURIMetaData"] ?? ""
        #expect(innerDIDL.contains("<dc:title>Rock &amp; Roll &lt;Live&gt; &quot;HD&quot; &apos;2026&apos;</dc:title>"))
        let innerValues = DLNASOAPClient.parseSOAPValues(from: Data(innerDIDL.utf8))
        #expect(innerValues["title"] == title)
        #expect(innerValues["res"] == uri)
    }

    @Test("DLNA REL_TIME formatting and GetPositionInfo HH:MM:SS parsing handle edge cases")
    func soapRelTimeAndPositionInfoParsing() throws {
        #expect(DLNASOAPClient.formatRelTime(0) == "00:00:00")
        #expect(DLNASOAPClient.formatRelTime(-12) == "00:00:00")
        #expect(DLNASOAPClient.formatRelTime(65.9) == "00:01:05")
        #expect(DLNASOAPClient.formatRelTime(3661) == "01:01:01")

        #expect(DLNASOAPClient.parseRelTime("01:23:45") == 5025)
        #expect(DLNASOAPClient.parseRelTime("00:02:15.5") == 135.5)
        #expect(DLNASOAPClient.parseRelTime("05:30") == 330)
        #expect(DLNASOAPClient.parseRelTime("NOT_IMPLEMENTED") == nil)
        #expect(DLNASOAPClient.parseRelTime("-00:01:00") == nil)
        #expect(DLNASOAPClient.parseRelTime("") == nil)

        let positionXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
          <s:Body>
            <u:GetPositionInfoResponse xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
              <Track>1</Track>
              <TrackDuration>00:12:34</TrackDuration>
              <TrackURI>http://192.168.1.10:54321/cast/token.mp4</TrackURI>
              <RelTime>00:04:05</RelTime>
            </u:GetPositionInfoResponse>
          </s:Body>
        </s:Envelope>
        """
        let info = try #require(DLNASOAPClient.parsePositionInfo(from: Data(positionXML.utf8)))
        #expect(info.trackDuration == 754)
        #expect(info.relTime == 245)
        #expect(info.trackURI == "http://192.168.1.10:54321/cast/token.mp4")

        let transportXML = """
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
          <s:Body>
            <u:GetTransportInfoResponse xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">
              <CurrentTransportState>PAUSED_PLAYBACK</CurrentTransportState>
            </u:GetTransportInfoResponse>
          </s:Body>
        </s:Envelope>
        """
        #expect(DLNASOAPClient.parseTransportState(from: Data(transportXML.utf8)) == .paused)

        let volumeXML = """
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
          <s:Body>
            <u:GetVolumeResponse xmlns:u="urn:schemas-upnp-org:service:RenderingControl:1">
              <CurrentVolume>125</CurrentVolume>
            </u:GetVolumeResponse>
          </s:Body>
        </s:Envelope>
        """
        #expect(DLNASOAPClient.parseVolume(from: Data(volumeXML.utf8)) == 100)

        let faultXML = """
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
          <s:Body>
            <s:Fault>
              <detail>
                <UPnPError xmlns="urn:schemas-upnp-org:control-1-0">
                  <errorCode>716</errorCode>
                  <errorDescription>Resource not found</errorDescription>
                </UPnPError>
              </detail>
            </s:Fault>
          </s:Body>
        </s:Envelope>
        """
        let fault = DLNASOAPClient.parseSOAPFault(from: Data(faultXML.utf8))
        #expect(fault?.code == "716")
        #expect(fault?.description == "Resource not found")
    }

    // MARK: - Local LAN Stream Proxy URL Generation & Token Validation

    @Test("Local LAN stream proxy URL generation, path token extraction, and constant-time validation")
    func castProxyURLAndTokenValidation() throws {
        let token1 = CastLocalStreamProxy.generateToken()
        let token2 = CastLocalStreamProxy.generateToken()
        #expect(token1.count == 32)
        #expect(token1 != token2)

        let proxyURL = try #require(
            CastLocalStreamProxy.makeProxyURL(
                host: "192.168.1.25",
                port: 49812,
                token: token1,
                fileExtension: ".MP4"
            )
        )
        #expect(proxyURL.absoluteString == "http://192.168.1.25:49812/cast/\(token1).mp4")

        #expect(CastLocalStreamProxy.makeProxyURL(host: "", port: 8080, token: token1) == nil)
        #expect(CastLocalStreamProxy.makeProxyURL(host: "192.168.1.25", port: 0, token: token1) == nil)
        #expect(CastLocalStreamProxy.makeProxyURL(host: "192.168.1.25", port: 8080, token: " ") == nil)

        // Path token extraction
        #expect(CastLocalStreamProxy.extractToken(fromRequestPath: "/cast/\(token1).mp4") == token1)
        #expect(CastLocalStreamProxy.extractToken(fromRequestPath: "/cast/\(token1).m3u8?dlna=1") == token1)
        #expect(CastLocalStreamProxy.extractToken(fromRequestPath: "/cast/\(token1)") == token1)
        #expect(CastLocalStreamProxy.extractToken(fromRequestPath: "/other/\(token1).mp4") == nil)
        #expect(CastLocalStreamProxy.extractToken(fromRequestPath: "/cast/../secret.mp4") == nil)
        #expect(CastLocalStreamProxy.extractToken(fromRequestPath: "/cast/sub/\(token1).mp4") == nil)
        #expect(CastLocalStreamProxy.extractToken(fromRequestPath: "/cast/.mp4") == nil)

        // Constant-time token validation
        #expect(CastLocalStreamProxy.isValidToken(token1, activeToken: token1) == true)
        #expect(CastLocalStreamProxy.isValidToken(token2, activeToken: token1) == false)
        #expect(CastLocalStreamProxy.isValidToken(nil, activeToken: token1) == false)
        #expect(CastLocalStreamProxy.isValidToken(token1, activeToken: nil) == false)
        #expect(CastLocalStreamProxy.isValidToken("", activeToken: "") == false)

        // HTTP Range request head parsing & response head formatting
        let rawRequest = [
            "GET /cast/\(token1).mp4 HTTP/1.1",
            "Host: 192.168.1.25:49812",
            "Range: bytes=0-65535",
            "User-Agent: DLNA-TV/1.0",
            "",
            "",
        ].joined(separator: "\r\n")
        let parsedRequest = try #require(CastLocalStreamProxy.parseHTTPRequestHead(rawRequest))
        #expect(parsedRequest.method == "GET")
        #expect(parsedRequest.path == "/cast/\(token1).mp4")
        #expect(parsedRequest.rangeHeader == "bytes=0-65535")

        let headData = CastLocalStreamProxy.formatHTTPResponseHead(
            statusCode: 206,
            contentType: "video/mp4",
            contentLength: 65536,
            contentRange: "bytes 0-65535/1048576",
            acceptRanges: nil
        )
        let headText = String(decoding: headData, as: UTF8.self)
        #expect(headText.hasPrefix("HTTP/1.1 206 "))
        #expect(headText.contains("Content-Type: video/mp4\r\n"))
        #expect(headText.contains("Content-Length: 65536\r\n"))
        #expect(headText.contains("Content-Range: bytes 0-65535/1048576\r\n"))
        #expect(headText.contains("Accept-Ranges: bytes\r\n"))
        #expect(headText.hasSuffix("\r\n\r\n"))
    }

    @Test("PlayerCastState reports active status and device name accurately")
    func playerCastStateProperties() throws {
        let url = try #require(URL(string: "http://192.168.1.50:49152/ctl"))
        let device = DLNADevice(
            id: "uuid:1",
            friendlyName: "Bedroom Projector",
            modelName: nil,
            manufacturer: nil,
            locationURL: url,
            avTransportControlURL: url,
            renderingControlURL: nil
        )

        #expect(PlayerCastState.idle.isActive == false)
        #expect(PlayerCastState.idle.activeDeviceName == nil)
        #expect(PlayerCastState.failed(message: "timeout").isActive == false)
        #expect(PlayerCastState.failed(message: "timeout").activeDeviceName == nil)
        #expect(PlayerCastState.connecting(deviceName: "TV").isActive == true)
        #expect(PlayerCastState.connecting(deviceName: "TV").activeDeviceName == "TV")
        #expect(PlayerCastState.castingDLNA(device: device).isActive == true)
        #expect(PlayerCastState.castingDLNA(device: device).activeDeviceName == "Bedroom Projector")
        #expect(PlayerCastState.castingAirPlay(routeName: "Apple TV").isActive == true)
        #expect(PlayerCastState.castingAirPlay(routeName: "Apple TV").activeDeviceName == "Apple TV")
    }

    // MARK: - Cast Proxy Pure ASCII HTTP Head, Multi-Route, Sub-Range & Live HLS Rewriting

    @Test("CastLocalStreamProxy HTTP status lines and response heads are strictly pure ASCII")
    func castProxyResponseHeadPureASCII() throws {
        let cases: [(Int, String)] = [
            (200, "HTTP/1.1 200 OK\r\n"),
            (206, "HTTP/1.1 206 Partial Content\r\n"),
            (400, "HTTP/1.1 400 Bad Request\r\n"),
            (403, "HTTP/1.1 403 Forbidden\r\n"),
            (404, "HTTP/1.1 404 Not Found\r\n"),
            (405, "HTTP/1.1 405 Method Not Allowed\r\n"),
            (416, "HTTP/1.1 416 Range Not Satisfiable\r\n"),
            (502, "HTTP/1.1 502 Bad Gateway\r\n"),
        ]

        for (code, expectedPrefix) in cases {
            let headData = CastLocalStreamProxy.formatHTTPResponseHead(
                statusCode: code,
                contentType: "video/mp4",
                contentLength: 1024,
                contentRange: code == 206 ? "bytes 0-1023/4096" : nil,
                acceptRanges: "bytes"
            )
            // Every byte in HTTP/1.1 status line & headers must be 7-bit ASCII (< 0x80)
            #expect(headData.allSatisfy { $0 < 0x80 })
            let text = try #require(String(data: headData, encoding: .ascii))
            #expect(text.hasPrefix(expectedPrefix))
            #expect(text.hasSuffix("\r\n\r\n"))
        }

        // Content-Range total length extraction for HEAD -> GET Range: bytes=0-0 probing
        #expect(CastLocalStreamProxy.parseContentRangeTotalLength("bytes 0-0/123456789") == 123_456_789)
        #expect(CastLocalStreamProxy.parseContentRangeTotalLength("bytes 0-65535/65536") == 65_536)
        #expect(CastLocalStreamProxy.parseContentRangeTotalLength("bytes 0-0/*") == nil)
        #expect(CastLocalStreamProxy.parseContentRangeTotalLength(nil) == nil)
    }

    @Test("CastLocalStreamProxy parses session HLS/segment/live routes and maps segment sub-ranges")
    func castProxyRouteParsingAndSubRangeMapping() throws {
        let token = "0123456789abcdef0123456789abcdef"

        #expect(CastLocalStreamProxy.parseRoute(fromRequestPath: "/cast/\(token).mp4")?.route == .singleFile)
        #expect(CastLocalStreamProxy.parseRoute(fromRequestPath: "/cast/\(token)/stream.mp4")?.route == .singleFile)
        #expect(CastLocalStreamProxy.parseRoute(fromRequestPath: "/cast/\(token)/live.flv")?.route == .singleFile)
        #expect(CastLocalStreamProxy.parseRoute(fromRequestPath: "/cast/\(token)/master.m3u8")?.route == .hlsMaster)
        #expect(CastLocalStreamProxy.parseRoute(fromRequestPath: "/cast/\(token)/video.m3u8")?.route == .hlsVideoPlaylist)
        #expect(CastLocalStreamProxy.parseRoute(fromRequestPath: "/cast/\(token)/audio.m3u8")?.route == .hlsAudioPlaylist)
        #expect(CastLocalStreamProxy.parseRoute(fromRequestPath: "/cast/\(token)/video-init.mp4")?.route == .hlsVideoInit)
        #expect(CastLocalStreamProxy.parseRoute(fromRequestPath: "/cast/\(token)/audio-init.mp4")?.route == .hlsAudioInit)
        #expect(CastLocalStreamProxy.parseRoute(fromRequestPath: "/cast/\(token)/vseg/1024-65535.m4s")?.route == .hlsVideoSegment(start: 1024, end: 65535))
        #expect(CastLocalStreamProxy.parseRoute(fromRequestPath: "/cast/\(token)/aseg/512-4095.m4s")?.route == .hlsAudioSegment(start: 512, end: 4095))
        #expect(CastLocalStreamProxy.parseRoute(fromRequestPath: "/cast/\(token)/live.m3u8")?.route == .liveHLSManifest)

        let encoded = CastLocalStreamProxy.base64URLEncode("https://live.example.com/seg01.ts?token=abc")
        #expect(
            CastLocalStreamProxy.parseRoute(fromRequestPath: "/cast/\(token)/live-proxy?u=\(encoded)&m=0")?.route
                == .liveHLSProxy(encodedURL: encoded, isManifest: false)
        )
        #expect(CastLocalStreamProxy.base64URLDecode(encoded) == "https://live.example.com/seg01.ts?token=abc")

        // Reject invalid / traversal routes
        #expect(CastLocalStreamProxy.parseRoute(fromRequestPath: "/cast/\(token)/../secret.m3u8") == nil)
        #expect(CastLocalStreamProxy.parseRoute(fromRequestPath: "/cast/\(token)/vseg/500-100.m4s") == nil)
        #expect(CastLocalStreamProxy.parseRoute(fromRequestPath: "/cast/\(token)/unknown.bin") == nil)

        // Segment sub-range mapping (segment 1000...1999, length 1000)
        let full = CastLocalStreamProxy.resolveSegmentSubRange(
            clientRangeHeader: nil,
            segmentStart: 1000,
            segmentEnd: 1999
        )
        #expect(
            full == .valid(.init(
                upstreamStart: 1000,
                upstreamEnd: 1999,
                contentLength: 1000,
                isPartial: false,
                clientContentRange: nil
            ))
        )

        let partial = CastLocalStreamProxy.resolveSegmentSubRange(
            clientRangeHeader: "bytes=100-299",
            segmentStart: 1000,
            segmentEnd: 1999
        )
        #expect(
            partial == .valid(.init(
                upstreamStart: 1100,
                upstreamEnd: 1299,
                contentLength: 200,
                isPartial: true,
                clientContentRange: "bytes 100-299/1000"
            ))
        )

        let suffix = CastLocalStreamProxy.resolveSegmentSubRange(
            clientRangeHeader: "bytes=-100",
            segmentStart: 1000,
            segmentEnd: 1999
        )
        #expect(
            suffix == .valid(.init(
                upstreamStart: 1900,
                upstreamEnd: 1999,
                contentLength: 100,
                isPartial: true,
                clientContentRange: "bytes 900-999/1000"
            ))
        )

        let unsatisfiable = CastLocalStreamProxy.resolveSegmentSubRange(
            clientRangeHeader: "bytes=1500-1800",
            segmentStart: 1000,
            segmentEnd: 1999
        )
        #expect(unsatisfiable == .unsatisfiable(totalLength: 1000))

        // Live HLS manifest rewriting
        let manifestURL = try #require(URL(string: "https://cdn.example.com/live/index.m3u8?auth=1"))
        let proxyBase = "http://192.168.1.25:55555/cast/\(token)"
        let liveManifest = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-MAP:URI="init.m4s?sig=x"
        #EXTINF:2.0,
        chunk_001.m4s?sig=y
        """
        let rewritten = CastLocalStreamProxy.rewriteLiveHLSManifest(
            liveManifest,
            manifestURL: manifestURL,
            proxyBaseURL: proxyBase
        )
        let expectedInit = CastLocalStreamProxy.base64URLEncode("https://cdn.example.com/live/init.m4s?sig=x")
        let expectedChunk = CastLocalStreamProxy.base64URLEncode("https://cdn.example.com/live/chunk_001.m4s?sig=y")
        #expect(rewritten.contains("#EXT-X-MAP:URI=\"\(proxyBase)/live-proxy?u=\(expectedInit)&m=0\""))
        #expect(rewritten.contains("\(proxyBase)/live-proxy?u=\(expectedChunk)&m=0"))
    }

    // MARK: - DASH HEVC hev1 -> hvc1 Patcher & HLS v7 Playlist Generation

    private static func makeMP4Box(type: String, payload: Data) -> Data {
        var box = Data()
        var sizeBE = UInt32(8 + payload.count).bigEndian
        box.append(Data(bytes: &sizeBE, count: 4))
        box.append(contentsOf: type.utf8.prefix(4))
        box.append(payload)
        return box
    }

    @Test("patchHEVCSampleEntryToHVC1IfNeeded rewrites hev1 to hvc1 inside moov/trak/mdia/minf/stbl/stsd without corrupting other bytes")
    func hevcSampleEntryBoxPatching() {
        let ftyp = Self.makeMP4Box(type: "ftyp", payload: Data("isom\0\0\0\0hev1".utf8))
        let hev1EntryPayload = Data([0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0xDE, 0xAD, 0xBE, 0xEF])
        let hev1Entry = Self.makeMP4Box(type: "hev1", payload: hev1EntryPayload)

        var stsdPayload = Data([0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01]) // version/flags + entry_count = 1
        stsdPayload.append(hev1Entry)
        let stsd = Self.makeMP4Box(type: "stsd", payload: stsdPayload)
        let stbl = Self.makeMP4Box(type: "stbl", payload: stsd)
        let minf = Self.makeMP4Box(type: "minf", payload: stbl)
        let mdia = Self.makeMP4Box(type: "mdia", payload: minf)
        let trak = Self.makeMP4Box(type: "trak", payload: mdia)
        let udta = Self.makeMP4Box(type: "udta", payload: Data("hev1-marker".utf8))
        var moovPayload = Data()
        moovPayload.append(trak)
        moovPayload.append(udta)
        let moov = Self.makeMP4Box(type: "moov", payload: moovPayload)

        var initSegment = Data()
        initSegment.append(ftyp)
        initSegment.append(moov)

        let patched = CastStreamResolver.patchHEVCSampleEntryToHVC1IfNeeded(initSegment)
        #expect(patched.count == initSegment.count)
        #expect(patched != initSegment)

        // Count byte differences: strictly the 4-byte FourCC inside stsd's hev1 entry ("hev1" -> "hvc1": 2 differing bytes 'e'->'v', 'v'->'c')
        let diffOffsets = zip(initSegment.indices, patched.indices).compactMap { lhsIdx, rhsIdx -> Int? in
            initSegment[lhsIdx] == patched[rhsIdx] ? nil : lhsIdx
        }
        #expect(diffOffsets.count == 2)
        let fourCCOffset = diffOffsets[0] - 1
        #expect(String(decoding: initSegment[fourCCOffset..<(fourCCOffset + 4)], as: UTF8.self) == "hev1")
        #expect(String(decoding: patched[fourCCOffset..<(fourCCOffset + 4)], as: UTF8.self) == "hvc1")

        // Verify ftyp and udta payloads containing "hev1" were untouched
        #expect(patched.prefix(ftyp.count) == ftyp)
        #expect(patched.suffix(udta.count) == udta)

        // Idempotent when called a second time
        #expect(CastStreamResolver.patchHEVCSampleEntryToHVC1IfNeeded(patched) == patched)

        // Codec string normalization
        #expect(CastStreamResolver.normalizeHLSCodecString("hev1.1.6.L120.90") == "hvc1.1.6.L120.90")
        #expect(CastStreamResolver.normalizeHLSCodecString("hev1") == "hvc1")
        #expect(CastStreamResolver.normalizeHLSCodecString("hvc1.1.6.L120.90") == "hvc1.1.6.L120.90")
        #expect(CastStreamResolver.normalizeHLSCodecString("avc1.640028") == "avc1.640028")
    }

    @Test("HLS v7 master and media playlists emit independent segments, hvc1 codecs, and discrete m4s routes without BYTERANGE")
    func hlsV7PlaylistGeneration() {
        let baseURL = "http://192.168.1.25:55555/cast/abcdef0123456789"
        let master = CastStreamResolver.buildHLSMasterPlaylist(
            baseURL: baseURL,
            bandwidth: 8_500_000,
            videoCodec: "hev1.1.6.L120.90",
            audioCodec: "mp4a.40.2",
            hasAudio: true
        )
        #expect(master.contains("#EXTM3U\n"))
        #expect(master.contains("#EXT-X-VERSION:7\n"))
        #expect(master.contains("#EXT-X-INDEPENDENT-SEGMENTS\n"))
        #expect(master.contains("#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Default\",DEFAULT=YES,AUTOSELECT=YES,URI=\"\(baseURL)/audio.m3u8\"\n"))
        #expect(master.contains("BANDWIDTH=8500000"))
        #expect(master.contains("CODECS=\"hvc1.1.6.L120.90,mp4a.40.2\""))
        #expect(master.contains("AUDIO=\"audio\""))
        #expect(master.contains("\(baseURL)/video.m3u8\n"))

        let segments = [
            PathAFMP4.SidxEntry(offset: 1200, size: 50_000, durationSeconds: 4.004),
            PathAFMP4.SidxEntry(offset: 51_200, size: 62_000, durationSeconds: 5.5),
        ]
        let videoPlaylist = CastStreamResolver.buildHLSMediaPlaylist(
            baseURL: baseURL,
            initFileName: "video-init.mp4",
            segmentPrefix: "vseg",
            segments: segments
        )
        #expect(videoPlaylist.contains("#EXTM3U\n"))
        #expect(videoPlaylist.contains("#EXT-X-VERSION:7\n"))
        #expect(videoPlaylist.contains("#EXT-X-TARGETDURATION:6\n"))
        #expect(videoPlaylist.contains("#EXT-X-PLAYLIST-TYPE:VOD\n"))
        #expect(videoPlaylist.contains("#EXT-X-MAP:URI=\"\(baseURL)/video-init.mp4\"\n"))
        #expect(videoPlaylist.contains("#EXTINF:4.004000,\n\(baseURL)/vseg/1200-51199.m4s\n"))
        #expect(videoPlaylist.contains("#EXTINF:5.500000,\n\(baseURL)/vseg/51200-113199.m4s\n"))
        #expect(!videoPlaylist.contains("#EXT-X-BYTERANGE"))
        #expect(videoPlaylist.hasSuffix("#EXT-X-ENDLIST\n"))
    }

    @Test("DASH stream selection, DLNA empty metadata retry envelope, quality lifting, and DLNA MP4 fallback policy")
    func dashSelectionAndCastControllerPolicies() throws {
        let streams: [PlayURLResult.DashInfo.DashStream] = [
            .init(id: 120, baseUrl: "https://cdn.example.com/4k-av1.m4s", backupUrl: nil, bandwidth: 9_000_000, codecs: "av01.0.08M.08", mimeType: "video/mp4"),
            .init(id: 120, baseUrl: "https://cdn.example.com/4k-hevc.m4s", backupUrl: nil, bandwidth: 8_000_000, codecs: "hev1.1.6.L150.90", mimeType: "video/mp4"),
            .init(id: 80, baseUrl: "https://cdn.example.com/1080-hevc.m4s", backupUrl: nil, bandwidth: 3_000_000, codecs: "hev1.1.6.L120.90", mimeType: "video/mp4"),
            .init(id: 80, baseUrl: "https://cdn.example.com/1080-avc.m4s", backupUrl: nil, bandwidth: 2_800_000, codecs: "avc1.640028", mimeType: "video/mp4"),
        ]
        let picked4K = CastStreamResolver.selectDASHVideoStream(from: streams, requestedQuality: 120)
        #expect(picked4K?.codecs.hasPrefix("hev1") == true)

        let picked1080 = CastStreamResolver.selectDASHVideoStream(from: streams, requestedQuality: 80)
        #expect(picked1080?.codecs.hasPrefix("avc1") == true)

        let audios: [PlayURLResult.DashInfo.DashStream] = [
            .init(id: 30251, baseUrl: "https://cdn.example.com/audio-flac.m4s", backupUrl: nil, bandwidth: 1_200_000, codecs: "fLaC", mimeType: "audio/mp4"),
            .init(id: 30280, baseUrl: "https://cdn.example.com/audio-aac-hi.m4s", backupUrl: nil, bandwidth: 192_000, codecs: "mp4a.40.2", mimeType: "audio/mp4"),
            .init(id: 30216, baseUrl: "https://cdn.example.com/audio-aac-lo.m4s", backupUrl: nil, bandwidth: 64_000, codecs: "mp4a.40.2", mimeType: "audio/mp4"),
        ]
        #expect(CastStreamResolver.selectDASHAudioStream(from: audios)?.id == 30280)

        // Empty-metadata SetAVTransportURI retry envelope
        let emptyMetaEnvelope = DLNASOAPClient.buildSetAVTransportURIEnvelope(
            uri: "http://192.168.1.25:55555/cast/tok/master.m3u8",
            metadata: ""
        )
        #expect(emptyMetaEnvelope.contains("<CurrentURIMetaData></CurrentURIMetaData>"))

        // Quality cap lifted beyond 80 (supports 4K=120, 1080P60=116)
        #expect(PlayerCastingController.resolvedPreferredQuality(currentQuality: 120, fallbackPreferredQuality: 80) == 120)
        #expect(PlayerCastingController.resolvedPreferredQuality(currentQuality: 0, fallbackPreferredQuality: 116) == 116)

        // Direct HTTP headers attached only when playbackURL == sourceURL (not proxied)
        let srcURL = try #require(URL(string: "https://upos.example.com/video.mp4"))
        let proxyURL = try #require(URL(string: "http://192.168.1.25:55555/cast/tok/master.m3u8"))
        #expect(PlayerCastingController.shouldAttachDirectHTTPHeaders(playbackURL: proxyURL, sourceURL: srcURL) == false)
        #expect(PlayerCastingController.shouldAttachDirectHTTPHeaders(playbackURL: srcURL, sourceURL: srcURL) == true)

        // Old DLNA TV auto-MP4 fallback heuristic
        #expect(PlayerCastingController.shouldFallbackDLNAToMP4(elapsedSeconds: 3.4, mediaSegmentRequestCount: 0, transportState: .stopped, relTime: 0) == false)
        #expect(PlayerCastingController.shouldFallbackDLNAToMP4(elapsedSeconds: 3.6, mediaSegmentRequestCount: 0, transportState: .stopped, relTime: 0) == true)
        #expect(PlayerCastingController.shouldFallbackDLNAToMP4(elapsedSeconds: 4.0, mediaSegmentRequestCount: 0, transportState: .noMediaPresent, relTime: 0) == true)
        #expect(PlayerCastingController.shouldFallbackDLNAToMP4(elapsedSeconds: 4.0, mediaSegmentRequestCount: 1, transportState: .stopped, relTime: 0) == false)
        #expect(PlayerCastingController.shouldFallbackDLNAToMP4(elapsedSeconds: 4.0, mediaSegmentRequestCount: 0, transportState: .playing, relTime: 0) == false)
        #expect(PlayerCastingController.shouldFallbackDLNAToMP4(elapsedSeconds: 4.0, mediaSegmentRequestCount: 0, transportState: .stopped, relTime: 2.0) == false)
    }

    // MARK: - Favorites Enrichment Models, Pagination & Batch Resource Formatting

    @Test("FavoriteFolder.isCollectedSeason distinguishes season type 21 from regular folder type 11")
    func favoriteFolderCollectedSeasonDetection() throws {
        let seasonJSON = """
        {
          "id": 9001,
          "title": "Swift Concurrency Series",
          "media_count": 42,
          "attr": 0,
          "mid": 12345,
          "type": 21,
          "intro": "Complete series"
        }
        """
        let regularJSON = """
        {
          "id": 9002,
          "title": "Saved Videos",
          "media_count": 10,
          "attr": 1,
          "mid": 12345,
          "type": 11,
          "intro": "My private folder"
        }
        """

        let decoder = JSONDecoder()
        let seasonFolder = try decoder.decode(FavoriteFolderResult.FavoriteFolder.self, from: Data(seasonJSON.utf8))
        let regularFolder = try decoder.decode(FavoriteFolderResult.FavoriteFolder.self, from: Data(regularJSON.utf8))
        let untypedFolder = FavoriteFolderResult.FavoriteFolder(id: 9003, title: "Legacy")

        #expect(seasonFolder.type == 21)
        #expect(seasonFolder.intro == "Complete series")
        #expect(seasonFolder.isCollectedSeason == true)

        #expect(regularFolder.type == 11)
        #expect(regularFolder.intro == "My private folder")
        #expect(regularFolder.isPrivate == true)
        #expect(regularFolder.isCollectedSeason == false)

        #expect(untypedFolder.type == nil)
        #expect(untypedFolder.isCollectedSeason == false)
    }

    @Test("FavoritePartitionCount decodes partition metadata and provides stable Identifiable id")
    func favoritePartitionCountDecoding() throws {
        let json = """
        [
          { "tid": 36, "name": "Knowledge", "count": 18 },
          { "tid": 188, "name": "Tech", "count": 7 }
        ]
        """
        let decoded = try JSONDecoder().decode([FavoritePartitionCount].self, from: Data(json.utf8))
        #expect(decoded.count == 2)
        #expect(decoded[0] == FavoritePartitionCount(tid: 36, name: "Knowledge", count: 18))
        #expect(decoded[0].id == 36)
        #expect(decoded[1].id == 188)
        #expect(decoded[1].name == "Tech")
        #expect(decoded[1].count == 7)
    }

    @Test("Collected season pagination derives hasMore accurately and normalizes missing media type to 2")
    func collectedSeasonPaginationAndNormalization() throws {
        // Explicit has_more wins when present
        #expect(
            UserAPI.resolveCollectedSeasonHasMore(
                explicitHasMore: true,
                mediaCountInPage: 5,
                page: 1,
                pageSize: 20,
                totalMediaCount: 5
            ) == true
        )
        #expect(
            UserAPI.resolveCollectedSeasonHasMore(
                explicitHasMore: false,
                mediaCountInPage: 20,
                page: 1,
                pageSize: 20,
                totalMediaCount: 100
            ) == false
        )

        // Derived when has_more is nil
        #expect(
            UserAPI.resolveCollectedSeasonHasMore(
                explicitHasMore: nil,
                mediaCountInPage: 20,
                page: 1,
                pageSize: 20,
                totalMediaCount: 45
            ) == true
        )
        #expect(
            UserAPI.resolveCollectedSeasonHasMore(
                explicitHasMore: nil,
                mediaCountInPage: 20,
                page: 2,
                pageSize: 20,
                totalMediaCount: 40
            ) == false
        )
        #expect(
            UserAPI.resolveCollectedSeasonHasMore(
                explicitHasMore: nil,
                mediaCountInPage: 5,
                page: 3,
                pageSize: 20,
                totalMediaCount: 45
            ) == false
        )

        // Full payload decode & normalization
        let payloadJSON = """
        {
          "info": {
            "id": 7788,
            "title": "Season Alpha",
            "media_count": 25,
            "upper": { "mid": 6655, "name": "Author", "face": "" }
          },
          "medias": [
            { "id": 10001, "title": "Episode 1", "bvid": "BV1xx411c7mD" },
            { "id": 10002, "title": "Episode 2", "bvid": "BV1xx411c7mE" }
          ]
        }
        """
        let payload = try JSONDecoder().decode(
            UserAPI.CollectedSeasonContentPayload.self,
            from: Data(payloadJSON.utf8)
        )
        let normalizedPage1 = payload.normalized(pn: 1, ps: 2)
        #expect(normalizedPage1.info?.id == 7788)
        #expect(normalizedPage1.info?.mid == 6655)
        #expect(normalizedPage1.info?.mediaCount == 25)
        #expect(normalizedPage1.medias?.count == 2)
        #expect(normalizedPage1.medias?[0].type == 2)
        #expect(normalizedPage1.hasMore == true)

        let normalizedFinalPage = payload.normalized(pn: 13, ps: 2)
        #expect(normalizedFinalPage.hasMore == false)
    }

    @Test("Batch favorite resource formatter emits aid:2 comma-separated pairs and skips non-positive aids")
    func batchFavoriteResourcesFormatting() {
        #expect(UserAPI.formatFavoriteResources(aids: [101, 202, 303]) == "101:2,202:2,303:2")
        #expect(UserAPI.formatFavoriteResources(aids: [42]) == "42:2")
        #expect(UserAPI.formatFavoriteResources(aids: [0, -5, 88, 99]) == "88:2,99:2")
        #expect(UserAPI.formatFavoriteResources(aids: []) == "")
    }

    @Test("Route.favoriteDetail preserves default isSeason false and supports collected season true")
    func favoriteDetailRouteSeasonFlag() {
        let regularRoute = Route.favoriteDetail(123, "Default")
        let seasonRoute = Route.favoriteDetail(456, "Season", isSeason: true)

        if case let .favoriteDetail(id, title, isSeason) = regularRoute {
            #expect(id == 123)
            #expect(title == "Default")
            #expect(isSeason == false)
        } else {
            Issue.record("Expected favoriteDetail route")
        }

        if case let .favoriteDetail(id, title, isSeason) = seasonRoute {
            #expect(id == 456)
            #expect(title == "Season")
            #expect(isSeason == true)
        } else {
            Issue.record("Expected favoriteDetail route")
        }
    }

    // MARK: - AirPlay Stability: Multi-Session Proxy Grace Cache & Route State Logic

    private final class LoopbackRangeFixtureServer: @unchecked Sendable {
        private let payload: Data
        private let queue = DispatchQueue(label: "com.swiftpili.tests.loopback-range")
        private var listener: NWListener?

        init(payload: Data) {
            self.payload = payload
        }

        func start() async throws -> UInt16 {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: .any)
            self.listener = listener

            return try await withCheckedThrowingContinuation { continuation in
                let resumed = OSAllocatedUnfairLock(initialState: false)
                listener.stateUpdateHandler = { state in
                    let shouldResume = {
                        resumed.withLock { already -> Bool in
                            guard !already else { return false }
                            already = true
                            return true
                        }
                    }
                    switch state {
                    case .ready:
                        if let port = listener.port?.rawValue, shouldResume() {
                            continuation.resume(returning: port)
                        }
                    case .failed(let error):
                        if shouldResume() {
                            continuation.resume(throwing: error)
                        }
                    case .cancelled:
                        if shouldResume() {
                            continuation.resume(throwing: CancellationError())
                        }
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { [payload, queue] connection in
                    connection.start(queue: queue)
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                        let rawHead = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                        let parsed = CastLocalStreamProxy.parseHTTPRequestHead(rawHead)
                        let total = Int64(payload.count)
                        let slice: Data
                        let statusLine: String
                        let contentRangeHeader: String?
                        if let rangeHeader = parsed?.rangeHeader,
                           case .valid(let sub) = CastLocalStreamProxy.resolveSegmentSubRange(
                               clientRangeHeader: rangeHeader,
                               segmentStart: 0,
                               segmentEnd: max(0, total - 1)
                           ) {
                            let start = Int(sub.upstreamStart)
                            let end = Int(sub.upstreamEnd)
                            slice = Data(payload[start ... end])
                            statusLine = "HTTP/1.1 206 Partial Content"
                            contentRangeHeader = "Content-Range: bytes \(start)-\(end)/\(total)"
                        } else {
                            slice = payload
                            statusLine = "HTTP/1.1 200 OK"
                            contentRangeHeader = nil
                        }
                        var lines = [
                            statusLine,
                            "Content-Type: video/mp4",
                            "Content-Length: \(slice.count)",
                            "Accept-Ranges: bytes",
                        ]
                        if let contentRangeHeader {
                            lines.append(contentRangeHeader)
                        }
                        lines.append("Connection: close")
                        lines.append("")
                        lines.append("")
                        var response = Data(lines.joined(separator: "\r\n").utf8)
                        response.append(slice)
                        connection.send(
                            content: response,
                            contentContext: .finalMessage,
                            isComplete: true,
                            completion: .contentProcessed { _ in
                                connection.cancel()
                            }
                        )
                    }
                }
                listener.start(queue: queue)
            }
        }

        func stop() {
            listener?.cancel()
            listener = nil
        }
    }

    @Test("CastLocalStreamProxy retains recent session tokens across switches, evicts oldest, and clears all on clearActiveStream")
    func castProxyMultiSessionGraceCache() async throws {
        // Pure token retention & validation helpers
        #expect(CastLocalStreamProxy.maxRetainedSessions == 3)
        var tokens: [String] = []
        tokens = CastLocalStreamProxy.appendingRetainedToken("tok1", to: tokens)
        tokens = CastLocalStreamProxy.appendingRetainedToken("tok2", to: tokens)
        tokens = CastLocalStreamProxy.appendingRetainedToken("tok3", to: tokens)
        #expect(tokens == ["tok1", "tok2", "tok3"])
        #expect(CastLocalStreamProxy.isValidToken("tok1", activeTokens: tokens) == true)
        #expect(CastLocalStreamProxy.isValidToken("tok3", activeTokens: tokens) == true)
        #expect(CastLocalStreamProxy.isValidToken("tok4", activeTokens: tokens) == false)

        // Adding a 4th token evicts the oldest token ("tok1")
        tokens = CastLocalStreamProxy.appendingRetainedToken("tok4", to: tokens)
        #expect(tokens == ["tok2", "tok3", "tok4"])
        #expect(CastLocalStreamProxy.isValidToken("tok1", activeTokens: tokens) == false)
        #expect(CastLocalStreamProxy.isValidToken("tok2", activeTokens: tokens) == true)

        // Re-appending an existing token moves it to the most-recent position without duplicating
        tokens = CastLocalStreamProxy.appendingRetainedToken("tok2", to: tokens)
        #expect(tokens == ["tok3", "tok4", "tok2"])

        // Live proxy HTTP grace-cache integration test
        let upstreamPayload = Data((0 ..< 64).map { UInt8($0) })
        let fixtureServer = LoopbackRangeFixtureServer(payload: upstreamPayload)
        let upstreamPort = try await fixtureServer.start()
        defer { fixtureServer.stop() }
        let upstreamURL = try #require(URL(string: "http://127.0.0.1:\(upstreamPort)/segment.m4s"))

        let proxy = CastLocalStreamProxy()
        defer { proxy.stop() }

        let segments = [
            PathAFMP4.SidxEntry(offset: 0, size: 32, durationSeconds: 4.0),
            PathAFMP4.SidxEntry(offset: 32, size: 32, durationSeconds: 4.0),
        ]

        var masterURLs: [URL] = []
        for idx in 1 ... 4 {
            let initBytes = Data("INIT_SESSION_0\(idx)_".utf8)
            let url = try #require(
                await proxy.registerVODHLSSession(
                    videoUpstreamURLs: [upstreamURL],
                    audioUpstreamURLs: [],
                    headers: ["User-Agent": "SwiftPiliTest"],
                    videoInitData: initBytes,
                    audioInitData: nil,
                    videoSegments: segments,
                    audioSegments: nil,
                    bandwidth: 4_000_000,
                    videoCodec: "hvc1.1.6.L120.90",
                    audioCodec: nil
                )
            )
            masterURLs.append(url)
        }

        let retainedTokens = proxy.retainedSessionTokens
        #expect(retainedTokens.count == CastLocalStreamProxy.maxRetainedSessions)
        let sessionTokens = try masterURLs.map { url -> String in
            try #require(CastLocalStreamProxy.parseRoute(fromRequestPath: url.path)?.token)
        }
        #expect(retainedTokens == Array(sessionTokens.dropFirst()))

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.urlCache = nil
        sessionConfig.timeoutIntervalForRequest = 5
        let client = URLSession(configuration: sessionConfig)
        defer { client.invalidateAndCancel() }

        func fetch(_ url: URL, range: String? = nil) async throws -> (Int, Data) {
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            if let range {
                request.setValue(range, forHTTPHeaderField: "Range")
            }
            let (data, response) = try await client.data(for: request)
            let http = try #require(response as? HTTPURLResponse)
            return (http.statusCode, data)
        }

        func sessionURL(from masterURL: URL, relativePath: String) throws -> URL {
            let base = masterURL.deletingLastPathComponent()
            return base.appendingPathComponent(relativePath)
        }

        // Oldest evicted session (session 1) must be rejected with 403
        let (evictedMasterStatus, _) = try await fetch(masterURLs[0])
        #expect(evictedMasterStatus == 403)
        let (evictedSegStatus, _) = try await fetch(try sessionURL(from: masterURLs[0], relativePath: "vseg/0-31.m4s"))
        #expect(evictedSegStatus == 403)

        // Grace-retained older sessions (sessions 2 & 3) still serve playlist (200) and ranged init/segment (200/206)
        for index in [1, 2] {
            let master = masterURLs[index]
            let (masterStatus, masterBody) = try await fetch(master)
            #expect(masterStatus == 200)
            #expect(String(decoding: masterBody, as: UTF8.self).contains("#EXTM3U"))

            let (videoPlaylistStatus, _) = try await fetch(try sessionURL(from: master, relativePath: "video.m3u8"))
            #expect(videoPlaylistStatus == 200)

            let (initRangeStatus, initRangeBody) = try await fetch(
                try sessionURL(from: master, relativePath: "video-init.mp4"),
                range: "bytes=0-7"
            )
            #expect(initRangeStatus == 206)
            #expect(initRangeBody == Data("INIT_SES".utf8))

            let (segRangeStatus, segRangeBody) = try await fetch(
                try sessionURL(from: master, relativePath: "vseg/0-31.m4s"),
                range: "bytes=4-11"
            )
            #expect(segRangeStatus == 206)
            #expect(segRangeBody == Data(upstreamPayload[4 ... 11]))
        }

        // Requests against retained older sessions do not increment current session's mediaSegmentRequestCount
        #expect(proxy.mediaSegmentRequestCount == 0)

        // Latest session (session 4) serves 200/206 and increments mediaSegmentRequestCount
        let latestMaster = masterURLs[3]
        let (latestMasterStatus, _) = try await fetch(latestMaster)
        #expect(latestMasterStatus == 200)
        let (latestSegStatus, latestSegBody) = try await fetch(
            try sessionURL(from: latestMaster, relativePath: "vseg/32-63.m4s")
        )
        #expect(latestSegStatus == 200)
        #expect(latestSegBody == Data(upstreamPayload[32 ... 63]))
        #expect(proxy.mediaSegmentRequestCount == 1)

        // clearActiveStream() wipes all retained sessions so every previous token returns 403
        proxy.clearActiveStream()
        #expect(proxy.retainedSessionTokens.isEmpty)
        #expect(proxy.mediaSegmentRequestCount == 0)
        for master in masterURLs {
            let (status, _) = try await fetch(master)
            #expect(status == 403)
        }
    }

    @Test("AirPlay route-loss debounce, disconnect reconnect-suppression, and route-name update pure logic")
    func airPlayRouteDebounceAndSuppressionLogic() {
        // Configured timing constants
        #expect(PlayerCastingController.airPlayRouteLossDebounceDuration == .milliseconds(2500))
        #expect(PlayerCastingController.airPlayPickerDismissResumeDelay == .milliseconds(650))
        #expect(PlayerCastingController.airPlayItemReadinessTimeout == .seconds(8))

        // Route loss confirmation is true ONLY when audio AirPlay, external playback, and connecting flag are all false
        for isAudio in [false, true] {
            for isExternal in [false, true] {
                for isConnecting in [false, true] {
                    let expected = !isAudio && !isExternal && !isConnecting
                    #expect(
                        PlayerCastingController.shouldConfirmAirPlayRouteLoss(
                            isAudioAirPlay: isAudio,
                            isExternalPlaybackActive: isExternal,
                            isConnectingAirPlay: isConnecting
                        ) == expected
                    )
                }
            }
        }

        // Disconnect action chooses suppress-and-await when system audio route is still AirPlay
        #expect(
            PlayerCastingController.resolveAirPlayDisconnectAction(isAudioAirPlayStillConnected: true)
                == .suppressReconnectAndAwaitRouteLeave
        )
        #expect(
            PlayerCastingController.resolveAirPlayDisconnectAction(isAudioAirPlayStillConnected: false)
                == .resumeLocalImmediately
        )

        // Auto-start AirPlay bridge must stay suppressed while suppressAutoReconnectUntilRouteLeaves is true
        #expect(
            PlayerCastingController.shouldAutoStartAirPlayBridge(
                isAirPlayRouteActive: true,
                wasAirPlayRouteActive: false,
                airPlayBridgeRequested: true,
                suppressAutoReconnectUntilRouteLeaves: true,
                canCastCurrentPlayer: true
            ) == false
        )
        #expect(
            PlayerCastingController.shouldAutoStartAirPlayBridge(
                isAirPlayRouteActive: true,
                wasAirPlayRouteActive: false,
                airPlayBridgeRequested: false,
                suppressAutoReconnectUntilRouteLeaves: false,
                canCastCurrentPlayer: true
            ) == true
        )
        #expect(
            PlayerCastingController.shouldAutoStartAirPlayBridge(
                isAirPlayRouteActive: true,
                wasAirPlayRouteActive: true,
                airPlayBridgeRequested: false,
                suppressAutoReconnectUntilRouteLeaves: false,
                canCastCurrentPlayer: true
            ) == false
        )
        #expect(
            PlayerCastingController.shouldAutoStartAirPlayBridge(
                isAirPlayRouteActive: true,
                wasAirPlayRouteActive: true,
                airPlayBridgeRequested: true,
                suppressAutoReconnectUntilRouteLeaves: false,
                canCastCurrentPlayer: true
            ) == true
        )
        #expect(
            PlayerCastingController.shouldAutoStartAirPlayBridge(
                isAirPlayRouteActive: true,
                wasAirPlayRouteActive: false,
                airPlayBridgeRequested: true,
                suppressAutoReconnectUntilRouteLeaves: false,
                canCastCurrentPlayer: false
            ) == false
        )
        #expect(
            PlayerCastingController.shouldAutoStartAirPlayBridge(
                isAirPlayRouteActive: false,
                wasAirPlayRouteActive: false,
                airPlayBridgeRequested: true,
                suppressAutoReconnectUntilRouteLeaves: false,
                canCastCurrentPlayer: true
            ) == false
        )

        // Reconnect suppression clears only once both audio AirPlay and external playback have left
        #expect(
            PlayerCastingController.shouldClearAirPlayReconnectSuppression(
                suppressAutoReconnectUntilRouteLeaves: true,
                isAudioAirPlay: false,
                isExternalPlaybackActive: false
            ) == true
        )
        #expect(
            PlayerCastingController.shouldClearAirPlayReconnectSuppression(
                suppressAutoReconnectUntilRouteLeaves: true,
                isAudioAirPlay: true,
                isExternalPlaybackActive: false
            ) == false
        )
        #expect(
            PlayerCastingController.shouldClearAirPlayReconnectSuppression(
                suppressAutoReconnectUntilRouteLeaves: true,
                isAudioAirPlay: false,
                isExternalPlaybackActive: true
            ) == false
        )
        #expect(
            PlayerCastingController.shouldClearAirPlayReconnectSuppression(
                suppressAutoReconnectUntilRouteLeaves: false,
                isAudioAirPlay: false,
                isExternalPlaybackActive: false
            ) == false
        )

        // Route name updates from generic "AirPlay" or between concrete devices, but never downgrades to generic
        #expect(
            PlayerCastingController.shouldUpdateAirPlayRouteName(
                currentName: "AirPlay",
                candidateName: "MacBook Pro",
                hasExplicitAudioOutput: true
            ) == true
        )
        #expect(
            PlayerCastingController.shouldUpdateAirPlayRouteName(
                currentName: "MacBook Pro",
                candidateName: "Living Room Apple TV",
                hasExplicitAudioOutput: true
            ) == true
        )
        #expect(
            PlayerCastingController.shouldUpdateAirPlayRouteName(
                currentName: "MacBook Pro",
                candidateName: "AirPlay",
                hasExplicitAudioOutput: true
            ) == false
        )
        #expect(
            PlayerCastingController.shouldUpdateAirPlayRouteName(
                currentName: "AirPlay",
                candidateName: "MacBook Pro",
                hasExplicitAudioOutput: false
            ) == false
        )
        #expect(
            PlayerCastingController.shouldUpdateAirPlayRouteName(
                currentName: "MacBook Pro",
                candidateName: "   ",
                hasExplicitAudioOutput: true
            ) == false
        )
    }
}
