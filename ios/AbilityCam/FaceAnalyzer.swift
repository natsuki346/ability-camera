import AVFoundation
import QuartzCore
import UIKit
import MediaPipeTasksVision

/// MediaPipe Face Landmarker（背面カメラでも52種の表情の数値が取れる）
/// Mutable model and submitted-frame state are guarded by `lock`; callbacks are installed before input starts.
final class FaceAnalyzer: NSObject, FaceLandmarkerLiveStreamDelegate, @unchecked Sendable {
    enum AnalyzerError: LocalizedError {
        case modelMissing
        var errorDescription: String? { "表情解析モデル（face_landmarker.task）がありません。ios/setup.sh を実行してください" }
    }

    /// 顔の向き（度）。本人から見て右を向く＝yaw +、上を向く＝pitch +、頭の上が本人から見て右へ傾く＝roll +（v1.7.1〜、direction_version 2）。
    /// v1.6.1 までは映像で見て右が +（向かい合って見る人から見た右）だった
    struct Pose { let yaw: Double; let pitch: Double; let roll: Double }

    /// 顔の枠：中心 x・y と幅（解析した画像の中で 0〜1）
    struct Box { let cx: Double; let cy: Double; let w: Double }

    struct Result {
        let captureMs: Int          // 撮影された時刻（端末の起動からの ms、CACurrentMediaTime と同じ時計）
        let face: Bool
        let blendshapes: [String: Float]
        let keyPoints: [[Float]]    // 鍵となる顔の点 [x, y, z]
        let mesh: [CGPoint]         // 全478点の (x, y)、0〜1。画面の網目だけに使い、記録には入れない
        let imageSize: CGSize       // 解析した画像の大きさ（縦向き）
        let pose: Pose?
        let procMs: Double          // 解析に渡してから結果が返るまで
        let latMs: Double           // 撮影されてから結果が返るまで
        let faceCount: Int          // 映っていた顔の数（numFaces まで）
        let box: Box?               // 本人として使った顔の枠
        var otherJaw: Double? = nil // もう1つの顔の jawOpen（2つ映っているとき、v1.9〜。口と声のタイミングを顔ごとに見るため）
        var geo: [String: Double]? = nil   // 顔の点から求めた距離（v1.15〜。左右別 eye_open_left/right を含む。|yaw| > 25° のコマは nil）
        var geoPts: [[Float]]? = nil       // それに使った点 [x, y]（高さを 1 とした単位。x は幅÷高さ倍。v1.15〜、あとから確かめるため）
        var xiaoTrace: SourceTrace? = nil
        var analysisStartedMs: Int64? = nil
        var analysisCompletedMs: Int64? = nil
        var fetchToAnalysisMs: Int? = nil
    }

    struct SourceTrace: Sendable {
        let deviceID: String
        let seq: Int
        let capturedMs: Int64
        let macReceivedMs: Int64?
        let phoneReceivedMs: Int64
        let phoneReceivedUptimeMs: Double
    }

    /// 鼻先・額・あご・両目尻・両口角（追跡の安定性を後で確かめる用）
    static let keyPointIndices = [1, 10, 152, 33, 263, 61, 291]

    private var landmarker: FaceLandmarker?
    /// 一度に探す顔の数（v1.2〜は2。解析コマ/秒が落ちるときは1に戻す）
    private(set) var numFaces = 2
    /// 2つ映ったときに本人として選ぶ、普段の顔の位置と大きさ（無いときは大きいほう）
    private var preferred: (box: Box, sd: Box)?
    /// Detection results are asynchronous. Keep the transform and face-selection
    /// settings that belonged to each submitted image instead of reading the
    /// latest camera settings when its result comes back.
    private struct SubmittedFrame {
        let submittedAt: CFTimeInterval
        let imageSize: CGSize
        let preferred: (box: Box, sd: Box)?
        let mirrored: Bool
        let sourceTrace: SourceTrace?
        let analysisStartedMs: Int64
    }
    private var submittedFrames: [Int: SubmittedFrame] = [:]
    private var lastTs = -1
    private var submitted = 0      // 解析に渡したコマの数（解析コマ/秒が落ちていないか見る）
    private var notSubmitted = 0   // 解析に渡せなかったコマ（探す顔の数を変えて作り直している間・時刻が戻った・画像にできなかった。v1.19〜）
    private var returned = 0       // 結果が返ってきたコマ（v1.19〜。渡したのに返らないコマは MediaPipe が捨てたもの）
    private var imageSize = CGSize.zero
    private var minimumAcceptedCaptureMs = Int.min
    private let lock = NSLock()

    /// 届いた映像の大きさ（横長なら、カメラに回転を決め直させる）
    var onImageSize: ((CGSize) -> Void)?

    /// MediaPipe のスレッドから呼ばれる
    var onResult: ((Result) -> Void)?

    override init() {
        super.init()
    }

    func submittedCount() -> Int {
        lock.lock(); defer { lock.unlock() }
        return submitted
    }

    /// 解析に渡した・渡せなかった・結果が返ったコマの数（v1.19〜、記録の frame_gap）
    func counts() -> (submitted: Int, notSubmitted: Int, returned: Int) {
        lock.lock(); defer { lock.unlock() }
        return (submitted, notSubmitted, returned)
    }

    /// 普段の顔の位置と大きさ（標準偏差には下限 0.05 をかける）
    func setPreferred(_ s: FaceBoxStats?) {
        lock.lock(); defer { lock.unlock() }
        preferred = s.map { (Box(cx: $0.cx.mean, cy: $0.cy.mean, w: $0.w.mean),
                             Box(cx: max($0.cx.std, 0.05), cy: max($0.cy.std, 0.05), w: max($0.w.std, 0.05))) }
    }

    /// Ignore detections captured before a camera switch. Their callbacks can
    /// arrive later and must not replace the new camera's live state.
    func acceptResultsCaptured(from minimumMs: Int) {
        lock.lock(); minimumAcceptedCaptureMs = minimumMs; lock.unlock()
    }

    /// 探す顔の数を変える（作り直す）
    func setNumFaces(_ n: Int) throws {
        lock.lock()
        let changed = n != numFaces
        numFaces = n
        if changed { landmarker = nil }
        lock.unlock()
        if changed { try load() }
    }

    func load() throws {
        lock.lock()
        let has = landmarker != nil, n = numFaces
        lock.unlock()
        guard !has else { return }
        guard let path = Bundle.main.path(forResource: "face_landmarker", ofType: "task") else {
            throw AnalyzerError.modelMissing
        }
        let o = FaceLandmarkerOptions()
        o.baseOptions.modelAssetPath = path
        o.runningMode = .liveStream
        o.numFaces = n
        o.outputFaceBlendshapes = true
        o.outputFacialTransformationMatrixes = true
        o.faceLandmarkerLiveStreamDelegate = self
        let lm = try FaceLandmarker(options: o)
        lock.lock(); landmarker = lm; lock.unlock()
    }

    private struct ScanDiagnostics {
        let cameraStart: Int
        var inputs = 0, calls = 0, successes = 0, errors = 0, faces = 0
        var firstError: String?
    }
    private var scanDiagnostics: ScanDiagnostics?

    func beginScanDiagnostics(cameraCount: Int) {
        lock.lock(); defer { lock.unlock() }
        scanDiagnostics = ScanDiagnostics(cameraStart: cameraCount)
    }

    func endScanDiagnostics(cameraCount: Int) {
        lock.lock()
        let stats = scanDiagnostics, initialized = landmarker != nil
        scanDiagnostics = nil
        lock.unlock()
        guard let s = stats else { return }
        print("[face-registration] camera_frames_received=\(cameraCount - s.cameraStart) frames_submitted_to_analyzer=\(s.inputs) analyzer_initialized=\(initialized) analyzer_invocations=\(s.calls) analyzer_success=\(s.successes) analyzer_errors=\(s.errors) face_detected_count=\(s.faces) first_error_category=\(s.firstError ?? "none")")
    }

    // Caller holds lock. Only fixed categories enter the scan summary.
    private func scanError(_ category: String) {
        scanDiagnostics?.errors += 1
        if scanDiagnostics?.firstError == nil { scanDiagnostics?.firstError = category }
    }

    func process(_ sampleBuffer: CMSampleBuffer, analysisMirrored: Bool) {
        lock.lock(); scanDiagnostics?.inputs += 1; lock.unlock()
        let ms = Int(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer)) * 1000)
        let size: CGSize
        if let pb = CMSampleBufferGetImageBuffer(sampleBuffer) {
            size = CGSize(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
        } else { size = imageSize }
        do {
            let image = try MPImage(sampleBuffer: sampleBuffer, orientation: .up)
            submit(image, timestampMs: ms, size: size, mirrored: analysisMirrored)
        } catch { lock.lock(); scanError("image_conversion"); lock.unlock(); noteNotSubmitted() }
    }

    /// Keep the JPEG's pixel orientation. The v0 wire format carries no rotation metadata and
    /// the firmware sends the camera sensor's native 640x480 pixels.
    func processJPEG(_ data: Data, timestampMs: Int, analysisMirrored: Bool = false,
                     sourceTrace: SourceTrace? = nil) {
        guard let source = UIImage(data: data) else {
            if let sourceTrace { print("[xiao-face-diag] device=\(sourceTrace.deviceID) seq=\(sourceTrace.seq) stage=jpeg_decode ok=0 bytes=\(data.count)") }
            noteNotSubmitted(); return
        }
        guard let cgImage = source.cgImage else {
            if let sourceTrace { print("[xiao-face-diag] device=\(sourceTrace.deviceID) seq=\(sourceTrace.seq) stage=cgimage_create ok=0 bytes=\(data.count) image_orientation=\(source.imageOrientation.rawValue)") }
            noteNotSubmitted(); return
        }
        if let sourceTrace {
            print("[xiao-face-diag] device=\(sourceTrace.deviceID) seq=\(sourceTrace.seq) stage=jpeg_decode ok=1 bytes=\(data.count) width=\(cgImage.width) height=\(cgImage.height) image_orientation=\(source.imageOrientation.rawValue) mp_orientation=up")
        }
        do {
            let image = try MPImage(uiImage: source, orientation: .up)
            submit(image, timestampMs: timestampMs,
                   size: CGSize(width: cgImage.width, height: cgImage.height), mirrored: analysisMirrored,
                   sourceTrace: sourceTrace)
        } catch {
            if let sourceTrace { print("[xiao-face-diag] device=\(sourceTrace.deviceID) seq=\(sourceTrace.seq) stage=mpimage_create ok=0 error_type=\(String(describing: type(of: error)))") }
            noteNotSubmitted()
        }
    }

    private func submit(_ image: MPImage, timestampMs ms: Int, size: CGSize, mirrored: Bool,
                        sourceTrace: SourceTrace? = nil) {
        lock.lock()
        guard let landmarker else {
            scanError("model_unavailable")
            notSubmitted += 1; lock.unlock()
            if let sourceTrace { print("[xiao-face-diag] device=\(sourceTrace.deviceID) seq=\(sourceTrace.seq) stage=mediapipe_submit ok=0 reason=model_unavailable") }
            return
        }   // 探す顔の数を変えて作り直している間
        guard ms > lastTs else {
            scanError("timestamp_order")
            notSubmitted += 1; lock.unlock()
            if let sourceTrace { print("[xiao-face-diag] device=\(sourceTrace.deviceID) seq=\(sourceTrace.seq) stage=mediapipe_submit ok=0 reason=timestamp_not_increasing") }
            return
        }   // 時刻は必ず増えていく必要がある
        scanDiagnostics?.calls += 1
        lastTs = ms
        submitted += 1
        imageSize = size
        let size = imageSize
        let analysisStartedMs = Int64(Date().timeIntervalSince1970 * 1000)
        submittedFrames[ms] = SubmittedFrame(submittedAt: CACurrentMediaTime(), imageSize: size,
                                              preferred: preferred, mirrored: mirrored,
                                              sourceTrace: sourceTrace, analysisStartedMs: analysisStartedMs)
        submittedFrames = submittedFrames.filter { $0.key > ms - 3000 }      // 返ってこなかったコマの分を掃除
        lock.unlock()
        onImageSize?(size)

        do {
            try landmarker.detectAsync(image: image, timestampInMilliseconds: ms)
            if let sourceTrace { print("[xiao-face-diag] device=\(sourceTrace.deviceID) seq=\(sourceTrace.seq) stage=mediapipe_submit ok=1 width=\(Int(size.width)) height=\(Int(size.height)) orientation=up") }
        } catch {
            if let sourceTrace { print("[xiao-face-diag] device=\(sourceTrace.deviceID) seq=\(sourceTrace.seq) stage=mediapipe_submit ok=0 error_type=\(String(describing: type(of: error)))") }
            reject(ms)
        }
    }

    private func reject(_ ms: Int) {
        lock.lock(); scanError("detect_async"); submittedFrames[ms] = nil; submitted -= 1; notSubmitted += 1; lock.unlock()
    }

    private func noteNotSubmitted() {
        lock.lock(); notSubmitted += 1; lock.unlock()
    }

    /// 本人として選ばなかった顔（いちばん大きいもの）の jawOpen（0.001 に丸める）。jawOpen は左右が無いので鏡でも同じ
    static func otherJaw(_ blend: [Classifications], boxes: [Box?], pick: Int) -> Double? {
        let others = boxes.indices.filter { $0 != pick && boxes[$0] != nil && blend.indices.contains($0) }
        guard let i = others.max(by: { boxes[$0]!.w < boxes[$1]!.w }) else { return nil }
        guard let s = blend[i].categories.first(where: { $0.categoryName == "jawOpen" })?.score else { return nil }
        return (Double(s) * 1000).rounded() / 1000
    }

    /// 変換行列（標準の顔 → カメラの座標。x 右・y 上・z 手前）から向きを求める
    static func pose(_ m: TransformMatrix) -> Pose? {
        guard m.rows >= 3, m.columns >= 3 else { return nil }
        // 平行移動（顔までの距離）が入っている側で、行と列の並びを見分ける
        let transposed = m.rows == 4 && m.columns == 4 && abs(m.value(atRow: 3, column: 2)) > abs(m.value(atRow: 2, column: 3))
        func r(_ i: Int, _ j: Int) -> Double { Double(transposed ? m.value(atRow: UInt(j), column: UInt(i)) : m.value(atRow: UInt(i), column: UInt(j))) }
        // 顔の正面の向き（標準の顔の +z）と、頭の上の向き（+y）
        let fx = r(0, 2), fy = r(1, 2), fz = r(2, 2)
        let ux = r(0, 1), uy = r(1, 1)
        let deg = 180 / Double.pi
        return Pose(yaw: atan2(fx, fz) * deg,
                    pitch: atan2(fy, (fx * fx + fz * fz).squareRoot()) * deg,
                    roll: atan2(ux, uy) * deg)
    }

    func faceLandmarker(_ faceLandmarker: FaceLandmarker,
                        didFinishDetection result: FaceLandmarkerResult?,
                        timestampInMilliseconds: Int,
                        error: Error?) {
        let now = CACurrentMediaTime()
        lock.lock()
        let submitted = submittedFrames.removeValue(forKey: timestampInMilliseconds)
        returned += 1
        guard let submitted, timestampInMilliseconds >= minimumAcceptedCaptureMs else {
            lock.unlock()
            print("[xiao-face-diag] stage=mediapipe_result seq=unknown timestamp_ms=\(timestampInMilliseconds) result=\(result == nil ? "none" : "present") faces=\(result?.faceLandmarks.count ?? 0) error=\(error == nil ? "none" : String(describing: type(of: error!))) context=expired")
            return   // the per-frame transform context expired; never reinterpret with current camera settings
        }
        if error != nil || result == nil { scanError("callback") }
        else {
            scanDiagnostics?.successes += 1
            if result?.faceLandmarks.contains(where: { !$0.isEmpty }) == true { scanDiagnostics?.faces += 1 }
        }
        let size = submitted.imageSize
        let pref = submitted.preferred
        let mir = submitted.mirrored
        lock.unlock()

        // 顔が2つ映ったら、普段の位置・大きさに近いほうを本人として使う（普段がまだ無ければ大きいほう）
        let faces = result?.faceLandmarks ?? []
        if let trace = submitted.sourceTrace {
            print("[xiao-face-diag] device=\(trace.deviceID) seq=\(trace.seq) stage=mediapipe_result result=\(result == nil ? "none" : "present") faces=\(faces.filter { !$0.isEmpty }.count) error=\(error == nil ? "none" : String(describing: type(of: error!))) width=\(Int(size.width)) height=\(Int(size.height))")
        }
        let boxes: [Box?] = faces.map { lms in
            guard !lms.isEmpty else { return nil }
            let xs = lms.map { Double($0.x) }, ys = lms.map { Double($0.y) }
            let x0 = xs.min()!, x1 = xs.max()!, y0 = ys.min()!, y1 = ys.max()!
            let cx = (x0 + x1) / 2
            return Box(cx: mir ? 1 - cx : cx, cy: (y0 + y1) / 2, w: x1 - x0)   // 鏡なら、背面と同じ向きの位置にする
        }
        var pick = 0
        if boxes.count > 1 {
            func dist(_ b: Box?) -> Double {
                guard let b else { return .infinity }
                guard let p = pref else { return -b.w }
                let dx = (b.cx - p.box.cx) / p.sd.cx, dy = (b.cy - p.box.cy) / p.sd.cy, dw = (b.w - p.box.w) / p.sd.w
                return dx * dx + dy * dy + dw * dw
            }
            pick = boxes.indices.min { dist(boxes[$0]) < dist(boxes[$1]) } ?? 0
        }

        var bs: [String: Float] = [:]
        var pts: [[Float]] = []
        var mesh: [CGPoint] = []
        var pose: Pose?
        var geo: [String: Double]?, geoPts: [[Float]]?
        let lms = faces.indices.contains(pick) ? faces[pick] : nil   // 網目（画面だけ）は映像のままの座標（プレビューも同じ鏡）
        if let lms, !lms.isEmpty {
            let blend = result?.faceBlendshapes ?? []
            for c in (blend.indices.contains(pick) ? blend[pick] : blend.first)?.categories ?? [] {
                if let name = c.categoryName { bs[name] = (c.score * 1000).rounded() / 1000 }
            }
            pts = Self.keyPointIndices.compactMap { i in
                guard i < lms.count else { return nil }
                let p = lms[i]
                return [mir ? 1 - p.x : p.x, p.y, p.z].map { ($0 * 10000).rounded() / 10000 }
            }
            if mir, pts.count == Self.keyPointIndices.count {   // 両目尻・両口角の左右を入れ替える（背面と同じ並び）
                pts.swapAt(3, 4); pts.swapAt(5, 6)
            }
            bs = FaceDirection.personRelativeBlendshapes(bs, analysisMirrored: mir)
            mesh = lms.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
            let mats = result?.facialTransformationMatrixes ?? []
            pose = (mats.indices.contains(pick) ? mats[pick] : mats.first).flatMap(Self.pose)
            // 変換行列の向きを、投入時に保存した鏡像条件で本人基準へ変換する。
            if let p = pose {
                let normalized = FaceDirection.personRelativePose(yaw: p.yaw, pitch: p.pitch,
                                                                  roll: p.roll, analysisMirrored: mir)
                pose = Pose(yaw: normalized.yaw, pitch: normalized.pitch, roll: normalized.roll)
            }
            // 顔の点の距離（v1.15〜）：x と y の縮尺をそろえる（高さを 1 に）。左右で平均するので鏡でも同じ値
            let ar = size.height > 0 ? Double(size.width / size.height) : 1
            let pt = { (i: Int) -> (x: Double, y: Double)? in
                guard i < lms.count else { return nil }
                let x = mir ? 1 - Double(lms[i].x) : Double(lms[i].x)
                return (x * ar, Double(lms[i].y))
            }
            geo = FaceGeometry.values(yaw: pose?.yaw, analysisMirrored: mir, pt)
            if geo != nil {
                geoPts = FaceGeometry.indices.compactMap { i in pt(i).map { [Float(($0.x * 10000).rounded() / 10000), Float(($0.y * 10000).rounded() / 10000)] } }
            }
        }
        onResult?(Result(
            captureMs: timestampInMilliseconds,
            face: !(lms?.isEmpty ?? true),
            blendshapes: bs,
            keyPoints: pts,
            mesh: mesh,
            imageSize: size,
            pose: pose,
            procMs: (now - submitted.submittedAt) * 1000,
            latMs: now * 1000 - Double(timestampInMilliseconds),
            faceCount: boxes.compactMap { $0 }.count,
            box: boxes.indices.contains(pick) ? boxes[pick] : nil,
            otherJaw: Self.otherJaw(result?.faceBlendshapes ?? [], boxes: boxes, pick: pick),
            geo: geo, geoPts: geoPts, xiaoTrace: submitted.sourceTrace,
            analysisStartedMs: submitted.analysisStartedMs,
            analysisCompletedMs: Int64(Date().timeIntervalSince1970 * 1000),
            fetchToAnalysisMs: submitted.sourceTrace.map { Int((now * 1000 - $0.phoneReceivedUptimeMs).rounded()) }
        ))
    }
}
