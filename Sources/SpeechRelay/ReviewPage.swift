import Foundation

enum ReviewPage {
    @concurrent static func write(_ records: [SegmentRecord], in folder: URL, includesText: Bool) async throws -> URL {
        let first = records[0]
        let models = [first.recognitionModel.flatMap(RecognitionModel.init)?.title,
                      first.translationModel.flatMap(TranslationModel.init)?.title].compactMap { $0 }
        let links = includesText
            ? #"<p><a href="transcript.txt">원문 TXT</a> / <a href="translation.txt">번역문 TXT</a></p>"#
            : ""
        let url = folder.appending(path: "index.html")
        let html = """
        <!doctype html>
        <html lang="ko"><head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; media-src 'self' file:; style-src 'unsafe-inline'">
        <title>Speech Relay 녹음 기록</title>
        <style>
        :root { color-scheme: light dark; --ink: light-dark(#123333,#effaf9); --muted: light-dark(#546666,#b2c3c1);
          --paper: light-dark(#fff,#192321); --bg: light-dark(#f2f6f5,#101615); --accent: light-dark(#006d61,#59debd) }
        body { max-width: 970px; margin: 42px auto; padding: 0 20px; font: 15px/1.55 system-ui; background: var(--bg); color: var(--ink) }
        h1 { margin: 0; font-size: 28px } h2 { font-size: 14px; color: var(--accent); margin: 0 }
        section { margin-top: 22px; padding: 20px 24px; border-radius: 17px; background: var(--paper) }
        header { display: flex; justify-content: space-between; flex-wrap: wrap; gap: 8px; align-items: baseline }
        small,footer,header { color: var(--muted); font-size: 13px } b,a { color: var(--accent) }
        article { display: grid; grid-template-columns: repeat(2,minmax(0,1fr)); gap: 26px; margin-top: 16px }
        div { display: flex; flex-direction: column } p { flex: 1; margin: 6px 0 16px; white-space: pre-wrap; overflow-wrap: anywhere; font-size: 18px }
        audio { width: 100%; height: 40px } footer { margin-top: 24px }
        @media (max-width:650px) { article { grid-template-columns: 1fr } }
        </style></head><body>
        <h1>Speech Relay 녹음 기록</h1>
        <p>\(first.example ? "예문" : "마이크") / \(escape(first.source)) -&gt; \(escape(first.target)) / \(escape(first.voice)) / \(records.count)개 구간</p>
        <small>\(escape(models.joined(separator: " / ")))</small>
        \(links)
        \(records.map(row).joined(separator: "\n"))
        <footer>입력 시각은 세션 시작을 기준으로 합니다. 지연은 문장 확정부터 첫 음성 버퍼를 재생 대기열에 넣기까지입니다.
        출력은 앱이 재생을 확인한 구간입니다. 회의 앱의 처리 및 전송 시간은 포함하지 않습니다.</footer>
        </body></html>
        """
        try html.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static func row(_ record: SegmentRecord) -> String {
        let delay = record.confirmationToQueueMS.map { "확정 후 합성 \($0) ms" } ?? "합성 전"
        return """
        <section><header>
        <h2>구간 \(record.stem) &nbsp; \(time(record.startFrame)) - \(time(record.endFrame))</h2>
        <span>\(delay) / \(record.complete ? "재생 완료" : "미완료")</span>
        </header><article>
        <div><small>\(record.transcriptFinal ? "원음과 받아쓰기" : "원음과 미확정 받아쓰기")</small><p>\(record.original.isEmpty ? "인식된 내용 없음" : escape(record.original))</p>\(audio(record.inputFile, "원음"))</div>
        <div><small>출력 음성과 번역</small><p>\(escape(record.translation ?? "번역 없음"))</p>\(audio(record.outputFile, "출력 음성"))</div>
        </article></section>
        """
    }

    private static func audio(_ path: String?, _ label: String) -> String {
        guard let path else { return "<small>녹음된 \(label) 없음</small>" }
        return "<audio aria-label=\"\(label)\" controls preload=\"metadata\" src=\"\(path)\"></audio>"
    }

    private static func time(_ frame: Int64) -> String {
        let ms = Int(frame) * 1000 / inputRate
        return String(format: "%02d:%02d.%03d", ms / 60_000, ms / 1000 % 60, ms % 1000)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
