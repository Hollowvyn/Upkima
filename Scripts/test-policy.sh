#!/bin/bash
# Exercise the packaged CLI's settings and preview path with disposable data only.
set -euo pipefail
cd "$(dirname "$0")/.."
cli="${1:-.build/debug/upkima-cli}"
policy=docs/examples/folder-policy.yaml
fixture=$(mktemp -d /private/tmp/upkima-policy.XXXXXX)
trap 'rm -rf "$fixture"' EXIT
root="$fixture/files"
store="$fixture/store"
mkdir -p "$root/Downloads/Archive/2026-01-01" "$root/ScreenCapture/Screenshots" "$root/ScreenCapture/ScreenRecordings"
printf 'fixture PDF\n' > "$root/Downloads/old.pdf"
touch -mt 202201011200 "$root/Downloads/old.pdf"
printf 'untracked archive fixture\n' > "$root/Downloads/Archive/2026-01-01/untracked.pdf"
stamp=$(date '+%Y-%m-%d at %H.%M.%S')
printf 'screenshot fixture\n' > "$root/ScreenCapture/Screenshots/Screenshot $stamp.png"
printf 'recording fixture\n' > "$root/ScreenCapture/ScreenRecordings/Screen Recording $stamp.mov"

"$cli" validate "$policy" --root "$root"
"$cli" dry-run "$policy" --root "$root" > "$fixture/dry-run.txt"
cat "$fixture/dry-run.txt"
grep -F 'LEAVE   old.pdf' "$fixture/dry-run.txt"
grep -E 'MATCH.* → [0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}_screenshot[.]png' "$fixture/dry-run.txt"
grep -E 'MATCH.* → [0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}_screen-recording[.]mov' "$fixture/dry-run.txt"
! grep -F 'untracked.pdf' "$fixture/dry-run.txt" || { echo 'Dry run scanned an untracked archive.' >&2; exit 1; }

sed 's/watching: false/watching: true/g' "$policy" > "$fixture/watching.yaml"
if "$cli" apply "$fixture/watching.yaml" --root "$root" --store "$fixture/unauthorized" --rollback "$fixture/refused.json"; then
    echo 'Automatic moves were accepted without an explicit opt-in.' >&2
    exit 1
fi
test ! -e "$fixture/unauthorized"
test ! -e "$fixture/refused.json"
"$cli" apply "$fixture/watching.yaml" --root "$root" --store "$fixture/authorized" \
    --rollback "$fixture/authorized-before.json" --allow-automation
"$cli" export --store "$fixture/authorized" --root "$root" | grep -F 'watching: true'
"$cli" rollback "$fixture/authorized-before.json" --store "$fixture/authorized"

"$cli" apply "$policy" --root "$root" --store "$store" --rollback "$fixture/previous.json"
test "$(stat -f '%Lp' "$fixture/previous.json")" = 600
"$cli" export --store "$store" --root "$root" > "$fixture/saved.yaml"
"$cli" validate "$fixture/saved.yaml" --root "$root"
"$cli" dry-run "$fixture/saved.yaml" --root "$root" --store "$store"
"$cli" apply "$fixture/saved.yaml" --root "$root" --store "$store" --rollback "$fixture/no-op.json" | tee "$fixture/reapply.txt"
grep -F 'Policy already applied' "$fixture/reapply.txt"
test ! -e "$fixture/no-op.json"

sed 's/days: "60"/days: "61"/' "$policy" > "$fixture/updated.yaml"
"$cli" apply "$fixture/updated.yaml" --root "$root" --store "$store" --rollback "$fixture/update-previous.json"
if "$cli" rollback "$fixture/previous.json" --store "$store"; then
    echo 'Rollback overwrote a later update.' >&2
    exit 1
fi
"$cli" rollback "$fixture/update-previous.json" --store "$store"
"$cli" rollback "$fixture/previous.json" --store "$store"
"$cli" export --store "$store" --root "$root" | grep -F 'folders: []'
test -e "$root/Downloads/old.pdf"
test -e "$root/Downloads/Archive/2026-01-01/untracked.pdf"
test -e "$root/ScreenCapture/Screenshots/Screenshot $stamp.png"
test -e "$root/ScreenCapture/ScreenRecordings/Screen Recording $stamp.mov"
echo 'CLI fixture workflow passed.'
