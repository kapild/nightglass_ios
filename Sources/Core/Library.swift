import Foundation

/// Group by the original import path, so Watch data exported by SnoreTimeline
/// remains distinct from a direct Apple Health read.
public enum NightSource: String, Codable, CaseIterable {
    case health, snore, motion, cpap, room, oximeter

    public init(_ r: Reading) {
        switch r.source {
        case let s where s.hasPrefix("SnoreTimeline"): self = .snore
        case let s where s.hasPrefix("Health ·"): self = .health
        case "iPhone X · Sensor Logger": self = .motion
        case "Meter Pro": self = .room
        case "Pulse oximeter", O2Ring.source: self = .oximeter
        case "ResMed · myAir": self = .cpap
        default:
            switch r.kind {
            case .gyro, .gravity: self = .motion
            case .maskOn, .maskOff, .mask, .central, .obstructive: self = .cpap
            case .temperature, .co2, .humidity, .dewPoint, .vpd, .absoluteHumidity: self = .room
            case .snore, .loud, .pause, .recording, .estimate: self = .snore
            case .oxygen, .pulse: self = .oximeter
            default: self = .health
            }
        }
    }
}

public struct NightInventory: Codable, Equatable {
    public private(set) var counts: [NightSource: [Metric: Int]] = [:]
    public init(_ rows: [Reading]) {
        // Count stored records once, before expanding intervals into display minutes.
        for row in rows where !row.auxiliary {
            counts[NightSource(row), default: [:]][row.kind, default: 0] += 1
        }
    }
    public func count(_ source: NightSource, metric: Metric? = nil) -> Int {
        guard let group = counts[source] else { return 0 }
        if let metric { return group[metric] ?? 0 }
        return group.values.reduce(0, +)
    }
    public func total(_ metric: Metric? = nil) -> Int {
        NightSource.allCases.reduce(0) { $0 + count($1, metric: metric) }
    }
}

public struct NightMonth {
    public let first: Date
    public let keys: [String]
    public let leadingBlanks: Int

    public init(containing date: Date) {
        let calendar = Pacific.calendar
        let start = calendar.dateInterval(of: .month, for: date)!.start
        first = start
        leadingBlanks = calendar.component(.weekday, from: start) - 1
        keys = calendar.range(of: .day, in: .month, for: start)!.map {
            Pacific.day(Pacific.addDay(start, $0 - 1))
        }
    }

    public func shifted(by months: Int) -> NightMonth {
        NightMonth(containing: Pacific.calendar.date(byAdding: .month, value: months, to: first)!)
    }
}

public actor Library {
    public let root: URL
    public init(root: URL) { self.root = root }
    private func url(_ key: String, _ suffix: String) -> URL { root.appendingPathComponent(key + "." + suffix) }
    private func load<T: Decodable>(_ key: String, _ suffix: String, _ type: T.Type) throws -> T? {
        let file = url(key, suffix)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: file))
    }
    private func save<T: Encodable>(_ data: T, _ key: String, _ suffix: String) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(data).write(to: url(key, suffix), options: .atomic)
    }
    public func notes(_ key: String) throws -> Notes { try load(key, "notes", Notes.self) ?? Notes() }
    public func log(_ notes: Notes, for key: String) throws {
        try save(notes, key, "notes")
        if !FileManager.default.fileExists(atPath: url(key, "stats").path) {
            try save(Summary(Timeline(key, [])), key, "stats")
        }
    }
    public func history() throws -> [Summary] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "stats" }
            .compactMap { try load($0.deletingPathExtension().lastPathComponent, "stats", Summary.self) }
            .sorted { $0.id > $1.id }
    }
    private func records(_ key: String) throws -> [Reading] { try load(key, "night", [Reading].self) ?? [] }
    public func night(_ key: String) throws -> Timeline { Timeline(key, try records(key)) }
    /// Build the calendar index lazily for older installs, one evening at a time.
    public func inventory(_ key: String) throws -> NightInventory {
        if let cached = try? load(key, "inventory", NightInventory.self) { return cached }
        let result = NightInventory(try records(key))
        if !result.counts.isEmpty { try save(result, key, "inventory") }
        return result
    }

    public func hiddenMetrics() -> Set<Metric> {
        (try? load("timeline", "visibility", Set<Metric>.self)) ?? []
    }

    public func saveHiddenMetrics(_ metrics: Set<Metric>) throws {
        try save(metrics, "timeline", "visibility")
    }

    private func store(_ rows: [Reading], key: String) throws {
        // Cluster positions and recovery fields may be revised in overlapping weekly reports.
        // Keep the most recently imported event with the same source, type and original instant.
        struct EventKey: Hashable {
            let source: String
            let label: String
            let instant: Date
        }
        var events = [EventKey: Reading]()
        // One measurement per channel per ring second. An overlapping export
        // can update the value but a missing field never erases a valid sample.
        struct RingKey: Hashable {
            let instant: Date
            let kind: Metric
        }
        var ring = [RingKey: Reading]()
        var other = Set<Reading>()
        for row in rows {
            if row.source == O2Ring.source {
                // Reminder-only rows and motion carry the same flags for a second.
                let kind: Metric = row.kind == .other ? .ringMotion : row.kind
                let key = RingKey(instant: row.start, kind: kind)
                if row.kind != .other || ring[key]?.kind != .ringMotion { ring[key] = row }
            } else if [.snore, .loud, .pause].contains(row.kind), row.source.hasPrefix("SnoreTimeline") {
                let time = row.extra["Timestamp"].flatMap(Pacific.instant) ?? row.start
                events[EventKey(source: row.source, label: row.label, instant: time)] = row
            } else {
                other.insert(row)
            }
        }
        let unique = Array(other) + Array(events.values) + Array(ring.values)
        try save(unique, key, "night")
        try save(Summary(Timeline(key, unique)), key, "stats")
        try save(NightInventory(unique), key, "inventory")
    }
    public func merge(_ rows: [Reading]) throws -> [String] {
        let grouped = Dictionary(grouping: rows, by: { Pacific.night($0.start) })
        for (key, batch) in grouped {
            try store(try records(key) + batch, key: key)
        }
        return grouped.keys.sorted()
    }
    public func replacePAP(_ rows: [Reading], for key: String) throws {
        let other = try records(key).filter { $0.source != "ResMed · myAir" }
        try store(other + rows, key: key)
    }
    public func importFile(_ url: URL, keepAudio: Bool) throws -> ([String], [String]) {
        let importer = FileImport(audioFolder: keepAudio ? root.appendingPathComponent("Audio") : nil)
        let batch = try importer.read(url)
        return (try merge(batch.rows), batch.warnings)
    }
}

extension Minute {
    public func excluding(_ hidden: Set<Metric>) -> Minute {
        guard !hidden.isEmpty else { return self }
        return Minute(id: id, readings: readings.filter { !hidden.contains($0.kind) })
    }
}
