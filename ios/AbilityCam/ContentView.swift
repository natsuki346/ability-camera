import AVFoundation
import QuartzCore
import SwiftUI

/// 撮る側の記録中の画面（v1.11.3〜）：上の切り替え（segmented）で「いま」と「データ」を選ぶ（前に開いていた方を覚える）。
/// いま＝直感（小さい映像・いつもと違うこと・家族の印・場面）、データ＝数字とグラフ（LivePages.swift）。
/// どちらを開いていても、記録・判定・見る側に送るものは同じ（表示だけの違い）。横スワイプのページ（いま／グラフ／数字）はやめた
struct ContentView: View {
    @ObservedObject var model: AnalysisModel
    var openMenu: (() -> Void)?            // サイドバーを開く（iPad のサイドバーがあるときは nil）
    var openHistory: (() -> Void)? = nil
    var openLiveFamilyNote: (LiveFamilyNoteTarget, Bool) -> Void
    @State private var cameraLarge = false
    @State private var showSettings = false
    @AppStorage("liveTab") private var tab = LiveTab.now.rawValue   // 前に開いていたタブ
    @ObservedObject private var people = PersonStore.shared
    @State private var showAudioInfo = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize


    var body: some View {
        VStack(spacing: 5) {
            topBar   // 前面カメラの帯は出さない（カメラは最初の画面か設定で選ぶ、v1.11.2〜）
            tabSelector
            ViewersBar(link: model.link)
            if tab == LiveTab.data.rawValue {
                DataTab(model: model)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        LiveObservationPanel(model: model, cameraWindow: cameraWindow, showAudioInfo: $showAudioInfo)
                        HStack(alignment: .top, spacing: 10) {
                            changeLogPanel.frame(maxWidth: .infinity, alignment: .topLeading)
                            memoActions.frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                        sceneEntry
                        pastMarksLine
                        if dynamicTypeSize.isAccessibilitySize { liveFooter }
                    }
                    .padding(.top, 2)
                }
                .scrollIndicators(.hidden)
                .frame(maxHeight: .infinity)
                if !dynamicTypeSize.isAccessibilitySize { liveFooter }
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
        .background {
            Color.white.ignoresSafeArea()
        }
        .overlay { if cameraLarge { largeCamera } }
        .overlay { if model.cueStage != nil { CueOverlay(model: model) } }   // 試すモードの指示（v1.18〜）
        .sheet(isPresented: $showSettings) { SettingsView(link: model.link, startCues: { showSettings = false; model.startCues() }) }
        .sheet(isPresented: Binding(get: { model.cueResult != nil }, set: { if !$0 { model.cueResult = nil } })) {
            if let r = model.cueResult { CueResultView(result: r) }
        }
        .alert("試すモード", isPresented: Binding(get: { model.cueError != nil }, set: { if !$0 { model.cueError = nil } })) {
            Button("閉じる", role: .cancel) { model.cueError = nil }
        } message: { Text(model.cueError ?? "") }
        // 「普段を取り直す」などで画面に出して取った今日の普段を、取り終えたとき（保存した普段がある人だけ）
        .alert("この普段で保存し直しますか？", isPresented: Binding(get: { model.askResave }, set: { if !$0 { model.askResave = false } })) {
            Button("保存し直す") { model.overwriteSaved() }
            Button("保存しない", role: .cancel) { model.askResave = false }
        } message: {
            Text("\(people.selected?.displayName ?? "")の保存した普段を、今取った普段に置き換えます。次からは、この普段ですぐ比べ始めます")
        }
    }

    /// 上：左に ≡、真ん中に「記録中 12分34秒」、右に歯車
    private var topBar: some View {
        ZStack {
            recordingBanner
            HStack {
                if let openMenu {
                    Button(action: openMenu) { Image(systemName: "line.3.horizontal").font(.title3).padding(10) }
                        .accessibilityLabel("メニュー")
                }
                Spacer()
                Button { showSettings = true } label: { Image(systemName: "gearshape").font(.title3).padding(10) }
                    .accessibilityLabel("設定")
            }
        }
        .foregroundStyle(Self.navy)
    }

    private var tabSelector: some View {
        HStack(spacing: 6) {
            ForEach(LiveTab.allCases) { option in
                let selected = tab == option.rawValue
                Button { tab = option.rawValue } label: {
                    Text(option.title)
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .foregroundStyle(Self.navy)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(selected ? Self.paleSlate.opacity(0.65) : Color.white,
                                    in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Self.navy.opacity(selected ? 0.55 : 0.25), lineWidth: selected ? 1.5 : 1))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("表示")
    }

    /// いつも出す：記録中かどうかと経過時間。下に小さく記録している人。押すと「記録を終えますか？」だけ（v1.11.2〜。人は変えない）
    private var recordingBanner: some View {
        VStack(spacing: 1) {
                Group {
                    if model.running, let since = model.sessionStartedAt {
                        TimelineView(.periodic(from: since, by: 1)) { ctx in
                            Label("記録中 \(Self.duration(ctx.date.timeIntervalSince(since)))", systemImage: "record.circle")
                                .monospacedDigit()
                        }
                    } else {
                        Label("記録の準備中…", systemImage: "hourglass")
                    }
                }
                .font(.callout.bold())
                Text(people.selected?.displayName ?? "人を選んでいません")
                    .font(.caption2)
            }
            .foregroundStyle(Self.navy)
            .lineLimit(1)
            .padding(.horizontal, 14).padding(.vertical, 5)
            .background(Self.paleSlate, in: Capsule())   // 薄い青灰
        .accessibilityElement(children: .combine)
    }

    private var liveFamilyNoteEntry: some View {
        Button {
            guard let target = model.makeLiveFamilyNoteTarget() else {
                model.familyNoteMessage = "記録中の保存先を確認できません。記録一覧から後で追加できます"
                return
            }
            model.familyNoteMessage = nil
            openLiveFamilyNote(target, false)
        } label: {
            Label("気づきを残す", systemImage: "square.and.pencil")
                .font(.callout.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 42)
        }
        .buttonStyle(.bordered)
        .disabled(!model.running)
    }

    private var memoActions: some View {
        VStack(spacing: 8) {
            Button { openNote(startWithVoice: true) } label: {
                VStack(spacing: 4) {
                    Image(systemName: "mic.fill").font(.title2)
                    Text("話して記録").font(.callout.weight(.bold))
                }
                .frame(maxWidth: .infinity, minHeight: 74)
                .foregroundStyle(Self.navy)
                .background(Self.paleSlate.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Self.navy.opacity(0.35), lineWidth: 1))
            }
            .buttonStyle(.plain).disabled(!model.running)
            Button { openNote(startWithVoice: false) } label: {
                Label("文字で記録", systemImage: "keyboard")
                    .font(.callout.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 38)
            }
            .buttonStyle(.bordered).disabled(!model.running)
        }
    }

    private func openNote(startWithVoice: Bool) {
        guard let target = model.makeLiveFamilyNoteTarget() else {
            model.familyNoteMessage = "記録中の保存先を確認できません。記録一覧から後で追加できます"
            return
        }
        model.familyNoteMessage = nil
        openLiveFamilyNote(target, startWithVoice)
    }

    private var changeLogPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("変化ログ").font(.callout.weight(.semibold)).foregroundStyle(Self.navy)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if model.diffItems.isEmpty && model.recentEndedChanges.isEmpty {
                        Text("継続中の項目はありません").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(model.diffItems.prefix(3).enumerated()), id: \.offset) { _, item in
                        changeLogCard(title: item.shortText + voiceCandidateSuffix(item.target, startT: item.startT, endT: item.endT), time: "継続中", duration: item.seconds,
                                      target: item.target, symbol: changeSymbol(item.target), note: nil)
                    }
                    let comparisonMotions = FaceMotionItem.compared(z: model.meterZ, changes: model.diffItems)
                    ForEach(comparisonMotions.filter { $0.metric?.isMain == false }) { motion in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            RoundedRectangle(cornerRadius: 2).fill(motion.color).frame(width: 4)
                            Image(systemName: "face.smiling").font(.caption).foregroundStyle(motion.color).frame(width: 14)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(motion.region.label)：\(motion.label)")
                                    .font(.caption.weight(.medium)).foregroundStyle(motion.color).lineLimit(2)
                                Text("検出時刻 \(model.latestFaceMeasurementAt.map(Self.faceMotionClock) ?? "時刻未取得")" + (motion.value.map { "・z \(String(format: "%+.2f", $0))" } ?? ""))
                                    .font(.caption2.monospacedDigit()).foregroundStyle(Self.navy.opacity(0.78))
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6).padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Color.blue.opacity(0.25), lineWidth: 1))
                    }
                    if model.cameraActive && !model.faceReadable {
                        Text("顔を取得できません")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(model.recentEndedChanges.suffix(3).reversed()), id: \.id) { segment in
                        changeLogCard(title: segment.message + voiceCandidateSuffix(segment.target, startT: segment.startT, endT: segment.endT),
                                      time: "\(Self.clockText(segment.startT))–\(Self.clockText(segment.endT))",
                                      duration: Int(segment.seconds.rounded()), target: segment.target,
                                      symbol: changeSymbol(segment.target),
                                      note: segment.endReason == .unavailable ? "取得中断で区切り" : segment.endReason == .recordingEnded ? "観察終了で区切り" : nil)
                    }
                }
            }
            .frame(height: 98)
        }
        .padding(8).frame(height: 126, alignment: .topLeading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Self.navy.opacity(0.2), lineWidth: 1))
    }

    private func voiceCandidateSuffix(_ target: DiffTarget, startT: Double?, endT: Double?) -> String {
        // 話者判定の保存区間が無いことは「話者不明」の判定ではない。
        guard target == .voiceOn, let startT, let endT else { return "" }
        let matching = model.speakerCandidateIntervals.filter { interval in
            guard let start = interval.wallStartAt, let end = interval.wallEndAt else { return false }
            return end >= startT && start <= endT
        }
        guard !matching.isEmpty else { return "" }
        guard let result = SpeakerCandidateDisplay.overlappingResult(startAt: startT, endAt: endT,
                                                                      intervals: model.speakerCandidateIntervals),
              result.kind != .unknown else { return "｜話者不明" }
        let name = SpeakerCandidateDisplay.label(kind: result.kind, personID: result.personID,
            caregiverNames: SpeakerCandidateDisplay.nameMap(CaregiverStore.shared.caregivers.map { ($0.id, $0.name) }),
            subjectNames: SpeakerCandidateDisplay.nameMap(people.people.map { ($0.id, $0.displayName) }))
        return "｜\(name)（候補）"
    }

    private static func clockText(_ epoch: Double) -> String {
        guard epoch.isFinite else { return "時刻不明" }
        let formatter = DateFormatter(); formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: epoch))
    }

    private static func faceMotionClock(_ epoch: Double) -> String {
        guard epoch.isFinite else { return "時刻不明" }
        let formatter = DateFormatter(); formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: epoch))
    }

    private func changeLogCard(title: String, time: String, duration: Int, target: DiffTarget,
                               symbol: String, note: String?) -> some View {
        HStack(alignment: .top, spacing: 7) {
            RoundedRectangle(cornerRadius: 2).fill(Palette.marker(target)).frame(width: 4)
            Image(systemName: symbol).font(.caption).foregroundStyle(Palette.text(target)).frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.caption.weight(.medium)).foregroundStyle(Self.navy)
                    .fixedSize(horizontal: false, vertical: true).lineLimit(2)
                Text("\(time)・\(Self.duration(Double(duration)))\(note.map { "・\($0)" } ?? "")")
                    .font(.caption2).foregroundStyle(Self.navy.opacity(0.78)).fixedSize(horizontal: false, vertical: true).lineLimit(2)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 6).padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Self.navy.opacity(0.16), lineWidth: 1))
    }

    private func changeSymbol(_ target: DiffTarget) -> String {
        switch target {
        case .eyesClosed: "eye.slash"
        case .voiceOn, .metric(.rmsDb), .metric(.f0Hz): "waveform"
        case .metric(.browDown), .metric(.browInnerGap): "face.dashed"
        default: "face.smiling"
        }
    }

    private var sceneEntry: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("場面").font(.caption.weight(.semibold)).foregroundStyle(Self.navy)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(CareScene.allCases) { scene in
                    let selected = model.scene == scene
                    Button { model.tapScene(scene) } label: {
                        Text(scene.rawValue)
                            .font(.callout.weight(selected ? .semibold : .regular))
                            .lineLimit(1).minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity, minHeight: 42)
                            .foregroundStyle(Self.navy)
                            .background(selected ? Self.paleSlate : Color.white, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Self.navy.opacity(selected ? 0.65 : 0.25), lineWidth: selected ? 1.5 : 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .disabled(!model.running)
            .opacity(model.running ? 1 : 0.5)
            HStack(spacing: 5) {
                if let message = model.sceneSaveMessage {
                    Text(message.text).foregroundStyle(message.isFailure ? Color.red : Self.navy)
                    if message.isFailure {
                        Button("再試行") { model.retryManualSave() }
                            .font(.caption2.weight(.semibold)).buttonStyle(.bordered)
                    }
                } else {
                    Text(" ").foregroundStyle(Self.navy)
                }
            }
            .font(.caption).lineLimit(1).minimumScaleFactor(0.8)
            .frame(height: 17, alignment: .leading)
        }
        .sensoryFeedback(.selection, trigger: model.scene)
    }

    /// 保存確認・未確認の案内だけを下部に出す。件数と履歴への導線はサイドメニューに集約。
    @ViewBuilder
    private var liveFooter: some View {
        let manualMessage = model.manualSaveMessage.flatMap { $0.eventKind == "scene" ? nil : $0 }
        if model.unconfirmedFamilyNoteCount > 0 || model.unknownFamilyReviewCount > 0 || manualMessage != nil || model.familyNoteMessage != nil {
            VStack(alignment: .leading, spacing: 4) {
                if model.unconfirmedFamilyNoteCount > 0 || model.unknownFamilyReviewCount > 0 {
                    Text("家族記録：未確認 \(model.unconfirmedFamilyNoteCount)・確認状況不明 \(model.unknownFamilyReviewCount)")
                        .foregroundStyle(Self.navy)
                    .font(.caption2).lineLimit(1)
                }
                if let message = manualMessage {
                    HStack(spacing: 6) {
                        Text(message.text).foregroundStyle(message.isFailure ? Color.red : Self.navy)
                            .lineLimit(1).minimumScaleFactor(0.8)
                        if message.isFailure {
                            Button("再試行") { model.retryManualSave() }
                                .font(.caption.weight(.semibold)).buttonStyle(.bordered)
                        }
                    }
                    .font(.caption)
                } else if let message = model.familyNoteMessage {
                    Text(message).foregroundStyle(Self.navy).lineLimit(1)
                        .font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 3)
            .background(Color.white)
        }
    }

    private var acquisitionSummary: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let faceStatus = faceAcquisitionStatus(at: timeline.date)
            let audioNow = CACurrentMediaTime()
            let audioStatus = audioAcquisitionStatus(at: audioNow)
            Text("自動取得：顔 \(faceStatus)・音量 \(audioStatus)")
                .font(.caption2).foregroundStyle(Self.navy.opacity(0.8)).lineLimit(1)
        }
    }

    private func faceAcquisitionStatus(at date: Date) -> String {
        let faceAge = model.latestAnalysisAt.map { date.timeIntervalSince($0) }
        if !model.cameraActive { return "停止" }
        if let faceAge, faceAge > 2 { return "更新停止" }
        if model.faceReadable { return "取得中" }
        return "顔未検出"
    }

    private func audioAcquisitionStatus(at monotonicTime: TimeInterval) -> String {
        if !model.running || !model.audioInputAvailable { return "未取得" }
        switch model.audioLevelHistory.freshness(at: monotonicTime, staleAfter: 2) {
        case .current: return "取得中"
        case .stale: return "更新停止"
        case .waiting: return "測定待ち"
        }
    }

    static let navy = Color(red: 0x1F / 255, green: 0x3A / 255, blue: 0x5F / 255)   // 濃紺
    static let paleSlate = Color(red: 0xDC / 255, green: 0xE3 / 255, blue: 0xEA / 255)   // 薄い青灰
    /// Legacy adaptive text color used outside the live white screen.
    static let navyText = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(paleSlate) : UIColor(navy) })

    static func duration(_ s: Double) -> String {
        let n = Int(s.rounded())
        if n >= 3600 { return "\(n / 3600)時間\(String(format: "%02d", n / 60 % 60))分" }
        return n >= 60 ? "\(n / 60)分\(String(format: "%02d", n % 60))秒" : "\(n)秒"
    }

    static func dateText(_ ms: Int64) -> String {
        let f = DateFormatter()
        f.dateFormat = "M/d HH:mm"
        return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    static let windowWidth: CGFloat = 76

    private var cameraDisplayMirror: Bool {
        model.lensInUse == .front ? true : model.camera.analysisMirrored
    }

    /// 映像プレビューは顔図・説明・操作と重ねず、独立して配置する。
    private var cameraWindow: some View {
        VStack(spacing: 0) {
            // 1つのカメラに映像の層は1つだけにする（大きく出している間は、こちらは黒）
            Group {
                if cameraLarge || !model.cameraActive {
                    Color.black.overlay {
                        if !cameraLarge {
                            Text("カメラ停止中").font(.caption).foregroundStyle(.white)
                        }
                    }
                } else {
                    CameraPreview(camera: model.camera, fill: true, lens: model.lensInUse,
                                  mirrorHorizontally: cameraDisplayMirror)
                }
            }
                .overlay {
                    // 網目は解析の遅れの分だけ映像より遅れて見える（即時性そのものなので、隠さない）
                    if model.meshEnabled, let mesh = model.mesh, !cameraLarge {
                        MeshOverlay(mesh: mesh, fill: true)
                            .scaleEffect(x: cameraDisplayMirror != model.camera.analysisMirrored ? -1 : 1, y: 1)
                    }
                }
                .frame(width: Self.windowWidth, height: Self.windowWidth * 4 / 3)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Self.navy.opacity(0.35), lineWidth: 1.5))
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard model.cameraActive else { return }
            withAnimation(.easeInOut(duration: 0.2)) { cameraLarge = true }
        }
        .accessibilityLabel(model.cameraActive ? "カメラ映像。タップで大きく表示" : "カメラ停止中")
    }

    /// 前に同じ組み合わせのとき、家族が付けた印（v1.13〜）：あれば、カードの下に1行小さく
    private var pastMarksLine: some View {
        let past = model.pastMarkSummaryNow()
        return Group {
            if !past.isEmpty {
                Text("前に同じ組み合わせのとき、家族が付けた印：" + past.map(\.text).joined(separator: "、"))
                    .foregroundStyle(Self.navy).lineLimit(1).minimumScaleFactor(0.7)
            } else { Text(" ").foregroundStyle(Self.navy) }
        }
        .font(.caption).frame(maxWidth: .infinity, minHeight: 18, maxHeight: 18, alignment: .leading)
    }

    /// 大きいカメラ映像。もう一度タップで戻る
    private var largeCamera: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            CameraPreview(camera: model.camera, fill: false, lens: model.lensInUse,
                          mirrorHorizontally: cameraDisplayMirror)
                .overlay {
                    if model.meshEnabled, let mesh = model.mesh {
                        MeshOverlay(mesh: mesh, fill: false)
                            .scaleEffect(x: cameraDisplayMirror != model.camera.analysisMirrored ? -1 : 1, y: 1)
                    }
                }
                .ignoresSafeArea(edges: .bottom)
            Button { model.meshEnabled.toggle() } label: {
                Label("網目", systemImage: model.meshEnabled ? "circle.grid.cross.fill" : "circle.grid.cross").font(.caption)
            }
            .buttonStyle(.bordered)
            .tint(model.meshEnabled ? .white : .gray)
            .padding(12)
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { cameraLarge = false } }
        .transition(.opacity)
    }

    /// 家族の印（v1.14〜：画面幅いっぱいの3つ、高さ 80pt 以上、title 太字）。介助しながら片手で押せる大きさ
    private var marks: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.markMessage ?? "家族の印")
                .font(.caption)
                .foregroundStyle(Self.navy.opacity(0.8))
                .lineLimit(1)
            HStack(spacing: 8) {
                ForEach(Mark.allCases) { m in
                    Button { model.tapMark(m) } label: {
                        Text(m.rawValue)
                            .font(.body.bold())
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(markColor(m))
                }
            }
            .disabled(!model.running)
        }
    }

    /// 家族が手動で付ける印の色。解析・取得状態とは独立。
    private func markColor(_ mark: Mark) -> Color {
        switch mark {
        case .pleasant: Color(red: 29.0 / 255, green: 78.0 / 255, blue: 216.0 / 255)   // 青
        case .unpleasant: Color(red: 185.0 / 255, green: 28.0 / 255, blue: 28.0 / 255) // 赤
        case .unknown: Color(red: 22.0 / 255, green: 101.0 / 255, blue: 52.0 / 255)    // 緑
        }
    }

    /// 家族の印を押したあとに10秒だけ出す「詳しく（任意）」（v1.13〜、快・不快のとき。v1.14〜：場面の場所に、折り返して大きく。押したら消える）。
    /// 押さなければ消え、記録はワンタップの分だけ
    @ViewBuilder private var markDetailChips: some View {
        if let p = model.markDetailPrompt {
            VStack(alignment: .leading, spacing: 4) {
                Text("詳しく（任意）：\(p.mark.rawValue)").font(.caption).foregroundStyle(Self.navy.opacity(0.65))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
                    ForEach(p.options, id: \.self) { o in
                        Button { model.chooseMarkDetail(o) } label: {
                            Text(o).font(.body.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.7)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 52)
                                .foregroundStyle(Self.navy)
                                .background(Self.paleSlate, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .transition(.opacity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("家族の印の詳しい中身（任意）")
        }
    }

    /// 場面（v1.14〜：横スクロールをやめて3列のグリッドで全部見える、高さ 52pt 以上）。同時に一つだけ、もう一度押すと「場面なし」
    private var scenes: some View {
        VStack(alignment: .leading, spacing: 4) {
                Text("場面").font(.caption).foregroundStyle(Self.navy.opacity(0.75))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(CareScene.allCases) { s in
                    let on = model.scene == s
                    Button { model.tapScene(s) } label: {
                        Text(s.rawValue).font(.callout.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.7)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, minHeight: 46)
                            .foregroundStyle(Self.navy)
                            .background(on ? Self.paleSlate : Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(on ? Self.navy : Self.navy.opacity(0.25), lineWidth: on ? 2 : 1))
                            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))   // ボタン全体で押せる
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .disabled(!model.running)
        .opacity(model.running ? 1 : 0.5)
        .sensoryFeedback(.selection, trigger: model.scene)   // 押したことが分かるように（v1.16〜）
    }
}

/// 通常画面の観測欄。顔・声の取得状況と、既存の比較結果だけを短く表示する。
private struct LiveObservationPanel: View {
    @ObservedObject var model: AnalysisModel
    let cameraWindow: AnyView
    @Binding var showAudioInfo: Bool
    @State private var selectedFaceRegion: FaceRegion?
    // 表示上の鮮度判定のみ。解析条件や検出結果には影響しない。
    private let staleAfter: TimeInterval = 2

    init(model: AnalysisModel, cameraWindow: some View, showAudioInfo: Binding<Bool>) {
        self.model = model
        self.cameraWindow = AnyView(cameraWindow)
        self._showAudioInfo = showAudioInfo
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let age = model.latestAnalysisAt.map { timeline.date.timeIntervalSince($0) }
            let stale = model.cameraActive && (age.map { $0 > staleAfter } ?? false)
            let audioNow = CACurrentMediaTime()
            let audioFreshness = model.audioLevelHistory.freshness(at: audioNow, staleAfter: staleAfter)
            let readable = model.cameraActive && !stale && model.faceReadable && model.faceShape != nil
            let baselineAvailable = model.defaultBaselineID != nil && model.comparing == .saved
            let currentMotions = baselineAvailable ? FaceMotionItem.compared(z: model.meterZ, changes: model.diffItems) : []
            VStack(alignment: .leading, spacing: 5) {
                GeometryReader { geometry in
                    HStack(alignment: .center, spacing: 0) {
                        VStack(spacing: 3) {
                            FaceSketch(shape: readable ? model.faceShape : nil,
                                       size: 140,
                                       showsBackground: false,
                                       mirroredHorizontally: model.lensInUse == .front,
                                       highlights: readable && baselineAvailable ? combinedHighlights(currentMotions) : [:],
                                       onRegionSelected: { selectedFaceRegion = $0 },
                                       selectedRegion: selectedFaceRegion)
                        }
                        .frame(width: geometry.size.width * 0.7, alignment: .center)
                        cameraWindow
                            .frame(width: geometry.size.width * 0.3, alignment: .trailing)
                    }
                }
                .frame(height: 162)
                FaceMotionSummary(faceAvailable: readable,
                                  baselineAvailable: baselineAvailable,
                                  captureMs: model.latestFaceMeasurementAt.map { Int64(($0 * 1000).rounded()) },
                                  motions: currentMotions)
                if let region = selectedFaceRegion {
                    FaceRegionDetail(region: region,
                                     faceAvailable: readable,
                                     baselineAvailable: baselineAvailable,
                                     currentValues: model.graph.samples.last?.values ?? [:],
                                     baselineMeans: Dictionary(uniqueKeysWithValues: (model.graph.samples.last?.baseline ?? model.baselineStats ?? [:]).map { ($0.key, $0.value.mean) }),
                                     zValues: model.graph.samples.last?.z ?? model.meterZ,
                                     changes: model.diffItems.filter { !$0.isVoice },
                                     motions: currentMotions,
                                     onClose: { selectedFaceRegion = nil })
                }
                HStack(spacing: 10) {
                    Text(faceStatus(stale: stale, readable: readable, ageIsUnknown: age == nil))
                        .font(.callout.weight(.semibold)).foregroundStyle(ContentView.navy)
                    if let comparing = model.comparing {
                        let source = model.savedBaselineCamera.flatMap { CameraLens(rawValue: $0)?.shortLabel }
                        let savedLabel = model.savedBaselineUsesOtherCamera
                            ? "基準：保存（\(source ?? "別カメラ")・条件差あり）"
                            : "基準：保存した普段"
                        Text(comparing == .saved ? savedLabel : "基準：今日の普段")
                            .font(.caption).foregroundStyle(ContentView.navy.opacity(0.8))
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.8).frame(height: 20, alignment: .leading)
                audioHistory(freshness: audioFreshness, now: audioNow)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
            .foregroundStyle(ContentView.navy)
            .background(Color.white)
            .accessibilityElement(children: .combine)
        }
        .alert("音量の推移", isPresented: $showAudioInfo) {
            Button("閉じる", role: .cancel) {}
        } message: {
            Text("直近20秒のマイク入力のRMS要約値です。原音声の波形ではなく、1つのマイクで受けた混合音です。色は解析した区間の話者候補を示し、本人・介助者の識別精度は未検証です。顔の計測時刻と話者判定区間はそれぞれの計測時刻で表示します。")
        }
    }

    private func combinedHighlights(_ motions: [FaceMotionItem]) -> [FaceRegion: [Color]] {
        var result = DiffItem.faceHighlights(faceItems)
        for motion in motions where result[motion.region]?.contains(motion.color) != true {
            result[motion.region, default: []].append(motion.color)
        }
        return result
    }

    private var faceItems: [DiffItem] { model.diffItems.filter { !$0.isVoice } }

    @ViewBuilder
    private func audioHistory(freshness: AudioLevelHistory.Freshness, now: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("音量の推移").font(.callout.weight(.semibold)).foregroundStyle(ContentView.navy)
                Button { showAudioInfo = true } label: {
                    Image(systemName: "info.circle").font(.caption).foregroundStyle(ContentView.navy)
                }
                .buttonStyle(.plain).accessibilityLabel("音量の推移について")
                Spacer()
            }
            .frame(height: 22)
            if !model.audioLevelHistory.samples.isEmpty {
                AudioLevelChart(history: model.audioLevelHistory, faceMeasuredAt: model.latestFaceMeasurementAt,
                                speakerIntervals: model.speakerCandidateIntervals,
                                caregiverNames: SpeakerCandidateDisplay.nameMap(CaregiverStore.shared.caregivers.map { ($0.id, $0.name) }),
                                subjectNames: SpeakerCandidateDisplay.nameMap(PersonStore.shared.people.map { ($0.id, $0.displayName) }))
                    .frame(height: 54)
                    .accessibilityLabel("直近20秒のRMS音量要約値")
                HStack {
                    Text("20秒前")
                    Spacer()
                    Text("最新の測定")
                }
                .font(.caption2).foregroundStyle(.secondary)
            } else {
                Color.clear.frame(height: 54)
            }
            HStack(spacing: 8) {
                candidateLegend(.subjectCandidate, "本人候補")
                candidateLegend(.caregiverCandidate, "登録介助者候補")
                candidateLegend(.unknown, "判定保留・不明")
            }
            .frame(height: 16)
            HStack(spacing: 8) {
                Text("音量 \(currentDBFS(freshness: freshness))")
                    .font(.caption.monospacedDigit()).foregroundStyle(ContentView.navy)
                Text("直近の話者：\(speakerStatus(freshness: freshness, now: now))")
                    .font(.caption.weight(.medium)).foregroundStyle(ContentView.navy)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            HStack(spacing: 8) {
                Text("本人候補の高さ：\(currentSubjectPitch(now: now, freshness: freshness))")
                    .font(.caption.monospacedDigit()).foregroundStyle(ContentView.navy)
                Spacer(minLength: 0)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func candidateLegend(_ kind: SpeakerCandidateKind, _ title: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(candidateColor(kind)).frame(width: 8, height: 8)
                .overlay(Circle().stroke(ContentView.navy.opacity(0.35), lineWidth: 0.5))
            Text(title).font(.caption2).foregroundStyle(ContentView.navy).lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private func candidateColor(_ kind: SpeakerCandidateKind) -> Color {
        switch kind {
        case .subjectCandidate: Color(red: 0.0, green: 0.42, blue: 0.52)
        case .caregiverCandidate: Color(red: 0.45, green: 0.22, blue: 0.65)
        case .unknown: .gray
        }
    }

    private func speakerStatus(freshness: AudioLevelHistory.Freshness, now: TimeInterval) -> String {
        guard model.running, model.cameraActive else { return "マイク停止" }
        guard model.audioInputAvailable else { return "取得できていません" }
        if PersonStore.shared.speakerInSession == false { return "話者候補の解析なし" }
        if model.audioLevelHistory.samples.isEmpty { return "測定値待ち" }
        if case .stale = freshness { return "更新停止・現在の判定なし" }
        guard let interval = latestUsableSpeakerInterval(at: now) else { return "判定保留・不明" }
        return candidateText(interval)
    }

    private func currentDBFS(freshness: AudioLevelHistory.Freshness) -> String {
        guard model.running, model.audioInputAvailable,
              case .current = freshness,
              let sample = model.audioLevelHistory.samples.last else { return "—" }
        return String(format: "%.1f dBFS", sample.rmsDB)
    }

    private func currentSubjectPitch(now: TimeInterval, freshness: AudioLevelHistory.Freshness) -> String {
        guard model.running, model.audioInputAvailable,
              case .current = freshness else { return "—" }
        return SpeakerCandidateTimeline.subjectPitchText(f0Hz: model.f0Hz, measuredAt: model.f0MeasurementAt,
            now: now, maximumAge: staleAfter, subjectID: PersonStore.shared.selected?.id,
            intervals: model.speakerCandidateIntervals)
    }

    private func latestUsableSpeakerInterval(at now: TimeInterval) -> SpeakerCandidateInterval? {
        SpeakerCandidateTimeline.latestFreshInterval(at: now, maximumAge: staleAfter,
                                                      intervals: model.speakerCandidateIntervals)
    }

    private func candidateText(_ interval: SpeakerCandidateInterval) -> String {
        let name = SpeakerCandidateDisplay.label(kind: interval.kind, personID: interval.personID,
            caregiverNames: SpeakerCandidateDisplay.nameMap(CaregiverStore.shared.caregivers.map { ($0.id, $0.name) }),
            subjectNames: SpeakerCandidateDisplay.nameMap(PersonStore.shared.people.map { ($0.id, $0.displayName) }))
        switch interval.kind {
        case .subjectCandidate: return "\(name)・一致候補（精度未検証）"
        case .caregiverCandidate: return "\(name)（登録介助者・一致候補）"
        case .unknown: return "不明・判定保留"
        }
    }

    private func faceStatus(stale: Bool, readable: Bool, ageIsUnknown: Bool) -> String {
        if !model.cameraActive { return "カメラ停止" }
        if stale { return "顔の更新停止" }
        if !readable { return ageIsUnknown ? "顔を待っています" : "顔を検出できません" }
        return " "
    }
}

/// 実測RMS包絡の棒だけを描画する。欠測は空白のまま、判定色は測定時刻の区間に限る。
private struct AudioLevelChart: View {
    let history: AudioLevelHistory
    let faceMeasuredAt: TimeInterval?
    let speakerIntervals: [SpeakerCandidateInterval]
    let caregiverNames: [String: String]
    let subjectNames: [String: String]

    var body: some View {
        Canvas { context, size in
            guard let windowEnd = history.latestAt else { return }
            let start = windowEnd - AudioLevelHistory.windowSeconds
            let leftInset: CGFloat = 28
            let plotWidth = max(0, size.width - leftInset)
            let points = history.visibleSegments()
            let labelBand: CGFloat = 13
            let plotHeight = max(1, size.height - labelBand)
            let middle = plotHeight / 2
            var baseline = Path(); baseline.move(to: CGPoint(x: leftInset, y: middle)); baseline.addLine(to: CGPoint(x: size.width, y: middle))
            context.stroke(baseline, with: .color(Color.gray.opacity(0.55)), lineWidth: 0.8)
            for fraction in [0.0, 0.5, 1.0] {
                let x = leftInset + plotWidth * CGFloat(fraction)
                var grid = Path(); grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: plotHeight))
                context.stroke(grid, with: .color(Color.gray.opacity(0.16)), lineWidth: 0.5)
            }
            context.draw(Text("0 dBFS").font(.system(size: 8, weight: .medium)).foregroundColor(Color.gray),
                         at: CGPoint(x: leftInset - 2, y: 5), anchor: .topTrailing)
            context.draw(Text("−60").font(.system(size: 8, weight: .medium)).foregroundColor(Color.gray),
                         at: CGPoint(x: leftInset - 2, y: plotHeight - 2), anchor: .bottomTrailing)
            for segment in points {
                for sample in segment {
                    guard let fraction = AudioLevelHistory.windowFraction(at: sample.at, latestAt: windowEnd) else { continue }
                    let x = leftInset + CGFloat(fraction) * plotWidth
                    let envelope = AudioLevelHistory.envelopeFraction(for: sample.rmsDB)
                    let halfHeight = (plotHeight * 0.46) * CGFloat(envelope)
                    guard halfHeight > 0 else { continue }
                    var bar = Path()
                    bar.move(to: CGPoint(x: x, y: middle - halfHeight))
                    bar.addLine(to: CGPoint(x: x, y: middle + halfHeight))
                    let kind = classification(at: sample.at)?.kind ?? .unknown
                    context.stroke(bar, with: .color(color(for: kind)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                }
            }
            if let faceMeasuredAt, faceMeasuredAt >= start, faceMeasuredAt <= windowEnd {
                let x = leftInset + CGFloat((faceMeasuredAt - start) / AudioLevelHistory.windowSeconds) * plotWidth
                var marker = Path()
                marker.move(to: CGPoint(x: x, y: 0))
                marker.addLine(to: CGPoint(x: x, y: plotHeight))
                context.stroke(marker, with: .color(Color.gray.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            let runs = SpeakerCandidateDisplay.runs(speakerIntervals, from: start, through: windowEnd)
            var lastLabelX = -CGFloat.infinity
            for run in runs {
                let runWidth = CGFloat((run.endAt - run.startAt) / AudioLevelHistory.windowSeconds) * plotWidth
                guard runWidth >= 34 else { continue }
                let midTime = (run.startAt + run.endAt) / 2
                guard let fraction = AudioLevelHistory.windowFraction(at: midTime, latestAt: windowEnd) else { continue }
                let labelX = leftInset + CGFloat(fraction) * plotWidth
                guard labelX - lastLabelX >= 54 else { continue }
                lastLabelX = labelX
                let fullText = SpeakerCandidateDisplay.label(kind: run.kind, personID: run.personID,
                                                             caregiverNames: caregiverNames, subjectNames: subjectNames)
                let text = SpeakerCandidateDisplay.abbreviated(fullText, maximumCharacters: max(3, Int(runWidth / 6)))
                context.draw(Text(text).font(.system(size: 9, weight: .medium)).foregroundColor(color(for: run.kind)),
                             at: CGPoint(x: min(max(labelX, leftInset + 20), size.width - 20), y: size.height - 1), anchor: .bottom)
            }
        }
        .background(Color.white, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.32), lineWidth: 0.8))
    }

    private func classification(at time: TimeInterval) -> (kind: SpeakerCandidateKind, personID: String?)? {
        SpeakerCandidateTimeline.classification(at: time, intervals: speakerIntervals)
    }

    private func color(for kind: SpeakerCandidateKind) -> Color {
        switch kind {
        case .subjectCandidate: Color(red: 0.0, green: 0.42, blue: 0.52)
        case .caregiverCandidate: Color(red: 0.45, green: 0.22, blue: 0.65)
        case .unknown: .gray
        }
    }
}

/// 映像の小さな窓の場所（四隅、v1.14〜）
enum Corner: String {
    case topLeading, topTrailing, bottomLeading, bottomTrailing
    var alignment: Alignment {
        switch self {
        case .topLeading: .topLeading
        case .topTrailing: .topTrailing
        case .bottomLeading: .bottomLeading
        case .bottomTrailing: .bottomTrailing
        }
    }
    var isTop: Bool { self == .topLeading || self == .topTrailing }
    var isLeading: Bool { self == .topLeading || self == .bottomLeading }
    func withTop(_ top: Bool) -> Corner { Corner(top: top, leading: isLeading) }
    func withLeading(_ leading: Bool) -> Corner { Corner(top: isTop, leading: leading) }
    init(top: Bool, leading: Bool) {
        self = top ? (leading ? .topLeading : .topTrailing) : (leading ? .bottomLeading : .bottomTrailing)
    }
}

/// 記録中の画面のタブ（v1.11.3〜）
enum LiveTab: String, CaseIterable, Identifiable {
    case now, data
    var id: String { rawValue }
    var title: String { self == .now ? "いま" : "データ" }
}

/// 見ている端末（だれが見ているか）と、見たいという申し込みの確認
struct ViewersBar: View {
    @ObservedObject var link: CameraLink
    @AppStorage("sendVideo") private var sendVideo = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if sendVideo {   // オンのあいだは必ず出す
                Label(link.viewers.isEmpty ? "映像を送る設定です（今は見ている端末がありません）" : "映像を送っています",
                      systemImage: "video")
                    .font(.callout.bold())
                    .foregroundStyle(ContentView.navy)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color(red: 0xDC / 255, green: 0xE3 / 255, blue: 0xEA / 255), in: RoundedRectangle(cornerRadius: 8))
            }
            ForEach(link.viewers, id: \.self) { p in
                HStack {
                    Label("\(p.displayName)が見ています", systemImage: "ipad.and.iphone")
                    Spacer()
                    Button("切る") { link.disconnect(p) }
                        .buttonStyle(.bordered)
                        .tint(Color(red: 0x6B / 255, green: 0x7A / 255, blue: 0x8C / 255))   // 青灰（赤は使わない）
                }
                .font(.callout)
                .foregroundStyle(ContentView.navy)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color(red: 0xDC / 255, green: 0xE3 / 255, blue: 0xEA / 255), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .alert(link.requests.first.map { "\($0.peer.displayName)に状態を送りますか？" } ?? "",
               isPresented: Binding(get: { !link.requests.isEmpty }, set: { _ in })) {
            if let r = link.requests.first {
                Button("送る") { link.answer(r, send: true) }
                Button("送らない", role: .cancel) { link.answer(r, send: false) }
            }
        } message: {
            Text("記録している人の名前・顔の絵を動かす数値・顔の向き・いつもとの違い・記録の状態・家族の印と場面を、その場で送ります。音声・記録のファイルは送りません（映像は設定でオンにしたときだけ）。「送る」を選ぶと、この端末を覚えて次からは確認なしでつなぎます（設定で取り消せます）。")
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let camera: CameraManager
    var fill = false   // true: 枠いっぱいに（はみ出す分は切る）
    var lens: CameraLens?   // 変わったら、プレビューの向きと鏡をもう一度合わせる
    var mirrorHorizontally = false

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.camera = camera
        v.mirrorHorizontally = mirrorHorizontally
        v.previewLayer.session = camera.session
        v.previewLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        return v
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.previewLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        uiView.mirrorHorizontally = mirrorHorizontally
        uiView.match()
    }

    /// プレビューの回転と鏡を、解析に渡す映像と同じにする（網目が顔に重なるように、v1.6.1〜）
    final class PreviewView: UIView {
        weak var camera: CameraManager?
        var mirrorHorizontally = false
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        func match() { camera?.matchPreview(previewLayer, mirrored: mirrorHorizontally) }
        override func layoutSubviews() { super.layoutSubviews(); match() }
    }
}

