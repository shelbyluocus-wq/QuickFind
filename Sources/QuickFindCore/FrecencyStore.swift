import Foundation

public struct FrecencyRecord: Codable, Sendable {
    public var count: Int
    public var lastOpenedAt: TimeInterval

    public init(count: Int, lastOpenedAt: TimeInterval) {
        self.count = count
        self.lastOpenedAt = lastOpenedAt
    }
}

/// Tracks frequently & recently opened items to personalize search ranking like Listary.
public final class FrecencyStore: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var records: [String: FrecencyRecord] = [:]

    public init(url: URL = AppSupportPaths.frecencyURL) {
        self.url = url
        self.records = Self.load(from: url)
    }

    public func recordOpen(path: String, now: TimeInterval = Date().timeIntervalSince1970) {
        lock.lock()
        var record = records[path] ?? FrecencyRecord(count: 0, lastOpenedAt: now)
        record.count += 1
        record.lastOpenedAt = now
        records[path] = record
        let snapshot = records
        lock.unlock()

        DispatchQueue.global(qos: .utility).async { [url] in
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    public func remove(path: String) {
        lock.lock()
        records.removeValue(forKey: path)
        let snapshot = records
        lock.unlock()

        DispatchQueue.global(qos: .utility).async { [url] in
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    public func scoresSnapshot(now: TimeInterval = Date().timeIntervalSince1970) -> [String: Int] {
        lock.lock()
        let copy = records
        lock.unlock()

        var scores: [String: Int] = [:]
        scores.reserveCapacity(copy.count)
        for (path, record) in copy {
            let ageDays = max(0, (now - record.lastOpenedAt) / 86_400.0)
            let decay: Double
            if ageDays < 1 {
                decay = 1.0
            } else if ageDays < 7 {
                decay = 0.8
            } else if ageDays < 30 {
                decay = 0.55
            } else {
                decay = 0.3
            }
            let score = Int(Double(min(record.count, 50) * 35 + 90) * decay)
            scores[path] = score
        }
        return scores
    }

    private static func load(from url: URL) -> [String: FrecencyRecord] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: FrecencyRecord].self, from: data) else {
            return [:]
        }
        return decoded
    }
}
