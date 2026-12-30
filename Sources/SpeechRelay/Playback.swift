import AVFoundation

@MainActor
final class Playback: AudioOutput {
    // The first 17 tokens provide 680 ms at normal speed. If generation
    // is slower, allow up to two more chunks of deficit before starting.
    nonisolated static func cloneReserve(chunkTime: Duration, speed: Double) -> Duration {
        let deficit = chunkTime - .seconds(0.68 / speed)
        return min(.seconds(2), max(.milliseconds(220), deficit * 2))
    }

    private let engine: AVAudioEngine
    private let player = AVAudioPlayerNode()
    private let device: AudioDevice
    private let virtualMic: VirtualMicrophone?
    private let format: AVAudioFormat
    private let framesPerSecond: Double
    private var pending = 0
    private var generation = 0
    private var stopped = false

    init(device: AudioDevice, rate: Double, virtualMic: VirtualMicrophone? = nil,
         speed: Double = 1, engine: AVAudioEngine = AVAudioEngine()) throws {
        self.engine = engine
        self.device = device
        self.virtualMic = virtualMic
        try virtualMic?.verify()
        if let feed = virtualMic?.feed, device != feed { throw RelayError.deviceChanged }
        if device.id == AudioDevice.feedUID && virtualMic?.feed == nil { throw RelayError.deviceChanged }
        guard AudioDevices.scan().supports(output: device) else { throw RelayError.deviceChanged }
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
            throw RelayError.audioFormat
        }
        format = mono
        framesPerSecond = rate * speed
        let unit = engine.outputNode.auAudioUnit
        try unit.setDeviceID(device.object)
        guard unit.deviceID == device.object else { throw RelayError.deviceChanged }
        engine.attach(player)
        if speed == 1 {
            engine.connect(player, to: engine.mainMixerNode, format: mono)
        } else {
            let tempo = AVAudioUnitTimePitch()
            tempo.rate = Float(speed)
            engine.attach(tempo)
            engine.connect(player, to: tempo, format: mono)
            engine.connect(tempo, to: engine.mainMixerNode, format: mono)
        }
        try engine.start()
        guard unit.deviceID == device.object else {
            engine.stop()
            throw RelayError.deviceChanged
        }
    }

    func enqueue(_ block: VoiceBlock, played: Played? = nil) async throws {
        try Task.checkCancellation()
        // Let the next clone start synthesizing while the current sentence plays.
        let pendingLimit = Int(framesPerSecond * (block.cloneChunkTime != nil ? 4.5 : 0.45))
        while engine.isRunning && pending > pendingLimit {
            try await Task.sleep(for: .milliseconds(15))
        }
        guard !stopped else { throw RelayError.deviceChanged }
        try virtualMic?.verify()
        if !engine.isRunning {
            // A hardware rate or channel change stops AVAudioEngine even on the same route.
            // Leave the mixer-to-output format automatic so start() picks up the new format.
            guard AudioDevices.scan().supports(output: device) else { throw RelayError.deviceChanged }
            generation += 1
            pending = 0
            player.stop()
            try engine.outputNode.auAudioUnit.setDeviceID(device.object)
            try engine.start()
        }
        guard engine.isRunning, engine.outputNode.auAudioUnit.deviceID == device.object else {
            throw RelayError.deviceChanged
        }
        guard format.sampleRate == block.rate,
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block.samples.count)),
              let channel = pcm.floatChannelData?[0] else { throw RelayError.audioFormat }
        pcm.frameLength = pcm.frameCapacity
        channel.update(from: block.samples, count: block.samples.count)
        let count = block.samples.count
        pending += count
        player.scheduleBuffer(pcm, completionCallbackType: .dataPlayedBack) { @Sendable [weak self, generation] type in
            Task { @MainActor in
                guard let self, self.generation == generation else { return }
                self.pending -= count
                // stop() can also release scheduled buffers. Never count those as speech.
                if !self.stopped && self.engine.isRunning && type == .dataPlayedBack { played?() }
            }
        }
        if !player.isPlaying {
            // Allow a short reserve for jitter while synthesis continues independently.
            if let time = block.cloneChunkTime {
                try await Task.sleep(for: Self.cloneReserve(chunkTime: time, speed: framesPerSecond / block.rate))
                guard !stopped, engine.isRunning else { throw RelayError.deviceChanged }
            }
            player.play()
        }
    }

    func drain() async throws {
        while pending > 0 {
            guard engine.isRunning else { throw RelayError.deviceChanged }
            try await Task.sleep(for: .milliseconds(20))
        }
        // The driver reads one 512-frame period behind the feed. Keep the last block alive.
        if virtualMic?.feed != nil { try await Task.sleep(for: .milliseconds(30)) }
    }

    func stop() {
        stopped = true
        player.stop()
        engine.stop()
    }
}
