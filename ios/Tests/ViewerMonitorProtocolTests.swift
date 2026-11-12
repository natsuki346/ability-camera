import Foundation

@main
enum ViewerMonitorProtocolTests {
    static func main() throws {
        let roster = LiveProfileRoster(sessionID: "session-a", subjectID: "subject-1",
            subjectName: "対象者", caregivers: [.init(id: "caregiver-1", name: "記録者")])
        let candidate = LiveSpeakerCandidate(id: "session-a:2000:1500", sessionID: "session-a",
            startMs: 500, endMs: 2_000, status: "candidate", kind: .caregiverCandidate,
            candidateID: "caregiver-1", method: "test-method-v1")
        let change = LiveChangeRecord(id: "session-a:mouth:500", sessionID: "session-a", target: "mouth",
            label: "口元の動き", above: true, startMs: 500, endMs: 2_000, durationMs: 1_500, state: "ended")
        let receipt = LiveEventReceipt(operationID: "operation-1", status: "saved", tMs: 2_100,
            kind: "scene", value: "食事", reason: nil)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let decodedRoster = try decoder.decode(LiveProfileRoster.self, from: encoder.encode(roster))
        let decodedCandidate = try decoder.decode(LiveSpeakerCandidate.self, from: encoder.encode(candidate))
        let decodedChange = try decoder.decode(LiveChangeRecord.self, from: encoder.encode(change))
        let decodedReceipt = try decoder.decode(LiveEventReceipt.self, from: encoder.encode(receipt))
        precondition(decodedRoster == roster)
        precondition(decodedCandidate == candidate)
        precondition(decodedChange == change)
        precondition(decodedReceipt == receipt)

        let encodedRoster = String(decoding: try encoder.encode(roster), as: UTF8.self)
        precondition(!encodedRoster.contains("embedding") && !encodedRoster.contains("audio"),
                     "The display roster must not contain voice features or audio data")
        let oldStatus = ViewerEventStatus(operationID: "operation-1", tMs: 2_100, kind: "scene",
            value: "食事", state: "unknown", reason: "接続が切れました")
        precondition(oldStatus.state == "unknown", "Unknown delivery state must not be presented as saved")

        print("Viewer monitor protocol DTO round-trip tests passed")
    }
}
