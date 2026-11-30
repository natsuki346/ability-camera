import Foundation

// 動かし方（Mac、リポジトリの直下で）：
// swiftc -o /tmp/AudioTimelineTests ios/Tests/AudioTimelineTests.swift ios/AbilityCam/AudioTimeline.swift \
//   ios/AbilityCam/AudioMeasure.swift ios/AbilityCam/Pitch.swift && /tmp/AudioTimelineTests
//
// AudioAnalyzer は AVAudioSession などを使うので、ここでは同じ区切り方（XiaoPCM）・同じ計算（AudioMeasure）・
// 同じ丸め（0.1）で区間を作る。AudioAnalyzer.analyze が区間を作るところは、ここと同じ式を呼んでいるだけ。

@main
enum AudioTimelineTests {
    static let capturedAt: Int64 = 1_000_000

    static func main() {
        blocksAndValuesFromSyntheticChunk()
        cutoffKeepsOnlyPostStartSamples()
        lookupInsideAndAfterWatermark()
        availabilitySeparatesMissingAudioFromMissingPitch()
        oldIntervalsAreDroppedAfterKeepWindow()
        print("AudioTimeline tests passed")
    }

    static func cutoffKeepsOnlyPostStartSamples() {
        precondition(XiaoPCM.firstSampleAtOrAfter(capturedAtUnixMs: capturedAt, cutoffUnixMs: nil) == 0)
        precondition(XiaoPCM.firstSampleAtOrAfter(capturedAtUnixMs: capturedAt, cutoffUnixMs: capturedAt - 10) == 0)
        precondition(XiaoPCM.firstSampleAtOrAfter(capturedAtUnixMs: capturedAt, cutoffUnixMs: capturedAt + 100) == 1600)
        precondition(XiaoPCM.firstSampleAtOrAfter(capturedAtUnixMs: capturedAt, cutoffUnixMs: capturedAt + 1000) == 16000)
    }

    /// 16kHz・1秒（32000B）。サンプル 8192〜10240 に 200Hz・振幅 0.1、ほかは無音
    static func syntheticChunk() -> Data {
        var data = Data(count: XiaoPCM.chunkBytes)
        for i in 8192..<10240 {
            let x = 0.1 * sin(2 * Double.pi * 200 * Double(i) / 16_000)
            let v = Int16(max(-32768, min(32767, (x * 32768).rounded())))
            let u = UInt16(bitPattern: v)
            data[i * 2] = UInt8(u & 0xFF)
            data[i * 2 + 1] = UInt8(u >> 8)
        }
        return data
    }

    /// AudioAnalyzer.ingestXiaoPCM16LE → analyze と同じ手順で区間を作る
    static func features(_ data: Data, capturedAt: Int64) -> [AudioFeature] {
        var pitch = PitchTracker()
        var out: [AudioFeature] = []
        var clock = 0.0
        for b in XiaoPCM.blocks(byteCount: data.count, capturedAtUnixMs: capturedAt) {
            let samples = (0..<b.count).map { XiaoPCM.sample(data, b.startSample + $0) }
            let n = min(b.count, 4096)
            guard n >= 512 else { continue }
            clock += Double(b.count) / 16_000
            let m = samples.withUnsafeBufferPointer { p in
                AudioMeasure.measure(p.baseAddress!, n: n, sampleRate: 16_000, pitch: &pitch, clock: { clock })
            }
            out.append(AudioFeature(startMs: b.startMs, endMs: XiaoPCM.endMs(startMs: b.startMs, samples: n, sampleRate: 16_000),
                                    rmsDb: (m.db * 10).rounded() / 10, f0Hz: m.f0.map { ($0 * 10).rounded() / 10 }))
        }
        return out
    }

    static func blocksAndValuesFromSyntheticChunk() {
        let fs = features(syntheticChunk(), capturedAt: capturedAt)
        precondition(fs.count == 8, "区間は8つ: \(fs.count)")
        precondition(fs[4].startMs == 1_000_512 && fs[4].endMs == 1_000_640, "5つ目: \(fs[4])")
        precondition(fs.last!.endMs == 1_001_000, "最後の終わり: \(fs.last!.endMs)")
        precondition(fs.last!.endMs - fs.last!.startMs == 104, "最後の区間は 1664 サンプル = 104ms")
        precondition(abs(fs[4].rmsDb - (-23.0)) <= 0.5, "RMS: \(fs[4].rmsDb)")
        guard let f0 = fs[4].f0Hz else { preconditionFailure("200Hz の区間に f0 が無い") }
        precondition(abs(f0 - 200) <= 6, "f0: \(f0)")
        for (i, f) in fs.enumerated() where i != 4 {
            precondition(f.f0Hz == nil, "無音の区間 \(i) に f0: \(String(describing: f.f0Hz))")
        }
        // 区間はすき間なく並ぶ
        for (a, b) in zip(fs, fs.dropFirst()) { precondition(a.endMs == b.startMs) }
    }

    static func lookupInsideAndAfterWatermark() {
        var tl = AudioTimeline()
        precondition(tl.lookup(capturedAt).match == .pending, "音が無いうちは pending")
        for f in features(syntheticChunk(), capturedAt: capturedAt) { tl.append(f) }
        precondition(tl.watermarkMs == 1_001_000)
        let hit = tl.lookup(1_000_550)
        precondition(hit.match == .ok && hit.feature?.startMs == 1_000_512, "\(hit)")
        precondition(tl.lookup(1_001_000).match == .pending, "watermark 以降は pending")
        precondition(tl.lookup(999_985).match == .ok, "最初の区間の 15ms 前は許容差の内")
        precondition(tl.lookup(999_970).match == .audioLate, "最初の区間より 30ms 前は audio_late")
    }

    static func availabilitySeparatesMissingAudioFromMissingPitch() {
        var tl = AudioTimeline()
        for f in features(syntheticChunk(), capturedAt: capturedAt) { tl.append(f) }
        // 音はあるが声の高さが取れない（無音の区間）：ok・f0 nil・available true
        let silent = tl.lookup(1_000_100)
        precondition(silent.match == .ok && silent.feature?.f0Hz == nil)
        precondition(AudioMatch.available(silent.match, at: 0) == true)
        // 音が取れていない：available false（理由は audio_match）
        for m in [AudioMatch.audioGap, .audioLate, .noAudio] {
            precondition(AudioMatch.available(m, at: 123) == false, "\(m)")
        }
        // iPhone のマイク（match なし）は今まで通り at > 0
        precondition(AudioMatch.available(nil, at: 1.5) == true)
        precondition(AudioMatch.available(nil, at: 0) == false)
    }

    static func oldIntervalsAreDroppedAfterKeepWindow() {
        var tl = AudioTimeline()
        for k in 0..<8 {
            for f in features(Data(count: XiaoPCM.chunkBytes), capturedAt: capturedAt + Int64(k) * 1000) { tl.append(f) }
        }
        precondition(tl.watermarkMs == 1_008_000)
        precondition(tl.features.first!.endMs >= 1_008_000 - AudioTimeline.keepMs, "5000ms より古い区間は捨てる")
        precondition(tl.lookup(1_001_500).match == .audioLate, "捨てた時刻は audio_late")
        precondition(tl.lookup(1_007_500).match == .ok)
    }
}
