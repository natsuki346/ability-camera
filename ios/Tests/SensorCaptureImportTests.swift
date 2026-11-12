import Foundation

@main
enum SensorCaptureImportTests {
    static func main() throws {
        try testLabJsonlRoundTrip()
        try testAbilityCaptureRaw()
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--input" {
            let url = URL(fileURLWithPath: CommandLine.arguments[2])
            let bytes = try Data(contentsOf: url)
            let capture = try SensorCaptureImporter.parse(bytes, fileName: url.lastPathComponent, sourceURL: url)
            let counts = Dictionary(grouping: capture.samples, by: \.sensorId).mapValues(\.count)
            print("Actual JSONL parsed: \(capture.samples.count) samples, \(counts), \(capture.events.count) events, \(capture.issues.count) row issues, \(capture.unhandledRowCount) unknown rows")
        }
        print("Sensor capture import tests passed")
    }

    static func testLabJsonlRoundTrip() throws {
        let rows: [[String: Any]] = [
            ["recordType": "session", "formatVersion": "ability-lab.raw.v1", "sessionId": "lab-1", "startedAt": 1_000.0,
             "source": "DEVICE", "captureId": "capture-lab-1",
             "sensorConfig": [["sensorId": "gsr", "unit": "raw12bit"]], "measurementConfig": ["version": "measure-v1"]],
            ["recordType": "sample", "formatVersion": "ability-lab.raw.v1", "sessionId": "lab-1", "sensorId": "gsr",
             "sequenceNumber": 1, "sensorTimestamp": NSNull(), "receivedAt": 1_005.0, "readUs": 5_000.0,
             "sourceMCUSessionId": 3, "rawValues": ["adc": 2200.0, "custom": 7.0],
             "measurements": [["method": "raw-channel.v1", "version": "ability.measurements.v1"]], "futureField": ["kept": true]],
            ["recordType": "sample", "formatVersion": "ability-lab.raw.v1", "sessionId": "lab-1", "sensorId": "gsr",
             "sequenceNumber": 2, "sensorTimestamp": NSNull(), "receivedAt": 1_010.0, "readUs": 10_000.0,
             "rawValues": ["adc": 2200.0, "custom": 7.0]],
            ["recordType": "event", "formatVersion": "ability-lab.raw.v1", "occurredAtUnixMs": 1_007.0, "kind": "manual", "memo": "家族の記録"],
            ["recordType": "future-record", "formatVersion": "ability-lab.raw.v1", "extra": "retained"],
            ["recordType": "clock-pair", "clockPairFormatVersion": "ability-lab.sensor-clock-pair.v1", "mcuSession": 3,
             "mcuNowUs": "5000", "hostUnixBeforeNs": "1004000000", "hostUnixAfterNs": "1006000000", "roundTripMonotonicNs": "2000000"],
            ["invalid-json-row": true],
            ["recordType": "summary", "formatVersion": "ability-lab.raw.v1", "exportCompleteness": ["status": "incomplete"]],
        ]
        let serialized = try rows.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }.map { String(decoding: $0, as: UTF8.self) }
        let original = (Array(serialized.prefix(6)) + ["not valid JSON"] + Array(serialized.suffix(1))).joined(separator: "\n") + "\n"
        let bytes = Data(original.utf8)
        let source = URL(fileURLWithPath: "/tmp/source-session.jsonl")
        let parsed = try SensorCaptureImporter.parse(bytes, fileName: source.lastPathComponent, sourceURL: source)
        precondition(parsed.samples.count == 2, "equal-valued distinct samples must survive")
        precondition(parsed.samples[0].receivedAtUnixMs == 1_005)
        precondition(parsed.samples[0].deviceTime == 5_000)
        precondition(parsed.samples[0].unit == "raw12bit")
        precondition(parsed.samples[0].analysisMethod == "raw-channel.v1")
        precondition(parsed.samples[0].analysisMethodVersion == "ability.measurements.v1")
        precondition(parsed.samples[0].settingsVersion == "measure-v1")
        precondition(parsed.samples[0].personId == nil)
        precondition(parsed.samples[0].mappedAtUnixMs == 1_005)
        precondition(parsed.samples[0].mappingUncertaintyMs == 1)
        precondition(parsed.events.count == 1 && parsed.events[0].timeUnixMs == 1_007)
        precondition(parsed.unhandledRowCount == 1)
        precondition(parsed.issues.contains(where: { $0.line == 5 }))
        precondition(parsed.issues.contains(where: { $0.line == 7 && $0.message.contains("JSON") }))
        precondition(parsed.completionStatus == "incomplete export")

        let root = URL(fileURLWithPath: "/tmp/abilitycam-sensor-import-test-\(UUID().uuidString)", isDirectory: true)
        let manifest = try SensorImportStore.save(parsed, data: bytes, fileName: source.lastPathComponent,
            cameraRecordingId: "ability-cam-1", root: root)
        let duplicate = try SensorImportStore.save(parsed, data: bytes, fileName: source.lastPathComponent,
            cameraRecordingId: "ability-cam-1", root: root)
        precondition(manifest.sourceDigest == duplicate.sourceDigest)
        let originalURL = try SensorImportStore.sourceURL(manifest, cameraRecordingId: "ability-cam-1", root: root)
        let savedBytes = try Data(contentsOf: originalURL)
        precondition(savedBytes == bytes, "saved source bytes changed")
        var offsetManifest = manifest
        offsetManifest.clockOffsetSeconds = 2.5
        offsetManifest.clockOffsetReason = "時計表示を比較して補正"
        try SensorImportStore.update(offsetManifest, cameraRecordingId: "ability-cam-1", root: root)
        let loaded = try SensorImportStore.load(cameraRecordingId: "ability-cam-1", root: root)
        precondition(loaded.count == 1 && loaded[0].0.clockOffsetSeconds == 2.5)
        let reloadedBytes = try Data(contentsOf: loaded[0].1.sourceURL)
        precondition(reloadedBytes == bytes, "read/export source bytes changed")
        precondition(loaded[0].0.cameraRecordingId == "ability-cam-1")
        precondition(loaded[0].0.clockOffsetReason == "時計表示を比較して補正")
        let exportedManifest = try Data(contentsOf: SensorImportStore.manifestURL(loaded[0].0, cameraRecordingId: "ability-cam-1", root: root))
        precondition(String(decoding: exportedManifest, as: UTF8.self).contains("時計表示を比較して補正"))
    }

    static func testAbilityCaptureRaw() throws {
        var frame: [UInt8] = [0x41, 0x52, 1, 1]
        appendLE(41, to: &frame, bytes: 4); appendLE(0, to: &frame, bytes: 4)
        frame.append(contentsOf: [1, 0, 0, 0])
        appendLE(4, to: &frame, bytes: 4); appendLE(1_000_000, to: &frame, bytes: 8)
        appendLE(120_000, to: &frame, bytes: 4); appendLE(110_000, to: &frame, bytes: 4); appendLE(0, to: &frame, bytes: 4)
        frame.append(contentsOf: [0, 0, 0, 0])
        let frameJson: [String: Any] = ["sessionId": 41, "frameSequence": 0,
            "samples": [["stream": "PPG", "sequence": 4, "readUs": 1_000_000, "values": ["ir": 120_000, "red": 110_000], "unit": "raw18bit"]]]
        let rows: [[String: Any]] = [
            ["recordType": "capture", "formatVersion": "ability-lab.ble-capture.v1", "captureId": "capture-1",
             "deviceName": "Ability-Raw", "peripheralIdentifier": "device-1", "startedAt": "2026-10-30T00:00:00Z"],
            ["recordType": "ble_frame", "formatVersion": "ability-lab.ble-capture.v1", "hostReceivedUnixNs": "1793318400000000000",
             "payloadBase64": Data(frame).base64EncodedString(), "frame": frameJson],
            ["recordType": "summary", "formatVersion": "ability-lab.ble-capture.v1", "status": "completed", "frameCount": 1],
        ]
        let data = Data((try rows.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
            .map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n") + "\n").utf8)
        let parsed = try SensorCaptureImporter.parse(data, fileName: "capture.abilityble.jsonl", sourceURL: URL(fileURLWithPath: "/tmp/capture.abilityble.jsonl"))
        precondition(parsed.samples.count == 1 && parsed.samples[0].sensorId == "ppg")
        precondition(parsed.samples[0].values["ir"] == 120_000)
        precondition(parsed.samples[0].receivedAtUnixMs == 1_793_318_400_000)
        precondition(parsed.samples[0].deviceTimeUnit == "µs")
        let corruptedText = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"ir\":120000", with: "\"ir\":120001")
        let corrupted = try SensorCaptureImporter.parse(Data(corruptedText.utf8), fileName: "capture-corrupt.jsonl", sourceURL: URL(fileURLWithPath: "/tmp/capture-corrupt.jsonl"))
        precondition(corrupted.samples.isEmpty)
        precondition(corrupted.issues.contains(where: { $0.line == 2 && $0.message.contains("一致しません") }))
    }

    static func appendLE(_ number: UInt64, to bytes: inout [UInt8], bytes count: Int) {
        for index in 0..<count { bytes.append(UInt8((number >> (index * 8)) & 0xff)) }
    }
}
