# Versioned folder policy and CLI

Upkima uses the same rule planner for the app and the CLI. A policy defines an ordered list of rules for each source, the source's watch settings, and optional archive retention. The [example policy](examples/folder-policy.yaml) starts every source paused so it can be reviewed safely.

## Commands

A packaged release includes `Upkima.app/Contents/Helpers/upkima-cli`. The Homebrew cask also installs the `upkima-cli` command. To build just the CLI from source, use `swift build --product upkima-cli` and invoke `.build/debug/upkima-cli`.

| Command | Behavior |
| --- | --- |
| `upkima-cli validate POLICY [--root PATH]` | Validate the version, schema, dates, actions, paths, overlap and rule constraints without opening the store. |
| `upkima-cli dry-run POLICY [--root PATH] [--store DIR \| --live]` | Check matching, blocked and unmatched files against the proposed rules. When a store is supplied, also review recorded archive members. |
| `upkima-cli export (--store DIR \| --live) [--root PATH]` | Write YAML to standard output. Leave configuration authority and archive/activity records in the store. |
| `upkima-cli apply POLICY (--store DIR \| --live) --rollback FILE [--root PATH]` | Save a private rollback snapshot, then atomically update the selected source configurations. Do not move files. |
| `upkima-cli rollback FILE (--store DIR \| --live)` | Restore the preceding configuration if the current configuration is still the corresponding applied version. |

Use `--live` intentionally with the installed application **quit**. Its store lock excludes simultaneous writers. The CLI will not open production data by default. `--store` selects a separate fixture store with its own private key file; it never launches a watcher or reads the user's keychain. Changing the configuration of that store is separate from changing the installed app.

A policy with `watching: true` requires the additional `--allow-automation` flag on apply. Restoring automatic rules on rollback requires the same flag. Run dry-run first. Automatic cleanup only happens when the app subsequently runs the authorized watches. Exported watch settings are preserved, so reapplying an active configuration also requires explicit authorization.

## Try the example in a disposable directory

Run these commands from the repository root with the CLI already built. All file writes are within the new fixture folder. The source directories must exist before the CLI selects them. The fixture uses a PDF with an old modification date but a new arrival, and a native-style screenshot name aligned with its creation time. Existing dated folders with no transfer records are not enrolled in expiry.

```sh
sandbox=$(mktemp -d /private/tmp/upkima-policy.XXXXXX)
mkdir -p "$sandbox/files/Downloads/Archive/2026-01-01" \
  "$sandbox/files/ScreenCapture/Screenshots" \
  "$sandbox/files/ScreenCapture/ScreenRecordings"
cli=.build/debug/upkima-cli
policy=docs/examples/folder-policy.yaml
printf 'fixture PDF\n' > "$sandbox/files/Downloads/old.pdf"
touch -mt 202201011200 "$sandbox/files/Downloads/old.pdf"
printf 'untracked archive fixture\n' > "$sandbox/files/Downloads/Archive/2026-01-01/untracked.pdf"
stamp=$(date '+%Y-%m-%d at %H.%M.%S')
printf 'fixture screenshot\n' > "$sandbox/files/ScreenCapture/Screenshots/Screenshot $stamp.png"

"$cli" validate "$policy" --root "$sandbox/files"
"$cli" dry-run "$policy" --root "$sandbox/files"
"$cli" apply "$policy" --root "$sandbox/files" \
  --store "$sandbox/store" --rollback "$sandbox/previous.json"
"$cli" export --store "$sandbox/store" --root "$sandbox/files" > "$sandbox/saved.yaml"
"$cli" dry-run "$sandbox/saved.yaml" --root "$sandbox/files" --store "$sandbox/store"
"$cli" apply "$sandbox/saved.yaml" --root "$sandbox/files" \
  --store "$sandbox/store" --rollback "$sandbox/no-op.json"
"$cli" rollback "$sandbox/previous.json" --store "$sandbox/store"
```

The second apply reports that the policy is already applied and does not create another rollback. The rollback restores the empty initial configuration. Files stay in their original locations throughout. A first-run dry-run does not have the store's historical archive transfer records. Where Date Added is unavailable or capture evidence disagrees, the planner leaves the file in place for review.

## Policy format v1

The CLI accepts UTF-8 YAML with two-space indentation, block mappings and lists, double-quoted strings, plain strings, booleans, integers, and JSON-style arrays. It also accepts the existing native configuration JSON export. Advanced YAML syntax such as aliases, tags, multi-document streams, and multiline scalar blocks is rejected. Unknown keys and duplicate block mapping keys produce errors.

The required top-level keys are `policyVersion: 1` and `folders`. `checkUpdates` is optional. `protectedDirectories` is an optional list of paths; imported protections add to existing settings. Application-backup approvals and their tokens stay in the encrypted store.

A folder requires a stable UUID `id`, `path`, and `rules` list. `watching` defaults to false. `includeExisting` is optional and retains its native rule semantics. `archiveRetentionDays` schedules expiry for verified successful dated archive transfers from this source. Do not add a separate archive watcher.

Each rule requires a stable UUID `id` and `name`. `enabled` defaults to true. `extensions`, `contains`, `destination`, and `prefix` default to empty. The optional `conditions` mapping uses the native condition field names and comparisons, with missing members adopting their native defaults. Date counts use strings such as `days: "60"`. `ageBasis` is `modified`, `arrival`, or `capture`. The archived clock is evaluated through `archiveRetentionDays` using recorded successful transfer times.

Regular moves use a direct child `destination`, or `externalDestination: {path: ...}` written as a block mapping for another existing selected directory. `datedArchive: true` uses the named archive base and creates a local dated child on transfer. `trash: true` uses macOS Trash. `captureKind: screenshot` or `screenRecording` restricts matching to recognized captures. `renameInPlace: true` selects canonical capture naming in the source folder, preserving extensions. Existing rename patterns, prefixes, ignore rules and retention counts continue to use the native rule model and validation.

Relative paths are resolved under an explicitly supplied absolute `--root`; paths containing parent traversal are rejected. UUIDs and order are preserved on export. Source and destination selection stamps are omitted from YAML and selected again during apply. If an installed source at the same path is still the same directory, its installed UUID is retained, so repeated policy application is idempotent. A policy replaces the ordered rule list and watch settings for each listed source; other sources and existing protections are preserved. The CLI does not infer authority to access folders from a filename or old export.

## Recovery

Keep the private, non-overwriting rollback file outside all managed folders. Rollback reverses the configuration transaction; Activity remains the recovery path for already completed file operations. The CLI refuses configuration updates while a file operation still requires journal recovery. It also refuses a rollback after a later configuration edit, including a later apply. This guards against accidentally overwriting unrelated work.
