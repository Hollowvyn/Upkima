---
name: folder-rules-performance
description: Measure and reduce CPU time, idle wakeups, memory pressure and UI stalls in Folder Rules on macOS. Use when tuning FSEvents, watcher lifetimes, rescans, rule evaluation, editor samples, previews, or move and undo batches.
---

# Folder Rules Performance

## Start with the workload

Identify what repeats and what triggers it. For a review, give the hot call path and evidence. For a change, measure the same workload on both revisions, eliminate the work at its source and check the result. Use [Swift Concurrency](../swift-concurrency/SKILL.md) for actor boundaries, cooperative cancellation and task ownership.

Run the relevant check from the repository root on macOS.

| Workload | Check | What to compare |
| --- | --- | --- |
| Quiet startup, sparse ranked editor sample, repeated age checks | `.agents/skills/folder-rules-performance/scripts/measure.sh` | Median of three trials for each phase, in process CPU milliseconds. Check follow-up inspections separately. |
| Burst of arrivals | `swift test -c release --filter LargeFolderTests.tenThousandEntryBurst` | Activation and delivery latency, peak RSS, exactly 512 moves and 12 blocked conflicts. |
| Long idle | `.agents/skills/folder-rules-performance/scripts/measure.sh --idle` | Process CPU and accepted follow-up inspections over 130 seconds. Attach Instruments to the printed PID for wakeups and event sources. |
| UI stalls during real work | `TEST_LARGE_FOLDER=1 ./test-ui.sh` on an unlocked Mac, then Swift Tasks and Main Thread in Instruments as needed | Main-actor work, task count and the interaction that stalled. The harness focuses a real window. |

The [probe](scripts/Measure.swift) compiles optimized RuleCore and runs in a temporary directory. It warms the inventory of 9,999 text files and one PDF before starting a new-files-only watch. The editor sample ranks the PDF and the age test reuses an in-memory inventory ten times. Compilation and fixture creation are excluded.

Compare the first three seconds after activation separately from sustained idle. The probe counts completed, accepted inventories from any trigger and prints the first eight offsets from watch start. Look for early scans and later checks around 60 and 120 seconds. A scan in flight at the cutoff can go uncounted. Timing alone cannot distinguish FSEvents from alarms. Use a trace to attribute events or count OS wakeups. Never extrapolate these numbers to battery life or all folders.

For UI tests use the debug harness. The release app ignores `--ui-test` and can open the real store and resume live watchers.

## Find work that can disappear

- **Watching** — Trace `FileWatcher` → `ArrivalWatcher` → `Subscription.inspect` → `TimeEvaluation.ready` in `Sources/RuleCore`. Distinguish FSEvents, settling alarms, explicit rescans and periodic recovery. Preserve one buffered signal per subscription, cancellation on stop and the revision check after asynchronous reads. Avoid one task or timer per entry. Keep the 1.5-second monotonic stability window for eligible files and retained peers. Preserve the minute check for missed events and age transitions.
- **Rules and samples** — Trace `DraftPreview.load` and `Engine.scan`. Check cancellation during enumeration and before publishing. Keep the editor's 500-entry sample bound except when ranking requires all peers. Reserve destinations in the same order as full preview. Compute invariant rule data once per pass. Calendar-day thresholds use the current wall clock, including after wake.
- **UI and storage** — Follow `Sources/FolderRules/Workspace*.swift` through `Store.move` or `Store.undo`. Keep view state on the main actor. Look for discarded formatting, repeated history decoding and work performed before the first suspension. Preserve the single pending journal operation, live identity checks, exclusion updates and recovery order. Never run mutations concurrently to improve a timing.

## Verify the behavior

Exercise the affected cases first and run `swift test` for runtime changes. Watcher tests include free functions, so a suite-name filter alone can miss them. Cover stop/restart, replacement, partial transfers and protected files when changing scheduling. For rules, compare draft, preview and automatic results, including keep-newest, time boundaries and name collisions. Keep sidecar and symlink checks, undo protection and checkpoint overflow behavior intact.

Report the workload, baseline, changed result, correctness checks and any unmeasured tradeoffs. If timings are noisy, repeat them or report the operation count. Keep deployment, telemetry and user data out of the benchmark.
