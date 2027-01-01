import AVKit
import Charts
import NightCore
import SwiftUI
import UniformTypeIdentifiers

@main struct NightglassApp: App {
    @StateObject private var store = Store()
    var body: some Scene {
        WindowGroup {
            Dashboard().environmentObject(store).tint(Color.sea)
                .task { if store.timeline == nil { store.load() } }
                .onOpenURL { store.ingest([$0]) }
        }
    }
}

struct Dashboard: View {
    @EnvironmentObject var store: Store
    @State private var calendar = false
    @State private var editingLanes = false
    @State private var phoneSetup = false
    @State private var showBedtimeMotion = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var ringStyle = RingAppearance.load()
    @State private var editingRings = false
    @State private var expanded = false
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 1) {
                Button {
                    shift(-1)
                } label: {
                    Image(systemName: "chevron.left").frame(width: 30, height: 44)
                }.accessibilityLabel("Previous night")
                Button {
                    calendar = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "calendar").font(.body)
                        Text(Pacific.label(store.key)).font(.title3.bold()).foregroundStyle(.primary)
                            .lineLimit(1).minimumScaleFactor(0.65)
                    }.frame(minHeight: 44)
                }.accessibilityHint("Browse the calendar and view counts for each night")
                Button {
                    shift(1)
                } label: {
                    Image(systemName: "chevron.right").frame(width: 30, height: 44)
                }.accessibilityLabel("Next night")
                Spacer(minLength: 0)
                if store.tab == 0 {
                    Button {
                        editingLanes = true
                    } label: {
                        Image(
                            systemName: store.hiddenMetrics.isEmpty && ringStyle.hidePhone != true
                                ? "slider.horizontal.3" : "line.3.horizontal.decrease.circle.fill"
                        )
                        .frame(width: 42, height: 44)
                    }.accessibilityLabel("Timeline visibility")
                    Button {
                        expanded.toggle()
                    } label: {
                        Image(
                            systemName: expanded
                                ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
                        )
                        .frame(width: 42, height: 44)
                    }.accessibilityLabel(expanded ? "Restore tabs and summary" : "Hide tabs and summary")
                }
                Menu {
                    Button("Read Apple Health", systemImage: "heart.text.square") { store.health() }
                    Button("Import from Files", systemImage: "folder") { store.filePicker = true }
                    Button("Review myAir", systemImage: "pencil") { store.editCPAP() }
                    Button("iPhone activity", systemImage: "iphone") { phoneSetup = true }
                    if store.timeline?.highlights.bedWindow != nil {
                        Button("iPhone movement", systemImage: "figure.walk") { showBedtimeMotion = true }
                    }
                    Button("Last night", systemImage: "moon") { store.load(Pacific.day(Pacific.addDay(Date(), -1))) }
                    if store.tab == 0 {
                        Divider()
                        Button("Ring appearance", systemImage: "circle.circle") { editingRings = true }
                        Button("Timeline visibility", systemImage: "slider.horizontal.3") { editingLanes = true }
                        Button(expanded ? "Show tabs and summary" : "Hide tabs and summary") { expanded.toggle() }
                    }
                } label: {
                    Image(systemName: "plus.circle.fill").font(.title2).frame(width: 42, height: 44)
                }.accessibilityLabel("Import and review")
            }.font(.title3).padding(.horizontal, 8).padding(.vertical, 4)
            if let t = store.timeline {
                Group {
                    switch store.tab {
                    case 1: WakePage(night: t)
                    case 2: SummaryPage(night: t)
                    case 3: TrendsPage()
                    case 4: SourcePage(night: t)
                    default: NightTimeline(night: t, expanded: expanded, style: ringStyle) { editingRings = true }
                    }
                }
                .id(t.key)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Sibling layout reserves real space even on iOS versions with floating tab bars.
                if !expanded || store.tab != 0 {
                    NightTabs(selection: $store.tab)
                }
            } else {
                Spacer()
            }
        }
        .preferredColorScheme(ringStyle.theme.scheme)
        .sheet(isPresented: $calendar) {
            NightCalendar(key: store.key)
        }
        .sheet(isPresented: $editingRings) {
            if let night = store.timeline {
                RingEditor(readings: night.highlights, current: ringStyle) { updated in
                    ringStyle = updated
                    do { try updated.save() } catch {
                        store.notice = "Unable to save ring appearance. " + error.localizedDescription
                    }
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await store.reloadPhone() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .phoneLogChanged)) { _ in
            if scenePhase == .active { Task { await store.reloadPhone() } }
        }
        .sheet(isPresented: $phoneSetup) { PhoneSetup() }
        .sheet(isPresented: $showBedtimeMotion) {
            if let start = store.timeline?.highlights.bedWindow?.start {
                BedtimeMotionView(bedtime: start).id(start)
            }
        }
        .sheet(isPresented: $editingLanes) {
            LaneEditor(
                available: store.timeline?.available ?? [], hidden: store.hiddenMetrics,
                showPhone: ringStyle.hidePhone != true
            ) { hidden, showPhone in
                store.setHidden(hidden)
                ringStyle.hidePhone = !showPhone
                do { try ringStyle.save() } catch {
                    store.notice = "Could not save iPhone activity visibility. " + error.localizedDescription
                }
            }
        }
        .background(Color.ink.ignoresSafeArea())
        .disabled(store.busy != nil)
        .overlay {
            if let title = store.busy {
                ProgressView(title).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .fileImporter(
            isPresented: $store.filePicker,
            allowedContentTypes: [.zip, .commaSeparatedText, .plainText, .image, .data], allowsMultipleSelection: true
        ) {
            switch $0 {
            case .success(let urls): store.ingest(urls)
            case .failure(let error): store.notice = error.localizedDescription
            }
        }
        .sheet(isPresented: $store.reviewing) { PAPReview() }
        .alert(
            "Nightglass", isPresented: Binding(get: { store.notice != nil }, set: { if !$0 { store.notice = nil } })
        ) {
            Button("OK") { store.notice = nil }
        } message: {
            Text(store.notice ?? "")
        }
    }
    func shift(_ amount: Int) {
        store.load(Pacific.day(Pacific.addDay(Pacific.parseDay(store.key)!, amount)))
    }
}

struct Page<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) { content() }.padding()
        }.background(Color.ink.ignoresSafeArea())
    }
}
struct ImportButtons: View {
    @EnvironmentObject var store: Store
    var body: some View {
        VStack(spacing: 12) {
            Button {
                store.health()
            } label: {
                Label("Read Apple Health", systemImage: "heart.fill").frame(maxWidth: .infinity)
            }
            Button {
                store.filePicker = true
            } label: {
                Label("Import from Files", systemImage: "folder.fill").frame(maxWidth: .infinity)
            }
        }.buttonStyle(.bordered).controlSize(.large)
    }
}

struct WakePage: View {
    let night: Timeline
    @EnvironmentObject var store: Store
    @State private var open = Set<Date>()
    var body: some View {
        Page {
            Text("Wake-ups").font(.largeTitle.bold())
            Text(
                "Watch Awake and sustained-motion candidates. Overlapping intervals are grouped. Each window starts five minutes before the marker and ends two minutes after it."
            ).font(.subheadline).foregroundStyle(.secondary)
            if night.wakes.isEmpty { Text("No markers in the available samples.") }
            ForEach(night.wakes) { w in
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(Pacific.format("HH:mm:ss z").string(from: w.id)).bold()
                        Text(Stat.longest.display(w.duration)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Jump", systemImage: "scope") {
                            store.selection = night.index(w.id)
                            store.width = 10
                            store.tab = 0
                        }.buttonStyle(.bordered)
                    }
                    Text(w.origin).font(.caption).foregroundStyle(Color.apricot)
                    Button(open.contains(w.id) ? "Hide readings" : "Show −5 to +2 min") {
                        if !open.insert(w.id).inserted { open.remove(w.id) }
                    }
                    if open.contains(w.id) {
                        let bins = night.context(w)
                        ForEach(bins.indices, id: \.self) { i in
                            if i == 5 {
                                Divider()
                                Text("Marker").font(.caption.bold()).foregroundStyle(Color.sea)
                            }
                            MinuteCard(item: bins[i], available: night.available)
                        }
                    }
                }.padding().background(Color.tile.opacity(0.7), in: RoundedRectangle(cornerRadius: 18))
            }
        }
    }
}
struct SummaryPage: View {
    let night: Timeline
    @EnvironmentObject var store: Store
    @State private var editNotes = false
    var body: some View {
        let summary = store.stats ?? Summary(night)
        Page {
            Text("Night summary").font(.largeTitle.bold())
            Text(
                "\(Pacific.time(night.bounds.start)) – \(Pacific.time(night.bounds.end)) Pacific · \(night.key.prefix(4))"
            )
            .foregroundStyle(Color.sea)
            VStack(spacing: 12) {
                if night.highlights.bedWindow != nil {
                    BedTimeRow(readings: night.highlights)
                }
                let shown = Stat.allCases.filter { stat in
                    if stat == .bed { return summary.values[.bed] != nil }
                    return night.ring.count > 0 || ![Stat.ringMean, .ringMinimum, .ringBelow].contains(stat)
                }
                ForEach(shown, id: \.self) { stat in
                    let title = stat == .bed ? "Logged In bed intervals" : stat.rawValue
                    LabeledContent(title, value: stat.display(summary.values[stat])).monospacedDigit()
                    if stat != .temperature { Divider() }
                }
            }.padding().background(Color.tile, in: RoundedRectangle(cornerRadius: 18))
            Text(
                (summary.sources + [
                    "— means unknown. Logged In bed intervals count only explicit records. Motion alone does not confirm waking."
                ]).joined(separator: "\n")
            ).font(.caption).foregroundStyle(.secondary)
            NotesBlock()
        }
    }
}

struct TrendsPage: View {
    @EnvironmentObject var store: Store
    @State private var stat = Stat.sleep
    var body: some View {
        Page {
            Text("Across nights").font(.largeTitle.bold())
            Picker("Metric", selection: $stat) { ForEach(Stat.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.menu)
            if stat == .bed {
                Text("This trend uses only logged In bed intervals. The timeline shows the full elapsed window.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            let values = store.nights.prefix(30).reversed().filter { $0.values[stat] != nil }
            if values.isEmpty {
                Text("No values for this measure.").foregroundStyle(.secondary)
            } else {
                Chart(values) { row in
                    PointMark(
                        x: .value("Evening", Pacific.parseDay(row.id)!),
                        y: .value(stat.rawValue, scaled(row.values[stat]!))
                    )
                    .foregroundStyle(Color.sea)
                }.frame(height: 170).environment(\.timeZone, Pacific.calendar.timeZone)
                Text("Up to 30 recent nights · \(unit)").font(.caption).foregroundStyle(.secondary)
            }
            NotesBlock()
            ForEach(store.nights) { row in
                Button {
                    store.load(row.id)
                    store.tab = 2
                } label: {
                    HStack {
                        Text(Pacific.label(row.id) + " · " + String(row.id.prefix(4)))
                        Spacer()
                        Text(stat.display(row.values[stat])).monospacedDigit().foregroundStyle(.primary)
                        Image(systemName: "chevron.right")
                    }.padding().background(Color.tile, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
    }
    var unit: String {
        switch stat {
        case .heart: return "bpm"
        case .temperature: return "°F"
        case .wakes, .pauses: return "count"
        case .snoring, .ringMean, .ringMinimum: return "%"
        case .ringBelow: return "seconds"
        default: return "hours"
        }
    }
    func scaled(_ v: Double) -> Double { unit == "hours" ? v / 3600 : v }
}

private struct NightTabs: View {
    @Binding var selection: Int
    private let names = ["Timeline", "Wakes", "Night", "Trends", "Data"]
    private let icons = [
        "waveform.path.ecg", "sun.horizon", "moon.stars", "chart.xyaxis.line", "tray.and.arrow.down",
    ]
    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                ForEach(names.indices, id: \.self) { i in
                    Button {
                        selection = i
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: icons[i]).font(.system(size: 20, weight: .medium)).frame(height: 23)
                            Text(names[i]).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .foregroundStyle(i == selection ? Color.sea : Color.secondary)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(
                            i == selection ? Color.sea.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 14)
                        )
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(selection == i ? .isSelected : [])
                }
            }.padding(.horizontal, 8).padding(.top, 5)
        }.background(Color.ink)
    }
}

extension NightSource {
    fileprivate var name: String {
        switch self {
        case .health: return "Health"
        case .snore: return "SnoreTimeline"
        case .motion: return "Motion"
        case .cpap: return "CPAP"
        case .room: return "Room"
        case .oximeter: return "Oximeter"
        }
    }
    fileprivate var color: Color {
        switch self {
        case .health: return .sea
        case .snore: return .iris
        case .motion: return .apricot
        case .cpap: return .cyan
        case .room: return .pink
        case .oximeter: return .yellow
        }
    }
}

extension NightInventory {
    fileprivate func matchingSources(for metric: Metric?) -> [NightSource] {
        NightSource.allCases.filter { count($0, metric: metric) > 0 }
    }
}

private struct SourceRing: View {
    let counts: NightInventory
    let metric: Metric?
    var body: some View {
        Canvas { ctx, size in
            let families = NightSource.allCases
            let active = counts.matchingSources(for: metric)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let step = 360.0 / Double(families.count)
            for (i, family) in families.enumerated() {
                let angle = -90.0 + Double(i) * step
                var path = Path()
                path.addArc(
                    center: center, radius: max(0, min(size.width, size.height) / 2 - 3),
                    startAngle: .degrees(angle + 12), endAngle: .degrees(angle + step - 12), clockwise: false)
                let filled = active.contains(family)
                ctx.stroke(
                    path, with: .color(filled ? family.color : Color.primary.opacity(0.12)),
                    style: StrokeStyle(lineWidth: filled ? 5 : 3, lineCap: .round))
            }
        }.accessibilityHidden(true)
    }
}

private struct NightCell: View {
    let key: String
    let amount: NightInventory?
    let metric: Metric?
    let selected: Bool
    let failed: Bool
    let hasEntry: Bool
    let choose: () -> Void
    private var matchingSources: [NightSource] {
        guard let amount else { return [] }
        return amount.matchingSources(for: metric)
    }
    private var countLabel: String {
        "\(matchingSources.count) / \(NightSource.allCases.count)"
    }
    private var sourceText: String {
        if failed { return "Count unavailable" }
        if hasEntry && amount == nil { return "Loading" }
        let names = matchingSources.map(\.name).joined(separator: ", ")
        return "\(matchingSources.count) of \(NightSource.allCases.count) sources. \(names)"
    }
    var body: some View {
        Button(action: choose) {
            VStack(spacing: 2) {
                ZStack {
                    if let amount, !matchingSources.isEmpty { SourceRing(counts: amount, metric: metric) }
                    Text(String(Int(key.suffix(2)) ?? 0))
                        .font(.system(size: 14, weight: selected ? .bold : .medium, design: .rounded))
                        .foregroundStyle(selected ? Color.sea : (matchingSources.isEmpty ? .secondary : .primary))
                }.frame(maxWidth: 40, maxHeight: 40).aspectRatio(1, contentMode: .fit)
                Group {
                    if failed {
                        Image(systemName: "exclamationmark.triangle")
                    } else if hasEntry && amount == nil {
                        Text("…")
                    } else {
                        Text(countLabel)
                            .opacity(matchingSources.isEmpty && !selected ? 0.55 : 1)
                    }
                }.font(.system(size: 10, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(selected ? Color.sea : Color.secondary)
                    .lineLimit(1).minimumScaleFactor(0.6).frame(height: 12)
            }
            .padding(.vertical, 4).frame(maxWidth: .infinity)
            .background(selected ? Color.sea.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 12).stroke(Color.sea.opacity(0.65), lineWidth: 1) }
            }
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel("\(Pacific.label(key)), \(sourceText)")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct NightCalendar: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var month: NightMonth
    @State private var selected: String
    @State private var showDetails = false
    @State private var results: [String: NightInventory] = [:]
    @State private var failures: Set<String> = []
    @State private var metric: Metric?
    private let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 3), count: 7)
    init(key: String) {
        _selected = State(initialValue: key)
        _month = State(initialValue: NightMonth(containing: Pacific.parseDay(key) ?? Date()))
    }
    private var entries: Set<String> { Set(store.nights.map(\.id)) }
    private var filterOptions: [Metric] {
        Metric.allCases.filter { ![Metric.summary, .aggregate, .metadata, .audio, .mask].contains($0) }
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                monthHeader
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            grid
                            legend
                            if showDetails {
                                Divider()
                                breakdown(proxy)
                            }
                        }.padding(.horizontal, 14).padding(.bottom, 20)
                    }
                }
                Divider()
                Button {
                    let target = selected
                    dismiss()
                    if target != store.key { store.load(target) }
                    store.tab = 0
                } label: {
                    HStack {
                        Text("Open \(Pacific.label(selected))").bold()
                        Image(systemName: "arrow.right")
                    }.frame(maxWidth: .infinity, minHeight: 28)
                }.buttonStyle(.borderedProminent).foregroundStyle(Color.ink)
                    .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .background(Color.ink.ignoresSafeArea())
            .navigationTitle("Nights")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Last night") {
                        showDetails = false
                        let date = Pacific.addDay(Date(), -1)
                        month = NightMonth(containing: date)
                        selected = Pacific.day(date)
                    }
                }
            }
            .task(id: month.first) { await loadMonth(month) }
        }.presentationDetents([.large])
    }

    private var monthHeader: some View {
        HStack(spacing: 4) {
            Button {
                move(-1)
            } label: {
                Image(systemName: "chevron.left").frame(width: 34, height: 44)
            }
            .accessibilityLabel("Previous month")
            Menu {
                Button("Current month") {
                    showDetails = false
                    month = NightMonth(containing: Date())
                    selected = Pacific.day(Date())
                }
                let months = Set(store.nights.map { String($0.id.prefix(7)) }).sorted(by: >)
                if !months.isEmpty {
                    Section("Saved months") {
                        ForEach(months, id: \.self) { prefix in
                            if let date = Pacific.parseDay(prefix + "-01") {
                                Button(Pacific.format("MMMM yyyy").string(from: date)) {
                                    showDetails = false
                                    let next = NightMonth(containing: date)
                                    month = next
                                    selected = next.keys.last(where: entries.contains) ?? next.keys[0]
                                }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(Pacific.format("MMM yyyy").string(from: month.first)).font(.headline)
                    Image(systemName: "chevron.down").font(.caption2)
                }.foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.8)
            }
            Button {
                move(1)
            } label: {
                Image(systemName: "chevron.right").frame(width: 34, height: 44)
            }
            .accessibilityLabel("Next month")
            Spacer(minLength: 0)
            Menu {
                Button("All records") { metric = nil }
                ForEach(filterOptions, id: \.self) { kind in
                    Button {
                        metric = kind
                    } label: {
                        if metric == kind {
                            Label(kind.shortName, systemImage: "checkmark")
                        } else {
                            Text(kind.shortName)
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                    Text(metric?.shortName ?? "All records").lineLimit(1).minimumScaleFactor(0.75)
                }.font(.subheadline).frame(minHeight: 44)
            }
        }.padding(.horizontal, 12).padding(.bottom, 4)
    }

    private var grid: some View {
        let saved = entries
        return LazyVGrid(columns: columns, spacing: 4) {
            ForEach(["S", "M", "T", "W", "T", "F", "S"].indices, id: \.self) { i in
                Text(["S", "M", "T", "W", "T", "F", "S"][i]).font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary).padding(.bottom, 2)
            }
            ForEach((-month.leadingBlanks)..<0, id: \.self) { _ in Color.clear.frame(height: 1) }
            ForEach(month.keys, id: \.self) { key in
                NightCell(
                    key: key, amount: results[key], metric: metric, selected: key == selected,
                    failed: failures.contains(key), hasEntry: saved.contains(key)
                ) {
                    selected = key
                    showDetails = true
                }
            }
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), spacing: 8) {
                ForEach(NightSource.allCases, id: \.self) { family in
                    HStack(spacing: 5) {
                        Circle().fill(family.color).frame(width: 8, height: 8)
                        Text(family.name).font(.caption).lineLimit(1).minimumScaleFactor(0.75)
                    }
                }
            }
            Text(
                "Tap a date to see source availability and sample counts. Gray means no matching data."
            )
            .font(.caption).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private func breakdown(_ proxy: ScrollViewProxy) -> some View {
        if failures.contains(selected) {
            Text("Couldn’t read counts for this night.").foregroundStyle(Color.apricot)
        } else if entries.contains(selected) && results[selected] == nil {
            ProgressView("Counting records")
        } else {
            let info = results[selected] ?? NightInventory([])
            let anchor = "availability-" + selected
            availability(info)
                .id(anchor)
                .onAppear {
                    // Reveal just the bar if it's below the fold. Keep the date grid in reach.
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(anchor) }
                }
            ForEach(NightSource.allCases, id: \.self) { source in
                sourceCard(source, info: info)
            }
            if info.total(metric) > 0 {
                Text("Each metric counts separately. Motion counts one record per measured second per sensor.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func availability(_ info: NightInventory) -> some View {
        let total = info.total(metric)
        let present = info.matchingSources(for: metric)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(Pacific.label(selected)).font(.title3.bold())
                Spacer()
                Text(total > 0 ? "\(total.formatted()) records" : "No data")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(total > 0 ? Color.sea : Color.secondary)
            }
            HStack(spacing: 2) {
                ForEach(NightSource.allCases, id: \.self) { source in
                    let active = present.contains(source)
                    Rectangle()
                        .fill(active ? source.color : Color.gray.opacity(0.45))
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(source.name)
                        .accessibilityValue(active ? "Available" : "No data")
                }
            }
            .frame(height: 16)
            .background(Color.ink)
            .overlay { Rectangle().strokeBorder(Color.primary.opacity(0.14), lineWidth: 1) }
        }
    }

    private func sourceCard(_ source: NightSource, info: NightInventory) -> some View {
        let count = info.count(source, metric: metric)
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Circle().fill(count > 0 ? source.color : Color.gray.opacity(0.45))
                    .frame(width: 9, height: 9)
                Text(source.name).bold()
                Spacer()
                Text(count > 0 ? count.formatted() : "No data").monospacedDigit()
            }
            .foregroundStyle(count > 0 ? Color.primary : Color.secondary)
            if count > 0 {
                let kinds = Metric.allCases.filter {
                    (metric == nil || $0 == metric) && info.count(source, metric: $0) > 0
                }
                ForEach(kinds, id: \.self) { kind in
                    LabeledContent(kind.shortName, value: info.count(source, metric: kind).formatted())
                        .font(.subheadline).monospacedDigit()
                }
            }
        }
        .padding().background(Color.tile, in: RoundedRectangle(cornerRadius: 16))
    }

    private func move(_ step: Int) {
        showDetails = false
        let next = month.shifted(by: step)
        month = next
        selected = next.keys.last(where: entries.contains) ?? next.keys[0]
    }

    @MainActor private func loadMonth(_ value: NightMonth) async {
        let saved = entries
        let keys = value.keys.filter(saved.contains)
        let target = selected
        let order = keys.contains(target) ? [target] + keys.filter { $0 != target } : keys
        for key in order {
            if Task.isCancelled { return }
            do {
                let info = try await store.inventory(key)
                if Task.isCancelled { return }
                results[key] = info
                failures.remove(key)
            } catch {
                if Task.isCancelled { return }
                failures.insert(key)
            }
        }
    }
}

// MARK: - Timeline header

struct RingAppearance: Codable, Equatable {
    enum Size: String, Codable, CaseIterable {
        case compact = "Compact"
        case regular = "Standard"
        case large = "Large"
        var diameter: CGFloat {
            switch self {
            case .compact: return 126
            case .regular: return 154
            case .large: return 184
            }
        }
    }
    enum Theme: String, Codable, CaseIterable {
        case system = "System"
        case light = "Light"
        case dark = "Dark"
        var scheme: ColorScheme? {
            switch self {
            case .system: return nil
            case .light: return .light
            case .dark: return .dark
            }
        }
        init(from decoder: Decoder) throws {
            let name = try decoder.singleValueContainer().decode(String.self)
            switch name {
            case "Midnight", "Charcoal": self = .dark
            case "Ivory": self = .light
            default: self = Theme(rawValue: name) ?? .system
            }
        }
    }
    enum Palette: String, Codable, CaseIterable {
        case lagoon = "Lagoon"
        case classic = "Classic"
        case ember = "Ember"
        func colors(light: Bool) -> [Color] {
            let values: [Int]
            switch self {
            case .lagoon: values = light ? [0x007D71, 0x7254BA, 0x1672BA] : [0x60E2C1, 0xABA0FF, 0x61B9FF]
            case .classic: values = light ? [0x4938B2, 0xE5AA17, 0x2583C5] : [0x9387FF, 0xFFD05C, 0x5CB4F7]
            case .ember: values = light ? [0xD64B54, 0x7F42B0, 0xB96108] : [0xFF8884, 0xDA9CFF, 0xFFBC5B]
            }
            return values.map { Color(rgb: $0) }
        }
    }
    var size = Size.regular
    var theme = Theme.system
    var palette = Palette.classic
    var liveTip = true
    var hidePhone: Bool? = nil
    private static var file: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Nightglass", isDirectory: true)
            .appendingPathComponent("ring-appearance.json")
    }
    static func load() -> RingAppearance {
        guard let data = try? Data(contentsOf: file),
            let style = try? JSONDecoder().decode(Self.self, from: data)
        else { return RingAppearance() }
        return style
    }
    func save() throws {
        try FileManager.default.createDirectory(
            at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
    }
}

extension Color {
    init(rgb: Int) {
        self.init(
            red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255
        )
    }
}

private func ringTime(_ seconds: Double?) -> String {
    guard let seconds, seconds.isFinite, seconds >= 0 else { return "—" }
    if seconds < 60 { return "\(Int(seconds.rounded()))s" }
    let minutes = Int((seconds / 60).rounded())
    return minutes < 60 ? "\(minutes)m" : "\(minutes/60)h \(minutes%60)m"
}

private enum WakeLabels {
    static let short = Pacific.format("h:mm a")
    static let seconds = Pacific.format("h:mm:ss a")
    static let zone = Pacific.format("z")
    static let exact = Pacific.format("h:mm:ss a z")
    static func endpoints(_ interval: DateInterval, precise: Bool = false) -> (start: String, end: String) {
        let a = interval.start
        let b = interval.end
        if zone.string(from: a) != zone.string(from: b) {
            return (exact.string(from: a), exact.string(from: b))
        }
        let useSeconds = interval.duration < 60 || (precise && (Pacific.minute(a) != a || Pacific.minute(b) != b))
        let format = useSeconds ? seconds : short
        return (format.string(from: a), format.string(from: b))
    }

    static func timeRange(_ interval: DateInterval, precise: Bool = false) -> String {
        let times = endpoints(interval, precise: precise)
        return times.start + " – " + times.end
    }

    static func duration(_ event: DateInterval) -> String {
        let total = Int(event.duration.rounded())
        if total == 0 { return "<1s" }
        if total < 60 { return "\(total)s" }
        let remainder = total % 60
        return "\(total/60) min" + (remainder == 0 ? "" : " \(remainder)s")
    }
}

private extension WakeClock.Stage {
    var dialColor: Color {
        switch self {
        case .awake: return .wakeOrange
        case .rem: return .stageREM
        case .core: return .stageCore
        case .deep: return .iris
        case .asleep: return .sleepNavy
        }
    }
}

private struct WakeDial: View {
    let face: WakeClock.Face
    let selected: Int?
    let large: Bool
    var inspected: DateInterval? = nil

    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(center.x, center.y) - 1
            guard radius > 0 else { return }
            let inner = radius * (large ? 0.78 : 0.74)
            func point(_ turn: Double, _ distance: CGFloat) -> CGPoint {
                let a = turn * 2 * Double.pi
                return CGPoint(x: center.x + distance * CGFloat(sin(a)), y: center.y - distance * CGFloat(cos(a)))
            }
            func disk(_ r: CGFloat, _ color: Color, border: Color? = nil) {
                let circle = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
                ctx.fill(circle, with: .color(color))
                if let border { ctx.stroke(circle, with: .color(border), lineWidth: 1) }
            }
            disk(radius, .ink, border: .primary.opacity(0.15))
            disk(inner, .noStage)
            for slice in face.slices {
                let active = slice.interval == inspected || (slice.wakeIndex != nil && slice.wakeIndex == selected)
                let start = Angle.degrees(slice.startTurn * 360 - 90)
                let end = Angle.degrees((slice.startTurn + slice.turns) * 360 - 90)
                // If two specific sleep labels disagree, show both at the same angle.
                for (index, stage) in slice.stages.enumerated() {
                    let r = inner * sqrt(1 - CGFloat(index) / CGFloat(slice.stages.count))
                    if slice.turns >= 1 {
                        disk(r, stage.dialColor)
                    } else {
                        var pie = Path()
                        pie.move(to: center)
                        pie.addArc(center: center, radius: r, startAngle: start, endAngle: end, clockwise: false)
                        pie.closeSubpath()
                        ctx.fill(pie, with: .color(stage.dialColor))
                    }
                }
                if active {
                    var marker = Path()
                    marker.addArc(
                        center: center, radius: inner + radius * 0.026, startAngle: start, endAngle: end,
                        clockwise: false)
                    let tint = slice.stages.first?.dialColor ?? .primary
                    ctx.stroke(marker, with: .color(tint), lineWidth: radius * 0.025)
                    if slice.turns < 0.01 {
                        let pt = point(slice.startTurn + slice.turns / 2, inner + radius * 0.026)
                        let dot = CGRect(x: pt.x - 3, y: pt.y - 3, width: 6, height: 6)
                        ctx.fill(Path(ellipseIn: dot), with: .color(tint))
                    }
                }
            }
            for i in 0..<60 where large || i.isMultiple(of: 5) {
                let major = i.isMultiple(of: 5)
                let turn = Double(i) / 60
                var line = Path()
                line.move(to: point(turn, inner + radius * (large ? 0.043 : 0.023)))
                line.addLine(to: point(turn, inner + radius * (large ? (major ? 0.073 : 0.058) : 0.053)))
                ctx.stroke(line, with: .color(.primary.opacity(major ? 0.62 : 0.32)), lineWidth: major ? 1.15 : 0.7)
                if major {
                    let number = Text(i == 0 ? "12" : String(i / 5))
                        .font(
                            .system(
                                size: radius * (large ? 0.107 : 0.14), weight: i.isMultiple(of: 15) ? .bold : .medium,
                                design: .rounded)
                        )
                        .foregroundColor(.primary)
                    ctx.draw(number, at: point(turn, radius * (large ? 0.92 : 0.89)), anchor: .center)
                }
            }
            disk(radius * 0.029, .white, border: .sleepNavy)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

private struct BedtimeMotionView: View {
    let bedtime: Date
    @State private var requested = false
    @State private var changes: [String]?

    var body: some View {
        NavigationStack {
            Page {
                Text(Pacific.label(Pacific.night(bedtime)) + " · " + WakeLabels.short.string(from: bedtime))
                    .font(.headline)
                activity
            }
            .navigationTitle("iPhone movement")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @Environment(\.dismiss) private var dismiss

    private var activity: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let changes {
                ForEach(changes, id: \.self) { change in Text(change) }
                Text("Nearest activity changes up to 30 min before and 15 min after the start. Phone movement doesn’t change the estimate.")
            } else if !requested && BedtimeMotion.needsPermission {
                Text("Compare recent activity on this phone with your bedtime. This is optional.")
                Button("Check iPhone movement") { requested = true }
                    .buttonStyle(.bordered).foregroundStyle(Color.sea)
            } else {
                ProgressView("Checking activity history…")
            }
        }
        .task(id: requested) {
            guard requested || !BedtimeMotion.needsPermission else { return }
            let result = await BedtimeMotion.history(around: bedtime)
            if !Task.isCancelled { changes = result }
        }
    }
}

private struct BedtimeTimeline: View {
    let window: DateInterval

    var body: some View {
        let times = WakeLabels.endpoints(window, precise: true)
        let start = Circle().fill(Color.sea).frame(width: 10, height: 10)
        let end = Circle().strokeBorder(Color.sea, lineWidth: 2).frame(width: 10, height: 10)
        let line = Rectangle().fill(Color.sea.opacity(0.5))
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(times.start).fixedSize()
                HStack(spacing: 0) {
                    start
                    line.frame(minWidth: 32, maxWidth: .infinity).frame(height: 2)
                    end
                }
                Text(times.end).fixedSize()
            }
            VStack(alignment: .leading, spacing: 0) {
                HStack { start; Text(times.start) }
                line.frame(width: 2, height: 18).padding(.leading, 4)
                HStack { end; Text(times.end) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline.weight(.semibold).monospacedDigit())
        .padding(.horizontal, 12).padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Start \(times.start), end \(times.end)")
    }
}

private struct BedTimeRow: View {
    let readings: SleepHighlights
    @State private var showDetails = false

    var body: some View {
        if let evidence = readings.bedtime {
            VStack(spacing: 7) {
                Button {
                    showDetails.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "bed.double.fill").foregroundStyle(Color.sea)
                        Text(evidence.basis == .watchInBed ? "Time in bed" : "Est. time in bed")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Text(ringTime(evidence.window.duration))
                            .font(.system(.headline, design: .rounded).monospacedDigit())
                        Image(systemName: showDetails ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12).frame(minHeight: 44)
                    .background(Color.clockDisc, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(showDetails ? "Hide start and end times" : "Show start and end times")
                if showDetails {
                    BedtimeTimeline(window: evidence.window)
                }
            }
        }
    }
}

private struct SleepRings: View {
    let readings: SleepHighlights
    let style: RingAppearance
    let page: Int
    let edit: () -> Void
    let openClock: () -> Void
    @Environment(\.colorScheme) private var scheme
    private var colors: [Color] { style.palette.colors(light: scheme == .light) }
    private var diameter: CGFloat { style.size.diameter }
    private var clock: WakeClock { readings.clock }
    private var face: WakeClock.Face? {
        clock.faces.indices.contains(page) ? clock.faces[page] : clock.faces.first
    }

    private var total: some View {
        Button(action: edit) {
            VStack(spacing: 8) {
                Circle().fill(colors[0].opacity(scheme == .light ? 0.095 : 0.16))
                    .overlay { Circle().strokeBorder(colors[0].opacity(0.21)) }
                    .overlay {
                        VStack(spacing: 4) {
                            Text("Total sleep").font(.subheadline.weight(.medium)).foregroundStyle(colors[0])
                            Text(ringTime(readings.sleep)).font(
                                .system(size: diameter * 0.16, weight: .bold, design: .rounded))
                        }.padding(.horizontal, 8).lineLimit(1).minimumScaleFactor(0.65)
                    }
                    .aspectRatio(1, contentMode: .fit).padding(diameter * 0.07)
                    .frame(maxWidth: diameter)
                Text(clock.span.map { WakeLabels.timeRange($0) } ?? "—")
                    .foregroundStyle(.secondary).font(.caption).lineLimit(1).minimumScaleFactor(0.65)
            }.frame(maxWidth: .infinity)
        }.accessibilityHint("Change appearance and tooltip settings")
    }

    private var clockButton: some View {
        Button(action: openClock) {
            VStack(spacing: 8) {
                if let face {
                    WakeDial(face: face, selected: nil, large: false).frame(maxWidth: diameter)
                } else {
                    Circle().fill(Color.noStage).aspectRatio(1, contentMode: .fit).frame(maxWidth: diameter)
                }
                HStack(spacing: 4) {
                    Text("Wake clock")
                    if clock.faces.count > 1 { Text("\(min(page+1,clock.faces.count))/\(clock.faces.count)") }
                    Image(systemName: "chevron.right").imageScale(.small)
                }.font(.caption.weight(.semibold)).foregroundStyle(Color.sea).lineLimit(1).minimumScaleFactor(0.72)
            }.frame(maxWidth: .infinity)
        }
        .accessibilityLabel("Open wake clock")
        .accessibilityValue(readings.wakeCount.map { "\($0) recorded wake-ups" } ?? "No stages")
    }

    private func metric(
        _ name: String, _ value: String, fraction: Double? = nil, tint: Color? = nil, subtitle: String? = nil
    ) -> some View {
        VStack(spacing: 7) {
            ZStack {
                if let tint {
                    Circle().strokeBorder(tint.opacity(0.18), lineWidth: 5)
                    if let fraction, fraction > 0 {
                        Circle().trim(from: 0, to: CGFloat(min(1, fraction)))
                            .stroke(tint, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .padding(2.5).rotationEffect(.degrees(-90))
                    }
                } else {
                    Circle().fill(Color.clockDisc)
                    Circle().strokeBorder(Color.primary.opacity(0.08))
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                VStack(spacing: 1) {
                    Text(value).font(
                        .system(size: style.size == .compact ? 17 : 20, weight: .semibold, design: .rounded))
                    if let subtitle { Text(subtitle).font(.caption2.weight(.semibold)).foregroundStyle(.secondary) }
                }.lineLimit(1).minimumScaleFactor(0.58).padding(.horizontal, 8)
            }.frame(maxWidth: diameter * 0.51)
            Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.72)
        }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(alignment: .bottom, spacing: 8) {
                total
                clockButton
            }
            if readings.bedWindow != nil {
                BedTimeRow(readings: readings)
            } else {
                Divider()
            }
            HStack(alignment: .top, spacing: 6) {
                metric(
                    "Deep sleep", ringTime(readings.deep), fraction: readings.deepShare, tint: colors[1],
                    subtitle: readings.deepShare.map { "\(Int(($0*100).rounded()))%" })
                metric(
                    readings.estimated ? "Est. eff." : "Efficiency",
                    readings.efficiency.map { "\(Int(($0*100).rounded()))%" } ?? "—",
                    fraction: readings.efficiency, tint: colors[2])
                metric("Awake", ringTime(readings.awake))
                metric("Wake-ups", readings.wakeCount.map { String($0) } ?? "—")
            }
        }.monospacedDigit().buttonStyle(.plain).padding(.horizontal, 13).padding(.vertical, 15)
            .background(Color.tile, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22).strokeBorder(Color.primary.opacity(0.085)).allowsHitTesting(false)
            }
    }
}

private struct ClockDetail: View {
    let night: Timeline
    @Binding var page: Int
    @Binding var selected: Int?
    let choose: (Int) -> Void
    let goToStage: (Date) -> Void
    @State private var inspected: WakeClock.Slice?
    @Environment(\.dismiss) private var dismiss
    private var clock: WakeClock { night.highlights.clock }
    private var face: WakeClock.Face? {
        clock.faces.indices.contains(page) ? clock.faces[page] : clock.faces.first
    }

    private func key(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 10, height: 10)
            Text(name)
        }.font(.caption).foregroundStyle(.secondary)
    }

    private func legend(_ face: WakeClock.Face) -> some View {
        let present = Set(face.slices.flatMap { $0.stages })
        return VStack(spacing: 8) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 6, alignment: .leading)], spacing: 8) {
                ForEach(WakeClock.Stage.allCases.filter { present.contains($0) }, id: \.self) { stage in
                    key(stage.rawValue, stage.dialColor)
                }
                key("No stage", .noStage)
            }
            .frame(maxWidth: 330)
            if face.slices.contains(where: { $0.stages.count > 1 }) {
                Text("Two colors along the same radius mean the source reported overlapping sleep stages.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func chooseWake(_ index: Int) {
        inspected = nil
        choose(index)
    }

    private func inspect(_ face: WakeClock.Face, point: CGPoint, size: CGSize) {
        let dx = Double(point.x - size.width / 2)
        let dy = Double(point.y - size.height / 2)
        let radius = hypot(dx, dy)
        guard radius > 6 else { return }
        let turn = atan2(dx, -dy) / (2 * Double.pi)
        let insidePie = radius <= (Double(min(size.width, size.height)) / 2 - 1) * 0.78
        if insidePie, let slice = face.slice(at: turn) {
            if let index = slice.wakeIndex {
                chooseWake(index)
            } else {
                inspected = slice
                selected = nil
                goToStage(slice.interval.start)
            }
        } else if let i = face.wake(at: turn, tolerance: min(0.024, 12 / (2 * Double.pi * radius))) {
            // The outer ticks also provide a larger target for short wakes.
            chooseWake(i)
        }
    }

    private func dial(_ face: WakeClock.Face) -> some View {
        WakeDial(face: face, selected: selected, large: true, inspected: inspected?.interval)
            .overlay {
                GeometryReader { geometry in
                    Color.clear.contentShape(Circle()).onTapGesture(coordinateSpace: .local) { location in
                        inspect(face, point: location, size: geometry.size)
                    }
                }
            }
            .frame(maxWidth: 300)
    }

    private func wakeRow(_ index: Int) -> some View {
        let interval = clock.wakes[index]
        let active = selected == index
        return Button {
            chooseWake(index)
        } label: {
            HStack(spacing: 10) {
                Circle().fill(Color.wakeOrange).frame(width: 9, height: 9)
                Text(WakeLabels.timeRange(interval, precise: true)).multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Text(WakeLabels.duration(interval)).lineLimit(1).minimumScaleFactor(0.75)
            }.font(.subheadline.weight(active ? .semibold : .regular))
                .foregroundStyle(active ? Color.apricot : Color.primary)
                .padding(.horizontal, 12).frame(minHeight: 44)
                .background(
                    active ? Color.wakeOrange.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 11)
                )
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if let face {
                        Text(Pacific.label(night.key) + " · " + WakeLabels.timeRange(face.span) + " PT")
                            .font(.subheadline).foregroundStyle(.secondary)
                        if clock.faces.count > 1 {
                            HStack {
                                Button {
                                    inspected = nil
                                    page -= 1
                                } label: {
                                    Image(systemName: "chevron.left").frame(width: 44, height: 38)
                                }
                                .disabled(page == 0).accessibilityLabel("Earlier clock")
                                Text(
                                    "Clock \(page+1) of \(clock.faces.count) · "
                                        + WakeLabels.zone.string(from: face.span.start))
                                Button {
                                    inspected = nil
                                    page += 1
                                } label: {
                                    Image(systemName: "chevron.right").frame(width: 44, height: 38)
                                }
                                .disabled(page + 1 >= clock.faces.count).accessibilityLabel("Later clock")
                            }.font(.subheadline)
                        }
                        dial(face)
                        legend(face)
                        if let inspected {
                            VStack(spacing: 4) {
                                Text(inspected.stages.map { $0.rawValue }.joined(separator: " + ")
                                    + " · " + WakeLabels.duration(inspected.interval))
                                    .font(.subheadline.weight(.semibold))
                                Text(WakeLabels.timeRange(inspected.interval, precise: true))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(Color.tile, in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityElement(children: .combine)
                        }
                    }
                    Divider()
                    HStack {
                        Text(clock.wakes.count == 1 ? "1 wake-up" : "\(clock.wakes.count) wake-ups").font(.headline)
                        Spacer()
                        if let duration = night.highlights.awake {
                            Text(ringTime(duration) + " awake").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    if clock.wakes.isEmpty {
                        Text("No Awake intervals in the recorded stages.").font(.subheadline)
                    } else {
                        VStack(spacing: 1) {
                            ForEach(clock.wakes.indices, id: \.self) { index in wakeRow(index) }
                        }
                    }
                    if clock.conflict {
                        Text(
                            "Some stages overlap. Orange shows the recorded Awake intervals even where sleep was also reported."
                        )
                        .font(.footnote).foregroundStyle(Color.apricot)
                    }
                    Text(night.stages.first?.source ?? "Sleep stages").font(.caption.weight(.medium)).foregroundStyle(
                        .secondary)
                    Text(
                        "Tap a colored slice or wake-up, then Timeline to jump to its start. Gray marks time without a recorded stage. Motion candidates are listed in Wakes."
                    )
                    .font(.footnote).foregroundStyle(.secondary)
                }
                .monospacedDigit().padding(.horizontal, 16).padding(.vertical, 10)
            }.background(Color.ink.ignoresSafeArea())
                .navigationTitle("Wake clock").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            dismiss()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                Text("Timeline")
                            }
                        }
                    }
                }
        }
        .presentationDragIndicator(.visible)
    }
}

private struct RingReview: View {
    let night: Timeline
    let hidden: Set<Metric>
    let jump: (Date) -> Void
    @State private var open = false
    private var report: RingReport { night.ring }
    private var accent: Color { report.lows.isEmpty ? .sea : .ringLow }

    private func metric(_ title: String, _ value: String, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit()).foregroundStyle(color)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var stats: some View {
        HStack(alignment: .top, spacing: 6) {
            metric("Mean SpO₂", Stat.ringMean.display(report.mean))
            metric("Lowest", Stat.ringMinimum.display(report.minimum))
            metric("Below 90%", "\(report.secondsBelow) s", color: accent)
        }
    }

    private func row(_ low: RingReport.Low) -> some View {
        let nearby = report.nearby(low).filter { !hidden.contains($0.kind) }
        return Button {
            open = false
            jump(low.id)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(WakeLabels.seconds.string(from: low.id)).fontWeight(.semibold)
                    Spacer()
                    Text("\(low.samples) s").foregroundStyle(.secondary)
                    Text(Stat.ringMinimum.display(low.minimum)).bold().foregroundStyle(Color.ringLow)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                if low.motion && !hidden.contains(.ringMotion) {
                    Text("Ring motion recorded during this interval").font(.caption).foregroundStyle(Color.apricot)
                }
                ForEach(nearby.indices, id: \.self) { i in
                    let event = nearby[i]
                    Text(WakeLabels.seconds.string(from: event.start) + " · " + event.source + " · " + event.label)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .monospacedDigit().multilineTextAlignment(.leading).frame(minHeight: 44)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityHint("Show this minute on the timeline")
    }

    private var details: some View {
        NavigationStack {
            List {
                Section {
                    stats
                    Text("\(report.count) valid one-second readings · \(report.reminders) O₂ reminder flags")
                        .font(.subheadline)
                } header: {
                    Text(Pacific.label(night.key) + " · Pacific time")
                } footer: {
                    Text("Full ring recording, including any awake time. Red marks samples below 90%. Missing seconds split intervals. A low reading alone cannot confirm or rule out sleep apnea.")
                }
                Section {
                    if report.lows.isEmpty {
                        Text("No recorded samples below 90%.").foregroundStyle(.secondary)
                    }
                    ForEach(report.lows) { low in row(low) }
                } header: {
                    Text("Start · duration · lowest SpO₂")
                } footer: {
                    Text("Tap a row to open a 10-minute view. Visible myAir events and SnoreTimeline breathing pauses are listed if they overlap the preceding minute or the low interval. Their timing does not establish a cause. Motion can affect readings.")
                }
            }
            .navigationTitle("O2Ring S").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { open = false } }
            }
        }
    }

    var body: some View {
        Button {
            open = true
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("O2Ring S").font(.headline)
                    Spacer()
                    Text(report.lows.count == 1 ? "1 low interval" : "\(report.lows.count) low intervals")
                        .font(.subheadline.weight(.medium)).foregroundStyle(accent)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                stats
            }
            .padding().background(Color.tile, in: RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Review intervals below 90 percent")
        .sheet(isPresented: $open) { details }
    }
}

private struct NightTimeline: View {
    let night: Timeline
    let expanded: Bool
    let style: RingAppearance
    let edit: () -> Void
    @EnvironmentObject private var store: Store
    @State private var showClock = false
    @State private var page = 0
    @State private var preferred: Int?
    @State private var jump = false
    @State private var sheetSelection: Int?
    private var clock: WakeClock { night.highlights.clock }
    private var canShow: Bool { !store.hiddenMetrics.contains(.stage) && !clock.faces.isEmpty }
    private var active: Int? {
        guard canShow, night.minutes.indices.contains(store.selection) else { return nil }
        return clock.wake(inMinute: night.minutes[store.selection].id, preferring: preferred)
    }

    private func presentClock() {
        sheetSelection = active
        if let i = active,
            let n = clock.faces.firstIndex(where: { face in face.slices.contains { $0.wakeIndex == i } })
        {
            page = n
        }
        showClock = true
    }
    private func choose(_ index: Int) {
        guard clock.wakes.indices.contains(index) else { return }
        let event = clock.wakes[index]
        preferred = index
        sheetSelection = index
        store.selection = night.index(event.start)
        let required = Int(ceil(event.duration / 60)) * 2 + 6
        store.width = min(night.minutes.count, max(store.width, required))
        if let i = clock.faces.firstIndex(where: { event.start >= $0.span.start && event.start < $0.span.end }) {
            page = i
        }
        jump = true
    }

    private func strip(_ event: DateInterval) -> some View {
        Button {
            presentClock()
        } label: {
            HStack(spacing: 7) {
                Circle().fill(Color.wakeOrange).frame(width: 10, height: 10)
                Text("Awake").fontWeight(.semibold)
                Text(WakeLabels.timeRange(event, precise: true) + " · " + WakeLabels.duration(event))
                    .foregroundStyle(Color.apricot).multilineTextAlignment(.leading).minimumScaleFactor(0.8)
                Spacer(minLength: 2)
                HStack(spacing: 4) {
                    Text("All \(clock.wakes.count)")
                    Image(systemName: "chevron.right")
                }.foregroundStyle(Color.sea).fixedSize()
            }.font(.subheadline).frame(minHeight: 36).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    var body: some View {
        ScrollViewReader { scroll in
            Page {
                if night.observed.isEmpty {
                    ContentUnavailableView(
                        "No samples yet", systemImage: "moon.zzz",
                        description: Text("Choose the evening date, then read Health or add your morning exports."))
                    ImportButtons()
                } else {
                    if !expanded && canShow {
                        SleepRings(
                            readings: night.highlights, style: style, page: page, edit: edit, openClock: presentClock)
                    }
                    if !expanded && style.hidePhone != true && canShow, let report = store.phoneUsage,
                        !report.sessions.isEmpty
                    {
                        PhoneUsageCard(report: report, source: night.stages.first?.source ?? "Sleep stages")
                            .id(report.window.end)
                    }
                    if !expanded && night.ring.count > 0 && !store.hiddenMetrics.contains(.ringOxygen) {
                        RingReview(night: night, hidden: store.hiddenMetrics) { date in
                            store.selection = night.index(date)
                            store.width = 10
                            scroll.scrollTo("night-plot", anchor: .top)
                        }
                    }
                    if !night.warnings.isEmpty {
                        DisclosureGroup("Check alignment · \(night.warnings.count)") {
                            ForEach(night.warnings, id: \.self) {
                                Text($0).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }.tint(Color.apricot)
                    }
                    let event = active.map { clock.wakes[$0] }
                    VStack(spacing: 6) {
                        if !expanded, !clock.wakes.isEmpty, canShow {
                            if let event {
                                strip(event)
                            } else {
                                Button {
                                    presentClock()
                                } label: {
                                    HStack {
                                        Text("Recorded Awake intervals").foregroundStyle(.secondary)
                                        Spacer()
                                        Text("All \(clock.wakes.count)")
                                        Image(systemName: "chevron.right")
                                    }.font(.subheadline).frame(minHeight: 36).contentShape(Rectangle())
                                }
                            }
                        }
                        Explorer(
                            night: night, selected: $store.selection, count: $store.width, style: style, wake: event)
                    }.id("night-plot")
                }
            }
            .sheet(
                isPresented: $showClock,
                onDismiss: {
                    if jump {
                        jump = false
                        withAnimation { scroll.scrollTo("night-plot", anchor: .top) }
                    }
                }
            ) {
                ClockDetail(night: night, page: $page, selected: $sheetSelection, choose: choose) { start in
                    preferred = nil
                    store.selection = night.index(start)
                    jump = true
                }
            }
        }
    }
}

private struct RingEditor: View {
    let readings: SleepHighlights
    let apply: (RingAppearance) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var style: RingAppearance
    @Environment(\.dismiss) private var dismiss

    init(readings: SleepHighlights, current: RingAppearance, apply: @escaping (RingAppearance) -> Void) {
        self.readings = readings
        self.apply = apply
        _style = State(initialValue: current)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SleepRings(readings: readings, style: style, page: 0, edit: {}, openClock: {})
                        .allowsHitTesting(false).accessibilityHidden(true)
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
                Section("Ring size") {
                    Picker("Ring size", selection: $style.size) {
                        ForEach(RingAppearance.Size.allCases, id: \.self) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }.pickerStyle(.segmented)
                }
                Section("App appearance") {
                    Picker("Theme", selection: $style.theme) {
                        ForEach(RingAppearance.Theme.allCases, id: \.self) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }.pickerStyle(.segmented)
                    Toggle("Live slider tooltip", isOn: $style.liveTip)
                }
                Section("Ring colors") {
                    ForEach(RingAppearance.Palette.allCases, id: \.self) { palette in
                        Button {
                            style.palette = palette
                        } label: {
                            HStack {
                                ForEach(0..<3, id: \.self) { i in
                                    Circle().fill(palette.colors(light: (style.theme.scheme ?? scheme) == .light)[i])
                                        .frame(
                                            width: 15, height: 15)
                                }
                                Text(palette.rawValue).foregroundStyle(.primary)
                                Spacer()
                                if style.palette == palette {
                                    Image(systemName: "checkmark").foregroundStyle(Color.sea)
                                }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityAddTraits(style.palette == palette ? .isSelected : [])
                    }
                }
                Section("How to read this night") {
                    Text(
                        "Deep sleep shows its share of recorded sleep. The clock uses Pacific time. Orange means Awake, navy means asleep and gray means no stage. Tap the clock to select a wake-up."
                    )
                    Text(
                        "Efficiency is recorded sleep divided by in-bed time when the intervals align. Est. eff. uses sleep divided by sleep plus Awake when bed coverage is missing or incomplete. Gaps are excluded. A dash means insufficient data."
                    )
                    Text(
                        "Wake-ups count separate Awake intervals from the primary stage source. The Wakes tab also shows movement candidates."
                    )
                }.font(.footnote)
                Button("Restore defaults") { style = RingAppearance(hidePhone: style.hidePhone) }
            }
            .navigationTitle("Ring appearance")
            .preferredColorScheme(style.theme.scheme)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        apply(style)
                        dismiss()
                    }
                }
            }
        }
    }
}
