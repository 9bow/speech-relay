import CoreAudio
import Testing
@testable import SpeechRelay

struct RouteTests {
    private let mic = AudioDevice(id: "mic", object: 1, name: "Headset", transport: kAudioDeviceTransportTypeUSB,
                                  hasInput: true, hasOutput: true)
    private let cable = AudioDevice(id: "cable", object: 2, name: "BlackHole 2ch",
                                    transport: kAudioDeviceTransportTypeVirtual, hasInput: true, hasOutput: true)
    private let sink = AudioDevice(id: "sink", object: 3, name: "Output only",
                                   transport: kAudioDeviceTransportTypeVirtual, hasInput: false, hasOutput: true)

    @Test func separatePhysicalAndLoopbackPaths() throws {
        let devices = AudioDevices(devices: [mic, cable, sink], defaultInput: 1, defaultOutput: 1, alertsOutput: 1)
        #expect(devices.preview == mic)
        #expect(devices.microphones == [mic])
        #expect(devices.cables == [cable])
        let route = try devices.route(microphone: "mic", cable: "cable")
        #expect(route.input == mic)
        #expect(route.output == cable)
        #expect(throws: RelayError.self) { try devices.route(microphone: "cable", cable: "cable") }
        #expect(throws: RelayError.self) { try devices.route(microphone: "mic", cable: "mic") }
        #expect(throws: RelayError.self) { try devices.route(microphone: "mic", cable: "sink") }
    }

    @Test func missingDevicesNeverFallBackToSpeakers() {
        let devices = AudioDevices(devices: [mic], defaultInput: 1, defaultOutput: 1, alertsOutput: 1)
        #expect(throws: RelayError.self) { try devices.route(microphone: "mic", cable: "cable") }
        #expect(throws: RelayError.self) { try devices.route(microphone: "unplugged", cable: "cable") }
    }

    @Test func voiceTestUsesLocalHardwareWithoutACable() throws {
        let local = AudioDevices(devices: [mic], defaultInput: 1, defaultOutput: 1, alertsOutput: 1)
        let route = try local.physicalRoute(microphone: "mic")
        #expect(route.input == mic)
        #expect(route.output == mic)
        let wired = AudioDevices(devices: [mic, cable], defaultInput: 1, defaultOutput: 2, alertsOutput: 1)
        #expect(throws: RelayError.self) { try wired.physicalRoute(microphone: "mic") }
        #expect(throws: RelayError.self) { try wired.physicalRoute(microphone: "cable") }
    }

    @Test func publishedInputCannotBecomeTheSourceOrAnotherCable() {
        for kind in [kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate] {
            let input = AudioDevice(id: "published", object: 4, name: "Speech Relay Mic", transport: kind,
                                    hasInput: true, hasOutput: false)
            let devices = AudioDevices(devices: [mic, input], defaultInput: 4, defaultOutput: 1, alertsOutput: 1)
            #expect(devices.microphones == [mic])
            #expect(devices.cables.isEmpty)
            #expect(throws: RelayError.self) { try devices.physicalRoute(microphone: input.id) }
        }
    }

    @Test func systemAudioMustStayOffTheCable() {
        for (output, alerts) in [(UInt32(1), UInt32(2)), (2, 1)] {
            let devices = AudioDevices(devices: [mic, cable], defaultInput: 1, defaultOutput: output, alertsOutput: alerts)
            #expect(throws: RelayError.self) { try devices.route(microphone: "mic", cable: "cable") }
            if output == cable.object { #expect(devices.preview == nil) }
        }
    }
}
