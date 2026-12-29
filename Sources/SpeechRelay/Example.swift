import AVFoundation
import Synchronization

enum Example {
    @MainActor static func make(_ language: Language) async throws -> [Int16] {
        let voice = try AppleVoice(language)
        defer { voice.stop() }
        var audio: [Float] = []
        var rate = 0.0
        for try await block in voice.synthesize(language.example) {
            rate = block.rate
            audio += block.samples
        }
        try Task.checkCancellation()
        return try resample(audio, rate: rate)
    }

    static func resample(_ samples: [Float], rate: Double) throws -> [Int16] {
        guard rate > 0, !samples.isEmpty,
              let source = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(inputRate),
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: target),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity:
                AVAudioFrameCount(Double(samples.count) * target.sampleRate / rate) + 512)
        else { throw RelayError.audioFormat }
        // Capture a reference so the converter callback never copies a noncopyable Atomic.
        final class InputState: Sendable {
            let supplied = Atomic(false)
        }
        let inputState = InputState()
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            if inputState.supplied.exchange(true, ordering: .relaxed) {
                state.pointee = .endOfStream
                return nil
            }
            guard let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)) else {
                state.pointee = .noDataNow
                return nil
            }
            input.frameLength = input.frameCapacity
            input.floatChannelData![0].update(from: samples, count: samples.count)
            state.pointee = .haveData
            return input
        }
        if let error { throw error }
        guard status != .error, output.frameLength > 0 else { throw RelayError.audioFormat }
        return Array(UnsafeBufferPointer(start: output.int16ChannelData![0], count: Int(output.frameLength)))
    }

    // Match the microphone cadence and finish with silence so endpointing is exercised.
    static func stream(_ samples: [Int16]) -> AudioInput {
        AudioInput { sink in
            let feeder = Task {
                let data = samples + [Int16](repeating: 0, count: inputRate)
                let start = ContinuousClock.now
                for offset in stride(from: 0, to: data.count, by: blockSize) {
                    let end = min(data.count, offset + blockSize)
                    try await Task.sleep(until: start + .seconds(Double(end) / Double(inputRate)),
                                         clock: .continuous)
                    sink.yield(Array(data[offset..<end]))
                }
                sink.finish()
            }
            sink.onTermination = { _ in feeder.cancel() }
        }
    }
}
