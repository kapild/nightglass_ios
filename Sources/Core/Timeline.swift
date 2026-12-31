import Foundation

public struct Minute: Identifiable {
    public let id: Date
    public var readings = [Reading]()
    public func matches(_ k: Metric) -> [Reading] { readings.filter { $0.kind == k } }
    public func first(_ k: Metric) -> Reading? { readings.first { $0.kind == k } }
    public var big: Bool { (first(.gyro)?.value ?? 0) >= Timeline.bigMove }
    public var groups: [String] {
        let grouped = Dictionary(grouping: readings, by: { $0.source + " · " + $0.label })
        return grouped.keys.sorted().map { name in
            let items = grouped[name]!
            let one = items[0]
            let values = items.compactMap(\.value)
            var result = name
            if let lo = values.min(), let hi = values.max() {
                result += " " + String(format: "%.2f", lo)
                if hi != lo { result += "–" + String(format: "%.2f", hi) }
                result += " " + one.kind.unit
            }
            if items.count > 1 { result += " ×\(items.count)" }
            if items.contains(where: \.blockage) { result += " · Likely Full Airway Blockage" }
            if [.gyro, .gravity].contains(one.kind) { result += " · " + one.details }
            return result
        }
    }

    mutating func reduce() {
        let gyros = matches(.gyro)
        let allDirections = matches(.gravity)
        let dedicated = allDirections.filter { $0.label.hasPrefix("Gravity") }
        let gravity = dedicated.isEmpty ? allDirections : dedicated
        if !gyros.isEmpty || !gravity.isEmpty {
            readings.removeAll { $0.kind == .gyro || $0.kind == .gravity }
            if let first = gyros.first {
                let avg = gyros.compactMap { Double($0.extra["mean rad/s"] ?? "") }.average
                var info = ["observed s": String(gyros.count)]
                if let avg { info["intensity rad/s"] = String(format: "%.5f", avg) }
                readings.append(
                    Reading(.gyro, id, first.source, first.label, gyros.compactMap(\.value).max(), extra: info))
            }
            if let last = gravity.last {
                var info = ["observed s": String(gravity.count)]
                for axis in ["x", "y", "z", "mean magnitude"] {
                    if let a = gravity.compactMap({ Double($0.extra[axis] ?? "") }).average {
                        info[axis] = String(format: "%.4f", a)
                    }
                }
                readings.append(Reading(.gravity, id, last.source, last.label, extra: info))
            }
        }
        // Count event starts once. Unknown recording coverage never implies a zero.
        if first(.recording) != nil {
            for k in [Metric.snore, .loud, .pause] where first(k) == nil {
                readings.append(
                    Reading(k, id, "SnoreTimeline", "No starts during recorded portion", extra: ["count": "0"]))
            }
        }
    }
}

extension Array where Element == Double {
    var average: Double? { isEmpty ? nil : reduce(0, +) / Double(count) }
}
public struct Wake: Identifiable {
    public let id: Date
    public var end: Date
    public var origin: String
    public var duration: Double { end.timeIntervalSince(id) }
}

/// Descriptive review of the ring recording, including time outside Watch stages.
/// Only one-second samples from the ring qualify. Never infer time across a gap.
public struct RingReport {
    public static let threshold = 90.0

    public struct Low: Identifiable {
        public let id: Date
        public fileprivate(set) var samples: Int
        public fileprivate(set) var minimum: Double
        public fileprivate(set) var motion = false
        public var end: Date { id.addingTimeInterval(Double(samples)) } // exclusive
    }

    public let lows: [Low]
    public let count: Int
    public let mean: Double?
    public let minimum: Double?
    public let secondsBelow: Int
    public let reminders: Int
    private let events: [Reading]

    /// Input is ordered by Timeline. The library merges repeated exports by channel and second.
    init(_ rows: [Reading]) {
        var motion = Set<Date>()
        var flags = 0
        var context = [Reading]()
        for r in rows {
            if r.kind == .ringMotion || (r.kind == .other && r.source == O2Ring.source) {
                if r.kind == .ringMotion, let value = r.value, value > 0 { motion.insert(r.start) }
                if r.extra["O2 Reminder"] == "1" { flags += 1 }
            } else if r.kind == .central || r.kind == .obstructive || r.kind == .pause {
                context.append(r)
            }
        }
        events = context
        reminders = flags
        var dips = [Low]()
        var sum = 0.0, least = Double.infinity
        var n = 0, below = 0
        var last: Date?
        for r in rows where r.kind == .ringOxygen {
            guard let value = r.value, value > 0, value <= 100, last != r.start else { continue }
            last = r.start
            n += 1
            sum += value
            least = min(least, value)
            guard value < Self.threshold else { continue }
            below += 1
            if let prev = dips.last, prev.end == r.start {
                let i = dips.count - 1
                dips[i].samples += 1
                dips[i].minimum = min(prev.minimum, value)
                if motion.contains(r.start) { dips[i].motion = true }
            } else {
                dips.append(Low(id: r.start, samples: 1, minimum: value, motion: motion.contains(r.start)))
            }
        }
        lows = dips
        count = n
        secondsBelow = below
        mean = n == 0 ? nil : sum / Double(n)
        minimum = n == 0 ? nil : least
    }

    /// Source labels within a short inspection window. No causal matching.
    public func nearby(_ low: Low) -> [Reading] {
        let start = low.id.addingTimeInterval(-60)
        return events.filter { $0.start < low.end && ($0.start >= start || ($0.end ?? $0.start) > start) }
    }
}

public struct Timeline {
    public static let bigMove = 0.12
    public let key: String
    public let raw: [Reading]
    public let start, end: Date
    public let minutes: [Minute]
    public let ring: RingReport
    // At whole-night scale each minute occupies about one pixel. Cache only
    // distinct levels for each ring channel there. Keep all samples for zoom and export.
    public let overview: [Minute]
    public let wakes: [Wake]
    public let warnings: [String]
    public let stages: [Reading]
    public let highlights: SleepHighlights
    public let mask: [Reading]
    public let available: Set<Metric>
    public let bounds: DateInterval
    public let observed: [Reading]

    public init(_ key: String, _ records: [Reading]) {
        self.key = key
        let sorted = records.sorted {
            $0.start == $1.start ? $0.kind.rawValue < $1.kind.rawValue : $0.start < $1.start
        }
        raw = sorted
        var alerts = [String]()
        let sleep = sorted.filter { $0.kind == .stage && $0.end != nil }
        let providers = Dictionary(grouping: sleep, by: \.source)
        func rank(_ name: String) -> Int {
            let health = name.hasPrefix("Health")
            let watch = name.lowercased().contains("watch")
            return health && watch ? 3 : watch || name.hasPrefix("SnoreTimeline") ? 2 : 1
        }
        let withSleep = providers.keys.filter { name in
            providers[name]!.contains { $0.stageName != "In bed" }
        }
        let primary = (withSleep.isEmpty ? Array(providers.keys) : withSleep).sorted().max { rank($0) < rank($1) }
        let selected = primary.flatMap { providers[$0] } ?? []
        stages = selected
        if providers.count > 1 {
            alerts.append("Sleep totals use \(primary!). Other stage sources remain in minute details.")
        }
        let pap = sorted.filter { $0.kind == .maskOn || $0.kind == .maskOff }
        var spans = [Reading]()
        var on: Reading?
        for item in pap {
            if item.kind == .maskOn {
                if on != nil { alerts.append("Consecutive Mask on entries. Earlier interval omitted.") }
                on = item
            } else if let previous = on, previous.start < item.start {
                spans.append(Reading(.mask, previous.start, previous.source, "Mask on period", end: item.start))
                on = nil
            } else {
                alerts.append("Mask off without an earlier Mask on.")
            }
        }
        if on != nil { alerts.append("Mask on has no matching Mask off. Duration unknown.") }
        mask = spans
        highlights = SleepHighlights(stages: selected, allStages: sleep, masks: spans)
        let window = Pacific.window(key)
        let sampled = sorted.filter { !$0.auxiliary }
        let markers: Set<Metric> = [
            .stage, .estimate, .recording, .gyro, .gravity, .maskOn, .maskOff, .central, .obstructive, .snore, .loud,
            .pause, .pulse, .ringOxygen, .ringPulse, .ringMotion,
        ]
        let anchors = sampled.filter { markers.contains($0.kind) }
        let reference = !selected.isEmpty ? selected : anchors
        let a = reference.first?.start ?? window.start
        let b = reference.map { $0.end ?? $0.start.addingTimeInterval(1) }.max() ?? window.end
        let interval = DateInterval(start: a, end: max(a.addingTimeInterval(1), b))
        bounds = interval
        // Keep data outside the Watch interval visible, especially clocks that may disagree.
        let minTime = anchors.first?.start ?? window.start
        let maxTime = anchors.map { $0.end ?? $0.start }.max() ?? window.end.addingTimeInterval(-1)
        let left = Pacific.minute(minTime.addingTimeInterval(anchors.isEmpty ? 0 : -300))
        let right = Pacific.minute(
            min(maxTime, left.addingTimeInterval(26 * 3600)).addingTimeInterval(anchors.isEmpty ? 60 : 180))
        start = left
        end = right
        let active = (sampled + spans).filter { ($0.end ?? $0.start) >= left && $0.start < right }
        observed = active
        ring = RingReport(active)
        available = Set(active.map(\.kind))
        var bins = (0..<max(1, Int(right.timeIntervalSince(left) / 60))).map {
            Minute(id: left.addingTimeInterval(Double($0) * 60))
        }
        for r in active {
            let i = max(0, Int(floor(r.start.timeIntervalSince(left) / 60)))
            let single = [
                Metric.snore, .loud, .pause, .steps, .flights, .highHeart, .dose, .heart, .hrv, .wrist, .respiratory,
                .oxygen,
            ].contains(r.kind)
            let upper = single ? i + 1 : max(i + 1, Int(ceil((r.end ?? r.start).timeIntervalSince(left) / 60)))
            if i < bins.count { for j in i..<min(upper, bins.count) { bins[j].readings.append(r) } }
        }
        for i in bins.indices { bins[i].reduce() }
        minutes = bins
        overview = bins.map { bin in
            var levels = [Metric: Set<Double>]()
            let readings = bin.readings.filter { row in
                switch row.kind {
                case .ringOxygen, .ringPulse, .ringMotion:
                    guard let value = row.value else { return false }
                    return levels[row.kind, default: []].insert(value).inserted
                default: return true
                }
            }
            return Minute(id: bin.id, readings: readings)
        }
        var wake = selected.filter { $0.stageName == "Awake" }.map {
            Wake(id: $0.start, end: $0.end!, origin: $0.source + " · " + $0.label)
        }
        // Movement is a separate candidate. Require 10 consecutive observed, active seconds.
        var run: [Reading] = []
        func finish() {
            if run.count >= 10 {
                wake.append(
                    Wake(
                        id: run[0].start, end: run.last!.start.addingTimeInterval(1),
                        origin: "iPhone X · sustained motion (candidate)"))
            }
            run.removeAll(keepingCapacity: true)
        }
        for r in sampled where r.kind == .gyro {
            if let last = run.last, r.start.timeIntervalSince(last.start) != 1 { finish() }
            if (Double(r.extra["mean rad/s"] ?? "") ?? 0) >= 0.025 { run.append(r) } else { finish() }
        }
        finish()
        var merged = [Wake]()
        for w in wake.sorted(by: { $0.id < $1.id }) {
            if var prev = merged.last, prev.end >= w.id {
                merged.removeLast()
                prev.end = max(prev.end, w.end)
                if !prev.origin.contains(w.origin) { prev.origin += " + " + w.origin }
                merged.append(prev)
            } else {
                merged.append(w)
            }
        }
        wakes = merged
        if !reference.isEmpty {
            let grouped = Dictionary(grouping: sampled, by: \.source)
            for (name, rows) in grouped {
                if let first = rows.first, let last = rows.map({ $0.end ?? $0.start }).max(),
                    last < a || first.start > b
                {
                    alerts.append("\(name) · no overlap with the reference interval. Check date and clock.")
                }
            }
            if !selected.isEmpty {
                for name in providers.keys where name != primary {
                    let other = providers[name]!
                    if let head = other.first, let tail = other.last?.end {
                        let lead = head.start.timeIntervalSince(a)
                        let lag = tail.timeIntervalSince(b)
                        if abs(lead) > 300 && abs(lead - lag) < 120 {
                            alerts.append(
                                "\(name) · stage boundaries differ by about \(Int(lead/60)) minutes. Check the clocks."
                            )
                        }
                    }
                }
                for k in [Metric.gyro, .gravity, .recording, .estimate, .ringOxygen] {
                    let data = sampled.filter { $0.kind == k }
                    if let first = data.first, let last = data.last {
                        let delta = first.start.timeIntervalSince(a)
                        let tail = (last.end ?? last.start).timeIntervalSince(b)
                        if abs(delta) >= 1200 && abs(delta - tail) <= 900 {
                            alerts.append(
                                "\(first.source) · \(first.label) boundaries differ from sleep stages by about \(Int(delta/60)) min. Check alignment."
                            )
                        }
                    }
                }
            }
        }
        if sampled.contains(where: { $0.kind == .gravity }) && !sampled.contains(where: { $0.kind == .gyro }) {
            alerts.append(
                "Only accelerometer data. Direction is shown in details. Movement intensity needs Gyroscope.csv.")
        }
        warnings = Array(Set(alerts)).sorted()
    }
    public func index(_ time: Date) -> Int { min(minutes.count - 1, max(0, Int(time.timeIntervalSince(start) / 60))) }
    public func context(_ wake: Wake) -> [Minute] {
        let lower = wake.id.addingTimeInterval(-300)
        var bins = (0..<7).map { Minute(id: lower.addingTimeInterval(Double($0) * 60)) }
        for item in observed where item.start < wake.id.addingTimeInterval(120) && (item.end ?? item.start) >= lower {
            let start = Int(floor(item.start.timeIntervalSince(lower) / 60))
            let range = [Metric.stage, .estimate, .recording, .mask, .central, .obstructive].contains(item.kind)
            let stop =
                range ? max(start + 1, Int(ceil((item.end ?? item.start).timeIntervalSince(lower) / 60))) : start + 1
            if max(0, start) < min(7, stop) {
                for i in max(0, start)..<min(7, stop) { bins[i].readings.append(item) }
            }
        }
        for i in bins.indices { bins[i].reduce() }
        return bins
    }
}

/// The face uses Pacific wall time. Selection and durations keep absolute instants.
public struct WakeClock {
    public enum Stage: String, CaseIterable {
        case awake = "Awake", rem = "REM", core = "Core", deep = "Deep", asleep = "Asleep"
    }

    // Split at every change of evidence. Coalesce duplicate and adjacent samples
    // before projecting them onto the dial, keeping gaps and exact seconds intact.
    private struct Run {
        var interval: DateInterval
        let stages: [Stage]
        let wakeIndex: Int?
    }

    private static func runs(_ rows: [Reading], wakes: [DateInterval]) -> [Run] {
        var changes = [Date: [(Stage, Int)]]()
        for row in rows {
            guard let stage = Stage(rawValue: row.stageName), let end = row.end, end > row.start else { continue }
            changes[row.start, default: []].append((stage, 1))
            changes[end, default: []].append((stage, -1))
        }
        let times = changes.keys.sorted()
        var counts = [Stage: Int]()
        var result = [Run]()
        var wake = 0
        for (start, end) in zip(times, times.dropFirst()) {
            for (stage, delta) in changes[start] ?? [] { counts[stage, default: 0] += delta }
            var labels = Stage.allCases.filter { counts[$0, default: 0] > 0 }
            guard !labels.isEmpty else { continue }
            var index: Int?
            if labels.contains(.awake) {
                while wake < wakes.count && wakes[wake].end <= start { wake += 1 }
                index = wake
                labels = [.awake]
            } else if labels.count > 1 {
                // Unspecified sleep adds no information when there is a specific stage.
                labels.removeAll { $0 == .asleep }
            }
            if let last = result.last, last.stages == labels, last.interval.end == start {
                result[result.count - 1].interval = DateInterval(start: last.interval.start, end: end)
            } else {
                result.append(Run(interval: DateInterval(start: start, end: end), stages: labels, wakeIndex: index))
            }
        }
        return result
    }

    public struct Slice {
        public let interval: DateInterval
        public let stages: [Stage]
        public let startTurn: Double
        public let turns: Double
        public let wakeIndex: Int?

        func contains(_ turn: Double) -> Bool {
            // Keep a shared boundary on the new slice even after wrapping through 12.
            let epsilon = 8 * Double.ulpOfOne
            let offset = turn - startTurn
            let wrapped = offset < 0 ? offset + 1 : offset
            if wrapped <= epsilon || 1 - wrapped <= epsilon { return true }
            return wrapped < turns - epsilon
        }
    }

    public struct Face {
        public let span: DateInterval
        public let slices: [Slice]

        public func slice(at turn: Double) -> Slice? {
            let position = turn - floor(turn)
            return slices.first { $0.contains(position) }
        }

        /// A turn runs clockwise from 12 o'clock. Allow a small touch target for very short events.
        public func wake(at turn: Double, tolerance: Double = 0) -> Int? {
            let position = turn - floor(turn)
            var candidate: Int?
            var closest = tolerance
            for slice in slices {
                guard let i = slice.wakeIndex else { continue }
                if slice.contains(position) { return i }
                let delta = abs(position - slice.startTurn - slice.turns / 2)
                let distance = min(delta, abs(1 - delta)) - slice.turns / 2
                if tolerance > 0 && distance < closest {
                    closest = distance
                    candidate = i
                }
            }
            return candidate
        }
    }

    public let faces: [Face]
    public let wakes: [DateInterval]
    public let conflict: Bool
    public var span: DateInterval? {
        guard let first = faces.first, let last = faces.last else { return nil }
        return DateInterval(start: first.span.start, end: last.span.end)
    }

    public func wake(inMinute minute: Date, preferring index: Int? = nil) -> Int? {
        let next = minute.addingTimeInterval(60)
        func matches(_ i: Int) -> Bool { wakes[i].end > minute && wakes[i].start < next }
        if let index, wakes.indices.contains(index), matches(index) { return index }
        return wakes.indices.first(where: matches)
    }

    init(stages: [Reading], waking: [DateInterval], conflict: Bool) {
        self.conflict = conflict
        wakes = waking
        let runs = Self.runs(stages, wakes: waking)
        guard var start = runs.first?.interval.start, let end = runs.last?.interval.end else {
            faces = []
            return
        }
        let zone = Pacific.calendar.timeZone
        let cycle = 12.0 * 3600
        var pages = [Face]()
        // Never paint two different passes of the hour hand on top of each other.
        // Also split at an offset change so skipped and repeated hours stay unambiguous.
        while start < end {
            var limit = min(end, start.addingTimeInterval(cycle))
            if let transition = zone.nextDaylightSavingTimeTransition(after: start),
                transition > start, transition < limit
            {
                limit = transition
            }
            let offset = Double(zone.secondsFromGMT(for: start))
            var pieces = [Slice]()
            for run in runs {
                let left = max(start, run.interval.start)
                let right = min(limit, run.interval.end)
                guard right > left else { continue }
                let position = (left.timeIntervalSince1970 + offset).truncatingRemainder(dividingBy: cycle) / cycle
                pieces.append(
                    Slice(
                        interval: DateInterval(start: left, end: right), stages: run.stages,
                        startTurn: position < 0 ? position + 1 : position,
                        turns: right.timeIntervalSince(left) / cycle, wakeIndex: run.wakeIndex))
            }
            pages.append(Face(span: DateInterval(start: start, end: limit), slices: pieces))
            start = limit
        }
        faces = pages
    }
}

/// Only identified Watch stages anchor a bedtime window. A Watch export
/// can supply the stages even when the HealthKit read is unavailable.
public struct BedtimeEvidence {
    public enum Start: Equatable { case watchInBed, maskOn, firstStage }
    public let window: DateInterval
    public let basis: Start
    public let watchSource: String
    public let watchStart: Date
    public let firstSleep: Date?
    public let maskOn: Date?

    private static func fromWatch(_ item: Reading) -> Bool {
        if item.source.localizedCaseInsensitiveContains("watch") { return true }
        guard item.source.hasPrefix("SnoreTimeline") else { return false }
        return item.extra.contains { field, value in
            let name = field.lowercased().filter(\.isLetter)
            if ["watchstage", "applewatch", "applewatchstage"].contains(name) {
                return value == item.label
            }
            return ["provider", "stagesource"].contains(name) && value.localizedCaseInsensitiveContains("watch")
        }
    }

    init?(stages: [Reading], masks: [Reading]) {
        let watch = stages.filter { Self.fromWatch($0) && ($0.end ?? $0.start) > $0.start }
        let samples = watch.filter { WakeClock.Stage(rawValue: $0.stageName) != nil }
        guard let first = samples.first, let end = samples.compactMap(\.end).max() else { return nil }
        watchSource = first.source
        watchStart = first.start
        firstSleep = samples.first { $0.stageName != "Awake" }?.start

        // Work backwards from the first Watch stage through touching or
        // overlapping Watch In bed intervals. A separate earlier session cannot extend it.
        var inBed: Date?
        for row in watch.reversed() where row.stageName == "In bed" && row.start <= first.start {
            if let stop = row.end, stop >= (inBed ?? first.start) { inBed = row.start }
        }
        // A later mask restart, an earlier mask fitting and an unmatched Mask on
        // cannot move bedtime. Only use a paired interval active at the first stage.
        let mask = masks.last { $0.start <= first.start && ($0.end ?? $0.start) > first.start }
        maskOn = mask?.start
        if let inBed {
            basis = .watchInBed
            window = DateInterval(start: inBed, end: end)
        } else if let mask {
            basis = .maskOn
            window = DateInterval(start: mask.start, end: end)
        } else {
            basis = .firstStage
            window = DateInterval(start: first.start, end: end)
        }
    }
}

/// Duration math for the header readings. Intervals are half-open.
/// Compute once per loaded night so moving the cursor never rescans all samples.
public struct SleepHighlights {
    public let sleep: TimeInterval?
    public let deep: TimeInterval?
    public let awake: TimeInterval?
    public let wakeCount: Int?
    public let efficiency: Double?
    public let estimated: Bool
    public let clock: WakeClock
    /// Elapsed window, distinct from both total sleep and the sum of logged In bed intervals.
    public let bedtime: BedtimeEvidence?
    public var bedWindow: DateInterval? { bedtime?.window }
    public var timeInBed: TimeInterval? { bedWindow?.duration }
    public var deepShare: Double? {
        guard let deep, let sleep, sleep > 0 else { return nil }
        return deep / sleep
    }

    init(stages: [Reading], allStages: [Reading], masks: [Reading]) {
        func merged(_ rows: [Reading]) -> [DateInterval] {
            var result = [DateInterval]()
            // Timeline sorts its input before selecting providers.
            for r in rows {
                guard let end = r.end, end > r.start else { continue }
                if let last = result.last, r.start <= last.end {
                    result[result.count - 1] = DateInterval(start: last.start, end: max(last.end, end))
                } else {
                    result.append(DateInterval(start: r.start, end: end))
                }
            }
            return result
        }
        func length(_ spans: [DateInterval]) -> Double {
            spans.reduce(0) { $0 + $1.duration }
        }
        func overlap(_ a: [DateInterval], _ b: [DateInterval]) -> Double {
            var i = 0
            var j = 0
            var seconds = 0.0
            while i < a.count && j < b.count {
                let start = max(a[i].start, b[j].start)
                let end = min(a[i].end, b[j].end)
                seconds += max(0, end.timeIntervalSince(start))
                if a[i].end <= b[j].end { i += 1 } else { j += 1 }
            }
            return seconds
        }
        let asleep = merged(stages.filter { ["Core", "Deep", "REM", "Asleep"].contains($0.stageName) })
        let waking = merged(stages.filter { $0.stageName == "Awake" })
        let deepSpans = merged(stages.filter { $0.stageName == "Deep" })
        let bedRows = allStages.filter { $0.stageName == "In bed" && ($0.end ?? $0.start) > $0.start }
        let bed = merged(bedRows)
        let s = length(asleep)
        let w = length(waking)
        let b = length(bed)
        sleep = s > 0 ? s : nil
        deep = deepSpans.isEmpty ? nil : length(deepSpans)
        awake = w > 0 ? w : nil
        wakeCount = s + w > 0 ? waking.count : nil
        // A missing stage is never counted as an awake period. Only use a bed
        // denominator if it covers sleep and every in-bed second has a stage.
        let conflict = overlap(asleep, waking) > 0
        clock = WakeClock(stages: stages, waking: waking, conflict: conflict)
        bedtime = BedtimeEvidence(stages: stages, masks: masks)
        let inBedSleep = overlap(asleep, bed)
        if s == 0 || conflict {
            efficiency = nil
            estimated = false
        } else if b > 0 && abs(inBedSleep - s) < 0.001 && abs(inBedSleep + overlap(waking, bed) - b) < 0.001 {
            efficiency = min(1, inBedSleep / b)
            estimated = false
        } else if w > 0 {
            efficiency = s / (s + w)
            estimated = true
        } else {
            efficiency = nil
            estimated = false
        }
    }
}

extension Minute {
    /// Compact labels for the slider and the crosshair. Never carry a sample over a gap.
    public func readout(_ metric: Metric, stageSource: String? = nil) -> String {
        func textRange(_ values: [Double], decimals: Int = 0, suffix: String) -> String {
            let numbers = values.filter(\.isFinite)
            guard let low = numbers.min(), let high = numbers.max() else { return "—" }
            let a = String(format: "%.\(decimals)f", low)
            let b = String(format: "%.\(decimals)f", high)
            return (a == b ? a : a + "–" + b) + suffix
        }
        let items = matches(metric)
        switch metric {
        case .stage:
            let selected = items.filter { stageSource == nil || $0.source == stageSource }
            let aligned = selected.filter { $0.stageName != "In bed" }
            let labels = (aligned.isEmpty ? selected : aligned).map(\.label)
            guard let first = labels.first, let last = labels.last else { return "—" }
            return first == last ? first : first + " → " + last
        case .heart:
            return textRange((items + matches(.pulse)).compactMap(\.value), suffix: " bpm")
        case .gyro:
            let means = items.compactMap { Double($0.extra["intensity rad/s"] ?? "") }
            return textRange(means, decimals: 3, suffix: " rad/s")
        case .snore, .loud:
            guard !items.isEmpty else { return "—" }
            return String(items.filter { $0.extra["count"] != "0" }.count) + "/min"
        case .pause:
            guard !items.isEmpty else { return "—" }
            let hits = items.filter { $0.extra["count"] != "0" }
            guard !hits.isEmpty else { return "0" }
            let seconds = hits.compactMap(\.value)
            guard !seconds.isEmpty else { return hits.count == 1 ? "1 pause" : "\(hits.count) pauses" }
            let value = textRange(seconds, decimals: seconds.contains { $0 != $0.rounded() } ? 1 : 0, suffix: " s")
            return hits.count == 1 ? value : "\(hits.count) · " + value
        case .mask:
            var labels = [String]()
            if first(.mask) != nil || first(.maskOn) != nil { labels.append("On") }
            if first(.maskOff) != nil { labels.append("Off") }
            for (kind, tag) in [(Metric.central, "C"), (.obstructive, "O")] {
                let events = matches(kind)
                guard !events.isEmpty else { continue }
                let values = events.compactMap(\.value)
                labels.append(values.isEmpty ? tag : tag + " " + textRange(values, suffix: "s"))
            }
            return labels.isEmpty ? "—" : labels.joined(separator: " · ")
        default:
            let places = [Metric.temperature, .wrist, .respiratory].contains(metric) ? 1 : 0
            let spacer = ["%", "°F", "/min", ""].contains(metric.unit) ? "" : " "
            return textRange(items.compactMap(\.value), decimals: places, suffix: spacer + metric.unit)
        }
    }
}
