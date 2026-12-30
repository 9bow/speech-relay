import AVFoundation
import SwiftUI
import OSTCore
import UniformTypeIdentifiers

struct SettingsView: View {
    enum Section: String, CaseIterable {
        case models = "모델"
        case terms = "키워드"
        case voice = "목소리"
        case data = "기록 및 로그"
    }

    let model: SessionModel
    @State private var section: Section = .models
    @State private var selection: ModelSettings
    @State private var busy = false
    @State private var saveText: Bool
    @State private var exported: URL?
    private let voices: [AVSpeechSynthesisVoice]
    @Environment(\.dismiss) private var dismiss
    @State private var selected: String
    private enum Engine { case apple, phonon, cosy }
    @State private var choices: [Engine: String] = [:]
    @State private var reference: URL?
    @State private var confirmDownload = false
    @State private var download: Task<Void, Never>?
    @State private var recording: Bool
    @State private var folder: URL?
    @State private var preview: Task<Void, Never>?
    @State private var player: Playback?
    @State private var voice: (any OutputVoice)?
    @State private var error: String?

    init(model: SessionModel) {
        self.model = model
        voices = AppleVoice.choices(for: model.target)
        _reference = State(initialValue: model.referenceURL)
        _selected = State(initialValue: model.voiceID)
        _selection = State(initialValue: model.models)
        _recording = State(initialValue: model.savesAudio)
        _saveText = State(initialValue: model.savesText)
        _folder = State(initialValue: model.recordingFolder)
    }

    private var engine: Engine {
        if selected.hasPrefix("cosyvoice3/") { return .cosy }
        if PhononSpeaker.allCases.contains(where: { $0.id == selected }) { return .phonon }
        return .apple
    }

    private func selectEngine(_ next: Engine) {
        guard next != engine else { return }
        choices[engine] = selected
        switch next {
        case .apple: selected = choices[next] ?? ""
        case .phonon: selected = choices[next] ?? PhononSpeaker.zoey.id
        case .cosy:
            selected = choices[next] ?? (model.hasPresets ? CosyVoice.preset(.zoey) : CosyVoice.personal)
            confirmDownload = !model.cosyPack.ready
        }
    }

    private var unavailable: Bool {
        switch engine {
        case .apple: return !selected.isEmpty && !voices.contains { $0.identifier == selected }
        case .phonon: return !model.supportsPhonon
        case .cosy:
            guard model.cosyPack.ready else { return true }
            if selected == CosyVoice.personal {
                guard let reference else { return true }
                return !FileManager.default.isReadableFile(atPath: reference.path)
            }
            return !model.hasPresets || !PhononSpeaker.allCases.contains { CosyVoice.preset($0) == selected }
        }
    }

    private var saving: Bool { recording || saveText }

    private var issue: String? {
        if let issue = selection.issue(source: model.source, target: model.target) { return issue }
        if selection.recognition.isMLX && model.library.installed(selection.recognition.rawValue) == nil ||
            selection.translation.isMLX && model.library.installed(selection.translation.rawValue) == nil {
            return "모델 탭에서 선택한 MLX 모델을 다운로드하세요."
        }
        if engine == .cosy && !model.cosyPack.ready { return "목소리 탭에서 CosyVoice를 설치하세요." }
        if selected == CosyVoice.personal && unavailable { return "목소리 탭에서 본인의 WAV 녹음을 선택하세요." }
        if unavailable { return "목소리 탭에서 사용할 수 있는 음성을 선택하세요." }
        if saving && folder == nil { return "기록 및 로그에서 저장 폴더를 선택하세요." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("설정").font(.title2.bold()).foregroundStyle(.primary)
                if let guide = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Guide") {
                    Button("사용 방법", systemImage: "questionmark.circle") { NSWorkspace.shared.open(guide) }
                        .buttonStyle(.link)
                }
                Spacer()
                Group {
                    Label(model.source.name, systemImage: "mic")
                    Image(systemName: "arrow.right").font(.caption)
                    Label(model.target.name, systemImage: "speaker.wave.2")
                }.foregroundStyle(.secondary)
            }
            Picker("설정 항목", selection: $section) {
                ForEach(Section.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
            }
            .labelsHidden().pickerStyle(.segmented).controlSize(.large).disabled(busy)
            .frame(maxWidth: .infinity)
            .onChange(of: section) { stopPreview(); error = nil }

            Group {
                switch section {
                case .models: ModelPickerView(model: model, selection: $selection, busy: $busy, error: $error)
                case .terms: vocabulary
                case .voice: voicePanel
                case .data: storage
                }
            }
            .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
            Divider()
            HStack {
                if let problem = error ?? (busy ? nil : issue) {
                    Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(busy ? "모델을 준비하고 있습니다." : "저장한 설정은 다음 통역이나 테스트부터 적용됩니다.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Button("저장") {
                    model.applySettings(voiceID: selected, recordingFolder: saving ? folder : nil,
                                        models: selection, saveAudio: recording, saveText: saveText, reference: reference)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(busy || issue != nil)
            }
        }
        .frame(width: 540).padding(24)
        .interactiveDismissDisabled(busy)
        .onDisappear { stopPreview(); download?.cancel() }
        .onChange(of: model.devices.preview) { stopPreview() }
    }

    private var vocabulary: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("\(model.source.name) 키워드 부스트", systemImage: "text.badge.plus").font(.headline)
                Spacer()
                Text("\(selection.terms.count) / 100개").monospacedDigit().foregroundStyle(.secondary)
            }
            Text("사람 이름이나 제품명을 한 줄에 하나씩 입력하세요. 단어 사이의 공백은 유지하고 중복은 정리합니다.")
            TextEditor(text: $selection.keywords)
                .font(.body).padding(6).scrollContentBackground(.hidden)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                .frame(height: 136).accessibilityLabel("받아쓰기 키워드")
                .onChange(of: selection.keywords) {
                    selection.keywords = String(selection.keywords.prefix(TranscriptionVocabulary.maximumCharacters))
                }
            HStack {
                Text("입력 언어별로 이 Mac에 보관합니다.").foregroundStyle(.secondary)
                Spacer()
                Text("\(selection.keywords.count) / 4,000자").monospacedDigit().foregroundStyle(.secondary)
            }
            Group {
                if selection.recognition.supportsKeywords {
                    Text("처음 100개의 고유한 키워드를 사용합니다. 인식 힌트라 표기가 보장되지는 않습니다. Qwen3는 확정 문장에만 반영합니다.")
                } else {
                    Text("Apple Speech는 키워드를 사용하지 않습니다. 적용하려면 모델 탭에서 Apple Dictation 또는 Qwen3 ASR을 선택하세요.")
                }
            }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var voicePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("\(model.target.name) 목소리", systemImage: "waveform").font(.headline)
            Picker("음성 엔진", selection: Binding(get: { engine }, set: { selectEngine($0) })) {
                if model.supportsPhonon { Text("Phonon 31M").tag(Engine.phonon) }
                Text("Apple").tag(Engine.apple)
                Text("CosyVoice 3").tag(Engine.cosy)
            }.pickerStyle(.segmented).disabled(busy)
            if engine == .cosy { cosyControls }
            HStack {
                Picker("목소리", selection: $selected) {
                    if engine == .cosy {
                        if model.hasPresets {
                            ForEach(PhononSpeaker.allCases, id: \.id) { item in
                                Text(item.label).tag(CosyVoice.preset(item))
                            }
                        }
                        Text("내 목소리").tag(CosyVoice.personal)
                    } else if engine == .phonon {
                        ForEach(PhononSpeaker.allCases, id: \.id) { item in
                            Text(item.label).tag(item.id)
                        }
                    } else {
                        Text("시스템 기본 음성").tag("")
                        if unavailable { Text("사용할 수 없는 음성").tag(selected) }
                        ForEach(voices, id: \.identifier) { item in
                            Text(AppleVoice.label(item)).tag(item.identifier)
                        }
                    }
                }
                .labelsHidden().disabled(busy)
                .onChange(of: selected) { stopPreview(); error = nil }
                Button(preview == nil ? "미리 듣기" : "듣기 중지",
                       systemImage: preview == nil ? "play.fill" : "stop.fill") {
                    if preview == nil { startPreview() } else { stopPreview() }
                }
                .disabled(busy || unavailable || model.devices.preview == nil || model.virtualMic != nil)
            }
            Text(model.target.example).foregroundStyle(.secondary)
            Group {
                if model.virtualMic != nil {
                    Text("미리 듣기가 회의에 송출되지 않도록 가상 마이크를 끈 상태에서만 들을 수 있습니다.")
                } else if model.devices.preview == nil {
                    Text("미리 듣기를 사용하려면 Mac의 출력을 실제 스피커나 이어폰으로 설정하세요.")
                } else {
                    Text("이 Mac에서만 재생합니다. 목소리는 출력 언어별로 저장됩니다.")
                }
            }.font(.callout).foregroundStyle(.secondary)
        }
    }

    private var cosyControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if busy {
                    ProgressView().controlSize(.small)
                    Text("실행 환경과 모델을 설치하고 있습니다.")
                    Button("중단") { download?.cancel() }
                } else {
                    Text("실험 기능입니다. 실시간 통역이 지연될 수 있습니다.")
                    Spacer()
                    Button(model.cosyPack.ready ? "설치 확인 및 복구" : "다운로드") { confirmDownload = true }
                }
            }
            if selected == CosyVoice.personal {
                Text("본인 목소리만 담긴 조용한 환경의 WAV 파일(3-30초)을 선택하세요. 이 Mac에서만 처리하며 원본 파일이 필요합니다.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(reference?.lastPathComponent ?? "선택한 파일 없음").lineLimit(1).truncationMode(.middle)
                    Button("녹음 선택...") {
                        stopPreview()
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.wav]
                        guard panel.runModal() == .OK, let url = panel.url else { return }
                        do {
                            _ = try CosyReference.recording(url)
                            reference = url
                            error = nil
                        } catch {
                            self.error = "3-30초의 음성이 포함된 모노 또는 스테레오 WAV를 선택하세요."
                        }
                    }
                }
            }
        }
        .alert("CosyVoice 3 설치", isPresented: $confirmDownload) {
            Button("취소", role: .cancel) {}
            Button("동의하고 다운로드") {
                stopPreview()
                busy = true
                error = nil
                model.note(.downloadStarted)
                download = Task {
                    defer { busy = false; download = nil }
                    do {
                        try await model.cosyPack.install()
                        model.note(.downloadCompleted)
                    } catch is CancellationError {
                        model.note(.downloadCancelled)
                    } catch {
                        model.note(.downloadFailed)
                        self.error = error.localizedDescription
                    }
                }
            }
        } message: {
            Text("uv로 전용 Python 환경을 설치하고 Hugging Face에서 모델과 토크나이저(약 2.2GB)를 받습니다. 실행 환경을 포함해 약 5GB의 여유 공간이 필요합니다. 녹음과 대화 내용은 전송하지 않습니다.")
        }
    }

    private var storage: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $saveText) { HStack { Text("받아쓰기와 번역문 저장").font(.headline); Spacer() } }
            Text("세션이 끝나면 확정된 원문과 번역문을 시간순으로 두 개의 TXT 파일에 저장합니다.")
            Toggle(isOn: $recording) { HStack { Text("구간별 녹음 저장").font(.headline); Spacer() } }
            Text("원음과 출력 음성, 원문과 번역문을 함께 저장합니다. 설정에서 미리 들은 음성은 제외합니다.")
            if saving {
                HStack {
                    Text(folder?.path(percentEncoded: false) ?? "저장할 폴더를 선택하세요.")
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("폴더 선택...") { chooseFolder() }
                }
            }
            Text("대화 내용이 파일에 남습니다. 앱을 다시 열면 두 옵션 모두 꺼집니다.")
                .font(.callout).foregroundStyle(.secondary)
            Divider().padding(.vertical, 3)
            HStack {
                Label("진단 로그 \(model.diagnostics.entries.count)건", systemImage: "doc.text").font(.headline)
                Spacer()
                if let exported {
                    Button("위치 보기") { NSWorkspace.shared.activateFileViewerSelecting([exported]) }
                }
                Button("지우기") { model.clearDiagnostics() }
                Button("로그 저장...") { exportLog() }
            }.disabled(model.diagnostics.entries.isEmpty)
            Text("모델, 장치 연결 상태, 지연 시간과 오류 코드 등 최근 200건을 메모리에 보관합니다. JSON 파일에는 음성, 대화문, 키워드, 장치 이름과 경로가 포함되지 않습니다.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.switch)
    }

    private func exportLog() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Speech-Relay-Diagnostics.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.diagnostics.write(to: url)
            exported = url
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "선택"
        if panel.runModal() == .OK { folder = panel.url }
    }

    private func startPreview() {
        guard model.virtualMic == nil else { return }
        error = nil
        preview = Task {
            defer { if !Task.isCancelled { stopPreview() } }
            do {
                guard let device = AudioDevices.scan().preview else { throw RelayError.deviceChanged }
                let selectedVoice = try model.outputVoice(identifier: selected, reference: reference)
                voice = selectedVoice
                for try await block in selectedVoice.synthesize(model.target.example) {
                    try Task.checkCancellation()
                    if player == nil { player = try Playback(device: device, rate: block.rate) }
                    try await player?.enqueue(block)
                }
                try Task.checkCancellation()
                guard let player else { throw RelayError.noVoice }
                try await player.drain()
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func stopPreview() {
        preview?.cancel()
        preview = nil
        player?.stop()
        player = nil
        voice?.stop()
        voice = nil
    }
}
