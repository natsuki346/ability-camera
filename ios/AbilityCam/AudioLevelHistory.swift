import Foundation

/// メモリ上の短時間表示用。時刻はAudioAnalyzerが付けたCACurrentMediaTime基準。
struct AudioLevelSample: Equatable, Identifiable {
    let at: TimeInterval
    let rmsDB: Float

    var id: TimeInterval { at }
}

struct AudioLevelHistory {
    enum Freshness: Equatable { case waiting, current, stale(TimeInterval) }
    static let windowSeconds: TimeInterval = 20
    static let maximumSamples = 600
    static let maximumGap: TimeInterval = 0.2

    static func isMeasurementFresh(at measuredAt: TimeInterval, now: TimeInterval,
                                   staleAfter: TimeInterval) -> Bool {
        measuredAt.isFinite && measuredAt > 0 && now.isFinite && now >= measuredAt &&
            staleAfter.isFinite && staleAfter >= 0 && now - measuredAt <= staleAfter + 1e-9
    }

    /// Height fraction for the fixed -60...0 dBFS envelope scale used by the live bars.
    static func envelopeFraction(for dBFS: Float) -> Double {
        guard dBFS.isFinite else { return 0 }
        return min(max((Double(dBFS) + 60) / 60, 0), 1)
    }

    /// Horizontal position in the rolling window; the newest measured sample is at the right edge.
    static func windowFraction(at measurementTime: TimeInterval, latestAt: TimeInterval,
                               windowSeconds: TimeInterval = Self.windowSeconds) -> Double? {
        guard measurementTime.isFinite, latestAt.isFinite, windowSeconds.isFinite, windowSeconds > 0 else { return nil }
        let fraction = 1 - (latestAt - measurementTime) / windowSeconds
        guard fraction >= 0, fraction <= 1 else { return nil }
        return fraction
    }

    private(set) var samples: [AudioLevelSample] = []

    /// The window follows the newest measurement, not the UI redraw clock.
    var latestAt: TimeInterval? { samples.last?.at }

    /// Returns only measured samples in the visible window, retaining interruption boundaries.
    func visibleSegments(windowSeconds: TimeInterval = Self.windowSeconds) -> [[AudioLevelSample]] {
        guard let latestAt, windowSeconds.isFinite, windowSeconds > 0 else { return [] }
        let startAt = latestAt - windowSeconds
        return segments().compactMap { segment in
            let visible = segment.filter { $0.at >= startAt && $0.at <= latestAt }
            return visible.isEmpty ? nil : visible
        }
    }

    func freshness(at now: TimeInterval, staleAfter: TimeInterval) -> Freshness {
        guard let latest = samples.last else { return .waiting }
        let age = max(0, now - latest.at)
        return Self.isMeasurementFresh(at: latest.at, now: now, staleAfter: staleAfter) ? .current : .stale(age)
    }

    mutating func append(at: TimeInterval, rmsDB: Float) {
        guard at.isFinite, rmsDB.isFinite else { return }
        guard !samples.contains(where: { $0.at == at }) else { return }
        let sample = AudioLevelSample(at: at, rmsDB: rmsDB)
        let insertion = samples.partitioningIndex { $0.at > at }
        samples.insert(sample, at: insertion)
        guard let newest = samples.last?.at else { return }
        samples.removeAll { $0.at < newest - Self.windowSeconds }
        if samples.count > Self.maximumSamples {
            samples.removeFirst(samples.count - Self.maximumSamples)
        }
    }

    /// 実測点のみを返し、欠測を補間しない。大きな時間差では別の線分にする。
    func segments(maximumGap: TimeInterval = Self.maximumGap) -> [[AudioLevelSample]] {
        var result: [[AudioLevelSample]] = []
        for sample in samples {
            if let last = result.last?.last, sample.at - last.at > maximumGap {
                result.append([sample])
            } else if result.isEmpty {
                result.append([sample])
            } else {
                result[result.count - 1].append(sample)
            }
        }
        return result
    }
}

private extension Array {
    func partitioningIndex(where predicate: (Element) -> Bool) -> Int {
        var lower = 0
        var upper = count
        while lower < upper {
            let middle = (lower + upper) / 2
            if predicate(self[middle]) { upper = middle } else { lower = middle + 1 }
        }
        return lower
    }
}
