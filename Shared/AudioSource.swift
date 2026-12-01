import AVFoundation

enum AudioSource {
    typealias Frames = (AsyncThrowingStream<Data, Error>, () -> Void)

    static func microphone() throws -> Frames {
        let session = AVAudioSession.sharedInstance()
        guard session.recordPermission == .granted, session.isInputAvailable else {
            throw VoiceError("此環境未獲麥克風輸入權限")
        }
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: target) else {
            try? session.setActive(false)
            throw VoiceError("無法建立錄音格式")
        }
        var continuation: AsyncThrowingStream<Data, Error>.Continuation!
        let stream = AsyncThrowingStream<Data, Error>(bufferingPolicy: .bufferingOldest(32)) { continuation = $0 }
        let sink = continuation!
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * 16000 / format.sampleRate)) + 16
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var supplied = false
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                status.pointee = supplied ? .noDataNow : .haveData
                defer { supplied = true }
                return supplied ? nil : buffer
            }
            if let error { sink.finish(throwing: error); return }
            if let samples = output.int16ChannelData, output.frameLength > 0,
               case .dropped = sink.yield(Data(bytes: samples[0], count: Int(output.frameLength) * 2)) {
                sink.finish(throwing: VoiceError("網絡太慢，請重試"))
            }
        }
        let stop = {
            engine.stop(); input.removeTap(onBus: 0); sink.finish()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
        do { try engine.start() } catch { stop(); throw error }
        return (stream, stop)
    }

    static func fixture(_ url: URL) throws -> Frames {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: false)
        guard file.processingFormat.sampleRate == 16000, file.processingFormat.channelCount == 1 else {
            throw VoiceError("請選擇 16 kHz 單聲道 WAV")
        }
        var producer: Task<Void, Never>?
        let stream = AsyncThrowingStream<Data, Error>(bufferingPolicy: .bufferingOldest(32)) { sink in
            producer = Task {
                do {
                    while !Task.isCancelled, file.framePosition < file.length {
                        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1600) else { break }
                        try file.read(into: buffer)
                        if case .dropped = sink.yield(Data(bytes: buffer.int16ChannelData![0], count: Int(buffer.frameLength)*2)) {
                            throw VoiceError("網絡太慢")
                        }
                        try await Task.sleep(nanoseconds: 100_000_000)
                    }
                    sink.finish()
                } catch is CancellationError { sink.finish() } catch { sink.finish(throwing: error) }
            }
        }
        return (stream, { producer?.cancel() })
    }
}
