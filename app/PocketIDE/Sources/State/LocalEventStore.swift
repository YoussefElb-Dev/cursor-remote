import Foundation

/// Local append-only event store tracking per-session `lastSeq` for zero-gap, zero-duplicate resume.
public final class LocalEventStore {
    private let baseDir: URL
    private let queue = DispatchQueue(label: "com.pocketide.eventstore", qos: .utility)
    private var highWaterMarks: [String: UInt64] = [:]
    private var seenSeqs: [String: Set<UInt64>] = [:]
    private let hwmURL: URL

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.baseDir = appSupport.appendingPathComponent("PocketIDE/events", isDirectory: true)
        self.hwmURL = baseDir.appendingPathComponent("high_water_marks.json")
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: hwmURL),
           let decoded = try? JSONDecoder().decode([String: UInt64].self, from: data) {
            self.highWaterMarks = decoded
        }
    }

    /// Returns true if the event is new (not a duplicate) and advances the session's `lastSeq`.
    public func acceptIfNew(_ envelope: WireEnvelope) -> Bool {
        guard !envelope.sid.isEmpty, envelope.seq > 0 else { return true }
        return queue.sync {
            var seen = seenSeqs[envelope.sid] ?? []
            if seen.contains(envelope.seq) {
                return false
            }
            let currentMax = highWaterMarks[envelope.sid] ?? 0
            if envelope.seq <= currentMax && seen.isEmpty {
                // Already persisted from a prior app launch.
                return false
            }
            seen.insert(envelope.seq)
            if seen.count > 4096 {
                let floor = envelope.seq > 2048 ? envelope.seq - 2048 : 0
                seen = seen.filter { $0 >= floor }
            }
            seenSeqs[envelope.sid] = seen
            if envelope.seq > currentMax {
                highWaterMarks[envelope.sid] = envelope.seq
                persistHWMLocked()
            }
            appendLogLocked(envelope)
            return true
        }
    }

    public func lastSeq(for sid: String) -> UInt64 {
        queue.sync { highWaterMarks[sid] ?? 0 }
    }

    public func allHighWaterMarks() -> [String: UInt64] {
        queue.sync { highWaterMarks }
    }

    public func resetSession(_ sid: String) {
        queue.sync {
            highWaterMarks.removeValue(forKey: sid)
            seenSeqs.removeValue(forKey: sid)
            let logFile = baseDir.appendingPathComponent("\(sid).jsonl")
            try? FileManager.default.removeItem(at: logFile)
            persistHWMLocked()
        }
    }

    private func persistHWMLocked() {
        if let data = try? JSONEncoder().encode(highWaterMarks) {
            try? data.write(to: hwmURL, options: .atomic)
        }
    }

    private func appendLogLocked(_ envelope: WireEnvelope) {
        guard let line = try? JSONEncoder().encode(envelope) else { return }
        var payload = line
        payload.append(0x0A)
        let fileURL = baseDir.appendingPathComponent("\(envelope.sid).jsonl")
        if FileManager.default.fileExists(atPath: fileURL.path),
           let handle = try? FileHandle(forWritingTo: fileURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: payload)
            try? handle.close()
        } else {
            try? payload.write(to: fileURL, options: .atomic)
        }
    }
}
