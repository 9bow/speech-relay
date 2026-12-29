import CoreMedia
import Foundation
import Speech
import Testing
@testable import SpeechRelay

@MainActor
struct KoreanClauseTests {
    @Test func koreanClausesNeedEnoughContextOnBothSides() {
        let sentence = "오늘 회의는 여기서 마치겠습니다."
        #expect(KoreanClauses.prefix(in: sentence + " 계획은 내일 공유하겠습니다.") == sentence)
        #expect(KoreanClauses.prefix(in: "회의가 끝났다. 이어서 결과를 공유한다.") == "회의가 끝났다.")
        let coordinated = "이번 회의에서는 매출 자료를 확인하고"
        #expect(KoreanClauses.prefix(in: coordinated + " 다음 안건을 논의하겠습니다") == coordinated)
        #expect(KoreanClauses.prefix(in: coordinated + " 다음") == nil)
        #expect(KoreanClauses.prefix(in: "확인하고 다시 연락드리겠습니다.") == nil)
        for tail in [" 싶지 않습니다", " 있습니다", " 계신 분", " 나서 결정합니다"] {
            #expect(KoreanClauses.prefix(in: coordinated + tail) == nil)
        }
        for text in [
            "검토를 끝낸 다음 회의에 참석하신 분들의 의견을",
            "저는 이번 주에 업무를 마쳐야 한다고 생각하고 있습니다",
            "이번 주까지 작업을 완료하지 못하면 일정을 조정할 수 있습니다",
            "팀장님이 오늘 발표를 취소했습니다 라고 말씀하셨습니다",
            "오늘 검토할 중요한 서류를 변호사하고 직원들에게 전달한 뒤에",
            "만약 이번 달에는 모든 자료를 취합하고 다음 단계를 시작하면",
            "발표를 마친 뒤에 참석하신 분들의 의견을 수집하고 다음 회의에서 논의하겠다고",
            "올해는 매출이 3.5 퍼센트 증가할 것으로 보입니다"
        ] {
            #expect(KoreanClauses.prefix(in: text) == nil)
        }
    }

    @Test func anUnfinishedPlanCanStillBecomeAQuotationOrChangeMood() {
        // A bare "먼저 ... 공유하고" translates as an instruction even when
        // the full sentence is a promise by the speaker.
        for text in [
            "먼저 가지고 있는 자료를 전부 공유하고 이어서 구체적인 개선 방안을 말씀드리겠습니다.",
            "저희는 먼저 제안해 주신 내용을 확인하고 다음 회의에서 다시 검토하겠다고 답변을 받았습니다.",
            "지난주에 담당자와 만나서 자세히 이야기했고 이번 계획에 동의했다고 말씀드린 적은 없습니다.",
            "이번 회의에서는 먼저 비용을 검토하고 다음 단계로 넘어가면 문제가 생길 수 있습니다.",
            "먼저 이번 분기에 새로 들어온 고객의 의견을 분석했고 다음 단계에서 처리하겠다고 전했습니다."
        ] {
            #expect(KoreanClauses.prefix(in: text) == nil)
        }
        let past = "먼저 이번 분기에 새로 들어온 고객의 의견을 분석했고"
        #expect(KoreanClauses.prefix(in: past + " 다음 단계에서는") == past)
        #expect(KoreanClauses.prefix(in: past + " 이제 예산을 검토하겠습니다.") == past)
    }

    private let phrase = "이번 회의에서는 매출 자료를 확인하고"
    private let rest = " 다음 안건을 논의하겠습니다"

    private func timedText(start: CMTime = .zero) -> AttributedString {
        var text = AttributedString(phrase)
        text.audioTimeRange = CMTimeRange(start: start, duration: CMTime(seconds: 3, preferredTimescale: 16000))
        text.append(AttributedString(rest))
        return text
    }

    @Test func finalCanTrimTheLeadingSilenceEvenAfterTheBufferRollsOver() throws {
        let clauses = KoreanClauses()
        let silence = [Int16](repeating: 0, count: inputRate * 20)
        let start = Int64(silence.count)
        #expect(!clauses.append(silence))
        #expect(clauses.samples.count <= inputRate * 16)
        let text = timedText(start: CMTime(seconds: 20, preferredTimescale: 16000))
        let audio = [Int16](repeating: 2000, count: 4 * inputRate)
        #expect(!clauses.append(audio, speechStart: start))
        let draft = Transcript(text: phrase + rest, endFrame: start + Int64(audio.count), isFinal: false)
        _ = clauses.receive(draft, timedText: text)
        #expect(clauses.append([12], speechStart: start))
        let final = Transcript(text: draft.text, startFrame: start, endFrame: draft.endFrame, isFinal: true)
        let line = try #require(clauses.receive(final, timedText: text))
        #expect(line.startFrame == start)
        #expect(line.endFrame == 23 * inputRate)
        #expect(clauses.restart())
        #expect(clauses.samples == Array(audio.suffix(inputRate)) + [12])
    }

    @Test func replaysOnlyUncommittedAudioAndKeepsAbsoluteFramePositions() throws {
        let clauses = KoreanClauses()
        let audio = (0..<(7 * inputRate + blockSize)).map { Int16(truncatingIfNeeded: $0) }
        let cut = 3 * inputRate
        let text = timedText()
        var captured = 0
        for pass in 0...1 {
            let start = Int64(pass * cut)
            let end = Int(start) + 4 * inputRate
            #expect(!clauses.append(Array(audio[captured..<end])))
            let draft = Transcript(text: phrase + rest, startFrame: start, endFrame: Int64(end), isFinal: false)
            #expect(clauses.receive(draft, timedText: text)?.isFinal == false)
            captured = end + blockSize
            #expect(clauses.append(Array(audio[end..<captured])))
            #expect(clauses.receive(draft, timedText: text) == nil)
            let final = Transcript(text: draft.text, startFrame: start, endFrame: Int64(end), isFinal: true)
            let line = try #require(clauses.receive(final, timedText: text))
            #expect(line.text == phrase && line.isFinal && line.endsClause)
            #expect(line.startFrame == start)
            #expect(line.endFrame == start + Int64(cut))
            #expect(clauses.receive(final, timedText: text) == nil)
            #expect(clauses.restart())
            #expect(clauses.offset == line.endFrame)
            #expect(clauses.samples == Array(audio[Int(line.endFrame)..<captured]))
        }
    }

    @Test func aBreathNeedsACompleteFinalBeforeItCanCommitAnything() {
        let audio = [Int16](repeating: 220, count: inputRate * 4)
        for ending in ["검토하고.", "검토한 다음.", "검토했습니다."] {
            let clauses = KoreanClauses()
            #expect(!clauses.append(audio))
            let draft = Transcript(text: "다음 달 계획을 검토", endFrame: 55000, isFinal: false)
            _ = clauses.receive(draft, timedText: AttributedString(draft.text))
            #expect(clauses.append([1, 2], briefPause: true))
            let final = Transcript(text: "다음 달 계획을 " + ending, endFrame: Int64(audio.count), isFinal: true)
            let line = clauses.receive(final, timedText: AttributedString(final.text))
            #expect(clauses.restart())
            if ending == "검토했습니다." {
                #expect(line?.text == final.text)
                #expect(clauses.samples == [1, 2])
            } else {
                #expect(line == nil)
                #expect(clauses.samples == audio + [1, 2])
            }
        }
    }

    @Test func missingTimingOrRevisedBoundaryRetriesWithFreshAudioOnly() {
        for replacement in [phrase + rest, phrase + " 싶지 않습니다."] {
            let clauses = KoreanClauses()
            let audio = [Int16](repeating: 250, count: inputRate * 4)
            let end = Int64(audio.count)
            #expect(!clauses.append(audio))
            let draft = Transcript(text: phrase + rest, endFrame: end, isFinal: false)
            _ = clauses.receive(draft, timedText: AttributedString(draft.text))
            #expect(clauses.append([8]))
            let final = Transcript(text: replacement, endFrame: end, isFinal: true)
            #expect(clauses.receive(final, timedText: AttributedString(replacement)) == nil)
            #expect(clauses.restart())
            #expect(clauses.offset == 0)
            #expect(clauses.samples == audio + [8])
            _ = clauses.receive(draft, timedText: AttributedString(draft.text))
            #expect(!clauses.append([9]))
        }
    }

    @Test func revisedStartKeepsAudioThatTheDraftInitiallySkipped() {
        let clauses = KoreanClauses()
        let audio = [Int16](repeating: 300, count: inputRate * 4)
        let end = Int64(audio.count)
        #expect(!clauses.append(audio))
        let draft = Transcript(text: phrase + rest, startFrame: 640, endFrame: end, isFinal: false)
        _ = clauses.receive(draft, timedText: timedText())
        #expect(clauses.append([9]))
        let final = Transcript(text: draft.text, startFrame: 0, endFrame: end, isFinal: true)
        #expect(clauses.receive(final, timedText: timedText()) == nil)
        #expect(clauses.restart())
        #expect(clauses.samples == audio + [9])
    }
}
