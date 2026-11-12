import SwiftUI
import UniformTypeIdentifiers

struct SensorCaptureReplayPanel: View {
    let cameraRecordingId: String
    let position: Double
    var cameraEvents: [ReplayEvent] = []
    @State private var imports: [SensorImportEntry] = []
    @State private var selectedDigest = ""
    @State private var picking = false
    @State private var error: String?
    @State private var offsetText = "0"
    @State private var offsetReason = "同期は未確認"
    @State private var savedMessage: String?

    private var selected: SensorImportEntry? { imports.first { $0.id == selectedDigest } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("取得済みセンサー").font(.title3.bold())
                    Text("Cam記録ID: \(cameraRecordingId)").font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                Button { picking = true } label: { Label("JSONLを追加", systemImage: "plus") }.buttonStyle(.bordered)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.secondary) }
            if imports.isEmpty {
                ContentUnavailableView("センサー記録はありません", systemImage: "waveform.path", description: Text("カメラ・声だけの再生には影響しません。LabまたはAbilityCaptureのJSONLを追加できます。"))
            } else {
                Picker("センサー記録", selection: $selectedDigest) {
                    ForEach(imports) { item in Text(item.manifest.sourceFileName).tag(item.id) }
                }.pickerStyle(.menu)
                if let selected {
                    let manifest = selected.manifest, capture = selected.capture
                    HStack(spacing: 14) {
                        Text("センサー")
                        TextField("時計補正 秒", text: $offsetText).keyboardType(.numbersAndPunctuation).frame(width: 100)
                            .textFieldStyle(.roundedBorder)
                        Text("秒を加算").font(.caption).foregroundStyle(.secondary)
                    }
                    TextField("補正の根拠（例: 端末時刻を目視比較）", text: $offsetReason).textFieldStyle(.roundedBorder)
                    HStack {
                        Button("補正を保存") { saveOffset(manifest) }.buttonStyle(.bordered)
                        if let savedMessage { Text(savedMessage).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        if let url = try? SensorImportStore.sourceURL(manifest, cameraRecordingId: cameraRecordingId) {
                            ShareLink(item: url) { Label("原本を書き出す", systemImage: "square.and.arrow.up") }
                        }
                        if let url = try? SensorImportStore.manifestURL(manifest, cameraRecordingId: cameraRecordingId) {
                            ShareLink(item: url) { Label("時計補正・関連情報", systemImage: "doc.text") }
                        }
                    }
                    Text("本人ID: \(manifest.personId ?? "未記録")　元記録ID: \(manifest.sourceRecordingId ?? "未記録")　capture ID: \(manifest.sourceCaptureId ?? "未記録")　入力元ID: \(manifest.inputSourceId ?? "未記録")")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("\(capture.formatVersion) · \(capture.samples.count)サンプル · 時計ペア \(capture.clockPairCount)件 · 同期未確認")
                        .font(.caption).foregroundStyle(.secondary)
                    if let status = capture.completionStatus, status != "completed" {
                        Text("元記録の状態: \(status)").font(.caption).foregroundStyle(.secondary)
                    }
                    if let configuration = capture.sourceConfiguration {
                        Text("測定設定の版: \(configuration)").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("解析方法・版: \(capture.samples.last?.analysisMethod ?? "未記録") / \(capture.samples.last?.analysisMethodVersion ?? "未記録")")
                        .font(.caption).foregroundStyle(.secondary)
                    if let uncertainty = capture.samples.compactMap(\.mappingUncertaintyMs).max() {
                        Text("MCU readUsを保存済み時計ペアで受信元Unix時刻へ換算（最大不確かさ目安 ±\(Int(uncertainty.rounded())) ms）。Cam時計との同期は未確認です。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    SensorSignalsView(capture: capture, position: position, offsetSeconds: Double(offsetText) ?? 0)
                    let sourceEvents = capture.events.filter { event in
                                guard let t = event.timeUnixMs else { return true }
                                return abs(t / 1000 + (Double(offsetText) ?? 0) - position) <= 300
                            }
                    let cameraEventsNearPosition = cameraEvents.filter { abs($0.t - position) <= 300 }
                    if !sourceEvents.isEmpty || !cameraEventsNearPosition.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("出来事（現在位置の前後5分）").font(.headline)
                            ForEach(cameraEventsNearPosition) { event in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(ReplayView.time(event.t)).monospacedDigit()
                                    Text("Cam · \(event.text)")
                                }.font(.callout)
                            }
                            ForEach(sourceEvents) { event in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(event.timeUnixMs.map { ReplayView.time($0 / 1000 + (Double(offsetText) ?? 0)) } ?? "時刻不明").monospacedDigit()
                                    Text("入力記録 · \(event.kind): \(event.text)" + (event.method.map { "（\($0)）" } ?? ""))
                                }.font(.callout)
                            }
                            Text("センサーJSONLの出来事は入力元の記録です。通知の送信・到達・確認を表しません。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !capture.issues.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("読み込み時の確認事項").font(.headline)
                            ForEach(capture.issues.prefix(20)) { issue in
                                Text(issue.line > 0 ? "\(issue.line)行目: \(issue.message)" : issue.message)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text("未対応行 \(capture.unhandledRowCount)件も元JSONLをそのまま保存しています。計測時刻は機器のreadUs、受信時刻は記録元のUnix時刻として別々に保持します。グラフは受信時刻を表示軸に使い、補正秒と根拠をこのCam記録に保存します。温度ADCはraw12bitの生値です。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .task { await load() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data, .json, .plainText], allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            Task { await importFile(url) }
        }
        .onChange(of: selectedDigest) { _, _ in
            if let selected {
                offsetText = String(selected.manifest.clockOffsetSeconds)
                offsetReason = selected.manifest.clockOffsetReason
            }
        }
    }

    private func load() async {
        do {
            let loaded = try await Task.detached(priority: .utility) {
                try SensorImportStore.load(cameraRecordingId: cameraRecordingId).map { SensorImportEntry(manifest: $0.0, capture: $0.1) }
            }.value
            imports = loaded
            if selectedDigest.isEmpty { selectedDigest = imports.first?.id ?? "" }
            if let selected { offsetText = String(selected.manifest.clockOffsetSeconds); offsetReason = selected.manifest.clockOffsetReason }
        } catch { self.error = "保存済みセンサー記録を読めません: \(error.localizedDescription)" }
    }

    private func importFile(_ url: URL) async {
        do {
            let result = try await Task.detached(priority: .utility) { () throws -> SavedSensorImport in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let bytes = try Data(contentsOf: url)
                let capture = try SensorCaptureImporter.parse(bytes, fileName: url.lastPathComponent, sourceURL: url)
                return try SensorImportStore.save(capture, data: bytes, fileName: url.lastPathComponent,
                    cameraRecordingId: cameraRecordingId)
            }.value
            error = nil; savedMessage = result.sourceDigest == selectedDigest ? "同じ原本を読み込み済みです" : nil
            selectedDigest = result.sourceDigest
            await load()
        } catch { self.error = "取り込めませんでした: \(error.localizedDescription)" }
    }

    private func saveOffset(_ original: SavedSensorImport) {
        guard let offset = Double(offsetText), offset.isFinite, abs(offset) <= 86_400 else {
            error = "時計補正は±86400秒以内の数値で入力してください"; return
        }
        guard !offsetReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              offset == 0 || offsetReason != "同期は未確認" else {
            error = "時計補正の根拠を入力してください"; return
        }
        var updated = original
        updated.clockOffsetSeconds = offset
        updated.clockOffsetReason = offsetReason
        do {
            try SensorImportStore.update(updated, cameraRecordingId: cameraRecordingId)
            savedMessage = "補正値を保存しました"
            Task { await load() }
        } catch let saveError { error = "補正値を保存できません: \(saveError.localizedDescription)" }
    }
}

struct SensorSignalsView: View {
    let capture: ImportedSensorCapture
    let position: Double
    let offsetSeconds: Double

    private let definitions: [(String, String, [(String, String)])] = [
        ("ppg", "PPG", [("ir", "IR"), ("red", "Red")]),
        ("gsr", "GSR", [("adc", "ADC"), ("millivolts", "電圧 mV")]),
        ("temperature", "温度センサー", [("adc", "ADC")]),
        ("acceleration", "加速度", [("x", "X"), ("y", "Y"), ("z", "Z")]),
        ("gyroscope", "角速度", [("x", "X"), ("y", "Y"), ("z", "Z")]),
    ]

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(minimum: 180)), GridItem(.flexible(minimum: 180))], spacing: 10) {
            ForEach(definitions, id: \.0) { definition in
                let points = capture.samples.filter { $0.sensorId == definition.0 }
                if !points.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(definition.1).font(.headline)
                        Text("\(points.count)点 · \(points.last?.unit ?? "単位不明") · \(points.last?.quality ?? "品質情報なし")")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(definition.2, id: \.0) { channelEntry in
                            let channel = channelEntry.0
                            let label = channelEntry.1
                            let all = points.compactMap { point -> (Double, Double)? in
                                guard let time = point.mappedAtUnixMs ?? point.receivedAtUnixMs, let value = point.values[channel] else { return nil }
                                return (time / 1000 + offsetSeconds, value)
                            }.filter { $0.0 <= position && $0.0 >= position - 60 }
                            let strideBy = max(1, all.count / 1200)
                            let series = Swift.stride(from: 0, to: all.count, by: strideBy).map { all[$0] }
                            HStack(spacing: 8) {
                                Text(label).font(.caption.bold()).frame(width: 48, alignment: .leading)
                                GeometryReader { geo in
                                    Path { path in
                                        guard let low = series.map(\.1).min(), let high = series.map(\.1).max(), !series.isEmpty else { return }
                                        let span = max(high - low, 1e-9)
                                        for (index, item) in series.enumerated() {
                                            let point = CGPoint(x: CGFloat(min(1, max(0, (item.0 - (position - 60)) / 60))) * geo.size.width,
                                                                y: geo.size.height - CGFloat((item.1 - low) / span) * geo.size.height)
                                            if index == 0 || item.0 - series[index - 1].0 > 2 { path.move(to: point) } else { path.addLine(to: point) }
                                        }
                                    }.stroke(ContentView.navy, lineWidth: 1.5)
                                }.frame(height: 32)
                                Text(series.last.map { String(format: "%.3g", $0.1) } ?? "—").font(.caption.monospacedDigit()).frame(minWidth: 42, alignment: .trailing)
                            }
                        }
                    }
                    .padding(10)
                    .background(ContentView.paleSlate.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }
}

struct SensorOnlyReplayView: View {
    let manifest: SavedSensorImport
    let capture: ImportedSensorCapture
    @State private var position: Double
    @State private var offset: Double

    init(manifest: SavedSensorImport, capture: ImportedSensorCapture) {
        self.manifest = manifest; self.capture = capture
        let times = capture.samples.compactMap { $0.mappedAtUnixMs ?? $0.receivedAtUnixMs }.map { $0 / 1000 + manifest.clockOffsetSeconds }
        _position = State(initialValue: times.min() ?? 0)
        _offset = State(initialValue: manifest.clockOffsetSeconds)
    }

    private var start: Double { capture.samples.compactMap { $0.mappedAtUnixMs ?? $0.receivedAtUnixMs }.map { $0 / 1000 + offset }.min() ?? position }
    private var end: Double { max(capture.samples.compactMap { $0.mappedAtUnixMs ?? $0.receivedAtUnixMs }.map { $0 / 1000 + offset }.max() ?? position, start + 0.01) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("センサー記録の再生").font(.title2.bold())
                Text("\(manifest.sourceFileName) · 元記録ID \(manifest.sourceRecordingId ?? "未記録") · 本人ID \(manifest.personId ?? "未記録")")
                    .font(.caption).foregroundStyle(.secondary)
                Text("同期未確認 · 受信したUnix時刻を再生軸に使用")
                    .font(.callout).foregroundStyle(.secondary)
                SensorSignalsView(capture: capture, position: position, offsetSeconds: offset)
                ForEach(capture.events.filter { event in
                    guard let t = event.timeUnixMs else { return true }
                    return abs(t / 1000 + offset - position) <= 300
                }) { event in
                    HStack { Text(event.timeUnixMs.map { ReplayView.time($0 / 1000 + offset) } ?? "時刻不明"); Text("入力記録 · \(event.kind): \(event.text)" + (event.method.map { "（\($0)）" } ?? "")) }
                        .font(.callout)
                }
                Slider(value: $position, in: start...end).accessibilityLabel("センサー記録の再生位置")
                HStack { Text(ReplayView.time(position)); Spacer(); Text("\(capture.samples.count)サンプル") }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                ForEach(capture.issues) { issue in Text("\(issue.line)行目: \(issue.message)").font(.caption).foregroundStyle(.secondary) }
                if let url = try? SensorImportStore.sourceURL(manifest, cameraRecordingId: "standalone") {
                    ShareLink(item: url) { Label("センサーJSONL原本を書き出す", systemImage: "square.and.arrow.up") }
                }
                if let url = try? SensorImportStore.manifestURL(manifest, cameraRecordingId: "standalone") {
                    ShareLink(item: url) { Label("取込情報を書き出す", systemImage: "doc.text") }
                }
            }.padding()
        }
        .navigationTitle("センサー再生")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: position) { _, value in
            if value < start || value > end { position = min(max(value, start), end) }
        }
    }
}
