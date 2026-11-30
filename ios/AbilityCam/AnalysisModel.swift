import AVFoundation
import QuartzCore
import SwiftUI
import UIKit

enum CareScene: String, CaseIterable, Identifiable {
    case meal = "食事", posture = "姿勢を変える", bath = "入浴・着替え", visitor = "人が来た", other = "その他"
    var id: String { rawValue }
}


/// どちらの普段で比べているか（v1.2〜）
enum BaselineSource: String { case today, saved }

struct ManualSaveMessage: Equatable {
    let text: String
    let isFailure: Bool
    var eventKind: String? = nil
}

private struct PendingXiaoFrame: Sendable {
    let jpeg: Data
    let analyzer: FaceAnalyzer
    let trace: FaceAnalyzer.SourceTrace
    let batchSkipped: Int
    var pendingReplaced: Int
    let enqueuedAtUptime: Double
}

private struct PendingManualSave {
    let operationID: String
    let event: EventRecord
    let successText: String
    let outgoing: LiveEvent?
    let sourceURL: URL
    let recordingId: String
    let remoteViewerID: String?
}

private struct ActiveCaregiverVoiceCapture {
    enum Kind: Equatable { case registration, identificationTest }
    let token: UUID
    let caregiverID: String
    let kind: Kind
    let startedAtMs: Int64
    let startingValidS: Double
    var attemptID: String?
    var testID: String?
    var partial: SpeakerEnrollPartial?
    var validS: Double = 0
    var lastSavedSecond = -1
}

private struct PendingCaregiverVoicePreparation {
    let token: UUID
    let caregiverID: String
    let kind: ActiveCaregiverVoiceCapture.Kind
    let attemptID: String?
    let testID: String?
}

@MainActor
final class AnalysisModel: ObservableObject {
    @Published var running = false           // セッションの記録中（ファイルが開いている。裏に回って5秒以内も含む）
    @Published var cameraActive = false
    @Published private(set) var cameraInterruptionReason: String?
    @Published var sessionStartedAt: Date?   // 画面の上の経過時間
    @Published var sessions: [SessionSummary] = []   // これまでの記録（新しい順）
    @Published var status = "記録の準備中…"
    @Published var faceRatio: Double?
    @Published var fps: Double?
    @Published var procMs: Double?
    @Published var latMs: Double?
    private(set) var latestAnalysisAt: Date?
    @Published var rmsDb: Float?
    @Published private(set) var eyeOpenLeftNow: Double?
    @Published private(set) var eyeOpenRightNow: Double?
    @Published private(set) var eyeBlinkLeftNow: Double?
    @Published private(set) var eyeBlinkRightNow: Double?
    @Published private(set) var audioLevelHistory = AudioLevelHistory()
    @Published private(set) var speakerCandidateIntervals: [SpeakerCandidateInterval] = []
    @Published private(set) var latestFaceMeasurementAt: CFTimeInterval?
    @Published private(set) var f0MeasurementAt: CFTimeInterval?
    @Published private(set) var audioInputAvailable = false
    @Published private(set) var xiaoInputStatus = ""
    @Published private(set) var xiaoPreviewImage: UIImage?
    @Published private(set) var xiaoModeActive = false
    @Published var f0Hz: Float?
    @Published var meterZ: [Metric: Double] = [:]          // 「いま」の小さいメーター：指標ごとの今の z
    @Published var diffMetrics: [Metric: Bool] = [:]       // 違いとして出ている指標（値は「上」か）
    @Published var baselineStats: [Metric: DiffEngine.Stat]?   // 今の普段（いつもの範囲を描く。下限をかけた標準偏差）
    let graph = GraphStore()                                 // 「グラフ」のページ（メモリだけ、直近5分）
    private var lastGraphHost: CFTimeInterval = 0

    @Published var baselineSec: Int?          // 今日の普段を記録中の経過秒（記録中でなければ nil）
    @Published var baselineReady = false      // 今日の普段を記録し終えた
    @Published var comparing: BaselineSource? // いつもとの違いを比べている普段（nil：まだ比べていない）
    @Published var savedFromMs: Int64?        // 保存した普段で比べているとき、その普段を保存した日時
    @Published private(set) var savedBaselineCamera: String?
    @Published private(set) var savedBaselineUsesOtherCamera = false
    @Published var askResave = false          // 「この普段で保存し直しますか？」を聞く（画面に出して取った今日の普段を、取り終えたとき）
    @Published var maxFaces = 2               // 一度に探す顔の数（解析コマ/秒が落ちたら1）
    @Published var analyzedRatio: Double?     // 直近10秒で、カメラから解析に渡したコマのうち解析できた割合
    @Published var baselineTarget = AnalysisModel.selectedBaselineSeconds   // 今の普段の長さ（数えた時間の目標）
    @Published var baselineWait: String?      // 普段を数えていない理由（数えている間は nil）
    @Published var baselineEyesClosedLong = false   // 普段の間に目を閉じていた時間が、数えた時間の2割を超えた（v1.4〜）
    @Published var voiceSec: Int?             // 声の普段を集めている：本人の声の秒数（画面に出すときだけ。v1.6〜）
    @Published var otherVoice = false         // 本人以外の声（と言えない声）だけが入っている（直近1秒）
    @Published var selfVoiceNow = false       // 本人の声が入っている（直近1秒に voice_self が true、本人以外の声だけではない。「いま」の映像の上の「声：本人」、v1.11.3〜。表示だけ）
    @Published var otherVoiceBySpeaker = false   // 「本人以外の声」を声紋で決めている（選んでいる人の声の登録があるとき、v1.10.5〜）
    @Published var speakerLast: (score: Double, other: Double?, windowMs: Int)?   // 「数字」：選んでいる人との直近の似ている度合い・ほかに登録した人のいちばん高い似ている度合い（v1.11〜）・使った声の長さ（v1.10.5〜）
    @Published var voiceRetaking = false      // 声の普段だけを取り直している（v1.9.3〜：この間は声の高さの範囲を使わず、口の動きだけで本人の声を数える）
    @Published var voiceSpreadWide = false    // 比べている保存した声の普段の声の高さのばらつきが大きい（v1.9.1〜、取り直せます）
    @Published var speakerEnrollNote: String?  // 撮る側の「いま」：声の登録の進み具合・登録した（v1.10.1〜）
    @Published private(set) var caregiverVoiceCaptureStatus: CaregiverVoiceCaptureStatus?
    @Published var voiceWait: String?         // 声の普段の進み具合が3秒増えていない理由（v1.6.2〜、VoiceWaitTracker）
    @Published var pitchRatio: Double?        // 「数字」：声の高さが取れた割合（直近10秒、声が出ていたときのうち。v1.6.2〜）
    @Published var insufficient: [Metric] = []  // データ不足で比べない指標
    @Published var differences: [String] = []
    @Published var diffTargets: [DiffTarget] = []    // differences と同じ順の種類（文字の印の色、v1.10.5〜）
    @Published var diffItems: [DiffItem] = []        // differences と同じ順の種類・向き・続いている秒数（「いま」の状態のカード、v1.14〜）
    @Published private(set) var recentEndedChanges: [DiffSegment] = []
    @Published var faceReadable = true
    @Published var scene: CareScene?
    @Published var markMessage: String?
    @Published var familyNoteMessage: String?
    @Published private(set) var savedMarkCount = 0
    @Published private(set) var savedSceneCount = 0
    @Published private(set) var savedFamilyNoteCount = 0
    @Published private(set) var unconfirmedFamilyNoteCount = 0
    @Published private(set) var unknownFamilyReviewCount = 0
    @Published var manualSaveMessage: ManualSaveMessage?
    @Published private(set) var sceneSaveMessage: ManualSaveMessage?
    @Published private(set) var sessionReview: SessionReviewOutcome?
    @Published private(set) var currentRecordingId: String?
    @Published var meshEnabled = true
    @Published var mesh: FaceMesh?           // 顔が読めないときは nil（古い網目を残さない）
    @Published var faceShape: [String: Double]?   // 顔の絵用に約0.2秒でならした値。読めないときは nil
    @Published var meshLagMs: Double?        // 撮影→網目を出すまで（解析の遅れ＋画面の間引き）
    @Published var lensInUse: CameraLens?    // 今使っているカメラ（設定で超広角を選んでも、無い端末では広角）
    @Published private(set) var defaultBaselineID: String?
    /// 家族の印を押したあとに数秒出す「詳しく（任意）」（v1.13〜。快・不快のときだけ）
    @Published var markDetailPrompt: (tMs: Int64, mark: Mark, options: [String])?
    static let markDetailSeconds = 10.0   // v1.14〜 10秒（v1.13 は 6秒）。押したら消える
    private var markCombos: [Int64: (combo: String?, value: String, detail: String?)] = [:]   // 印を付けたときの「いつもとの違い」の組み合わせ
    private var pastMarks = PastMarks()                                      // 前に同じ組み合わせのとき、家族が付けた印（v1.13〜）
    @Published var startNote: String?        // 記録を始められなかった理由（「だれを記録しますか」の下に出す、v1.11〜）
    @Published var previewFace: Bool?        // 記録を始める前の画面：顔が映っているか（v1.11.1〜。カメラが動いていなければ nil）
    @Published private(set) var faceRegistrationPersonID: String?
    @Published private(set) var faceRegistrationProgress: FaceRegistrationProgress?
    @Published private(set) var faceRegistrationResult: FaceRegistrationScan?
    @Published private(set) var faceRegistrationSaveMessage: String?
    private var lastPreviewFaceHost: CFTimeInterval = -.infinity
    /// 記録中か（MediaPipe のスレッドから読む）。記録を始める前は、コマを記録・判定・見る側に流さず、顔が映っているかだけを見る
    private let recordingFlag = LockedFlag()
    private var faceRegistrationAccumulator: FaceRegistrationAccumulator?
    private var minimumCurrentCameraCaptureMs = Int.min

    let camera = CameraManager()
    private let face = FaceAnalyzer()
    private let audio = AudioAnalyzer()
    private let xiaoReceiver = XiaoReceiverClient()
    nonisolated private let xiaoProcessQueue = DispatchQueue(label: "abilitycam.xiao-analysis", qos: .userInitiated)
    nonisolated private let xiaoFrameLock = NSLock()
    nonisolated(unsafe) private var pendingXiaoFrame: PendingXiaoFrame?
    nonisolated(unsafe) private var xiaoFrameWorkerScheduled = false
    private var xiaoPendingReplacementCount = 0
    private var xiaoPreviewUpdates = 0
    private var xiaoBatchSkippedCount = 0
    // XIAO の音声と顔のコマを撮影時刻で対応付ける（AudioTimeline.swift）。音声の取り込みと対応付けはこのキューで（JPEG の解析は xiaoProcessQueue のまま）
    nonisolated private let xiaoAVQueue = DispatchQueue(label: "abilitycam.xiao-av", qos: .userInitiated)
    nonisolated private let xiaoFrameAdmission = XiaoFrameAdmission()
    nonisolated(unsafe) private var xiaoJoin: XiaoAVJoin<FaceAnalyzer.Result>?          // xiaoAVQueue の上でだけ触る
    nonisolated(unsafe) private var xiaoJoinTimer: DispatchSourceTimer?                  // 同上。待ちがあるときだけ 100ms ごと
    nonisolated(unsafe) private var xiaoJoinStats = XiaoJoinStats()                      // 同上
    nonisolated(unsafe) private var xiaoHandleFrame: ((FaceAnalyzer.Result, AudioAnalyzer.Snapshot) -> @MainActor () -> Void)?
    // 対応付けたコマの画面・判定（update）を、撮影の順に main で動かす（記録を閉じるときはその場で全部）
    nonisolated private let xiaoApplyLock = NSLock()
    nonisolated(unsafe) private var xiaoApplyPending: [@MainActor () -> Void] = []
    private var activeInputIsXiao = false
    var audioForFamilyNotes: AudioAnalyzer { audio }
    private let logger = SessionLogger()
    private let familyNoteSaveQueue = DispatchQueue(label: "abilitycam.viewer-family-note-save", qos: .userInitiated)
    private var pendingManualSaves: [String: PendingManualSave] = [:]
    private var failedManualSaveIDs: [String] = []
    private var manualSaveErrors: [String: String] = [:]
    private var savedFamilyRecordRecordingIDs: [String: String] = [:]
    private var familyRecordReviewStates: [String: String] = [:]

    /// Freeze the selected person, active Cam file, and operation time at the live-note button press.
    func makeLiveFamilyNoteTarget() -> LiveFamilyNoteTarget? {
        guard running else { return nil }
        let eventAtMs = Self.nowMs()
        guard let active = logger.activeRecordingTarget() else { return nil }
        let latestCameraAtMs = latestAnalysisAt.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
        return LiveFamilyNoteTarget.make(sourceURL: active.url, recordingId: active.recordingId,
            personId: active.personId, sessionStartedAtMs: active.startedMs, eventAtMs: eventAtMs,
            latestCameraAtMs: latestCameraAtMs, microphoneAvailable: audioInputAvailable)
    }

    func latestObservedFrameMs(for recordingId: String) -> Int64? {
        logger.latestFrameMs(recordingId: recordingId)
    }

    /// Begin a profile-linked, 30-second face-detection acquisition check before recording.
    func startFaceRegistrationScan(for personID: String) -> Bool {
        guard !running, cameraActive, cameraInterruptionReason == nil, camera.session.isRunning,
              faceRegistrationAccumulator == nil,
              PersonStore.shared.people.contains(where: { $0.id == personID }) else { return false }
        let hostNow = CACurrentMediaTime()
        face.beginScanDiagnostics(cameraCount: camera.frameCounts().delivered)
        faceRegistrationPersonID = personID
        faceRegistrationResult = nil
        faceRegistrationSaveMessage = nil
        faceRegistrationProgress = FaceRegistrationProgress(elapsedS: 0, analyzedFrames: 0, faceDetectedFrames: 0)
        faceRegistrationAccumulator = FaceRegistrationAccumulator(startedAtMs: Self.nowMs(), startedAtHost: hostNow,
            durationS: 30, camera: (lensInUse ?? camera.lens).rawValue)
        return true
    }

    /// The registration sheet uses the same camera selection as observation.
    /// A lens change ends the current scan before any frames from the new input arrive.
    func selectFaceRegistrationCamera(_ lens: CameraLens) {
        UserDefaults.standard.set(lens.rawValue, forKey: "cameraLens")
        applyLens()
    }

    /// Called by the scan sheet's lightweight timer; also closes the fixed 30-second window.
    func refreshFaceRegistrationScan() {
        guard let accumulator = faceRegistrationAccumulator else { return }
        let progress = accumulator.progress(nowHostTime: CACurrentMediaTime())
        faceRegistrationProgress = progress
        if progress.elapsedS >= accumulator.durationS { finishFaceRegistrationScan() }
    }

    func finishFaceRegistrationScan(outcome: FaceRegistrationScan.Outcome? = nil) {
        guard let accumulator = faceRegistrationAccumulator, let personID = faceRegistrationPersonID else { return }
        let nowHost = CACurrentMediaTime()
        let result = accumulator.finish(endedAtMs: Self.nowMs(), nowHostTime: nowHost, outcome: outcome)
        face.endScanDiagnostics(cameraCount: camera.frameCounts().delivered)
        faceRegistrationAccumulator = nil
        faceRegistrationResult = result
        faceRegistrationProgress = FaceRegistrationProgress(elapsedS: result.durationS,
            analyzedFrames: result.analyzedFrames, faceDetectedFrames: result.faceDetectedFrames)
        faceRegistrationSaveMessage = "保存中"
        PersonStore.shared.saveFaceRegistration(personID, scan: result) { [weak self] saved, reason in
            guard let self, self.faceRegistrationResult?.id == result.id else { return }
            self.faceRegistrationSaveMessage = saved
                ? "初期顔スキャンとデフォルト基準線を保存しました"
                : "デフォルト顔基準線の登録が完了しませんでした：\(reason ?? "理由不明")"
        }
    }

    func retryFaceRegistrationSave() {
        guard let personID = faceRegistrationPersonID, let result = faceRegistrationResult else { return }
        faceRegistrationSaveMessage = "保存中"
        PersonStore.shared.saveFaceRegistration(personID, scan: result) { [weak self] saved, reason in
            guard let self, self.faceRegistrationResult?.id == result.id else { return }
            self.faceRegistrationSaveMessage = saved
                ? "初期顔スキャンとデフォルト基準線を保存しました"
                : "デフォルト顔基準線の登録が完了しませんでした：\(reason ?? "理由不明")"
        }
    }

    private func recordFaceRegistrationResult(_ result: FaceAnalyzer.Result) {
        guard var accumulator = faceRegistrationAccumulator else { return }
        let hostTime = Double(result.captureMs) / 1000
        accumulator.addResult(faceDetected: result.face, captureHostTime: hostTime)
        if result.face {
            accumulator.addFeatures(Self.faceValues(result), captureHostTime: hostTime)
            accumulator.addLandmarks(result.mesh, imageSize: result.imageSize, captureHostTime: hostTime)
        }
        faceRegistrationAccumulator = accumulator
    }

    /// Count a family note only after its sidecar has been saved and read back by the editor.
    func familyRecordWasSaved(_ record: FamilyRecord) {
        guard record.recordKind == "family_note",
              let recordingId = record.observationReference?.recordingId else { return }
        let priorRecordingId = savedFamilyRecordRecordingIDs[record.id]
        let priorState = familyRecordReviewStates[record.id]
        if priorRecordingId == nil { savedFamilyRecordRecordingIDs[record.id] = recordingId }
        familyRecordReviewStates[record.id] = record.reviewStatus ?? "unknown"
        if recordingId == currentRecordingId {
            if priorRecordingId != recordingId { savedFamilyNoteCount += 1 }
            if priorState == "unconfirmed" { unconfirmedFamilyNoteCount = max(0, unconfirmedFamilyNoteCount - 1) }
            if priorState == "unknown" { unknownFamilyReviewCount = max(0, unknownFamilyReviewCount - 1) }
            if record.reviewStatus == "unconfirmed" { unconfirmedFamilyNoteCount += 1 }
            if record.reviewStatus == nil { unknownFamilyReviewCount += 1 }
            familyNoteMessage = "気づきを保存しました（\(Self.clockText(record.updatedAtMs ?? record.enteredAtMs ?? record.eventAtMs))）"
        }
        if var review = sessionReview, review.recordingId == recordingId {
            if priorRecordingId != recordingId { review.familyNotes = (review.familyNotes ?? 0) + 1 }
            if priorState == "unconfirmed" { review.unconfirmedFamilyRecords = max(0, (review.unconfirmedFamilyRecords ?? 0) - 1) }
            if priorState == "unknown" { review.unknownFamilyReviewRecords = max(0, (review.unknownFamilyReviewRecords ?? 0) - 1) }
            if record.reviewStatus == "unconfirmed" { review.unconfirmedFamilyRecords = (review.unconfirmedFamilyRecords ?? 0) + 1 }
            if record.reviewStatus == nil { review.unknownFamilyReviewRecords = (review.unknownFamilyReviewRecords ?? 0) + 1 }
            sessionReview = review
        }
    }

    private static func clockText(_ ms: Int64?) -> String {
        guard let ms else { return "時刻不明" }
        let formatter = DateFormatter(); formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }
    let link = CameraLink()                  // 見る側（iPad / Mac）へ状態を送る
    private let video = VideoSender()        // 見る側へ映像（設定でオンのときだけ）
    private var lastLiveSent: CFTimeInterval = 0
    private var videoSending = false
    private var frameTimes: [CFTimeInterval] = []   // 直近2秒の解析コマ（映像を送る間隔を決める）
    private var fpsWithoutVideo: Double?
    private var videoInterval = VideoSender.fastest
    private var lastVideoAdjust: CFTimeInterval = 0

    private var frames = 0, faceFrames = 0, procSum = 0.0, procN = 0, latSum = 0.0
    private var startHost: CFTimeInterval = 0
    private var activating = false
    private var micOn = false
    private var hadMicrophoneInput = false
    private var recoveryDone = false
    private var meshLagSum = 0.0, meshN = 0
    private var shapeSmooth: [String: Double] = [:], lastShapeT = -Double.infinity

    // 普段といつもとの違い
    private var baselineStartHost: CFTimeInterval = 0
    private var baselineStartMs: Int64 = 0
    private var baselineValidS = 0.0          // 普段に数えた時間の合計
    private var baselineLastT: Double?        // 前に見たコマの撮影時刻（数えた時間の幅を出す）
    private var lastValidHost: CFTimeInterval = -.infinity
    private var sessionStartHost: CFTimeInterval = 0
    private var sessionStartMs: Int64 = 0
    private var stats: [Metric: Welford] = [:]
    private var engine = DiffEngine()                         // いつもとの違い（振り返りレポートと同じ決まり）
    private var lastAudioAtEngine: CFTimeInterval = 0         // 違いの判定に入れた最後の音
    private var lastAudioSampleStartMsEngine: Int64?          // XIAO：違いの判定に入れた最後の音の区間の始まり（同じ区間を二度入れない）
    private var lastBlinkT = -Double.infinity                 // 最後にまばたき（eyeBlink ≥ 0.3）があった撮影時刻
    private var squintPending: [(t: Double, m: Metric, x: Double)] = []  // 普段に数える前の目を細める・目のまわり（v1.12〜）の値（後ろ 0.2秒にまばたきが無いか待つ）
    private var asymStats: [String: Welford] = [:]
    private var rangeStats: [Metric: (lo: Double, hi: Double)] = [:]   // 普段の間の値の幅（v1.15〜）
    private var baseVals: [Metric: [Double]] = [:]            // 普段の間の値（v1.18〜、中央値を求める。その人の最大から下限を決めるため）
    private var poseYaw: [Double] = []                        // 普段の間の yaw（v1.16〜、中央値を求める）
    /// 顔の向きが普段と違うので、目の指標を比べていない（v1.16〜、データのタブ）
    @Published var eyesOffYaw = false
    /// 比べている保存した普段に無い指標（v1.15〜。今日の普段がたまったら、その指標だけ今日の普段で比べ始める）
    @Published var missingInSaved: [Metric] = []
    @Published var missingFilled = false
    // 試すモード（v1.18〜、extension の「試すモード」）
    @Published var cueStage: CueStage?
    @Published var cueRemaining = 0            // 今の指示の残り秒
    @Published var cueResult: CueTrial?        // 終わったときの結果（画面に出す）
    @Published var cueError: String?
    fileprivate var cueTask: Task<Void, Never>?
    // 試すモードの間の入力・撮る側の change・指示・比べた普段（v1.20〜。結果は記録を読み直さずにこれから出す）
    fileprivate var cueInputs: [DiffInput] = []
    fileprivate var cueChanges: [(t: Double, keys: [String])] = []
    fileprivate var cueCues: [Cue] = []
    fileprivate var cueBase: (face: [String: BaselineRecord.Stat], voice: [String: BaselineRecord.Stat]?, yaw: Double?, floors: [Metric: Double])?
    // 重い処理をしている間（v1.20〜、frame_gap の理由に work:名前）
    fileprivate var activeWork: [String: Int64] = [:]
    // コマが来なかった間（v1.19〜、記録の frame_gap）
    fileprivate var gapLast: (tMs: Int64, cam: (delivered: Int, dropped: Int, dropReason: String?), face: (submitted: Int, notSubmitted: Int, returned: Int))?
    fileprivate var gapNotes: [(tMs: Int64, reason: String)] = []
    private var thermalObserver: NSObjectProtocol?
    /// 顔の点の距離を、今日の普段がたまるのを待っている（v1.17〜。保存した普段では比べない。データのタブ）
    @Published var geoWaitingToday = false
    /// 普段の間ほとんど動いていない指標（v1.15〜。表情の数値で、普段の間の値の幅が DiffCriteria.flatRange 未満。判定から外すのは記録を見てから決める）
    @Published var flatMetrics: Set<Metric> = []            // 普段の間の左右の差（左 − 右、v1.12〜。まばたきのコマは外す）
    private var eyesRatio = EyesClosedRatio()                 // 目を閉じている割合（v1.12〜、記録だけ）
    private var recentFace: [(t: Double, face: Bool)] = []   // 直近1秒のコマ
    private var lastChange: (diffs: [String], faceReadable: Bool)?
    private var liveZ: [String: Double] = [:]                 // 見る側へ：指標ごとの今の z
    private var liveDiffs: [LiveDiff] = []                    // 見る側へ：違いの一覧（指標・向き・秒数）
    private var diffCount = 0                                 // このセッションで違いが出た回数（segments と同じ数え方）
    private var head = HeadTurnTracker()                      // 顔を向ける・そむける（0.5秒続いたら記録）
    private var boxStats = (cx: Welford(), cy: Welford(), w: Welford())   // 普段の間の顔の位置と大きさ
    private var poseStats: [String: Welford] = [:]            // 普段の間の顔の向き（yaw_deg・pitch_deg・roll_deg、本人から見て。v1.8〜。記録と振り返りレポートだけ）
    private var baselineClosed = DiffEngine.ClosedDetector()  // 普段の間に目を閉じていたか（判定と同じ決まり）
    private var baselineClosedS = 0.0                         // 普段の間に目を閉じていた秒数（終わったものの合計）
    static let baselineEyesClosedMinS = 10.0                  // 数えた時間がこれを超えてから
    static let baselineEyesClosedRatio = 0.2                  // 目を閉じていた時間がこれを超えたら「取り直せます」と出す
    private var todayBaseline: SavedBaseline?                 // このセッションで記録し終えた今日の普段（保存・保存し直し用）
    private var todayVoice: SavedVoice?                       // このセッションで集め終えた声の普段
    private var resaveAccepted = false                        // このセッションで「保存し直す」を選んだ（あとで集め終えた声の普段も保存し直す）
    private var comparingVoice: BaselineSource?               // 声を比べている普段（nil：まだ集めている）
    private var usedFace: (startedMs: Int64, metrics: [String: BaselineRecord.Stat])?   // 今比べている表情の普段
    private var activeSavedFaceBaseline: SavedBaseline?
    private var usedVoice: [String: BaselineRecord.Stat]?     // 今比べている声の普段
    private var voiceStats: [Metric: Welford] = [:]           // 声の普段（本人の声のコマだけ）
    private var voiceValidS = 0.0, voicePrevT: Double?, voiceStartMs: Int64 = 0, voiceDone = false
    private var lastSelfVoiceT = -Double.infinity, lastOtherVoiceT = -Double.infinity
    private let voiceBox = VoiceSelfBox()                     // MediaPipe のスレッドの上でだけ触る
    private var voiceWaitTracker = VoiceWaitTracker()
    // 途中まで集めた声の普段（v1.7〜）：前のセッションまでの分（voiceCarry）に、このセッションの分（voiceStats・voiceValidS）を足す。
    // 人に保存するのは、その人に声の普段がまだ無いときだけ
    private var voiceCarry: VoicePartial?                     // このセッションの始め（・人を選んだとき）に読んだもの
    private var voiceCarryOwner: String?                      // voiceCarry を読んだ人（人を変えたら、その人の分を元に戻す）
    private var voiceSessionFirstMs: Int64?                   // このセッションで初めて本人の声を数えた時刻
    // 話者の区別（v1.10〜、記録に書くだけ）
    private var speakerOn = false
    private var speakerEnroll: (id: String, partial: SpeakerEnrollPartial, retake: Bool, collect: SpeakerEnrollCollect)?
    private var speakerEnrollSavedSec = -1
    private var caregiverVoiceCapture: ActiveCaregiverVoiceCapture?
    private var caregiverVoiceFeed: SpeakerFeed?
    private var caregiverVoicePreparationToken: UUID?
    private var pendingCaregiverVoicePreparation: PendingCaregiverVoicePreparation?
    private var speakerOther = SpeakerOtherVoice()        // 「本人以外の声」を声紋で（v1.10.5〜）
    private var otherVoiceSourceLogged: String?           // 記録に書いた other_voice_source（変わったら書く）
    private var speakerTally = SpeakerEnrollTally()   // 登録を始めてから計算した声と、数えなかった理由ごとの秒数（v1.10.3〜、speaker_enroll_progress）
    private var speakerGate = SpeakerSelfGate<(endMs: Int64, spanS: Double, embedding: [Float])>()   // 本人を登録するとき（v1.10.1〜）
    private var voiceRetake = false                           // 声の普段だけを取り直した（集め終えたら、その人の声の普段を置き換える。v1.9.2〜）
    private var voiceF0Values: [Double] = []                  // このセッションで数えた声の高さ（v1.9.1〜、中央値・四分位範囲を求める）
    private var voiceSavedSec = -1                            // 最後に保存した秒（1秒ごとに保存する）
    private var pitchCoverage = PitchCoverage()
    private var lastAudioAtCoverage: CFTimeInterval = 0
    private var lastAudioSampleStartMsCoverage: Int64?        // XIAO：f0 が取れた割合に入れた最後の音の区間の始まり
    private var todayShown = false                            // 今日の普段を画面に出して取った（保存した普段で比べながら、うしろで黙って取ったのではない）
    private var faceCount: Int?                               // 映っている顔の数（0.5秒続いたもの）
    private var faceCountPending: (n: Int, tMs: Int64)?
    private var facesCheck: (host: CFTimeInterval, submitted: Int, analyzed: Int)?   // 2つ探して解析コマ/秒が落ちていないか
    private var analyzedFrames = 0

    static let baselineChoices = [30, 60] // 普段の長さ（数えた時間。時計の時間ではない）。撮る側の設定で選ぶ
    static let defaultBaselineSeconds = 30   // 2026-10-27 に60秒から変えた（docs/validation-log.md）
    /// 設定で選んだ普段の長さ（秒）
    static var selectedBaselineSeconds: Double {
        let v = UserDefaults.standard.integer(forKey: "baselineSeconds")
        return Double(baselineChoices.contains(v) ? v : defaultBaselineSeconds)
    }
    static let baselineYawLimit = 35.0
    static let baselineWarmup = 5.0       // 開いてから最初の5秒は数えない（ポケットに入れる間）
    static let minSamples = 30

    // MARK: セッション（開いたら人を選んで記録し、裏に回ったら閉じて要約する）

    init() {
        #if DEBUG
        if Self.uiPreviewStart { PersonStore.shared.fillPreview(count: Self.previewPeopleCount) }
        #endif
        // 記録する人（v1.11〜）：選んだらその人で始める。記録中なら今の記録を閉じてから新しく始める（1本の記録には1人だけ）
        PersonStore.shared.onStartRecording = { [weak self] id, lens in self?.startRecording(personID: id, lens: lens) }
        audio.onLevel = { [weak self] at, db in
            Task { @MainActor in self?.recordAudioLevel(at: at, rmsDB: db) }
        }
        xiaoReceiver.onFrame = { [weak self] jpeg, trace, batchSkipped in
            self?.receiveXiaoFrame(jpeg, trace: trace, batchSkipped: batchSkipped)
        }
        xiaoReceiver.onAudio = { [weak self] pcm, epochMs in self?.receiveXiaoAudio(pcm, epochMs: epochMs) }
        xiaoReceiver.onStatus = { [weak self] status in
            Task { @MainActor in self?.xiaoInputStatus = status }
        }
        xiaoJoin = XiaoAVJoin(timeline: audio.xiaoTimeline)
    }

    var usingXiaoInput: Bool { UserDefaults.standard.bool(forKey: "xiaoInputEnabled") }

    private func receiveXiaoFrame(_ jpeg: Data, trace: FaceAnalyzer.SourceTrace, batchSkipped: Int) {
        if recordingFlag.get(), trace.capturedMs < sessionStartMs { return }
        if running { xiaoBatchSkippedCount += batchSkipped }
        var frame = PendingXiaoFrame(jpeg: jpeg, analyzer: face, trace: trace, batchSkipped: batchSkipped,
                                     pendingReplaced: 0, enqueuedAtUptime: CACurrentMediaTime())
        var replacedSeq: Int?
        var replacedCapturedMs: Int64?
        xiaoFrameLock.lock()
        if let replaced = pendingXiaoFrame {
            replacedSeq = replaced.trace.seq
            replacedCapturedMs = replaced.trace.capturedMs
            frame.pendingReplaced = replaced.pendingReplaced + 1
        }
        pendingXiaoFrame = frame
        let shouldSchedule = !xiaoFrameWorkerScheduled
        if shouldSchedule { xiaoFrameWorkerScheduled = true }
        xiaoFrameLock.unlock()
        if frame.pendingReplaced > 0 {
            xiaoPendingReplacementCount += 1
            print("[xiao-frame] device=\(trace.deviceID) stage=queue_replace replaced_seq=\(replacedSeq ?? trace.seq) replaced_captured_ms=\(replacedCapturedMs ?? trace.capturedMs) by_seq=\(trace.seq) replaced_ms=\(Self.nowMs()) replaced_total=\(xiaoPendingReplacementCount)")
        }
        guard shouldSchedule else { return }
        xiaoProcessQueue.async { [weak self] in self?.processNextXiaoFrame() }
    }

    nonisolated private func processNextXiaoFrame() {
        xiaoFrameLock.lock()
        let frame = pendingXiaoFrame
        pendingXiaoFrame = nil
        if frame == nil { xiaoFrameWorkerScheduled = false }
        xiaoFrameLock.unlock()
        guard let frame else { return }

        let queueWaitMs = Int((CACurrentMediaTime() - frame.enqueuedAtUptime) * 1000)
        let analysisStartMs = Int64(Date().timeIntervalSince1970 * 1000)
        let fetchToStartMs = Int((CACurrentMediaTime() * 1000 - frame.trace.phoneReceivedUptimeMs).rounded())
        let captureToMacMs = frame.trace.macReceivedMs.map { $0 - frame.trace.capturedMs }
        let captureToMacLabel = captureToMacMs.map { String($0) } ?? "unknown"
        print("[xiao-frame] device=\(frame.trace.deviceID) stage=analysis_start seq=\(frame.trace.seq) captured_ms=\(frame.trace.capturedMs) phone_received_ms=\(frame.trace.phoneReceivedMs) started_ms=\(analysisStartMs) capture_to_mac_ms=\(captureToMacLabel) fetch_to_start_ms=\(fetchToStartMs) queue_wait_ms=\(queueWaitMs) batch_skipped_n=\(frame.batchSkipped) pending_replaced_n=\(frame.pendingReplaced)")
        let age = Date().timeIntervalSince1970 - Double(frame.trace.capturedMs) / 1000
        let uptimeMs = Int(((CACurrentMediaTime() - age) * 1000).rounded())
        frame.analyzer.processJPEG(frame.jpeg, timestampMs: uptimeMs, sourceTrace: frame.trace)
        if let image = UIImage(data: frame.jpeg), let cg = image.cgImage {
            let nativeOrientation = UIImage(cgImage: cg, scale: 1, orientation: .up)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.xiaoPreviewImage = nativeOrientation
                self.xiaoInputStatus = "XIAO画像を解析中"
                let publishMs = Int64(Date().timeIntervalSince1970 * 1000)
                self.xiaoPreviewUpdates += 1
                let fetchToPreviewMs = Int((CACurrentMediaTime() * 1000 - frame.trace.phoneReceivedUptimeMs).rounded())
                print("[xiao-frame] device=\(frame.trace.deviceID) stage=preview_updated seq=\(frame.trace.seq) captured_ms=\(frame.trace.capturedMs) updated_ms=\(publishMs) fetch_to_preview_ms=\(fetchToPreviewMs) preview_n=\(self.xiaoPreviewUpdates)")
            }
        }

        xiaoFrameLock.lock()
        let hasMore = pendingXiaoFrame != nil
        if !hasMore { xiaoFrameWorkerScheduled = false }
        xiaoFrameLock.unlock()
        if hasMore { xiaoProcessQueue.async { [weak self] in self?.processNextXiaoFrame() } }
    }

    private func receiveXiaoAudio(_ pcm: Data, epochMs: Int64) {
        // Trim any pre-observation samples while retaining the post-start tail of a
        // chunk that crosses the recording boundary, so initial audio/frame alignment survives.
        let notBeforeMs: Int64? = recordingFlag.get() ? sessionStartMs : nil
        let audioAnalyzer = audio
        // iPhone が受け取って、ここに渡された時刻（XiaoReceiverClient の取得の直後）
        let phoneReceivedMs = Self.nowMs()
        xiaoAVQueue.async { [weak self] in
            guard let self, audioAnalyzer.ingestXiaoPCM16LE(pcm, capturedAtUnixMs: epochMs,
                                                            notBeforeUnixMs: notBeforeMs) else { return }
            // 時刻の差はどれも「XIAO の時計 + 起動時の offset」と iPhone の時計の差（時計のずれを含む）
            let doneMs = Int64(Date().timeIntervalSince1970 * 1000), endMs = epochMs + 1000
            print("[xiao-audio] stage=ingested captured_ms=\(epochMs) end_ms=\(endMs) phone_received_ms=\(phoneReceivedMs) ingest_done_ms=\(doneMs) wait_from_end_ms=\(doneMs - endMs)")
            self.drainXiaoJoinOnQueue()
            Task { @MainActor in self.audioInputAvailable = true; self.hadMicrophoneInput = true }
        }
    }

    // MARK: XIAO の音声と顔のコマの対応付け（XiaoAVJoin。xiaoAVQueue の上）

    /// 記録中の XIAO のコマ（MediaPipe の結果）を、音の区間が届くまで待たせる
    nonisolated private func enqueueXiaoJoin(_ r: FaceAnalyzer.Result, capturedMs: Int64) {
        self.xiaoFrameAdmission.submitIfOpen { [weak self] in
            guard let self else { return }
            self.xiaoAVQueue.async { [weak self] in
                guard let self, let join = self.xiaoJoin else { return }
                self.scheduleXiaoApplies(self.handleXiaoJoined(join.enqueue(r, capturedMs: capturedMs)))
                self.updateXiaoJoinTimer()
            }
        }
    }

    /// xiaoAVQueue の上で呼ぶ：音が届いた・タイマー
    nonisolated private func drainXiaoJoinOnQueue() {
        guard let join = xiaoJoin else { return }
        scheduleXiaoApplies(handleXiaoJoined(join.drain()))
        updateXiaoJoinTimer()
    }

    /// 出てきたコマを記録に書き、画面・判定（update）をする関数を順に返す（xiaoAVQueue の上）
    nonisolated private func handleXiaoJoined(_ outs: [XiaoAVJoin<FaceAnalyzer.Result>.Output]) -> [@MainActor () -> Void] {
        guard let handle = xiaoHandleFrame else { return [] }
        return outs.map { o in
            xiaoJoinStats.add(o.lookup.match, waitedS: o.waitedS)
            if let trace = o.frame.xiaoTrace {
                let audioStart = o.lookup.feature.map { String($0.startMs) } ?? "unknown"
                let waitedMs = Int((o.waitedS * 1000).rounded())
                print("[xiao-audio] stage=joined device=\(trace.deviceID) seq=\(trace.seq) captured_ms=\(o.capturedMs) match=\(o.lookup.match.rawValue) waited_ms=\(waitedMs) audio_t_ms=\(audioStart)")
            }
            return handle(o.frame, AudioAnalyzer.Snapshot.joined(o.lookup))
        }
    }

    /// 待ちがあれば 100ms ごとに見る。空なら止める（xiaoAVQueue の上）
    nonisolated private func updateXiaoJoinTimer() {
        if xiaoJoin?.isEmpty ?? true {
            xiaoJoinTimer?.cancel(); xiaoJoinTimer = nil
            return
        }
        guard xiaoJoinTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: xiaoAVQueue)
        timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.drainXiaoJoinOnQueue() }
        timer.resume()
        xiaoJoinTimer = timer
    }

    /// 撮影の順に main で動かす（Task の順番に頼らず、1つの列から取り出す）
    nonisolated private func scheduleXiaoApplies(_ applies: [@MainActor () -> Void]) {
        guard !applies.isEmpty else { return }
        xiaoApplyLock.lock(); xiaoApplyPending += applies; xiaoApplyLock.unlock()
        Task { @MainActor [weak self] in self?.runXiaoApplies() }
    }

    private func runXiaoApplies() {
        xiaoApplyLock.lock(); let applies = xiaoApplyPending; xiaoApplyPending = []; xiaoApplyLock.unlock()
        for apply in applies { apply() }
    }

    /// 待ちと音の区間を空にする（次の観察に持ち越さない。xiaoAVQueue の上）
    nonisolated private func resetXiaoJoinOnQueue() {
        xiaoJoin?.reset()
        audio.xiaoTimeline.reset()
        xiaoJoinTimer?.cancel(); xiaoJoinTimer = nil
        xiaoJoinStats = XiaoJoinStats()
    }

    /// 記録を閉じる前：待っていたコマを全部（音声が無ければ audio_late / no_audio で）記録に書き、画面・判定もその場で済ませる。
    /// 記録の書き込み（logger.write）はここで logger の直列キューに入るので、このあとの finishWithCounts より先に書かれる
    private func flushXiaoJoin() {
        xiaoAVQueue.sync {
            guard let join = xiaoJoin else { return }
            let outs = join.flush()
            let applies = handleXiaoJoined(outs)
            xiaoApplyLock.lock(); xiaoApplyPending += applies; xiaoApplyLock.unlock()
            let s = xiaoJoinStats
            if s.total > 0 {
                print("[xiao-audio] stage=join_end ok=\(s.ok) gap=\(s.gap) late=\(s.late) no_audio=\(s.noAudio) wait_ms_p50=\(s.percentile(50)) wait_ms_p95=\(s.percentile(95)) wait_ms_p99=\(s.percentile(99)) max_wait_ms=\(s.maxWaitMs) flushed=\(outs.count)")
            }
            resetXiaoJoinOnQueue()
        }
        runXiaoApplies()   // 先に出ていたコマも含めて、撮影の順に
    }

    /// 人を選んだ：その人で記録を始める。lens：カメラも変える（v1.11.3〜、設定で記録中に変えたとき）。
    /// 記録中なら、今の記録を閉じてから（カメラは止めずに）新しい記録にする（1本の記録には1人・1つのカメラ。設定で「いまの記録を閉じて、新しく始めますか？」に「はい」）
    func startRecording(personID id: String, lens: CameraLens? = nil) {
        Task {
            cancelCaregiverVoicePreparation(reason: "観察を開始したため準備を中断しました")
            if caregiverVoiceCapture != nil { stopCaregiverVoiceCapture(reason: "観察を開始したため登録を中断しました") }
            while activating { try? await Task.sleep(for: .milliseconds(50)) }
            activating = true
            defer { activating = false }
            if running {
                if micOn { audio.stop(); audioInputAvailable = false }   // startSession でつなぎ直す
                finalizeSession(endReason: "recording_replaced")
            }
            if let lens, lens.rawValue != CameraLens.selected.rawValue {
                UserDefaults.standard.set(lens.rawValue, forKey: "cameraLens")
                applyLens()   // 記録していないので、切り替えるだけ（記録には新しい記録のヘッダに書く）
            }
            PersonStore.shared.selectedID = id
            PersonStore.shared.awaitingPerson = false
            startNote = nil
            await startSession()
            if !running {   // カメラ・記録を始められなかった
                startNote = status
                PersonStore.shared.awaitingPerson = true
            }
        }
    }

    /// 「記録を終える」（v1.11.2〜）：記録を閉じ、マイクを止めて、最初の画面（だれを記録しますか）に戻る。カメラは顔が映っているかを見るために動かしたまま
    func endRecording() {
        guard running else { return }
        if micOn { audio.stop(); audioInputAvailable = false }
        finalizeSession(endReason: "normal")   // カメラは止めない（「だれを記録しますか」の映像に使う）
        UIApplication.shared.isIdleTimerDisabled = false
        PersonStore.shared.awaitingPerson = true
    }

    /// アプリが前に出た
    #if DEBUG
    /// シミュレーターで撮る側の「いま」の見た目を撮る用（v1.10.5〜。起動引数 -uiPreview、Debug ビルドだけ）。カメラ・マイク・記録は動かさず、作り物の値を入れる
    static let uiPreview = ProcessInfo.processInfo.arguments.contains("-uiPreview")
    /// 撮る側の最初の画面（だれを記録しますか）の見た目を撮る用（v1.11.1〜。起動引数 -uiPreviewStart と -previewPeople 0/1/3）。
    /// カメラは動かさず、映像の代わりに灰色の地に顔の絵を出す。人は作り物で、persons.json には保存しない
    static let uiPreviewStart = ProcessInfo.processInfo.arguments.contains("-uiPreviewStart")
    static var previewPeopleCount: Int { UserDefaults.standard.integer(forKey: "previewPeople") }

    func fillPreview() {
        running = true; cameraActive = true
        sessionStartedAt = Date().addingTimeInterval(-754)
        comparing = .today; baselineReady = true; faceReadable = true
        faceShape = ["yaw": 24, "pitch": -4, "roll": 2]
        // スクリーンショット用（v1.14〜）：-previewCalm で「いつも通り」、無ければ眉＋声の違い
        if ProcessInfo.processInfo.arguments.contains("-previewCalm") {
            differences = []; diffTargets = []; diffItems = []; diffMetrics = [:]
        } else {
            differences = ["眉を寄せる動きが、いつもより強い（4秒）", "声が、いつもより大きい（2秒）"]
            diffTargets = [.metric(.browDown), .metric(.rmsDb)]
            diffItems = [DiffItem(target: .metric(.browDown), above: true, seconds: 4), DiffItem(target: .metric(.rmsDb), above: true, seconds: 2)]
            diffMetrics = [.browDown: true, .rmsDb: true]
        }
        meterZ = [.mouthSmile: 0.3, .browDown: 2.6, .eyeSquint: -0.4, .jawOpen: 0.8, .rmsDb: 2.2, .f0Hz: -0.6]
        baselineStats = Dictionary(uniqueKeysWithValues: Metric.allCases.map { ($0, DiffEngine.Stat(mean: 0, sd: 1)) })
        voiceSec = 6; voiceWait = "口が動いていません"
        speakerEnrollNote = "自分の声を集めています（8/15秒）。黙っている間は数えません"
        otherVoice = false; otherVoiceBySpeaker = true; selfVoiceNow = true
        speakerLast = (0.21, 0.52, 2600)
        fps = 29.8; procMs = 11; latMs = 43; faceRatio = 0.96; rmsDb = -41; f0Hz = 182; pitchRatio = 0.62
        lensInUse = .wide; analyzedRatio = 0.99
        // データのタブ用（v1.11.3〜）：記録する人と、直近60秒のグラフ（作り物の波）
        PersonStore.shared.fillPreview(count: 1)
        let now = Date().timeIntervalSince1970
        let stats = baselineStats
        for i in 0..<600 {
            let t = now - 60 + Double(i) * 0.1
            var z: [Metric: Double] = [:], v: [Metric: Double] = [:]
            for (k, m) in Metric.allCases.enumerated() {
                let base = sin(t / (3 + Double(k)) + Double(k)) * 1.2
                z[m] = m == .browDown && i > 520 ? 2.6 : m == .rmsDb && i > 560 ? 2.2 : base
                v[m] = m.isFace ? 0.1 + 0.05 * base : m == .rmsDb ? -45 + 4 * base : 160 + 10 * base
            }
            graph.append(t: t, z: z, values: v, baseline: stats)
        }
        graph.addEvent(t: now - 25, label: "家族の印：快", isMark: true)
        // データのタブの v1.15〜の表示：保存した普段に無い指標・普段の間ほとんど動いていない指標
        missingInSaved = [.orbit, .noseLip, .mouthTense, .cheekRaise]; missingFilled = false; geoWaitingToday = true
        flatMetrics = [.cheekRaise, .noseLip]
        // 試すモードの見た目（v1.18〜）：-previewCueStep で指示の画面、-previewCueResult で結果の画面（作り物の数）
        if ProcessInfo.processInfo.arguments.contains("-previewCueStep") { cueStage = .step(3); cueRemaining = 2 }
        if ProcessInfo.processInfo.arguments.contains("-previewCueResult") {
            func rep(_ frown: Int, _ calm: Int, _ z: Double) -> CueReport {
                var r = CueReport()
                r.hits = [.init(kind: "frown", n: 5, hit: frown, latencyS: Array(repeating: 0.6, count: frown), co: 0),
                          .init(kind: "smile", n: 5, hit: 5, latencyS: [0.3, 0.3, 0.4, 0.3, 0.5], co: 4)]
                r.quiet = [.init(kind: "calm", seconds: 60, windows: 2, diffs: calm, byKey: calm > 0 ? ["eyes_closed:closed": calm] : [:], co: 0),
                           .init(kind: "turn", seconds: 20, windows: 1, diffs: 0, byKey: [:], co: 0),
                           .init(kind: "rest", seconds: 60, windows: 10, diffs: 2, byKey: ["eyes_closed:closed": 1, "brow_down:above": 1], co: 4)]
                r.rows = CueReport.metrics.flatMap { item in [CueKind.frown, .smile].map { k in
                    CueReport.Row(metric: item.m.rawValue, kind: k.rawValue, n: 5, hit: k == .frown && item.m == .browDown ? frown : 0,
                                  zMedian: k == .frown && item.m == .browDown ? z : 0.2) } }
                return r
            }
            cueResult = CueTrial(max: ["brow_down": 0.15, "brow_inner_eye": 0.18, "mouth_smile": 0.9], before: rep(5, 0, 1.8), after: rep(5, 1, 3.4),
                                 fromChanges: true, beforeReplayHits: nil)
        }
        if ProcessInfo.processInfo.arguments.contains("-previewMarkDetail") {   // 「詳しく（任意）」の見た目（v1.13〜）
            markDetailPrompt = (0, .unpleasant, MarkDetails.initial.unpleasant)
        }
    }
    #endif

    func appBecameActive() async {
        #if DEBUG
        if Self.uiPreview { fillPreview(); return }
        if Self.uiPreviewStart { PersonStore.shared.awaitingPerson = true; previewFace = true; return }
        #endif
        guard !activating else { return }
        activating = true
        defer { activating = false }
        // 背景移行時に記録を確定する。復帰時は記録を自動再開せず、人の選択と開始操作を待つ。
        if running {
            await resumeSession()
        } else {
            PersonStore.shared.awaitingPerson = true
            status = "だれを記録するか選んでください"
            // 映り方を始める前に確かめられるよう、カメラだけ先に動かす（v1.11.1〜。記録・送信はしない。記録を始めてもカメラは止めずに使い続ける）
            startNote = await startCamera(localPreview: true) ? nil : status
        }
        link.start()
        if !recoveryDone {
            recoveryDone = true
            recoverMissing()
        }
    }

    /// アプリが実際に背景へ移った時点で取得を止め、記録を中断として確定する。
    func appEnteredBackground() {
        cancelCaregiverVoicePreparation(reason: "アプリがバックグラウンドへ移ったため準備を中断しました")
        if caregiverVoiceCapture != nil { stopCaregiverVoiceCapture(reason: "アプリがバックグラウンドへ移ったため中断しました") }
        writeAppState("background")
        link.stop()   // 裏に回るとつながりは切れる。戻ったら、見る側が自動でつなぎ直す
        video.configure(enabled: false, interval: VideoSender.fastest)
        videoSending = false
        stopCamera()
        guard running else { return }
        if micOn { audio.stop(); audioInputAvailable = false }
        rmsDb = nil; f0Hz = nil
        f0MeasurementAt = nil
        // 登録している途中なら、裏に回った時点の数えを書いておく（v1.10.3〜。このあと閉じられずに終わっても、取りこぼしが分かるように）
        if let en = speakerEnroll { writeEnrollProgress(en, tMs: Self.nowMs(), score: nil) }
        logger.flush()
        UIApplication.shared.isIdleTimerDisabled = false
        finalizeSession(endReason: "background_interrupted")
    }

    /// 役割を「見る側」に変えたとき：すぐ止めて、記録を閉じて要約する
    func shutdown(endReason: String = "role_changed") {
        cancelCaregiverVoicePreparation(reason: "画面を切り替えたため準備を中断しました")
        if caregiverVoiceCapture != nil { stopCaregiverVoiceCapture(reason: "画面を切り替えたため中断しました") }
        link.stop()
        stopCamera()
        if running, micOn { audio.stop(); audioInputAvailable = false }
        finalizeSession(endReason: endReason)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// 話者の区別のヘッダ（v1.10〜）：使ったか・モデルの版・声を登録した人の id と役割（本人として撮る人か家族か）。名前・埋め込みは書かない
    /// 家族の印の詳しい中身の選択肢（v1.13〜、記録している人のもの）。見る側・Mac であとから付けるときに使う。家族の言葉
    private func markDetailsHeader() -> [String: Any] {
        ["mark_details": (PersonStore.shared.selected?.markOptions ?? .initial).header]
    }

    private func speakerHeader() -> [String: Any] {
        // speaker_setting：設定「話者の区別を記録する」（v1.10.2〜。オンでもモデルが無ければ speaker_on は false）
        let setting = UserDefaults.standard.bool(forKey: "speakerRecord")
        guard speakerOn else { return ["speaker_on": false, "speaker_setting": setting] }
        let selected = PersonStore.shared.selectedID
        let caregiverProfiles = CaregiverStore.shared.voiceSpeakerProfiles()
        let compatibleCaregiverProfiles = caregiverProfiles.filter { $0.speaker?.model == SpeakerCriteria.model }
        let subjectRelationships = CaregiverRelationshipStore.shared.relationships.filter { $0.subjectID == selected }
        let linkedCaregiverIDs = Set(subjectRelationships.map(\.caregiverID))
        let linkedCaregiverProfiles = caregiverProfiles.filter { linkedCaregiverIDs.contains($0.id) }
        let compatibleLinkedVoiceCount = compatibleCaregiverProfiles.filter { linkedCaregiverIDs.contains($0.id) }.count
        let personEntries = PersonStore.shared.people.filter { $0.id == selected && $0.speaker?.model == SpeakerCriteria.model }
            .map { ["id": $0.id, "role": $0.id == selected ? "self" : "family"] }
        let caregiverEntries = compatibleCaregiverProfiles
            .map { ["id": $0.id, "role": "caregiver"] }
        let enrolled = personEntries + caregiverEntries
        return ["speaker_on": true, "speaker_setting": setting, "speaker_model": SpeakerCriteria.model, "speaker_voiced_floor_db": Double(SpeakerCriteria.voicedFloorDb), "speaker_enrolled": enrolled,
                "speaker_roster_status": SpeakerCandidateClassifier.rosterDiagnosticStatus(
                    subjectSelected: selected != nil, caregiverProfileCount: caregiverProfiles.count,
                    compatibleCaregiverVoiceCount: compatibleCaregiverProfiles.count),
                "speaker_candidate_scope": "all_compatible_caregivers_plus_selected_subject",
                // Retain legacy relationship diagnostics for old JSONL consumers; these
                // fields describe relationships only and no longer gate matching.
                "speaker_relationship_count": subjectRelationships.count,
                "speaker_linked_profile_count": linkedCaregiverProfiles.count,
                "speaker_linked_current_model_voice_count": compatibleLinkedVoiceCount,
                "speaker_unlinked_current_model_voice_count": compatibleCaregiverProfiles.count - compatibleLinkedVoiceCount,
                "speaker_caregiver_profile_count": caregiverProfiles.count,
                "speaker_caregiver_current_model_voice_count": compatibleCaregiverProfiles.count,
                "speaker_subject_current_model_voice_available": personEntries.isEmpty ? false : true,
                "speaker_hop_s": SpeakerCriteria.hopS, "speaker_max_span_s": SpeakerCriteria.maxSpanS,
                "speaker_self_threshold": SpeakerCriteria.selfThreshold, "speaker_short_window_ms": SpeakerCriteria.shortWindowMs,
                "speaker_rel_min_score": SpeakerCriteria.relMinScore, "speaker_rel_margin": SpeakerCriteria.relMargin,   // self_by_speaker_rel（v1.11〜）
                "speaker_qos": audio.speaker?.qosName ?? "", "speaker_compute_units": audio.speaker?.unitsName ?? ""]   // 確かめる用の切り替え（v1.10.3〜）
    }

    private func startSession() async {
        guard await startCamera() else { return }
        // 話者の区別（v1.10〜）：設定でオンで、モデルがあるときだけ
        audio.speaker = UserDefaults.standard.bool(forKey: "speakerRecord") ? SpeakerFeed() : nil
        speakerOn = audio.speaker != nil
        PersonStore.shared.speakerInSession = speakerOn
        audio.speaker?.onEmbedding = { [weak self] endMs, endAt, span, timing, f0r, e in
            Task { @MainActor in self?.speakerResult(endMs: endMs, endAt: endAt, spanS: span, timing: timing, f0Ratio: f0r, embedding: e) }
        }
        // モデルを読み込んだら、どこで動かす予定かを記録に書く（v1.10.2〜、iPhone で Neural Engine を使っているかを確かめる）
        // v1.10.3〜：モデルはアプリの中で1回だけ読み込む。cached：前に読み込んだものを使った（load_ms はそのときの読み込みにかかった時間）
        audio.speaker?.onModel = { [weak self] plan, units, loadMs, cached in
            Task { @MainActor in
                guard let self, self.running else { return }
                var e = EventRecord(tMs: Self.nowMs(), kind: "speaker_model", value: .text(SpeakerCriteria.model))
                e.computeUnits = units; e.loadMs = loadMs.map { ($0 * 10).rounded() / 10 }; e.plan = plan; e.cached = cached
                self.logger.write(e)
            }
        }
        PersonStore.shared.onSpeakerEnroll = { [weak self] id, consent in self?.startSpeakerEnroll(id, consentBy: consent) ?? false }
        PersonStore.shared.onSpeakerEnrollStop = { [weak self] in self?.stopSpeakerEnroll() }
        let usingXiao = usingXiaoInput
        let inputHeader: [String: Any] = usingXiao
            ? (UserDefaults.standard.bool(forKey: "xiaoDirect") ? ["input_source": "xiao_http_direct_v0"] : ["input_source": "xiao_http_v0", "xiao_receiver_host": UserDefaults.standard.string(forKey: "xiaoReceiverHost") ?? ""])
            : ["input_source": "iphone_camera_microphone"]
        do {
            try logger.start(camera: camera.lens, personId: PersonStore.shared.selectedID, mirrored: camera.analysisMirrored,
                             extra: speakerHeader()
                                .merging(markDetailsHeader(), uniquingKeysWith: { a, _ in a })
                                .merging(inputHeader, uniquingKeysWith: { a, _ in a }))
        } catch {
            status = "記録を始められませんでした: \(error.localizedDescription)"
            return
        }
        if usingXiao {
            xiaoPendingReplacementCount = 0
            xiaoPreviewUpdates = 0
            xiaoBatchSkippedCount = 0
            print("[xiao-trial] stage=start_ms value=\(Self.nowMs()) queue_replace_timestamps=1")
        }
        // 前の観察の音の区間・待っていたコマを持ち越さない（記録するコマは、このあと recordingFlag を立ててから入る）
        xiaoAVQueue.sync { resetXiaoJoinOnQueue() }
        if usingXiao { xiaoFrameAdmission.open() } else { xiaoFrameAdmission.close() }
        recordingFlag.set(true)   // ここからのコマを記録・判定する
        previewFace = nil
        // 端末の熱の状態（v1.18〜）：始めたときと、変わるたびに記録に書く
        if thermalObserver == nil {
            thermalObserver = NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.writeThermal() }
            }
        }
        var note = ""
        micOn = usingXiao ? false : await AVAudioApplication.requestRecordPermission()
        if usingXiao { note = "（Mac経由でXIAOの入力を待っています）" }
        if micOn {
            do {
                try audio.start()
                // 音の設定（v1.10.2〜）：同じ端末やスピーカーの音を打ち消していないかを記録から確かめるため
                var e = EventRecord(tMs: Self.nowMs(), kind: "audio_session", value: .text(audio.sessionSummary.category))
                e.audio = audio.sessionSummary
                logger.write(e)
            } catch { micOn = false; note = "（マイクを使えませんでした。声は記録していません）" }
        } else if !usingXiao {
            note = "（マイクの許可がないため、声は記録していません）"
        }
        audioInputAvailable = micOn
        hadMicrophoneInput = micOn
        sessionReview = nil
        resetLive()
        scene = nil; markMessage = nil
        savedMarkCount = 0; savedSceneCount = 0; savedFamilyNoteCount = 0
        unconfirmedFamilyNoteCount = 0; unknownFamilyReviewCount = 0
        currentRecordingId = logger.activeRecordingTarget()?.recordingId
        familyNoteMessage = nil
        if pendingManualSaves.isEmpty { manualSaveMessage = nil }
        diffCount = 0
        graph.reset()
        link.headTurns = []   // 見る側の「直近の顔の向き」は、セッションごと
        sessionStartHost = CACurrentMediaTime()
        todayBaseline = nil; todayVoice = nil; resaveAccepted = false
        sessionStartMs = Self.nowMs()
        face.setPreferred(nil)
        voiceCarry = nil; voiceCarryOwner = nil
        PersonStore.shared.onVoiceRestart = { [weak self] id in self?.restartVoiceFromSettings(id) ?? false }
        voiceBox.setPitchRange(median: nil, iqr: nil, fromT: 0)   // 保存した声の普段の範囲は、applySaved で使い始める
        resetBaseline()   // 普段（設定の長さ）も自動で始める
        loadVoiceCarry()  // 途中まで集めた声の普段があれば、続きから（v1.7〜）
        applySaved()   // 保存した普段があれば、その普段ですぐ比べ始める（今日の普段はうしろで黙って記録する）
        running = true
        PersonStore.shared.inSession = true
        writeThermal()   // 始めたときの端末の熱の状態（v1.18〜）
        gapLast = nil; gapNotes = []
        // 前に同じ組み合わせのとき家族が付けた印（v1.13〜）：同じ人のこれまでの記録から、裏で数える
        pastMarks = PastMarks(); markCombos = [:]
        if let pid = PersonStore.shared.selectedID {
            let current = logger.fileName, dir = SessionStore.dir
            beginWork("past_marks")
            Task { [weak self] in
                // いちばん低い優先度で（v1.20〜。これまでの記録をすべて読むので、カメラ・解析の邪魔をしないように）
                let loaded = await Task.detached(priority: .background) { PastMarks.load(personID: pid, dir: dir, except: current) }.value
                self?.endWork("past_marks")
                guard let self, self.running, self.logger.fileName == current else { return }
                var merged = loaded
                for (_, v) in self.markCombos.sorted(by: { $0.key < $1.key }) { merged.add(combo: v.combo, value: v.value, detail: v.detail) }
                self.pastMarks = merged
            }
        }
        sessionStartedAt = Date()
        // 記録していないときに設定の「人」で「声の普段を取り直す」を押していたら、このセッションで集め直す（1回だけ。途中で閉じたら古い声の普段のまま）
        if let p = PersonStore.shared.selected, p.voiceRetakePending {
            PersonStore.shared.setVoiceRetakePending(p.id, false)
            if restartVoice() { PersonStore.shared.voiceRestarting = p.id }
        }
        status = "記録しています: \(logger.fileName ?? "-")" + note
        UIApplication.shared.isIdleTimerDisabled = true
    }

    private func resumeSession() async {
        guard !cameraActive, await startCamera() else { return }
        if micOn {
            do { try audio.start(); audioInputAvailable = true; hadMicrophoneInput = true }
            catch { audioInputAvailable = false }
        }
        UIApplication.shared.isIdleTimerDisabled = true
    }

    /// ファイルを閉じて、要約を sessions.jsonl に足す
    private func finalizeSession(endReason: String) {
        // MediaPipe結果の受付を先に閉じる。close と同時に到着した結果は
        // admission lock で振り分け、受理済みの enqueue は xiaoAVQueue の barrier より前に並ぶ。
        xiaoFrameAdmission.close()
        recordingFlag.set(false)
        // XIAO：音声を待っていたコマを、判定（interruptVoiceOn など）とファイルを閉じる前に書く。
        // stopCamera のあとに呼ばれることがある（activeInputIsXiao が false でも、待ちがあれば出す）
        flushXiaoJoin()
        cancelCues()   // 試すモードの途中なら、やめる（v1.18〜）
        if running {
            if activeInputIsXiao {
                print("[xiao-trial] stage=end_ms value=\(Self.nowMs()) batch_skipped=\(xiaoBatchSkippedCount) preview_updates=\(xiaoPreviewUpdates) queue_replaced=\(xiaoPendingReplacementCount)")
            }
            engine.interruptVoiceOn(endReason: .recordingEnded)
            if engine.processedT.isFinite {
                updateDifferences(latestT: engine.processedT, faceReadable: faceReadable)
            }
            stopSpeakerEnroll()   // 途中まで集めた声の登録は残す（取り直しなら捨てる）
            engine.coDet.flush(); writeCoChanges(atEnd: true)   // 続いている重なりのできごと（v1.12〜）
            engine.coDet = CoChangeDetector(); eyesRatio.reset()
            PersonStore.shared.speakerInSession = nil
            saveVoicePartial()   // 途中まで集めた声の普段は、次のセッションで続きから（v1.7〜）
            voiceCarry = nil; voiceCarryOwner = nil
            running = false
            markDetailPrompt = nil; markCombos = [:]
            video.configure(enabled: false, interval: VideoSender.fastest)   // 記録していない間は映像を送らない（v1.11.1〜。カメラは動いたままのことがある）
            videoSending = false
            PersonStore.shared.inSession = false
            sessionStartedAt = nil
            baselineSec = nil; baselineReady = false; differences = []; diffTargets = []; diffItems = []; insufficient = []
            comparing = nil; savedFromMs = nil; savedBaselineCamera = nil; savedBaselineUsesOtherCamera = false
            activeSavedFaceBaseline = nil; askResave = false; todayBaseline = nil; todayShown = false
            missingInSaved = []; missingFilled = false; flatMetrics = []; geoWaitingToday = false
            todayVoice = nil; resaveAccepted = false; comparingVoice = nil; usedFace = nil; usedVoice = nil; voiceSec = nil; otherVoice = false; selfVoiceNow = false
            voiceWait = nil; voiceSpreadWide = false; voiceRetake = false; voiceRetaking = false; speakerEnrollNote = nil
            speakerOther.clear(); otherVoiceSourceLogged = nil; speakerLast = nil; otherVoiceBySpeaker = false
            PersonStore.shared.voiceRestarting = nil
            liveZ = [:]; liveDiffs = []; link.baseline = nil; link.headTurns = []
            scene = nil; markMessage = nil
            if let finished = logger.finishWithCounts(endReason: endReason) {
                let s = finished.summary
                var summarySaved = false
                var summarySaveError: String?
                do {
                    try SessionStore.append(s)
                    status = "記録を整理しました: \(s.file)"
                    summarySaved = true
                } catch {
                    status = "記録の要約を保存できませんでした: \(error.localizedDescription)"
                    summarySaveError = error.localizedDescription
                }
                let source = SessionStore.dir.appendingPathComponent(s.file)
                var familyNotes: Int?
                var unconfirmed: Int?
                var reviewUnknown: Int?
                do {
                    let family = try FamilyRecordFile.load(for: source).filter { $0.recordKind == "family_note" }
                    familyNotes = family.count
                    unconfirmed = family.filter { $0.reviewStatus == "unconfirmed" }.count
                    reviewUnknown = family.filter { $0.reviewStatus == nil }.count
                } catch { familyNotes = nil; unconfirmed = nil; reviewUnknown = nil }
                sessionReview = SessionReviewOutcome(summary: s, audioRows: finished.audioRows,
                    speakerRows: finished.speakerRows, hadMicrophoneInput: hadMicrophoneInput,
                    familyNotes: familyNotes, unconfirmedFamilyRecords: unconfirmed,
                    unknownFamilyReviewRecords: reviewUnknown, summarySaved: summarySaved,
                    summarySaveError: summarySaveError,
                    pendingManualWrites: pendingManualSaves.values.filter { $0.recordingId == String(s.startedMs) }.count)
            }
            sessions = SessionStore.load()
        }
    }

    /// 前回、要約を作る前に終了されたファイルを整理する（重いので裏のスレッドで）
    private func recoverMissing() {
        sessions = SessionStore.load()
        let current = logger.fileName
        beginWork("recover_missing")
        Task { [weak self] in
            defer { self?.endWork("recover_missing") }
            let list = await Task.detached(priority: .background) {   // v1.20〜：いちばん低い優先度で
                SessionStore.recoverMissing(except: current) > 0 ? SessionStore.load() : nil
            }.value
            if let list { self?.sessions = list }
        }
    }

    private func startCamera(localPreview: Bool = false) async -> Bool {
        let useXiao = !localPreview && usingXiaoInput
        if cameraActive && activeInputIsXiao == useXiao { return true }
        if cameraActive { stopCamera() }
        if !useXiao {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                status = "カメラの許可がありません（設定アプリから許可してください）"
                return false
            }
        }
        // 解析に渡す映像の向き・鏡（v1.6.1〜）：鏡なら記録の値を直す。横長の映像が届いたら回転を決め直す
        // コマが来なくなる理由（v1.19〜）：回転の組み直し・カメラの割り込み
        camera.onRotationChange = { [weak self] _ in MainActor.assumeIsolated { self?.noteGap("rotation") } }
        camera.onInterruption = { [weak self] reason in MainActor.assumeIsolated { self?.cameraInterrupted(reason) } }
        face.onImageSize = { [weak camera] s in camera?.checkPortrait(s) }
        do {
            try face.load()
            if useXiao {
                lensInUse = nil
            } else {
                lensInUse = try camera.configureIfNeeded(lens: CameraLens.selected)
            }
        } catch {
            status = "カメラを使えませんでした: \(error.localizedDescription)"
            return false
        }

        let face = self.face, audio = self.audio, logger = self.logger, voiceBox = self.voiceBox
        let recordingFlag = self.recordingFlag
        // 1コマを記録に書き、画面・判定（update）をする関数を返す。a：そのコマの音（iPhone のマイクは audio.current、
        // XIAO は撮影時刻で対応付けた区間）。XIAO のコマは xiaoAVQueue、iPhone のカメラのコマは MediaPipe のスレッドで呼ぶ
        let handleFrame: (FaceAnalyzer.Result, AudioAnalyzer.Snapshot) -> @MainActor () -> Void = { [weak self] r, a in
            // 撮影時刻（端末の起動からの時計）を、epoch ms に直す
            let ageSec = CACurrentMediaTime() - Double(r.captureMs) / 1000
            let tMs = Int64((Date().timeIntervalSince1970 - ageSec) * 1000)
            let round1 = { (x: Double) in (x * 10).rounded() / 10 }
            let round4 = { (x: Double) in (x * 10000).rounded() / 10000 }
            // 本人の声か（記録に書いた値と同じもので決める：表情の数値は 0.001、yaw は 0.1 に丸めたもの）
            let bsD = r.face ? r.blendshapes.mapValues { (Double($0) * 1000).rounded() / 1000 } : [:]
            // 声の大きさ・高さは、記録に書く値（JSON の Float の書き方）と同じ Double にする（振り返りレポートと同じ値で決めるため）
            let num = { (f: Float?) in f.flatMap { Double("\($0)") } }
            let dec = voiceBox.add(t: Double(tMs) / 1000, face: r.face, yaw: r.pose.map { round1($0.yaw) },
                                   bs: bsD, rms: num(a.rmsDb), f0: num(a.f0Hz), otherJaw: r.otherJaw)
            let voiceSelf = dec.voiceSelf, voiceFaceValid = dec.faceValid
            let r2 = { (x: Double?) in x.map { ($0 * 100).rounded() / 100 } }
            var frame = FrameRecord(tMs: tMs, face: r.face,
                                    bs: r.face ? r.blendshapes : nil, pts: r.face ? r.keyPoints : nil,
                                    rmsDb: a.rmsDb, f0Hz: a.f0Hz, procMs: r.procMs, latMs: r.latMs,
                                    yawDeg: r.pose.map { round1($0.yaw) }, pitchDeg: r.pose.map { round1($0.pitch) },
                                    rollDeg: r.pose.map { round1($0.roll) },
                                    faceCx: r.box.map { round4($0.cx) }, faceCy: r.box.map { round4($0.cy) },
                                    faceW: r.box.map { round4($0.w) }, voiceSelf: Nullable(voiceSelf))
            frame.audioAvailable = a.isAvailable   // 対応する音の区間があった（XIAO は audio_match == ok）
            if let match = a.match {   // XIAO：音の区間との対応（v0）
                frame.audioMatch = match.rawValue
                if match == .ok, let s = a.sampleStartMs, let captured = r.xiaoTrace?.capturedMs {
                    frame.audioTMs = s
                    frame.audioDtMs = Int(captured - s)
                }
            }
            if voiceSelf != nil {
                frame.voiceSelfReason = dec.reason?.rawValue
                frame.voiceCorr = r2(dec.corr); frame.voiceCorrOther = r2(dec.corrOther); frame.voiceMatch = dec.match?.rawValue
            }
            frame.otherJawOpen = r.otherJaw
            frame.geo = r.geo; frame.geoPts = r.geoPts   // 顔の点の距離（v1.15〜）
            if let trace = r.xiaoTrace {
                frame.xiaoDeviceId = trace.deviceID
                frame.xiaoSeq = trace.seq
                frame.xiaoCapturedMs = trace.capturedMs
                frame.xiaoMacReceivedMs = trace.macReceivedMs
                frame.xiaoPhoneReceivedMs = trace.phoneReceivedMs
                frame.xiaoAnalysisStartedMs = r.analysisStartedMs
                frame.xiaoAnalysisCompletedMs = r.analysisCompletedMs
                frame.xiaoFetchToAnalysisMs = r.fetchToAnalysisMs
            }
            // ファイルが開いていないとき・記録の開始より前のコマは書かれない
            logger.write(frame, notBefore: tMs)
            let reason = dec.reason
            return { @MainActor in self?.update(r, audio: a, tMs: tMs, voiceSelf: voiceSelf, voiceFaceValid: voiceFaceValid, voiceReason: reason) }
        }
        xiaoHandleFrame = handleFrame
        face.onResult = { [weak self] r in
            // 記録を始める前（だれを記録しますか）：顔が映っているかだけを見る。記録・声の判定・見る側には流さない（v1.11.1〜）
            guard recordingFlag.get() else {
                let found = r.face
                Task { @MainActor in
                    self?.previewFrame(face: found)
                    self?.recordFaceRegistrationResult(r)
                }
                return
            }
            if let trace = r.xiaoTrace, let startMs = self?.sessionStartMs, trace.capturedMs < startMs { return }
            if let trace = r.xiaoTrace, let completedMs = r.analysisCompletedMs {
                let startedMs = r.analysisStartedMs ?? completedMs
                let fetchToAnalysisLabel = r.fetchToAnalysisMs.map { String($0) } ?? "unknown"
                print("[xiao-frame] device=\(trace.deviceID) stage=analysis_done seq=\(trace.seq) captured_ms=\(trace.capturedMs) started_ms=\(startedMs) completed_ms=\(completedMs) fetch_to_analysis_ms=\(fetchToAnalysisLabel)")
            }
            // XIAO：音の区間が届くまで待ってから記録・判定する（JPEG の解析・プレビューは待たない）
            if let trace = r.xiaoTrace {
                self?.enqueueXiaoJoin(r, capturedMs: trace.capturedMs)
                return
            }
            let apply = handleFrame(r, audio.current)
            Task { @MainActor in apply() }
        }
        audio.onBlocks = { [weak logger] t, step, db in logger?.write(AudioRecord(tMs: t, blockMs: step, rmsDb: db), notBefore: t) }
        let video = self.video, link = self.link
        video.onJPEG = { [weak link] d in link?.sendVideo(d) }
        camera.onFrame = { [weak face, weak video] sb, analysisMirrored in
            guard !useXiao else { return }
            face?.process(sb, analysisMirrored: analysisMirrored)
            video?.offer(sb)
        }
        if link.onViewerEventWithID == nil {
            link.onViewerEventWithID = { [weak self] e, name, corrected, viewerID in
                self?.applyViewerEvent(e, by: name, clockCorrected: corrected, viewerID: viewerID)
            }
        }
        if link.onViewerFamilyNote == nil {
            link.onViewerFamilyNote = { [weak self] note, name, viewerID in
                self?.applyViewerFamilyNote(note, by: name, viewerID: viewerID)
            }
        }

        resetLive()
        activeInputIsXiao = useXiao
        if useXiao {
            cameraActive = true
            xiaoModeActive = true
            cameraInterruptionReason = nil
            xiaoReceiver.start(host: UserDefaults.standard.string(forKey: "xiaoReceiverHost") ?? "")
        } else {
            xiaoReceiver.stop()
            xiaoPreviewImage = nil
            xiaoModeActive = false
            camera.start()
            cameraActive = true
        }
        cameraInterruptionReason = nil
        return true
    }

    /// 記録を始める前の画面の「顔が映っています／映っていません」。ちらつかないよう、0.7秒見つからなければ「映っていません」
    private func previewFrame(face found: Bool) {
        guard !running else { return }
        let now = CACurrentMediaTime()
        if found { lastPreviewFaceHost = now }
        let v = now - lastPreviewFaceHost < 0.7
        if previewFace != v { previewFace = v }
    }

    private func stopCamera() {
        guard cameraActive else { return }
        if faceRegistrationAccumulator != nil { finishFaceRegistrationScan(outcome: .interrupted) }
        xiaoReceiver.stop()
        camera.stop()
        cameraActive = false
        activeInputIsXiao = false
        xiaoModeActive = false
        xiaoPreviewImage = nil
        previewFace = nil; lastPreviewFaceHost = -.infinity
        mesh = nil; faceShape = nil; faceReadable = true
        // XIAO：記録中なら、待っていたコマはこのあとの finalizeSession で書く（ここでは捨てない）。記録していなければ空にする
        if !running { xiaoAVQueue.async { [weak self] in self?.resetXiaoJoinOnQueue() } }
    }

    /// 画面の数字・網目・顔の絵・グラフを、今から数え直す
    private func resetLive() {
        latestAnalysisAt = nil
        recentEndedChanges = []
        diffItems = []
        f0MeasurementAt = nil
        audioLevelHistory = AudioLevelHistory()
        speakerCandidateIntervals = []
        latestFaceMeasurementAt = nil
        frames = 0; faceFrames = 0; procSum = 0; procN = 0; latSum = 0; meshLagSum = 0; meshN = 0
        faceRatio = nil; fps = nil; procMs = nil; latMs = nil
        mesh = nil; meshLagMs = nil
        faceShape = nil; shapeSmooth = [:]; lastShapeT = -.infinity
        startHost = CACurrentMediaTime()
        lastAudioAtEngine = 0; lastAudioSampleStartMsEngine = nil; recentFace = []
        lastBlinkT = -.infinity; squintPending = []
        faceReadable = true
        faceCount = nil; faceCountPending = nil; facesCheck = nil; analyzedRatio = nil
        pitchCoverage.reset(); pitchRatio = nil
        head.reset()   // カメラを止めていた間の向きは分からないので、今から数え直す（最初に決まった向きは記録しない）
    }

    private func recordAudioLevel(at: CFTimeInterval, rmsDB: Float) {
        guard cameraActive, audioInputAvailable else { return }
        audioLevelHistory.append(at: at, rmsDB: rmsDB)
    }

    /// 設定で「カメラ」を変えた。記録中なら、切り替えたことを記録し、普段を取り直す
    /// （広角と超広角では顔の大きさ・歪みが違い、表情の数値が変わるので、前の普段とは比べない）
    func applyLens() {
        guard cameraActive else { return }   // 止まっているときは、次にカメラを始めるときに使う
        do {
            let requested = CameraLens.selected
            let target = requested.available ? requested : .wide
            let before = camera.lens
            guard target != before else { return }
            // Never let one registration sample contain results from two cameras.
            if faceRegistrationAccumulator != nil {
                finishFaceRegistrationScan(outcome: .interrupted)
            }
            previewFace = nil
            lastPreviewFaceHost = -.infinity
            let used = try camera.switchLens(CameraLens.selected)
            lensInUse = used
            cameraInterruptionReason = nil
            guard used != before else { return }
            let captureCutoff = Int((CACurrentMediaTime() * 1000).rounded())
            minimumCurrentCameraCaptureMs = captureCutoff
            face.acceptResultsCaptured(from: captureCutoff)
            guard running else { return }
            var e = EventRecord(tMs: Self.nowMs(), kind: "camera", value: .text(used.label))
            e.camera = used.rawValue
            e.mirrorCorrected = camera.analysisMirrored
            e.orientationVersion = CameraManager.orientationVersion
            logger.write(e)
            head.reset()
            latestAnalysisAt = nil; latestFaceMeasurementAt = nil
            faceShape = nil; shapeSmooth = [:]; lastShapeT = -.infinity; mesh = nil
            faceReadable = false; faceCount = nil; faceCountPending = nil; facesCheck = nil; analyzedRatio = nil
            recentFace = []; lastBlinkT = -.infinity; squintPending = []
            // The person-level expression baseline remains fixed across lens changes.
            face.setPreferred(nil)
            baselineWait = "デフォルト基準線を維持して比較中"
            showMessage("カメラを\(used.label)にしました。デフォルト顔基準線を維持して比較します")
        } catch {
            status = "カメラを切り替えられませんでした: \(error.localizedDescription)"
        }
    }

    /// 設定で普段の長さを変えた。普段を記録している途中なら、今の記録にすぐ使う（数えた分はそのまま）。
    /// 記録し終えていれば、次に普段を記録するとき（取り直す・次のセッション）から使う
    func applyBaselineLength() {
        guard running, !baselineReady else { return }
        baselineTarget = Self.selectedBaselineSeconds
    }

    /// 普段を取り直す：保存した普段で比べていても、それをやめて今日の普段を画面に出して取り直す。
    /// 取り終えたら、選んだ人に保存した普段があれば「この普段で保存し直しますか？」と聞く
    /// 「普段を取り直す」で選ぶもの（v1.9.2〜）
    enum RestartPart: String, CaseIterable, Identifiable {
        case face = "表情だけ", voice = "声だけ", both = "両方"
        var id: String { rawValue }
    }

    func restart(_ part: RestartPart) {
        switch part {
        case .face: restartBaseline(keepVoice: true)
        case .voice: restartVoice()
        case .both: restartBaseline()
        }
    }

    // MARK: 話者の区別（v1.10〜、記録に書くだけ。画面には出さない）

    /// 埋め込みを1つ求めた：登録した人ごとの似ている度合いを記録に書き、声の登録を集めていれば足す
    private func speakerResult(endMs: Int64, endAt: CFTimeInterval, spanS: Double, timing: SpeakerTiming, f0Ratio: Double?, embedding e: [Float]) {
        guard running, speakerOn else { return }
        let selID = PersonStore.shared.selectedID
        let caregiverProfiles = CaregiverStore.shared.voiceSpeakerProfiles()
        let caregiverIDs = Set(caregiverProfiles.filter { $0.speaker?.model == SpeakerCriteria.model }.map(\.id))
        var scores: [String: Double] = [:]
        for p in PersonStore.shared.people where p.id == selID {
            guard let s = p.speaker, s.model == SpeakerCriteria.model else { continue }
            scores[p.id] = (SpeakerMath.cosine(e, s.embedding) * 1000).rounded() / 1000
        }
        for caregiver in caregiverProfiles where caregiverIDs.contains(caregiver.id) {
            guard let speaker = caregiver.speaker, speaker.model == SpeakerCriteria.model else { continue }
            scores[caregiver.id] = (SpeakerMath.cosine(e, speaker.embedding) * 1000).rounded() / 1000
        }
        let r1 = { (x: Double) in (x * 10).rounded() / 10 }
        let windowMs = Int((spanS * 1000).rounded())
        let selScore = selID.flatMap { scores[$0] }
        let others = scores.filter { $0.key != selID }.map(\.value)
        let selfBy = SpeakerMath.selfBySpeaker(score: selScore)
        let selfRel = SpeakerMath.selfBySpeakerRel(score: selScore, others: others)   // v1.11〜：「本人以外の声」はこちらで
        var roles: [String: SpeakerRegistrationRole] = [:]
        if let selID, scores[selID] != nil { roles[selID] = .subject }
        for caregiverID in caregiverIDs where scores[caregiverID] != nil { roles[caregiverID] = .caregiver }
        let decision = SpeakerCandidateClassifier.classifyForSubject(scores: scores, roles: roles, subjectID: selID,
            caregiverIDs: caregiverIDs, windowMs: windowMs,
            minimumWindowMs: SpeakerCriteria.shortWindowMs, minimumScore: SpeakerCriteria.relMinScore,
            margin: SpeakerCriteria.relMargin, subjectThreshold: SpeakerCriteria.selfThreshold)
        let wallEndAt = Double(endMs) / 1000
        speakerCandidateIntervals.append(SpeakerCandidateInterval(startAt: max(0, endAt - spanS), endAt: endAt,
            kind: decision.kind, personID: decision.personID, wallStartAt: wallEndAt - spanS, wallEndAt: wallEndAt))
        if let sessionID = currentRecordingId {
            link.sendSpeakerCandidate(LiveSpeakerCandidate(
                id: "\(sessionID):\(endMs):\(windowMs)", sessionID: sessionID,
                startMs: endMs - Int64(windowMs), endMs: endMs,
                status: decision.kind == .unknown ? "unknown" : "candidate", kind: decision.kind,
                candidateID: decision.personID, method: decision.method))
        }
        let newest = speakerCandidateIntervals.last?.endAt ?? endAt
        speakerCandidateIntervals.removeAll { $0.endAt < newest - 120 }
        if speakerCandidateIntervals.count > 300 { speakerCandidateIntervals.removeFirst(speakerCandidateIntervals.count - 300) }
        speakerOther.add(tMs: endMs, windowMs: windowMs, selfBySpeaker: selfRel)
        speakerLast = selScore.map { ($0, others.max(), windowMs) }
        logger.write(SpeakerRecord(tMs: endMs, windowMs: Int((spanS * 1000).rounded()), scores: scores,
                                   calcMs: r1(timing.calcMs), model: SpeakerCriteria.model,
                                   f0Ratio: f0Ratio.map { ($0 * 100).rounded() / 100 },
                                   fbankMs: r1(timing.fbankMs), predictMs: r1(timing.predictMs), waitMs: r1(timing.waitMs),
                                   selfBySpeaker: Nullable(selfBy), selfBySpeakerRel: Nullable(selfRel),
                                   candidateStatus: decision.kind == .unknown ? "unknown" : "candidate", candidateKind: decision.kind.rawValue,
                                   candidatePersonId: decision.personID, candidateMethod: decision.method,
                                   candidateInputSourceId: audio.inputSourceID, acquisitionStatus: audioInputAvailable ? "microphone_input_available" : "input_unavailable"), notBefore: endMs)
        guard let en = speakerEnroll else { return }
        switch en.collect {
        case .voiced:
            _ = speakerTally.add(SpeakerSelfGate<Int>.Outcome.counted, seconds: min(spanS, SpeakerCriteria.hopS))
            addSpeakerEnroll(endMs: endMs, spanS: spanS, embedding: e)
        case .voiceSelf:   // 本人：そのまとまりのコマの voice_self が分かってから決める（v1.10.1〜）
            speakerGate.embedding(endMs: endMs, spanS: spanS, item: (endMs, spanS, e))
            drainSpeakerGate()
        }
    }

    /// 本人を登録しているとき、映像のコマごとの voice_self を入れる（update から）
    private func speakerGateFrame(tMs: Int64, voiceSelf: Bool?, reason: String?) {
        guard let en = speakerEnroll, en.collect == .voiceSelf else { return }
        speakerGate.frame(tMs: tMs, voiceSelf: voiceSelf, reason: reason)
        drainSpeakerGate()
    }

    private func drainSpeakerGate() {
        for r in speakerGate.ready(nowMs: Self.nowMs()) {
            // 途中で選んでいる人を変えたら、voice_self はほかの人のものなので数えない
            guard let en = speakerEnroll, en.collect == .voiceSelf, PersonStore.shared.selectedID == en.id else { continue }
            // 数えたら足した分と同じ長さを、理由ごとに足す。計算した声が5秒増えるごとにも1行（v1.10.3〜。数えた声が5秒に届かなくても取りこぼしが分かるように）
            let crossed = speakerTally.add(r.outcome, seconds: min(r.item.spanS, SpeakerCriteria.hopS))
            if r.outcome == .counted {
                addSpeakerEnroll(endMs: r.item.endMs, spanS: r.item.spanS, embedding: r.item.embedding, computedCrossed: crossed)
            } else if crossed {
                writeEnrollProgress(en, tMs: r.item.endMs, score: nil)
            }
        }
    }

    private func addSpeakerEnroll(endMs: Int64, spanS: Double, embedding e: [Float], computedCrossed: Bool = false) {
        guard var en = speakerEnroll else { return }
        // 0.5秒ごとなので、重ならない分だけ数える
        let score = SpeakerMath.addWithProgress(&en.partial, embedding: e, spanS: min(spanS, SpeakerCriteria.hopS))
        speakerEnroll = en
        // たまった秒数が5秒増えるごと（v1.10.1〜）、または本人の登録で計算した声が5秒増えたとき（v1.10.3〜、score なしのこともある）
        if score != nil || computedCrossed { writeEnrollProgress(en, tMs: endMs, score: score) }
        let sec = Int(en.partial.validS)
        if PersonStore.shared.speakerEnrollSec != sec { PersonStore.shared.speakerEnrollSec = sec }
        let name = PersonStore.shared.people.first { $0.id == en.id }?.displayName ?? ""
        if en.partial.validS >= SpeakerCriteria.enrollTargetS {
            let done = SpeakerMath.finish(en.partial, now: Self.nowMs())
            PersonStore.shared.setSpeaker(en.id, done)
            writeEnrollProgress(en, tMs: Self.nowMs(), score: nil, final: true)
            showSpeakerDone("\(name)の声を\(en.retake ? "登録し直しました" : "登録しました")")
            speakerEnroll = nil; speakerGate.clear(); PersonStore.shared.speakerEnrolling = nil
        } else {
            setSpeakerProgress(name: name, sec: sec)
            if !en.retake, sec != speakerEnrollSavedSec {   // 初めての登録は、途中の分を1秒ごとに残す（取り直しは、たまるまで今の登録を残し、途中の分は残さない）
                speakerEnrollSavedSec = sec
                PersonStore.shared.setSpeakerPartial(en.id, en.partial)
            }
        }
    }

    /// 記録の speaker_enroll_progress（埋め込みは書かない）。本人を登録しているときは、計算した声と数えなかった理由ごとの秒数も（v1.10.3〜）。
    /// final：登録し終えた・止めた・記録を閉じたときの最後の1行（score は無い）
    private func writeEnrollProgress(_ en: (id: String, partial: SpeakerEnrollPartial, retake: Bool, collect: SpeakerEnrollCollect),
                                     tMs: Int64, score: Double?, final: Bool = false) {
        var ev = EventRecord(tMs: tMs, kind: "speaker_enroll_progress", value: nil)
        ev.personId = en.id; ev.validS = (en.partial.validS * 10).rounded() / 10; ev.score = score
        if en.collect == .voiceSelf {
            let r1 = { (x: Double) in (x * 10).rounded() / 10 }
            ev.computedS = r1(speakerTally.computedS); ev.notSelfS = r1(speakerTally.notSelfS)
            ev.noF0S = r1(speakerTally.noF0S); ev.noFramesS = r1(speakerTally.noFramesS)
        }
        if final { ev.final = true }
        logger.write(ev)
    }

    /// 撮る側の「いま」の進み具合（docs/wording-guide.md）
    private func setSpeakerProgress(name: String, sec: Int) {
        let t = "\(name)の声を集めています（\(sec)/\(Int(SpeakerCriteria.enrollTargetS))秒）。黙っている間は数えません"
        if speakerEnrollNote != t { speakerEnrollNote = t }
    }

    private func showSpeakerDone(_ msg: String) {
        speakerEnrollNote = msg
        Task {
            try? await Task.sleep(for: .seconds(5))
            if speakerEnrollNote == msg { speakerEnrollNote = nil }
        }
    }

    /// 設定の「人」で「声を登録する」：記録中で話者の区別がオンなら、その人の声の登録を集め始める。
    /// 選んでいる人（本人）なら、本人の声とされた時間だけを集める（v1.10.1〜）
    private func startSpeakerEnroll(_ id: String, consentBy: String) -> Bool {
        guard running, speakerOn, let p = PersonStore.shared.people.first(where: { $0.id == id }) else { return false }
        let now = Self.nowMs()
        let retake = p.speaker != nil
        let role: SpeakerRegistrationRole = PersonStore.shared.selectedID == id ? .subject : .caregiver
        let collect: SpeakerEnrollCollect = role == .subject ? .voiceSelf : .voiced
        var part = SpeakerEnrollPartial(model: SpeakerCriteria.model, sum: [], embeddings: 0, validS: 0, startedMs: now, consentBy: consentBy, consentMs: now,
                                        role: role, extractionMethod: SpeakerCriteria.extractionMethod)
        if !retake, let old = p.speakerPartial, old.model == SpeakerCriteria.model, !old.expired(now: now) {
            part = old; part.consentBy = consentBy; part.consentMs = now; part.role = role   // 続きから（同意はこのとき聞き直したもの）
        }
        speakerEnroll = (id, part, retake, collect)
        speakerEnrollSavedSec = -1
        speakerTally = SpeakerEnrollTally()
        speakerGate.clear()
        PersonStore.shared.speakerEnrollCollect = collect
        PersonStore.shared.speakerEnrollSec = Int(part.validS)
        var e = EventRecord(tMs: now, kind: "speaker_enroll", value: .text(retake ? "取り直し" : "登録"))
        e.personId = id   // 名前・同意した人は記録に書かない
        e.collect = collect.rawValue
        if collect == .voiceSelf { e.gateVersion = 3 }   // 数える決まり（v1.10.4〜 3：数える 0.5秒だけを見て、声の高さの範囲は見ない。2＝v1.10.3）
        logger.write(e)
        setSpeakerProgress(name: p.displayName, sec: Int(part.validS))
        return true
    }

    private func stopSpeakerEnroll() {
        if let en = speakerEnroll {
            if !en.retake, en.partial.embeddings > 0 { PersonStore.shared.setSpeakerPartial(en.id, en.partial) }
            if running { writeEnrollProgress(en, tMs: Self.nowMs(), score: nil, final: true) }
        }
        speakerEnroll = nil
        speakerGate.clear()
        PersonStore.shared.speakerEnrolling = nil
        if speakerEnrollNote?.hasSuffix("黙っている間は数えません") == true { speakerEnrollNote = nil }
    }

    /// 初期画面から記録者の声を登録する。既存のAudioAnalyzerのtapとSpeakerFeedを共有し、
    /// 記録中の音声取得や音声メモと同時には起動しない。
    func startCaregiverVoiceRegistration(_ caregiverID: String, consentBy: String) async {
        await startCaregiverVoiceCapture(caregiverID, kind: .registration, consentBy: consentBy)
    }

    /// 登録とは別の発声区間で候補を試す。識別精度の検証結果ではなく、モデルの候補出力を保存する。
    func startCaregiverVoiceIdentificationTest(_ caregiverID: String) async {
        await startCaregiverVoiceCapture(caregiverID, kind: .identificationTest, consentBy: nil)
    }

    func stopCaregiverVoiceCapture(cancelled: Bool = false, failed: Bool = false, reason: String? = nil) {
        guard let capture = caregiverVoiceCapture else {
            cancelCaregiverVoicePreparation(reason: reason ?? (cancelled ? "登録準備を中止しました" : "登録準備が中断されました"),
                                            cancelled: cancelled, failed: failed)
            return
        }
        caregiverVoiceCapture = nil
        caregiverVoiceFeed?.onEmbedding = nil
        caregiverVoiceFeed?.onModel = nil
        caregiverVoiceFeed = nil
        audio.speaker = nil
        if audio.isRunning { audio.stop() }
        audioInputAvailable = false
        if capture.kind == .registration, let attemptID = capture.attemptID {
            if let partial = capture.partial, partial.embeddings > 0 {
                CaregiverStore.shared.setSpeakerPartial(capture.caregiverID, partial)
            }
            let outcome: CaregiverVoiceAttemptOutcome = failed ? .failed : (cancelled ? .cancelled : .interrupted)
            CaregiverStore.shared.finishVoiceAttempt(attemptID, outcome: outcome, validS: max(0, capture.validS - capture.startingValidS),
                failureReason: reason ?? (cancelled ? nil : "登録を完了する前に中断しました"))
            caregiverVoiceCaptureStatus = CaregiverVoiceCaptureStatus(caregiverID: capture.caregiverID,
                phase: failed ? .failed : .interrupted, validS: capture.validS,
                message: reason ?? (cancelled ? "登録を中止しました。途中の取得時間は保存しました" : "登録が中断されました。途中の取得時間は保存しました"))
        } else if capture.kind == .identificationTest, let testID = capture.testID {
            saveCaregiverVoiceTest(capture, testID: testID, decision: nil)
            caregiverVoiceCaptureStatus = CaregiverVoiceCaptureStatus(caregiverID: capture.caregiverID,
                phase: .testFinished, validS: capture.validS, message: "十分な判定材料が得られず、不明として記録しました",
                test: CaregiverStore.shared.voiceSpeakerProfiles().first(where: { $0.id == capture.caregiverID })?.voiceTests.last)
        }
    }

    private func startCaregiverVoiceCapture(_ caregiverID: String, kind: ActiveCaregiverVoiceCapture.Kind,
                                            consentBy: String?) async {
        guard !running, !audio.isRunning, caregiverVoiceCapture == nil, caregiverVoicePreparationToken == nil else {
            caregiverVoiceCaptureStatus = .init(caregiverID: caregiverID, phase: .failed, validS: 0,
                message: "観察または別の音声取得中は開始できません")
            return
        }
        let preparationToken = UUID()
        caregiverVoicePreparationToken = preparationToken
        defer {
            if caregiverVoicePreparationToken == preparationToken {
                caregiverVoicePreparationToken = nil
                if pendingCaregiverVoicePreparation?.token == preparationToken { pendingCaregiverVoicePreparation = nil }
            }
        }
        guard let profile = CaregiverStore.shared.caregivers.first(where: { $0.id == caregiverID }) else {
            caregiverVoiceCaptureStatus = .init(caregiverID: caregiverID, phase: .failed, validS: 0, message: "記録者が見つかりません")
            return
        }
        if kind == .identificationTest, profile.speaker?.model != SpeakerCriteria.model {
            caregiverVoiceCaptureStatus = .init(caregiverID: caregiverID, phase: .failed, validS: 0, message: "先に声を登録してください")
            return
        }
        caregiverVoiceCaptureStatus = .init(caregiverID: caregiverID, phase: .preparing, validS: 0, message: "マイクと端末内の声解析を準備しています")
        let attemptID: String?
        let testID: String?
        var partial: SpeakerEnrollPartial?
        let now = Self.nowMs()
        switch kind {
        case .registration:
            guard let consentBy, !consentBy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let createdID = CaregiverStore.shared.beginVoiceAttempt(caregiverID: caregiverID, nowMs: now) else {
                caregiverVoiceCaptureStatus = .init(caregiverID: caregiverID, phase: .failed, validS: 0, message: "同意した人の名前を入力してください")
                return
            }
            attemptID = createdID; testID = nil
            if let existing = profile.speakerPartial, existing.model == SpeakerCriteria.model, !existing.expired(now: now) {
                var resumed = existing
                resumed.consentBy = consentBy.trimmingCharacters(in: .whitespacesAndNewlines)
                resumed.consentMs = now
                resumed.role = .caregiver
                partial = resumed
            } else {
                partial = SpeakerEnrollPartial(model: SpeakerCriteria.model, sum: [], embeddings: 0, validS: 0,
                    startedMs: now, consentBy: consentBy.trimmingCharacters(in: .whitespacesAndNewlines), consentMs: now,
                    role: .caregiver, extractionMethod: SpeakerCriteria.extractionMethod)
            }
        case .identificationTest:
            attemptID = nil; testID = UUID().uuidString.lowercased()
        }
        pendingCaregiverVoicePreparation = PendingCaregiverVoicePreparation(token: preparationToken,
            caregiverID: caregiverID, kind: kind, attemptID: attemptID, testID: testID)
        guard SpeakerEmbedder.bundledURL() != nil, let feed = SpeakerFeed() else {
            if let attemptID { CaregiverStore.shared.finishVoiceAttempt(attemptID, outcome: .failed, validS: 0, failureReason: "声の解析モデルを利用できません") }
            if let testID { saveCaregiverVoiceTestFailure(caregiverID: caregiverID, testID: testID, reason: "声の解析モデルを利用できません") }
            caregiverVoiceCaptureStatus = .init(caregiverID: caregiverID, phase: .failed, validS: 0, message: "端末内の声解析モデルを利用できません")
            return
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            if let attemptID { CaregiverStore.shared.finishVoiceAttempt(attemptID, outcome: .failed, validS: 0, failureReason: "マイクの許可がありません") }
            if let testID { saveCaregiverVoiceTestFailure(caregiverID: caregiverID, testID: testID, reason: "マイクの許可がありません") }
            caregiverVoiceCaptureStatus = .init(caregiverID: caregiverID, phase: .failed, validS: 0, message: "マイクの許可がありません")
            return
        }
        guard caregiverVoicePreparationToken == preparationToken else {
            return
        }
        let token = preparationToken
        caregiverVoiceCapture = ActiveCaregiverVoiceCapture(token: token, caregiverID: caregiverID, kind: kind,
            startedAtMs: Self.nowMs(), startingValidS: partial?.validS ?? 0,
            attemptID: attemptID, testID: testID, partial: partial)
        pendingCaregiverVoicePreparation = nil
        feed.onEmbedding = { [weak self] _, _, spanS, _, _, embedding in
            Task { @MainActor in self?.handleCaregiverVoiceEmbedding(token: token, spanS: spanS, embedding: embedding) }
        }
        feed.onModel = { [weak self] _, units, _, _ in
            Task { @MainActor in
                if units == "failed" { self?.caregiverVoiceModelFailed(token: token) }
                else { self?.caregiverVoiceModelReady(token: token) }
            }
        }
        caregiverVoiceFeed = feed
        audio.speaker = feed
        do {
            try audio.start()
            audioInputAvailable = true
            caregiverVoiceCaptureStatus = .init(caregiverID: caregiverID, phase: .preparing, validS: 0,
                message: "マイク入力中・端末内の声解析モデルを準備しています")
        } catch {
            audio.speaker = nil; caregiverVoiceFeed = nil; caregiverVoiceCapture = nil
            if let attemptID { CaregiverStore.shared.finishVoiceAttempt(attemptID, outcome: .failed, validS: 0, failureReason: error.localizedDescription) }
            if let testID { saveCaregiverVoiceTestFailure(caregiverID: caregiverID, testID: testID, reason: error.localizedDescription) }
            caregiverVoiceCaptureStatus = .init(caregiverID: caregiverID, phase: .failed, validS: 0,
                message: "マイクを開始できませんでした：\(error.localizedDescription)")
        }
    }

    private func caregiverVoiceModelFailed(token: UUID) {
        guard caregiverVoiceCapture?.token == token else { return }
        stopCaregiverVoiceCapture(failed: true, reason: "端末内の声解析モデルを読み込めませんでした")
    }

    private func cancelCaregiverVoicePreparation(reason: String, cancelled: Bool = false, failed: Bool = false) {
        guard let pending = pendingCaregiverVoicePreparation else {
            caregiverVoicePreparationToken = nil
            return
        }
        pendingCaregiverVoicePreparation = nil
        caregiverVoicePreparationToken = nil
        if let attemptID = pending.attemptID {
            let outcome: CaregiverVoiceAttemptOutcome = failed ? .failed : (cancelled ? .cancelled : .interrupted)
            CaregiverStore.shared.finishVoiceAttempt(attemptID, outcome: outcome, validS: 0, failureReason: reason)
        }
        if let testID = pending.testID { saveCaregiverVoiceTestFailure(caregiverID: pending.caregiverID, testID: testID, reason: reason) }
        caregiverVoiceCaptureStatus = .init(caregiverID: pending.caregiverID,
            phase: failed ? .failed : .interrupted, validS: 0, message: reason)
    }

    private func caregiverVoiceModelReady(token: UUID) {
        guard let capture = caregiverVoiceCapture, capture.token == token else { return }
        caregiverVoiceCaptureStatus = .init(caregiverID: capture.caregiverID,
            phase: capture.kind == .registration ? .registering : .testing,
            validS: capture.partial?.validS ?? capture.validS,
            message: capture.kind == .registration ? "声を集めています。話し続けてください" : "登録とは別のサンプルを取得しています")
    }

    private func handleCaregiverVoiceEmbedding(token: UUID, spanS: Double, embedding: [Float]) {
        guard var capture = caregiverVoiceCapture, capture.token == token else { return }
        guard spanS.isFinite, spanS > 0 else { return }
        switch capture.kind {
        case .registration:
            guard var partial = capture.partial else { return }
            _ = SpeakerMath.addWithProgress(&partial, embedding: embedding, spanS: min(spanS, SpeakerCriteria.hopS))
            capture.partial = partial
            capture.validS = partial.validS
            let second = Int(partial.validS)
            if second != capture.lastSavedSecond {
                capture.lastSavedSecond = second
                if let attemptID = capture.attemptID {
                    CaregiverStore.shared.updateVoiceAttempt(attemptID, validS: max(0, partial.validS - capture.startingValidS))
                }
                CaregiverStore.shared.setSpeakerPartial(capture.caregiverID, partial)
            }
            caregiverVoiceCapture = capture
            caregiverVoiceCaptureStatus = .init(caregiverID: capture.caregiverID, phase: .registering,
                validS: partial.validS, message: "声を集めています（\(Int(partial.validS.rounded(.down)))/\(Int(SpeakerCriteria.enrollTargetS))秒）。本人が話し続けてください")
            if partial.validS >= SpeakerCriteria.enrollTargetS, let attemptID = capture.attemptID {
                let enrollment = SpeakerMath.finish(partial, now: Self.nowMs())
                CaregiverStore.shared.setSpeaker(capture.caregiverID, enrollment)
                CaregiverStore.shared.setSpeakerPartial(capture.caregiverID, nil)
                CaregiverStore.shared.finishVoiceAttempt(attemptID, outcome: .succeeded,
                    validS: max(0, partial.validS - capture.startingValidS))
                finishCaregiverVoiceCapture(token: token)
                if let error = CaregiverStore.shared.persistenceError {
                    caregiverVoiceCaptureStatus = .init(caregiverID: capture.caregiverID, phase: .failed,
                        validS: partial.validS, message: "登録データを保存できませんでした：\(error)。保存を再試行してください")
                } else {
                    caregiverVoiceCaptureStatus = .init(caregiverID: capture.caregiverID, phase: .succeeded,
                        validS: partial.validS, message: "声の特徴を端末内に登録しました。本人確認や認証には使いません")
                }
            }
        case .identificationTest:
            capture.validS = spanS
            caregiverVoiceCapture = capture
            caregiverVoiceCaptureStatus = .init(caregiverID: capture.caregiverID, phase: .testing,
                validS: capture.validS, message: "登録とは別の発声サンプルを照合しています")
            let windowMs = Int((spanS * 1000).rounded())
            let selectedID = PersonStore.shared.selectedID
            let caregiverProfiles = CaregiverStore.shared.voiceSpeakerProfiles()
            let caregiverIDs = Set(caregiverProfiles.filter { $0.speaker?.model == SpeakerCriteria.model }.map(\.id))
            let eligibleIDs = SpeakerCandidateClassifier.eligibleProfileIDs(subjectID: selectedID, caregiverIDs: caregiverIDs)
            var scores: [String: Double] = [:]
            var roles: [String: SpeakerRegistrationRole] = [:]
            for caregiver in caregiverProfiles where eligibleIDs.contains(caregiver.id) {
                if let speaker = caregiver.speaker, speaker.model == SpeakerCriteria.model {
                    scores[caregiver.id] = SpeakerMath.cosine(embedding, speaker.embedding)
                    roles[caregiver.id] = .caregiver
                }
            }
            if let selectedID, let person = PersonStore.shared.people.first(where: { $0.id == selectedID }),
               let speaker = person.speaker, speaker.model == SpeakerCriteria.model {
                scores[selectedID] = SpeakerMath.cosine(embedding, speaker.embedding)
                roles[selectedID] = .subject
            }
            let decision = SpeakerCandidateClassifier.classifyForSubject(scores: scores, roles: roles, subjectID: selectedID,
                caregiverIDs: caregiverIDs,
                windowMs: windowMs, minimumWindowMs: SpeakerCriteria.shortWindowMs,
                minimumScore: SpeakerCriteria.relMinScore, margin: SpeakerCriteria.relMargin,
                subjectThreshold: SpeakerCriteria.selfThreshold)
            guard windowMs >= SpeakerCriteria.shortWindowMs, let testID = capture.testID else { return }
            saveCaregiverVoiceTest(capture, testID: testID, decision: decision,
                                   similarityScore: scores[capture.caregiverID])
            finishCaregiverVoiceCapture(token: token)
            let outcome: String
            if decision.kind == .unknown { outcome = "不明（判定保留）" }
            else if decision.personID == capture.caregiverID && decision.kind == .caregiverCandidate { outcome = "対象記録者の候補と一致" }
            else if decision.kind == .subjectCandidate { outcome = "観察対象者の声候補" }
            else { outcome = "別の記録者候補" }
            let saveMessage = CaregiverStore.shared.persistenceError.map { "結果を保存できませんでした：\($0)" }
                ?? "結果：\(outcome)。識別精度は未検証です"
            caregiverVoiceCaptureStatus = .init(caregiverID: capture.caregiverID, phase: .testFinished,
                validS: capture.validS, message: saveMessage,
                test: CaregiverStore.shared.voiceSpeakerProfiles().first(where: { $0.id == capture.caregiverID })?.voiceTests.last)
        }
    }

    private func saveCaregiverVoiceTest(_ capture: ActiveCaregiverVoiceCapture, testID: String,
                                        decision: SpeakerCandidateDecision?, similarityScore: Double? = nil) {
        let candidate = decision?.personID
        let outcome: CaregiverVoiceTestOutcome
        if decision?.kind == .unknown { outcome = .undecided }
        else if candidate == capture.caregiverID && decision?.kind == .caregiverCandidate { outcome = .match }
        else if candidate != nil { outcome = .differentCandidate }
        else { outcome = .undecided }
        CaregiverStore.shared.appendVoiceTest(.init(id: testID, caregiverID: capture.caregiverID,
            testedAtMs: Self.nowMs(), validS: capture.validS, candidateID: candidate,
            candidateKind: decision?.kind ?? .unknown, outcome: outcome, model: SpeakerCriteria.model,
            method: decision?.method ?? SpeakerCandidateDecision.methodVersion,
            similarityScore: similarityScore, failureReason: nil,
            inputSampleRateHz: audio.sessionSummary.inputSampleRateHz,
            inputChannelCount: audio.sessionSummary.inputChannelCount))
    }

    private func saveCaregiverVoiceTestFailure(caregiverID: String, testID: String, reason: String) {
        _ = reason // The outcome remains explicitly undecided; no failure is represented as a candidate.
        CaregiverStore.shared.appendVoiceTest(.init(id: testID, caregiverID: caregiverID, testedAtMs: Self.nowMs(),
            validS: 0, candidateID: nil, candidateKind: .unknown, outcome: .undecided,
            model: SpeakerCriteria.model, method: SpeakerCandidateDecision.methodVersion, similarityScore: nil,
            failureReason: reason))
    }

    private func finishCaregiverVoiceCapture(token: UUID) {
        guard caregiverVoiceCapture?.token == token else { return }
        caregiverVoiceCapture = nil
        caregiverVoiceFeed?.onEmbedding = nil; caregiverVoiceFeed?.onModel = nil
        caregiverVoiceFeed = nil; audio.speaker = nil
        if audio.isRunning { audio.stop() }
        audioInputAvailable = false
    }

    /// 声の普段だけを、その場で初めから集め直す（v1.9.2〜）。表情の普段はそのまま。記録には baseline_restart（part: "voice"）
    @discardableResult
    func restartVoice() -> Bool {
        guard running else { return false }
        var e = EventRecord(tMs: Self.nowMs(), kind: "baseline_restart", value: nil)
        e.part = BaselinePart.voice.rawValue
        logger.write(e)
        lastChange = lastChange.map { (BaselinePart.keysAfterRestart($0.diffs, part: .voice), $0.faceReadable) }   // 声の違いだけ数え直す（v1.9.3〜）
        engine.setBaseline(nil, part: .voice)          // 声は集め直すまで比べない
        // 声の高さの範囲は外す（古い声の普段の範囲は、取り直す理由そのもの）。この間は口の動き（と顔）だけで本人の声を決める。
        // 撮る側の「いま」に「声の普段を集め直しています。この間は口の動きだけで本人の声を数えます」と出す（voiceRetaking）
        voiceBox.setPitchRange(median: nil, iqr: nil, fromT: 0)
        voiceCarry = nil                                  // 前のセッションまでに途中まで集めた分も使わない
        voiceStats = [:]; voiceValidS = 0; voicePrevT = nil; voiceStartMs = Self.nowMs(); voiceDone = false
        voiceSessionFirstMs = nil; voiceSavedSec = -1; voiceF0Values = []; voiceSpreadWide = false
        voiceSec = 0; comparingVoice = nil; usedVoice = nil; todayVoice = nil
        voiceWaitTracker.reset(); voiceWait = nil
        voiceRetake = true; voiceRetaking = true
        voiceCarryOwner = PersonStore.shared.selected?.id
        // 取り直しは、10秒たまって保存し直すまで、保存した古い声の普段を残す（途中の分は saveVoicePartial しない。閉じたら次のセッションは古い声の普段のまま）
        publishBaseline(tMs: Self.nowMs())   // 声の「データ不足」を消して、集めている表示にする
        showMessage("声の普段を集め直しています")
        return true
    }

    /// 設定の「人」で「声の普段を取り直す」を押した：記録中でその人を選んでいれば、その場で集め直す（v1.9.2〜）
    private func restartVoiceFromSettings(_ id: String) -> Bool {
        guard running, PersonStore.shared.selectedID == id else { return false }
        return restartVoice()
    }

    /// keepVoice：カメラを変えたとき（v1.7〜）・「表情だけ」取り直すとき（v1.9.2〜）。声の普段は続ける（記録には part: "face" で書く）
    func restartBaseline(keepVoice: Bool = false) {
        guard running else { return }
        var e = EventRecord(tMs: Self.nowMs(), kind: "baseline_restart", value: nil)
        if keepVoice { e.part = BaselinePart.face.rawValue }
        logger.write(e)
        resetBaseline(keepVoice: keepVoice)
    }

    /// 同じ場面をもう一度押すと「場面なし」
    func tapScene(_ s: CareScene) {
        guard running else { return }
        scene = scene == s ? nil : s
        let t = Self.nowMs(), v = scene?.rawValue ?? "なし"
        sceneSaveMessage = ManualSaveMessage(text: "保存中：場面：\(v)", isFailure: false, eventKind: "scene")
        submitManualEvent(EventRecord(tMs: t, kind: "scene", value: .text(v)),
                          label: "場面：\(v)", outgoing: LiveEvent(tMs: t, kind: "scene", value: v))
    }

    func clearScene() { if let scene { tapScene(scene) } }

    /// 見る側で押された印・場面。撮る側で押したのと同じく記録し、だれが押したかも書く
    private func applyViewerEvent(_ e: LiveEvent, by name: String, clockCorrected: Bool, viewerID: String?) {
        func reject(_ reason: String) {
            guard let operationID = e.operationID else { return }
            link.sendReceipt(LiveEventReceipt(operationID: operationID, status: "failed", tMs: e.tMs,
                kind: e.kind, value: e.value, reason: reason), toViewerID: viewerID)
        }
        guard running else { reject("撮る側で観察中の記録がありません"); return }
        guard e.sessionID == nil || e.sessionID == currentRecordingId else {
            reject("対象の記録が終了または切り替わりました")
            return
        }
        var r: EventRecord
        switch e.kind {
        case "mark":
            guard let m = Mark(rawValue: e.value) else { reject("家族の印を読み取れませんでした"); return }
            r = EventRecord(tMs: e.tMs, kind: "mark", value: .text(m.rawValue))
        case "mark_detail":   // 見る側で「詳しく（任意）」を選んだ（v1.13〜。t_ms はその印の時刻）
            setMarkDetail(tMs: e.tMs, detail: e.value.isEmpty ? nil : e.value, by: name,
                          remoteOperationID: e.operationID, remoteViewerID: viewerID)
            return
        case "scene":
            let s = CareScene(rawValue: e.value)
            guard s != nil || e.value == "なし" else { reject("場面を読み取れませんでした"); return }
            scene = s
            r = EventRecord(tMs: e.tMs, kind: "scene", value: .text(s?.rawValue ?? "なし"))
        default: reject("未対応の記録操作です"); return
        }
        r.source = "viewer"; r.by = name; r.clockCorrected = clockCorrected
        var out = e
        out.by = name
        r.operationID = e.operationID
        submitManualEvent(r, label: "\(name)が\(e.kind == "mark" ? "家族の印" : "場面")を記録：\(e.value)",
                          outgoing: out, remoteViewerID: viewerID, stableOperationID: e.operationID)
    }

    private func applyViewerFamilyNote(_ note: LiveFamilyNoteSubmission, by name: String, viewerID: String?) {
        func reject(_ reason: String) {
            link.sendReceipt(LiveEventReceipt(operationID: note.operationID, status: "failed",
                tMs: note.capturedAtMs, kind: "family_note", value: "", reason: reason), toViewerID: viewerID)
        }
        let body = note.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard note.protocolVersion == LiveFamilyNoteSubmission.currentProtocolVersion else { reject("記録プロトコルの版が対応していません"); return }
        guard note.operationID.count <= 100, UUID(uuidString: note.operationID) != nil else { reject("操作IDを確認できません"); return }
        guard !body.isEmpty, body.count <= 20_000 else { reject("記録本文が空か、長すぎます"); return }
        guard ["text", "microphone_voice_note"].contains(note.inputMethod) else { reject("入力方法を確認できません"); return }
        guard running, let target = logger.activeRecordingTarget() else { reject("iPhoneで観察中の保存先がありません"); return }
        guard currentRecordingId == note.sessionID, target.recordingId == note.sessionID else {
            reject("対象の観察セッションは終了または切り替わりました"); return
        }
        guard target.personId == note.subjectID,
              PersonStore.shared.selectedID == note.subjectID else {
            reject("対象者が現在の観察対象と一致しません")
            return
        }
        guard (note.inputMethod == "microphone_voice_note") == (note.voiceTranscription != nil) else {
            reject("音声記録の認識情報が不足しています"); return
        }

        let operationID = note.operationID.lowercased()
        let recordID = "family:viewer:\(operationID)"
        let nowMs = Self.nowMs()
        var record = FamilyRecord(id: recordID, recordKind: "family_note", occurredAtMs: note.capturedAtMs,
            enteredAtMs: nowMs, category: "observation", prompt: body, enteredBy: name,
            inputSource: note.inputMethod == "text" ? "viewer_text_note" : "viewer_microphone_voice_note",
            eventAtMs: note.capturedAtMs,
            observationReference: FamilyObservationReference(recordingId: target.recordingId,
                personId: target.personId, eventId: recordID,
                rangeStartMs: max(target.startedMs, note.capturedAtMs - 30_000), rangeEndMs: note.capturedAtMs,
                acquisitionStatus: "Viewerから同一観察セッション中に送信された家族記録",
                analysisMethod: "FamilyRecord sidecar; protocol v\(note.protocolVersion)"))
        if let voice = note.voiceTranscription {
            record.voiceTranscription = FamilyVoiceTranscription(sessions: voice.sessions,
                savedText: body, declaredInputter: name)
        }
        familyNoteSaveQueue.async { [weak self] in
            let result: Result<FamilyRecord, Error> = Result {
                let existing = try FamilyRecordFile.load(for: target.url).first(where: { $0.id == recordID })
                if let existing {
                    guard existing.observationReference?.recordingId == target.recordingId,
                          existing.observationReference?.personId == note.subjectID else {
                        throw NSError(domain: "AbilityCam.FamilyRecord", code: 2,
                            userInfo: [NSLocalizedDescriptionKey: "操作IDが別の対象者または観察記録です"])
                    }
                    return existing // stable operation ID: retry is idempotent
                }
                try FamilyRecordFile.save(record, for: target.url)
                guard let saved = try FamilyRecordFile.load(for: target.url).first(where: { $0.id == recordID }),
                      saved.observationReference?.recordingId == target.recordingId,
                      saved.observationReference?.personId == note.subjectID else {
                    throw NSError(domain: "AbilityCam.FamilyRecord", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "保存後の記録を確認できませんでした"])
                }
                return saved
            }
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .success(let saved):
                    self.familyRecordWasSaved(saved)
                    self.link.sendReceipt(LiveEventReceipt(operationID: note.operationID, status: "saved",
                        tMs: note.capturedAtMs, kind: "family_note", value: "", reason: nil), toViewerID: viewerID)
                case .failure(let error):
                    self.link.sendReceipt(LiveEventReceipt(operationID: note.operationID, status: "failed",
                        tMs: note.capturedAtMs, kind: "family_note", value: "",
                        reason: "記録ファイルへ保存できませんでした：\(error.localizedDescription)"), toViewerID: viewerID)
                }
            }
        }
    }

    private func showMessage(_ msg: String) {
        markMessage = msg
        Task {
            try? await Task.sleep(for: .seconds(5))
            if markMessage == msg { markMessage = nil }
        }
    }

    func tapMark(_ m: Mark) {
        guard running else { return }
        let tMs = Self.nowMs()
        submitManualEvent(EventRecord(tMs: tMs, kind: "mark", value: .text(m.rawValue)),
                          label: "家族の印：\(m.rawValue)", outgoing: LiveEvent(tMs: tMs, kind: "mark", value: m.rawValue))
    }

    private func submitManualEvent(_ event: EventRecord, label: String, outgoing: LiveEvent?,
                                  remoteViewerID: String? = nil, stableOperationID: String? = nil) {
        guard let target = logger.activeRecordingTarget() else {
            manualSaveMessage = ManualSaveMessage(text: "保存できませんでした：記録ファイルが見つかりません", isFailure: true, eventKind: event.kind)
            if let operationID = stableOperationID, remoteViewerID != nil {
                let valueText: String
                switch event.value {
                case .text(let value): valueText = value
                case .list(let values): valueText = values.joined(separator: "、")
                case nil: valueText = ""
                }
                link.sendReceipt(LiveEventReceipt(operationID: operationID, status: "failed",
                    tMs: event.tMs, kind: event.kind, value: valueText,
                    reason: "記録ファイルが見つかりません"), toViewerID: remoteViewerID)
            }
            if event.kind == "scene" {
                sceneSaveMessage = ManualSaveMessage(text: "保存できませんでした：記録ファイルが見つかりません", isFailure: true, eventKind: "scene")
            }
            return
        }
        let operationID = stableOperationID ?? UUID().uuidString.lowercased()
        var savedEvent = event
        savedEvent.operationID = operationID
        let action = PendingManualSave(operationID: operationID, event: savedEvent, successText: label,
                                       outgoing: outgoing, sourceURL: target.url, recordingId: target.recordingId,
                                       remoteViewerID: remoteViewerID)
        pendingManualSaves[action.operationID] = action
        persistManualEvent(action)
    }

    func retryManualSave() {
        guard let id = failedManualSaveIDs.first, let action = pendingManualSaves[id] else { return }
        persistManualEvent(action)
    }

    private func persistManualEvent(_ action: PendingManualSave) {
        manualSaveMessage = ManualSaveMessage(text: "保存中：\(action.successText)", isFailure: false, eventKind: action.event.kind)
        let valueText: String
        switch action.event.value { case .text(let text): valueText = text; case .list(let values): valueText = values.joined(separator: "、"); case nil: valueText = "" }
        logger.writeManual(action.event, operationID: action.operationID, sourceURL: action.sourceURL) { [weak self] saved, reason in
            Task { @MainActor in
                guard let self, let pending = self.pendingManualSaves[action.operationID] else { return }
                guard saved else {
                    if action.remoteViewerID != nil {
                        self.link.sendReceipt(LiveEventReceipt(operationID: action.operationID, status: "failed",
                            tMs: action.event.tMs, kind: action.event.kind, value: valueText,
                            reason: reason ?? "保存結果を確認できませんでした"), toViewerID: action.remoteViewerID)
                    }
                    if !self.failedManualSaveIDs.contains(action.operationID) { self.failedManualSaveIDs.append(action.operationID) }
                    self.manualSaveErrors[action.operationID] = reason ?? "理由不明"
                    self.manualSaveMessage = ManualSaveMessage(
                        text: "保存できませんでした：\(reason ?? "理由不明")。記録は保持しています。", isFailure: true, eventKind: action.event.kind)
                    if action.event.kind == "scene" {
                        self.sceneSaveMessage = ManualSaveMessage(text: "保存できませんでした：\(reason ?? "理由不明")", isFailure: true, eventKind: "scene")
                    }
                    return
                }
                self.pendingManualSaves.removeValue(forKey: action.operationID)
                self.failedManualSaveIDs.removeAll { $0 == action.operationID }
                self.manualSaveErrors.removeValue(forKey: action.operationID)
                if action.remoteViewerID != nil {
                    self.link.sendReceipt(LiveEventReceipt(operationID: action.operationID, status: "saved",
                        tMs: action.event.tMs, kind: action.event.kind, value: valueText, reason: nil), toViewerID: action.remoteViewerID)
                }
                let event = pending.event
                let belongsToActiveCapture = self.running && pending.recordingId == self.currentRecordingId
                let value: String
                switch event.value { case .text(let text): value = text; case .list(let values): value = values.joined(separator: "、"); case nil: value = "" }
                if belongsToActiveCapture && event.kind == "mark" {
                    self.savedMarkCount += 1
                    self.rememberMark(tMs: event.tMs, value: value)
                    if let mark = Mark(rawValue: value) {
                        let options = (PersonStore.shared.selected?.markOptions ?? .initial).options(for: mark)
                        if !options.isEmpty {
                            self.markDetailPrompt = (event.tMs, mark, options)
                            Task {
                                try? await Task.sleep(for: .seconds(Self.markDetailSeconds))
                                if self.markDetailPrompt?.tMs == event.tMs { self.markDetailPrompt = nil }
                            }
                        } else { self.markDetailPrompt = nil }
                    }
                } else if belongsToActiveCapture && event.kind == "scene", value != "なし" {
                    self.savedSceneCount += 1
                }
                if belongsToActiveCapture {
                    let isMark = event.kind == "mark"
                    self.graph.addEvent(t: Double(event.tMs) / 1000,
                                        label: isMark ? "家族の印：\(value)" : "場面：\(value)", isMark: isMark)
                }
                // Echo only after durable save confirmation, including a save that
                // completed just after the capture ended. The viewer de-duplicates by IDs.
                if pending.remoteViewerID != nil, let outgoing = pending.outgoing { self.link.send(outgoing) }
                if var review = self.sessionReview, review.recordingId == pending.recordingId {
                    review.pendingManualWrites = max(0, review.pendingManualWrites - 1)
                    self.sessionReview = review
                }
                let captureHasEnded = !self.running || pending.recordingId != self.currentRecordingId
                if captureHasEnded, let refreshed = SessionStore.summarize(file: pending.sourceURL.lastPathComponent) {
                    do {
                        try SessionStore.append(refreshed)
                        if var review = self.sessionReview, review.recordingId == pending.recordingId {
                            review.summary = refreshed
                            review.summarySaved = true
                            review.summarySaveError = nil
                            self.sessionReview = review
                        }
                        self.sessions = SessionStore.load()
                    } catch {
                        if var review = self.sessionReview, review.recordingId == pending.recordingId {
                            review.summarySaved = false
                            review.summarySaveError = error.localizedDescription
                            self.sessionReview = review
                        }
                    }
                }
                let time = Self.clockText(event.tMs)
                let result = "保存しました：\(pending.successText)（\(time)）"
                if event.kind == "scene" {
                    let sceneName = pending.successText.replacingOccurrences(of: "場面：", with: "")
                    self.sceneSaveMessage = ManualSaveMessage(text: "保存しました：\(sceneName)・\(time)", isFailure: false, eventKind: "scene")
                }
                if let nextID = self.failedManualSaveIDs.first {
                    self.manualSaveMessage = ManualSaveMessage(
                        text: "保存できませんでした：\(self.manualSaveErrors[nextID] ?? "理由不明")。再試行できます。", isFailure: true,
                        eventKind: self.pendingManualSaves[nextID]?.event.kind)
                } else {
                    self.manualSaveMessage = ManualSaveMessage(text: result, isFailure: false)
                }
                self.markMessage = result
            }
        }
    }

    /// 「詳しく（任意）」で選んだ（v1.13〜）：同じ印の行に detail・detail_at を書き直す
    func chooseMarkDetail(_ detail: String) {
        guard let p = markDetailPrompt else { return }
        markDetailPrompt = nil
        setMarkDetail(tMs: p.tMs, detail: detail, by: nil)
    }

    /// 前に同じ組み合わせのとき、家族が付けた印（今の「いつもとの違い」の組み合わせ。撮る側の「いま」のカードの下、v1.14〜）
    func pastMarkSummaryNow() -> [LivePastMark] { running ? pastMarks.summary(for: PastMarks.key(lastChange?.diffs ?? [])) : [] }

    private func rememberMark(tMs: Int64, value: String) {
        let combo = PastMarks.key(lastChange?.diffs ?? [])
        markCombos[tMs] = (combo, value, nil)
        pastMarks.add(combo: combo, value: value, detail: nil)
    }

    /// 記録中のファイルの印に詳しい中身を書く（撮る側・見る側で選んだとき）。見る側にも知らせる
    private func setMarkDetail(tMs: Int64, detail: String?, by name: String?,
                               remoteOperationID: String? = nil, remoteViewerID: String? = nil) {
        guard running else { return }
        let now = Self.nowMs()
        logger.amendMark(tMs: tMs, detail: detail, detailAt: now, enteredAtMs: name == nil ? tMs : nil) { [weak self] ok in
            Task { @MainActor in
                guard let self else { return }
                if !ok {
                    self.showMessage("家族の印の詳しい中身を書けませんでした")
                    if let operationID = remoteOperationID {
                        self.link.sendReceipt(LiveEventReceipt(operationID: operationID, status: "failed", tMs: tMs,
                            kind: "mark_detail", value: detail ?? "", reason: "家族記録ファイルへ保存できませんでした"), toViewerID: remoteViewerID)
                    }
                    return
                }
                if let operationID = remoteOperationID {
                    self.link.sendReceipt(LiveEventReceipt(operationID: operationID, status: "saved", tMs: tMs,
                        kind: "mark_detail", value: detail ?? "", reason: nil), toViewerID: remoteViewerID)
                }
                if let c = self.markCombos[tMs] {
                    self.pastMarks.setDetail(combo: c.combo, value: c.value, detail: detail)
                    self.markCombos[tMs]?.detail = detail
                }
                let who = name.map { "\($0)が" } ?? ""
                self.showMessage("\(who)家族の印に詳しい中身を付けました：\(self.markCombos[tMs]?.value ?? "")・\(detail ?? "なし")")
                self.link.send(LiveEvent(tMs: tMs, kind: "mark_detail", value: detail ?? ""))
            }
        }
    }

    private static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    private func resetBaseline(keepVoice: Bool = false) {
        baselineStartHost = CACurrentMediaTime()
        baselineStartMs = Self.nowMs()
        stats = [:]
        baselineValidS = 0; baselineLastT = nil; lastValidHost = -.infinity
        baselineTarget = Self.selectedBaselineSeconds
        baselineSec = 0; baselineReady = false; baselineWait = nil; insufficient = []; differences = []; diffTargets = []; diffItems = []
        // 違いの数：取り直した部分の違いだけを数え直す（v1.9.3〜、SessionStats と同じ）。表情だけなら、続いている声の違いは数え直さない
        lastChange = keepVoice ? lastChange.map { (BaselinePart.keysAfterRestart($0.diffs, part: .face), $0.faceReadable) } : nil
        squintPending = []
        engine.setBaseline(nil, part: keepVoice ? .face : .all)   // 普段が無い間は比べない
        engine.finished = []
        liveZ = [:]; liveDiffs = []
        link.baseline = nil   // 見る側の「いつもの範囲」も消す（記録し終えたら、また送る）
        meterZ = [:]; diffMetrics = [:]; baselineStats = nil
        comparing = nil; savedFromMs = nil; askResave = false
        savedBaselineCamera = nil; savedBaselineUsesOtherCamera = false; activeSavedFaceBaseline = nil
        missingInSaved = []; flatMetrics = []; geoWaitingToday = false
        boxStats = (Welford(), Welford(), Welford())
        poseStats = [:]; asymStats = [:]; rangeStats = [:]; missingFilled = false; poseYaw = []; baseVals = [:]
        baselineClosed = DiffEngine.ClosedDetector(); baselineClosedS = 0; baselineEyesClosedLong = false
        usedFace = nil
        guard !keepVoice else { return }
        voiceBox.setPitchRange(median: nil, iqr: nil, fromT: 0)   // 声も取り直すなら、声の高さの範囲も外す（v1.9.3〜、review.py の pitch_ranges と同じ）
        // 声の普段も、表情とは別に初めから集め直す（v1.6〜）。前のセッションまでに途中まで集めた分（voiceCarry）は残す（v1.7〜）
        voiceStats = [:]; voiceValidS = 0; voicePrevT = nil; voiceStartMs = Self.nowMs(); voiceDone = false
        voiceSessionFirstMs = nil; voiceSavedSec = -1; voiceF0Values = []; voiceSpreadWide = false; voiceRetake = false; voiceRetaking = false
        voiceSec = Int(voiceCarry?.validS ?? 0); comparingVoice = nil; usedVoice = nil; todayVoice = nil
        voiceWaitTracker.reset(); voiceWait = nil
    }

    // MARK: 途中まで集めた声の普段（v1.7〜）

    /// 選んだ人の途中まで集めた声の普段を読む（声の普段がまだ無い人だけ）。集め始めてから14日たったものは捨て、event に残す
    private func loadVoiceCarry() {
        voiceCarry = nil; voiceCarryOwner = nil
        guard let p = PersonStore.shared.selected, p.voice == nil else { return }
        voiceCarryOwner = p.id
        guard let part = p.voicePartial else { return }
        let now = Self.nowMs()
        if part.expired(now: now) {
            PersonStore.shared.setVoicePartial(p.id, nil)
            var e = EventRecord(tMs: now, kind: "voice_partial_discarded",
                                value: .text("集め始めてから\(Int(DiffCriteria.voiceBaselineMaxAgeDays))日たったため、途中まで集めた声の普段（本人の声 \(Int(part.validS))秒）を使いませんでした"))
            e.personId = p.id
            logger.write(e)
            return
        }
        voiceCarry = part
        if !voiceDone, comparingVoice == nil { voiceSec = Int(voiceTotalS) }
    }

    /// 前のセッションまでの分とこのセッションの分を足した、本人の声の秒数
    private var voiceTotalS: Double { (voiceCarry?.validS ?? 0) + voiceValidS }

    /// 前のセッションまでの分とこのセッションの分を足した値
    private var voiceMergedStats: [Metric: Welford] {
        var out = voiceStats
        for (k, w) in voiceCarry?.stats ?? [:] {
            guard let m = Metric(rawValue: k) else { continue }
            out[m] = w.merged(out[m] ?? Welford())
        }
        return out
    }

    /// 前のセッションまでの分とこのセッションの分の声の高さ（v1.9.1〜）
    private var voiceMergedF0: [Double] { (voiceCarry?.f0Values ?? []) + voiceF0Values }

    private static func dayString(_ ms: Int64) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    /// 今までの分（このセッションを含む）。このセッションで本人の声を数えていなければ、前のままの値
    private func voicePartialNow() -> VoicePartial? {
        guard let first = voiceSessionFirstMs, voiceValidS > 0 else { return voiceCarry }
        let days = Set((voiceCarry?.days ?? []) + [Self.dayString(first)]).sorted()
        return VoicePartial(startedMs: voiceCarry?.startedMs ?? first, updatedMs: Self.nowMs(), validS: (voiceTotalS * 10).rounded() / 10,
                            stats: Dictionary(uniqueKeysWithValues: voiceMergedStats.map { ($0.key.rawValue, $0.value) }),
                            sessions: (voiceCarry?.sessions ?? 0) + 1, days: days, f0Values: voiceMergedF0)
    }

    /// 選んだ人に、途中まで集めた声の普段を保存する（声の普段がまだ無い人だけ。集め終えたら setVoice で消える）
    private func saveVoicePartial() {
        // 声の普段を取り直している間は、途中の分を保存しない（v1.9.3〜：閉じたら捨てて、次のセッションは古い声の普段のまま）
        guard !voiceDone, !voiceRetake, let owner = voiceCarryOwner, let p = PersonStore.shared.selected, p.id == owner, p.voice == nil else { return }
        PersonStore.shared.setVoicePartial(owner, voicePartialNow())
    }

    /// 今比べている表情と声の普段を合わせて、画面（いつもの範囲・データ不足）と見る側に出す
    private func publishBaseline(tMs: Int64) {
        guard let f = usedFace else { return }
        var merged = f.metrics.filter { Metric(rawValue: $0.key)?.isFace ?? false }
        for (k, v) in usedVoice ?? [:] { merged[k] = v }
        let b = Self.engineBaseline(merged, floors: calibFloors(merged,
            cameraForBaseline: savedBaselineCamera,
            allowCalibration: !savedBaselineUsesOtherCamera))
        baselineStats = b
        // 普段の間ほとんど動いていない表情の数値（v1.15〜。値の幅を書いた普段だけ）
        flatMetrics = Set(merged.compactMap { k, st in
            guard let m = Metric(rawValue: k), m.isFace, !m.isGeometry, let lo = st.min, let hi = st.max else { return nil }
            return hi - lo < DiffCriteria.flatRange ? m : nil
        })
        // 声の普段を集めている間は、声を「データ不足」には入れない（集めていると別に出す）
        insufficient = Metric.main.filter { m in (m.isFace || usedVoice != nil) && b[m] == nil }   // 画面・見る側に出すのは今までの6つだけ
        link.baseline = LiveBaseline(startedMs: f.startedMs, tMs: tMs, metrics: merged.filter { Metric(rawValue: $0.key)?.isMain ?? false })   // 見る側へ（名前は送らない）
    }

    /// 普段の間に目を閉じていた秒数（続いている分も入れる）
    private var baselineEyesClosedS: Double {
        baselineClosedS + (baselineClosed.seg.map { $0.end - $0.start } ?? 0)
    }

    /// 選んだ人の同カメラ基準、または座標・向きの版が一致する別カメラ基準を source: "saved" として使う。
    /// 版情報のない旧基準は同じカメラだけで使う。別カメラ基準で比較中も現在のカメラの基準を別に蓄積する。
    /// 互換性のある基準が無ければ理由を event（kind: "saved_baseline_skipped"）に残す。
    /// 声の普段はカメラに関係なく、あればすぐ使う
    private func applySaved() {
        guard let p = PersonStore.shared.selected else { return }
        let now = Self.nowMs()
        defaultBaselineID = nil
        savedBaselineCamera = nil
        savedBaselineUsesOtherCamera = false
        activeSavedFaceBaseline = nil
        if let baseline = p.defaultFaceBaseline {
            guard baseline.isCompatible else {
                baselineReady = true; baselineWait = "デフォルト基準線の座標・向き版または特徴量が非互換です。設定から再登録してください"
                logDefaultBaselineUnavailable(id: baseline.id, reason: baseline.coordinateVersion != FaceDirection.version || baseline.orientationVersion != CameraManager.orientationVersion ? "version_incompatible" : "features_invalid")
                if comparingVoice == nil, let v = p.voice { applySavedVoice(v, now: now) }
                return
            }
            applyDefaultFace(baseline, now: now)
            if comparingVoice == nil, let v = p.voice { applySavedVoice(v, now: now) }
            publishBaseline(tMs: now)
            return
        }
        baselineReady = true
        baselineWait = "デフォルト顔基準線がありません。初期設定で明示的に登録してください"
        logDefaultBaselineUnavailable(id: nil, reason: "missing")
        if comparingVoice == nil, let v = p.voice { applySavedVoice(v, now: now) }
    }

    private func logDefaultBaselineUnavailable(id: String?, reason: String) {
        var e = EventRecord(tMs: Self.nowMs(), kind: "default_baseline_unavailable", value: .text(reason))
        e.personId = PersonStore.shared.selectedID; e.baselineID = id
        e.camera = (lensInUse ?? camera.lens).rawValue
        logger.write(e)
    }

    private func applyDefaultFace(_ baseline: DefaultFaceBaseline, now: Int64) {
        let metrics = baseline.features.filter {
            guard let metric = Metric(rawValue: $0.key), metric.isFace else { return false }
            // The registered face profile is also the persistence slot for explicitly
            // retaken bilateral eye opening geometry (saved only for matching versions).
            return !metric.isGeometry || Metric.sideEyeOpenings.contains(metric)
        }
        var loaded = EventRecord(tMs: now, kind: "default_baseline_loaded", value: .text("profile.default_face_baseline"))
        loaded.personId = PersonStore.shared.selectedID; loaded.baselineID = baseline.id
        loaded.baseline = "profile.default_face_baseline"; loaded.camera = (lensInUse ?? camera.lens).rawValue
        logger.write(loaded)
        var row = BaselineRecord(tMs: now, startedMs: nil, wallS: nil, validS: nil,
            yawLimitDeg: Self.baselineYawLimit, warmupS: Self.baselineWarmup,
            minN: Self.minSamples, targetS: 30, blinkMasked: true, metrics: metrics)
        row.source = "default_face"; row.compared = true; row.part = BaselinePart.face.rawValue
        row.baselineID = baseline.id; row.personId = PersonStore.shared.selectedID
        row.savedMs = baseline.capturedAtMs; row.camera = baseline.sourceCamera
        row.faceDirectionVersion = baseline.coordinateVersion; row.cameraOrientationVersion = baseline.orientationVersion
        logger.write(row)
        engine.setBaseline(Self.engineBaseline(metrics), part: .face)
        comparing = .saved; savedFromMs = baseline.capturedAtMs; usedFace = (baseline.capturedAtMs, metrics)
        defaultBaselineID = baseline.id
        baselineReady = true; baselineSec = nil; baselineWait = nil
        baselineStats = Self.engineBaseline(metrics)
        insufficient = Metric.main.filter { $0.isFace && metrics[$0.rawValue]?.insufficient != false }
        link.baseline = LiveBaseline(startedMs: baseline.capturedAtMs, tMs: now, metrics: metrics.filter { Metric(rawValue: $0.key)?.isMain == true }, baselineID: baseline.id, personID: PersonStore.shared.selectedID, source: "default_face")
    }

    private func applySavedFace(_ sv: SavedBaseline, sourceCamera: String, isCrossCamera: Bool, now: Int64) {
        // 表情の部分（v1.5 までに保存した普段の声の数値は、本人以外の声も入っているので使わない）
        // 顔の点の距離（v1.17〜）は保存した普段では比べない：顔の向き・カメラとの距離で値がずれるため（記録 234756：保存した普段は yaw 16°、その日は 3〜7° で
        // brow_inner_gap が何もしていないのに z −1〜−1.8）。その日の今日の普段がたまってから、from_today で足して比べる
        let faceMetrics = sv.metrics.filter { Metric(rawValue: $0.key).map { $0.isFace && !$0.isGeometry } ?? false }
        var row = BaselineRecord(tMs: now, startedMs: nil, wallS: nil, validS: nil,
                                 yawLimitDeg: Self.baselineYawLimit, warmupS: Self.baselineWarmup,
                                 minN: Self.minSamples, targetS: sv.targetS, blinkMasked: true, metrics: faceMetrics)
        row.source = BaselineSource.saved.rawValue; row.compared = true; row.part = BaselinePart.face.rawValue
        row.savedMs = sv.savedMs; row.camera = sourceCamera; row.faceBox = sv.faceBox; row.pose = sv.pose; row.asym = sv.asym
        row.faceDirectionVersion = sv.faceDirectionVersion
        row.cameraOrientationVersion = sv.cameraOrientationVersion
        let floors = calibFloors(faceMetrics, cameraForBaseline: sourceCamera, allowCalibration: !isCrossCamera)
        setFloors(&row, floors)
        logger.write(row)
        engine.setBaseline(Self.engineBaseline(faceMetrics, floors: floors), part: .face, yaw: Self.baselineYaw(sv.pose))
        comparing = .saved
        savedFromMs = sv.savedMs
        savedBaselineCamera = sourceCamera
        savedBaselineUsesOtherCamera = isCrossCamera
        activeSavedFaceBaseline = sv
        usedFace = (sv.savedMs, faceMetrics)
        // 保存した普段に無い指標（v1.12〜・v1.15〜で足した指標。保存したのが前の版のとき）
        missingInSaved = Metric.allCases.filter { $0.isFace && !$0.isGeometry && (faceMetrics[$0.rawValue].map { $0.insufficient } ?? true) }
        missingFilled = false
        geoWaitingToday = true
        // Face position/scale depends on camera and framing; don't reuse it for another camera.
        face.setPreferred(isCrossCamera ? nil : sv.faceBox)
    }

    /// 声の部分（v1.6〜に保存したものがあれば、すぐ声も比べ始める。今日の声の普段はうしろで集める）
    private func applySavedVoice(_ v: SavedVoice, now: Int64) {
        do {
            var vr = BaselineRecord(tMs: now, startedMs: nil, wallS: nil, validS: nil,
                                    yawLimitDeg: Self.baselineYawLimit, warmupS: Self.baselineWarmup,
                                    minN: Self.minSamples, targetS: DiffCriteria.voiceBaselineS, blinkMasked: true, metrics: v.metrics)
            vr.source = BaselineSource.saved.rawValue; vr.compared = true; vr.part = BaselinePart.voice.rawValue
            vr.savedMs = v.savedMs; vr.voiceValidS = v.validS
            logger.write(vr)
            engine.setBaseline(Self.engineBaseline(v.metrics), part: .voice)
            // 声の高さの範囲（v1.9〜）：この行の時刻のコマから、保存した声の普段の範囲の外の声は本人の声と言わない（review.py と同じ）
            let f0 = v.metrics[Metric.f0Hz.rawValue]
            voiceBox.setPitchRange(median: f0?.insufficient == false ? f0?.median : nil, iqr: f0?.iqr, fromT: Double(now) / 1000)
            voiceSpreadWide = v.spreadWide
            comparingVoice = .saved
            usedVoice = v.metrics
            voiceSec = nil; voiceWait = nil
        }
    }

    /// 「この普段で保存し直しますか？」で「保存し直す」
    func overwriteSaved() {
        askResave = false
        guard let t = todayBaseline, let p = PersonStore.shared.selected else { return }
        resaveAccepted = true   // 声の普段も、集め終えたもので置き換える
        PersonStore.shared.setSaved(p.id, camera: t.camera, t)   // 今のカメラの普段だけ置き換える
        if let v = todayVoice {
            PersonStore.shared.setVoice(p.id, v)
            usePitchRange(of: v, tMs: Self.nowMs())   // 保存し直した声の普段の範囲を、この時刻から使う（v1.9.4〜）
        }
        showMessage("\(p.displayName)の\(CameraLens(rawValue: t.camera)?.shortLabel ?? "")の普段を保存し直しました")
    }

    /// 保存した普段がまだ無ければ自動で保存する。あるときは、今日の普段を画面に出して取ったときだけ保存し直すか聞く
    /// （うしろで黙って取った今日の普段は、記録に書くだけで保存しない）
    private func saveTodayIfNew() {
        askResave = false
        guard let t = todayBaseline, let p = PersonStore.shared.selected else { return }
        if p.voice == nil, let v = todayVoice { PersonStore.shared.setVoice(p.id, v) }
        if p.saved(for: t.camera) == nil {   // このカメラの普段がまだ無い（ほかのカメラの普段は変えない）
            PersonStore.shared.setSaved(p.id, camera: t.camera, t)
            showMessage("\(p.displayName)の\(CameraLens(rawValue: t.camera)?.shortLabel ?? "")の普段を保存しました")
        } else if todayShown, cueStage == nil {   // 試すモードの間は聞かない（v1.18〜）
            askResave = true
        }
    }

    private func finishBaseline(now: CFTimeInterval) {
        squintPending = []   // 後ろ 0.2秒を確かめられなかった分は数えない
        var out: [String: BaselineRecord.Stat] = [:]
        for m in Metric.allCases where m.isFace {   // 声の普段は別に集める（v1.6〜）
            let w = stats[m] ?? Welford()
            var st = BaselineRecord.Stat(n: w.n,
                                         mean: w.n > 0 ? (w.mean * 10000).rounded() / 10000 : nil,
                                         std: w.n > 0 ? (w.std * 10000).rounded() / 10000 : nil,
                                         insufficient: w.n < Self.minSamples)
            if let r = rangeStats[m] { st.min = (r.lo * 10000).rounded() / 10000; st.max = (r.hi * 10000).rounded() / 10000 }   // 値の幅（v1.15〜）
            if let xs = baseVals[m], !xs.isEmpty { st.median = (DiffCriteria.quantile(xs.sorted(), 0.5) * 10000).rounded() / 10000 }   // 中央値（v1.18〜）
            out[m.rawValue] = st
        }
        func box(_ w: Welford) -> FaceBoxStats.S {
            FaceBoxStats.S(n: w.n, mean: (w.mean * 10000).rounded() / 10000, std: (w.std * 10000).rounded() / 10000)
        }
        let faceBox = boxStats.cx.n > 0 ? FaceBoxStats(cx: box(boxStats.cx), cy: box(boxStats.cy), w: box(boxStats.w)) : nil
        // 顔の向きの普段（v1.8〜）：比べるのには使わない。記録と振り返りレポートだけ
        var pose: [String: BaselineRecord.Stat]? = poseStats.isEmpty ? nil : poseStats.mapValues { w in
            BaselineRecord.Stat(n: w.n, mean: (w.mean * 100).rounded() / 100, std: (w.std * 100).rounded() / 100, insufficient: w.n < Self.minSamples)
        }
        // yaw の中央値（v1.16〜。目の指標を、顔の向きが普段からずれたコマでは比べない）
        if !poseYaw.isEmpty { pose?["yaw_deg"]?.median = (DiffCriteria.quantile(poseYaw.sorted(), 0.5) * 10).rounded() / 10 }
        let useToday = comparing == nil   // 保存した普段で比べているときは、比べる相手を自動では切り替えない
        var row = BaselineRecord(tMs: Self.nowMs(), startedMs: baselineStartMs,
                                 wallS: ((now - baselineStartHost) * 10).rounded() / 10,
                                 validS: (baselineValidS * 10).rounded() / 10,
                                 yawLimitDeg: Self.baselineYawLimit, warmupS: Self.baselineWarmup,
                                 minN: Self.minSamples, targetS: baselineTarget, blinkMasked: true, metrics: out)
        row.source = BaselineSource.today.rawValue; row.compared = useToday; row.faceBox = faceBox
        row.part = BaselinePart.face.rawValue
        row.eyesClosedS = (baselineEyesClosedS * 10).rounded() / 10
        row.camera = (lensInUse ?? camera.lens).rawValue
        row.faceDirectionVersion = FaceDirection.version
        row.cameraOrientationVersion = CameraManager.orientationVersion
        row.pose = pose
        row.asym = asymStats.isEmpty ? nil : asymStats.mapValues { w in   // 左右の差の普段（v1.12〜）
            BaselineRecord.Stat(n: w.n, mean: (w.mean * 10000).rounded() / 10000, std: (w.std * 10000).rounded() / 10000, insufficient: w.n < Self.minSamples)
        }
        let todayFloors = calibFloors(out)
        if useToday { setFloors(&row, todayFloors) }   // 比べるのに使う行だけ（v1.18〜）
        logger.write(row)
        if useToday {
            engine.setBaseline(Self.engineBaseline(out, floors: todayFloors), part: .face, yaw: Self.baselineYaw(pose))
            comparing = .today
            usedFace = (baselineStartMs, out)
            publishBaseline(tMs: Self.nowMs())   // 見る側へ1回
            face.setPreferred(faceBox)
        } else if comparing == .saved, let used = usedFace {
            fillMissingFromToday(out, used: used, todayYaw: Self.baselineYaw(pose))
        }
        baselineSec = nil; baselineWait = nil
        baselineReady = true
        todayShown = useToday
        todayBaseline = SavedBaseline(metrics: out, camera: (lensInUse ?? camera.lens).rawValue, targetS: baselineTarget,
                                      savedMs: Self.nowMs(), faceBox: faceBox, pose: pose, asym: row.asym,
                                      faceDirectionVersion: FaceDirection.version,
                                      cameraOrientationVersion: CameraManager.orientationVersion)
        saveTodayIfNew()   // 人を選んでいて、保存した普段がまだ無ければ保存する（あれば、画面に出して取ったときだけ保存し直すか聞く）
    }

    /// 保存した普段で比べているとき、保存した普段に無い指標（データ不足を含む）を、うしろで集めた今日の普段で比べ始める（v1.15〜）。
    /// 保存した普段の値はそのままに、足した指標を from_today に書いた baseline 行（source: saved、compared: true、part: face）を書く
    /// v1.17〜：顔の点の距離もいつもここで足す（保存した普段では比べない）。足した指標の目の向きの判定は、今日の普段の yaw（from_today_yaw_deg）で
    private func fillMissingFromToday(_ today: [String: BaselineRecord.Stat], used: (startedMs: Int64, metrics: [String: BaselineRecord.Stat]),
                                      todayYaw: Double?) {
        let candidateMetrics = savedBaselineUsesOtherCamera ? Metric.geometry : (missingInSaved + Metric.geometry)
        let add = candidateMetrics.filter { today[$0.rawValue].map { !$0.insufficient } ?? false }
        guard !add.isEmpty, let sv = activeSavedFaceBaseline else { return }
        var merged = used.metrics
        for m in add { merged[m.rawValue] = today[m.rawValue] }
        let now = Self.nowMs()
        var row = BaselineRecord(tMs: now, startedMs: nil, wallS: nil, validS: nil,
                                 yawLimitDeg: Self.baselineYawLimit, warmupS: Self.baselineWarmup,
                                 minN: Self.minSamples, targetS: sv.targetS, blinkMasked: true, metrics: merged)
        row.source = BaselineSource.saved.rawValue; row.compared = true; row.part = BaselinePart.face.rawValue
        row.savedMs = sv.savedMs; row.camera = savedBaselineCamera ?? sv.camera
        row.faceBox = savedBaselineUsesOtherCamera ? nil : sv.faceBox
        row.pose = sv.pose; row.asym = sv.asym
        row.faceDirectionVersion = sv.faceDirectionVersion
        row.cameraOrientationVersion = sv.cameraOrientationVersion
        row.fromToday = add.map(\.rawValue)
        row.fromTodayYawDeg = todayYaw
        let floors = calibFloors(merged, cameraForBaseline: row.camera, allowCalibration: !savedBaselineUsesOtherCamera)
        setFloors(&row, floors)
        logger.write(row)
        engine.setBaseline(Self.engineBaseline(merged, floors: floors), part: .face, yaw: Self.baselineYaw(sv.pose),
                           metricYaw: todayYaw.map { y in Dictionary(uniqueKeysWithValues: add.map { ($0, y) }) } ?? [:])
        usedFace = (used.startedMs, merged)
        missingFilled = add.contains { !$0.isGeometry } || missingFilled
        if add.contains(where: \.isGeometry) { geoWaitingToday = false }
        publishBaseline(tMs: now)
    }

    /// 声の普段：本人の声のコマが合計 10秒たまったら（v1.6〜）。表情の普段とは別の baseline 行（part: "voice"）
    private func collectVoice(tMs: Int64, voiceSelf: Bool?, faceValid: Bool, reason: VoiceSelfTracker.Reason?, audio a: AudioAnalyzer.Snapshot) {
        guard running, !voiceDone else { return }
        let t = Double(tMs) / 1000
        let warm = t - Double(sessionStartMs) / 1000 >= Self.baselineWarmup
        let counted = voiceSelf == true && warm
        if counted, let p = voicePrevT, t > p { voiceValidS += min(t - p, 0.5) }
        voicePrevT = t
        if counted {
            if voiceSessionFirstMs == nil { voiceSessionFirstMs = tMs }
            if let db = a.rmsDb { voiceStats[.rmsDb, default: Welford()].add(Double(db)) }
            if let f0 = a.f0Hz { voiceStats[.f0Hz, default: Welford()].add(Double(f0)); voiceF0Values.append((Double(f0) * 10).rounded() / 10) }
        }
        let total = voiceTotalS   // 前のセッションまでに途中まで集めた分も足す（v1.7〜）
        if total >= DiffCriteria.voiceBaselineS {
            finishVoice(tMs: tMs)
        } else if comparingVoice == nil {
            if voiceSec != Int(total) { voiceSec = Int(total) }
            if Int(voiceValidS) != voiceSavedSec { voiceSavedSec = Int(voiceValidS); saveVoicePartial() }   // 1秒ごとに保存
            // 進み具合が増えないときの理由（開いてから5秒より後だけ）
            let w = warm ? voiceWaitTracker.add(t: t, voiceSelf: voiceSelf, faceValid: faceValid, selfReason: reason)?.rawValue : nil
            if voiceWait != w { voiceWait = w }
        }
    }

    private func finishVoice(tMs: Int64) {
        voiceDone = true
        let merged = voiceMergedStats
        let partial = voicePartialNow()
        var out: [String: BaselineRecord.Stat] = [:]
        for m in Metric.allCases where !m.isFace {
            let w = merged[m] ?? Welford()
            out[m.rawValue] = BaselineRecord.Stat(n: w.n,
                                                  mean: w.n > 0 ? (w.mean * 10000).rounded() / 10000 : nil,
                                                  std: w.n > 0 ? (w.std * 10000).rounded() / 10000 : nil,
                                                  insufficient: w.n < Self.minSamples)
        }
        // 声の高さは中央値と四分位範囲も書く（v1.9.1〜、声の高さの範囲に使う。v1.9 までに途中まで集めた分には値が無いので、このセッションの分だけ）
        if let rp = DiffCriteria.robustPitch(voiceMergedF0), var st = out[Metric.f0Hz.rawValue] {
            st.median = rp.median; st.iqr = rp.iqr
            out[Metric.f0Hz.rawValue] = st
        }
        let useToday = comparingVoice == nil   // 保存した声の普段で比べているときは切り替えない
        let started = voiceCarry?.startedMs ?? voiceStartMs   // 前のセッションから続けたなら、集め始めた日時
        var row = BaselineRecord(tMs: tMs, startedMs: started, wallS: (Double(tMs - started) / 100).rounded() / 10,
                                 validS: nil, yawLimitDeg: Self.baselineYawLimit, warmupS: Self.baselineWarmup,
                                 minN: Self.minSamples, targetS: DiffCriteria.voiceBaselineS, blinkMasked: true, metrics: out)
        row.source = BaselineSource.today.rawValue; row.compared = useToday; row.part = BaselinePart.voice.rawValue
        row.voiceValidS = (voiceTotalS * 10).rounded() / 10
        row.voiceSessions = partial?.sessions ?? 1
        row.voiceDays = partial?.days.count ?? 1
        row.voiceCarriedS = ((voiceCarry?.validS ?? 0) * 10).rounded() / 10
        logger.write(row)
        if useToday {
            engine.setBaseline(Self.engineBaseline(out), part: .voice)
            comparingVoice = .today
            usedVoice = out
            publishBaseline(tMs: tMs)
        }
        voiceSec = nil; voiceWait = nil
        PersonStore.shared.voiceRestarting = nil   // 集め直し終えた
        let v = SavedVoice(metrics: out, validS: row.voiceValidS ?? voiceTotalS, savedMs: tMs)
        todayVoice = v
        // 人の保存した普段に声の普段が無ければ足す（「保存し直す」を選んだあとなら置き換える）。うしろで集めたものは置き換えない
        if let p = PersonStore.shared.selected, p.voice == nil || resaveAccepted || voiceRetake {
            let replaced = p.voice != nil
            PersonStore.shared.setVoice(p.id, v)
            showMessage("\(p.displayName)の声の普段を\(replaced ? "保存し直しました" : "保存しました")")
        }
        voiceRetake = false; voiceRetaking = false
        // 声の高さの範囲（v1.9.4〜）：集め終えたら、選んでいる人の今の保存した声の普段（今保存し直したなら新しいもの、置き換えなかったなら前のもの）の範囲を使い始める。
        // 外していたのは集めている間だけ。記録に event（voice_pitch_range）を書き、振り返りレポートとリプレイもこの時刻から同じ範囲を使う
        usePitchRange(of: PersonStore.shared.selected?.voice, tMs: tMs)
    }

    /// 声の高さの範囲を、その声の普段の中央値・四分位範囲にする（中央値が無ければ外す）。記録に event（kind: "voice_pitch_range"、median・iqr）を書く
    private func usePitchRange(of v: SavedVoice?, tMs: Int64) {
        let st = v?.metrics[Metric.f0Hz.rawValue]
        let median = st?.insufficient == false ? st?.median : nil
        voiceBox.setPitchRange(median: median, iqr: st?.iqr, fromT: Double(tMs) / 1000)
        var e = EventRecord(tMs: tMs, kind: "voice_pitch_range", value: nil)
        e.median = median; e.iqr = median == nil ? nil : st?.iqr
        logger.write(e)
        voiceSpreadWide = v?.spreadWide ?? false
    }

    /// 表情の普段の yaw（v1.16〜）：中央値。無い古い普段は平均（review.py の baseline_yaw と同じ）
    static func baselineYaw(_ pose: [String: BaselineRecord.Stat]?) -> Double? {
        guard let st = pose?["yaw_deg"], !st.insufficient else { return nil }
        return st.median ?? st.mean
    }

    /// 記録の baseline 行（と同じもの）から、判定に使う平均と標準偏差（下限をかけたもの）。データ不足の指標は入れない
    static func engineBaseline(_ metrics: [String: BaselineRecord.Stat], floors: [Metric: Double] = [:]) -> [Metric: DiffEngine.Stat] {
        var b: [Metric: DiffEngine.Stat] = [:]
        for m in Metric.allCases {
            guard let st = metrics[m.rawValue] else { continue }
            b[m] = DiffEngine.stat(for: m, mean: st.mean, std: st.std, insufficient: st.insufficient, floor: floors[m])
        }
        return b
    }

    /// 選んだ人の最大（v1.18〜、試すモード）から、この普段で使う標準偏差の下限（指標の下限より小さくなるものだけ）。最大が無い人は空
    private func calibFloors(_ metrics: [String: BaselineRecord.Stat], cameraForBaseline: String? = nil,
                             allowCalibration: Bool = true) -> [Metric: Double] {
        guard allowCalibration else { return [:] }
        guard let cal = PersonStore.shared.selected?.calibration else { return [:] }
        let baselineCamera = cameraForBaseline ?? (lensInUse ?? camera.lens).rawValue
        guard cal.camera == baselineCamera else { return [:] }
        return Calibration.floors(ref: { m in
            guard let st = metrics[m.rawValue], !st.insufficient else { return nil }
            return st.median ?? st.mean
        }, max: cal.metricMax)
    }

    /// baseline 行に、使った下限とその人の最大の日時を書く（v1.18〜）
    private func setFloors(_ row: inout BaselineRecord, _ floors: [Metric: Double]) {
        guard !floors.isEmpty else { return }
        row.stdFloor = Dictionary(uniqueKeysWithValues: floors.map { ($0.key.rawValue, $0.value) })
        row.calibMs = PersonStore.shared.selected?.calibration?.savedMs
    }

    private func update(_ r: FaceAnalyzer.Result, audio a: AudioAnalyzer.Snapshot, tMs: Int64, voiceSelf: Bool?, voiceFaceValid: Bool,
                        voiceReason: VoiceSelfTracker.Reason? = nil) {
        guard cameraActive, r.captureMs >= minimumCurrentCameraCaptureMs else { return }
        watchGap(tMs: tMs)   // コマが来なかった間（v1.19〜）
        latestAnalysisAt = Date()
        latestFaceMeasurementAt = Double(r.captureMs) / 1000
        eyeOpenLeftNow = r.face ? r.geo?["eye_open_left"] : nil
        eyeOpenRightNow = r.face ? r.geo?["eye_open_right"] : nil
        eyeBlinkLeftNow = r.face ? r.blendshapes["eyeBlinkLeft"].map { Double($0) } : nil
        eyeBlinkRightNow = r.face ? r.blendshapes["eyeBlinkRight"].map { Double($0) } : nil
        collectVoice(tMs: tMs, voiceSelf: voiceSelf, faceValid: r.face && voiceFaceValid, reason: voiceReason, audio: a)
        speakerGateFrame(tMs: tMs, voiceSelf: voiceSelf, reason: voiceReason?.rawValue)
        // 音の塊ごとに1回（XIAO は区間の始まりで見る。対応付けた区間の at は過去の時刻なので at では比べない）
        let newCoverageAudio = a.sampleStartMs.map { $0 > (lastAudioSampleStartMsCoverage ?? .min) } ?? (a.at > lastAudioAtCoverage)
        if newCoverageAudio, let db = a.rmsDb {
            lastAudioAtCoverage = a.at
            if let s = a.sampleStartMs { lastAudioSampleStartMsCoverage = s }
            pitchCoverage.add(t: a.at, db: db, f0: a.f0Hz != nil)
        }
        let tNow = Double(tMs) / 1000
        if voiceSelf == true { lastSelfVoiceT = tNow }
        if voiceSelf == false, voiceFaceValid { lastOtherVoiceT = tNow }   // 顔が読めていて口が動いていない声
        // 「本人以外の声」（v1.10.5〜）：選んでいる人の声の登録（今のモデル）があれば声紋で、無ければ今まで通り voice_self で。voice_self の記録・声の普段は変えない
        let bySpeaker = speakerOn && (PersonStore.shared.selected?.speaker?.model == SpeakerCriteria.model)
        let other = running && (bySpeaker ? speakerOther.other(nowMs: tMs)
                                          : tNow - lastOtherVoiceT <= 1 && tNow - lastSelfVoiceT > 1)
        if otherVoice != other { otherVoice = other }
        let selfNow = running && !other && tNow - lastSelfVoiceT <= 1
        if selfVoiceNow != selfNow { selfVoiceNow = selfNow }
        if otherVoiceBySpeaker != bySpeaker { otherVoiceBySpeaker = bySpeaker }
        let source = bySpeaker ? "speaker" : "voice_self"
        if running, otherVoiceSourceLogged != source {   // どちらで決めたかを記録に（記録の始め・変わったとき）
            otherVoiceSourceLogged = source
            logger.write(EventRecord(tMs: tMs, kind: "other_voice_source", value: .text(source)), notBefore: tMs)
        }
        // 顔を向ける・そむける：0.5秒以上続いたときだけ記録する（全コマで見る）
        if let c = head.add(tMs: tMs, face: r.face, yaw: r.pose?.yaw) {
            var e = EventRecord(tMs: c.tMs, kind: "head_turn", value: .text(c.value))
            e.head = c.to.rawValue; e.from = c.from.rawValue
            e.yawDeg = c.yawDeg.map { ($0 * 10).rounded() / 10 }
            logger.write(e)
            // 見る側へも（記録に書くのと同じもの。記録していないときは書かないので送らない）
            if running { link.addHeadTurn(LiveEvent(tMs: c.tMs, kind: "head_turn", value: c.value, head: c.to.rawValue)) }
        }
        trackFaceCount(r.faceCount, tMs: tMs)
        analyzedFrames += 1
        frames += 1
        if r.face { faceFrames += 1 }
        if r.procMs >= 0 { procSum += r.procMs; procN += 1 }
        latSum += r.latMs

        let captureT = Double(r.captureMs) / 1000
        let hostNow = CACurrentMediaTime()
        frameTimes.append(hostNow)
        if let i = frameTimes.firstIndex(where: { $0 >= hostNow - 2 }), i > 0 { frameTimes.removeFirst(i) }
        recentFace.append((captureT, r.face))
        recentFace.removeAll { $0.t < captureT - 1 }

        // 顔の絵：毎コマ、約0.2秒の移動平均でならす（間が1秒以上空いたら今の値から）
        if r.face {
            let a = captureT - lastShapeT > 1 ? 1 : 1 - exp(-max(captureT - lastShapeT, 0) / 0.2)
            for k in FaceSketch.keys {
                let x = Double(r.blendshapes[k] ?? 0)
                shapeSmooth[k] = (shapeSmooth[k] ?? x) + a * (x - (shapeSmooth[k] ?? x))
            }
            if let p = r.pose {
                for (k, x) in [("yaw", p.yaw), ("pitch", p.pitch), ("roll", p.roll)] {
                    shapeSmooth[k] = (shapeSmooth[k] ?? x) + a * (x - (shapeSmooth[k] ?? x))
                }
            }
            lastShapeT = captureT
        }

        // いつもとの違い：全コマで判定する（振り返りレポートと同じ。目を細めるのまばたきを外すため 0.2秒遅れて進む）
        let blink = r.face ? Double(((r.blendshapes["eyeBlinkLeft"] ?? 0) + (r.blendshapes["eyeBlinkRight"] ?? 0)) / 2) : nil
        let epochT = Double(tMs) / 1000
        if (blink ?? 0) >= DiffCriteria.blinkThreshold {
            lastBlinkT = epochT
            squintPending.removeAll { $0.t >= epochT - DiffCriteria.blinkPadS }   // 前 0.2秒の値も普段に数えない
        }
        if !squintPending.isEmpty {   // 後ろ 0.2秒にまばたきが無かった値だけ、普段に数える
            let ready = squintPending.filter { $0.t < epochT - DiffCriteria.blinkPadS }
            if !ready.isEmpty {
                for p in ready { addBaselineValue(p.m, p.x) }
                squintPending.removeFirst(ready.count)
            }
        }
        var engineVoice: [Metric: Double] = [:]
        // 同じ音の結果を二度入れない（XIAO は区間の始まりで見る）
        let newEngineAudio = a.sampleStartMs.map { $0 > (lastAudioSampleStartMsEngine ?? .min) } ?? (a.at > lastAudioAtEngine)
        if newEngineAudio {
            lastAudioAtEngine = a.at
            if let s = a.sampleStartMs { lastAudioSampleStartMsEngine = s }
            if let db = a.rmsDb { engineVoice[.rmsDb] = Double(db) }
            if let f0 = a.f0Hz { engineVoice[.f0Hz] = Double(f0) }
        }
        let input = DiffInput(t: epochT, face: r.face, yaw: r.pose?.yaw, faceValues: Self.faceValues(r), blink: blink,
                              voice: engineVoice, voiceSelf: voiceSelf, voiceAvailable: a.isAvailable)
        engine.add(input)
        cueInput(input)   // 試すモードの間（v1.20〜）
        writeCoChanges()
        // 目を閉じている割合（v1.12〜）：5秒ごとに直近30秒の割合を記録に書く（判定・画面には使わない）
        if running, let er = eyesRatio.add(t: epochT, face: r.face, blink: blink) {
            var e = EventRecord(tMs: tMs, kind: "eyes_closed_ratio", value: nil)
            e.ratio = (er.ratio * 1000).rounded() / 1000; e.windowS = DiffCriteria.eyesRatioWindowS
            e.faceFrames = er.faceFrames; e.closedFrames = er.closedFrames
            logger.write(e, notBefore: tMs)
        }

        guard frames % 3 == 0 else { return }   // 画面の更新は 1/3 に間引く（記録は全コマ）

        let now = CACurrentMediaTime()
        let elapsed = now - startHost
        faceRatio = Double(faceFrames) / Double(frames)
        fps = Double(frames) / max(elapsed, 0.001)
        procMs = procN > 0 ? procSum / Double(procN) : nil
        latMs = latSum / Double(frames)
        rmsDb = a.rmsDb
        f0Hz = a.f0Hz
        f0MeasurementAt = a.f0Hz == nil ? nil : a.at
        pitchRatio = pitchCoverage.ratio(now: CACurrentMediaTime())

        // 今の値
        let faceValues = Self.faceValues(r)

        let faceCount = recentFace.filter(\.face).count
        let readable = faceCount * 2 >= recentFace.count

        // 普段に数えるのは、ちゃんと映っていたコマだけ（顔が読めていて |yaw| < 35°、開いてから5秒より後）。
        // 声も同じ間のものだけ数える（ポケットに入れる音などを入れないため）
        let collecting = running && !baselineReady
        let warmingUp = now - sessionStartHost < Self.baselineWarmup
        let facing = r.pose.map { abs($0.yaw) < Self.baselineYawLimit } ?? false
        let valid = collecting && !warmingUp && readable && r.face && facing
        if collecting {
            // 前に見たコマからの幅を、今のコマの状態として数える（0.5秒より空いた分は数えない）
            if valid, let last = baselineLastT, captureT > last { baselineValidS += min(captureT - last, 0.5) }
            baselineLastT = captureT
            if valid { lastValidHost = now }
            // 目を閉じていた時間：普段に数えるのと同じコマで、判定と同じ決まり（顔の無いコマは何も変えない）
            let judgeable = !warmingUp && readable && (r.face ? facing : true)
            let (_, ended) = baselineClosed.step(t: captureT, judgeable: judgeable,
                                                 closed: blink.map { $0 >= DiffCriteria.eyesClosedThreshold })
            if let e = ended { baselineClosedS += e.end - e.start }
            // 数えた時間が10秒を超えてから判定する（数え始めは短い閉じでも2割を超えてしまうため、v1.6.1〜）
            let long = baselineValidS > Self.baselineEyesClosedMinS && baselineEyesClosedS > baselineValidS * Self.baselineEyesClosedRatio
            if baselineEyesClosedLong != long { baselineEyesClosedLong = long }
        }
        if valid {
            for (m, x) in faceValues {
                if m.blinkMasked {
                    // まばたき（と前後 0.2秒）のコマは普段に数えない。後ろ 0.2秒を確かめてから数える（目のまわりも、v1.12〜）
                    if epochT - lastBlinkT > DiffCriteria.blinkPadS { squintPending.append((epochT, m, x)) }
                } else {
                    addBaselineValue(m, x)
                }
            }
            if let b = r.box { boxStats.cx.add(b.cx); boxStats.cy.add(b.cy); boxStats.w.add(b.w) }
            // 左右の差の普段（v1.12〜）：まばたきのコマ（直前 0.2秒を含む）は外す。判定には使わない
            if epochT - lastBlinkT > DiffCriteria.blinkPadS {
                for (k, v) in Metric.asymmetry({ Double(r.blendshapes[$0] ?? 0) }) { asymStats[k, default: Welford()].add(v) }
            }
            // 顔の向き：記録に書くのと同じ 0.1° に丸めた値（振り返りレポートが記録のコマから数え直したものと同じになるように）
            if let p = r.pose {
                for (k, v) in [("yaw_deg", p.yaw), ("pitch_deg", p.pitch), ("roll_deg", p.roll)] {
                    poseStats[k, default: Welford()].add((v * 10).rounded() / 10)
                    if k == "yaw_deg" { poseYaw.append((v * 10).rounded() / 10) }
                }
            }
        }
        if faceReadable != readable { faceReadable = readable }
        faceShape = readable && !shapeSmooth.isEmpty ? shapeSmooth : nil

        if meshEnabled, readable, r.face, !r.mesh.isEmpty {
            mesh = FaceMesh(points: r.mesh, imageSize: r.imageSize, values: faceValues)
            meshLagSum += (now - captureT) * 1000; meshN += 1
            meshLagMs = meshLagSum / Double(meshN)
        } else if mesh != nil {
            mesh = nil
        }

        if collecting {
            let sec = Int(baselineValidS)
            if baselineValidS >= baselineTarget {
                finishBaseline(now: now)
            } else {
                if baselineSec != sec { baselineSec = sec }
                // ちらつかないよう、0.5秒数えられなかったら「待っています」にする
                let wait: String? = warmingUp ? "開いてから\(Int(Self.baselineWarmup))秒は数えません"
                    : now - lastValidHost > 0.5 ? "顔が映るのを待っています" : nil
                if baselineWait != wait { baselineWait = wait }
            }
        }
        // 声が出た（v1.7〜）は普段が無くても出すので、記録中はいつも更新する（普段が無い間、ほかの違いは出ない）
        if running { updateDifferences(latestT: epochT, faceReadable: readable) }
        checkFaceLimit(now: now)
        sendLive(r, now: now, readable: readable, values: faceValues, audio: a)
        adjustVideo(now: now)

        // グラフ：1秒に10回まで（解析のコマ/秒を落とさないため）。z は判定に使ったもの（約0.2秒前のコマ）
        if now - lastGraphHost >= 0.1, engine.processedT.isFinite {
            lastGraphHost = now
            graph.append(t: engine.processedT, z: running && comparing != nil ? engine.z : [:], values: engine.value,
                         baseline: running && comparing != nil ? baselineStats : nil)
        }
    }

    /// 見る側へ（1秒に10回まで）。映像・音声・顔の点は送らない
    /// 映像を送るかと、その間隔。送っていないときの解析コマ/秒を覚えておき、送っていて1割より落ちたら間隔を広げる
    private func adjustVideo(now: CFTimeInterval) {
        let on = UserDefaults.standard.bool(forKey: "sendVideo") && !link.viewers.isEmpty
        if videoSending != on { videoSending = on }
        guard now - lastVideoAdjust >= 1 else { return }
        lastVideoAdjust = now
        let recent = Double(frameTimes.count) / 2
        if !on {
            if now - startHost > 3 { fpsWithoutVideo = recent }
            videoInterval = VideoSender.fastest
        } else if let ref = fpsWithoutVideo {
            if recent < ref * 0.9 {
                videoInterval = min(videoInterval * 1.5, VideoSender.slowest)
            } else if recent >= ref * 0.97 {
                videoInterval = max(videoInterval / 1.2, VideoSender.fastest)
            }
        }
        video.configure(enabled: on, interval: videoInterval)
    }

    private func sendLive(_ r: FaceAnalyzer.Result, now: CFTimeInterval, readable: Bool,
                          values: [Metric: Double], audio a: AudioAnalyzer.Snapshot) {
        guard !link.viewers.isEmpty, now - lastLiveSent >= 0.09 else { return }
        lastLiveSent = now
        let captureMs = Int64((Date().timeIntervalSince1970 - (now - Double(r.captureMs) / 1000)) * 1000)
        let recordingID = running ? currentRecordingId : nil
        let selected = PersonStore.shared.selected
        let caregiverNames = speakerOn
            ? CaregiverStore.shared.voiceSpeakerProfiles().filter { $0.speaker?.model == SpeakerCriteria.model }
                .map { LiveProfileName(id: $0.id, name: $0.name) }
            : []
        link.updateProfileRoster(LiveProfileRoster(sessionID: recordingID,
            subjectID: recordingID == nil ? nil : selected?.id,
            subjectName: recordingID == nil ? nil : selected?.displayName, caregivers: caregiverNames))
        let activeChanges: [LiveChangeRecord] = recordingID.map { sessionID in
            diffItems.compactMap { item in
                guard let start = item.startT, let end = item.endT else { return nil }
                let startMs = Int64((start * 1000).rounded()), endMs = Int64((end * 1000).rounded())
                return LiveChangeRecord(id: "\(sessionID):\(item.target.key):\(startMs)", sessionID: sessionID,
                    target: item.target.key, label: item.shortText, above: item.above,
                    startMs: startMs, endMs: endMs, durationMs: max(0, endMs - startMs), state: "ongoing")
            }
        } ?? []
        let rmsAtMs: Int64? = a.at.isFinite && a.at > 0
            ? Int64(((Date().timeIntervalSince1970 - (now - a.at)) * 1000).rounded()) : nil
        let r1 = { (x: Double) in (x * 10).rounded() / 10 }
        let shape = faceShape?.mapValues { ($0 * 1000).rounded() / 1000 }
        link.send(LiveState(
            captureMs: captureMs, sentMs: Self.nowMs(), faceReadable: readable,
            yaw: r.pose.map { r1($0.yaw) }, pitch: r.pose.map { r1($0.pitch) }, roll: r.pose.map { r1($0.roll) },
            shape: shape,
            values: r.face ? Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, ($0.value * 1000).rounded() / 1000) }) : nil,
            rmsDb: a.rmsDb.map(Double.init), f0Hz: a.f0Hz.map(Double.init),
            differences: differences,
            baselineSec: comparing == nil ? baselineSec : nil, baselineTotal: Int(baselineTarget), baselineReady: baselineReady,
            baselineWait: baselineWait, insufficient: insufficient.map(\.label),
            recording: running, sessionStartedMs: sessionStartedAt.map { Int64($0.timeIntervalSince1970 * 1000) },
            scene: scene?.rawValue,
            faceRatio: faceRatio, fps: fps,
            z: comparing != nil ? liveZ : nil, diffs: running ? liveDiffs : nil, diffCount: running ? diffCount : nil,
            head: head.state?.rawValue,
            eyesClosed: comparing != nil && engine.eyesJudgeable ? engine.active[.eyesClosed] != nil : nil,
            voiceSec: running ? voiceSec : nil, voiceTotal: Int(DiffCriteria.voiceBaselineS), otherVoice: running ? otherVoice : nil,
            directionVersion: FaceDirection.version,
            voiceOn: running ? engine.active[.voiceOn] != nil : nil,
            voiceWait: running && voiceSec != nil ? voiceWait : nil,
            personName: running ? selected?.displayName : nil,
            markDetails: running ? (PersonStore.shared.selected?.markOptions ?? .initial).header : nil,
            pastMarks: running ? pastMarks.summary(for: PastMarks.key(lastChange?.diffs ?? [])) : nil,
            sessionID: recordingID, subjectID: recordingID == nil ? nil : selected?.id,
            rmsAtMs: rmsAtMs, activeChanges: activeChanges, speakerEnabled: running ? speakerOn : nil,
            defaultBaselineID: defaultBaselineID, baselineSource: comparing == nil ? nil : "default_face",
            baselineLoaded: defaultBaselineID != nil && comparing != nil,
            baselineStatus: baselineWait ?? (comparing != nil ? "デフォルト基準線で比較中" : nil),
            cameraPosition: (lensInUse ?? camera.lens).rawValue,
            faceAcquisitionStatus: readable ? "取得中" : "取得不能"))
    }

    private func makeLiveChange(_ segment: DiffSegment, sessionID: String, state: String) -> LiveChangeRecord {
        let startMs = Int64((segment.startT * 1000).rounded()), endMs = Int64((segment.endT * 1000).rounded())
        return LiveChangeRecord(id: "\(sessionID):\(segment.target.key):\(startMs)", sessionID: sessionID,
            target: segment.target.key, label: segment.message,
            above: segment.target.isFact ? nil : segment.above, startMs: startMs, endMs: endMs,
            durationMs: max(0, endMs - startMs), state: state)
    }

    /// 映っている顔の数が変わって0.5秒続いたら、event（kind: "faces"、count）を書く。最初に決まった数は書かない
    private func trackFaceCount(_ n: Int, tMs: Int64) {
        guard n != faceCount else { faceCountPending = nil; return }
        if faceCountPending?.n != n { faceCountPending = (n, tMs) }
        guard let p = faceCountPending, tMs - p.tMs >= 500 else { return }
        let first = faceCount == nil
        faceCount = n; faceCountPending = nil
        guard !first, running else { return }
        var e = EventRecord(tMs: p.tMs, kind: "faces", value: nil)
        e.count = n
        logger.write(e)
    }

    /// 10秒ごとに、カメラから解析に渡したコマのうち解析できた割合を数える（顔を1つ探しているときも。「数字」のページに出す）。
    /// 顔を2つまで探していて9割を下回ったら、1つに戻して記録に書く。映像を送っている間は、そちらで落ちることがあるので戻さない
    private func checkFaceLimit(now: CFTimeInterval) {
        guard cameraActive else { facesCheck = nil; return }
        let submitted = face.submittedCount()
        guard let c = facesCheck else { facesCheck = (now, submitted, analyzedFrames); return }
        guard now - c.host >= 10 else { return }
        let sent = submitted - c.submitted, done = analyzedFrames - c.analyzed
        facesCheck = (now, submitted, analyzedFrames)
        guard sent > 30 else { return }
        analyzedRatio = min(1, Double(done) / Double(sent))
        guard maxFaces > 1, !videoSending, Double(done) < Double(sent) * 0.9 else { return }
        do { try face.setNumFaces(1) } catch { return }
        maxFaces = 1
        noteGap("face_reload")   // 作り直している間は解析に渡せない（v1.19〜、frame_gap の理由）
        let msg = String(format: "解析コマ/秒が落ちたため、探す顔の数を1にしました（カメラ %.1f → 解析 %.1f コマ/秒）",
                         Double(sent) / (now - c.host), Double(done) / (now - c.host))
        var e = EventRecord(tMs: Self.nowMs(), kind: "faces_limit", value: .text(msg))
        e.count = 1
        logger.write(e)
        status = msg
    }

    /// 重なりのできごと（v1.12〜）を記録に書く（終わったもの。at_end：記録の終わりで打ち切った）。画面・見る側には出さない
    private func writeCoChanges(atEnd: Bool = false) {
        guard !engine.coDet.finished.isEmpty else { return }
        for c in engine.coDet.finished where running {
            var e = EventRecord(tMs: Int64((c.startT * 1000).rounded()), kind: "co_change", value: nil)
            e.endMs = Int64((c.endT * 1000).rounded()); e.durationS = (c.seconds * 10).rounded() / 10
            e.above = c.above; e.metrics = c.metricKeys; e.groups = c.groupKeys
            if atEnd { e.atEnd = true }
            logger.write(e)
        }
        engine.coDet.finished = []
    }

    /// アプリと同じ式（左右の平均）。顔が無いときは空
    static func faceValues(_ r: FaceAnalyzer.Result) -> [Metric: Double] {
        guard r.face else { return [:] }
        // 表情のまとまり（v1.12〜）と、顔の点の距離（v1.15〜。|yaw| > 25° のコマは無い）も
        return Metric.faceValues { Double(r.blendshapes[$0] ?? 0) }.merging(Metric.geometryValues(r.geo)) { a, _ in a }
    }

    /// 普段に1つ数える（値の幅も、v1.15〜）
    private func addBaselineValue(_ m: Metric, _ x: Double) {
        stats[m, default: Welford()].add(x)
        baseVals[m, default: []].append(x)
        let r = rangeStats[m]
        rangeStats[m] = (min(r?.lo ?? x, x), max(r?.hi ?? x, x))
    }

    /// DiffEngine が判定した違いを、画面・見る側・記録の change に出す。
    /// z =（0.3秒でならした今の値 − 普段の平均）÷ max(普段の標準偏差, 下限)。|z| ≥ 2 が 0.5秒続いたら違い、|z| < 1.5 が 0.5秒で終わり
    private func updateDifferences(latestT: Double, faceReadable: Bool) {
        let newlyEnded = engine.finished.filter(\.shown)
        if !newlyEnded.isEmpty {
            var known = Set(recentEndedChanges.map(\.id))
            let additions = newlyEnded.filter { known.insert($0.id).inserted }
            recentEndedChanges.append(contentsOf: additions)
            for segment in additions {
                let state: String = switch segment.endReason {
                case .unavailable: "interrupted"
                case .recordingEnded: "recording_ended"
                case .natural: "ended"
                }
                if segment.target == .voiceOn {
                    let startMs = Int64((segment.startT * 1000).rounded())
                    let endMs = Int64((segment.endT * 1000).rounded())
                    var event = EventRecord(tMs: endMs, kind: "voice_candidate_interval", value: .text(state))
                    event.startMs = startMs
                    event.endMs = endMs
                    event.durationS = max(0, segment.seconds)
                    if segment.endReason == .unavailable { event.reason = "face_or_camera_unavailable" }
                    logger.write(event, notBefore: endMs)
                }
                if let sessionID = currentRecordingId {
                    link.sendChange(makeLiveChange(segment, sessionID: sessionID, state: state))
                }
            }
            if recentEndedChanges.count > 24 { recentEndedChanges.removeFirst(recentEndedChanges.count - 24) }
        }
        // グラフの「目を閉じていた時間」の薄い帯（終わったものと、続いているもの）
        for s in engine.finished where s.target == .eyesClosed { graph.setClosed(s) }
        if let s = engine.active[.eyesClosed] { graph.setClosed(s) }
        engine.finished.removeAll()
        let shown = DiffTarget.all.compactMap { engine.active[$0] }.filter(\.shown)
        let messages = shown.map { "\($0.message)（\(Int(max(0, latestT - $0.startT)))秒）" }
        let keys = shown.map(\.key)
        let diffKeys = keys.filter { !$0.hasPrefix(DiffTarget.voiceOnKey + ":") }   // 声が出たは違いの数に入れない（v1.7〜）
        if differences != messages { differences = messages; diffTargets = shown.map(\.target) }
        let items = shown.map { DiffItem(target: $0.target, above: $0.above,
            seconds: Int(max(0, latestT - $0.startT)), startT: $0.startT, endT: $0.endT) }
        if diffItems != items { diffItems = items }
        if meterZ != engine.z { meterZ = engine.z }
        if eyesOffYaw != engine.eyesYawExcluded { eyesOffYaw = engine.eyesYawExcluded }
        let dm = Dictionary(uniqueKeysWithValues: shown.compactMap { s in s.metric.map { ($0, s.above) } })
        if diffMetrics != dm { diffMetrics = dm }
        // 見る側へは今までの6つだけ（v1.12 の表情のまとまりは送らない）
        // Viewer に送る顔の z は、データタブと顔模型の比較表示で共用する。
        // 音声指標も従来どおり main のみ送る。
        liveZ = Dictionary(uniqueKeysWithValues: engine.z.filter { $0.key.isFace }.map { ($0.key.rawValue, ($0.value * 100).rounded() / 100) })
        liveDiffs = shown.map { LiveDiff(metric: $0.target.key, above: $0.above, seconds: Int(max(0, latestT - $0.startT))) }

        if lastChange == nil || lastChange!.diffs != keys || lastChange!.faceReadable != faceReadable {
            diffCount += Set(diffKeys).subtracting(lastChange?.diffs ?? []).count
            lastChange = (keys, faceReadable)
            var e = EventRecord(tMs: Self.nowMs(), kind: "change", value: .list(keys))
            cueChange(tMs: e.tMs, keys: keys)   // 試すモードの結果は、撮る側の change と同じ数え方（v1.20〜）
            e.faceReadable = faceReadable
            e.baseline = comparing?.rawValue   // どちらの普段で比べたか
            e.baselineID = defaultBaselineID; e.personId = PersonStore.shared.selectedID
            logger.write(e)
        }
    }
}

/// 本人の声を決める追跡（MediaPipe の結果のスレッドから呼ぶ。念のためロックする）
final class VoiceSelfBox: @unchecked Sendable {
    private var tracker = VoiceSelfTracker()
    private let lock = NSLock()

    struct Decision { let voiceSelf: Bool?; let faceValid: Bool; let reason: VoiceSelfTracker.Reason?
                      let corr: Double?; let corrOther: Double?; let match: VoiceSelfTracker.Match? }

    /// 本人の声を決める（rms・f0 は記録に書くのと同じ値）
    func add(t: Double, face: Bool, yaw: Double?, bs: [String: Double], rms: Double?, f0: Double?, otherJaw: Double?) -> Decision {
        lock.lock(); defer { lock.unlock() }
        let v = tracker.add(t: t, face: face, yaw: yaw, bs: bs, rms: rms, f0: f0, otherJaw: otherJaw)
        return Decision(voiceSelf: v, faceValid: tracker.faceValid, reason: tracker.reason,
                        corr: tracker.corr, corrOther: tracker.corrOther, match: tracker.match)
    }

    /// 保存した声の普段の声の高さを、この時刻のコマから使う（v1.9〜。nil で使わない）
    func setPitchRange(median: Double?, iqr: Double?, fromT: Double) {
        lock.lock(); defer { lock.unlock() }
        tracker.setPitchRange(median: median, iqr: iqr, fromT: fromT)
    }
}

/// 別のスレッドから読む Bool（記録中か）
final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
}

// MARK: 試すモード（v1.18〜、設定の「確かめる用の設定」から。撮る側だけ）
extension AnalysisModel {
    /// 今の段：baseline＝普段を取り直している、step＝指示（CuePlan.steps の番号）、computing＝結果を計算している
    enum CueStage: Equatable { case baseline, step(Int), computing }

    /// 試すモードを始める：「普段を取り直す（表情だけ）」をしてから、普段がそろったら指示を順に出す
    func startCues() {
        guard running, cueStage == nil else { return }
        cueResult = nil; cueError = nil
        cueInputs = []; cueChanges = []; cueCues = []; cueBase = nil
        logger.write(EventRecord(tMs: Self.nowMs(), kind: "cue_run", value: .text("start")))
        restart(.face)
        cueStage = .baseline
        cueTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // 普段がそろうまで待つ（取り直したので、今日の普段で比べ始めたら）
            while !Task.isCancelled, self.comparing == nil {
                try? await Task.sleep(for: .milliseconds(200))
            }
            // 試すモードの間に比べる普段（v1.20〜：結果は記録を読み直さず、この普段と試すモードの間の入力から出す）
            if let f = self.usedFace {
                let face = f.metrics.filter { Metric(rawValue: $0.key)?.isFace ?? false }
                self.cueBase = (face, self.usedVoice, Self.baselineYaw(self.todayBaseline?.pose), self.calibFloors(face))
            }
            self.cueChanges = [(Double(Self.nowMs()) / 1000, self.lastChange?.diffs ?? [])]   // 始めたときに続いている違いは「始まった」と数えない
            for (i, st) in CuePlan.steps.enumerated() {
                guard !Task.isCancelled else { return }
                let start = Self.nowMs(), end = start + Int64(st.seconds * 1000)
                self.cueStage = .step(i)
                self.cueRemaining = Int(st.seconds.rounded(.up))
                UIImpactFeedbackGenerator(style: .light).impactOccurred()   // 指示が変わったことを、画面を見ていなくても分かるように
                while !Task.isCancelled, Self.nowMs() < end {
                    self.cueRemaining = Int((Double(end - Self.nowMs()) / 1000).rounded(.up))
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard !Task.isCancelled, self.running else { return }
                var e = EventRecord(tMs: end, kind: "cue", value: .text(st.kind.rawValue))
                e.startMs = start; e.endMs = end
                self.logger.write(e)
                self.cueCues.append(Cue(kind: st.kind, start: Double(start) / 1000, end: Double(end) / 1000))
            }
            self.logger.write(EventRecord(tMs: Self.nowMs(), kind: "cue_run", value: .text("end")))
            // 最後の指示のあと graceS 秒の入力も使う（指示の終わりから2秒後までに始まったものも数える）。
            // XIAO はコマが音声を待ってから入るので（最大 maxWaitS）、その分も待つ
            let joinWaitS = self.activeInputIsXiao ? XiaoAVJoin<FaceAnalyzer.Result>.defaultMaxWaitS : 0
            try? await Task.sleep(for: .seconds(CueReport.graceS + 0.5 + joinWaitS))
            guard !Task.isCancelled else { return }
            await self.finishCues()
        }
    }

    /// 途中でやめる（記録には cue_run: stopped。そこまでの指示は記録に残る）
    func stopCues() {
        guard cueStage != nil else { return }
        cueTask?.cancel(); cueTask = nil
        if running { logger.write(EventRecord(tMs: Self.nowMs(), kind: "cue_run", value: .text("stopped"))) }
        cueStage = nil
        cueInputs = []; cueChanges = []
    }

    /// 記録を閉じるとき（裏に回った・記録を終えた）
    func cancelCues() {
        cueTask?.cancel(); cueTask = nil
        cueStage = nil
        cueInputs = []; cueChanges = []
    }

    /// 試すモードの間の入力（記録に書いたコマと同じもの）。撮る側の判定に渡したあとで呼ぶ
    fileprivate func cueInput(_ x: DiffInput) {
        guard case .step = cueStage else { return }   // 最後の指示のあと graceS 秒も、まだ最後の段のまま
        cueInputs.append(x)
    }

    /// 撮る側の change の行（記録に書いたのと同じ時刻・中身）
    fileprivate func cueChange(tMs: Int64, keys: [String]) {
        guard case .step = cueStage else { return }
        cueChanges.append((Double(tMs) / 1000, keys))
    }

    /// 終わった：結果を出し（記録は読み直さない。v1.20〜：12MB の記録を読み直す間、カメラのコマが止まっていたため）、その人の最大を保存する
    private func finishCues() async {
        cueStage = .computing
        guard let base = cueBase else { cueStage = nil; cueError = "普段がそろわないまま終わりました"; return }
        let inputs = cueInputs, cues = cueCues, changes = cueChanges
        cueInputs = []; cueChanges = []
        let frames = inputs.filter(\.face).map { (t: $0.t, v: $0.faceValues) }
        let mx = Calibration.maxima(frames: frames, cues: cues)
        let faceNow = Self.engineBaseline(base.face, floors: base.floors)
        let faceAfter = mx.isEmpty ? nil : Self.engineBaseline(base.face, floors: Calibration.floors(ref: { m in
            guard let st = base.face[m.rawValue], !st.insufficient else { return nil }
            return st.median ?? st.mean
        }, max: mx))
        let voice = base.voice.map { Self.engineBaseline($0) }
        let yaw = base.yaw
        beginWork("cue_result")
        // 低い優先度で（カメラ・解析の邪魔をしないように）。数千コマを判定し直すだけで、ファイルは読まない
        let trial = await Task.detached(priority: .utility) { () -> CueTrial in
            func run(_ face: [Metric: DiffEngine.Stat]) -> CueReplay {
                var e = DiffEngine()
                e.zLog = []
                e.setBaseline(face, part: .face, yaw: yaw)
                if let voice { e.setBaseline(voice, part: .voice) }
                var segs: [DiffSegment] = []
                for x in inputs { e.add(x); segs += e.finished; e.finished = [] }
                e.flush(); segs += e.finished
                return CueReplay(segments: segs, coChanges: e.coDet.finished, zLog: e.zLog ?? [])
            }
            return CueTrial.compute(cues: cues, changes: changes, before: run(faceNow), after: faceAfter.map(run), maxima: mx)
        }.value
        endWork("cue_result")
        guard cueStage == .computing else { return }   // 計算している間に記録を閉じた
        cueStage = nil
        cueResult = trial
        guard !trial.max.isEmpty else { return }
        var e = EventRecord(tMs: Self.nowMs(), kind: "calibration", value: nil)
        e.max = trial.max
        e.camera = (lensInUse ?? camera.lens).rawValue
        logger.write(e)
        if let p = PersonStore.shared.selected {
            PersonStore.shared.setCalibration(p.id, PersonCalibration(savedMs: Self.nowMs(), camera: e.camera ?? "", max: trial.max))
            showMessage("\(p.displayName)の動く幅を保存しました（次に普段を決めたときから使います）")
        }
    }

    /// 端末の熱の状態（v1.18〜、記録の event kind: "thermal"。解析のコマ/秒が落ちたときに見分けるため）
    func writeThermal() {
        guard running else { return }
        let s: String = switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
        logger.write(EventRecord(tMs: Self.nowMs(), kind: "thermal", value: .text(s)))
    }
}

// MARK: コマが来なかった間（v1.19〜）
extension AnalysisModel {
    /// コマが来なくなる理由になりうることがあった（frame_gap の reason に入れる）
    func noteGap(_ reason: String) {
        let now = Self.nowMs()
        gapNotes.append((now, reason))
        gapNotes.removeAll { $0.tMs < now - 120_000 }
    }

    /// アプリの状態（inactive：コントロールセンター・通知・App スイッチャーなど。background：裏に回った）を記録に書く
    func writeAppState(_ state: String) {
        guard running else { return }
        if state != "active" { noteGap(state) }
        logger.write(EventRecord(tMs: Self.nowMs(), kind: "app_state", value: .text(state)))
    }

    /// カメラの割り込み（AVCaptureSession.wasInterrupted の理由 / 終わりは nil）
    func cameraInterrupted(_ reason: String?) {
        if let reason {
            if faceRegistrationAccumulator != nil { finishFaceRegistrationScan(outcome: .interrupted) }
            cameraInterruptionReason = reason
            previewFace = nil
            lastPreviewFaceHost = -.infinity
            guard running else { return }
            noteGap("camera_interrupted:\(reason)")
            engine.interruptVoiceOn()
            if engine.processedT.isFinite {
                updateDifferences(latestT: engine.processedT, faceReadable: false)
            }
        } else {
            cameraInterruptionReason = nil
        }
        guard running else { return }
        logger.write(EventRecord(tMs: Self.nowMs(), kind: reason == nil ? "camera_interruption_ended" : "camera_interrupted",
                                 value: reason.map { .text($0) }))
    }

    /// 重い処理を始めた・終えた（v1.20〜）：記録に event work（value：名前、start_ms・end_ms）を書き、その間の frame_gap の reason に work:名前 を入れる
    func beginWork(_ name: String) {
        activeWork[name] = Self.nowMs()
    }

    func endWork(_ name: String) {
        guard let s = activeWork.removeValue(forKey: name), running else { return }
        var e = EventRecord(tMs: Self.nowMs(), kind: "work", value: .text(name))
        e.startMs = s; e.endMs = Self.nowMs()
        logger.write(e)
    }

    /// コマが届いた：前のコマから frameGapMinMs 以上空いていたら event frame_gap を書く（t_ms＝前のコマ、end_ms＝このコマ）
    fileprivate func watchGap(tMs: Int64) {
        guard running else { gapLast = nil; return }
        let cam = camera.frameCounts(), fc = face.counts()
        defer { gapLast = (tMs, cam, fc) }
        guard let last = gapLast, tMs - last.tMs >= FrameGap.minMs else { return }
        var e = EventRecord(tMs: last.tMs, kind: "frame_gap", value: nil)
        e.endMs = tMs; e.gapMs = tMs - last.tMs
        let delivered = cam.delivered - last.cam.delivered, dropped = cam.dropped - last.cam.dropped
        let submitted = fc.submitted - last.face.submitted, notSub = fc.notSubmitted - last.face.notSubmitted
        let returned = fc.returned - last.face.returned
        e.cameraFrames = delivered; e.droppedFrames = dropped; e.submittedFrames = submitted
        e.notSubmittedFrames = notSub; e.returnedFrames = returned
        let notes = gapNotes.filter { $0.tMs >= last.tMs - 500 && $0.tMs <= tMs }.map(\.reason)
            + activeWork.keys.sorted().map { "work:\($0)" }   // その間に続いていた重い処理（v1.20〜）
        e.reason = FrameGap.reason(notes: notes,
                                  delivered: delivered, dropped: dropped, dropReason: cam.dropReason, submitted: submitted, returned: returned)
        logger.write(e)
        engine.interruptVoiceOn()
    }


}
