import Foundation

@main
enum FaceRegistrationTests {
    static func main() throws {
        var scan = FaceRegistrationAccumulator(startedAtMs: 10_000, startedAtHost: 5, camera: "front")
        scan.addResult(faceDetected: true, captureHostTime: 4.99) // before start
        scan.addResult(faceDetected: true, captureHostTime: 5)
        scan.addResult(faceDetected: false, captureHostTime: 6)
        scan.addResult(faceDetected: true, captureHostTime: 35.01) // after 30-second window
        let progress = scan.progress(nowHostTime: 7)
        precondition(progress.analyzedFrames == 2 && progress.faceDetectedFrames == 1)
        precondition(progress.detectionRatio == 0.5)

        let completed = scan.finish(endedAtMs: 40_000, nowHostTime: 35)
        precondition(completed.outcome == .completed && completed.durationS == 30)
        precondition(completed.detectionRatio == 0.5 && completed.camera == "front")
        let decoded = try JSONDecoder().decode(FaceRegistrationScan.self, from: JSONEncoder().encode(completed))
        precondition(decoded == completed, "scan data must round-trip")

        var featureScan = FaceRegistrationAccumulator(startedAtMs: 100_000, startedAtHost: 100, camera: "front")
        for index in 0..<40 {
            featureScan.addResult(faceDetected: true, captureHostTime: 100 + Double(index) / 2)
            featureScan.addFeatures([.mouthSmile: 0.2 + Double(index % 3) * 0.01], captureHostTime: 100 + Double(index) / 2)
        }
        let withFeatures = featureScan.finish(endedAtMs: 130_000, nowHostTime: 130)
        precondition(withFeatures.features?[Metric.mouthSmile.rawValue]?.n == 40)
        precondition(withFeatures.coordinateVersion == FaceDirection.version)
        precondition(withFeatures.orientationVersion == CameraManager.orientationVersion)
        let featureRoundTrip = try JSONDecoder().decode(FaceRegistrationScan.self, from: JSONEncoder().encode(withFeatures))
        precondition(featureRoundTrip.features == withFeatures.features, "aggregated features and transform versions persist")
        let separate = FaceRegistrationScan(startedAtMs: 40_000, endedAtMs: 70_000, durationS: 30,
            analyzedFrames: 3, faceDetectedFrames: 3, camera: "front", outcome: .completed)
        let history = FaceRegistrationHistory.upserting(separate, into: [completed])
        precondition(history.count == 2, "a distinct scan is a separate acquisition sample")
        precondition(FaceRegistrationHistory.upserting(separate, into: history).count == 2,
                     "retrying one stable scan ID must not duplicate it")

        let empty = FaceRegistrationAccumulator(startedAtMs: 20_000, startedAtHost: 50, camera: "wide")
            .finish(endedAtMs: 25_000, nowHostTime: 55)
        precondition(empty.outcome == .incomplete && empty.detectionRatio == nil)
        let interrupted = scan.finish(endedAtMs: 15_000, nowHostTime: 10, outcome: .interrupted)
        precondition(interrupted.outcome == .interrupted && interrupted.durationS == 5)

        var beforeSwitch = FaceRegistrationAccumulator(startedAtMs: 80_000, startedAtHost: 80,
                                                       durationS: 30, camera: "front")
        beforeSwitch.addResult(faceDetected: true, captureHostTime: 80)
        let switched = beforeSwitch.finish(endedAtMs: 84_000, nowHostTime: 84, outcome: .interrupted)
        precondition(switched.outcome == .interrupted && switched.camera == "front")
        precondition(switched.analyzedFrames == 1 && switched.durationS == 4)

        var afterSwitch = FaceRegistrationAccumulator(startedAtMs: 84_000, startedAtHost: 84,
                                                      durationS: 30, camera: "wide")
        afterSwitch.addResult(faceDetected: true, captureHostTime: 83.99) // delayed old-camera result
        afterSwitch.addResult(faceDetected: false, captureHostTime: 84)
        let newCameraScan = afterSwitch.finish(endedAtMs: 114_000, nowHostTime: 114)
        precondition(newCameraScan.camera == "wide" && newCameraScan.analyzedFrames == 1)
        precondition(newCameraScan.faceDetectedFrames == 0)
        print("Face registration timing, feature aggregates, coordinate versions, quality, outcome, and Codable tests passed")
    }
}
