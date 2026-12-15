import Foundation

final class TencentMicWatch: @unchecked Sendable {
    static let logs = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Containers/com.tencent.meeting/Data/Library/Global/Logs", isDirectory: true)
    static let stale: TimeInterval = 10
    static let backlog: UInt64 = 256 * 1024

    var onChange: (@MainActor (Bool?) -> Void)?
    private let queue = DispatchQueue(label: "cicada.tencent-mic")
    private let folder: URL
    private var timer: DispatchSourceTimer?
    private var file: URL?
    private var offset: UInt64 = 0
    private var rest = Data()
    private var open: Bool?
    private var seen = Date.distantPast
    private var looked = Date.distantPast
    private var published: Bool??
    private var caughtUp = false

    init(folder: URL = TencentMicWatch.logs) { self.folder = folder }

    static func signal(_ text: String) -> Bool? {
        var out: Bool?
        text.enumerateLines { line, _ in
            if let r = line.range(of: "on_set_hid_control_mute:") {
                switch line[r.upperBound...].first {
                case "0": out = true
                case "1": out = false
                default: break
                }
            } else if let r = line.range(of: "ENC-audio-out: state:") {
                let state = line[r.upperBound...].prefix { $0.isLetter }
                if state == "idle" { out = false } else if state.hasPrefix("run") { out = true }
            }
        }
        return out
    }

    static func newest(in folder: URL) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix("xcast_") && $0.hasSuffix(".log") }.sorted().last.map { folder.appendingPathComponent($0) }
    }

    func start() {
        queue.async { [weak self] in
            guard let self, self.timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now(), repeating: 0.5)
            t.setEventHandler { [weak self] in self?.poll() }
            self.timer = t
            t.resume()
        }
    }

    func stop() {
        queue.async {
            self.timer?.cancel()
            self.timer = nil
            self.file = nil
            self.open = nil
            self.rest = Data()
            self.publish(nil)
        }
    }

    func poll(now: Date = Date()) {
        if file == nil || now.timeIntervalSince(looked) >= 5 {
            looked = now
            let latest = Self.newest(in: folder)
            if latest != file {
                file = latest
                rest = Data()
                caughtUp = false
                let size = latest.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? UInt64 } ?? 0
                offset = size > Self.backlog ? size - Self.backlog : 0
            }
        }
        if let file, let h = try? FileHandle(forReadingFrom: file) {
            let size = (try? h.seekToEnd()) ?? 0
            if size < offset { offset = 0; rest = Data() }
            try? h.seek(toOffset: offset)
            let data = (try? h.readToEnd()) ?? Data()
            try? h.close()
            offset += UInt64(data.count)
            var chunk = rest + data
            if let nl = chunk.lastIndex(of: 10) {
                rest = Data(chunk[chunk.index(after: nl)...])
                chunk = Data(chunk[..<nl])
                if let s = Self.signal(String(decoding: chunk, as: UTF8.self)) {
                    open = s
                    if caughtUp { seen = now }
                }
            } else {
                rest = chunk
            }
            caughtUp = true
        }
        publish(now.timeIntervalSince(seen) < Self.stale ? open : nil)
    }

    private func publish(_ state: Bool?) {
        guard published != .some(state) else { return }
        published = .some(state)
        let cb = onChange
        DispatchQueue.main.async { MainActor.assumeIsolated { cb?(state) } }
    }
}
