import CryptoKit
import Foundation

/// A small, dependency-free container for the exact Cam JSONL plus its optional family sidecar.
enum AbilityRecordBundle {
    static let formatVersion = 1
    private static let magic = Data("ABILITYCAM-RECORD-BUNDLE\n".utf8)

    struct Manifest: Codable, Equatable {
        var formatVersion: Int
        var recordingId: String
        var originalFileName: String
        var familyFileName: String?
        var includedFiles: [String]
        var originalSHA256: String
        var familySHA256: String?
    }

    struct Content {
        var manifest: Manifest
        var original: Data
        var family: Data?
    }

    struct Identity: Equatable {
        var recordingId: String
        var originalSHA256: String
        var familySHA256: String?
    }

    enum ReimportDisposition: Equatable { case newRecord, alreadyImported, enrichedWithFamily, conflict }

    static func reimportDisposition(existing: Identity?, incoming: Identity) -> ReimportDisposition {
        guard let existing else { return .newRecord }
        guard existing.recordingId == incoming.recordingId else { return .newRecord }
        guard existing.originalSHA256 == incoming.originalSHA256 else { return .conflict }
        if existing.familySHA256 == incoming.familySHA256 { return .alreadyImported }
        if existing.familySHA256 == nil, incoming.familySHA256 != nil { return .enrichedWithFamily }
        return .conflict
    }

    enum BundleError: LocalizedError {
        case invalidContainer(String)
        case invalidOriginal(String)
        case invalidFamily(String)
        case mismatch(String)

        var errorDescription: String? {
            switch self {
            case .invalidContainer(let reason): "一体記録を読めません：\(reason)"
            case .invalidOriginal(let reason): "原本JSONLを確認できません：\(reason)"
            case .invalidFamily(let reason): "家族追記を確認できません：\(reason)"
            case .mismatch(let reason): "記録と追記が一致しません：\(reason)"
            }
        }
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func identity(original: Data, fileName: String, family: Data?) throws -> Identity {
        let recordId = try recordingId(original, fallback: fileName)
        if let family { try validateFamily(family, original: original, recordingId: recordId) }
        return Identity(recordingId: recordId, originalSHA256: digest(original), familySHA256: family.map(digest))
    }

    static func make(originalURL: URL) throws -> Data {
        let scoped = originalURL.startAccessingSecurityScopedResource()
        defer { if scoped { originalURL.stopAccessingSecurityScopedResource() } }
        let original = try Data(contentsOf: originalURL, options: .mappedIfSafe)
        let sidecarURL = FamilyRecordFile.url(for: originalURL)
        let family = FileManager.default.fileExists(atPath: sidecarURL.path)
            ? try Data(contentsOf: sidecarURL, options: .mappedIfSafe) : nil
        return try encode(original: original, originalFileName: originalURL.lastPathComponent, family: family)
    }

    static func encode(original: Data, originalFileName: String, family: Data?) throws -> Data {
        let filename = try checkedFilename(originalFileName)
        let id = try recordingId(original, fallback: filename)
        if let family { try validateFamily(family, original: original, recordingId: id) }
        let familyName = family == nil ? nil : filename + ".family.jsonl"
        let names = [filename] + (familyName.map { [$0] } ?? [])
        let manifest = Manifest(formatVersion: formatVersion, recordingId: id, originalFileName: filename,
                                familyFileName: familyName, includedFiles: names,
                                originalSHA256: digest(original), familySHA256: family.map(digest))
        let manifestData = try JSONEncoder().encode(manifest)
        guard manifestData.count <= Int(UInt32.max) else { throw BundleError.invalidContainer("manifestが大きすぎます") }
        var result = magic
        append(UInt32(manifestData.count), to: &result)
        result.append(manifestData)
        append(UInt64(original.count), to: &result)
        result.append(original)
        append(UInt64(family?.count ?? 0), to: &result)
        if let family { result.append(family) }
        return result
    }

    /// Returns nil only when the bytes are not this bundle format; malformed bundles throw.
    static func decode(_ data: Data) throws -> Content? {
        guard data.starts(with: magic) else { return nil }
        var cursor = magic.count
        let manifestSize = Int(try read(UInt32.self, from: data, cursor: &cursor))
        let manifestBytes = try take(manifestSize, from: data, cursor: &cursor)
        let manifest: Manifest
        do { manifest = try JSONDecoder().decode(Manifest.self, from: manifestBytes) }
        catch { throw BundleError.invalidContainer("manifest JSONが不正です") }
        guard manifest.formatVersion == formatVersion else { throw BundleError.invalidContainer("未対応の形式版です") }
        _ = try checkedFilename(manifest.originalFileName)
        guard manifest.includedFiles.first == manifest.originalFileName,
              manifest.includedFiles.count == (manifest.familyFileName == nil ? 1 : 2),
              manifest.includedFiles.dropFirst().first == manifest.familyFileName else {
            throw BundleError.invalidContainer("含まれるファイル一覧が不正です")
        }
        if let name = manifest.familyFileName { _ = try checkedFilename(name) }
        let originalSize = try boundedSize(read(UInt64.self, from: data, cursor: &cursor))
        let original = try take(originalSize, from: data, cursor: &cursor)
        let familySize = try boundedSize(read(UInt64.self, from: data, cursor: &cursor))
        let familyBytes = try take(familySize, from: data, cursor: &cursor)
        guard cursor == data.count else { throw BundleError.invalidContainer("末尾に未定義のデータがあります") }
        guard (manifest.familyFileName != nil) == (manifest.familySHA256 != nil),
              manifest.familyFileName != nil || familySize == 0 else {
            throw BundleError.invalidContainer("追記ファイル一覧とentryが一致しません")
        }
        let family = manifest.familyFileName == nil ? nil : familyBytes
        guard digest(original) == manifest.originalSHA256 else { throw BundleError.mismatch("原本のSHA-256が一致しません") }
        guard family.map(digest) == manifest.familySHA256 else { throw BundleError.mismatch("追記のSHA-256が一致しません") }
        let identity = try self.identity(original: original, fileName: manifest.originalFileName, family: family)
        guard identity.recordingId == manifest.recordingId else { throw BundleError.mismatch("記録IDが一致しません") }
        return Content(manifest: manifest, original: original, family: family)
    }

    /// Extracts into a fresh temporary directory; partial files are removed on any failure.
    static func restore(_ content: Content, root: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let dir = root.appendingPathComponent("abilitycam-restored-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: dir) } }
        let originalURL = dir.appendingPathComponent(content.manifest.originalFileName)
        try content.original.write(to: originalURL, options: .atomic)
        if let familyName = content.manifest.familyFileName, let family = content.family {
            try family.write(to: dir.appendingPathComponent(familyName), options: .atomic)
        }
        completed = true
        return originalURL
    }

    private static func recordingId(_ data: Data, fallback: String) throws -> String {
        guard let line = data.split(separator: 10, omittingEmptySubsequences: true).first,
              let header = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
              header["schema"] != nil else { throw BundleError.invalidOriginal("Cam JSONLのheaderがありません") }
        if let value = header["started_at_ms"] as? NSNumber { return value.stringValue }
        return fallback
    }

    private static func validateFamily(_ data: Data, original: Data, recordingId: String) throws {
        let header = original.split(separator: 10, omittingEmptySubsequences: true).first
            .flatMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] } ?? [:]
        let personId = header["person_id"] as? String
        let lines = data.split(separator: 10, omittingEmptySubsequences: true)
        var ids = Set<String>()
        for (index, line) in lines.enumerated() {
            do {
                let record = try JSONDecoder().decode(FamilyRecord.self, from: Data(line))
                guard ids.insert(record.id).inserted else { throw BundleError.invalidFamily("同じ追記IDが重複しています（行\(index + 1)）") }
                if let reference = record.observationReference {
                    guard reference.recordingId == nil || reference.recordingId == recordingId else {
                        throw BundleError.mismatch("追記行\(index + 1)の記録IDが原本と一致しません")
                    }
                    guard reference.eventId == nil || reference.eventId == record.id else {
                        throw BundleError.mismatch("追記行\(index + 1)の印IDが追記IDと一致しません")
                    }
                    guard reference.rangeStartMs == nil || reference.rangeEndMs == nil || reference.rangeStartMs! <= reference.rangeEndMs! else {
                        throw BundleError.invalidFamily("追記行\(index + 1)の観測範囲が不正です")
                    }
                    guard personId == nil || reference.personId == nil || reference.personId == personId else {
                        throw BundleError.mismatch("追記行\(index + 1)の本人IDが原本と一致しません")
                    }
                }
            } catch let error as BundleError { throw error }
            catch { throw BundleError.invalidFamily("JSON不正または必須項目不足（行\(index + 1)）") }
        }
        let marks = Set(original.split(separator: 10, omittingEmptySubsequences: true).compactMap { line -> String? in
            guard let row = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  row["type"] as? String == "event", row["kind"] as? String == "mark",
                  let time = row["t_ms"] as? NSNumber else { return nil }
            return "mark:\(time.int64Value)"
        })
        for line in lines {
            let record = try JSONDecoder().decode(FamilyRecord.self, from: Data(line))
            if record.recordKind == "family_note" {
                guard record.occurredAtMs == nil else {
                    throw BundleError.invalidFamily("独立した家族記録に印時刻が設定されています")
                }
                continue
            }
            guard marks.contains(record.id) else {
                throw BundleError.mismatch("追記ID \(record.id) に対応する印が原本にありません")
            }
        }
    }

    private static func checkedFilename(_ name: String) throws -> String {
        guard !name.isEmpty, name == URL(fileURLWithPath: name).lastPathComponent,
              name != ".", name != ".." else { throw BundleError.invalidContainer("ファイル名が不正です") }
        return name
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var bigEndian = value.bigEndian
        withUnsafeBytes(of: &bigEndian) { data.append(contentsOf: $0) }
    }

    private static func read<T: FixedWidthInteger>(_ type: T.Type, from data: Data, cursor: inout Int) throws -> T {
        let bytes = MemoryLayout<T>.size
        guard cursor <= data.count, data.count - cursor >= bytes else { throw BundleError.invalidContainer("length情報が途中で切れています") }
        var value: T = 0
        for byte in data[cursor..<(cursor + bytes)] { value = (value << 8) | T(byte) }
        cursor += bytes
        return value
    }

    private static func boundedSize(_ size: UInt64) throws -> Int {
        guard size <= UInt64(Int.max) else { throw BundleError.invalidContainer("entryが大きすぎます") }
        return Int(size)
    }

    private static func take(_ size: Int, from data: Data, cursor: inout Int) throws -> Data {
        guard size >= 0, cursor <= data.count, data.count - cursor >= size else { throw BundleError.invalidContainer("entryが途中で切れています") }
        defer { cursor += size }
        return data.subdata(in: cursor..<(cursor + size))
    }
}
