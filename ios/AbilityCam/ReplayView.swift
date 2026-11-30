import SwiftUI
import UIKit
import QuartzCore

/// 記録のリプレイ（iPhone と Mac・iPad で同じ画面）。読むだけで、印は付けない。
/// 映像は無いので、記録した表情の数値と顔の向きで顔の絵を動かす。下の帯は「カラオケの歌詞」のように右から左へ流れ、
/// 真ん中の縦線が今の位置。研究用の合計は出さない（docs/wording-guide.md）
@MainActor
struct ReplayView: View {
    let data: ReplayData
    var reload: (() -> Void)? = nil            // 詳しい中身を書いたあと、読み直す（v1.13〜）
    var audioAnalyzer: AudioAnalyzer? = nil
    @State private var editMarks = false
    @State private var selectedMark: ReplayData.MarkItem?
    @State private var bundleURL: URL?
    @State private var bundlePreparing = false
    @State private var bundleError: String?
    @State private var sharePresented = false
    @State private var shareStatus: String?
    @State private var pos: Double
    @State private var playing = false
    @State private var speed = 1.0
    @State private var span = 60.0              // 帯に出す長さ（秒）
    @State private var sensorReplay = false
    @State private var familyNotes: [FamilyRecord] = []
    @State private var focusedFamilyNoteID: String?
    @State private var familyNotesError: String?
    @AppStorage("sketchTone") private var sketchTone = SketchTone.medium

    static let speeds = [1.0, 2.0, 4.0]
    static let spans: [(Double, String)] = [(30, "30秒"), (60, "1分"), (300, "5分")]

    init(data: ReplayData, audioAnalyzer: AudioAnalyzer? = nil, reload: (() -> Void)? = nil) {
        self.data = data
        self.audioAnalyzer = audioAnalyzer
        self.reload = reload
        _pos = State(initialValue: data.startT)
    }

    private var endT: Double { max(data.endT, data.startT + 1) }
    private var current: ReplayEvent? { data.events.last { $0.t <= pos + 0.05 } }
    private var next: ReplayEvent? { data.events.first { $0.t > pos + 0.05 } }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 700
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    primaryActions
                    if let shareStatus {
                        Label(shareStatus, systemImage: "info.circle")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if let bundleError {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(bundleError, systemImage: "exclamationmark.circle")
                                .font(.callout).foregroundStyle(.secondary)
                            Button("もう一度共有する") { prepareBundle() }
                                .disabled(bundlePreparing)
                        }
                    }
                    Picker("表示", selection: $sensorReplay) {
                        Text("カメラ・声").tag(false)
                        Text("センサー").tag(true)
                    }
                    .pickerStyle(.segmented)
                    if sensorReplay {
                        SensorCaptureReplayPanel(cameraRecordingId: data.recordingId, position: pos,
                            cameraEvents: data.events.filter { if case .diff = $0.kind { return false }; return true })
                        controls
                    } else {
                        if wide {
                            HStack(alignment: .center, spacing: 24) {
                                sketch(size: min(260, geo.size.height * 0.35))
                                lyrics(large: true).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else {
                            sketch(size: min(130, geo.size.width * 0.4)).frame(maxWidth: .infinity)
                        }
                        ReplayTimeline(data: data, pos: pos, span: span, familyNotes: familyNotes,
                                       onSelectFamilyNote: selectFamilyNote)
                        familyNotesTimeline
                        if !wide { lyrics(large: false) }
                        controls
                    }
                    details
                }
                .padding()
                .frame(maxWidth: 1100)
                .frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("記録の振り返り")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $editMarks) { FamilyRecordSheet(data: data, selected: $selectedMark, position: $pos, audioAnalyzer: audioAnalyzer, saved: { reload?(); loadFamilyNotes() }) }
        .sheet(isPresented: $sharePresented, onDismiss: {
            if sharePresented == false {
                shareStatus = "共有画面を閉じました。相手への送信・到達は確認していません"
            }
        }) {
            if let bundleURL { RecordActivitySheet(item: bundleURL) }
        }
        .task(id: data.sourceURL?.path) { loadFamilyNotes() }
        .task(id: playing) { await play() }
    }

    // MARK: 上

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(RecordRow.date.string(from: Date(timeIntervalSince1970: data.startT))).font(.headline)
            Text(["長さ \(ContentView.duration(data.durationS))",
                  "顔 \(data.faceRatio.map { "\(Int(($0 * 100).rounded()))%" } ?? "–")",
                  "違い \(data.diffCount)回", "保存した数値から数え直した「声が出た」 \(data.voiceOnCount)区間（合計 \(Int(data.voiceOnS.rounded()))秒）", "家族の印 \(data.markCount)",
                  data.camera.map { "カメラ \($0)" }].compactMap { $0 }.joined(separator: "・"))
                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            ForEach(data.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var primaryActions: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button { togglePlayback() } label: {
                    Label(playing ? "一時停止" : "再生", systemImage: playing ? "pause.fill" : "play.fill")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(ContentView.navy)

                Button { prepareBundle() } label: {
                    if bundlePreparing {
                        ProgressView("準備中")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    } else {
                        Label("この記録を共有", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(bundlePreparing || data.sourceURL == nil)
            }
            Button { editMarks = true } label: {
                Label("この時点に気づきを残す", systemImage: "square.and.pencil")
                    .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .disabled(data.sourceURL == nil)
        }
    }

    private func prepareBundle() {
        guard let source = data.sourceURL else {
            bundleError = "元の記録ファイルが見つかりません。記録一覧から開き直してください"
            return
        }
        bundlePreparing = true; bundleError = nil
        shareStatus = nil
        Task {
            let result = await Task.detached(priority: .utility) { () -> Result<URL, Error> in
                do {
                    let bytes = try AbilityRecordBundle.make(originalURL: source)
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("abilitycam-\(UUID().uuidString).abilityrecord")
                    try bytes.write(to: url, options: .atomic)
                    return .success(url)
                } catch { return .failure(error) }
            }.value
            bundlePreparing = false
            switch result {
            case .success(let url):
                bundleURL = url
                shareStatus = "共有用ファイルを準備しました。送信・相手への到達はまだ確認されていません"
                sharePresented = true
            case .failure(let error): bundleError = "共有用ファイルを準備できませんでした：\(error.localizedDescription)"
            }
        }
    }

    private func togglePlayback() {
        if !playing && pos >= endT { pos = data.startT }
        playing.toggle()
    }

    private var details: some View {
        DisclosureGroup("詳細") {
            VStack(alignment: .leading, spacing: 10) {
                if let source = data.sourceURL {
                    ShareLink(item: source) {
                        Label("原本JSONLだけを共有", systemImage: "doc.text")
                    }
                    let familyURL = FamilyRecordFile.url(for: source)
                    if FileManager.default.fileExists(atPath: familyURL.path) {
                        ShareLink(item: familyURL) {
                            Label("家族の追記だけを共有", systemImage: "text.bubble")
                        }
                    }
                }
                Text("観測イベントと数値は記録当時の取得結果です。気づき・解釈は家族が追記した内容です。映像・音声は保存していません")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
        }
    }

    /// Family-authored notes remain in their sidecar, but are navigable from the replay timeline.
    /// Selecting one seeks the camera replay to its saved event time so face and voice observations
    /// from that same moment remain visible in the existing replay UI.
    private var familyNotesTimeline: some View {
        Group {
            if !familyNotes.isEmpty || familyNotesError != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text("気づきと同じ時刻の観察")
                        .font(.headline)
                    if let familyNotesError {
                        Text(familyNotesError).font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(familyNotes) { note in
                        Button {
                            selectFamilyNote(note)
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Text(note.eventAtMs.map { Self.time(Double($0) / 1000) } ?? "時刻未設定")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Text("\(note.voiceTranscription == nil ? "文字" : "音声")：\(note.prompt?.isEmpty == false ? note.prompt! : "気づき（本文未入力）")")
                                    .font(.callout).multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.turn.down.right").font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(focusedFamilyNoteID == note.id ? ContentView.navy.opacity(0.08) : Color(.secondarySystemBackground),
                                        in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        .disabled(note.eventAtMs == nil)
                    }
                    if let note = focusedFamilyNote, let eventAtMs = note.eventAtMs,
                       abs(pos - Double(eventAtMs) / 1000) <= 1.5 {
                        let observation = nearestObservation(to: pos)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("気づき：\(note.prompt?.isEmpty == false ? note.prompt! : "本文未入力")")
                                .font(.callout.weight(.semibold)).foregroundStyle(ContentView.navy)
                            Text("同じ時刻のカメラ・声の記録")
                                .font(.caption.weight(.semibold)).foregroundStyle(ContentView.navy)
                            if let observation {
                                Text(observation.summary)
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Text("この時刻の解析フレームはありません")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(ContentView.navy.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
    }

    private var focusedFamilyNote: FamilyRecord? {
        guard let focusedFamilyNoteID else { return nil }
        return familyNotes.first { $0.id == focusedFamilyNoteID }
    }

    private func nearestObservation(to time: Double) -> CamObservation? {
        data.observations.min { abs($0.t - time) < abs($1.t - time) }
    }

    private func loadFamilyNotes() {
        guard let source = data.sourceURL else { familyNotes = []; return }
        do {
            familyNotes = try FamilyRecordFile.load(for: source)
                .filter { $0.recordKind == "family_note" }
                .sorted { ($0.eventAtMs ?? $0.enteredAtMs ?? 0) < ($1.eventAtMs ?? $1.enteredAtMs ?? 0) }
            data.attachFamilyNotes(familyNotes)
            familyNotesError = nil
            if let focusedFamilyNoteID, !familyNotes.contains(where: { $0.id == focusedFamilyNoteID }) {
                self.focusedFamilyNoteID = nil
            }
        } catch {
            familyNotes = []
            familyNotesError = "気づきを読み込めませんでした：\(error.localizedDescription)"
        }
    }

    private func selectFamilyNote(_ note: FamilyRecord) {
        guard let eventAtMs = note.eventAtMs else { return }
        focusedFamilyNoteID = note.id
        playing = false
        pos = min(max(Double(eventAtMs) / 1000, data.startT), endT)
    }

    // MARK: 顔の絵

    private func sketch(size: CGFloat) -> some View {
        let shape = data.shape(at: pos)
        let s = FaceSketch(shape: shape, size: size, tone: sketchTone)
        let recorded = data.index(at: pos).map { pos - data.times[$0] <= 1 } ?? false
        return VStack(spacing: 6) {
            s
            Group {
                if !recorded {
                    Text("記録が無い時間（カメラが止まっていた）")
                } else if let shape {
                    Text(s.turnedAway ? "横を向いているため表情は参考程度"
                         : shape["yaw"] != nil ? "顔の向き：\(FaceSketch.directionText(shape))" : " ")
                } else {
                    Text("顔が読めません")
                }
            }
            .font(.callout).foregroundStyle(shape == nil ? .secondary : ContentView.navy)
            .lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    // MARK: 今の出来事（大きく）と、次に来る出来事（薄く）

    private func lyrics(large: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let e = current {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Self.time(e.t)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Text(replayEventLabel(e))
                        .font(large ? .largeTitle.bold() : .title2.bold())
                        .foregroundStyle(ContentView.navy)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("まだ出来事はありません").font(large ? .title.bold() : .title3.bold()).foregroundStyle(.secondary)
            }
            if let n = next {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Self.time(n.t)).font(.caption.monospacedDigit())
                    Text(replayEventLabel(n)).font(large ? .title3 : .body)
                }
                .foregroundStyle(.secondary.opacity(0.7))
            }
        }
        .frame(maxWidth: .infinity, minHeight: large ? 120 : 84, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }

    // MARK: 操作

    private var controls: some View {
        VStack(spacing: 10) {
            HStack {
                Text(Self.time(pos)).monospacedDigit().font(.callout.bold())
                Spacer()
                Text("\(ContentView.duration(pos - data.startT)) / \(ContentView.duration(endT - data.startT))")
                    .monospacedDigit().font(.callout).foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { pos }, set: { pos = min(max($0, data.startT), endT) }), in: data.startT...endT)
                .accessibilityLabel("時刻")
            HStack(spacing: 16) {
                Button { jump(back: true) } label: { Label("前の出来事", systemImage: "backward.end.fill") }
                    .disabled(data.events.last { $0.t < pos - 0.5 } == nil)
                Button { jump(back: false) } label: { Label("次の出来事", systemImage: "forward.end.fill") }
                    .disabled(next == nil)
            }
            .labelStyle(.iconOnly)
            .font(.title3)
            HStack {
                Picker("速さ", selection: $speed) {
                    ForEach(Self.speeds, id: \.self) { Text("\(Int($0))倍").tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("帯の長さ", selection: $span) {
                    ForEach(Self.spans, id: \.0) { Text($0.1).tag($0.0) }
                }
                .pickerStyle(.segmented)
            }
        }
    }

    private func jump(back: Bool) {
        let e = back ? data.events.last { $0.t < pos - 0.5 } : next
        if let e { pos = e.t }
    }

    private func play() async {
        guard playing else { return }
        var last = Date()
        while playing && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(33))
            let now = Date()
            pos = min(pos + now.timeIntervalSince(last) * speed, endT)
            last = now
            if pos >= endT { playing = false }
        }
    }

    static func time(_ t: Double) -> String { ViewerView.time(Date(timeIntervalSince1970: t)) }
}

/// 流れる時間の帯。真ん中の縦線（今の位置）は動かず、帯が右から左へ流れる。
/// 段は上から 場面・家族の印・いつもとの違い・顔の向き
@MainActor
struct ReplayTimeline: View {
    let data: ReplayData
    let pos: Double
    let span: Double
    var familyNotes: [FamilyRecord] = []
    var onSelectFamilyNote: (FamilyRecord) -> Void = { _ in }

    private static let laneH: CGFloat = 26
    private static let diffRowH: CGFloat = 8
    private static let gap: CGFloat = 4
    private static let labels = ["場面", "家族の印", "いつもとの違い", "顔の向き", "声の近さ"]   // いちばん下は話者の段（だれの声に近いかの参考）
    private var heights: [CGFloat] { [Self.laneH, Self.laneH, Self.diffRowH * CGFloat(DiffTarget.all.count), Self.laneH, 24] }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .trailing, spacing: Self.gap) {
                    ForEach(Array(Self.labels.enumerated()), id: \.offset) { i, l in
                        Text(l).font(.caption2).lineLimit(1).minimumScaleFactor(0.7).frame(height: heights[i])
                    }
                }
                .frame(width: 64, alignment: .trailing)
                .padding(.top, 18)
                GeometryReader { canvasGeo in
                    Canvas { ctx, size in draw(ctx, size) }
                        .gesture(SpatialTapGesture().onEnded { value in
                            let width = canvasGeo.size.width
                            guard width > 0 else { return }
                            let tappedTime = pos - span / 2 + Double(value.location.x / width) * span
                            let tolerance = max(0.35, 20 * span / Double(width))
                            if let note = familyNotes.compactMap({ note -> (FamilyRecord, Double)? in
                                note.eventAtMs.map { (note, Double($0) / 1000) }
                            }).min(by: { abs($0.1 - tappedTime) < abs($1.1 - tappedTime) }),
                               abs(note.1 - tappedTime) <= tolerance {
                                onSelectFamilyNote(note.0)
                            }
                        })
                }
                    .frame(height: 18 + heights.reduce(0, +) + Self.gap * 3 + 16)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            Text("いつもとの違いの段は、上から \(DiffTarget.all.map(\.label).joined(separator: "・"))。アンバー＝いつもより強い・大きい・高い、青灰＝いつもより小さい・低い、墨紫＝目を閉じていた、焦げ茶＝声が出た（口の動きと声の高さで数えています。だれの声かは決めておらず、普段とも比べません）。区間の長さは0.5秒未満の短い間を含み、斜線は普段が無く比べていない時間。いちばん下の「声の近さ」は、登録した声のだれに近いかの参考です（焦げ茶＝記録している人、青灰＝登録した介助者、灰＝分からない）")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("時間の帯")
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let w = size.width
        let x = { (t: Double) in w / 2 + CGFloat((t - pos) / span) * w }
        let t0 = pos - span / 2, t1 = pos + span / 2
        let top: CGFloat = 18
        var ys: [CGFloat] = []
        var y = top
        for h in heights { ys.append(y); y += h + Self.gap }
        let bottom = y - Self.gap
        func visible(_ a: Double, _ b: Double) -> CGRect? {
            guard b >= t0, a <= t1 else { return nil }
            let x0 = max(x(a), 0), x1 = min(x(b), w)
            return CGRect(x: x0, y: 0, width: max(x1 - x0, 2), height: 0)
        }
        func label(_ s: String, in r: CGRect, color: Color) {
            guard r.width > 40 else { return }
            var c = ctx
            c.clip(to: Path(r))
            c.draw(Text(s).font(.caption2).foregroundColor(color), at: CGPoint(x: r.minX + 4, y: r.midY), anchor: .leading)
        }

        // 下地と、記録が無い時間（始まりより前・終わりより後）
        for (i, h) in heights.enumerated() {
            ctx.fill(Path(CGRect(x: 0, y: ys[i], width: w, height: h)), with: .color(.secondary.opacity(0.07)))
        }
        for (a, b) in [(t0, data.startT), (data.endT, t1)] where b > a {
            ctx.fill(Path(CGRect(x: x(a), y: top, width: x(b) - x(a), height: bottom - top)), with: .color(.secondary.opacity(0.12)))
        }

        // 場面
        for r in data.scenes {
            guard var rr = visible(r.start, r.end) else { continue }
            rr.origin.y = ys[0]; rr.size.height = heights[0]
            ctx.fill(Path(roundedRect: rr, cornerRadius: 3), with: .color(ViewerView.navy.opacity(0.16)))
            label(r.value, in: rr, color: ViewerView.navy)
        }

        // いつもとの違い：普段が無い時間は斜線。指標ごとに細い段
        for r in data.noBaseline {
            guard var rr = visible(r.start, r.end) else { continue }
            rr.origin.y = ys[2]; rr.size.height = heights[2]
            hatch(ctx, rr)
        }
        for s in data.segments {
            guard var rr = visible(s.startT, s.endT), let i = DiffTarget.all.firstIndex(of: s.target) else { continue }
            rr.origin.y = ys[2] + CGFloat(i) * Self.diffRowH + 1; rr.size.height = Self.diffRowH - 2
            let color = s.target.fill(above: s.above, amber: ViewerView.amber, slate: ViewerView.slate)
            ctx.fill(Path(roundedRect: rr, cornerRadius: 2), with: .color(color.opacity(TimelineChart.fillOpacity)))
        }

        // 顔の向き
        for r in data.heads {
            guard var rr = visible(r.start, r.end) else { continue }
            rr.origin.y = ys[3]; rr.size.height = heights[3]
            ctx.fill(Path(rr), with: .color(r.value.color))
            if r.value != .oblique { label(r.value.label, in: rr, color: r.value == .front ? ViewerView.navy : .white) }
        }

        // 家族の印：縦線と名前（近すぎて重なる名前は出さない）
        var lastLabelX = -CGFloat.infinity
        for e in data.marks where e.t >= t0 && e.t <= t1 {
            let px = x(e.t)
            var line = Path()
            line.move(to: CGPoint(x: px, y: ys[1]))
            line.addLine(to: CGPoint(x: px, y: bottom))
            ctx.stroke(line, with: .color(ViewerView.navy.opacity(0.7)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            let name = e.text.replacingOccurrences(of: "家族の印：", with: "")
            guard px - lastLabelX > 56 else { continue }
            lastLabelX = px
            ctx.draw(Text(name).font(.caption2.weight(.semibold)).foregroundColor(ViewerView.navy),
                     at: CGPoint(x: px + 3, y: ys[1] + heights[1] / 2), anchor: .leading)
        }
        let linkedFamilyNoteIDs = ReplayData.linkedFamilyNoteIDs(
            familyNotes: familyNotes, markTimes: data.markItems.map(\.tMs))
        for note in familyNotes {
            guard let eventAtMs = note.eventAtMs else { continue }
            let noteTime = Double(eventAtMs) / 1000
            guard noteTime >= t0 && noteTime <= t1 else { continue }
            // A note explicitly tied to an existing mark shares that mark's marker and count.
            let linked = linkedFamilyNoteIDs.contains(note.id)
            if !linked {
                let px = x(noteTime)
                var line = Path()
                line.move(to: CGPoint(x: px, y: ys[1]))
                line.addLine(to: CGPoint(x: px, y: bottom))
                ctx.stroke(line, with: .color(ContentView.navy.opacity(0.9)),   // 家族の記録は濃紺の点線（wording-guide の色）
                           style: StrokeStyle(lineWidth: 2, dash: [2, 2]))
                if px - lastLabelX > 56 {
                    lastLabelX = px
                    let input = note.voiceTranscription == nil ? "文字" : "音声"
                    let body = note.prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let label = "\(input)：\(body.isEmpty ? "気づき" : String(body.prefix(10)))"
                    ctx.draw(Text(label).font(.caption2.weight(.semibold)).foregroundColor(ContentView.navy),
                             at: CGPoint(x: px + 3, y: ys[1] + heights[1] / 2), anchor: .leading)
                }
            }
        }

        // Saved decisions remain capture-time results. Merge only adjacent same-profile
        // windows for legible labels; do not recalculate or fill gaps in replay.
        let savedCandidates = data.events.compactMap { event -> SpeakerCandidateInterval? in
            guard event.kind == .speakerCandidate, let kind = event.candidateKind else { return nil }
            return SpeakerCandidateInterval(startAt: event.startT ?? event.t, endAt: event.t,
                                            kind: kind, personID: event.candidatePersonID)
        }
        let displayRuns = SpeakerCandidateDisplay.runs(savedCandidates, from: t0, through: t1, mergeGap: 0.05)
        var lastSpeakerLabelX = -CGFloat.infinity
        for run in displayRuns {
            let startX = x(run.startAt), endX = x(run.endAt)
            let rect = CGRect(x: max(0, startX), y: ys[4], width: max(2, min(endX, w) - max(0, startX)), height: heights[4])
            let color = Palette.speaker(run.kind)   // 撮る側・見る側と同じ色
            ctx.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(color.opacity(0.78)))
            guard rect.width >= 30 else { continue }
            let labelX = rect.midX
            guard labelX - lastSpeakerLabelX >= 54 else { continue }
            lastSpeakerLabelX = labelX
            let caregiverNames = SpeakerCandidateDisplay.nameMap(CaregiverStore.shared.caregivers.map { ($0.id, $0.name) })
            let subjectNames = SpeakerCandidateDisplay.nameMap(PersonStore.shared.people.map { ($0.id, $0.displayName) })
            let fullName = SpeakerCandidateDisplay.label(kind: run.kind, personID: run.personID,
                                                         caregiverNames: caregiverNames, subjectNames: subjectNames)
            let name = SpeakerCandidateDisplay.abbreviated(fullName, maximumCharacters: max(2, Int(rect.width / 6)))
            var labelContext = ctx
            labelContext.clip(to: Path(rect.insetBy(dx: 2, dy: 1)))
            labelContext.draw(Text(name).font(.system(size: 9, weight: .medium)).foregroundColor(.white),
                     at: CGPoint(x: labelX, y: rect.midY), anchor: .center)
        }

        // 目盛り
        let step: Double = span <= 30 ? 5 : span <= 60 ? 15 : 60
        var t = (t0 / step).rounded(.up) * step
        while t <= t1 {
            let px = x(t)
            ctx.fill(Path(CGRect(x: px - 0.25, y: top, width: 0.5, height: bottom - top)), with: .color(.secondary.opacity(0.25)))
            if abs(px - w / 2) > 40 {
                ctx.draw(Text(ViewerView.time(Date(timeIntervalSince1970: t))).font(.caption2.monospacedDigit()).foregroundColor(.secondary),
                         at: CGPoint(x: px, y: bottom + 2), anchor: .top)
            }
            t += step
        }

        // 今の位置（動かない）
        ctx.fill(Path(CGRect(x: w / 2 - 1, y: top - 4, width: 2, height: bottom - top + 8)), with: .color(ViewerView.navy))
        ctx.draw(Text(ReplayView.time(pos)).font(.caption2.monospacedDigit().weight(.semibold)).foregroundColor(ViewerView.navy),
                 at: CGPoint(x: w / 2, y: 0), anchor: .top)
    }

    private func hatch(_ ctx: GraphicsContext, _ r: CGRect) {
        var c = ctx
        c.clip(to: Path(r))
        var p = Path()
        var x = r.minX - r.height
        while x < r.maxX {
            p.move(to: CGPoint(x: x, y: r.maxY))
            p.addLine(to: CGPoint(x: x + r.height, y: r.minY))
            x += 7
        }
        c.stroke(p, with: .color(.secondary.opacity(0.35)), lineWidth: 1)
    }
}

/// Family-authored annotations are stored in an adjacent sidecar; the original Cam JSONL remains unchanged.
@MainActor
struct FamilyRecordSheet: View {
    let data: ReplayData
    @Binding var selected: ReplayData.MarkItem?
    @Binding var position: Double
    var audioAnalyzer: AudioAnalyzer? = nil
    let saved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var records: [String: FamilyRecord] = [:]
    @State private var saveErrors: [String: String] = [:]
    @State private var saveMessages: [String: String] = [:]
    @State private var confirmationPeople: [String: String] = [:]
    @State private var confirmationErrors: [String: String] = [:]
    @State private var confirmationMessages: [String: String] = [:]
    @State private var choosingEventTime: Set<String> = []
    @State private var editingIndependent: FamilyRecord?

    var body: some View {
        NavigationStack {
            List {
                if let error { Text(error).foregroundStyle(.secondary) }
                if let selected { context(for: selected) }
                createNoteSection
                ForEach(data.markItems) { mark in markSections(for: mark) }
                independentNotesSection
            }
            .navigationTitle("家族の記録")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("閉じる") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Text("家族の追記は、記録された観測結果とは別に保存します")
                    .font(.caption).foregroundStyle(.secondary).padding()
            }
            .task {
                guard let url = data.sourceURL else { return }
                do { records = Dictionary(uniqueKeysWithValues: try FamilyRecordFile.load(for: url).map { ($0.id, $0) }) }
                catch { self.error = "追記を読み込めませんでした：\(error.localizedDescription)" }
            }
            .sheet(item: $editingIndependent) { record in
                FamilyNoteEditorSheet(record: record, data: data, audioAnalyzer: audioAnalyzer, saved: { updated in
                    records[updated.id] = updated
                    saved()
                })
            }
        }
    }

    private var createNoteSection: some View {
        Section {
            Button {
                let id = "family:\(UUID().uuidString)"
                let seconds: Double? = position.isFinite ? position : nil
                editingIndependent = FamilyRecord(id: id, recordKind: "family_note", occurredAtMs: nil,
                    eventAtMs: seconds.map { Int64(($0 * 1000).rounded()) },
                    observationReference: observationReference(at: seconds, eventId: nil))
            } label: {
                Label("この時点に気づきを残す", systemImage: "square.and.pencil")
            }
            Text("再生位置を出来事の時刻の初期値にします。時刻は保存前に調整・解除できます")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var independentNotes: [FamilyRecord] {
        let allRecords: [FamilyRecord] = Array(records.values)
        let notes: [FamilyRecord] = allRecords.filter { record -> Bool in
            record.recordKind == "family_note"
        }
        return notes.sorted { left, right in
            (left.enteredAtMs ?? 0) < (right.enteredAtMs ?? 0)
        }
    }

    @ViewBuilder
    private var independentNotesSection: some View {
        let notes: [FamilyRecord] = independentNotes
        if !notes.isEmpty {
            Section("印とは別に追加した家族の気づき") {
                ForEach(notes) { (record: FamilyRecord) in
                    Button {
                        editingIndependent = record
                        if let eventTime = record.eventAtMs { position = Double(eventTime) / 1000 }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.prompt?.isEmpty == false ? record.prompt! : "気づき（本文未入力）")
                                .foregroundStyle(.primary)
                            Text("出来事 \(record.eventAtMs.map { ViewerView.time(ms: $0) } ?? "時刻未設定")・入力 \(record.enteredAtMs.map { ViewerView.time(ms: $0) } ?? "未保存")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func markSections(for mark: ReplayData.MarkItem) -> some View {
        let record = recordForMark(mark)
        let reference = observationReference(for: mark)
        Section {
            Button {
                selected = mark
                position = Double(mark.tMs) / 1000
            } label: {
                Label("この出来事の前後を見る", systemImage: "timeline.selection")
            }
            Text("印の時刻 \(ViewerView.time(ms: mark.tMs))" + (mark.by.map { "・\($0)が記録" } ?? ""))
                .font(.caption).foregroundStyle(.secondary)
        } header: { Text("家族が記録した印：\(mark.value)") }
        markEditorSection(mark: mark, record: record, reference: reference)
    }

    private func recordForMark(_ mark: ReplayData.MarkItem) -> FamilyRecord {
        var record = records[key(mark)] ?? FamilyRecord(id: key(mark), occurredAtMs: mark.tMs,
            enteredAtMs: nil, updatedAtMs: mark.detailAt, category: "家族の気づき・解釈", prompt: nil,
            interpretation: mark.value + (mark.detail.map { "・\($0)" } ?? ""),
            interpretationState: mark.value == "分からない" ? "unknown" : "answered")
        if record.interpretation != nil && record.interpretationState == nil {
            record.interpretationState = "answered"
        }
        return record
    }

    private func markEditorSection(mark: ReplayData.MarkItem, record: FamilyRecord,
                                   reference: FamilyObservationReference) -> some View {
        Section {
            markPrimaryFields(mark: mark, record: record)
            DisclosureGroup("さらに詳しく（すべて任意）") {
                markOptionalFields(mark: mark, record: record)
            }
            markMetadata(mark: mark, record: record, reference: reference)
        } header: { Text("家族の追記（解釈・対応）") }
    }

    private func markPrimaryFields(mark: ReplayData.MarkItem, record: FamilyRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("記録の種類", selection: binding(mark, record, \.category)) {
                Text("働きかけ・出来事").tag(Optional("働きかけ・出来事"))
                Text("家族の気づき・解釈").tag(Optional("家族の気づき・解釈"))
            }
            TextField("働きかけ・出来事（例：声をかけた／物を提示）", text: binding(mark, record, \.prompt), axis: .vertical)
            TextField("家族が見聞きしたこと（任意）", text: binding(mark, record, \.observed), axis: .vertical)
            TextField("家族の気づき・解釈（任意）", text: binding(mark, record, \.interpretation), axis: .vertical)
            Button("保存") { write(mark, record) }
                .buttonStyle(.borderedProminent)
            if let message = saveMessages[key(mark)] {
                Label(message, systemImage: "checkmark.circle").font(.callout).foregroundStyle(.secondary)
            }
            if let message = saveErrors[key(mark)] {
                VStack(alignment: .leading, spacing: 6) {
                    Label(message, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.secondary)
                    Button("もう一度保存") { write(mark, record) }
                }
            }
        }
    }

    private func markOptionalFields(mark: ReplayData.MarkItem, record: FamilyRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("解釈の状態", selection: choiceBinding(mark, record, \.interpretationState,
                                                           defaultValue: record.interpretation == nil ? "unanswered" : "answered")) {
                Text("未回答").tag("unanswered")
                Text("分からない").tag("unknown")
                Text("記録あり").tag("answered")
            }
            TextField("解釈の手がかり（自由記述）", text: binding(mark, record, \.evidence), axis: .vertical)
            TextField("場面", text: binding(mark, record, \.scene), axis: .vertical)
            Picker("家族の観察", selection: choiceBinding(mark, record, \.observationState,
                                                            defaultValue: record.observed == nil ? "unanswered" : "observed")) {
                Text("未回答").tag("unanswered")
                Text("見聞きした内容あり").tag("observed")
                Text("観測不能").tag("unobservable")
            }
            Picker("情報の出どころ", selection: optionalChoiceBinding(mark, record, \.inputSource)) {
                Text("未設定").tag("unanswered")
                Text("自分が見聞きした").tag("direct")
                Text("家族から聞いた").tag("relayed")
            }
            TextField("解釈した人（本人プロフィールとは別）", text: binding(mark, record, \.interpreter))
            TextField("入力した人（本人プロフィールとは別）", text: binding(mark, record, \.enteredBy))
            TextField("実施した対応", text: binding(mark, record, \.action), axis: .vertical)
            TextField("その後の変化", text: binding(mark, record, \.afterChange), axis: .vertical)
            Picker("出来事の時刻の確かさ", selection: choiceBinding(mark, record, \.occurredAtPrecision, defaultValue: "unanswered")) {
                Text("未設定").tag("unanswered")
                Text("正確").tag("exact")
                Text("おおよそ").tag("approximate")
                Text("分からない").tag("unknown")
            }
            if record.eventAtMs != nil || choosingEventTime.contains(key(mark)) {
                DatePicker("出来事の時刻", selection: eventTimeBinding(mark, record), displayedComponents: [.date, .hourAndMinute])
            } else {
                Button("出来事の時刻を指定（任意）") { choosingEventTime.insert(key(mark)) }
            }
            TextField("出来事の時刻の補足", text: binding(mark, record, \.occurredAtNote), axis: .vertical)
        }
    }

    private func markMetadata(mark: ReplayData.MarkItem, record: FamilyRecord,
                              reference: FamilyObservationReference) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("再生基準の印時刻 \(ViewerView.time(ms: mark.tMs))・出来事時刻 \(record.eventAtMs.map { ViewerView.time(ms: $0) } ?? "未入力")（\(precisionLabel(record.occurredAtPrecision))）")
                .font(.caption).foregroundStyle(.secondary)
            Text("入力 \(record.enteredAtMs.map { ViewerView.time(ms: $0) } ?? "未記録")・修正 \(record.updatedAtMs.map { ViewerView.time(ms: $0) } ?? "未修正")")
                .font(.caption).foregroundStyle(.secondary)
            Text("関連記録 \(reference.recordingId ?? "不明")・本人ID \(reference.personId ?? "不明")・印ID \(reference.eventId ?? "不明")")
                .font(.caption2).foregroundStyle(.secondary)
            Text("参照範囲 \(reference.rangeStartMs.map { ViewerView.time(ms: $0) } ?? "不明")〜\(reference.rangeEndMs.map { ViewerView.time(ms: $0) } ?? "不明")")
                .font(.caption2).foregroundStyle(.secondary)
            Text("取得状況：\(reference.acquisitionStatus ?? "未確認")")
                .font(.caption).foregroundStyle(.secondary)
            Text("解析方法：\(reference.analysisMethod ?? "未設定")・設定版：\(configurationText(reference.analysisConfiguration))")
                .font(.caption2).foregroundStyle(.secondary)
            Text("快・不快・分からないは家族が付けた解釈で、カメラの判定や正解ラベルではありません")
                .font(.caption2).foregroundStyle(.secondary)
            confirmationControls(for: record, key: key(mark)) {
                confirmMark(mark, record: record)
            }
        }
    }

    private func confirmationControls(for record: FamilyRecord, key: String,
                                      action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(confirmationSummary(record))
                .font(.callout).foregroundStyle(.secondary)
            if !isConfirmedCurrentVersion(record) {
                TextField("確認した人（任意）", text: confirmationPersonBinding(key))
                Button("内容を確認しました", action: action)
                    .buttonStyle(.bordered)
                if let message = confirmationMessages[key] {
                    Label(message, systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let message = confirmationErrors[key] {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                        Button("確認をもう一度保存", action: action)
                    }
                }
            } else if let confirmation = record.confirmations.last(where: { $0.version == record.version }) {
                Text("確認した人：\(confirmation.confirmedBy ?? "未記録")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !record.confirmations.isEmpty {
                Text("過去を含む確認履歴\n\(confirmationHistoryText(record))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Text("確認済みは、家族がこの記録内容を確認した意味です。本人の状態の正しさを証明するものではありません")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func confirmationPersonBinding(_ id: String) -> Binding<String> {
        Binding(get: { confirmationPeople[id] ?? "" }, set: { value in
            confirmationPeople[id] = value
            confirmationErrors.removeValue(forKey: id)
            confirmationMessages.removeValue(forKey: id)
        })
    }

    private func isConfirmedCurrentVersion(_ record: FamilyRecord) -> Bool {
        guard record.reviewStatus == "confirmed", let version = record.version else { return false }
        return record.confirmations.contains { confirmation in confirmation.version == version }
    }

    private func confirmationSummary(_ record: FamilyRecord) -> String {
        guard let status = record.reviewStatus else { return "確認状況不明（古い記録に確認情報がありません）" }
        if status == "unconfirmed" {
            return "未確認・記録版 \(record.version.map { String($0) } ?? "不明")"
        }
        guard isConfirmedCurrentVersion(record),
              let confirmation = record.confirmations.last(where: { $0.version == record.version }) else {
            return "確認状況不明（確認情報と記録版が一致しません）"
        }
        return "内容を確認しました・記録版 \(confirmation.version)・\(ViewerView.time(ms: confirmation.confirmedAtMs))"
    }

    private func confirmationHistoryText(_ record: FamilyRecord) -> String {
        record.confirmations.map { confirmation in
            "版 \(confirmation.version)・\(ViewerView.time(ms: confirmation.confirmedAtMs))・確認者 \(confirmation.confirmedBy ?? "未記録")"
        }.joined(separator: "\n")
    }

    private func confirmMark(_ mark: ReplayData.MarkItem, record: FamilyRecord) {
        guard let url = data.sourceURL else {
            confirmationErrors[key(mark)] = "元の記録ファイルがありません"
            return
        }
        guard let savedRecord = write(mark, record) else { return }
        do {
            let confirmed = try FamilyRecordFile.confirm(savedRecord,
                confirmedBy: confirmationPeople[key(mark)], for: url)
            records[key(mark)] = confirmed
            confirmationErrors.removeValue(forKey: key(mark))
            confirmationMessages[key(mark)] = "この記録版の確認を保存しました"
            saved()
        } catch {
            confirmationErrors[key(mark)] = "確認を保存できませんでした：\(error.localizedDescription)"
        }
    }

    private func key(_ m: ReplayData.MarkItem) -> String { "mark:\(m.tMs)" }

    private func precisionLabel(_ value: String?) -> String {
        switch value {
        case "exact": "正確"
        case "approximate": "おおよそ"
        case "unknown": "分からない"
        default: "未設定"
        }
    }

    private func binding(_ mark: ReplayData.MarkItem, _ value: FamilyRecord, _ keyPath: WritableKeyPath<FamilyRecord, String?>) -> Binding<String> {
        Binding(get: { (records[key(mark)]?[keyPath: keyPath] ?? value[keyPath: keyPath]) ?? "" }, set: { text in
            var next = records[key(mark)] ?? value
            next[keyPath: keyPath] = text.isEmpty ? nil : text
            next.reviewStatus = "unconfirmed"
            if keyPath == \.interpretation {
                if !text.isEmpty { next.interpretationState = "answered" }
                else if next.interpretationState == "answered" { next.interpretationState = nil }
            }
            if keyPath == \.observed {
                if !text.isEmpty { next.observationState = "observed" }
                else if next.observationState == "observed" { next.observationState = nil }
            }
            records[key(mark)] = next
            saveMessages.removeValue(forKey: key(mark)); saveErrors.removeValue(forKey: key(mark))
        })
    }

    private func choiceBinding(_ mark: ReplayData.MarkItem, _ value: FamilyRecord,
                               _ keyPath: WritableKeyPath<FamilyRecord, String?>, defaultValue: String) -> Binding<String> {
        Binding(get: { records[key(mark)]?[keyPath: keyPath] ?? value[keyPath: keyPath] ?? defaultValue }, set: { choice in
            var next = records[key(mark)] ?? value
            next[keyPath: keyPath] = choice == "unanswered" ? nil : choice
            next.reviewStatus = "unconfirmed"
            records[key(mark)] = next
            saveMessages.removeValue(forKey: key(mark)); saveErrors.removeValue(forKey: key(mark))
        })
    }

    private func optionalChoiceBinding(_ mark: ReplayData.MarkItem, _ value: FamilyRecord,
                                       _ keyPath: WritableKeyPath<FamilyRecord, String?>) -> Binding<String> {
        Binding(get: { records[key(mark)]?[keyPath: keyPath] ?? value[keyPath: keyPath] ?? "unanswered" }, set: { choice in
            var next = records[key(mark)] ?? value
            next[keyPath: keyPath] = choice == "unanswered" ? nil : choice
            next.reviewStatus = "unconfirmed"
            records[key(mark)] = next
            saveMessages.removeValue(forKey: key(mark)); saveErrors.removeValue(forKey: key(mark))
        })
    }

    private func eventTimeBinding(_ mark: ReplayData.MarkItem, _ value: FamilyRecord) -> Binding<Date> {
        Binding(get: {
            let ms = records[key(mark)]?.eventAtMs ?? value.eventAtMs ?? mark.tMs
            return Date(timeIntervalSince1970: Double(ms) / 1000)
        }, set: { date in
            var next = records[key(mark)] ?? value
            next.eventAtMs = Int64((date.timeIntervalSince1970 * 1000).rounded())
            next.reviewStatus = "unconfirmed"
            records[key(mark)] = next
            saveMessages.removeValue(forKey: key(mark)); saveErrors.removeValue(forKey: key(mark))
        })
    }

    private func configurationText(_ configuration: [String: FamilyJSONValue]) -> String {
        guard !configuration.isEmpty,
              let data = try? JSONEncoder().encode(configuration),
              let text = String(data: data, encoding: .utf8) else { return "不明" }
        return text
    }

    private func observationReference(for mark: ReplayData.MarkItem) -> FamilyObservationReference {
        observationReference(at: Double(mark.tMs) / 1000, eventId: key(mark))
    }

    private func observationReference(at seconds: Double?, eventId: String?) -> FamilyObservationReference {
        let start = seconds.map { max(data.startT, $0 - 30) }
        let end = seconds.map { min(data.endT, $0 + 30) }
        var samples: [CamObservation] = []
        if let start, let end, start <= end {
            samples = data.observations.filter { (observation: CamObservation) in
                observation.t >= start && observation.t <= end
            }
        }
        let acquisition: String
        if seconds == nil {
            acquisition = "再生位置不明のため参照範囲未設定"
        } else if let start, let end, start > end {
            acquisition = "指定時刻は記録範囲外"
        } else if samples.isEmpty {
            acquisition = "対象範囲のフレーム記録なし（カメラ観測不能）"
        } else {
            let faces = samples.reduce(into: 0) { (count: inout Int, observation: CamObservation) in
                if observation.face { count += 1 }
            }
            let audio = samples.reduce(into: 0) { (count: inout Int, observation: CamObservation) in
                if observation.rmsDB != nil || observation.f0Hz != nil { count += 1 }
            }
            let speaker = samples.reduce(into: 0) { (count: inout Int, observation: CamObservation) in
                if observation.voiceSelf != nil { count += 1 }
            }
            acquisition = "フレーム記録\(samples.count)件・顔検出\(faces)件・音量値\(audio)件・声の近さの値\(speaker)件"
        }
        return FamilyObservationReference(
            recordingId: data.recordingId,
            personId: data.personId,
            eventId: eventId,
            rangeStartMs: start.flatMap { s in end.flatMap { e in s <= e ? Int64((s * 1000).rounded()) : nil } },
            rangeEndMs: end.flatMap { e in start.flatMap { s in s <= e ? Int64((e * 1000).rounded()) : nil } },
            acquisitionStatus: acquisition,
            analysisMethod: "MediaPipe Face Landmarkerの顔検出・BlendShape係数とCam音声計測（保存済み結果）",
            analysisConfiguration: data.analysisConfiguration)
    }

    @discardableResult
    private func write(_ m: ReplayData.MarkItem, _ draft: FamilyRecord) -> FamilyRecord? {
        guard let url = data.sourceURL else { error = "元の記録ファイルがありません"; return nil }
        do {
            var record = records[key(m)] ?? draft
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            if record.enteredAtMs == nil { record.enteredAtMs = now }
            record.updatedAtMs = now
            let latestReference = observationReference(for: m)
            var reference = record.observationReference ?? FamilyObservationReference()
            reference.recordingId = latestReference.recordingId
            if let personId = latestReference.personId { reference.personId = personId }
            reference.eventId = latestReference.eventId
            reference.rangeStartMs = latestReference.rangeStartMs
            reference.rangeEndMs = latestReference.rangeEndMs
            reference.acquisitionStatus = latestReference.acquisitionStatus
            reference.analysisMethod = latestReference.analysisMethod
            reference.analysisConfiguration = latestReference.analysisConfiguration
            record.observationReference = reference
            try FamilyRecordFile.save(record, for: url)
            records[key(m)] = record
            saveErrors.removeValue(forKey: key(m))
            saveMessages[key(m)] = "保存しました"
            saved()
            return record
        } catch {
            saveMessages.removeValue(forKey: key(m))
            saveErrors[key(m)] = "保存できませんでした：\(error.localizedDescription)。入力内容は残っています。もう一度保存できます"
            return nil
        }
    }

    private func context(for mark: ReplayData.MarkItem) -> some View {
        let t = Double(mark.tMs) / 1000
        let inWindow: [CamObservation] = data.observations.filter { (observation: CamObservation) in
            abs(observation.t - position) <= 30
        }
        let grouped: [Int: [CamObservation]] = Dictionary(grouping: inWindow) { observation in
            Int(observation.t.rounded())
        }
        let sampleTimes: [Int] = grouped.keys.sorted()
        let sampled: [CamObservation] = sampleTimes.compactMap { time in grouped[time]?.first }
        let nearbyEvents: [ReplayEvent] = data.events.filter { (event: ReplayEvent) in
            guard abs(event.t - position) <= 30 else { return false }
            return true
        }
        return VStack(alignment: .leading, spacing: 8) {
            Text("選択した家族の印：\(ReplayView.time(t))").font(.headline)
            Text("再生位置の前後30秒（暫定表示窓）。スライダーで窓の外へ移動できます。前後関係で原因や反応を断定しません")
                .font(.caption).foregroundStyle(.secondary)
            Slider(value: $position, in: data.startT...max(data.endT, data.startT + 0.01))
            Text("再生位置 \(ReplayView.time(position)) ・\(abs(position - t) > 30 ? "印の前後30秒窓の外" : "印の前後30秒窓内")")
                .font(.caption2).foregroundStyle(.secondary)
            if inWindow.isEmpty {
                Text("この範囲のフレーム記録がありません。反応の有無は判断できません")
            } else {
                ForEach(sampled, id: \.id) { o in
                    Text("\(ReplayView.time(o.t))　\(o.summary)" + (o.latencyMs.map { "・解析遅延 \(Int($0)) ms" } ?? "・遅延不明"))
                        .font(.caption)
                }
            }
            ForEach(nearbyEvents) { e in
                let eventText = replayEventLabel(e)
                let line = if case .diff = e.kind { "保存数値からの再解析：\(eventText)" } else { eventText }
                Text("\(ReplayView.time(e.t))　\(line)").font(.caption)
            }
        }
    }
}

@MainActor
private func replayEventLabel(_ event: ReplayEvent) -> String {
    guard event.kind == .speakerCandidate, let kind = event.candidateKind else { return event.text }
    guard kind != .unknown else { return event.text }
    let name = SpeakerCandidateDisplay.label(kind: kind, personID: event.candidatePersonID,
        caregiverNames: SpeakerCandidateDisplay.nameMap(CaregiverStore.shared.caregivers.map { ($0.id, $0.name) }),
        subjectNames: SpeakerCandidateDisplay.nameMap(PersonStore.shared.people.map { ($0.id, $0.displayName) }))
    // Replay.swift が書いた「声：登録した介助者（プロフィールID …）に近い（参考）」「声：記録している人に近い（参考）」に名前を入れる
    if kind == .caregiverCandidate {
        if let id = event.candidatePersonID {
            return event.text.replacingOccurrences(of: SpeakerCandidateDisplay.voiceText(name: "登録した介助者（プロフィールID \(id)）"),
                                                    with: SpeakerCandidateDisplay.voiceText(name: name))
        }
        return event.text.replacingOccurrences(of: SpeakerCandidateDisplay.voiceText(name: "登録した介助者"),
                                               with: SpeakerCandidateDisplay.voiceText(name: "登録した介助者（登録者不明）"))
    }
    return event.text.replacingOccurrences(of: SpeakerCandidateDisplay.voiceText(name: "記録している人"),
                                           with: SpeakerCandidateDisplay.voiceText(name: name))
}

struct FamilyNoteEditorSheet: View {
    let sourceURL: URL?
    let latestObservedFrame: (() -> Int64?)?
    let audioAnalyzer: AudioAnalyzer?
    let liveModel: AnalysisModel?
    private let compactLiveMode: Bool
    private let startWithVoice: Bool
    private let centeredLiveCard: Bool
    private let onClose: (() -> Void)?
    let saved: (FamilyRecord) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var promptFocused: Bool
    @State private var draft: FamilyRecord
    @State private var persistedRecord: FamilyRecord
    @State private var timeIsSet: Bool
    @State private var eventDate: Date
    @State private var saveError: String?
    @State private var saveMessage: String?
    @State private var confirmer = ""
    @State private var confirmationError: String?
    @State private var confirmationMessage: String?
    @StateObject private var voiceInput: FamilyVoiceInputModel
    @State private var promptWasEdited = false
    @State private var voiceSessionBaseCount = 0
    @State private var textBeforeVoiceInput = ""
    @State private var voiceLimitEnded = false
    @State private var showDetails = false
    @State private var showDiscardConfirmation = false
    @State private var saveAfterVoiceStops = false
    @State private var isPersisting = false
    @State private var discardingVoiceDraft = false

    init(record: FamilyRecord, data: ReplayData, audioAnalyzer: AudioAnalyzer?, saved: @escaping (FamilyRecord) -> Void) {
        self.init(record: record, sourceURL: data.sourceURL, audioAnalyzer: audioAnalyzer, latestObservedFrame: nil, saved: saved)
    }

    init(record: FamilyRecord, sourceURL: URL?, audioAnalyzer: AudioAnalyzer?, latestObservedFrame: (() -> Int64?)? = nil,
         compactLiveMode: Bool = false, startWithVoice: Bool = false,
         centeredLiveCard: Bool = false, liveModel: AnalysisModel? = nil, onClose: (() -> Void)? = nil,
         saved: @escaping (FamilyRecord) -> Void) {
        self.sourceURL = sourceURL
        self.latestObservedFrame = latestObservedFrame
        self.audioAnalyzer = audioAnalyzer
        self.liveModel = liveModel
        self.compactLiveMode = compactLiveMode
        self.startWithVoice = startWithVoice
        self.centeredLiveCard = centeredLiveCard
        self.onClose = onClose
        self.saved = saved
        _draft = State(initialValue: record)
        _persistedRecord = State(initialValue: record)
        _voiceInput = StateObject(wrappedValue: FamilyVoiceInputModel(analyzer: audioAnalyzer, metadata: record.voiceTranscription))
        _timeIsSet = State(initialValue: record.eventAtMs != nil)
        let initialEventDate = record.eventAtMs.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? Date()
        _eventDate = State(initialValue: initialEventDate)
    }

    var body: some View {
        Group {
            if centeredLiveCard {
                if startWithVoice { voiceCenteredCard } else { centeredCard }
            } else {
                NavigationStack {
                    editorForm
                        .navigationTitle("家族の気づき")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("閉じる") { requestClose() } }
                            ToolbarItem(placement: .confirmationAction) { Button("保存") { requestSave() } }
                        }
                }
            }
        }
        .onChange(of: voiceInput.sessions) { _, sessions in
            applyVoiceDraft(sessions)
            persistLocalDraft()
        }
        .onChange(of: voiceInput.phase) { _, phase in
            handleVoicePhase(phase)
        }
        .onChange(of: draft) { _, _ in persistLocalDraft() }
        .onChange(of: timeIsSet) { _, _ in updateDraftEventTime() }
        .onChange(of: eventDate) { _, _ in updateDraftEventTime() }
        .onReceive(NotificationCenter.default.publisher(for: .abilityCamWillFinalizeBackground)) { _ in
            if voiceInput.phase == .recording { voiceInput.finish() }
            else if voiceInput.phase == .starting { voiceInput.cancel() }
        }
        .onAppear {
            if compactLiveMode && startWithVoice && voiceInput.canStart { startVoiceInput() }
            else if centeredLiveCard && compactLiveMode { promptFocused = true }
        }
        .onDisappear {
            if voiceInput.isCapturing || voiceInput.isWaitingForResult { voiceInput.cancel() }
        }
        .confirmationDialog("保存していない入力があります。閉じる前に破棄しますか？", isPresented: $showDiscardConfirmation, titleVisibility: .visible) {
            Button(centeredLiveCard && startWithVoice ? "保存せず閉じる" : "破棄して閉じる", role: .destructive) { closeEditor() }
            Button(centeredLiveCard && startWithVoice ? "記録を続ける" : "入力に戻る", role: .cancel) {}
        } message: {
            Text(centeredLiveCard && startWithVoice
                 ? "入力中の内容は保存されていません。記録を続けるか、保存せず閉じます。"
                 : "音声入力や文章は保存されていません。閉じるとこの下書きは破棄されます")
        }
    }

    private var editorForm: some View {
        Group {
            if compactLiveMode {
                Form {
                    Section("気づき") {
                        TextField("何がありましたか？", text: promptField, axis: .vertical)
                            .lineLimit(2...5)
                        compactVoiceControls
                    }
                    Section {
                        DisclosureGroup("詳しく残す", isExpanded: $showDetails) {
                            eventTimeSection
                            noteDetailsSection
                            referenceSection
                            confirmationSection
                        }
                    }
                    saveFeedbackSection
                }
            } else {
                Form {
                    noteTextSection
                    eventTimeSection
                    noteDetailsSection
                    referenceSection
                    confirmationSection
                    saveFeedbackSection
                }
            }
        }
    }

    private var centeredCard: some View {
        VStack(spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("気づきを記録").font(.headline).foregroundStyle(ContentView.navy)
                    Text(draftNeedsSaving ? "未保存" : familyRecordStatus)
                        .font(.caption).foregroundStyle(ContentView.navy.opacity(0.75))
                }
                Spacer(minLength: 4)
                Button("保存") { requestSave() }
                    .font(.callout.weight(.semibold)).buttonStyle(.borderedProminent).tint(ContentView.navy)
                    .disabled(isPersisting || saveAfterVoiceStops)
                Button("閉じる") { requestClose() }.font(.callout.weight(.medium)).buttonStyle(.bordered)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if startWithVoice {
                        VoiceMemoWaveform(model: voiceInput)
                        compactVoiceControls
                        voiceTranscriptField
                    } else {
                        TextField("何がありましたか？", text: promptField, axis: .vertical)
                            .lineLimit(6...12).textFieldStyle(.roundedBorder)
                            .font(.body)
                            .focused($promptFocused)
                            .accessibilityLabel("何がありましたか？")
                    }
                    DisclosureGroup("詳しく残す", isExpanded: $showDetails) {
                        VStack(alignment: .leading, spacing: 8) {
                            eventTimeSection
                            noteDetailsSection
                            referenceSection
                            confirmationSection
                        }
                        .padding(.top, 6)
                    }
                    .font(.callout.weight(.semibold))
                    if let saveMessage {
                        Label(saveMessage, systemImage: "checkmark.circle")
                            .font(.callout.weight(.medium)).foregroundStyle(ContentView.navy)
                    }
                    if let saveError {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(saveError).font(.callout).foregroundStyle(ContentView.navy)
                            Button("もう一度保存") { requestSave() }.buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(Color.white)
    }

    private var voiceCenteredCard: some View {
        VStack(alignment: .trailing, spacing: 8) {
            Button(action: requestClose) {
                Label("閉じる", systemImage: "xmark")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(ContentView.navy)   // 赤みはやめた（wording-guide の色）
                    .padding(.horizontal, 13).padding(.vertical, 8)
                    .background(ContentView.paleSlate, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("閉じる")

            VStack(alignment: .leading, spacing: 10) {
                Text("気づきを記録")
                    .font(.headline).foregroundStyle(ContentView.navy)

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let elapsed = voiceInput.startedAt.map { max(0, Int(context.date.timeIntervalSince($0))) } ?? 0
                            VoiceMemoWaveform(model: voiceInput)
                                .onChange(of: elapsed) { _, value in
                                    if value >= 30 && !voiceLimitEnded {
                                        voiceLimitEnded = true
                                        if voiceInput.phase == .recording { voiceInput.finish() }
                                    }
                                }
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("話した内容")
                                .font(.callout.weight(.semibold)).foregroundStyle(ContentView.navy)
                            TextField("音声認識した内容を確認・編集できます", text: promptField, axis: .vertical)
                                .lineLimit(4...8)
                                .font(.body).foregroundStyle(.black)
                                .focused($promptFocused)
                                .accessibilityLabel("話した内容")
                                .padding(12)
                                .frame(maxWidth: .infinity, minHeight: 118, maxHeight: 190, alignment: .topLeading)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(ContentView.navy.opacity(0.30), lineWidth: 1))
                            if voiceInput.phase == .processing {
                                Text("文字起こしを確定しています…").font(.caption).foregroundStyle(.secondary)
                            } else if voiceInput.phase == .failed, let error = voiceInput.errorMessage {
                                Text(error).font(.caption).foregroundStyle(.secondary)
                            }
                        }

                        Button {
                            switch voiceInput.phase {
                            case .recording:
                                voiceInput.finish()
                            case .ready, .failed, .cancelled, .idle:
                                startVoiceInput()
                            case .starting, .processing:
                                break
                            }
                        } label: {
                            let isRecording = voiceInput.phase == .recording
                            // 赤・青緑はやめ、濃紺の文で統一。入力中かどうかはアイコン（pause／mic）と文、地の色（薄い青灰／白）で分ける
                            let buttonColor = ContentView.navy
                            let buttonBackground = isRecording ? ContentView.paleSlate : Color.white
                            HStack(spacing: 8) {
                                Image(systemName: isRecording ? "pause.fill" : "mic.fill")
                                Text(voiceActionTitle)
                            }
                                .font(.callout.weight(.semibold)).foregroundStyle(buttonColor)
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(buttonBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(buttonColor.opacity(0.65), lineWidth: 1.3))
                        }
                        .buttonStyle(.plain)
                        .disabled(voiceInput.phase == .starting || voiceInput.phase == .processing
                                  || (!voiceInput.canStart && voiceInput.phase != .recording))
                    }
                }
                .scrollIndicators(.hidden)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Button(action: requestSave) {
                    Text("保存")
                        .font(.callout.weight(.bold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(ContentView.navy, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!canSaveVoiceMemo)
                .opacity(canSaveVoiceMemo ? 1 : 0.48)

                if let saveMessage {
                    Text(saveMessage).font(.caption).foregroundStyle(ContentView.navy)
                }
                if let saveError {
                    Text(saveError).font(.caption).foregroundStyle(ContentView.navy)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(ContentView.navy.opacity(0.20), lineWidth: 1))
            .shadow(color: .black.opacity(0.20), radius: 18, y: 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var canSaveVoiceMemo: Bool {
        guard voiceInput.phase == .ready, !isPersisting, !saveAfterVoiceStops else { return false }
        return !(draft.prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var voiceActionTitle: String {
        switch voiceInput.phase {
        case .recording: "音声入力を停止"
        case .ready: "音声入力を再開"
        case .starting: "音声入力を準備中"
        case .processing: "文字起こしを確定中"
        case .idle, .failed, .cancelled: "音声入力を開始"
        }
    }

    private func requestClose() {
        if hasUnsavedInput { showDiscardConfirmation = true }
        else { closeEditor() }
    }

    private func closeEditor() {
        if centeredLiveCard && startWithVoice { discardingVoiceDraft = true }
        if voiceInput.isCapturing || voiceInput.isWaitingForResult { voiceInput.cancel() }
        FamilyNoteDraftStore.remove(id: draft.id)
        if let onClose { onClose() } else { dismiss() }
    }

    private func cancelVoiceInput() {
        saveAfterVoiceStops = false
        voiceInput.cancel()
    }

    private func requestSave() {
        guard !isPersisting, !saveAfterVoiceStops else { return }
        guard centeredLiveCard && startWithVoice else { save(); return }
        switch voiceInput.phase {
        case .starting, .recording, .processing:
            saveAfterVoiceStops = true
            if voiceInput.phase == .recording { voiceInput.finish() }
            saveError = nil
            saveMessage = "音声を停止して文字起こし案を確認しています"
        case .ready:
            applyVoiceDraft(voiceInput.sessions)
            save()
        case .idle, .failed, .cancelled:
            save()
        }
    }

    private func handleVoicePhase(_ phase: FamilyVoiceInputModel.Phase) {
        guard saveAfterVoiceStops else { return }
        switch phase {
        case .recording:
            voiceInput.finish()
        case .ready:
            applyVoiceDraft(voiceInput.sessions)
            saveAfterVoiceStops = false
            save()
        case .failed, .cancelled:
            saveAfterVoiceStops = false
            saveMessage = nil
            saveError = "文字起こしの確定を確認できませんでした。取得済みの文章は残っています。内容を確認して、必要ならもう一度保存してください"
        case .idle, .starting, .processing: break
        }
    }

    private func updateDraftEventTime() {
        draft.eventAtMs = timeIsSet ? Int64((eventDate.timeIntervalSince1970 * 1000).rounded()) : nil
        persistLocalDraft()
    }

    private func persistLocalDraft() {
        guard centeredLiveCard, !discardingVoiceDraft, let sourceURL else { return }
        let textFields = [draft.prompt, draft.observed, draft.interpretation, draft.evidence, draft.scene,
                          draft.action, draft.afterChange, draft.interpreter, draft.enteredBy,
                          draft.familyInterpretationMark]
        let hasContent = textFields.contains { !($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            || !voiceInput.sessions.isEmpty
        guard hasContent, draftNeedsSaving else {
            if !draftNeedsSaving { FamilyNoteDraftStore.remove(id: draft.id) }
            return
        }
        var snapshot = draft
        snapshot.eventAtMs = timeIsSet ? Int64((eventDate.timeIntervalSince1970 * 1000).rounded()) : nil
        if let transcription = voiceInput.metadata(savedText: snapshot.prompt, declaredInputter: snapshot.enteredBy) {
            snapshot.voiceTranscription = transcription
        }
        do { try FamilyNoteDraftStore.save(snapshot, for: sourceURL) }
        catch { saveError = "未保存の入力を端末内に一時保存できませんでした：\(error.localizedDescription)" }
    }

    private var hasUnsavedInput: Bool {
        let hasContent = [draft.prompt, draft.observed, draft.interpretation, draft.evidence, draft.scene,
                          draft.action, draft.afterChange, draft.familyInterpretationMark]
            .contains { !($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            || !voiceInput.sessions.isEmpty
        return (hasContent && draftNeedsSaving)
            || voiceInput.metadata(savedText: draft.prompt, declaredInputter: draft.enteredBy)?
                .forStorage(keepOriginal: FamilyTranscriptPolicy.keepOriginal, existing: persistedRecord.voiceTranscription)
                != persistedRecord.voiceTranscription   // 保存する形（原文を外したもの）で比べる
    }

    @ViewBuilder
    private var compactVoiceControls: some View {
        if voiceInput.phase == .recording, let startedAt = voiceInput.startedAt {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let elapsed = max(0, Int(context.date.timeIntervalSince(startedAt)))
                VStack(spacing: 8) {
                    Button { voiceInput.finish() } label: {
                        Text("音声入力を停止")
                            .font(.title3.weight(.bold)).foregroundStyle(.black)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white, lineWidth: 2))
                            .padding(2)
                            .background(ContentView.navy, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    Button("キャンセル") { cancelVoiceInput() }.buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .onChange(of: elapsed) { _, value in
                    if value >= 30 && !voiceLimitEnded { voiceLimitEnded = true; voiceInput.finish() }
                }
            }
        } else if voiceInput.phase == .starting {
            VStack(spacing: 8) {
                Button("キャンセル") { cancelVoiceInput() }.buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
        } else if voiceInput.phase == .processing {
            VStack(spacing: 8) {
                Label("停止しました。文字起こし案を処理しています", systemImage: "text.bubble")
                    .font(.callout).foregroundStyle(ContentView.navy)
                Button("処理を中止") { cancelVoiceInput() }.buttonStyle(.bordered)
            }
        } else if voiceInput.phase == .ready {
            Label("文字起こし案・未確認", systemImage: "text.quote")
                .font(.callout.weight(.semibold)).foregroundStyle(ContentView.navy)
            Button("もう一度音声で入力") { startVoiceInput() }
                .buttonStyle(.bordered).disabled(!voiceInput.canStart)
        } else if voiceInput.phase == .failed {
            if let error = voiceInput.errorMessage {
                Label(error, systemImage: "exclamationmark.bubble")
                    .font(.caption).foregroundStyle(ContentView.navy).fixedSize(horizontal: false, vertical: true)
            }
            Button("もう一度音声で入力") { startVoiceInput() }
                .buttonStyle(.bordered).disabled(!voiceInput.canStart)
        } else {
            Button { startVoiceInput() } label: {
                Label("音声で入力", systemImage: "mic.fill")
                    .font(.title3.weight(.bold)).frame(maxWidth: .infinity, minHeight: 52)
            }.buttonStyle(.borderedProminent).tint(ContentView.navy).disabled(!voiceInput.canStart)
        }
        if voiceInput.sessions.contains(where: { $0.originalText?.isEmpty == false }) {
            Text("文字起こし案・未確認").font(.callout.weight(.semibold))
            DisclosureGroup("認識された案の原文") {
                ForEach(voiceInput.sessions) { session in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(session.originalText ?? "文字起こし結果なし")
                        Text("入力開始 \(ViewerView.time(ms: session.startedAtMs))・終了 \(session.endedAtMs.map { ViewerView.time(ms: $0) } ?? "未記録")")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text("\(session.recognitionMethod)・\(session.locale)・OS \(session.operatingSystemVersion ?? "不明")・モデル版 \(session.modelVersion ?? "取得不可")")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Text("周囲の声が混じる可能性があります。文章を確認・修正してください")
                .font(.caption).foregroundStyle(.secondary)
        }
        if let error = voiceInput.errorMessage {
            Text(error).font(.caption).foregroundStyle(.secondary)
            Button("もう一度音声で入力", action: startVoiceInput).disabled(!voiceInput.canStart)
        }
    }

    private var voiceTranscriptField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("話した内容・リアルタイム")
                .font(.caption.weight(.semibold)).foregroundStyle(ContentView.navy)
            TextField("話すと、認識した文字がここに表示されます", text: promptField, axis: .vertical)
                .lineLimit(4...8)
                .textFieldStyle(.plain)
                .font(.body)
                .foregroundStyle(Color.black)
                .focused($promptFocused)
                .accessibilityLabel("話した内容・リアルタイム")
                .padding(12)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white, lineWidth: 2))
                .padding(2)
                .background(ContentView.navy, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private var noteTextSection: some View {
        Section("家族の気づき") {
            Label(draftNeedsSaving ? "下書き・未保存" : familyRecordStatus,
                  systemImage: draftNeedsSaving ? "pencil" : "tray.full")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text("保存する文章（確認・修正できます）").font(.caption).foregroundStyle(.secondary)
            TextField("何がありましたか？", text: promptField, axis: .vertical)
            voiceInputControls
            Text("観察か解釈かは自動で分類しません。必要なら下の補足に分けて記録できます")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var voiceInputControls: some View {
        Button("音声で入力", action: startVoiceInput)
            .disabled(!voiceInput.canStart)
        if voiceInput.phase == .recording, let startedAt = voiceInput.startedAt {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let elapsed = max(0, Int(context.date.timeIntervalSince(startedAt)))
                Text("音声入力中・\(elapsed)秒／30秒まで")
                    .font(.callout.weight(.medium))
                    .onChange(of: elapsed) { _, value in
                        if value >= 30 && !voiceLimitEnded { voiceLimitEnded = true; voiceInput.finish() }
                    }
            }
            Button("終了して確認") { voiceInput.finish() }
            Button("音声入力をキャンセル") { voiceInput.cancel() }
        } else if voiceInput.phase == .starting {
            Label("端末内の音声認識を準備しています", systemImage: "mic")
                .font(.callout).foregroundStyle(.secondary)
            Button("キャンセル") { voiceInput.cancel() }
        } else if voiceInput.isWaitingForResult {
            Label("文字起こし案を処理中です", systemImage: "text.bubble")
                .font(.callout).foregroundStyle(.secondary)
            Button("入力を中止") { voiceInput.cancel() }
        }
        if voiceInput.sessions.contains(where: { $0.originalText?.isEmpty == false }) {
            Text("文字起こし案・未確認")
                .font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            Text("周囲の声が混じることがあります。内容を確認・修正してください。声の近さの表示は、文字起こしのだれが話したかを確かめたものではありません")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("認識された案の原文・入力区間") {
                ForEach(voiceInput.sessions) { session in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.originalText ?? "文字起こし結果なし").font(.callout)
                        Text("入力開始 \(ViewerView.time(ms: session.startedAtMs))・終了 \(session.endedAtMs.map { ViewerView.time(ms: $0) } ?? "未記録")")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text("\(session.recognitionMethod)・\(session.locale)・OS \(session.operatingSystemVersion ?? "不明")・モデル版 \(session.modelVersion ?? "取得不可")")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        if let error = voiceInput.errorMessage {
            Text(error).font(.caption).foregroundStyle(.secondary)
            if voiceInput.phase == .failed || voiceInput.phase == .cancelled {
                if !voiceInput.canStart { Button("待機中の音声認識を中止") { voiceInput.cancel() } }
                Button("もう一度音声で入力", action: startVoiceInput).disabled(!voiceInput.canStart)
            }
        }
        TextField("申告された入力者（任意）", text: field(\.enteredBy))
        Text("端末内認識に対応しない場合は音声入力を行わず、文字入力を使えます。音声は保存・外部送信しません")
            .font(.caption2).foregroundStyle(.secondary)
    }

    private func startVoiceInput() {
        textBeforeVoiceInput = draft.prompt ?? ""
        voiceSessionBaseCount = voiceInput.sessions.count
        promptWasEdited = false
        voiceLimitEnded = false
        voiceInput.start()
    }

    private var promptField: Binding<String> {
        Binding(get: { draft.prompt ?? "" }, set: { value in
            draft.prompt = value.isEmpty ? nil : value
            promptWasEdited = true
            saveError = nil; saveMessage = nil
        })
    }

    private var draftNeedsSaving: Bool {
        draft.enteredAtMs == nil || draft.revision(changedAtMs: nil) != persistedRecord.revision(changedAtMs: nil)
    }

    private var familyRecordStatus: String {
        switch draft.reviewStatus {
        case "confirmed": "保存済み・家族が内容を確認"
        case "unconfirmed": "保存済み・内容未確認"
        default: "保存済み・確認状況不明"
        }
    }

    private func applyVoiceDraft(_ sessions: [FamilyVoiceTranscriptionSession]) {
        guard let latestText = sessions.dropFirst(min(voiceSessionBaseCount, sessions.count))
            .compactMap(\.originalText).last(where: { !$0.isEmpty }), !promptWasEdited else { return }
        let combined = FamilyVoiceTranscriptText.replacingLatestPartial(previousText: textBeforeVoiceInput,
                                                                         latestPartial: latestText)
        draft.prompt = combined.isEmpty ? nil : combined
        saveError = nil; saveMessage = nil
    }

    private var eventTimeSection: some View {
        Section("出来事の時刻") {
            Toggle("時刻を記録する", isOn: $timeIsSet)
            if timeIsSet {
                DatePicker("出来事の時刻", selection: $eventDate, displayedComponents: [.date, .hourAndMinute])
                Picker("時刻の確かさ", selection: optionalField(\.occurredAtPrecision)) {
                    Text("未設定").tag(Optional<String>.none)
                    Text("正確").tag(Optional("exact"))
                    Text("おおよそ").tag(Optional("approximate"))
                    Text("分からない").tag(Optional("unknown"))
                }
            }
            Text("初期値は記録の再生位置です。再生位置が分からない場合は、時刻を設定せず保存できます")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var noteDetailsSection: some View {
        Section("必要な場合だけ補足") {
            DisclosureGroup("観察・解釈・対応を追加") {
                TextField("見えた・聞こえたこと", text: field(\.observed), axis: .vertical)
                TextField("どう受け取ったか", text: field(\.interpretation), axis: .vertical)
                TextField("何を手がかりにしたか", text: field(\.evidence), axis: .vertical)
                TextField("場面", text: field(\.scene), axis: .vertical)
                Picker("家族の印（任意・家族の解釈）", selection: Binding(
                    get: { draft.familyInterpretationMark ?? "" },
                    set: { value in
                        draft.familyInterpretationMark = value.isEmpty ? nil : value
                        saveError = nil; saveMessage = nil
                    })) {
                    Text("記録しない").tag("")
                    ForEach(Mark.allCases) { mark in Text(mark.rawValue).tag(mark.rawValue) }
                }
                Text("自動観測や正解ラベルではなく、家族が選んだ解釈として保存します")
                    .font(.caption2).foregroundStyle(.secondary)
                Picker("情報の出どころ", selection: optionalField(\.inputSource)) {
                    Text("未設定").tag(Optional<String>.none)
                    Text("自分が見聞きした").tag(Optional("direct"))
                    Text("家族から聞いた").tag(Optional("relayed"))
                }
                TextField("解釈した人", text: field(\.interpreter))
                TextField("入力した人", text: field(\.enteredBy))
                TextField("対応", text: field(\.action), axis: .vertical)
                TextField("その後の変化", text: field(\.afterChange), axis: .vertical)
            }
        }
    }

    private var referenceSection: some View {
        Section("関連情報") {
            Text("記録ID：\(draft.observationReference?.recordingId ?? "不明")")
            Text("本人ID：\(draft.observationReference?.personId ?? "不明")")
            Text("観測範囲：\(draft.observationReference?.rangeStartMs.map { ViewerView.time(ms: $0) } ?? "不明")〜\(draft.observationReference?.rangeEndMs.map { ViewerView.time(ms: $0) } ?? "不明")")
            Text("取得状況：\(draft.observationReference?.acquisitionStatus ?? "未確認")")
                .font(.caption).foregroundStyle(.secondary)
            Text("解析方法：\(draft.observationReference?.analysisMethod ?? "未設定")")
                .font(.caption).foregroundStyle(.secondary)
            Text("解析設定：\(configurationSummary)")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var confirmationSection: some View {
        Section("家族の確認") {
            Text(confirmationSummary)
                .font(.callout).foregroundStyle(.secondary)
            if !draft.confirmations.isEmpty {
                Text("過去を含む確認履歴\n\(confirmationHistoryText)")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if confirmationNeedsAction {
                TextField("確認した人（任意）", text: $confirmer)
                Button("内容を確認しました") { confirm() }
                    .buttonStyle(.bordered)
                if let confirmationMessage {
                    Label(confirmationMessage, systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let confirmationError {
                    Text(confirmationError).font(.caption).foregroundStyle(.secondary)
                    Button("確認をもう一度保存") { confirm() }
                }
            }
            Text("記録内容を家族が確認した意味です。本人の状態の正しさを証明するものではありません")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var saveFeedbackSection: some View {
        if let saveMessage { Text(saveMessage).foregroundStyle(.secondary) }
        if let saveError {
            Section {
                Text(saveError).foregroundStyle(.secondary)
                Button("もう一度保存") { save() }
            }
        }
    }

    private func field(_ keyPath: WritableKeyPath<FamilyRecord, String?>) -> Binding<String> {
        Binding(get: { draft[keyPath: keyPath] ?? "" }, set: { value in
            draft[keyPath: keyPath] = value.isEmpty ? nil : value
            saveError = nil; saveMessage = nil
        })
    }

    private func optionalField(_ keyPath: WritableKeyPath<FamilyRecord, String?>) -> Binding<String?> {
        Binding(get: { draft[keyPath: keyPath] }, set: { value in
            draft[keyPath: keyPath] = value
            saveError = nil; saveMessage = nil
        })
    }

    private var configurationSummary: String {
        guard let configuration = draft.observationReference?.analysisConfiguration,
              !configuration.isEmpty,
              let bytes = try? JSONEncoder().encode(configuration),
              let text = String(data: bytes, encoding: .utf8) else { return "不明" }
        return text
    }

    private var confirmationSummary: String {
        if draft.revision(changedAtMs: nil) != persistedRecord.revision(changedAtMs: nil) {
            return "未保存の変更があります。保存後はこの版の再確認が必要です"
        }
        guard let status = draft.reviewStatus else {
            return "確認状況不明（古い記録に確認情報がありません）"
        }
        if status == "unconfirmed" {
            return "未確認・記録版 \(draft.version.map { String($0) } ?? "不明")"
        }
        guard status == "confirmed", let version = draft.version,
              let confirmation = draft.confirmations.last(where: { $0.version == version }) else {
            return "確認状況不明（確認情報と記録版が一致しません）"
        }
        return "内容を確認しました・記録版 \(version)・\(ViewerView.time(ms: confirmation.confirmedAtMs))・確認した人：\(confirmation.confirmedBy ?? "未記録")"
    }

    private var confirmationHistoryText: String {
        draft.confirmations.map { confirmation in
            "版 \(confirmation.version)・\(ViewerView.time(ms: confirmation.confirmedAtMs))・確認者 \(confirmation.confirmedBy ?? "未記録")"
        }.joined(separator: "\n")
    }

    private var confirmationNeedsAction: Bool {
        if draft.revision(changedAtMs: nil) != persistedRecord.revision(changedAtMs: nil) { return true }
        guard draft.reviewStatus == "confirmed", let version = draft.version else { return true }
        return !draft.confirmations.contains { confirmation in confirmation.version == version }
    }

    private func save() {
        guard !isPersisting else { return }
        guard draftNeedsSaving else { saveMessage = "すでに保存されています"; return }
        isPersisting = true
        defer { isPersisting = false }
        _ = persistDraft()
    }

    @discardableResult
    private func persistDraft() -> FamilyRecord? {
        guard let source = sourceURL else {
            saveError = "元の記録ファイルが見つかりません。記録一覧から開き直してください"
            return nil
        }
        guard !(draft.prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            saveError = "「何がありましたか？」を入力してください。入力内容は残っています"
            return nil
        }
        do {
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            var candidate = draft
            candidate.recordKind = "family_note"
            candidate.occurredAtMs = nil
            candidate.eventAtMs = timeIsSet ? Int64((eventDate.timeIntervalSince1970 * 1000).rounded()) : nil
            if candidate.enteredAtMs == nil { candidate.enteredAtMs = now }
            candidate.updatedAtMs = now
            if let observedAt = latestObservedFrame?(), var reference = candidate.observationReference {
                reference.includeRecordedFrame(at: observedAt, noLaterThan: now)
                candidate.observationReference = reference
            }
            if let transcription = voiceInput.metadata(savedText: candidate.prompt, declaredInputter: candidate.enteredBy) {
                candidate.voiceTranscription = transcription
            }
            try FamilyRecordFile.save(candidate, for: source)
            guard let persisted = try FamilyRecordFile.load(for: source).first(where: { $0.id == candidate.id }) else {
                throw FamilyNoteEditorError.recordMissing
            }
            draft = persisted
            persistedRecord = persisted
            FamilyNoteDraftStore.remove(id: persisted.id)
            voiceInput.freezeResultsAfterSave()
            saveError = nil
            let transcriptUncertain = voiceInput.sessions.contains { ["failed", "timed_out", "cancelled", "no_result"].contains($0.status) }
            saveMessage = transcriptUncertain ? "保存しました（音声認識は未確定）" : "保存しました"
            confirmationError = nil; confirmationMessage = nil
            saved(persisted)
            return persisted
        } catch {
            saveMessage = nil
            saveError = "保存できませんでした：\(error.localizedDescription)。入力内容は残っています。もう一度保存できます"
            return nil
        }
    }

    private func confirm() {
        guard let record = persistDraft(), let source = sourceURL else { return }
        do {
            let confirmed = try FamilyRecordFile.confirm(record, confirmedBy: confirmer, for: source)
            draft = confirmed
            persistedRecord = confirmed
            confirmationError = nil
            confirmationMessage = "この記録版の確認を保存しました"
            saved(confirmed)
        } catch {
            confirmationMessage = nil
            confirmationError = "確認を保存できませんでした：\(error.localizedDescription)。記録内容は保存されています。確認を再試行できます"
        }
    }
}

private struct VoiceMemoWaveform: View {
    @ObservedObject var model: FamilyVoiceInputModel
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.15)) { context in
            let elapsed = model.startedAt.map { max(0, Int(context.date.timeIntervalSince($0))) } ?? 0
            VStack(spacing: 12) {
                Text(statusText(elapsed: elapsed))
                    .font(.callout.weight(.semibold)).foregroundStyle(.black)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Color.white, in: Capsule())
                    .overlay(Capsule().stroke(Color.white, lineWidth: 2))
                Canvas { context, size in
                    let center = size.height / 2
                    var baseline = Path()
                    baseline.move(to: CGPoint(x: 0, y: center))
                    baseline.addLine(to: CGPoint(x: size.width, y: center))
                    context.stroke(baseline, with: .color(Color.white.opacity(0.35)), lineWidth: 1)
                    let levels = model.waveformLevels
                    guard !levels.isEmpty else { return }
                    let step = size.width / CGFloat(levels.count)
                    for (index, level) in levels.enumerated() {
                        let x = step * (CGFloat(index) + 0.5)
                        let extent = max(2, CGFloat(level) * center * 0.88)
                        var bar = Path()
                        bar.move(to: CGPoint(x: x, y: center - extent))
                        bar.addLine(to: CGPoint(x: x, y: center + extent))
                        context.stroke(bar, with: .color(.white.opacity(model.inputHasSignal ? 1 : 0.70)),
                                       style: StrokeStyle(lineWidth: min(4, step * 0.46), lineCap: .round))
                    }
                }
                .frame(height: 70)
                .accessibilityLabel(model.inputHasSignal ? "マイクの音量に反応しています" : "マイク入力を待っています")
                // 音が入っていることは波形で見えるので、文は音が無いときだけ
                Text(model.inputHasSignal ? " " : "話すと波形が反応します")
                    .font(.caption).foregroundStyle(Color.white.opacity(0.86))
                    .accessibilityHidden(model.inputHasSignal)
            }
            .frame(maxWidth: .infinity)
            .padding(12)
            .background(ContentView.navy, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white, lineWidth: 2))
        }
    }

    private func statusText(elapsed: Int) -> String {
        switch model.phase {
        case .idle: "音声入力"
        case .starting: "音声を準備しています"
        case .recording: "音声入力中・\(elapsed)秒"
        case .processing: "文字起こしを処理中"
        case .ready: "入力結果を確認できます"
        case .failed: "音声入力を確認してください"
        case .cancelled: "音声入力を中止しました"
        }
    }
}

private enum FamilyNoteEditorError: Error {
    case recordMissing
}

private struct RecordActivitySheet: UIViewControllerRepresentable {
    let item: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [item], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
