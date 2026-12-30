import SwiftUI
import Translation

@main
struct SpeechRelayApp: App {
    @NSApplicationDelegateAdaptor(RelayDelegate.self) private var delegate

    @State private var showingSettings = false
    @AppStorage("appLanguage") private var appLanguage = AppLanguage.system

    var body: some Scene {
        Window("Speech Relay", id: "main") {
            RelayView(model: delegate.model, showingSettings: $showingSettings, appLanguage: appLanguage)
        }
        .defaultSize(width: 748, height: 604)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)

        MenuBarExtra("Speech Relay", systemImage: delegate.model.phase == .live ? "mic.fill" : "waveform") {
            RelayMenu(model: delegate.model, showingSettings: $showingSettings)
                .id(appLanguage)
        }
    }
}

@MainActor
final class RelayDelegate: NSObject, NSApplicationDelegate {
    let model = SessionModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Avoid long ANE compilation on first CAM++ use. Preserve explicit launch overrides.
        setenv("SPEECH_COREML_COMPUTE_UNITS", "cpu", 0)
        model.recoverMicrophone()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.shutdown()
        guard let writing = model.saving else { return .terminateNow }
        // AppKit runs only the modal panel loop while a quit request is pending.
        Task.detached {
            _ = await writing.result
            RunLoop.main.perform(inModes: [.modalPanel]) {
                MainActor.assumeIsolated { NSApp.reply(toApplicationShouldTerminate: true) }
            }
        }
        return .terminateLater
    }
}

// Clear only the initial selection in this window, leaving Tab navigation intact.
struct InitialFocusReset: NSViewRepresentable {
    final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak window] in
                window?.makeFirstResponder(nil)
            }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) {}
}

struct RelayView: View {
    @Bindable var model: SessionModel
    @State private var showingSetup = false
    @Binding var showingSettings: Bool
    let appLanguage: AppLanguage
    @Environment(\.colorScheme) private var scheme
    private var accent: Color {
        scheme == .dark ? Color(red: 0.32, green: 0.85, blue: 0.74) : Color(red: 0.0, green: 0.42, blue: 0.37)
    }

    var body: some View {
        VStack(spacing: 18) {
            header
            routing
            transcript
            controls
        }
        .padding(.horizontal, 26)
        .padding(.top, 10)
        .padding(.bottom, 24)
        .frame(minWidth: 650, minHeight: 550)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.locale, appLanguage.locale)
        .background(InitialFocusReset())
        .sheet(isPresented: $showingSettings) {
            SettingsView(model: model).background(InitialFocusReset())
        }
        .onDisappear { model.shutdown() }
        .task(id: model.virtualMic?.device) {
            while !Task.isCancelled, model.virtualMic != nil {
                model.checkMicrophone()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        .task {
            for await _ in AudioDevices.changes() { model.refresh() }
        }
        .translationTask(model.installation) { @Sendable session in
            do {
                try await session.prepareTranslation()
                if !Task.isCancelled { await model.packFinished(error: nil) }
            } catch {
                if !Task.isCancelled { await model.packFinished(error: error) }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(.linearGradient(colors: [Color(red: 0, green: 0.63, blue: 0.51),
                                                     Color(red: 0, green: 0.31, blue: 0.35)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 12))
            Text("Speech Relay").font(.system(size: 23, weight: .semibold))
            Spacer()
            Label(ui("기기 내 처리"), systemImage: "lock.fill")
                .font(.callout).foregroundStyle(.secondary)
                .help(ui("인식, 번역, 음성 합성은 이 Mac에서 처리합니다. 처음 사용할 때 언어 모델을 다운로드할 수 있습니다."))
            Divider().frame(height: 14)
            Button {
                showingSetup.toggle()
            } label: {
                Label(ui("회의 연결 방법"), systemImage: "questionmark.circle")
            }
            .buttonStyle(.plain)
            .foregroundStyle(accent)
            .popover(isPresented: $showingSetup) { setup.background(InitialFocusReset()) }
            Button(ui("설정"), systemImage: "gearshape") { showingSettings = true }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(model.active)
                .help(ui("받아쓰기와 번역 모델, 키워드, 목소리, 기록 및 로그 설정"))
        }
    }

    private var routing: some View {
        VStack(spacing: 14) {
            HStack(spacing: 18) {
                languageMenu(title: ui("내가 말할 언어"), language: $model.source, other: $model.target)
                Button {
                    (model.source, model.target) = (model.target, model.source)
                    model.clear()
                } label: {
                    Image(systemName: "arrow.left.arrow.right").frame(width: 30, height: 30)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .help(ui("입력 언어와 출력 언어 바꾸기"))
                .accessibilityLabel(ui("언어 바꾸기"))
                languageMenu(title: ui("상대방이 들을 언어"), language: $model.target, other: $model.source)
            }
            Divider()
            HStack(spacing: 18) {
                deviceMenu(title: ui("마이크 입력"), icon: "mic", items: model.devices.microphones,
                           selection: $model.microphoneID, empty: ui("마이크 없음"))
                Image(systemName: "arrow.right").foregroundStyle(.tertiary).frame(width: 36)
                meetingOutput
            }
        }
        .padding(.horizontal, 21).padding(.vertical, 17)
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.quaternary))
        .disabled(model.active)
    }

    private var meetingOutput: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label(model.devices.driverFeed != nil && model.cableID.isEmpty ? ui("회의용 마이크 (드라이버)") : ui("회의용 마이크"),
                      systemImage: "mic.badge.plus").font(.callout).foregroundStyle(.secondary)
                if model.virtualMic != nil {
                    Spacer()
                    Text(model.micInUse ? ui("다른 앱에서 사용 중") : ui("연결 대기"))
                        .font(.callout).foregroundStyle(accent)
                        .help(ui("가상 마이크를 연 앱이 있는지 표시합니다. 실제 수신 여부는 회의 앱에서 확인하세요."))
                }
            }
            HStack {
                if model.devices.cables.isEmpty || model.virtualMic != nil {
                    Text(VirtualMicrophone.name).fontWeight(.medium)
                } else {
                    Picker(ui("회의용 마이크"), selection: $model.cableID) {
                        Text(VirtualMicrophone.name).tag("")
                        ForEach(model.devices.cables) { device in Text(device.name).tag(device.id) }
                    }
                    .labelsHidden()
                }
                Spacer()
                if model.virtualMic != nil {
                    Button(ui("끄기"), action: model.disableMicrophone)
                        .help(model.virtualMic?.feed != nil ? ui("전용 마이크를 남겨 두고 송출을 끕니다.")
                              : ui("회의 앱이 실제 마이크로 전환할 수 있습니다. 회의 앱을 먼저 음소거하세요."))
                } else if model.cableID.isEmpty {
                    Button(ui("켜기"), action: model.enableMicrophone)
                        .help(ui("다른 앱에서 선택할 수 있는 Speech Relay Mic을 만듭니다."))
                }
            }
            .frame(height: 24)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func languageMenu(title: String, language: Binding<Language>, other: Binding<Language>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Menu {
                ForEach(Language.allCases) { choice in
                    Button {
                        if choice == other.wrappedValue { other.wrappedValue = language.wrappedValue }
                        language.wrappedValue = choice
                        model.clear()
                    } label: {
                        if choice == language.wrappedValue { Label(choice.name, systemImage: "checkmark") }
                        else { Text(choice.name) }
                    }
                }
            } label: {
                HStack {
                    Text(language.wrappedValue.name).font(.system(size: 23, weight: .semibold))
                    Image(systemName: "chevron.down").foregroundStyle(.secondary)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel(title)
            .accessibilityValue(language.wrappedValue.name)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func deviceMenu(title: String, icon: String, items: [AudioDevice],
                            selection: Binding<String>, empty: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: icon).font(.callout).foregroundStyle(.secondary)
            if items.isEmpty {
                Text(empty).foregroundStyle(.secondary).frame(height: 24)
            } else {
                Picker(title, selection: selection) {
                    if selection.wrappedValue.isEmpty { Text(ui("장치 선택")).tag("") }
                    ForEach(items) { device in Text(device.name).tag(device.id) }
                }
                .labelsHidden()
                .frame(height: 24)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var transcript: some View {
        VStack(spacing: 10) {
            HStack {
                Text(ui("받아쓰기와 번역")).font(.headline)
                if model.recordingFolder != nil {
                    let isRecording = model.phase == .live || model.phase == .preview ||
                        model.phase == .testing || model.phase == .sendingExample
                    let state = model.savesAudio ? (isRecording ? ui("녹음 중") : ui("녹음 켜짐"))
                        : (isRecording ? ui("텍스트 기록 중") : ui("텍스트 기록 켜짐"))
                    Label(state, systemImage: model.savesAudio ? "record.circle" : "doc.text")
                        .font(.callout).foregroundStyle(.red)
                }
                Spacer()
                if let ms = model.latency {
                    Text(ui("확정 후 합성") + " \(ms) ms").monospacedDigit()
                        .help(ui("문장을 확정한 시점부터 첫 음성 버퍼를 출력 대기열에 넣기까지 걸린 시간입니다."))
                }
                if let page = model.lastReview, !model.active {
                    Button(page.pathExtension == "txt" ? ui("최근 원문") : ui("최근 녹음"),
                           systemImage: page.pathExtension == "txt" ? "doc.text" : "play.rectangle") {
                        NSWorkspace.shared.open(page)
                    }
                    .buttonStyle(.plain).foregroundStyle(accent)
                    Button(ui("폴더 열기"), systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([page])
                    }
                    .labelStyle(.iconOnly).buttonStyle(.plain).help(ui("기록 폴더 열기"))
                }
                if !model.lines.isEmpty && !model.active {
                    Button(ui("지우기"), systemImage: "trash", action: model.clear).buttonStyle(.plain)
                }
            }
            .foregroundStyle(.secondary)
            Group {
                if model.lines.isEmpty && model.draft.isEmpty {
                    emptyState
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(model.lines) { line in
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(line.original).foregroundStyle(.secondary)
                                        Text(line.translation ?? (model.active ? ui("번역 중...") : ui("번역 미완료")))
                                            .font(.system(size: 19, weight: .medium))
                                    }
                                }
                                if !model.draft.isEmpty { Text(model.draft).foregroundStyle(accent) }
                                Color.clear.frame(height: 1).id("end")
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(18)
                            .textSelection(.enabled)
                        }
                        .onChange(of: model.draft) { proxy.scrollTo("end") }
                        .onChange(of: model.lines.last?.translation) { proxy.scrollTo("end") }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(.quaternary))
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            if model.phase == .authorizing {
                Image(systemName: "mic").font(.system(size: 28)).foregroundStyle(accent)
                Text(ui("Speech Relay의 마이크 접근 요청을 확인하세요.")).fontWeight(.medium)
                Text(ui("창이 보이지 않으면 중지한 뒤 시스템 설정 > 개인정보 보호 및 보안 > 마이크를 확인하세요."))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if model.phase == .testing || model.phase == .live {
                Image(systemName: "mic.fill").font(.system(size: 28)).foregroundStyle(accent)
                Text(model.phase == .testing ? ui("한 문장을 말해 주세요.") : ui("말씀을 듣고 있습니다."))
            } else if model.active {
                ProgressView().controlSize(.small)
                Text(status).foregroundStyle(.secondary)
            } else {
                Image(systemName: "waveform").font(.system(size: 28)).foregroundStyle(accent)
                Text(ui("말하면 여기에 원문과 번역이 표시됩니다.")).font(.body.weight(.medium))
                if model.virtualMic == nil {
                    Text(ui("마이크 없이도 예문을 미리 들어볼 수 있습니다.")).foregroundStyle(.secondary)
                } else if !model.micInUse && model.devices.defaultInput == 0 {
                    Text(ui("Mac의 기본 입력이 없으면 Chrome과 Dia에서 예문 대신 신호음이 들릴 수 있습니다."))
                    Text(model.virtualMic?.feed != nil
                         ? ui("Mac의 사운드 입력에서 Speech Relay Mic을 선택하고 브라우저를 다시 여세요.")
                         : ui("회의 연결 방법에서 기본 입력 설정과 전용 마이크 설치 방법을 확인하세요."))
                        .foregroundStyle(.secondary)
                } else {
                    Text(model.micInUse ? ui("예문 송출을 누른 뒤 회의 앱의 입력 레벨을 확인하세요.")
                         : ui("Zoom 또는 Meet의 마이크에서 Speech Relay Mic을 선택하세요.")).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var status: String {
        switch model.phase {
        case .idle:
            if let message = model.message { return message }
            if model.virtualMic != nil {
                if !model.micInUse { return ui("회의 앱에서 Speech Relay Mic을 선택하고 마이크 테스트를 시작하세요.") }
                if model.microphoneID.isEmpty { return ui("실제 마이크 없이 예문을 송출할 수 있습니다.") }
                return model.routeIssue ?? ui("예문을 송출하거나 통역을 시작하세요.")
            }
            return model.routeIssue ?? ui("회의 앱의 마이크를 위의 번역 음성 출력 장치로 설정하세요.")
        case .authorizing: return ui("마이크 권한을 기다리고 있습니다.")
        case .preparing, .preparingExample: return ui("언어 모델을 준비하고 있습니다. 처음에는 다운로드가 필요할 수 있습니다.")
        case .installing: return ui("번역 팩을 준비하고 있습니다.")
        case .saving: return ui("세션 기록을 저장하고 있습니다.")
        case .live, .sendingExample:
            if model.virtualMic != nil && !model.micInUse {
                if model.phase == .live { return ui("마이크를 계속 듣고 있습니다. 수신 앱이 감지되지 않습니다.") }
                return ui("수신 앱이 감지되지 않습니다. 회의 앱에서 Speech Relay Mic을 선택하세요.")
            }
            return model.phase == .live ? ui("마이크를 듣고 있습니다. 번역 음성만 송출합니다.")
                : ui("예문 송출 중입니다. Zoom 마이크 테스트는 지금 시작하세요.")
        case .testing: return ui("문장이 확정되면 마이크를 닫고 이 Mac에서 번역을 재생합니다.")
        case .preview: return ui("이 Mac에서만 번역 음성을 미리 듣고 있습니다.")
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Text(status)
                .font(.callout)
                .foregroundStyle(model.message != nil ? Color.red :
                    (model.virtualMic != nil && !model.micInUse ? Color.orange : Color.secondary))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if model.phase == .saving {
                ProgressView().controlSize(.small)
            } else if model.active {
                if model.phase == .testing {
                    Button(ui("말하기 완료"), action: model.finishTestInput)
                }
                Button(ui("중지"), systemImage: "stop.fill", action: model.stop)
                    .buttonStyle(.borderedProminent).tint(.red)
                    .keyboardShortcut(.cancelAction)
            } else if model.needsPack {
                Button(ui("번역 팩 설치"), systemImage: "arrow.down.circle", action: model.installPack)
                    .buttonStyle(.borderedProminent)
            } else {
                if model.virtualMic != nil {
                    Button(ui("예문 송출"), systemImage: "waveform") { model.start(.meetingExample) }
                        .disabled(!model.micInUse || (model.virtualMic?.feed == nil && model.devices.preview == nil))
                        .help(model.micInUse ? ui("번역한 예문이 회의 참가자에게 들릴 수 있습니다. 회의 입장 전에 시험하세요.")
                              : ui("회의 앱에서 Speech Relay Mic을 선택하고 마이크 테스트를 시작하세요."))
                } else {
                    Button(ui("예문 미리 듣기"), systemImage: "headphones") { model.start(.example) }
                        .disabled(model.devices.preview == nil)
                        .help(ui("예문을 인식하고 번역한 음성을 Mac의 기본 스피커 또는 이어폰으로 재생합니다."))
                    Button(ui("내 목소리 테스트"), systemImage: "waveform") { model.start(.voiceTest) }
                        .disabled(model.microphoneID.isEmpty || model.devices.preview == nil)
                        .help(ui("실제 마이크로 한 문장을 말하면 이 Mac의 스피커나 이어폰으로 번역을 재생합니다. 가상 장치는 필요 없습니다."))
                }
                Button(ui("통역 시작"), systemImage: "mic.fill") { model.start(.meeting) }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.0, green: 0.45, blue: 0.39))
                    .disabled(model.routeIssue != nil)
            }
        }
        .controlSize(.large)
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(ui("Zoom과 Google Meet 연결")).font(.headline)
                Spacer()
                if let guide = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Guide") {
                    Button(ui("그림으로 보기"), systemImage: "photo") {
                        showingSetup = false
                        NSWorkspace.shared.open(guide)
                    }
                }
            }
            Text(ui("1. Speech Relay Mic을 켜세요. 예문은 실제 마이크 없이도 시험할 수 있습니다."))
            Text(ui("2. Zoom이나 Meet에서 마이크는 Speech Relay Mic으로, 스피커는 이어폰으로 설정하세요."))
            if model.devices.driverFeed != nil {
                Text(ui("3. 브라우저에서 마이크 접근을 허용하고 Speech Relay Mic (Virtual)을 선택하세요. 기본 입력이 비어 있으면 Mac 사운드 설정에서 이 장치를 선택하고 브라우저를 다시 여세요."))
            } else {
                Text(ui("3. 회의 앱이나 브라우저의 마이크와 시스템 오디오 접근 요청을 확인하세요. Chrome과 Dia는 Mac 사운드 설정에 기본 입력이 있어야 합니다."))
                if let installer = Bundle.main.url(forResource: "SpeechRelay-Mic", withExtension: "pkg") {
                    Text(ui("기본 입력이 없거나 Meet에서 무음이면 전용 마이크를 설치할 수 있습니다. 모든 사용자에게 적용되며 관리자 승인과 Mac 재시동이 필요합니다."))
                    Button(ui("전용 마이크 설치 파일 열기")) {
                        showingSetup = false
                        if !NSWorkspace.shared.open(installer) {
                            NSWorkspace.shared.activateFileViewerSelecting([installer])
                        }
                    }
                    .disabled(model.active)
                }
            }
            Text(ui("4. 다른 앱에서 사용 중으로 바뀌면 예문 송출을 누르세요. 모델 준비가 끝나고 송출 중이라고 표시될 때 Zoom 마이크 테스트를 시작하세요. Meet에서는 입장 전 입력 레벨을 확인하세요."))
            Text(ui("5. 실제 마이크를 입력으로 선택하고 통역을 시작하세요. 문장이 확정된 뒤에만 번역 음성이 나갑니다."))
            if let check = Bundle.main.url(forResource: "BrowserCheck", withExtension: "html") {
                Divider()
                Text(ui("Meet에서 소리가 없으면 회의와 Receiver를 닫고 통역을 중지하세요. 브라우저가 받은 예문을 이 Mac에서 들어볼 수 있습니다."))
                Menu(ui("브라우저 수신 점검")) {
                    let browsers = NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://meet.google.com/")!)
                    ForEach(browsers, id: \.self) { browser in
                        Button(browser.deletingPathExtension().lastPathComponent) {
                            showingSetup = false
                            NSWorkspace.shared.open([check], withApplicationAt: browser, configuration: .init()) { _, error in
                                if error != nil { NSWorkspace.shared.activateFileViewerSelecting([check]) }
                            }
                        }
                    }
                }
                .disabled(model.active)
            }
            Divider()
            Text(model.devices.driverFeed != nil
                 ? ui("끄거나 앱을 닫으면 전용 마이크는 장치 목록에 남고 음성 송출이 멈춥니다.")
                 : ui("중지하면 가상 마이크가 무음으로 유지됩니다. 끄거나 앱을 닫으면 실제 마이크로 전환될 수 있으니 회의 앱에서 먼저 음소거하세요."))
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 370, alignment: .leading)
        .padding(22)
    }
}
