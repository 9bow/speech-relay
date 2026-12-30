import Foundation
import Testing
@testable import SpeechRelay

@MainActor
struct PhononTests {
    private let pack = URL(filePath: "/tmp").appending(path: UUID().uuidString)

    @Test func defaultAndSavedVoicesAreLanguageSpecific() throws {
        let store = MemoryDefaults()
        let model = SessionModel(defaults: store, phononPack: pack)
        #expect(model.voiceID == PhononSpeaker.zoey.id)
        #expect(try model.outputVoice(identifier: model.voiceID).identity.id == PhononSpeaker.zoey.id)
        model.applySettings(voiceID: PhononSpeaker.easton.id, recordingFolder: nil)
        let reopened = SessionModel(defaults: store, phononPack: pack)
        #expect(reopened.voiceID == PhononSpeaker.easton.id)
        reopened.target = .korean
        #expect(reopened.voiceID.isEmpty)
        #expect(throws: RelayError.self) {
            try reopened.outputVoice(identifier: PhononSpeaker.easton.id)
        }
        reopened.target = .english
        reopened.applySettings(voiceID: "", recordingFolder: nil)
        #expect(SessionModel(defaults: store, phononPack: pack).voiceID.isEmpty)
        store.set(["en-US": "previously-chosen-apple-voice"], forKey: "voices")
        #expect(SessionModel(defaults: store, phononPack: pack).voiceID == "previously-chosen-apple-voice")
    }

    @Test func missingAssetsNeverSwitchVoicesOrDownload() async throws {
        let model = SessionModel(defaults: MemoryDefaults(), phononPack: nil)
        #expect(model.voiceID.isEmpty)
        #expect(throws: RelayError.self) {
            try model.outputVoice(identifier: PhononSpeaker.maeve.id)
        }
        let voice = PhononVoice(pack: pack, speaker: .maeve)
        await #expect(throws: RelayError.phonon) {
            try await voice.warmUp("Hello.")
        }
        #expect(!FileManager.default.fileExists(atPath: pack.path))
    }

    @Test func trimsOuterSilenceAndKeepsSoftOnsetsAndPauseEdges() {
        let quiet = [Float](repeating: 0.0001, count: 1920)
        var sound = quiet
        sound[0] = 0.001
        sound[30] = -0.1
        var audio = PhononFrames()
        #expect(audio.receive(quiet).isEmpty)
        #expect(audio.receive(quiet).isEmpty)
        #expect(audio.tail == nil)
        #expect(audio.receive(sound) == [Array(quiet.suffix(690)) + sound])
        #expect(audio.receive(quiet).isEmpty)
        #expect(audio.receive(quiet).isEmpty)
        #expect(audio.receive(sound) == [quiet, quiet, sound])
        #expect(audio.tail == nil)
        let breath = [Float](repeating: 0.004, count: 1920)
        #expect(audio.receive(quiet).isEmpty)
        #expect(audio.receive(quiet).isEmpty)
        #expect(audio.receive(breath).isEmpty)
        #expect(audio.receive(sound) == [quiet, breath, sound])
        #expect(audio.receive(quiet).isEmpty)
        #expect(audio.receive(quiet).isEmpty)
        #expect(audio.tail == quiet)
    }
}

@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["RELAY_PHONON_PACK"] != nil))
struct PhononPackTests {
    static var pack: URL? {
        ProcessInfo.processInfo.environment["RELAY_PHONON_PACK"].map { URL(filePath: $0) }
    }

    @Test(.timeLimit(.minutes(1)), arguments: PhononSpeaker.allCases)
    func streamsBundledSpeaker(_ speaker: PhononSpeaker) async throws {
        let model = SessionModel(defaults: MemoryDefaults(), phononPack: Self.pack)
        let voice = try model.outputVoice(identifier: speaker.id)
        defer { voice.stop() }
        #expect(voice.identity.id == speaker.id)
        #expect(try await voice.warmUp("Hello.") == 24_000)
        let start = ContinuousClock.now
        var samples = [Float]()
        var count = 0
        for try await block in voice.synthesize(Language.english.example) {
            if count == 0 { print(speaker.rawValue, "first buffer", start.duration(to: .now)) }
            #expect(block.rate == 24_000)
            #expect(!block.samples.isEmpty && block.samples.count <= 2640)
            samples += block.samples
            count += 1
        }
        #expect(count > 1)
        #expect(samples.count > 24_000)
        #expect(samples.allSatisfy { $0.isFinite && abs($0) <= 1 })
        #expect(samples.prefix(2400).contains { abs($0) > 0.01 })
        if ProcessInfo.processInfo.environment["RELAY_INTEGRATION"] == "1" {
            let decoder = try await AppleRecognizer(language: .english)
            let pcm = try Example.resample(samples, rate: 24_000)
            var heard = ""
            try await decoder.recognize(Example.stream(pcm)) { if $0.isFinal { heard += $0.text } }
            #expect(heard.lowercased().contains("hello") && heard.lowercased().contains("meeting"))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func stopDuringSpeechAndRestart() async throws {
        let voice = PhononVoice(pack: try #require(Self.pack), speaker: .zoey)
        defer { voice.stop() }
        var received = 0
        do {
            for try await _ in voice.synthesize(String(repeating: "Hello, everyone. ", count: 10)) {
                received += 1
                if received == 1 { voice.stop() }
            }
        } catch is CancellationError {}
        #expect(received == 1)
        #expect(try await voice.warmUp("Thank you.") == 24_000)
    }
}
