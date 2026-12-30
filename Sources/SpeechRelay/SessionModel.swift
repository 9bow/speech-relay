import AVFoundation
import Observation
import Translation

@MainActor @Observable
final class SessionModel {
    enum Mode { case example, voiceTest, meeting, meetingExample }
    enum Phase { case idle, authorizing, preparing, preparingExample, testing, preview, live, sendingExample, installing, saving }

    struct Line: Identifiable {
        let id = UUID()
        let original: String
        var translation: String?
    }

    var source = Language.korean
    var target = Language.english
    var microphoneID = ""
    var cableID = ""
    private(set) var virtualMic: VirtualMicrophone?
    private(set) var micInUse = false
    private(set) var devices = AudioDevices.scan()
    private(set) var phase = Phase.idle
    private(set) var lines: [Line] = []
    private(set) var draft = ""
    private(set) var latency: Int?
    private(set) var message: String?
    private(set) var installation: TranslationSession.Configuration?
    private(set) var needsPack = false
    private(set) var recordingFolder: URL?
    private(set) var savesAudio = false
    private(set) var savesText = false
    private(set) var lastReview: URL?
    private(set) var diagnostics = DiagnosticLog()
    let library: ModelLibrary
    private var modelChoices: [String: String]
    var models: ModelSettings { .load(from: modelChoices, source: source, target: target) }
    private let defaults: UserDefaults
    private let readerIsRunning: (VirtualMicrophone) -> Bool
    private let phononPack: URL?
    private(set) var voices: [String: String]
    private var voiceSpeeds: [String: Double]
    static let speedRange = 0.75...1.5
    var voiceSpeed: Double {
        guard let speed = voiceSpeeds[target.rawValue], Self.speedRange.contains(speed) else { return 1 }
        return speed
    }

    var supportsPhonon: Bool { target == .english && phononPack != nil }
    var voiceID: String { voices[target.rawValue] ?? "" }

    var cosyPack: CosyPack { CosyPack(root: library.root.appending(path: "CosyVoice3-MLX-v2")) }
    var hasPresets: Bool { phononPack != nil }
    var referenceKey: String { "cosyReference." + target.rawValue }
    var referenceURL: URL? { defaults.string(forKey: referenceKey).map { URL(filePath: $0) } }

    func outputVoice(identifier: String, reference: URL? = nil) throws -> any OutputVoice {
        if identifier.hasPrefix("cosyvoice3/") {
            return try CosyVoice(pack: cosyPack, id: identifier, phonon: phononPack, recording: reference ?? referenceURL, source: source, target: target)
        }
        if let speaker = PhononSpeaker.allCases.first(where: { $0.id == identifier }) {
            guard target == .english, let phononPack else { throw RelayError.phonon }
            return PhononVoice(pack: phononPack, speaker: speaker)
        }
        return try AppleVoice(target, identifier: identifier)
    }

    func applySettings(voiceID: String, recordingFolder: URL?, models: ModelSettings? = nil,
                       saveAudio: Bool = true, saveText: Bool = false, reference: URL? = nil,
                       speed: Double? = nil) {
        guard !active else { return }
        if let speed, Self.speedRange.contains(speed) {
            voiceSpeeds[target.rawValue] = speed
            defaults.set(voiceSpeeds, forKey: "voiceSpeeds")
        }
        if let models {
            models.store(in: &modelChoices, source: source, target: target)
            defaults.set(modelChoices, forKey: "modelChoices")
        }
        // An empty ID explicitly selects the system default even when Phonon is available.
        defaults.set(voiceID == CosyVoice.personal ? reference?.path : nil, forKey: referenceKey)
        voices[target.rawValue] = voiceID
        defaults.set(voices, forKey: "voices")
        self.recordingFolder = saveAudio || saveText ? recordingFolder : nil
        savesAudio = recordingFolder != nil && saveAudio
        savesText = recordingFolder != nil && saveText
        needsPack = false
        message = nil
        note(.settingsSaved)
    }

    func note(_ event: DiagnosticLog.Event, models selection: ModelSettings? = nil,
              milliseconds: Int? = nil, error: Error? = nil) {
        let selected = selection ?? models
        let output: DiagnosticLog.Entry.Output = virtualMic != nil
            ? (virtualMic?.feed != nil ? .driver : .aggregate) : (cableID.isEmpty ? .preview : .cable)
        diagnostics.append(.init(time: Date(), event: event, source: source.id, target: target.id,
            recognition: selected.recognition.rawValue, translation: selected.translation.rawValue,
            output: output, hasDefaultInput: devices.defaultInput != 0, hasReader: micInUse,
            milliseconds: milliseconds, errorCode: error.map { ($0 as NSError).code },
            failure: error.map(DiagnosticLog.Failure.init)))
    }

    func clearDiagnostics() { diagnostics = DiagnosticLog() }

    private let microphone = Microphone()
    private var interpreter: Interpreter?
    private var recording: SessionRecording?
    private(set) var saving: Task<URL?, Error>?
    private var task: Task<Void, Never>?
    private var activeRoute: (input: AudioDevice?, output: AudioDevice)?

    init(defaults: UserDefaults = .standard,
         phononPack: URL? = Bundle.main.url(forResource: "Phonon", withExtension: nil),
         library: ModelLibrary = ModelLibrary(),
         readerIsRunning: @escaping (VirtualMicrophone) -> Bool = { $0.isInUse }) {
        self.defaults = defaults
        self.library = library
        modelChoices = defaults.dictionary(forKey: "modelChoices") as? [String: String] ?? [:]
        self.phononPack = phononPack
        self.readerIsRunning = readerIsRunning
        voices = defaults.dictionary(forKey: "voices") as? [String: String] ?? [:]
        voiceSpeeds = defaults.dictionary(forKey: "voiceSpeeds") as? [String: Double] ?? [:]
        refresh()
    }

    func recoverMicrophone() {
        do { try VirtualMicrophone.recover(defaults: defaults) }
        catch { message = error.localizedDescription }
    }

    func enableMicrophone() {
        guard !active, virtualMic == nil, cableID.isEmpty else { return }
        do {
            virtualMic = try VirtualMicrophone(defaults: defaults)
            message = nil
            note(.microphoneEnabled)
            refresh()
        } catch {
            note(.failed, error: error)
            message = error.localizedDescription
        }
    }

    func disableMicrophone() {
        guard let virtualMic else { return }
        stop()
        do {
            try virtualMic.close()
            note(.microphoneDisabled)
            self.virtualMic = nil
            micInUse = false
            message = nil
        } catch {
            message = error.localizedDescription
        }
    }

    func shutdown() {
        stop()
        disableMicrophone()
    }

    func checkMicrophone() {
        guard let virtualMic else { return }
        do {
            try virtualMic.verify()
            let reading = readerIsRunning(virtualMic)
            if micInUse != reading {
                micInUse = reading
                note(reading ? .receiverConnected : .receiverDisconnected)
            }
            if micInUse && message == RelayError.noReader.message { message = nil }
            if !micInUse && (phase == .preparingExample || phase == .sendingExample) {
                note(.failed, error: RelayError.noReader)
                stop()
                message = RelayError.noReader.message
            }
        } catch {
            note(.routeChanged)
            disableMicrophone()
            message = RelayError.deviceChanged.message
        }
    }

    var active: Bool { phase != .idle }
    var routeIssue: String? {
        if cableID.isEmpty && virtualMic == nil { return ui("회의에 연결하려면 가상 마이크를 켜세요.") }
        do {
            _ = try meetingRoute(devices)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func meetingRoute(_ current: AudioDevices) throws -> (input: AudioDevice, output: AudioDevice) {
        if !cableID.isEmpty && virtualMic == nil {
            return try current.route(microphone: microphoneID, cable: cableID)
        }
        guard let virtualMic, cableID.isEmpty else { throw RelayError.deviceChanged }
        return try current.physicalRoute(microphone: microphoneID, feed: virtualMic.feed)
    }

    func refresh() {
        let updated = AudioDevices.scan()
        if updated != devices { devices = updated }
        if virtualMic != nil { checkMicrophone() }
        if let activeRoute, !updated.supports(input: activeRoute.input, output: activeRoute.output) {
            note(.routeChanged)
            stop()
            message = RelayError.deviceChanged.message
        }
        guard !active else { return }
        if !devices.microphones.contains(where: { $0.id == microphoneID }) {
            let preferred = devices.microphones.first { $0.object == devices.defaultInput }
            microphoneID = (preferred ?? devices.microphones.first)?.id ?? ""
        }
        if !devices.cables.contains(where: { $0.id == cableID }) {
            cableID = ""
        }
    }

    func clear() {
        lines = []
        draft = ""
        latency = nil
        message = nil
        needsPack = false
    }

    func authorizeMicrophone(_ status: AVAuthorizationStatus, request: () async -> Bool) async throws {
        switch status {
        case .authorized: return
        case .restricted: throw RelayError("이 Mac에서는 마이크 사용이 제한되어 있습니다.")
        case .notDetermined:
            phase = .authorizing
            let granted = await request()
            // Closing the session cannot dismiss a permission sheet owned by macOS.
            try Task.checkCancellation()
            if granted {
                phase = .preparing
                return
            }
        default: break
        }
        throw RelayError("시스템 설정 > 개인정보 보호 및 보안 > 마이크에서 Speech Relay를 확인하세요.")
    }

    func start(_ mode: Mode) {
        guard !active else { return }
        refresh()
        clear()
        let example = mode == .example || mode == .meetingExample
        let local = mode == .example || mode == .voiceTest
        guard !local || virtualMic == nil else {
            message = ui("이 Mac에서 미리 들으려면 먼저 가상 마이크를 끄세요.")
            return
        }
        guard mode != .meetingExample || virtualMic != nil else {
            message = ui("예문을 송출하려면 가상 마이크를 켜세요.")
            return
        }
        // Publishing the device doesn't mean a client has opened its input.
        guard mode != .meetingExample || micInUse else {
            note(.failed, error: RelayError.noReader)
            message = RelayError.noReader.message
            return
        }
        if mode == .meeting, let routeIssue {
            message = routeIssue
            return
        }
        if mode == .voiceTest && microphoneID.isEmpty {
            message = ui("마이크를 연결해 주세요.")
            return
        }
        let selection = models
        if let issue = selection.issue(source: source, target: target) {
            message = issue
            return
        }
        note(.starting)
        phase = mode == .meetingExample ? .preparingExample : .preparing
        task = Task { [self] in
            defer { if !Task.isCancelled { finish() } }
            do {
                try Task.checkCancellation()
                if !example {
                    try await authorizeMicrophone(AVCaptureDevice.authorizationStatus(for: .audio)) {
                        await AVCaptureDevice.requestAccess(for: .audio)
                    }
                }
                let translator = try await selection.makeTranslator(source: source, target: target, library: library)
                try Task.checkCancellation()
                note(.translatorReady)
                let recognizer = try await selection.makeRecognizer(source: source, library: library)
                try Task.checkCancellation()
                note(.recognizerReady)
                let voice = try outputVoice(identifier: voiceID)
                let rate = try await voice.warmUp(target.example)

                let input: AudioInput
                let output: AudioDevice
                if example {
                    let samples = try await Example.make(source)
                    try Task.checkCancellation()
                    if mode == .meetingExample {
                        guard let virtualMic else { throw RelayError.deviceChanged }
                        guard readerIsRunning(virtualMic) else { throw RelayError.noReader }
                    }
                    guard let speaker = virtualMic?.feed ?? AudioDevices.scan().preview else {
                        throw RelayError.deviceChanged
                    }
                    activeRoute = (nil, speaker)
                    output = speaker
                    input = Example.stream(samples)
                } else {
                    try Task.checkCancellation()
                    let current = AudioDevices.scan()
                    let route = try mode == .voiceTest
                        ? current.physicalRoute(microphone: microphoneID)
                        : meetingRoute(current)
                    activeRoute = (route.input, route.output)
                    output = route.output
                    // Start the headset's duplex mode before binding the playback engine.
                    input = try microphone.start(device: route.input)
                }
                let player = try Playback(device: output, rate: rate, virtualMic: virtualMic, speed: voiceSpeed)
                let relay = Interpreter(recognizer: recognizer, translator: translator, voice: voice,
                                        output: player)
                interpreter = relay
                if let recordingFolder {
                    recording = try SessionRecording(
                        parent: recordingFolder, source: source, target: target,
                        voice: voice.identity, example: example, models: selection,
                        saveAudio: savesAudio, saveText: savesText
                    )
                    recognizer.recording = recording
                }
                phase = switch mode {
                case .example: .preview
                case .voiceTest: .testing
                case .meeting: .live
                case .meetingExample: .sendingExample
                }
                note(.listening)
                try await relay.run(input, recording: recording) { [weak self] event in self?.receive(event) }
            } catch {
                guard !Task.isCancelled else { return }
                note(.failed, error: error)
                needsPack = error as? RelayError == .translationPack
                message = error.localizedDescription
            }
        }
    }

    // End local capture before playing the translation so it cannot feed back into recognition.
    func finishTestInput() {
        guard phase == .testing else { return }
        activeRoute?.input = nil
        microphone.stop()
        phase = .preview
    }

    func stop() {
        guard phase != .saving else { return }
        task?.cancel()
        installation = nil
        finish()
    }

    private func finish() {
        if active { note(.stopped) }
        microphone.stop()
        interpreter?.stop()
        interpreter = nil
        activeRoute = nil
        let pendingDraft = draft
        draft = ""
        task = nil
        guard let recording else {
            phase = .idle
            return
        }
        self.recording = nil
        phase = .saving
        let save = recording.finish(draft: pendingDraft)
        saving = save
        task = Task {
            do {
                if let page = try await save.value { lastReview = page }
            } catch {
                note(.saveFailed, error: error)
                message = ui("기록을 저장하지 못했습니다.") + " " + error.localizedDescription
            }
            phase = .idle
            saving = nil
            task = nil
        }
    }

    private func receive(_ event: RelayEvent) {
        switch event {
        case let .preview(text): draft = text
        case let .confirmed(text):
            finishTestInput()
            lines.append(Line(original: text))
            if lines.count > 50 { lines.removeFirst() }
        case let .translation(original, text):
            note(.translated)
            if let index = lines.firstIndex(where: { $0.original == original && $0.translation == nil }) {
                lines[index].translation = text
            }
        case let .synthesized(milliseconds):
            latency = milliseconds
            note(.queued, milliseconds: milliseconds)
        }
    }

    func installPack() {
        guard !active, !models.translation.isMLX else { return }
        message = nil
        phase = .installing
        note(.downloadStarted)
        installation = models.translation.configuration(source: source, target: target)
    }

    func packFinished(error: Error?) {
        guard phase == .installing else { return }
        installation = nil
        phase = .idle
        message = error?.localizedDescription
        needsPack = error != nil
        note(error == nil ? .downloadCompleted : .downloadFailed, error: error)
    }
}
