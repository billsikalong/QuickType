import Foundation
import UIKit
import WebKit

extension AudioSource {
    @MainActor
    static func webMicrophone(_ mic: WebMicrophone, in container: UIView) -> Frames {
        var continuation: AsyncThrowingStream<Data, Error>.Continuation!
        // Keep the first words while the recognition task starts on the server.
        let stream = AsyncThrowingStream<Data, Error>(bufferingPolicy: .bufferingOldest(256)) {
            continuation = $0
        }
        let sink = continuation!

        var finished = false
        @MainActor
        func finish(throwing error: Error?) {
            guard !finished else { return }
            finished = true
            mic.onPCM = nil
            mic.onError = nil
            mic.stop()
            if let error { sink.finish(throwing: error) }
            else { sink.finish() }
        }

        mic.onPCM = { data in
            if case .dropped = sink.yield(data) {
                finish(throwing: VoiceError("網絡太慢，請重試"))
            }
        }
        mic.onError = { error in
            finish(throwing: error)
        }
        sink.onTermination = { _ in
            Task { @MainActor in
                finish(throwing: nil)
            }
        }

        mic.start(in: container)

        let stop: () -> Void = {
            if Thread.isMainThread {
                MainActor.assumeIsolated { finish(throwing: nil) }
            } else {
                Task { @MainActor in finish(throwing: nil) }
            }
        }
        return (stream, stop)
    }
}

/// 透過隱藏 WKWebView 的 getUserMedia 取得 16 kHz 單聲道 Int16 PCM 音訊
@MainActor
final class WebMicrophone: NSObject {
    var onPCM: ((Data) -> Void)?
    var onError: ((Error) -> Void)?

    private var webView: WKWebView?
    private var heartbeatTimer: Timer?
    private var pendingStart = false
    private var isReady = false

    func prepare(in container: UIView) {
        guard webView == nil else { return }
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(WeakMessageHandler(delegate: self), name: "mic")

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        wv.uiDelegate = self
        wv.alpha = 0.01 // 不可設為 isHidden = true，否則 WebKit 會節流
        wv.isUserInteractionEnabled = false
        container.addSubview(wv)
        self.webView = wv

        wv.loadHTMLString(Self.html, baseURL: URL(string: "https://keyboard-dictation.invalid/")!)
    }

    func start(in container: UIView) {
        prepare(in: container)
        pendingStart = true
        beginCaptureIfReady()
    }

    func stop() {
        pendingStart = false
        isReady = false
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil

        if let wv = webView {
            wv.evaluateJavaScript("window.__stopMic && window.__stopMic()", completionHandler: nil)
            wv.configuration.userContentController.removeScriptMessageHandler(forName: "mic")
            wv.uiDelegate = nil
            wv.removeFromSuperview()
        }
        webView = nil
    }

    private func beginCaptureIfReady() {
        guard isReady, pendingStart, let wv = webView else { return }
        pendingStart = false
        wv.evaluateJavaScript("window.__startMic()", completionHandler: nil)

        heartbeatTimer?.invalidate()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.webView?.evaluateJavaScript("window.__micHeartbeat && window.__micHeartbeat()", completionHandler: nil)
            }
        }
    }
}

extension WebMicrophone: WKUIDelegate, WKScriptMessageHandler {
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(type == .microphone ? .grant : .deny)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let webView, message.webView === webView,
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }

        switch type {
        case "ready":
            isReady = true
            beginCaptureIfReady()
        case "pcm":
            guard let b64 = body["data"] as? String,
                  let data = Data(base64Encoded: b64) else {
                onError?(VoiceError("音訊資料格式錯誤"))
                return
            }
            onPCM?(data)
        case "error":
            let reason = (body["message"] as? String) ?? "未知錯誤"
            stop()
            onError?(VoiceError("麥克風啟動失敗：\(reason)"))
        default:
            break
        }
    }
}

private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(delegate: WKScriptMessageHandler) { self.delegate = delegate }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

private extension WebMicrophone {
    static let html = """
    <!doctype html>
    <html><head><meta charset="utf-8"></head><body>
    <script>
    (function() {
      const TARGET_RATE = 16000;
      let stream = null;
      let ctx = null;
      let processor = null;
      let source = null;
      let sink = null;
      let lastBeat = 0;
      let watchdog = null;
      let captureGeneration = 0;

      function post(payload) {
        window.webkit.messageHandlers.mic.postMessage(payload);
      }

      function downsampleToInt16(float32, inputRate) {
        if (inputRate === TARGET_RATE) {
          const out = new Int16Array(float32.length);
          for (let i = 0; i < float32.length; i++) {
            const s = Math.max(-1, Math.min(1, float32[i]));
            out[i] = s < 0 ? s * 0x8000 : s * 0x7FFF;
          }
          return out;
        }
        const ratio = inputRate / TARGET_RATE;
        const newLen = Math.floor(float32.length / ratio);
        const out = new Int16Array(newLen);
        let offsetBuffer = 0;
        for (let i = 0; i < newLen; i++) {
          const nextOffset = Math.round((i + 1) * ratio);
          let acc = 0, count = 0;
          for (let j = offsetBuffer; j < nextOffset && j < float32.length; j++) {
            acc += float32[j];
            count++;
          }
          const avg = count > 0 ? acc / count : 0;
          const s = Math.max(-1, Math.min(1, avg));
          out[i] = s < 0 ? s * 0x8000 : s * 0x7FFF;
          offsetBuffer = nextOffset;
        }
        return out;
      }

      function int16ToBase64(int16) {
        const bytes = new Uint8Array(int16.buffer);
        let binary = '';
        const chunk = 0x8000;
        for (let i = 0; i < bytes.length; i += chunk) {
          binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
        }
        return btoa(binary);
      }

      window.__micHeartbeat = function() { lastBeat = Date.now(); };

      window.__stopMic = function() {
        captureGeneration++;
        if (watchdog) { clearInterval(watchdog); watchdog = null; }
        if (processor) { processor.disconnect(); processor.onaudioprocess = null; processor = null; }
        if (source) { source.disconnect(); source = null; }
        if (sink) { sink.disconnect(); sink = null; }
        if (stream) { stream.getTracks().forEach(t => t.stop()); stream = null; }
        if (ctx) { ctx.close().catch(() => {}); ctx = null; }
      };

      window.__startMic = async function() {
        const generation = ++captureGeneration;
        try {
          if (navigator.audioSession) {
            navigator.audioSession.type = 'play-and-record';
          }
          const captured = await navigator.mediaDevices.getUserMedia({
            audio: { channelCount: 1, echoCancellation: true, noiseSuppression: true }
          });
          if (generation !== captureGeneration) {
            captured.getTracks().forEach(t => t.stop());
            return;
          }
          stream = captured;
          const AudioCtx = window.AudioContext || window.webkitAudioContext;
          ctx = new AudioCtx();
          if (ctx.state === 'suspended') { await ctx.resume(); }
          if (generation !== captureGeneration) { return; }

          source = ctx.createMediaStreamSource(stream);
          processor = ctx.createScriptProcessor(4096, 1, 1);
          sink = ctx.createGain();
          sink.gain.value = 0;

          processor.onaudioprocess = function(e) {
            const input = e.inputBuffer.getChannelData(0);
            const pcm16 = downsampleToInt16(input, ctx.sampleRate);
            if (pcm16.length > 0) {
              post({ type: 'pcm', data: int16ToBase64(pcm16) });
            }
          };

          source.connect(processor);
          processor.connect(sink);
          sink.connect(ctx.destination);

          lastBeat = Date.now();
          watchdog = setInterval(function() {
            if (Date.now() - lastBeat > 3000) { window.__stopMic(); }
          }, 1000);

          ctx.onstatechange = function() {
            if (ctx && ctx.state === 'interrupted') { window.__stopMic(); }
          };
        } catch (err) {
          if (generation !== captureGeneration) { return; }
          window.__stopMic();
          post({ type: 'error', message: (err && err.message) ? err.message : String(err) });
        }
      };

      window.addEventListener('pagehide', window.__stopMic);
      post({ type: 'ready' });
    })();
    </script>
    </body></html>
    """
}
