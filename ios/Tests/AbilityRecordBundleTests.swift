import Foundation

@main
enum AbilityRecordBundleTests {
    static func main() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let original = Data([
            "{\"schema\":\"ability-cam.ios.v0.2\",\"started_at_ms\":1234,\"person_id\":\"person-1\",\"future_header\":{\"keep\":true}}",
            "{\"type\":\"frame\",\"t_ms\":3000,\"face\":false,\"future_metric\":17}",
            "{\"type\":\"event\",\"kind\":\"mark\",\"t_ms\":2000,\"value\":\"分からない\",\"unknown_event_field\":[1,2]}",
            "{\"type\":\"future-row\",\"opaque\":\"preserve\"}"
        ].joined(separator: "\n").appending("\n").utf8)
        let record = FamilyRecord(id: "mark:2000", occurredAtMs: 2000, enteredAtMs: 2000, updatedAtMs: 5000,
            category: "家族の気づき・解釈", observed: "母の声で顔を上げた", interpretation: "顔を向けたように見えた",
            evidence: "目元の動き", scene: "食事", action: "体勢を支えた", afterChange: "分からない",
            interpreter: "母", enteredBy: "姉",
            inputSource: "relayed", interpretationState: "answered", observationState: "observed",
            occurredAtPrecision: "approximate", occurredAtNote: "呼びかけの少し後", eventAtMs: 1900,
            observationReference: FamilyObservationReference(recordingId: "1234", personId: "person-1", eventId: "mark:2000",
                rangeStartMs: 1000, rangeEndMs: 3000, acquisitionStatus: "フレーム2件・顔検出1件",
                analysisMethod: "MediaPipe保存済み結果", analysisConfiguration: ["direction_version": .integer(2)],
                unknownFields: ["reference_future": .string("keep")]),
            version: 2, reviewStatus: "unconfirmed",
            confirmations: [FamilyRecordConfirmation(version: 1, confirmedAtMs: 3500, confirmedBy: nil,
                unknownFields: ["confirmation_future": .string("preserve")])],
            history: [FamilyRecordRevision(version: 1, changedAtMs: 4000, category: nil, prompt: "声をかけた",
                interpretation: "分からない", action: nil, afterChange: nil, unknownFields: ["revision_future": .string("keep")])],
            unknownFields: ["family_future": .object(["array": .array([.integer(7), .bool(true)])])])
        let encoder = JSONEncoder()
        var independent = FamilyRecord(id: "family:note-1", recordKind: "family_note", occurredAtMs: nil,
            enteredAtMs: 2500, updatedAtMs: 2500, prompt: "呼びかけた後に声が出た", eventAtMs: 2100,
            observationReference: FamilyObservationReference(recordingId: "1234", personId: "person-1",
                rangeStartMs: 2000, rangeEndMs: 3000,
                acquisitionStatus: "フレーム2件", analysisMethod: "保存済みCam結果"),
            unknownFields: ["note_future": .string("preserve")])
        independent.voiceTranscription = FamilyVoiceTranscription(sessions: [FamilyVoiceTranscriptionSession(id: "voice-1",
            startedAtMs: 2200, endedAtMs: 2400, status: "recognized", originalText: "呼びかけた後に声が出た",
            inputMethod: "microphone_voice_note", recognitionMethod: "Apple Speech framework; on-device required", locale: "ja-JP",
            operatingSystemVersion: "test-os", modelVersion: nil)], savedText: "呼びかけた後に声が出た", declaredInputter: "母")
        independent.familyInterpretationMark = "分からない"
        let sidecar = (try encoder.encode(record) + Data([10])) + (try encoder.encode(independent) + Data([10]))

        let noFamilyPackage = try AbilityRecordBundle.encode(original: original, originalFileName: "cam.jsonl", family: nil)
        let noFamily = try AbilityRecordBundle.decode(noFamilyPackage)!
        precondition(noFamily.family == nil && noFamily.original == original)

        let package = try AbilityRecordBundle.encode(original: original, originalFileName: "cam.jsonl", family: sidecar)
        let content = try AbilityRecordBundle.decode(package)!
        precondition(content.manifest.recordingId == "1234")
        precondition(content.manifest.formatVersion == AbilityRecordBundle.formatVersion)
        precondition(content.manifest.includedFiles.count == 2)
        precondition(content.original == original, "original JSONL bytes changed")
        let restoredURL = try AbilityRecordBundle.restore(content, root: root)
        let restoredBytes = try Data(contentsOf: restoredURL)
        let restoredSidecar = try Data(contentsOf: FamilyRecordFile.url(for: restoredURL))
        precondition(restoredBytes == original, "restore modified original bytes")
        let restoredRecords = try FamilyRecordFile.load(for: restoredURL)
        let restoredRecord = restoredRecords.first(where: { $0.id == "mark:2000" })!
        let restoredIndependent = restoredRecords.first(where: { $0.id == "family:note-1" })!
        precondition(restoredRecords.count == 2 && restoredIndependent.recordKind == "family_note")
        precondition(restoredIndependent.occurredAtMs == nil && restoredIndependent.eventAtMs == 2100)
        precondition(restoredIndependent.prompt == "呼びかけた後に声が出た" && restoredIndependent.enteredAtMs == 2500)
        precondition(restoredIndependent.observationReference?.eventId == nil)
        precondition(restoredIndependent.unknownFields["note_future"] == FamilyJSONValue.string("preserve"))
        precondition(restoredIndependent.voiceTranscription?.sessions.first?.originalText == "呼びかけた後に声が出た")
        precondition(restoredIndependent.voiceTranscription?.sessions.first?.startedAtMs == 2200)
        precondition(restoredIndependent.voiceTranscription?.savedText == restoredIndependent.prompt)
        precondition(restoredIndependent.voiceTranscription?.declaredInputter == "母")
        precondition(restoredIndependent.familyInterpretationMark == "分からない")
        precondition(restoredRecord.id == "mark:2000" && restoredRecord.action == "体勢を支えた" && restoredRecord.afterChange == "分からない")
        precondition(restoredRecord.observed == "母の声で顔を上げた" && restoredRecord.interpreter == "母" && restoredRecord.enteredBy == "姉")
        precondition(restoredRecord.scene == "食事" && restoredRecord.afterChange == "分からない")
        precondition(restoredRecord.inputSource == "relayed" && restoredRecord.occurredAtPrecision == "approximate")
        precondition(restoredRecord.eventAtMs == 1900 && restoredRecord.occurredAtMs == 2000)
        precondition(restoredRecord.interpretationState == "answered" && restoredRecord.observationState == "observed")
        precondition(restoredRecord.observationReference?.recordingId == "1234" && restoredRecord.observationReference?.personId == "person-1")
        precondition(restoredRecord.observationReference?.rangeStartMs == 1000 && restoredRecord.observationReference?.rangeEndMs == 3000)
        precondition(restoredRecord.observationReference?.analysisConfiguration["direction_version"] == FamilyJSONValue.integer(2))
        precondition(restoredRecord.observationReference?.unknownFields["reference_future"] == FamilyJSONValue.string("keep"))
        precondition(restoredRecord.version == 2 && restoredRecord.reviewStatus == "unconfirmed")
        precondition(restoredRecord.confirmations.count == 1 && restoredRecord.confirmations[0].version == 1)
        precondition(restoredRecord.confirmations[0].confirmedAtMs == 3500 && restoredRecord.confirmations[0].confirmedBy == nil)
        precondition(restoredRecord.confirmations[0].unknownFields["confirmation_future"] == FamilyJSONValue.string("preserve"))
        precondition(restoredRecord.history.count == 1 && restoredRecord.history[0].prompt == "声をかけた")
        precondition(restoredRecord.history[0].version == 1)
        precondition(restoredRecord.history[0].unknownFields["revision_future"] == FamilyJSONValue.string("keep"))
        precondition(restoredRecord.unknownFields["family_future"] != nil)
        precondition(tryIdentity(restoredURL, original: original, family: restoredSidecar) == content.manifest.recordingId)

        let identity = try AbilityRecordBundle.identity(original: original, fileName: "cam.jsonl", family: sidecar)
        precondition(AbilityRecordBundle.reimportDisposition(existing: identity, incoming: identity) == .alreadyImported)
        let originalOnlyIdentity = try AbilityRecordBundle.identity(original: original, fileName: "cam.jsonl", family: nil)
        precondition(AbilityRecordBundle.reimportDisposition(existing: originalOnlyIdentity, incoming: identity) == .enrichedWithFamily)
        var changedFamilyRecord = record; changedFamilyRecord.action = "別の対応"
        let changedFamily = try encoder.encode(changedFamilyRecord) + Data([10])
        let changedIdentity = try AbilityRecordBundle.identity(original: original, fileName: "cam.jsonl", family: changedFamily)
        precondition(AbilityRecordBundle.reimportDisposition(existing: identity, incoming: changedIdentity) == .conflict)
        var changedOriginal = original; changedOriginal.append(Data(" ".utf8))
        let changedOriginalIdentity = try AbilityRecordBundle.identity(original: changedOriginal, fileName: "cam.jsonl", family: sidecar)
        precondition(AbilityRecordBundle.reimportDisposition(existing: identity, incoming: changedOriginalIdentity) == .conflict)

        var corrupted = package; corrupted[corrupted.count - 1] ^= 0xff
        precondition(throwsBundleError { try AbilityRecordBundle.decode(corrupted) })
        precondition(throwsBundleError { try AbilityRecordBundle.decode(Data(package.dropLast(3))) })
        let detached = try encoder.encode(FamilyRecord(id: "mark:9999", occurredAtMs: 9999)) + Data([10])
        precondition(throwsBundleError { try AbilityRecordBundle.encode(original: original, originalFileName: "cam.jsonl", family: detached) })
        precondition(throwsBundleError { try AbilityRecordBundle.encode(original: original, originalFileName: "cam.jsonl", family: Data("{bad json}\n".utf8)) })
        let duplicate = (try encoder.encode(record) + Data([10])) + (try encoder.encode(record) + Data([10]))
        precondition(throwsBundleError { try AbilityRecordBundle.encode(original: original, originalFileName: "cam.jsonl", family: duplicate) })
        var mismatchedReference = record
        mismatchedReference.observationReference?.recordingId = "different-recording"
        let mismatchedFamily = try encoder.encode(mismatchedReference) + Data([10])
        precondition(throwsBundleError { try AbilityRecordBundle.encode(original: original, originalFileName: "cam.jsonl", family: mismatchedFamily) })
        precondition(restoredSidecar == content.family, "family JSONL bytes changed")

        let marklessOriginal = Data([
            "{\"schema\":\"ability-cam.ios.v0.2\",\"started_at_ms\":1234,\"person_id\":\"person-1\"}",
            "{\"type\":\"frame\",\"t_ms\":3000,\"face\":false}"
        ].joined(separator: "\n").appending("\n").utf8)
        let marklessNote = FamilyRecord(id: "family:markless-note", recordKind: "family_note", enteredAtMs: 5000,
            prompt: "後から口元の動きに気づいた", eventAtMs: 2900,
            observationReference: FamilyObservationReference(recordingId: "1234", personId: "person-1",
                rangeStartMs: 2000, rangeEndMs: 3000, acquisitionStatus: "保存フレームあり"))
        let marklessSidecar = try encoder.encode(marklessNote) + Data([10])
        let marklessPackage = try AbilityRecordBundle.encode(original: marklessOriginal,
            originalFileName: "markless.jsonl", family: marklessSidecar)
        let marklessRestored = try AbilityRecordBundle.decode(marklessPackage)!
        precondition(marklessRestored.original == marklessOriginal && marklessRestored.family == marklessSidecar,
            "independent family record did not round-trip for a Cam recording without marks")

        print("Ability record bundle export/import, hash, no-family, mismatch, corruption, duplicate, and unknown-field tests passed")
    }

    private static func tryIdentity(_ url: URL, original: Data, family: Data) -> String {
        (try? AbilityRecordBundle.identity(original: original, fileName: url.lastPathComponent, family: family).recordingId) ?? ""
    }

    private static func throwsBundleError(_ operation: () throws -> Any?) -> Bool {
        do { _ = try operation(); return false } catch { return true }
    }
}
