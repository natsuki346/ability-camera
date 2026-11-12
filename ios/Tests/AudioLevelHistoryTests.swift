import Foundation

@main
enum AudioLevelHistoryTests {
    static func main() {
        precondition(AudioLevelHistory.isMeasurementFresh(at: 10, now: 10.3, staleAfter: 0.3))
        precondition(!AudioLevelHistory.isMeasurementFresh(at: 10, now: 10.301, staleAfter: 0.3))
        precondition(!AudioLevelHistory.isMeasurementFresh(at: 0, now: 10, staleAfter: 0.3))
        precondition(!AudioLevelHistory.isMeasurementFresh(at: 11, now: 10, staleAfter: 0.3))
        var history = AudioLevelHistory()
        precondition(history.freshness(at: 10, staleAfter: 2) == .waiting)
        history.append(at: 10, rmsDB: -40)
        history.append(at: 10, rmsDB: -30) // 同じ測定時刻の再配信は重複しない
        history.append(at: 10.05, rmsDB: -50)
        history.append(at: 10.5, rmsDB: -60) // 欠測区間をつなげない
        history.append(at: 10.55, rmsDB: -45) // 取得再開後は新しい実測点から描く
        precondition(history.samples.count == 4)
        precondition(history.samples[0].rmsDB == -40)
        precondition(history.freshness(at: 11, staleAfter: 2) == .current)
        if case .stale(let age) = history.freshness(at: 12.6, staleAfter: 2) {
            precondition(abs(age - 2.05) < 0.0001)
        } else {
            preconditionFailure("old sample was not reported stale")
        }
        precondition(history.segments().map(\.count) == [2, 2], "欠測後の再開区間が保持されていない")
        precondition(history.latestAt == 10.55, "最新の計測時刻を描画窓の右端に使えていない")
        let visible = history.visibleSegments()
        precondition(visible.flatMap { $0 }.map(\.at) == [10, 10.05, 10.5, 10.55], "表示用に実測されていない点を追加した")
        precondition(visible.last?.last?.at == history.latestAt, "最新測定が時間窓の右端にない")
        precondition(AudioLevelHistory.windowFraction(at: 10.55, latestAt: 10.55) == 1, "最新測定がバー表示の右端に置かれない")
        precondition(AudioLevelHistory.windowFraction(at: -9.45, latestAt: 10.55) == 0, "20秒窓の左端位置が違う")
        precondition(AudioLevelHistory.windowFraction(at: -9.46, latestAt: 10.55) == nil, "窓外のサンプルを表示位置へ補間した")
        precondition(AudioLevelHistory.envelopeFraction(for: -60) == 0)
        precondition(AudioLevelHistory.envelopeFraction(for: -30) == 0.5)
        precondition(AudioLevelHistory.envelopeFraction(for: 0) == 1)
        precondition(AudioLevelHistory.envelopeFraction(for: .nan) == 0)

        history.append(at: 9.9, rmsDB: -70) // 到着順が前後しても計測時刻順
        precondition(history.samples.map(\.at) == [9.9, 10, 10.05, 10.5, 10.55])

        history.append(at: 31, rmsDB: -20)
        precondition(history.samples.map(\.at) == [31], "20秒より古い測定を保持した")

        var bounded = AudioLevelHistory()
        for index in 0..<AudioLevelHistory.maximumSamples + 40 {
            bounded.append(at: Double(index) / 30, rmsDB: -50)
        }
        precondition(bounded.samples.count == AudioLevelHistory.maximumSamples, "件数上限を超えた")
        precondition(bounded.samples.last?.at == Double(AudioLevelHistory.maximumSamples + 39) / 30)

        bounded.append(at: .nan, rmsDB: -20)
        bounded.append(at: 100, rmsDB: .infinity)
        precondition(bounded.samples.count == AudioLevelHistory.maximumSamples, "不正な測定値を受け入れた")
        print("Audio level history timing, gap, retention and validation tests passed")
    }
}
