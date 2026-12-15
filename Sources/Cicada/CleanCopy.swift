import Foundation

struct CleanParagraph: Codable, Equatable {
    var from: String
    var t: Double
    var text: String
}

struct CleanCopy: Codable, Equatable {
    var covered: Int
    var paragraphs: [CleanParagraph]
    var madeAt: Date

    static let fileName = "clean.json"
    static let budget = 2500

    static func url(_ folder: URL) -> URL { folder.appendingPathComponent(fileName) }

    static func load(_ folder: URL) -> CleanCopy? {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url(folder)) else { return nil }
        return try? d.decode(CleanCopy.self, from: data)
    }

    func save(_ folder: URL) throws {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try e.encode(self).write(to: Self.url(folder), options: .atomic)
    }

    static func chunks(_ lines: [TranscriptLine], budget: Int = budget) -> [Range<Int>] {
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

    static func prompt(_ lines: [TranscriptLine], _ range: Range<Int>, language: String, labels: [String]?, words: [String], names: [String]) -> String {
        var p = """
        You turn a raw speech-recognizer transcript of a meeting into a clean copy that reads well, written in \(language). Where the transcript is in another language, translate it into \(language) as you clean it.
        Drop filler words and sounds (嗯, 呃, 啊, 那个 or 就是 used as filler, um, uh), stutters and words said twice, and false starts: when a speaker corrects themselves, keep only the corrected version. Fix words the recognizer plainly misheard. Add punctuation and join broken lines into whole sentences.
        Keep every fact, number, name, opinion and question, and the speaker's own voice. Never summarize, shorten the meaning, explain or add anything. Keep names, products and tickers in their usual spelling.
        Join consecutive lines of one speaker into a paragraph; start a new paragraph when the speaker or the topic changes. Every line belongs to exactly one paragraph, in order.
        Reply with only this JSON object, starting with {: {"paragraphs": [{"from": number of the paragraph's first line, "text": "..."}]}
        """
        if !words.isEmpty { p += "\nThe user's word list (spellings to use): " + words.joined(separator: "; ") }
        if !names.isEmpty { p += "\nNames from the meeting notes: " + names.joined(separator: "; ") }
        p += "\n\nTranscript:\n"
        for i in range {
            let who = labels.map { " [\($0[i])]" } ?? ""
            p += "\(i + 1)\(who) \(lines[i].shown)\n"
        }
        return p
    }

    static func parse(_ raw: String, _ range: Range<Int>, lines: [TranscriptLine]) -> [CleanParagraph]? {
        var text = raw
        if let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}") { text = String(text[a...b]) }
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["paragraphs"] as? [[String: Any]] else { return nil }
        var out: [CleanParagraph] = []
        var last = range.lowerBound - 1
        for item in items {
            let body = ((item["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            let n = (item["from"] as? NSNumber)?.intValue ?? (item["from"] as? String).flatMap { Int($0.filter(\.isNumber)) }
            var i = (n ?? 0) - 1
            if !range.contains(i) || i <= last { i = min(max(last + 1, range.lowerBound), range.upperBound - 1) }
            last = i
            out.append(CleanParagraph(from: lines[i].id, t: lines[i].t, text: body))
        }
        return out.isEmpty ? nil : out
    }

    static func markdown(_ c: CleanCopy?, _ s: Session) -> String {
        guard let c, !c.paragraphs.isEmpty else { return "" }
        let numbers = TranscriptExport.speakerNumbers(s), names = SpeakerLabels.names(s)
        let says = TranscriptExport.saysWho(s, numbers)
        var out = "## \(L("顺稿"))\n\n"
        for p in c.paragraphs {
            let who = says ? s.lines.first { $0.id == p.from }.map { " " + TranscriptExport.speakerName($0, numbers, names) } ?? "" : ""
            out += "**[\(TranscriptExport.clock(p.t))]\(who)**  \n\(p.text)\n\n"
        }
        return out
    }

    static func plain(_ c: CleanCopy) -> String { c.paragraphs.map(\.text).joined(separator: "\n\n") }
}

@MainActor
final class CleanCopyEngine: ObservableObject {
    enum State: Equatable { case working, failed, noKey }

    @Published private(set) var states: [String: State] = [:]
    @Published private(set) var revision = 0
    let ling: LingClient
    let store: SessionStore
    var words: () -> [String] = { [] }
    var language: (String) -> String = { _ in "Simplified Chinese" }
    var done: ((String) -> Void)?
    private var cache: [String: CleanCopy] = [:]

    init(ling: LingClient, store: SessionStore) {
        self.ling = ling
        self.store = store
    }

    func copy(_ id: String) -> CleanCopy? {
        if let c = cache[id] { return c }
        let c = CleanCopy.load(store.folder(id))
        if let c { cache[id] = c }
        return c
    }

    func settling(_ id: String) -> Bool { states[id] == .working }

    func meetingSettled(_ id: String) {
        guard let s = store.session(id), s.endedAt != nil, !s.lines.isEmpty, copy(id)?.covered != s.lines.count else {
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

    private func run(_ id: String) async {
        defer { done?(id) }
        guard let s = store.session(id), !s.lines.isEmpty else { states[id] = nil; return }
        let lines = s.lines
        let numbers = TranscriptExport.speakerNumbers(s), names = SpeakerLabels.names(s)
        let labels = TranscriptExport.saysWho(s, numbers) ? lines.map { TranscriptExport.speakerName($0, numbers, names) } : nil
        let words = words(), lang = language(id), glossary = (s.notes?.terms ?? []).prefix(30).map { "\($0.name) (\($0.note))" }
        let ranges = CleanCopy.chunks(lines)
        let started = Date()
        let parts = await withTaskGroup(of: (Int, [CleanParagraph]?).self) { group in
            for (k, r) in ranges.enumerated() {
                let prompt = CleanCopy.prompt(lines, r, language: lang, labels: labels, words: words, names: glossary)
                group.addTask { [ling] in
                    for _ in 1...2 {
                        guard let raw = try? await ling.chat(content: prompt, instruction: "JSON only.", priority: .notes, json: true,
                                                             maxTokens: 6000, timeout: 120, role: "clean", patient: true) else { continue }
                        if let p = CleanCopy.parse(raw, r, lines: lines) { return (k, p) }
                    }
                    return (k, nil)
                }
            }
            var out = [[CleanParagraph]?](repeating: nil, count: ranges.count)
            for await (k, p) in group { out[k] = p }
            return out
        }
        guard parts.allSatisfy({ $0 != nil }) else {
            debugLog("clean: \(parts.filter { $0 == nil }.count)/\(ranges.count) parts failed")
            states[id] = .failed
            return
        }
        let c = CleanCopy(covered: lines.count, paragraphs: parts.flatMap { $0 ?? [] }, madeAt: Date())
        do {
            try c.save(store.folder(id))
            cache[id] = c
            states[id] = nil
            revision += 1
            debugLog("clean: \(lines.count) lines → \(c.paragraphs.count) paragraphs in \(ranges.count) parts, \(Int(Date().timeIntervalSince(started))) s")
        } catch {
            debugLog("clean: save failed: \(error)")
            states[id] = .failed
        }
    }
}
