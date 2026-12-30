import AVFoundation
import CoreAudio
import Testing
@testable import SpeechRelay

@Suite(.serialized)
@MainActor
struct VirtualMicrophoneTests {
    @Test func requiresExplicitPublicationBeforeSendingExamples() {
        let model = SessionModel(defaults: MemoryDefaults())
        #expect(model.virtualMic == nil)
        #expect(model.cableID.isEmpty)
        #expect(model.routeIssue != nil)
        model.start(.meetingExample)
        #expect(!model.active)
        #expect(model.message != nil)
        #expect(model.virtualMic == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RELAY_PUBLIC_MIC_TEST"] == "1"))
    func publishingAloneDoesNotDeliverAnExample() throws {
        let model = SessionModel(defaults: MemoryDefaults())
        model.enableMicrophone()
        defer { model.shutdown() }
        let mic = try #require(model.virtualMic)
        try #require(!mic.isInUse, "Close other microphone listeners before testing")
        model.start(.meetingExample)
        #expect(!model.active)
        #expect(model.message == RelayError.noReader.message)
        #expect(model.lines.isEmpty)
        #expect(model.latency == nil)
        #expect(model.lastReview == nil)
        try mic.verify()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RELAY_PUBLIC_MIC_TEST"] == "1"))
    func publishStopReopenAndRemove() async throws {
        let defaults = MemoryDefaults()
        let model = SessionModel(defaults: defaults)
        let before = AudioDevices.scan()
        model.enableMicrophone()
        defer { model.shutdown() }
        let mic = try #require(model.virtualMic, Comment(rawValue: model.message ?? "Missing microphone"))
        try mic.verify()
        let device = AudioHardwareDevice(id: mic.device)
        let publicName = try device.name
        #expect(publicName == "Speech Relay Mic")
        #expect(try !device.isHidden)
        #expect(try device.inputStreamConfiguration.map(\.mNumberChannels) == [1])
        #expect(try device.outputStreamConfiguration.isEmpty)
        if let feed = mic.feed {
            #expect(feed == before.driverFeed)
            #expect(try device.nominalSampleRate == 48_000)
            #expect(try device.canBeDefaultInputDevice)
            #expect(try AudioHardwareDevice(id: feed.object).isHidden)
            let playback = try Playback(device: feed, rate: 24_000, virtualMic: mic)
            defer { playback.stop() }
            #expect(!mic.isInUse, "Opening the hidden feed must not count as a listener")
            if let speaker = before.preview {
                #expect(throws: RelayError.self) { try Playback(device: speaker, rate: 24_000, virtualMic: mic) }
            }
        } else if before.defaultInput == 0 {
            #expect(try device.nominalSampleRate == 44_100)
            #expect(AudioDevices.scan().defaultInput == 0)
        }
        #expect(AudioDevices.scan().defaultOutput == before.defaultOutput)
        if mic.feed == nil {
            #expect(throws: RelayError.self) { try VirtualMicrophone.recover(defaults: defaults) }
        }
        try mic.verify()
        for mode in [SessionModel.Mode.example, .voiceTest] {
            model.start(mode)
            #expect(!model.active)
            #expect(model.message != nil)
        }
        model.stop()
        try mic.verify()
        model.disableMicrophone()
        #expect(model.virtualMic == nil)
        #expect(throws: RelayError.self) { try mic.verify() }
        try await Task.sleep(for: .milliseconds(350))
        #expect(AudioDevices.scan().devices.contains { $0.id == mic.uid } == (mic.feed != nil))
        model.enableMicrophone()
        let next = try #require(model.virtualMic)
        #expect(next.uid == mic.uid)
        model.shutdown()
        try await Task.sleep(for: .milliseconds(350))
        let after = AudioDevices.scan()
        #expect(after.devices.contains { $0.id == mic.uid } == (mic.feed != nil))
        #expect(after.defaultInput == before.defaultInput)
        #expect(after.defaultOutput == before.defaultOutput)
        #expect(after.alertsOutput == before.alertsOutput)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RELAY_PUBLIC_MIC_TEST"] == "1"))
    func externalRemovalStopsTheRouteAndCleansUpTheTap() async throws {
        let model = SessionModel(defaults: MemoryDefaults())
        model.enableMicrophone()
        defer { model.shutdown() }
        let mic = try #require(model.virtualMic)
        guard mic.feed == nil else { return } // Only the temporary aggregate can be removed.
        let uid = mic.uid
        try #require(AudioHardwareDestroyAggregateDevice(mic.device) == noErr)
        try await Task.sleep(for: .milliseconds(350))
        model.checkMicrophone()
        #expect(model.virtualMic == nil)
        #expect(!model.active)
        #expect(model.routeIssue != nil)
        #expect(model.message == RelayError.deviceChanged.message)
        // HAL can acknowledge destruction before the public tap list is refreshed.
        func tapIsListed() throws -> Bool {
            try AudioHardwareSystem.shared.taps.contains { tap in
                (try? tap.uid).map { uid.hasSuffix($0) } ?? false
            }
        }
        for _ in 0..<50 {
            if try !tapIsListed() { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try !tapIsListed())
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RELAY_PUBLIC_MIC_TEST"] == "1" &&
                   ProcessInfo.processInfo.environment["RELAY_INTEGRATION"] == "1"))
    func readerLossCancelsExampleWithoutSendingItOnReconnect() async throws {
        var connected = false
        let model = SessionModel(defaults: MemoryDefaults(), readerIsRunning: { _ in connected })
        model.enableMicrophone()
        defer { model.shutdown() }
        let mic = try #require(model.virtualMic)
        try #require(!mic.isInUse, "Close other microphone listeners before testing")
        model.start(.meetingExample)
        #expect(model.message == RelayError.noReader.message)
        connected = true
        model.checkMicrophone()
        #expect(!model.active)
        #expect(model.message == nil)

        // The receiver can go away while speech assets are loading, too.
        model.start(.meetingExample)
        try #require(model.active)
        connected = false
        model.checkMicrophone()
        #expect(!model.active)
        #expect(model.message == RelayError.noReader.message)
        connected = true
        model.checkMicrophone()
        #expect(model.message == nil)

        model.start(.meetingExample)
        for _ in 0..<200 where model.phase == .preparingExample { try await Task.sleep(for: .milliseconds(50)) }
        try #require(model.phase == .sendingExample)
        connected = false
        model.checkMicrophone()
        #expect(model.message == RelayError.noReader.message)
        #expect(!model.active)
        connected = true
        model.checkMicrophone()
        try await Task.sleep(for: .milliseconds(300))
        #expect(model.message == nil)
        #expect(!model.active)
        #expect(model.latency == nil)
        #expect(model.lines.isEmpty)
        try mic.verify()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RELAY_PUBLIC_MIC_TEST"] == "1" &&
                   ProcessInfo.processInfo.environment["RELAY_INTEGRATION"] == "1"))
    func translatedExampleKeepsThePublicMicUntilShutdown() async throws {
        // Exercise real playback without needing a separate authorized client on every test Mac.
        let model = SessionModel(defaults: MemoryDefaults(), phononPack: PhononPackTests.pack,
                                 readerIsRunning: { _ in true })
        let root = URL(filePath: "/tmp").appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            model.shutdown()
            try? FileManager.default.removeItem(at: root)
        }
        model.applySettings(voiceID: model.voiceID, recordingFolder: root)
        model.enableMicrophone()
        let mic = try #require(model.virtualMic)
        try #require(!mic.isInUse, "Close other microphone listeners before testing")
        model.start(.meetingExample)
        for _ in 0..<300 where model.active { try await Task.sleep(for: .milliseconds(100)) }
        #expect(!model.active)
        #expect(model.message == nil)
        try mic.verify()
        let page = try #require(model.lastReview)
        let entry = try loadRecord(1, in: page.deletingLastPathComponent())
        #expect(entry.example && entry.complete)
        if PhononPackTests.pack != nil {
            #expect(entry.voiceID == PhononSpeaker.zoey.id)
            #expect(entry.outputSampleRate == 24_000)
        }
        #expect(entry.outputFile != nil)
        #expect(entry.confirmationToQueueMS != nil)
        #expect(model.lines.contains { $0.translation?.lowercased().contains("meeting") == true })

        // Disconnect while the next phrase is still being recognized.
        guard mic.feed == nil else { return }
        model.start(.meetingExample)
        for _ in 0..<100 where model.phase == .preparingExample { try await Task.sleep(for: .milliseconds(50)) }
        try #require(model.phase == .sendingExample)
        try #require(AudioHardwareDestroyAggregateDevice(mic.device) == noErr)
        for _ in 0..<30 where model.active {
            try await Task.sleep(for: .milliseconds(50))
            model.refresh()
        }
        #expect(!model.active)
        #expect(model.virtualMic == nil)
        #expect(model.message == RelayError.deviceChanged.message)
        #expect(model.latency == nil)
    }
}
