import Foundation
import XCTest

@testable import NightCore

#if canImport(HealthKit) && !SWIFT_PACKAGE
    import HealthKit
#endif

final class ImportTests: XCTestCase {
    let key = "2026-12-20"
    let midnight = Pacific.instant("2026-12-21T00:00:00-08:00")!
    func file(_ name: String) -> URL {
        #if SWIFT_PACKAGE
            let bundle = Bundle.module
        #else
            let bundle = Bundle(for: ImportTests.self)
        #endif
        return bundle.resourceURL!.appendingPathComponent("Fixtures/" + name)
    }
    func read(_ name: String) throws -> [Reading] { try FileImport().read(file(name)).rows }
    func snore() throws -> [Reading] { try read("SnoreTimeline_Report_2026-12-14_to_2026-12-21.zip") }

    private func sleepLabel(_ name: String, _ start: Double, _ stop: Double, source: String = "Health · Watch")
        -> Reading
    {
        Reading(.stage, midnight.addingTimeInterval(start), source, name, end: midnight.addingTimeInterval(stop))
    }

    func testPhoneUsageMatchesOneHourMockup() throws {
        let sleep = midnight.addingTimeInterval(-45 * 60)
        let start = sleep.addingTimeInterval(-3600)
        let samples = [
            ("Chrome", 2, 13), ("YouTube", 16, 25), ("Messages", 28, 31),
            ("google chrome", 35, 40), ("Books", 46, 52),
        ]
        var events = [PhoneEvent]()
        for (name, from, to) in samples {
            events.append(try PhoneEvent(name, .opened, at: start.addingTimeInterval(Double(from * 60))))
            events.append(try PhoneEvent(name, .closed, at: start.addingTimeInterval(Double(to * 60))))
        }
        let report = PhoneUsage(sleep: sleep, events: Array((events + events).reversed()))
        XCTAssertEqual(report.window.start, start)
        XCTAssertEqual(report.window.end, sleep)
        XCTAssertEqual(report.sessions.count, 5)
        XCTAssertEqual(report.duration, 34 * 60)
        XCTAssertEqual(report.totals.map(\.app), ["Chrome", "YouTube", "Books", "Messages"])
        XCTAssertEqual(report.totals.first?.duration, 16 * 60)
        XCTAssertEqual(report.totals.first?.count, 2)
        XCTAssertEqual(report.iconGroups(width: 346).count, 5)
        XCTAssertEqual(report.iconGroups(width: 60).flatMap { $0 }.count, 5)
        XCTAssertEqual(report.unmatched, 0)
        XCTAssertFalse(report.overlap)
    }

    func testPhoneUsageClipsBothEndsAndIgnoresUnmatchedEvents() throws {
        let before = midnight.addingTimeInterval(-3600)
        let events = try [
            PhoneEvent("Chrome", .opened, at: before.addingTimeInterval(-120)),
            PhoneEvent(" CHROME ", .closed, at: before.addingTimeInterval(45)),
            PhoneEvent("Books", .closed, at: before.addingTimeInterval(90)),
            PhoneEvent("YouTube", .opened, at: before.addingTimeInterval(100)),
            PhoneEvent("Messages", .opened, at: midnight.addingTimeInterval(-10)),
            PhoneEvent("messages", .closed, at: midnight.addingTimeInterval(12)),
            PhoneEvent("Chrome", .opened, at: midnight),
            PhoneEvent("Chrome", .closed, at: midnight.addingTimeInterval(50)),
        ]
        let report = PhoneUsage(sleep: midnight, events: events)
        XCTAssertEqual(report.sessions.count, 2)
        XCTAssertEqual(report.sessions.first?.span.start, before)
        XCTAssertEqual(report.sessions.first?.clippedStart, true)
        XCTAssertEqual(report.sessions.last?.clippedEnd, true)
        XCTAssertEqual(report.duration, 55)
        XCTAssertEqual(report.unmatched, 2)
        XCTAssertNil(PhoneUsage(sleep: midnight, events: []).duration)
        XCTAssertNil(PhoneUsage(sleep: midnight, events: [events[3]]).duration)
        XCTAssertThrowsError(try PhoneEvent("   ", .opened, at: midnight))
        XCTAssertThrowsError(try PhoneEvent("https://example.org", .opened, at: midnight))
    }

    func testPhoneUsageConflictsNeverDoubleCountOrResume() throws {
        let a = midnight.addingTimeInterval(-500)
        let events = try [
            PhoneEvent("Chrome", .opened, at: a),
            PhoneEvent("Books", .opened, at: a.addingTimeInterval(60)),
            PhoneEvent("Books", .closed, at: a.addingTimeInterval(90)),
            PhoneEvent("Chrome", .closed, at: a.addingTimeInterval(150)),
        ]
        let report = PhoneUsage(sleep: midnight, events: events)
        XCTAssertTrue(report.overlap)
        XCTAssertEqual(report.duration, 90)
        XCTAssertEqual(report.sessions.first?.span.duration, 60)
        XCTAssertEqual(report.totals.reduce(0) { $0 + $1.duration }, report.duration)
        let lostClose = PhoneUsage(sleep: midnight, events: [events[0], events[1], events[3]])
        XCTAssertEqual(lostClose.duration, 60)
        XCTAssertEqual(lostClose.unmatched, 1)
        let duplicates = try [
            PhoneEvent("News", .opened, at: a), PhoneEvent("News", .closed, at: a.addingTimeInterval(10)),
        ]
        let ambiguous = PhoneUsage(sleep: midnight, events: duplicates + [events[0], events[3]])
        XCTAssertTrue(ambiguous.overlap)
        XCTAssertNil(ambiguous.duration)
        let repeated = try PhoneEvent("chrome", .opened, at: a.addingTimeInterval(30))
        let last = PhoneUsage(sleep: midnight, events: [events[0], repeated, events[3]])
        XCTAssertEqual(last.duration, 120)
        XCTAssertEqual(last.unmatched, 1)
    }

    func testPhoneUsageRequiresActualSleepFromSelectedSource() {
        let onlyBed = [
            sleepLabel("In bed", -4000, 2000), sleepLabel("Awake", -3600, -3400),
            sleepLabel("Deep", -1, -1),
            Reading(.estimate, midnight, "SnoreTimeline", "Core", end: midnight.addingTimeInterval(300)),
        ]
        XCTAssertNil(Timeline(key, onlyBed).firstRecordedSleep)
        let multiple =
            onlyBed + [sleepLabel("REM", 0, 600), sleepLabel("Core", -2000, 200, source: "SnoreTimeline · Watch")]
        XCTAssertEqual(Timeline(key, multiple).firstRecordedSleep, midnight)
        XCTAssertEqual(Timeline(key, [sleepLabel("Asleep", 0, 15)]).firstRecordedSleep, midnight)
    }

    func testPhoneJournalSurvivesRelaunchAndCrossesPacificMidnight() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = PhoneJournal(root: folder)
        let a = try PhoneEvent("Chrome", .opened, at: midnight.addingTimeInterval(-80))
        let b = try PhoneEvent("Chrome", .closed, at: midnight.addingTimeInterval(20))
        try await journal.record(a)
        try await journal.record(a)
        try await journal.record(b)
        let reload = PhoneJournal(root: folder)
        let recent = try await reload.recent(now: midnight.addingTimeInterval(60))
        XCTAssertEqual(recent, [b, a])
        let report = try await reload.usage(before: midnight.addingTimeInterval(180))
        XCTAssertEqual(report.duration, 100)
        let later = try await reload.usage(before: Pacific.addDay(midnight, 3))
        XCTAssertNil(later.duration)
    }

    func testPhoneWindowAlwaysSixtyElapsedMinutesThroughDST() throws {
        for stamp in ["2026-11-01T01:15:00-08:00", "2026-03-08T03:15:00-07:00"] {
            let sleep = try XCTUnwrap(Pacific.instant(stamp))
            let events = try [
                PhoneEvent("A", .opened, at: sleep.addingTimeInterval(-3850)),
                PhoneEvent("a", .closed, at: sleep.addingTimeInterval(30)),
            ]
            let report = PhoneUsage(sleep: sleep, events: events)
            XCTAssertEqual(report.duration, 3600)
            XCTAssertEqual(report.window.duration, 3600)
            XCTAssertEqual(Pacific.time(report.window.start), "01:15")
        }
    }

    func testStageClockShowsSpecificStagesAndLeavesGaps() throws {
        let rows = [
            sleepLabel("In bed", -3600, 3600), sleepLabel("Light", -60, 120),
            sleepLabel("Core", 60, 180), sleepLabel("Deep", 180, 240),
            sleepLabel("REM", 240, 300), sleepLabel("Asleep", 310, 340),
            sleepLabel("Unknown", 340, 400), sleepLabel("Awake", 400, 400),
            sleepLabel("REM", -3600, 3600, source: "SnoreTimeline · Watch"),
        ]
        let clock = Timeline(key, rows.reversed()).highlights.clock
        let face = try XCTUnwrap(clock.faces.first)
        XCTAssertEqual(face.slices.map(\.stages), [[.core], [.deep], [.rem], [.asleep]])
        XCTAssertEqual(face.slices.map { $0.interval.duration }, [240, 60, 60, 30])
        XCTAssertEqual(face.slice(at: -30.0 / 43200)?.stages, [.core])
        XCTAssertEqual(face.slice(at: 0)?.stages, [.core])
        XCTAssertEqual(face.slice(at: 180.0 / 43200)?.stages, [.deep])
        XCTAssertEqual(face.slice(at: 240.0 / 43200)?.stages, [.rem])
        XCTAssertNil(face.slice(at: 305.0 / 43200))
        XCTAssertNil(face.slice(at: 360.0 / 43200))
        XCTAssertTrue(clock.wakes.isEmpty)
    }

    func testStageClockHandlesConflictingSleepAndAwakeWithoutDoublePainting() throws {
        let rows = [
            sleepLabel("Asleep", 0, 600), sleepLabel("Deep", 0, 180),
            sleepLabel("Core", 120, 480), sleepLabel("REM", 320, 380),
            sleepLabel("Awake", 300, 330), sleepLabel("Awake", 329, 357),
            sleepLabel("Awake", 470, 500),
        ]
        let h = Timeline(key, rows).highlights
        let face = try XCTUnwrap(h.clock.faces.first)
        XCTAssertTrue(h.clock.conflict)
        XCTAssertNil(h.efficiency)
        XCTAssertEqual(h.sleep, 600)
        XCTAssertEqual(h.awake, 87)
        XCTAssertEqual(face.slices.map(\.stages), [
            [.deep], [.core, .deep], [.core], [.awake], [.rem, .core],
            [.core], [.awake], [.asleep],
        ])
        XCTAssertEqual(face.slices.compactMap(\.wakeIndex), [0, 1])
        XCTAssertEqual(face.slices.reduce(0) { $0 + $1.interval.duration }, 600)
        XCTAssertEqual(face.slice(at: 325.0 / 43200)?.interval, h.clock.wakes.first)
        XCTAssertEqual(face.wake(at: 480.0 / 43200), 1)
        XCTAssertEqual(face.slice(at: 400.0 / 43200)?.stages, [.core])
    }

    func testStageClockSplitsLongSleepAtPageAndDSTBoundaries() throws {
        let clock = Timeline(key, [sleepLabel("REM", -21600, 22000)]).highlights.clock
        XCTAssertEqual(clock.faces.map { $0.slices.first?.stages }, [[.rem], [.rem]])
        XCTAssertEqual(clock.faces.last?.slices.first?.interval.duration, 400)
        let date = try XCTUnwrap(Pacific.instant("2026-11-01T01:55:00-07:00"))
        let row = Reading(.stage, date, "Health · Watch", "Deep", end: date.addingTimeInterval(600))
        let pages = Timeline(Pacific.night(date), [row]).highlights.clock.faces
        XCTAssertEqual(pages.count, 2)
        XCTAssertEqual(pages.first?.slice(at: 1.99 / 12)?.stages, [.deep])
        XCTAssertEqual(pages.last?.slice(at: 1.01 / 12)?.stages, [.deep])
        XCTAssertEqual(pages.last?.slices.first?.interval.start, date.addingTimeInterval(300))
    }

    func testWakeClockMatchesMockupWithoutGoals() throws {
        let stages = [
            sleepLabel("Core", -2700, -900), sleepLabel("Awake", -900, -660),
            sleepLabel("Deep", -660, 2580), sleepLabel("Core", 2580, 3900),
            sleepLabel("Awake", 3900, 4200), sleepLabel("REM", 4200, 7200),
            sleepLabel("Awake", 7200, 8100), sleepLabel("Awake", 8000, 9000),
            sleepLabel("Core", 9000, 13680), sleepLabel("Awake", 13680, 14040),
            sleepLabel("Core", 14040, 20100), sleepLabel("Awake", 20100, 20280),
            sleepLabel("Core", 20280, 23220),
        ]
        let h = Timeline(key, stages).highlights
        XCTAssertEqual(h.wakeCount, 5)
        XCTAssertEqual(h.awake, 2880)
        XCTAssertEqual(h.sleep, 23040)
        XCTAssertEqual(try XCTUnwrap(h.deepShare), 54.0 / 384, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(h.efficiency), 384.0 / 432, accuracy: 1e-8)
        let f = try XCTUnwrap(h.clock.faces.first)
        XCTAssertEqual(h.clock.faces.count, 1)
        let piece = try XCTUnwrap(f.slices.first { $0.wakeIndex == 2 })
        XCTAssertEqual(piece.startTurn * 360, 60, accuracy: 1e-7)
        XCTAssertEqual(piece.turns * 360, 15, accuracy: 1e-7)
        XCTAssertEqual(f.wake(at: 2.0 / 12), 2)
        XCTAssertEqual(f.wake(at: 2.25 / 12), 2)
        XCTAssertNil(f.wake(at: 2.5 / 12))
        XCTAssertEqual(f.wake(at: -0.22 / 12), 0)
        XCTAssertEqual(h.clock.wake(inMinute: midnight.addingTimeInterval(7200)), 2)
        XCTAssertNil(h.clock.wake(inMinute: midnight.addingTimeInterval(9000)))
    }

    func testWakeClockGapsSecondsAndZeroCoverage() throws {
        let c = Timeline(
            key,
            [
                sleepLabel("In bed", -3600, 3600), sleepLabel("Awake", -10, 12),
                sleepLabel("Awake", 21, 29), sleepLabel("Core", 1800, 2700),
            ]
        ).highlights.clock
        let face = try XCTUnwrap(c.faces.first)
        XCTAssertEqual(face.wake(at: 0), 0)
        XCTAssertEqual(face.wake(at: 25.0 / 43200), 1)
        XCTAssertEqual(c.wake(inMinute: midnight, preferring: 1), 1)
        XCTAssertNil(face.wake(at: 31.0 / 43200))
        XCTAssertEqual(face.wake(at: 31.0 / 43200, tolerance: 3.0 / 43200), 1)
        XCTAssertEqual(face.slices.reduce(0) { $0 + $1.turns } * 43200, 930, accuracy: 1e-7)
        XCTAssertTrue(Timeline(key, [sleepLabel("In bed", 0, 7200)]).highlights.clock.faces.isEmpty)
        XCTAssertTrue(
            Timeline(key, [sleepLabel("Core", 0, 100), sleepLabel("Awake", 10, 20)]).highlights.clock.conflict)
        let long = Timeline(key, [sleepLabel("Core", -21600, 22000)]).highlights.clock
        XCTAssertEqual(long.faces.count, 2)
        XCTAssertEqual(long.faces[0].span.duration, 43200)
    }

    func testWakeClockSeparatesPacificTimeChanges() throws {
        for (stamp, hour) in [("2026-11-01T01:55:00-07:00", 1.0), ("2026-03-08T01:55:00-08:00", 3.0)] {
            let date = try XCTUnwrap(Pacific.instant(stamp))
            let item = Reading(.stage, date, "Health · Watch", "Awake", end: date.addingTimeInterval(600))
            let c = Timeline(Pacific.night(date), [item]).highlights.clock
            XCTAssertEqual(c.faces.count, 2)
            XCTAssertEqual(c.wakes.count, 1)
            XCTAssertEqual(c.wakes.first?.duration, 600)
            let second = try XCTUnwrap(c.faces.last?.slices.first)
            XCTAssertEqual(second.startTurn * 12, hour, accuracy: 1e-7)
            XCTAssertEqual(second.turns * 43200, 300, accuracy: 1e-7)
        }
    }

    func testBedWindowSpansAwakeningsAndGapsWithoutChangingSleep() throws {
        let rows = [
            sleepLabel("Awake", -3600, -2700),
            sleepLabel("Core", -2700, 7200),
            sleepLabel("Deep", 7100, 9000),
            sleepLabel("REM", 14400, 20000),
            sleepLabel("Awake", 19980, 21600),
            sleepLabel("Unknown", 21600, 25200),
            sleepLabel("Core", -5400, 23500, source: "SnoreTimeline · Watch"),
            Reading(.ringPulse, midnight.addingTimeInterval(27000), "O2Ring S", "Pulse Rate", 70),
        ]
        let night = Timeline(key, rows.reversed())
        let h = night.highlights
        XCTAssertEqual(h.timeInBed, 7 * 3600)
        XCTAssertEqual(h.bedWindow?.start, midnight.addingTimeInterval(-3600))
        XCTAssertEqual(h.bedWindow?.end, midnight.addingTimeInterval(21600))
        XCTAssertEqual(h.bedtime?.basis, .firstStage)
        XCTAssertEqual(h.sleep, 17300)
        XCTAssertNil(h.efficiency)
        XCTAssertNil(Summary(night).values[.bed])
    }

    func testBedWindowUsesConnectedBedStartAndEndsAtLastStage() {
        let rows = [
            sleepLabel("In bed", -7200, -6300, source: "Health · Phone"),
            sleepLabel("In bed", -900, -100, source: "Health · Phone"),
            sleepLabel("In bed", -100, 4800, source: "Health · Watch"),
            sleepLabel("Core", 0, 3600),
            sleepLabel("Awake", 3600, 3660),
        ]
        let night = Timeline(key, rows)
        XCTAssertEqual(night.highlights.bedtime?.basis, .watchInBed)
        XCTAssertEqual(night.highlights.timeInBed, 3760)
        XCTAssertEqual(night.highlights.bedWindow?.end, midnight.addingTimeInterval(3660))
        XCTAssertEqual(Summary(night).values[.bed], 6600)
        XCTAssertNil(Timeline(key, [sleepLabel("In bed", 0, 60)]).highlights.bedWindow)
        XCTAssertNil(Timeline(key, []).highlights.timeInBed)
    }

    func testBedtimeUsesPairedCPAPAtFirstWatchStageOnly() throws {
        let rows = [
            sleepLabel("Awake", 0, 90), sleepLabel("Core", 90, 4000),
            PAPText.row(.maskOn, at: midnight.addingTimeInterval(-600), duration: nil),
            PAPText.row(.maskOff, at: midnight.addingTimeInterval(200), duration: nil),
            PAPText.row(.maskOn, at: midnight.addingTimeInterval(900), duration: nil),
            PAPText.row(.maskOff, at: midnight.addingTimeInterval(9000), duration: nil),
        ]
        let h = Timeline(key, rows.reversed()).highlights
        let evidence = try XCTUnwrap(h.bedtime)
        XCTAssertEqual(evidence.basis, .maskOn)
        XCTAssertEqual(evidence.firstSleep, midnight.addingTimeInterval(90))
        XCTAssertEqual(evidence.watchStart, midnight)
        XCTAssertEqual(evidence.maskOn, midnight.addingTimeInterval(-600))
        XCTAssertEqual(h.timeInBed, 4600)
        XCTAssertEqual(h.sleep, 3910)
        XCTAssertEqual(h.awake, 90)
        let withBed = Timeline(key, rows + [sleepLabel("In bed", -1200, 1200)]).highlights
        XCTAssertEqual(withBed.bedtime?.basis, .watchInBed)
        XCTAssertEqual(withBed.timeInBed, 5200)
        XCTAssertEqual(withBed.bedtime?.maskOn, evidence.maskOn)
    }

    func testBedtimeRejectsUnmatchedEarlierOrLateMaskAndOtherSensors() {
        let early = midnight.addingTimeInterval(-3600)
        let rows = [
            sleepLabel("Core", 0, 300), sleepLabel("Awake", 300, 400),
            sleepLabel("In bed", -5000, 4500, source: "Health · iPhone"),
            Reading(.ringOxygen, early, "O2Ring S", "Oxygen Level", 97),
            Reading(.ringMotion, early, "O2Ring S", "Motion", 2),
            Reading(.gyro, early, "iPhone X · Sensor Logger", "Gyroscope max", 0.5),
            Reading(.recording, early, "SnoreTimeline", "Recording", end: midnight),
            Reading(.steps, early, "Health · iPhone", "Steps", 45),
        ]
        let on = PAPText.row(.maskOn, at: early, duration: nil)
        let off = PAPText.row(.maskOff, at: midnight, duration: nil)
        let late = PAPText.row(.maskOn, at: midnight.addingTimeInterval(10), duration: nil)
        let end = PAPText.row(.maskOff, at: midnight.addingTimeInterval(1000), duration: nil)
        for extra in [[], [on], [on, off], [late, end]] {
            let h = Timeline(key, rows + extra).highlights
            XCTAssertEqual(h.bedtime?.basis, .firstStage)
            XCTAssertNil(h.bedtime?.maskOn)
            XCTAssertEqual(h.timeInBed, 400)
        }
        XCTAssertNil(Timeline(key, [on, end]).highlights.bedtime)
        XCTAssertNil(Timeline(key, [sleepLabel("Core", 0, 100, source: "Health · Phone")]).highlights.bedtime)
    }

    func testBedtimeAcceptsExplicitlyLabeledWatchExport() throws {
        let stage = Reading(.stage, midnight, "SnoreTimeline", "REM",
                            end: midnight.addingTimeInterval(60), extra: ["Watch Stage": "REM"])
        let night = Timeline(key, [stage])
        XCTAssertEqual(night.highlights.bedtime?.watchSource, "SnoreTimeline")
        XCTAssertEqual(night.highlights.timeInBed, 60)
        XCTAssertEqual(Timeline(key, try read("Sleep Stages.csv")).highlights.timeInBed, 120)
    }

    func testBedWindowUsesElapsedTimeAcrossClockChanges() throws {
        for (stamp, endStamp, hours) in [
            ("2026-03-08T00:30:00-08:00", "2026-03-08T04:30:00-07:00", 3),
            ("2026-11-01T00:30:00-07:00", "2026-11-01T04:30:00-08:00", 5),
        ] {
            let start = try XCTUnwrap(Pacific.instant(stamp))
            let end = try XCTUnwrap(Pacific.instant(endStamp))
            let stage = Reading(.stage, start, "Health · Watch", "Asleep", end: end)
            XCTAssertEqual(Timeline(Pacific.night(start), [stage]).highlights.timeInBed, Double(hours * 3600))
        }
    }

    func testHeaderUsesUniqueIntervalsAndExplicitBed() throws {
        let records = [
            sleepLabel("In bed", 0, 600, source: "Health · Phone"),
            sleepLabel("In bed", 0, 600, source: "Health · Phone"),
            sleepLabel("Core", 0, 300), sleepLabel("Core", 10, 60),
            sleepLabel("Deep", 300, 450), sleepLabel("Deep", 320, 400),
            sleepLabel("Awake", 450, 495), sleepLabel("Awake", 495, 510), sleepLabel("REM", 510, 600),
            sleepLabel("REM", 0, 600, source: "SnoreTimeline · Apple Watch"),
        ]
        let t = Timeline(key, records)
        let h = t.highlights
        XCTAssertEqual(h.sleep, 540)
        XCTAssertEqual(h.sleep, Summary(t).values[.sleep])
        XCTAssertEqual(h.deep, 150)
        XCTAssertEqual(h.awake, 60)
        XCTAssertEqual(h.wakeCount, 1)
        XCTAssertFalse(h.estimated)
        XCTAssertEqual(try XCTUnwrap(h.efficiency), 0.90, accuracy: 0.00001)
    }

    func testHeaderMarksStageEstimateExcludesGapsAndMotion() throws {
        let stages = [sleepLabel("Core", 0, 120), sleepLabel("Awake", 120, 180), sleepLabel("Deep", 480, 600)]
        let motion = (210..<230).map {
            Reading(
                .gyro, midnight.addingTimeInterval(Double($0)), "Sensor Logger", "max", 0.5,
                extra: ["mean rad/s": "0.2"])
        }
        for extra in [[], [sleepLabel("In bed", 0, 600)], [sleepLabel("In bed", 0, 30)]] {
            let t = Timeline(key, stages + motion + extra)
            XCTAssertEqual(t.wakes.count, 2)
            XCTAssertEqual(t.highlights.wakeCount, 1)
            XCTAssertTrue(t.highlights.estimated)
            XCTAssertEqual(try XCTUnwrap(t.highlights.efficiency), 0.8, accuracy: 0.00001)
        }
        let noStages = Timeline(key, motion).highlights
        XCTAssertNil(noStages.efficiency)
        XCTAssertNil(noStages.wakeCount)
        XCTAssertNil(noStages.sleep)
        let missing = Timeline(key, [sleepLabel("Core", 0, 60)]).highlights
        XCTAssertNil(missing.efficiency)
        XCTAssertNil(missing.deep)
        XCTAssertNil(missing.awake)
        let conflict = Timeline(key, stages + [sleepLabel("Awake", 15, 25)]).highlights
        XCTAssertNil(conflict.efficiency)
    }

    func testMinuteReadoutsUseOnlyTheCurrentMinute() {
        let records = [
            sleepLabel("Core", 0, 30), sleepLabel("Deep", 30, 60),
            sleepLabel("REM", 0, 60, source: "SnoreTimeline · Apple Watch"),
            Reading(.temperature, midnight, "Meter Pro", "Temp", 68.5),
            Reading(.heart, midnight, "Health · Watch", "HR", 58),
            Reading(.heart, midnight.addingTimeInterval(10), "Health · Watch", "HR", 61),
            Reading(.gyro, midnight, "Sensor Logger", "max", 0.05, extra: ["mean rad/s": "0.024"]),
            Reading(.snore, midnight, "SnoreTimeline", "snoring"),
            Reading(.snore, midnight.addingTimeInterval(20), "SnoreTimeline", "snoring"),
            Reading(.recording, midnight, "SnoreTimeline", "Recording", end: midnight.addingTimeInterval(60)),
            Reading(.pause, midnight, "SnoreTimeline", "pause", 11.5),
            PAPText.row(.maskOn, at: midnight, duration: nil),
            PAPText.row(.central, at: midnight.addingTimeInterval(4), duration: 12),
            PAPText.row(.maskOff, at: midnight.addingTimeInterval(120), duration: nil),
        ]
        let t = Timeline(key, records)
        let i = t.index(midnight)
        let m = t.minutes[i]
        XCTAssertEqual(m.readout(.stage, stageSource: t.stages.first?.source), "Core → Deep")
        XCTAssertEqual(m.readout(.heart), "58–61 bpm")
        XCTAssertEqual(m.readout(.temperature), "68.5°F")
        XCTAssertEqual(m.readout(.gyro), "0.024 rad/s")
        XCTAssertEqual(m.readout(.snore), "2/min")
        XCTAssertEqual(m.readout(.loud), "0/min")
        XCTAssertEqual(m.readout(.pause), "11.5 s")
        XCTAssertEqual(m.readout(.mask), "On · C 12s")
        XCTAssertEqual(m.excluding([.heart]).readout(.heart), "—")
        XCTAssertEqual(t.minutes[i + 1].readout(.heart), "—")
        XCTAssertEqual(t.minutes[i + 1].readout(.loud), "—")
        XCTAssertEqual(t.minutes[i + 1].readout(.pause), "—")
        XCTAssertEqual(t.minutes[i + 1].readout(.mask), "On")
    }

    func testMonthLayoutAndPacificBoundaries() throws {
        let december = NightMonth(containing: midnight)
        XCTAssertEqual(december.leadingBlanks, 2)
        XCTAssertEqual(december.keys.first, "2026-12-01")
        XCTAssertEqual(december.keys.last, "2026-12-31")
        XCTAssertEqual(december.shifted(by: 1).keys.first, "2027-01-01")
        XCTAssertEqual(december.shifted(by: -1).keys.first, "2026-11-01")
        let leap = NightMonth(containing: try XCTUnwrap(Pacific.parseDay("2024-02-01")))
        XCTAssertEqual(leap.keys.count, 29)
        let march = NightMonth(containing: try XCTUnwrap(Pacific.parseDay("2026-03-08")))
        XCTAssertEqual(Set(march.keys).count, 31)
        XCTAssertEqual(march.keys[8], "2026-03-09")
        XCTAssertEqual(march.leadingBlanks, 0)
        XCTAssertEqual(Set(december.shifted(by: -1).keys).count, 30)
        XCTAssertEqual(Pacific.night(midnight), key)
    }

    func testCalendarCountsPersistForLegacyNightsAndStayCurrent() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = Library(root: dir)
        let t = midnight.addingTimeInterval(-120)
        let sleep = Reading(.stage, t, "Health · Watch", "Core", end: midnight)
        let old = [sleep, Reading(.hrv, midnight, "Health · Watch", "SDNN", 37)]
        let original = try JSONEncoder().encode(old)
        let file = dir.appendingPathComponent(key + ".night")
        try original.write(to: file)
        let lazyIndex = try await lib.inventory(key)
        XCTAssertEqual(lazyIndex.total(), 2)
        XCTAssertEqual(lazyIndex.count(.health, metric: .stage), 1)
        XCTAssertEqual(try Data(contentsOf: file), original)
        let cached = try await Library(root: dir).inventory(key)
        XCTAssertEqual(lazyIndex, cached)
        var rows = old + (try read("Motion.zip")) + (try read("Meter.csv"))
        rows += try read("Oximeter.csv")
        rows += try snore()
        let mask = PAPText.row(.maskOn, at: midnight, duration: nil)
        rows.append(mask)
        _ = try await lib.merge(rows)
        _ = try await lib.merge(rows)
        let info = try await lib.inventory(key)
        XCTAssertTrue(NightSource.allCases.allSatisfy { info.count($0) > 0 })
        XCTAssertEqual(info.count(.health), 2)
        XCTAssertEqual(info.count(.motion), 3)
        XCTAssertEqual(info.count(.room), 11)
        XCTAssertEqual(info.count(.room, metric: .co2), 1)
        XCTAssertEqual(info.count(.oximeter), 3)
        XCTAssertEqual(info.count(.snore, metric: .hrv), 1)
        XCTAssertEqual(info.total(.hrv), 2)
        XCTAssertEqual(info.total(.dose), 0)
        XCTAssertEqual(info.total(), Set(rows.filter { !$0.auxiliary }).count)
        try await lib.replacePAP([], for: key)
        let updated = try await lib.inventory(key)
        XCTAssertEqual(updated.total(), info.total() - 1)
        XCTAssertEqual(updated.count(.cpap), 0)
        let next = try await lib.inventory("2026-12-21")
        XCTAssertEqual(next.total(), 0)
    }

    func testHiddenMetricsArePresentationOnly() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = Library(root: dir)
        let rows = [
            Reading(.heart, midnight, "Health · Watch", "Heart rate", 65),
            Reading(.hrv, midnight, "Health · Watch", "HRV", 55),
            Reading(.co2, midnight, "Meter Pro", "CO2", 600),
        ]
        _ = try await library.merge(rows)
        let t = try await library.night(key)
        let card = t.minutes[t.index(midnight)]
        let hidden: Set<Metric> = [.heart, .hrv]
        try await library.saveHiddenMetrics(hidden)
        let persisted = await Library(root: dir).hiddenMetrics()
        XCTAssertEqual(persisted, hidden)
        XCTAssertEqual(card.excluding(persisted).readings.map(\.kind), [.co2])
        XCTAssertEqual(card.excluding(t.available).readings.count, 0)
        XCTAssertEqual(card.readings.count, 3)
        XCTAssertEqual(Summary(t).values[.heart], 65)
        XCTAssertTrue(Export.csv(t).contains("Heart rate"))
        let counts = try await library.inventory(key)
        XCTAssertEqual(counts.total(), 3)
        try await library.saveHiddenMetrics([])
        let restored = await library.hiddenMetrics()
        XCTAssertEqual(card.excluding(restored).readings, card.readings)
    }

    func testMotionZIPAndStandalone() throws {
        let records = try read("Motion.zip")
        XCTAssertEqual(records.count, 4)
        let gyros = records.filter { $0.kind == .gyro }
        XCTAssertEqual(gyros, try read("Gyroscope.csv"))
        XCTAssertEqual(gyros.map(\.start), [midnight, midnight.addingTimeInterval(2)])
        XCTAssertEqual(gyros.first?.value, 5)
        XCTAssertEqual(gyros.first?.extra["mean rad/s"], "3.0")
        XCTAssertEqual(records.first { $0.kind == .gravity }?.extra["z"], "-1.0")
        XCTAssertEqual(records.last?.kind, .metadata)
        XCTAssertTrue(try read("GyroscopeUncalibrated.csv").isEmpty)
    }
    func testMeterBlanksAndMissingMinute() throws {
        let rows = try read("Meter.csv")
        XCTAssertEqual(rows.count, 11)
        XCTAssertEqual(rows.first?.value, 68)
        let t = Timeline(key, rows)
        XCTAssertTrue(t.minutes[t.index(midnight)].readings.isEmpty)
        XCTAssertEqual(rows.filter { $0.kind == .co2 }.count, 1)
    }
    #if canImport(HealthKit) && !SWIFT_PACKAGE
        func testGeneralPermissionRequestExcludesMedicationTypes() {
            let types = WatchReader.standardReadTypes
            let identifiers = Set(types.map(\.identifier))
            XCTAssertEqual(identifiers.count, 9)
            XCTAssertTrue(identifiers.contains(HKCategoryTypeIdentifier.sleepAnalysis.rawValue))
            XCTAssertTrue(identifiers.contains(HKQuantityTypeIdentifier.heartRate.rawValue))
            XCTAssertTrue(types.allSatisfy { $0 is HKQuantityType || $0 is HKCategoryType })
            XCTAssertFalse(types.contains { $0.requiresPerObjectAuthorization() })
            #if compiler(>=6.2)
                if #available(iOS 26.0, *) {
                    XCTAssertFalse(identifiers.contains(HKObjectType.userAnnotatedMedicationType().identifier))
                    XCTAssertFalse(identifiers.contains(HKObjectType.medicationDoseEventType().identifier))
                }
            #endif
        }
    #endif

    func testWatchMapping() throws {
        struct Sample: Decodable {
            let start, end: String
            let code: Int
            let oxygen: Double
        }
        let sample = try JSONDecoder().decode(Sample.self, from: Data(contentsOf: file("Health.json")))
        let a = Pacific.instant(sample.start)!
        let b = Pacific.instant(sample.end)!
        let stage = HealthMapper.stage(sample.code, from: a, to: b, device: "Watch")
        XCTAssertEqual(stage?.stageName, "Deep")
        let sat = HealthMapper.quantity(
            .oxygen, from: a, to: b, device: "Watch", label: "oxygen", value: sample.oxygen)
        XCTAssertEqual(sat.value, 97)
        XCTAssertNil(HealthMapper.stage(99, from: a, to: b, device: "Watch"))
    }
    func testSnoreZipAndOverlappingImports() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = Library(root: dir)
        let records = try snore()
        _ = try await lib.merge(records)
        _ = try await lib.merge(try read("Detected Events.csv"))
        let t = try await lib.night(key)
        XCTAssertEqual(t.raw.count, records.count)
        XCTAssertEqual(t.stages.count, 2)
        XCTAssertEqual(t.wakes.count, 1)
        XCTAssertEqual(t.wakes.first?.id, midnight)
        XCTAssertEqual(t.raw.first { $0.kind == .hrv }?.value, 60)
        let pause = try XCTUnwrap(t.raw.first { $0.kind == .pause })
        XCTAssertTrue(pause.blockage)
        XCTAssertEqual(pause.start, midnight.addingTimeInterval(-12))
        XCTAssertEqual(pause.extra["Recovery Sound"], "a, \"sound\"")
        let summary = Summary(t)
        XCTAssertEqual(summary.values[.snoring], 50)
        XCTAssertEqual(summary.values[.sleep], 60)
        XCTAssertEqual(summary.values[.pauses], 1)
        XCTAssertEqual(summary.values[.heart], 60)
        XCTAssertNil(summary.values[.bed])
        XCTAssertTrue(t.raw.contains { $0.kind == .aggregate })
        XCTAssertTrue(t.raw.contains { $0.kind == .estimate })
        let before = t.context(t.wakes[0])
        XCTAssertEqual(before.count, 7)
        XCTAssertEqual(before[0].id, midnight.addingTimeInterval(-300))
        XCTAssertEqual(before[4].first(.pause)?.value, 12)
        XCTAssertEqual(before[5].first(.stage)?.label, "Awake")
        var note = Notes()
        note.stress = 0
        try await lib.log(note, for: key)
        let stored = try await lib.notes(key)
        XCTAssertEqual(stored.stress, 0)
        let history = try await lib.history()
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.values[.deep], 60)
        let csv = Export.csv(t)
        XCTAssertEqual(csv.components(separatedBy: "\r\n").count, t.minutes.count + 2)
        XCTAssertTrue(csv.contains("2026-12-21T00:00:00.000-08:00"))
    }
    func testRingImportAcrossMidnightAndGaps() throws {
        let rows = try read("O2Ring S _20261220235958.csv")
        let t = Timeline(key, rows)
        XCTAssertEqual(Set(rows.map { Pacific.night($0.start) }), [key])
        XCTAssertEqual(t.ring.count, 6)
        XCTAssertEqual(t.ring.minimum, 87)
        XCTAssertEqual(t.ring.reminders, 1)
        XCTAssertEqual(t.ring.secondsBelow, 4)
        XCTAssertEqual(t.ring.lows.map(\.samples), [2, 1, 1])
        XCTAssertEqual(t.ring.lows.first?.id, midnight.addingTimeInterval(-1))
        XCTAssertEqual(t.ring.lows.first?.end, midnight.addingTimeInterval(1))
        XCTAssertEqual(t.ring.lows.first?.motion, true)
        XCTAssertEqual(t.ring.lows.last?.motion, false)
        let inventory = NightInventory(rows)
        XCTAssertEqual(inventory.count(.oximeter, metric: .ringPulse), 6)
        XCTAssertEqual(inventory.count(.oximeter, metric: .ringMotion), 8)
        XCTAssertEqual(inventory.count(.health), 0)
        XCTAssertTrue(t.wakes.isEmpty)
        XCTAssertEqual(Summary(t).values[.ringBelow], 4)
        XCTAssertEqual(t.minutes[t.index(midnight)].readout(.ringOxygen), "87–96%")
        let export = Export.csv(t)
        XCTAssertTrue(export.contains("ring_spo2_below_90_s"))
        XCTAssertTrue(export.contains("O2 Reminder"))
        XCTAssertTrue(export.contains("O2Ring S"))
    }

    func testRingKeepsWatchAndNearbyMarkersSeparate() throws {
        let rows = try read("O2Ring S _20261220235958.csv")
        let watch = Reading(.oxygen, midnight, "Health · Watch", "SpO2", 72)
        let pap = PAPText.row(.central, at: midnight.addingTimeInterval(-65), duration: 12)
        let late = PAPText.row(.obstructive, at: midnight.addingTimeInterval(1), duration: 30)
        let pause = Reading(.pause, midnight, "SnoreTimeline", "breathing_disruption", 15)
        let t = Timeline(key, rows + [watch, pap, late, pause])
        XCTAssertEqual(t.ring.minimum, 87)
        XCTAssertEqual(t.ring.nearby(try XCTUnwrap(t.ring.lows.first)).map(\.kind), [.central, .pause])
        XCTAssertEqual(t.minutes[t.index(midnight)].readout(.oxygen), "72%")
        XCTAssertNil(Summary(Timeline(key, [watch])).values[.ringBelow])
        XCTAssertEqual(Summary(Timeline(key, rows.filter { $0.value == 90 })).values[.ringBelow], 0)
    }

    func testRingMergesRenamedExportsAndRejectsAmbiguousTimes() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = Library(root: folder)
        let path = folder.appendingPathComponent("download.csv")
        let text = """
        Time,Oxygen Level,Pulse Rate,Motion,O2 Reminder,PR Reminder
        00:00:00 Dec 01 2026,88,77,0,1,0
        01:30:00 Nov 1 2026,89,70,0,0,0
        02:30:00 Mar 8 2026,89,70,0,0,0
        00:00:01 Dec 1 2026,0,0,0,0,0
        00:00:02 Dec 1 2026,255,255,0,0,0
        """
        try text.write(to: path, atomically: true, encoding: .utf8)
        let (days, warnings) = try await lib.importFile(path, keepAudio: false)
        XCTAssertEqual(days, ["2026-11-30"])
        XCTAssertTrue(warnings.contains { $0.contains("2 invalid or ambiguous") })
        _ = try await lib.importFile(path, keepAudio: false)
        let t = try await lib.night("2026-11-30")
        XCTAssertEqual(t.ring.count, 1)
        XCTAssertEqual(t.ring.secondsBelow, 1)
        XCTAssertEqual(t.raw.filter { $0.kind == .ringPulse }.count, 1)
        _ = try await lib.merge([Reading(.ringOxygen, t.ring.lows[0].id, O2Ring.source, "Oxygen Level", 92)])
        let revised = try await lib.night("2026-11-30")
        XCTAssertEqual(revised.ring.secondsBelow, 0)
        XCTAssertEqual(revised.ring.count, 1)
    }

    func testFullRingFileWhenProvided() async throws {
        guard let path = ProcessInfo.processInfo.environment["RING_FILE"] else {
            throw XCTSkip("Optional local O2Ring S export")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let lib = Library(root: folder)
        let (keys, _) = try await lib.importFile(URL(fileURLWithPath: path), keepAudio: false)
        XCTAssertFalse(keys.isEmpty)
        var validated = 0
        for key in keys {
            let night = try await lib.night(key)
            let oxygen = night.raw.filter { $0.kind == .ringOxygen }
            guard let first = oxygen.first else { continue }
            let levels = oxygen.compactMap(\.value)
            let mean = levels.reduce(0, +) / Double(levels.count)
            XCTAssertEqual(night.ring.count, levels.count)
            XCTAssertEqual(try XCTUnwrap(night.ring.mean), mean, accuracy: 0.00001)
            XCTAssertEqual(night.ring.minimum, levels.min())
            let below = levels.filter { $0 < RingReport.threshold }.count
            XCTAssertEqual(night.ring.secondsBelow, below)
            XCTAssertEqual(night.ring.lows.reduce(0) { $0 + $1.samples }, below)
            let inv = try await lib.inventory(key)
            XCTAssertEqual(inv.count(.oximeter, metric: .ringOxygen), levels.count)
            XCTAssertTrue(Export.csv(night).contains(Pacific.stamp(first.start)))
            validated += 1
        }
        XCTAssertGreaterThan(validated, 0)
    }

    func testOximeter() throws {
        let rows = try read("Oximeter.csv")
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.first?.value, 97)
        XCTAssertEqual(rows.last!.start.timeIntervalSince(rows.first!.start), 1.123, accuracy: 0.001)
    }
    func testPAPReviewAndIncompletePair() throws {
        let text = try String(contentsOf: file("myAir.txt"), encoding: .utf8)
        let events = try PAPText(text).events(for: key)
        XCTAssertEqual(events.map(\.kind), [.maskOn, .central, .obstructive, .maskOff])
        XCTAssertEqual(events[1].value, 12)
        XCTAssertEqual(events[2].start, midnight.addingTimeInterval(60))
        XCTAssertEqual(Summary(Timeline(key, events)).values[.cpap], 28800)
        let incomplete = Timeline(key, Array(events.dropLast()))
        XCTAssertNil(Summary(incomplete).values[.cpap])
        XCTAssertFalse(incomplete.warnings.isEmpty)
    }
    func testClockAndDST() {
        XCTAssertEqual(Pacific.night(midnight), key)
        XCTAssertEqual(Pacific.label(key), "Dec 20→21")
        XCTAssertEqual(Pacific.label("2026-12-31"), "Dec 31→Jan 1")
        XCTAssertEqual(Pacific.window("2026-10-31").duration, 19 * 3600)
        XCTAssertEqual(Pacific.window("2026-03-07").duration, 17 * 3600)
        let f = Pacific.format("yyyy-MM-dd HH:mm")
        XCTAssertNil(Pacific.local("2026-11-01 01:15", formatter: f))
        XCTAssertNil(Pacific.local("2026-03-08 02:15", formatter: f))
    }
    func testMovementGapsAndOffset() {
        let m = (0..<12).map { i in
            Reading(
                .gyro, midnight.addingTimeInterval(Double(i)), "Test gyro", "Gyroscope max", 0.2,
                extra: ["mean rad/s": "0.03"])
        }
        XCTAssertEqual(Timeline(key, m).wakes.count, 1)
        XCTAssertTrue(Timeline(key, m.filter { $0.start != m[4].start }).wakes.isEmpty)
        let stages = [
            Reading(
                .stage, midnight.addingTimeInterval(3600), "Health Watch", "Awake",
                end: midnight.addingTimeInterval(3610))
        ]
        XCTAssertFalse(Timeline(key, stages + m).warnings.isEmpty)
    }
    func testUpdatedClusterInOverlappingExport() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = Library(root: dir)
        var event = try XCTUnwrap(try snore().first { $0.kind == .pause })
        _ = try await lib.merge([event])
        event.extra["Cluster"] = "updated"
        _ = try await lib.merge([event])
        let t = try await lib.night(key)
        XCTAssertEqual(t.raw.count, 1)
        XCTAssertEqual(t.raw.first?.extra["Cluster"], "updated")
    }

    func testMissingCoverageIsNotSilence() throws {
        let onlySummary = try read("Nightly Summaries.csv")
        let t = Timeline(key, onlySummary)
        XCTAssertNil(Summary(t).values[.snoring])
        XCTAssertNil(Summary(t).values[.pauses])
        XCTAssertNil(Summary(t).values[.wakes])
        let events = try read("Detected Events.csv")
        let partial = Timeline(key, events)
        XCTAssertNil(Summary(partial).values[.snoring])
        XCTAssertNil(partial.minutes[0].first(.snore))
    }
    func testCombinedNight() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let lib = Library(root: dir)
        for name in ["SnoreTimeline_Report_2026-12-14_to_2026-12-21.zip", "Motion.zip", "Meter.csv", "Oximeter.csv"] {
            _ = try await lib.importFile(file(name), keepAudio: false)
        }
        let pap = try PAPText(String(contentsOf: file("myAir.txt"), encoding: .utf8)).events(for: key)
        try await lib.replacePAP(pap, for: key)
        let rows = [
            HealthMapper.stage(
                0, from: midnight.addingTimeInterval(-90), to: midnight.addingTimeInterval(60), device: "Phone")!,
            HealthMapper.stage(4, from: midnight.addingTimeInterval(-60), to: midnight, device: "Apple Watch")!,
            HealthMapper.stage(2, from: midnight, to: midnight.addingTimeInterval(60), device: "Apple Watch")!,
            HealthMapper.quantity(
                .heart, from: midnight, to: midnight, device: "Apple Watch", label: "Heart rate", value: 68),
        ]
        _ = try await lib.merge(rows)
        let t = try await lib.night(key)
        let m = t.minutes[t.index(midnight)]
        XCTAssertTrue(m.big)
        XCTAssertEqual(m.first(.gyro)?.extra["observed s"], "2")
        XCTAssertEqual(m.first(.gravity)?.extra["z"], "-1.0000")
        XCTAssertNil(m.first(.co2))
        XCTAssertNotNil(m.first(.mask))
        XCTAssertEqual(t.wakes.count, 1)
        XCTAssertEqual(t.context(t.wakes[0])[4].first(.oxygen)?.value, 97)
        let s = Summary(t)
        XCTAssertEqual(s.values[.heart], 68)
        XCTAssertEqual(s.values[.sleep], 60)
        XCTAssertEqual(s.values[.bed], 150)
        XCTAssertEqual(s.values[.cpap], 28800)
        let csv = Export.csv(t)
        XCTAssertTrue(csv.contains("Mask on period"))
        XCTAssertTrue(csv.contains("Gyroscope max"))
        XCTAssertTrue(csv.contains("Apple Watch"))
        XCTAssertTrue(csv.contains("Likely Full Airway Blockage"))
        XCTAssertTrue(csv.contains("Meter Pro"))
        try await lib.replacePAP([], for: key)
        let updated = try await lib.night(key)
        XCTAssertTrue(updated.mask.isEmpty)
        XCTAssertEqual(updated.wakes.count, 1)
    }

    func testLargeMotionWhenProvided() throws {
        guard let path = ProcessInfo.processInfo.environment["GYRO_FILE"] else {
            throw XCTSkip("Optional generated stress file")
        }
        let values = try FileImport().read(URL(fileURLWithPath: path)).rows
        XCTAssertEqual(values.count, 30000)
        XCTAssertEqual(values.last?.extra["samples"], "100")
    }
}
