import Foundation

struct TencentSpeakerEvent: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case jbm(Int)
        case volume(Int)
        case activate
        case stop
    }

    var at: Date
    var uid: String
    var kind: Kind
    var weight: Int
}

enum TencentSpeakerLog {
    static func fileInfo(_ url: URL, calendar: Calendar = .current) -> (day: Date, hour: Int)? {
        let name = url.lastPathComponent
        guard name.hasPrefix("xcast_") else { return nil }
        let suffix: String
        if name.hasSuffix(".log.zip") {
            suffix = ".log.zip"
        } else if name.hasSuffix(".log") {
            suffix = ".log"
        } else {
            return nil
        }
        let stamp = String(name.dropFirst(6).dropLast(suffix.count))
        guard stamp.count == 10, stamp.allSatisfy(\.isNumber) else { return nil }
        guard let year = Int(stamp.prefix(4)),
              let month = Int(stamp.dropFirst(4).prefix(2)),
              let day = Int(stamp.dropFirst(6).prefix(2)),
              let hour = Int(stamp.dropFirst(8).prefix(2)),
              (1...12).contains(month),
              (1...31).contains(day),
              (0...23).contains(hour) else { return nil }
        var comps = DateComponents()
        comps.calendar = calendar
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 0
        comps.minute = 0
        comps.second = 0
        guard let dayStart = calendar.date(from: comps) else { return nil }
        return (dayStart, hour)
    }

    static func parse(_ text: String, day: Date, hour: Int? = nil, calendar: Calendar = .current) -> (events: [TencentSpeakerEvent], selfUID: String?) {
        let dayStart = calendar.startOfDay(for: day)
        var events: [TencentSpeakerEvent] = []
        var selfUID: String?

        text.enumerateLines { rawLine, _ in
            let line = rawLine.last == "\r" ? String(rawLine.dropLast()) : rawLine
            guard let at = parseClock(line[...], dayStart: dayStart, fileHour: hour) else { return }

            if selfUID == nil, let r = line.range(of: "create 'session'type session.rtc") {
                if let colon = line[r.upperBound...].firstIndex(of: ":") {
                    let after = line[line.index(after: colon)...]
                    if let uid = leadingUID(after) { selfUID = uid }
                }
            }

            if let jr = line.range(of: "JBM["),
               let ur = line[jr.upperBound...].range(of: "]UID[") {
                let inside = line[jr.upperBound..<ur.lowerBound]
                let uidSlice = line[ur.upperBound...]
                if let b = secondInt(in: inside), let uid = leadingUID(uidSlice) {
                    let weight = b > 0 ? 10 + min(b, 100) : 1
                    events.append(TencentSpeakerEvent(at: at, uid: uid, kind: .jbm(b), weight: weight))
                }
            } else if let sr = line.range(of: "speaker_user_notify audio-in-") {
                let after = line[sr.upperBound...]
                if let uid = leadingUID(after),
                   let vr = after.range(of: "vol:("),
                   let pct = secondInt(in: after[vr.upperBound...]) {
                    let weight = pct > 0 ? min(pct, 100) : 0
                    events.append(TencentSpeakerEvent(at: at, uid: uid, kind: .volume(pct), weight: weight))
                }
            } else if let ar = line.range(of: "activate 'audio-in-") {
                if let uid = leadingUID(line[ar.upperBound...]) {
                    events.append(TencentSpeakerEvent(at: at, uid: uid, kind: .activate, weight: 5))
                }
            } else if line.contains("' stopped"), let tr = line.range(of: "'audio-in-") {
                if let uid = leadingUID(line[tr.upperBound...]) {
                    events.append(TencentSpeakerEvent(at: at, uid: uid, kind: .stop, weight: 0))
                }
            }
        }
        return (events, selfUID)
    }

    static func dominantUID(in events: [TencentSpeakerEvent], from start: Date, to end: Date,
                            marginBefore: TimeInterval = 2.0, marginAfter: TimeInterval = 2.5) -> String? {
        guard !events.isEmpty else { return nil }
        let loDate = start.addingTimeInterval(-marginBefore)
        let hiDate = max(end, start).addingTimeInterval(marginAfter)
        let coreStart = start.addingTimeInterval(-0.5)
        let coreEnd = max(end, start).addingTimeInterval(0.5)

        let lo = lowerBound(events, for: loDate)
        var scores: [String: Int] = [:]
        var latest: [String: Date] = [:]

        var i = lo
        while i < events.count {
            let e = events[i]
            if e.at > hiDate { break }
            if e.weight > 0 {
                let mult = (e.at >= coreStart && e.at <= coreEnd) ? 2 : 1
                scores[e.uid, default: 0] += e.weight * mult
                if let prev = latest[e.uid] {
                    if e.at > prev { latest[e.uid] = e.at }
                } else {
                    latest[e.uid] = e.at
                }
            }
            i += 1
        }
        guard !scores.isEmpty else { return nil }
        return scores.max { a, b in
            if a.value != b.value { return a.value < b.value }
            let ta = latest[a.key] ?? .distantPast
            let tb = latest[b.key] ?? .distantPast
            if ta != tb { return ta < tb }
            return a.key > b.key
        }?.key
    }

    static func logFiles(in folder: URL, from start: Date, to end: Date, calendar: Calendar = .current) -> [URL] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        let winStart = start.addingTimeInterval(-300)
        let winEnd = max(end, start).addingTimeInterval(300)
        var bestByHour: [Date: (url: URL, isZip: Bool)] = [:]

        for name in names {
            let url = folder.appendingPathComponent(name)
            guard let info = fileInfo(url, calendar: calendar) else { continue }
            let slotStart = info.day.addingTimeInterval(Double(info.hour) * 3600)
            let slotEnd = slotStart.addingTimeInterval(3600)
            guard slotEnd >= winStart && slotStart <= winEnd else { continue }
            let isZip = name.hasSuffix(".zip")
            if let existing = bestByHour[slotStart], !existing.isZip || isZip { continue }
            bestByHour[slotStart] = (url, isZip)
        }
        return bestByHour.sorted { $0.key < $1.key }.map(\.value.url)
    }

    static func loadEvents(in folder: URL, from start: Date, to end: Date, calendar: Calendar = .current) -> [TencentSpeakerEvent] {
        let urls = logFiles(in: folder, from: start, to: end, calendar: calendar)
        guard !urls.isEmpty else { return [] }
        var all: [TencentSpeakerEvent] = []
        var selfUIDs: Set<String> = []
        for url in urls {
            guard let info = fileInfo(url, calendar: calendar) else { continue }
            let text: String
            if url.pathExtension == "zip" {
                guard let unzipped = readZip(url) else { continue }
                text = unzipped
            } else {
                guard let data = try? Data(contentsOf: url) else { continue }
                text = String(decoding: data, as: UTF8.self)
            }
            let parsed = parse(text, day: info.day, hour: info.hour, calendar: calendar)
            if let selfUID = parsed.selfUID { selfUIDs.insert(selfUID) }
            all.append(contentsOf: parsed.events)
        }
        if !selfUIDs.isEmpty {
            all.removeAll { selfUIDs.contains($0.uid) }
        }
        all.sort { $0.at < $1.at }
        return all
    }

    private static func readZip(_ url: URL) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-p", url.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { return nil }
            return String(decoding: data, as: UTF8.self)
        } catch {
            return nil
        }
    }

    private static func lowerBound(_ events: [TencentSpeakerEvent], for date: Date) -> Int {
        var lo = 0, hi = events.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if events[mid].at < date { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private static func parseClock(_ line: Substring, dayStart: Date, fileHour: Int?) -> Date? {
        guard line.count >= 13 else { return nil }
        let idx = line.startIndex
        guard let i2 = line.index(idx, offsetBy: 2, limitedBy: line.endIndex),
              let i3 = line.index(idx, offsetBy: 3, limitedBy: line.endIndex),
              let i5 = line.index(idx, offsetBy: 5, limitedBy: line.endIndex),
              let i6 = line.index(idx, offsetBy: 6, limitedBy: line.endIndex),
              let i8 = line.index(idx, offsetBy: 8, limitedBy: line.endIndex),
              let i9 = line.index(idx, offsetBy: 9, limitedBy: line.endIndex),
              let i12 = line.index(idx, offsetBy: 12, limitedBy: line.endIndex),
              line[i2] == ":", line[i5] == ":", line[i8] == ".", line[i12] == "|" else { return nil }
        guard let hh = Int(line[idx..<i2]),
              let mm = Int(line[i3..<i5]),
              let ss = Int(line[i6..<i8]),
              let ms = Int(line[i9..<i12]),
              (0...23).contains(hh), (0...59).contains(mm), (0...59).contains(ss) else { return nil }
        var dayOffset = 0.0
        if fileHour == 23 && hh == 0 { dayOffset = 86400 }
        else if fileHour == 0 && hh == 23 { dayOffset = -86400 }
        let seconds = Double(hh * 3600 + mm * 60 + ss) + Double(ms) / 1000.0 + dayOffset
        return dayStart.addingTimeInterval(seconds)
    }

    private static func leadingUID(_ s: Substring) -> String? {
        let d = s.prefix(while: \.isNumber)
        return d.count >= 6 ? String(d) : nil
    }

    private static func secondInt(in s: Substring) -> Int? {
        guard let comma = s.firstIndex(of: ",") else { return nil }
        let after = s[s.index(after: comma)...].drop(while: { $0 == " " })
        let digits = after.prefix(while: \.isNumber)
        return digits.isEmpty ? nil : Int(digits)
    }
}

final class TencentSpeakerWatch: @unchecked Sendable {
    static let backlog: UInt64 = 256 * 1024
    static let retention: TimeInterval = 4 * 3600

    private let queue = DispatchQueue(label: "cicada.tencent-speaker")
    private let folder: URL
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var file: URL?
    private var offset: UInt64 = 0
    private var rest = Data()
    private var looked = Date.distantPast
    private var events: [TencentSpeakerEvent] = []
    private var selfUID: String?

    init(folder: URL = TencentMicWatch.logs) {
        self.folder = folder
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return runningFlag
    }
    private var runningFlag = false

    func start() {
        queue.async { [weak self] in
            guard let self, self.timer == nil else { return }
            self.lock.lock()
            self.events.removeAll()
            self.selfUID = nil
            self.runningFlag = true
            self.lock.unlock()
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now(), repeating: 0.5)
            t.setEventHandler { [weak self] in self?.poll() }
            self.timer = t
            t.resume()
        }
    }

    func stopAndSnapshot() -> [TencentSpeakerEvent] {
        queue.sync {
            if timer != nil { poll() }
            timer?.cancel()
            timer = nil
            file = nil
            offset = 0
            rest = Data()
            looked = .distantPast
            lock.lock()
            runningFlag = false
            let snap = events
            let own = selfUID
            events.removeAll()
            selfUID = nil
            lock.unlock()
            return own.map { u in snap.filter { $0.uid != u } } ?? snap
        }
    }

    func stop() {
        _ = stopAndSnapshot()
    }

    func dominantUID(from start: Date, to end: Date) -> String? {
        lock.lock()
        let snap = events
        let own = selfUID
        lock.unlock()
        let filtered = own.map { u in snap.filter { $0.uid != u } } ?? snap
        return TencentSpeakerLog.dominantUID(in: filtered, from: start, to: end)
    }

    func poll(now: Date = Date()) {
        if file == nil || now.timeIntervalSince(looked) >= 2 {
            looked = now
            let latest = TencentMicWatch.newest(in: folder)
            if latest != file {
                let wasEmpty = file == nil
                if let old = file {
                    readTail(old, now: now, dropPartialFirst: false)
                }
                file = latest
                rest = Data()
                offset = 0
                if let latest {
                    let size = (try? FileManager.default.attributesOfItem(atPath: latest.path)[.size] as? UInt64) ?? 0
                    if wasEmpty, size > Self.backlog {
                        offset = size - Self.backlog
                    }
                    readTail(latest, now: now, dropPartialFirst: offset > 0)
                }
                return
            }
        }
        if let file {
            readTail(file, now: now, dropPartialFirst: false)
        }
    }

    private func readTail(_ url: URL, now: Date, dropPartialFirst: Bool) {
        guard let h = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        var shouldDrop = dropPartialFirst
        if size < offset {
            offset = size > Self.backlog ? size - Self.backlog : 0
            rest = Data()
            shouldDrop = offset > 0
        }
        guard size > offset else { return }
        try? h.seek(toOffset: offset)
        let data = (try? h.readToEnd()) ?? Data()
        offset += UInt64(data.count)
        var chunk = rest + data
        if shouldDrop, let firstNL = chunk.firstIndex(of: 10) {
            chunk = Data(chunk[chunk.index(after: firstNL)...])
        }
        guard let nl = chunk.lastIndex(of: 10) else {
            rest = chunk
            return
        }
        rest = Data(chunk[chunk.index(after: nl)...])
        let complete = Data(chunk[..<nl])
        let cal = Calendar.current
        let info = TencentSpeakerLog.fileInfo(url, calendar: cal)
        let day = info?.day ?? cal.startOfDay(for: now)
        let parsed = TencentSpeakerLog.parse(String(decoding: complete, as: UTF8.self), day: day, hour: info?.hour, calendar: cal)

        lock.lock()
        if let own = parsed.selfUID { selfUID = own }
        if !parsed.events.isEmpty {
            events.append(contentsOf: parsed.events)
            events.sort { $0.at < $1.at }
            let cutoff = now.addingTimeInterval(-Self.retention)
            if let firstKeep = events.firstIndex(where: { $0.at >= cutoff }), firstKeep > 0 {
                events.removeFirst(firstKeep)
            }
        }
        lock.unlock()
    }
}

struct TencentSpeaker: Codable, Equatable, Identifiable, Sendable {
    var uid: String
    var name: String
    var updatedAt: Date
    var lastSeenAt: Date?

    var id: String { uid }
}

final class TencentSpeakerStore: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    private var cached: [TencentSpeaker] = []

    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(DevBuild.supportFolder)
            .appendingPathComponent("TencentSpeakers.json")
    }

    init(url: URL = TencentSpeakerStore.defaultURL) {
        self.url = url
        cached = Self.load(from: url)
        try? Self.protectFile(url)
    }

    func all() -> [TencentSpeaker] {
        lock.lock()
        defer { lock.unlock() }
        return cached.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func name(for uid: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return cached.first { $0.uid == uid }?.name
    }

    func remember(uid: String, name: String, at date: Date = Date()) {
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !uid.isEmpty, !clean.isEmpty else { return }
        lock.lock()
        if let i = cached.firstIndex(where: { $0.uid == uid }) {
            cached[i].name = clean
            cached[i].updatedAt = date
            cached[i].lastSeenAt = date
        } else {
            cached.append(TencentSpeaker(uid: uid, name: clean, updatedAt: date, lastSeenAt: date))
        }
        let snapshot = cached
        lock.unlock()
        save(snapshot)
    }

    func forget(uid: String) {
        lock.lock()
        let before = cached.count
        cached.removeAll { $0.uid == uid }
        let changed = cached.count != before
        let snapshot = cached
        lock.unlock()
        if changed { save(snapshot) }
    }

    func markSeen(uid: String, at date: Date = Date()) {
        lock.lock()
        guard let i = cached.firstIndex(where: { $0.uid == uid }) else {
            lock.unlock()
            return
        }
        if let old = cached[i].lastSeenAt, date.timeIntervalSince(old) <= 60 {
            lock.unlock()
            return
        }
        cached[i].lastSeenAt = date
        let snapshot = cached
        lock.unlock()
        save(snapshot)
    }

    private func save(_ list: [TencentSpeaker]) {
        do {
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(list).write(to: url, options: .atomic)
            try Self.protectFile(url)
        } catch {
            debugLog("tencent speakers: save failed \(error)")
        }
    }

    private static func load(from url: URL) -> [TencentSpeaker] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([TencentSpeaker].self, from: data) else { return [] }
        return decoded.filter { !$0.uid.isEmpty && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func protectFile(_ url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

struct SessionTencentMap: Codable, Equatable, Sendable {
    var voiceUIDs: [String: String] = [:]
    var lineUIDs: [String: String] = [:]

    static let fileName = "tencent_speakers.json"

    static func url(_ folder: URL) -> URL { folder.appendingPathComponent(fileName) }

    static func load(_ folder: URL) -> SessionTencentMap? {
        guard let data = try? Data(contentsOf: url(folder)) else { return nil }
        return try? JSONDecoder().decode(SessionTencentMap.self, from: data)
    }

    func save(_ folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.url(folder), options: .atomic)
    }
}

@MainActor
final class TencentSpeakerCoordinator: ObservableObject {
    static let baseVoice = 1000

    @Published private(set) var revision = 0
    let watch: TencentSpeakerWatch
    let people: TencentSpeakerStore
    let store: SessionStore
    let logsFolder: URL
    private var maps: [String: SessionTencentMap] = [:]
    private var undoMap: (sessionID: String, previous: SessionTencentMap?)?
    private var liveSessionID: String?

    init(store: SessionStore, people: TencentSpeakerStore = TencentSpeakerStore(), logsFolder: URL = TencentMicWatch.logs) {
        self.store = store
        self.people = people
        self.logsFolder = logsFolder
        self.watch = TencentSpeakerWatch(folder: logsFolder)
    }

    func map(for sessionID: String) -> SessionTencentMap {
        if let m = maps[sessionID] { return m }
        let loaded = SessionTencentMap.load(store.folder(sessionID)) ?? SessionTencentMap()
        if !loaded.voiceUIDs.isEmpty || !loaded.lineUIDs.isEmpty {
            maps[sessionID] = loaded
        }
        return loaded
    }

    func hasMap(_ sessionID: String) -> Bool {
        !map(for: sessionID).voiceUIDs.isEmpty
    }

    func uid(sessionID: String, voice: Int) -> String? {
        map(for: sessionID).voiceUIDs[String(voice)]
    }

    func lineUID(sessionID: String, lineID: String) -> String? {
        map(for: sessionID).lineUIDs[lineID]
    }

    func rememberedName(sessionID: String, voice: Int) -> String? {
        uid(sessionID: sessionID, voice: voice).flatMap { people.name(for: $0) }
    }

    func begin(_ sessionID: String) {
        liveSessionID = sessionID
        maps[sessionID] = SessionTencentMap()
        watch.start()
    }

    func uidForLiveLine(from start: Date, to end: Date) -> String? {
        watch.dominantUID(from: start, to: end)
    }

    @discardableResult
    func assignLiveLine(sessionID: String, lineID: String, uid: String) -> Int {
        var m = map(for: sessionID)
        let voice: Int
        if let existingKey = m.voiceUIDs.first(where: { $0.value == uid })?.key, let existing = Int(existingKey) {
            voice = existing
        } else {
            let maxUsed = m.voiceUIDs.keys.compactMap(Int.init).max() ?? (Self.baseVoice - 1)
            voice = max(Self.baseVoice, maxUsed + 1)
            m.voiceUIDs[String(voice)] = uid
        }
        m.lineUIDs[lineID] = uid
        saveMap(sessionID, m)
        store.setVoice(in: sessionID, lineID: lineID, voice)
        if let known = people.name(for: uid) {
            if store.session(sessionID)?.voiceNames?[String(voice)] == nil {
                store.setVoiceName(sessionID, voice: voice, known)
            }
            people.markSeen(uid: uid)
        }
        revision += 1
        return voice
    }

    func end(_ sessionID: String) {
        let events = watch.stopAndSnapshot()
        liveSessionID = nil
        guard let session = store.session(sessionID), !events.isEmpty else { return }
        guard hasMap(sessionID) || events.contains(where: { $0.weight > 0 }) else { return }
        let m = map(for: sessionID)
        for line in session.lines where line.speaker == "them" && line.via != "room" {
            if m.lineUIDs[line.id] != nil || line.voice != nil { continue }
            let t0 = session.startedAt.addingTimeInterval(line.t)
            let t1 = t0.addingTimeInterval(1.5)
            if let uid = TencentSpeakerLog.dominantUID(in: events, from: t0, to: t1) {
                _ = assignLiveLine(sessionID: sessionID, lineID: line.id, uid: uid)
            }
        }
    }

    func speakerRenamed(sessionID: String, voice: Int, name: String?) {
        guard let uid = uid(sessionID: sessionID, voice: voice) else { return }
        let clean = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !clean.isEmpty else { return }
        people.remember(uid: uid, name: clean)
        for other in store.sessions where other.id != sessionID {
            let otherMap = map(for: other.id)
            for (voiceKey, otherUID) in otherMap.voiceUIDs where otherUID == uid {
                if let otherVoice = Int(voiceKey), other.voiceNames?[voiceKey] == nil {
                    store.setVoiceName(other.id, voice: otherVoice, clean)
                }
            }
        }
        revision += 1
    }

    func forget(sessionID: String, voice: Int) {
        guard let uid = uid(sessionID: sessionID, voice: voice) else { return }
        people.forget(uid: uid)
        revision += 1
    }

    func speakerMerged(sessionID: String, from: Int, into: Int) {
        var m = map(for: sessionID)
        guard let moved = m.voiceUIDs.removeValue(forKey: String(from)) else { return }
        if m.voiceUIDs[String(into)] == nil {
            m.voiceUIDs[String(into)] = moved
        }
        for (lineID, lineUID) in m.lineUIDs where lineUID == moved {
            if let targetUID = m.voiceUIDs[String(into)] {
                m.lineUIDs[lineID] = targetUID
            }
        }
        saveMap(sessionID, m)
        revision += 1
    }

    func canBackfill(_ session: Session) -> Bool {
        guard session.sourceFile == nil, let ended = session.endedAt,
              session.id != store.liveID, !hasMap(session.id) else { return false }
        guard session.lines.contains(where: { $0.speaker == "them" && $0.via != "room" }) else { return false }
        return !TencentSpeakerLog.logFiles(in: logsFolder, from: session.startedAt, to: ended).isEmpty
    }

    @discardableResult
    func backfill(sessionID: String) -> (matchedLines: Int, speakers: Int) {
        guard let session = store.session(sessionID), session.sourceFile == nil,
              let ended = session.endedAt else { return (0, 0) }
        let events = TencentSpeakerLog.loadEvents(in: logsFolder, from: session.startedAt, to: ended)
        guard !events.isEmpty else { return (0, 0) }

        let remote = session.lines.filter { $0.speaker == "them" && $0.via != "room" }
        guard !remote.isEmpty else { return (0, 0) }

        var matched: [(line: TranscriptLine, uid: String)] = []
        for i in remote.indices {
            let line = remote[i]
            let lineStart = session.startedAt.addingTimeInterval(line.t)
            let span: TimeInterval
            if i + 1 < remote.count {
                span = max(1.0, min(remote[i + 1].t - line.t, 4.0))
            } else {
                span = 2.0
            }
            let lineEnd = lineStart.addingTimeInterval(span)
            if let uid = TencentSpeakerLog.dominantUID(in: events, from: lineStart, to: lineEnd) {
                matched.append((line, uid))
            }
        }
        guard !matched.isEmpty else { return (0, 0) }

        let previous = maps[sessionID] ?? SessionTencentMap.load(store.folder(sessionID))
        undoMap = (sessionID, previous)

        var uidToVoice: [String: Int] = [:]
        var voiceUIDs: [String: String] = [:]
        var lineUIDs: [String: String] = [:]
        var linesByVoice: [Int: Set<String>] = [:]
        var oldVoiceTotals: [Int: Int] = [:]
        var oldVoiceCounts: [Int: [String: Int]] = [:]

        for entry in matched {
            let voice: Int
            if let existing = uidToVoice[entry.uid] {
                voice = existing
            } else {
                voice = Self.baseVoice + uidToVoice.count
                uidToVoice[entry.uid] = voice
                voiceUIDs[String(voice)] = entry.uid
            }
            lineUIDs[entry.line.id] = entry.uid
            linesByVoice[voice, default: []].insert(entry.line.id)
            if let oldVoice = entry.line.voice {
                oldVoiceTotals[oldVoice, default: 0] += 1
                oldVoiceCounts[oldVoice, default: [:]][entry.uid, default: 0] += 1
            }
        }

        var carriedNames: [String: String] = [:]
        var carriedGuesses: [String: VoiceGuess] = [:]
        var candidates: [(oldVoice: Int, uid: String, count: Int)] = []
        for (oldVoice, uidCounts) in oldVoiceCounts {
            let total = oldVoiceTotals[oldVoice] ?? 0
            if let best = uidCounts.max(by: { $0.value < $1.value }), total > 0, best.value * 5 >= total * 3 {
                candidates.append((oldVoice, best.key, best.value))
            }
        }
        candidates.sort { $0.count > $1.count }
        for c in candidates {
            if carriedNames[c.uid] == nil,
               let oldName = session.voiceNames?[String(c.oldVoice)]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !oldName.isEmpty {
                carriedNames[c.uid] = oldName
            }
            if carriedGuesses[c.uid] == nil, let oldGuess = session.voiceGuesses?[String(c.oldVoice)] {
                carriedGuesses[c.uid] = oldGuess
            }
        }

        for (voice, ids) in linesByVoice {
            store.setLineVoices(sessionID, lines: ids, voice)
        }
        for (uid, voice) in uidToVoice {
            if let remembered = people.name(for: uid) {
                store.setVoiceName(sessionID, voice: voice, remembered)
                people.markSeen(uid: uid)
            } else if let carried = carriedNames[uid] {
                store.setVoiceName(sessionID, voice: voice, carried)
            } else if let guess = carriedGuesses[uid] {
                store.setVoiceGuesses(sessionID, [voice: guess])
            }
        }

        saveMap(sessionID, SessionTencentMap(voiceUIDs: voiceUIDs, lineUIDs: lineUIDs))
        revision += 1
        debugLog("tencent speakers: backfilled \(matched.count) lines → \(uidToVoice.count) speakers for \(sessionID)")
        return (matched.count, uidToVoice.count)
    }

    func clearUndo() {
        undoMap = nil
    }

    func restoreAfterUndo(_ sessionID: String) {
        guard let undo = undoMap, undo.sessionID == sessionID else { return }
        undoMap = nil
        if let prev = undo.previous {
            saveMap(sessionID, prev)
        } else {
            maps[sessionID] = nil
            try? FileManager.default.removeItem(at: SessionTencentMap.url(store.folder(sessionID)))
        }
        revision += 1
    }

    private func saveMap(_ sessionID: String, _ map: SessionTencentMap) {
        maps[sessionID] = map
        do {
            let folder = store.folder(sessionID)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try map.save(folder)
        } catch {
            debugLog("tencent speakers: save map failed \(error)")
        }
    }
}
