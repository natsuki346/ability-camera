import SwiftUI

/// 撮る側を開いたときの最初の画面「だれを記録しますか」（v1.11.1〜）。
/// 介助する人に要るのは「正しい人で、すぐ始められる」「映り方を始める前に確かめられる」だけなので、それ以外は置かない。
/// - 最初の選択画面では映像を出さず、カメラと顔の検出だけを確認する。顔取得テストでは共有プレビューを表示する
/// - 前回記録した人を大きなボタン1つで、画面の真ん中寄りに。押すと軽い触覚を返して記録を始める
/// - ほかの人（横に並べる）と「＋ 人を足す」は小さく。カメラ（広角・超広角・前面）もここで小さく選ぶ（記録中は変えない、v1.11.2〜）
/// カメラは記録を始めても止めずに、記録中の画面で使い続ける（同じ AVCaptureSession。記録中の画面は今まで通り映像を出す）
struct PersonStartView: View {
    private struct FaceScanTarget: Identifiable { let id: String }
    private struct CaregiverVoiceTarget: Identifiable { let id: String }
    @ObservedObject var model: AnalysisModel
    var openHistory: (() -> Void)? = nil
    var audioAnalyzer: AudioAnalyzer? = nil
    @ObservedObject private var store = PersonStore.shared
    @ObservedObject private var caregiverStore = CaregiverStore.shared
    @ObservedObject private var relationshipStore = CaregiverRelationshipStore.shared
    @State private var showSettings = false
    @State private var askName = false
    @State private var newName = ""
    @State private var askCaregiverName = false
    @State private var newCaregiverName = ""
    @State private var caregiverVoiceTarget: CaregiverVoiceTarget?
    @State private var deleteVoiceTarget: CaregiverVoiceTarget?
    @State private var started = 0          // 触覚を返すきっかけ
    @State private var recoveredNoteDrafts = FamilyNoteDraftStore.loadAll()
    @State private var selectedRecoveredDraft: FamilyNoteDraftEnvelope?
    @State private var faceScanTarget: FaceScanTarget?
    @AppStorage("cameraLens") private var cameraLens = CameraLens.wide.rawValue

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    topBar
                    Spacer(minLength: 12)
                    faceLine
                    if let review = model.sessionReview { sessionReviewCard(review) }
                    if !recoveredNoteDrafts.isEmpty { recoveredNoteDraftSection }
                    Text("だれを記録しますか")
                        .font(.title2.bold())
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(.isHeader)
                    if let last = lastPerson {
                        mainButton(last)
                        others
                    } else {
                        addButton(large: true)
                    }
                    caregiverSection
                    Spacer(minLength: 12)
                    lensPicker
                    Label("映像と音声は保存しません", systemImage: "lock")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
                .padding(.horizontal)
                .padding(.bottom, 12)
                .frame(minHeight: geo.size.height, alignment: .top)
            }
        }
        .background(Color(.systemBackground))
        .sensoryFeedback(.impact(weight: .light), trigger: started)
        .onAppear(perform: reloadRecoveredNoteDrafts)
        .sheet(isPresented: $showSettings) { SettingsView(link: model.link) }
        .sheet(item: $selectedRecoveredDraft) { envelope in
            let source = SessionStore.dir.appendingPathComponent(envelope.sourceFile)
            FamilyNoteEditorSheet(record: Self.recoveredRecord(envelope.record), sourceURL: source,
                                  audioAnalyzer: audioAnalyzer) { updated in
                FamilyNoteDraftStore.remove(id: updated.id)
                reloadRecoveredNoteDrafts()
                model.familyRecordWasSaved(updated)
            }
        }
        .sheet(item: $faceScanTarget) { target in
            FaceRegistrationView(model: model, store: store, personID: target.id) {
                faceScanTarget = nil
                start(target.id)
            }
            .presentationDetents([.large])
        }
        .sheet(item: $caregiverVoiceTarget) { target in
            CaregiverVoiceEnrollmentSheet(model: model, store: caregiverStore, caregiverID: target.id)
                .presentationDetents([.medium, .large])
        }
        .alert("人を足す", isPresented: $askName) {
            TextField("名前（例 姉）", text: $newName)
            Button("追加して顔スキャンへ") {
                let n = newName.trimmingCharacters(in: .whitespaces)
                newName = ""
                guard !n.isEmpty else { return }
                let person = store.add(name: n)
                faceScanTarget = FaceScanTarget(id: person.id)
            }
            Button("やめる", role: .cancel) { newName = "" }
        } message: {
            Text("名前はこの端末の中にだけ保存します（記録のファイルには書きません）")
        }
        .alert("記録者・介助者を追加", isPresented: $askCaregiverName) {
            TextField("名前（例 母）", text: $newCaregiverName)
            Button("追加") {
                let name = newCaregiverName.trimmingCharacters(in: .whitespacesAndNewlines)
                newCaregiverName = ""
                guard !name.isEmpty else { return }
                _ = caregiverStore.add(name: name)
            }
            Button("キャンセル", role: .cancel) { newCaregiverName = "" }
        } message: {
            Text("記録者は本人とは別に管理します。顔の登録は必要ありません")
        }
        .confirmationDialog("登録した声の特徴を削除しますか？", isPresented: Binding(
            get: { deleteVoiceTarget != nil }, set: { if !$0 { deleteVoiceTarget = nil } }), titleVisibility: .visible) {
            Button("声の登録を削除", role: .destructive) {
                if let id = deleteVoiceTarget?.id { caregiverStore.clearVoice(id) }
                deleteVoiceTarget = nil
            }
            Button("キャンセル", role: .cancel) { deleteVoiceTarget = nil }
        } message: {
            Text("登録済みの声特徴をこの端末から削除します。登録・テスト履歴は残ります")
        }
    }

    /// 前回記録した人（いなければ、いちばん上の人）
    private var lastPerson: Person? { store.chooseOrder.first }

    private var caregiverSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("記録者・介助者").font(.title3.bold()).foregroundStyle(ContentView.navy)
                Spacer()
                Button { askCaregiverName = true } label: { Label("追加", systemImage: "plus") }
                    .buttonStyle(.bordered)
            }
            if let error = caregiverStore.persistenceError {
                Label("記録者データを保存できませんでした：\(error)", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(ContentView.navy)
                Button("保存を再試行") { caregiverStore.retrySave() }.buttonStyle(.bordered)
            }
            if let error = relationshipStore.persistenceError {
                Label("本人との関係を保存できませんでした：\(error)", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(ContentView.navy)
                Button("関係の保存を再試行") { relationshipStore.retrySave() }.buttonStyle(.bordered)
            }
            if caregiverStore.caregivers.isEmpty {
                Text("記録者を追加できます。声の登録は任意で、登録しなくても観察を開始できます")
                    .font(.callout).foregroundStyle(ContentView.navy.opacity(0.8))
            } else {
                ForEach(caregiverStore.caregivers) { caregiver in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(caregiver.name).font(.headline).foregroundStyle(ContentView.navy)
                            Spacer()
                            Text(caregiver.voiceStatus).font(.caption).foregroundStyle(.secondary)
                        }
                        if store.people.isEmpty {
                            Text("本人との関係設定は話者識別に影響しません")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Menu("関係する本人（任意）") {
                                ForEach(store.people) { person in
                                    Button {
                                        relationshipStore.setLinked(subjectID: person.id, caregiverID: caregiver.id,
                                            linked: !relationshipStore.isLinked(subjectID: person.id, caregiverID: caregiver.id))
                                    } label: {
                                        if relationshipStore.isLinked(subjectID: person.id, caregiverID: caregiver.id) {
                                            Label(person.displayName, systemImage: "checkmark")
                                        } else { Text(person.displayName) }
                                    }
                                }
                            }
                            .font(.caption)
                            Text("関係設定は話者識別の条件ではありません")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 8) {
                            Button(caregiver.speaker?.model == SpeakerCriteria.model ? "声を再登録" : "声を登録") {
                                caregiverVoiceTarget = CaregiverVoiceTarget(id: caregiver.id)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(ContentView.navy)
                            if caregiver.speaker?.model == SpeakerCriteria.model {
                                Button("別の声でテスト") { caregiverVoiceTarget = CaregiverVoiceTarget(id: caregiver.id) }
                                    .buttonStyle(.bordered)
                            }
                            if caregiver.speaker?.model == SpeakerCriteria.model || caregiver.speakerPartial?.model == SpeakerCriteria.model {
                                Menu {
                                    Button("声の登録を削除", role: .destructive) { deleteVoiceTarget = CaregiverVoiceTarget(id: caregiver.id) }
                                } label: { Image(systemName: "ellipsis.circle").padding(6) }
                                .accessibilityLabel("\(caregiver.name)の声の操作")
                            }
                        }
                        if let latest = caregiver.voiceTests.last {
                            let candidateName = latest.candidateID.flatMap { id in
                                caregiverStore.caregivers.first(where: { $0.id == id })?.name
                                    ?? store.people.first(where: { $0.id == id })?.displayName
                            } ?? "不明"
                            Text("別サンプル：\(Self.voiceTestLabel(latest.outcome))・候補 \(candidateName)・精度未検証")
                                .font(.caption).foregroundStyle(ContentView.navy.opacity(0.85))
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ContentView.paleSlate.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    private static func voiceTestLabel(_ outcome: CaregiverVoiceTestOutcome) -> String {
        switch outcome {
        case .match: "一致候補"
        case .differentCandidate: "別候補"
        case .undecided: "判定保留"
        }
    }

    /// 右上の設定だけ
    private var topBar: some View {
        HStack {
            Spacer()
            Button { showSettings = true } label: {
                Image(systemName: "gearshape")
                    .font(.title3)
                    .frame(minWidth: 44, minHeight: 44)
            }
            .foregroundStyle(Palette.progress)
            .accessibilityLabel("設定")
        }
    }

    /// カメラ（広角・超広角・前面）：記録を始める前にだけ選ぶ（v1.11.2〜。記録中は設定でも変えない）
    private var lensPicker: some View {
        Menu {
            Picker("カメラ", selection: $cameraLens) {
                ForEach(CameraLens.allCases) { l in
                    Text(l.available ? l.label : "\(l.label)（この端末にはありません）").tag(l.rawValue)
                }
            }
        } label: {
            Label("カメラ：\((CameraLens(rawValue: cameraLens) ?? .wide).label)", systemImage: "camera")
                .font(.footnote)
                .frame(minHeight: 44)
        }
        .foregroundStyle(Palette.progress)
        .frame(maxWidth: .infinity)
        .accessibilityLabel("カメラ：\((CameraLens(rawValue: cameraLens) ?? .wide).label)。変える")
    }

    @ViewBuilder private var faceLine: some View {
        if let note = model.startNote {
            Label(note, systemImage: "info.circle")
                .font(.callout).foregroundStyle(Palette.progress)
        } else if let found = model.previewFace {
            Label(found ? "顔が映っています" : "顔が映っていません", systemImage: found ? "face.smiling" : "face.dashed")
                .font(.headline.weight(found ? .regular : .semibold))
                .foregroundStyle(found ? Palette.face : Palette.progress)
                .animation(.easeInOut(duration: 0.2), value: found)
        } else {
            Label("カメラを準備しています", systemImage: "hourglass")
                .font(.headline.weight(.regular)).foregroundStyle(.secondary)
        }
    }

    private func sessionReviewCard(_ review: SessionReviewOutcome) -> some View {
        let summary = review.summary
        return VStack(alignment: .leading, spacing: 5) {
            Text("今回の記録結果").font(.headline).foregroundStyle(ContentView.navy)
            Text("終了状態：\(SessionEndLabel.text(summary))")
                .font(.callout.weight(.medium)).foregroundStyle(ContentView.navy)
            if summary.frames > 0 {
                Text("顔の解析フレーム：\(summary.frames)件・顔を検出した時間：\(ContentView.duration(summary.faceS))")
                    .font(.callout).foregroundStyle(ContentView.navy)
            } else {
                Text("顔の解析データ：記録内で確認できません")
                    .font(.callout).foregroundStyle(ContentView.navy)
            }
            Text(review.audioRows > 0
                 ? "音量記録：\(review.audioRows)行・話者判定：\(review.speakerRows)区間"
                 : (review.hadMicrophoneInput ? "音量記録：保存行を確認できません" : "音量記録：マイク入力を取得できませんでした"))
                .font(.callout).foregroundStyle(ContentView.navy)
            let notesText = review.familyNotes.map { "\($0)" } ?? "確認できません"
            Text("保存した家族の記録：印 \(summary.marks)件・場面 \(summary.scenes)件・気づき \(notesText)件")
                .font(.callout).foregroundStyle(ContentView.navy)
            if let unconfirmed = review.unconfirmedFamilyRecords, unconfirmed > 0 {
                Text("内容未確認：\(unconfirmed)件").font(.caption).foregroundStyle(ContentView.navy)
            }
            if let unknown = review.unknownFamilyReviewRecords, unknown > 0 {
                Text("確認状況不明：\(unknown)件").font(.caption).foregroundStyle(ContentView.navy)
            }
            if !review.summarySaved {
                Text("記録一覧の要約を保存できませんでした：\(review.summarySaveError ?? "理由不明")")
                    .font(.caption).foregroundStyle(ContentView.navy)
            }
            if review.pendingManualWrites > 0 {
                Text("家族の印・場面の保存確認が未完了です").font(.caption).foregroundStyle(ContentView.navy)
                if let message = model.manualSaveMessage, message.isFailure {
                    Text(message.text).font(.caption).foregroundStyle(ContentView.navy)
                }
                Button("保存を再試行") { model.retryManualSave() }.buttonStyle(.bordered)
            }
            if let openHistory { Button("この記録を開く", action: openHistory).buttonStyle(.bordered) }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ContentView.paleSlate.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(ContentView.navy.opacity(0.2), lineWidth: 1))
    }

    private var recoveredNoteDraftSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("中断した未保存メモ", systemImage: "exclamationmark.bubble")
                .font(.headline).foregroundStyle(ContentView.navy)
            ForEach(recoveredNoteDrafts) { envelope in
                let sourceURL = SessionStore.dir.appendingPathComponent(envelope.sourceFile)
                let sourceExists = FileManager.default.fileExists(atPath: sourceURL.path)
                let previewText = envelope.record.prompt.flatMap { $0.isEmpty ? nil : $0 } ?? "音声入力の途中結果"
                let eventTime = envelope.record.eventAtMs.map { ViewerView.time(ms: $0) } ?? "不明"
                Button { selectedRecoveredDraft = envelope } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(previewText)
                            .font(.callout.weight(.medium)).foregroundStyle(ContentView.navy)
                            .lineLimit(2).multilineTextAlignment(.leading)
                        Text("未保存・出来事時刻 \(eventTime)・記録ID \(envelope.record.observationReference?.recordingId ?? "不明")")
                            .font(.caption).foregroundStyle(ContentView.navy.opacity(0.75))
                        if !sourceExists { Text("元の記録ファイルを確認できません").font(.caption).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(ContentView.navy.opacity(0.2), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(!sourceExists)
            }
        }
        .padding(10)
        .background(ContentView.paleSlate.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }

    private func reloadRecoveredNoteDrafts() {
        recoveredNoteDrafts = FamilyNoteDraftStore.loadAll()
    }

    private static func recoveredRecord(_ input: FamilyRecord) -> FamilyRecord {
        var record = input
        guard let transcription = record.voiceTranscription else { return record }
        record.voiceTranscription = transcription.markingUnfinishedSessionsInterrupted()
        return record
    }

    /// 前回記録した人：大きなボタン1つ
    private func mainButton(_ p: Person) -> some View {
        Button { start(p.id) } label: {
            VStack(spacing: 4) {
                Text(p.displayName)
                    .font(.largeTitle.bold())
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .multilineTextAlignment(.center)
                Text("押すと記録を始めます")
                    .font(.subheadline)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 112)
            .padding(.vertical, 8)
            .background(ContentView.navy, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu { Button("顔の取得テスト") { showFaceScan(for: p.id) } }
        .accessibilityLabel("\(p.displayName)。記録を始める")
    }

    /// ほかの人（横に並べる）と「＋ 人を足す」
    private var others: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.chooseOrder.dropFirst()) { p in
                    Button { start(p.id) } label: {
                        Text(p.displayName)
                            .font(.body)
                            .lineLimit(1)
                            .padding(.horizontal, 16)
                            .frame(minWidth: 44, minHeight: 44)
                            .foregroundStyle(Palette.face)
                            .background(Color(.secondarySystemBackground), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .contextMenu { Button("顔の取得テスト") { showFaceScan(for: p.id) } }
                    .accessibilityLabel("\(p.displayName)。記録を始める")
                }
                addButton(large: false)
            }
        }
    }

    private func addButton(large: Bool) -> some View {
        Button { askName = true } label: {
            Label("人を足す", systemImage: "plus")
                .font(large ? .title2.bold() : .body)
                .padding(.horizontal, 16)
                .frame(maxWidth: large ? .infinity : nil, minHeight: large ? 112 : 44)
                .foregroundStyle(large ? Color.white : Palette.face)
                .background(large ? AnyShapeStyle(ContentView.navy) : AnyShapeStyle(Color(.secondarySystemBackground)),
                            in: RoundedRectangle(cornerRadius: large ? 20 : 22, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("人を足す")
    }

    private func start(_ id: String) {
        started += 1
        #if DEBUG
        if AnalysisModel.uiPreviewStart { return }
        #endif
        _ = store.choose(id)   // 記録していないので、そのまま始まる
    }

    private func showFaceScan(for id: String) { faceScanTarget = FaceScanTarget(id: id) }
}

private struct CaregiverVoiceEnrollmentSheet: View {
    @ObservedObject var model: AnalysisModel
    @ObservedObject var store: CaregiverStore
    let caregiverID: String
    @Environment(\.dismiss) private var dismiss
    @State private var consentBy = ""

    private var caregiver: CaregiverProfile? { store.caregivers.first { $0.id == caregiverID } }
    private var captureStatus: CaregiverVoiceCaptureStatus? {
        guard model.caregiverVoiceCaptureStatus?.caregiverID == caregiverID else { return nil }
        return model.caregiverVoiceCaptureStatus
    }
    private var capturing: Bool {
        captureStatus?.phase == .preparing || captureStatus?.phase == .registering || captureStatus?.phase == .testing
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(caregiver?.name ?? "記録者").font(.title2.bold()).foregroundStyle(ContentView.navy)
                    Text("声の登録は任意です。特徴量はこの端末内に保護して保存し、原音声は保存しません。声の候補は本人確認や認証には使いません。")
                        .font(.callout).foregroundStyle(ContentView.navy)
                    if let latestAttempt = caregiver?.voiceRegistrationAttempts.last {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("前回の登録：\(Self.attemptLabel(latestAttempt.outcome))・有効発声 \(String(format: "%.1f", latestAttempt.validS))秒")
                            Text("\(Date(timeIntervalSince1970: Double(latestAttempt.startedAtMs) / 1000).formatted(date: .abbreviated, time: .shortened))・解析 \(latestAttempt.model) / \(latestAttempt.method)")
                            if let reason = latestAttempt.failureReason { Text("理由：\(reason)") }
                        }
                        .font(.caption).foregroundStyle(ContentView.navy.opacity(0.85))
                    }
                    if let enrollment = caregiver?.speaker {
                        Text("現在の声特徴：登録 \(Date(timeIntervalSince1970: Double(enrollment.savedMs) / 1000).formatted(date: .abbreviated, time: .shortened))・\(enrollment.validS, specifier: "%.1f")秒")
                            .font(.caption).foregroundStyle(ContentView.navy)
                    }
                    TextField("同意した人の名前", text: $consentBy)
                        .textFieldStyle(.roundedBorder)
                        .disabled(capturing)
                    if let status = captureStatus {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(status.message).font(.callout.weight(.medium)).foregroundStyle(ContentView.navy)
                            if status.phase == .registering {
                                ProgressView(value: min(status.validS, SpeakerCriteria.enrollTargetS), total: SpeakerCriteria.enrollTargetS)
                                Text("有効な発声 \(Int(status.validS.rounded(.down))) / \(Int(SpeakerCriteria.enrollTargetS)) 秒")
                                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            } else if status.phase == .testing {
                                Text("別サンプルの有効な発声：\(String(format: "%.1f", status.validS))秒")
                                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(ContentView.paleSlate.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
                    }
                    if capturing {
                        Button("取得を中止") { model.stopCaregiverVoiceCapture(cancelled: true) }
                            .buttonStyle(.bordered)
                    } else {
                        Button("声を登録・再登録") {
                            Task { await model.startCaregiverVoiceRegistration(caregiverID, consentBy: consentBy) }
                        }
                        .buttonStyle(.borderedProminent).tint(ContentView.navy)
                        .disabled(consentBy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if caregiver?.speaker?.model == SpeakerCriteria.model {
                            Button("登録と別の声で識別テスト") {
                                Task { await model.startCaregiverVoiceIdentificationTest(caregiverID) }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    Text("識別テストは別の発声サンプルを端末内で照合します。結果は候補出力の試行記録であり、識別精度を保証しません。短い声・未登録の声・判定材料不足は不明になります。")
                        .font(.footnote).foregroundStyle(ContentView.navy.opacity(0.8))
                    if let latest = caregiver?.voiceTests.last {
                        let candidateName = latest.candidateID.flatMap { id in
                            store.caregivers.first(where: { $0.id == id })?.name
                                ?? PersonStore.shared.people.first(where: { $0.id == id })?.displayName
                        } ?? "不明"
                        Text("前回の別サンプル：\(Self.resultLabel(latest.outcome))・候補 \(candidateName)・\(Date(timeIntervalSince1970: Double(latest.testedAtMs) / 1000).formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(ContentView.navy)
                    }
                    if let error = store.persistenceError {
                        Text("端末内保存に失敗しました：\(error)").font(.caption).foregroundStyle(ContentView.navy)
                        Button("保存を再試行") { store.retrySave() }.buttonStyle(.bordered)
                    }
                }
                .padding(18)
            }
            .background(Color.white)
            .navigationTitle("声の登録")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }.disabled(capturing)
                }
            }
        }
        .interactiveDismissDisabled(capturing)
    }

    private static func resultLabel(_ outcome: CaregiverVoiceTestOutcome) -> String {
        switch outcome {
        case .match: "一致候補"
        case .differentCandidate: "別候補"
        case .undecided: "判定保留・不明"
        }
    }

    private static func attemptLabel(_ outcome: CaregiverVoiceAttemptOutcome) -> String {
        switch outcome {
        case .collecting: "取得中"
        case .succeeded: "完了"
        case .failed: "失敗"
        case .interrupted: "中断"
        case .cancelled: "中止"
        }
    }
}

private struct FaceRegistrationView: View {
    @ObservedObject var model: AnalysisModel
    @ObservedObject var store: PersonStore
    let personID: String
    let continueToObservation: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var startError: String?

    private var person: Person? { store.people.first { $0.id == personID } }
    private var isScanning: Bool { model.faceRegistrationPersonID == personID && model.faceRegistrationResult == nil }
    private var result: FaceRegistrationScan? {
        model.faceRegistrationPersonID == personID ? model.faceRegistrationResult : nil
    }
    private var cameraSelection: Binding<String> {
        Binding(
            get: { model.lensInUse == .front ? "front" : "back" },
            set: { model.selectFaceRegistrationCamera($0 == "front" ? .front : .wide) }
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(person?.displayName ?? "対象者")
                        .font(.title2.bold()).foregroundStyle(ContentView.navy)

                    Group {
                        if let baseline = person?.defaultFaceBaseline, baseline.isCompatible {
                            Text("デフォルト顔基準線：登録済み（ID \(baseline.id.prefix(8))）。再スキャンが完了するまでは現在の基準線を使います")
                        } else if person?.defaultFaceBaseline != nil {
                            Text("デフォルト顔基準線：互換性を確認できません。再スキャンして登録してください")
                        } else {
                            Text("デフォルト顔基準線：未登録。この人の初期顔スキャンを完了すると登録されます")
                        }
                    }
                    .font(.callout.weight(.medium))
                    .foregroundStyle(person?.defaultFaceBaseline?.isCompatible == true ? ContentView.navy : .orange)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ContentView.paleSlate.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))

                    ZStack {
                        if model.cameraActive {
                            CameraPreview(camera: model.camera, fill: true, lens: model.lensInUse,
                                          mirrorHorizontally: model.lensInUse == .front || model.camera.analysisMirrored)
                        } else {
                            Color.black.overlay(Text("カメラ停止中").foregroundStyle(.white))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 230)
                    .background(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(alignment: .bottomLeading) {
                        Label(faceStatus, systemImage: faceStatusSymbol)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(.black.opacity(0.68), in: Capsule())
                            .padding(10)
                    }
                    .accessibilityLabel("リアルタイムカメラプレビュー。\(faceStatus)")

                    Picker("カメラ", selection: cameraSelection) {
                        Text("内カメラ").tag("front")
                        Text("外カメラ").tag("back")
                    }
                    .pickerStyle(.segmented)
                    .disabled(!model.cameraActive)

                    Text("30秒の初期顔スキャンです。表情特徴量を集計してデフォルト基準線を登録します。本人確認には使わず、映像や顔の点は保存しません。")
                        .font(.footnote).foregroundStyle(ContentView.navy)

                    if let progress = model.faceRegistrationProgress, model.faceRegistrationPersonID == personID {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(isScanning ? "スキャン中：\(Int(progress.elapsedS.rounded())) / 30秒" : "計測：\(Int(progress.elapsedS.rounded()))秒")
                                .font(.headline).foregroundStyle(ContentView.navy).monospacedDigit()
                            ProgressView(value: min(progress.elapsedS, 30), total: 30)
                            Text("解析結果 \(progress.analyzedFrames)件・顔検出 \(progress.faceDetectedFrames)件・検出率 \(Self.rate(progress.detectionRatio))")
                                .font(.callout).foregroundStyle(ContentView.navy).monospacedDigit()
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(ContentView.paleSlate.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
                    } else if let latest = person?.faceScans.last {
                        Text("前回：\(Self.outcome(latest.outcome))・\(Int(latest.durationS.rounded()))秒・検出率 \(Self.rate(latest.detectionRatio))・解析 \(latest.analyzedFrames)件")
                            .font(.callout).foregroundStyle(ContentView.navy)
                    } else {
                        Text("顔スキャン未実施").font(.callout).foregroundStyle(.secondary)
                    }

                    if let result {
                        Text("結果：\(Self.outcome(result.outcome))・カメラ \(CameraLens(rawValue: result.camera)?.shortLabel ?? result.camera)")
                            .font(.callout.weight(.semibold)).foregroundStyle(ContentView.navy)
                        if let message = model.faceRegistrationSaveMessage {
                            Text(message).font(.callout).foregroundStyle(
                                message.hasPrefix("保存できません") || message.contains("登録が完了しません") ? .red : ContentView.navy)
                            if message.hasPrefix("保存できません") || message.contains("保存できませんでした") {
                                Button("保存を再試行") { model.retryFaceRegistrationSave() }.buttonStyle(.bordered)
                            }
                        }
                        Button("もう一度スキャン") { beginScan() }.buttonStyle(.bordered)
                    } else if !isScanning {
                        Button("30秒スキャンを開始") { beginScan() }
                            .buttonStyle(.borderedProminent)
                            .disabled(!model.camera.session.isRunning)
                    } else {
                        Button("スキャンを中止") { model.finishFaceRegistrationScan(outcome: .cancelled) }
                            .buttonStyle(.bordered)
                    }

                    if let startError { Text(startError).font(.callout).foregroundStyle(.red) }
                    Button(observationButtonTitle,
                           action: proceed)
                        .buttonStyle(.borderedProminent)
                        .tint(ContentView.navy)
                        .frame(maxWidth: .infinity)
                        .disabled(model.faceRegistrationSaveMessage == "保存中")
                }
                .padding(20)
            }
            .background(Color.white)
            .navigationTitle("顔の取得テスト")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } } }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                if model.faceRegistrationPersonID == personID,
                   model.faceRegistrationProgress != nil,
                   model.faceRegistrationResult == nil {
                    model.refreshFaceRegistrationScan()
                }
            }
        }
        .onDisappear {
            if isScanning { model.finishFaceRegistrationScan(outcome: .cancelled) }
        }
    }

    private var faceStatus: String {
        if model.cameraInterruptionReason != nil { return "取得中断" }
        guard model.cameraActive else { return "カメラ停止中" }
        guard model.camera.session.isRunning else { return "カメラ準備中" }
        guard let found = model.previewFace else { return "顔検出を確認中" }
        return found ? "顔を検出中" : "顔未検出"
    }

    private var observationButtonTitle: String {
        if isScanning { return "スキャンを中止して基準線なしで観察" }
        if model.faceRegistrationSaveMessage == "保存中" { return "基準線を保存中…" }
        if result == nil, person?.defaultFaceBaseline?.isCompatible != true {
            return "スキャンを省略して基準線なしで観察"
        }
        return "この人で観察を始める"
    }

    private var faceStatusSymbol: String {
        switch faceStatus {
        case "顔を検出中": "face.smiling"
        case "顔未検出": "face.dashed"
        case "取得中断", "カメラ停止中": "video.slash"
        default: "viewfinder"
        }
    }

    private func beginScan() {
        startError = nil
        guard model.startFaceRegistrationScan(for: personID) else {
            startError = "カメラの準備中か利用できません。少し待って再試行するか、スキャンせず観察を始めてください。"
            return
        }
    }

    private func proceed() {
        if isScanning { model.finishFaceRegistrationScan(outcome: .cancelled) }
        continueToObservation()
    }

    private static func rate(_ ratio: Double?) -> String {
        ratio.map { "\(Int(($0 * 100).rounded()))%（解析結果内）" } ?? "算出できません（解析結果なし）"
    }

    private static func outcome(_ outcome: FaceRegistrationScan.Outcome) -> String {
        switch outcome {
        case .completed: "30秒計測完了"
        case .incomplete: "未完了"
        case .interrupted: "取得中断"
        case .cancelled: "中止"
        }
    }
}
