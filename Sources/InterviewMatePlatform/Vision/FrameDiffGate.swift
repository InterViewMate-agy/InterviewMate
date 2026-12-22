import Foundation

/// Pure, deterministic 64×36 grayscale luma comparator used to suppress redundant screen frames
/// while ensuring immediate emission on meaningful visual changes and periodic heartbeats.
public struct FrameDiffGate: Sendable, Equatable {
    public static let thumbnailWidth: Int = 64
    public static let thumbnailHeight: Int = 36
    public static let expectedPixelCount: Int = thumbnailWidth * thumbnailHeight
    public static let defaultPixelDeltaThreshold: UInt8 = 12
    public static let defaultChangedRatioThreshold: Double = 0.015
    public static let defaultMADThreshold: Double = 0.008
    public static let defaultMinInterval: TimeInterval = 1.0
    public static let defaultHeartbeatInterval: TimeInterval = 15.0

    public var pixelDeltaThreshold: UInt8
    public var changedRatioThreshold: Double
    public var madThreshold: Double
    public var minInterval: TimeInterval
    public var heartbeatInterval: TimeInterval

    private var lastEmittedLuma: [UInt8]?
    private var lastEmittedDate: Date?

    public init(
        pixelDeltaThreshold: UInt8 = FrameDiffGate.defaultPixelDeltaThreshold,
        changedRatioThreshold: Double = FrameDiffGate.defaultChangedRatioThreshold,
        madThreshold: Double = FrameDiffGate.defaultMADThreshold,
        minInterval: TimeInterval = FrameDiffGate.defaultMinInterval,
        heartbeatInterval: TimeInterval = FrameDiffGate.defaultHeartbeatInterval
    ) {
        self.pixelDeltaThreshold = pixelDeltaThreshold
        self.changedRatioThreshold = changedRatioThreshold
        self.madThreshold = madThreshold
        self.minInterval = minInterval
        self.heartbeatInterval = heartbeatInterval
    }

    /// Evaluates whether the new 64×36 grayscale luma buffer should be emitted.
    /// Updates internal reference state whenever a frame is accepted for emission.
    public mutating func evaluate(
        luma64x36: [UInt8],
        now: Date = Date(),
        changedRatioThreshold overrideChangedRatio: Double? = nil,
        madThreshold overrideMAD: Double? = nil,
        minInterval overrideMinInterval: TimeInterval? = nil,
        heartbeatInterval overrideHeartbeat: TimeInterval? = nil
    ) -> FrameDiffDecision {
        guard !luma64x36.isEmpty else {
            return FrameDiffDecision(
                shouldEmit: false,
                changedRatio: 0,
                meanAbsDiff: 0,
                reason: "empty_frame"
            )
        }

        guard let previous = lastEmittedLuma, previous.count == luma64x36.count else {
            lastEmittedLuma = luma64x36
            lastEmittedDate = now
            return FrameDiffDecision(
                shouldEmit: true,
                changedRatio: 1.0,
                meanAbsDiff: 1.0,
                reason: "initial_frame"
            )
        }

        let effectiveChangedThreshold = overrideChangedRatio ?? changedRatioThreshold
        let effectiveMADThreshold = overrideMAD ?? madThreshold
        let effectiveMinInterval = max(0, overrideMinInterval ?? minInterval)
        let effectiveHeartbeatInterval = max(effectiveMinInterval, overrideHeartbeat ?? heartbeatInterval)

        let deltaThresholdInt = Int(pixelDeltaThreshold)
        var changedPixels = 0
        var totalAbsDiff = 0
        let count = luma64x36.count

        for i in 0..<count {
            let diff = abs(Int(luma64x36[i]) - Int(previous[i]))
            totalAbsDiff += diff
            if diff > deltaThresholdInt {
                changedPixels += 1
            }
        }

        let changedRatio = Double(changedPixels) / Double(count)
        let meanAbsDiff = Double(totalAbsDiff) / (Double(count) * 255.0)
        let rawElapsed = lastEmittedDate.map { now.timeIntervalSince($0) } ?? .infinity
        // Treat backward wall-clock jumps (NTP/manual adjustment) as unthrottled so vision never wedges.
        let elapsed = rawElapsed < 0 ? .infinity : rawElapsed

        if elapsed < effectiveMinInterval {
            return FrameDiffDecision(
                shouldEmit: false,
                changedRatio: changedRatio,
                meanAbsDiff: meanAbsDiff,
                reason: "debounced_min_interval"
            )
        }

        if changedRatio >= effectiveChangedThreshold {
            lastEmittedLuma = luma64x36
            lastEmittedDate = now
            return FrameDiffDecision(
                shouldEmit: true,
                changedRatio: changedRatio,
                meanAbsDiff: meanAbsDiff,
                reason: "changed_pixel_ratio"
            )
        }

        if meanAbsDiff >= effectiveMADThreshold {
            lastEmittedLuma = luma64x36
            lastEmittedDate = now
            return FrameDiffDecision(
                shouldEmit: true,
                changedRatio: changedRatio,
                meanAbsDiff: meanAbsDiff,
                reason: "mean_abs_diff"
            )
        }

        if elapsed >= effectiveHeartbeatInterval {
            lastEmittedLuma = luma64x36
            lastEmittedDate = now
            return FrameDiffDecision(
                shouldEmit: true,
                changedRatio: changedRatio,
                meanAbsDiff: meanAbsDiff,
                reason: "heartbeat"
            )
        }

        return FrameDiffDecision(
            shouldEmit: false,
            changedRatio: changedRatio,
            meanAbsDiff: meanAbsDiff,
            reason: "unchanged"
        )
    }

    /// Forces a baseline update (used after an explicit on-demand single-shot inspection)
    /// and returns the computed diff metrics against the prior baseline.
    public mutating func forceRecordBaseline(
        luma64x36: [UInt8],
        now: Date = Date()
    ) -> (changedRatio: Double, meanAbsDiff: Double) {
        guard !luma64x36.isEmpty else {
            return (0, 0)
        }
        guard let previous = lastEmittedLuma, previous.count == luma64x36.count else {
            lastEmittedLuma = luma64x36
            lastEmittedDate = now
            return (1.0, 1.0)
        }

        let deltaThresholdInt = Int(pixelDeltaThreshold)
        var changedPixels = 0
        var totalAbsDiff = 0
        let count = luma64x36.count
        for i in 0..<count {
            let diff = abs(Int(luma64x36[i]) - Int(previous[i]))
            totalAbsDiff += diff
            if diff > deltaThresholdInt {
                changedPixels += 1
            }
        }

        lastEmittedLuma = luma64x36
        lastEmittedDate = now
        return (
            changedRatio: Double(changedPixels) / Double(count),
            meanAbsDiff: Double(totalAbsDiff) / (Double(count) * 255.0)
        )
    }

    public mutating func reset() {
        lastEmittedLuma = nil
        lastEmittedDate = nil
    }
}
