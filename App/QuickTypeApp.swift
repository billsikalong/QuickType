import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

@main struct QuickTypeApp: App {
    var body: some Scene { WindowGroup { SettingsView() } }
}

struct SettingsView: View {
    @State private var account = Account.read()
    @State private var feedback = ""
    @State private var sample = ""
    @State private var picking = false
    @StateObject private var voice = Recognition()
    @Environment(\.scenePhase) private var scene
    var body: some View {
        NavigationStack {
            Form {
                Section("啟用港澳速成") {
                    Text("前往「設定 → 一般 → 鍵盤 → 鍵盤 → 新增鍵盤」選擇 QuickType。輸入時長按地球切換鍵盤。雲端聽寫需要允許完全取用。")
                }
                Section("阿里雲 Model Studio · 北京") {
                    TextField("Workspace ID", text: $account.workspace)
                    SecureField("API Key", text: $account.key)
                    Button("儲存至鑰匙圈") {
                        guard account.endpoint != nil else { feedback = "請填妥兩個欄位"; return }
                        do { try account.save(); feedback = "已儲存" } catch { feedback = error.localizedDescription }
                    }
                    if !feedback.isEmpty { Text(feedback) }
                }.textInputAutocapitalization(.never).autocorrectionDisabled()
                Section("粵語辨識測試") {
                    Text("開始測試會把所選的錄音傳送至阿里雲。請使用 16 kHz 單聲道 WAV。")
                    if voice.phase == .idle {
                        Button("測試「唔該，我想去氹仔碼頭」") {
                            guard let url = Bundle.main.url(forResource: "Cantonese", withExtension: "wav") else { return }
                            voice.start(source: { try AudioSource.fixture(url) }) { sample += $0 }
                        }
                        Button("選取測試錄音") { picking = true }
                        Button("測試咪高峰") {
                            AVAudioSession.sharedInstance().requestRecordPermission { allowed in
                                Task { @MainActor in
                                    guard scene == .active else { return }
                                    if allowed { voice.start(source: AudioSource.microphone) { sample += $0 } }
                                    else { voice.status = "未獲麥克風權限" }
                                }
                            }
                        }
                    } else {
                        Text(voice.caption)
                        Button("停止並上字") { voice.stop() }.disabled(voice.phase != .listening)
                        Button("取消", role: .cancel) { voice.cancel() }
                    }
                    if !voice.status.isEmpty { Text(voice.status) }
                }
                Section("試打") { TextEditor(text: $sample).frame(minHeight: 100) }
            }.navigationTitle("港澳速成")
        }
        .onChange(of: scene) { if $0 == .background { voice.cancel() } }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.wav]) { result in
            guard case .success(let url) = result else { return }
            voice.start {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                return try AudioSource.fixture(url)
            } commit: { sample += $0 }
        }
    }
}
