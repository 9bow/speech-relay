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
        #expect(throws: RelayError.self) { try VirtualMicrophone.recover(defaults: defaults) }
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
        #expect(!AudioDevices.scan().devices.contains { $0.id == mic.uid })
        model.enableMicrophone()
        let next = try #require(model.virtualMic)
        #expect(next.uid == mic.uid)
        model.shutdown()
        try await Task.sleep(for: .milliseconds(350))
        let after = AudioDevices.scan()
        #expect(!after.devices.contains { $0.id == mic.uid })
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
        let uid = mic.uid
        try #require(AudioHardwareDestroyAggregateDevice(mic.device) == noErr)
        try await Task.sleep(for: .milliseconds(350))
        model.checkMicrophone()
        #expect(model.virtualMic == nil)
        #expect(!model.active)
        #expect(model.routeIssue != nil)
        #expect(model.message == RelayError.deviceChanged.message)
        let taps = try AudioHardwareSystem.shared.taps
        #expect(!taps.contains { tap in (try? tap.uid).map { uid.hasSuffix($0) } ?? false })
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RELAY_PUBLIC_MIC_TEST"] == "1" &&
                   ProcessInfo.processInfo.environment["RELAY_INTEGRATION"] == "1"))
    func translatedExampleKeepsThePublicMicUntilShutdown() async throws {
        let model = SessionModel(defaults: MemoryDefaults())
        let root = URL(filePath: "/tmp").appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            model.shutdown()
            try? FileManager.default.removeItem(at: root)
        }
        model.applySettings(voiceID: "", recordingFolder: root)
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
        #expect(entry.outputFile != nil)
        #expect(entry.confirmationToQueueMS != nil)
        #expect(model.lines.contains { $0.translation?.lowercased().contains("meeting") == true })

        // Disconnect while the next phrase is still being recognized.
        model.start(.meetingExample)
        for _ in 0..<100 where model.phase == .preparing { try await Task.sleep(for: .milliseconds(50)) }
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
