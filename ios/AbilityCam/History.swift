import SwiftUI
import UniformTypeIdentifiers

/// これまでの記録の1行：日時・長さ・顔が映っていた割合・違いが出た回数・家族の印の数
struct RecordRow: View {
    let started: Date
    let durationS: Double
    let faceRatio: Double?
    let diffs: Int
    let marks: Int
    var endStatus: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Self.date.string(from: started)).font(.body.weight(.semibold)).monospacedDigit()
            HStack(spacing: 12) {
                Text(ContentView.duration(durationS))
                Text("顔 \(faceRatio.map { "\(Int(($0 * 100).rounded()))%" } ?? "–")")
                Text("違い \(diffs)回")
                Text("家族の印 \(marks)")
            }
            .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            .lineLimit(1).minimumScaleFactor(0.8)
            if let endStatus {
                Text(endStatus).font(.caption).foregroundStyle(ContentView.navy).lineLimit(2)
            }
            Text("振り返る  ›")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ContentView.navy)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    static let date: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy/M/d（E） HH:mm"
        f.locale = Locale(identifier: "ja_JP")
        return f
    }()
}

/// 撮る側：この端末の記録（sessions.jsonl の要約）。タップでリプレイ
struct CameraHistoryView: View {
    let sessions: [SessionSummary]
    let openMenu: (() -> Void)?
    let audioAnalyzer: AudioAnalyzer?
    @State private var sensorPicking = false
    @State private var sensorImports: [SensorImportEntry] = []
    @State private var sensorImportError: String?
    @State private var familyNoteMarkCounts: [String: Int] = [:]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if sessions.isEmpty {
                        Text("まだありません（記録が終わると、ここに追加されます）").foregroundStyle(.secondary)
                    }
                    ForEach(sessions.prefix(200)) { s in
                        NavigationLink(value: s.file) {
                            RecordRow(started: Date(timeIntervalSince1970: Double(s.startedMs) / 1000), durationS: s.durationS,
                                      faceRatio: s.faceRatio, diffs: s.segments,
                                      marks: s.marks + familyNoteMarkCounts[s.file, default: 0],
                                      endStatus: SessionEndLabel.text(s))
                        }
                    }
                } header: { Text("この端末の記録") }

                Section {
                    DisclosureGroup("センサー記録（詳細）") {
                        Button { sensorPicking = true } label: { Label("センサー記録を読み込む", systemImage: "waveform.path") }
                        if let sensorImportError { Text(sensorImportError).font(.caption).foregroundStyle(.secondary) }
                        if sensorImports.isEmpty {
                            Text("読み込んだセンサー記録はありません").foregroundStyle(.secondary)
                        } else {
                            ForEach(sensorImports) { entry in
                                NavigationLink {
                                    SensorOnlyReplayView(manifest: entry.manifest, capture: entry.capture)
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(entry.manifest.sourceFileName).font(.body.weight(.medium))
                                        Text("\(entry.capture.samples.count)サンプル · 同期未確認")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                Section {
                } footer: {
                    Text("記録中のものは、記録を終えると一覧に追加されます。ファイルは「ファイル」アプリの「このiPhone内」>「Ability Cam」に保存されています")
                }
            }
            .navigationTitle("記録を見る")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { MenuToolbar(openMenu: openMenu) }
            .navigationDestination(for: String.self) { file in
                ReplayLoaderView(url: SessionStore.dir.appendingPathComponent(file), audioAnalyzer: audioAnalyzer)
            }
            .fileImporter(isPresented: $sensorPicking, allowedContentTypes: [.data, .json, .plainText], allowsMultipleSelection: false) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                Task { await importSensor(url) }
            }
            .task { await loadSensorImports() }
            .task(id: sessions.prefix(200).map(\.file).joined(separator: "|")) {
                await loadFamilyNoteMarkCounts()
            }
        }
    }

    private func loadSensorImports() async {
        do {
            sensorImports = try await Task.detached(priority: .utility) {
                try SensorImportStore.load(cameraRecordingId: "standalone").map { SensorImportEntry(manifest: $0.0, capture: $0.1) }
            }.value
        }
        catch { sensorImportError = "保存済みセンサー記録を読めません: \(error.localizedDescription)" }
    }

    private func loadFamilyNoteMarkCounts() async {
        let files = sessions.prefix(200).map(\.file)
        let counts = await Task.detached(priority: .utility) {
            var result: [String: Int] = [:]
            for file in files {
                let count = SessionStore.additionalFamilyMarkCount(file: file)
                if count > 0 { result[file] = count }
            }
            return result
        }.value
        familyNoteMarkCounts = counts
    }

    private func importSensor(_ url: URL) async {
        do {
            try await Task.detached(priority: .utility) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let bytes = try Data(contentsOf: url)
                let parsed = try SensorCaptureImporter.parse(bytes, fileName: url.lastPathComponent, sourceURL: url)
                _ = try SensorImportStore.save(parsed, data: bytes, fileName: url.lastPathComponent, cameraRecordingId: "standalone")
            }.value
            sensorImportError = nil
            await loadSensorImports()
        } catch { sensorImportError = "JSONLを取り込めませんでした: \(error.localizedDescription)" }
    }
}

/// 見る側（Mac・iPad）：何も保存しないので、AirDrop で受け取った記録のファイルを「記録を開く」で開く。
/// 開いたものはこの端末のメモリにだけ置き、どこにも写さない（アプリを閉じたら一覧から消える）
struct OpenedRecordsView: View {
    @Binding var opened: [ReplayData]
    let openMenu: (() -> Void)?
    @State private var picking = false
    @State private var loading = 0
    @State private var errors: [String] = []
    @State private var audioAnalyzer = AudioAnalyzer()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { picking = true } label: {
                        Label("受け取った記録を開く", systemImage: "folder.badge.plus")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.borderedProminent)
                    if loading > 0 {
                        HStack { ProgressView(); Text("記録を読んでいます…（\(loading)件）") }
                    }
                    ForEach(errors, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                } footer: {
                    Text("「ファイル」アプリから選んでください。開いた記録は一時表示で、アプリを閉じると一覧から消えます。受け取った記録（.abilityrecord）は、読むためにこの端末の一時フォルダに取り出します。リプレイで家族のメモを足すと、開いた記録の隣のファイルに保存します")
                }
                Section {
                    if opened.isEmpty {
                        Text("まだ開いている記録はありません").foregroundStyle(.secondary)
                    }
                    ForEach(opened) { d in
                        NavigationLink(value: d.id) {
                            RecordRow(started: Date(timeIntervalSince1970: d.startT), durationS: d.durationS,
                                      faceRatio: d.faceRatio, diffs: d.diffCount, marks: d.markCount)
                        }
                    }
                    .onDelete { opened.remove(atOffsets: $0) }
                } header: { Text("一時表示中の記録") }
            }
            .navigationTitle("記録を見る")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { MenuToolbar(openMenu: openMenu) }
            .navigationDestination(for: UUID.self) { id in
                if let d = opened.first(where: { $0.id == id }) {
                    ReplayView(data: d, audioAnalyzer: audioAnalyzer) { if let u = d.sourceURL { load(u) } }   // 詳しい中身を書いたら読み直す（v1.13〜）
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.data, .json, .plainText], allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                errors = []
                for url in urls { load(url) }
            }
        }
    }

    private func load(_ url: URL) {
        loading += 1
        Task {
            let r = await Task.detached(priority: .utility) { () -> Result<OpenedRecordPayload, Error> in
                // 選んだファイルをその場で読むだけ（写さない）
                let ok = url.startAccessingSecurityScopedResource()
                defer { if ok { url.stopAccessingSecurityScopedResource() } }
                do {
                    let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
                    if let bundle = try AbilityRecordBundle.decode(bytes) {
                        let originalURL = try AbilityRecordBundle.restore(bundle)
                        do {
                            let replay = try ReplayData(data: bundle.original, name: bundle.manifest.originalFileName)
                            replay.sourceURL = originalURL
                            replay.attachFamilyNotes(try FamilyRecordFile.load(for: originalURL))
                            let identity = AbilityRecordBundle.Identity(recordingId: bundle.manifest.recordingId,
                                originalSHA256: bundle.manifest.originalSHA256, familySHA256: bundle.manifest.familySHA256)
                            return .success(OpenedRecordPayload(replay: replay, identity: identity,
                                stagingDirectory: originalURL.deletingLastPathComponent()))
                        } catch {
                            try? FileManager.default.removeItem(at: originalURL.deletingLastPathComponent())
                            throw error
                        }
                    }
                    let familyURL = FamilyRecordFile.url(for: url)
                    let family = FileManager.default.fileExists(atPath: familyURL.path)
                        ? try Data(contentsOf: familyURL, options: .mappedIfSafe) : nil
                    let identity = try AbilityRecordBundle.identity(original: bytes, fileName: url.lastPathComponent, family: family)
                    let replay = try ReplayData(data: bytes, name: url.lastPathComponent)
                    replay.sourceURL = url
                    replay.attachFamilyNotes(try FamilyRecordFile.load(for: url))
                    return .success(OpenedRecordPayload(replay: replay, identity: identity, stagingDirectory: nil))
                } catch {
                    return .failure(error)
                }
            }.value
            loading -= 1
            switch r {
            case .success(let payload):
                if let index = opened.firstIndex(where: { $0.recordingId == payload.identity.recordingId }) {
                    guard let existingURL = opened[index].sourceURL else {
                        errors.append("\(payload.replay.name)：同じ記録IDの既存内容を照合できないため、重複を避けて読み込みませんでした")
                        discardStage(payload.stagingDirectory)
                        return
                    }
                    do {
                        let existingScope = existingURL.startAccessingSecurityScopedResource()
                        defer { if existingScope { existingURL.stopAccessingSecurityScopedResource() } }
                        let oldBytes = try Data(contentsOf: existingURL, options: .mappedIfSafe)
                        let oldFamilyURL = FamilyRecordFile.url(for: existingURL)
                        let oldFamily = FileManager.default.fileExists(atPath: oldFamilyURL.path)
                            ? try Data(contentsOf: oldFamilyURL, options: .mappedIfSafe) : nil
                        let oldIdentity = try AbilityRecordBundle.identity(original: oldBytes, fileName: existingURL.lastPathComponent, family: oldFamily)
                        switch AbilityRecordBundle.reimportDisposition(existing: oldIdentity, incoming: payload.identity) {
                        case .alreadyImported:
                            errors.append("\(payload.replay.name)：同じ記録と追記を既に開いています")
                            discardStage(payload.stagingDirectory)
                        case .enrichedWithFamily:
                            opened[index] = payload.replay
                            errors.append("\(payload.replay.name)：原本が一致したため、家族追記付きの内容に切り替えました")
                        case .conflict:
                            errors.append("\(payload.replay.name)：同じ記録IDの原本または追記が異なるため、読み込みませんでした")
                            discardStage(payload.stagingDirectory)
                        case .newRecord:
                            opened.append(payload.replay)
                        }
                    } catch {
                        errors.append("\(payload.replay.name)：既に開いている記録との照合に失敗しました（\(error.localizedDescription)）")
                        discardStage(payload.stagingDirectory)
                    }
                } else {
                    opened.append(payload.replay)
                }
                opened.sort { $0.startT > $1.startT }
            case .failure(let e):
                errors.append("\(url.lastPathComponent)：\(e.localizedDescription)")
            }
        }
    }

    private func discardStage(_ directory: URL?) {
        guard let directory, directory.deletingLastPathComponent() == FileManager.default.temporaryDirectory else { return }
        try? FileManager.default.removeItem(at: directory)
    }
}

private struct OpenedRecordPayload: @unchecked Sendable {
    let replay: ReplayData
    let identity: AbilityRecordBundle.Identity
    let stagingDirectory: URL?
}

/// 記録のファイルを読んでから、リプレイを出す
struct ReplayLoaderView: View {
    let url: URL
    let audioAnalyzer: AudioAnalyzer?
    @State private var data: ReplayData?
    @State private var error: String?
    @State private var version = 0   // 詳しい中身を書いたら読み直す（v1.13〜）

    var body: some View {
        Group {
            if let data {
                ReplayView(data: data, audioAnalyzer: audioAnalyzer) { version += 1 }
                    .id(version)
            } else if let error {
                Text(error).foregroundStyle(.secondary).padding()
            } else {
                ProgressView("記録を読んでいます…")
            }
        }
        .task(id: "\(url.path)#\(version)") {
            let url = url
            let r = await Task.detached(priority: .utility)   /* v1.20〜：記録中のカメラの邪魔をしないように */ { () -> Result<ReplayData, Error> in
                do {
                    let d = try Data(contentsOf: url)
                    let r = try ReplayData(data: d, name: url.lastPathComponent)
                    r.sourceURL = url
                    r.attachFamilyNotes(try FamilyRecordFile.load(for: url))
                    return .success(r)
                } catch {
                    return .failure(error)
                }
            }.value
            switch r {
            case .success(let d): data = d
            case .failure(let e): error = "記録を読めませんでした：\(e.localizedDescription)"
            }
        }
    }
}
