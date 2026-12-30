import AVFoundation
import CoreAudio

/// Use the installed microphone when present. Otherwise publish a muted process tap.
@MainActor
final class VirtualMicrophone {
    static let name = "Speech Relay Mic"
    private static let key = "virtualMicrophoneUUID"
    private static let tapName = "Speech Relay Translation"
    private static func deviceUID(_ uuid: UUID) -> String { "app.speechrelay.mic." + uuid.uuidString }

    private var registration: AVAudioEngine?
    private var process: AudioObjectID = 0
    private var uuid = UUID()
    private var tap: AudioObjectID = 0
    private(set) var device: AudioObjectID = 0
    let feed: AudioDevice?
    var uid: String { feed == nil ? Self.deviceUID(uuid) : AudioDevice.driverUID }

    init(defaults: UserDefaults) throws {
        let devices = AudioDevices.scan()
        if let input = devices.driverInput {
            guard let output = devices.driverFeed else {
                throw RelayError("Speech Relay Mic 드라이버 연결을 확인하고 Mac을 재시동하세요.")
            }
            feed = output
            device = input.object
            try verify()
            return
        }
        feed = nil
        guard devices.preview != nil else { throw RelayError.physicalOutput }
        // Initialize the process's audio client before asking the HAL for its process object.
        registration = AVAudioEngine()
        _ = registration?.outputNode
        guard let client = try AudioHardwareSystem.shared.process(for: getpid()) else {
            throw RelayError("이 앱의 오디오 출력을 찾지 못했습니다.")
        }
        process = client.id
        if let saved = Self.savedUUID(defaults) {
            uuid = saved
        } else {
            defaults.set(uuid.uuidString, forKey: Self.key)
        }

        let description = CATapDescription(monoMixdownOfProcesses: [process])
        description.uuid = uuid
        description.name = Self.tapName
        description.isPrivate = false
        description.isProcessRestoreEnabled = false
        description.muteBehavior = .muted
        try Self.check(AudioHardwareCreateProcessTap(description, &tap))
        do {
            let properties: [String: Any] = [
                kAudioAggregateDeviceNameKey: Self.name,
                kAudioAggregateDeviceUIDKey: uid,
                kAudioAggregateDeviceIsPrivateKey: 0,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: uuid.uuidString]]
            ]
            try Self.check(AudioHardwareCreateAggregateDevice(properties as CFDictionary, &device))
            try verify()
            // With no default input, Chromium may open an unprocessed track at 44.1 kHz.
            // AUHAL rejects a mismatch. Only change our newly created, idle aggregate.
            let input = AudioHardwareDevice(id: device)
            let rate = 44_100.0
            if (try? AudioHardwareSystem.shared.defaultInputDevice == nil) == true,
               let rates = try? input.availableNominalSampleRates,
               rates.contains(where: { $0.mMinimum <= rate && rate <= $0.mMaximum }),
               (try? input.nominalSampleRate) != rate, !isInUse {
                // If the rate is fixed, retain the working format for native clients.
                try? input.setNominalSampleRate(rate)
            }
        } catch {
            try close()
            throw error
        }
    }

    // The tap and the aggregate are public, so a different process can edit or remove them.
    func verify() throws {
        guard device != 0 else { throw RelayError.deviceChanged }
        if let feed {
            let input = AudioHardwareDevice(id: device)
            let output = AudioHardwareDevice(id: feed.object)
            guard try input.uid == uid, try input.name == Self.name, try input.isAlive,
                  try input.transportType == kAudioDeviceTransportTypeVirtual, try !input.isHidden,
                  try input.inputStreamConfiguration.map(\.mNumberChannels) == [1],
                  try input.outputStreamConfiguration.isEmpty, try input.canBeDefaultInputDevice,
                  try output.uid == AudioDevice.feedUID, try output.isAlive, try output.isHidden,
                  try output.transportType == kAudioDeviceTransportTypeVirtual,
                  try output.inputStreamConfiguration.isEmpty,
                  try output.outputStreamConfiguration.map(\.mNumberChannels) == [1],
                  try input.nominalSampleRate == 48_000, try output.nominalSampleRate == 48_000
            else { throw RelayError.deviceChanged }
            return
        }
        guard tap != 0 else { throw RelayError.deviceChanged }
        let input = AudioHardwareAggregateDevice(id: device)
        let audioTap = AudioHardwareTap(id: tap)
        let description = try audioTap.description
        let composition = try input.composition
        let sources = composition[kAudioAggregateDeviceTapListKey] as? [[String: Any]]
        guard try input.uid == uid, try input.isAlive,
              try input.inputStreamConfiguration.map(\.mNumberChannels) == [1],
              try input.outputStreamConfiguration.isEmpty,
              sources?.count == 1, sources?.first?[kAudioSubTapUIDKey] as? String == uuid.uuidString,
              try audioTap.uid == uuid.uuidString, description.processes == [process],
              !description.isExclusive, description.muteBehavior == .muted
        else { throw RelayError.deviceChanged }
    }

    var isInUse: Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr && value != 0
    }

    func close() throws {
        if feed != nil {
            // The installed device belongs to HAL. Disconnect only this session.
            device = 0
            return
        }
        // Stop the player first. Shut down the public input before removing the mute.
        if device != 0, (try? AudioHardwareDevice(id: device).uid) == uid {
            try Self.check(AudioHardwareDestroyAggregateDevice(device))
        }
        device = 0
        if tap != 0, (try? AudioHardwareTap(id: tap).uid) == uuid.uuidString {
            try Self.check(AudioHardwareDestroyProcessTap(tap))
        }
        tap = 0
    }

    // Public audio objects can outlive the app. Only reclaim our saved pair with no active owner.
    static func recover(defaults: UserDefaults) throws {
        guard let uuid = savedUUID(defaults) else { return }
        let hal = AudioHardwareSystem.shared
        let input = try hal.devices.first { (try? $0.uid) == deviceUID(uuid) }
        let source = try hal.taps.first { (try? $0.uid) == uuid.uuidString }
        if let source {
            guard try source.name == tapName, try source.description.processes.isEmpty else {
                throw RelayError("다른 앱 인스턴스에서 Speech Relay Mic을 사용 중입니다.")
            }
        }
        if let input {
            guard try input.name == name, try input.transportType == kAudioDeviceTransportTypeAggregate
            else { throw RelayError.deviceChanged }
            try check(AudioHardwareDestroyAggregateDevice(input.id))
        }
        if let source { try check(AudioHardwareDestroyProcessTap(source.id)) }
    }

    private static func savedUUID(_ defaults: UserDefaults) -> UUID? {
        defaults.string(forKey: key).flatMap(UUID.init(uuidString:))
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw RelayError(ui("가상 마이크를 구성하지 못했습니다. 오디오 오류") + " \(status)") }
    }
}
