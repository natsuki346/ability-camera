import Foundation

/// A profile-linked setup scan. Aggregate expression values may be retained; no image or landmarks.
struct FaceRegistrationScan: Codable, Equatable, Identifiable {
    enum Outcome: String, Codable {
        case completed
        case incomplete
        case interrupted
        case cancelled
    }

    let id: String
    let startedAtMs: Int64
    let endedAtMs: Int64
    let durationS: Double
    let analyzedFrames: Int
    let faceDetectedFrames: Int
    let camera: String
    let outcome: Outcome
    let method: String
    /// Aggregate expression features from this explicit setup scan; never landmarks or images.
    var features: [String: BaselineRecord.Stat]? = nil
    var coordinateVersion: Int? = nil
    var orientationVersion: Int? = nil

    var detectionRatio: Double? {
        guard analyzedFrames > 0 else { return nil }
        return Double(faceDetectedFrames) / Double(analyzedFrames)
    }

    init(id: String = UUID().uuidString.lowercased(), startedAtMs: Int64, endedAtMs: Int64,
         durationS: Double, analyzedFrames: Int, faceDetectedFrames: Int,
         camera: String, outcome: Outcome, method: String = "MediaPipe Face Landmarker",
         features: [String: BaselineRecord.Stat]? = nil, coordinateVersion: Int? = nil,
         orientationVersion: Int? = nil) {
        self.id = id
        self.startedAtMs = startedAtMs
        self.endedAtMs = endedAtMs
        self.durationS = max(0, durationS)
        self.analyzedFrames = max(0, analyzedFrames)
        self.faceDetectedFrames = min(max(0, faceDetectedFrames), max(0, analyzedFrames))
        self.camera = camera
        self.outcome = outcome
        self.method = method
        self.features = features
        self.coordinateVersion = coordinateVersion
        self.orientationVersion = orientationVersion
    }
}

struct FaceRegistrationProgress: Equatable {
    let elapsedS: Double
    let analyzedFrames: Int
    let faceDetectedFrames: Int

    var detectionRatio: Double? {
        guard analyzedFrames > 0 else { return nil }
        return Double(faceDetectedFrames) / Double(analyzedFrames)
    }
}

enum FaceRegistrationHistory {
    static func upserting(_ scan: FaceRegistrationScan, into history: [FaceRegistrationScan]) -> [FaceRegistrationScan] {
        var result = history
        if let index = result.firstIndex(where: { $0.id == scan.id }) { result[index] = scan }
        else { result.append(scan) }
        return result
    }
}

/// Counts returned face-analysis results in a fixed monotonic-time window.
/// A missing result is not counted as a face miss.
struct FaceRegistrationAccumulator {
    let scanID: String
    let startedAtMs: Int64
    let startedAtHost: Double
    let durationS: Double
    let camera: String
    private(set) var analyzedFrames = 0
    private(set) var faceDetectedFrames = 0
    private var values: [Metric: [Double]] = [:]

    init(scanID: String = UUID().uuidString.lowercased(), startedAtMs: Int64,
         startedAtHost: Double, durationS: Double = 30, camera: String) {
        self.scanID = scanID
        self.startedAtMs = startedAtMs
        self.startedAtHost = startedAtHost
        self.durationS = max(0, durationS)
        self.camera = camera
    }

    mutating func addResult(faceDetected: Bool, captureHostTime: Double) {
        guard captureHostTime >= startedAtHost,
              captureHostTime <= startedAtHost + durationS else { return }
        analyzedFrames += 1
        if faceDetected { faceDetectedFrames += 1 }
    }

    mutating func addFeatures(_ features: [Metric: Double], captureHostTime: Double) {
        guard captureHostTime >= startedAtHost, captureHostTime <= startedAtHost + durationS else { return }
        for (metric, value) in features where metric.isFace && !metric.blinkMasked && !metric.isGeometry && value.isFinite {
            values[metric, default: []].append(value)
        }
    }

    func progress(nowHostTime: Double) -> FaceRegistrationProgress {
        FaceRegistrationProgress(elapsedS: min(max(0, nowHostTime - startedAtHost), durationS),
                                 analyzedFrames: analyzedFrames, faceDetectedFrames: faceDetectedFrames)
    }

    func finish(endedAtMs: Int64, nowHostTime: Double, outcome: FaceRegistrationScan.Outcome? = nil) -> FaceRegistrationScan {
        let elapsed = min(max(0, nowHostTime - startedAtHost), durationS)
        let resolvedOutcome = outcome ?? (elapsed >= durationS ? .completed : .incomplete)
        let aggregates = Dictionary(uniqueKeysWithValues: values.compactMap { metric, samples -> (String, BaselineRecord.Stat)? in
            guard !samples.isEmpty else { return nil }
            let mean = samples.reduce(0, +) / Double(samples.count)
            let variance = samples.count > 1 ? samples.reduce(0) { $0 + pow($1 - mean, 2) } / Double(samples.count - 1) : 0
            return (metric.rawValue, BaselineRecord.Stat(n: samples.count,
                mean: (mean * 10000).rounded() / 10000, std: (sqrt(variance) * 10000).rounded() / 10000,
                insufficient: samples.count < 30))
        })
        return FaceRegistrationScan(id: scanID, startedAtMs: startedAtMs, endedAtMs: endedAtMs,
                                    durationS: elapsed, analyzedFrames: analyzedFrames,
                                    faceDetectedFrames: faceDetectedFrames, camera: camera,
                                    outcome: resolvedOutcome, features: aggregates,
                                    coordinateVersion: FaceDirection.version,
                                    orientationVersion: CameraManager.orientationVersion)
    }
}
