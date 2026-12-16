import Foundation
import Testing
@testable import Cicada

@Suite struct ActionItemsTests {
    private func line(_ id: String, _ t: Double, _ src: String, voice: Int? = nil) -> TranscriptLine {
        TranscriptLine(id: id, t: t, speaker: "them", src: src, dst: nil, srcLang: "zh-CN", dstLang: "zh-CN", voice: voice)
    }

    private var lines: [TranscriptLine] {
        [
            line("a", 12, "我们先和财务确认预算年度归属。", voice: 1),
            line("b", 45, "内部沟通一下能不能等额置换。", voice: 2),
            line("c", 90, "下周把大米库存和发货时间核实好。", voice: 2),
        ]
    }

    @Test func chunksStaySinglePassUntilLimit() {
        #expect(ActionList.chunks([]) == [])
        #expect(ActionList.chunks(lines, singlePassLimit: 100, budget: 20) == [0..<3])
        #expect(ActionList.chunks(lines, singlePassLimit: 25, budget: 20) == [0..<1, 1..<2, 2..<3])
        #expect(ActionList.chunks(lines, singlePassLimit: 25, budget: 35) == [0..<2, 2..<3])
    }

    @Test func parseExtractsFieldsAndNormalizesPlaceholders() {
        let raw = """
        ```json
        {
          "items": [
            {
              "task": "向财务确认跨年退款归属",
              "owner": "hunt",
              "due": "未提及",
              "detail": "避免2026年预算变成2027年消耗",
              "evidence": ["L3", "L1"]
            },
            {
              "task": "核实20万份库存",
              "owner": "说话人 2",
              "due": "下周拨款前",
              "detail": "无",
              "evidence": [2]
            },
            {
              "task": "   ",
              "owner": "null"
            }
          ]
        }
        ```
        """
        let parsed = ActionList.parse(raw, lines: lines)
        #expect(parsed?.count == 2)
        #expect(parsed?[0].task == "向财务确认跨年退款归属")
        #expect(parsed?[0].owner == "hunt")
        #expect(parsed?[0].due == nil)
        #expect(parsed?[0].detail == "避免2026年预算变成2027年消耗")
        #expect(parsed?[0].t == 12)
        #expect(parsed?[1].task == "核实20万份库存")
        #expect(parsed?[1].owner == "说话人 2")
        #expect(parsed?[1].due == "下周拨款前")
        #expect(parsed?[1].detail == nil)
        #expect(parsed?[1].t == 45)
        #expect(ActionList.parse("{\"items\": []}", lines: lines) == [])
        #expect(ActionList.parse("not json", lines: lines) == nil)
        #expect(ActionList.parse("{\"other\": []}", lines: lines) == nil)
    }

    @Test func resolvedSwapsSpeakerNamesIncludingDoubleDigits() {
        let list = ActionList(
            covered: 3,
            items: [
                ActionItem(id: "1", task: "请说话人10核对库存", owner: "说话人 10", detail: "与Speaker 1同步"),
                ActionItem(id: "2", task: "向说话人2反馈", owner: "说话人2", detail: nil),
            ],
            madeAt: Date(timeIntervalSince1970: 100)
        )
        let resolved = list.resolved(with: [1: "张三", 2: "李四", 10: "王十"])
        #expect(resolved.items[0].task == "请王十核对库存")
        #expect(resolved.items[0].owner == "王十")
        #expect(resolved.items[0].detail == "与张三同步")
        #expect(resolved.items[1].task == "向李四反馈")
        #expect(resolved.items[1].owner == "李四")
    }

    @Test func wecomAndMarkdownFormatting() {
        let session = Session(
            id: "s",
            title: "春节大米采购",
            startedAt: Date(timeIntervalSince1970: 0),
            endedAt: Date(timeIntervalSince1970: 60),
            lines: [
                line("1", 1, "我们先看一下这个项目的具体进展。", voice: 1),
                line("2", 2, "预算和费用归属还需要再核实。", voice: 1),
                line("3", 3, "今天下午把方案初稿先发出来。", voice: 1),
                line("4", 4, "另外库存数量也需要提前锁定。", voice: 1),
                line("5", 5, "我们下周把拨款流程先走起来。", voice: 1),
                line("6", 6, "好的我这边会联系品牌方确认。", voice: 2),
                line("7", 7, "二十万份大米库存我今天去问。", voice: 2),
                line("8", 8, "春节期间的发货截止时间也会核实。", voice: 2),
                line("9", 9, "偏远地区是否包邮我一并确认清楚。", voice: 2),
                line("10", 10, "等确认好了之后在群里同步大家。", voice: 2),
            ],
            hasAudio: false,
            notes: nil,
            renamed: true,
            voiceNames: ["2": "老王"]
        )
        let list = ActionList(
            covered: 10,
            items: [
                ActionItem(id: "1", task: "确认库存", owner: "说话人 2", due: "本周", detail: "20万份大米"),
                ActionItem(id: "2", task: "跟进财务", owner: nil, due: nil, detail: nil),
            ],
            madeAt: Date(timeIntervalSince1970: 100)
        )
        let wecom = ActionList.wecomText(list, session)
        #expect(wecom.contains("【春节大米采购 · 后续待办】"))
        #expect(wecom.contains("1. 确认库存（负责人：老王｜时间：本周）\n   说明：20万份大米"))
        #expect(wecom.contains("2. 跟进财务（负责人：待定）"))
        #expect(ActionList.wecomText(ActionList(covered: 0, items: [], madeAt: Date()), session) == "")

        let md = ActionList.markdown(list, session)
        #expect(md.hasPrefix("## 待办清单\n\n"))
        #expect(md.contains("- [ ] 确认库存（负责人：老王｜时间：本周）\n  - 说明：20万份大米\n"))
        #expect(md.contains("- [ ] 跟进财务（负责人：待定）\n"))
        #expect(ActionList.markdown(nil, session) == "")
        #expect(ActionList.markdown(ActionList(covered: 0, items: [], madeAt: Date()), session) == "")
    }

    @Test func savesLoadsAndDecodesMissingID() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let list = ActionList(
            covered: 3,
            items: [ActionItem(id: "fixed-id", task: "确认库存", owner: "hunt", due: "本周", detail: "20万份", t: 12)],
            madeAt: Date(timeIntervalSince1970: 100)
        )
        try list.save(dir)
        #expect(ActionList.load(dir) == list)

        let raw = "{\"covered\": 1, \"items\": [{\"task\": \"确认\"}], \"madeAt\": \"2026-12-16T09:00:00Z\"}"
        try Data(raw.utf8).write(to: ActionList.url(dir))
        let loaded = ActionList.load(dir)
        #expect(loaded?.items.count == 1)
        #expect(loaded?.items.first?.task == "确认")
        #expect(loaded?.items.first?.id.isEmpty == false)
    }
}
