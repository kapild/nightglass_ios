import NightCore
import SwiftUI
import UIKit

extension Color {
    private static func adaptive(_ day: Int, _ night: Int) -> Color {
        Color(
            uiColor: UIColor { traits in
                let value = traits.userInterfaceStyle == .dark ? night : day
                return UIColor(
                    red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: 1)
            })
    }
    static let ink = adaptive(0xFFFEFA, 0x0B111E)
    static let tile = adaptive(0xF9F6F0, 0x151E30)
    static let sea = adaptive(0x08766E, 0x59E3C4)
    static let iris = adaptive(0x5944B9, 0xA19CFF)
    static let apricot = adaptive(0x9C420B, 0xFFB05E)
    static let clockDisc = adaptive(0xF2ECE2, 0x202C42)
    static let sleepNavy = adaptive(0x212B48, 0x354D7A)
    static let noStage = adaptive(0xE0E1E6, 0x858C99)
    static let wakeOrange = adaptive(0xFF8735, 0xFFAE64)
    static let stageCore = adaptive(0x329BCC, 0x3FC6EC)
    static let ringLow = adaptive(0xBF2447, 0xFF7088)
    static let stageREM = adaptive(0xEBD21A, 0xFFEB52)
}
enum Lane: String, CaseIterable {
    case sleep = "Sleep stages"
    case heart = "Heart · bpm"
    case hrv = "HRV · ms"
    case oxygen = "SpO₂ · %"
    case ringOxygen = "O2Ring S · SpO₂ %"
    case ringPulse = "O2Ring S · pulse bpm"
    case ringMotion = "O2Ring S · motion"
    case movement = "Movement · rad/s"
    case mask = "myAir · mask / apnea"
    case snore = "Snores / min"
    case loud = "Loud sounds / min"
    case pause = "Pauses · s"
    case temp = "Room · °F"
    case co2 = "CO₂ · ppm"
    case breath = "Respiration / min"
    case wrist = "Wrist · °F"
    var metrics: [Metric] {
        switch self {
        case .sleep: return [.stage]
        case .heart: return [.heart, .pulse]
        case .hrv: return [.hrv]
        case .oxygen: return [.oxygen]
        case .ringOxygen: return [.ringOxygen]
        case .ringPulse: return [.ringPulse]
        case .ringMotion: return [.ringMotion]
        case .movement: return [.gyro]
        case .mask: return [.mask, .maskOn, .maskOff, .central, .obstructive]
        case .snore: return [.snore]
        case .loud: return [.loud]
        case .pause: return [.pause]
        case .temp: return [.temperature]
        case .co2: return [.co2]
        case .breath: return [.respiratory]
        case .wrist: return [.wrist]
        }
    }
    var color: Color {
        switch self {
        case .sleep, .hrv, .snore, .wrist: return .iris
        case .movement, .pause, .loud, .temp: return .apricot
        case .heart: return .pink
        case .ringPulse: return .iris
        case .ringMotion: return .apricot
        default: return .sea
        }
    }
    func points(_ m: Minute) -> [Double] {
        let kinds = metrics
        let values = m.readings.filter { kinds.contains($0.kind) }
        guard !values.isEmpty else { return [] }
        switch self {
        case .movement: return values.compactMap { Double($0.extra["intensity rad/s"] ?? "") }
        case .snore, .loud: return [Double(values.filter { $0.extra["count"] != "0" }.count)]
        default: return values.compactMap(\.value)
        }
    }
}

struct NightPlot: View {
    let night: Timeline
    let range: Range<Int>
    let focus: Int?
    let wide: Bool
    var hidden: Set<Metric> = []
    var showReadings = false
    var wake: DateInterval? = nil
    private var lanes: [Lane] {
        Lane.allCases.filter { hidden.isDisjoint(with: $0.metrics) && !night.available.isDisjoint(with: $0.metrics) }
    }
    private var pitch: CGFloat { wide ? 90 : 65 }
    private var size: CGFloat { wide ? 16 : 11 }
    private var lowerAxis: CGFloat { !wide && lanes.count > 4 ? 22 : 0 }
    var body: some View {
        Canvas { ctx, frame in
            let dx = frame.width / CGFloat(range.count)
            func x(_ i: Int) -> CGFloat { CGFloat(i - range.lowerBound) * dx }
            func label(_ title: String, _ p: CGPoint, _ color: Color, anchor: UnitPoint = .topLeading) {
                let text = Text(title).font(.system(size: size, weight: .medium, design: .rounded)).foregroundColor(
                    color)
                ctx.draw(text, at: p, anchor: anchor)
            }
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: Color) {
                ctx.fill(Path(CGRect(x: x, y: y, width: w, height: h)), with: .color(c))
            }
            if let wake {
                let left = CGFloat(wake.start.timeIntervalSince(night.minutes[range.lowerBound].id) / 60) * dx
                let right = left + CGFloat(wake.duration / 60) * dx
                box(left, 23, max(1, right - left), frame.height - 23 - lowerAxis, .wakeOrange.opacity(0.17))
            }
            let ticks = wide ? 9 : 4
            for t in 0...ticks {
                let i = range.lowerBound + (range.count - 1) * t / ticks
                let stamp = night.minutes[i].id
                label(
                    Pacific.time(stamp), CGPoint(x: x(i), y: 2), .secondary,
                    anchor: t == 0 ? .topLeading : t == ticks ? .topTrailing : .top)
                box(x(i), 25, 1, frame.height - 25 - lowerAxis, .primary.opacity(0.09))
                if lowerAxis > 0 {
                    label(
                        Pacific.time(stamp), CGPoint(x: x(i), y: frame.height - lowerAxis + 2), .secondary,
                        anchor: t == 0 ? .topLeading : t == ticks ? .topTrailing : .top)
                }
            }
            let secondsVisible = dx >= 5
            let bins = secondsVisible ? night.minutes : night.overview
            for (index, lane) in lanes.enumerated() {
                let kinds = lane.metrics
                let y = 27 + CGFloat(index) * pitch
                let top = y + size + 6
                let height = pitch - size - 13
                let plot = bins[range].map { lane.points($0) }
                let values = plot.flatMap { $0 }
                let bars = [Lane.movement, .snore, .loud, .pause].contains(lane)
                let low = bars ? 0.0 : floor(values.min() ?? 0)
                let high = max(low + 0.00001, bars ? values.max() ?? 1 : ceil(values.max() ?? 1))
                let title = lane.rawValue
                label(String(title.prefix(wide ? 66 : 30)), CGPoint(x: 0, y: y), .primary.opacity(0.9))
                var legend =
                    values.isEmpty ? "" : String(format: lane == .movement ? "%.3f–%.3f" : "%.0f–%.0f", low, high)
                if lane == .ringOxygen && !values.isEmpty { legend = "↓ <90%   " + legend }
                if lane == .sleep { legend = "Awake  REM  Core  Deep" }
                if lane == .mask { legend = "C · central    O · obstructive" }
                if showReadings, let focus, night.minutes.indices.contains(focus) {
                    legend = lane.liveValue(night.minutes[focus], source: night.stages.first?.source)
                }
                label(legend, CGPoint(x: frame.width, y: y), lane.color, anchor: .topTrailing)
                box(0, top, frame.width, height, .primary.opacity(0.025))
                if lane == .ringOxygen && low <= RingReport.threshold && high >= RingReport.threshold {
                    let fraction = CGFloat((RingReport.threshold - low) / (high - low))
                    let line = top + 3 + (1 - fraction) * (height - 6)
                    box(0, line, frame.width, 1, .ringLow.opacity(0.45))
                }
                for i in range {
                    let m = bins[i]
                    let px = x(i)
                    let hits = m.readings.filter {
                        kinds.contains($0.kind) && (lane != .sleep || $0.source == night.stages.first?.source)
                    }
                    if hits.isEmpty {
                        box(px, top, dx + 0.15, height, .primary.opacity(0.115))
                        continue
                    }
                    switch lane {
                    case .ringOxygen, .ringPulse, .ringMotion:
                        // Use true second offsets when zoomed in. At overview scale
                        // the cached distinct levels preserve even a one-second low.
                        var next = 0.0
                        let scale = dx / 60
                        for hit in hits {
                            guard let p = hit.value else { continue }
                            let second = hit.start.timeIntervalSince(m.id)
                            if secondsVisible && second > next {
                                box(px + CGFloat(next) * scale, top, CGFloat(second - next) * scale,
                                    height, .primary.opacity(0.115))
                            }
                            next = second + 1
                            let center = secondsVisible ? px + (CGFloat(second) + 0.5) * scale : px + dx / 2
                            let cy = top + 3 + CGFloat((high - p) / (high - low)) * (height - 6)
                            let flagged = lane == .ringOxygen && p < RingReport.threshold
                            let dot: CGFloat = flagged ? 4 : (wide ? 2.6 : 1.6)
                            if flagged {
                                box(center - 1, top + height - 2, 2, 3, .ringLow)
                            }
                            box(center - dot / 2, cy - dot / 2, dot, dot, flagged ? .ringLow : lane.color)
                        }
                        if secondsVisible && next < 60 {
                            box(px + CGFloat(next) * scale, top, CGFloat(60 - next) * scale,
                                height, .primary.opacity(0.115))
                        }
                    case .sleep:
                        let dt = CGFloat(night.start.timeIntervalSince1970)
                        for s in hits where s.source == night.stages.first?.source {
                            let names = ["Awake", "REM", "Core", "Deep"]
                            let colors: [Color] = [.wakeOrange, .stageREM, .stageCore, .iris]
                            let l = max(
                                px,
                                ((CGFloat(s.start.timeIntervalSince1970) - dt) / 60 - CGFloat(range.lowerBound)) * dx)
                            let r = min(
                                px + dx,
                                ((CGFloat((s.end ?? s.start).timeIntervalSince1970) - dt) / 60
                                    - CGFloat(range.lowerBound)) * dx)
                            if let n = names.firstIndex(of: s.stageName) {
                                box(l, top + CGFloat(n) * height / 4, max(0.8, r - l), height / 4, colors[n])
                            } else {
                                box(l, top + height - 2, max(1, r - l), 2, .gray)
                            }
                        }
                    case .mask:
                        for s in hits {
                            if s.kind == .mask {
                                box(px, top + height * 0.35, dx + 0.2, height * 0.3, .sea.opacity(0.55))
                            } else if s.kind == .maskOn || s.kind == .maskOff {
                                box(px, top, 2, height, .primary)
                            } else {
                                let c = s.kind == .central
                                box(px, top, max(2, dx * CGFloat(s.value ?? 0) / 60), height, c ? .iris : .apricot)
                                if dx >= 23 && Pacific.minute(s.start) == m.id {
                                    let duration = s.value.map { String(Int($0)) } ?? "?"
                                    label((c ? "C" : "O") + duration, CGPoint(x: px, y: top), .primary)
                                }
                            }
                        }
                    default:
                        for p in plot[i - range.lowerBound] {
                            let v = CGFloat((p - low) / (high - low))
                            let highlight = lane == .pause && hits.contains(where: \.blockage)
                            let color: Color = highlight ? .pink : lane.color
                            if bars {
                                if p > 0 {
                                    box(
                                        px, top + height - max(2, v * height), max(1.3, dx * 0.86),
                                        max(2, v * height), color)
                                }
                            } else {
                                let cy = top + 3 + (1 - v) * (height - 6)
                                let dot: CGFloat = wide ? 4 : 3
                                ctx.fill(
                                    Path(
                                        ellipseIn: CGRect(
                                            x: px + dx / 2 - dot / 2, y: cy - dot / 2, width: dot, height: dot)),
                                    with: .color(color))
                            }
                        }
                        if lane == .movement && m.big { box(px, top, 3, 4, .pink) }
                    }
                }
            }
            if let focus, range.contains(focus) {
                box(x(focus) + dx / 2 - 0.75, 20, 1.5, frame.height - 20 - lowerAxis, .primary.opacity(0.85))
            }
        }
        .frame(height: 28 + pitch * CGFloat(lanes.count) + lowerAxis)
        .clipped()
        .accessibilityLabel("Pacific timeline. Use the minute controls to read sensor values.")
    }
}

struct Explorer: View {
    let night: Timeline
    @Binding var selected: Int
    @Binding var count: Int
    let style: RingAppearance
    let wake: DateInterval?
    @State private var showTip = false
    @State private var dismissal: Task<Void, Never>?
    private var visibleLanes: [Lane] {
        Lane.allCases.filter {
            !night.available.isDisjoint(with: $0.metrics) && store.hiddenMetrics.isDisjoint(with: $0.metrics)
        }
    }

    private func sliderEditing(_ editing: Bool) {
        dismissal?.cancel()
        if editing {
            showTip = true
            return
        }
        dismissal = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            showTip = false
        }
    }
    @EnvironmentObject var store: Store
    @State private var magnification: CGFloat = 1
    var range: Range<Int> {
        let n = min(night.minutes.count, max(10, Int(CGFloat(count) / max(0.01, magnification))))
        let left = max(0, min(night.minutes.count - n, selected - n / 2))
        return left..<(left + n)
    }
    @State private var lockedRange: Range<Int>?
    @State private var inspect = false
    var body: some View {
        let i = max(0, min(selected, night.minutes.count - 1))
        let visible = lockedRange ?? range
        VStack(spacing: 12) {
            HStack {
                Button {
                    selected = max(0, i - 1)
                } label: {
                    Image(systemName: "chevron.left")
                }
                Button {
                    inspect = true
                } label: {
                    Text(Pacific.format("HH:mm z").string(from: night.minutes[i].id)).monospacedDigit().bold()
                }.accessibilityHint("Read all sources at the selected minute")
                Button {
                    selected = min(night.minutes.count - 1, i + 1)
                } label: {
                    Image(systemName: "chevron.right")
                }
                Spacer()
                Button("10 min") { count = 10 }
                Button("All") { count = night.minutes.count }
            }.buttonStyle(.bordered).controlSize(.small)
            if !visibleLanes.isEmpty {
                NightPlot(
                    night: night, range: visible, focus: i, wide: false, hidden: store.hiddenMetrics,
                    showReadings: showTip || lockedRange != nil, wake: wake
                )
                .overlay {
                    PlotTouches(
                        tap: { x, width in select(x, width, visible) },
                        scrub: { x, width in
                            if lockedRange == nil { lockedRange = visible }
                            select(x, width, lockedRange ?? visible)
                        },
                        finish: { lockedRange = nil },
                        zoom: { scale, ended in
                            if ended {
                                count = min(night.minutes.count, max(10, Int(CGFloat(count) / max(scale, 0.01))))
                                magnification = 1
                            } else {
                                magnification = scale
                            }
                        })
                }
            } else if Lane.allCases.contains(where: { !night.available.isDisjoint(with: $0.metrics) }) {
                VStack(spacing: 8) {
                    Text("All available charts are hidden.").font(.subheadline)
                    Button("Show all charts") { store.setHidden([]) }.buttonStyle(.bordered)
                }.frame(maxWidth: .infinity).padding(.vertical)
            }
            if night.minutes.count > 1 {
                Slider(
                    value: Binding(get: { Double(i) }, set: { selected = Int($0) }),
                    in: 0...Double(night.minutes.count - 1), step: 1,
                    onEditingChanged: sliderEditing
                )
                .accessibilityLabel("Selected minute")
                .accessibilityValue(Pacific.time(night.minutes[i].id))
                .overlay {
                    if showTip && style.liveTip {
                        SliderTip(
                            minute: night.minutes[i], lanes: visibleLanes, source: night.stages.first?.source,
                            fraction: CGFloat(i) / CGFloat(night.minutes.count - 1))
                    }
                }
                .zIndex(5)
                .onDisappear {
                    dismissal?.cancel()
                    showTip = false
                }
            }
            if !store.hiddenMetrics.contains(.stage), let source = night.stages.first?.source {
                Text("Sleep stages · " + source).font(.caption).foregroundStyle(Color.iris)
            }
            Text(
                "Swipe up to scroll. Drag the slider for live readings. Pinch to zoom. Gray shows gaps. Red marks O2Ring S readings below 90%. Pink marks large moves and “Likely Full Airway Blockage” labels."
            )
            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            MinuteCard(
                item: night.minutes[i].excluding(store.hiddenMetrics),
                available: night.available.subtracting(store.hiddenMetrics))
        }.sheet(isPresented: $inspect) {
            NavigationStack {
                Page { MinuteCard(item: night.minutes[i], available: night.available) }
                    .navigationTitle("Minute details")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Previous", systemImage: "chevron.left") { selected = max(0, i - 1) }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Next", systemImage: "chevron.right") {
                                selected = min(night.minutes.count - 1, i + 1)
                            }
                        }
                    }
            }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
    }
    func select(_ x: CGFloat, _ width: CGFloat, _ range: Range<Int>) {
        selected = max(
            range.lowerBound,
            min(range.upperBound - 1, range.lowerBound + Int(x / max(1, width) * CGFloat(range.count))))
    }
}

struct MinuteCard: View {
    let item: Minute
    let available: Set<Metric>
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Pacific.format("HH:mm:ss z").string(from: item.id)).font(.headline.monospacedDigit())
                .foregroundStyle(Color.sea)
            ForEach(item.groups, id: \.self) { line in Text(line).font(.subheadline) }
            let missing = available.subtracting(item.readings.map(\.kind)).map(\.shortName).sorted()
            if !missing.isEmpty {
                Text("No sample · " + missing.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
            }
            let lows = item.matches(.ringOxygen).filter { ($0.value ?? 100) < RingReport.threshold }
            if !lows.isEmpty {
                Text("O2Ring S · \(lows.count) sampled seconds below 90%")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Color.ringLow)
            }
            let details = item.readings.filter { row in
                guard !row.extra.isEmpty && ![Metric.gyro, .gravity].contains(row.kind) else { return false }
                return row.source != O2Ring.source || row.extra.values.contains("1")
            }
            if !details.isEmpty {
                DisclosureGroup("Source fields") {
                    ForEach(details.indices, id: \.self) { n in
                        let row = details[n]
                        let prefix = row.source == O2Ring.source ? "O2Ring S · " + Pacific.format("HH:mm:ss").string(from: row.start) + " · " : ""
                        Text(prefix + row.details).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding().background(
            Color.tile, in: RoundedRectangle(cornerRadius: 17))
    }
}

// Fail vertical pans before they begin. Ignoring a SwiftUI DragGesture after it
// has already begun can leave the parent ScrollView unable to claim that touch.
private struct PlotTouches: UIViewRepresentable {
    let tap: (CGFloat, CGFloat) -> Void
    let scrub: (CGFloat, CGFloat) -> Void
    let finish: () -> Void
    let zoom: (CGFloat, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIView {
        let surface = UIView()
        surface.backgroundColor = .clear
        surface.isMultipleTouchEnabled = true
        let target = context.coordinator
        let tap = UITapGestureRecognizer(target: target, action: #selector(Coordinator.tapped(_:)))
        let pan = UIPanGestureRecognizer(target: target, action: #selector(Coordinator.panned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = target
        let pinch = UIPinchGestureRecognizer(target: target, action: #selector(Coordinator.pinched(_:)))
        pinch.delegate = target
        surface.addGestureRecognizer(tap)
        surface.addGestureRecognizer(pan)
        surface.addGestureRecognizer(pinch)
        return surface
    }
    func updateUIView(_ uiView: UIView, context: Context) { context.coordinator.parent = self }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PlotTouches
        init(_ parent: PlotTouches) { self.parent = parent }
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let pan = gesture as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y)
        }
        func gestureRecognizer(
            _ gesture: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            // SwiftUI wraps the enclosing vertical scroll view in its own recognizers.
            gesture.view !== other.view
        }
        @objc func tapped(_ g: UITapGestureRecognizer) {
            guard let surface = g.view else { return }
            parent.tap(g.location(in: surface).x, surface.bounds.width)
        }
        @objc func panned(_ g: UIPanGestureRecognizer) {
            guard let surface = g.view else { return }
            switch g.state {
            case .began, .changed: parent.scrub(g.location(in: surface).x, surface.bounds.width)
            case .ended, .cancelled, .failed: parent.finish()
            default: break
            }
        }
        @objc func pinched(_ g: UIPinchGestureRecognizer) {
            switch g.state {
            case .began: parent.finish()
            case .changed: parent.zoom(g.scale, false)
            case .ended: parent.zoom(g.scale, true)
            case .cancelled, .failed: parent.zoom(1, true)
            default: break
            }
        }
    }
}

extension Metric {
    var shortName: String {
        switch self {
        case .stage: return "Sleep stages"
        case .estimate: return "Estimated stages"
        case .heart: return "Heart rate"
        case .hrv: return "HRV"
        case .oxygen: return "SpO₂"
        case .ringOxygen: return "O2Ring S · Oxygen Level"
        case .ringPulse: return "O2Ring S · Pulse Rate"
        case .ringMotion: return "O2Ring S · Motion"
        case .respiratory: return "Respiratory rate"
        case .wrist: return "Wrist temperature"
        case .steps: return "Steps"
        case .flights: return "Flights climbed"
        case .highHeart: return "High heart rate alerts"
        case .dose: return "Medication doses"
        case .gyro: return "Gyroscope"
        case .gravity: return "Motion direction"
        case .temperature: return "Room temperature"
        case .co2: return "CO₂"
        case .humidity: return "Relative humidity"
        case .absoluteHumidity: return "Absolute humidity"
        case .dewPoint: return "Dew point"
        case .vpd: return "Vapor pressure deficit"
        case .snore: return "Snores"
        case .loud: return "Loud sounds"
        case .pause: return "Breathing pauses"
        case .maskOn: return "Mask on"
        case .maskOff: return "Mask off"
        case .mask: return "Mask periods"
        case .central: return "Central apnea"
        case .obstructive: return "Obstructive apnea"
        case .pulse: return "Pulse"
        case .recording: return "Recording intervals"
        default: return rawValue.capitalized
        }
    }
}

struct LaneEditor: View {
    let available: Set<Metric>
    let save: (Set<Metric>, Bool) -> Void
    @State private var showPhone: Bool
    @State private var hidden: Set<Metric>
    @Environment(\.dismiss) private var dismiss
    init(available: Set<Metric>, hidden: Set<Metric>, showPhone: Bool, save: @escaping (Set<Metric>, Bool) -> Void) {
        self.available = available
        self.save = save
        _hidden = State(initialValue: hidden)
        _showPhone = State(initialValue: showPhone)
    }

    private func shown(_ group: [Metric]) -> Binding<Bool> {
        Binding(
            get: { hidden.isDisjoint(with: group) },
            set: { visible in
                if visible { hidden.subtract(group) } else { hidden.formUnion(group) }
            })
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("Show all", systemImage: "eye") {
                        hidden.removeAll()
                        showPhone = true
                    }
                } footer: {
                    Text(
                        "Applies to the timeline and its minute card across all nights. The clock opens full details. Summaries, wake-ups and exports always use every source."
                    )
                }
                Section {
                    Toggle("iPhone before sleep", isOn: $showPhone)
                } footer: {
                    Text(
                        "Appears with sleep stages when there are paired app sessions. Use + → iPhone activity to set up Shortcuts."
                    )
                }
                Section("Charts") {
                    ForEach(Lane.allCases, id: \.self) { lane in
                        Toggle(isOn: shown(lane.metrics)) {
                            HStack {
                                Circle().fill(lane.color).frame(width: 8, height: 8)
                                VStack(alignment: .leading) {
                                    Text(lane.rawValue)
                                    if available.isDisjoint(with: lane.metrics) {
                                        Text("No samples this night").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                Section("More minute details") {
                    let extras = Metric.allCases.filter { m in
                        ![Metric.summary, .aggregate, .metadata, .audio].contains(m)
                            && !Lane.allCases.contains(where: { $0.metrics.contains(m) })
                    }
                    ForEach(extras, id: \.self) { m in
                        Toggle(m.shortName, isOn: shown([m]))
                    }
                }
            }
            .navigationTitle("Timeline visibility")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        save(hidden, showPhone)
                        dismiss()
                    }
                }
            }
        }
    }
}

extension Lane {
    fileprivate var tipLabel: String {
        switch self {
        case .sleep: return "Stage"
        case .heart: return "Heart"
        case .hrv: return "HRV"
        case .oxygen: return "SpO₂"
        case .ringOxygen: return "Ring O₂"
        case .ringPulse: return "Ring bpm"
        case .ringMotion: return "Ring move"
        case .movement: return "Motion"
        case .mask: return "CPAP"
        case .snore: return "Snores"
        case .loud: return "Loud"
        case .pause: return "Pauses"
        case .temp: return "Room"
        case .co2: return "CO₂"
        case .breath: return "Breaths"
        case .wrist: return "Wrist"
        }
    }
    fileprivate func liveValue(_ m: Minute, source: String?) -> String {
        guard let metric = metrics.first else { return "—" }
        return m.readout(metric, stageSource: source)
    }
}

private struct SliderTip: View {
    let minute: Minute
    let lanes: [Lane]
    let source: String?
    let fraction: CGFloat
    private static let clock = Pacific.format("HH:mm z")
    private var accent: Color { .sea }
    private var panel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(Self.clock.string(from: minute.id)).font(.subheadline.bold()).foregroundStyle(accent)
                Spacer()
                Text("Selected minute").font(.caption).foregroundStyle(Color.secondary)
            }
            if lanes.isEmpty {
                Text("No visible charts").font(.caption).foregroundStyle(Color.secondary)
            } else {
                Rectangle().fill(Color.primary.opacity(0.13)).frame(height: 1)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], spacing: 6) {
                    ForEach(lanes, id: \.self) { lane in
                        let reading = lane.liveValue(minute, source: source)
                        HStack(spacing: 4) {
                            Text(lane.tipLabel).foregroundStyle(Color.secondary)
                            Spacer(minLength: 0)
                            Text(reading).fontWeight(.semibold)
                                .foregroundStyle(reading == "—" ? Color.secondary : Color.primary)
                        }
                        .font(.system(size: 13, design: .rounded)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.72)
                    }
                }
            }
        }
        .monospacedDigit().padding(12)
        .background(Color.tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1) }
        .shadow(color: .black.opacity(0.30), radius: 9, y: 3)
    }
    private func pointer(_ above: Bool) -> some View {
        GeometryReader { geo in
            let x = 16 + max(0, geo.size.width - 32) * fraction
            Path { path in
                path.move(to: CGPoint(x: x - 8, y: above ? 0 : 8))
                path.addLine(to: CGPoint(x: x + 8, y: above ? 0 : 8))
                path.addLine(to: CGPoint(x: x, y: above ? 8 : 0))
                path.closeSubpath()
            }.fill(Color.tile)
        }.frame(height: 8)
    }
    var body: some View {
        GeometryReader { proxy in
            let needed = CGFloat(69 + ((lanes.count + 1) / 2) * 23)
            let above = proxy.frame(in: .scrollView).minY >= needed
            Color.clear
                .overlay(alignment: above ? .bottom : .top) {
                    VStack(spacing: -1) {
                        if !above { pointer(false) }
                        panel
                        if above { pointer(true) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .offset(y: above ? -proxy.size.height - 2 : proxy.size.height + 2)
                }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

// MARK: - One hour before the first recorded sleep

private enum PhoneText {
    static let clock = Pacific.format("h:mm")
    static let full = Pacific.format("h:mm a")
    static let exact = Pacific.format("h:mm:ss a")
    static let zoned = Pacific.format("h:mm:ss a z")
    static let recent = Pacific.format("MMM d · h:mm:ss a z")

    static func duration(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds > 0 else { return "—" }
        let n = Int(seconds.rounded())
        if n == 0 { return "<1s" }
        if n < 60 { return "\(n)s" }
        return n % 60 == 0 ? "\(n / 60) min" : "\(n / 60)m \(n % 60)s"
    }
    static func range(_ span: DateInterval, seconds: Bool = false) -> String {
        let zone = Pacific.calendar.timeZone
        let change = zone.secondsFromGMT(for: span.start) != zone.secondsFromGMT(for: span.end)
        let fmt = change ? zoned : (seconds ? exact : full)
        return fmt.string(from: span.start) + " – " + fmt.string(from: span.end)
    }
    static func color(_ name: String) -> Color {
        switch name {
        case "Chrome": return Color(rgb: 0x4280E8)
        case "YouTube": return Color(rgb: 0xEB5057)
        case "Messages", "WhatsApp": return Color(rgb: 0x1DA481)
        case "Books", "Reddit": return Color(rgb: 0xEB962E)
        case "Safari": return Color(rgb: 0x1597C7)
        default:
            let hue = name.utf8.reduce(0) { ($0 * 31 + Int($1)) % 360 }
            return Color(hue: Double(hue) / 360, saturation: 0.68, brightness: 0.76)
        }
    }
}

/// Local glyphs derived from the label used in Shortcuts. No installed-app lookup.
private struct PhoneBadge: View {
    let app: String
    let size: CGFloat
    private var symbol: String? {
        switch app {
        case "YouTube": return "play.rectangle.fill"
        case "Messages": return "message.fill"
        case "Books", "Kindle": return "book.fill"
        case "Safari": return "safari.fill"
        case "Mail", "Gmail": return "envelope.fill"
        case "Instagram": return "camera.fill"
        case "WhatsApp": return "phone.fill"
        default: return nil
        }
    }
    private var chrome: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { index in
                Circle().trim(from: 0, to: 1.0 / 3)
                    .stroke([Color.red, Color.yellow, Color.green][index], lineWidth: size * 0.21)
                    .padding(size * 0.10).rotationEffect(.degrees(Double(index) * 120 - 150))
            }
            Circle().fill(Color(rgb: 0x3579E8)).frame(width: size * 0.4, height: size * 0.4)
        }.padding(size * 0.08)
    }
    var body: some View {
        let plain = app == "Chrome" || app == "YouTube"
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
                .fill(plain ? Color.white : PhoneText.color(app))
            if app == "Chrome" {
                chrome
            } else if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: size * (app == "YouTube" ? 0.61 : 0.53), weight: .medium))
                    .foregroundStyle(app == "YouTube" ? Color.red : Color.white)
            } else {
                Text(String(app.prefix(2)).uppercased()).font(
                    .system(size: size * 0.42, weight: .bold, design: .rounded)
                )
                .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.55)
            }
        }.frame(width: size, height: size)
            .overlay { RoundedRectangle(cornerRadius: size * 0.23).strokeBorder(Color.primary.opacity(0.09)) }
            .accessibilityHidden(true)
    }
}

private enum PhoneFocus: Hashable, Identifiable {
    case overview
    case app(String)
    case sessions([Date])
    var id: Self { self }
    func includes(_ session: PhoneUsage.Session) -> Bool {
        switch self {
        case .overview: return false
        case .app(let app): return app == session.app
        case .sessions(let starts): return starts.contains(session.id)
        }
    }
}

private struct PhoneStrip: View {
    let report: PhoneUsage
    let focus: PhoneFocus
    let choose: (PhoneFocus) -> Void

    private func x(_ date: Date, _ width: CGFloat) -> CGFloat {
        width * CGFloat(date.timeIntervalSince(report.window.start) / report.window.duration)
    }
    private func badge(_ group: [PhoneUsage.Session], width: CGFloat) -> some View {
        let first = group[0]
        let end = group.last?.span.end ?? first.span.end
        let middle = (x(first.span.start, width) + x(end, width)) / 2
        let position = max(11, min(width - 11, middle))
        let active = group.contains(where: focus.includes)
        return Button {
            choose(.sessions(group.map(\.id)))
        } label: {
            VStack(spacing: 1) {
                Rectangle().fill(PhoneText.color(first.app)).frame(width: 1, height: 5)
                if group.count == 1 {
                    PhoneBadge(app: first.app, size: 21)
                } else {
                    Text("\(group.count)").font(.caption2.bold()).lineLimit(1).minimumScaleFactor(0.6)
                        .frame(width: 21, height: 21).background(Color.tile, in: RoundedRectangle(cornerRadius: 6))
                }
            }.padding(2).overlay {
                if active { RoundedRectangle(cornerRadius: 6).stroke(Color.sea, lineWidth: 1.5) }
            }.frame(width: 27, height: 33).contentShape(Rectangle())
        }.buttonStyle(.plain).position(x: position, y: 50)
            .accessibilityLabel(
                group.count == 1
                    ? first.app + ", " + PhoneText.duration(first.span.duration)
                    : "\(group.count) nearby sessions")
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let groups = report.iconGroups(width: Double(width))
            ZStack(alignment: .topLeading) {
                ForEach(0..<5, id: \.self) { i in
                    if width >= 310 || i.isMultiple(of: 2) {
                        let stamp = report.window.start.addingTimeInterval(Double(i) * 900)
                        let offset = i == 0 ? width * 0.10 : (i == 4 ? width * 0.90 : width * CGFloat(i) / 4)
                        Text((i == 4 ? PhoneText.full : PhoneText.clock).string(from: stamp))
                            .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.70)
                            .frame(width: width * 0.20, alignment: i == 0 ? .leading : (i == 4 ? .trailing : .center))
                            .position(x: offset, y: 7)
                    }
                }
                Canvas { context, size in
                    let base = CGRect(x: 0, y: 21, width: size.width, height: 11)
                    context.fill(Path(roundedRect: base, cornerRadius: 4), with: .color(.secondary.opacity(0.15)))
                    for i in 0...4 {
                        let px = min(size.width - 1, size.width * CGFloat(i) / 4)
                        context.fill(
                            Path(CGRect(x: px, y: 16, width: 1, height: 4)), with: .color(.secondary.opacity(0.5)))
                    }
                    for session in report.sessions {
                        let left = x(session.span.start, size.width)
                        let right = x(session.span.end, size.width)
                        let box = CGRect(x: left, y: 21, width: max(0.7, right - left), height: 11)
                        let bar = Path(roundedRect: box, cornerRadius: min(3, box.width / 2))
                        context.fill(bar, with: .color(PhoneText.color(session.app)))
                        if focus.includes(session) {
                            context.stroke(
                                Path(roundedRect: box.insetBy(dx: -1.5, dy: -1.5), cornerRadius: 4),
                                with: .color(.primary), lineWidth: 1)
                        }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { p in
                    guard width > 0 else { return }
                    let time = report.window.start.addingTimeInterval(Double(p.x / width) * report.window.duration)
                    if let item = report.sessions.first(where: { time >= $0.span.start && time < $0.span.end }) {
                        choose(.sessions([item.id]))
                    } else {
                        choose(.overview)
                    }
                }
                ForEach(groups.indices, id: \.self) { index in badge(groups[index], width: width) }
            }
        }.frame(height: 67)
    }
}

struct PhoneUsageCard: View {
    let report: PhoneUsage
    let source: String
    @State private var focus: PhoneFocus?
    var body: some View {
        VStack(spacing: 6) {
            Button {
                focus = .overview
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "iphone").foregroundStyle(Color.sea)
                    Text("iPhone before sleep").font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    Text(PhoneText.duration(report.duration)).font(.headline).monospacedDigit().foregroundStyle(
                        Color.sea)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(Color.sea)
                }.lineLimit(1).minimumScaleFactor(0.72).frame(minHeight: 30).contentShape(Rectangle())
            }
            PhoneStrip(report: report, focus: .overview) { focus = $0 }
            Divider()
            if let top = report.totals.first {
                Button {
                    focus = .app(top.app)
                } label: {
                    HStack(spacing: 6) {
                        Text("Most used").foregroundStyle(.secondary)
                        Spacer(minLength: 2)
                        PhoneBadge(app: top.app, size: 20)
                        Text(top.app + " · " + PhoneText.duration(top.duration)).fontWeight(.semibold)
                    }.font(.footnote).lineLimit(1).minimumScaleFactor(0.73)
                        .frame(minHeight: 28).contentShape(Rectangle())
                }
            }
            if report.unmatched > 0 || report.overlap {
                Text("Partial app log · tap for details").font(.caption).foregroundStyle(Color.apricot)
                    .onTapGesture { focus = .overview }
            }
        }.buttonStyle(.plain).padding(.horizontal, 15).padding(.vertical, 10)
            .background(Color.sea.opacity(0.068), in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18).strokeBorder(Color.sea.opacity(0.17)).allowsHitTesting(false)
            }
            .sheet(item: $focus) { item in PhoneActivityDetail(report: report, source: source, initial: item) }
    }
}

private struct PhoneActivityDetail: View {
    let report: PhoneUsage
    let source: String
    @State private var focus: PhoneFocus
    @Environment(\.dismiss) private var dismiss

    init(report: PhoneUsage, source: String, initial: PhoneFocus) {
        self.report = report
        self.source = source
        _focus = State(initialValue: initial)
    }
    private var chosen: [PhoneUsage.Session] {
        report.sessions.filter(focus.includes)
    }
    private func select(_ value: PhoneFocus) {
        focus = value == focus ? .overview : value
    }

    @ViewBuilder private var selectionLabel: some View {
        if case .app(let app) = focus, let value = report.totals.first(where: { $0.app == app }) {
            LabeledContent(
                app + " · " + (value.count == 1 ? "1 session" : "\(value.count) sessions"),
                value: PhoneText.duration(value.duration))
        } else if chosen.count == 1, let item = chosen.first {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(item.app, value: PhoneText.duration(item.span.duration))
                Text(PhoneText.range(item.span, seconds: true)).foregroundStyle(.secondary)
            }
        } else if chosen.count > 1 {
            Text("\(chosen.count) sessions close together. See the highlighted times below.")
        } else {
            LabeledContent("First recorded sleep", value: PhoneText.zoned.string(from: report.window.end))
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Selected apps open")
                Spacer()
                Text(PhoneText.range(report.window))
            }.font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline) {
                Text(PhoneText.duration(report.duration)).font(.title.bold())
                Spacer()
                Text(
                    "\(report.sessions.count) " + (report.sessions.count == 1 ? "session" : "sessions")
                        + " · \(report.totals.count) " + (report.totals.count == 1 ? "app" : "apps")
                )
                .font(.caption).foregroundStyle(.secondary)
            }
            PhoneStrip(report: report, focus: focus, choose: select)
            selectionLabel.font(.subheadline.weight(.medium))
        }.padding().background(Color.tile, in: RoundedRectangle(cornerRadius: 19))
    }
    private func row(_ item: PhoneUsage.Total) -> some View {
        let active = chosen.contains { $0.app == item.app }
        let scale = item.duration / max(0.0001, report.totals.first?.duration ?? item.duration)
        return Button {
            select(.app(item.app))
        } label: {
            HStack(spacing: 12) {
                PhoneBadge(app: item.app, size: 35)
                VStack(spacing: 7) {
                    HStack {
                        Text(item.app).lineLimit(1)
                        Spacer()
                        Text(PhoneText.duration(item.duration)).monospacedDigit()
                    }.font(.subheadline.weight(.semibold))
                    GeometryReader { geo in
                        Capsule().fill(Color.secondary.opacity(0.14))
                            .overlay(alignment: .leading) {
                                Capsule().fill(PhoneText.color(item.app)).frame(
                                    width: geo.size.width * CGFloat(scale))
                            }
                    }.frame(height: 5)
                }
            }.padding(9).contentShape(Rectangle())
                .background(active ? Color.sea.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: 11))
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }
    private func sessionRow(_ item: PhoneUsage.Session) -> some View {
        Button {
            select(.sessions([item.id]))
        } label: {
            HStack {
                PhoneBadge(app: item.app, size: 26)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.app).font(.subheadline.weight(.medium))
                    Text(PhoneText.range(item.span, seconds: true)).font(.caption).foregroundStyle(.secondary)
                    if item.clippedStart || item.clippedEnd {
                        Text("Clipped interval").font(.caption2).foregroundStyle(Color.apricot)
                    }
                }
                Spacer()
                Text(PhoneText.duration(item.span.duration)).font(.footnote)
            }.padding(9).contentShape(Rectangle())
                .background(
                    focus.includes(item) ? Color.sea.opacity(0.1) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 11))
        }.buttonStyle(.plain)
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(Pacific.format("MMM d").string(from: report.window.end) + " · This iPhone · Shortcuts")
                        .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    header
                    Text("Time by app").font(.headline).padding(.top, 5)
                    VStack(spacing: 0) { ForEach(report.totals) { item in row(item) } }
                    Divider()
                    Text("App sessions").font(.headline)
                    VStack(spacing: 0) { ForEach(report.sessions) { item in sessionRow(item) } }
                    if let last = report.sessions.last, !last.clippedEnd {
                        let gap = report.window.end.timeIntervalSince(last.span.end)
                        let distance = gap > 0 ? PhoneText.duration(gap) + " before sleep" : "at recorded sleep onset"
                        Text("Last tracked close · " + last.app + " · " + distance)
                            .font(.subheadline.weight(.medium)).foregroundStyle(Color.sea)
                    }
                    if report.unmatched > 0 {
                        Text(
                            "Unpaired events in this hour · \(report.unmatched). These have no duration and are excluded."
                        )
                        .foregroundStyle(Color.apricot)
                    }
                    if report.overlap {
                        Text("Overlapping events were trimmed at app switches or omitted if their order was unclear.")
                            .foregroundStyle(Color.apricot)
                    }
                    Text("Sleep onset · " + source)
                    Text(
                        "Only paired Shortcuts events count. App-open time can include inactivity. Gray means no logged session. Clipping keeps the total within the hour and prevents double counting."
                    )
                    Text("Chrome contributes app time only. No browsing history, sites or tab contents are read.")
                }.font(.footnote).padding()
            }.background(Color.ink.ignoresSafeArea())
                .navigationTitle("iPhone before sleep").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Timeline") { dismiss() } }
                }
        }.presentationDragIndicator(.visible)
    }
}

struct PhoneSetup: View {
    @State private var details = false
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("Selected night") {
                    if let message = store.phoneError {
                        Text(message).foregroundStyle(Color.apricot)
                    } else if let report = store.phoneUsage {
                        Text(PhoneText.range(report.window) + " · Pacific")
                        if report.sessions.isEmpty {
                            Text("No paired app sessions in this hour.").foregroundStyle(.secondary)
                        } else {
                            LabeledContent("Tracked app time", value: PhoneText.duration(report.duration))
                            Button("See activity") { details = true }
                        }
                        if report.unmatched > 0 {
                            Text("Unpaired events · \(report.unmatched)").foregroundStyle(Color.apricot)
                        }
                    } else {
                        Text("Import sleep stages to locate the hour before your first recorded sleep.")
                    }
                }
                Section("Set up one app at a time") {
                    Text(
                        "1. Open Shortcuts → Automation → + → App. Pick Chrome, select Is Opened and Run Immediately."
                    )
                    Text(
                        "2. Choose New Blank Automation. Add Nightglass → Log App Opened. Set App name to Chrome and save."
                    )
                    Text(
                        "3. Create a second automation for Chrome with Is Closed and Run Immediately. Use Log App Closed with the same name."
                    )
                    Text(
                        "4. Open Chrome, switch away, then check for both events below. Repeat both automations for each app you want to include."
                    )
                    Link("Open Shortcuts", destination: URL(string: "shortcuts://")!)
                }
                Section {
                    if store.recentEvents.isEmpty {
                        Text("No events today or yesterday.").foregroundStyle(.secondary)
                    }
                    ForEach(store.recentEvents) { event in
                        HStack {
                            PhoneBadge(app: event.app, size: 26)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(event.app + " · " + event.action.rawValue)
                                Text(PhoneText.recent.string(from: event.date)).font(.caption).foregroundStyle(
                                    .secondary)
                            }
                        }
                    }
                    Button("Refresh events") { Task { await store.reloadPhone() } }
                } header: {
                    Text("Recent events")
                } footer: {
                    Text(
                        "Up to 12 recent events on this iPhone. Shortcuts records the app label, action and time locally from setup onward. No Chrome history is needed. Disable the automations in Shortcuts to stop logging."
                    )
                }
            }
            .navigationTitle("iPhone activity").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { await store.reloadPhone() }
            .sheet(isPresented: $details) {
                if let report = store.phoneUsage {
                    PhoneActivityDetail(
                        report: report, source: store.timeline?.stages.first?.source ?? "Sleep stages",
                        initial: .overview)
                }
            }
        }
    }
}
