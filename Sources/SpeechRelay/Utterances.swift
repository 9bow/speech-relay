import Foundation

// A final recognition result is stable text, but can still be part of a sentence.
@MainActor
final class Utterances {
    private let language: Language
    private let preview: (String) -> Void
    private let confirm: (Transcript) -> Void
    private var lastEnd: Int64 = -1
    private var pending: Transcript?
    private var draft = ""
    private var timer: Task<Void, Never>?

    init(language: Language, preview: @escaping (String) -> Void, confirm: @escaping (Transcript) -> Void) {
        self.language = language
        self.preview = preview
        self.confirm = confirm
    }

    func receive(_ result: Transcript) {
        guard !Task.isCancelled, result.endFrame > lastEnd else { return }
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pending, result.startFrame - pending.endFrame >= inputRate {
            flush()
        }
        if result.isFinal {
            lastEnd = result.endFrame
            draft = ""
            // The recognizer can finalize a period on its own after the last sentence.
            if !text.isEmpty && (pending != nil || text.contains { !$0.isPunctuation && !$0.isWhitespace }) {
                pending = Transcript(text: joined(text, start: result.startFrame),
                                     startFrame: pending?.startFrame ?? result.startFrame,
                                     endFrame: result.endFrame, isFinal: true)
            }
        } else {
            draft = text
        }
        guard let pending else { return preview(draft) }
        if language != .korean || Self.isComplete(pending.text) || (result.isFinal && result.endsClause) {
            flush()
            return
        }
        preview(joined(draft, start: result.startFrame))
        // An advancing draft means the speaker is still finishing the sentence.
        // Only release a stranded final after recognition updates go quiet.
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            if !Task.isCancelled { self?.flush() }
        }
    }

    private func joined(_ text: String, start: Int64) -> String {
        guard let pending else { return text }
        guard !text.isEmpty else { return pending.text }
        let suffix = text.trimmingCharacters(in: .punctuationCharacters)
        let attached = suffix.isEmpty || (start <= pending.endFrame
            && ["합니다", "했습니다", "입니다", "습니다"].contains(suffix))
        // Speech may have added a period to a dependent fragment.
        let stem = pending.text.hasSuffix(".") ? String(pending.text.dropLast()) : pending.text
        return stem + (attached ? "" : " ") + text
    }

    private static func isComplete(_ text: String) -> Bool {
        if text.hasSuffix(".") {
            let stem = text.dropLast()
            return !["을", "를", "하신", "하실", "하는", "있는", "하고", "하지", "다고", "라고",
                     "하면", "라면", "한 다음", "한 뒤", "할 수"]
                .contains(where: stem.hasSuffix)
        }
        if let last = text.last, "!?".contains(last) { return true }
        return hasKoreanEnding(text)
    }

    nonisolated static func hasKoreanEnding(_ value: String) -> Bool {
        let text = value.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        if ["네", "예", "아니요"].contains(text) { return true }
        return ["니다", "니까요", "나요", "신가요", "인가요", "습니까", "합니까", "세요", "어요", "아요",
                "해요", "예요", "에요", "네요", "군요", "죠", "까요", "게요"]
            .contains { text.hasSuffix($0) }
    }

    func flush() {
        guard let pending else { return }
        cancel()
        preview(draft)
        confirm(pending)
    }

    func cancel() {
        timer?.cancel()
        timer = nil
        pending = nil
    }
}
