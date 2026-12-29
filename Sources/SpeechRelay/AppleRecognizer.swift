import AVFoundation
import Speech

// Ask Speech to finalize after a short pause. Only Speech's final results can be spoken.
struct PauseDetector {
    private var speech = 0
    private var silence = 0
    private var noiseLevel = 180.0
    private var frames: Int64 = 0
    private(set) var speechStart: Int64 = 0
    private let language: Language
    private(set) var briefPause = false

    init(language: Language) { self.language = language }

    mutating func observe(_ samples: [Int16], endingFrame: Int64 = -1) -> Bool {
        briefPause = false
        guard !samples.isEmpty else { return false }
        let power = samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count)
        let level = power.squareRoot()
        // Follow the quietest recent blocks. Limit upward drift during sustained speech.
        let rise = exp(Double(samples.count) / Double(inputRate))
        noiseLevel = min(max(75, level), noiseLevel * rise, 650)
        if level > noiseLevel * 2 {
            if speech == 0 { speechStart = frames }
            speech += samples.count
            silence = 0
        } else {
            silence += samples.count
        }
        frames += Int64(samples.count)
        guard speech > 0 else { return false }
        var quietFrames = inputRate * 400 / 1000
        if language == .korean && endingFrame < frames - Int64(silence) {
            // The draft can lag behind the audio. Check once during a breath
            // without assuming that it ends the sentence.
            let threshold = inputRate * 320 / 1000
            briefPause = silence >= threshold && silence - samples.count < threshold
            quietFrames = inputRate
        }
        guard silence >= quietFrames else { return false }
        let shouldFlush = speech >= inputRate * 80 / 1000
        speech = 0
        silence = 0
        return shouldFlush
    }
}

@MainActor
final class AppleRecognizer: Recognizing {
    let language: Language
    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let format: AVAudioFormat
    private let locale: Locale
    private var detector: PauseDetector
    weak var recording: SessionRecording?

    init(language: Language) async throws {
        self.language = language
        detector = PauseDetector(language: language)
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: language.locale) else {
            throw RelayError("이 Mac에서 선택한 언어로 받아쓰기를 사용할 수 없습니다.")
        }
        let module = SpeechTranscriber(locale: locale, preset: language == .korean
            ? .timeIndexedProgressiveTranscription : .progressiveTranscription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
        try Task.checkCancellation()
        guard let format = await module.availableCompatibleAudioFormats.first(where: {
            $0.sampleRate == Double(inputRate) && $0.channelCount == 1 && $0.commonFormat == .pcmFormatInt16
        }) else { throw RelayError.audioFormat }
        self.format = format
        self.locale = locale
        transcriber = module
        analyzer = SpeechAnalyzer(modules: [module])
        try await analyzer.prepareToAnalyze(in: format)
    }

    private func audioInput(_ samples: [Int16]) throws -> AnalyzerInput {
        let count = AVAudioFrameCount(samples.count)
        guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
              let channel = pcm.int16ChannelData?[0] else { throw RelayError.audioFormat }
        pcm.frameLength = count
        channel.update(from: samples, count: samples.count)
        return AnalyzerInput(buffer: pcm)
    }

    func recognize(_ input: AudioInput, report: @escaping @MainActor (Transcript) -> Void) async throws {
        let clauses = language == .korean ? KoreanClauses() : nil
        var module = transcriber
        var engine = analyzer
        while true {
            try await analyze(input, module, engine, clauses: clauses, report: report)
            guard let clauses, clauses.restart() else { return }
            try Task.checkCancellation()
            module = SpeechTranscriber(locale: locale, preset: .timeIndexedProgressiveTranscription)
            engine = SpeechAnalyzer(modules: [module])
        }
    }

    private func analyze(_ input: AudioInput, _ transcriber: SpeechTranscriber, _ analyzer: SpeechAnalyzer,
                         clauses: KoreanClauses?, report: @escaping @MainActor (Transcript) -> Void) async throws {
        let offset = clauses?.offset ?? 0
        let (audio, sink) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .bufferingOldest(32))
        try await analyzer.start(inputSequence: audio)
        // Speech may need more input to finalize. Keep feeding audio while it works.
        let (pauses, pause) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let endpoints = Task {
            for await _ in pauses {
                // A failed early boundary can still be finalized by the recognizer.
                try? await analyzer.finalize(through: nil)
            }
        }
        var endingFrame: Int64 = -1
        let feed = Task {
            do {
                // Replayed samples were recorded and metered on their first pass.
                if let clauses, !clauses.samples.isEmpty {
                    sink.yield(try audioInput(clauses.samples))
                }
                for try await samples in input {
                    try Task.checkCancellation()
                    guard !samples.isEmpty else { continue }
                    recording?.appendInput(samples)
                    let quiet = detector.observe(samples, endingFrame: endingFrame)
                    if clauses?.append(samples, speechStart: detector.speechStart,
                                       briefPause: detector.briefPause) == true { break }
                    if case .dropped = sink.yield(try audioInput(samples)) { throw RelayError.overload }
                    if quiet { pause.yield(()) }
                }
                pause.finish()
                sink.finish()
                try Task.checkCancellation()
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            } catch {
                sink.finish()
                await analyzer.cancelAndFinishNow()
                throw error
            }
        }
        defer {
            pause.finish()
            endpoints.cancel()
            feed.cancel()
            sink.finish()
        }
        try await withTaskCancellationHandler {
            for try await result in transcriber.results {
                try Task.checkCancellation()
                let start = result.range.start.seconds
                let end = result.range.end.seconds
                guard start.isFinite, end.isFinite else { continue }
                let transcript = Transcript(
                    text: String(result.text.characters),
                    startFrame: offset + Int64((start * Double(inputRate)).rounded()),
                    endFrame: offset + Int64((end * Double(inputRate)).rounded()),
                    isFinal: result.isFinal
                )
                if let clauses {
                    endingFrame = !result.isFinal && Utterances.hasKoreanEnding(transcript.text)
                        ? transcript.endFrame : -1
                    if let line = clauses.receive(transcript, timedText: result.text) { report(line) }
                } else {
                    report(transcript)
                }
            }
            try await feed.value
        } onCancel: {
            feed.cancel()
        }
    }
}
