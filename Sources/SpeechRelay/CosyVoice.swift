import AVFoundation
import CryptoKit

struct CosyPack: Sendable {
    let root: URL
    var python: URL { root.appending(path: "env/bin/python") }
    var ready: Bool {
        FileManager.default.isExecutableFile(atPath: python.path) &&
        ["ready", "config.json", "tokenizer.json", "tokenizer_config.json", "model.safetensors",
         "speech.safetensors"].allSatisfy { FileManager.default.fileExists(atPath: root.appending(path: $0).path) }
    }

    private var script: URL {
        Bundle.main.url(forResource: "CosyVoice", withExtension: "py") ??
            URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appending(path: "Resources/CosyVoice.py")
    }

    private func makeProcess(_ executable: URL, _ arguments: [String]) -> Process {
        let job = Process()
        job.executableURL = executable
        job.currentDirectoryURL = root
        job.arguments = arguments
        job.standardError = FileHandle.nullDevice
        job.standardOutput = FileHandle.nullDevice
        job.standardInput = FileHandle.nullDevice
        job.environment = ["HOME": root.path, "PATH": "/usr/bin:/bin", "UV_NO_CONFIG": "1",
                           "UV_CACHE_DIR": root.appending(path: "cache").path,
                           "UV_PYTHON_INSTALL_DIR": root.appending(path: "python").path]
        return job
    }

    func worker() -> Process {
        makeProcess(python, ["-I", script.path, "serve"])
    }

    func install() async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let marker = root.appending(path: "ready")
        if fm.fileExists(atPath: marker.path) { try fm.removeItem(at: marker) }
        let tool = root.appending(path: "uv-aarch64-apple-darwin/uv")
        // Bootstrap a private arm64 runtime without relying on the GUI process's PATH.
        let archive = root.appending(path: "uv.tar.gz")
        defer { try? fm.removeItem(at: archive) }
        let url = URL(string: "https://github.com/astral-sh/uv/releases/download/0.9.18/uv-aarch64-apple-darwin.tar.gz")!
        let (data, _) = try await URLSession.shared.data(from: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == "dc3bee4abbb3bac267a3985a23ea7617d19d41ff381dbaf560ba415ad65af68f" else {
            throw RelayError("uv 다운로드 검증에 실패했습니다.")
        }
        try data.write(to: archive, options: .atomic)
        let pip = ["pip", "install", "--python", python.path, "--only-binary", ":all:"]
        let jobs = [
            makeProcess(URL(filePath: "/usr/bin/tar"), ["-xzf", archive.path, "uv-aarch64-apple-darwin/uv"]),
            makeProcess(tool, ["venv", "--allow-existing", "--python", "3.12", "--managed-python", "env"]),
            makeProcess(tool, pip + ["mlx==0.33.0", "mlx-lm==0.29.1", "transformers==4.57.3",
                                 "torch==2.9.1", "einops==0.8.1", "sounddevice", "librosa==0.11.0", "requests"]),
            // Both distributions write mlx_audio. Only install the Plus implementation.
            makeProcess(tool, pip + ["--no-deps", "mlx-audio-plus==0.1.8"]),
            makeProcess(python, ["-I", script.path, "install"])
        ]
        for (index, job) in jobs.enumerated() {
            try Task.checkCancellation()
            try job.run()
            await withTaskCancellationHandler {
                await Task.detached { job.waitUntilExit() }.value
            } onCancel: { if job.isRunning { job.terminate() } }
            try Task.checkCancellation()
            guard job.terminationStatus == 0 else {
                let stage = index == jobs.count - 1 ? "모델 다운로드 및 검증" : "실행 환경 설치"
                throw RelayError("CosyVoice \(stage)에 실패했습니다. 네트워크와 디스크 공간을 확인하세요.")
            }
        }
        try Data().write(to: marker, options: .atomic)
    }
}

struct CosyReference: Encodable {
    let audio: Data
    let rate: Double
    let transcript: String?

    static func recording(_ url: URL) throws -> Self {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let seconds = Double(file.length) / format.sampleRate
        guard (3...30).contains(seconds), format.channelCount <= 2, format.sampleRate <= 192_000,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192),
              let channels = buffer.floatChannelData else { throw RelayError.audioFormat }
        var samples = [Float]()
        samples.reserveCapacity(Int(file.length))
        // AVAudioFile can return a partial buffer even for uncompressed WAV.
        while samples.count < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else { throw RelayError.audioFormat }
            for i in 0..<Int(buffer.frameLength) {
                samples.append(format.channelCount == 1 ? channels[0][i] : (channels[0][i] + channels[1][i]) / 2)
            }
        }
        guard samples.allSatisfy(\.isFinite), samples.contains(where: { abs($0) > 0.002 }) else {
            throw RelayError.noSpeech
        }
        return Self(audio: samples.withUnsafeBytes { Data($0) }, rate: format.sampleRate, transcript: nil)
    }
}

@MainActor
final class CosyVoice: OutputVoice {
    static let personal = "cosyvoice3/personal"
    static func preset(_ speaker: PhononSpeaker) -> String { "cosyvoice3/" + speaker.rawValue }

    let identity: (name: String, id: String)
    private let pack: CosyPack
    private var presetVoice: PhononVoice?
    private let recording: URL?
    private var worker: Process?
    private let input = Pipe()
    private let output = Pipe()
    private var task: Task<Void, Never>?

    init(pack: CosyPack, id: String, phonon: URL?, recording: URL?) throws {
        guard pack.ready else { throw RelayError.cosy }
        self.pack = pack
        if id == Self.personal, let recording {
            self.recording = recording
            presetVoice = nil
            identity = ("CosyVoice 3", id)
        } else if let speaker = PhononSpeaker.allCases.first(where: { Self.preset($0) == id }), let phonon {
            self.recording = nil
            presetVoice = PhononVoice(pack: phonon, speaker: speaker)
            identity = ("CosyVoice 3 \(speaker.label)", id)
        } else { throw RelayError.cosy }
    }

    // Preparation can fail after warm-up, before an Interpreter owns the voice.
    deinit {
        if let worker, worker.isRunning { worker.terminate() }
    }

    private func reference() async throws -> CosyReference {
        if let recording {
            return try await Task.detached { try CosyReference.recording(recording) }.value
        }
        guard let presetVoice else { throw RelayError.cosy }
        defer { self.presetVoice = nil }
        let prompt = "Welcome to our meeting. Let's take a few minutes to review our plans for today."
        var audio = Data()
        for try await block in presetVoice.synthesize(prompt) {
            block.samples.withUnsafeBytes { audio.append(contentsOf: $0) }
        }
        return CosyReference(audio: audio, rate: 24_000, transcript: prompt)
    }

    func synthesize(_ text: String) -> AsyncThrowingStream<VoiceBlock, Error> {
        let (stream, sink) = AsyncThrowingStream.makeStream(of: VoiceBlock.self)
        let work = Task {
            do {
                var request = Data()
                if worker == nil {
                    request = try JSONEncoder().encode(await reference())
                    request.append(10)
                    try Task.checkCancellation()
                    let job = pack.worker()
                    job.standardInput = input
                    job.standardOutput = output
                    _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                    try job.run()
                    worker = job
                }
                request.append(try JSONEncoder().encode(text))
                request.append(10)
                guard let worker else { throw RelayError.cosy }
                let writer = input.fileHandleForWriting, reader = output.fileHandleForReading
                try await withTaskCancellationHandler {
                    try await Task.detached { [request] in
                        try writer.write(contentsOf: request)
                        try Self.receive(reader, sink: sink)
                    }.value
                } onCancel: { if worker.isRunning { worker.terminate() } }
                sink.finish()
            } catch {
                sink.finish(throwing: Task.isCancelled ? CancellationError() : RelayError.cosy)
            }
        }
        task = work
        sink.onTermination = { _ in work.cancel() }
        return stream
    }

    nonisolated static func receive(_ reader: FileHandle, sink: AsyncThrowingStream<VoiceBlock, Error>.Continuation) throws {
        func read(_ bytes: Int) throws -> Data {
            var data = Data()
            while data.count < bytes {
                guard let chunk = try reader.read(upToCount: bytes - data.count), !chunk.isEmpty else {
                    throw RelayError.cosy
                }
                data.append(chunk)
            }
            return data
        }
        let header = try read(4)
        var count = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard (1...24_000 * 600).contains(count) else { throw RelayError.cosy }
        while count > 0 {
            let size = min(count, 1920)
            let data = try read(size * 4)
            let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            guard samples.allSatisfy(\.isFinite) else { throw RelayError.cosy }
            sink.yield(VoiceBlock(samples: samples, rate: 24_000))
            count -= size
        }
    }

    func stop() {
        task?.cancel()
        presetVoice?.stop()
        if let worker, worker.isRunning { worker.terminate() }
    }
}
