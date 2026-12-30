import CoreAudio
import SwiftUI
import Synchronization

// Run in a separate app so the check crosses a real Core Audio client boundary.
@main
struct Receiver: App {
    var body: some Scene {
        Window("Speech Relay Receiver", id: "receiver") { CheckView() }
            .windowResizability(.contentSize)
    }
}

private struct CheckView: View {
    @State private var measurement: Task<Void, Never>?
    @State private var connecting = false
    @State private var status = "Speech Relay Mic을 켠 뒤 수신을 시작하세요."
    @State private var peak: Float = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("가상 마이크 수신 시험", systemImage: "waveform").font(.title2.bold())
            Text("이 앱은 Speech Relay Mic만 엽니다. 입력 신호의 크기를 확인하고, 오디오를 저장하거나 재생하지 않습니다.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ProgressView(value: min(peak, 1)).accessibilityLabel("최대 입력 크기")
            Text(status).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 70, alignment: .topLeading)
            HStack {
                Spacer()
                Button(measurement == nil ? "수신 시작" : "수신 중지", action: toggle)
                    .keyboardShortcut(.defaultAction)
                    .disabled(measurement?.isCancelled == true)
            }
        }
        .frame(width: 410)
        .padding(24)
        .task(id: connecting) {
            guard connecting else { return }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, connecting, measurement?.isCancelled == false else { return }
            status = "Mac의 잠금을 풀고 이 앱의 시스템 오디오와 마이크 요청을 확인하세요. 시간 초과 시 한 번 다시 연결합니다. 화면 녹화는 필요하지 않습니다."
        }
        .onDisappear { measurement?.cancel() }
    }

    private func toggle() {
        if let measurement {
            measurement.cancel()
            status = connecting ? "연결을 취소했습니다. macOS의 응답을 기다리는 중입니다. 창을 닫아도 됩니다." : "수신을 중지했습니다."
            return
        }
        peak = 0
        connecting = true
        status = "가상 마이크에 연결 중입니다. 시스템 오디오 접근 요청이 표시되면 확인하세요."
        measurement = Task {
            defer {
                connecting = false
                measurement = nil
            }
            do {
                try Task.checkCancellation()
                try await measure { level, remaining in
                    guard !Task.isCancelled else { return }
                    connecting = false
                    peak = level
                    status = level > 0.001 ? "신호를 수신했습니다. \(remaining)초 후 측정을 마칩니다."
                        : "연결됐습니다. \(remaining)초 안에 Speech Relay에서 예문 송출을 누르세요."
                }
                try Task.checkCancellation()
                status = peak > 0.001 ? "신호를 수신했습니다. 측정을 마쳤습니다."
                    : "무음만 수신했습니다. 수신 시작을 누른 뒤 예문을 다시 송출하세요."
            } catch {
                guard !Task.isCancelled else {
                    status = "수신을 중지했습니다."
                    return
                }
                status = error.localizedDescription
            }
        }
    }
}

struct ReceiverError: LocalizedError {
    let errorDescription: String?
    let status: OSStatus?
    init(_ text: String) {
        errorDescription = text
        status = nil
    }
    init(status: OSStatus) {
        self.status = status
        errorDescription = status == MACH_RCV_TIMED_OUT
            ? "오디오 연결 시간이 초과되었습니다. 잠금을 풀고 시스템 오디오와 마이크 접근 요청을 확인한 뒤 수신을 다시 시작하세요."
            : "장치를 열 수 없습니다. 시스템 오디오와 마이크 권한을 확인하세요. 오디오 오류 \(status)"
    }
}

// A late permission response can leave a timed-out IOProc unusable. Reopen from scratch once.
func retryTimedOutOpen(_ open: () async throws -> Void) async throws {
    try Task.checkCancellation()
    do {
        try await open()
    } catch let error as ReceiverError where error.status == MACH_RCV_TIMED_OUT {
        try Task.checkCancellation()
        try await open()
    }
}

struct InputWindow {
    private var ticks = 0
    private var missed = 0
    var finished: Bool { ticks >= 100 }

    // At 5 polls per second, allow 2 seconds for callbacks and count 20 seconds of input.
    mutating func poll(received: Bool) throws -> Int? {
        guard received else {
            missed += 1
            guard missed < 10 else {
                throw ReceiverError("입력 데이터가 오지 않습니다. 가상 마이크와 시스템 오디오 권한을 확인하고 다시 연결하세요.")
            }
            return nil
        }
        missed = 0
        defer { ticks += 1 }
        return 20 - ticks / 5
    }
}

@concurrent
private func measure(update: @MainActor @Sendable (Float, Int) -> Void) async throws {
    try await retryTimedOutOpen { try await openInput(update: update) }
}

private func openInput(update: @MainActor @Sendable (Float, Int) -> Void) async throws {
    let matches = try AudioHardwareSystem.shared.devices.filter {
        guard (try? $0.name) == "Speech Relay Mic", let uid = try? $0.uid else { return false }
        return (uid.hasPrefix("app.speechrelay.mic.") && (try? $0.transportType) == kAudioDeviceTransportTypeAggregate)
            || (uid == "app.speechrelay.driver.input" && (try? $0.transportType) == kAudioDeviceTransportTypeVirtual)
    }
    guard matches.count == 1, let device = matches.first,
          try device.inputStreamConfiguration.map(\.mNumberChannels) == [1],
          try device.outputStreamConfiguration.isEmpty else {
        throw ReceiverError("Speech Relay Mic을 하나만 켠 다음 다시 시도하세요.")
    }
    if try device.transportType == kAudioDeviceTransportTypeAggregate {
        let composition = try AudioHardwareAggregateDevice(id: device.id).composition
        let taps = composition[kAudioAggregateDeviceTapListKey] as? [[String: Any]]
        let hardware = composition[kAudioAggregateDeviceSubDeviceListKey] as? [Any]
        guard hardware?.isEmpty != false, taps?.count == 1,
              let uid = taps?.first?[kAudioSubTapUIDKey] as? String,
              try device.uid == "app.speechrelay.mic." + uid
        else { throw ReceiverError("가상 마이크의 구성이 변경되었습니다. 장치를 다시 켜세요.") }
    } else {
        guard try device.uid == "app.speechrelay.driver.input", try device.nominalSampleRate == 48_000,
              try !device.isHidden, try device.canBeDefaultInputDevice
        else { throw ReceiverError("Speech Relay Mic 드라이버 연결을 확인하세요.") }
    }
    let peak = Atomic<UInt32>(0)
    let received = Atomic<Bool>(false)
    var token: AudioDeviceIOProcID?
    let created = AudioDeviceCreateIOProcIDWithBlock(&token, device.id, nil) { @Sendable _, data, _, _, _ in
        guard data.pointee.mNumberBuffers == 1 else { return }
        let buffer = data.pointee.mBuffers
        guard let raw = buffer.mData else { return }
        let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
        guard count > 0 else { return }
        let samples = UnsafeBufferPointer(start: raw.assumingMemoryBound(to: Float.self), count: count)
        let level = samples.reduce(Float.zero) { max($0, abs($1)) }
        peak.max(level.bitPattern, ordering: .relaxed)
        received.store(true, ordering: .releasing)
    }
    guard created == noErr, let token else { throw ReceiverError(status: created) }
    defer { AudioDeviceDestroyIOProcID(device.id, token) }
    try Task.checkCancellation()
    let started = AudioDeviceStart(device.id, token)
    guard started == noErr else { throw ReceiverError(status: started) }
    defer { AudioDeviceStop(device.id, token) }
    var window = InputWindow()
    while !window.finished {
        try await Task.sleep(for: .milliseconds(200))
        if let seconds = try window.poll(received: received.exchange(false, ordering: .acquiring)) {
            await update(Float(bitPattern: peak.load(ordering: .relaxed)), seconds)
        }
    }
}
