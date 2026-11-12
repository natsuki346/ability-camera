import Foundation

@main
struct CameraCoordinateTests {
    static func main() {
        precondition(FaceDirection.version(of: [:]) == 1)
        precondition(FaceDirection.version(of: ["direction_version": 2]) == 2)
        let back = FaceDirection.personRelativePose(yaw: 12, pitch: -4, roll: 7, analysisMirrored: false)
        precondition(back.yaw == -12 && back.pitch == -4 && back.roll == -7)

        let mirroredFront = FaceDirection.personRelativePose(yaw: 12, pitch: -4, roll: 7, analysisMirrored: true)
        precondition(mirroredFront.yaw == 12 && mirroredFront.pitch == -4 && mirroredFront.roll == 7)

        // Synthetic raw signs only: a person-right turn/tilt must normalize to
        // positive for an unmirrored rear/front feed and a mirrored front feed.
        precondition(FaceDirection.personRelativePose(yaw: -25, pitch: 8, roll: -18,
                                                       analysisMirrored: false).yaw == 25)
        precondition(FaceDirection.personRelativePose(yaw: -25, pitch: 8, roll: -18,
                                                       analysisMirrored: false).roll == 18)
        precondition(FaceDirection.personRelativePose(yaw: 25, pitch: 8, roll: 18,
                                                       analysisMirrored: true).yaw == 25)
        precondition(FaceDirection.personRelativePose(yaw: 25, pitch: 8, roll: 18,
                                                       analysisMirrored: true).roll == 18)

        let source: [String: Float] = ["browDownLeft": 0.2, "browDownRight": 0.8, "jawOpen": 0.4]
        let unmirrored = FaceDirection.personRelativeBlendshapes(source, analysisMirrored: false)
        precondition(unmirrored == source)
        let mirrored = FaceDirection.personRelativeBlendshapes(source, analysisMirrored: true)
        precondition(mirrored["browDownLeft"] == 0.8)
        precondition(mirrored["browDownRight"] == 0.2)
        precondition(mirrored["jawOpen"] == 0.4)

        let baselineCandidates = [
            FaceBaselineCameraCompatibility.Candidate(camera: "front", faceDirectionVersion: nil,
                                                       cameraOrientationVersion: nil, savedMs: 300),
            FaceBaselineCameraCompatibility.Candidate(camera: "wide", faceDirectionVersion: 2,
                                                       cameraOrientationVersion: 2, savedMs: 100),
            FaceBaselineCameraCompatibility.Candidate(camera: "ultra_wide", faceDirectionVersion: 2,
                                                       cameraOrientationVersion: 2, savedMs: 200),
        ]
        let crossCamera = FaceBaselineCameraCompatibility.select(from: baselineCandidates, targetCamera: "other",
                                                                  faceDirectionVersion: 2, cameraOrientationVersion: 2)
        precondition(crossCamera?.camera == "ultra_wide", "choose newest explicitly compatible baseline")
        let exactLegacy = FaceBaselineCameraCompatibility.select(from: baselineCandidates, targetCamera: "front",
                                                                  faceDirectionVersion: 2, cameraOrientationVersion: 2)
        precondition(exactLegacy?.camera == "front", "keep legacy baseline for its original camera")
        let noLegacyCross = FaceBaselineCameraCompatibility.select(from: [baselineCandidates[0]], targetCamera: "wide",
                                                                    faceDirectionVersion: 2, cameraOrientationVersion: 2)
        precondition(noLegacyCross == nil, "do not reuse legacy baseline across cameras without coordinate metadata")
        let wrongDirection = FaceBaselineCameraCompatibility.select(
            from: [FaceBaselineCameraCompatibility.Candidate(camera: "front", faceDirectionVersion: 1,
                                                              cameraOrientationVersion: 2, savedMs: 300)],
            targetCamera: "wide", faceDirectionVersion: 2, cameraOrientationVersion: 2)
        precondition(wrongDirection == nil, "do not share a baseline with a different left/right convention")
        let wrongOrientation = FaceBaselineCameraCompatibility.select(
            from: [FaceBaselineCameraCompatibility.Candidate(camera: "front", faceDirectionVersion: 2,
                                                              cameraOrientationVersion: 1, savedMs: 300)],
            targetCamera: "wide", faceDirectionVersion: 2, cameraOrientationVersion: 2)
        precondition(wrongOrientation == nil, "do not share a baseline with a different image orientation contract")
        let changedExactContract = FaceBaselineCameraCompatibility.select(
            from: [FaceBaselineCameraCompatibility.Candidate(camera: "front", faceDirectionVersion: 1,
                                                              cameraOrientationVersion: 2, savedMs: 300)],
            targetCamera: "front", faceDirectionVersion: 2, cameraOrientationVersion: 2)
        precondition(changedExactContract == nil, "do not use a baseline whose stored transform is known to differ")

        print("Camera coordinate normalization tests passed (math only; not device-side validation)")
    }
}
