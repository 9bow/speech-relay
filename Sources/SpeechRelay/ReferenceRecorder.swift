import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

extension Language {
    var recordingPrompt: String {
        switch self {
        case .korean: "안녕하세요. 오늘은 창문을 열고 시원한 바람을 맞으며 하루를 시작했어요. 오후에는 가까운 공원을 천천히 걸어 볼까요?"
        case .english: "Good morning. I opened the window today and felt a cool breeze. Would you like to take a walk in the park this afternoon?"
        case .japanese: "おはようございます。今朝は窓を開けると、涼しい風が入ってきました。午後は近くの公園をゆっくり散歩しませんか。"
        case .chinese: "早上好。今天早上我打开窗户，一阵凉爽的风吹了进来。下午我们一起去附近的公园散散步，好吗？"
        case .spanish: "Buenos días. Esta mañana abrí la ventana y sentí una brisa fresca. ¿Te apetece dar un paseo por el parque esta tarde?"
        case .french: "Bonjour. Ce matin, j'ai ouvert la fenêtre et senti une brise fraîche. Ça te dirait de faire un tour au parc cet après-midi ?"
        case .german: "Guten Morgen. Heute früh habe ich das Fenster geöffnet und eine frische Brise gespürt. Wollen wir heute Nachmittag im Park spazieren gehen?"
        }
    }
}

struct ReferenceTake {
    private(set) var samples = [Int16]()
    var seconds: Double { Double(samples.count) / Double(inputRate) }
    var full: Bool { samples.count == inputRate * 30 }

    mutating func append(_ block: [Int16]) {
        samples.append(contentsOf: block.prefix(inputRate * 30 - samples.count))
    }

    @MainActor
    static func capture(_ input: AudioInput, progress: (Double) -> Void) async throws -> Self {
        var take = Self()
        for try await block in input {
            try Task.checkCancellation()
            take.append(block)
            progress(take.seconds)
            if take.full { break }
        }
        try Task.checkCancellation()
        try take.validate()
        return take
    }

    func validate() throws {
        guard samples.count >= inputRate * 3 else { throw RelayError("3초 이상 녹음해 주세요.") }
        // Require 200 ms of activity above -40 dBFS. Ignore room noise and isolated clicks.
        let window = inputRate / 20
        var active = 0
        for start in stride(from: 0, through: samples.count - window, by: window) {
            let energy = samples[start..<(start + window)].reduce(Int64(0)) { $0 + Int64($1) * Int64($1) }
            if energy >= Int64(window * 328 * 328) { active += 1 }
            if active == 4 { return }
        }
        throw RelayError.noSpeech
    }

    func write(to url: URL) throws {
        try validate()
        try ReviewClip.wav(samples, rate: Double(inputRate), format: .pcmFormatInt16, to: url)
    }
}

struct ReferenceRecorder: View {
    let model: SessionModel
    let useRecording: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var microphone = Microphone()
    @State private var capture: Task<Void, Never>?
    @State private var elapsed = 0.0
    @State private var take: ReferenceTake?
    @State private var playback: Task<Void, Never>?
    @State private var error: String?

    private var device: AudioDevice? {
        model.devices.microphones.first { $0.id == model.microphoneID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(ui("내 목소리 녹음")).font(.title2.bold())
            Label(device?.name ?? ui("마이크 없음"), systemImage: "mic")
            Text(ui("조용한 곳에서 아래 예문을 평소 말투로 읽어 주세요. 3초 이상 녹음하면 되고, 30초에 자동으로 멈춥니다."))
                .foregroundStyle(.secondary)
            Text(model.source.recordingPrompt)
                .font(.title3).lineSpacing(5).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding()
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            HStack {
                ProgressView(value: elapsed, total: 30)
                Text(String(format: "%.1f / 30 s", elapsed)).monospacedDigit()
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                if capture != nil {
                    Button(ui("녹음 중지"), systemImage: "stop.fill") { microphone.stop() }
                        .disabled(elapsed == 0)
                    Text(elapsed == 0 ? ui("마이크 권한을 기다리고 있습니다.") : ui("녹음 중"))
                        .foregroundStyle(.red)
                } else {
                    Button(take == nil ? ui("녹음 시작") : ui("다시 녹음"), systemImage: "mic.fill") { record() }
                        .disabled(device == nil || playback != nil)
                    if let take {
                        Button(playback == nil ? ui("원음 듣기") : ui("듣기 중지")) {
                            if playback == nil { listen(take) } else { playback?.cancel() }
                        }.disabled(model.devices.preview == nil || model.virtualMic != nil)
                    }
                }
                Spacer()
                Button(ui("취소")) { dismiss() }.keyboardShortcut(.cancelAction)
                if let take {
                    Button(ui("WAV 저장 및 선택...")) { save(take) }
                        .disabled(playback != nil)
                }
            }
        }
        .padding(24).frame(width: 520)
        .onChange(of: device?.id) {
            guard capture != nil else { return }
            capture?.cancel()
            microphone.stop()
            error = RelayError.deviceChanged.message
        }
        .onChange(of: model.devices.preview) { playback?.cancel() }
        .onDisappear { capture?.cancel(); microphone.stop(); playback?.cancel() }
    }

    private func record() {
        guard let device else { return }
        error = nil
        elapsed = 0
        take = nil
        capture = Task {
            defer { microphone.stop(); capture = nil }
            do {
                guard await AVCaptureDevice.requestAccess(for: .audio) else {
                    throw RelayError("시스템 설정 > 개인정보 보호 및 보안 > 마이크에서 Speech Relay를 확인하세요.")
                }
                try Task.checkCancellation()
                let input = try microphone.start(device: device)
                take = try await ReferenceTake.capture(input) { elapsed = $0 }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func listen(_ take: ReferenceTake) {
        guard model.virtualMic == nil, let output = AudioDevices.scan().preview else { return }
        error = nil
        playback = Task {
            defer { playback = nil }
            do {
                let player = try Playback(device: output, rate: Double(inputRate))
                defer { player.stop() }
                for start in stride(from: 0, to: take.samples.count, by: blockSize) {
                    let samples = take.samples[start...].prefix(blockSize).map { Float($0) / 32768 }
                    try await player.enqueue(VoiceBlock(samples: samples, rate: Double(inputRate)))
                }
                try await player.drain()
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func save(_ take: ReferenceTake) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.nameFieldStringValue = "Speech Relay Voice.wav"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try take.write(to: url)
            useRecording(url)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
