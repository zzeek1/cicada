import Foundation
import Testing
@testable import Cicada

@Suite struct CleanCopyTests {
    private func line(_ id: String, _ t: Double, _ src: String) -> TranscriptLine {
        TranscriptLine(id: id, t: t, speaker: "them", src: src, dst: nil, srcLang: "zh-CN", dstLang: "zh-CN")
    }

    private var lines: [TranscriptLine] {
        [line("a", 1, "嗯那个我们我们先看一下"), line("b", 4, "预算的事"), line("c", 9, "呃下周再定")]
    }

    @Test func chunksStayUnderBudget() {
        let r = CleanCopy.chunks(lines, budget: 12)
        #expect(r == [0..<1, 1..<3])
        #expect(CleanCopy.chunks(lines) == [0..<3])
        #expect(CleanCopy.chunks([]) == [])
    }

    @Test func parseMapsLineNumbers() {
        let raw = "```json\n{\"paragraphs\": [{\"from\": 1, \"text\": \"我们先看一下预算的事。\"}, {\"from\": 3, \"text\": \"下周再定。\"}]}\n```"
        let p = CleanCopy.parse(raw, 0..<3, lines: lines)
        #expect(p == [CleanParagraph(from: "a", t: 1, text: "我们先看一下预算的事。"), CleanParagraph(from: "c", t: 9, text: "下周再定。")])
    }

    @Test func parseKeepsOrderWhenNumbersAreOff() {
        let raw = "{\"paragraphs\": [{\"from\": 9, \"text\": \"一\"}, {\"from\": \"2\", \"text\": \"二\"}, {\"from\": 1, \"text\": \"三\"}]}"
        let p = CleanCopy.parse(raw, 1..<3, lines: lines)
        #expect(p?.map(\.from) == ["b", "c", "c"])
        #expect(CleanCopy.parse("not json", 0..<3, lines: lines) == nil)
        #expect(CleanCopy.parse("{\"paragraphs\": []}", 0..<3, lines: lines) == nil)
    }

    @Test func markdownGoesBeforeTheTranscript() {
        let s = Session(id: "s", title: "周会", startedAt: Date(timeIntervalSince1970: 0), endedAt: Date(timeIntervalSince1970: 60),
                        lines: lines, hasAudio: false, notes: nil, renamed: true)
        let c = CleanCopy(covered: 3, paragraphs: [CleanParagraph(from: "a", t: 1, text: "我们先看一下预算的事。")], madeAt: Date())
        let md = TranscriptExport.markdown(s, clean: CleanCopy.markdown(c, s))
        let clean = md.range(of: "## 顺稿")!, transcript = md.range(of: "## 文字记录")!
        #expect(clean.lowerBound < transcript.lowerBound)
        #expect(md.contains("我们先看一下预算的事。"))
        #expect(!TranscriptExport.markdown(s).contains("## 文字记录"))
    }

    @Test func savesAndLoads() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = CleanCopy(covered: 2, paragraphs: [CleanParagraph(from: "a", t: 1, text: "好")], madeAt: Date(timeIntervalSince1970: 100))
        try c.save(dir)
        #expect(CleanCopy.load(dir) == c)
    }
}
