import KeyboardKit
import SwiftUI
import UIKit

final class KeyboardController: UIInputViewController {
    let voice = Recognition()
    let kit = Keyboard.State()
    lazy var services = Keyboard.Services(state: kit)
    lazy var model = KeyboardModel()
    private let webMic = WebMicrophone()
    private var document: UUID?
    private var before: String?
    private var after: String?
    private var calloutDismissTask: Task<Void, Never>?

    // QuickType uses the document proxy directly and does not need host app identification.
    override func viewDidLoad() {
        super.viewDidLoad()
        let handler = SimplexActions(controller: nil, keyboardContext: kit.keyboardContext,
                                    keyboardBehavior: services.keyboardBehavior, autocompleteContext: kit.autocompleteContext,
                                    feedbackContext: kit.feedbackContext, feedbackService: services.feedbackService,
                                    spaceDragGestureHandler: services.spaceDragGestureHandler)
        handler.onKey = { [weak self] in self?.handleKey($0) }
        handler.onPressChange = { [weak self] action in
            guard let self else { return }
            self.calloutDismissTask?.cancel()
            if let character = action?.previewCharacter {
                self.model.pressedKey = character
            } else {
                self.calloutDismissTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    guard !Task.isCancelled else { return }
                    self?.model.pressedKey = nil
                }
            }
        }
        services.actionHandler = handler
        kit.keyboardContext.needsInputModeSwitchKey = true
        //震動
        view.clipsToBounds = false
        let host = UIHostingController(rootView: Keys(controller: self, model: model, voice: voice,
                                                      kit: kit, services: services, context: kit.keyboardContext)
            .keyboardState(kit))
        host.sizingOptions = .intrinsicContentSize
        addChild(host)
        host.view.backgroundColor = .clear
        host.view.clipsToBounds = false
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)
    }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        remember()
    }
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        clear()
    }
    override func textDidChange(_ input: UITextInput?) {
        super.textDidChange(input)
        checkContext()
    }
    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        checkContext()
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let scene = view.window?.windowScene else { return }
        let context = kit.keyboardContext
        let size = scene.screen.bounds.size
        let orientation: KeyboardKit.InterfaceOrientation = scene.interfaceOrientation.isLandscape ? .landscape : .portrait
        if context.screenSize != size { context.screenSize = size }
        if context.interfaceOrientation != orientation { context.interfaceOrientation = orientation }
    }
    private func handleKey(_ action: KeyboardAction) {
        guard !model.isDictationOpen else { return }
        switch action {
        case .character(let value), .characterMargin(let value), .text(let value):
            if model.mode.usesSimplex {
                if let key = value.lowercased().first, value.count == 1, key.isASCII, key.isLetter {
                    model.engine.type(key)
                } else {
                    model.engine.reset()
                    insert(value)
                }
            } else {
                insert(value)
                if kit.keyboardContext.keyboardType == .alphabetic(.uppercased),
                   value.count == 1, let letter = value.first, letter.isASCII, letter.isLetter {
                    kit.keyboardContext.keyboardType = .alphabetic(.lowercased)
                }
            }
        case .backspace:
            if !model.engine.erase() { textDocumentProxy.deleteBackward(); remember() }
        case .space:
            if model.engine.code.isEmpty { model.engine.reset(); insert(" ") }
            else if let word = model.engine.candidates.first { chooseCandidate(word) }
        case .primary:
            model.engine.reset(); insert("\n")
        case .keyboardType(let type):
            model.engine.reset()
            kit.keyboardContext.keyboardType = !model.mode.usesSimplex && type == .alphabetic(.auto)
                ? .alphabetic(.lowercased) : type
        case .shift(let casing) where model.mode == .english:
            kit.keyboardContext.keyboardType = .alphabetic(casing.isUppercased ? .lowercased : .uppercased)
        case .nextKeyboard: advanceToNextInputMode()
        default: break
        }
    }

    func switchInputMode(to mode: TypingMode) {
        guard model.mode != mode, !model.isDictationOpen else { return }
        resetComposition()
        model.mode = mode
        kit.keyboardContext.keyboardType = .alphabetic(.lowercased)
    }

    func chooseCandidate(_ word: String) {
        guard model.mode.usesSimplex, !model.isDictationOpen else { return }
        model.engine.choose(word)
        insert(model.mode.candidateText(word))
    }

    func remember() {
        document = textDocumentProxy.documentIdentifier
        before = textDocumentProxy.documentContextBeforeInput
        after = textDocumentProxy.documentContextAfterInput
    }
    func checkContext() {
        if document != textDocumentProxy.documentIdentifier || before != textDocumentProxy.documentContextBeforeInput || after != textDocumentProxy.documentContextAfterInput {
            clear(); remember()
        }
    }
    private func clear() {
        closeDictation()
        resetComposition()
    }

    private func resetComposition() {
        calloutDismissTask?.cancel()
        model.pressedKey = nil
        model.engine.reset()
    }

    private func insert(_ value: String) {
        textDocumentProxy.insertText(value)
        remember()
    }

    func openDictation() {
        guard hasFullAccess else {
            voice.status = "雲端聽寫需連網。到「設定 → 一般 → 鍵盤 → 鍵盤 → 港澳速成」允許完全取用。"
            return
        }
        resetComposition()
        voice.status = ""
        model.isDictationOpen = true
        voice.prepareConnection()
        if let container = viewIfLoaded { webMic.prepare(in: container) }
    }

    func startDictation() {
        guard model.isDictationOpen, voice.phase == .idle else { return }
        remember()
        let original = document
        let originalBefore = before
        let originalAfter = after
        voice.start(captureImmediately: true, source: { [weak self] in
            try MainActor.assumeIsolated {
                guard let self, let container = self.viewIfLoaded else {
                    throw VoiceError("鍵盤視圖尚未就緒")
                }
                return AudioSource.webMicrophone(self.webMic, in: container)
            }
        }) { [weak self] text in
            guard let self, self.model.isDictationOpen, self.viewIfLoaded?.window != nil,
                  self.textDocumentProxy.documentIdentifier == original,
                  self.textDocumentProxy.documentContextBeforeInput == originalBefore,
                  self.textDocumentProxy.documentContextAfterInput == originalAfter else { return }
            self.model.isDictationOpen = false
            self.insert(text)
        }
    }

    func closeDictation() {
        voice.cancel()
        webMic.stop()
        model.isDictationOpen = false
    }
}

enum TypingMode: CaseIterable {
    case traditional, simplified, english

    var usesSimplex: Bool { self != .english }

    var abbreviation: String {
        switch self {
        case .traditional: "繁"
        case .simplified: "簡"
        case .english: "EN"
        }
    }

    var name: String {
        switch self {
        case .traditional: "繁體速成"
        case .simplified: "簡體速成"
        case .english: "英文"
        }
    }

    func candidateText(_ word: String) -> String {
        self == .simplified ? Simplex.simplified(word) : word
    }
}

final class KeyboardModel: ObservableObject {
    @Published var engine: Simplex
    @Published var pressedKey: Character?
    @Published var mode = TypingMode.traditional
    @Published var isDictationOpen = false
    init() {
        let bundle = Bundle.main
        let table = bundle.url(forResource: "Simplex", withExtension: "plist").flatMap {
            try? PropertyListDecoder().decode([String: [String]].self, from: Data(contentsOf: $0))
        } ?? [:]
        let associations = bundle.url(forResource: "Associations", withExtension: "plist").flatMap {
            try? PropertyListDecoder().decode([String: [String]].self, from: Data(contentsOf: $0))
        } ?? [:]
        let directory = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        engine = Simplex(table: table, associations: associations,
                         memory: FrequencyStore(path: directory.appendingPathComponent("frequency.sqlite").path))
    }
}

private final class SimplexActions: KeyboardAction.StandardHandler {
    var onKey: ((KeyboardAction) -> Void)?
    var onPressChange: ((KeyboardAction?) -> Void)?
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    override func canHandle(_ gesture: Keyboard.Gesture, on action: KeyboardAction) -> Bool {
        gesture == .press || gesture == .release || gesture == .end || (action == .backspace && gesture == .repeatPress)
    }

    override func handle(_ gesture: Keyboard.Gesture, on action: KeyboardAction) {
        switch gesture {
        case .press:
            haptic.prepare()
            haptic.impactOccurred()
            tryTriggerFeedback(for: gesture, on: action)
            onPressChange?(action)
        case .release:
            onPressChange?(nil)
            onKey?(action)
        case .end:
            onPressChange?(nil)
        case .repeatPress where action == .backspace:
            onKey?(action)
        default:
            break
        }
    }
}

private extension KeyboardAction {
    var previewCharacter: Character? {
        switch self {
        case .character(let value), .characterMargin(let value), .text(let value):
            return value.count == 1 ? value.first : nil
        default:
            return nil
        }
    }
}

struct Keys: View {
    weak var controller: KeyboardController?
    @ObservedObject var model: KeyboardModel
    @ObservedObject var voice: Recognition
    let kit: Keyboard.State
    let services: Keyboard.Services
    @ObservedObject var context: KeyboardContext
    @State private var consent = false
    @State private var showsInputModes = false
    @State private var keyFrames: [String: CGRect] = [:]
    private let toolbarHeight: CGFloat = 44
    private let roots = Dictionary(uniqueKeysWithValues: zip("abcdefghijklmnopqrstuvwxyz", "日月金木水火土竹戈十大中一弓人心手口尸廿山女田難卜重"))

    private var isVoiceActive: Bool { model.isDictationOpen }

    private func previewText(for character: Character) -> String? {
        if !model.mode.usesSimplex { return String(character) }
        return character.lowercased().first.flatMap { roots[$0] }.map(String.init)
    }

    var body: some View {
        let layout = services.layoutService.keyboardLayout(for: context)
        if model.mode.usesSimplex {
            layout.itemRows = layout.itemRows.map { row in
                row.flatMap { item -> [KeyboardLayout.Item] in
                    if case .shift = item.action { return [item.copy(withAction: .character("，"))] }
                    if item.action == .space && context.keyboardType.isAlphabetic {
                        let period = KeyboardLayout.Item(action: .character("。"),
                            size: .init(width: .input, height: item.size.height), edgeInsets: item.edgeInsets)
                        return [period, item]
                    }
                    return [item]
                }
            }
        }

        return ZStack(alignment: .topLeading) {
            // 1. 鍵盤主體（維持原本高度，切換語音面板時版面完全不跳動）
            KeyboardView(layout: layout, state: kit, services: services, buttonContent: { item in
                if model.mode.usesSimplex, case .character(let value) = item.item.action,
                   let key = value.lowercased().first, let root = roots[key] {
                    VStack(spacing: -1) {
                        Text(String(root))
                            .font(.system(size: 19, weight: .medium))
                        Text(value.uppercased())
                            .font(.system(size: 9, weight: .regular, design: .rounded))
                            .foregroundStyle(.secondary.opacity(0.65))
                    }
                } else if model.mode.usesSimplex && item.item.action == .space {
                    Text("空白")
                        .font(.system(size: 15, weight: .regular))
                } else {
                    item.view
                }
            }, buttonView: { item in
                item.view
                    .disabled(isVoiceActive || consent)
                    .background {
                        switch item.item.action {
                        case .characterMargin:
                            // The invisible edge press uses the frame of its visible key.
                            EmptyView()
                        default:
                            if let key = item.item.action.previewCharacter?.lowercased() {
                                GeometryReader { geo in
                                    Color.clear.preference(
                                        key: KeyFramesKey.self,
                                        value: [key: geo.frame(in: .named("keyboard"))]
                                    )
                                }
                            }
                        }
                    }
            }, emojiKeyboard: { $0.view }, toolbar: { _ in candidateBar })
            .opacity(isVoiceActive || consent ? 0 : 1)
            .scaleEffect(isVoiceActive || consent ? 0.97 : 1)
            .allowsHitTesting(!isVoiceActive && !consent)
            .accessibilityHidden(isVoiceActive || consent)

            // 2. Chatterfly 風格沉浸式語音面板（覆蓋於同高度空間內）
            if isVoiceActive {
                VoicePanel(voice: voice, onPress: { controller?.startDictation() },
                           onClose: { controller?.closeDictation() })
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else if consent {
                ConsentPanel(
                    onAgree: {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { consent = false }
                        UserDefaults.standard.set(true, forKey: "cloudConsent.cn-beijing")
                        controller?.openDictation()
                    },
                    onCancel: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) { consent = false }
                    }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            // 3. 按鍵放大氣泡
            if !isVoiceActive && !consent,
               let pressed = model.pressedKey,
               let frame = keyFrames[pressed.lowercased()],
               let preview = previewText(for: pressed) {
                VStack(spacing: 0) {
                    Text(preview)
                        .font(.system(size: 34, weight: .medium))
                }
                .frame(width: 54, height: 62)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(uiColor: .systemBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color(uiColor: .separator).opacity(0.6), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
                .position(x: frame.midX, y: max(34, frame.minY - 26))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .topTrailing) {
            if showsInputModes && !isVoiceActive && !consent { inputModeMenu }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: isVoiceActive)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: consent)
        .coordinateSpace(name: "keyboard")
        .onPreferenceChange(KeyFramesKey.self) { keyFrames = $0 }
    }

    private var inputModeMenu: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { showsInputModes = false }
                .accessibilityHidden(true)

            modePicker
                .padding(.horizontal, 4)
                .background(Color(uiColor: .systemBackground), in: Capsule())
                .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                .padding(.trailing, 10)
                .accessibilityAction(.escape) { showsInputModes = false }
        }
        .padding(.top, toolbarHeight)
    }

    private var candidateBar: some View {
        let words = model.mode.usesSimplex ? model.engine.candidates : []
        return HStack(spacing: 8) {
            if !model.engine.code.isEmpty {
                Text(model.engine.code.compactMap { roots[$0] }.map(String.init).joined())
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            }

            if !words.isEmpty {
                CandidatePages(words: words, mode: model.mode) { word in
                    showsInputModes = false
                    controller?.chooseCandidate(word)
                }
                .frame(maxWidth: .infinity)
                compactModeButton
            } else {
                if !voice.status.isEmpty {
                    Text(voice.status)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Spacer(minLength: 0)
                }

                modePicker
            }
        }
        .padding(.horizontal, 10)
        .frame(height: toolbarHeight)
        .animation(.easeOut(duration: 0.18), value: model.engine.code)
        .onChange(of: model.engine.code) { _ in showsInputModes = false }
        .onChange(of: words.isEmpty) { _ in showsInputModes = false }
    }

    private var compactModeButton: some View {
        Button {
            showsInputModes.toggle()
        } label: {
            ModeSwitchIcon()
                .stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                .foregroundStyle(showsInputModes ? Color.accentColor : Color.primary)
                .frame(width: 24, height: 18)
                .frame(width: 40, height: 34)
                .background(Color(uiColor: .secondarySystemFill), in: Capsule())
                .frame(width: 44, height: toolbarHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("切換輸入模式")
        .accessibilityValue(Text(model.mode.name))
    }

    private var modePicker: some View {
        HStack(spacing: 0) {
            ForEach(TypingMode.allCases, id: \.self) { mode in
                Button {
                    showsInputModes = false
                    controller?.switchInputMode(to: mode)
                } label: {
                    Text(mode.abbreviation)
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .background {
                            if model.mode == mode {
                                Capsule()
                                    .fill(Color(uiColor: .systemBackground))
                                    .frame(height: 30)
                                    .padding(.horizontal, 2)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(Text(mode.name))
                .accessibilityAddTraits(model.mode == mode ? .isSelected : [])
            }

            Button {
                showsInputModes = false
                if UserDefaults.standard.bool(forKey: "cloudConsent.cn-beijing") {
                    controller?.openDictation()
                } else {
                    consent = true
                }
            } label: {
                Image(systemName: "mic.fill")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("粵語聽寫")
        }
        .buttonStyle(.plain)
        .background {
            Capsule().fill(Color(uiColor: .secondarySystemFill)).frame(height: 34)
        }
    }
}

private struct ModeSwitchIcon: Shape {
    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width / 24, y: rect.minY + y * rect.height / 18)
        }

        var arrow = Path()
        arrow.move(to: point(1, 2))
        arrow.addLine(to: point(17, 2))
        arrow.addQuadCurve(to: point(20, 5), control: point(20, 2))
        arrow.addLine(to: point(20, 10))
        arrow.move(to: point(17, 7))
        arrow.addLine(to: point(20, 10))
        arrow.addLine(to: point(23, 7))

        let opposite = CGAffineTransform(a: -1, b: 0, c: 0, d: -1,
                                         tx: rect.midX * 2, ty: rect.midY * 2)
        arrow.addPath(arrow.applying(opposite))
        return arrow
    }
}

// MARK: - Chatterfly 風格沉浸式語音收音面板

private struct VoicePanel: View {
    @ObservedObject var voice: Recognition
    let onPress: () -> Void
    let onClose: () -> Void
    @GestureState private var isHeld = false

    private var isRecording: Bool { voice.phase == .connecting || voice.phase == .listening }

    private var prompt: String {
        switch voice.phase {
        case .idle: "按住下方按鈕講嘢"
        case .connecting, .listening: "請開口說話，放手後上字"
        case .finishing: "整理字幕中…"
        }
    }

    private var accentGradient: LinearGradient {
        LinearGradient(
            colors: [Color(red: 0.16, green: 0.48, blue: 0.98), Color(red: 0.44, green: 0.32, blue: 0.96)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var body: some View {
        VStack(spacing: 12) {
            // 頂部狀態膠囊
            HStack(spacing: 6) {
                Circle()
                    .fill(voice.phase == .listening ? Color.green : Color.blue)
                    .frame(width: 7, height: 7)
                    .shadow(color: (voice.phase == .listening ? Color.green : Color.blue).opacity(0.6), radius: 4)
                Text(voice.status.isEmpty ? "待命" : voice.status)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("粵語 AI")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(0.8))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            // 中央即時字幕預覽區
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    Text(voice.caption.isEmpty ? prompt : voice.caption)
                        .font(.system(size: voice.caption.isEmpty ? 16 : 20, weight: voice.caption.isEmpty ? .regular : .medium))
                        .foregroundStyle(voice.caption.isEmpty ? .tertiary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 4)
                        .id("captionBottom")
                }
                .hideScrollEdgeEffect()
                .onChange(of: voice.caption) { _ in
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo("captionBottom", anchor: .bottom)
                    }
                }
            }
            .frame(maxHeight: .infinity)

            // 動態聲波（依真實麥克風音量跳動）
            VoiceWaveform(level: voice.level, active: voice.phase == .listening, finishing: voice.phase == .finishing)
                .frame(height: 32)

            // 底部膠囊操作列
            HStack(spacing: 12) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 48, height: 48)
                        .background(Color(uiColor: .secondarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消聽寫")

                HStack(spacing: 8) {
                    if voice.phase == .finishing {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(0.85)
                        Text("整理字幕中…")
                    } else {
                        Image(systemName: isRecording ? "waveform" : "mic.fill")
                            .font(.system(size: 15, weight: .bold))
                        Text(isRecording ? "放手上字" : "按住說話")
                    }
                }
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(accentGradient, in: Capsule())
                .shadow(color: Color.blue.opacity(0.28), radius: 8, y: 4)
                .contentShape(Capsule())
                .opacity(isHeld || voice.phase == .finishing ? 0.8 : 1)
                .gesture(DragGesture(minimumDistance: 0).updating($isHeld) { _, held, _ in held = true })
                .onChange(of: isHeld) { held in
                    if held { onPress() }
                    else { voice.stop() }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(voice.phase == .finishing ? "整理字幕中" : isRecording ? "停止並上字" : "開始錄音")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    if isRecording { voice.stop() }
                    else if voice.phase == .idle { onPress() }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }
}

// MARK: - 動態聲波動畫

private struct VoiceWaveform: View {
    let level: CGFloat
    let active: Bool
    let finishing: Bool
    private let barCount = 19

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<barCount, id: \.self) { index in
                    let center = Double(barCount - 1) / 2.0
                    let dist = abs(Double(index) - center) / center // 0(中央) ~ 1(兩側)
                    let envelope = max(0.18, 1.0 - dist * dist * 0.82)
                    let wave = (sin(t * (finishing ? 7.5 : 5.2) + Double(index) * 0.55) + 1) * 0.5
                    let amplitude: CGFloat = active ? max(0.18, level) : (finishing ? 0.35 : 0.12)
                    let height = 5 + CGFloat(envelope * (0.35 + 0.65 * wave)) * amplitude * 28

                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.16, green: 0.48, blue: 0.98), Color(red: 0.52, green: 0.35, blue: 0.98)],
                                startPoint: .bottom,
                                endPoint: .top
                            )
                        )
                        .frame(width: 3.5, height: height)
                        .animation(.easeOut(duration: 0.08), value: level)
                }
            }
        }
    }
}

// MARK: - 首次雲端聽寫同意卡片

private struct ConsentPanel: View {
    let onAgree: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 38))
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color(red: 0.16, green: 0.48, blue: 0.98), Color(red: 0.44, green: 0.32, blue: 0.96)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Text("啟用粵語雲端語音聽寫")
                .font(.system(size: 17, weight: .semibold))
            Text("開啟語音介面會先連接阿里雲北京節點。按住說話後，音訊才會加密傳送以辨識。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            HStack(spacing: 12) {
                Button("取消", action: onCancel)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Color(uiColor: .secondarySystemFill), in: Capsule())

                Button("同意並繼續", action: onAgree)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(
                        LinearGradient(
                            colors: [Color(red: 0.16, green: 0.48, blue: 0.98), Color(red: 0.44, green: 0.32, blue: 0.96)],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }
}
    private struct KeyFramesKey: PreferenceKey {
        static var defaultValue: [String: CGRect] = [:]
        static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
            value.merge(nextValue(), uniquingKeysWith: { _, new in new })
        }
    }

private struct CandidatePages: UIViewRepresentable {
    let words: [String]
    let mode: TypingMode
    let choose: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(choose: choose)
    }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 0

        let collectionView = CandidateCollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.alwaysBounceHorizontal = true
        collectionView.delaysContentTouches = false
        collectionView.canCancelContentTouches = true
        collectionView.decelerationRate = .fast
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.automaticallyAdjustsScrollIndicatorInsets = false

        // 關閉系統捲動邊緣毛玻璃遮罩（消除馬賽克）
        if #available(iOS 26.0, *) {
            collectionView.topEdgeEffect.isHidden = true
            collectionView.bottomEdgeEffect.isHidden = true
            collectionView.leftEdgeEffect.isHidden = true
            collectionView.rightEdgeEffect.isHidden = true
        }

        collectionView.dataSource = context.coordinator
        collectionView.delegate = context.coordinator
        collectionView.register(CandidateCell.self, forCellWithReuseIdentifier: CandidateCell.reuseID)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        collectionView.addGestureRecognizer(tap)
        context.coordinator.collectionView = collectionView

        return collectionView
    }

    func updateUIView(_ collectionView: UICollectionView, context: Context) {
        let coordinator = context.coordinator
        coordinator.choose = choose
        guard coordinator.words != words || coordinator.mode != mode else { return }
        coordinator.words = words
        coordinator.mode = mode
        coordinator.displayWords = words.map(mode.candidateText)
        coordinator.font = CandidatePages.font(for: mode)
        collectionView.reloadData()
        collectionView.setContentOffset(.zero, animated: false)
    }

    private static func font(for mode: TypingMode) -> UIFont {
        let name = mode == .simplified ? "PingFangSC-Regular" : "PingFangHK-Regular"
        return UIFont(name: name, size: 23) ?? .systemFont(ofSize: 23)
    }

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UIGestureRecognizerDelegate {
        var words: [String] = []
        var mode = TypingMode.traditional
        var displayWords: [String] = []
        var font = CandidatePages.font(for: .traditional)
        var choose: (String) -> Void
        weak var collectionView: UICollectionView?

        init(choose: @escaping (String) -> Void) {
            self.choose = choose
        }

        func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            words.count
        }

        func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: CandidateCell.reuseID, for: indexPath) as! CandidateCell
            cell.label.font = font
            cell.label.text = displayWords[indexPath.item]
            return cell
        }

        func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
            let word = displayWords[indexPath.item] as NSString
            let width = ceil(word.size(withAttributes: [.font: font]).width) + 16
            return CGSize(width: max(44, width), height: 44)
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let cv = collectionView else { return }
            let point = gesture.location(in: cv)
            guard let indexPath = cv.indexPathForItem(at: point),
                  indexPath.item < words.count else { return }
            cv.setContentOffset(cv.contentOffset, animated: false)
            choose(words[indexPath.item])
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }
}

private final class CandidateCollectionView: UICollectionView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

private final class CandidateCell: UICollectionViewCell {
    static let reuseID = "CandidateCell"
    let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.textAlignment = .center
        label.textColor = .label
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            label.topAnchor.constraint(equalTo: contentView.topAnchor),
            label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

private extension View {
    @ViewBuilder
    func hideScrollEdgeEffect() -> some View {
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectHidden(true, for: .all)
        } else {
            self
        }
    }
}
