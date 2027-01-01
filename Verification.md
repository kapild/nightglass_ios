# Verification

## What was exercised

The cross-platform NightCore Swift package and its C streaming reader were compiled with Swift 6.0.3 on Linux. The packaged fixtures are synthetic and contain no personal exports. The test suite covers the following operations.

- Normalize Apple sleep category codes and oxygen fractions from a small JSON fixture.
- Open SnoreTimeline and motion ZIPs, handle quoted CSV fields, preserve raw fields, deduplicate overlapping records and apply updated cluster metadata.
- Read accelerometer and gyroscope data, skip uncalibrated files, preserve missing seconds, and avoid motion candidates across gaps.
- Parse myAir text after recognition, pair mask events, and retain incomplete events without inventing durations.
- Read Meter Pro and pulse oximeter samples, keep missing values absent, handle time zones and daylight-saving transitions, and flag nonoverlapping clocks.
- Merge six sources in a temporary library, verify a seven-minute wake window, summary values, notes, history, CSV and manual CPAP replacement.

Time in bed tests cover gaps, overlaps, final awakenings, connected In bed samples, unrelated recordings, missing stages and both Pacific clock changes. Header tests verify duration and count calculations with overlapping and adjacent intervals, multiple providers, incomplete in-bed coverage, gaps, conflicting stages and movement-only candidates. Minute tests cover stage changes, numeric ranges, motion, CPAP, event counts and missing readings. All 41 portable tests passed with all three optional validation inputs enabled.

Wake clock tests cover stage identity, gaps, transitions, conflicting labels, unspecified sleep, source selection, the example night, 15-degree sector at 2 AM, midnight wrap, gaps, overlapping and adjacent rows, sub-minute selection, two intervals in one minute, recordings longer than 12 hours and both Pacific clock changes. A separate Linux harness checked the extracted selection logic and saved appearance settings with placeholder color types, including the three earlier themes. These checks do not exercise SwiftUI rendering.

Phone activity tests cover all five sessions in the example, repeated Chrome sessions, totals by app, clipping, duplicate events, missing pairs, overlapping app switches, grouping nearby icons, the selected sleep source, Pacific midnight, daylight-saving changes and persistence across journal instances.

Calendar tests exercise month boundaries, daylight-saving changes, indexing old nights without rewriting their readings, duplicate imports and CPAP edits. Visibility tests exercise saved filters and preservation of the underlying data, statistics and CSV.

Ring tests exercise the O2Ring S header, renamed files, Pacific midnight and daylight-saving ambiguity, independent channel gaps, the strict threshold, consecutive seconds, device separation, nearby event windows, repeated imports, corrected readings and per-minute CSV output. Optional local checks cover the ring recording, library reload, calendar inventory, CSV, a chronological room monitor export and a generated 100 Hz gyroscope stress test. The repository contains only synthetic fixtures. Keep private files outside the project and use absolute paths for the optional tests.

## Apple-device checklist

The Swift sources for the iOS application were syntax-parsed. The Xcode project, scheme and property lists were checked structurally. Xcode, Apple SDK type checking, code signing, simulator and device execution were unavailable in this environment.

The iOS test target includes a regression test for the general Health permission list. It checks for both medication identifiers that require separate medication access. This test requires Xcode. The portable test suite cannot execute it.

1. Open the project, resolve the local NightCore package, run Product → Test, and launch on the signed phone. Confirm the Health permission prompt, then compare one staged night with the Watch in Health. The general Health prompt must exclude medication types. On iOS 26 or later, use Data → Choose medications to test the separate picker. Check that canceling or selecting no medications still allows the general Health import.
2. Import a selected real night from Files. Review warnings, source labels, times and sample counts. Import overlapping reports again and compare event counts. Leave audio disabled for the first run.
3. Import an actual myAir screenshot for the selected date. Compare the recognized text with the image before saving. Test correction, deletion, midnight and a missing mask-off.
4. Start vertical swipes directly on lower charts and check that the slider and minute card are reachable above the tab strip. Toggle the diagonal arrows twice. Verify horizontal selection, pinch zoom and a wake jump. Hide HRV, reopen the app, and confirm HRV remains available in full minute details. Open the calendar, filter by HRV and jump to another night. Save a note, close the app and reopen the night.
5. Export the PNG and CSV. Check that all visible lanes render and that the CSV Pacific offsets, missing samples and selected minute agree with the original files. Run a full-size recording on the phone with Xcode’s memory gauge before relying on daily use.
6. Tap Total sleep, compare sizes, palettes and themes, and relaunch after saving. Drag to both ends of the slider with the last chart near the bottom of the screen. Check that the readout stays below the slider, clears the last chart and time axis, and leaves space for the source label and minute details. Verify that it disappears 1.5 seconds after release. Compare its time, values and gaps with the minute card. Check hidden lanes, the tooltip switch and the layout on a small screen.
7. Open a night with Awake stages. Compare the clock and list to the stage source. Check the same colors on the compact and expanded clocks and the stage chart. Tap a REM or Core slice and check its start, end, duration and jump to the timeline. Tap a slice and a short interval in the list. Return to Timeline and check the highlighted start, duration and alignment across lanes. Scrub outside the wake, switch nights and hide the Sleep stages lane. Confirm no stale highlight remains.
8. Compare System, Light and Dark in the timeline, calendar, editor and tabs. Check that the PNG export stays legible in both system appearances. Check clock paging across a Pacific time change if data are available.
9. In Shortcuts, create an Is Opened and an Is Closed automation for one app with a fixed name and Run Immediately. Exercise a switch back to Nightglass. Check + → iPhone activity for both events. Test with Nightglass in the background and verify the phone does not open Nightglass for either action. The portable suite does not test iOS metadata extraction, action discovery, or Shortcuts execution.
10. After the next morning’s stage import, compare the one-hour card with the logged events. Tap an icon and a grouped marker. Check the per-app totals and the visibility toggle. Verify the card remains hidden on a night with no paired sessions.
11. Import the O2Ring S fixture, check three intervals below 90% totaling four seconds and tap each one. Verify that the 90% reading is unflagged, the missing oxygen second remains a gap, and the charts can be hidden independently.

12. Expand the time in bed row in Timeline and Night. Verify that only the marked start and end timestamps appear, with no motion prompt. Check large text, a narrow screen and a Pacific clock change. Collapse the row and confirm the duration stays visible. Compare the start with Watch In bed, a paired CPAP session and the first Watch stage, in that order. Check that the end matches the final Watch stage. Confirm that gaps remain visible on the clock and the sleep total is unchanged.
13. On an iPhone with recent history, open + → iPhone movement and choose Check iPhone movement. Check the permission request, unavailable and denied states, the activity window and timestamps, and that motion never changes the duration. The portable suite cannot exercise the Core Motion API.
