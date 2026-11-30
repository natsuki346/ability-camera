import Foundation

struct FaceModelCoordinate: Codable, Equatable {
    let index: Int
    let x: Double
    let y: Double
}

/// Local-only person-specific geometry. Coordinates are normalized to the detected face oval;
/// no image, frame, texture, or identity embedding is retained.
struct RegisteredFaceModel: Codable, Equatable {
    let landmarks: [FaceModelCoordinate]
    let faceAspectRatio: Double
    let coordinateVersion: Int
    let orientationVersion: Int
    let sourceCamera: String

    var isUsable: Bool {
        guard faceAspectRatio.isFinite, faceAspectRatio > 0,
              coordinateVersion == FaceDirection.version,
              orientationVersion == CameraManager.orientationVersion else { return false }
        let indexed = Dictionary(landmarks.map { ($0.index, $0) }, uniquingKeysWith: { first, _ in first })
        return MeshTopology.modelLandmarkIndices.allSatisfy { index in
            guard let point = indexed[index] else { return false }
            return point.x.isFinite && point.y.isFinite
        }
    }

    func modelPoints(in bounds: CGRect) -> [Int: CGPoint]? {
        guard isUsable else { return nil }
        let target = CGRect(x: bounds.minX + bounds.width * 0.18, y: bounds.minY + bounds.height * 0.09,
                            width: bounds.width * 0.64, height: bounds.height * 0.82)
        let height = min(target.height, target.width / faceAspectRatio)
        let width = height * faceAspectRatio
        let fitted = CGRect(x: target.midX - width / 2, y: target.midY - height / 2,
                            width: width, height: height)
        return Dictionary(uniqueKeysWithValues: landmarks.map { item in
            (item.index, CGPoint(x: fitted.minX + item.x * fitted.width,
                                 y: fitted.minY + item.y * fitted.height))
        })
    }
}

/// A profile-linked setup scan. Landmark coordinates are transient here and are moved to Person.faceModel;
/// historical scan entries retain only aggregate features and acquisition quality.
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
    var faceModel: RegisteredFaceModel? = nil

    var detectionRatio: Double? {
        guard analyzedFrames > 0 else { return nil }
        return Double(faceDetectedFrames) / Double(analyzedFrames)
    }

    init(id: String = UUID().uuidString.lowercased(), startedAtMs: Int64, endedAtMs: Int64,
         durationS: Double, analyzedFrames: Int, faceDetectedFrames: Int,
         camera: String, outcome: Outcome, method: String = "MediaPipe Face Landmarker",
         features: [String: BaselineRecord.Stat]? = nil, coordinateVersion: Int? = nil,
         orientationVersion: Int? = nil, faceModel: RegisteredFaceModel? = nil) {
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
        self.faceModel = faceModel
    }

    func withoutFaceModel() -> FaceRegistrationScan {
        FaceRegistrationScan(id: id, startedAtMs: startedAtMs, endedAtMs: endedAtMs,
                             durationS: durationS, analyzedFrames: analyzedFrames,
                             faceDetectedFrames: faceDetectedFrames, camera: camera,
                             outcome: outcome, method: method, features: features,
                             coordinateVersion: coordinateVersion, orientationVersion: orientationVersion)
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
    private struct PointSum { var x: Double = 0; var y: Double = 0; var count: Int = 0 }
    private var modelPointSums: [Int: PointSum] = [:]
    private var faceAspectRatios: [Double] = []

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

    mutating func addLandmarks(_ points: [CGPoint], imageSize: CGSize, captureHostTime: Double) {
        guard captureHostTime >= startedAtHost, captureHostTime <= startedAtHost + durationS,
              imageSize.width > 0, imageSize.height > 0,
              MeshTopology.modelLandmarkIndices.allSatisfy({ $0 < points.count }) else { return }
        let ovalIndices = MeshTopology.faceOvalLandmarks
        let oval = ovalIndices.map { points[$0] }
        guard let minX = oval.map(\.x).min(), let maxX = oval.map(\.x).max(),
              let minY = oval.map(\.y).min(), let maxY = oval.map(\.y).max(),
              maxX > minX, maxY > minY else { return }
        let aspect = (maxX - minX) * imageSize.width / ((maxY - minY) * imageSize.height)
        guard aspect.isFinite, aspect > 0 else { return }
        faceAspectRatios.append(aspect)
        for index in MeshTopology.modelLandmarkIndices {
            let point = points[index]
            guard point.x.isFinite, point.y.isFinite else { continue }
            var sum = modelPointSums[index, default: PointSum()]
            sum.x += Double((point.x - minX) / (maxX - minX))
            sum.y += Double((point.y - minY) / (maxY - minY))
            sum.count += 1
            modelPointSums[index] = sum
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
        let model: RegisteredFaceModel? = {
            guard outcome == nil || resolvedOutcome == .completed,
                  let ratio = faceAspectRatios.isEmpty ? nil : faceAspectRatios.reduce(0, +) / Double(faceAspectRatios.count),
                  MeshTopology.modelLandmarkIndices.allSatisfy({ (modelPointSums[$0]?.count ?? 0) > 0 }) else { return nil }
            let coordinates = MeshTopology.modelLandmarkIndices.sorted().compactMap { index -> FaceModelCoordinate? in
                guard let sum = modelPointSums[index], sum.count > 0 else { return nil }
                return FaceModelCoordinate(index: index, x: sum.x / Double(sum.count), y: sum.y / Double(sum.count))
            }
            let candidate = RegisteredFaceModel(landmarks: coordinates, faceAspectRatio: ratio,
                                                coordinateVersion: FaceDirection.version,
                                                orientationVersion: CameraManager.orientationVersion,
                                                sourceCamera: camera)
            return candidate.isUsable ? candidate : nil
        }()
        return FaceRegistrationScan(id: scanID, startedAtMs: startedAtMs, endedAtMs: endedAtMs,
                                    durationS: elapsed, analyzedFrames: analyzedFrames,
                                    faceDetectedFrames: faceDetectedFrames, camera: camera,
                                    outcome: resolvedOutcome, features: aggregates,
                                    coordinateVersion: FaceDirection.version,
                                    orientationVersion: CameraManager.orientationVersion,
                                    faceModel: model)
    }
}
