import Foundation

@main
enum DiffChangeLogTests {
    static func main() {
        let natural = run(faceAvailableUntil: 2.0, changeEndsNaturally: true)
        guard let naturalSegment = natural.first(where: { $0.target == .metric(.mouthSmile) }) else {
            preconditionFailure("completed facial change was not emitted")
        }
        precondition(naturalSegment.endReason == .natural, "return to baseline should be a natural end")
        precondition(naturalSegment.endT >= naturalSegment.startT)

        let interrupted = run(faceAvailableUntil: 1.5, changeEndsNaturally: false)
        guard let interruptedSegment = interrupted.first(where: { $0.target == .metric(.mouthSmile) }) else {
            preconditionFailure("interrupted facial change was not emitted")
        }
        precondition(interruptedSegment.endReason == .unavailable, "loss of judgeable face data must close as unavailable")
        precondition(interruptedSegment.endT < 2.1, "an unavailable interval was bridged")
        print("Change log natural end and acquisition interruption tests passed")
    }

    private static func run(faceAvailableUntil: Double, changeEndsNaturally: Bool) -> [DiffSegment] {
        var engine = DiffEngine()
        engine.setBaseline([.mouthSmile: DiffEngine.Stat(mean: 0, sd: 0.1)], part: .face)
        for index in 0...45 {
            let t = Double(index) / 10
            let face = changeEndsNaturally || t <= faceAvailableUntil
            let value = t < 2 ? 1.0 : 0.0
            engine.add(DiffInput(t: t, face: face, yaw: 0, faceValues: [.mouthSmile: value], blink: nil,
                                 voice: [:], voiceSelf: nil))
            if !engine.finished.isEmpty {
                let emitted = engine.finished
                engine.finished.removeAll()
                if let target = emitted.first(where: { $0.target == .metric(.mouthSmile) }) { return [target] }
            }
        }
        engine.flush()
        return engine.finished
    }
}
