import AVFoundation
import CoreAudio
import Testing
@testable import SpeechRelay

struct RouteTests {
    @Test @MainActor func microphonePermissionOnlyPromptsWhenUndecided() async throws {
        let model = SessionModel(defaults: MemoryDefaults())
        var requests = 0
        for status in [AVAuthorizationStatus.denied, .restricted] {
            do {
                try await model.authorizeMicrophone(status) { requests += 1; return true }
                Issue.record("Unavailable microphone was accepted")
            } catch is RelayError {}
        }
        try await model.authorizeMicrophone(.authorized) { requests += 1; return false }
        #expect(requests == 0)
        do {
            try await model.authorizeMicrophone(.notDetermined) { false }
            Issue.record("Declined permission was accepted")
        } catch is RelayError {}
        try await model.authorizeMicrophone(.notDetermined) {
            #expect(model.phase == .authorizing)
            requests += 1
            return true
        }
        #expect(requests == 1)
        #expect(model.phase == .preparing)
    }

    @Test @MainActor func stoppingWhileWaitingIgnoresLateAuthorization() async throws {
        let model = SessionModel(defaults: MemoryDefaults())
        let (events, signal) = AsyncStream.makeStream(of: Void.self)
        var reply: CheckedContinuation<Bool, Never>?
        let pending = Task {
            try await model.authorizeMicrophone(.notDetermined) {
                await withCheckedContinuation {
                    reply = $0
                    signal.yield()
                }
            }
        }
        for await _ in events { break }
        #expect(model.phase == .authorizing)
        pending.cancel()
        model.stop()
        reply?.resume(returning: true)
        do {
            try await pending.value
            Issue.record("Cancelled permission request resumed capture")
        } catch is CancellationError {}
        #expect(model.phase == .idle)
    }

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

    @Test func aHeadsetMayChangeFormatsButCannotBeReplacedByAnotherOutput() {
        let headset = AudioDevice(id: "headset", object: 8, name: "Headset", transport: kAudioDeviceTransportTypeBluetooth,
                                  hasInput: true, hasOutput: true)
        let stereo = AudioDevice(id: "headset", object: 8, name: "Headset Stereo", transport: kAudioDeviceTransportTypeBluetooth,
                                 hasInput: false, hasOutput: true)
        let current = AudioDevices(devices: [headset, mic], defaultInput: 8, defaultOutput: 8, alertsOutput: 8)
        #expect(current.supports(input: headset, output: stereo))
        #expect(current.supports(input: headset, output: headset))
        let changed = AudioDevices(devices: [headset, mic], defaultInput: 8, defaultOutput: 1, alertsOutput: 1)
        #expect(!changed.supports(input: headset, output: headset))
        let missingInput = AudioDevices(devices: [stereo], defaultInput: 0, defaultOutput: 8, alertsOutput: 8)
        #expect(!missingInput.supports(input: headset, output: headset))
        #expect(missingInput.supports(output: headset))
        let reused = AudioDevice(id: "replacement", object: 8, name: "Headset", transport: kAudioDeviceTransportTypeBluetooth,
                                 hasInput: true, hasOutput: true)
        let replacement = AudioDevices(devices: [reused], defaultInput: 8, defaultOutput: 8, alertsOutput: 8)
        #expect(!replacement.supports(output: headset))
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
            #expect(!devices.supports(input: mic, output: cable))
            if output == cable.object { #expect(devices.preview == nil) }
        }
    }
}
