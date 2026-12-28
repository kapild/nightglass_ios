import Foundation

public enum Stat: String, CaseIterable, Codable {
    case bed = "In bed"
    case sleep = "Total sleep"
    case awake = "Awake"
    case rem = "REM"
    case core = "Core / Light"
    case deep = "Deep"
    case unspecified = "Asleep unspecified"
    case wakes = "Wake-ups & candidates"
    case longest = "Longest wake / candidate"
    case snoring = "Snoring share"
    case pauses = "Pauses"
    case cpap = "Mask on"
    case heart = "Mean heart rate"
    case ringMean = "O2Ring S · mean SpO₂"
    case ringMinimum = "O2Ring S · lowest SpO₂"
    case ringBelow = "O2Ring S · below 90%"
    case temperature = "Mean room"
    public func display(_ value: Double?) -> String {
        guard let v = value else { return "—" }
        switch self {
        case .heart: return String(format: "%.1f bpm", v)
        case .temperature: return String(format: "%.1f °F", v)
        case .snoring, .ringMean: return String(format: "%.1f%%", v)
        case .ringMinimum: return String(format: "%.0f%%", v)
        case .ringBelow: return "\(Int(v)) s"
        case .wakes, .pauses: return String(Int(v))
        default:
            let sec = Int(v.rounded())
            return sec < 3600 ? "\(sec/60)m \(sec%60)s" : "\(sec/3600)h \((sec%3600)/60)m"
        }
    }
}

private func unionSeconds(_ records: [Reading], in range: DateInterval? = nil) -> Double? {
    var last = Date.distantPast
    var total = 0.0
    var seen = false
    for r in records.sorted(by: { $0.start < $1.start }) {
        guard let end = r.end else { continue }
        let a = max(r.start, last, range?.start ?? .distantPast)
        let b = min(end, range?.end ?? .distantFuture)
        if b > a {
            total += b.timeIntervalSince(a)
            last = b
            seen = true
        }
    }
    return seen ? total : nil
}

public struct Summary: Codable, Identifiable {
    public let id: String
    public var values: [Stat: Double] = [:]
    public var sources: [String] = []
    public init(_ night: Timeline) {
        id = night.key
        let steps: [(Stat, String)] = [
            (.bed, "In bed"), (.awake, "Awake"), (.core, "Core"), (.rem, "REM"), (.deep, "Deep"),
            (.unspecified, "Asleep"),
        ]
        for (k, label) in steps {
            let input = label == "In bed" ? night.raw.filter { $0.kind == .stage } : night.stages
            values[k] = unionSeconds(input.filter { $0.stageName == label })
        }
        values[.sleep] = unionSeconds(
            night.stages.filter { ["Core", "Deep", "REM", "Asleep"].contains($0.stageName) })
        if night.stages.contains(where: { !["In bed", "Unknown"].contains($0.stageName) })
            || night.available.contains(.gyro)
        {
            values[.wakes] = Double(night.wakes.count)
            values[.longest] = night.wakes.map(\.duration).max()
        }
        values[.cpap] = unionSeconds(night.mask)
        let readings = night.raw.filter { $0.start >= night.bounds.start && $0.start < night.bounds.end }
        if let src = night.stages.first?.source {
            sources.append("Sleep · " + src)
        } else {
            sources.append("No stage interval. Sample means use the displayed recording bounds.")
        }
        for (metric, k) in [(Metric.heart, Stat.heart), (.temperature, .temperature)] {
            let samples = readings.filter { $0.kind == metric }
            let names = Set(samples.map(\.source)).sorted()
            if let src = names.first(where: { $0.hasPrefix("Health") && $0.localizedCaseInsensitiveContains("Watch") }
            ) ?? names.first {
                let vals = samples.filter { $0.source == src }.compactMap(\.value)
                values[k] = vals.average
                sources.append("\(k.rawValue) · \(src) · \(vals.count) samples")
            }
        }
        if night.ring.count > 0 {
            values[.ringMean] = night.ring.mean
            values[.ringMinimum] = night.ring.minimum
            values[.ringBelow] = Double(night.ring.secondsBelow)
            sources.append("O2Ring S · full recording · \(night.ring.count) valid one-second oxygen samples, including any awake time.")
        }
        let coverage = night.raw.filter { $0.kind == .recording }
        let pauses = night.raw.filter { $0.kind == .pause }
        if !pauses.isEmpty || !coverage.isEmpty { values[.pauses] = Double(pauses.count) }
        let snore = night.raw.filter { $0.kind == .snore }
        if let total = unionSeconds(coverage), snore.allSatisfy({ $0.end != nil && $0.end! > $0.start }) {
            // Intersect event intervals with the union of known recordings.
            var pieces: [Reading] = []
            for r in snore {
                for c in coverage {
                    let a = max(r.start, c.start)
                    let b = min(r.end!, c.end!)
                    if b > a { pieces.append(Reading(.snore, a, r.source, r.label, end: b)) }
                }
            }
            values[.snoring] = 100 * (unionSeconds(pieces) ?? 0) / total
            sources.append("SnoreTimeline · share of recorded seconds")
        } else {
            for r in night.raw where r.kind == .summary {
                if let field = r.extra.first(where: {
                    ["snoring (%)", "snoring share (%)", "snoring percentage", "snoring percent", "snoring %"]
                        .contains($0.key.lowercased())
                }),
                    let n = Double(field.value.replacingOccurrences(of: "%", with: "")), (0...100).contains(n)
                {
                    values[.snoring] = n
                    sources.append("SnoreTimeline · " + field.key)
                    break
                }
            }
        }
    }
}

public enum Export {
    static func line(_ fields: [String]) -> String {
        fields.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ",") + "\r\n"
    }
    public static func csv(_ t: Timeline, notes: Notes? = nil) -> String {
        let metrics = Metric.allCases.filter { t.available.contains($0) }
        var header = [
            "Pacific", "wake_start", "snore_count", "loud_count", "pause_count", "gyro_mean_rad_s", "gyro_max_rad_s",
            "gyro_observed_seconds", "large_move",
        ]
        let hasRing = t.ring.count > 0
        if hasRing { header += ["ring_spo2_min_pct", "ring_spo2_valid_s", "ring_spo2_below_90_s"] }
        let columns = metrics.map { $0.rawValue + ($0.unit.isEmpty ? "" : "_" + $0.unit) }
        var csv = line(header + columns + ["observations_json", "notes_json"])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Pacific.stamp(date))
        }
        for (i, m) in t.minutes.enumerated() {
            var fields = [
                Pacific.stamp(m.id),
                t.wakes.filter { Pacific.minute($0.id) == m.id }.map { Pacific.stamp($0.id) + " " + $0.origin }
                    .joined(separator: " | "),
            ]
            for k in [Metric.snore, .loud, .pause] {
                let matches = m.matches(k)
                fields.append(matches.isEmpty ? "" : String(matches.filter { $0.extra["count"] != "0" }.count))
            }
            let gyro = m.first(.gyro)
            fields += [
                gyro?.extra["intensity rad/s"] ?? "", gyro?.value.map { String($0) } ?? "",
                gyro?.extra["observed s"] ?? "", gyro == nil ? "" : String(m.big),
            ]
            if hasRing {
                let levels = m.matches(.ringOxygen).compactMap(\.value)
                if let lowest = levels.min() {
                    fields += [String(lowest), String(levels.count), String(levels.filter { $0 < RingReport.threshold }.count)]
                } else {
                    fields += ["", "", ""]
                }
            }
            for k in metrics {
                fields.append(m.matches(k).map { r in r.value.map { String($0) } ?? r.label }.joined(separator: "|"))
            }
            fields.append(
                m.readings.isEmpty ? "" : String(decoding: (try? encoder.encode(m.readings)) ?? Data(), as: UTF8.self)
            )
            if i == 0, let notes {
                fields.append(String(decoding: (try? encoder.encode(notes)) ?? Data(), as: UTF8.self))
            } else {
                fields.append("")
            }
            csv += line(fields)
        }
        return csv
    }
}
