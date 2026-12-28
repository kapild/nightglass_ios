import Foundation

public struct Problem: LocalizedError {
    public let errorDescription: String?
    public init(_ description: String) { errorDescription = description }
}

public enum Pacific {
    public static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    public static func format(_ pattern: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = pattern
        return f
    }
    private static let dayFormat = format("yyyy-MM-dd")
    private static let clockFormat = format("HH:mm")
    private static let stampFormat = format("yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX")
    public static func stamp(_ date: Date) -> String { stampFormat.string(from: date) }
    public static func time(_ date: Date) -> String { clockFormat.string(from: date) }
    public static func day(_ date: Date) -> String { dayFormat.string(from: date) }
    public static func parseDay(_ s: String) -> Date? { dayFormat.date(from: String(s.prefix(10))) }
    public static func addDay(_ date: Date, _ n: Int = 1) -> Date {
        calendar.date(byAdding: .day, value: n, to: date)!
    }
    public static func night(_ date: Date) -> String {
        day(calendar.component(.hour, from: date) < 12 ? addDay(date, -1) : date)
    }
    public static func label(_ key: String) -> String {
        guard let d = parseDay(key) else { return key }
        let next = addDay(d)
        return format("MMM d").string(from: d) + "→"
            + format(calendar.isDate(d, equalTo: next, toGranularity: .month) ? "d" : "MMM d").string(from: next)
    }
    public static func window(_ key: String) -> DateInterval {
        let day = parseDay(key)!
        return DateInterval(
            start: calendar.date(bySettingHour: 18, minute: 0, second: 0, of: day)!,
            end: calendar.date(bySettingHour: 12, minute: 0, second: 0, of: addDay(day))!)
    }
    public static func minute(_ d: Date) -> Date {
        Date(timeIntervalSince1970: floor(d.timeIntervalSince1970 / 60) * 60)
    }
    private static let iso = ISO8601DateFormatter()
    private static let sub: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    public static func instant(_ s: String) -> Date? {
        let text = s.replacingOccurrences(of: " ", with: "T")
        return (text.contains(".") ? sub : iso).date(from: text)
    }
    // Refuse nonexistent or repeated times when no UTC offset was supplied.
    public static func local(_ s: String, formatter: DateFormatter) -> Date? {
        guard let d = formatter.date(from: s), formatter.string(from: d) == s else { return nil }
        for offset in [-3600.0, 3600.0] where formatter.string(from: d.addingTimeInterval(offset)) == s { return nil }
        return d
    }
}

public enum Metric: String, Codable, CaseIterable {
    case stage, estimate, heart, hrv, oxygen, respiratory, wrist, steps, flights, highHeart, dose
    case gyro, gravity, temperature, co2, humidity, absoluteHumidity, dewPoint, vpd
    case snore, loud, pause, maskOn, maskOff, mask, central, obstructive, pulse
    case ringOxygen, ringPulse, ringMotion
    case summary, aggregate, metadata, audio, other, recording
    public var unit: String {
        switch self {
        case .heart, .pulse, .ringPulse: return "bpm"
        case .hrv: return "ms"
        case .oxygen, .ringOxygen, .humidity: return "%"
        case .respiratory: return "/min"
        case .wrist, .temperature, .dewPoint: return "°F"
        case .co2: return "ppm"
        case .absoluteHumidity: return "g/m³"
        case .vpd: return "kPa"
        case .gyro: return "rad/s"
        case .pause, .central, .obstructive: return "s"
        case .snore, .loud: return "dB"
        default: return ""
        }
    }
}

public struct Reading: Codable, Hashable {
    public let kind: Metric
    public let start: Date
    public var end: Date?
    public let source: String
    public var label: String
    public var value: Double?
    public var extra: [String: String]
    public init(
        _ kind: Metric, _ start: Date, _ source: String, _ label: String,
        _ value: Double? = nil, end: Date? = nil, extra: [String: String] = [:]
    ) {
        self.kind = kind
        self.start = start
        self.source = source
        self.label = label
        self.value = value
        self.end = end
        self.extra = extra
    }
    public var details: String {
        extra.keys.sorted().map { "\($0) = \(extra[$0]!)" }.joined(separator: " · ")
    }
    public var display: String {
        let v = value.map { String(format: "%.2f", $0) + " " + kind.unit } ?? ""
        return "\(label) \(v)".trimmingCharacters(in: .whitespaces)
    }
    public var stageName: String {
        let s = label.lowercased().filter(\.isLetter)
        if s.contains("awake") || s == "wake" { return "Awake" }
        if s.contains("inbed") { return "In bed" }
        if s.contains("deep") { return "Deep" }
        if s.contains("core") || s.contains("light") { return "Core" }
        if s.contains("rem") { return "REM" }
        if s.contains("asleep") || s == "sleep" { return "Asleep" }
        return "Unknown"
    }
    public var blockage: Bool {
        ["yes", "true", "1", "y"].contains((extra["Likely Full Airway Blockage"] ?? "").lowercased())
    }
    public var auxiliary: Bool { [.summary, .aggregate, .metadata, .audio].contains(kind) }
}

public struct Batch {
    public var rows: [Reading] = []
    public var warnings: [String] = []
    public init(_ values: [Reading] = []) { rows = values }
    public mutating func append(_ batch: Batch) {
        rows += batch.rows
        warnings += batch.warnings
    }
}

public struct Notes: Codable, Equatable {
    public var alcohol = "", medications = "", caffeine = "", other = ""
    public var stress: Int?
    public var cpap: Bool?
    public init() {}
}

public enum HealthMapper {
    public static func stage(_ code: Int, from: Date, to: Date, device: String) -> Reading? {
        let names = [0: "In bed", 1: "Asleep unspecified", 2: "Awake", 3: "Core", 4: "Deep", 5: "REM"]
        guard let name = names[code], to > from else { return nil }
        return Reading(.stage, from, "Health · " + device, name, end: to)
    }
    public static func quantity(_ k: Metric, from: Date, to: Date, device: String, label: String, value: Double)
        -> Reading
    {
        Reading(
            k, from, "Health · " + device, label, k == .oxygen ? value * 100 : value,
            end: to > from ? to : nil)
    }
}

public protocol CSVSource {
    func read(_ url: URL) throws -> Batch
}
public protocol PAPSource {
    func events(for night: String) throws -> [Reading]
}
