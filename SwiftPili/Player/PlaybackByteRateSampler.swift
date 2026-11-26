import Foundation

struct PlaybackByteRateSampler: Sendable {
    struct Reading: Equatable, Sendable {
        var networkBytes: Int64
        var pipelineBytes: Int64
    }

    struct Rates: Equatable, Sendable {
        var network: Double?
        var goodput: Double
        var pipelineAdvanced: Bool
    }

    private static let ewmaCurrentWeight = 0.65
    private static let ewmaPreviousWeight = 0.35
    private static let decayZeroThreshold: Double = 1024

    private var last: (reading: Reading, at: TimeInterval)?
    private var smoothedNetwork: Double?

    mutating func reset() {
        last = nil
        smoothedNetwork = nil
    }

    mutating func seed(_ reading: Reading, at now: TimeInterval) {
        last = (reading, now)
        smoothedNetwork = nil
    }

    mutating func sample(_ reading: Reading, at now: TimeInterval) -> Rates? {
        defer { last = (reading, now) }
        guard let last, now > last.at else { return nil }

        let elapsed = now - last.at
        let pipelineDelta = reading.pipelineBytes - last.reading.pipelineBytes
        let networkDelta = reading.networkBytes - last.reading.networkBytes

        if pipelineDelta < 0 && networkDelta < 0 {
            smoothedNetwork = nil
            return nil
        }

        let pipelineAdvanced = pipelineDelta > 0
        let goodput = pipelineDelta >= 0 ? Double(pipelineDelta) / elapsed : 0

        let instantNetwork: Double?
        if reading.networkBytes == 0 && pipelineAdvanced {
            instantNetwork = goodput
        } else if networkDelta >= 0 {
            instantNetwork = Double(networkDelta) / elapsed
        } else {
            instantNetwork = nil
        }

        let resolvedNetwork = smoothNetworkRate(instantNetwork)

        return Rates(
            network: resolvedNetwork,
            goodput: goodput,
            pipelineAdvanced: pipelineAdvanced
        )
    }

    private mutating func smoothNetworkRate(_ instant: Double?) -> Double? {
        guard let instant else {
            smoothedNetwork = nil
            return nil
        }
        guard instant.isFinite, instant > 0 else {
            guard let previous = smoothedNetwork, previous > 0 else {
                smoothedNetwork = nil
                return 0
            }
            let decayed = previous * Self.ewmaPreviousWeight
            if decayed < Self.decayZeroThreshold {
                smoothedNetwork = nil
                return 0
            }
            smoothedNetwork = decayed
            return decayed
        }

        let smoothed: Double
        if let previous = smoothedNetwork, previous > 0 {
            smoothed = Self.ewmaCurrentWeight * instant + Self.ewmaPreviousWeight * previous
        } else {
            smoothed = instant
        }
        smoothedNetwork = smoothed
        return smoothed
    }
}
