import AppIntents
import NightCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class Store: ObservableObject {
    static let root = URL.applicationSupportDirectory.appendingPathComponent("Nightglass", isDirectory: true)
    private let library = Library(root: Store.root)
    @Published var key = Pacific.day(Pacific.addDay(Date(), -1))
    @Published var timeline: Timeline?
    @Published var stats: Summary?
    @Published var nights: [Summary] = []
    @Published var notes = Notes()
    @Published private(set) var hiddenMetrics = Set<Metric>()
    @Published var selection = 0
    @Published var width = 10
    @Published var tab = 0
    @Published var filePicker = false
    @Published var reviewing = false
    @Published var draft = [Reading]()
    @Published var recognized = ""
    @Published var busy: String?
    @Published var notice: String?
    @Published var exports = [URL]()
    @Published var keepAudio = false
    private var pending: Task<Void, Never>?
    private var sequence = 0
    @Published private(set) var phoneUsage: PhoneUsage?
    @Published private(set) var recentEvents: [PhoneEvent] = []
    @Published private(set) var phoneError: String?
    private var phoneRequest = 0

    func reloadPhone() async {
        phoneRequest += 1
        let ticket = phoneRequest
        let onset = timeline?.firstRecordedSleep
        do {
            let recent = try await AppSessionLog.journal.recent()
            var report: PhoneUsage?
            if let onset { report = try await AppSessionLog.journal.usage(before: onset) }
            guard ticket == phoneRequest else { return }
            recentEvents = recent
            phoneUsage = report
            phoneError = nil
        } catch {
            guard ticket == phoneRequest else { return }
            recentEvents = []
            phoneUsage = nil
            phoneError = "Could not read the local iPhone app log. " + error.localizedDescription
        }
    }

    func enqueue(_ title: String, operation: @escaping @MainActor () async throws -> Void) {
        sequence += 1
        let ticket = sequence
        let before = pending
        pending = Task { [weak self] in
            await before?.value
            guard let self else { return }
            busy = title
            defer {
                busy = nil
                if ticket == sequence { pending = nil }
            }
            do { try await operation() } catch { notice = error.localizedDescription }
        }
    }
    func inventory(_ key: String) async throws -> NightInventory {
        try await library.inventory(key)
    }

    func setHidden(_ updated: Set<Metric>) {
        hiddenMetrics = updated
        Task {
            do { try await library.saveHiddenMetrics(updated) } catch {
                notice = "Could not save timeline preferences. " + error.localizedDescription
            }
        }
    }

    func load(_ day: String? = nil) {
        enqueue("Opening night") { try await self.refresh(day ?? self.key) }
    }
    private func refresh(_ day: String) async throws {
        hiddenMetrics = await library.hiddenMetrics()
        let night = try await library.night(day)
        let journal = try await library.notes(day)
        nights = try await library.history()
        key = day
        notes = journal
        stats = nights.first { $0.id == day }
        phoneUsage = nil
        timeline = night
        exports = []
        selection = night.minutes.count / 2
        width = night.minutes.count
        await reloadPhone()
    }
    func health() {
        enqueue("Reading Apple Health") {
            let batch = try await WatchReader().read(self.key)
            _ = try await self.library.merge(batch.rows)
            try await self.refresh(self.key)
            self.notice = (["Apple Health · \(batch.rows.count) samples read."] + batch.warnings).joined(
                separator: "\n")
        }
    }
    func editCPAP() {
        recognized = ""
        draft = timeline?.raw.filter { $0.source == "ResMed · myAir" } ?? []
        reviewing = true
    }
    func saveCPAP() {
        let reviewed = draft
        reviewing = false
        enqueue("Saving myAir events") {
            try await self.library.replacePAP(reviewed, for: self.key)
            try await self.refresh(self.key)
        }
    }
    func log(_ draft: Notes) {
        enqueue("Saving notes") {
            try await self.library.log(draft, for: self.key)
            self.notes = draft
            self.nights = try await self.library.history()
            self.exports = []
        }
    }

    func ingest(_ urls: [URL]) {
        enqueue("Importing files") {
            var warnings = [String]()
            var days = Set<String>()
            var texts = [String]()
            for (index, url) in urls.enumerated() {
                self.busy = "Importing \(index+1) of \(urls.count) · \(url.lastPathComponent)"
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
                        let raw = try await Task.detached(priority: .userInitiated) {
                            try Screenshot.recognize(Data(contentsOf: url))
                        }.value
                        texts.append(raw)
                    } else {
                        let (keys, issues) = try await self.library.importFile(url, keepAudio: self.keepAudio)
                        days.formUnion(keys)
                        warnings += issues
                    }
                } catch { warnings.append(url.lastPathComponent + " · " + error.localizedDescription) }
            }
            if !days.isEmpty {
                let previousEvening = Pacific.day(Pacific.addDay(Date(), -1))
                let mostRecent = days.filter { $0 <= previousEvening }.max() ?? days.max()!
                let target = days.contains(self.key) || !texts.isEmpty ? self.key : mostRecent
                try await self.refresh(target)
                warnings.insert("Read files for \(days.count) night(s). Identical records are counted once.", at: 0)
            }
            if !texts.isEmpty {
                self.editCPAP()
                self.recognized = texts.joined(separator: "\n")
                for text in texts {
                    let events = try PAPText(text).events(for: self.key)
                    for r in events where !self.draft.contains(r) { self.draft.append(r) }
                }
                self.draft.sort { $0.start < $1.start }
                self.recognized += "\n" + warnings.joined(separator: "\n")
            } else if !warnings.isEmpty {
                self.notice = warnings.joined(separator: "\n")
            }
        }
    }
    func export(_ t: Timeline, includeNotes: Bool) {
        let n = includeNotes ? notes : nil
        enqueue("Preparing CSV and image") {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let base = folder.appendingPathComponent("Nightglass-" + t.key)
            let csv = base.appendingPathExtension("csv")
            let png = base.appendingPathExtension("png")
            try await Task.detached {
                try Export.csv(t, notes: n).write(to: csv, atomically: true, encoding: .utf8)
            }.value
            self.exports = [csv]
            let image = VStack(alignment: .leading, spacing: 16) {
                Text("Nightglass    /    \(Pacific.label(t.key))    ·    \(t.key.prefix(4))    ·    Pacific").font(
                    .title.bold())
                NightPlot(night: t, range: t.minutes.indices, focus: nil, wide: true)
                Text("Gray · missing or unknown coverage     Pink · large move or source blockage flag")
                    .foregroundStyle(.secondary)
                Text(Set(t.observed.map(\.source)).sorted().joined(separator: "   /   ")).font(.caption)
            }.frame(width: 1320, alignment: .leading).padding(36).foregroundStyle(.white).background(Color.ink)
                .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: image)
            renderer.scale = 2
            guard let data = renderer.uiImage?.pngData() else { throw Problem("CSV ready. Could not render image.") }
            try data.write(to: png, options: .atomic)
            self.exports = [csv, png]
        }
    }
}

// MARK: - Background Shortcuts actions

extension Notification.Name {
    static let phoneLogChanged = Notification.Name("Nightglass.phoneLogChanged")
}

private enum AppSessionLog {
    static let journal = PhoneJournal(
        root: URL.applicationSupportDirectory
            .appendingPathComponent("Nightglass", isDirectory: true)
            .appendingPathComponent("PhoneEvents", isDirectory: true))

    static func capture(_ name: String, _ action: PhoneEvent.Action) async throws {
        let event = try PhoneEvent(name, action, at: Date())
        try await journal.record(event)
        await MainActor.run { NotificationCenter.default.post(name: .phoneLogChanged, object: nil) }
    }
}

struct LogAppOpenedIntent: AppIntent {
    static var title: LocalizedStringResource = "Log App Opened"
    static var description = IntentDescription(
        "Record when a selected iPhone app opens. Use with an App Is Opened automation.")
    static var openAppWhenRun: Bool = false
    @Parameter(title: "App name") var appName: String
    static var parameterSummary: some ParameterSummary { Self.Summary("Log opening \(\.$appName)") }

    func perform() async throws -> some IntentResult {
        try await AppSessionLog.capture(appName, .opened)
        return .result()
    }
}

struct LogAppClosedIntent: AppIntent {
    static var title: LocalizedStringResource = "Log App Closed"
    static var description = IntentDescription(
        "Record when a selected iPhone app closes. Use the same name as its opening action.")
    static var openAppWhenRun: Bool = false
    @Parameter(title: "App name") var appName: String
    static var parameterSummary: some ParameterSummary { Self.Summary("Log closing \(\.$appName)") }

    func perform() async throws -> some IntentResult {
        try await AppSessionLog.capture(appName, .closed)
        return .result()
    }
}
