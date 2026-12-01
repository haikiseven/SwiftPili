import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SwiftPili

@Suite("GIF, Haptics & Ambient Polish")
struct GIFHapticsAndAmbientPolishTests {

    private static func approxEqual(
        _ lhs: Double,
        _ rhs: Double,
        tolerance: Double = 1e-4
    ) -> Bool {
        abs(lhs - rhs) <= tolerance
    }

    private static func approxEqual(
        _ lhs: CGFloat,
        _ rhs: CGFloat,
        tolerance: CGFloat = 1e-4
    ) -> Bool {
        abs(lhs - rhs) <= tolerance
    }

    private static func approxEqual(
        _ lhs: Float,
        _ rhs: Float,
        tolerance: Float = 1e-3
    ) -> Bool {
        abs(lhs - rhs) <= tolerance
    }

    private static func makeSolidCGImage(
        width: Int,
        height: Int,
        red: CGFloat,
        green: CGFloat,
        blue: CGFloat
    ) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw TestFixtureError.cgContextFailed
        }
        context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            throw TestFixtureError.cgImageFailed
        }
        return image
    }

    private static func makeSineWave(
        frequencyHz: Double,
        amplitude: Float,
        sampleRate: Double = 48_000,
        durationSeconds: Double = 0.05,
        startPhase: Double = 0
    ) -> [Float] {
        let count = max(1, Int((sampleRate * durationSeconds).rounded()))
        let twoPiF = 2.0 * Double.pi * frequencyHz
        return (0..<count).map { idx in
            let t = Double(idx) / sampleRate
            return amplitude * Float(sin(startPhase + twoPiF * t))
        }
    }

    private enum TestFixtureError: Error {
        case cgContextFailed
        case cgImageFailed
    }

    // MARK: - 1. Pre-AirPlay Audio Route Classification

    @Test("PreAirPlayAudioRoute classifies built-in speaker, Bluetooth A2DP, wired headphones, and fallback")
    func preAirPlayAudioRouteClassification() {
        #expect(PlayerCastingController.airPlayRouteRestoreSettleDuration == .milliseconds(180))

        let speakerRoute = PlayerCastingController.classifyPreAirPlayRoute(
            portTypes: [.builtInSpeaker],
            inputUIDs: [(portType: .builtInMic, uid: "builtin-mic")]
        )
        #expect(speakerRoute == .builtInSpeaker)

        let btA2DPRoute = PlayerCastingController.classifyPreAirPlayRoute(
            portTypes: [.bluetoothA2DP],
            inputUIDs: [
                (portType: .builtInMic, uid: "builtin-mic"),
                (portType: .bluetoothHFP, uid: "airpods-uid-01")
            ]
        )
        #expect(
            btA2DPRoute == .externalHeadphonesOrBluetooth(
                portTypeRaw: AVAudioSession.Port.bluetoothA2DP.rawValue,
                uid: "airpods-uid-01"
            )
        )

        let headphonesRoute = PlayerCastingController.classifyPreAirPlayRoute(
            portTypes: [.builtInSpeaker, .headphones],
            inputUIDs: [
                (portType: .headsetMic, uid: "wired-headset-mic-02")
            ]
        )
        #expect(
            headphonesRoute == .externalHeadphonesOrBluetooth(
                portTypeRaw: AVAudioSession.Port.headphones.rawValue,
                uid: "wired-headset-mic-02"
            )
        )

        let usbAudioNoInputRoute = PlayerCastingController.classifyPreAirPlayRoute(
            portTypes: [.usbAudio],
            inputUIDs: []
        )
        #expect(
            usbAudioNoInputRoute == .externalHeadphonesOrBluetooth(
                portTypeRaw: AVAudioSession.Port.usbAudio.rawValue,
                uid: nil
            )
        )

        let receiverRoute = PlayerCastingController.classifyPreAirPlayRoute(
            portTypes: [.builtInReceiver],
            inputUIDs: []
        )
        #expect(receiverRoute == .receiverOrDefault)

        let emptyRoute = PlayerCastingController.classifyPreAirPlayRoute(
            portTypes: [],
            inputUIDs: []
        )
        #expect(emptyRoute == .receiverOrDefault)
    }

    // MARK: - 2. CinematicBackdrop Seamless Decay Envelope

    @Test("CinematicBackdropEnvelope decays monotonically below player and reaches zero smoothly at bottom")
    func cinematicBackdropEnvelopeMonotonicDecayAndZeroBottom() {
        #expect(CinematicBackdropEnvelope.unifiedBlurRadius == 30)
        #expect(CinematicBackdropEnvelope.postPlayerDecayProgresses.count == 9)

        let portraitSize = CGSize(width: 390, height: 844)
        let portrait = CinematicBackdropEnvelope.make(
            for: portraitSize,
            safeTop: 59,
            inlinePlayerHeight: 220
        )

        #expect(portrait.height > 59 + 220 + 250)
        #expect(portrait.height <= portraitSize.height)
        #expect(portrait.playerBottomFraction > portrait.playerTopFraction)
        #expect(portrait.playerBottomFraction < 0.85)

        // Verify post-player stops strictly descend and reach 0 at location 1.0
        let postPlayerStops = portrait.verticalStops.filter {
            $0.location >= portrait.playerBottomFraction - 1e-6
        }
        #expect(postPlayerStops.count == 10)
        for index in 0..<(postPlayerStops.count - 1) {
            let current = postPlayerStops[index]
            let next = postPlayerStops[index + 1]
            #expect(next.location > current.location)
            #expect(next.opacity <= current.opacity)
            #expect(next.opacity < current.opacity)
        }

        if let lastVertical = portrait.verticalStops.last {
            #expect(Self.approxEqual(lastVertical.location, 1.0))
            #expect(lastVertical.opacity == 0.0)
        } else {
            Issue.record("Expected non-empty verticalStops")
        }

        // Near bottom edge (94% of decay span) opacity should already be < 0.005
        let nearBottomFraction = portrait.playerBottomFraction + (1.0 - portrait.playerBottomFraction) * 0.94
        #expect(portrait.evaluatedVerticalOpacity(at: nearBottomFraction) < 0.005)
        #expect(portrait.evaluatedVerticalOpacity(at: 1.0) == 0.0)
        #expect(portrait.evaluatedCenterlineOpacity(at: 1.0) == 0.0)

        // Verify centerline opacity monotonically decreases from playerBottomFraction to 1.0
        let sampleCount = 24
        var previousOpacity = portrait.evaluatedCenterlineOpacity(at: portrait.playerBottomFraction)
        for step in 1...sampleCount {
            let progress = CGFloat(step) / CGFloat(sampleCount)
            let fraction = portrait.playerBottomFraction + (1.0 - portrait.playerBottomFraction) * progress
            let opacity = portrait.evaluatedCenterlineOpacity(at: fraction)
            #expect(opacity <= previousOpacity + 1e-9)
            previousOpacity = opacity
        }
        #expect(previousOpacity == 0.0)

        // Verify radial mask stops strictly descend from 1.0 to 0.0
        let radialStops = CinematicBackdropEnvelope.radialMaskStops()
        #expect(radialStops.first?.opacity == 1.0)
        #expect(radialStops.last?.location == 1.0)
        #expect(radialStops.last?.opacity == 0.0)
        for index in 0..<(radialStops.count - 1) {
            #expect(radialStops[index + 1].location > radialStops[index].location)
            #expect(radialStops[index + 1].opacity < radialStops[index].opacity)
        }

        // Verify landscape fills full container height without 0.86 horizontal cutoff
        let landscapeSize = CGSize(width: 844, height: 390)
        let landscape = CinematicBackdropEnvelope.make(
            for: landscapeSize,
            safeTop: 0,
            inlinePlayerHeight: 240
        )
        #expect(landscape.height == landscapeSize.height)
        #expect(landscape.evaluatedCenterlineOpacity(at: 1.0) == 0.0)
    }

    // MARK: - 3. NormalizedCropRect & GIFTimeRange Geometry

    @Test("NormalizedCropRect supports 4 corners, 4 edges, translation, 0.12 min span clamp, and integer pixel rects")
    func normalizedCropRectOperations() {
        #expect(Self.approxEqual(NormalizedCropRect.minSpan, 0.12))
        #expect(NormalizedCropRect.full.isFullFrame)

        let base = NormalizedCropRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)

        // Corner drags
        let fromTopLeft = base.resizing(handle: .topLeft, dx: 0.1, dy: 0.05)
        #expect(Self.approxEqual(fromTopLeft.x, 0.3))
        #expect(Self.approxEqual(fromTopLeft.y, 0.25))
        #expect(Self.approxEqual(fromTopLeft.maxX, 0.7))
        #expect(Self.approxEqual(fromTopLeft.maxY, 0.7))

        let fromTopRight = base.resizing(handle: .topRight, dx: 0.15, dy: -0.1)
        #expect(Self.approxEqual(fromTopRight.x, 0.2))
        #expect(Self.approxEqual(fromTopRight.y, 0.1))
        #expect(Self.approxEqual(fromTopRight.maxX, 0.85))
        #expect(Self.approxEqual(fromTopRight.maxY, 0.7))

        let fromBottomLeft = base.resizing(handle: .bottomLeft, dx: -0.1, dy: 0.15)
        #expect(Self.approxEqual(fromBottomLeft.x, 0.1))
        #expect(Self.approxEqual(fromBottomLeft.y, 0.2))
        #expect(Self.approxEqual(fromBottomLeft.maxX, 0.7))
        #expect(Self.approxEqual(fromBottomLeft.maxY, 0.85))

        let fromBottomRight = base.resizing(handle: .bottomRight, dx: -0.2, dy: -0.25)
        #expect(Self.approxEqual(fromBottomRight.x, 0.2))
        #expect(Self.approxEqual(fromBottomRight.y, 0.2))
        #expect(Self.approxEqual(fromBottomRight.width, 0.3))
        #expect(Self.approxEqual(fromBottomRight.height, 0.25))

        // Edge drags
        let fromTop = base.resizing(handle: .top, dx: 0.5, dy: 0.1)
        #expect(Self.approxEqual(fromTop.x, 0.2))
        #expect(Self.approxEqual(fromTop.width, 0.5))
        #expect(Self.approxEqual(fromTop.y, 0.3))
        #expect(Self.approxEqual(fromTop.maxY, 0.7))

        let fromBottom = base.resizing(handle: .bottom, dx: -0.5, dy: 0.2)
        #expect(Self.approxEqual(fromBottom.x, 0.2))
        #expect(Self.approxEqual(fromBottom.width, 0.5))
        #expect(Self.approxEqual(fromBottom.y, 0.2))
        #expect(Self.approxEqual(fromBottom.maxY, 0.9))

        let fromLeft = base.resizing(handle: .left, dx: 0.1, dy: 0.4)
        #expect(Self.approxEqual(fromLeft.x, 0.3))
        #expect(Self.approxEqual(fromLeft.maxX, 0.7))
        #expect(Self.approxEqual(fromLeft.y, 0.2))
        #expect(Self.approxEqual(fromLeft.height, 0.5))

        let fromRight = base.resizing(handle: .right, dx: 0.5, dy: -0.4)
        #expect(Self.approxEqual(fromRight.x, 0.2))
        #expect(Self.approxEqual(fromRight.maxX, 1.0))
        #expect(Self.approxEqual(fromRight.y, 0.2))
        #expect(Self.approxEqual(fromRight.height, 0.5))

        // Minimum span 0.12 clamping when over-shrinking
        let overShrunk = base.resizing(handle: .topLeft, dx: 0.9, dy: 0.9)
        #expect(Self.approxEqual(overShrunk.width, NormalizedCropRect.minSpan))
        #expect(Self.approxEqual(overShrunk.height, NormalizedCropRect.minSpan))
        #expect(Self.approxEqual(overShrunk.maxX, base.maxX))
        #expect(Self.approxEqual(overShrunk.maxY, base.maxY))

        let tinyClamped = NormalizedCropRect(x: -0.5, y: 1.2, width: 0.01, height: 0.02).clamped()
        #expect(Self.approxEqual(tinyClamped.width, 0.12))
        #expect(Self.approxEqual(tinyClamped.height, 0.12))
        #expect(Self.approxEqual(tinyClamped.x, 0.0))
        #expect(Self.approxEqual(tinyClamped.maxY, 1.0))

        // Translation preserves size and clamps within [0, 1]
        let translatedRight = base.translating(dx: 0.8, dy: -0.8)
        #expect(Self.approxEqual(translatedRight.width, 0.5))
        #expect(Self.approxEqual(translatedRight.height, 0.5))
        #expect(Self.approxEqual(translatedRight.maxX, 1.0))
        #expect(Self.approxEqual(translatedRight.y, 0.0))

        // Integer pixel rect conversion
        let pixelRect = NormalizedCropRect(x: 0.25, y: 0.125, width: 0.5, height: 0.5)
            .pixelRect(imageWidth: 1280, imageHeight: 720)
        #expect(pixelRect == CGRect(x: 320, y: 90, width: 640, height: 360))
        #expect(pixelRect.origin.x == floor(pixelRect.origin.x))
        #expect(pixelRect.origin.y == floor(pixelRect.origin.y))
        #expect(pixelRect.size.width == floor(pixelRect.size.width))
        #expect(pixelRect.size.height == floor(pixelRect.size.height))

        let minPixelRect = NormalizedCropRect(x: 0.9, y: 0.9, width: 0.12, height: 0.12)
            .pixelRect(imageWidth: 100, imageHeight: 100)
        #expect(minPixelRect.width >= 16)
        #expect(minPixelRect.height >= 16)
        #expect(minPixelRect.maxX <= 100)
        #expect(minPixelRect.maxY <= 100)
    }

    @Test("GIFTimeRange clamps start, end, shift, and nudges to 0.5s...15.0s bounds")
    func gifTimeRangeClamping() {
        #expect(GIFTimeRange.minDuration == 0.5)
        #expect(GIFTimeRange.maxDuration == 15.0)
        #expect(GIFTimeRange.defaultDuration == 4.0)

        let initial = GIFTimeRange.initial(around: 20.0, totalDuration: 120.0)
        #expect(Self.approxEqual(initial.start, 20.0))
        #expect(Self.approxEqual(initial.end, 24.0))

        let nearEnd = GIFTimeRange.initial(around: 119.8, totalDuration: 120.0)
        #expect(Self.approxEqual(nearEnd.start, 116.0))
        #expect(Self.approxEqual(nearEnd.end, 120.0))

        let tooLong = GIFTimeRange(start: 10.0, end: 40.0).clamped(totalDuration: 120.0)
        #expect(Self.approxEqual(tooLong.duration, 15.0))
        #expect(Self.approxEqual(tooLong.start, 10.0))
        #expect(Self.approxEqual(tooLong.end, 25.0))

        let tooShort = GIFTimeRange(start: 10.0, end: 10.1).clamped(totalDuration: 120.0)
        #expect(Self.approxEqual(tooShort.duration, 0.5))

        // Expanding end past 15s slides start forward to maintain max 15.0s
        let expandedEnd = GIFTimeRange(start: 10.0, end: 15.0)
            .updatingEnd(35.0, totalDuration: 120.0)
        #expect(Self.approxEqual(expandedEnd.start, 20.0))
        #expect(Self.approxEqual(expandedEnd.end, 35.0))
        #expect(Self.approxEqual(expandedEnd.duration, 15.0))

        // Shrinking end below start + 0.5s clamps to min 0.5s
        let shrunkEnd = GIFTimeRange(start: 10.0, end: 14.0)
            .updatingEnd(10.1, totalDuration: 120.0)
        #expect(Self.approxEqual(shrunkEnd.start, 10.0))
        #expect(Self.approxEqual(shrunkEnd.end, 10.5))

        // Expanding start backwards past 15s pulls end back to max 15.0s
        let expandedStart = GIFTimeRange(start: 30.0, end: 35.0)
            .updatingStart(10.0, totalDuration: 120.0)
        #expect(Self.approxEqual(expandedStart.start, 10.0))
        #expect(Self.approxEqual(expandedStart.end, 25.0))
        #expect(Self.approxEqual(expandedStart.duration, 15.0))

        // Shifting preserves span and clamps within [0, totalDuration]
        let shiftedPastEnd = GIFTimeRange(start: 110.0, end: 115.0)
            .shifting(by: 20.0, totalDuration: 120.0)
        #expect(Self.approxEqual(shiftedPastEnd.start, 115.0))
        #expect(Self.approxEqual(shiftedPastEnd.end, 120.0))
        #expect(Self.approxEqual(shiftedPastEnd.duration, 5.0))
    }

    // MARK: - 4. Real ImageIO Animated GIF Round-Trip

    @Test("VideoGIFCreatorEngine encodes a real 3-frame animated GIF readable by CGImageSource")
    func animatedGIFEncodingRoundTrip() throws {
        let width = 160
        let height = 90
        let frames = try [
            Self.makeSolidCGImage(width: width, height: height, red: 0.95, green: 0.25, blue: 0.35),
            Self.makeSolidCGImage(width: width, height: height, red: 0.20, green: 0.80, blue: 0.45),
            Self.makeSolidCGImage(width: width, height: height, red: 0.20, green: 0.45, blue: 0.95)
        ]

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftpili_test_\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        try VideoGIFCreatorEngine.encodeAnimatedGIF(
            frames: frames,
            frameDelay: 0.1,
            destinationURL: tempURL
        )

        let data = try Data(contentsOf: tempURL)
        #expect(data.count > 64)
        // Verify ASCII "GIF" signature header
        #expect(Array(data.prefix(3)) == [0x47, 0x49, 0x46])

        guard let imageSource = CGImageSourceCreateWithURL(tempURL as CFURL, nil) else {
            Issue.record("CGImageSourceCreateWithURL returned nil for encoded GIF")
            return
        }

        let sourceType = CGImageSourceGetType(imageSource) as String?
        #expect(sourceType == UTType.gif.identifier)
        #expect(CGImageSourceGetCount(imageSource) == 3)

        // Verify container loop count property == 0 (infinite loop)
        let containerProps = CGImageSourceCopyProperties(imageSource, nil) as? [CFString: Any]
        let gifContainerDict = containerProps?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let loopCount = gifContainerDict?[kCGImagePropertyGIFLoopCount] as? Int
        #expect(loopCount == 0)

        // Verify exact dimensions on every decoded frame
        for index in 0..<3 {
            guard let decodedFrame = CGImageSourceCreateImageAtIndex(imageSource, index, nil) else {
                Issue.record("Missing frame at index \(index)")
                continue
            }
            #expect(decodedFrame.width == width)
            #expect(decodedFrame.height == height)
        }

        // Verify preview decoder round-trip
        let preview = VideoGIFCreatorEngine.decodeAnimatedGIFPreview(from: data)
        #expect(preview?.frames.count == 3)
        #expect((preview?.totalDuration ?? 0) >= 0.25)
    }

    // MARK: - 5. Official Haptic Timeline Parsing (.ahap & RichTap .he v1/v2)

    @Test("PlayerHapticsManager parses Apple AHAP JSON into sorted HapticTimelineEvents")
    func parseAppleAHAPTimeline() throws {
        let ahapJSON = """
        {
          "Version": 1.0,
          "Pattern": [
            {
              "Event": {
                "Time": 1.5,
                "EventType": "HapticContinuous",
                "EventDuration": 0.35,
                "EventParameters": [
                  { "ParameterID": "HapticIntensity", "ParameterValue": 0.65 },
                  { "ParameterID": "HapticSharpness", "ParameterValue": 0.40 }
                ]
              }
            },
            {
              "Event": {
                "Time": 0.25,
                "EventType": "HapticTransient",
                "EventParameters": [
                  { "ParameterID": "HapticIntensity", "ParameterValue": 0.90 },
                  { "ParameterID": "HapticSharpness", "ParameterValue": 0.75 }
                ]
              }
            }
          ]
        }
        """

        let events = PlayerHapticsManager.parseHapticTimeline(from: Data(ahapJSON.utf8))
        #expect(events.count == 2)

        #expect(Self.approxEqual(events[0].time, 0.25))
        #expect(events[0].kind == .transient)
        #expect(Self.approxEqual(events[0].intensity, 0.90))
        #expect(Self.approxEqual(events[0].sharpness, 0.75))

        #expect(Self.approxEqual(events[1].time, 1.5))
        #expect(events[1].kind == .continuous(duration: 0.35))
        #expect(Self.approxEqual(events[1].intensity, 0.65))
        #expect(Self.approxEqual(events[1].sharpness, 0.40))
    }

    @Test("PlayerHapticsManager parses RichTap .he v1 and v2 PatternList JSON accurately")
    func parseRichTapHETimelines() {
        let richTapV1JSON = """
        {
          "Metadata": { "Version": 1 },
          "Pattern": [
            {
              "Event": {
                "Type": "transient",
                "RelativeTime": 450,
                "Parameters": {
                  "Intensity": 80,
                  "Frequency": 60
                }
              }
            },
            {
              "Event": {
                "Type": "continuous",
                "RelativeTime": 1200,
                "Duration": 250,
                "Parameters": {
                  "Intensity": 55,
                  "Frequency": 35
                }
              }
            }
          ]
        }
        """

        let v1Events = PlayerHapticsManager.parseHapticTimeline(from: Data(richTapV1JSON.utf8))
        #expect(v1Events.count == 2)
        #expect(Self.approxEqual(v1Events[0].time, 0.45))
        #expect(v1Events[0].kind == .transient)
        #expect(Self.approxEqual(v1Events[0].intensity, 0.80))
        #expect(Self.approxEqual(v1Events[0].sharpness, 0.60))

        #expect(Self.approxEqual(v1Events[1].time, 1.20))
        #expect(v1Events[1].kind == .continuous(duration: 0.25))
        #expect(Self.approxEqual(v1Events[1].intensity, 0.55))
        #expect(Self.approxEqual(v1Events[1].sharpness, 0.35))

        let richTapV2JSON = """
        {
          "Metadata": { "Version": 2 },
          "PatternList": [
            {
              "AbsoluteTime": 3000,
              "Pattern": [
                {
                  "Event": {
                    "Type": "continuous",
                    "RelativeTime": 150,
                    "Duration": 400,
                    "Parameters": {
                      "Curve": [
                        { "Time": 0, "Intensity": 0.4, "Frequency": 20 },
                        { "Time": 200, "Intensity": 0.85, "Frequency": 60 }
                      ]
                    }
                  }
                }
              ]
            },
            {
              "AbsoluteTime": 1000,
              "Pattern": [
                {
                  "Event": {
                    "Type": "transient",
                    "RelativeTime": 250,
                    "Parameters": {
                      "Intensity": 92,
                      "Frequency": 70
                    }
                  }
                }
              ]
            }
          ]
        }
        """

        let v2Events = PlayerHapticsManager.parseHapticTimeline(from: Data(richTapV2JSON.utf8))
        #expect(v2Events.count == 2)
        #expect(Self.approxEqual(v2Events[0].time, 1.25))
        #expect(v2Events[0].kind == .transient)
        #expect(Self.approxEqual(v2Events[0].intensity, 0.92))
        #expect(Self.approxEqual(v2Events[0].sharpness, 0.70))

        #expect(Self.approxEqual(v2Events[1].time, 3.15))
        #expect(v2Events[1].kind == .continuous(duration: 0.40))
        #expect(Self.approxEqual(v2Events[1].intensity, 0.85))
        #expect(Self.approxEqual(v2Events[1].sharpness, 0.40))

        #expect(PlayerHapticsManager.parseHapticTimeline(from: Data("not json".utf8)).isEmpty)
    }

    @Test("PlayURLResult and PlayerV2Info decode optional vibrationFileURL safely")
    func vibrationFileURLBackwardCompatibleDecoding() throws {
        let playURLJSON = """
        {
          "quality": 80,
          "format": "hdflv2",
          "timelength": 60000,
          "event": {
            "shake": {
              "file": "https://cdn.example.com/track/demo.he"
            }
          }
        }
        """
        let playURL = try JSONDecoder().decode(PlayURLResult.self, from: Data(playURLJSON.utf8))
        #expect(playURL.vibrationFileURL == "https://cdn.example.com/track/demo.he")

        let playerInfoJSON = """
        {
          "last_play_time": 12000,
          "vibrate_url": "https://cdn.example.com/track/v2.ahap"
        }
        """
        let playerInfo = try JSONDecoder().decode(PlayerV2Info.self, from: Data(playerInfoJSON.utf8))
        #expect(playerInfo.vibrationFileURL == "https://cdn.example.com/track/v2.ahap")
    }

    // MARK: - 6. Real-Time Audio Beat Haptic Analyzer

    @Test("AudioBeatHapticAnalyzer triggers on 80Hz bass drum burst and rejects steady 1000Hz mid-frequency sine wave")
    func audioBeatAnalyzerBassBurstVsMidrangeSpeech() {
        let sampleRate = 48_000.0
        let windowSeconds = 0.05

        // Scenario A: Quiet prelude followed by a sudden 80Hz bass drum hit
        var bassAnalyzer = AudioBeatHapticAnalyzer()
        let quietWindow = Self.makeSineWave(
            frequencyHz: 80,
            amplitude: 0.01,
            sampleRate: sampleRate,
            durationSeconds: windowSeconds
        )
        let bassBurstWindow = Self.makeSineWave(
            frequencyHz: 80,
            amplitude: 0.72,
            sampleRate: sampleRate,
            durationSeconds: windowSeconds
        )

        #expect(bassAnalyzer.analyze(samples: quietWindow, sampleRate: sampleRate, timestamp: 1.00) == nil)
        #expect(bassAnalyzer.analyze(samples: quietWindow, sampleRate: sampleRate, timestamp: 1.05) == nil)

        let bassPulse = bassAnalyzer.analyze(
            samples: bassBurstWindow,
            sampleRate: sampleRate,
            timestamp: 1.10
        )
        #expect(bassPulse != nil)
        if let bassPulse {
            #expect(Self.approxEqual(bassPulse.time, 1.10))
            #expect(bassPulse.intensity >= 0.28 && bassPulse.intensity <= 0.88)
            #expect(bassPulse.sharpness >= 0.20 && bassPulse.sharpness <= 0.62)
            #expect(bassPulse.lowBandRMS >= bassAnalyzer.minLowBandRMS)
            #expect(bassPulse.onsetRatio >= bassAnalyzer.onsetThreshold)
        }

        // Immediate repeat within cooldown (< 95ms) must be suppressed
        let duringCooldown = bassAnalyzer.analyze(
            samples: bassBurstWindow,
            sampleRate: sampleRate,
            timestamp: 1.15
        )
        #expect(duringCooldown == nil)

        // Scenario B: Steady 1000Hz midrange vocal sine wave across 12 consecutive windows must never false-trigger
        var speechAnalyzer = AudioBeatHapticAnalyzer()
        var phase = 0.0
        let windowSampleCount = Int((sampleRate * windowSeconds).rounded())
        let phaseIncrement = 2.0 * Double.pi * 1000.0 * Double(windowSampleCount) / sampleRate

        for index in 0..<12 {
            let speechWindow = Self.makeSineWave(
                frequencyHz: 1000.0,
                amplitude: 0.65,
                sampleRate: sampleRate,
                durationSeconds: windowSeconds,
                startPhase: phase
            )
            phase += phaseIncrement
            let timestamp = 2.0 + Double(index) * windowSeconds
            let pulse = speechAnalyzer.analyze(
                samples: speechWindow,
                sampleRate: sampleRate,
                timestamp: timestamp
            )
            #expect(pulse == nil)
        }

        // Scenario C: Chunk-based interface triggers on 80Hz drum chunk
        var chunkAnalyzer = AudioBeatHapticAnalyzer()
        let drumChunk = AudioPCMSubtitleChunk(
            monoSamples: bassBurstWindow,
            pts: 5.0,
            sampleRate: sampleRate
        )
        let chunkPulse = chunkAnalyzer.analyze(
            chunks: [drumChunk],
            playbackTime: 5.01,
            windowDuration: 0.05
        )
        #expect(chunkPulse != nil)
    }
}
