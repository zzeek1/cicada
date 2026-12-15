import Foundation
import Testing
@testable import Cicada

@Suite struct TencentMicWatchTests {
    @Test func readsMuteAndEncoderLines() {
        #expect(TencentMicWatch.signal("09:57:47.1|I|x.c:1|1|on_set_hid_control_mute:0") == true)
        #expect(TencentMicWatch.signal("09:58:11.1|I|x.c:1|1|on_set_hid_control_mute:1") == false)
        #expect(TencentMicWatch.signal("ENC-audio-out: state:runing,srctype:mic OPUS") == true)
        #expect(TencentMicWatch.signal("ENC-audio-out: state:idle,srctype:mic OPUS") == false)
        #expect(TencentMicWatch.signal("on_set_hid_control_mute:0\nENC-audio-out: state:idle,srctype:mic") == false)
        #expect(TencentMicWatch.signal("audio send 9 packets in 4 sec br:0 kbps mic:1") == nil)
    }

    @Test func picksTheNewestLog() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for n in ["xcast_2026121509.log", "xcast_2026121510.log", "wmp_2026121511.log"] {
            try Data().write(to: dir.appendingPathComponent(n))
        }
        #expect(TencentMicWatch.newest(in: dir)?.lastPathComponent == "xcast_2026121510.log")
    }

    @MainActor @Test func followsTheLogAndForgetsAfterTheMeeting() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("xcast_2026121510.log")
        try Data("ENC-audio-out: state:runing,srctype:mic\n".utf8).write(to: log)
        let states = States()
        let w = TencentMicWatch(folder: dir)
        w.onChange = { states.all.append($0) }
        let t0 = Date()
        w.poll(now: t0)
        func add(_ s: String) throws {
            let h = try FileHandle(forWritingTo: log)
            h.seekToEndOfFile()
            h.write(Data(s.utf8))
            try h.close()
        }
        try add("on_set_hid_control_mute:1\nENC-audio-out: st")
        w.poll(now: t0.addingTimeInterval(1))
        try add("ate:idle,srctype:mic\n")
        w.poll(now: t0.addingTimeInterval(2))
        try add("on_set_hid_control_mute:0\n")
        w.poll(now: t0.addingTimeInterval(3))
        w.poll(now: t0.addingTimeInterval(3 + TencentMicWatch.stale))
        try await Task.sleep(for: .milliseconds(50))
        #expect(states.all == [nil, false, true, nil])
    }

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

@MainActor private final class States: @unchecked Sendable {
    var all: [Bool?] = []
}
