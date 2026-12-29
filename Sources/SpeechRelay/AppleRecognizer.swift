import AVFoundation
import Speech

// Ask Speech to finalize after a short pause. Only Speech's final results can be spoken.
struct PauseDetector {
    private var speech = 0
    private var silence = 0
    private var noiseLevel = 180.0
    private var frames: Int64 = 0
    private var speechStart: Int64 = 0
    private let language: Language

    init(language: Language) { self.language = language }

    mutating func observe(_ samples: [Int16], endingFrame: Int64 = -1, finalFrame: Int64 = 0) -> Bool {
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
        if language == .korean {
            // Only trust a draft ending that covers the latest speech. During a long
            // turn take a shorter break, then request a final even without a break.
            let span = frames - max(speechStart, finalFrame)
            if span >= 8 * inputRate { quietFrames = 0 }
            else if span >= 6 * inputRate { quietFrames = inputRate / 5 }
            else if endingFrame < frames - Int64(silence) { quietFrames = inputRate }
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
    weak var recording: SessionRecording?

    init(language: Language) async throws {
        self.language = language
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: language.locale) else {
            throw RelayError("이 Mac에서 선택한 언어로 받아쓰기를 사용할 수 없습니다.")
        }
        let module = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
        try Task.checkCancellation()
        guard let format = await module.availableCompatibleAudioFormats.first(where: {
            $0.sampleRate == Double(inputRate) && $0.channelCount == 1 && $0.commonFormat == .pcmFormatInt16
        }) else { throw RelayError.audioFormat }
        self.format = format
        transcriber = module
        analyzer = SpeechAnalyzer(modules: [module])
        try await analyzer.prepareToAnalyze(in: format)
    }

    func recognize(_ input: AudioInput, report: @escaping @MainActor (Transcript) -> Void) async throws {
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
        var finalFrame: Int64 = 0
        let feed = Task {
            do {
                var detector = PauseDetector(language: language)
                for try await samples in input {
                    try Task.checkCancellation()
                    guard !samples.isEmpty else { continue }
                    let count = AVAudioFrameCount(samples.count)
                    guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
                          let channel = pcm.int16ChannelData?[0] else { throw RelayError.audioFormat }
                    pcm.frameLength = count
                    channel.update(from: samples, count: samples.count)
                    recording?.appendInput(samples)
                    if case .dropped = sink.yield(AnalyzerInput(buffer: pcm)) { throw RelayError.overload }
                    if detector.observe(samples, endingFrame: endingFrame, finalFrame: finalFrame) { pause.yield(()) }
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
                    startFrame: Int64((start * Double(inputRate)).rounded()),
                    endFrame: Int64((end * Double(inputRate)).rounded()),
                    isFinal: result.isFinal
                )
                if language == .korean {
                    if result.isFinal { finalFrame = transcript.endFrame }
                    endingFrame = !result.isFinal && Utterances.hasKoreanEnding(transcript.text)
                        ? transcript.endFrame : -1
                }
                report(transcript)
            }
            try await feed.value
        } onCancel: {
            feed.cancel()
        }
    }
}
