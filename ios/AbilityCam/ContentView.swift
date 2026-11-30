import AVFoundation
import QuartzCore
import SwiftUI

private struct LiveChangeCard: Identifiable, Equatable {
    let id: String
    let text: String
    let target: DiffTarget
    let expiresAt: TimeInterval
}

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
    @State private var liveChangeCards: [LiveChangeCard] = []
    @State private var seenLiveChangeIDs: Set<String> = []
    @State private var liveChangeSessionID: String?


    var body: some View {
        GeometryReader { area in
            let faceVisualHeight = min(area.size.height * 0.30, area.size.width * 0.47)
            VStack(spacing: 5) {
                topBar
                sceneEntry
                tabSelector
                ViewersBar(link: model.link)
                if tab == LiveTab.data.rawValue {
                    DataTab(model: model)
                } else {
                    LiveObservationPanel(model: model, cameraWindow: cameraWindow, showAudioInfo: $showAudioInfo,
                                        faceHeight: area.size.height * 0.30,
                                        registeredFaceModel: people.selected?.faceModel)
                        .frame(height: faceVisualHeight + 28)
                    AudioWaveBand(model: model, showInfo: $showAudioInfo)
                        .frame(height: 66)
                        .padding(.top, 5)
                        .padding(.bottom, 14)
                    nowControls
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .layoutPriority(1)
                    liveFooter
                }
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
        .background {
            Color.white.ignoresSafeArea()
        }
        .alert("音量の推移", isPresented: $showAudioInfo) {
            Button("閉じる", role: .cancel) {}
        } message: {
            Text("直近5秒のマイクの音量です。録音の波形ではなく、1つのマイクに入ったすべての音の大きさです。色は、その間の声が登録した声のだれに近いかの参考で、正しさは確かめていません（焦げ茶＝記録している人、青灰＝登録した介助者、灰＝だれに近いか分からない）。")
        }
        .onAppear(perform: syncLiveChangeCards)
        .onChange(of: model.currentRecordingId) { _, _ in
            resetLiveChangeCards()
            syncLiveChangeCards()
        }
        .onChange(of: model.running) { _, running in
            if running { syncLiveChangeCards() }
            else { resetLiveChangeCards() }
        }
        .onChange(of: model.diffItems) { _, _ in syncLiveChangeCards() }
        .onChange(of: model.recentEndedChanges) { _, _ in syncLiveChangeCards() }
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

    private var memoActions: some View {
        VStack(spacing: 8) {
            Button { openNote(startWithVoice: true) } label: {
                VStack(spacing: 10) {
                    Image(systemName: "mic.fill").font(.system(size: 40, weight: .semibold))
                    Text("話して記録").font(.system(size: 23, weight: .bold, design: .rounded))
                }
                .foregroundStyle(Self.navy)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .background(Self.paleSlate.opacity(0.65), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Self.navy.opacity(0.35), lineWidth: 1.5))
            }
            .buttonStyle(.plain)
            .disabled(!model.running)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Button { openNote(startWithVoice: false) } label: {
                Label("文字で記録", systemImage: "keyboard")
                    .font(.callout.weight(.medium)).frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.bordered)
            .disabled(!model.running)
        }
    }

    private var nowControls: some View {
        HStack(alignment: .top, spacing: 10) {
            observationCards
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            memoActions
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var observationCards: some View {
        GeometryReader { geometry in
            let inset: CGFloat = 9
            let stateHeight: CGFloat = 24
            let sectionGap: CGFloat = 4
            let cardGap: CGFloat = 4
            let availableForCards = max(0, geometry.size.height - inset * 2 - stateHeight - sectionGap)
            let cardHeight = max(0, (availableForCards - cardGap * 2) / 3)
            TimelineView(.periodic(from: .now, by: 0.1)) { timeline in
                let now = timeline.date.timeIntervalSinceReferenceDate
                let state = observationState(now: now)
                VStack(alignment: .leading, spacing: sectionGap) {
                    // 色は濃紺・青灰だけ（信号の色は使わない）。違いはアイコンの形と文で分かるようにする
                    HStack(spacing: 7) {
                        Image(systemName: state.symbol)
                            .font(.callout.weight(.semibold)).foregroundStyle(state.isNormal ? Self.navy : Self.slate)
                            .accessibilityHidden(true)
                        Text(state.text)
                            .font(.callout.weight(.semibold)).foregroundStyle(Self.navy)
                            .lineLimit(1).minimumScaleFactor(0.75)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: stateHeight)
                    .padding(.horizontal, state.isNormal ? 7 : 0)
                    .background(state.isNormal ? Self.paleSlate : .clear, in: Capsule())
                    VStack(spacing: cardGap) {
                        ForEach(liveChangeCards) { card in
                            changeCard(card, now: now, height: cardHeight)
                                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                                        removal: .opacity))
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .padding(inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Self.navy.opacity(0.18), lineWidth: 1))
                .onChange(of: now) { _, value in expireLiveChangeCards(at: value) }
            }
        }
    }

    private func observationState(now: TimeInterval) -> (text: String, symbol: String, isNormal: Bool) {
        guard model.running, model.cameraActive else { return ("確認できません", "video.slash", false) }
        guard let latest = model.latestAnalysisAt,
              now - latest.timeIntervalSinceReferenceDate <= 2,
              model.faceReadable, model.faceShape != nil else { return ("顔を確認できません", "face.dashed", false) }
        guard model.baselineReady, model.comparing != nil else {
            return (model.baselineSec == nil ? "普段との差を確認できません" : "普段を確認中", "hourglass", false)
        }
        return model.diffItems.isEmpty ? ("いつも通り", "equal.circle", true)
                                       : ("変化を観測中", "arrow.up.arrow.down.circle", false)
    }

    private func changeCard(_ card: LiveChangeCard, now: TimeInterval, height: CGFloat) -> some View {
        HStack(alignment: .center, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(Palette.marker(card.target)).frame(width: 4)
            Image(systemName: changeSymbol(card.target)).font(.caption.weight(.semibold))
                .foregroundStyle(Palette.text(card.target)).frame(width: 15)
            Text(card.text)
                .font(.caption.weight(.semibold)).foregroundStyle(Self.navy)
                .lineLimit(2).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 7)
        .frame(maxWidth: .infinity)
        .frame(height: height, alignment: .leading)
        .background(Self.paleSlate.opacity(0.28), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Self.navy.opacity(0.16), lineWidth: 1))
        .opacity(min(1, max(0, card.expiresAt - now)))
        .accessibilityElement(children: .combine)
    }

    private func resetLiveChangeCards() {
        withAnimation(.easeInOut(duration: 0.2)) {
            liveChangeCards = []
            seenLiveChangeIDs = []
        }
        liveChangeSessionID = nil
    }

    private func syncLiveChangeCards() {
        guard model.running, let sessionID = model.currentRecordingId else {
            resetLiveChangeCards()
            return
        }
        if liveChangeSessionID != sessionID {
            resetLiveChangeCards()
            liveChangeSessionID = sessionID
        }
        struct Candidate {
            let id: String
            let start: Double
            let target: DiffTarget
            let above: Bool
            let end: Double
        }
        let active = model.diffItems.compactMap { item -> Candidate? in
            guard let start = item.startT, let end = item.endT else { return nil }
            return Candidate(id: liveChangeID(sessionID: sessionID, target: item.target, above: item.above, start: start),
                             start: start, target: item.target, above: item.above, end: end)
        }
        let ended = model.recentEndedChanges.map { segment in
            Candidate(id: liveChangeID(sessionID: sessionID, target: segment.target, above: segment.above, start: segment.startT),
                      start: segment.startT, target: segment.target, above: segment.above, end: segment.endT)
        }
        let now = Date.timeIntervalSinceReferenceDate
        var additions: [LiveChangeCard] = []
        for item in (active + ended).sorted(by: { $0.start < $1.start }) where !seenLiveChangeIDs.contains(item.id) {
            seenLiveChangeIDs.insert(item.id)
            let segment: DiffSegment
            switch item.target {
            case .metric(let metric): segment = DiffSegment(metric: metric, above: item.above, startT: item.start, endT: item.end, peakZ: .nan)
            case .eyesClosed: segment = DiffSegment(eyesClosedFrom: item.start, to: item.end)
            case .voiceOn: segment = DiffSegment(voiceOnFrom: item.start, to: item.end)
            }
            let title = segment.message + voiceCandidateSuffix(item.target, startT: item.start, endT: item.end)
            additions.append(LiveChangeCard(id: item.id, text: title, target: item.target, expiresAt: now + 15))
        }
        guard !additions.isEmpty else { return }
        withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
            liveChangeCards.append(contentsOf: additions)
            if liveChangeCards.count > 3 { liveChangeCards.removeFirst(liveChangeCards.count - 3) }
        }
    }

    private func liveChangeID(sessionID: String, target: DiffTarget, above: Bool, start: Double) -> String {
        "\(sessionID):\(target.key):\(Int64((start * 1000).rounded())):\(above ? 1 : 0)"
    }

    private func expireLiveChangeCards(at now: TimeInterval) {
        guard liveChangeCards.contains(where: { $0.expiresAt <= now }) else { return }
        withAnimation(.easeInOut(duration: 0.3)) {
            liveChangeCards.removeAll { $0.expiresAt <= now }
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
              result.kind != .unknown else { return "｜" + SpeakerCandidateDisplay.unknownVoiceText }
        let name = SpeakerCandidateDisplay.label(kind: result.kind, personID: result.personID,
            caregiverNames: SpeakerCandidateDisplay.nameMap(CaregiverStore.shared.caregivers.map { ($0.id, $0.name) }),
            subjectNames: SpeakerCandidateDisplay.nameMap(people.people.map { ($0.id, $0.displayName) }))
        return "｜" + SpeakerCandidateDisplay.voiceText(name: name)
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
        HStack(spacing: 6) {
            Text("場面").font(.caption.weight(.semibold))
            Menu {
                Button("場面なし") { model.clearScene() }
                ForEach(CareScene.allCases) { scene in
                    Button(scene.rawValue) { model.tapScene(scene) }
                }
            } label: {
                Label(model.scene?.rawValue ?? "選択", systemImage: "chevron.down")
                    .font(.callout.weight(.semibold)).lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            }
            .disabled(!model.running)
            if let message = model.sceneSaveMessage {
                Label(message.text, systemImage: message.isFailure ? "exclamationmark.circle" : "info.circle")
                    .font(.caption2).foregroundStyle(Self.navy).lineLimit(1)   // 失敗も濃紺（赤は使わない）。アイコンと文で分ける
            }
        }
        .foregroundStyle(Self.navy)
        .padding(.horizontal, 10)
        .background(Self.paleSlate.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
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
                        Label(message.text, systemImage: message.isFailure ? "exclamationmark.circle" : "info.circle")
                            .foregroundStyle(Self.navy)   // 失敗も濃紺（赤は使わない）。アイコンと文で分ける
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

    static let navy = Color(red: 0x1F / 255, green: 0x3A / 255, blue: 0x5F / 255)   // 濃紺
    static let paleSlate = Color(red: 0xDC / 255, green: 0xE3 / 255, blue: 0xEA / 255)   // 薄い青灰
    static let slate = Color(red: 0x4F / 255, green: 0x5B / 255, blue: 0x6B / 255)   // 青灰（文字用。白の上で読める濃さ）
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

    static let windowWidth: CGFloat = 100

    private var cameraDisplayMirror: Bool {
        model.lensInUse == .front ? true : model.camera.analysisMirrored
    }

    private var liveFaceRegions: Set<FaceRegion> {
        guard model.cameraActive, model.faceReadable,
              let latest = model.latestAnalysisAt, Date().timeIntervalSince(latest) <= 2 else { return [] }
        return Set(model.diffItems.compactMap(\.region))
    }

    private var liveFaceStrengths: [FaceRegion: Double] {
        guard model.cameraActive, model.faceReadable,
              let latest = model.latestAnalysisAt, Date().timeIntervalSince(latest) <= 2 else { return [:] }
        return DiffItem.faceHighlightStrengths(model.diffItems, z: model.meterZ, baseline: model.baselineStats)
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
                    liveInputPreview(fill: true)
                }
            }
                .overlay {
                    // 網目は解析の遅れの分だけ映像より遅れて見える（即時性そのものなので、隠さない）
                    if model.meshEnabled, let mesh = model.mesh, !cameraLarge,
                       model.cameraActive, model.faceReadable,
                       model.latestAnalysisAt.map({ Date().timeIntervalSince($0) <= 2 }) == true {
                        MeshOverlay(mesh: mesh, fill: true, highlightStrengths: liveFaceStrengths)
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

    @ViewBuilder private func liveInputPreview(fill: Bool) -> some View {
        if model.xiaoModeActive {
            if let image = model.xiaoPreviewImage {
                Image(uiImage: image).resizable().aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                Color.black.overlay {
                    Text(model.xiaoInputStatus.isEmpty ? "XIAO受信待ち" : model.xiaoInputStatus)
                        .font(.caption).foregroundStyle(.white).multilineTextAlignment(.center).padding(8)
                }
            }
        } else {
            CameraPreview(camera: model.camera, fill: fill, lens: model.lensInUse,
                          mirrorHorizontally: cameraDisplayMirror)
        }
    }

    /// 大きいカメラ映像。もう一度タップで戻る
    private var largeCamera: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            liveInputPreview(fill: false)
                .overlay {
                    if model.meshEnabled, let mesh = model.mesh, !liveFaceRegions.isEmpty || (model.cameraActive && model.faceReadable && model.latestAnalysisAt.map({ Date().timeIntervalSince($0) <= 2 }) == true) {
                        MeshOverlay(mesh: mesh, fill: false, highlightStrengths: liveFaceStrengths)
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
}

/// 通常画面の観測欄。顔・声の取得状況と、既存の比較結果だけを短く表示する。
private struct LiveObservationPanel: View {
    @ObservedObject var model: AnalysisModel
    let cameraWindow: AnyView
    @Binding var showAudioInfo: Bool
    let faceHeight: CGFloat
    let registeredFaceModel: RegisteredFaceModel?
    @State private var selectedFaceRegion: FaceRegion?
    // 表示上の鮮度判定のみ。解析条件や検出結果には影響しない。
    private let staleAfter: TimeInterval = 2

    init(model: AnalysisModel, cameraWindow: some View, showAudioInfo: Binding<Bool>, faceHeight: CGFloat,
         registeredFaceModel: RegisteredFaceModel?) {
        self.model = model
        self.cameraWindow = AnyView(cameraWindow)
        self._showAudioInfo = showAudioInfo
        self.faceHeight = faceHeight
        self.registeredFaceModel = registeredFaceModel
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let age = model.latestAnalysisAt.map { timeline.date.timeIntervalSince($0) }
            let stale = model.cameraActive && (age.map { $0 > staleAfter } ?? false)
            let readable = model.cameraActive && !stale && model.faceReadable && model.faceShape != nil
            let baselineAvailable = model.defaultBaselineID != nil && model.comparing == .saved
            let currentMotions = baselineAvailable ? FaceMotionItem.compared(z: model.meterZ, changes: model.diffItems) : []
            GeometryReader { geometry in
                HStack(alignment: .top, spacing: 8) {
                    VStack(spacing: 3) {
                        FaceSketch(shape: readable ? model.faceShape : nil,
                                   size: min(faceHeight, geometry.size.width * 0.47),
                                   showsBackground: false,
                                   mirroredHorizontally: model.lensInUse == .front,
                                   highlights: readable ? amberHighlights : [:],
                                   onRegionSelected: { selectedFaceRegion = $0 },
                                   selectedRegion: selectedFaceRegion,
                                   landmarks: readable ? model.mesh : nil,
                                   highlightStrengths: readable ? DiffItem.faceHighlightStrengths(model.diffItems, z: model.meterZ, baseline: model.baselineStats) : [:],
                                   registeredFaceModel: registeredFaceModel,
                                   keepsRegisteredPoseFixed: false)
                        HStack(spacing: 5) {
                            Text(faceStatus(stale: stale, readable: readable, ageIsUnknown: age == nil))
                                .font(.caption.weight(.semibold)).foregroundStyle(ContentView.navy)
                            if let comparing = model.comparing {
                                Text(comparing == .saved ? "基準：保存" : "基準：今日")
                                    .font(.caption2).foregroundStyle(ContentView.navy.opacity(0.75))
                            }
                        }
                        .lineLimit(1).minimumScaleFactor(0.7).frame(height: 18, alignment: .leading)
                    }
                    .frame(width: geometry.size.width * 0.52, alignment: .center)
                    cameraWindow
                        .frame(maxWidth: .infinity, alignment: .top)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottomLeading) {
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
            }
            .padding(.top, 2)
            .foregroundStyle(ContentView.navy)
            .background(Color.white)
        }
    }

    private var faceItems: [DiffItem] { model.diffItems.filter { !$0.isVoice } }
    private static let amber = Color(red: 0xE6 / 255, green: 0x9F / 255, blue: 0x00 / 255)   // ガイドのアンバー（いつもより上）
    private var amberHighlights: [FaceRegion: [Color]] {
        Dictionary(uniqueKeysWithValues: Set(faceItems.compactMap(\.region)).map { ($0, [Self.amber]) })
    }

    private func faceStatus(stale: Bool, readable: Bool, ageIsUnknown: Bool) -> String {
        if !model.cameraActive { return "カメラ停止" }
        if stale { return "顔の更新停止" }
        if !readable { return ageIsUnknown ? "顔を待っています" : "顔を検出できません" }
        return " "
    }
}

/// 実測RMS包絡の棒だけを描画する。欠測は空白のまま、判定色は測定時刻の区間に限る。
private struct AudioWaveBand: View {
    @ObservedObject var model: AnalysisModel
    @Binding var showInfo: Bool
    private let staleAfter: TimeInterval = 2

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let now = CACurrentMediaTime()
            let freshness = model.audioLevelHistory.freshness(at: now, staleAfter: staleAfter)
            VStack(spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("マイク入力").font(.caption.weight(.semibold)).foregroundStyle(ContentView.navy)
                    Button { showInfo = true } label: {
                        Image(systemName: "info.circle").font(.caption2)
                    }
                    .buttonStyle(.plain).accessibilityLabel("音量の推移について")
                    Spacer(minLength: 4)
                    Text(speakerStatus(now: now, freshness: freshness))
                        .lineLimit(1).minimumScaleFactor(0.72)
                }
                .font(.caption2.weight(.medium)).foregroundStyle(ContentView.navy)
                HStack(spacing: 8) {
                    MicrophoneInputChart(history: model.audioLevelHistory, now: now,
                                         speakerIntervals: model.speakerCandidateIntervals)
                        .frame(height: 31)
                        .accessibilityLabel("直近5秒のマイク音量。色は、登録した声のだれに近いかの参考です")
                    Text(currentDBFS(freshness))
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(ContentView.navy)
                        .lineLimit(1).fixedSize()
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(ContentView.navy.opacity(0.15), lineWidth: 1))
        }
    }

    private func currentDBFS(_ freshness: AudioLevelHistory.Freshness) -> String {
        guard model.running, model.audioInputAvailable, case .current = freshness,
              let sample = model.audioLevelHistory.samples.last else { return "—" }
        return String(format: "%.1f dBFS", sample.rmsDB)
    }

    /// 話者の区別の表示（2026-11-21〜）：「声：〇〇に近い（参考）」「声：だれに近いか分からない」。判定・一致・確認・認識とは書かない（wording-guide）
    private func speakerStatus(now: TimeInterval, freshness: AudioLevelHistory.Freshness) -> String {
        guard model.running, model.cameraActive else { return "声：マイク停止" }
        guard model.audioInputAvailable else { return "声：マイクの音を取れていません" }
        if PersonStore.shared.speakerInSession == false { return "声：だれに近いかは記録していません" }
        if model.audioLevelHistory.samples.isEmpty { return "声：音を待っています" }
        if case .stale = freshness { return "声：更新が止まっています" }
        guard let interval = SpeakerCandidateTimeline.latestFreshInterval(at: now, maximumAge: staleAfter,
                                                                          intervals: model.speakerCandidateIntervals),
              interval.kind != .unknown else { return SpeakerCandidateDisplay.unknownVoiceText }
        let name = SpeakerCandidateDisplay.label(kind: interval.kind, personID: interval.personID,
            caregiverNames: SpeakerCandidateDisplay.nameMap(CaregiverStore.shared.caregivers.map { ($0.id, $0.name) }),
            subjectNames: SpeakerCandidateDisplay.nameMap(PersonStore.shared.people.map { ($0.id, $0.displayName) }))
        return SpeakerCandidateDisplay.voiceText(name: name)
    }
}

/// 直近5秒の実測音量のみを対称バーで描画する。欠測区間は補間せず、棒を描かない。
private struct MicrophoneInputChart: View {
    let history: AudioLevelHistory
    let now: TimeInterval
    let speakerIntervals: [SpeakerCandidateInterval]
    private let windowSeconds: TimeInterval = 5

    var body: some View {
        Canvas { context, size in
            let start = now - windowSeconds
            let middle = size.height / 2
            var centerLine = Path()
            centerLine.move(to: CGPoint(x: 1, y: middle))
            centerLine.addLine(to: CGPoint(x: size.width - 1, y: middle))
            context.stroke(centerLine, with: .color(Color.gray.opacity(0.32)), lineWidth: 0.7)

            let samples = history.samples.filter { $0.at >= start && $0.at <= now }
            guard !samples.isEmpty else { return }
            let nominalSpacing = size.width / CGFloat(max(1, Int(windowSeconds / 0.05)))
            let barWidth = min(3.2, max(1.4, nominalSpacing * 0.52))
            for sample in samples {
                let fraction = (sample.at - start) / windowSeconds
                let x = CGFloat(fraction) * size.width
                let amplitude = AudioLevelHistory.envelopeFraction(for: sample.rmsDB)
                let halfHeight = max(1.2, (size.height * 0.44) * CGFloat(amplitude))
                let rect = CGRect(x: x - barWidth / 2, y: middle - halfHeight,
                                  width: barWidth, height: halfHeight * 2)
                let barColor = SpeakerCandidateTimeline.classification(at: sample.at, intervals: speakerIntervals)
                    .map { color(for: $0.kind) }
                    ?? Palette.speaker(.unknown)
                context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2),
                             with: .color(barColor.opacity(0.9)))
            }
        }
        .background(Color.clear)
    }

    // ガイドの色だけ（信号の色・オレンジは使わない）。見る側・リプレイと同じ Palette.speaker
    private func color(for kind: SpeakerCandidateKind) -> Color { Palette.speaker(kind) }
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

