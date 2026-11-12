import Foundation

@main
enum VoiceOnDetectorTests {
    static func main() {
        shortSingleUtteranceIsNotEmitted()
        continuousUtteranceUsesSpanDuration()
        shortSilenceIsMergedAndCountedInSpan()
        thresholdSilenceEndsTheInterval()
        unavailableFaceInterruptsInsteadOfEndingNaturally()
        unavailableAudioSampleInterruptsInsteadOfEndingNaturally()
        observationEndHasItsOwnReason()
        diffEngineFlushesAnInterruptedCandidateOnce()
        print("Voice-on candidate duration and interruption tests passed")
    }

    private static func shortSingleUtteranceIsNotEmitted() {
        var detector = DiffEngine.VoiceOnDetector()
        for i in 0...2 {
            let (started, ended) = detector.step(t: Double(i) * 0.1, on: true)
            precondition(started == nil && ended == nil)
        }
        let (_, ended) = detector.step(t: 0.5, on: false)
        precondition(ended == nil && detector.seg == nil)
    }

    private static func continuousUtteranceUsesSpanDuration() {
        var detector = DiffEngine.VoiceOnDetector()
        for i in 0...3 {
            let (started, _) = detector.step(t: Double(i) * 0.1, on: true)
            if i == 3 {
                precondition(started.map { abs($0.start) < 1e-9 && abs($0.end - 0.3) < 1e-9 } == true)
            }
        }
        let (_, ended) = detector.step(t: 0.8, on: false)
        precondition(ended.map { abs($0.end - 0.3) < 1e-9 && $0.endReason == .natural } == true)
    }

    private static func shortSilenceIsMergedAndCountedInSpan() {
        var detector = DiffEngine.VoiceOnDetector()
        for i in 0...3 { _ = detector.step(t: Double(i) * 0.1, on: true) }
        _ = detector.step(t: 0.4, on: false)
        let (started, ended) = detector.step(t: 0.7, on: true)
        precondition(started == nil && ended == nil)
        precondition(detector.seg.map { abs($0.start) < 1e-9 && abs($0.end - 0.7) < 1e-9 } == true)
        // 0.3s of active candidate samples are shown as a 0.7s span including the merged gap.
        precondition(abs((detector.seg?.end ?? 0) - (detector.seg?.start ?? 0) - 0.7) < 1e-9)
    }

    private static func thresholdSilenceEndsTheInterval() {
        var detector = DiffEngine.VoiceOnDetector()
        for i in 0...3 { _ = detector.step(t: Double(i) * 0.1, on: true) }
        let (_, ended) = detector.step(t: 0.8, on: false)
        precondition(ended.map { abs($0.end - 0.3) < 1e-9 && $0.endReason == .natural } == true)
        precondition(detector.seg == nil)
    }

    private static func unavailableFaceInterruptsInsteadOfEndingNaturally() {
        var detector = DiffEngine.VoiceOnDetector()
        for i in 0...3 { _ = detector.step(t: Double(i) * 0.1, on: true) }
        let (_, ended) = detector.step(t: 0.4, on: false, available: false)
        precondition(ended.map { abs($0.end - 0.3) < 1e-9 && $0.endReason == .unavailable } == true)
        precondition(detector.seg == nil)
        let (restarted, _) = detector.step(t: 0.5, on: true)
        precondition(restarted == nil, "a candidate must start a fresh interval after reacquisition")
    }

    private static func observationEndHasItsOwnReason() {
        var detector = DiffEngine.VoiceOnDetector()
        for i in 0...3 { _ = detector.step(t: Double(i) * 0.1, on: true) }
        let ended = detector.interrupt(endReason: .recordingEnded)
        precondition(ended.map { $0.endReason == .recordingEnded && abs($0.end - 0.3) < 1e-9 } == true)
    }

    private static func diffEngineFlushesAnInterruptedCandidateOnce() {
        var engine = DiffEngine()
        for i in 0...12 {
            let t = Double(i) / 10
            engine.add(DiffInput(t: t, face: true, yaw: 0, faceValues: [:], blink: nil, voice: [:], voiceSelf: true))
        }
        engine.interruptVoiceOn()
        let ended = engine.finished.filter { $0.target == .voiceOn }
        precondition(ended.count == 1 && ended[0].endReason == .unavailable,
                     "a known observation gap should produce one interrupted candidate interval")
        engine.interruptVoiceOn()
        precondition(engine.finished.filter { $0.target == .voiceOn }.count == 1,
                     "repeated interruption processing duplicated the same interval")
    }

    private static func unavailableAudioSampleInterruptsInsteadOfEndingNaturally() {
        var engine = DiffEngine()
        for i in 0...14 {
            let t = Double(i) / 10
            engine.add(DiffInput(t: t, face: true, yaw: 0, faceValues: [:], blink: nil, voice: [:],
                                 voiceSelf: true, voiceAvailable: true))
        }
        for i in 15...22 {
            let t = Double(i) / 10
            engine.add(DiffInput(t: t, face: true, yaw: 0, faceValues: [:], blink: nil, voice: [:],
                                 voiceSelf: nil, voiceAvailable: false))
        }
        engine.flush()
        guard let segment = engine.finished.first(where: { $0.target == .voiceOn }) else {
            preconditionFailure("the active candidate was not closed when audio input became unavailable")
        }
        precondition(segment.endReason == .unavailable, "stale audio must not look like a natural end")
    }
}
