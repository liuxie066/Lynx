import Foundation

public enum ScanLogLevel: String, Codable, Equatable, Sendable {
    case info
    case warn
    case error
}

public struct ScanLogPolicy: Equatable, Sendable {
    public var maxFileBytes: Int
    public var retentionDays: Int
    public var maxTotalBytes: Int

    public init(
        maxFileBytes: Int = 2 * 1024 * 1024,
        retentionDays: Int = 30,
        maxTotalBytes: Int = 20 * 1024 * 1024
    ) {
        let clampedFile = max(1024, maxFileBytes)
        self.maxFileBytes = clampedFile
        self.retentionDays = max(0, retentionDays)
        self.maxTotalBytes = max(clampedFile, maxTotalBytes)
    }
}

public struct ScanLogEntry: Codable, Equatable, Sendable {
    public var timestamp: String
    public var level: ScanLogLevel
    public var event: String
    public var market: String?
    public var message: String
    public var details: [String: String]?

    public init(
        timestamp: String,
        level: ScanLogLevel,
        event: String,
        market: String? = nil,
        message: String,
        details: [String: String]? = nil
    ) {
        self.timestamp = timestamp
        self.level = level
        self.event = event
        self.market = market
        self.message = message
        self.details = details?.isEmpty == true ? nil : details
    }
}

public struct ScanLogStats: Codable, Equatable, Sendable {
    public var directory: String
    public var fileCount: Int
    public var totalBytes: Int64
    public var maxFileBytes: Int
    public var retentionDays: Int
    public var maxTotalBytes: Int

    public init(
        directory: String,
        fileCount: Int,
        totalBytes: Int64,
        maxFileBytes: Int,
        retentionDays: Int,
        maxTotalBytes: Int
    ) {
        self.directory = directory
        self.fileCount = fileCount
        self.totalBytes = totalBytes
        self.maxFileBytes = maxFileBytes
        self.retentionDays = retentionDays
        self.maxTotalBytes = maxTotalBytes
    }
}

/// Thread-safe JSONL scan/connection logger with per-file size rotation and age + total-size pruning.
/// Logging failures never surface as application or market-data errors.
public final class ScanLogger: @unchecked Sendable {
    private static let filePrefix = "scan-"
    private static let fileSuffix = ".jsonl"
    private static let periodicPruneInterval: TimeInterval = 3600

    public let directory: URL?
    public let policy: ScanLogPolicy
    private let timeZone: TimeZone
    private let lock = NSLock()
    private var lastPruneDay: String?
    private var lastPruneAt: Date?

    public init(
        directory: URL?,
        policy: ScanLogPolicy = ScanLogPolicy(),
        timeZone: TimeZone = .current
    ) {
        self.directory = directory
        self.policy = policy
        self.timeZone = timeZone
    }

    public func log(
        level: ScanLogLevel = .info,
        event: String,
        market: Market? = nil,
        message: String,
        details: [String: String]? = nil,
        now: Date = Date()
    ) {
        guard let directory else { return }
        let entry = ScanLogEntry(
            timestamp: formatTimestamp(now),
            level: level,
            event: event,
            market: market?.rawValue,
            message: message,
            details: details
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard var line = try? encoder.encode(entry) else { return }
        line.append(0x0A)

        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let day = formatDay(now)
            let activeURL = directory.appendingPathComponent("\(Self.filePrefix)\(day)\(Self.fileSuffix)")
            var rotated = false

            if fm.fileExists(atPath: activeURL.path) {
                let currentSize = (try? fm.attributesOfItem(atPath: activeURL.path)[.size] as? NSNumber)?.intValue ?? 0
                if currentSize > 0 && currentSize + line.count > policy.maxFileBytes {
                    let archiveURL = nextArchiveURL(in: directory, day: day, now: now, fm: fm)
                    try fm.moveItem(at: activeURL, to: archiveURL)
                    rotated = true
                }
            }

            if !fm.fileExists(atPath: activeURL.path) {
                fm.createFile(atPath: activeURL.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: activeURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)

            let shouldPrune = rotated
                || lastPruneDay != day
                || lastPruneAt.map { now.timeIntervalSince($0) >= Self.periodicPruneInterval } ?? true
            if shouldPrune {
                pruneLocked(in: directory, now: now, activeName: activeURL.lastPathComponent, fm: fm)
                lastPruneDay = day
                lastPruneAt = now
            }
        } catch {
            // Diagnostics logging must never disrupt scanning or persistence.
        }
    }

    public func prune(now: Date = Date()) {
        guard let directory else { return }
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return }
        let day = formatDay(now)
        let activeName = "\(Self.filePrefix)\(day)\(Self.fileSuffix)"
        pruneLocked(in: directory, now: now, activeName: activeName, fm: fm)
        lastPruneDay = day
        lastPruneAt = now
    }

    public func recent(
        limit: Int = 50,
        market: Market? = nil,
        level: ScanLogLevel? = nil,
        eventPrefix: String? = nil
    ) -> [ScanLogEntry] {
        guard let directory else { return [] }
        let clampedLimit = max(1, min(limit, 200))

        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        let files = managedFilesLocked(in: directory, fm: fm)
        guard !files.isEmpty else { return [] }

        let decoder = JSONDecoder()
        let marketFilter = market?.rawValue
        let prefixFilter = eventPrefix?.trimmingCharacters(in: .whitespacesAndNewlines)
        var collected: [ScanLogEntry] = []
        collected.reserveCapacity(min(clampedLimit, 64))

        for file in files.reversed() {
            guard let data = try? Data(contentsOf: file.url),
                  let text = String(data: data, encoding: .utf8) else { continue }
            for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true).reversed() {
                guard let lineData = rawLine.data(using: .utf8),
                      let entry = try? decoder.decode(ScanLogEntry.self, from: lineData) else { continue }
                if let marketFilter, entry.market != marketFilter { continue }
                if let level, entry.level != level { continue }
                if let prefixFilter, !prefixFilter.isEmpty, !entry.event.hasPrefix(prefixFilter) { continue }
                collected.append(entry)
                if collected.count >= clampedLimit {
                    return collected.reversed()
                }
            }
        }
        return collected.reversed()
    }

    public func stats() -> ScanLogStats {
        guard let directory else {
            return ScanLogStats(
                directory: "",
                fileCount: 0,
                totalBytes: 0,
                maxFileBytes: policy.maxFileBytes,
                retentionDays: policy.retentionDays,
                maxTotalBytes: policy.maxTotalBytes
            )
        }
        lock.lock()
        defer { lock.unlock() }
        let files = managedFilesLocked(in: directory, fm: FileManager.default)
        let total = files.reduce(Int64(0)) { $0 + $1.size }
        return ScanLogStats(
            directory: directory.path,
            fileCount: files.count,
            totalBytes: total,
            maxFileBytes: policy.maxFileBytes,
            retentionDays: policy.retentionDays,
            maxTotalBytes: policy.maxTotalBytes
        )
    }

    // MARK: - Private

    private struct ManagedLogFile {
        let url: URL
        let name: String
        let day: String
        let isActive: Bool
        let timePart: String
        let seq: Int
        let size: Int64

        var sortKey: (String, Int, String, Int) {
            (day, isActive ? 1 : 0, timePart, seq)
        }
    }

    private func pruneLocked(in directory: URL, now: Date, activeName: String, fm: FileManager) {
        let files = managedFilesLocked(in: directory, fm: fm)
        guard !files.isEmpty else { return }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let cutoffDate = calendar.date(byAdding: .day, value: -policy.retentionDays, to: calendar.startOfDay(for: now)) ?? now
        let cutoffDay = formatDay(cutoffDate)

        var survivors: [ManagedLogFile] = []
        for file in files {
            if file.day < cutoffDay && file.name != activeName {
                try? fm.removeItem(at: file.url)
            } else {
                survivors.append(file)
            }
        }

        var totalBytes = survivors.reduce(Int64(0)) { $0 + $1.size }
        let limit = Int64(policy.maxTotalBytes)
        for file in survivors where totalBytes > limit {
            if file.name == activeName && survivors.count == 1 { break }
            if file.name == activeName { continue }
            if (try? fm.removeItem(at: file.url)) != nil {
                totalBytes -= file.size
            }
        }
    }

    private func managedFilesLocked(in directory: URL, fm: FileManager) -> [ManagedLogFile] {
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        var result: [ManagedLogFile] = []
        for name in names {
            guard let parsed = parseFileName(name) else { continue }
            let url = directory.appendingPathComponent(name)
            let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            result.append(ManagedLogFile(
                url: url,
                name: name,
                day: parsed.day,
                isActive: parsed.isActive,
                timePart: parsed.timePart,
                seq: parsed.seq,
                size: size
            ))
        }
        return result.sorted { $0.sortKey < $1.sortKey }
    }

    private func parseFileName(_ name: String) -> (day: String, isActive: Bool, timePart: String, seq: Int)? {
        guard name.hasPrefix(Self.filePrefix), name.hasSuffix(Self.fileSuffix) else { return nil }
        let stem = String(name.dropFirst(Self.filePrefix.count).dropLast(Self.fileSuffix.count))
        guard stem.count >= 10 else { return nil }
        let day = String(stem.prefix(10))
        guard isValidDay(day) else { return nil }
        if stem.count == 10 {
            return (day, true, "", 0)
        }
        let remainder = String(stem.dropFirst(10))
        guard remainder.hasPrefix("-") else { return nil }
        let parts = remainder.dropFirst().split(separator: "-")
        guard !parts.isEmpty, parts.count <= 2 else { return nil }
        let timePart = String(parts[0])
        guard timePart.count == 6, timePart.allSatisfy(\.isNumber) else { return nil }
        let seq: Int
        if parts.count == 2 {
            guard let parsedSeq = Int(parts[1]), parsedSeq >= 0 else { return nil }
            seq = parsedSeq
        } else {
            seq = 0
        }
        return (day, false, timePart, seq)
    }

    private func nextArchiveURL(in directory: URL, day: String, now: Date, fm: FileManager) -> URL {
        let timePart = formatTime(now)
        var seq = 1
        while true {
            let suffix = String(format: "%03d", seq)
            let candidate = directory.appendingPathComponent("\(Self.filePrefix)\(day)-\(timePart)-\(suffix)\(Self.fileSuffix)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            seq += 1
        }
    }

    private func isValidDay(_ value: String) -> Bool {
        guard value.utf8.count == 10 else { return false }
        let formatter = dayFormatter()
        guard let date = formatter.date(from: value) else { return false }
        return formatter.string(from: date) == value
    }

    private func dayFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        f.isLenient = false
        return f
    }

    private func formatDay(_ date: Date) -> String {
        dayFormatter().string(from: date)
    }

    private func formatTime(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = "HHmmss"
        return f.string(from: date)
    }

    private func formatTimestamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = timeZone
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }
}
