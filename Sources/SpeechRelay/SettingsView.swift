import AVFoundation
import SwiftUI

struct SettingsView: View {
    let model: SessionModel
    private let voices: [AVSpeechSynthesisVoice]
    @Environment(\.dismiss) private var dismiss
    @State private var selected: String
    @State private var otherEngineVoice: String?
    @State private var recording: Bool
    @State private var folder: URL?
    @State private var preview: Task<Void, Never>?
    @State private var player: Playback?
    @State private var voice: (any OutputVoice)?
    @State private var error: String?

    init(model: SessionModel) {
        self.model = model
        voices = AppleVoice.choices(for: model.target)
        _selected = State(initialValue: model.voiceID)
        _recording = State(initialValue: model.recordingFolder != nil)
        _folder = State(initialValue: model.recordingFolder)
    }

    private var usesPhonon: Bool {
        model.supportsPhonon && PhononSpeaker.allCases.contains { $0.id == selected }
    }

    private var unavailable: Bool {
        !usesPhonon && !selected.isEmpty && !voices.contains { $0.identifier == selected }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("설정").font(.title2.bold())
            VStack(alignment: .leading, spacing: 10) {
                Label("\(model.target.name) 목소리", systemImage: "waveform").font(.headline)
                if model.supportsPhonon {
                    Picker("음성 엔진", selection: Binding(
                        get: { usesPhonon },
                        set: { usePhonon in
                            guard usePhonon != usesPhonon else { return }
                            let previous = selected
                            selected = otherEngineVoice ?? (usePhonon ? PhononSpeaker.zoey.id : "")
                            otherEngineVoice = previous
                        }
                    )) {
                        Text("Phonon 31M").tag(true)
                        Text("Apple").tag(false)
                    }.pickerStyle(.segmented)
                }
                HStack {
                    Picker("목소리", selection: $selected) {
                        if usesPhonon {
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
                    .labelsHidden()
                    .onChange(of: selected) { stopPreview(); error = nil }
                    Button(preview == nil ? "미리 듣기" : "듣기 중지",
                           systemImage: preview == nil ? "play.fill" : "stop.fill") {
                        if preview == nil { startPreview() } else { stopPreview() }
                    }
                    .disabled(unavailable || model.devices.preview == nil || model.virtualMic != nil)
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
                if let error { Text(error).foregroundStyle(.red) }
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Toggle("구간별 녹음 저장", isOn: $recording).toggleStyle(.switch).font(.headline)
                Text("통역과 메인 화면의 테스트에서 원음, 출력 음성, 받아쓰기와 번역문을 함께 저장합니다. 설정의 미리 듣기는 저장하지 않습니다.")
                if recording {
                    HStack {
                        Text(folder?.path(percentEncoded: false) ?? "저장할 폴더를 선택하세요.")
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("폴더 선택...") { chooseFolder() }
                    }
                    Text("대화 내용이 파일로 남습니다. 앱을 다시 열면 녹음은 꺼집니다.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("저장") {
                    model.applySettings(voiceID: selected, recordingFolder: recording ? folder : nil)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(unavailable || (recording && folder == nil))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 430).padding(24)
        .onDisappear { stopPreview() }
        .onChange(of: model.devices.preview) { stopPreview() }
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
                let selectedVoice = try model.outputVoice(identifier: selected)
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
