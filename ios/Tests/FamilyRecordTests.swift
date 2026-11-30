import Foundation

@main
enum FamilyRecordTests {
    static func main() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("cam.jsonl")
        let sourceBytes = Data("{\"type\":\"event\",\"kind\":\"mark\",\"t_ms\":1000}\n".utf8)
        try sourceBytes.write(to: original)
        let record = FamilyRecord(id: "mark:1000", occurredAtMs: 1000, enteredAtMs: 1200, updatedAtMs: 1200,
            category: "働きかけ・出来事", prompt: "声をかけた", observed: "母の声に顔を向けた",
            interpretation: "分からない", evidence: "目線がこちらを向いた", scene: "食事",
            interpreter: "母", enteredBy: "姉", inputSource: "relayed", interpretationState: "unknown",
            observationState: "unobservable", occurredAtPrecision: "approximate", occurredAtNote: "声かけの少し後",
            eventAtMs: 950,
            observationReference: FamilyObservationReference(recordingId: "cam-1", personId: "person-1", eventId: "mark:1000",
                rangeStartMs: 900, rangeEndMs: 1100, acquisitionStatus: "顔未検出のframeあり",
                analysisMethod: "保存済みMediaPipe結果", analysisConfiguration: ["direction_version": .integer(2)],
                unknownFields: ["future_reference": .string("keep")]))
        try FamilyRecordFile.save(record, for: original)
        let sidecar = FamilyRecordFile.url(for: original)
        var rawRecord = try JSONSerialization.jsonObject(with: Data(contentsOf: sidecar)) as! [String: Any]
        rawRecord["future_field"] = ["nested": [1, true, "kept"]]
        try (try JSONSerialization.data(withJSONObject: rawRecord) + Data([10])).write(to: sidecar)
        var amended = try FamilyRecordFile.load(for: original)[0]
        precondition(amended.occurredAtMs == 1000 && amended.enteredAtMs == 1200)
        precondition(amended.reviewStatus == "unconfirmed" && amended.version == 1)
        amended.interpretation = "顔をこちらに向けたように見えた"
        amended.interpreter = "母"
        amended.enteredBy = "姉"
        amended.action = "姿勢を支え直した"
        amended.afterChange = "不明"
        amended.updatedAtMs = 2400
        try FamilyRecordFile.save(amended, for: original)
        let reread = try FamilyRecordFile.load(for: original)
        precondition(reread.count == 1 && reread[0].interpretation == amended.interpretation && reread[0].action == amended.action && reread[0].afterChange == amended.afterChange, "edit/reload/export association was lost")
        precondition(reread[0].observed == "母の声に顔を向けた" && reread[0].evidence == "目線がこちらを向いた" && reread[0].scene == "食事")
        precondition(reread[0].interpreter == "母" && reread[0].enteredBy == "姉" && reread[0].inputSource == "relayed")
        precondition(reread[0].interpretationState == "unknown" && reread[0].observationState == "unobservable")
        precondition(reread[0].occurredAtPrecision == "approximate" && reread[0].occurredAtNote == "声かけの少し後")
        precondition(reread[0].eventAtMs == 950 && reread[0].occurredAtMs == 1000)
        precondition(reread[0].observationReference?.recordingId == "cam-1" && reread[0].observationReference?.personId == "person-1")
        precondition(reread[0].observationReference?.analysisConfiguration["direction_version"] == .integer(2))
        precondition(reread[0].observationReference?.unknownFields["future_reference"] == .string("keep"))
        precondition(reread[0].history.count == 1 && reread[0].history[0].interpretation == "分からない", "prior edit history was lost")
        precondition(reread[0].version == 2 && reread[0].reviewStatus == "unconfirmed")
        precondition(reread[0].history[0].observed == "母の声に顔を向けた" && reread[0].history[0].inputSource == "relayed")
        precondition(reread[0].unknownFields["future_field"] != nil, "unknown family fields were lost")
        let rereadOriginal = try Data(contentsOf: original)
        precondition(rereadOriginal == sourceBytes, "family edit modified original observation JSONL")
        let exported = try Data(contentsOf: sidecar)
        precondition(String(decoding: exported, as: UTF8.self).contains("mark:1000"))

        var independent = FamilyRecord(id: "family:stable-note-id", recordKind: "family_note", occurredAtMs: nil,
            enteredAtMs: 3000, updatedAtMs: 3000, prompt: "呼びかけた後に声が出た", eventAtMs: 2500,
            observationReference: FamilyObservationReference(recordingId: "cam-1", personId: "person-1",
                acquisitionStatus: "対象時刻のフレーム記録あり"),
            unknownFields: ["future_note": .string("keep")])
        independent.familyInterpretationMark = "快"
        independent.voiceTranscription = FamilyVoiceTranscription(sessions: [FamilyVoiceTranscriptionSession(id: "voice-1",
            startedAtMs: 2800, endedAtMs: 4900, status: "recognized", originalText: "少し休もうか",
            inputMethod: "microphone_voice_note", recognitionMethod: "Apple Speech framework; on-device required", locale: "ja-JP",
            operatingSystemVersion: "test-os", modelVersion: nil)], savedText: "少し休もうか", declaredInputter: "姉")
        let draftsURL = root.appendingPathComponent("family-note-drafts.json")
        try FamilyNoteDraftStore.save(independent, for: original, at: draftsURL)
        guard let recoveredDraft = FamilyNoteDraftStore.loadAll(at: draftsURL).first else {
            preconditionFailure("live memo draft was not recoverable")
        }
        precondition(recoveredDraft.id == independent.id && recoveredDraft.sourceFile == original.lastPathComponent)
        precondition(recoveredDraft.record.observationReference?.recordingId == "cam-1")
        precondition(recoveredDraft.record.voiceTranscription?.sessions.first?.originalText == nil, "draft kept the raw recognition text")
        precondition(recoveredDraft.record.voiceTranscription?.sessions.first?.startedAtMs == 2800)
        do { let t = String(decoding: try Data(contentsOf: draftsURL), as: UTF8.self); precondition(!t.contains("originalText")) }
        FamilyNoteDraftStore.remove(id: independent.id, at: draftsURL)
        precondition(FamilyNoteDraftStore.loadAll(at: draftsURL).isEmpty, "discard must remove only the recoverable local draft")
        try FamilyRecordFile.save(independent, for: original)
        var notes = try FamilyRecordFile.load(for: original)
        precondition(notes.count == 2 && notes.first(where: { $0.id == independent.id })?.occurredAtMs == nil)
        precondition(notes.first(where: { $0.id == independent.id })?.eventAtMs == 2500)
        var editedIndependent = notes.first(where: { $0.id == independent.id })!
        editedIndependent.action = "姿勢を整えた"
        editedIndependent.updatedAtMs = 4000
        try FamilyRecordFile.save(editedIndependent, for: original)
        notes = try FamilyRecordFile.load(for: original)
        let rereadIndependent = notes.first(where: { $0.id == independent.id })!
        precondition(notes.count == 2, "saving or retrying created a duplicate independent record")
        precondition(rereadIndependent.recordKind == "family_note" && rereadIndependent.eventAtMs == 2500)
        precondition(rereadIndependent.observationReference?.eventId == nil, "independent family note was given a fabricated Cam event id")
        precondition(rereadIndependent.enteredAtMs == 3000 && rereadIndependent.action == "姿勢を整えた")
        precondition(rereadIndependent.history.count == 1 && rereadIndependent.history[0].action == nil)
        precondition(rereadIndependent.version == 2 && rereadIndependent.reviewStatus == "unconfirmed")
        precondition(rereadIndependent.unknownFields["future_note"] == .string("keep"))
        precondition(rereadIndependent.voiceTranscription?.sessions.first?.startedAtMs == 2800)
        precondition(rereadIndependent.voiceTranscription?.sessions.first?.endedAtMs == 4900)
        precondition(rereadIndependent.voiceTranscription?.sessions.first?.originalText == nil, "raw recognition text was saved")
        precondition(rereadIndependent.voiceTranscription?.sessions.first?.locale == "ja-JP")
        precondition(rereadIndependent.voiceTranscription?.sessions.first?.operatingSystemVersion == "test-os")
        precondition(rereadIndependent.voiceTranscription?.savedText == "少し休もうか")
        precondition(rereadIndependent.voiceTranscription?.declaredInputter == "姉")
        precondition(rereadIndependent.familyInterpretationMark == "快", "optional family interpretation mark was lost")
        precondition(FamilyVoiceTranscriptText.replacingLatestPartial(previousText: "前の文章", latestPartial: "こんにちは") == "前の文章\nこんにちは")
        let interrupted = FamilyVoiceTranscription(sessions: [
            FamilyVoiceTranscriptionSession(id: "active", startedAtMs: 1, endedAtMs: nil, status: "recording",
                originalText: "途中", inputMethod: "microphone_voice_note", recognitionMethod: "on-device", locale: "ja-JP",
                operatingSystemVersion: nil, modelVersion: nil)], savedText: nil, declaredInputter: nil)
            .markingUnfinishedSessionsInterrupted()
        precondition(interrupted.sessions[0].status == "interrupted" && interrupted.sessions[0].endedAtMs == nil,
                     "recovery must report interruption without inventing an end time")
        var editedVoice = rereadIndependent
        editedVoice.prompt = "少し休もうか、と母が言った"
        var voiceProvenance = editedVoice.voiceTranscription!
        voiceProvenance.savedText = editedVoice.prompt
        editedVoice.voiceTranscription = voiceProvenance
        editedVoice.updatedAtMs = 4100
        try FamilyRecordFile.save(editedVoice, for: original)
        let reloadedVoice = try FamilyRecordFile.load(for: original).first(where: { $0.id == independent.id })!
        precondition(reloadedVoice.voiceTranscription?.sessions.first?.originalText == nil)
        precondition(reloadedVoice.voiceTranscription?.savedText == "少し休もうか、と母が言った")
        precondition(reloadedVoice.history.last?.unknownFields["voiceTranscription"] != nil, "prior transcription metadata was not versioned")
        let confirmedV2 = try FamilyRecordFile.confirm(reloadedVoice, confirmedBy: nil, for: original, confirmedAtMs: 4500)
        precondition(confirmedV2.reviewStatus == "confirmed" && confirmedV2.confirmations.last?.version == 3)
        precondition(confirmedV2.confirmations.last?.confirmedAtMs == 4500 && confirmedV2.confirmations.last?.confirmedBy == nil)
        let reloadedV2 = try FamilyRecordFile.load(for: original).first(where: { $0.id == independent.id })!
        precondition(reloadedV2.reviewStatus == "confirmed" && reloadedV2.confirmations[0].version == 3,
            "confirmation was lost after reload")
        var changedAfterConfirmation = reloadedV2
        changedAfterConfirmation.afterChange = "少し姿勢を変えた"
        changedAfterConfirmation.updatedAtMs = 4700
        try FamilyRecordFile.save(changedAfterConfirmation, for: original)
        let pendingV3 = try FamilyRecordFile.load(for: original).first(where: { $0.id == independent.id })!
        precondition(pendingV3.version == 4 && pendingV3.reviewStatus == "unconfirmed")
        precondition(pendingV3.confirmations.count == 1 && pendingV3.confirmations[0].version == 3)
        let confirmedV3 = try FamilyRecordFile.confirm(pendingV3, confirmedBy: "親", for: original, confirmedAtMs: 5000)
        precondition(confirmedV3.confirmations.count == 2 && confirmedV3.confirmations[1].version == 4)
        precondition(confirmedV3.confirmations[1].confirmedBy == "親")
        let duplicateConfirmation = try FamilyRecordFile.confirm(confirmedV3, confirmedBy: "親", for: original, confirmedAtMs: 5100)
        precondition(duplicateConfirmation.confirmations.count == 2, "repeated confirmation duplicated the same-version confirmation")
        let finalOriginalBytes = try Data(contentsOf: original)
        precondition(finalOriginalBytes == sourceBytes, "independent family record modified original Cam JSONL")

        let oldOriginal = root.appendingPathComponent("old.jsonl")
        try sourceBytes.write(to: oldOriginal)
        let oldSidecar = Data("{\"id\":\"mark:1000\",\"occurredAtMs\":1000,\"interpretation\":\"家族の印\",\"future_legacy\":true}\n".utf8)
        try oldSidecar.write(to: FamilyRecordFile.url(for: oldOriginal))
        var oldRecord = try FamilyRecordFile.load(for: oldOriginal)[0]
        precondition(oldRecord.interpretationState == nil && oldRecord.observationState == nil && oldRecord.enteredAtMs == nil)
        precondition(oldRecord.reviewStatus == nil && oldRecord.confirmations.isEmpty, "legacy record was implicitly marked unconfirmed or confirmed")
        oldRecord.observed = "後から聞いた内容"
        try FamilyRecordFile.save(oldRecord, for: oldOriginal)
        let rereadOld = try FamilyRecordFile.load(for: oldOriginal)[0]
        precondition(rereadOld.observed == "後から聞いた内容" && rereadOld.unknownFields["future_legacy"] == .bool(true))

        try recognitionOriginalPolicy(root: root, sourceBytes: sourceBytes)
        print("Family record round-trip and acquisition-state tests passed")
    }

    static func voiceSession(_ id: String, _ text: String) -> FamilyVoiceTranscriptionSession {
        FamilyVoiceTranscriptionSession(id: id, startedAtMs: 10_000, endedAtMs: 12_000, status: "recognized", originalText: text,
            inputMethod: "microphone_voice_note", recognitionMethod: "Apple Speech framework; on-device required",
            locale: "ja-JP", operatingSystemVersion: "test-os", modelVersion: nil)
    }

    /// 認識の原文（originalText）：初めは残さない・検証用の設定がオンなら残す・すでに保存した分は書き換えない
    static func recognitionOriginalPolicy(root: URL, sourceBytes: Data) throws {
        func voiceNote(_ id: String, sessions: [FamilyVoiceTranscriptionSession], text: String) -> FamilyRecord {
            var note = FamilyRecord(id: id, recordKind: "family_note", enteredAtMs: 11_000, updatedAtMs: 11_000, prompt: text,
                eventAtMs: 10_000, observationReference: FamilyObservationReference(recordingId: "cam-2", personId: "person-1"))
            note.voiceTranscription = FamilyVoiceTranscription(sessions: sessions, savedText: text, declaredInputter: "母")
            return note
        }
        let source = root.appendingPathComponent("policy.jsonl")
        try sourceBytes.write(to: source)
        let sidecar = FamilyRecordFile.url(for: source)

        // オフ（初めの値）：ファイルに originalText が無い。家族が直した文と入力の情報は残る
        try FamilyRecordFile.save(voiceNote("family:off", sessions: [voiceSession("v-off", "おみずのんだ")], text: "お水を飲んだ"),
                                  for: source, keepRecognitionOriginal: false)
        do { let t = String(decoding: try Data(contentsOf: sidecar), as: UTF8.self); precondition(!t.contains("originalText")) }
        let off = try FamilyRecordFile.load(for: source).first { $0.id == "family:off" }!
        precondition(off.prompt == "お水を飲んだ" && off.voiceTranscription?.savedText == "お水を飲んだ")
        let offSession = off.voiceTranscription!.sessions[0]
        precondition(offSession.originalText == nil && offSession.startedAtMs == 10_000 && offSession.endedAtMs == 12_000)
        precondition(offSession.inputMethod == "microphone_voice_note" && offSession.locale == "ja-JP" && offSession.operatingSystemVersion == "test-os")

        // オン（検証用）：今まで通り残る
        try FamilyRecordFile.save(voiceNote("family:on", sessions: [voiceSession("v-on", "おみずのんだ")], text: "お水を飲んだ"),
                                  for: source, keepRecognitionOriginal: true)
        let on = try FamilyRecordFile.load(for: source).first { $0.id == "family:on" }!
        precondition(on.voiceTranscription?.sessions.first?.originalText == "おみずのんだ")
        // オフのメモを保存しても、ほかの行（オンで残した原文）は書き換えない
        let countAfterOn = try FamilyRecordFile.load(for: source).count
        precondition(countAfterOn == 2)
        try FamilyRecordFile.save(voiceNote("family:off2", sessions: [voiceSession("v-off2", "べつ")], text: "別"),
                                  for: source, keepRecognitionOriginal: false)
        let keptOn = try FamilyRecordFile.load(for: source).first { $0.id == "family:on" }
        precondition(keptOn?.voiceTranscription?.sessions.first?.originalText == "おみずのんだ")

        // 前から保存してある原文つきの記録を直す：前の入力の原文はそのまま、新しく足した入力の原文は残さない
        var edited = on
        edited.prompt = "お水を飲んだ。むせなかった"
        edited.voiceTranscription = FamilyVoiceTranscription(sessions: on.voiceTranscription!.sessions + [voiceSession("v-new", "むせなかった")],
                                                             savedText: edited.prompt, declaredInputter: "母")
        try FamilyRecordFile.save(edited, for: source, keepRecognitionOriginal: false)
        let reEdited = try FamilyRecordFile.load(for: source).first { $0.id == "family:on" }!
        precondition(reEdited.voiceTranscription?.sessions.map(\.originalText) == ["おみずのんだ", nil], "\(String(describing: reEdited.voiceTranscription))")
        precondition(reEdited.version == 2 && reEdited.prompt == "お水を飲んだ。むせなかった")

        // 変えずに保存し直しても、版が上がらない（保存する形で比べる）
        let unchanged = reEdited
        var withMemoryOriginal = unchanged
        withMemoryOriginal.voiceTranscription?.sessions[1].originalText = "むせなかった"   // 画面のメモリにはまだ原文がある
        try FamilyRecordFile.save(withMemoryOriginal, for: source, keepRecognitionOriginal: false)
        let afterResave = try FamilyRecordFile.load(for: source).first { $0.id == "family:on" }
        precondition(afterResave?.version == 2, "unchanged re-save created a new version")

        // 下書きも同じ扱い
        let drafts = root.appendingPathComponent("policy-drafts.json")
        try FamilyNoteDraftStore.save(voiceNote("family:draft", sessions: [voiceSession("v-d", "したがき")], text: "下書き"),
                                      for: source, at: drafts, keepRecognitionOriginal: false)
        do { let t = String(decoding: try Data(contentsOf: drafts), as: UTF8.self); precondition(!t.contains("originalText")) }
        try FamilyNoteDraftStore.save(voiceNote("family:draft", sessions: [voiceSession("v-d", "したがき")], text: "下書き"),
                                      for: source, at: drafts, keepRecognitionOriginal: true)
        precondition(FamilyNoteDraftStore.loadAll(at: drafts).first?.record.voiceTranscription?.sessions.first?.originalText == "したがき")

        // 見る側から送るもの（LiveFamilyNoteSubmission の voiceTranscription）も同じ関数で外す
        let provenance = FamilyVoiceTranscription(sessions: [voiceSession("v-viewer", "おみず")], savedText: "お水", declaredInputter: "家族")
        let sent = provenance.forStorage(keepOriginal: false)
        precondition(sent.sessions[0].originalText == nil && sent.sessions[0].startedAtMs == 10_000 && sent.savedText == "お水")
        let sentJSON = String(decoding: try JSONEncoder().encode(sent), as: UTF8.self)
        precondition(!sentJSON.contains("originalText"))
        precondition(provenance.forStorage(keepOriginal: true) == provenance)

        // 古い記録（原文つき・音声情報なし・文字のメモ）は今まで通り読める
        let legacySource = root.appendingPathComponent("legacy-voice.jsonl")
        try sourceBytes.write(to: legacySource)
        let legacyLines = [
            "{\"id\":\"family:legacy-voice\",\"recordKind\":\"family_note\",\"prompt\":\"前の音声メモ\",\"version\":1,\"reviewStatus\":\"unconfirmed\",\"confirmations\":[],\"history\":[],\"voiceTranscription\":{\"sessions\":[{\"id\":\"old\",\"startedAtMs\":1,\"endedAtMs\":2,\"status\":\"recognized\",\"originalText\":\"まえのおんせい\",\"inputMethod\":\"microphone_voice_note\",\"recognitionMethod\":\"on-device\",\"locale\":\"ja-JP\"}],\"savedText\":\"前の音声メモ\"}}",
            "{\"id\":\"family:legacy-text\",\"recordKind\":\"family_note\",\"prompt\":\"文字のメモ\",\"confirmations\":[],\"history\":[]}",
        ].joined(separator: "\n") + "\n"
        try Data(legacyLines.utf8).write(to: FamilyRecordFile.url(for: legacySource))
        let legacy = try FamilyRecordFile.load(for: legacySource)
        precondition(legacy.count == 2)
        precondition(legacy[0].voiceTranscription?.sessions.first?.originalText == "まえのおんせい" && legacy[0].prompt == "前の音声メモ")
        precondition(legacy[1].voiceTranscription == nil && legacy[1].prompt == "文字のメモ")
        let legacyBytes = try Data(contentsOf: FamilyRecordFile.url(for: legacySource))
        _ = try FamilyRecordFile.load(for: legacySource)
        let legacyAfter = try Data(contentsOf: FamilyRecordFile.url(for: legacySource))
        precondition(legacyAfter == legacyBytes, "reading rewrote an old record")
    }
}
