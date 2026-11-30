import Foundation

@main
enum FamilyReplayTests {
    static func main() throws {
        let rows: [[String: Any]] = [
            ["schema": "ability-cam.ios.v0.2", "started_at_ms": 1000, "camera_label": "前面",
             "camera_orientation_version": 2, "direction_version": 2, "mirror_corrected": false],
            ["type": "frame", "t_ms": 3000, "face": true, "bs": ["browDownLeft": 0.4, "eyeBlinkLeft": 0.1, "eyeSquintLeft": 0.2, "jawOpen": 0.3, "mouthSmileLeft": 0.1], "yaw_deg": 12, "proc_ms": 15, "lat_ms": 80],
            ["type": "event", "t_ms": 2000, "kind": "mark", "value": "分からない"],
            ["type": "event", "t_ms": 2200, "kind": "camera", "value": "背面広角", "camera": "wide",
             "mirror_corrected": false, "camera_orientation_version": 2],
            ["type": "event", "t_ms": 2500, "kind": "change", "value": ["voice_on:on"]],
            ["type": "event", "t_ms": 2850, "kind": "voice_candidate_interval", "value": "interrupted",
             "start_ms": 2300, "end_ms": 2850, "duration_s": 0.55, "reason": "face_or_camera_unavailable"],
            ["type": "speaker", "t_ms": 2800, "window_ms": 1500, "model": "wespeaker-r34lm-3s-fp16-v2",
             "candidate_status": "candidate", "candidate_kind": "caregiver_candidate", "candidate_person_id": "helper-1",
             "candidate_method": "wespeaker-cosine-margin-v1", "candidate_input_source_id": "builtInMic:local", "acquisition_status": "microphone_input_available"],
            ["type": "speaker", "t_ms": 2900, "window_ms": 900, "model": "wespeaker-r34lm-3s-fp16-v2",
             "candidate_status": "unknown", "candidate_kind": "unknown", "candidate_method": "wespeaker-cosine-margin-v1",
             "candidate_input_source_id": "builtInMic:local", "acquisition_status": "microphone_input_available"],
            ["type": "frame", "t_ms": 1000, "face": false, "rms_db": -42, "proc_ms": 4, "lat_ms": 20, "voice_self": NSNull()],
            ["type": "frame", "t_ms": 1500, "face": false, "audio_available": false, "proc_ms": 4, "lat_ms": 20, "voice_self": NSNull()]
        ]
        let data = try Data(rows.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
            .map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n").appending("\n").utf8)
        let replay = try ReplayData(data: data, name: "file-order-differs.jsonl")
        precondition(replay.observations.map(\.t) == [1, 1.5, 3], "frames were not sorted by capture time")
        precondition(replay.markItems.first?.tMs == 2000, "family mark timestamp was changed")
        precondition(replay.analysisConfiguration["mirror_corrected"] == .bool(false), "header mirror metadata was lost")
        precondition(replay.events.contains { $0.text.contains("カメラ切替：wide") && $0.text.contains("向き処理 v2") },
                     "camera-switch conditions were not exposed in replay")
        precondition(replay.events.first?.t == 2, "events were not sorted by observation time")
        precondition(replay.observations[0].summary.contains("顔未検出"))
        precondition(replay.observations[0].summary.contains("声：だれの声か分からない"))
        precondition(!replay.observations[0].summary.contains("反応なし"))
        precondition(replay.observations[1].audioAvailable == false && replay.observations[1].summary.contains("音声取得なし・中断"),
                     "explicit audio loss was not distinguished from silence")
        precondition(replay.observations[2].summary.contains("眉下げ係数"))
        precondition(replay.events.contains { $0.text.contains("当時保存した検出結果") && $0.text.contains("声が出た") })
        let savedVoiceInterval = replay.events.first { $0.text.contains("当時保存した「声が出た」の区間") }
        precondition(savedVoiceInterval?.t == 2.3 && savedVoiceInterval?.startT == 2.3 && savedVoiceInterval?.text.contains("取得中断で区切り") == true,
                     "saved voice candidate interval was lost or confused with re-analysis")
        let candidate = replay.events.first { $0.kind == .speakerCandidate }
        precondition(candidate.map { abs($0.t - 2.8) < 1e-9 && abs(($0.startT ?? -1) - 1.3) < 1e-9 && $0.candidatePersonID == "helper-1" } == true,
                     "saved speaker candidate did not retain the analyzed interval and caregiver ID")
        precondition(candidate?.text.contains("声：登録した介助者（プロフィールID helper-1）に近い（参考）") == true
                     && candidate?.text.contains("正しさは確かめていません") == true)
        precondition(replay.events.contains { $0.kind == .speakerCandidate && $0.text.contains("当時保存した声の近さ（分からない）")
                     && $0.text.contains("声：だれに近いか分からない") },
                     "unknown speaker output was not distinguished as a held result in replay")
        print("Family event/time and saved-observation replay tests passed")
    }
}
