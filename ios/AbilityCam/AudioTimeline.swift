import Foundation
import QuartzCore

/// Serializes admission of asynchronous analysis results with a session close.
/// The submit closure must enqueue all work that belongs to the open session;
/// close() returns only after any in-flight admission has finished submitting.
final class XiaoFrameAdmission {
    private let lock = NSLock()
    private var isOpen = false

    func open() {
        lock.lock(); defer { lock.unlock() }
        isOpen = true
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        isOpen = false
    }

    @discardableResult
    func submitIfOpen(_ submit: () -> Void) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard isOpen else { return false }
        submit()
        return true
    }
}

// XIAO の音声を、顔のコマの撮影時刻に合わせて対応付ける（v0）。
// 時刻はすべて XIAO の撮影時刻と同じ時計の epoch ms（XIAO の時計 + 起動時1回の offset）。
// 映像・音声そのものは持たない：区間ごとの音量と声の高さだけ。

/// 顔のコマに対応する音の区間があったか（記録の frame 行の audio_match）
enum AudioMatch: String, Sendable {
    case ok                       // 区間の中、または最寄りの区間との差が許容差以内
    case pending                  // まだ届いていない時刻（記録には書かない）
    case audioGap = "audio_gap"   // 前後の音は届いたが、この時刻の区間が無い（チャンクが抜けた）
    case audioLate = "audio_late" // 保持している最も古い区間より前、または待ち切れた（音は届いているが、この時刻の分が間に合わない）
    case noAudio = "no_audio"     // 待ち切れたとき、まだ音声が1つも届いていない
}

extension AudioMatch {
    /// 記録の audio_available：XIAO（match あり）は対応する音の区間があったとき（ok）だけ true。
    /// f0 が取れない（声の高さが無い）区間も ok なので true。match が無い（iPhone のマイク）は今まで通り at > 0
    static func available(_ match: AudioMatch?, at: Double) -> Bool { match.map { $0 == .ok } ?? (at > 0) }
}

/// 解析区間（最大 2048 サンプル）1つ分の値
struct AudioFeature: Equatable, Sendable {
    let startMs: Int64
    let endMs: Int64
    let rmsDb: Float
    let f0Hz: Float?
}

struct AudioLookup: Equatable, Sendable {
    let match: AudioMatch
    let feature: AudioFeature?
}

/// 届いた音の区間を時刻順に持つ。watermark（届いた音の最後の時刻）から keepMs より古いものは捨てる
struct AudioTimeline {
    static let keepMs: Int64 = 5000
    /// 最寄りの区間との差の許容（仮の値。docs/validation-log.md。チャンクのつなぎ目は 990〜1005ms 間隔で、前後に 5〜10ms ずれる）
    static let toleranceMs: Int64 = 20

    private(set) var features: [AudioFeature] = []
    private(set) var watermarkMs: Int64?

    mutating func reset() {
        features = []
        watermarkMs = nil
    }

    mutating func append(_ f: AudioFeature) {
        let i = (features.lastIndex { $0.startMs <= f.startMs }).map { $0 + 1 } ?? 0
        features.insert(f, at: i)
        let w = max(watermarkMs ?? f.endMs, f.endMs)
        watermarkMs = w
        let floor = w - Self.keepMs
        if let first = features.first, first.endMs < floor { features.removeAll { $0.endMs < floor } }
    }

    func lookup(_ t: Int64, toleranceMs: Int64 = AudioTimeline.toleranceMs) -> AudioLookup {
        guard let w = watermarkMs, t < w else { return AudioLookup(match: .pending, feature: nil) }
        guard let first = features.first else { return AudioLookup(match: .audioLate, feature: nil) }
        if let f = features.last(where: { $0.startMs <= t && t < $0.endMs }) { return AudioLookup(match: .ok, feature: f) }
        if t < first.startMs - toleranceMs { return AudioLookup(match: .audioLate, feature: nil) }
        let near = features.min { Self.distance($0, t) < Self.distance($1, t) }!
        return Self.distance(near, t) <= toleranceMs ? AudioLookup(match: .ok, feature: near) : AudioLookup(match: .audioGap, feature: nil)
    }

    private static func distance(_ f: AudioFeature, _ t: Int64) -> Int64 {
        t < f.startMs ? f.startMs - t : (t >= f.endMs ? t - f.endMs : 0)
    }
}

/// AudioTimeline をスレッドをまたいで使う（AudioAnalyzer が足し、XiaoAVJoin が引く）
final class AudioTimelineStore: @unchecked Sendable {
    private let lock = NSLock()
    private var timeline = AudioTimeline()

    func append(_ f: AudioFeature) { lock.lock(); timeline.append(f); lock.unlock() }
    func reset() { lock.lock(); timeline.reset(); lock.unlock() }
    func lookup(_ t: Int64, toleranceMs: Int64) -> AudioLookup {
        lock.lock(); defer { lock.unlock() }
        return timeline.lookup(t, toleranceMs: toleranceMs)
    }
    var watermarkMs: Int64? { lock.lock(); defer { lock.unlock() }; return timeline.watermarkMs }
    var features: [AudioFeature] { lock.lock(); defer { lock.unlock() }; return timeline.features }
}

/// XIAO v0 の PCM（16kHz・16bit・モノラル、1チャンク 32000B）の区切り方。AudioAnalyzer.ingestXiaoPCM16LE と同じ
enum XiaoPCM {
    static let sampleRate = 16_000
    static let chunkBytes = 32_000
    static let blockSamples = 2048

    /// First sample at or after an epoch-millisecond cutoff. At 16kHz each whole
    /// millisecond is exactly 16 samples, preserving the captured timestamp grid.
    static func firstSampleAtOrAfter(capturedAtUnixMs: Int64, cutoffUnixMs: Int64?) -> Int {
        guard let cutoffUnixMs, cutoffUnixMs > capturedAtUnixMs else { return 0 }
        return Int(cutoffUnixMs - capturedAtUnixMs) * 16
    }

    struct Block: Equatable {
        let startSample: Int
        let count: Int
        let startMs: Int64     // capturedAtUnixMs + startSample*1000/16000
        let endMs: Int64       // startMs + count*1000/16000
    }

    static func blocks(byteCount: Int, capturedAtUnixMs: Int64) -> [Block] {
        let total = byteCount / 2
        return stride(from: 0, to: total, by: blockSamples).map { start in
            let count = min(blockSamples, total - start)
            let startMs = capturedAtUnixMs + Int64(start) * 1000 / Int64(sampleRate)
            return Block(startSample: start, count: count, startMs: startMs, endMs: endMs(startMs: startMs, samples: count, sampleRate: Double(sampleRate)))
        }
    }

    static func endMs(startMs: Int64, samples: Int, sampleRate: Double) -> Int64 {
        startMs + Int64((Double(samples) * 1000 / sampleRate).rounded())
    }

    /// little endian の 16bit を −1〜1 に
    static func sample(_ data: Data, _ index: Int) -> Float {
        let offset = data.startIndex + index * 2
        let bits = UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
        return Float(Int16(bitPattern: bits)) / 32768
    }
}

/// 顔のコマを撮影の順に待たせ、音の区間が届いたら（または待ち切れたら）先頭から出す。
/// 1つの直列キュー（AnalysisModel の xiaoAVQueue）の上でだけ使う。
final class XiaoAVJoin<Frame> {
    struct Output {
        let frame: Frame
        let capturedMs: Int64
        let lookup: AudioLookup
        let waitedS: Double
    }

    /// 仮の値（docs/validation-log.md）。C 試験の [xiao-audio] wait_from_end_ms の P99 から決め直す
    static var defaultMaxWaitS: Double { 2.0 }
    static var defaultMaxPending: Int { 64 }

    let maxWaitS: Double
    let maxPending: Int
    let toleranceMs: Int64
    private let timeline: AudioTimelineStore
    private let now: () -> Double
    private var pending: [(frame: Frame, t: Int64, at: Double)] = []

    init(timeline: AudioTimelineStore, maxWaitS: Double = XiaoAVJoin.defaultMaxWaitS,
         maxPending: Int = XiaoAVJoin.defaultMaxPending, toleranceMs: Int64 = AudioTimeline.toleranceMs,
         now: @escaping () -> Double = { CACurrentMediaTime() }) {
        self.timeline = timeline
        self.maxWaitS = maxWaitS
        self.maxPending = maxPending
        self.toleranceMs = toleranceMs
        self.now = now
    }

    var isEmpty: Bool { pending.isEmpty }
    var count: Int { pending.count }

    /// 撮影時刻の順に入れて、出せるものを出す
    func enqueue(_ frame: Frame, capturedMs: Int64) -> [Output] {
        let i = (pending.lastIndex { $0.t <= capturedMs }).map { $0 + 1 } ?? 0
        pending.insert((frame, capturedMs, now()), at: i)
        return drain()
    }

    /// 先頭から：音の区間が決まった（pending でない）→ 出す。待ちが maxWaitS 以上、または maxPending を超えた → 待ち切れとして出す
    func drain() -> [Output] {
        var out: [Output] = []
        let t = now()
        while let head = pending.first {
            let found = timeline.lookup(head.t, toleranceMs: toleranceMs)
            let waited = t - head.at
            if found.match != .pending {
                out.append(Output(frame: head.frame, capturedMs: head.t, lookup: found, waitedS: waited))
            } else if waited >= maxWaitS || pending.count > maxPending {
                out.append(Output(frame: head.frame, capturedMs: head.t, lookup: timedOut(), waitedS: waited))
            } else {
                break
            }
            pending.removeFirst()
        }
        return out
    }

    /// 全部出す（記録を閉じる前）。まだ音が届いていないものは待ち切れとして出す
    func flush() -> [Output] {
        var out = drain()
        let t = now()
        for p in pending {
            out.append(Output(frame: p.frame, capturedMs: p.t, lookup: timedOut(), waitedS: t - p.at))
        }
        pending = []
        return out
    }

    func reset() { pending = [] }

    private func timedOut() -> AudioLookup {
        AudioLookup(match: timeline.watermarkMs == nil ? .noAudio : .audioLate, feature: nil)
    }
}

/// 記録1本分の対応付けの数（[xiao-audio] stage=join_end）
struct XiaoJoinStats {
    var ok = 0, gap = 0, late = 0, noAudio = 0
    var maxWaitMs = 0
    private(set) var waitedMs: [Int] = []
    var total: Int { ok + gap + late + noAudio }

    func percentile(_ p: Int) -> Int {
        guard !waitedMs.isEmpty else { return 0 }
        let sorted = waitedMs.sorted()
        let index = max(0, min(sorted.count - 1, (sorted.count * p + 99) / 100 - 1))
        return sorted[index]
    }

    mutating func add(_ match: AudioMatch, waitedS: Double) {
        switch match {
        case .ok: ok += 1
        case .audioGap: gap += 1
        case .audioLate: late += 1
        case .noAudio: noAudio += 1
        case .pending: break
        }
        let waited = max(0, Int((waitedS * 1000).rounded()))
        waitedMs.append(waited)
        maxWaitMs = max(maxWaitMs, waited)
    }
}
