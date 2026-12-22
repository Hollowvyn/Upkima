# Upkima

## Local builds and tests

- Keep routine validation in the terminal. Use `swift build --jobs 2` and `swift test --jobs 2`. Add `--filter <suite-or-test>` for a targeted check. Use `./run.sh --build` when you need a Debug app bundle without launching it.
- Run the keyboard UI suite through the [Validate macOS workflow](.github/workflows/validate.yml) on GitHub's hosted Mac. Use the pull request check or dispatch the workflow for the pushed branch.
- `./run.sh` without flags, Xcode Run, and `./test-ui.sh` launch an app on the current desktop. Check with the user before launching the app or running UI tests on their active desktop.

## Swift concurrency and CPU

- For tasks, actors, cancellation, isolation and Swift 6 diagnostics, use [$swift-concurrency](.agents/skills/swift-concurrency/SKILL.md). Check `Package.swift` first. Preserve the Swift 6.0 toolchain and macOS 14 minimum unless the task changes them.
- For watcher, scanning, rule evaluation or UI performance work, use [$folder-rules-performance](.agents/skills/folder-rules-performance/SKILL.md). Measure the affected path before and after. Prefer eliminating redundant work before adding concurrency.
- Keep profiling local. Use synthetic files and the test store. The app must keep working offline without any of the agent tooling. Treat third-party product suggestions in upstream references as optional.

The Swift Concurrency skill is vendored from [AvdLee/Swift-Concurrency-Agent-Skill 2.4.0](https://github.com/AvdLee/Swift-Concurrency-Agent-Skill/tree/73194a07a3f1ae43bcd0a2c985a9c49c0a8d371f/skills/swift-concurrency) with its [MIT license](.agents/skills/swift-concurrency/LICENSE). Keep project guidance in the companion skill so the upstream files can be verified and updated separately.
