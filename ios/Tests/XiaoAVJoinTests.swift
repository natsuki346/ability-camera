import Foundation

// 動かし方（Mac、リポジトリの直下で）：
// swiftc -o /tmp/XiaoAVJoinTests ios/Tests/XiaoAVJoinTests.swift ios/AbilityCam/AudioTimeline.swift && /tmp/XiaoAVJoinTests
//
// 時計は差し替えて動かす（100ms のタイマーは、ここでは 0.1秒ずつ進めて drain を呼ぶことで同じことをする）

@main
enum XiaoAVJoinTests {
    final class Clock { var t = 0.0 }

    struct Frame: Equatable { let id: Int }

    static func main() {
        audioFirstIsMatchedImmediately()
        frameFirstWaitsForLateAudio()
        noAudioTimesOutBetweenMaxWaitAndOneTick()
        missingChunkIsAudioGap()
        tenMillisecondSeamIsOk()
        overflowPushesOutHeadAsAudioLate()
        outputIsInCaptureOrder()
        flushWritesEveryWaitingFrameWithReason()
        resetDoesNotCarryAudioIntoNextRecording()
        flushedRowsAreWrittenBeforeTheFileCloses()
        closeFencesLateAndInFlightAnalysisResults()
        statsCountEachMatch()
        print("XiaoAVJoin tests passed")
    }

    /// 1秒のチャンク（2048 サンプルずつ8区間）。値は使わないので一定
    static func addChunk(_ store: AudioTimelineStore, capturedAt: Int64) {
        for b in XiaoPCM.blocks(byteCount: XiaoPCM.chunkBytes, capturedAtUnixMs: capturedAt) {
            store.append(AudioFeature(startMs: b.startMs, endMs: b.endMs, rmsDb: -40, f0Hz: nil))
        }
    }

    static func make(_ clock: Clock, _ store: AudioTimelineStore = AudioTimelineStore()) -> (XiaoAVJoin<Frame>, AudioTimelineStore) {
        (XiaoAVJoin<Frame>(timeline: store, now: { clock.t }), store)
    }

    static func audioFirstIsMatchedImmediately() {
        let clock = Clock()
        let (join, store) = make(clock)
        addChunk(store, capturedAt: 1_000_000)
        let out = join.enqueue(Frame(id: 1), capturedMs: 1_000_300)
        precondition(out.count == 1 && out[0].lookup.match == .ok && out[0].waitedS == 0)
        precondition(out[0].lookup.feature?.startMs == 1_000_256)
        precondition(join.isEmpty)
    }

    static func frameFirstWaitsForLateAudio() {
        let clock = Clock()
        let (join, store) = make(clock)
        precondition(join.enqueue(Frame(id: 1), capturedMs: 1_000_300).isEmpty)
        clock.t = 1.2
        addChunk(store, capturedAt: 1_000_000)
        let out = join.drain()
        precondition(out.count == 1 && out[0].lookup.match == .ok, "\(out)")
        precondition(abs(out[0].waitedS - 1.2) < 1e-9)
    }

    static func noAudioTimesOutBetweenMaxWaitAndOneTick() {
        let clock = Clock()
        let (join, _) = make(clock)
        _ = join.enqueue(Frame(id: 1), capturedMs: 1_000_300)
        var out: [XiaoAVJoin<Frame>.Output] = []
        while out.isEmpty && clock.t < 5 {
            clock.t += 0.1
            out = join.drain()
        }
        precondition(out.count == 1 && out[0].lookup.match == .noAudio, "\(out)")
        precondition(out[0].waitedS >= join.maxWaitS - 1e-9 && out[0].waitedS <= join.maxWaitS + 0.1 + 1e-9, "\(out[0].waitedS)")
    }

    static func missingChunkIsAudioGap() {
        let clock = Clock()
        let (join, store) = make(clock)
        addChunk(store, capturedAt: 1_000_000)
        precondition(join.enqueue(Frame(id: 1), capturedMs: 1_001_500).isEmpty, "チャンク2の時刻はまだ pending")
        addChunk(store, capturedAt: 1_002_000)   // チャンク2（1_001_000〜）が抜けた
        let out = join.drain()
        precondition(out.count == 1 && out[0].lookup.match == .audioGap, "\(out)")
    }

    static func tenMillisecondSeamIsOk() {
        let clock = Clock()
        let (join, store) = make(clock)
        addChunk(store, capturedAt: 1_000_000)   // 〜1_001_000
        addChunk(store, capturedAt: 1_001_010)   // 1_001_010〜（10ms のすき間）
        let out = join.enqueue(Frame(id: 1), capturedMs: 1_001_005)
        precondition(out.count == 1 && out[0].lookup.match == .ok, "\(out)")
        let edge = join.enqueue(Frame(id: 2), capturedMs: 1_001_000)
        precondition(edge.count == 1 && edge[0].lookup.match == .ok, "\(edge)")
    }

    static func overflowPushesOutHeadAsAudioLate() {
        let clock = Clock()
        let (join, store) = make(clock)
        addChunk(store, capturedAt: 1_000_000)   // watermark 1_001_000
        var outs: [XiaoAVJoin<Frame>.Output] = []
        for i in 0..<100 {
            let o = join.enqueue(Frame(id: i), capturedMs: 1_002_000 + Int64(i) * 10)
            if i < 64 { precondition(o.isEmpty, "64枚までは待つ: \(i)") }
            else { precondition(o.count == 1 && o[0].frame.id == i - 64, "65枚目からは先頭を1枚ずつ: \(i) \(o.map(\.frame.id))") }
            outs += o
        }
        precondition(outs.count == 36 && outs.allSatisfy { $0.lookup.match == .audioLate })
        precondition(join.count == 64)
    }

    static func outputIsInCaptureOrder() {
        let clock = Clock()
        let (join, store) = make(clock)
        var outs: [XiaoAVJoin<Frame>.Output] = []
        // 撮影の順と違う順で入っても、出るのは撮影の順
        for (id, t) in [(1, Int64(1_000_500)), (2, 1_000_400), (3, 1_000_900), (4, 1_000_100)] {
            outs += join.enqueue(Frame(id: id), capturedMs: t)
        }
        addChunk(store, capturedAt: 1_000_000)
        outs += join.drain()
        _ = join.enqueue(Frame(id: 5), capturedMs: 1_001_200).isEmpty
        clock.t = 2.5
        outs += join.drain()
        precondition(outs.map(\.frame.id) == [4, 2, 1, 3, 5], "\(outs.map(\.frame.id))")
        for (a, b) in zip(outs, outs.dropFirst()) { precondition(a.capturedMs <= b.capturedMs) }
    }

    static func flushWritesEveryWaitingFrameWithReason() {
        let clock = Clock()
        let (join, store) = make(clock)
        _ = join.enqueue(Frame(id: 1), capturedMs: 1_000_300)
        _ = join.enqueue(Frame(id: 2), capturedMs: 1_001_300)
        var out = join.flush()
        precondition(out.map(\.lookup.match) == [.noAudio, .noAudio], "音が1つも無ければ no_audio")
        precondition(join.isEmpty)

        _ = join.enqueue(Frame(id: 3), capturedMs: 1_000_300)
        _ = join.enqueue(Frame(id: 4), capturedMs: 1_001_300)
        addChunk(store, capturedAt: 1_000_000)
        out = join.flush()
        precondition(out.map(\.frame.id) == [3, 4])
        precondition(out.map(\.lookup.match) == [.ok, .audioLate], "\(out.map(\.lookup.match))")
    }

    static func resetDoesNotCarryAudioIntoNextRecording() {
        let clock = Clock()
        let (join, store) = make(clock)
        addChunk(store, capturedAt: 1_000_000)
        _ = join.enqueue(Frame(id: 1), capturedMs: 1_001_500)   // 待っている
        // 記録の終わり：flush してから reset（AnalysisModel.flushXiaoJoin → resetXiaoJoinOnQueue）
        _ = join.flush()
        join.reset(); store.reset()
        precondition(store.lookup(1_000_300, toleranceMs: 20).match == .pending)
        // 次の記録の最初のコマ：前の記録の区間（1_000_000〜1_001_000）の時刻でも対応しない
        precondition(join.enqueue(Frame(id: 2), capturedMs: 1_000_300).isEmpty, "reset 後は pending")
        let out = join.flush()
        precondition(out.count == 1 && out[0].lookup.match == .noAudio, "\(out)")
    }

    /// 記録を閉じるときの順番：AnalysisModel.flushXiaoJoin と同じ形（xiaoAVQueue.sync の中で flush して logger の
    /// 直列キューに async で書き、そのあと finishWithCounts が同じキューで sync して閉じる）
    static func flushedRowsAreWrittenBeforeTheFileCloses() {
        let clock = Clock()
        let store = AudioTimelineStore()
        let join = XiaoAVJoin<Frame>(timeline: store, now: { clock.t })
        let avQueue = DispatchQueue(label: "test.xiao-av")
        let loggerQueue = DispatchQueue(label: "test.logger")
        var written: [Int] = []          // loggerQueue の上でだけ触る
        var open = true
        func write(_ id: Int) { loggerQueue.async { if open { written.append(id) } } }

        // 記録中：音声が先に来たコマはすぐ書く。残りは待っている
        avQueue.sync { addChunk(store, capturedAt: 1_000_000) }
        for i in 0..<20 {
            avQueue.async { for o in join.enqueue(Frame(id: i), capturedMs: 1_000_100 + Int64(i) * 100) { write(o.frame.id) } }
        }
        // finalizeSession：flush（main から sync）→ finishWithCounts（logger のキューで sync して閉じる）
        avQueue.sync { for o in join.flush() { write(o.frame.id) } }
        let atClose: [Int] = loggerQueue.sync { open = false; return written }
        precondition(atClose == Array(0..<20), "閉じる前に全部、撮影の順で: \(atClose)")
    }

    /// finalize close と結果callbackの競合を再現する。close前に受付済みのenqueueは
    /// barrierより前に投入され、close後の遅延結果は旧セッションへ入らない。
    static func closeFencesLateAndInFlightAnalysisResults() {
        let admission = XiaoFrameAdmission()
        let submitQueue = DispatchQueue(label: "test.xiao-admission")
        let avQueue = DispatchQueue(label: "test.xiao-admission-av")
        let loggerQueue = DispatchQueue(label: "test.xiao-admission-logger")
        let enteredSubmit = DispatchSemaphore(value: 0)
        let releaseSubmit = DispatchSemaphore(value: 0)
        let closeReturned = DispatchSemaphore(value: 0)
        var loggerOpen = true
        var written: [Int] = []

        admission.open()
        submitQueue.async {
            let accepted = admission.submitIfOpen {
                enteredSubmit.signal()
                releaseSubmit.wait()
                avQueue.async { loggerQueue.async { if loggerOpen { written.append(1) } } }
            }
            precondition(accepted)
        }
        precondition(enteredSubmit.wait(timeout: .now() + 1) == .success)

        submitQueue.async {
            admission.close()
            closeReturned.signal()
        }
        // close はin-flight enqueueが完了するまで戻らない。
        precondition(closeReturned.wait(timeout: .now() + 0.02) == .timedOut)
        releaseSubmit.signal()
        precondition(closeReturned.wait(timeout: .now() + 1) == .success)
        // finalizeの順序：admission close → AV queue barrier/flush → logger queue close。
        avQueue.sync {}
        let atClose = loggerQueue.sync { loggerOpen = false; return written }
        precondition(atClose == [1], "受付済み結果はlogger closeより前に書かれる")
        precondition(!admission.submitIfOpen { avQueue.async { loggerQueue.async { written.append(2) } } }, "close後の遅延結果は拒否")

        // 次の観察を開いても、前セッション終了後に遅れて届いた結果は採用されない。
        admission.open()
        admission.close()
        precondition(!admission.submitIfOpen { avQueue.async { loggerQueue.async { written.append(3) } } })
        precondition(loggerQueue.sync { written } == [1])
    }

    static func statsCountEachMatch() {
        var s = XiaoJoinStats()
        s.add(.ok, waitedS: 0.2); s.add(.audioGap, waitedS: 1.0); s.add(.audioLate, waitedS: 2.05); s.add(.noAudio, waitedS: 0.5)
        precondition(s.ok == 1 && s.gap == 1 && s.late == 1 && s.noAudio == 1 && s.total == 4 && s.maxWaitMs == 2050)
        precondition(s.percentile(50) == 500 && s.percentile(95) == 2050 && s.percentile(99) == 2050)
    }
}
