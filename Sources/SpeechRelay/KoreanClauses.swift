import CoreMedia
import Foundation
import Speech

// A live draft can suggest a boundary. Only a final result with a word
// timestamp can commit it. Keep the rest of the audio for the next pass.
@MainActor
final class KoreanClauses {
    private(set) var samples = [Int16]()
    private(set) var offset: Int64 = 0
    private var baseFrame: Int64 = 0
    private var lastCheck: Int64 = 0
    private var draftStart: Int64?
    private var hasBoundary = false
    private var checkingEnding = false
    private var replayFrom: Int64?

    // Finish this pass before feeding the new block. The microphone keeps running.
    func append(_ block: [Int16], speechStart: Int64 = 0, briefPause: Bool = false) -> Bool {
        let position = baseFrame + Int64(samples.count)
        samples += block
        // Speech can date a draft from the start of a long silence and trim
        // it only on finalization. Keep a second of pre-roll for a quiet onset.
        if let draftStart, briefPause || hasBoundary,
           max(draftStart, speechStart - Int64(inputRate)) >= baseFrame,
           position - max(draftStart, speechStart) >= 3 * inputRate,
           position - lastCheck >= inputRate {
            // A rejected boundary needs fresh context before we check again.
            lastCheck = position
            checkingEnding = briefPause
            replayFrom = max(baseFrame, draftStart)
            return true
        }
        // Bound the lookback, including during silence. Older speech stays
        // with the live analyzer until it supplies a natural final.
        if samples.count > 16 * inputRate {
            let discard = samples.count - 12 * inputRate
            samples.removeFirst(discard)
            baseFrame += Int64(discard)
        }
        return false
    }

    func receive(_ result: Transcript, timedText: AttributedString) -> Transcript? {
        guard let replayFrom else {
            draftStart = result.isFinal ? nil : result.startFrame
            hasBoundary = !result.isFinal && Self.prefix(in: result.text) != nil
            return result
        }

        // If Speech revised the boundary or supplied no time, replay the
        // entire uncommitted phrase. Never send a guess to the translator.
        guard result.isFinal, draftStart != nil else { return nil }
        draftStart = nil
        if result.startFrame < replayFrom {
            self.replayFrom = max(baseFrame, result.startFrame)
            return nil
        }
        if checkingEnding, Utterances.hasKoreanEnding(result.text),
           result.endFrame > result.startFrame, result.endFrame <= lastCheck {
            self.replayFrom = result.endFrame
            return result
        }

        guard let prefix = Self.prefix(in: result.text),
              let boundary = timedText.characters.index(timedText.startIndex, offsetBy: prefix.count,
                                                         limitedBy: timedText.endIndex),
              let run = timedText.runs.first(where: { $0.range.upperBound == boundary }),
              let seconds = run.audioTimeRange?.end.seconds, seconds.isFinite else { return nil }
        let cut = offset + Int64((seconds * Double(inputRate)).rounded())
        guard cut > result.startFrame, cut < result.endFrame, cut <= lastCheck else { return nil }
        self.replayFrom = cut
        return Transcript(text: prefix, startFrame: result.startFrame, endFrame: cut,
                          isFinal: true, endsClause: true)
    }

    func restart() -> Bool {
        guard let replayFrom else { return false }
        samples.removeFirst(Int(replayFrom - baseFrame))
        offset = replayFrom
        baseFrame = replayFrom
        draftStart = nil
        self.replayFrom = nil
        return true
    }

    static func prefix(in text: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace)
        for i in words.indices.dropFirst().dropLast() {
            let next = words[i + 1]
            guard !["라고", "라는", "라며", "하고"].contains(where: next.hasPrefix) else { continue }
            let phrase = text[..<words[i].endIndex]
            if words[i].hasSuffix("다.") || words[i].hasSuffix("?") || words[i].hasSuffix("!")
                || Utterances.hasKoreanEnding(String(phrase)) { return String(phrase) }

            // Keep dependent clauses together. For a coordination, require
            // enough text on both sides to distinguish a new action.
            guard i >= 4, i + 2 < words.count, phrase.count >= 18,
                  !words[...i].contains("만약"), !words[...i].contains("만일") else { continue }
            let transition = ["이어서", "그다음", "다음으로", "이제", "마지막으로", "다음"].contains(next)
            let newSubject = ["각자", "각각"].contains(next)
            guard transition || newSubject || next.hasSuffix("은") || next.hasSuffix("는") else { continue }
            // A quotation or condition can change the meaning of both actions.
            guard !words[(i + 1)...].prefix(5).contains(where: {
                $0.hasSuffix("다고") || $0.hasSuffix("라고") || $0.hasSuffix("면")
            }) else { continue }
            let verb = words[i].trimmingCharacters(in: .punctuationCharacters)
            if ["했고", "됐고", "었고", "았고", "였고", "했으며", "됐으며"].contains(where: verb.hasSuffix) {
                return String(phrase)
            }
            // Without tense or a setting, an unfinished plan can sound like
            // an instruction. "하고" can also join nouns or precede an auxiliary.
            let setting = words[..<i].contains {
                $0.hasSuffix("에서는") || $0.hasSuffix("에는") || $0 == "오늘은" || $0 == "지금은"
            }
            guard newSubject || (transition && setting),
                  ["하고", "보고", "드리고"].contains(where: verb.hasSuffix),
                  words[..<i].suffix(3).contains(where: { $0.hasSuffix("을") || $0.hasSuffix("를") })
            else { continue }
            return String(phrase)
        }
        return nil
    }
}
