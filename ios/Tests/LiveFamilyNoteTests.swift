import Foundation

@main
enum LiveFamilyNoteTests {
    static func main() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("capture.jsonl")
        let original = Data("{\"schema\":\"ability-cam.ios.v0.2\"}\n".utf8)
        try original.write(to: source)

        let target = LiveFamilyNoteTarget.make(sourceURL: source, recordingId: "record-1", personId: "person-1",
            sessionStartedAtMs: 1_000, eventAtMs: 50_000, latestCameraAtMs: 51_000, microphoneAvailable: true)
        let record = target.record
        let reference = record.observationReference!
        precondition(record.recordKind == "family_note" && record.eventAtMs == 50_000)
        precondition(record.enteredAtMs == nil, "save time must not be guessed at capture time")
        precondition(reference.recordingId == "record-1" && reference.personId == "person-1")
        precondition(reference.eventId == record.id && reference.rangeStartMs == 20_000 && reference.rangeEndMs == 50_000)
        precondition(reference.acquisitionStatus?.contains("未来のデータは含めません") == true)
        precondition(reference.acquisitionStatus?.contains("カメラ解析の取得状況不明") == true,
                     "camera results newer than the tap time must not be treated as available")

        let voiceSession = FamilyVoiceTranscriptionSession(id: "voice-1", startedAtMs: 49_000,
            endedAtMs: 50_000, status: "recognized", originalText: "お水を飲みました", inputMethod: "microphone_voice_note",
            recognitionMethod: "Apple Speech framework; on-device required", locale: "ja-JP",
            operatingSystemVersion: "test", modelVersion: nil)
        let submission = LiveFamilyNoteSubmission(protocolVersion: LiveFamilyNoteSubmission.currentProtocolVersion,
            operationID: "7a872122-29d0-44d0-8b1e-0a32b4f67e9e", subjectID: "person-1", sessionID: "record-1",
            capturedAtMs: 50_000, body: "お水を飲みました", inputMethod: "microphone_voice_note",
            voiceTranscription: FamilyVoiceTranscription(sessions: [voiceSession], savedText: "お水を飲みました", declaredInputter: "家族"))
        let roundTrip = try JSONDecoder().decode(LiveFamilyNoteSubmission.self,
            from: JSONEncoder().encode(submission))
        precondition(roundTrip == submission, "submission fields and voice provenance must survive wire encoding")
        var acquiredRange = reference
        acquiredRange.includeRecordedFrame(at: 51_000, noLaterThan: 55_000)
        precondition(acquiredRange.rangeEndMs == 51_000 && acquiredRange.acquisitionStatus?.contains("未取得の未来データは含めません") == true)
        acquiredRange.includeRecordedFrame(at: 56_000, noLaterThan: 55_000)
        precondition(acquiredRange.rangeEndMs == 51_000, "a frame after save time was included")

        var saved = record
        saved.prompt = "ライブ中の気づき"
        saved.enteredAtMs = 60_000
        saved.updatedAtMs = 60_000
        try FamilyRecordFile.save(saved, for: target.sourceURL)
        try FamilyRecordFile.save(saved, for: target.sourceURL) // retry uses the same stable ID
        let loaded = try FamilyRecordFile.load(for: source)
        precondition(loaded.count == 1 && loaded[0].id == record.id && loaded[0].prompt == "ライブ中の気づき")
        precondition(loaded[0].eventAtMs == 50_000 && loaded[0].enteredAtMs == 60_000)
        precondition(loaded[0].observationReference == reference)
        let rereadSource = try Data(contentsOf: source)
        precondition(rereadSource == original, "family note changed the immutable Cam JSONL")
        print("Live family note target, frozen timing, identity, retry, and original preservation passed")
    }
}
