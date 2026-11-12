import Foundation

@main
enum SpeakerCandidateTests {
    static func main() throws {
        let roles: [String: SpeakerRegistrationRole] = ["person": .subject, "caregiver": .caregiver]
        let selfCandidate = SpeakerCandidateClassifier.classify(scores: ["person": 0.72, "caregiver": 0.41], roles: roles,
            subjectID: "person", windowMs: 2000, minimumWindowMs: 1500, minimumScore: 0.3, margin: 0.15, subjectThreshold: 0.45)
        precondition(selfCandidate.kind == .subjectCandidate && selfCandidate.personID == "person")

        let caregiver = SpeakerCandidateClassifier.classify(scores: ["person": 0.2, "caregiver": 0.71], roles: roles,
            subjectID: "person", windowMs: 2000, minimumWindowMs: 1500, minimumScore: 0.3, margin: 0.15, subjectThreshold: 0.45)
        precondition(caregiver.kind == .caregiverCandidate && caregiver.personID == "caregiver")

        let short = SpeakerCandidateClassifier.classify(scores: ["caregiver": 0.99], roles: roles,
            subjectID: "person", windowMs: 900, minimumWindowMs: 1500, minimumScore: 0.3, margin: 0.15, subjectThreshold: 0.45)
        precondition(short.kind == .unknown)

        let ambiguous = SpeakerCandidateClassifier.classify(scores: ["person": 0.61, "caregiver": 0.58], roles: roles,
            subjectID: "person", windowMs: 2000, minimumWindowMs: 1500, minimumScore: 0.3, margin: 0.15, subjectThreshold: 0.45)
        precondition(ambiguous.kind == .unknown)

        let unrelated = SpeakerCandidateClassifier.classify(scores: ["stranger": 0.75], roles: [:],
            subjectID: "person", windowMs: 2000, minimumWindowMs: 1500, minimumScore: 0.3, margin: 0.15, subjectThreshold: 0.45)
        precondition(unrelated.kind == .unknown, "Unregistered profiles must never be presented as caregivers")

        let appRosterIDs = SpeakerCandidateClassifier.eligibleProfileIDs(subjectID: "person", caregiverIDs: ["caregiver-a", "caregiver-b"])
        precondition(appRosterIDs == ["person", "caregiver-a", "caregiver-b"])
        precondition(SpeakerCandidateClassifier.rosterDiagnosticStatus(subjectSelected: true, caregiverProfileCount: 2,
            compatibleCaregiverVoiceCount: 1) == "app_caregiver_voice_candidates_available")
        precondition(SpeakerCandidateClassifier.rosterDiagnosticStatus(subjectSelected: true, caregiverProfileCount: 0,
            compatibleCaregiverVoiceCount: 0) == "no_caregiver_profiles")
        precondition(SpeakerCandidateClassifier.rosterDiagnosticStatus(subjectSelected: true, caregiverProfileCount: 2,
            compatibleCaregiverVoiceCount: 0) == "no_compatible_caregiver_voice")
        let scopedCandidate = SpeakerCandidateClassifier.classifyForSubject(
            scores: ["caregiver-without-relationship": 0.52, "other-caregiver": 0.31,
                     "person": 0.25, "other-subject": 0.99],
            roles: ["caregiver-without-relationship": .caregiver, "other-caregiver": .caregiver,
                    "person": .subject, "other-subject": .subject],
            subjectID: "person", caregiverIDs: ["caregiver-without-relationship", "other-caregiver"], windowMs: 2_000,
            minimumWindowMs: 1_500, minimumScore: 0.3, margin: 0.15, subjectThreshold: 0.45)
        precondition(scopedCandidate.kind == .caregiverCandidate && scopedCandidate.personID == "caregiver-without-relationship",
                     "A registered app caregiver must be eligible without a subject relationship")
        let unrelatedSubjectOnly = SpeakerCandidateClassifier.classifyForSubject(
            scores: ["other-subject": 0.97], roles: ["other-subject": .subject],
            subjectID: "person", caregiverIDs: [], windowMs: 2_000,
            minimumWindowMs: 1_500, minimumScore: 0.3, margin: 0.15, subjectThreshold: 0.45)
        precondition(unrelatedSubjectOnly.kind == .unknown && unrelatedSubjectOnly.personID == nil,
                     "Another subject's voice profile must not enter the selected subject's candidate set")
        let otherSubjectCannotWinMargin = SpeakerCandidateClassifier.classifyForSubject(
            scores: ["caregiver-without-relationship": 0.52, "other-subject": 0.99],
            roles: ["caregiver-without-relationship": .caregiver, "other-subject": .subject],
            subjectID: "person", caregiverIDs: ["caregiver-without-relationship"], windowMs: 2_000,
            minimumWindowMs: 1_500, minimumScore: 0.3, margin: 0.15, subjectThreshold: 0.45)
        precondition(otherSubjectCannotWinMargin.personID == "caregiver-without-relationship",
                     "Other subject profiles must not contaminate candidate margin calculation")

        let legacy = Data(#"{"model":"old","embedding":[1],"n":1,"valid_s":2,"saved_ms":3,"consent_by":"x","consent_ms":3}"#.utf8)
        let decoded = try JSONDecoder().decode(LegacyEnrollment.self, from: legacy)
        precondition(decoded.role == nil, "Old registration without role must remain readable and unspecified")

        let first = SpeakerCandidateInterval(startAt: 1, endAt: 3, kind: .caregiverCandidate, personID: "caregiver")
        let overlappingSame = SpeakerCandidateInterval(startAt: 1.5, endAt: 3.5, kind: .caregiverCandidate, personID: "caregiver")
        let conflict = SpeakerCandidateInterval(startAt: 1.5, endAt: 3.5, kind: .subjectCandidate, personID: "person")
        precondition(SpeakerCandidateTimeline.classification(at: 2, intervals: [first, overlappingSame])?.kind == .caregiverCandidate)
        precondition(SpeakerCandidateTimeline.classification(at: 2, intervals: [first, conflict]) == nil, "Overlapping disagreement must be unknown")
        precondition(SpeakerCandidateTimeline.classification(at: 4, intervals: [first]) == nil, "Uncovered time must remain unlabeled")
        precondition(SpeakerCandidateTimeline.classification(covering: 1.5, through: 2.5, intervals: [first])?.kind == .caregiverCandidate,
                     "判定区間内の音量線に候補色が付かない")
        precondition(SpeakerCandidateTimeline.classification(covering: 0.9, through: 1.5, intervals: [first]) == nil,
                     "部分的にしか判定区間へ入らない音量線を候補色にしている")
        precondition(SpeakerCandidateTimeline.classification(covering: 3.5, through: 4, intervals: [first]) == nil,
                     "判定後の音量線を候補色にしている")
        precondition(SpeakerCandidateTimeline.classification(covering: 1.5, through: 2.5, intervals: [first, conflict]) == nil,
                     "競合する判定を候補色にしている")
        precondition(SpeakerCandidateTimeline.latestFreshInterval(at: 3.6, maximumAge: 2, intervals: [first, overlappingSame]) == overlappingSame,
                     "Status should use the latest exact interval still colored by the chart")
        precondition(SpeakerCandidateTimeline.latestFreshInterval(at: 3.6, maximumAge: 0.05, intervals: [first, overlappingSame]) == nil,
                     "A stale speaker result must not be shown as current")
        precondition(SpeakerCandidateTimeline.latestFreshInterval(at: 3.6, maximumAge: 2, intervals: [first, conflict]) == nil,
                     "A conflicting overlap must not produce a status label")
        let merged = SpeakerCandidateDisplay.runs([first, .init(startAt: 3.2, endAt: 4, kind: .caregiverCandidate, personID: "caregiver")],
                                                  from: 0, through: 5, mergeGap: 0.55)
        precondition(merged.count == 1 && merged[0].endAt == 4,
                     "Adjacent same-speaker intervals should merge")
        let distinctRuns = SpeakerCandidateDisplay.runs([first, conflict], from: 0, through: 5, mergeGap: 0.55)
        precondition(distinctRuns.count == 2, "Different candidates must remain separate visual runs")
        precondition(SpeakerCandidateDisplay.label(kind: .caregiverCandidate, personID: "missing",
            caregiverNames: [:], subjectNames: [:]) == "登録者不明", "Missing profiles must not leak IDs or inferred names")
        precondition(SpeakerCandidateDisplay.abbreviated("とても長い記録者の表示名", maximumCharacters: 5) == "とても長…")
        precondition(SpeakerCandidateDisplay.nameMap([("same", "最初"), ("same", "後から")])["same"] == "最初")
        let wallCandidate = SpeakerCandidateInterval(startAt: 10, endAt: 11, kind: .caregiverCandidate,
            personID: "caregiver", wallStartAt: 1_000, wallEndAt: 1_001)
        precondition(SpeakerCandidateDisplay.overlappingResult(startAt: 1_000.2, endAt: 1_000.8, intervals: [wallCandidate])?.personID == "caregiver")
        precondition(SpeakerCandidateDisplay.overlappingResult(startAt: 1_002, endAt: 1_003, intervals: [wallCandidate]) == nil,
                     "Speaker identity must not be attached outside its measured wall-clock interval")
        let subjectWindow = SpeakerCandidateInterval(startAt: 4, endAt: 5, kind: .subjectCandidate, personID: "person")
        let caregiverWindow = SpeakerCandidateInterval(startAt: 5, endAt: 6, kind: .caregiverCandidate, personID: "caregiver")
        precondition(SpeakerCandidateTimeline.subjectPitchText(f0Hz: 180, measuredAt: 4.5, now: 5.1, maximumAge: 2,
            subjectID: "person", intervals: [subjectWindow]) == "180 Hz", "Fresh F0 must appear only in the subject-candidate interval")
        precondition(SpeakerCandidateTimeline.subjectPitchText(f0Hz: 180, measuredAt: 4.5, now: 7.1, maximumAge: 2,
            subjectID: "person", intervals: [subjectWindow]) == "—", "Stale F0 must not appear as a current value")
        precondition(SpeakerCandidateTimeline.subjectPitchText(f0Hz: 180, measuredAt: 5.5, now: 6.1, maximumAge: 2,
            subjectID: "person", intervals: [caregiverWindow]) == "—", "Caregiver pitch must not appear as subject pitch")
        precondition(SpeakerCandidateTimeline.subjectPitchText(f0Hz: 180, measuredAt: 4.5, now: 6.1, maximumAge: 2,
            subjectID: "person", intervals: [subjectWindow, caregiverWindow]) == "—",
            "A previous subject result must not provide pitch after the current interval changes")
        precondition(SpeakerCandidateTimeline.subjectPitchText(f0Hz: nil, measuredAt: 4.5, now: 5.1, maximumAge: 2,
            subjectID: "person", intervals: [subjectWindow]) == "—", "Unestimated pitch must remain unavailable")
        print("Speaker candidate threshold, ambiguity, short-window and legacy-data tests passed")
    }

    private struct LegacyEnrollment: Decodable { let model: String; let embedding: [Double]; let n: Int; let valid_s: Double; let saved_ms: Int64; let consent_by: String; let consent_ms: Int64; let role: SpeakerRegistrationRole? }
}
