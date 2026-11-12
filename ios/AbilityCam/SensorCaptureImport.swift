import Foundation
import CryptoKit
import CoreFoundation

struct ImportedSensorSample: Identifiable, Sendable {
    let id: String                 // 行/フレーム内座標。値が同一の正当なサンプルも別ID
    let personId: String?
    let recordingId: String?
    let captureId: String?
    let inputSourceId: String?
    let sensorId: String
    let values: [String: Double]
    let unit: String
    let receivedAtUnixMs: Double?
    let deviceTime: Double?
    let deviceTimeUnit: String?
    let deviceSessionId: UInt32?
    let mappedAtUnixMs: Double?
    let mappingUncertaintyMs: Double?
    let quality: String?
    let analysisMethod: String?
    let analysisMethodVersion: String?
    let settingsVersion: String?
}

struct ImportedSensorEvent: Identifiable, Sendable {
    let id: String
    let timeUnixMs: Double?
    let deviceTime: Double?
    let kind: String
    let text: String
    let method: String?
}

struct SensorImportIssue: Identifiable, Sendable {
    let id: Int
    let line: Int
    let message: String
}

struct ImportedSensorCapture: Sendable {
    let formatVersion: String
    let recordingId: String?
    let personId: String?
    let captureId: String?
    let inputSourceId: String?
    let startedAtUnixMs: Double?
    let completionStatus: String?
    let samples: [ImportedSensorSample]
    let events: [ImportedSensorEvent]
    let issues: [SensorImportIssue]
    let unhandledRowCount: Int
    let clockPairCount: Int
    let sourceConfiguration: String?
    let sourceURL: URL
    let sourceDigest: String
}

enum SensorCaptureImportError: LocalizedError {
    case unsupportedFormat

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat: "対応するAbility Lab／AbilityCaptureのJSONLではありません"
        }
    }
}

enum SensorCaptureImporter {
    private static let labFormat = "ability-lab.raw.v1"
    private static let captureFormat = "ability-lab.ble-capture.v1"
    private static let sensorIDs: Set<String> = ["ppg", "gsr", "temperature", "acceleration", "gyroscope"]

    static func parse(_ data: Data, fileName: String, sourceURL: URL) throws -> ImportedSensorCapture {
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.components(separatedBy: .newlines).enumerated().filter { !$0.element.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let first = lines.first, let firstObject = object(first.element), let format = firstObject["formatVersion"] as? String else {
            throw SensorCaptureImportError.unsupportedFormat
        }
        guard format == labFormat || format == captureFormat else { throw SensorCaptureImportError.unsupportedFormat }

        var samples: [ImportedSensorSample] = []
        var events: [ImportedSensorEvent] = []
        var issues: [SensorImportIssue] = []
        var unknown = 0
        var clockPairCount = 0
        var recordingId: String?
        var captureId: String?
        var personId: String?
        var inputSourceId: String?
        var startedAt: Double?
        var completionStatus: String?
        var configVersion: String?
        var sensorUnits: [String: String] = [:]
        var clockAnchors: [(session: UInt32, mcuUs: Double, hostMs: Double, uncertaintyMs: Double)] = []
        var sawSummary = false

        func issue(_ line: Int, _ message: String) { issues.append(SensorImportIssue(id: issues.count, line: line, message: message)) }
        func number(_ value: Any?) -> Double? {
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        func values(_ value: Any?) -> [String: Double]? {
            guard let input = value as? [String: Any] else { return nil }
            var output: [String: Double] = [:]
            for (key, raw) in input {
                guard let value = number(raw) else { return nil }
                output[key] = value
            }
            return output.isEmpty ? nil : output
        }

        if format == labFormat {
            guard firstObject["recordType"] as? String == "session" else { throw SensorCaptureImportError.unsupportedFormat }
            recordingId = firstObject["sessionId"] as? String
            captureId = firstObject["captureId"] as? String
            personId = firstObject["personId"] as? String
            let provenance = firstObject["importProvenance"] as? [String: Any]
            inputSourceId = provenance?["peripheralIdentifier"] as? String ?? captureId
            startedAt = number(firstObject["startedAt"])
            completionStatus = (firstObject["status"] as? String)?.lowercased()
            if let config = firstObject["measurementConfig"] as? [String: Any] { configVersion = config["version"] as? String }
            if let configs = firstObject["sensorConfig"] as? [[String: Any]] {
                for item in configs {
                    if let id = item["sensorId"] as? String, let unit = item["unit"] as? String { sensorUnits[id] = unit }
                }
            }
            for (offset, line) in lines.dropFirst() {
                guard let row = object(line) else { issue(offset + 1, "JSONを読めません"); continue }
                switch row["recordType"] as? String {
                case "sample":
                    guard row["formatVersion"] as? String == labFormat,
                          let id = row["sensorId"] as? String, sensorIDs.contains(id),
                          let rawValues = values(row["rawValues"]),
                          let receiveTime = number(row["receivedAt"]) else {
                        issue(offset + 1, "sample行の形式、sensorId、rawValues、receivedAtのいずれかが不正です"); continue
                    }
                    let qualityObject = row["measurementQuality"] as? [String: Any]
                    let quality = (qualityObject?["status"] as? String) ?? (qualityObject?["quality"] as? String)
                    let measurement = (row["measurements"] as? [[String: Any]])?.first
                    let method = measurement?["method"] as? String
                    let methodVersion = measurement?["version"] as? String
                    let seq = number(row["sequenceNumber"]).map { String(Int64($0)) } ?? "nil"
                    let readUs = number(row["readUs"])
                    samples.append(ImportedSensorSample(id: "lab:\(offset + 1):\(seq)", personId: personId,
                        recordingId: recordingId, captureId: captureId, inputSourceId: inputSourceId, sensorId: id, values: rawValues,
                        unit: sensorUnits[id] ?? "不明", receivedAtUnixMs: receiveTime,
                        deviceTime: readUs ?? number(row["sensorTimestamp"]), deviceTimeUnit: readUs == nil ? "不明" : "µs",
                        deviceSessionId: number(row["sourceMCUSessionId"]).map(UInt32.init), mappedAtUnixMs: nil, mappingUncertaintyMs: nil,
                        quality: quality, analysisMethod: method, analysisMethodVersion: methodVersion, settingsVersion: configVersion))
                case "event":
                    guard let when = number(row["occurredAtUnixMs"]), let kind = row["kind"] as? String else {
                        issue(offset + 1, "event行に有効なoccurredAtUnixMsまたはkindがありません"); continue
                    }
                    events.append(ImportedSensorEvent(id: "lab-event:\(offset + 1)", timeUnixMs: when, deviceTime: nil,
                        kind: kind, text: (row["memo"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? kind,
                        method: row["method"] as? String))
                case "clock-pair":
                    clockPairCount += 1
                    if let session = number(row["mcuSession"]).map(UInt32.init), let mcu = Double(row["mcuNowUs"] as? String ?? ""),
                       let before = Double(row["hostUnixBeforeNs"] as? String ?? ""), let after = Double(row["hostUnixAfterNs"] as? String ?? ""), after >= before {
                        let rtt = Double(row["roundTripMonotonicNs"] as? String ?? "") ?? (after - before)
                        if (row["discontinuities"] as? [String] ?? []).isEmpty {
                            clockAnchors.append((session, mcu, (before + after) / 2_000_000, max(rtt / 2_000_000, (after - before) / 2_000_000)))
                        } else { issue(offset + 1, "時計不連続を含むclock-pairは時刻換算に使わず、元JSONLに保持しています") }
                    } else { issue(offset + 1, "clock-pairを検証できません。元JSONLには保持しています") }
                case "summary":
                    sawSummary = true
                    if let export = row["exportCompleteness"] as? [String: Any], export["status"] as? String == "incomplete" {
                        completionStatus = "incomplete export"
                        issue(offset + 1, "元JSONLは未保存データを含む不完全な書き出しです")
                    }
                case "diagnostic": break
                default: unknown += 1; issue(offset + 1, "未対応のrecordTypeです。元JSONLには保持しています")
                }
            }
        } else {
            guard firstObject["recordType"] as? String == "capture" else { throw SensorCaptureImportError.unsupportedFormat }
            recordingId = firstObject["captureId"] as? String
            captureId = firstObject["captureId"] as? String
            inputSourceId = firstObject["peripheralIdentifier"] as? String ?? firstObject["deviceName"] as? String
            if let date = firstObject["startedAt"] as? String { startedAt = ISO8601DateFormatter().date(from: date).map { $0.timeIntervalSince1970 * 1000 } }
            for (offset, line) in lines.dropFirst() {
                guard let row = object(line) else { issue(offset + 1, "JSONを読めません"); continue }
                let kind = row["recordType"] as? String
                if kind == "ble_frame" {
                    guard let payload = row["payloadBase64"] as? String, let bytes = Data(base64Encoded: payload),
                          let hostNs = row["hostReceivedUnixNs"] as? String, let ns = Double(hostNs),
                          let frame = decodeFrame(bytes) else { issue(offset + 1, "BLEフレームまたはiPhone受信時刻を復号できません"); continue }
                    guard let wireFrame = row["frame"] as? [String: Any], matchesWireFrame(wireFrame, frame) else {
                        issue(offset + 1, "BLE原本とJSONLのframe情報が一致しません"); continue
                    }
                    
                    for (sampleIndex, sample) in frame.samples.enumerated() {
                        samples.append(ImportedSensorSample(id: "ble:\(offset + 1):\(sampleIndex)", personId: nil,
                            recordingId: recordingId, captureId: captureId, inputSourceId: inputSourceId, sensorId: sample.sensor,
                            values: sample.values, unit: sample.unit, receivedAtUnixMs: ns / 1_000_000,
                            deviceTime: Double(sample.readUs), deviceTimeUnit: "µs", deviceSessionId: frame.sessionId,
                            mappedAtUnixMs: nil, mappingUncertaintyMs: nil, quality: nil,
                            analysisMethod: nil, analysisMethodVersion: nil, settingsVersion: nil))
                    }
                } else if kind == "summary" {
                    sawSummary = true
                    completionStatus = row["status"] as? String
                    if let status = completionStatus, status != "completed" {
                        issue(offset + 1, "元BLE記録は完了状態ではありません（\(status)）。受信済みサンプルだけを表示します")
                    }
                } else if ["status", "diagnostic"].contains(kind ?? "") { }
                else { unknown += 1; issue(offset + 1, "未対応のrecordTypeです。元JSONLには保持しています") }
            }
        }
        if !sawSummary {
            completionStatus = "summary missing"
            issue(lines.count, "summary行がありません。途中で終わった可能性があり、受信済みサンプルだけを表示します")
        }
        if !clockAnchors.isEmpty {
            samples = samples.map { sample in
                guard let session = sample.deviceSessionId, let deviceTime = sample.deviceTime else { return sample }
                let matching = clockAnchors.filter { $0.session == session }
                guard let nearest = matching.min(by: { abs($0.mcuUs - deviceTime) < abs($1.mcuUs - deviceTime) }) else { return sample }
                let meanX = matching.map(\.mcuUs).reduce(0, +) / Double(matching.count)
                let meanY = matching.map(\.hostMs).reduce(0, +) / Double(matching.count)
                let variance = matching.reduce(0) { $0 + pow($1.mcuUs - meanX, 2) }
                let slope = variance > 0 ? matching.reduce(0) { $0 + ($1.mcuUs - meanX) * ($1.hostMs - meanY) } / variance : 0.001
                let intercept = meanY - slope * meanX
                let residual = matching.map { abs($0.hostMs - (intercept + slope * $0.mcuUs)) }.max() ?? 0
                let uncertainty = (matching.map(\.uncertaintyMs).max() ?? nearest.uncertaintyMs) + residual
                return ImportedSensorSample(id: sample.id, personId: sample.personId, recordingId: sample.recordingId,
                    captureId: sample.captureId, inputSourceId: sample.inputSourceId, sensorId: sample.sensorId, values: sample.values, unit: sample.unit,
                    receivedAtUnixMs: sample.receivedAtUnixMs, deviceTime: sample.deviceTime, deviceTimeUnit: sample.deviceTimeUnit,
                    deviceSessionId: sample.deviceSessionId, mappedAtUnixMs: intercept + slope * deviceTime,
                    mappingUncertaintyMs: uncertainty, quality: sample.quality,
                    analysisMethod: sample.analysisMethod, analysisMethodVersion: sample.analysisMethodVersion,
                    settingsVersion: sample.settingsVersion)
            }
        }
        return ImportedSensorCapture(formatVersion: format, recordingId: recordingId, personId: personId, captureId: captureId,
            inputSourceId: inputSourceId, startedAtUnixMs: startedAt, completionStatus: completionStatus, samples: samples, events: events,
            issues: issues, unhandledRowCount: unknown, clockPairCount: clockPairCount, sourceConfiguration: configVersion,
            sourceURL: sourceURL, sourceDigest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    private struct DecodedSample { let sensor: String; let sequence: UInt32; let values: [String: Double]; let unit: String; let readUs: UInt64 }
    private struct DecodedFrame { let sessionId: UInt32; let sequence: UInt32; let samples: [DecodedSample] }

    private static func matchesWireFrame(_ wire: [String: Any], _ decoded: DecodedFrame) -> Bool {
        func number(_ value: Any?) -> Double? {
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        guard number(wire["sessionId"]).map(UInt32.init) == decoded.sessionId,
              number(wire["frameSequence"]).map(UInt32.init) == decoded.sequence,
              let listed = wire["samples"] as? [[String: Any]], listed.count == decoded.samples.count else { return false }
        for (raw, sample) in zip(listed, decoded.samples) {
            let stream = ["ppg": "PPG", "gsr": "GSR", "temperature": "TEMP", "acceleration": "ACC", "gyroscope": "GYRO"][sample.sensor]
            guard raw["stream"] as? String == stream,
                  number(raw["sequence"]).map(UInt32.init) == sample.sequence,
                  number(raw["readUs"]).map(UInt64.init) == sample.readUs,
                  raw["unit"] as? String == sample.unit,
                  let values = raw["values"] as? [String: Any], values.count == sample.values.count else { return false }
            for (key, expected) in sample.values {
                guard let actual = number(values[key]), abs(actual - expected) <= max(abs(expected) * 1e-6, 1e-6) else { return false }
            }
        }
        return true
    }

    private static func decodeFrame(_ data: Data) -> DecodedFrame? {
        let b = [UInt8](data)
        guard b.count >= 12, b[0] == 0x41, b[1] == 0x52, b[2] == 1, (1...5).contains(b[3]),
              b.count == 12 + Int(b[3]) * 32 else { return nil }
        func u32(_ i: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(b[i + $1]) << ($1 * 8) } }
        func u64(_ i: Int) -> UInt64 { (0..<8).reduce(0) { $0 | UInt64(b[i + $1]) << ($1 * 8) } }
        var samples: [DecodedSample] = []
        for index in 0..<Int(b[3]) {
            let o = 12 + index * 32, kind = b[o], flags = b[o + 1]
            guard (1...5).contains(kind), b[o + 2] == 0, b[o + 3] == 0,
                  flags <= 1, (kind == 2 || kind == 3 || flags == 0),
                  b[(o + 28)..<(o + 32)].allSatisfy({ $0 == 0 }) else { return nil }
            let readUs = u64(o + 8)
            switch kind {
            case 1:
                let ir = u32(o + 16), red = u32(o + 20)
                guard ir < (1 << 18), red < (1 << 18), u32(o + 24) == 0 else { return nil }
                samples.append(DecodedSample(sensor: "ppg", sequence: u32(o + 4), values: ["ir": Double(ir), "red": Double(red)], unit: "raw18bit", readUs: readUs))
            case 2, 3:
                let adc = u32(o + 16), mv = u32(o + 20), delay = u32(o + 24)
                guard adc < 4096, flags == 1 || (mv == 0 && delay == 0), flags == 0 || mv <= 3300 else { return nil }
                var values = ["adc": Double(adc)]
                if flags == 1 { values["millivolts"] = Double(mv); values["voltageReadDelayUs"] = Double(delay) }
                samples.append(DecodedSample(sensor: kind == 2 ? "gsr" : "temperature", sequence: u32(o + 4), values: values, unit: "raw12bit", readUs: readUs))
            default:
                let xyz = (0..<3).map { Float(bitPattern: u32(o + 16 + $0 * 4)) }
                guard xyz.allSatisfy(\.isFinite) else { return nil }
                samples.append(DecodedSample(sensor: kind == 4 ? "acceleration" : "gyroscope", sequence: u32(o + 4),
                    values: ["x": Double(xyz[0]), "y": Double(xyz[1]), "z": Double(xyz[2])], unit: kind == 4 ? "m/s2" : "rad/s", readUs: readUs))
            }
        }
        return DecodedFrame(sessionId: u32(4), sequence: u32(8), samples: samples)
    }

    private static func object(_ line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object
    }
}

struct SavedSensorImport: Codable, Identifiable, Sendable {
    let schemaVersion: Int
    let cameraRecordingId: String
    var id: String { sourceDigest }
    let sourceDigest: String
    let sourceFileName: String
    let sourceFormatVersion: String
    let sourceRecordingId: String?
    let personId: String?
    let sourceCaptureId: String?
    let inputSourceId: String?
    let importedAtUnixMs: Double
    var clockOffsetSeconds: Double
    var clockOffsetReason: String
}

struct SensorImportEntry: Identifiable, Sendable {
    let manifest: SavedSensorImport
    let capture: ImportedSensorCapture
    var id: String { manifest.sourceDigest }
}

enum SensorImportStore {
    static func directory(for cameraRecordingId: String, root: URL? = nil) throws -> URL {
        let base = try root ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("AbilityCam/SensorImports", isDirectory: true)
        let key = SHA256.hash(data: Data(cameraRecordingId.utf8)).map { String(format: "%02x", $0) }.joined()
        let folder = base.appendingPathComponent(key, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func save(_ capture: ImportedSensorCapture, data: Data, fileName: String, cameraRecordingId: String,
                     offset: Double = 0, reason: String = "同期は未確認", root: URL? = nil) throws -> SavedSensorImport {
        let dir = try directory(for: cameraRecordingId, root: root)
        let manifestURL = dir.appendingPathComponent("\(capture.sourceDigest).meta.json")
        let sourceURL = dir.appendingPathComponent("\(capture.sourceDigest).jsonl")
        if FileManager.default.fileExists(atPath: manifestURL.path) {
            return try JSONDecoder().decode(SavedSensorImport.self, from: Data(contentsOf: manifestURL))
        }
        let manifest = SavedSensorImport(schemaVersion: 1, cameraRecordingId: cameraRecordingId,
            sourceDigest: capture.sourceDigest, sourceFileName: fileName,
            sourceFormatVersion: capture.formatVersion, sourceRecordingId: capture.recordingId, personId: capture.personId,
            sourceCaptureId: capture.captureId,
            inputSourceId: capture.inputSourceId, importedAtUnixMs: Date().timeIntervalSince1970 * 1000,
            clockOffsetSeconds: offset, clockOffsetReason: reason)
        try data.write(to: sourceURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        let encoded = try JSONEncoder().encode(manifest)
        try encoded.write(to: manifestURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        return manifest
    }

    static func load(cameraRecordingId: String, root: URL? = nil) throws -> [(SavedSensorImport, ImportedSensorCapture)] {
        let dir = try directory(for: cameraRecordingId, root: root)
        let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        return try urls.compactMap { url in
            let manifest = try JSONDecoder().decode(SavedSensorImport.self, from: Data(contentsOf: url))
            let source = dir.appendingPathComponent("\(manifest.sourceDigest).jsonl")
            let bytes = try Data(contentsOf: source)
            let capture = try SensorCaptureImporter.parse(bytes, fileName: manifest.sourceFileName, sourceURL: source)
            return (manifest, capture)
        }.sorted { $0.0.importedAtUnixMs < $1.0.importedAtUnixMs }
    }

    static func update(_ manifest: SavedSensorImport, cameraRecordingId: String, root: URL? = nil) throws {
        let dir = try directory(for: cameraRecordingId, root: root)
        let url = dir.appendingPathComponent("\(manifest.sourceDigest).meta.json")
        try JSONEncoder().encode(manifest).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    static func sourceURL(_ manifest: SavedSensorImport, cameraRecordingId: String, root: URL? = nil) throws -> URL {
        try directory(for: cameraRecordingId, root: root).appendingPathComponent("\(manifest.sourceDigest).jsonl")
    }

    static func manifestURL(_ manifest: SavedSensorImport, cameraRecordingId: String, root: URL? = nil) throws -> URL {
        try directory(for: cameraRecordingId, root: root).appendingPathComponent("\(manifest.sourceDigest).meta.json")
    }
}
