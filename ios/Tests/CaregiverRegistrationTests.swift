import Foundation

private struct CaregiverArchiveFixture: Codable {
    let profile: CaregiverProfile
    let relation: SubjectCaregiverRelationship
}

@main
enum CaregiverRegistrationTests {
    static func main() throws {
        let now: Int64 = 1_798_000_000_000
        let enrollment = SpeakerEnrollment(model: SpeakerCriteria.model, embedding: [1, 0, 0], n: 30,
            validS: SpeakerCriteria.enrollTargetS, savedMs: now, spread: 0.1,
            consentBy: "介助者", consentMs: now, role: .caregiver,
            extractionMethod: SpeakerCriteria.extractionMethod)
        let attempt = CaregiverVoiceRegistrationAttempt(id: "attempt-1", caregiverID: "caregiver-a",
            startedAtMs: now - 20_000, endedAtMs: now, outcome: .succeeded, validS: 15,
            model: SpeakerCriteria.model, method: SpeakerCriteria.extractionMethod, failureReason: nil)
        let test = CaregiverVoiceIdentificationTest(id: "test-1", caregiverID: "caregiver-a",
            testedAtMs: now + 1_000, validS: 1.5, candidateID: "caregiver-a",
            candidateKind: .caregiverCandidate, outcome: .match, model: SpeakerCriteria.model,
            method: SpeakerCandidateDecision.methodVersion, similarityScore: 0.82,
            inputSampleRateHz: 48_000, inputChannelCount: 1)
        let profile = CaregiverProfile(id: "caregiver-a", name: "介助者", speaker: enrollment,
            speakerPartial: nil, voiceRegistrationAttempts: [attempt], voiceTests: [test])
        let relation = SubjectCaregiverRelationship(subjectID: "subject-a", caregiverID: profile.id, createdAtMs: now)
        let data = try JSONEncoder().encode(CaregiverArchiveFixture(profile: profile, relation: relation))
        let decoded = try JSONDecoder().decode(CaregiverArchiveFixture.self, from: data)
        precondition(decoded.profile == profile)
        precondition(decoded.relation == relation)
        precondition(decoded.profile.id != decoded.relation.subjectID)

        let legacyTest = Data(#"{"id":"old-test","caregiverID":"caregiver-a","testedAtMs":3,"validS":1.5,"candidateID":null,"candidateKind":"unknown","outcome":"undecided","model":"old-model","method":"old-method","similarityScore":null}"#.utf8)
        let decodedLegacyTest = try JSONDecoder().decode(CaregiverVoiceIdentificationTest.self, from: legacyTest)
        precondition(decodedLegacyTest.inputSampleRateHz == nil && decodedLegacyTest.inputChannelCount == nil,
                     "Legacy identification tests without input-format metadata must remain readable")

        let tooShort = SpeakerCandidateClassifier.classify(scores: [profile.id: 0.9], roles: [profile.id: .caregiver],
            subjectID: relation.subjectID, windowMs: 1_000, minimumWindowMs: SpeakerCriteria.shortWindowMs,
            minimumScore: SpeakerCriteria.relMinScore, margin: SpeakerCriteria.relMargin,
            subjectThreshold: SpeakerCriteria.selfThreshold)
        precondition(tooShort.kind == .unknown && tooShort.personID == nil)

        let candidate = SpeakerCandidateClassifier.classify(scores: [profile.id: 0.9], roles: [profile.id: .caregiver],
            subjectID: relation.subjectID, windowMs: SpeakerCriteria.shortWindowMs, minimumWindowMs: SpeakerCriteria.shortWindowMs,
            minimumScore: SpeakerCriteria.relMinScore, margin: SpeakerCriteria.relMargin,
            subjectThreshold: SpeakerCriteria.selfThreshold)
        precondition(candidate.kind == .caregiverCandidate && candidate.personID == profile.id)

        let subjectCandidate = SpeakerCandidateClassifier.classify(
            scores: [profile.id: 0.72, relation.subjectID: 0.9],
            roles: [profile.id: .caregiver, relation.subjectID: .subject],
            subjectID: relation.subjectID, windowMs: SpeakerCriteria.shortWindowMs,
            minimumWindowMs: SpeakerCriteria.shortWindowMs, minimumScore: SpeakerCriteria.relMinScore,
            margin: SpeakerCriteria.relMargin, subjectThreshold: SpeakerCriteria.selfThreshold)
        precondition(subjectCandidate.kind == .subjectCandidate && subjectCandidate.personID == relation.subjectID)

        let uncertain = SpeakerCandidateClassifier.classify(scores: [profile.id: 0.2], roles: [profile.id: .caregiver],
            subjectID: relation.subjectID, windowMs: SpeakerCriteria.shortWindowMs,
            minimumWindowMs: SpeakerCriteria.shortWindowMs, minimumScore: SpeakerCriteria.relMinScore,
            margin: SpeakerCriteria.relMargin, subjectThreshold: SpeakerCriteria.selfThreshold)
        precondition(uncertain.kind == .unknown && uncertain.personID == nil,
                     "an unqualified comparison must remain unknown")
        print("Caregiver/subject IDs, registration history, separate sample, and unknown-short-sample checks passed")
    }
}
