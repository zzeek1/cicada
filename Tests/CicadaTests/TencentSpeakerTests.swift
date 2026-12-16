import Foundation
import Testing
@testable import Cicada

@Suite struct TencentSpeakerTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int, _ s: Int) -> Date {
        var comps = DateComponents()
        comps.calendar = Calendar.current
        comps.year = y; comps.month = m; comps.day = d
        comps.hour = h; comps.minute = min; comps.second = s
        return comps.date!
    }

    @Test func parsesLogFileNames() {
        let dir = URL(fileURLWithPath: "/tmp")
        let log = TencentSpeakerLog.fileInfo(dir.appendingPathComponent("xcast_2026121614.log"))
        #expect(log?.hour == 14)
        #expect(log?.day == date(2026, 12, 16, 0, 0, 0))

        let zip = TencentSpeakerLog.fileInfo(dir.appendingPathComponent("xcast_2026121610.log.zip"))
        #expect(zip?.hour == 10)

        #expect(TencentSpeakerLog.fileInfo(dir.appendingPathComponent("wmp_2026121614.log")) == nil)
        #expect(TencentSpeakerLog.fileInfo(dir.appendingPathComponent("xcast_bad.log")) == nil)
    }

    @Test func parsesEventsAndMidnightRollover() {
        let text = """
        23:59:58.500|I|xc_session.c:1347|103|create 'session'type session.rtc 0 929579687:144115231117952950
        23:59:59.250|I|xc_stream.c:1078|25FF0B|STM|activate 'audio-in-200000007423079756'
        00:00:01.500|E|jbm_pcm_adaptive_buffer.cc:812|25FF0B|JBM[0,49,40,0]UID[200000007423079756]BufferS:0
        00:00:02.000|I|audio_data_collection.c:3335|18803|speaker_user_notify audio-in-144115396858859342,vol:(15921,48),e2e:84
        00:00:04.000|I|xc_stream.c:1535|18803|STM|'audio-in-200000007423079756' stopped
        """
        let day = date(2026, 12, 16, 0, 0, 0)
        let parsed = TencentSpeakerLog.parse(text, day: day, hour: 23)
        #expect(parsed.selfUID == "144115231117952950")
        #expect(parsed.events.count == 4)
        #expect(parsed.events[0].kind == .activate)
        #expect(parsed.events[0].uid == "200000007423079756")
        #expect(parsed.events[1].kind == .jbm(49))
        #expect(parsed.events[1].at == date(2026, 12, 17, 0, 0, 1).addingTimeInterval(0.5))
        #expect(parsed.events[2].kind == .volume(48))
        #expect(parsed.events[2].uid == "144115396858859342")
        #expect(parsed.events[3].kind == .stop)
        #expect(parsed.events[3].weight == 0)
    }

    @Test func dominantUIDResolvesOverlapByWeightAndCoreWindow() {
        let t0 = date(2026, 12, 16, 14, 16, 0)
        let events = [
            TencentSpeakerEvent(at: t0.addingTimeInterval(0), uid: "1111111111", kind: .jbm(0), weight: 1),
            TencentSpeakerEvent(at: t0.addingTimeInterval(2), uid: "2222222222", kind: .jbm(50), weight: 60),
            TencentSpeakerEvent(at: t0.addingTimeInterval(2.5), uid: "2222222222", kind: .volume(45), weight: 45),
            TencentSpeakerEvent(at: t0.addingTimeInterval(4.5), uid: "1111111111", kind: .jbm(10), weight: 20),
        ]
        #expect(TencentSpeakerLog.dominantUID(in: events, from: t0.addingTimeInterval(1.5), to: t0.addingTimeInterval(3.0)) == "2222222222")
        #expect(TencentSpeakerLog.dominantUID(in: events, from: t0.addingTimeInterval(40), to: t0.addingTimeInterval(42)) == nil)
    }

    @Test func speakerStoreRemembersReloadsForgetsAndProtects() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("TencentSpeakers.json")
        let store = TencentSpeakerStore(url: file)
        store.remember(uid: "200000007423079756", name: "  泽鑫  ")
        #expect(store.name(for: "200000007423079756") == "泽鑫")

        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        let reloaded = TencentSpeakerStore(url: file)
        #expect(reloaded.name(for: "200000007423079756") == "泽鑫")
        reloaded.forget(uid: "200000007423079756")
        #expect(TencentSpeakerStore(url: file).name(for: "200000007423079756") == nil)
    }

    @Test func watchReadsBacklogAndRollsOverToNewHour() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log1 = dir.appendingPathComponent("xcast_2026121614.log")
        try Data("14:59:57.000|E|jbm.cc:1|1|JBM[0,45,40,0]UID[200000007423079756]BufferS:0\n".utf8).write(to: log1)

        let w = TencentSpeakerWatch(folder: dir)
        let t0 = date(2026, 12, 16, 14, 59, 57)
        w.poll(now: t0)
        #expect(w.dominantUID(from: t0, to: t0.addingTimeInterval(1)) == "200000007423079756")

        let h1 = try FileHandle(forWritingTo: log1)
        h1.seekToEndOfFile()
        h1.write(Data("14:59:59.000|E|jbm.cc:1|1|JBM[0,52,40,0]UID[144115396858859342]BufferS:0\n".utf8))
        try h1.close()

        let log2 = dir.appendingPathComponent("xcast_2026121615.log")
        try Data("15:00:01.000|E|jbm.cc:1|1|JBM[0,60,40,0]UID[200000000564188370]BufferS:0\n".utf8).write(to: log2)

        w.poll(now: date(2026, 12, 16, 15, 0, 2))
        let tMid = date(2026, 12, 16, 14, 59, 59)
        let tNew = date(2026, 12, 16, 15, 0, 1)
        #expect(w.dominantUID(from: tMid, to: tMid.addingTimeInterval(0.5)) == "144115396858859342")
        #expect(w.dominantUID(from: tNew, to: tNew.addingTimeInterval(0.5)) == "200000000564188370")
    }

    @MainActor @Test func coordinatorAssignsPropagatesMergesAndBackfills() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sessionsDir = dir.appendingPathComponent("Sessions", isDirectory: true)
        let logsDir = dir.appendingPathComponent("Logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)

        let started = date(2026, 12, 16, 14, 15, 0)
        let logFile = logsDir.appendingPathComponent("xcast_2026121614.log")
        let logContent = """
        14:15:00.000|I|xc_session.c:1347|103|create 'session'type session.rtc 0 111:999999999999
        14:15:02.000|E|jbm.cc:1|1|JBM[0,45,40,0]UID[200000007423079756]BufferS:0
        14:15:10.000|E|jbm.cc:1|1|JBM[0,55,40,0]UID[144115396858859342]BufferS:0
        """
        try Data(logContent.utf8).write(to: logFile)

        let store = SessionStore(root: sessionsDir)
        let people = TencentSpeakerStore(url: dir.appendingPathComponent("TencentSpeakers.json"))
        let coord = TencentSpeakerCoordinator(store: store, people: people, logsFolder: logsDir)

        let live = store.begin()
        store.append(TranscriptLine(id: "l1", t: 2, speaker: "them", src: "我们先看一下这个方案的具体情况", srcLang: "zh-CN", dstLang: "zh-CN"))
        let v1 = coord.assignLiveLine(sessionID: live.id, lineID: "l1", uid: "200000007423079756")
        #expect(v1 == TencentSpeakerCoordinator.baseVoice)
        store.end()

        let oldStart = started
        let oldLines = [
            TranscriptLine(id: "o1", t: 2, speaker: "them", src: "我这边负责跟进整体进展情况", srcLang: "zh-CN", dstLang: "zh-CN", voice: 0),
            TranscriptLine(id: "o2", t: 10, speaker: "them", src: "好的这个部分我来测试确认", srcLang: "zh-CN", dstLang: "zh-CN", voice: 1),
            TranscriptLine(id: "o3", t: 15, speaker: "them", src: "会议室里面的人说了一句", srcLang: "zh-CN", dstLang: "zh-CN", voice: 2, via: "room"),
        ]
        var oldSession = Session(id: "old1", title: "评审会", startedAt: oldStart, endedAt: oldStart.addingTimeInterval(60),
                                 lines: oldLines, hasAudio: false, voiceNames: ["1": "思浩"])
        oldSession.voiceGuesses = nil
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: store.folder("old1"), withIntermediateDirectories: true)
        try enc.encode(oldSession).write(to: store.folder("old1").appendingPathComponent("session.json"))

        let reloadedStore = SessionStore(root: sessionsDir)
        let coord2 = TencentSpeakerCoordinator(store: reloadedStore, people: people, logsFolder: logsDir)
        #expect(coord2.canBackfill(reloadedStore.session("old1")!))
        let res = coord2.backfill(sessionID: "old1")
        #expect(res.matchedLines == 2)
        #expect(res.speakers == 2)

        let after = reloadedStore.session("old1")!
        #expect(after.lines[0].voice == 1000)
        #expect(after.lines[1].voice == 1001)
        #expect(after.lines[2].voice == 2)
        #expect(after.voiceNames?["1001"] == "思浩")

        coord2.speakerRenamed(sessionID: "old1", voice: 1000, name: "泽鑫")
        #expect(people.name(for: "200000007423079756") == "泽鑫")
        #expect(reloadedStore.session(live.id)?.voiceNames?[String(v1)] == "泽鑫")
        #expect(SpeakerLabels.knownVoices(reloadedStore.session(live.id)!).contains(v1))

        coord2.speakerMerged(sessionID: "old1", from: 1001, into: 1000)
        #expect(coord2.uid(sessionID: "old1", voice: 1001) == nil)
        #expect(coord2.uid(sessionID: "old1", voice: 1000) == "200000007423079756")

        coord2.restoreAfterUndo("old1")
        #expect(!coord2.hasMap("old1"))
    }
}
