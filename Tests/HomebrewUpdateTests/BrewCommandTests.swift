import Foundation
import Testing
@testable import HomebrewUpdate

struct BrewCommandTests {
    private func stub(_ script: String) throws -> URL {
        let brew = URL.temporaryDirectory.appending(component: "brew stub \(UUID().uuidString)")
        try Data("#!/bin/sh\nset -eu\n\(script)\n".utf8).write(to: brew, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
        return brew
    }

    @Test func preservesHomeAndRunsOnlyFixedCommandsWithoutPrompts() async throws {
        let brew = try stub("""
        test "$PATH" = "$(/usr/bin/dirname "$0"):/usr/bin:/bin:/usr/sbin:/sbin"
        test "$HOMEBREW_NO_ASK" = 1
        test "$HOMEBREW_NO_SUDO" = 1
        test "$HOMEBREW_NO_AUTO_UPDATE" = 1
        test "$HOMEBREW_NO_UPGRADE_QUIT_CASKS" = 1
        test "$HOMEBREW_NO_INSTALL_CLEANUP" = 1
        test "$HOMEBREW_NO_ANALYTICS" = 1
        test "$GIT_TERMINAL_PROMPT" = 0
        if read -r line; then exit 1; fi
        printf '%s\\n' "$@" > "$0.args"
        printf 'private diagnostic' >&2
        printf '%s' "$HOME"
        """)
        let args = brew.appendingPathExtension("args")
        defer {
            try? FileManager.default.removeItem(at: args)
            try? FileManager.default.removeItem(at: brew)
        }
        #expect(try await BrewCommand.refresh.run(brew: brew).isEmpty)
        #expect(try String(contentsOf: args, encoding: .utf8) == "update\n")
        let info = try await BrewCommand.info(.hollowvyn).run(brew: brew)
        #expect(String(decoding: info, as: UTF8.self) == ProcessInfo.processInfo.environment["HOME"])
        #expect(try String(contentsOf: args, encoding: .utf8) == "info\n--json=v2\n--cask\n\(HomebrewInstall.Tap.hollowvyn.cask)\n")
        #expect(try await BrewCommand.upgrade(.hollowvyn).run(brew: brew, timeout: .zero).isEmpty)
        #expect(try String(contentsOf: args, encoding: .utf8) == "upgrade\n--cask\n\(HomebrewInstall.Tap.hollowvyn.cask)\n")
    }

    @Test func readsOutputLargerThanAPipeBuffer() async throws {
        let brew = try stub("exec /usr/bin/head -c 262144 /dev/zero")
        defer { try? FileManager.default.removeItem(at: brew) }
        #expect(try await BrewCommand.info(.hollowvyn).run(brew: brew) == Data(count: 262144))
    }

    @Test func rejectsOversizedOutput() async throws {
        let brew = try stub("exec /usr/bin/head -c 1048577 /dev/zero")
        defer { try? FileManager.default.removeItem(at: brew) }
        await #expect(throws: BrewCommand.Failure.invalidOutput) {
            try await BrewCommand.info(.hollowvyn).run(brew: brew)
        }
    }

    @Test func discardsDiagnosticsAndPartialOutputOnFailure() async throws {
        let brew = try stub("echo private >&2; echo partial; exit 42")
        defer { try? FileManager.default.removeItem(at: brew) }
        await #expect(throws: BrewCommand.Failure.unsuccessful) {
            try await BrewCommand.info(.hollowvyn).run(brew: brew)
        }
    }

    @Test func reportsMissingExecutable() async {
        let missing = URL.temporaryDirectory.appending(component: UUID().uuidString)
        await #expect(throws: BrewCommand.Failure.launch) {
            try await BrewCommand.refresh.run(brew: missing)
        }
    }

    @Test func timesOutStalledChecks() async throws {
        let brew = try stub("exec /bin/sleep 5")
        defer { try? FileManager.default.removeItem(at: brew) }
        await #expect(throws: BrewCommand.Failure.timedOut) {
            try await BrewCommand.refresh.run(brew: brew, timeout: .milliseconds(50))
        }
    }
}
