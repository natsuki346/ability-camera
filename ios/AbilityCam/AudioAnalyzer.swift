import AVFoundation
import Accelerate
import CoreML
import QuartzCore
import Speech

/// 音の設定（v1.10.2〜、記録の event audio_session）。打ち消し（エコーキャンセル）・自動の音量補正をしていないかを確かめるため
struct AudioSessionSummary: Encodable {
    let category: String
    let mode: String
    let voiceProcessing: Bool       // AVAudioEngine の inputNode の声の処理（エコーキャンセル・ノイズ除去）。オンにしていない
    let otherAudioPlaying: Bool     // 始めたときに、ほかのアプリの音が鳴っていたか
    let mixWithOthers: Bool         // ほかのアプリの音と混ぜて鳴らせる設定か
    let inputGainSettable: Bool
    let inputSampleRateHz: Double
    let inputChannelCount: Int
    enum CodingKeys: String, CodingKey {
        case category, mode, voiceProcessing = "voice_processing", otherAudioPlaying = "other_audio_playing", mixWithOthers = "mix_with_others", inputGainSettable = "input_gain_settable", inputSampleRateHz = "input_sample_rate_hz", inputChannelCount = "input_channel_count"
    }
}

/// マイクから音量と声の高さをその場で計算する。音声そのものは保存しない。
/// Analyzer callbacks are installed before capture starts; current snapshots use `lock` and
/// each live input source is consumed serially (microphone tap or XIAO replay).
final class AudioAnalyzer: @unchecked Sendable {
    private(set) var sessionSummary = AudioSessionSummary(category: "", mode: "", voiceProcessing: false, otherAudioPlaying: false, mixWithOthers: false, inputGainSettable: false, inputSampleRateHz: 0, inputChannelCount: 0)
    struct Snapshot {
        var rmsDb: Float?; var f0Hz: Float?; var at: CFTimeInterval = 0   // at = 計算した時刻（CACurrentMediaTime）
        // XIAO の音声を撮影時刻で対応付けたとき（AudioTimeline）：区間の始まり（撮影時刻と同じ時計の epoch ms）と対応の結果
        var sampleStartMs: Int64? = nil
        var match: AudioMatch? = nil
        /// 対応する音の区間があったか（記録の audio_available）。XIAO は match == .ok、iPhone のマイクは今まで通り at > 0
        var isAvailable: Bool { AudioMatch.available(match, at: at) }

        /// XiaoAVJoin の結果から。at は区間の始まりを CACurrentMediaTime の時計に直したもの
        static func joined(_ lookup: AudioLookup) -> Snapshot {
            guard lookup.match == .ok, let f = lookup.feature else { return Snapshot(match: lookup.match) }
            let ageS = Date().timeIntervalSince1970 - Double(f.startMs) / 1000
            return Snapshot(rmsDb: f.rmsDb, f0Hz: f.f0Hz, at: max(CACurrentMediaTime() - ageS, 1e-6),
                            sampleStartMs: f.startMs, match: .ok)
        }
    }

    /// XIAO の音声の区間（撮影時刻で顔のコマと対応付ける。AnalysisModel の XiaoAVJoin が引く）
    let xiaoTimeline = AudioTimelineStore()

    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var latest = Snapshot()
    private var pitch = PitchTracker()   // 音のスレッドの上でだけ触る
    private var tapInstalled = false
    private let transcriptionLock = NSLock()
    private var transcriptionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var transcriptionTask: SFSpeechRecognitionTask?
    private var transcriptionRecognizer: SFSpeechRecognizer?
    private var transcriptionToken: UUID?
    private var transcriptionHandler: ((String?, Bool, Bool, String?) -> Void)?
    private var transcriptionOwnsEngine = false
    private var transcriptionStartedAtMs: Int64?
    private var transcriptionLastSegmentEnd: TimeInterval?

    var current: Snapshot {
        lock.lock(); defer { lock.unlock() }
        let snapshot = latest
        guard AudioLevelHistory.isMeasurementFresh(at: snapshot.at, now: CACurrentMediaTime(),
                                                   staleAfter: Double(SpeakerCriteria.voiceGapS)) else {
            return Snapshot()
        }
        return snapshot
    }
    var inputSourceID: String? {
        AVAudioSession.sharedInstance().currentRoute.inputs.first.map { "\($0.portType.rawValue):\($0.uid)" }
    }

    /// 映像のコマごと（約33ms）の声の大きさ（v1.9.1〜）。音の塊ごとに、その塊の始まりの時刻（epoch ms）と区切りごとの dB を渡す（音のスレッドから呼ぶ）。
    /// 口の開きとのタイミングを振り返りレポートで見るため（記録の type: "audio" の行）。音声そのものは保存しない
    var onBlocks: ((_ startMs: Int64, _ blockMs: Double, _ db: [Double]) -> Void)?
    /// 直近のRMSと実測時刻（単調時計）を表示用へ渡す。音声そのものは渡さない。
    var onLevel: ((_ at: CFTimeInterval, _ rmsDB: Float) -> Void)?
    /// 話者の区別（v1.10〜）。nil なら計算しない（設定「話者の区別を記録する」がオフ、またはモデルが無い）
    var speaker: SpeakerFeed?
    var isRunning: Bool { engine.isRunning }

    func start() throws {
        if engine.isRunning { return }
        let s = AVAudioSession.sharedInstance()
        let otherBefore = s.isOtherAudioPlaying
        try s.setCategory(.record, mode: .measurement)   // 自動の音量補正やノイズ除去を切る
        try s.setActive(true)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        sessionSummary = AudioSessionSummary(category: s.category.rawValue, mode: s.mode.rawValue, voiceProcessing: input.isVoiceProcessingEnabled,
                                             otherAudioPlaying: otherBefore, mixWithOthers: s.categoryOptions.contains(.mixWithOthers),
                                             inputGainSettable: s.isInputGainSettable,
                                             inputSampleRateHz: format.sampleRate, inputChannelCount: Int(format.channelCount))
        let sr = Float(format.sampleRate)
        pitch.reset()
        guard !tapInstalled else { return }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buf, when in
            self?.consume(buf, sampleRate: sr, hostTime: when.hostTime, appendToTranscription: true)
        }
        tapInstalled = true
        do { try engine.start() }
        catch { engine.inputNode.removeTap(onBus: 0); tapInstalled = false; throw error }
    }

    func stop() {
        abortTranscription(message: "音声入力が中断されました。文字入力へ切り替えるか、もう一度お試しください", stopOwnedEngine: false)
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        lock.lock(); latest = Snapshot(); lock.unlock()
    }

    /// Uses the active Cam microphone tap when recording. Otherwise this same analyzer temporarily owns the tap.
    /// Recognition requires on-device support; raw buffers are never written to disk or sent by this app.
    func beginOnDeviceTranscription(update: @escaping (String?, Bool, Bool, String?) -> Void) async throws -> Int64 {
        guard !transcriptionIsActive() else { throw AudioTranscriptionError.alreadyRunning }
        let speechStatus: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard !Task.isCancelled else { throw AudioTranscriptionError.cancelled }
        guard speechStatus == .authorized else { throw AudioTranscriptionError.speechPermission }
        guard await AVAudioApplication.requestRecordPermission() else { throw AudioTranscriptionError.microphonePermission }
        guard !Task.isCancelled else { throw AudioTranscriptionError.cancelled }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ja-JP")) else { throw AudioTranscriptionError.localeUnavailable }
        guard recognizer.isAvailable else { throw AudioTranscriptionError.recognizerUnavailable }
        guard recognizer.supportsOnDeviceRecognition else { throw AudioTranscriptionError.onDeviceUnavailable }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        request.taskHint = .dictation
        let token = UUID()
        let ownsEngine = !engine.isRunning
        let startedAt = Self.nowMs()
        installTranscription(request: request, recognizer: recognizer, token: token,
            handler: update, ownsEngine: ownsEngine, startedAt: startedAt)
        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.deliverTranscription(token: token, text: result?.bestTranscription.formattedString,
                                       segments: result?.bestTranscription.segments ?? [],
                                       isFinal: result?.isFinal ?? false, error: error?.localizedDescription)
        }
        if !attachTranscriptionTask(task, token: token) { task.cancel() }
        do {
            if ownsEngine { try start() }
        } catch {
            abortTranscription(message: nil, stopOwnedEngine: false)
            throw AudioTranscriptionError.inputUnavailable(error.localizedDescription)
        }
        return startedAt
    }

    @discardableResult
    func finishOnDeviceTranscription() -> Int64 {
        let request = transcriptionLock.withLock { () -> SFSpeechAudioBufferRecognitionRequest? in
            let request = transcriptionRequest
            transcriptionRequest = nil
            return request
        }
        request?.endAudio()
        return Self.nowMs()
    }

    func cancelOnDeviceTranscription() { abortTranscription(message: nil, stopOwnedEngine: true) }

    private func appendTranscriptionBuffer(_ buffer: AVAudioPCMBuffer) {
        let request = transcriptionLock.withLock { transcriptionRequest }
        request?.append(buffer)
    }

    /// Consume one XIAO v0 PCM chunk through the same RMS, pitch, audio-block, and speaker paths
    /// as the microphone tap. The input bytes are decoded in memory and are not retained.
    @discardableResult
    func ingestXiaoPCM16LE(_ data: Data, capturedAtUnixMs: Int64,
                           notBeforeUnixMs: Int64? = nil) -> Bool {
        let sampleRate = 16_000.0
        guard data.count == 32_000,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                         channels: 1, interleaved: false) else { return false }
        // 区切り方（2048 サンプルずつ）と区間の始まり・終わりは XiaoPCM（AudioTimeline.swift）
        for block in XiaoPCM.blocks(byteCount: data.count, capturedAtUnixMs: capturedAtUnixMs) {
            let firstAllowedSample = XiaoPCM.firstSampleAtOrAfter(
                capturedAtUnixMs: capturedAtUnixMs, cutoffUnixMs: notBeforeUnixMs)
            let start = max(block.startSample, firstAllowedSample)
            let count = block.startSample + block.count - start
            guard count >= 512 else { continue }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                  let channel = buffer.floatChannelData?[0] else { return false }
            buffer.frameLength = AVAudioFrameCount(count)
            for index in 0..<count {
                channel[index] = XiaoPCM.sample(data, start + index)
            }
            let captureS = Double(capturedAtUnixMs) / 1000 + Double(start) / sampleRate
            let age = Date().timeIntervalSince1970 - captureS
            let hostS = max(0, CACurrentMediaTime() - age)
            let hostTime = AVAudioTime.hostTime(forSeconds: hostS)
            let sampleStartMs = capturedAtUnixMs + Int64(start) * 1000 / Int64(sampleRate)
            consume(buffer, sampleRate: Float(sampleRate), hostTime: hostTime, appendToTranscription: false,
                    sampleStartMs: sampleStartMs)
        }
        return true
    }

    /// sampleStartMs：XIAO の区間の始まり（epoch ms）。あれば analyze が xiaoTimeline に区間を足す（iPhone のマイクは nil）
    private func consume(_ buffer: AVAudioPCMBuffer, sampleRate: Float, hostTime: UInt64,
                         appendToTranscription: Bool, sampleStartMs: Int64? = nil) {
        analyze(buffer, sampleRate: sampleRate, sampleStartMs: sampleStartMs)
        blocks(buffer, sampleRate: sampleRate, hostTime: hostTime)
        if appendToTranscription { appendTranscriptionBuffer(buffer) }
        if let speaker {
            let snapshot = current
            speaker.feed(buffer, hostTime: hostTime,
                         voiced: SpeakerMath.voiced(f0: snapshot.f0Hz != nil, rmsDb: snapshot.rmsDb),
                         f0: snapshot.f0Hz != nil)
        }
    }

    private func deliverTranscription(token: UUID, text: String?, segments: [SFTranscriptionSegment], isFinal: Bool, error: String?) {
        let delivery: (handler: ((String?, Bool, Bool, String?) -> Void)?, stopEngine: Bool, startsNewSegment: Bool)? = transcriptionLock.withLock {
            guard transcriptionToken == token else { return nil }
            let handler = transcriptionHandler
            let startsNewSegment: Bool
            if let start = segments.first?.timestamp, let previousEnd = transcriptionLastSegmentEnd {
                startsNewSegment = start > previousEnd + 0.25
            } else {
                startsNewSegment = false
            }
            if let lastEnd = segments.map({ $0.timestamp + $0.duration }).max() {
                transcriptionLastSegmentEnd = max(transcriptionLastSegmentEnd ?? 0, lastEnd)
            }
            let terminal = isFinal || error != nil
            let stopEngine = terminal && transcriptionOwnsEngine
            if terminal {
                transcriptionRequest = nil; transcriptionTask = nil; transcriptionRecognizer = nil
                transcriptionToken = nil; transcriptionHandler = nil; transcriptionOwnsEngine = false; transcriptionStartedAtMs = nil
                transcriptionLastSegmentEnd = nil
            }
            return (handler, stopEngine, startsNewSegment)
        }
        guard let delivery else { return }
        let reportedError = error ?? (isFinal && (text?.isEmpty ?? true) ? "文字起こし結果がありません" : nil)
        DispatchQueue.main.async { delivery.handler?(text, isFinal, delivery.startsNewSegment, reportedError) }
        if delivery.stopEngine { stop() }
    }

    private func abortTranscription(message: String?, stopOwnedEngine: Bool) {
        let state = transcriptionLock.withLock { () -> (SFSpeechRecognitionTask?, ((String?, Bool, Bool, String?) -> Void)?, UUID?, Bool) in
            let state = (transcriptionTask, transcriptionHandler, transcriptionToken, stopOwnedEngine && transcriptionOwnsEngine)
            transcriptionRequest = nil; transcriptionTask = nil; transcriptionRecognizer = nil
            transcriptionToken = nil; transcriptionHandler = nil; transcriptionOwnsEngine = false; transcriptionStartedAtMs = nil
            transcriptionLastSegmentEnd = nil
            return state
        }
        state.0?.cancel()
        if let message, state.2 != nil { DispatchQueue.main.async { state.1?(nil, false, false, message) } }
        if state.3 { stop() }
    }

    private func transcriptionIsActive() -> Bool {
        transcriptionLock.withLock { transcriptionToken != nil }
    }

    private func installTranscription(request: SFSpeechAudioBufferRecognitionRequest, recognizer: SFSpeechRecognizer,
                                      token: UUID, handler: @escaping (String?, Bool, Bool, String?) -> Void,
                                      ownsEngine: Bool, startedAt: Int64) {
        transcriptionLock.withLock {
            transcriptionRequest = request; transcriptionRecognizer = recognizer; transcriptionToken = token
            transcriptionHandler = handler; transcriptionOwnsEngine = ownsEngine; transcriptionStartedAtMs = startedAt
            transcriptionLastSegmentEnd = nil
        }
    }

    private func attachTranscriptionTask(_ task: SFSpeechRecognitionTask, token: UUID) -> Bool {
        transcriptionLock.withLock {
            guard transcriptionToken == token else { return false }
            transcriptionTask = task
            return true
        }
    }

    private static func nowMs() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }

    /// 塊を約 1/30 秒ずつに区切って、それぞれの RMS（dB、0.1 に丸める）を求める
    private func blocks(_ buf: AVAudioPCMBuffer, sampleRate sr: Float, hostTime: UInt64) {
        guard let cb = onBlocks, let x = buf.floatChannelData?[0], sr > 0 else { return }
        let total = Int(buf.frameLength), step = max(Int((sr / 30).rounded()), 1)
        guard total >= step else { return }
        var out: [Double] = []
        var i = 0
        while i + step <= total {
            var ms: Float = 0
            vDSP_measqv(x + i, 1, &ms, vDSP_Length(step))
            let db = ms > 0 ? 10 * log10(ms) : -100
            out.append((Double(db) * 10).rounded() / 10)
            i += step
        }
        // 塊の始まりの時刻：音の時計（hostTime）は CACurrentMediaTime と同じ時計なので、今との差から epoch にする
        let hostS = hostTime > 0 ? AVAudioTime.seconds(forHostTime: hostTime) : CACurrentMediaTime() - Double(total) / Double(sr)
        let startMs = Int64(((Date().timeIntervalSince1970 - (CACurrentMediaTime() - hostS)) * 1000).rounded())
        cb(startMs, (Double(step) / Double(sr) * 1000 * 100).rounded() / 100, out)
    }

    private func analyze(_ buf: AVAudioPCMBuffer, sampleRate sr: Float, sampleStartMs: Int64? = nil) {
        guard let x = buf.floatChannelData?[0] else { return }
        let n = min(Int(buf.frameLength), 4096)
        guard n >= 512 else { return }

        // RMS と f0 の計算は AudioMeasure（式は変えずに移した）
        let m = AudioMeasure.measure(x, n: n, sampleRate: sr, pitch: &pitch, clock: { CACurrentMediaTime() })
        let db = m.db, f0 = m.f0, now = m.now

        lock.lock()
        latest = Snapshot(rmsDb: (db * 10).rounded() / 10, f0Hz: f0.map { ($0 * 10).rounded() / 10 }, at: now)
        lock.unlock()
        // XIAO：撮影時刻と同じ時計の区間として残す（値は記録に書くのと同じ 0.1 の丸め）
        if let s = sampleStartMs {
            xiaoTimeline.append(AudioFeature(startMs: s, endMs: XiaoPCM.endMs(startMs: s, samples: n, sampleRate: Double(sr)),
                                             rmsDb: (db * 10).rounded() / 10, f0Hz: f0.map { ($0 * 10).rounded() / 10 }))
        }
        onLevel?(now, (db * 10).rounded() / 10)
    }
}

enum AudioTranscriptionError: LocalizedError {
    case alreadyRunning, cancelled, speechPermission, microphonePermission, localeUnavailable, recognizerUnavailable, onDeviceUnavailable
    case inputUnavailable(String)
    var errorDescription: String? {
        switch self {
        case .alreadyRunning: "音声入力がすでに動作中です"
        case .cancelled: "音声入力をキャンセルしました"
        case .speechPermission: "音声認識の許可がありません"
        case .microphonePermission: "マイクの使用が許可されていません"
        case .localeUnavailable: "日本語の音声認識を利用できません"
        case .recognizerUnavailable: "音声認識を現在利用できません"
        case .onDeviceUnavailable: "この端末では端末内の音声認識に対応していません。音声は外部へ送信せず、文字入力をご利用ください"
        case .inputUnavailable(let reason): "マイク入力を開始できません：\(reason)"
        }
    }
}

/// 話者の区別の音の流れ（v1.10〜、docs/speaker-plan.md）。タップの中では計算しない：16kHz に変えて輪のバッファ（3秒、メモリだけ）に足すだけ。
/// 声が出ている間だけ（f0 がある、または声の大きさがしきい値以上。v1.10.2〜）、0.5秒ごとに、別の低い優先度のキューで直近の声のまとまり（最大3秒。1.5秒未満も）の埋め込みを求め、onEmbedding に渡す
/// 話者の区別の計算の、確かめる用の切り替え（v1.10.3〜。設定の「確かめる用の設定」、または起動引数 -speakerQoS userInitiated / -speakerComputeUnits all など。
/// 起動引数は UserDefaults に入るので、どちらでも同じ）。記録のヘッダ speaker_qos・speaker_compute_units
enum SpeakerSettings {
    static let qosKey = "speakerQoS", unitsKey = "speakerComputeUnits"
    static let qosChoices = ["utility", "userInitiated"]
    static let unitsChoices = ["cpuAndNeuralEngine", "all", "cpuOnly", "cpuAndGPU"]

    static var qosName: String { UserDefaults.standard.string(forKey: qosKey).flatMap { qosChoices.contains($0) ? $0 : nil } ?? "utility" }
    static var unitsName: String { UserDefaults.standard.string(forKey: unitsKey).flatMap { unitsChoices.contains($0) ? $0 : nil } ?? "cpuAndNeuralEngine" }
    static var qos: DispatchQoS { qosName == "userInitiated" ? .userInitiated : .utility }
    static func units(_ name: String) -> MLComputeUnits {
        switch name { case "all": return .all; case "cpuOnly": return .cpuOnly; case "cpuAndGPU": return .cpuAndGPU; default: return .cpuAndNeuralEngine }
    }
}

/// 話者の区別のモデルを、アプリの中で1回だけ読み込む（v1.10.3〜。v1.10.2 は記録ごとに読み込み直していて、iPhone で約5秒かかっていた）。
/// computeUnits を切り替えたときだけ読み込み直す
final class SpeakerModelStore {
    static let shared = SpeakerModelStore()
    struct Loaded { let units: String; let embedder: SpeakerEmbedder; let loadMs: Double; let plan: [String: Int]? }
    private let queue = DispatchQueue(label: "speaker-load", qos: .utility)
    private var loaded: Loaded?          // queue の上でだけ触る

    /// アプリを開いたとき・設定をオンにしたとき（待たない）
    func preload() {
        guard SpeakerEmbedder.bundledURL() != nil else { return }
        let u = SpeakerSettings.unitsName
        queue.async { _ = self.load(u) }
    }

    /// 読み込んだもの（cached：前に読み込んだものを使った）。まだなら、ここで読み込む（呼んだキューで待つ）
    func get(_ units: String) -> (loaded: Loaded, cached: Bool)? {
        queue.sync {
            let cached = loaded?.units == units
            return load(units).map { ($0, cached) }
        }
    }

    private func load(_ units: String) -> Loaded? {
        if let l = loaded, l.units == units { return l }
        guard let url = SpeakerEmbedder.bundledURL() else { return nil }
        let cu = SpeakerSettings.units(units)
        let t0 = CACurrentMediaTime()
        guard let e = SpeakerEmbedder(url: url, computeUnits: cu) else { return nil }
        let ms = (CACurrentMediaTime() - t0) * 1000
        // どこで動かす予定か（iOS 17.4〜）。async なので、この読み込みのキューで待つ
        var plan: [String: Int]?
        let sem = DispatchSemaphore(value: 0)
        Task.detached { plan = await SpeakerEmbedder.computePlan(url: url, computeUnits: cu); sem.signal() }
        sem.wait()
        let l = Loaded(units: units, embedder: e, loadMs: ms, plan: plan)
        loaded = l
        return l
    }
}

/// 1回の計算の内訳（v1.10.3〜、記録の speaker 行の calc_ms・fbank_ms・predict_ms・wait_ms）
struct SpeakerTiming {
    let calcMs: Double      // fbank とモデル（embed の中）
    let fbankMs: Double
    let predictMs: Double
    let waitMs: Double      // 声のまとまりが決まってから、計算を始めるまで（キューの待ち）
}

final class SpeakerFeed {
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var ring = SpeakerRing()            // lock の中でだけ触る
    private var converter: AVAudioConverter?
    private var outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeakerCriteria.sampleRate), channels: 1, interleaved: false)!
    private var busy = false
    private var lastRun = -Double.infinity
    private var embedder: SpeakerEmbedder?
    private let ready: Bool

    /// 埋め込みを求めた（音のスレッドではなく speaker のキュー）。endMs：使った声のまとまりの終わりの時刻（epoch ms）。
    /// calcMs は fbank とモデルの計算の合計。f0Ratio：そのまとまりで f0 が取れていた割合
    var onEmbedding: ((_ endMs: Int64, _ endAt: CFTimeInterval, _ spanS: Double, _ timing: SpeakerTiming, _ f0Ratio: Double?, _ embedding: [Float]) -> Void)?
    /// モデルを用意した：どこで動かす予定か（Neural Engine / GPU / CPU の演算の数）・computeUnits・読み込みにかかった時間・前に読み込んだものか（v1.10.2〜、記録の event speaker_model）
    var onModel: ((_ plan: [String: Int]?, _ computeUnits: String, _ loadMs: Double?, _ cached: Bool) -> Void)?
    let qosName: String
    let unitsName: String

    /// モデルが無ければ nil。キューの優先度と computeUnits は SpeakerSettings（記録を始めたときのもの）
    init?() {
        guard SpeakerEmbedder.bundledURL() != nil else { return nil }
        ready = true
        qosName = SpeakerSettings.qosName; unitsName = SpeakerSettings.unitsName
        queue = DispatchQueue(label: "speaker", qos: SpeakerSettings.qos)
        let units = unitsName
        queue.async { [weak self] in   // 読み込み（済んでいれば使い回す）も別のキューで
            let r = SpeakerModelStore.shared.get(units)
            self?.embedder = r?.loaded.embedder
            self?.onModel?(r?.loaded.plan, r == nil ? "failed" : units, r?.loaded.loadMs, r?.cached ?? false)
        }
    }

    func feed(_ buf: AVAudioPCMBuffer, hostTime: UInt64, voiced: Bool, f0: Bool) {
        guard ready else { return }
        if converter == nil || converter?.inputFormat != buf.format { converter = AVAudioConverter(from: buf.format, to: outFormat) }
        guard let conv = converter else { return }
        let cap = AVAudioFrameCount(Double(buf.frameLength) * outFormat.sampleRate / buf.format.sampleRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: cap) else { return }
        var given = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true; status.pointee = .haveData; return buf
        }
        guard err == nil, let x = out.floatChannelData?[0] else { return }
        let hostS = hostTime > 0 ? AVAudioTime.seconds(forHostTime: hostTime) : CACurrentMediaTime()
        let endS = hostS + Double(buf.frameLength) / buf.format.sampleRate
        lock.lock()
        ring.append(x, count: Int(out.frameLength))
        ring.mark(voiced: voiced, f0: f0, at: endS)
        let span = ring.span(now: endS)
        var job: (window: [Float], span: Double, f0Ratio: Double?, at: CFTimeInterval)?
        if voiced, let s = span, s >= SpeakerCriteria.minSpanS, endS - lastRun >= SpeakerCriteria.hopS - 1e-6, !busy {
            busy = true; lastRun = endS
            job = (ring.window(), s, ring.f0Ratio(spanS: s, now: endS), CACurrentMediaTime())
        }
        lock.unlock()
        guard let job else { return }
        let endMs = Int64(((Date().timeIntervalSince1970 - (CACurrentMediaTime() - endS)) * 1000).rounded())
        queue.async { [weak self] in
            guard let self else { return }
            defer { self.lock.lock(); self.busy = false; self.lock.unlock() }
            guard let emb = self.embedder else { return }
            let t0 = CACurrentMediaTime()
            guard let e = emb.embed(window: job.window, spanS: job.span) else { return }
            let timing = SpeakerTiming(calcMs: (CACurrentMediaTime() - t0) * 1000, fbankMs: e.fbankMs, predictMs: e.predictMs, waitMs: (t0 - job.at) * 1000)
            self.onEmbedding?(endMs, endS, job.span, timing, job.f0Ratio, e.embedding)
        }
    }
}

