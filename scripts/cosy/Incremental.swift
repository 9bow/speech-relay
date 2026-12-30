// Compiled inside the pinned CosyVoiceTTS module by the app build.
// Use one autoregressive pass for the complete sentence, including its KV cache.
extension CosyVoiceTTSModel {
    public func streamEnglishClone(
        _ text: String, profile: CosyVoiceVoiceProfile, instruction: String,
        emit: ([Float]) throws -> Void
    ) throws {
        guard let prompt = profile.promptFeat, profile.promptToken != nil else {
            throw CosyVoiceTTSError.invalidInput("Missing acoustic prompt")
        }
        let speaker = profile.speakerEmbedding.map { MLXArray($0).expandedDimensions(axis: 0) }
        let ids = tokenizeText(text, language: "english", instruction: instruction)
        let content = tokenizer.encode(text).count

        // 25 speech tokens/sec at 24 kHz. Retain three tokens for right context
        // and crossfade one token at each join. Never emit held samples twice.
        let stride = 960
        var sent = 0
        var tail = [Float]()
        var rendered = 0
        var next = 20
        func render(_ tokens: [Int32], final: Bool) throws {
            try Task.checkCancellation()
            let trim = max(0, tokens.count - 44)
            let window = MLXArray(Array(tokens.dropFirst(trim))).expandedDimensions(axis: 0)
            let mel = flow(tokens: window, spkEmbedding: speaker, promptToken: profile.promptToken,
                           promptFeat: prompt, nTimesteps: 4)
            let audio = hifigan(mel[0..., 0..., prompt.dim(2)...])
            let pcm = Self.cleanCloneOutput(audio.reshaped(-1).asArray(Float.self), sampleRate: 24_000)
            let end = final ? pcm.count : pcm.count - 3 * stride
            let offset = sent - trim * stride
            guard offset >= 0, end > offset, pcm.allSatisfy(\.isFinite) else {
                throw CosyVoiceTTSError.generationFailed("Invalid streaming audio")
            }
            var block = Array(pcm[offset..<end])
            for i in 0..<min(stride, tail.count, block.count) {
                let f = Float(i) / Float(stride)
                block[i] = tail[i] * (1 - f) + block[i] * f
            }
            if !final { tail = Array(pcm[end...]) }
            sent = trim * stride + end
            try emit(block)
        }

        let tokens = try llm.generate(textTokens: ids, contentTextLength: content,
                                      maxTokens: max(200, content * 10)) { partial in
            try Task.checkCancellation()
            if partial.count == next {
                try render(partial, final: false)
                rendered = partial.count
                next += next == 20 ? 16 : 20
            }
        }
        guard !tokens.isEmpty else { throw CosyVoiceTTSError.generationFailed("No speech tokens") }
        // At an exact chunk boundary the held tail already has final context.
        if tokens.count == rendered {
            try Task.checkCancellation()
            try emit(tail)
        } else {
            try render(tokens, final: true)
        }
    }
}

// Preserve the non-streaming entry point used for presets and other language pairs.
extension CosyVoiceLLM {
    public func generate(textTokens: [Int32], promptSpeechTokens: [Int32]? = nil,
                         contentTextLength: Int? = nil,
                         sampling: CosyVoiceSamplingConfig = CosyVoiceSamplingConfig(),
                         maxTokens: Int = 4096) -> [Int32] {
        generate(textTokens: textTokens, promptSpeechTokens: promptSpeechTokens,
                 contentTextLength: contentTextLength, sampling: sampling, maxTokens: maxTokens) { _ in }
    }
}
