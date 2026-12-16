import Foundation

struct ActionItem: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var task: String
    var owner: String?
    var due: String?
    var detail: String?
    var t: Double?

    init(id: String = UUID().uuidString, task: String, owner: String? = nil, due: String? = nil, detail: String? = nil, t: Double? = nil) {
        self.id = id
        self.task = task
        self.owner = owner
        self.due = due
        self.detail = detail
        self.t = t
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        task = try c.decode(String.self, forKey: .task)
        owner = try c.decodeIfPresent(String.self, forKey: .owner)
        due = try c.decodeIfPresent(String.self, forKey: .due)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        t = try c.decodeIfPresent(Double.self, forKey: .t)
    }

    private enum CodingKeys: String, CodingKey {
        case id, task, owner, due, detail, t
    }
}

struct ActionList: Codable, Equatable, Sendable {
    var covered: Int
    var items: [ActionItem]
    var madeAt: Date

    static let fileName = "actions.json"
    static let singlePassLimit = 24000
    static let chunkBudget = 18000

    static func url(_ folder: URL) -> URL { folder.appendingPathComponent(fileName) }

    static func load(_ folder: URL) -> ActionList? {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url(folder)) else { return nil }
        return try? d.decode(ActionList.self, from: data)
    }

    func save(_ folder: URL) throws {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try e.encode(self).write(to: Self.url(folder), options: .atomic)
    }

    func resolved(with names: [Int: String]) -> ActionList {
        guard !names.isEmpty else { return self }
        func swap(_ text: String) -> String {
            guard text.contains("说话人") || text.contains("Speaker") else { return text }
            var out = text
            for (n, name) in names.sorted(by: { $0.key > $1.key }) {
                for form in ["说话人 \(n)", "说话人\(n)", "Speaker \(n)"] {
                    out = out.replacingOccurrences(of: form, with: name)
                }
            }
            return out
        }
        var copy = self
        copy.items = items.map { item in
            var next = item
            next.task = swap(item.task)
            next.owner = item.owner.map(swap)
            next.detail = item.detail.map(swap)
            return next
        }
        return copy
    }

    static func displayOwner(_ owner: String?) -> String? {
        guard let raw = owner?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        switch raw {
        case "你": return L("你")
        case "对方": return L("对方")
        case "未识别": return L("未识别")
        default: break
        }
        if raw.hasPrefix("说话人"), let n = Int(raw.dropFirst(3).trimmingCharacters(in: .whitespaces)) {
            return L("说话人 \(n)")
        }
        return raw
    }

    static func chunks(_ lines: [TranscriptLine], singlePassLimit: Int = singlePassLimit, budget: Int = chunkBudget) -> [Range<Int>] {
        guard !lines.isEmpty else { return [] }
        let total = lines.reduce(0) { $0 + $1.shown.count }
        if total <= singlePassLimit { return [0..<lines.count] }
        var out: [Range<Int>] = []
        var start = 0, size = 0
        for (i, l) in lines.enumerated() {
            let n = l.shown.count
            if size > 0, size + n > budget {
                out.append(start..<i)
                start = i
                size = 0
            }
            size += n
        }
        if start < lines.count { out.append(start..<lines.count) }
        return out
    }

    static func prompt(_ lines: [TranscriptLine], _ range: Range<Int>, language: String, labels: [String]?,
                       summary: String?, words: [String], names: [String], part: (index: Int, of: Int)? = nil) -> String {
        let scope = part.map { "part \($0.index) of \($0.of) of a meeting transcript" } ?? "a meeting transcript"
        var p = """
        You extract every concrete follow-up action item, pending confirmation, or required next step from \(scope), written in \(language), so the user can paste the list directly into a team chat group (such as WeCom) to align next steps.
        Rules:
        - Include concrete tasks assigned or volunteered, items to confirm/verify/check/align with finance, vendors, or other teams, deliverables to send, and explicit pre-requisite next steps discussed (such as confirming final quantity to lock inventory, or executing a scheduled transfer).
        - Exclude background facts, already-completed actions, and small talk. Never fabricate tasks, owners, or deadlines not supported by the transcript.
        - Merge repeated mentions of the same action into one clear item; keep distinct actions separate when they have different owners or can be tracked independently.
        - task: a verb-first, concise, self-contained action statement (what to do + concrete target or deliverable) understandable by someone who did not attend the meeting.
        - owner: who is responsible — use the person's real name if spoken in the transcript or shown in the speaker label (such as "hunt"), or an explicitly named team/role if assigned to a team (such as "财务", "策划"), or the speaker label ("说话人 2", "你", "对方") when that speaker took or was assigned the action; use null if genuinely unclear.
        - due: deadline or time window ONLY when explicitly stated or directly anchored in the transcript (such as "今天下午", "本周", "下周拨款前", "上线前"); otherwise null. Never guess a date.
        - detail: optional one-sentence context, scope, collaborator, dependency, or key parameter/criteria when it adds clarity beyond task; otherwise null (never repeat task).
        - evidence: array of transcript line ids supporting the item (such as ["L12", "L15"]).
        - Reply with ONLY this JSON object, starting with {: {"items": [{"task": "...", "owner": "..." or null, "due": "..." or null, "detail": "..." or null, "evidence": ["L1"]}]}. Return {"items": []} if there are no real action items.
        """
        if let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            p += "\nMeeting summary: \(summary)"
        }
        if !words.isEmpty { p += "\nThe user's word list (spellings to use): " + words.joined(separator: "; ") }
        if !names.isEmpty { p += "\nNames from the meeting notes: " + names.joined(separator: "; ") }
        p += "\n\nTranscript:\n"
        for i in range {
            let who = labels.map { " \($0[i])" } ?? ""
            p += "[L\(i + 1) \(TranscriptExport.clock(lines[i].t))\(who)] \(lines[i].shown)\n"
        }
        return p
    }

    static func mergePrompt(parts: [String], language: String, summary: String?) -> String {
        var p = """
        Below are action item lists extracted from consecutive parts of one meeting, written in \(language).
        Merge and deduplicate them into one clean list in \(language), keeping every distinct action item, owner, deadline, detail, and earliest evidence line ids. Keep items in logical/chronological order.
        Reply with ONLY this JSON object, starting with {: {"items": [{"task": "...", "owner": "..." or null, "due": "..." or null, "detail": "..." or null, "evidence": ["L1"]}]}. Return {"items": []} if empty.
        """
        if let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            p += "\nMeeting summary: \(summary)"
        }
        for (i, part) in parts.enumerated() {
            p += "\n\nPart \(i + 1) of \(parts.count):\n\(part)"
        }
        return p
    }

    static func parse(_ raw: String, lines: [TranscriptLine]) -> [ActionItem]? {
        var text = raw
        if let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}") { text = String(text[a...b]) }
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawItems = root["items"] as? [Any] else { return nil }
        let ignored: Set<String> = ["null", "none", "nil", "n/a", "-", "无", "暂无", "未提及", "未明确", "不清楚", "未知", "待定"]
        func cleanOptional(_ value: Any?) -> String? {
            guard let s = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            return ignored.contains(s.lowercased()) ? nil : s
        }
        func earliestTime(_ value: Any?) -> Double? {
            guard let arr = value as? [Any], !lines.isEmpty else { return nil }
            let nums = arr.compactMap { entry -> Int? in
                let parsed: Int?
                if let num = entry as? NSNumber {
                    parsed = num.intValue
                } else if let str = entry as? String {
                    let digits = str.drop(while: { !$0.isNumber }).prefix(while: { $0.isNumber })
                    parsed = Int(digits)
                } else {
                    parsed = nil
                }
                guard let n = parsed, n >= 1, n <= lines.count else { return nil }
                return n
            }
            return nums.min().map { lines[$0 - 1].t }
        }
        return rawItems.compactMap { entry -> ActionItem? in
            guard let dict = entry as? [String: Any],
                  let task = (dict["task"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !task.isEmpty else { return nil }
            return ActionItem(
                task: task,
                owner: cleanOptional(dict["owner"]),
                due: cleanOptional(dict["due"]),
                detail: cleanOptional(dict["detail"]),
                t: earliestTime(dict["evidence"])
            )
        }
    }

    private static func formattedMeta(_ item: ActionItem) -> String {
        let who = displayOwner(item.owner) ?? L("待定")
        let ownerPart = L("负责人：\(who)")
        let fullWidth = ownerPart.hasPrefix("负责人") || ownerPart.hasPrefix("担当")
        let sep = fullWidth ? "｜" : " | "
        var metaParts = [ownerPart]
        if let due = item.due, !due.isEmpty { metaParts.append(L("时间：\(due)")) }
        let joined = metaParts.joined(separator: sep)
        return fullWidth ? "（\(joined)）" : " (\(joined))"
    }

    static func wecomText(_ list: ActionList, _ session: Session) -> String {
        let resolved = list.resolved(with: SpeakerLabels.names(session))
        guard !resolved.items.isEmpty else { return "" }
        var lines = [L("【\(session.displayTitle) · 后续待办】")]
        for (index, item) in resolved.items.enumerated() {
            lines.append("\(index + 1). \(item.task)\(formattedMeta(item))")
            if let detail = item.detail, !detail.isEmpty {
                lines.append("   " + L("说明：\(detail)"))
            }
        }
        return lines.joined(separator: "\n")
    }

    static func markdown(_ list: ActionList?, _ session: Session) -> String {
        guard let list, !list.items.isEmpty else { return "" }
        let resolved = list.resolved(with: SpeakerLabels.names(session))
        var out = "## \(L("待办清单"))\n\n"
        for item in resolved.items {
            out += "- [ ] \(item.task)\(formattedMeta(item))\n"
            if let detail = item.detail, !detail.isEmpty {
                out += "  - \(L("说明：\(detail)"))\n"
            }
        }
        return out + "\n"
    }
}

@MainActor
final class ActionListEngine: ObservableObject {
    enum State: Equatable { case working, failed, noKey }

    @Published private(set) var states: [String: State] = [:]
    @Published private(set) var revision = 0
    let ling: LingClient
    let store: SessionStore
    var words: () -> [String] = { [] }
    var language: (String) -> String = { _ in "Simplified Chinese" }
    var done: ((String) -> Void)?
    private var cache: [String: ActionList] = [:]

    init(ling: LingClient, store: SessionStore) {
        self.ling = ling
        self.store = store
    }

    func list(_ id: String) -> ActionList? {
        if let c = cache[id] { return c }
        let c = ActionList.load(store.folder(id))
        if let c { cache[id] = c }
        return c
    }

    func settling(_ id: String) -> Bool { states[id] == .working }

    func meetingSettled(_ id: String) {
        guard let s = store.session(id), s.endedAt != nil, !s.lines.isEmpty, list(id)?.covered != s.lines.count else {
            done?(id)
            return
        }
        generate(id)
    }

    func generate(_ id: String) {
        guard states[id] != .working else { return }
        guard ling.hasKey else { states[id] = .noKey; done?(id); return }
        states[id] = .working
        Task { await run(id) }
    }

    func update(_ id: String, item: ActionItem) {
        guard var current = list(id), let idx = current.items.firstIndex(where: { $0.id == item.id }) else { return }
        current.items[idx] = item
        saveList(id, current)
    }

    func delete(_ id: String, itemID: String) {
        guard var current = list(id) else { return }
        current.items.removeAll { $0.id == itemID }
        saveList(id, current)
    }

    func add(_ id: String, item: ActionItem) {
        if var current = list(id) {
            current.items.append(item)
            saveList(id, current)
        } else {
            let covered = store.session(id)?.lines.count ?? 0
            saveList(id, ActionList(covered: covered, items: [item], madeAt: Date()))
        }
    }

    private func saveList(_ id: String, _ list: ActionList) {
        do {
            try list.save(store.folder(id))
            cache[id] = list
            states[id] = nil
            revision += 1
            done?(id)
        } catch {
            debugLog("actions: save failed: \(error)")
        }
    }

    private func run(_ id: String) async {
        defer { done?(id) }
        guard let s = store.session(id), !s.lines.isEmpty else { states[id] = nil; return }
        let lines = s.lines
        let numbers = TranscriptExport.speakerNumbers(s), names = SpeakerLabels.names(s)
        let hasVoices = TranscriptExport.saysWho(s, numbers)
        let labels: [String]? = hasVoices ? lines.map { l in
            l.speaker == "me" ? "你"
                : numbers[l.id].map { names[$0] ?? "说话人 \($0)" } ?? (numbers.isEmpty ? "对方" : "未识别")
        } : nil
        let summary = s.notes?.summary
        let words = words(), lang = language(id)
        let glossary = (s.notes?.terms ?? []).prefix(30).map { "\($0.name) (\($0.note))" }
        let ranges = ActionList.chunks(lines)
        let started = Date()

        let items: [ActionItem]?
        if ranges.count == 1, let range = ranges.first {
            let prompt = ActionList.prompt(lines, range, language: lang, labels: labels,
                                           summary: summary, words: words, names: glossary)
            var parsed: [ActionItem]?
            for _ in 1...2 {
                guard let raw = try? await ling.chat(content: prompt, instruction: "JSON only.", priority: .notes,
                                                     json: true, maxTokens: 4000, timeout: 120,
                                                     role: "actions", patient: true) else { continue }
                if let result = ActionList.parse(raw, lines: lines) {
                    parsed = result
                    break
                }
            }
            items = parsed
        } else {
            let parts = await withTaskGroup(of: (Int, String?, [ActionItem]?).self) { group in
                for (k, r) in ranges.enumerated() {
                    let prompt = ActionList.prompt(lines, r, language: lang, labels: labels,
                                                   summary: summary, words: words, names: glossary,
                                                   part: (k + 1, ranges.count))
                    group.addTask { [ling] in
                        for _ in 1...2 {
                            guard let raw = try? await ling.chat(content: prompt, instruction: "JSON only.",
                                                                 priority: .notes, json: true, maxTokens: 4000,
                                                                 timeout: 120, role: "actions", patient: true) else { continue }
                            if let parsed = ActionList.parse(raw, lines: lines) {
                                return (k, raw, parsed)
                            }
                        }
                        return (k, nil, nil)
                    }
                }
                var out = [(String?, [ActionItem]?)](repeating: (nil, nil), count: ranges.count)
                for await (k, raw, parsed) in group { out[k] = (raw, parsed) }
                return out
            }
            if parts.contains(where: { $0.1 == nil }) {
                debugLog("actions: \(parts.filter { $0.1 == nil }.count)/\(ranges.count) parts failed")
                items = nil
            } else {
                let flattened = parts.flatMap { $0.1 ?? [] }
                if flattened.count <= 1 {
                    items = flattened
                } else {
                    let partRaws = parts.compactMap(\.0)
                    let merge = ActionList.mergePrompt(parts: partRaws, language: lang, summary: summary)
                    var merged: [ActionItem]?
                    for _ in 1...2 {
                        guard let raw = try? await ling.chat(content: merge, instruction: "JSON only.", priority: .notes,
                                                             json: true, maxTokens: 4000, timeout: 120,
                                                             role: "actions", patient: true) else { continue }
                        if let parsed = ActionList.parse(raw, lines: lines) {
                            merged = parsed
                            break
                        }
                    }
                    items = merged ?? flattened
                }
            }
        }

        guard let items else {
            debugLog("actions: extraction failed")
            states[id] = .failed
            return
        }
        let result = ActionList(covered: lines.count, items: items, madeAt: Date())
        do {
            try result.save(store.folder(id))
            cache[id] = result
            states[id] = nil
            revision += 1
            debugLog("actions: \(lines.count) lines → \(items.count) items in \(ranges.count) parts, \(Int(Date().timeIntervalSince(started))) s")
        } catch {
            debugLog("actions: save failed: \(error)")
            states[id] = .failed
        }
    }
}
