import Foundation
import Combine

enum CaregiverVoiceCapturePhase: Equatable {
    case preparing, registering, testing, succeeded, interrupted, failed, testFinished
}

struct CaregiverVoiceCaptureStatus: Equatable {
    let caregiverID: String
    var phase: CaregiverVoiceCapturePhase
    var validS: Double
    var message: String
    var test: CaregiverVoiceIdentificationTest?
}

enum CaregiverVoiceAttemptOutcome: String, Codable {
    case collecting, succeeded, failed, interrupted, cancelled
}

struct CaregiverVoiceRegistrationAttempt: Codable, Equatable, Identifiable {
    let id: String
    let caregiverID: String
    let startedAtMs: Int64
    var endedAtMs: Int64?
    var outcome: CaregiverVoiceAttemptOutcome
    var validS: Double
    let model: String
    let method: String
    var failureReason: String?
}

enum CaregiverVoiceTestOutcome: String, Codable {
    case match, differentCandidate, undecided
}

struct CaregiverVoiceIdentificationTest: Codable, Equatable, Identifiable {
    let id: String
    let caregiverID: String
    let testedAtMs: Int64
    let validS: Double
    let candidateID: String?
    let candidateKind: SpeakerCandidateKind
    let outcome: CaregiverVoiceTestOutcome
    let model: String
    let method: String
    /// Raw model similarity when available; not a calibrated probability.
    var similarityScore: Double?
    var failureReason: String? = nil
    /// Numeric capture-format diagnostics only; no audio samples or embeddings are stored.
    var inputSampleRateHz: Double? = nil
    var inputChannelCount: Int? = nil
}

struct CaregiverProfile: Codable, Equatable, Identifiable {
    let id: String
    var name: String
    var speaker: SpeakerEnrollment?
    var speakerPartial: SpeakerEnrollPartial?
    var voiceRegistrationAttempts: [CaregiverVoiceRegistrationAttempt] = []
    var voiceTests: [CaregiverVoiceIdentificationTest] = []

    var voiceStatus: String {
        if voiceRegistrationAttempts.last?.outcome == .collecting { return "声を取得中" }
        if speaker?.model == SpeakerCriteria.model { return "声の登録済み（だれの声に近いかの参考用）" }
        if let partial = speakerPartial, partial.model == SpeakerCriteria.model {
            return "声の登録途中（\(Int(partial.validS))秒）"
        }
        if let last = voiceRegistrationAttempts.last {
            switch last.outcome {
            case .collecting: return "声を取得中"
            case .succeeded: return "登録済みの声データなし・再登録が必要"
            case .failed: return "登録できませんでした"
            case .interrupted: return "登録が中断されました"
            case .cancelled: return "登録は未完了です"
            }
        }
        return "声は未登録"
    }
}

struct SubjectCaregiverRelationship: Codable, Equatable, Identifiable {
    let subjectID: String
    let caregiverID: String
    let createdAtMs: Int64
    var id: String { "\(subjectID)::\(caregiverID)" }
}

@MainActor
final class CaregiverStore: ObservableObject {
    static let shared = CaregiverStore()
    @Published private(set) var caregivers: [CaregiverProfile] = []
    @Published private(set) var persistenceError: String?

    private init() {
        if let data = try? Data(contentsOf: Self.url),
           let decoded = try? JSONDecoder().decode([CaregiverProfile].self, from: data) {
            caregivers = decoded
            // A process may be terminated while a registration is collecting. Do not
            // present that stale attempt as live after relaunch.
            for profileIndex in caregivers.indices {
                for attemptIndex in caregivers[profileIndex].voiceRegistrationAttempts.indices
                    where caregivers[profileIndex].voiceRegistrationAttempts[attemptIndex].outcome == .collecting {
                    caregivers[profileIndex].voiceRegistrationAttempts[attemptIndex].outcome = .interrupted
                    caregivers[profileIndex].voiceRegistrationAttempts[attemptIndex].endedAtMs = Self.nowMs()
                    caregivers[profileIndex].voiceRegistrationAttempts[attemptIndex].failureReason = "アプリ終了前に登録を確定できませんでした"
                }
            }
            save()
        }
        Self.excludeFromBackup()
    }

    func add(name: String) -> CaregiverProfile {
        let profile = CaregiverProfile(id: "caregiver-\(UUID().uuidString.lowercased())",
                                       name: name.trimmingCharacters(in: .whitespaces))
        caregivers.append(profile)
        save()
        return profile
    }

    func rename(_ id: String, to name: String) {
        guard let index = caregivers.firstIndex(where: { $0.id == id }) else { return }
        caregivers[index].name = name.trimmingCharacters(in: .whitespaces)
        save()
    }

    func remove(_ id: String) {
        caregivers.removeAll { $0.id == id }
        CaregiverRelationshipStore.shared.removeCaregiver(id)
        save()
    }

    func setSpeaker(_ id: String, _ speaker: SpeakerEnrollment?) {
        guard let index = caregivers.firstIndex(where: { $0.id == id }) else { return }
        caregivers[index].speaker = speaker
        if speaker != nil { caregivers[index].speakerPartial = nil }
        save()
    }

    func clearVoice(_ id: String) {
        guard let index = caregivers.firstIndex(where: { $0.id == id }) else { return }
        caregivers[index].speaker = nil
        caregivers[index].speakerPartial = nil
        caregivers[index].voiceTests = caregivers[index].voiceTests.map { old in
            var test = old
            test.similarityScore = nil
            return test
        }
        save()
    }

    func setSpeakerPartial(_ id: String, _ partial: SpeakerEnrollPartial?) {
        guard let index = caregivers.firstIndex(where: { $0.id == id }) else { return }
        caregivers[index].speakerPartial = partial
        save()
    }

    @discardableResult
    func beginVoiceAttempt(caregiverID: String, nowMs: Int64? = nil) -> String? {
        guard let index = caregivers.firstIndex(where: { $0.id == caregiverID }) else { return nil }
        let id = UUID().uuidString.lowercased()
        caregivers[index].voiceRegistrationAttempts.append(.init(id: id, caregiverID: caregiverID,
            startedAtMs: nowMs ?? Self.nowMs(), endedAtMs: nil, outcome: .collecting, validS: 0,
            model: SpeakerCriteria.model, method: SpeakerCriteria.extractionMethod, failureReason: nil))
        save()
        return id
    }

    func updateVoiceAttempt(_ attemptID: String, validS: Double) {
        guard let profileIndex = caregivers.firstIndex(where: { $0.voiceRegistrationAttempts.contains(where: { $0.id == attemptID }) }),
              let attemptIndex = caregivers[profileIndex].voiceRegistrationAttempts.firstIndex(where: { $0.id == attemptID }) else { return }
        caregivers[profileIndex].voiceRegistrationAttempts[attemptIndex].validS = validS
        save()
    }

    func finishVoiceAttempt(_ attemptID: String, outcome: CaregiverVoiceAttemptOutcome,
                            validS: Double, failureReason: String? = nil, nowMs: Int64? = nil) {
        guard let profileIndex = caregivers.firstIndex(where: { $0.voiceRegistrationAttempts.contains(where: { $0.id == attemptID }) }),
              let attemptIndex = caregivers[profileIndex].voiceRegistrationAttempts.firstIndex(where: { $0.id == attemptID }) else { return }
        caregivers[profileIndex].voiceRegistrationAttempts[attemptIndex].endedAtMs = nowMs ?? Self.nowMs()
        caregivers[profileIndex].voiceRegistrationAttempts[attemptIndex].outcome = outcome
        caregivers[profileIndex].voiceRegistrationAttempts[attemptIndex].validS = validS
        caregivers[profileIndex].voiceRegistrationAttempts[attemptIndex].failureReason = failureReason
        save()
    }

    func appendVoiceTest(_ test: CaregiverVoiceIdentificationTest) {
        guard let index = caregivers.firstIndex(where: { $0.id == test.caregiverID }) else { return }
        if let existing = caregivers[index].voiceTests.firstIndex(where: { $0.id == test.id }) {
            caregivers[index].voiceTests[existing] = test
        } else {
            caregivers[index].voiceTests.append(test)
        }
        save()
    }

    func retrySave() { save() }

    func voiceSpeakerProfiles() -> [CaregiverProfile] { caregivers }

    private func save() {
        do {
            let data = try JSONEncoder().encode(caregivers)
            try data.write(to: Self.url, options: [.atomic, .completeFileProtection])
            Self.excludeFromBackup()
            persistenceError = nil
        } catch {
            persistenceError = error.localizedDescription
        }
    }

    private static func nowMs() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }

    nonisolated private static var url: URL {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("caregivers.json")
    }

    nonisolated private static func excludeFromBackup() {
        var url = Self.url
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}

@MainActor
final class CaregiverRelationshipStore: ObservableObject {
    static let shared = CaregiverRelationshipStore()
    @Published private(set) var relationships: [SubjectCaregiverRelationship] = []
    @Published private(set) var persistenceError: String?

    private init() {
        if let data = try? Data(contentsOf: Self.url),
           let decoded = try? JSONDecoder().decode([SubjectCaregiverRelationship].self, from: data) {
            relationships = decoded
        }
    }

    func isLinked(subjectID: String, caregiverID: String) -> Bool {
        relationships.contains { $0.subjectID == subjectID && $0.caregiverID == caregiverID }
    }

    func setLinked(subjectID: String, caregiverID: String, linked: Bool) {
        if linked {
            guard !isLinked(subjectID: subjectID, caregiverID: caregiverID) else { return }
            relationships.append(.init(subjectID: subjectID, caregiverID: caregiverID,
                createdAtMs: Int64((Date().timeIntervalSince1970 * 1000).rounded())))
        } else {
            relationships.removeAll { $0.subjectID == subjectID && $0.caregiverID == caregiverID }
        }
        save()
    }

    func removeCaregiver(_ id: String) {
        let previousCount = relationships.count
        relationships.removeAll { $0.caregiverID == id }
        if relationships.count != previousCount { save() }
    }

    func retrySave() { save() }

    private func save() {
        do {
            let data = try JSONEncoder().encode(relationships)
            try data.write(to: Self.url, options: [.atomic, .completeFileProtection])
            Self.excludeFromBackup()
            persistenceError = nil
        } catch {
            persistenceError = error.localizedDescription
        }
    }

    nonisolated private static var url: URL {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("caregiver_relationships.json")
    }

    nonisolated private static func excludeFromBackup() {
        var url = Self.url
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
