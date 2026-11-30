import Foundation

/// Registration role. Missing values in older local profiles remain nil.
enum SpeakerRegistrationRole: String, Codable { case subject, caregiver }

/// Candidate label for one analyzed audio interval. This is an unvalidated similarity result, not speaker identity.
enum SpeakerCandidateKind: String, Codable, Equatable {
    case subjectCandidate = "subject_candidate"
    case caregiverCandidate = "caregiver_candidate"
    case unknown
}

/// Live Viewer display roster. Names and stable IDs only; no voice features are transmitted.
struct LiveProfileName: Codable, Equatable {
    let id: String
    let name: String
}

struct LiveProfileRoster: Codable, Equatable {
    let sessionID: String?
    let subjectID: String?
    let subjectName: String?
    let caregivers: [LiveProfileName]
}

/// The capture device's saved classifier result for one audio interval.
struct LiveSpeakerCandidate: Codable, Equatable, Identifiable {
    let id: String
    let sessionID: String
    let startMs: Int64
    let endMs: Int64
    let status: String
    let kind: SpeakerCandidateKind
    let candidateID: String?
    let method: String
}

/// A detected change produced by the capture device, not a state or emotion inference.
struct LiveChangeRecord: Codable, Equatable, Identifiable {
    let id: String
    let sessionID: String
    let target: String
    let label: String
    let above: Bool?
    let startMs: Int64
    let endMs: Int64
    let durationMs: Int64
    let state: String                 // ongoing / ended / interrupted / recording_ended
}

struct LiveEventReceipt: Codable, Equatable {
    let operationID: String
    let status: String                // saved / failed
    let tMs: Int64
    let kind: String
    let value: String
    let reason: String?
}

struct ViewerEventStatus: Equatable, Identifiable {
    let operationID: String
    let tMs: Int64
    let kind: String
    let value: String
    let state: String                 // sending / saved / failed / unknown
    var reason: String? = nil
    var id: String { operationID }
}

struct SpeakerCandidateDecision: Equatable {
    let kind: SpeakerCandidateKind
    let personID: String?
    let method: String
    static let methodVersion = "wespeaker-cosine-margin-app-roster-v3"
}

enum SpeakerCandidateClassifier {
    /// Caregiver voice profiles are app-local and independent of subject relationships.
    /// Subject voice profiles remain scoped to the currently selected subject.
    static func eligibleProfileIDs(subjectID: String?, caregiverIDs: Set<String>) -> Set<String> {
        var ids = caregiverIDs
        if let subjectID { ids.insert(subjectID) }
        return ids
    }

    static func rosterDiagnosticStatus(subjectSelected: Bool, caregiverProfileCount: Int,
                                       compatibleCaregiverVoiceCount: Int) -> String {
        guard subjectSelected else { return "subject_not_selected" }
        guard caregiverProfileCount > 0 else { return "no_caregiver_profiles" }
        guard compatibleCaregiverVoiceCount > 0 else { return "no_compatible_caregiver_voice" }
        return "app_caregiver_voice_candidates_available"
    }

    /// Use the same candidate-pool and decision path in a separate-sample test and live observation.
    static func classifyForSubject(scores: [String: Double], roles: [String: SpeakerRegistrationRole],
                                   subjectID: String?, caregiverIDs: Set<String>, windowMs: Int,
                                   minimumWindowMs: Int, minimumScore: Double, margin: Double,
                                   subjectThreshold: Double) -> SpeakerCandidateDecision {
        let eligible = eligibleProfileIDs(subjectID: subjectID, caregiverIDs: caregiverIDs)
        let scopedScores = scores.filter { eligible.contains($0.key) }
        let scopedRoles = roles.filter { eligible.contains($0.key) }
        return classify(scores: scopedScores, roles: scopedRoles, subjectID: subjectID, windowMs: windowMs,
                        minimumWindowMs: minimumWindowMs, minimumScore: minimumScore, margin: margin,
                        subjectThreshold: subjectThreshold)
    }

    static func classify(scores: [String: Double], roles: [String: SpeakerRegistrationRole], subjectID: String?, windowMs: Int,
                         minimumWindowMs: Int, minimumScore: Double, margin: Double, subjectThreshold: Double) -> SpeakerCandidateDecision {
        func unknown() -> SpeakerCandidateDecision { .init(kind: .unknown, personID: nil, method: SpeakerCandidateDecision.methodVersion) }
        guard windowMs >= minimumWindowMs else { return unknown() }
        let valid = scores.filter { $0.value.isFinite }
        guard let winner = valid.max(by: { $0.value < $1.value }) else { return unknown() }
        if winner.key == subjectID {
            let others = valid.filter { $0.key != winner.key }.map(\.value)
            let qualifies = winner.value >= minimumScore && (others.max().map { winner.value - $0 >= margin } ?? (winner.value >= subjectThreshold))
            return qualifies ? .init(kind: .subjectCandidate, personID: winner.key, method: SpeakerCandidateDecision.methodVersion) : unknown()
        }
        guard roles[winner.key] == .caregiver, winner.value >= minimumScore else { return unknown() }
        let alternatives = valid.filter { $0.key != winner.key }.map(\.value)
        guard alternatives.max().map({ winner.value - $0 >= margin }) ?? true else { return unknown() }
        return .init(kind: .caregiverCandidate, personID: winner.key, method: SpeakerCandidateDecision.methodVersion)
    }
}

/// Monotonic-clock interval used only to color the exact samples covered by a completed analysis window.
struct SpeakerCandidateInterval: Equatable, Identifiable {
    let startAt: TimeInterval
    let endAt: TimeInterval
    let kind: SpeakerCandidateKind
    let personID: String?
    /// Wall-clock interval derived from the captured sample timestamp, for matching
    /// against persisted/event timestamps. Monotonic values remain authoritative for live charts.
    let wallStartAt: TimeInterval?
    let wallEndAt: TimeInterval?
    var id: String { "\(Int64((endAt * 1000).rounded()))-\(personID ?? "unknown")" }

    init(startAt: TimeInterval, endAt: TimeInterval, kind: SpeakerCandidateKind, personID: String?,
         wallStartAt: TimeInterval? = nil, wallEndAt: TimeInterval? = nil) {
        self.startAt = startAt; self.endAt = endAt; self.kind = kind; self.personID = personID
        self.wallStartAt = wallStartAt; self.wallEndAt = wallEndAt
    }
}

struct SpeakerCandidateDisplayRun: Equatable, Identifiable {
    let startAt: TimeInterval
    var endAt: TimeInterval
    let kind: SpeakerCandidateKind
    let personID: String?
    var id: String { "\(Int64(startAt * 1000)):\(personID ?? "unknown")" }
}

enum SpeakerCandidateDisplay {
    static func nameMap(_ entries: [(String, String)]) -> [String: String] {
        Dictionary(entries, uniquingKeysWith: { first, _ in first })
    }

    static func label(kind: SpeakerCandidateKind, personID: String?, caregiverNames: [String: String],
                      subjectNames: [String: String]) -> String {
        switch kind {
        case .caregiverCandidate:
            guard let personID, let name = caregiverNames[personID], !name.isEmpty else { return "登録者不明" }
            return name
        // 登録した名前だけ（「本人候補」「一致」は付けない。画面では「〇〇に近い（参考）」と続ける、wording-guide）
        case .subjectCandidate:
            guard let personID, let name = subjectNames[personID], !name.isEmpty else { return "記録している人" }
            return name
        case .unknown: return "だれに近いか分からない"
        }
    }

    /// 画面の言い方（wording-guide）：「声：〇〇に近い（参考）」「声：だれに近いか分からない」。判定・一致・候補とは書かない
    static let unknownVoiceText = "声：だれに近いか分からない"
    static func voiceText(name: String) -> String { "声：\(name)に近い（参考）" }

    static func abbreviated(_ label: String, maximumCharacters: Int) -> String {
        guard maximumCharacters > 0, label.count > maximumCharacters else { return maximumCharacters > 0 ? label : "" }
        guard maximumCharacters > 1 else { return "…" }
        return String(label.prefix(maximumCharacters - 1)) + "…"
    }

    static func runs(_ intervals: [SpeakerCandidateInterval], from: TimeInterval, through: TimeInterval,
                     mergeGap: TimeInterval = 0.55) -> [SpeakerCandidateDisplayRun] {
        let sorted = intervals.filter { $0.endAt >= from && $0.startAt <= through }.sorted { $0.startAt < $1.startAt }
        var result: [SpeakerCandidateDisplayRun] = []
        for interval in sorted {
            let start = max(from, interval.startAt), end = min(through, interval.endAt)
            if let lastIndex = result.indices.last,
               result[lastIndex].kind == interval.kind, result[lastIndex].personID == interval.personID,
               start <= result[lastIndex].endAt + mergeGap {
                result[lastIndex].endAt = max(result[lastIndex].endAt, end)
            } else {
                result.append(.init(startAt: start, endAt: end, kind: interval.kind, personID: interval.personID))
            }
        }
        return result
    }

    /// A voice-change event is named only when overlapping analyzed windows agree.
    static func overlappingResult(startAt: TimeInterval, endAt: TimeInterval,
                                  intervals: [SpeakerCandidateInterval]) -> (kind: SpeakerCandidateKind, personID: String?)? {
        let matching = intervals.filter { interval in
            guard let start = interval.wallStartAt, let end = interval.wallEndAt else { return false }
            return end >= startAt && start <= endAt
        }
        guard let first = matching.first,
              matching.allSatisfy({ $0.kind == first.kind && $0.personID == first.personID }) else { return nil }
        return (first.kind, first.personID)
    }
}

enum SpeakerCandidateTimeline {
    static func subjectPitchText(f0Hz: Float?, measuredAt: TimeInterval?, now: TimeInterval,
                                 maximumAge: TimeInterval, subjectID: String?,
                                 intervals: [SpeakerCandidateInterval]) -> String {
        guard let f0Hz, f0Hz.isFinite, f0Hz > 0,
              let measuredAt, measuredAt.isFinite, now >= measuredAt,
              now - measuredAt <= maximumAge,
              let subjectID,
              let current = latestFreshInterval(at: now, maximumAge: maximumAge, intervals: intervals),
              current.kind == .subjectCandidate, current.personID == subjectID,
              measuredAt >= current.startAt, measuredAt <= current.endAt,
              let classification = classification(at: measuredAt, intervals: intervals),
              classification.kind == .subjectCandidate, classification.personID == subjectID else { return "—" }
        return String(format: "%.0f Hz", f0Hz)
    }

    static func classification(at time: TimeInterval, intervals: [SpeakerCandidateInterval]) -> (kind: SpeakerCandidateKind, personID: String?)? {
        let matching = intervals.filter { time >= $0.startAt && time <= $0.endAt }
        guard let first = matching.first,
              matching.allSatisfy({ $0.kind == first.kind && $0.personID == first.personID }) else { return nil }
        return (first.kind, first.personID)
    }

    /// A chart edge receives a candidate color only when that one analyzed interval
    /// covers the complete measured edge. Partial overlap remains unknown/gray.
    static func classification(covering startAt: TimeInterval, through endAt: TimeInterval,
                               intervals: [SpeakerCandidateInterval]) -> (kind: SpeakerCandidateKind, personID: String?)? {
        guard startAt.isFinite, endAt.isFinite, startAt <= endAt else { return nil }
        let matching = intervals.filter { startAt >= $0.startAt && endAt <= $0.endAt }
        guard let first = matching.first,
              matching.allSatisfy({ $0.kind == first.kind && $0.personID == first.personID }) else { return nil }
        return (first.kind, first.personID)
    }

    /// Latest completed result that still falls inside the UI freshness window and agrees with the chart's interval lookup.
    static func latestFreshInterval(at time: TimeInterval, maximumAge: TimeInterval,
                                    intervals: [SpeakerCandidateInterval]) -> SpeakerCandidateInterval? {
        for interval in intervals.reversed() {
            guard time >= interval.endAt, time - interval.endAt <= maximumAge,
                  let result = classification(at: (interval.startAt + interval.endAt) / 2, intervals: intervals),
                  result.kind == interval.kind, result.personID == interval.personID else { continue }
            return interval
        }
        return nil
    }
}
