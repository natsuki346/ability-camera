import Foundation
import SwiftUI

extension Notification.Name {
    static let abilityCamWillFinalizeBackground = Notification.Name("abilityCamWillFinalizeBackground")
}

@MainActor
final class FamilyVoiceInputModel: ObservableObject {
    enum Phase: Equatable { case idle, starting, recording, processing, ready, failed, cancelled }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var sessions: [FamilyVoiceTranscriptionSession] = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var startedAt: Date?
    @Published private(set) var waveformLevels = [Double](repeating: 0, count: 36)
    @Published private(set) var inputHasSignal = false

    private let analyzer: AudioAnalyzer?
    private var activeSessionID: String?
    private var finalizedTranscript = ""
    private var currentPartialTranscript = ""
    private var generation = 0
    private var startTask: Task<Void, Never>?

    init(analyzer: AudioAnalyzer?, metadata: FamilyVoiceTranscription? = nil) {
        self.analyzer = analyzer
        sessions = metadata?.sessions ?? []
        analyzer?.onLevel = { [weak self] _, db in
            Task { @MainActor in self?.appendInputLevel(db) }
        }
    }

    var isCapturing: Bool { phase == .starting || phase == .recording }
    var isWaitingForResult: Bool { phase == .processing }
    var canStart: Bool { !isCapturing && !isWaitingForResult && sessions.last?.status != "processing" }

    func start() {
        guard canStart else { return }
        guard let analyzer else { phase = .failed; errorMessage = "この画面ではマイク入力を利用できません。文字入力をご利用ください"; return }
        waveformLevels = [Double](repeating: 0, count: 36)
        inputHasSignal = false
        finalizedTranscript = ""
        currentPartialTranscript = ""
        phase = .starting; errorMessage = nil
        generation += 1
        let requestGeneration = generation
        startTask = Task { [weak self] in
            do {
                let startMs = try await analyzer.beginOnDeviceTranscription { [weak self] text, final, startsNewSegment, error in
                    Task { @MainActor in
                        guard let self, self.generation == requestGeneration else { return }
                        self.receive(text: text, final: final, startsNewSegment: startsNewSegment, error: error)
                    }
                }
                guard let self, self.generation == requestGeneration else { analyzer.cancelOnDeviceTranscription(); return }
                let id = UUID().uuidString.lowercased()
                activeSessionID = id
                startedAt = Date(timeIntervalSince1970: Double(startMs) / 1000)
                sessions.append(FamilyVoiceTranscriptionSession(id: id, startedAtMs: startMs, endedAtMs: nil,
                    status: "recording", originalText: nil, inputMethod: "microphone_voice_note",
                    recognitionMethod: "Apple Speech framework; on-device required",
                    locale: "ja-JP", operatingSystemVersion: ProcessInfo.processInfo.operatingSystemVersionString, modelVersion: nil))
                phase = .recording
            } catch {
                guard let self, self.generation == requestGeneration else { return }
                phase = .failed
                errorMessage = error.localizedDescription
            }
        }
    }

    func finish() {
        guard phase == .recording, let analyzer else { return }
        inputHasSignal = false
        updateActive { $0.endedAtMs = analyzer.finishOnDeviceTranscription(); $0.status = "processing" }
        phase = .processing; errorMessage = nil
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, self.phase == .processing else { return }
            self.updateActive { $0.status = "timed_out" }
            self.phase = .failed
            self.errorMessage = "認識結果をまだ受け取れていません。受け取った文字は残っています。遅れて結果が届く場合があります"
        }
    }

    func cancel() {
        guard let analyzer else { return }
        guard isCapturing || isWaitingForResult || sessions.last?.status == "processing" else { return }
        generation += 1
        startTask?.cancel(); startTask = nil
        analyzer.cancelOnDeviceTranscription()
        inputHasSignal = false
        updateActive { session in
            if session.endedAtMs == nil { session.endedAtMs = Int64(Date().timeIntervalSince1970 * 1000) }
            session.status = "cancelled"
        }
        phase = .cancelled
        errorMessage = "音声入力を中止しました。取得済みの文字起こし案は残しています"
    }

    /// After persisting a memo, invalidate any delayed callback for that audio interval.
    func freezeResultsAfterSave() {
        generation += 1
        if phase == .processing || sessions.last?.status == "timed_out" {
            analyzer?.cancelOnDeviceTranscription()
        }
        activeSessionID = nil
        startTask = nil
    }

    func metadata(savedText: String?, declaredInputter: String?) -> FamilyVoiceTranscription? {
        guard !sessions.isEmpty else { return nil }
        return FamilyVoiceTranscription(sessions: sessions, savedText: savedText, declaredInputter: declaredInputter)
    }

    private func receive(text: String?, final: Bool, startsNewSegment: Bool, error: String?) {
        if startsNewSegment, !currentPartialTranscript.isEmpty {
            finalizedTranscript = FamilyVoiceTranscriptText.replacingLatestPartial(previousText: finalizedTranscript,
                                                                                     latestPartial: currentPartialTranscript)
            currentPartialTranscript = ""
        }
        if let text, !text.isEmpty {
            let transcript: String
            if final {
                finalizedTranscript = FamilyVoiceTranscriptText.replacingLatestPartial(previousText: finalizedTranscript,
                                                                                         latestPartial: text)
                currentPartialTranscript = ""
                transcript = finalizedTranscript
            } else {
                currentPartialTranscript = text
                transcript = FamilyVoiceTranscriptText.replacingLatestPartial(previousText: finalizedTranscript,
                                                                                latestPartial: currentPartialTranscript)
            }
            updateActive { $0.originalText = transcript }
        }
        if let error {
            updateActive { if $0.endedAtMs == nil { $0.endedAtMs = Int64(Date().timeIntervalSince1970 * 1000) }; $0.status = "failed" }
            errorMessage = error
            phase = .failed
        } else if final {
            updateActive { $0.status = text?.isEmpty == false ? "recognized" : "no_result" }
            errorMessage = text?.isEmpty == false ? nil : "文字起こし結果がありません。文字入力をご利用ください"
            phase = text?.isEmpty == false ? .ready : .failed
        } else if phase == .processing || phase == .failed {
            phase = .ready
            errorMessage = nil
        }
    }

    private func appendInputLevel(_ db: Float) {
        let normalized = min(1, max(0, (Double(db) + 60) / 60))
        waveformLevels.append(normalized)
        if waveformLevels.count > 36 { waveformLevels.removeFirst(waveformLevels.count - 36) }
        // This indicates microphone level only; it does not classify speech.
        inputHasSignal = db > -55
    }

    private func updateActive(_ update: (inout FamilyVoiceTranscriptionSession) -> Void) {
        guard let activeSessionID, let index = sessions.firstIndex(where: { $0.id == activeSessionID }) else { return }
        update(&sessions[index])
    }
}
