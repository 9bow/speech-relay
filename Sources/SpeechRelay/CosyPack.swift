import Foundation
import CryptoKit

struct CosyPack: Sendable {
    let root: URL
    private static let tts = "aufklarer/CosyVoice3-0.5B-MLX-8bit-full/resolve/b52fc1c3bf5f3b947d40c250639e5ebe347ece11"
    private static let cam = "aufklarer/CamPlusPlus-Speaker-CoreML/resolve/c3cbd83f0c1028cf753b3e3e67639854218206a1"
    private static let files: [(repo: String, path: String, bytes: Int, hash: String)] = [
        (tts, "config.json", 2346, "b1baa4f071e5f6f51eea602581ff3b887018d3565a3a30dda1a019368ecf43c9"),
        (tts, "flow.safetensors", 358312720, "14ed72f45c9b55e6de8df86d349ca5ef3d220648db452845795bf5184f39fca1"),
        (tts, "flow_noise.bin", 4800000, "3ebc526a5163d79f14b760e978e05e86dc83d9685f24a537a494cb1a5cf06c6f"),
        (tts, "hifigan.safetensors", 83086548, "840350956a8403245c738504a0da2a0c2047d5e705173930030013f28d4e3a1e"),
        (tts, "llm.safetensors", 671220880, "49b3b2ecc7bcff7d554a80012721a2283187477dd5371a140c1c1a89b13b1063"),
        (tts, "merges.txt", 1402109, "ac8ff86a72bee70828fbc1119bc4398c6f3a9a6e490d7b0dbe917be025478bd0"),
        (tts, "speech_tokenizer.safetensors", 484039728, "a3b9b816756469673efe84af9190f6cac4a8946cd7a113b76a35375daaea0e26"),
        (tts, "tokenizer_config.json", 1287, "482bd979881423375ca5414e4e0d94cd7c5349dbb17fffd46b4d36d71e62a1bc"),
        (tts, "vocab.json", 2776833, "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
        (cam, "CamPlusPlus.mlmodelc/analytics/coremldata.bin", 243, "078a62ad867e7b005f4a8a4b4326291b3b6cc88956550a219914d48209998592"),
        (cam, "CamPlusPlus.mlmodelc/coremldata.bin", 381, "8a92c38810ab12796c1c9c6ff49a47fc3c539dc73fd55f79ae6084c995695b1b"),
        (cam, "CamPlusPlus.mlmodelc/metadata.json", 2015, "fab69ba7f236533e3cbb1163f071d8655ef994a6c52ea0e15a17d622e79543a3"),
        (cam, "CamPlusPlus.mlmodelc/model.mil", 755748, "bae40fe39195bf878cc28e65eca8924d1a558aa892914fa14a3530b194ed228d"),
        (cam, "CamPlusPlus.mlmodelc/weights/weight.bin", 13932672, "c877516a45280e1f2d8834a905a65a9a45c4007ee3a7b2983b4ebe4586fa2ab2"),
    ]

    var ready: Bool {
        Self.files.allSatisfy {
            (try? root.appending(path: $0.path).resourceValues(forKeys: [.fileSizeKey]).fileSize) == $0.bytes
        }
    }

    private func valid(_ url: URL, hash: String) throws -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        var digest = SHA256()
        while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            digest.update(data: chunk)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined() == hash
    }

    func verify() throws {
        for file in Self.files {
            guard try valid(root.appending(path: file.path), hash: file.hash) else { throw RelayError.cosy }
        }
    }

    struct Progress: Sendable {
        let verified: Int
        let total: Int
        let file: String
    }

    func install(progress: @MainActor @Sendable (Progress) -> Void = { _ in }) async throws {
        let manager = FileManager.default
        for (index, file) in Self.files.enumerated() {
            try Task.checkCancellation()
            let target = root.appending(path: file.path)
            await progress(Progress(verified: index, total: Self.files.count, file: target.lastPathComponent))
            try Task.checkCancellation()
            if try valid(target, hash: file.hash) { continue }
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            let url = URL(string: "https://huggingface.co/\(file.repo)/\(file.path)")!
            let (temp, response) = try await URLSession.shared.download(from: url)
            defer { try? manager.removeItem(at: temp) }
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  try valid(temp, hash: file.hash) else { throw RelayError.invalidModel }
            if manager.fileExists(atPath: target.path) {
                _ = try manager.replaceItemAt(target, withItemAt: temp)
            } else {
                try manager.moveItem(at: temp, to: target)
            }
        }
    }
}
