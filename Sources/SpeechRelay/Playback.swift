import AVFoundation

@MainActor
final class Playback: AudioOutput {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let device: AudioDevice
    private let virtualMic: VirtualMicrophone?
    private let format: AVAudioFormat
    private var pending = 0
    private var stopped = false

    init(device: AudioDevice, rate: Double, virtualMic: VirtualMicrophone? = nil) throws {
        self.device = device
        self.virtualMic = virtualMic
        try virtualMic?.verify()
        guard AudioDevices.scan().devices.contains(device) else { throw RelayError.deviceChanged }
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
            throw RelayError.audioFormat
        }
        format = mono
        let unit = engine.outputNode.auAudioUnit
        try unit.setDeviceID(device.object)
        guard unit.deviceID == device.object else { throw RelayError.deviceChanged }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: mono)
        try engine.start()
    }

    func enqueue(_ block: VoiceBlock, played: Played? = nil) async throws {
        try Task.checkCancellation()
        // Keep a small playout buffer, without queuing minutes of stale speech.
        while pending > Int(block.rate * 0.45) {
            guard engine.isRunning else { throw RelayError.deviceChanged }
            try await Task.sleep(for: .milliseconds(15))
        }
        guard engine.isRunning, engine.outputNode.auAudioUnit.deviceID == device.object else {
            throw RelayError.deviceChanged
        }
        try virtualMic?.verify()
        guard format.sampleRate == block.rate,
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block.samples.count)),
              let channel = pcm.floatChannelData?[0] else { throw RelayError.audioFormat }
        pcm.frameLength = pcm.frameCapacity
        channel.update(from: block.samples, count: block.samples.count)
        let count = block.samples.count
        pending += count
        player.scheduleBuffer(pcm, completionCallbackType: .dataPlayedBack) { @Sendable [weak self] type in
            Task { @MainActor in
                guard let self else { return }
                self.pending -= count
                // stop() can also release scheduled buffers. Never count those as speech.
                if !self.stopped && self.engine.isRunning && type == .dataPlayedBack { played?() }
            }
        }
        if !player.isPlaying { player.play() }
    }

    func drain() async throws {
        while pending > 0 {
            guard engine.isRunning else { throw RelayError.deviceChanged }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func stop() {
        stopped = true
        player.stop()
        engine.stop()
    }
}
