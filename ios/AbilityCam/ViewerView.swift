import SwiftUI

/// 見る側（Mac の全画面 / iPad）の1画面。「今の値が、いつもの範囲のどこにあるか」と「何が・どちらに・どれだけ続いているか」を出す。
/// 解析状態・画像などは撮る側から受け取って表示し、家族の記録操作だけを撮る側の観察ファイルへ送る。
struct ViewerView: View {
    @ObservedObject var link: ViewerLink     // つなぐのは ViewerShell（サイドバーで別の画面にしても切らない）
    var openMenu: (() -> Void)?              // サイドバーを開く（iPad・Mac のサイドバーがあるときは nil）
    var openHistory: (() -> Void)? = nil
    @AppStorage("sketchTone") private var sketchTone = SketchTone.medium
    @State private var showSettings = false
    @State private var span = 5 * 60.0      // 時間の流れに出す長さ（1分・5分・15分）
    @State private var selectedFaceRegion: FaceRegion?
    @State private var familyNoteTarget: LiveViewerFamilyNoteTarget?
    @State private var familyNoteStartsWithVoice = false
    @AppStorage("viewerTab") private var selectedTab = LiveTab.now.rawValue

    static let staleSeconds = 2.0
    static let usualBand = Color(red: 0xDC / 255, green: 0xE3 / 255, blue: 0xEA / 255)   // いつもの範囲：薄い青灰
    static let amber = Color(red: 0xE6 / 255, green: 0x9F / 255, blue: 0x00 / 255)       // いつもより上
    static let slate = Color(red: 0x5B / 255, green: 0x7F / 255, blue: 0xA6 / 255)       // いつもより下
    static let navy = ContentView.navy                                                  // 今の値
    static let blue = Color(red: 29.0 / 255, green: 78.0 / 255, blue: 216.0 / 255)
    static let canvas = Color(red: 0.96, green: 0.97, blue: 0.99)
    static let border = Color(red: 0.87, green: 0.89, blue: 0.92)

    var body: some View {
        GeometryReader { geo in
            TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                let connected: Bool = { if case .connected = link.status { return true } else { return false } }()
                let fresh = link.lastReceived.map { ctx.date.timeIntervalSince($0) < Self.staleSeconds } ?? false
                let live = connected && fresh
                let s = live ? link.state : nil
                let video = live && (link.videoAt.map { ctx.date.timeIntervalSince($0) < Self.staleSeconds } ?? false) ? link.video : nil
                // 少し離れた所からも読めるよう、画面の幅に合わせて文字を大きくする
                let k = min(max(geo.size.width / 1300, 0.85), 1.5)
                let wide = geo.size.width >= 1000 && geo.size.width >= geo.size.height
                let leftW = geo.size.width * 0.25
                let rightW = geo.size.width * 0.28
                let sketch = wide
                    ? max(160, min(leftW - 24, geo.size.height * 0.32, 400))
                    : max(150, min((geo.size.width - 32) / (video != nil ? 2.1 : 1.1), geo.size.height * 0.3, 400))

                ZStack(alignment: .top) {
                    ScrollView {
                        VStack(spacing: 14 * k) {
                            if wide {
                                HStack(spacing: 16 * k) {
                                    topBar(k).frame(maxWidth: .infinity)
                                    tabSelector(k).frame(width: 250 * k)
                                }
                            } else {
                                topBar(k)
                                tabSelector(k)
                            }
                            if selectedTab == LiveTab.now.rawValue {
                                if wide {
                                    HStack(alignment: .top, spacing: 14 * k) {
                                        left(s, size: sketch, video: video, stacked: true, now: ctx.date, k).frame(width: leftW)
                                        now(s, live: live, at: ctx.date, showAnalysis: false, showAudio: true, k).frame(maxWidth: .infinity)
                                        right(s, now: ctx.date, showData: false, k).frame(width: rightW)
                                    }
                                } else {
                                    left(s, size: sketch, video: video, stacked: false, now: ctx.date, k)
                                    now(s, live: live, at: ctx.date, showAnalysis: false, showAudio: true, k)
                                    right(s, now: ctx.date, showData: false, k)
                                }
                                recordAndSceneControls(s, live: live, wide: wide, k)
                            } else {
                                data(s, live: live, now: ctx.date, k)
                            }
                            if !wide || selectedTab != LiveTab.now.rawValue {
                                Text("時間の流れはこの端末のメモリに最長15分表示します。音声・顔の点・観察ファイルは届きません。家族の記録はiPhoneへ送信し、保存確認後に確定します。")
                                    .font(.system(size: 12 * k)).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding()
                        // 止まっているのを「違いがない」と見間違えないよう、全体を灰色に
                        .grayscale(live ? 0 : 1)
                        .opacity(live ? 1 : 0.45)
                        .padding(.top, live ? 0 : 150)
                    }
                    .scrollDisabled(wide && geo.size.height >= 760)
                    if !live { notConnected.padding() }
                }
            }
        }
        .background(Self.canvas.ignoresSafeArea())
        .foregroundStyle(Self.navy)
        .preferredColorScheme(.light)
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(item: $familyNoteTarget) { target in
            ViewerFamilyNoteSheet(link: link, target: target, startWithVoice: familyNoteStartsWithVoice)
                .frame(minWidth: 420, minHeight: 460)
        }
    }

    private func tabSelector(_ k: CGFloat) -> some View {
        HStack(spacing: 6) {
            ForEach([LiveTab.now, .data]) { tab in
                let selected = selectedTab == tab.rawValue
                Button { selectedTab = tab.rawValue } label: {
                    Text(tab.title)
                        .font(.system(size: 15 * k, weight: selected ? .semibold : .regular))
                        .foregroundStyle(Self.navy)
                        .frame(maxWidth: .infinity, minHeight: 38 * k)
                        .background(selected ? Self.blue.opacity(0.10) : Color.white, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(selected ? Self.blue : Self.border, lineWidth: selected ? 1.5 : 1))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("表示")
    }

    @ViewBuilder
    private func data(_ s: LiveState?, live: Bool, now: Date, _ k: CGFloat) -> some View {
        metricsPanel(s, live: live, k)
        audioMonitor(now: now, live: live, k)
        card(k) { headTurns(now: now, k) }
        card(k) {
            VStack(alignment: .leading, spacing: 6 * k) {
                caption("記録の質", k)
                HStack(spacing: 20 * k) {
                    number("顔が映っている割合", s?.faceRatio.map { "\(Int($0 * 100))%" }, k)
                    number("解析コマ/秒", s?.fps.map { String(format: "%.1f", $0) }, k)
                    number("このセッションで違いが出た回数", s?.diffCount.map { "\($0)回" }, k)
                }
            }
        }
        timeline(live: live, now: now, k)
        Button(action: { openHistory?() }) {
            Label("過去の記録を見る", systemImage: "clock.arrow.circlepath")
        }
        .buttonStyle(.bordered)
        .disabled(openHistory == nil)
    }

    // MARK: 上

    private func topBar(_ k: CGFloat) -> some View {
        HStack {
            if let openMenu {
                Button(action: openMenu) { Image(systemName: "line.3.horizontal") }
                    .accessibilityLabel("メニュー")
            }
            Text("見る側").font(.system(size: 17 * k, weight: .semibold))
            Text(statusText).font(.system(size: 15 * k)).foregroundStyle(.secondary)
            Spacer()
            Button { showSettings = true } label: { Image(systemName: "gearshape") }
                .accessibilityLabel("設定")
        }
    }

    private var statusText: String {
        switch link.status {
        case .searching: "撮る側を探しています"
        case .requesting(let n): "\(n) の画面で、送るかどうかの確認を待っています"
        case .connecting(let n): "\(n) につないでいます"
        case .connected(let n): "\(n) とつながっています"
        case .retrying(let n, let at):
            "\(n) とつなぎ直し中（\(max(0, Int(at.timeIntervalSinceNow.rounded(.up))))秒後にもう一度）"
        case .needsApproval(let n):
            "\(n) で許可が取り消されています。見るには「見たいと申し込む」を押し、撮る側で確かめてもらってください"
        }
    }

    /// 手で申し込むボタンを出すか（探している・取り消されたとき）
    private var showRequestButtons: Bool {
        switch link.status {
        case .searching, .needsApproval: true
        default: false
        }
    }

    private var lastReceivedText: String {
        link.lastReceived.map { "最後に受け取った時刻 \(Self.time($0))" } ?? "まだ受け取っていません"
    }

    /// つながっていない・2秒以上来ないとき。大きく出し、手で申し込む操作もここに置く
    private var notConnected: some View {
        VStack(spacing: 8) {
            Text("つながっていません（\(lastReceivedText)）")
                .font(.title.bold())
                .multilineTextAlignment(.center)
            Text(statusText).font(.callout)
            if showRequestButtons {
                ForEach(link.found, id: \.self) { p in
                    Button("\(p.displayName) に見たいと申し込む") { link.request(p) }
                        .buttonStyle(.bordered)
                }
                if link.found.isEmpty {
                    Text("撮る側でアプリを開いて、同じ Wi‑Fi か Bluetooth の届く所に置いてください").font(.callout)
                }
            }
            if let n = link.notice { Text(n).font(.footnote) }
        }
        .foregroundStyle(Self.navy)
        .frame(maxWidth: 720)
        .padding(20)
        .background(Self.usualBand, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
    }

    // MARK: 左：顔の絵・映像・顔の向き

    private func left(_ s: LiveState?, size: CGFloat, video: UIImage?, stacked: Bool, now: Date, _ k: CGFloat) -> some View {
        let currentMotions = hasMatchingBaseline(s) ? FaceMotionItem.compared(z: metricZ(s), changes: faceDiffItems(s)) : []
        return VStack(spacing: 10 * k) {
            if stacked {
                if video != nil || s != nil {
                    HStack(alignment: .center, spacing: 6 * k) {
                        sketch(s, size: size * 0.66)
                        if let video {
                            videoView(video, size: size * 0.27, k)
                                .frame(width: size * 0.28)
                        } else {
                            videoWaiting(size: size * 0.28, k)
                        }
                    }
                } else {
                    sketch(s, size: size)
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    sketch(s, size: size)
                    if let video { videoView(video, size: size, k) }
                }
            }
            FaceMotionSummary(faceAvailable: s?.faceReadable == true && s?.shape != nil,
                              baselineAvailable: hasMatchingBaseline(s),
                              captureMs: s?.captureMs,
                              motions: currentMotions)
            if let region = selectedFaceRegion {
                FaceRegionDetail(region: region,
                                 faceAvailable: s?.faceReadable == true && s?.shape != nil,
                                 baselineAvailable: hasMatchingBaseline(s),
                                 currentValues: metricValues(s?.values),
                                 baselineMeans: baselineMeans(s),
                                 zValues: metricValues(s?.z),
                                 changes: faceDiffItems(s),
                                 motions: currentMotions,
                                 onClose: { selectedFaceRegion = nil })
            }
            VStack(spacing: 4) {
                if let shape = s?.shape, shape["yaw"] != nil {
                    Text("顔の向き：\(FaceSketch.directionText(shape))")
                        .font(.system(size: 20 * k, weight: .semibold)).foregroundStyle(Palette.head)
                    if abs(shape["yaw"] ?? 0) > FaceSketch.sideLimit {
                        Text("横を向いているため表情は参考程度").font(.system(size: 14 * k)).foregroundStyle(.secondary)
                    }
                } else {
                    Text("顔の向き：–").font(.system(size: 20 * k)).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private func videoWaiting(size: CGFloat, _ k: CGFloat) -> some View {
        VStack(spacing: 5 * k) {
            Image(systemName: "video.slash").font(.system(size: 20 * k, weight: .medium))
            Text("映像未受信").font(.system(size: 11 * k, weight: .medium))
            Text("iPhone設定を確認").font(.system(size: 9 * k)).foregroundStyle(.white.opacity(0.78))
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
        .frame(width: size, height: size * 4 / 3)
        .background(Color.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("映像未受信。iPhoneの映像送信設定を確認")
    }

    /// 撮る側の時計での「今」（届かなくなっても進める。時間の流れの右端と同じ）
    private func cameraNow(_ now: Date) -> Double {
        guard let last = link.state?.captureMs, let rec = link.lastReceived else { return now.timeIntervalSince1970 }
        return Double(last) / 1000 + now.timeIntervalSince(rec)
    }

    /// 直近の head_turn を、次の head_turn が来るまで大きく出す（特に「見えなくなった（直前は右 40°）」）。その下に直近5件。
    /// 向きの事実だけを出し、意味は付けない
    private func headTurns(now: Date, _ k: CGFloat) -> some View {
        let list = link.headTurns
        return VStack(alignment: .leading, spacing: 8 * k) {
            caption("顔の向きの記録（0.5秒以上続いたもの。右・左は\(FaceDirection.note)）", k)
            if let last = list.last {
                let h = last.head.flatMap(HeadState.init(rawValue:))
                HStack(alignment: .top, spacing: 10 * k) {
                    RoundedRectangle(cornerRadius: 3).fill(h?.color ?? .secondary.opacity(0.3))
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.secondary.opacity(0.4)))
                        .frame(width: 10 * k)
                    VStack(alignment: .leading, spacing: 4 * k) {
                        Text(last.value)
                            .font(.system(size: (h == .hidden ? 30 : 26) * k, weight: .bold))
                            .foregroundStyle(Palette.head)
                            .fixedSize(horizontal: false, vertical: true)
                        let since = max(cameraNow(now) - Double(last.tMs) / 1000, 0)
                        Text("\(Self.time(ms: last.tMs)) から（\(ContentView.duration(since))）")
                            .font(.system(size: 16 * k).monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                if list.count > 1 {
                    Divider()
                    caption("直近\(CameraLink.headTurnKeep)件", k)
                }
                ForEach(list.count > 1 ? Array(list.reversed()) : []) { e in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(e.head.flatMap(HeadState.init(rawValue:))?.color ?? .secondary)
                            .overlay(Circle().stroke(Color.secondary.opacity(0.4)))
                            .frame(width: 9 * k, height: 9 * k)
                        Text(Self.time(ms: e.tMs)).monospacedDigit().foregroundStyle(.secondary)
                        Text(e.value).lineLimit(2)
                    }
                    .font(.system(size: 15 * k))
                }
            } else {
                Text("まだありません（このセッションで向きが変わると出ます）")
                    .font(.system(size: 15 * k)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sketch(_ s: LiveState?, size: CGFloat) -> some View {
        FaceSketch(shape: s?.shape, size: size, tone: sketchTone,
                   mirroredHorizontally: s?.cameraPosition == CameraLens.front.rawValue,
                   highlights: faceHighlights(s),
                   onRegionSelected: { selectedFaceRegion = $0 },
                   selectedRegion: selectedFaceRegion)   // 同じ模型を使い、選択時は届いた指標だけを説明
            .contextMenu {
                Picker("絵の色", selection: $sketchTone) {
                    ForEach(SketchTone.allCases) { Text($0.rawValue).tag($0) }
                }
            }
    }

    private func faceHighlights(_ s: LiveState?) -> [FaceRegion: [Color]] {
        guard s?.faceReadable == true, hasMatchingBaseline(s) else { return [:] }
        var result = DiffItem.faceHighlights(faceDiffItems(s))
        for item in FaceMotionItem.compared(z: metricZ(s), changes: faceDiffItems(s)) where result[item.region]?.contains(item.color) != true {
            result[item.region, default: []].append(item.color)
        }
        return result
    }

    private func metricZ(_ s: LiveState?) -> [Metric: Double] {
        Dictionary(uniqueKeysWithValues: (s?.z ?? [:]).compactMap { key, value in
            Metric(rawValue: key).map { ($0, value) }
        })
    }

    private func faceDiffItems(_ s: LiveState?) -> [DiffItem] {
        (s?.diffs ?? []).compactMap { diff -> DiffItem? in
            guard let target = DiffTarget(key: diff.metric) else { return nil }
            return DiffItem(target: target, above: diff.above, seconds: diff.seconds)
        }.filter { !$0.isVoice }
    }

    private func metricValues(_ values: [String: Double]?) -> [Metric: Double] {
        Dictionary(uniqueKeysWithValues: (values ?? [:]).compactMap { key, value in
            Metric(rawValue: key).map { ($0, value) }
        })
    }

    private func baselineMeans(_ s: LiveState?) -> [Metric: Double] {
        guard hasMatchingBaseline(s), let stats = link.baseline?.metrics else { return [:] }
        return Dictionary(uniqueKeysWithValues: stats.compactMap { key, stat in
            guard let metric = Metric(rawValue: key), let mean = stat.mean else { return nil }
            return (metric, mean)
        })
    }

    private func hasMatchingBaseline(_ s: LiveState?) -> Bool {
        guard s?.baselineLoaded == true, let baseline = link.baseline else { return false }
        if let id = s?.defaultBaselineID, id != baseline.baselineID { return false }
        if let personID = s?.subjectID, let baselinePersonID = baseline.personID, personID != baselinePersonID { return false }
        return true
    }

    private func videoView(_ video: UIImage, size: CGFloat, _ k: CGFloat) -> some View {
        VStack(spacing: 4) {
            Image(uiImage: video)
                .resizable().scaledToFit()
                .frame(maxWidth: size, maxHeight: size)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Text("映像（表示するだけで保存しません）").font(.system(size: 11 * k)).foregroundStyle(.secondary)
        }
    }

    // MARK: 真ん中：いま

    private func now(_ s: LiveState?, live: Bool, at: Date, showAnalysis: Bool = true, showAudio: Bool = true, _ k: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12 * k) {
            card(k) {
                VStack(alignment: .leading, spacing: 4 * k) {
                    Text("観察状態").font(.system(size: 18 * k, weight: .semibold))
                    Text("対象：\(s?.personName ?? "未選択")")
                    Text("顔の普段：\(s?.baselineLoaded == true ? "読み込み済み" : "未読込")\(s?.defaultBaselineID.map { "（\($0.prefix(8))）" } ?? "")")
                    Text("比較：\(s?.baselineSource == "default_face" ? "この人の顔の普段" : (s?.baselineStatus ?? "未比較"))")
                    Text("カメラ：\(s?.cameraPosition ?? "不明")・顔：\(s?.faceAcquisitionStatus ?? "状態不明")")
                }
                .font(.system(size: 14 * k)).foregroundStyle(.secondary)
            }
            if showAnalysis { metricsPanel(s, live: live, k) }
            card(k) { differences(s, k) }
        if showAudio { audioMonitor(now: at, live: live, k, compact: true) }
        }
    }

    private func metricsPanel(_ s: LiveState?, live: Bool, _ k: CGFloat) -> some View {
        card(k) {
            VStack(alignment: .leading, spacing: 8 * k) {
                HStack(alignment: .firstTextBaseline) {
                    Text("表情・音声の詳細").font(.system(size: 22 * k, weight: .bold)).foregroundStyle(Palette.face)
                    Spacer()
                    if !live { Text(lastReceivedText).font(.system(size: 14 * k)).foregroundStyle(.secondary) }
                }
                groupHeader("表情", reason: faceReason(s), color: Palette.progress, k)
                ForEach(Metric.main.filter(\.isFace), id: \.self) { m in
                    meterRow(m, s, faded: faceReason(s) != nil, k)
                }
                eyesRow(s, faded: faceReason(s) != nil, k)
                groupHeader("声", reason: voiceReason(s), color: s?.otherVoice == true && s?.voiceSec == nil ? Palette.voice : Palette.progress, k).padding(.top, 4 * k)
                ForEach(Metric.main.filter { !$0.isFace }, id: \.self) { m in
                    meterRow(m, s, faded: false, k)
                }
                voiceOnRow(s, k)
                meterLegend(k).padding(.top, 2 * k)
            }
        }
    }

    /// 表情のメーターを薄くする理由（nil なら薄くしない）
    private func faceReason(_ s: LiveState?) -> String? {
        guard let s else { return nil }
        if !s.recording { return "記録していません" }
        if s.baselineLoaded != true { return s.baselineStatus ?? "顔の普段を読み込めません" }
        if !s.baselineReady {
            return "普段を記録中 \(s.baselineSec ?? 0)/\(s.baselineTotal)秒" + (s.baselineWait.map { "（\($0)）" } ?? "")
        }
        if !s.faceReadable { return "顔が読めません（映っていない・動きが大きい）" }
        return nil
    }

    /// 声のメーターは出したまま、範囲がまだ無い理由だけ書く
    private func voiceReason(_ s: LiveState?) -> String? {
        guard let s else { return nil }
        if !s.recording { return "記録していません" }
        if !s.baselineReady { return "普段を記録中のため、いつもの範囲はまだありません" }
        if let sec = s.voiceSec { return "普段を集めています（本人の声 \(sec)/\(s.voiceTotal ?? 10)秒）" + (s.voiceWait.map { "・\($0)" } ?? "") }
        if s.otherVoice == true { return "本人以外の声が入っています" }
        return nil
    }

    /// color：理由の種類の色（進み具合・記録していない＝青灰、本人以外の声＝焦げ茶。v1.10.5〜）
    private func groupHeader(_ title: String, reason: String?, color: Color, _ k: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 15 * k, weight: .semibold)).foregroundStyle(.secondary)
            if let reason { Text(reason).font(.system(size: 17 * k, weight: .semibold)).foregroundStyle(color) }
        }
    }

    /// 指標1本：いつもの範囲（普段の平均 ±2 標準偏差）を薄い青灰の帯、今の値を濃紺の点（範囲の外で違いが出ているときはアンバー）
    private func meterRow(_ m: Metric, _ s: LiveState?, faded: Bool, _ k: CGFloat) -> some View {
        let stat = s?.baselineReady == true ? link.baseline?.metrics[m.rawValue] : nil
        let usable = stat.flatMap { $0.insufficient ? nil : $0 }
        let sd = usable?.std.map { max($0, m.stdFloor) }
        let mean = usable?.mean
        let z = faded ? nil : s?.z?[m.rawValue]
        let diff = faded ? nil : s?.diffs?.first { $0.metric == m.rawValue }

        var status = "", strong = false
        if let diff {
            status = "\(m.directionText(above: diff.above))（\(diff.seconds)秒）"; strong = true
        } else if s == nil || faded || s?.baselineReady != true {
            status = ""
        } else if stat?.insufficient == true {
            status = "データ不足で比べていません"
        } else if mean == nil {
            status = "いつもの範囲が届いていません"
        } else if let z {
            status = z <= -2 ? m.directionText(above: false) : z >= 2 ? m.directionText(above: true) : "いつもの範囲"
        } else {
            status = m == .f0Hz ? "声が出ていない間は出ません" : m == .rmsDb ? "声の値がありません" : "今の値がありません"
        }

        var detail = ""
        if let mean, let sd {
            let b = m.valueBounds
            let lo = min(max(mean - 2 * sd, b.lowerBound), b.upperBound), hi = min(max(mean + 2 * sd, b.lowerBound), b.upperBound)
            detail = "いつもの範囲 \(m.valueText(lo))〜\(m.valueText(hi))"
            if let z { detail += "　今 \(m.valueText(mean + z * sd))" }
        }

        return HStack(alignment: .center, spacing: 12 * k) {
            HStack(spacing: 6) {
                Circle().fill(m.color).frame(width: 10 * k, height: 10 * k)
                Text(m.label).font(.system(size: 19 * k, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(width: 140 * k, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                MeterTrack(z: z, hasRange: mean != nil && sd != nil, outside: diff != nil)
                    .frame(height: 26 * k)
                Text(detail.isEmpty ? " " : detail)
                    .font(.system(size: 12 * k).monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            Text(status)
                .font(.system(size: (strong ? 19 : 15) * k, weight: strong ? .bold : .regular).monospacedDigit())
                .foregroundStyle(strong ? Palette.face : .secondary)
                .lineLimit(2).minimumScaleFactor(0.7)
                .frame(width: 210 * k, alignment: .leading)
        }
        .opacity(faded ? 0.35 : 1)
        .accessibilityElement(children: .combine)
    }

    /// 目を閉じている：メーターは作らず、閉じているかどうかと続いている秒数だけ（普段とは比べない）
    private func eyesRow(_ s: LiveState?, faded: Bool, _ k: CGFloat) -> some View {
        let closed = faded ? nil : s?.eyesClosed
        let sec = s?.diffs?.first { $0.metric == DiffTarget.eyesClosedKey }?.seconds
        let status = closed == true ? "閉じている（\(sec ?? 0)秒）" : closed == false ? "閉じていない" : ""
        return HStack(alignment: .center, spacing: 12 * k) {
            HStack(spacing: 6) {
                Circle().fill(DiffTarget.eyesClosedColor).frame(width: 10 * k, height: 10 * k)
                Text(DiffTarget.eyesClosedLabel).font(.system(size: 19 * k, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(width: 140 * k, alignment: .leading)
            Text("普段とは比べず、閉じているかどうかだけ（0.5秒以上）")
                .font(.system(size: 12 * k)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(status)
                .font(.system(size: (closed == true ? 19 : 15) * k, weight: closed == true ? .bold : .regular).monospacedDigit())
                .foregroundStyle(closed == true ? Palette.eyes : .secondary)
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(width: 210 * k, alignment: .leading)
        }
        .opacity(faded ? 0.35 : 1)
        .accessibilityElement(children: .combine)
    }

    /// 声が出た（口の動きと声の高さで数える）。音量・だれの声に近いか・普段との比較とは別。
    private func voiceOnRow(_ s: LiveState?, _ k: CGFloat) -> some View {
        let on = s.flatMap { $0.recording ? $0.voiceOn : nil }
        let sec = s?.diffs?.first { $0.metric == DiffTarget.voiceOnKey }?.seconds
        let status = on == true ? "\(sec ?? 0)秒" : on == false ? "出ていない" : (s?.recording == true ? "未取得" : "")
        return HStack(alignment: .center, spacing: 12 * k) {
            HStack(spacing: 6) {
                Circle().fill(DiffTarget.voiceOnColor).frame(width: 10 * k, height: 10 * k)
                Text(DiffTarget.voiceOnLabel).font(.system(size: 19 * k, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(width: 140 * k, alignment: .leading)
            Text("口の動きと声の高さで数えています。だれの声かは決めていません")
                .font(.system(size: 12 * k)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(status)
                .font(.system(size: (on == true ? 19 : 15) * k, weight: on == true ? .bold : .regular).monospacedDigit())
                .foregroundStyle(on == true ? Palette.voice : .secondary)
                .lineLimit(1).minimumScaleFactor(0.7)
                .frame(width: 210 * k, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func meterLegend(_ k: CGFloat) -> some View {
        HStack(spacing: 14 * k) {
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 3).fill(Self.usualBand).frame(width: 22 * k, height: 10 * k)
                Text("いつもの範囲（普段の平均 ±2 標準偏差）")
            }
            HStack(spacing: 4) { Circle().fill(Self.navy).frame(width: 10 * k, height: 10 * k); Text("今") }
            HStack(spacing: 4) { Circle().fill(Self.amber).frame(width: 10 * k, height: 10 * k); Text("範囲の外（いつもとの違い）") }
        }
        .font(.system(size: 12 * k)).foregroundStyle(.secondary)
    }

    /// いつもとの違いの一覧（大きな文字で、続いている秒数つき）
    private func differences(_ s: LiveState?, _ k: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6 * k) {
                    Text("変化ログ").font(.system(size: 16 * k, weight: .bold)).foregroundStyle(Self.navy)
            if let s {
                let baselineMatches = hasMatchingBaseline(s)
                let currentMotions = baselineMatches ? FaceMotionItem.compared(z: metricZ(s), changes: faceDiffItems(s)) : []
                if currentMotions.isEmpty, s.faceReadable, baselineMatches {
                    Text("現在、表示基準を超える普段との差はありません")
                        .font(.system(size: 14 * k)).foregroundStyle(.secondary)
                } else if s.faceReadable, !baselineMatches {
                    Text("模型に今の顔の形を表示しています。普段とはまだ比べていません。")
                        .font(.system(size: 14 * k)).foregroundStyle(.secondary)
                }
                ForEach(currentMotions) { motion in
                    HStack(spacing: 6 * k) {
                        Circle().fill(motion.color).frame(width: 8 * k, height: 8 * k)
                        Text("\(motion.region.label)：\(motion.label)" + (motion.value.map { "（z \(String(format: "%+.2f", $0))）" } ?? ""))
                            .font(.system(size: 15 * k, weight: .medium)).foregroundStyle(motion.color)
                        Spacer(minLength: 3)
                        Text(Self.time(ms: s.captureMs)).font(.system(size: 12 * k).monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .lineLimit(1).minimumScaleFactor(0.65)
                }
                if !s.faceReadable {
                    Text("顔を取得できません").font(.system(size: 20 * k, weight: .semibold))
                }
                if !s.recording || !s.baselineReady {
                    Text("普段を記録し終えると出ます").font(.system(size: 18 * k)).foregroundStyle(.secondary)
                } else if s.differences.isEmpty {
                    Text(s.faceReadable ? "いつもと大きな違いはありません" : "声は、いつもと大きな違いはありません")
                        .font(.system(size: 22 * k))
                } else {
                    // メーターの点と同じ色の印と、種類の色の太い文字（v1.10.5〜）。diffs は differences と同じ順
                    ForEach(Array(s.differences.prefix(3).enumerated()), id: \.element) { i, text in
                        let target = s.diffs.flatMap { i < $0.count ? DiffTarget(key: $0[i].metric) : nil }
                        let active = target.flatMap { target in s.activeChanges?.first { $0.target == target.key } }
                        DiffLineView(text: text + (active.map(changeSpeakerSuffix) ?? ""), target: target,
                                     font: .system(size: 28 * k, weight: .bold), markerSize: 14 * k)
                    }
                    // 前に同じ組み合わせのとき、家族が付けた印（v1.13〜。印の数と、詳しい中身の上位2つ。家族の記録をそのまま並べる）
                    if let past = s.pastMarks, !past.isEmpty {
                        VStack(alignment: .leading, spacing: 2 * k) {
                            Text("前に同じ組み合わせのとき、家族が付けた印").font(.system(size: 13 * k, weight: .semibold)).foregroundStyle(.secondary)
                            ForEach(past, id: \.self) { Text("家族の印：" + $0.text).font(.system(size: 17 * k)).foregroundStyle(Palette.face) }
                        }
                        .padding(.top, 4 * k)
                    }
                }
                if !s.insufficient.isEmpty {
                    Text("データ不足で比べていません：\(s.insufficient.joined(separator: "・"))")
                        .font(.system(size: 13 * k)).foregroundStyle(.secondary)
                }
            } else {
                Text("–").font(.system(size: 22 * k)).foregroundStyle(.secondary)
            }
            let recentEnded = Array(link.endedChanges.suffix(2).reversed())
            if !recentEnded.isEmpty {
                Divider().padding(.vertical, 3 * k)
                Text("直近に終了した変化").font(.system(size: 14 * k, weight: .semibold)).foregroundStyle(.secondary)
                ForEach(recentEnded) { change in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(change.label)\(changeSpeakerSuffix(change))")
                            .font(.system(size: 17 * k, weight: .medium)).lineLimit(2)
                        Text("\(Self.time(ms: change.startMs))–\(Self.time(ms: change.endMs))・\(Int((Double(change.durationMs) / 1000).rounded()))秒\(change.state == "interrupted" ? "・取得中断で区切り" : change.state == "recording_ended" ? "・観察終了で区切り" : "")")
                            .font(.system(size: 12 * k, design: .rounded)).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func audioMonitor(now: Date, live: Bool, _ k: CGFloat, compact: Bool = false) -> some View {
        let state = link.state
        let sessionID = state?.sessionID
        let windowEnd = state.map { Double($0.captureMs) / 1000 + now.timeIntervalSince(link.lastReceived ?? now) } ?? now.timeIntervalSince1970
        let windowStart = windowEnd - AudioLevelHistory.windowSeconds
        let samples = link.audioLevelHistory.samples.filter { $0.at >= windowStart && $0.at <= windowEnd }
        let latestSample = samples.last
        let rmsFresh = live && state?.recording == true && latestSample.map { windowEnd - $0.at <= 1.5 } == true
        let currentDBFS: String
        if rmsFresh, let latestSample {
            currentDBFS = String(format: "%.1f dBFS", latestSample.rmsDB)
        } else {
            currentDBFS = "—"
        }
        let speaker: String
        // 撮る側と同じ言い方（wording-guide の「だれの声か」）
        if !live { speaker = "声：更新が止まっています" }
        else if state?.recording != true { speaker = "声：観察していません" }
        else if state?.speakerEnabled == false { speaker = "声：だれに近いかは記録していません" }
        else if !rmsFresh { speaker = "声：更新が止まっています" }
        else if let latestSample { speaker = currentSpeakerText(at: latestSample.at, sessionID: sessionID) }
        else { speaker = SpeakerCandidateDisplay.unknownVoiceText }

        return card(k) {
            VStack(alignment: .leading, spacing: 6 * k) {
                HStack {
                    Text("音量の推移").font(.system(size: (compact ? 15 : 18) * k, weight: .bold)).foregroundStyle(Self.navy)
                    Spacer()
                    Text("\(currentDBFS)").font(.system(size: 15 * k, weight: .semibold).monospacedDigit())
                }
                if !compact {
                    Text("1つのマイクが捉えた混合音のRMS要約値")
                        .font(.system(size: 12 * k)).foregroundStyle(.secondary)
                }
                Canvas { context, size in
                    let middle = size.height / 2
                    let left: CGFloat = 42
                    let width = max(1, size.width - left - 4)
                    var baseline = Path(); baseline.move(to: CGPoint(x: left, y: middle)); baseline.addLine(to: CGPoint(x: size.width, y: middle))
                    context.stroke(baseline, with: .color(.gray.opacity(0.55)), lineWidth: 0.8)
                    for f in [0.0, 0.5, 1.0] {
                        let x = left + width * f
                        var grid = Path(); grid.move(to: CGPoint(x: x, y: 2)); grid.addLine(to: CGPoint(x: x, y: size.height - 2))
                        context.stroke(grid, with: .color(.gray.opacity(0.16)), lineWidth: 0.6)
                    }
                    context.draw(Text("0").font(.system(size: 9 * k)).foregroundColor(.secondary), at: CGPoint(x: left - 6, y: 3), anchor: .topTrailing)
                    context.draw(Text("−60").font(.system(size: 9 * k)).foregroundColor(.secondary), at: CGPoint(x: left - 6, y: size.height - 3), anchor: .bottomTrailing)
                    for sample in samples {
                        let fraction = (sample.at - windowStart) / AudioLevelHistory.windowSeconds
                        guard fraction >= 0, fraction <= 1 else { continue }
                        let x = left + width * CGFloat(fraction)
                        let half = (size.height * 0.44) * CGFloat(AudioLevelHistory.envelopeFraction(for: sample.rmsDB))
                        guard half > 0 else { continue }
                        let kind = candidateKind(at: sample.at, sessionID: sessionID) ?? .unknown
                        var bar = Path(); bar.move(to: CGPoint(x: x, y: middle - half)); bar.addLine(to: CGPoint(x: x, y: middle + half))
                        context.stroke(bar, with: .color(speakerColor(kind)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    }
                    if samples.isEmpty {
                        context.draw(Text(live ? "音量データ待ち" : "受信停止中・新しい値はありません")
                            .font(.system(size: 12 * k)).foregroundColor(.secondary), at: CGPoint(x: size.width / 2, y: middle))
                    }
                    if live, let sessionID {
                        let intervals = candidateIntervals(sessionID: sessionID)
                        let runs = SpeakerCandidateDisplay.runs(intervals, from: windowStart, through: windowEnd)
                        var lastLabelX: CGFloat?
                        for run in runs {
                            guard run.endAt - run.startAt >= 1.2 else { continue }
                            let x = left + width * CGFloat(((run.startAt + run.endAt) / 2 - windowStart) / AudioLevelHistory.windowSeconds)
                            if let lastLabelX, x - lastLabelX < 58 * k { continue }
                            let label = speakerLabel(kind: run.kind, candidateID: run.personID, sessionID: sessionID)
                            let clipped = SpeakerCandidateDisplay.abbreviated(label, maximumCharacters: 8)
                            context.draw(Text(clipped).font(.system(size: 10 * k, weight: .semibold)).foregroundColor(speakerColor(run.kind)),
                                         at: CGPoint(x: min(max(x, left + 24), size.width - 30), y: size.height - 1), anchor: .bottom)
                            lastLabelX = x
                        }
                    }
                }
                .frame(height: (compact ? 48 : 88) * k)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.gray.opacity(0.3)))
                HStack(spacing: (compact ? 8 : 14) * k) {
                    speakerLegend(.subjectCandidate, "記録している人")
                    speakerLegend(.caregiverCandidate, compact ? "介助者" : "登録した介助者")
                    speakerLegend(.unknown, compact ? "分からない" : "だれに近いか分からない")
                }
                Text(speaker)
                    .font(.system(size: 15 * k, weight: .semibold)).foregroundStyle(Self.navy).lineLimit(1)
                HStack { Text("20秒前"); Spacer(); Text("最新の測定") }
                    .font(.system(size: 11 * k)).foregroundStyle(.secondary)
            }
        }
    }

    private func currentSpeakerText(at time: TimeInterval, sessionID: String?) -> String {
        guard let candidate = latestCandidate(at: time, sessionID: sessionID),
              candidate.status == "candidate", candidate.kind != .unknown else { return SpeakerCandidateDisplay.unknownVoiceText }
        let label = speakerLabel(kind: candidate.kind, candidateID: candidate.candidateID, sessionID: candidate.sessionID)
        return SpeakerCandidateDisplay.voiceText(name: label)
    }

    private func latestCandidate(at time: TimeInterval, sessionID: String?) -> LiveSpeakerCandidate? {
        guard let sessionID else { return nil }
        let matches = link.speakerCandidates.filter {
            $0.sessionID == sessionID && Double($0.startMs) / 1000 <= time && Double($0.endMs) / 1000 >= time
        }
        guard let first = matches.first,
              matches.allSatisfy({ $0.kind == first.kind && $0.candidateID == first.candidateID && $0.status == first.status }) else {
            return nil
        }
        return first
    }

    private func candidateKind(at time: TimeInterval, sessionID: String?) -> SpeakerCandidateKind? {
        guard let sessionID else { return nil }
        return SpeakerCandidateTimeline.classification(at: time, intervals: candidateIntervals(sessionID: sessionID))?.kind
    }

    private func candidateIntervals(sessionID: String) -> [SpeakerCandidateInterval] {
        link.speakerCandidates.filter { $0.sessionID == sessionID }.map {
            SpeakerCandidateInterval(startAt: Double($0.startMs) / 1000, endAt: Double($0.endMs) / 1000,
                kind: $0.status == "candidate" ? $0.kind : .unknown,
                personID: $0.status == "candidate" ? $0.candidateID : nil)
        }
    }

    private func speakerLabel(kind: SpeakerCandidateKind, candidateID: String?, sessionID: String?) -> String {
        guard let roster = link.profileRoster, roster.sessionID == sessionID else {
            return kind == .caregiverCandidate ? "登録者不明" : kind == .subjectCandidate ? "記録している人" : "だれに近いか分からない"
        }
        return SpeakerCandidateDisplay.label(kind: kind, personID: candidateID,
            caregiverNames: SpeakerCandidateDisplay.nameMap(roster.caregivers.map { ($0.id, $0.name) }),
            subjectNames: roster.subjectID.map { [ $0: roster.subjectName ?? "" ] } ?? [:])
    }

    private func speakerColor(_ kind: SpeakerCandidateKind) -> Color { Palette.speaker(kind) }   // 撮る側と同じ色

    private func speakerLegend(_ kind: SpeakerCandidateKind, _ label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(speakerColor(kind)).frame(width: 8, height: 8)
            Text(label).font(.system(size: 11)).lineLimit(1)
        }
        .foregroundStyle(.secondary)
    }

    private func changeSpeakerSuffix(_ change: LiveChangeRecord) -> String {
        guard change.target == DiffTarget.voiceOnKey else { return "" }
        let intervals = link.speakerCandidates.filter { $0.sessionID == change.sessionID }.map {
            SpeakerCandidateInterval(startAt: Double($0.startMs) / 1000, endAt: Double($0.endMs) / 1000,
                kind: $0.status == "candidate" ? $0.kind : .unknown,
                personID: $0.status == "candidate" ? $0.candidateID : nil,
                wallStartAt: Double($0.startMs) / 1000, wallEndAt: Double($0.endMs) / 1000)
        }
        guard let result = SpeakerCandidateDisplay.overlappingResult(startAt: Double(change.startMs) / 1000,
                endAt: Double(change.endMs) / 1000, intervals: intervals) else { return "" }
        guard result.kind != .unknown else { return "｜" + SpeakerCandidateDisplay.unknownVoiceText }
        return "｜" + SpeakerCandidateDisplay.voiceText(name: speakerLabel(kind: result.kind, candidateID: result.personID, sessionID: change.sessionID))
    }

    // MARK: 右：記録の状態・つながり・記録の質・違いが出た回数・印と場面

    private func right(_ s: LiveState?, now: Date, showData: Bool = true, _ k: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12 * k) {
            card(k) { recordState(s, now: now, k) }
            card(k) {
                VStack(alignment: .leading, spacing: 4 * k) {
                    caption("つながり", k)
                    Text("最後に受け取った時刻 \(link.lastReceived.map(Self.time) ?? "–")")
                    Text("撮影→この画面 \(link.latencyMs.map { "\(Int($0.rounded())) ms" } ?? "– ms")")
                }
                .font(.system(size: 15 * k).monospacedDigit())
            }
            if showData {
                card(k) {
                    VStack(alignment: .leading, spacing: 6 * k) {
                        caption("記録の質", k)
                        HStack(spacing: 20 * k) {
                            number("顔が映っている割合", s?.faceRatio.map { "\(Int($0 * 100))%" }, k)
                            number("解析コマ/秒", s?.fps.map { String(format: "%.1f", $0) }, k)
                        }
                    }
                }
                card(k) { number("このセッションで違いが出た回数", s?.diffCount.map { "\($0)回" }, k) }
            }
            card(k) { recentEvents(k) }
        }
    }

    private func recordState(_ s: LiveState?, now: Date, _ k: CGFloat) -> some View {
        // 経過時間は撮る側の時計どうしの差で出す（2台の時計のずれが入らない）
        let elapsed: Double? = s?.sessionStartedMs.map { start in
            Double((s?.sentMs ?? start) - start) / 1000 + now.timeIntervalSince(link.lastReceived ?? now)
        }
        return VStack(alignment: .leading, spacing: 6 * k) {
            Label(s?.recording == true ? "記録中 \(elapsed.map(ContentView.duration) ?? "")" : "記録していません",
                  systemImage: s?.recording == true ? "record.circle" : "pause.circle")
                .font(.system(size: 22 * k, weight: .bold)).foregroundStyle(Palette.face)
            if let s, s.recording {
                // 記録している人（v1.11〜。1本の記録には1人だけ）
                Text("記録している人：\(s.personName ?? "—")")
                    .font(.system(size: 20 * k, weight: .semibold)).foregroundStyle(Palette.face)
                    .lineLimit(1).minimumScaleFactor(0.7)
                if let sec = s.baselineSec {
                    Text("普段を記録中 \(sec)/\(s.baselineTotal)秒")
                    ProgressView(value: Double(sec), total: Double(s.baselineTotal)).tint(Self.slate)
                    if let w = s.baselineWait { Text(w).foregroundStyle(.secondary) }
                } else if s.baselineReady {
                    Text("普段を記録しました\(link.baseline.map { "（\(Self.time(ms: $0.tMs))）" } ?? "")")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .font(.system(size: 15 * k).monospacedDigit())
    }

    /// 直近の家族の印・場面（時刻つき、新しい順）
    private func recentEvents(_ k: CGFloat) -> some View {
        let recent = Array(link.events.suffix(3).reversed())
        return VStack(alignment: .leading, spacing: 4 * k) {
            caption("家族の印・場面（直近）", k)
            if recent.isEmpty {
                Text("まだありません").foregroundStyle(.secondary)
            }
            ForEach(recent) { e in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Self.time(ms: e.tMs)).monospacedDigit().foregroundStyle(.secondary)
                    Text((e.kind == "mark" ? "家族の印：" : "場面：") + e.value + (e.detail.map { "・\($0)" } ?? "") + (e.by.map { "（\($0)で）" } ?? ""))
                        .lineLimit(2)
                }
            }
        }
        .font(.system(size: 15 * k))
    }

    private func caption(_ text: String, _ k: CGFloat) -> some View {
        Text(text).font(.system(size: 13 * k, weight: .semibold)).foregroundStyle(.secondary)
    }

    private func number(_ label: String, _ value: String?, _ k: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value ?? "–").font(.system(size: 26 * k, weight: .bold).monospacedDigit())
            Text(label).font(.system(size: 13 * k)).foregroundStyle(.secondary)
        }
    }

    private func card<C: View>(_ k: CGFloat, @ViewBuilder _ content: () -> C) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12 * k)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Self.border, lineWidth: 1))
            .shadow(color: Self.navy.opacity(0.04), radius: 5, y: 2)
    }

    // MARK: 下：時間の流れ

    private func timeline(live: Bool, now: Date, _ k: CGFloat) -> some View {
        // 右端は「今」。届かなくなっても時間は進めて、届いていない間を空白で見せる
        let end: Double = {
            guard let last = link.state?.captureMs, let rec = link.lastReceived else { return now.timeIntervalSince1970 }
            return Double(last) / 1000 + now.timeIntervalSince(rec)
        }()
        return card(k) {
            VStack(alignment: .leading, spacing: 8 * k) {
                HStack(spacing: 14 * k) {
                    Text("時間の流れ").font(.system(size: 20 * k, weight: .bold)).foregroundStyle(Palette.face)
                    Picker("表示する長さ", selection: $span) {
                        Text("1分").tag(60.0)
                        Text("5分").tag(300.0)
                        Text("15分").tag(900.0)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 240 * k)
                    Spacer()
                    if !live { Text(lastReceivedText).font(.system(size: 14 * k)).foregroundStyle(.secondary) }
                }
                TimelineChart(bands: link.bands, eyes: link.eyesBand, voice: link.voiceBand, scenes: link.scenes, heads: link.heads,
                              marks: link.events.filter { $0.kind == "mark" },
                              start: end - span, end: end, k: k)
                timelineLegend(k)
                headLegend(k)
            }
        }
    }

    private func timelineLegend(_ k: CGFloat) -> some View {
        let sw = { (c: Color) in RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 20 * k, height: 10 * k) }
        return HStack(spacing: 14 * k) {
            HStack(spacing: 4) { sw(Self.amber.opacity(TimelineChart.fillOpacity)); Text("いつもより上（強い・大きい・高い）") }
            HStack(spacing: 4) { sw(Self.slate.opacity(TimelineChart.fillOpacity)); Text("いつもより下（小さい・低い）") }
            HStack(spacing: 4) { sw(Self.usualBand); Text("いつもの範囲") }
            HStack(spacing: 4) { sw(DiffTarget.eyesClosedColor.opacity(TimelineChart.fillOpacity)); Text("目を閉じていた") }
            HStack(spacing: 4) { sw(DiffTarget.voiceOnColor.opacity(TimelineChart.fillOpacity)); Text(DiffTarget.voiceOnLabel) }
            HStack(spacing: 4) {
                Canvas { ctx, size in
                    ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.secondary.opacity(0.08)))
                    var p = Path(), x = -size.height
                    while x < size.width { p.move(to: CGPoint(x: x, y: size.height)); p.addLine(to: CGPoint(x: x + size.height, y: 0)); x += 5 }
                    ctx.stroke(p, with: .color(.secondary.opacity(0.4)), lineWidth: 1)
                }
                .frame(width: 20 * k, height: 10 * k).clipShape(RoundedRectangle(cornerRadius: 2))
                Text("比べていない・届いていない")
            }
            HStack(spacing: 4) {
                Rectangle().fill(Self.navy).frame(width: 2, height: 12 * k)
                Text("家族の印")
            }
        }
        .font(.system(size: 12 * k)).foregroundStyle(.secondary)
        .lineLimit(1).minimumScaleFactor(0.6)
    }

    /// 顔の向きの段の色（向きの事実だけ。良い・悪いに見える色は使わない）
    private func headLegend(_ k: CGFloat) -> some View {
        let sw = { (c: Color) in RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 20 * k, height: 10 * k) }
        return HStack(spacing: 14 * k) {
            Text("顔の向き：")
            ForEach(HeadState.allCases, id: \.self) { h in
                HStack(spacing: 4) { sw(h.color); Text(h.legend) }
            }
        }
        .font(.system(size: 12 * k)).foregroundStyle(.secondary)
        .lineLimit(1).minimumScaleFactor(0.6)
    }

    // MARK: 家族の記録と場面

    private func recordAndSceneControls(_ s: LiveState?, live: Bool, wide: Bool, _ k: CGFloat) -> some View {
        VStack(spacing: 10 * k) {
            familyNoteActions(k)
            sceneControls(s, live: live, k)
        }
    }

    private func familyNoteActions(_ k: CGFloat) -> some View {
        card(k) {
            VStack(alignment: .leading, spacing: 8 * k) {
                HStack(alignment: .firstTextBaseline) {
                    Text("家族の記録").font(.system(size: 17 * k, weight: .bold))
                    Spacer()
                    Text(link.makeFamilyNoteTarget() == nil ? "iPhoneの観察中に記録できます" : "入力内容をiPhoneの観察記録へ保存")
                        .font(.system(size: 12 * k, weight: .medium)).foregroundStyle(.secondary)
                }
                GeometryReader { proxy in
                    let gap = 10 * k
                    let availableWidth = max(0, proxy.size.width - gap)
                    HStack(spacing: gap) {
                        familyNoteAction("話して記録", detail: "音声を端末内で文字起こし", systemImage: "mic.fill", voice: true, k)
                            .frame(width: availableWidth * 0.6)
                        familyNoteAction("文字で記録", detail: "文章を入力", systemImage: "keyboard", voice: false, k)
                            .frame(width: availableWidth * 0.4)
                    }
                }
                .frame(height: 112 * k)
                if let pending = link.latestPendingFamilyNoteStatus {
                    HStack(spacing: 8 * k) {
                        Label(pending.state == "sending" ? "家族記録を送信中" : pending.state == "disconnected" ? "未接続・家族記録は未送信" : "家族記録の保存結果未確認",
                              systemImage: pending.state == "sending" ? "arrow.up.circle" : "exclamationmark.circle")
                            .font(.system(size: 11 * k, weight: .medium)).foregroundStyle(Self.navy)   // オレンジは使わない
                        Spacer(minLength: 0)
                        Button("再送") { link.retryFamilyNote(operationID: pending.operationID) }
                            .font(.system(size: 11 * k, weight: .semibold))
                        Button("破棄") { link.discardFamilyNote(operationID: pending.operationID) }
                            .font(.system(size: 11 * k, weight: .medium)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func familyNoteAction(_ title: String, detail: String, systemImage: String, voice: Bool, _ k: CGFloat) -> some View {
        Button {
            guard let target = link.makeFamilyNoteTarget() else {
                link.notice = "家族の記録を送るには、iPhoneで対象者を選び観察を開始してください"
                return
            }
            familyNoteStartsWithVoice = voice
            familyNoteTarget = target
        } label: {
            VStack(spacing: 7 * k) {
                Image(systemName: systemImage).font(.system(size: 32 * k, weight: .semibold))
                Text(title).font(.system(size: 17 * k, weight: .bold)).lineLimit(1).minimumScaleFactor(0.75)
                Text(detail).font(.system(size: 11 * k, weight: .medium)).foregroundStyle(.white.opacity(0.88)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, minHeight: 108 * k)
            .foregroundStyle(.white)
            .background(Self.blue, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.white.opacity(0.18), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)。\(detail)")
    }

    private func sceneControls(_ s: LiveState?, live: Bool, _ k: CGFloat) -> some View {
        card(k) {
            VStack(alignment: .leading, spacing: 8 * k) {
                HStack {
                    Text("現在の場面").font(.system(size: 16 * k, weight: .bold))
                    Spacer()
                    Text(s?.scene ?? "なし").font(.system(size: 15 * k, weight: .semibold)).foregroundStyle(Self.blue)
                }
                HStack(spacing: 7 * k) {
                    ForEach(CareScene.allCases) { scene in
                        let selected = s?.scene == scene.rawValue
                        Button {
                            link.sendEvent(kind: "scene", value: selected ? "なし" : scene.rawValue)
                        } label: {
                            Text(scene.rawValue)
                                .font(.system(size: 14 * k, weight: selected ? .semibold : .regular))
                                .lineLimit(1).minimumScaleFactor(0.7)
                                .frame(maxWidth: .infinity, minHeight: 40 * k)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(selected ? Self.blue : Self.navy)
                        .background(selected ? Self.blue.opacity(0.10) : Self.canvas,
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(selected ? Self.blue : Self.border, lineWidth: selected ? 1.5 : 1))
                        .disabled(!live || s?.recording != true)
                    }
                }
                if let receipt = link.latestEventStatus {
                    HStack(spacing: 8) {
                        // 色は濃紺だけ（緑・赤は使わない）。保存した・送信中・保存できないはアイコンと文で分ける
                        Label(eventStatusText(receipt), systemImage: receipt.state == "saved" ? "checkmark.circle"
                              : receipt.state == "failed" ? "exclamationmark.circle" : "arrow.up.circle")
                            .font(.system(size: 12 * k, weight: .medium))
                            .foregroundStyle(Self.navy)
                            .lineLimit(2)
                        if receipt.state == "failed" {
                            Button("再送信") { link.retryLatestEvent() }
                                .buttonStyle(.bordered).tint(Self.blue).font(.system(size: 12 * k))
                        }
                    }
                }
            }
        }
    }

    private func eventStatusText(_ receipt: ViewerEventStatus) -> String {
        let label = receipt.kind == "scene" ? "場面" : "家族の印"
        switch receipt.state {
        case "sending": return "\(label)「\(receipt.value)」送信中・保存確認待ち"
        case "saved": return "iPhoneに保存しました：\(label)「\(receipt.value)」・\(Self.time(ms: receipt.tMs))"
        case "failed": return "保存できませんでした：\(receipt.reason ?? "理由不明")"
        default: return "送信結果不明・保存未確認：\(label)「\(receipt.value)」"
        }
    }

    // MARK: 時刻

    private static let hms: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
    static let hm: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    static func time(_ d: Date) -> String { hms.string(from: d) }
    static func time(ms: Int64) -> String { time(Date(timeIntervalSince1970: Double(ms) / 1000)) }
}

private struct ViewerFamilyNoteSheet: View {
    @ObservedObject var link: ViewerLink
    let target: LiveViewerFamilyNoteTarget
    let startWithVoice: Bool
    @Environment(\.dismiss) private var dismiss
    @StateObject private var voiceInput: FamilyVoiceInputModel
    @State private var text = ""
    @State private var lastTranscript = ""
    @State private var submission: LiveFamilyNoteSubmission?

    init(link: ViewerLink, target: LiveViewerFamilyNoteTarget, startWithVoice: Bool) {
        self.link = link
        self.target = target
        self.startWithVoice = startWithVoice
        _voiceInput = StateObject(wrappedValue: FamilyVoiceInputModel(analyzer: AudioAnalyzer()))
    }

    private var status: ViewerEventStatus? {
        guard let submission else { return nil }
        return link.familyNoteStatuses[submission.operationID]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(startWithVoice ? "話して記録" : "文字で記録").font(.title2.bold())
                    Text("\(target.subjectName)・観察中の記録へ保存")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button("閉じる") { close() }.keyboardShortcut(.cancelAction)
            }

            if startWithVoice {
                HStack(spacing: 10) {
                    if voiceInput.phase == .recording {
                        Button { voiceInput.finish() } label: { Label("停止", systemImage: "stop.fill") }
                            .buttonStyle(.borderedProminent).tint(ViewerView.blue)
                    } else if voiceInput.phase == .starting || voiceInput.phase == .processing {
                        ProgressView().controlSize(.small)
                    }
                    Text(voiceStatusText).font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Label(audioLevelText, systemImage: voiceInput.inputHasSignal ? "waveform" : "waveform.slash")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(voiceInput.inputHasSignal ? ViewerView.blue : .secondary)
                    HStack(spacing: 3) {
                        ForEach(Array(voiceInput.waveformLevels.enumerated()), id: \.offset) { _, level in
                            Capsule()
                                .fill(level > 0.04 ? ViewerView.blue : ViewerView.border)
                                .frame(width: 4, height: max(3, CGFloat(level) * 34))
                                .frame(maxHeight: .infinity)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 42, maxHeight: 42)
                    .accessibilityLabel("マイク音量のリアルタイム表示")
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(ViewerView.border, lineWidth: 1))
                Text("日本語のオンデバイス文字起こしを使います。音声ファイルは保存・送信せず、確認した文字だけを送ります。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Text(startWithVoice ? "認識結果（編集できます）" : "記録内容")
                .font(.headline)
            TextEditor(text: $text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(7)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(ViewerView.border, lineWidth: 1))
                .frame(minHeight: 170)

            if let error = voiceInput.errorMessage, startWithVoice {
                Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(ViewerView.navy)
            }
            if let status {
                Label(statusLabel(status), systemImage: status.state == "saved" ? "checkmark.circle.fill" : status.state == "sending" ? "arrow.up.circle" : "exclamationmark.circle")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ViewerView.navy)   // 緑・オレンジは使わない。違いはアイコンと文で
                if let reason = status.reason { Text(reason).font(.caption).foregroundStyle(.secondary) }
            }

            HStack {
                Spacer()
                if status?.state == "saved" {
                    Button("完了") { dismiss() }.buttonStyle(.borderedProminent).tint(ViewerView.blue)
                } else {
                    if status?.state == "failed", let submission {
                        Button("同じ記録を再送") { link.retryFamilyNote(operationID: submission.operationID) }
                            .buttonStyle(.bordered)
                    }
                    Button("保存") { send() }
                        .buttonStyle(.borderedProminent).tint(ViewerView.blue)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.count > 20_000 ||
                            voiceInput.isCapturing || voiceInput.isWaitingForResult || status?.state == "sending")
                }
            }
        }
        .padding(22)
        .background(ViewerView.canvas)
        .onAppear { if startWithVoice { voiceInput.start() } }
        .onChange(of: voiceInput.sessions) { _, sessions in
            let transcript = sessions.compactMap(\.originalText).filter { !$0.isEmpty }.joined(separator: "\n")
            if !transcript.isEmpty, text == lastTranscript || text.isEmpty { text = transcript }
            if !transcript.isEmpty { lastTranscript = transcript }
        }
        .onDisappear { if voiceInput.isCapturing || voiceInput.isWaitingForResult { voiceInput.cancel() } }
    }

    private var voiceStatusText: String {
        switch voiceInput.phase {
        case .idle: "待機中"
        case .starting: "マイクを準備しています"
        case .recording: "聞き取り中"
        case .processing: "文字起こし中"
        case .ready: "確認して編集できます"
        case .failed: "音声入力を利用できません"
        case .cancelled: "音声入力を停止しました"
        }
    }

    private var audioLevelText: String {
        switch voiceInput.phase {
        case .recording: voiceInput.inputHasSignal ? "音量あり" : "音を待っています"
        case .starting: "マイク接続中"
        case .processing, .ready: "入力終了"
        case .idle, .failed, .cancelled: "マイク入力なし"
        }
    }

    private func statusLabel(_ status: ViewerEventStatus) -> String {
        switch status.state {
        case "sending": "iPhoneへ送信中"
        case "saved": "iPhoneの観察記録に保存しました"
        case "disconnected": "未接続のため未送信です。入力は保持しています"
        case "failed": "保存を確認できません。入力を保持しています"
        default: "送信結果は未確認です"
        }
    }

    private func send() {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        if let submission, submission.body == body {
            link.retryFamilyNote(operationID: submission.operationID)
            return
        }
        let isVoice = voiceInput.sessions.contains { $0.originalText?.isEmpty == false }
        // 認識の原文は送らない・未送信の一時保存にも入れない（この端末の「認識の原文を残す（検証用）」がオンのときだけ残す）
        let provenance = isVoice
            ? voiceInput.metadata(savedText: body, declaredInputter: target.subjectName)?
                .forStorage(keepOriginal: FamilyTranscriptPolicy.keepOriginal)
            : nil
        let next = LiveFamilyNoteSubmission(protocolVersion: LiveFamilyNoteSubmission.currentProtocolVersion,
            operationID: UUID().uuidString.lowercased(), subjectID: target.subjectID, sessionID: target.sessionID,
            capturedAtMs: link.currentCaptureClockMs(), body: body,
            inputMethod: isVoice ? "microphone_voice_note" : "text", voiceTranscription: provenance)
        submission = next
        _ = link.sendFamilyNote(next)
    }

    private func close() {
        if voiceInput.isCapturing || voiceInput.isWaitingForResult { voiceInput.cancel() }
        dismiss()
    }
}

/// いつもの範囲のメーター。横軸は z（−5〜+5）。±2 の間を薄い青灰の帯にし、今の値を点で置く
struct MeterTrack: View {
    let z: Double?
    let hasRange: Bool
    let outside: Bool          // いつもとの違いとして出ている（点をアンバーにする）

    static let zMax = 5.0

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height, mid = h / 2
            let x = { (z: Double) in CGFloat((min(max(z, -Self.zMax), Self.zMax) + Self.zMax) / (2 * Self.zMax)) * w }
            // 軸
            ctx.fill(Path(roundedRect: CGRect(x: 0, y: mid - h * 0.12, width: w, height: h * 0.24), cornerRadius: h * 0.12),
                     with: .color(.secondary.opacity(0.15)))
            if hasRange {
                ctx.fill(Path(roundedRect: CGRect(x: x(-2), y: mid - h * 0.36, width: x(2) - x(-2), height: h * 0.72),
                              cornerRadius: h * 0.2),
                         with: .color(ViewerView.usualBand))
                ctx.fill(Path(CGRect(x: x(0) - 0.75, y: mid - h * 0.36, width: 1.5, height: h * 0.72)),
                         with: .color(ViewerView.navy.opacity(0.25)))   // 普段の平均
            }
            if let z, hasRange {
                let r = h * 0.3
                let c = CGPoint(x: min(max(x(z), r + 1), w - r - 1), y: mid)
                let dot = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                ctx.fill(dot, with: .color(outside ? ViewerView.amber : ViewerView.navy))
                ctx.stroke(dot, with: .color(.white), lineWidth: 2)
                if abs(z) > Self.zMax {   // 目盛りの外：端に置き、外向きの印を付ける
                    let s: CGFloat = z > 0 ? 1 : -1, tip = c.x + s * (r + 7)
                    var p = Path()
                    p.move(to: CGPoint(x: tip, y: mid))
                    p.addLine(to: CGPoint(x: tip - s * 6, y: mid - 5))
                    p.addLine(to: CGPoint(x: tip - s * 6, y: mid + 5))
                    p.closeSubpath()
                    ctx.fill(p, with: .color(outside ? ViewerView.amber : ViewerView.navy))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

extension HeadState {
    /// 時間の流れの「顔の向き」の段の色。赤と赤・黄・緑の組み合わせは使わない
    var color: Color {
        switch self {
        case .front: ViewerView.usualBand                                            // 薄い青灰
        case .right: ViewerView.slate                                                // 青灰
        case .left: Color(red: 0xB8 / 255, green: 0xA0 / 255, blue: 0x7A / 255)      // 砂色
        case .hidden: Color(red: 0x7D / 255, green: 0x84 / 255, blue: 0x8C / 255)    // 灰
        case .oblique: Color(red: 0xC9 / 255, green: 0xC4 / 255, blue: 0xD9 / 255)   // 薄い藤色
        }
    }

    var legend: String {
        switch self {
        case .front: "正面"
        case .right: "右（\(FaceDirection.note)、35°超）"
        case .left: "左（\(FaceDirection.note)、35°超）"
        case .hidden: "見えない"
        case .oblique: "斜め（見えるようになったあと 15〜35°）"
        }
    }
}

/// 時間の流れ：上から 家族の印・場面・顔の向き・表情4段・目を閉じている・声2段。範囲の外に出ていた時間（目を閉じていた時間）を塗る。家族の印は縦線
struct TimelineChart: View {
    let bands: [Metric: [ViewerLink.Run<ViewerLink.Band>]]
    let eyes: [ViewerLink.Run<ViewerLink.Band>]
    let voice: [ViewerLink.Run<ViewerLink.Band>]   // 声が出たの段（above＝声が出た、usual＝出ていない、v1.7〜）
    let scenes: [ViewerLink.Run<String>]
    let heads: [ViewerLink.Run<HeadState>]
    let marks: [LiveEvent]
    let start: Double
    let end: Double
    let k: CGFloat

    static let fillOpacity = 0.7

    var body: some View {
        let rowH = 22 * k, gap = 4 * k, markH = 20 * k, axisH = 18 * k
        let labels = ["家族の印", "場面", "顔の向き"] + DiffTarget.all.map(\.label)
        let heights = [markH, rowH, rowH] + Array(repeating: rowH, count: DiffTarget.all.count)
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .trailing, spacing: gap) {
                ForEach(Array(labels.enumerated()), id: \.offset) { i, l in
                    HStack(spacing: 4) {
                        if i >= 3 { Circle().fill(Self.color(DiffTarget.all[i - 3])).frame(width: 8 * k, height: 8 * k) }
                        Text(l).font(.system(size: 13 * k)).lineLimit(1)
                    }
                    .frame(height: heights[i])
                }
            }
            .frame(width: 120 * k, alignment: .trailing)
            Canvas { ctx, size in draw(ctx, size: size, rowH: rowH, gap: gap, markH: markH, axisH: axisH) }
                .frame(height: heights.reduce(0, +) + gap * CGFloat(heights.count - 1) + axisH)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("時間の流れ")
    }

    static func color(_ d: DiffTarget) -> Color { d.color }

    /// 「比べていない・届いていない」の斜線（いつもの範囲の青灰と見分けやすくする）
    private func hatch(_ ctx: GraphicsContext, _ r: CGRect) {
        var c = ctx
        c.clip(to: Path(r))
        var p = Path()
        var x = r.minX - r.height
        while x < r.maxX {
            p.move(to: CGPoint(x: x, y: r.maxY))
            p.addLine(to: CGPoint(x: x + r.height, y: r.minY))
            x += 7 * k
        }
        c.stroke(p, with: .color(.secondary.opacity(0.3)), lineWidth: 1)
    }

    private func draw(_ ctx: GraphicsContext, size: CGSize, rowH: CGFloat, gap: CGFloat, markH: CGFloat, axisH: CGFloat) {
        let w = size.width, span = max(end - start, 1)
        let x = { (t: Double) in CGFloat((t - start) / span) * w }
        let sceneY = markH + gap
        let headY = sceneY + rowH + gap
        let rowY = { (i: Int) in headY + rowH + gap + CGFloat(i) * (rowH + gap) }
        let bottom = rowY(DiffTarget.all.count) - gap

        func rect(_ r: ViewerLink.Run<some Equatable>, y: CGFloat) -> CGRect? {
            guard r.end >= start, r.start <= end else { return nil }
            let x0 = max(x(r.start), 0), x1 = min(x(r.end), w)
            return CGRect(x: x0, y: y, width: max(x1 - x0, 1.5), height: rowH)   // 短い区間も見えるように
        }

        // 場面の段
        ctx.fill(Path(CGRect(x: 0, y: sceneY, width: w, height: rowH)), with: .color(.secondary.opacity(0.06)))
        for r in scenes {
            guard let rr = rect(r, y: sceneY) else { continue }
            ctx.fill(Path(roundedRect: rr, cornerRadius: 3), with: .color(ViewerView.navy.opacity(0.16)))
            if rr.width > 44 * k {
                var c = ctx
                c.clip(to: Path(rr))
                c.draw(Text(r.value).font(.system(size: 12 * k)).foregroundColor(ViewerView.navy),
                       at: CGPoint(x: rr.minX + 4, y: rr.midY), anchor: .leading)
            }
        }

        // 顔の向きの段：撮る側で0.5秒続いて決まった向き。届いていない・まだ決まっていない間は斜線
        ctx.fill(Path(CGRect(x: 0, y: headY, width: w, height: rowH)), with: .color(.secondary.opacity(0.08)))
        hatch(ctx, CGRect(x: 0, y: headY, width: w, height: rowH))
        for r in heads {
            guard let rr = rect(r, y: headY) else { continue }
            ctx.fill(Path(rr), with: .color(r.value.color))
            if rr.width > 36 * k, r.value != .oblique {
                var c = ctx
                c.clip(to: Path(rr))
                c.draw(Text(r.value.label).font(.system(size: 12 * k))
                        .foregroundColor(r.value == .front ? ViewerView.navy : .white),
                       at: CGPoint(x: rr.minX + 4, y: rr.midY), anchor: .leading)
            }
        }

        // 指標の段：下地は「比べていない・届いていない」の灰色。その上に、いつもの範囲・上・下を塗る
        // 目を閉じているの段は、閉じていた時間を墨紫、閉じていない時間をいつもの範囲と同じ薄い青灰で塗る
        for (i, d) in DiffTarget.all.enumerated() {
            let y = rowY(i)
            ctx.fill(Path(CGRect(x: 0, y: y, width: w, height: rowH)), with: .color(.secondary.opacity(0.08)))
            hatch(ctx, CGRect(x: 0, y: y, width: w, height: rowH))
            let runs: [ViewerLink.Run<ViewerLink.Band>]
            switch d {
            case .metric(let m): runs = bands[m] ?? []
            case .eyesClosed: runs = eyes
            case .voiceOn: runs = voice
            }
            let aboveColor = d.fill(above: true, amber: ViewerView.amber, slate: ViewerView.slate)
            for r in runs {
                guard let rr = rect(r, y: y) else { continue }
                switch r.value {
                case .usual: ctx.fill(Path(rr), with: .color(ViewerView.usualBand))
                case .above: ctx.fill(Path(rr), with: .color(aboveColor.opacity(Self.fillOpacity)))
                case .below: ctx.fill(Path(rr), with: .color(ViewerView.slate.opacity(Self.fillOpacity)))
                case .notCompared: break
                }
            }
        }

        // 目盛り（撮る側の時計の時刻）
        let step: Double = span <= 60 ? 15 : span <= 300 ? 60 : 180
        var t = (start / step).rounded(.up) * step
        while t <= end {
            let px = x(t)
            ctx.fill(Path(CGRect(x: px - 0.5, y: sceneY, width: 1, height: bottom - sceneY)), with: .color(.secondary.opacity(0.25)))
            let d = Date(timeIntervalSince1970: t)
            let label = span <= 60 ? ViewerView.time(d) : ViewerView.hm.string(from: d)
            if px > 24 * k, px < w - 40 * k {
                ctx.draw(Text(label).font(.system(size: 11 * k).monospacedDigit()).foregroundColor(.secondary),
                         at: CGPoint(x: px, y: bottom + 3), anchor: .top)
            }
            t += step
        }
        ctx.draw(Text("今").font(.system(size: 11 * k, weight: .semibold)).foregroundColor(.secondary),
                 at: CGPoint(x: w, y: bottom + 3), anchor: .topTrailing)

        // 家族の印：縦線と、上の段に名前と時刻
        for e in marks {
            let tt = Double(e.tMs) / 1000
            guard tt >= start, tt <= end else { continue }
            let px = x(tt)
            var line = Path()
            line.move(to: CGPoint(x: px, y: markH))
            line.addLine(to: CGPoint(x: px, y: bottom))
            ctx.stroke(line, with: .color(ViewerView.navy), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            let label = "\(e.value) \(ViewerView.hm.string(from: Date(timeIntervalSince1970: tt)))"
            ctx.draw(Text(label).font(.system(size: 12 * k, weight: .semibold)).foregroundColor(ViewerView.navy),
                     at: CGPoint(x: px, y: markH / 2), anchor: px > w - 80 * k ? .trailing : .leading)
        }
    }
}
