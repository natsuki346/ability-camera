import Foundation

/// Family-authored context kept beside the immutable observation JSONL.
indirect enum FamilyJSONValue: Codable, Equatable {
    case null, bool(Bool), integer(Int64), number(Double), string(String), array([FamilyJSONValue]), object([String: FamilyJSONValue])

    init(from decoder: Decoder) throws {
        if let c = try? decoder.container(keyedBy: FamilyJSONKey.self) {
            var value: [String: FamilyJSONValue] = [:]
            for key in c.allKeys { value[key.stringValue] = try c.decode(FamilyJSONValue.self, forKey: key) }
            self = .object(value); return
        }
        if var c = try? decoder.unkeyedContainer() {
            var value: [FamilyJSONValue] = []
            while !c.isAtEnd { value.append(try c.decode(FamilyJSONValue.self)) }
            self = .array(value); return
        }
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int64.self) { self = .integer(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else { self = .string(try c.decode(String.self)) }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .null: var c = encoder.singleValueContainer(); try c.encodeNil()
        case .bool(let v): var c = encoder.singleValueContainer(); try c.encode(v)
        case .integer(let v): var c = encoder.singleValueContainer(); try c.encode(v)
        case .number(let v): var c = encoder.singleValueContainer(); try c.encode(v)
        case .string(let v): var c = encoder.singleValueContainer(); try c.encode(v)
        case .array(let v): var c = encoder.unkeyedContainer(); for x in v { try c.encode(x) }
        case .object(let v): var c = encoder.container(keyedBy: FamilyJSONKey.self); for (k, x) in v { try c.encode(x, forKey: FamilyJSONKey(k)) }
        }
    }
}

private struct FamilyJSONKey: CodingKey, Hashable {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

/// The immutable Cam identity and the exact observation range linked to a family record.
struct FamilyObservationReference: Codable, Equatable {
    var recordingId: String?
    var personId: String?
    var eventId: String?
    var rangeStartMs: Int64?
    var rangeEndMs: Int64?
    var acquisitionStatus: String?
    var analysisMethod: String?
    var analysisConfiguration: [String: FamilyJSONValue]
    var unknownFields: [String: FamilyJSONValue]

    private static let knownKeys: Set<String> = ["recordingId", "personId", "eventId", "rangeStartMs", "rangeEndMs",
                                                  "acquisitionStatus", "analysisMethod", "analysisConfiguration", "unknownFields"]

    init(recordingId: String? = nil, personId: String? = nil, eventId: String? = nil,
         rangeStartMs: Int64? = nil, rangeEndMs: Int64? = nil, acquisitionStatus: String? = nil,
         analysisMethod: String? = nil, analysisConfiguration: [String: FamilyJSONValue] = [:],
         unknownFields: [String: FamilyJSONValue] = [:]) {
        self.recordingId = recordingId; self.personId = personId; self.eventId = eventId
        self.rangeStartMs = rangeStartMs; self.rangeEndMs = rangeEndMs; self.acquisitionStatus = acquisitionStatus
        self.analysisMethod = analysisMethod; self.analysisConfiguration = analysisConfiguration; self.unknownFields = unknownFields
    }

    mutating func includeRecordedFrame(at frameMs: Int64, noLaterThan savedAtMs: Int64) {
        guard frameMs <= savedAtMs, frameMs > (rangeEndMs ?? Int64.min) else { return }
        rangeEndMs = frameMs
        let start = rangeStartMs.map(String.init) ?? "不明"
        acquisitionStatus = "同一記録の取得済みフレーム範囲 \(start)〜\(frameMs) ms。未取得の未来データは含めません"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: FamilyJSONKey.self)
        recordingId = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("recordingId"))
        personId = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("personId"))
        eventId = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("eventId"))
        rangeStartMs = try c.decodeIfPresent(Int64.self, forKey: FamilyJSONKey("rangeStartMs"))
        rangeEndMs = try c.decodeIfPresent(Int64.self, forKey: FamilyJSONKey("rangeEndMs"))
        acquisitionStatus = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("acquisitionStatus"))
        analysisMethod = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("analysisMethod"))
        analysisConfiguration = try c.decodeIfPresent([String: FamilyJSONValue].self, forKey: FamilyJSONKey("analysisConfiguration")) ?? [:]
        var fields = try c.decodeIfPresent([String: FamilyJSONValue].self, forKey: FamilyJSONKey("unknownFields")) ?? [:]
        for key in c.allKeys where !Self.knownKeys.contains(key.stringValue) {
            fields[key.stringValue] = try c.decode(FamilyJSONValue.self, forKey: key)
        }
        unknownFields = fields
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: FamilyJSONKey.self)
        try c.encodeIfPresent(recordingId, forKey: FamilyJSONKey("recordingId"))
        try c.encodeIfPresent(personId, forKey: FamilyJSONKey("personId"))
        try c.encodeIfPresent(eventId, forKey: FamilyJSONKey("eventId"))
        try c.encodeIfPresent(rangeStartMs, forKey: FamilyJSONKey("rangeStartMs"))
        try c.encodeIfPresent(rangeEndMs, forKey: FamilyJSONKey("rangeEndMs"))
        try c.encodeIfPresent(acquisitionStatus, forKey: FamilyJSONKey("acquisitionStatus"))
        try c.encodeIfPresent(analysisMethod, forKey: FamilyJSONKey("analysisMethod"))
        try c.encode(analysisConfiguration, forKey: FamilyJSONKey("analysisConfiguration"))
        try c.encode(unknownFields, forKey: FamilyJSONKey("unknownFields"))
        for (key, value) in unknownFields where !Self.knownKeys.contains(key) { try c.encode(value, forKey: FamilyJSONKey(key)) }
    }
}

/// A family note opened during live capture keeps the exact Cam source and identity
/// selected at the button press, even if capture ends or another recording starts.
struct LiveFamilyNoteTarget: Identifiable {
    let record: FamilyRecord
    let sourceURL: URL
    var id: String { record.id }

    static func make(sourceURL: URL, recordingId: String, personId: String?, sessionStartedAtMs: Int64,
                     eventAtMs: Int64, latestCameraAtMs: Int64?, microphoneAvailable: Bool) -> LiveFamilyNoteTarget {
        let id = "family:\(UUID().uuidString.lowercased())"
        let rangeStart = max(sessionStartedAtMs, eventAtMs - 30_000)
        let cameraState: String
        if let latestCameraAtMs, latestCameraAtMs <= eventAtMs {
            cameraState = "カメラ解析記録あり（最終更新 \(latestCameraAtMs) ms）"
        } else {
            cameraState = "カメラ解析の取得状況不明"
        }
        let microphoneState = microphoneAvailable ? "マイク入力利用可能" : "マイク入力なし"
        let reference = FamilyObservationReference(
            recordingId: recordingId, personId: personId, eventId: id,
            rangeStartMs: rangeStart, rangeEndMs: eventAtMs,
            acquisitionStatus: "操作時点までの記録を参照。未来のデータは含めません。\(cameraState)・\(microphoneState)",
            analysisMethod: "Ability Camの保存済みカメラ解析・音声計測結果",
            analysisConfiguration: ["schema": .string("ability-cam.ios.v0.2")])
        let record = FamilyRecord(id: id, recordKind: "family_note", eventAtMs: eventAtMs,
                                  observationReference: reference)
        return LiveFamilyNoteTarget(record: record, sourceURL: sourceURL)
    }
}

/// Mac/iPad Viewer submission for a family note. `operationID` is stable across retries.
struct LiveFamilyNoteSubmission: Codable, Equatable, Identifiable {
    static let currentProtocolVersion = 1
    var protocolVersion: Int
    var operationID: String
    var subjectID: String
    var sessionID: String
    var capturedAtMs: Int64
    var body: String
    var inputMethod: String             // text / microphone_voice_note
    var voiceTranscription: FamilyVoiceTranscription?
    var id: String { operationID }
}

struct LiveViewerFamilyNoteTarget: Equatable, Identifiable {
    var subjectID: String
    var subjectName: String
    var sessionID: String
    var capturedAtMs: Int64
    var id: String { "\(subjectID):\(sessionID)" }
}

struct PendingLiveFamilyNote: Codable {
    var cameraID: String
    var submission: LiveFamilyNoteSubmission
}

enum PendingLiveFamilyNoteStore {
    private static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AbilityCam", isDirectory: true)
            .appendingPathComponent("viewer-pending-family-notes.json")
    }
    static func load() -> [String: PendingLiveFamilyNote] {
        guard let data = try? Data(contentsOf: url),
              let notes = try? JSONDecoder().decode([PendingLiveFamilyNote].self, from: data) else { return [:] }
        return Dictionary(notes.map { ($0.submission.operationID, $0) }, uniquingKeysWith: { _, latest in latest })
    }
    static func save(_ notes: [String: PendingLiveFamilyNote]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Array(notes.values)).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
    static func removeFile() { try? FileManager.default.removeItem(at: url) }
}

struct FamilyRecordConfirmation: Codable, Equatable {
    var version: Int
    var confirmedAtMs: Int64
    var confirmedBy: String?
    var unknownFields: [String: FamilyJSONValue]

    private static let knownKeys: Set<String> = ["version", "confirmedAtMs", "confirmedBy", "unknownFields"]

    init(version: Int, confirmedAtMs: Int64, confirmedBy: String? = nil,
         unknownFields: [String: FamilyJSONValue] = [:]) {
        self.version = version
        self.confirmedAtMs = confirmedAtMs
        self.confirmedBy = confirmedBy
        self.unknownFields = unknownFields
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: FamilyJSONKey.self)
        version = try container.decode(Int.self, forKey: FamilyJSONKey("version"))
        confirmedAtMs = try container.decode(Int64.self, forKey: FamilyJSONKey("confirmedAtMs"))
        confirmedBy = try container.decodeIfPresent(String.self, forKey: FamilyJSONKey("confirmedBy"))
        var fields = try container.decodeIfPresent([String: FamilyJSONValue].self, forKey: FamilyJSONKey("unknownFields")) ?? [:]
        for key in container.allKeys where !Self.knownKeys.contains(key.stringValue) {
            fields[key.stringValue] = try container.decode(FamilyJSONValue.self, forKey: key)
        }
        unknownFields = fields
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: FamilyJSONKey.self)
        try container.encode(version, forKey: FamilyJSONKey("version"))
        try container.encode(confirmedAtMs, forKey: FamilyJSONKey("confirmedAtMs"))
        try container.encodeIfPresent(confirmedBy, forKey: FamilyJSONKey("confirmedBy"))
        try container.encode(unknownFields, forKey: FamilyJSONKey("unknownFields"))
        for (key, value) in unknownFields where !Self.knownKeys.contains(key) {
            try container.encode(value, forKey: FamilyJSONKey(key))
        }
    }
}

struct FamilyRecordRevision: Codable, Equatable {
    var version: Int?
    var changedAtMs: Int64?
    var category: String?
    var prompt: String?
    var observed: String?
    var interpretation: String?
    var evidence: String?
    var scene: String?
    var action: String?
    var afterChange: String?
    var interpreter: String?
    var enteredBy: String?
    var inputSource: String?
    var interpretationState: String?
    var observationState: String?
    var occurredAtPrecision: String?
    var occurredAtNote: String?
    var eventAtMs: Int64?          // family-reported event time; nil means no separate time was entered
    var observationReference: FamilyObservationReference?
    var unknownFields: [String: FamilyJSONValue]

    private static let knownKeys: Set<String> = ["version", "changedAtMs", "category", "prompt", "observed", "interpretation", "evidence", "scene",
        "action", "afterChange", "interpreter", "enteredBy", "inputSource", "interpretationState", "observationState",
        "occurredAtPrecision", "occurredAtNote", "eventAtMs", "observationReference", "unknownFields"]

    init(version: Int? = nil, changedAtMs: Int64? = nil, category: String? = nil, prompt: String? = nil, observed: String? = nil,
         interpretation: String? = nil, evidence: String? = nil, scene: String? = nil, action: String? = nil,
         afterChange: String? = nil, interpreter: String? = nil, enteredBy: String? = nil, inputSource: String? = nil,
         interpretationState: String? = nil, observationState: String? = nil, occurredAtPrecision: String? = nil,
         occurredAtNote: String? = nil, eventAtMs: Int64? = nil, observationReference: FamilyObservationReference? = nil,
         unknownFields: [String: FamilyJSONValue] = [:]) {
        self.version = version; self.changedAtMs = changedAtMs; self.category = category; self.prompt = prompt; self.observed = observed
        self.interpretation = interpretation; self.evidence = evidence; self.scene = scene; self.action = action
        self.afterChange = afterChange; self.interpreter = interpreter; self.enteredBy = enteredBy; self.inputSource = inputSource
        self.interpretationState = interpretationState; self.observationState = observationState
        self.occurredAtPrecision = occurredAtPrecision; self.occurredAtNote = occurredAtNote
        self.eventAtMs = eventAtMs
        self.observationReference = observationReference; self.unknownFields = unknownFields
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: FamilyJSONKey.self)
        version = try c.decodeIfPresent(Int.self, forKey: FamilyJSONKey("version"))
        changedAtMs = try c.decodeIfPresent(Int64.self, forKey: FamilyJSONKey("changedAtMs"))
        category = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("category"))
        prompt = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("prompt"))
        observed = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("observed"))
        interpretation = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("interpretation"))
        evidence = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("evidence"))
        scene = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("scene"))
        action = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("action"))
        afterChange = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("afterChange"))
        interpreter = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("interpreter"))
        enteredBy = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("enteredBy"))
        inputSource = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("inputSource"))
        interpretationState = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("interpretationState"))
        observationState = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("observationState"))
        occurredAtPrecision = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("occurredAtPrecision"))
        occurredAtNote = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("occurredAtNote"))
        eventAtMs = try c.decodeIfPresent(Int64.self, forKey: FamilyJSONKey("eventAtMs"))
        observationReference = try c.decodeIfPresent(FamilyObservationReference.self, forKey: FamilyJSONKey("observationReference"))
        var fields = try c.decodeIfPresent([String: FamilyJSONValue].self, forKey: FamilyJSONKey("unknownFields")) ?? [:]
        for key in c.allKeys where !Self.knownKeys.contains(key.stringValue) {
            fields[key.stringValue] = try c.decode(FamilyJSONValue.self, forKey: key)
        }
        unknownFields = fields
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: FamilyJSONKey.self)
        try c.encodeIfPresent(version, forKey: FamilyJSONKey("version"))
        try c.encodeIfPresent(changedAtMs, forKey: FamilyJSONKey("changedAtMs"))
        try c.encodeIfPresent(category, forKey: FamilyJSONKey("category")); try c.encodeIfPresent(prompt, forKey: FamilyJSONKey("prompt"))
        try c.encodeIfPresent(observed, forKey: FamilyJSONKey("observed")); try c.encodeIfPresent(interpretation, forKey: FamilyJSONKey("interpretation"))
        try c.encodeIfPresent(evidence, forKey: FamilyJSONKey("evidence")); try c.encodeIfPresent(scene, forKey: FamilyJSONKey("scene"))
        try c.encodeIfPresent(action, forKey: FamilyJSONKey("action")); try c.encodeIfPresent(afterChange, forKey: FamilyJSONKey("afterChange"))
        try c.encodeIfPresent(interpreter, forKey: FamilyJSONKey("interpreter")); try c.encodeIfPresent(enteredBy, forKey: FamilyJSONKey("enteredBy"))
        try c.encodeIfPresent(inputSource, forKey: FamilyJSONKey("inputSource"))
        try c.encodeIfPresent(interpretationState, forKey: FamilyJSONKey("interpretationState"))
        try c.encodeIfPresent(observationState, forKey: FamilyJSONKey("observationState"))
        try c.encodeIfPresent(occurredAtPrecision, forKey: FamilyJSONKey("occurredAtPrecision"))
        try c.encodeIfPresent(occurredAtNote, forKey: FamilyJSONKey("occurredAtNote"))
        try c.encodeIfPresent(eventAtMs, forKey: FamilyJSONKey("eventAtMs"))
        try c.encodeIfPresent(observationReference, forKey: FamilyJSONKey("observationReference"))
        try c.encode(unknownFields, forKey: FamilyJSONKey("unknownFields"))
        for (key, value) in unknownFields where !Self.knownKeys.contains(key) { try c.encode(value, forKey: FamilyJSONKey(key)) }
    }
}

struct FamilyRecord: Codable, Identifiable, Equatable {
    var id: String                 // stable family-record ID; mark notes reuse the mark ID, independent notes use their own ID
    var recordKind: String?        // nil for legacy mark annotations; "family_note" for a separate family-authored record
    var occurredAtMs: Int64?
    var enteredAtMs: Int64?
    var updatedAtMs: Int64?
    var category: String?          // intervention / observation / interpretation
    var prompt: String?            // what happened or what the family noticed
    var observed: String?          // what the family saw or heard
    var interpretation: String?
    var evidence: String?          // cues the family relied on
    var scene: String?
    var action: String?
    var afterChange: String?
    var interpreter: String?
    var enteredBy: String?
    var inputSource: String?       // direct observation / relayed family account
    var interpretationState: String? // nil = not answered; unknown = explicitly unsure
    var observationState: String?  // nil = not answered; unobservable = family cue unavailable to camera
    var occurredAtPrecision: String?
    var occurredAtNote: String?
    var eventAtMs: Int64?
    var observationReference: FamilyObservationReference?
    var version: Int?
    /// nil means old data with no recorded confirmation state; new records use "unconfirmed".
    var reviewStatus: String?
    var confirmations: [FamilyRecordConfirmation]
    var history: [FamilyRecordRevision] = []
    var unknownFields: [String: FamilyJSONValue] = [:]

    private static let knownKeys: Set<String> = ["id", "recordKind", "occurredAtMs", "enteredAtMs", "updatedAtMs", "category", "prompt", "observed",
        "interpretation", "evidence", "scene", "action", "afterChange", "interpreter", "enteredBy", "inputSource",
        "interpretationState", "observationState", "occurredAtPrecision", "occurredAtNote", "eventAtMs", "observationReference",
        "version", "reviewStatus", "confirmations", "history"]

    init(id: String, recordKind: String? = nil, occurredAtMs: Int64? = nil, enteredAtMs: Int64? = nil, updatedAtMs: Int64? = nil,
         category: String? = nil, prompt: String? = nil, observed: String? = nil, interpretation: String? = nil,
         evidence: String? = nil, scene: String? = nil, action: String? = nil, afterChange: String? = nil,
         interpreter: String? = nil, enteredBy: String? = nil, inputSource: String? = nil,
         interpretationState: String? = nil, observationState: String? = nil, occurredAtPrecision: String? = nil,
         occurredAtNote: String? = nil, eventAtMs: Int64? = nil, observationReference: FamilyObservationReference? = nil,
         version: Int? = nil, reviewStatus: String? = nil, confirmations: [FamilyRecordConfirmation] = [],
         history: [FamilyRecordRevision] = [],
         unknownFields: [String: FamilyJSONValue] = [:]) {
        self.id = id; self.recordKind = recordKind; self.occurredAtMs = occurredAtMs; self.enteredAtMs = enteredAtMs; self.updatedAtMs = updatedAtMs
        self.category = category; self.prompt = prompt; self.observed = observed; self.interpretation = interpretation
        self.evidence = evidence; self.scene = scene; self.action = action; self.afterChange = afterChange
        self.interpreter = interpreter; self.enteredBy = enteredBy; self.inputSource = inputSource
        self.interpretationState = interpretationState; self.observationState = observationState
        self.occurredAtPrecision = occurredAtPrecision; self.occurredAtNote = occurredAtNote
        self.eventAtMs = eventAtMs
        self.observationReference = observationReference; self.version = version; self.reviewStatus = reviewStatus
        self.confirmations = confirmations; self.history = history; self.unknownFields = unknownFields
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: FamilyJSONKey.self)
        id = try c.decode(String.self, forKey: FamilyJSONKey("id"))
        recordKind = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("recordKind"))
        occurredAtMs = try c.decodeIfPresent(Int64.self, forKey: FamilyJSONKey("occurredAtMs"))
        enteredAtMs = try c.decodeIfPresent(Int64.self, forKey: FamilyJSONKey("enteredAtMs"))
        updatedAtMs = try c.decodeIfPresent(Int64.self, forKey: FamilyJSONKey("updatedAtMs"))
        category = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("category"))
        prompt = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("prompt"))
        observed = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("observed"))
        interpretation = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("interpretation"))
        evidence = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("evidence"))
        scene = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("scene"))
        action = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("action"))
        afterChange = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("afterChange"))
        interpreter = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("interpreter"))
        enteredBy = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("enteredBy"))
        inputSource = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("inputSource"))
        interpretationState = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("interpretationState"))
        observationState = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("observationState"))
        occurredAtPrecision = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("occurredAtPrecision"))
        occurredAtNote = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("occurredAtNote"))
        eventAtMs = try c.decodeIfPresent(Int64.self, forKey: FamilyJSONKey("eventAtMs"))
        observationReference = try c.decodeIfPresent(FamilyObservationReference.self, forKey: FamilyJSONKey("observationReference"))
        version = try c.decodeIfPresent(Int.self, forKey: FamilyJSONKey("version"))
        reviewStatus = try c.decodeIfPresent(String.self, forKey: FamilyJSONKey("reviewStatus"))
        confirmations = try c.decodeIfPresent([FamilyRecordConfirmation].self, forKey: FamilyJSONKey("confirmations")) ?? []
        history = try c.decodeIfPresent([FamilyRecordRevision].self, forKey: FamilyJSONKey("history")) ?? []
        unknownFields = try Dictionary(uniqueKeysWithValues: c.allKeys.filter { !Self.knownKeys.contains($0.stringValue) }
            .map { ($0.stringValue, try c.decode(FamilyJSONValue.self, forKey: $0)) })
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: FamilyJSONKey.self)
        try c.encode(id, forKey: FamilyJSONKey("id")); try c.encodeIfPresent(recordKind, forKey: FamilyJSONKey("recordKind"))
        try c.encodeIfPresent(occurredAtMs, forKey: FamilyJSONKey("occurredAtMs"))
        try c.encodeIfPresent(enteredAtMs, forKey: FamilyJSONKey("enteredAtMs")); try c.encodeIfPresent(updatedAtMs, forKey: FamilyJSONKey("updatedAtMs"))
        try c.encodeIfPresent(category, forKey: FamilyJSONKey("category")); try c.encodeIfPresent(prompt, forKey: FamilyJSONKey("prompt"))
        try c.encodeIfPresent(observed, forKey: FamilyJSONKey("observed")); try c.encodeIfPresent(interpretation, forKey: FamilyJSONKey("interpretation"))
        try c.encodeIfPresent(evidence, forKey: FamilyJSONKey("evidence")); try c.encodeIfPresent(scene, forKey: FamilyJSONKey("scene"))
        try c.encodeIfPresent(action, forKey: FamilyJSONKey("action")); try c.encodeIfPresent(afterChange, forKey: FamilyJSONKey("afterChange"))
        try c.encodeIfPresent(interpreter, forKey: FamilyJSONKey("interpreter")); try c.encodeIfPresent(enteredBy, forKey: FamilyJSONKey("enteredBy"))
        try c.encodeIfPresent(inputSource, forKey: FamilyJSONKey("inputSource"))
        try c.encodeIfPresent(interpretationState, forKey: FamilyJSONKey("interpretationState"))
        try c.encodeIfPresent(observationState, forKey: FamilyJSONKey("observationState"))
        try c.encodeIfPresent(occurredAtPrecision, forKey: FamilyJSONKey("occurredAtPrecision"))
        try c.encodeIfPresent(occurredAtNote, forKey: FamilyJSONKey("occurredAtNote"))
        try c.encodeIfPresent(eventAtMs, forKey: FamilyJSONKey("eventAtMs"))
        try c.encodeIfPresent(observationReference, forKey: FamilyJSONKey("observationReference"))
        try c.encodeIfPresent(version, forKey: FamilyJSONKey("version"))
        try c.encodeIfPresent(reviewStatus, forKey: FamilyJSONKey("reviewStatus"))
        try c.encode(confirmations, forKey: FamilyJSONKey("confirmations"))
        try c.encode(history, forKey: FamilyJSONKey("history"))
        for (key, value) in unknownFields where !Self.knownKeys.contains(key) { try c.encode(value, forKey: FamilyJSONKey(key)) }
    }

    func revision(changedAtMs: Int64?) -> FamilyRecordRevision {
        FamilyRecordRevision(version: version, changedAtMs: changedAtMs, category: category, prompt: prompt, observed: observed,
            interpretation: interpretation, evidence: evidence, scene: scene, action: action, afterChange: afterChange,
            interpreter: interpreter, enteredBy: enteredBy, inputSource: inputSource,
            interpretationState: interpretationState, observationState: observationState,
            occurredAtPrecision: occurredAtPrecision, occurredAtNote: occurredAtNote, eventAtMs: eventAtMs,
            observationReference: observationReference, unknownFields: unknownFields)
    }
}

/// Provenance for voice-to-text input. Stored as an additive top-level field through FamilyRecord.unknownFields,
/// so older family records and unknown nested fields continue to round-trip unchanged.
struct FamilyVoiceTranscriptionSession: Codable, Equatable, Identifiable {
    var id: String
    var startedAtMs: Int64
    var endedAtMs: Int64?
    var status: String
    var originalText: String?
    var inputMethod: String
    var recognitionMethod: String
    var locale: String
    var operatingSystemVersion: String?
    var modelVersion: String? // Speech does not expose a stable model-version identifier.
}

struct FamilyVoiceTranscription: Codable, Equatable {
    var sessions: [FamilyVoiceTranscriptionSession]
    var savedText: String?
    var declaredInputter: String?

    func markingUnfinishedSessionsInterrupted() -> FamilyVoiceTranscription {
        var copy = self
        for index in copy.sessions.indices where ["recording", "processing"].contains(copy.sessions[index].status) {
            copy.sessions[index].status = "interrupted"
        }
        return copy
    }
}

/// 認識したそのままの文（originalText）を残すか。初めはオフ（設定の「確かめる用の設定」の「認識の原文を残す（検証用）」）。
/// オフのあいだは、家族が確認・修正した文（prompt・savedText）と入力の情報（時刻・方法・言語・OS の版）だけを残す
enum FamilyTranscriptPolicy {
    static let keepOriginalKey = "familyNoteKeepRecognitionOriginal"
    static var keepOriginal: Bool { UserDefaults.standard.bool(forKey: keepOriginalKey) }
}

extension FamilyVoiceTranscription {
    /// 残す形にする。keepOriginal でなければ originalText を外す。ただし existing（すでに保存した同じ記録）にある入力の
    /// originalText は保存されたままにする（すでに保存した記録は書き換えない）
    func forStorage(keepOriginal: Bool, existing: FamilyVoiceTranscription? = nil) -> FamilyVoiceTranscription {
        guard !keepOriginal else { return self }
        var copy = self
        for index in copy.sessions.indices {
            let stored = existing?.sessions.first { $0.id == copy.sessions[index].id }
            copy.sessions[index].originalText = stored?.originalText
        }
        return copy
    }
}

extension FamilyRecord {
    func forStorage(keepOriginal: Bool, existing: FamilyRecord? = nil) -> FamilyRecord {
        guard !keepOriginal, let voice = voiceTranscription else { return self }
        var copy = self
        copy.voiceTranscription = voice.forStorage(keepOriginal: false, existing: existing?.voiceTranscription)
        return copy
    }
}

enum FamilyVoiceTranscriptText {
    static func replacingLatestPartial(previousText: String, latestPartial: String) -> String {
        guard !previousText.isEmpty else { return latestPartial }
        guard !latestPartial.isEmpty else { return previousText }
        if latestPartial.hasPrefix(previousText) { return latestPartial }
        if previousText.hasPrefix(latestPartial) { return previousText }
        return previousText + "\n" + latestPartial
    }
}

/// A private on-device recovery copy for an unfinished live memo. It is separate from
/// the family sidecar and is removed only after an explicit save or discard.
struct FamilyNoteDraftEnvelope: Codable, Identifiable {
    var sourceFile: String
    var record: FamilyRecord
    var id: String { record.id }
}

enum FamilyNoteDraftStore {
    private static let lock = NSLock()

    private static var fileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("AbilityCam", isDirectory: true).appendingPathComponent("family-note-drafts.json")
    }

    static func loadAll(at storageURL: URL? = nil) -> [FamilyNoteDraftEnvelope] {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: storageURL ?? fileURL),
              let drafts = try? JSONDecoder().decode([FamilyNoteDraftEnvelope].self, from: data) else { return [] }
        return drafts
    }

    static func save(_ record: FamilyRecord, for source: URL, at storageURL: URL? = nil,
                     keepRecognitionOriginal: Bool = FamilyTranscriptPolicy.keepOriginal) throws {
        lock.lock(); defer { lock.unlock() }
        let url = storageURL ?? fileURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var drafts = (try? JSONDecoder().decode([FamilyNoteDraftEnvelope].self, from: Data(contentsOf: url))) ?? []
        let envelope = FamilyNoteDraftEnvelope(sourceFile: source.lastPathComponent,
                                               record: record.forStorage(keepOriginal: keepRecognitionOriginal))
        if let index = drafts.firstIndex(where: { $0.id == record.id }) { drafts[index] = envelope }
        else { drafts.append(envelope) }
        try JSONEncoder().encode(drafts).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    static func remove(id: String, at storageURL: URL? = nil) {
        lock.lock(); defer { lock.unlock() }
        let url = storageURL ?? fileURL
        guard let data = try? Data(contentsOf: url),
              var drafts = try? JSONDecoder().decode([FamilyNoteDraftEnvelope].self, from: data) else { return }
        drafts.removeAll { $0.id == id }
        if drafts.isEmpty { try? FileManager.default.removeItem(at: url) }
        else if let encoded = try? JSONEncoder().encode(drafts) { try? encoded.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen]) }
    }
}

extension FamilyRecord {
    /// Optional family interpretation mark stored as an additive field; it is not a Cam event.
    var familyInterpretationMark: String? {
        get { if case .string(let value) = unknownFields["familyInterpretationMark"] { value } else { nil } }
        set {
            if let newValue { unknownFields["familyInterpretationMark"] = .string(newValue) }
            else { unknownFields.removeValue(forKey: "familyInterpretationMark") }
        }
    }

    var voiceTranscription: FamilyVoiceTranscription? {
        get {
            guard let value = unknownFields["voiceTranscription"],
                  let data = try? JSONEncoder().encode(value) else { return nil }
            return try? JSONDecoder().decode(FamilyVoiceTranscription.self, from: data)
        }
        set {
            guard let newValue,
                  let data = try? JSONEncoder().encode(newValue),
                  let value = try? JSONDecoder().decode(FamilyJSONValue.self, from: data) else {
                unknownFields.removeValue(forKey: "voiceTranscription")
                return
            }
            unknownFields["voiceTranscription"] = value
        }
    }
}

enum FamilyRecordFile {
    private static let accessLock = NSRecursiveLock()
    static func url(for source: URL) -> URL { source.appendingPathExtension("family.jsonl") }

    static func load(for source: URL) throws -> [FamilyRecord] {
        accessLock.lock(); defer { accessLock.unlock() }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let file = url(for: source)
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try Data(contentsOf: file).split(separator: 10).compactMap {
            try JSONDecoder().decode(FamilyRecord.self, from: Data($0))
        }
    }

    static func save(_ input: FamilyRecord, for source: URL,
                     keepRecognitionOriginal: Bool = FamilyTranscriptPolicy.keepOriginal) throws {
        accessLock.lock(); defer { accessLock.unlock() }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var records = try load(for: source)
        // 認識の原文は、設定がオンのときだけ残す（すでに保存した入力の分はそのまま。ほかの行は書き換えない）
        var record = input.forStorage(keepOriginal: keepRecognitionOriginal,
                                      existing: records.first(where: { $0.id == input.id }))
        if let i = records.firstIndex(where: { $0.id == record.id }) {
            let old = records[i]
            let contentChanged = old.revision(changedAtMs: nil) != record.revision(changedAtMs: nil)
            if contentChanged {
                record.history = old.history + [old.revision(changedAtMs: old.updatedAtMs ?? old.enteredAtMs ?? old.occurredAtMs)]
                record.version = (old.version ?? old.history.count + 1) + 1
                record.reviewStatus = "unconfirmed"
                record.confirmations = old.confirmations
            } else {
                record.history = old.history
                record.version = old.version ?? record.version
                record.reviewStatus = old.reviewStatus ?? record.reviewStatus
                record.confirmations = old.confirmations
            }
            records[i] = record
        } else {
            if record.version == nil { record.version = 1 }
            if record.reviewStatus == nil { record.reviewStatus = "unconfirmed" }
            records.append(record)
        }
        try write(records, for: source)
    }

    @discardableResult
    static func confirm(_ input: FamilyRecord, confirmedBy: String?, for source: URL,
                        confirmedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) throws -> FamilyRecord {
        accessLock.lock(); defer { accessLock.unlock() }
        try save(input, for: source)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var records = try load(for: source)
        guard let index = records.firstIndex(where: { $0.id == input.id }) else {
            throw FamilyRecordFileError.recordMissing
        }
        var record = records[index]
        let confirmedVersion = record.version ?? max(1, record.history.count + 1)
        if record.reviewStatus == "confirmed",
           record.version == confirmedVersion,
           record.confirmations.contains(where: { $0.version == confirmedVersion }) {
            return record
        }
        record.version = confirmedVersion
        record.reviewStatus = "confirmed"
        record.confirmations.append(FamilyRecordConfirmation(version: confirmedVersion,
            confirmedAtMs: confirmedAtMs, confirmedBy: confirmedBy?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty))
        records[index] = record
        try write(records, for: source)
        return record
    }

    private static func write(_ records: [FamilyRecord], for source: URL) throws {
        let encoder = JSONEncoder()
        let data = try records.map { try encoder.encode($0) + Data([10]) }.reduce(into: Data()) { $0.append($1) }
        // 下書き（FamilyNoteDraftStore）と同じ保護：端末のロック中は、開いていなければ読めない
        try data.write(to: url(for: source), options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}

private enum FamilyRecordFileError: Error {
    case recordMissing
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

