import AVKit
import NightCore
import SwiftUI

struct SourcePage: View {
    let night: Timeline
    @EnvironmentObject var store: Store
    @State private var includeNotes = false
    var body: some View {
        Page {
            Text("Import & export").font(.largeTitle.bold())
            Text(
                "Choose the evening date above before reading Health or importing myAir screenshots. CSV and ZIP dates come from the files."
            ).font(.subheadline).foregroundStyle(.secondary)
            ImportButtons()
            #if compiler(>=6.2)
                if #available(iOS 26.0, *) {
                    Button("Choose medications", systemImage: "pills") {
                        store.enqueue("Choosing medications") {
                            try await WatchReader().chooseMedications()
                            store.health()
                        }
                    }.buttonStyle(.bordered)
                    Text("Optional. Apple Health shares doses for the medications you select. Nightglass then rereads the selected night.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            #endif
            Toggle("Keep SnoreTimeline audio", isOn: $store.keepAudio)
            Text(
                "Optional MOV files can use significant storage. Playback is separate because the audio start time is unverified."
            ).font(.caption).foregroundStyle(.secondary)
            Button("Review or enter myAir events", systemImage: "pencil") { store.editCPAP() }.buttonStyle(.bordered)
            Divider()
            Text("Share this night").font(.headline)
            Toggle("Include notes in CSV", isOn: $includeNotes).onChange(of: includeNotes) { _, _ in
                store.exports = []
            }
            Button("Prepare PNG and CSV", systemImage: "square.and.arrow.up") {
                store.export(night, includeNotes: includeNotes)
            }
            .buttonStyle(.bordered).disabled(night.observed.isEmpty)
            ForEach(store.exports, id: \.self) { file in
                ShareLink(item: file) { Label(file.lastPathComponent, systemImage: "square.and.arrow.up") }
            }
            Divider()
            Text("Recorded sources").font(.headline)
            let group = Dictionary(grouping: night.raw.filter { !$0.auxiliary }, by: \.source)
            ForEach(group.keys.sorted(), id: \.self) { name in
                let records = group[name]!
                VStack(alignment: .leading) {
                    Text(name).bold()
                    Text(
                        "\(Pacific.stamp(records.first!.start))\n\(Pacific.stamp(records.last!.end ?? records.last!.start))"
                    )
                    Text(
                        "\(records.count) records · "
                            + Set(records.map { $0.kind.rawValue }).sorted().joined(separator: ", "))
                }.font(.caption)
            }
            let extras = night.raw.filter(\.auxiliary)
            ForEach(extras.indices, id: \.self) { i in
                let r = extras[i]
                DisclosureGroup(r.label) {
                    if r.kind == .audio {
                        let file = Store.root.appendingPathComponent("Audio").appendingPathComponent(r.label)
                        AudioClip(url: file)
                    } else {
                        Text(r.details).font(.caption).textSelection(.enabled)
                    }
                }
            }
            Text(
                "Movement uses mean angular speed. Pink marks peaks ≥0.12 rad/s. A candidate requires 10 consecutive seconds with means ≥0.025 rad/s. These are uncalibrated display rules."
            ).font(.caption).foregroundStyle(.secondary)
        }
    }
}
struct AudioClip: View {
    let url: URL
    @State private var player: AVPlayer?
    var body: some View {
        VideoPlayer(player: player).frame(height: 160)
            .onAppear { player = AVPlayer(url: url) }.onDisappear {
                player?.pause()
                player = nil
            }
    }
}

struct NotesBlock: View {
    @EnvironmentObject var store: Store
    @State private var draft = Notes()
    @State private var editing = false
    var body: some View {
        let note = store.notes
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Notes · " + Pacific.label(store.key)).font(.headline)
                Spacer()
                Button("Edit") {
                    draft = note
                    editing = true
                }
            }
            if note == Notes() { Text("No notes yet").foregroundStyle(.secondary) }
            if !note.alcohol.isEmpty { Text("Alcohol · " + note.alcohol) }
            if !note.medications.isEmpty { Text("Medications · " + note.medications) }
            if !note.caffeine.isEmpty { Text("Caffeine · " + note.caffeine) }
            if let stress = note.stress { Text("Stress · \(stress)/3") }
            if let cpap = note.cpap { Text(cpap ? "CPAP used" : "CPAP not used") }
            if !note.other.isEmpty { Text(note.other) }
        }.font(.subheadline).padding().background(Color.tile, in: RoundedRectangle(cornerRadius: 17))
            .sheet(isPresented: $editing) {
                NavigationStack {
                    Form {
                        TextField("Alcohol · amount and time", text: $draft.alcohol)
                        TextField("Medications · names, doses and times", text: $draft.medications, axis: .vertical)
                        TextField("Caffeine · amount and time", text: $draft.caffeine)
                        Picker("Stress", selection: $draft.stress) {
                            Text("Unknown").tag(nil as Int?)
                            ForEach(0...3, id: \.self) { Text(String($0)).tag(Optional($0)) }
                        }
                        Picker("CPAP used", selection: $draft.cpap) {
                            Text("Unknown").tag(nil as Bool?)
                            Text("Yes").tag(Optional(true))
                            Text("No").tag(Optional(false))
                        }
                        TextField("Other notes", text: $draft.other, axis: .vertical)
                    }.navigationTitle(Pacific.label(store.key))
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = false } }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Save") {
                                    store.log(draft)
                                    editing = false
                                }
                            }
                        }
                }
            }
    }
}

struct PAPReview: View {
    @EnvironmentObject var store: Store
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(
                        "Check every line against myAir, including AM/PM, the day after midnight and missing events. Swipe to delete. Saving replaces the myAir list for this night."
                    )
                    if !store.recognized.isEmpty {
                        DisclosureGroup("Recognized text") { Text(store.recognized).textSelection(.enabled) }
                    }
                }
                Section("Events · \(store.draft.count)") {
                    ForEach(store.draft.indices, id: \.self) { index in
                        PAPLine(draft: $store.draft[index], key: store.key)
                    }.onDelete { store.draft.remove(atOffsets: $0) }
                    Button("Add event", systemImage: "plus") {
                        let t = store.draft.last?.start ?? Pacific.window(store.key).start.addingTimeInterval(14400)
                        store.draft.append(PAPText.row(.maskOn, at: t, duration: nil))
                    }
                }
            }.navigationTitle(Pacific.label(store.key) + " · myAir")
                .environment(\.timeZone, Pacific.calendar.timeZone)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { store.reviewing = false } }
                    ToolbarItem(placement: .confirmationAction) { Button("Save") { store.saveCPAP() } }
                }
        }
    }
}

struct PAPLine: View {
    @Binding var draft: Reading
    let key: String
    var body: some View {
        VStack(alignment: .leading) {
            Picker(
                "Event",
                selection: Binding(
                    get: { draft.kind }, set: { draft = PAPText.row($0, at: draft.start, duration: draft.value) })
            ) {
                ForEach(PAPText.kinds, id: \.self) { Text(PAPText.label($0)).tag($0) }
            }
            let range = Pacific.window(key)
            DatePicker(
                "Pacific",
                selection: Binding(
                    get: { draft.start }, set: { draft = PAPText.row(draft.kind, at: $0, duration: draft.value) }),
                in: range.start.addingTimeInterval(-21600)...range.end.addingTimeInterval(-1))
            if draft.kind == .central || draft.kind == .obstructive {
                TextField(
                    "Duration in seconds · blank if unknown",
                    text: Binding(
                        get: { draft.value.map { String(Int($0)) } ?? "" },
                        set: { s in
                            let n = Int(s).flatMap { (1...9999).contains($0) ? Double($0) : nil }
                            draft = PAPText.row(draft.kind, at: draft.start, duration: n)
                        })
                ).keyboardType(.numberPad)
            }
        }
    }
}
