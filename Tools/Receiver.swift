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
            ProgressView(value: min(peak, 1)).accessibilityLabel("최대 입력 크기")
            Text(status).frame(height: 70, alignment: .topLeading)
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
            status = "연결이 지연되고 있습니다. 요청 창이 없으면 시스템 설정 > 개인정보 보호 및 보안에서 이 앱의 시스템 오디오 녹음 권한을 확인하세요. 화면 녹화는 필요하지 않습니다."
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
                    status = level > 0.001 ? "신호를 수신했습니다." : "연결됐습니다. \(remaining)초 안에 Speech Relay에서 예문 송출을 누르세요."
                }
                try Task.checkCancellation()
                if peak <= 0.001 { status = "신호가 없습니다. 권한을 확인하고 예문 송출을 다시 시도하세요." }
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

private struct ReceiverError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

@concurrent
private func measure(update: @MainActor @Sendable (Float, Int) -> Void) async throws {
    let matches = try AudioHardwareSystem.shared.devices.filter {
        (try? $0.uid.hasPrefix("app.speechrelay.mic.")) == true &&
        (try? $0.name) == "Speech Relay Mic" &&
        (try? $0.transportType) == kAudioDeviceTransportTypeAggregate
    }
    guard matches.count == 1, let device = matches.first,
          try device.inputStreamConfiguration.map(\.mNumberChannels) == [1],
          try device.outputStreamConfiguration.isEmpty else {
        throw ReceiverError("Speech Relay Mic을 하나만 켠 다음 다시 시도하세요.")
    }
    let composition = try AudioHardwareAggregateDevice(id: device.id).composition
    let taps = composition[kAudioAggregateDeviceTapListKey] as? [[String: Any]]
    let hardware = composition[kAudioAggregateDeviceSubDeviceListKey] as? [Any]
    guard hardware?.isEmpty != false, taps?.count == 1,
          let uid = taps?.first?[kAudioSubTapUIDKey] as? String,
          try device.uid == "app.speechrelay.mic." + uid
    else { throw ReceiverError("가상 마이크의 구성이 변경되었습니다. 장치를 다시 켜세요.") }
    let peak = Atomic<UInt32>(0)
    var token: AudioDeviceIOProcID?
    let created = AudioDeviceCreateIOProcIDWithBlock(&token, device.id, nil) { @Sendable _, data, _, _, _ in
        let buffer = data.pointee.mBuffers
        guard let raw = buffer.mData else { return }
        let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
        let samples = UnsafeBufferPointer(start: raw.assumingMemoryBound(to: Float.self), count: count)
        let level = samples.reduce(Float.zero) { max($0, abs($1)) }
        peak.max(level.bitPattern, ordering: .relaxed)
    }
    guard created == noErr, let token else { throw ReceiverError("장치를 열 수 없습니다. 오디오 오류 \(created)") }
    defer { AudioDeviceDestroyIOProcID(device.id, token) }
    try Task.checkCancellation()
    let started = AudioDeviceStart(device.id, token)
    guard started == noErr else { throw ReceiverError("오디오 접근 권한을 확인하세요. 오디오 오류 \(started)") }
    defer { AudioDeviceStop(device.id, token) }
    for tick in 0..<100 {
        try Task.checkCancellation()
        await update(Float(bitPattern: peak.load(ordering: .relaxed)), 20 - tick / 5)
        try await Task.sleep(for: .milliseconds(200))
    }
}
