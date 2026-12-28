import Foundation

/// A Shortcuts automation supplies its own app label. No URL, tab or browser history is requested.
public struct PhoneEvent: Codable, Hashable, Sendable, Identifiable {
    public enum Action: String, Codable, Sendable { case opened, closed }
    public let app: String
    public let action: Action
    public let date: Date
    public var id: Self { self }

    public init(_ name: String, _ action: Action, at date: Date) throws {
        let trimmed = name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !trimmed.isEmpty, trimmed.count <= 80, !trimmed.contains("://") else {
            throw Problem("Enter a short app name such as Chrome.")
        }
        let known = [
            "Chrome", "YouTube", "Books", "Messages", "Safari", "Instagram", "Reddit",
            "WhatsApp", "Facebook", "Gmail", "X", "TikTok", "Kindle", "Mail", "Netflix",
        ]
        let normalized = trimmed.lowercased() == "google chrome" ? "Chrome" : trimmed
        self.app = known.first { $0.lowercased() == normalized.lowercased() } ?? normalized
        self.action = action
        self.date = date
    }

    static func ordered(_ a: Self, _ b: Self) -> Bool {
        if a.date != b.date { return a.date < b.date }
        if a.action != b.action { return a.action == .closed }
        return a.app < b.app
    }
}

extension Timeline {
    /// Match the source used for the hypnogram. Never fall back to In bed, an estimate or movement.
    public var firstRecordedSleep: Date? {
        stages.first { record in
            guard let end = record.end, end > record.start else { return false }
            return ["Core", "Deep", "REM", "Asleep"].contains(record.stageName)
        }?.start
    }
}

/// Recorded app-open intervals in the 3,600 elapsed seconds before the first asleep stage.
public struct PhoneUsage: Sendable {
    public struct Session: Identifiable, Sendable {
        public let app: String
        public let span: DateInterval
        public let clippedStart: Bool
        public let clippedEnd: Bool
        public var id: Date { span.start }
    }
    public struct Total: Identifiable, Sendable {
        public let app: String
        public let duration: TimeInterval
        public let count: Int
        public var id: String { app }
    }
    public let window: DateInterval
    public let sessions: [Session]
    public let totals: [Total]
    public let unmatched: Int
    public let overlap: Bool
    public var duration: TimeInterval? {
        sessions.isEmpty ? nil : sessions.reduce(0) { $0 + $1.span.duration }
    }

    public init(sleep: Date, events: [PhoneEvent]) {
        let start = sleep.addingTimeInterval(-3600)
        window = DateInterval(start: start, end: sleep)
        var pending = [String: (date: Date, nextOpen: Date?)]()
        var ambiguousOpens = Set<Date>()
        var labels = [String: String]()
        var missing = 0
        var results = [Session]()
        var conflict = false
        func inside(_ date: Date) -> Bool { date >= start && date < sleep }
        // Pair first, then clip. Open and close may straddle midnight or either end of the hour.
        for event in Set(events).sorted(by: PhoneEvent.ordered) {
            let key = event.app.lowercased()
            if labels[key] == nil { labels[key] = event.app }
            if event.action == .opened {
                for (other, info) in pending where other != key && info.nextOpen == nil {
                    if info.date == event.date { ambiguousOpens.insert(event.date) }
                    pending[other] = (info.date, event.date)
                }
                if let prior = pending.updateValue((event.date, nil), forKey: key), inside(prior.date) {
                    missing += 1
                }
                continue
            }
            guard let prior = pending.removeValue(forKey: key), event.date > prior.date else {
                if inside(event.date) { missing += 1 }
                continue
            }
            let left = max(prior.date, start)
            var right = min(event.date, sleep)
            guard left < right else { continue }
            if ambiguousOpens.contains(prior.date) {
                conflict = true
                continue
            }
            // An app switch ends attribution even if its own closing event never arrives.
            if let limit = prior.nextOpen, limit < right {
                if limit >= start { conflict = true }
                right = limit
            }
            guard left < right else { continue }
            results.append(
                Session(
                    app: labels[key] ?? event.app, span: DateInterval(start: left, end: right),
                    clippedStart: prior.date < start, clippedEnd: right < event.date))
        }
        missing += pending.values.filter { inside($0.date) }.count
        unmatched = missing

        // Ordering by the opening instant matters when automations finish out of order.
        sessions = results.sorted { $0.span.start < $1.span.start }
        overlap = conflict
        let grouped = Dictionary(grouping: sessions, by: \.app)
        totals = grouped.map { name, items in
            Total(app: name, duration: items.reduce(0) { $0 + $1.span.duration }, count: items.count)
        }.sorted { $0.duration == $1.duration ? $0.app < $1.app : $0.duration > $1.duration }
    }

    /// Icon groups use point spacing only. The colored bars always retain their time coordinates.
    public func iconGroups(width: Double, spacing: Double = 28) -> [[Session]] {
        guard width > 0 else { return [] }
        var groups = [[Session]]()
        func position(_ s: Session) -> Double {
            let mid = s.span.start.timeIntervalSince(window.start) + s.span.duration / 2
            return min(max(0, width - 11), max(11, mid * width / window.duration))
        }
        for session in sessions {
            if let last = groups.last?.last, position(session) - position(last) < spacing {
                groups[groups.count - 1].append(session)
            } else {
                groups.append([session])
            }
        }
        return groups
    }
}

/// App Intents and the UI use the same actor in the app process. Files are separate from the
/// sensor import library, so re-reading Health and replacing a CPAP night cannot erase events.
public actor PhoneJournal {
    private let root: URL
    public init(root: URL) { self.root = root }

    private func file(_ day: Date) -> URL {
        root.appendingPathComponent(Pacific.day(day) + ".json")
    }
    private func read(_ day: Date) throws -> [PhoneEvent] {
        let url = file(day)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([PhoneEvent].self, from: Data(contentsOf: url))
    }
    public func record(_ event: PhoneEvent) throws {
        var events = try read(event.date)
        guard !events.contains(event) else { return }
        events.append(event)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(events).write(to: file(event.date), options: .atomic)
    }
    public func usage(before sleep: Date) throws -> PhoneUsage {
        let days = [-1, 0, 1].map { Pacific.addDay(sleep, $0) }
        let events = try days.flatMap { try read($0) }
        return PhoneUsage(sleep: sleep, events: events)
    }
    public func recent(now: Date = Date()) throws -> [PhoneEvent] {
        let yesterday = Pacific.addDay(now, -1)
        let events = try read(now) + read(yesterday)
        return Array(events.sorted(by: PhoneEvent.ordered).suffix(12).reversed())
    }
}
