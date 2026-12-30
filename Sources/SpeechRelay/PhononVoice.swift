import FluidAudio
import Foundation

enum PhononSpeaker: String, CaseIterable {
    case zoey = "en_us_Zoey"
    case easton = "en_us_Easton"
    case maeve = "en_gb_Maeve"

    var id: String { "phonon-31m-en/\(rawValue)" }
    var label: String {
        switch self {
        case .zoey: ui("Zoey (미국)")
        case .easton: ui("Easton (미국)")
        case .maeve: ui("Maeve (영국)")
        }
    }
}

// Phonon emits 80 ms frames at 24 kHz. Keep 30 ms of pre-roll for soft onsets.
struct PhononFrames {
    private var lead: [Float]? = []
    private var pause: [[Float]] = []

    mutating func receive(_ samples: [Float]) -> [[Float]] {
        guard !samples.isEmpty else { return [] }
        if let lead {
            let preRoll = 720
            guard let start = samples.firstIndex(where: { abs($0) >= 0.002 }) else {
                self.lead = Array(samples.suffix(preRoll))
                return []
            }
            self.lead = nil
            return [Array((lead + samples).dropFirst(max(0, lead.count + start - preRoll)))]
        }
        // Long generated gaps can trigger a receiver's end-of-speech detector.
        // Retain both edges of a pause, and one frame at the end of the utterance.
        if !samples.contains(where: { abs($0) >= 0.006 }) {
            if pause.count == 2 { pause.removeLast() }
            pause.append(samples)
            return []
        }
        defer { pause = [] }
        return pause + [samples]
    }

    var tail: [Float]? { pause.first }
    var hasSpeech: Bool { lead == nil }
}

@MainActor
final class PhononVoice: OutputVoice {
    private let pack: URL
    private let speaker: PhononSpeaker
    private let manager: PocketTtsSmallManager
    private var task: Task<Void, Never>?

    var identity: (name: String, id: String) { ("Phonon \(speaker.label)", speaker.id) }

    init(pack: URL, speaker: PhononSpeaker) {
        self.pack = pack
        self.speaker = speaker
        // The library's info logs include the text being synthesized.
        AppLogger.minimumLevel = .fault
        AppLogger.mirrorsToConsole = false
        // The ANE path can raise an uncaught E5RT exception on M1.
        manager = PocketTtsSmallManager(model: .phonon31m, computeUnits: .cpuOnly)
    }

    func synthesize(_ text: String) -> AsyncThrowingStream<VoiceBlock, Error> {
        stop()
        let (stream, sink) = AsyncThrowingStream.makeStream(of: VoiceBlock.self)
        let work = Task { [manager, pack, speaker] in
            do {
                try Task.checkCancellation()
                if await !manager.isInitialized {
                    // load(from:) never requests a download, even for an incomplete bundle.
                    try await manager.load(from: pack)
                }
                try Task.checkCancellation()
                let frames = try await manager.synthesizeStreaming(
                    text: text, voice: speaker.rawValue, temperature: 0
                )
                var audio = PhononFrames()
                for try await frame in frames {
                    try Task.checkCancellation()
                    guard frame.samples.allSatisfy(\.isFinite) else { throw RelayError.phonon }
                    for samples in audio.receive(frame.samples) {
                        sink.yield(VoiceBlock(samples: samples, rate: 24_000))
                    }
                }
                try Task.checkCancellation()
                guard audio.hasSpeech else { throw RelayError.phonon }
                if let tail = audio.tail { sink.yield(VoiceBlock(samples: tail, rate: 24_000)) }
                sink.finish()
            } catch {
                sink.finish(throwing: Task.isCancelled ? CancellationError() : RelayError.phonon)
            }
        }
        task = work
        sink.onTermination = { _ in work.cancel() }
        return stream
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
