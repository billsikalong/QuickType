import Foundation
import SwiftUI
import AVFoundation

struct VoiceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

/// Each recording owns its socket, reader and ordered audio producer.
@MainActor final class Recognition: ObservableObject {
    enum Phase { case idle, connecting, listening, finishing }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var caption = ""
    @Published var status = ""
    @Published private(set) var level: CGFloat = 0
    private var preparedSocket: URLSessionWebSocketTask?
    private var preparationExpiry: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var reader: Task<Void, Never>?
    private var sender: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var lastFrame: TimeInterval?
    private var heardSignal = false
    private var stopSource: (() -> Void)?
    private var segments = [Int: String]()
    private var finals = Set<Int>()
    private var listeningSince = Date()
    private var firstCaption: TimeInterval?
    private var stoppedAt: Date?
    private var taskID = ""


    private func makeSocket() -> URLSessionWebSocketTask? {
        let account = Account.read()
        guard let url = account.endpoint else {
            status = "請先在 QuickType 儲存北京工作空間及 API Key"
            return nil
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + account.key, forHTTPHeaderField: "Authorization")
        return URLSession.shared.webSocketTask(with: request)
    }

    func prepareConnection() {
        guard phase == .idle, preparedSocket == nil, let ws = makeSocket() else { return }
        preparedSocket = ws
        ws.resume()
        preparationExpiry = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 20_000_000_000) } catch { return }
            self?.discardPreparedConnection()
        }
    }

    private func discardPreparedConnection() {
        preparationExpiry?.cancel()
        preparationExpiry = nil
        preparedSocket?.cancel(with: .goingAway, reason: nil)
        preparedSocket = nil
    }

    func start(captureImmediately: Bool = false,
               source: @escaping () throws -> (AsyncThrowingStream<Data, Error>, () -> Void),
               commit: @escaping (String) -> Void) {
        guard phase == .idle else { return }
        let prepared = preparedSocket?.state == .running ? preparedSocket : nil
        if prepared != nil { preparedSocket = nil }
        discardPreparedConnection()
        guard let ws = prepared ?? makeSocket() else { return }
        socket = ws
        taskID = UUID().uuidString
        finals = []; firstCaption = nil; stoppedAt = nil
        lastFrame = nil; heardSignal = false
        segments = [:]; caption = ""; status = "連線中"; phase = .connecting
        if prepared == nil { ws.resume() }
        let earlyFrames: AsyncThrowingStream<Data, Error>?
        do {
            earlyFrames = captureImmediately ? try beginCapture(source) : nil
        } catch {
            fail(error, on: ws)
            return
        }
        timeout(ws)
        reader = Task {
            do {
                try await command("run-task", payload: [
                    "task_group":"audio", "task":"asr", "function":"recognition",
                    "model":"qwen-audio-3.1-asr-flash-streaming",
                    "parameters":["format":"pcm", "sample_rate":16000, "keep_dialect":true], "input":[:]
                ], on: ws)
                while socket === ws {
                    let message = try await ws.receive()
                    guard socket === ws else { return }
                    let data: Data
                    switch message {
                    case .data(let bytes): data = bytes
                    case .string(let text): data = Data(text.utf8)
                    @unknown default: continue
                    }
                    let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                    guard let header = json?["header"] as? [String: Any], header["task_id"] as? String == taskID else { continue }
                    switch header["event"] as? String {
                    case "task-started" where sender == nil && (phase == .connecting || phase == .finishing):
                        deadline?.cancel()
                        let frames = try earlyFrames ?? beginCapture(source)
                        if phase == .connecting {
                            phase = .listening; status = "已連線，等候音訊"
                            monitorInput(ws)
                        } else {
                            timeout(ws)
                        }
                        sendAudio(frames, on: ws)
                    case "result-generated":
                        if let payload = json?["payload"] as? [String: Any],
                           let output = payload["output"] as? [String: Any],
                           let sentence = output["sentence"] as? [String: Any],
                           let index = sentence["sentence_id"] as? Int ?? sentence["begin_time"] as? Int,
                           let text = sentence["text"] as? String, !finals.contains(index),
                           sentence["heartbeat"] as? Bool != true {
                            if sentence["sentence_end"] as? Bool == true { finals.insert(index) }
                            if !text.isEmpty && firstCaption == nil {
                                firstCaption = Date().timeIntervalSince(listeningSince)
                                if phase == .listening { status = "辨識中" }
                            }
                            segments[index] = text
                            caption = segments.keys.sorted().compactMap { segments[$0] }.joined()
                                .applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? text
                        }
                    case "task-finished":
                        guard phase == .finishing else { throw VoiceError("辨識提前結束") }
                        let raw = finals.sorted().compactMap { segments[$0] }.joined()
                        let result = raw.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? raw
                        let timing = String(format: "首段 %.2f 秒 · 收尾 %.2f 秒", firstCaption ?? 0, Date().timeIntervalSince(stoppedAt ?? Date()))
                        cancel()
                        status = result.isEmpty ? "未辨識到語音" : timing
                        if !result.isEmpty { commit(result) }
                        return
                    case "task-failed": throw VoiceError(header["error_code"] as? String ?? "辨識失敗")
                    default: continue
                    }
                }
            } catch { fail(error, on: ws) }
        }
    }

    private func beginCapture(_ source: () throws -> (AsyncThrowingStream<Data, Error>, () -> Void)) throws -> AsyncThrowingStream<Data, Error> {
        listeningSince = Date()
        let (frames, stop) = try source()
        stopSource = stop
        return frames
    }

    private func sendAudio(_ frames: AsyncThrowingStream<Data, Error>, on ws: URLSessionWebSocketTask) {
        sender = Task {
            do {
                var sentAudio = false
                for try await frame in frames {
                    guard socket === ws else { return }
                    guard !frame.isEmpty else { continue }
                    if phase == .listening { updateInputStatus(frame) }
                    try await ws.send(.data(frame))
                    sentAudio = true
                }
                guard socket === ws else { return }
                guard sentAudio else { throw VoiceError("未收到音訊，請重試") }
                if stoppedAt == nil { stoppedAt = Date() }
                phase = .finishing; status = "整理字幕"; timeout(ws)
                try await command("finish-task", payload: ["input":[:]], on: ws)
            } catch { fail(error, on: ws) }
        }
    }

    private func updateInputStatus(_ frame: Data) {
        if lastFrame == nil { status = "已收到音訊，請說話" }
        lastFrame = ProcessInfo.processInfo.systemUptime
        if !heardSignal {
            heardSignal = frame.withUnsafeBytes { bytes in
                bytes.bindMemory(to: Int16.self).contains { $0.magnitude > 16 }
            }
            if heardSignal { status = "已收到聲音，等候字幕" }
        }
        let rms: Float = frame.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            guard !samples.isEmpty else { return 0 }
            var sum: Float = 0
            for sample in samples {
                let value = Float(sample) / 32768.0
                sum += value * value
            }
            return sqrt(sum / Float(samples.count))
        }
        level = min(1, CGFloat(rms) * 4.5)
    }

    private func monitorInput(_ ws: URLSessionWebSocketTask) {
        let start = ProcessInfo.processInfo.systemUptime
        monitor = Task {
            while socket === ws && phase == .listening {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                guard socket === ws, phase == .listening else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let message: String
                if now - (lastFrame ?? start) >= 5 {
                    message = "未能持續取得音訊，收音已停止。可在主 App 測試咪高峰。"
                } else if firstCaption == nil && now - start >= 15 {
                    message = heardSignal ? "已收到聲音，但服務未回傳字幕。請重試。" : "只收到靜音，請檢查咪高峰輸入。"
                } else { continue }
                fail(VoiceError(message), on: ws)
                return
            }
        }
    }

    private func command(_ action: String, payload: [String: Any], on ws: URLSessionWebSocketTask) async throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "header":["action":action,"streaming":"duplex","task_id":taskID], "payload":payload])
        try await ws.send(.string(String(decoding: data, as: UTF8.self)))
    }
    private func timeout(_ ws: URLSessionWebSocketTask) {
        deadline?.cancel()
        deadline = Task {
            do { try await Task.sleep(nanoseconds: 15_000_000_000) } catch { return }
            fail(VoiceError("連線逾時"), on: ws)
        }
    }
    private func fail(_ error: Error, on ws: URLSessionWebSocketTask) {
        guard socket === ws else { return }
        cancel(); status = error.localizedDescription
    }
    func stop() {
        guard phase == .listening || (phase == .connecting && stopSource != nil) else { return }
        stoppedAt = Date()
        phase = .finishing; status = "整理字幕"
        if let socket { timeout(socket) }
        stopSource?(); stopSource = nil
        level = 0
    }
    func cancel() {
        discardPreparedConnection()
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        monitor?.cancel(); deadline?.cancel(); sender?.cancel(); reader?.cancel()
        sender = nil
        stopSource?(); stopSource = nil
        phase = .idle; caption = ""; status = ""
        level = 0
    }
}
