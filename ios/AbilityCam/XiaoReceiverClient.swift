import Foundation
import Network
import ImageIO
import QuartzCore

struct XiaoReceiverPayload: Decodable, Sendable {
    let cursor: Int
    let device_id: String
    let seq: Int
    let captured_ms: Int64
    let received_ms: Int64?
    let payload_base64: Data
}

struct XiaoReceiverBatch: Decodable, Sendable {
    let frames: [XiaoReceiverPayload]
    let audio: [XiaoReceiverPayload]
    let frame_cursor: Int
    let audio_cursor: Int
}

/// Polls the Mac receiver's short, volatile queue. Payloads remain in memory only and are
/// handed directly to Ability Cam's existing analyzers.
final class XiaoReceiverClient {
    private var direct: DirectReceiver?
    private var task: Task<Void, Never>?
    var onFrame: ((Data, FaceAnalyzer.SourceTrace, Int) -> Void)?
    var onAudio: ((Data, Int64) -> Void)?
    var onStatus: ((String) -> Void)?

    func start(host: String) {
        stop()
        if UserDefaults.standard.bool(forKey: "xiaoDirect") {
            let key = UserDefaults.standard.string(forKey: "xiaoDirectKey") ?? ""
            guard key.utf8.count >= 32 else { onStatus?("接続キーは32文字以上必要です"); return }
            do {
                direct = try DirectReceiver(key: key, frame: onFrame, audio: onAudio, status: onStatus)
            } catch { onStatus?("直接受信を開始できません") }
            return
        }
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedHost.isEmpty else {
            onStatus?("Mac受信器のIPアドレスを設定してください")
            return
        }
        task = Task { [weak self] in
            var frameCursor = 0
            var audioCursor = 0
            var fetchedFrames = 0
            var batchSkippedFrames = 0
            var cursorLostFrames = 0
            var windowStarted = CACurrentMediaTime()
            var pollCount = 0, emptyPollCount = 0, pollErrorCount = 0
            var windowFrameCount = 0, windowAudioCount = 0, windowBatchSkipped = 0, windowCursorLost = 0
            var pollDurationSumMs = 0.0, pollDurationMaxMs = 0.0
            while !Task.isCancelled {
                let pollStarted = CACurrentMediaTime()
                var pollFrames = 0, pollAudio = 0, pollSkipped = 0, pollLost = 0
                var pollSucceeded = false
                do {
                    var components = URLComponents()
                    components.scheme = "http"
                    components.host = normalizedHost
                    components.port = 8080
                    components.path = "/v0/stream"
                    components.queryItems = [URLQueryItem(name: "frame_after", value: "\(frameCursor)"),
                                             URLQueryItem(name: "audio_after", value: "\(audioCursor)")]
                    guard let url = components.url else { throw URLError(.badURL) }
                    var request = URLRequest(url: url, timeoutInterval: 2)
                    request.cachePolicy = .reloadIgnoringLocalCacheData
                    let (data, response) = try await URLSession.shared.data(for: request)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                    let batch = try JSONDecoder().decode(XiaoReceiverBatch.self, from: data)
                    pollSucceeded = true
                    pollFrames = batch.frames.count
                    pollAudio = batch.audio.count
                    let previousFrameCursor = frameCursor
                    frameCursor = batch.frame_cursor
                    audioCursor = batch.audio_cursor
                    let cursorLost = max(0, frameCursor - previousFrameCursor - batch.frames.count)
                    let skippedThisBatch = max(0, batch.frames.count - 1)
                    pollSkipped = skippedThisBatch
                    pollLost = cursorLost
                    fetchedFrames += batch.frames.count
                    batchSkippedFrames += skippedThisBatch
                    cursorLostFrames += cursorLost
                    let newestFrame = batch.frames.max { $0.cursor < $1.cursor }
                    if let newestFrame {
                        let phoneReceivedMs = Int64(Date().timeIntervalSince1970 * 1000)
                        let orderedFrames = batch.frames.sorted { $0.cursor < $1.cursor }
                        let firstSeq = orderedFrames.first?.seq ?? newestFrame.seq
                        let lastSeq = orderedFrames.last?.seq ?? newestFrame.seq
                        let skippedSeqs = orderedFrames.filter { $0.cursor != newestFrame.cursor }
                            .map { "\($0.seq):\($0.captured_ms)" }.joined(separator: ",")
                        let skippedSeqLabel = skippedSeqs.isEmpty ? "-" : skippedSeqs
                        print("[xiao-fetch] device=\(newestFrame.device_id) received_ms=\(phoneReceivedMs) fetched_n=\(batch.frames.count) batch_skipped=\(skippedThisBatch) skipped_seq_capture=\(skippedSeqLabel) cursor_lost=\(cursorLost) seq_range=\(firstSeq)..\(lastSeq) selected_seq=\(newestFrame.seq) selected_captured_ms=\(newestFrame.captured_ms) fetched_total=\(fetchedFrames) skipped_total=\(batchSkippedFrames) lost_total=\(cursorLostFrames)")
                    }
                    for payload in batch.audio {
                        let receivedMs = Int64(Date().timeIntervalSince1970 * 1000)
                        print("[xiao-audio-fetch] device=\(payload.device_id) seq=\(payload.seq) captured_ms=\(payload.captured_ms) received_ms=\(receivedMs)")
                    }
                    var payloads = batch.audio.map { (false, $0) }
                    if let newestFrame { payloads.append((true, newestFrame)) }
                    for (isFrame, payload) in payloads.sorted(by: { $0.1.captured_ms < $1.1.captured_ms }) {
                        if isFrame {
                            let phoneReceivedMs = Int64(Date().timeIntervalSince1970 * 1000)
                            let trace = FaceAnalyzer.SourceTrace(deviceID: payload.device_id, seq: payload.seq,
                                capturedMs: payload.captured_ms, macReceivedMs: payload.received_ms,
                                phoneReceivedMs: phoneReceivedMs,
                                phoneReceivedUptimeMs: CACurrentMediaTime() * 1000)
                            self?.onFrame?(payload.payload_base64, trace, skippedThisBatch)
                        } else {
                            self?.onAudio?(payload.payload_base64, payload.captured_ms)
                        }
                    }
                    self?.onStatus?("XIAO受信中 · 顔 \(batch.frame_cursor) · 音声 \(batch.audio_cursor)")
                } catch is CancellationError {
                    break
                } catch {
                    pollErrorCount += 1
                    self?.onStatus?("XIAO受信待ち · \(error.localizedDescription)")
                }
                let pollDurationMs = (CACurrentMediaTime() - pollStarted) * 1000
                pollCount += 1
                pollDurationSumMs += pollDurationMs
                pollDurationMaxMs = max(pollDurationMaxMs, pollDurationMs)
                if pollSucceeded {
                    windowFrameCount += pollFrames
                    windowAudioCount += pollAudio
                    windowBatchSkipped += pollSkipped
                    windowCursorLost += pollLost
                    if pollFrames == 0 && pollAudio == 0 { emptyPollCount += 1 }
                }
                if CACurrentMediaTime() - windowStarted >= 10 {
                    let averageMs = pollCount > 0 ? pollDurationSumMs / Double(pollCount) : 0
                    print("[xiao-poll] window_s=10 polls=\(pollCount) avg_ms=\(Int(averageMs.rounded())) max_ms=\(Int(pollDurationMaxMs.rounded())) empty=\(emptyPollCount) errors=\(pollErrorCount) frames=\(windowFrameCount) audio=\(windowAudioCount) batch_skipped=\(windowBatchSkipped) cursor_lost=\(windowCursorLost)")
                    windowStarted = CACurrentMediaTime()
                    pollCount = 0; emptyPollCount = 0; pollErrorCount = 0
                    windowFrameCount = 0; windowAudioCount = 0; windowBatchSkipped = 0; windowCursorLost = 0
                    pollDurationSumMs = 0; pollDurationMaxMs = 0
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    func stop() {
        direct?.stop(); direct = nil
        task?.cancel()
        task = nil
    }
}

private final class DirectReceiver {
    let queue = DispatchQueue(label: "ability.direct.http")
    let listener: NWListener
    let key: String
    let frame: ((Data, FaceAnalyzer.SourceTrace, Int) -> Void)?
    let audio: ((Data, Int64) -> Void)?
    var connections: [ObjectIdentifier: NWConnection] = [:]
    var lastSeq: [String: Int] = [:]

    init(key: String, frame: ((Data, FaceAnalyzer.SourceTrace, Int) -> Void)?,
         audio: ((Data, Int64) -> Void)?, status: ((String) -> Void)?) throws {
        self.key = key
        self.frame = frame
        self.audio = audio
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .wifi
        listener = try NWListener(using: parameters, on: 8080)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: status?("XIAO直接受信待ち")
            case .failed(let error): status?(error.localizedDescription)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] c in
            guard let self, self.connections.count < 4 else { c.cancel(); return }
            self.connections[ObjectIdentifier(c)] = c
            c.start(queue: self.queue)
            self.read(c)
        }
        listener.start(queue: queue)
    }

    func stop() {
        queue.sync {
            listener.cancel()
            for c in connections.values { c.cancel() }
            connections.removeAll()
        }
    }

    func close(_ c: NWConnection) {
        connections.removeValue(forKey: ObjectIdentifier(c))
        c.cancel()
    }

    func read(_ c: NWConnection) {
        let deadline = DispatchWorkItem { [weak self, weak c] in
            if let c { self?.close(c) }
        }
        queue.asyncAfter(deadline: .now() + 10, execute: deadline)
        receive(c, buffer: Data(), deadline: deadline)
    }

    func receive(_ c: NWConnection, buffer: Data, deadline: DispatchWorkItem) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] bytes, _, eof, error in
            guard let self else { c.cancel(); return }
            guard self.connections[ObjectIdentifier(c)] != nil, error == nil, let bytes, !bytes.isEmpty else {
                deadline.cancel(); self.close(c); return
            }
            var data = buffer
            data.append(bytes)
            if let reply = self.request(data) {
                let (code, body) = reply
                let response = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "Rejected")\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body
                c.send(content: Data(response.utf8), completion: .contentProcessed { error in
                    deadline.cancel()
                    if error == nil && code == 200 && !eof && self.connections[ObjectIdentifier(c)] != nil { self.read(c) }
                    else { self.close(c) }
                })
            } else if eof { deadline.cancel(); self.close(c) }
            else { self.receive(c, buffer: data, deadline: deadline) }
        }
    }

    // Firmware waits for each response and never pipelines requests.
    func request(_ data: Data) -> (Int, String)? {
        guard let end = data.range(of: Data([13,10,13,10])) else { return data.count > 4096 ? (400,"") : nil }
        guard end.upperBound <= 4096, let header = String(data: data[..<end.lowerBound], encoding: .ascii) else { return (400,"") }
        let lines = header.components(separatedBy: "\r\n")
        var fields: [String:String] = [:]
        for line in lines.dropFirst() {
            guard let i = line.firstIndex(of: ":") else { return (400,"") }
            let name = line[..<i].lowercased()
            guard fields[name] == nil else { return (400,"") }
            fields[name] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if lines.first == "GET /v0/time HTTP/1.1" { return (200,String(now)) }
        let image = lines.first == "POST /v0/frame HTTP/1.1"
        guard image || lines.first == "POST /v0/audio HTTP/1.1" else { return (404,"") }
        guard fields["x-ability-key"] == key else { return (403,"") }
        guard fields["transfer-encoding"] == nil,
              fields["content-type"] == (image ? "image/jpeg" : "application/octet-stream"),
              let id = fields["x-device-id"], !id.isEmpty, id.utf8.count <= 64,
              let seq = UInt32(fields["x-seq"] ?? ""), let cap = Int64(fields["x-captured-ms"] ?? ""),
              cap > 0, cap < 4_102_444_800_000,
              let length = Int(fields["content-length"] ?? ""), length > 0,
              image ? length <= 256*1024 : length == 32000 else { return (400,"") }
        let count = data.count - end.upperBound
        guard count >= length else { return nil }
        guard count == length else { return (400,"") }
        let body = data.subdata(in: end.upperBound..<data.count)
        if image {
            guard body.starts(with: [255,216]), body.suffix(2) == Data([255,217]),
                  let src = CGImageSourceCreateWithData(body as CFData,nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [String:Any],
                  props[kCGImagePropertyPixelWidth as String] as? Int == 640,
                  props[kCGImagePropertyPixelHeight as String] as? Int == 480 else { return (400,"") }
            frame?(body,.init(deviceID: id, seq: Int(seq), capturedMs: cap, macReceivedMs: nil,
                              phoneReceivedMs: now, phoneReceivedUptimeMs: CACurrentMediaTime()*1000),0)
        } else { audio?(body,cap) }
        let kind = image ? "frame" : "audio"
        let stream = kind + "/" + id
        let gap = lastSeq[stream].map { max(0,Int(seq)-$0-1) } ?? 0
        lastSeq[stream] = Int(seq)
        print("[xiao-direct] kind=\(kind) device=\(id) seq=\(seq) captured_ms=\(cap) received_ms=\(now) gap=\(gap)")
        return (200,"")
    }
}
