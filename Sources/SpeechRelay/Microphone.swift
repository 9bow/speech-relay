import AudioToolbox
import AVFoundation

@MainActor
final class Microphone {
    private var queue: AudioQueueRef?
    private var continuation: AudioInput.Continuation?

    func start(device: AudioDevice) throws -> AudioInput {
        guard device.isPhysical, device.hasInput else { throw RelayError.deviceChanged }
        let (stream, sink) = AudioInput.makeStream(bufferingPolicy: .bufferingOldest(32))
        continuation = sink
        var format = AudioStreamBasicDescription(
            mSampleRate: Double(inputRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
            mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
        )
        let callbacks = DispatchQueue(label: "SpeechRelay.capture", qos: .userInitiated)
        try check(AudioQueueNewInputWithDispatchQueue(&queue, &format, 0, callbacks) {
            @Sendable queue, buffer, _, _, _ in
            let info = buffer.pointee
            let data = info.mAudioData.assumingMemoryBound(to: Int16.self)
            let samples = Array(UnsafeBufferPointer(start: data, count: Int(info.mAudioDataByteSize) / 2))
            switch sink.yield(samples) {
            case .enqueued:
                if AudioQueueEnqueueBuffer(queue, buffer, 0, nil) != noErr {
                    sink.finish(throwing: RelayError.deviceChanged)
                }
            case .dropped: sink.finish(throwing: RelayError.overload)
            default: break
            }
        })
        guard let queue else { throw RelayError.deviceChanged }
        do {
            var uid = device.id as CFString
            let size = UInt32(MemoryLayout<CFString>.size)
            try withUnsafePointer(to: &uid) {
                try check(AudioQueueSetProperty(queue, kAudioQueueProperty_CurrentDevice, $0, size))
            }
            for _ in 0..<3 {
                var buffer: AudioQueueBufferRef?
                try check(AudioQueueAllocateBuffer(queue, UInt32(blockSize * 2), &buffer))
                guard let buffer else { throw RelayError.audioFormat }
                try check(AudioQueueEnqueueBuffer(queue, buffer, 0, nil))
            }
            try check(AudioQueueStart(queue, nil))
            return stream
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        continuation?.finish()
        continuation = nil
        if let queue {
            AudioQueueDispose(queue, true)
            self.queue = nil
        }
    }

    private func check(_ status: OSStatus) throws {
        guard status == noErr else { throw RelayError(ui("마이크를 열지 못했습니다. 오디오 오류") + " \(status)") }
    }
}
