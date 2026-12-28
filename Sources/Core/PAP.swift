import Foundation

public struct PAPText: PAPSource {
    public let text: String
    public init(_ text: String) { self.text = text }
    public func events(for night: String) throws -> [Reading] {
        guard let date = Pacific.parseDay(night) else { throw Problem("Choose a night first.") }
        let raw = text.lowercased().replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: ".", with: "")
        let types = try NSRegularExpression(pattern: #"mask\s*(?:on|off)|(?:central|obstructive)\s*apnea"#)
        let clock = try NSRegularExpression(pattern: #"\b(\d{1,2})\s*:\s*(\d{2})\s*([ap]\s*m)?"#)
        let seconds = try NSRegularExpression(pattern: #"(\d{1,4})\s*(?:s\b|sec)"#)
        let ns = raw as NSString
        let items = types.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        var rows = [Reading]()
        for (i, item) in items.enumerated() {
            let title = ns.substring(with: item.range)
            let end = i + 1 < items.count ? items[i + 1].range.location : ns.length
            let range = NSRange(location: NSMaxRange(item.range), length: end - NSMaxRange(item.range))
            guard let match = clock.firstMatch(in: raw, range: range),
                var h = Int(ns.substring(with: match.range(at: 1))),
                let m = Int(ns.substring(with: match.range(at: 2))), h < 24, m < 60
            else { continue }
            if match.range(at: 3).location != NSNotFound {
                guard (1...12).contains(h) else { continue }
                h = h % 12 + (ns.substring(with: match.range(at: 3)).contains("p") ? 12 : 0)
            }
            let wall = Pacific.day(h < 12 ? Pacific.addDay(date) : date) + String(format: " %02d:%02d", h, m)
            guard let t = Pacific.local(wall, formatter: Pacific.format("yyyy-MM-dd HH:mm")) else { continue }
            let kind: Metric =
                title.contains("central")
                ? .central : title.contains("obstructive") ? .obstructive : title.contains("off") ? .maskOff : .maskOn
            var duration: Double?
            if kind == .central || kind == .obstructive, let s = seconds.firstMatch(in: raw, range: range) {
                duration = Double(ns.substring(with: s.range(at: 1)))
            }
            rows.append(Self.row(kind, at: t, duration: duration))
        }
        return rows
    }
    public static let kinds: [Metric] = [.maskOn, .maskOff, .central, .obstructive]
    public static func label(_ k: Metric) -> String {
        [.maskOn: "Mask on", .maskOff: "Mask off", .central: "Central apnea", .obstructive: "Obstructive apnea"][k]
            ?? k.rawValue
    }
    public static func row(_ k: Metric, at t: Date, duration: Double?) -> Reading {
        let d = k == .central || k == .obstructive ? duration : nil
        return Reading(k, t, "ResMed · myAir", label(k), d, end: d.map { t.addingTimeInterval($0) })
    }
}
