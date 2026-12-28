import Foundation
import SensorIO

private func key(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
private func number(_ text: String) -> Double? {
    guard let v = Double(text), v.isFinite else { return nil }
    return v
}
private struct Fields {
    let raw: [String: String]
    let indexed: [String: String]
    init(_ headers: [String], _ values: [String]) {
        raw = Dictionary(zip(headers, values).filter { !$0.1.isEmpty }, uniquingKeysWith: { a, _ in a })
        indexed = Dictionary(raw.map { (key($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
    }
    func get(_ names: String...) -> String {
        for name in names { if let v = indexed[key(name)] { return v } }
        return ""
    }
}

private enum CSV {
    static func scan(_ url: URL, _ receive: (Fields) throws -> Void) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var header = [String]()
        var row = [String]()
        var field = [UInt8]()
        var quoted = false
        var afterQuote = false
        var line = 0
        func finishField() {
            row.append(String(decoding: field, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            field.removeAll(keepingCapacity: true)
        }
        func finishRow() throws {
            finishField()
            line += 1
            defer { row.removeAll(keepingCapacity: true) }
            if row.allSatisfy(\.isEmpty) { return }
            if header.isEmpty {
                header = row
                return
            }
            guard row.count == header.count else { throw Problem("Column count differs at row \(line).") }
            try receive(Fields(header, row))
        }
        var first = true
        while var chunk = try input.read(upToCount: 65536), !chunk.isEmpty {
            if first && chunk.starts(with: [239, 187, 191]) { chunk.removeFirst(3) }
            first = false
            for b in chunk {
                if field.count > 1_048_576 || row.count > 512 { throw Problem("Oversized CSV field or row.") }
                if quoted {
                    if b == 34 {
                        quoted = false
                        afterQuote = true
                    } else {
                        field.append(b)
                    }
                } else {
                    if b == 34 {
                        if afterQuote { field.append(b) }
                        quoted = true
                    } else if b == 44 {
                        finishField()
                    } else if b == 10 {
                        try finishRow()
                    } else if b != 13 {
                        field.append(b)
                    }
                    afterQuote = false
                }
            }
        }
        if quoted { throw Problem("Unclosed CSV quotation.") }
        if !field.isEmpty || !row.isEmpty { try finishRow() }
    }
}

public struct Oximeter: CSVSource {
    public init() {}
    public func read(_ url: URL) throws -> Batch {
        var batch = Batch()
        var skipped = 0
        try CSV.scan(url) { r in
            guard let t = Pacific.instant(r.get("Timestamp", "Time")) else {
                skipped += 1
                return
            }
            let before = batch.rows.count
            if let v = number(r.get("SpO2", "SpO2(%)")), (0...100).contains(v) {
                batch.rows.append(Reading(.oxygen, t, "Pulse oximeter", "SpO2", v))
            }
            if let v = number(r.get("Pulse", "Pulse bpm", "bpm")), v > 0 {
                batch.rows.append(Reading(.pulse, t, "Pulse oximeter", "Pulse", v))
            }
            if batch.rows.count == before { skipped += 1 }
        }
        if skipped > 0 { batch.warnings.append("Oximeter · \(skipped) rows missing a usable time or value.") }
        return batch
    }
}

/// O2Ring S uses local wall time without an offset. Do not guess the repeated
/// fall-back hour or infer a measurement from a reminder or motion reading.
public struct O2Ring: CSVSource {
    public static let source = "O2Ring S"
    public init() {}

    fileprivate static func recognizes(_ url: URL) throws -> Bool {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let prefix = try file.read(upToCount: 1024) ?? Data()
        let header = String(decoding: prefix.prefix { $0 != 10 && $0 != 13 }, as: UTF8.self)
        let names = Set(header.components(separatedBy: ",").map(key))
        return names.isSuperset(of: ["time", "oxygenlevel", "pulserate", "motion"])
    }

    public func read(_ url: URL) throws -> Batch {
        let shortDate = Pacific.format("HH:mm:ss MMM d yyyy")
        let paddedDate = Pacific.format("HH:mm:ss MMM dd yyyy")
        var batch = Batch()
        var badTime = 0, gaps = 0, pulseGaps = 0
        try CSV.scan(url) { row in
            let stamp = row.get("Time")
            guard let t = Pacific.local(stamp, formatter: shortDate) ?? Pacific.local(stamp, formatter: paddedDate)
            else {
                badTime += 1
                return
            }
            if let n = number(row.get("Oxygen Level")), n > 0, n <= 100 {
                batch.rows.append(Reading(.ringOxygen, t, Self.source, "Oxygen Level", n))
            } else { gaps += 1 }
            if let n = number(row.get("Pulse Rate")), n > 0, n < 255 {
                batch.rows.append(Reading(.ringPulse, t, Self.source, "Pulse Rate", n))
            } else { pulseGaps += 1 }
            var flags = [String: String]()
            for field in ["O2 Reminder", "PR Reminder"] {
                let value = row.get(field)
                if !value.isEmpty { flags[field] = value }
            }
            let motion = number(row.get("Motion")).flatMap { $0 >= 0 ? $0 : nil }
            if let motion {
                batch.rows.append(Reading(.ringMotion, t, Self.source, "Motion", motion, extra: flags))
            } else if !flags.isEmpty {
                batch.rows.append(Reading(.other, t, Self.source, "Reminders", extra: flags))
            }
        }
        if badTime > 0 { batch.warnings.append("O2Ring S · \(badTime) invalid or ambiguous Pacific timestamps skipped.") }
        if gaps + pulseGaps > 0 {
            batch.warnings.append("O2Ring S · \(gaps) missing oxygen and \(pulseGaps) missing pulse readings. Gaps left blank.")
        }
        return batch
    }
}

private final class MotionBox {
    let gyro: Bool
    let dedicated: Bool
    var weakGravity = 0
    var rows = [Reading]()
    init(_ gyro: Bool, dedicated: Bool) {
        self.gyro = gyro
        self.dedicated = dedicated
    }
    func emit(_ s: NGSecond) {
        let t = Date(timeIntervalSince1970: Double(s.second))
        let src = "iPhone X · Sensor Logger"
        var info = ["samples": String(s.count)]
        if gyro {
            info["mean rad/s"] = String(s.mean)
            rows.append(Reading(.gyro, t, src, "Gyroscope max", s.peak, extra: info))
        } else if s.x.isFinite {
            if !dedicated && !(7.5...12.0).contains(s.mean) { weakGravity += 1 }
            info["mean magnitude"] = String(s.mean)
            info["x"] = String(s.x)
            info["y"] = String(s.y)
            info["z"] = String(s.z)
            let name = dedicated ? "Gravity · mean direction" : "Accelerometer · mean direction"
            rows.append(Reading(.gravity, t, src, name, extra: info))
        }
    }
}

public struct FileImport {
    public var oximeter: any CSVSource
    public var audioFolder: URL?
    public init(audioFolder: URL? = nil, oximeter: any CSVSource = Oximeter()) {
        self.audioFolder = audioFolder
        self.oximeter = oximeter
    }
    public func read(_ url: URL) throws -> Batch {
        let batch: Batch
        if url.pathExtension.lowercased() == "zip" {
            batch = try archive(url)
        } else {
            var records = try csv(url, name: url.lastPathComponent)
            records.rows.removeAll { $0.kind == .recording }
            batch = records
        }
        guard !batch.rows.isEmpty || !batch.warnings.isEmpty else {
            throw Problem("No supported records in \(url.lastPathComponent).")
        }
        return batch
    }

    private func archive(_ url: URL) throws -> Batch {
        guard let cursor = ng_open(url.path) else { throw Problem("Unable to open ZIP.") }
        defer { ng_close(cursor) }
        var name = [CChar](repeating: 0, count: 4096)
        var batch = Batch()
        var metadata = [[String: String]]()
        var completeEvents = false
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        while true {
            let status = ng_next(cursor, &name, 4096)
            if status == 0 { break }
            guard status == 1 else { throw Problem("Invalid ZIP directory.") }
            let path = String(cString: name)
            let leaf = (path as NSString).lastPathComponent
            let normalized = key(leaf)
            if path.contains("__MACOSX") || leaf.hasPrefix(".") || normalized.contains("uncalibrated") { continue }
            if leaf.lowercased().hasSuffix(".mov"), let folder = audioFolder,
                let part = path.split(separator: "/").dropLast().last,
                let day = Pacific.parseDay(String(part))
            {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                let filename = Pacific.day(day) + "-" + leaf
                let target = folder.appendingPathComponent(filename)
                if !fm.fileExists(atPath: target.path) {
                    guard ng_copy(cursor, temp.path, 4_294_967_296) == 0 else {
                        throw Problem("Audio extraction failed.")
                    }
                    try fm.moveItem(at: temp, to: target)
                }
                batch.rows.append(Reading(.audio, Pacific.window(Pacific.day(day)).start, "SnoreTimeline", filename))
                continue
            }
            guard
                [
                    "gyroscopecsv", "accelerometercsv", "gravitycsv", "metadatacsv", "detectedeventscsv",
                    "nightlysummariescsv",
                    "sleepstagescsv", "watchbiometricssamplescsv", "watchbiometricsaggregatescsv", "oximetercsv",
                ].contains(normalized) || (normalized.hasPrefix("o2ring") && normalized.hasSuffix("csv"))
            else { continue }
            guard ng_copy(cursor, temp.path, 1_073_741_824) == 0 else {
                throw Problem("Cannot extract \(leaf). Check ZIP integrity and storage.")
            }
            if normalized == "metadatacsv" {
                try CSV.scan(temp) { metadata.append($0.raw) }
            } else {
                let part = try csv(temp, name: leaf)
                if normalized == "detectedeventscsv" { completeEvents = part.warnings.isEmpty }
                batch.append(part)
            }
        }
        if !completeEvents { batch.rows.removeAll { $0.kind == .recording } }
        if let first = batch.rows.first(where: { $0.kind == .gyro || $0.kind == .gravity }) {
            for info in metadata {
                batch.rows.append(Reading(.metadata, first.start, first.source, "Metadata", extra: info))
            }
        }
        return batch
    }

    private func csv(_ url: URL, name: String) throws -> Batch {
        let file = key(name)
        if file.contains("uncalibrated") {
            var b = Batch()
            b.warnings = ["Ignored \(name)"]
            return b
        }
        if ["gyroscopecsv", "accelerometercsv", "gravitycsv"].contains(file) {
            let box = MotionBox(file == "gyroscopecsv", dedicated: file == "gravitycsv")
            var invalid: Int32 = 0
            let rc = ng_reduce(
                url.path, Unmanaged.passUnretained(box).toOpaque(),
                { ptr, s in
                    Unmanaged<MotionBox>.fromOpaque(ptr!).takeUnretainedValue().emit(s)
                }, &invalid)
            guard rc == 0 else { throw Problem("\(name) · expected ordered epoch nanoseconds and x, y, z (\(rc)).") }
            var result = Batch(box.rows)
            if box.weakGravity > box.rows.count / 2 {
                result.warnings.append(
                    "Accelerometer magnitude often differs from Earth gravity in m/s². Check units and whether gravity was removed. Mean directions may only reflect motion. Use Gravity.csv if available."
                )
            }
            if invalid > 0 { result.warnings.append("\(name) · skipped \(invalid) invalid lines.") }
            return result
        }
        if try O2Ring.recognizes(url) { return try O2Ring().read(url) }
        if file.contains("oximeter") || file.contains("spo2") { return try oximeter.read(url) }
        let fmt = Pacific.format("MMM d, yyyy h:mm:ss a")
        var batch = Batch()
        var skipped = 0
        try CSV.scan(url) { r in
            let before = batch.rows.count
            defer { if batch.rows.count == before { skipped += 1 } }
            if r.indexed.keys.contains("temperaturecelsiusc") || r.indexed.keys.contains("co2ppm") {
                let wall = r.get("Timestamp").replacingOccurrences(of: "\u{202F}", with: " ")
                guard let time = Pacific.local(wall, formatter: fmt) else { return }
                let fields: [(String, Metric)] = [
                    ("Temperature_Celsius(°C)", .temperature), ("CO2(ppm)", .co2),
                    ("Relative_Humidity(%)", .humidity), ("Absolute_Humidity(g/m³)", .absoluteHumidity),
                    ("DPT_Celsius(°C)", .dewPoint), ("VPD(kPa)", .vpd),
                ]
                for (label, k) in fields {
                    if let v = number(r.get(label)) {
                        batch.rows.append(
                            Reading(
                                k, time, "Meter Pro", label, k == .temperature || k == .dewPoint ? v * 1.8 + 32 : v))
                    }
                }
                return
            }
            let source = r.get("Source", "Device")
            let src = "SnoreTimeline" + (source.isEmpty ? "" : " · " + source)
            let timestamp = r.get(
                "Timestamp", "Start Time", "Start", "Start Date", "Sleep Start", "Recording Start", "Start Timestamp",
                "Recording Start Time", "Session Start", "Start DateTime")
            let end = Pacific.instant(
                r.get(
                    "End Time", "End", "End Date", "Sleep End", "Recording End", "End Timestamp",
                    "Recording End Time", "Session End", "End DateTime"))
            if file == "nightlysummariescsv" || file == "watchbiometricsaggregatescsv" {
                let date = r.get("Night", "Date", "Night Date", "Session Date", "Sleep Date")
                guard
                    let start = Pacific.instant(timestamp) ?? Pacific.instant(date)
                        ?? Pacific.parseDay(date).map({ Pacific.window(Pacific.day($0)).start })
                else { return }
                let summary = file == "nightlysummariescsv"
                batch.rows.append(Reading(summary ? .summary : .aggregate, start, src, name, extra: r.raw))
                if summary,
                    let t = Pacific.instant(
                        r.get("Recording Start", "Recording Start Time", "Start Time", "Session Start")),
                    let e = end, e > t
                {
                    batch.rows.append(Reading(.recording, t, src, "Recording", end: e))
                }
                return
            }
            guard let t = Pacific.instant(timestamp) else { return }
            switch file {
            case "detectedeventscsv":
                let label = r.get("Type")
                let k: Metric =
                    ["snoring": .snore, "loudsound": .loud, "breathingdisruption": .pause][key(label)] ?? .other
                if k == .other { batch.warnings.append("Unknown event type · " + label) }
                let time = k == .pause ? Pacific.instant(r.get("Silence Start")) ?? t : t
                let duration = number(r.get("Silence Duration (s)")).flatMap { $0 >= 0 && $0 < 86400 ? $0 : nil }
                let stop = k == .pause ? duration.map { time.addingTimeInterval($0) } : end
                batch.rows.append(
                    Reading(
                        k, time, src, label, k == .pause ? duration : number(r.get("Peak dB")), end: stop,
                        extra: r.raw))
            case "sleepstagescsv":
                guard let e = end, e > t else { return }
                let label = r.get("Stage", "Sleep Stage", "Value")
                let provider = (source + " " + r.get("Stage Source", "Provider")).lowercased()
                if !label.isEmpty {
                    let watch = ["watch", "health", "apple", "hk"].contains(where: provider.contains)
                    batch.rows.append(Reading(watch ? .stage : .estimate, t, src, label, end: e, extra: r.raw))
                }
                for (k, value) in [
                    (Metric.stage, r.get("Watch Stage", "Apple Watch", "Apple Watch Stage")),
                    (.estimate, r.get("App Stage", "Estimated Stage", "App Estimate")),
                ] where !value.isEmpty {
                    batch.rows.append(Reading(k, t, src, value, end: e, extra: r.raw))
                }
            case "watchbiometricssamplescsv":
                guard var v = number(r.get("Value")) else { return }
                let label = r.get("Metric")
                let unit = r.get("Unit").lowercased()
                let id = key(label)
                var k: Metric = .other
                if id.contains("hrv") || id.contains("variability") || id.contains("sdnn") {
                    k = .hrv
                    if ["s", "sec", "seconds"].contains(unit) { v *= 1000 }
                } else if id.contains("heartrate") || id == "hr" {
                    k = .heart
                } else if id.contains("oxygen") || id.contains("spo2") {
                    k = .oxygen
                    if unit == "fraction" || unit == "1" { v *= 100 }
                } else if id.contains("respir") {
                    k = .respiratory
                } else if id.contains("temperature") {
                    k = .wrist
                    if unit.contains("c") { v = v * 1.8 + 32 }
                }
                batch.rows.append(Reading(k, t, src, label, v, extra: r.raw))
            default: throw Problem("Unknown CSV. Keep the original filename, or use Oximeter.csv.")
            }
        }
        if skipped > 0 {
            batch.warnings.append("\(name) · \(skipped) rows missing usable values or unambiguous times.")
        }
        return batch
    }
}
