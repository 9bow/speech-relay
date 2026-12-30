import CoreAudio
import Foundation

struct AudioDevice: Identifiable, Equatable, Sendable {
    static let driverUID = "app.speechrelay.driver.input"
    static let feedUID = "app.speechrelay.driver.feed"

    let id: String
    let object: AudioDeviceID
    let name: String
    let transport: UInt32
    let hasInput: Bool
    let hasOutput: Bool

    var isPhysical: Bool {
        transport != kAudioDeviceTransportTypeVirtual &&
        transport != kAudioDeviceTransportTypeAggregate &&
        transport != kAudioDeviceTransportTypeAutoAggregate &&
        transport != kAudioDeviceTransportTypeUnknown
    }

    var isCable: Bool {
        transport == kAudioDeviceTransportTypeVirtual && hasInput && hasOutput &&
            id != Self.driverUID && id != Self.feedUID
    }
}

struct AudioDevices: Equatable, Sendable {
    let devices: [AudioDevice]
    let defaultInput: AudioDeviceID
    let defaultOutput: AudioDeviceID
    let alertsOutput: AudioDeviceID

    var microphones: [AudioDevice] { devices.filter { $0.isPhysical && $0.hasInput } }
    var cables: [AudioDevice] { devices.filter(\.isCable) }
    var driverInput: AudioDevice? { devices.first { $0.id == AudioDevice.driverUID } }
    var driverFeed: AudioDevice? {
        guard let mic = driverInput, mic.transport == kAudioDeviceTransportTypeVirtual,
              mic.hasInput, !mic.hasOutput else { return nil }
        return devices.first {
            $0.id == AudioDevice.feedUID && $0.object != mic.object && $0.transport == kAudioDeviceTransportTypeVirtual &&
            !$0.hasInput && $0.hasOutput && $0.object != defaultOutput && $0.object != alertsOutput
        }
    }
    var preview: AudioDevice? {
        devices.first { $0.object == defaultOutput && $0.isPhysical && $0.hasOutput }
    }

    // A headset can change its name or expose an extra stream when capture starts.
    func supports(input: AudioDevice? = nil, output: AudioDevice) -> Bool {
        if let input, !microphones.contains(where: { $0.object == input.object && $0.id == input.id }) {
            return false
        }
        if output.id == AudioDevice.feedUID { return driverFeed == output }
        if output.isCable {
            return output.object != defaultOutput && output.object != alertsOutput &&
                cables.contains { $0.object == output.object && $0.id == output.id }
        }
        return output.isPhysical && preview?.object == output.object && preview?.id == output.id
    }

    private func physicalMicrophone(_ id: String) throws -> AudioDevice {
        guard let input = microphones.first(where: { $0.id == id }) else {
            throw RelayError("마이크를 연결해 주세요.")
        }
        return input
    }

    func physicalRoute(microphone: String, feed: AudioDevice? = nil) throws -> (input: AudioDevice, output: AudioDevice) {
        let input = try physicalMicrophone(microphone)
        if let feed {
            guard feed == driverFeed else { throw RelayError.deviceChanged }
            return (input, feed)
        }
        guard let preview else { throw RelayError.physicalOutput }
        return (input, preview)
    }

    func route(microphone: String, cable: String) throws -> (input: AudioDevice, output: AudioDevice) {
        let input = try physicalMicrophone(microphone)
        guard let output = cables.first(where: { $0.id == cable }), input.object != output.object else {
            throw RelayError("선택한 가상 오디오 장치를 연결해 주세요.")
        }
        guard output.object != defaultOutput, output.object != alertsOutput else {
            throw RelayError("다른 소리가 전달될 수 있습니다. Mac의 사운드 출력과 알림음을 실제 스피커로 변경해 주세요.")
        }
        return (input, output)
    }

    static func scan() -> Self {
        let system = AudioHardwareSystem.shared
        var devices = (try? system.devices) ?? []
        // HAL deliberately omits the driver's private playback endpoint from the system list.
        if let feed = try? system.device(forUID: AudioDevice.feedUID),
           (try? feed.isHidden) == true, !devices.contains(where: { $0.id == feed.id }) {
            devices.append(feed)
        }
        let available = devices.compactMap { device -> AudioDevice? in
            guard (try? device.isAlive) == true else { return nil }
            let inputs = (try? device.inputStreamConfiguration) ?? []
            let outputs = (try? device.outputStreamConfiguration) ?? []
            return try? AudioDevice(id: device.uid, object: device.id, name: device.name,
                                    transport: device.transportType,
                                    hasInput: inputs.contains { $0.mNumberChannels > 0 },
                                    hasOutput: outputs.contains { $0.mNumberChannels > 0 })
        }
        return Self(devices: available, defaultInput: (try? system.defaultInputDevice?.id) ?? 0,
                    defaultOutput: (try? system.defaultOutputDevice?.id) ?? 0,
                    alertsOutput: (try? system.defaultSoundEffectsDevice?.id) ?? 0)
    }

    static func changes() -> AsyncStream<Void> {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let selectors = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
                         kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice]
        let properties = selectors.map {
            AudioObjectPropertyAddress(mSelector: $0, mScope: kAudioObjectPropertyScopeGlobal,
                                       mElement: kAudioObjectPropertyElementMain)
        }
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { sink in
            let notify: @Sendable @convention(block) (UInt32, UnsafePointer<AudioObjectPropertyAddress>) -> Void = {
                _, _ in sink.yield(())
            }
            for var address in properties {
                AudioObjectAddPropertyListenerBlock(system, &address, .main, notify)
            }
            sink.yield(())
            sink.onTermination = { _ in
                for var address in properties {
                    AudioObjectRemovePropertyListenerBlock(system, &address, .main, notify)
                }
            }
        }
    }
}
