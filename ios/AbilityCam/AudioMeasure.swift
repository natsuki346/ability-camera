import Accelerate
import Foundation

/// AudioAnalyzer.analyze の音量（RMS）と声の高さ（f0）の計算。analyze から式を変えずに移したもの
/// （XIAO の音声の対応付けのテストで、同じ計算を AVAudioSession なしで動かすため）
enum AudioMeasure {
    struct Value {
        let db: Float
        let f0: Float?
        let now: CFTimeInterval
    }

    /// x：区間の先頭、n：使うサンプル数（analyze で min(frameLength, 4096)、512 以上を確かめてから呼ぶ）。
    /// clock：今の時刻（analyze では CACurrentMediaTime）。RMS を求めたあとに1回だけ呼ぶ（移す前と同じ順番）
    static func measure(_ x: UnsafePointer<Float>, n: Int, sampleRate sr: Float, pitch: inout PitchTracker,
                        clock: () -> CFTimeInterval) -> Value {
        var meanSq: Float = 0
        vDSP_measqv(x, 1, &meanSq, vDSP_Length(n))
        let rms = sqrt(meanSq)
        let db = rms > 0 ? 20 * log10(rms) : -100
        let now = clock()
        // 声の高さ（v1.6.2〜、Pitch.swift）：音の下限は -60dBFS。雑音は声らしさ（自己相関の山の高さ）で除く
        let f0 = db < PitchCriteria.floorDb ? nil : pitch.estimate(x, n: n, sampleRate: sr, t: now).f0
        return Value(db: db, f0: f0, now: now)
    }
}
