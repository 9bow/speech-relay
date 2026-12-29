import AVFoundation
import Speech

// Ask Speech to finalize after a short pause. Only Speech's final results can be spoken.
struct PauseDetector {
    private var speech = 0
    private var silence = 0
    private var noiseLevel = 180.0

    mutating func observe(_ samples: [Int16]) -> Bool {
        guard !samples.isEmpty else { return false }
        let power = samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count)
        let level = power.squareRoot()
        // Follow the quietest recent blocks. Limit upward drift during sustained speech.
        let rise = exp(Double(samples.count) / Double(inputRate))
        noiseLevel = min(max(75, level), noiseLevel * rise, 650)
        if level > noiseLevel * 2 {
            speech += samples.count
            silence = 0
        } else {
            silence += samples.count
            if silence >= inputRate * 400 / 1000 {
                let shouldFlush = speech >= inputRate * 80 / 1000
                speech = 0
                silence = 0
                return shouldFlush
            }
        }
        return false
    }
}

@MainActor
final class AppleRecognizer: Recognizing {
    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let format: AVAudioFormat
    weak var recording: SessionRecording?

    init(language: Language) async throws {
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
        let feed = Task {
            do {
                var detector = PauseDetector()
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
                    if detector.observe(samples) { pause.yield(()) }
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
                report(Transcript(
                    text: String(result.text.characters),
                    startFrame: Int64((start * Double(inputRate)).rounded()),
                    endFrame: Int64((end * Double(inputRate)).rounded()),
                    isFinal: result.isFinal
                ))
            }
            try await feed.value
        } onCancel: {
            feed.cancel()
        }
    }
}
