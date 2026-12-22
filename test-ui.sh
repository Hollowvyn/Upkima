#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c debug
bin="$(swift build -c debug --show-bin-path)"

log="$(mktemp "${TMPDIR:-/tmp}/FolderRulesUI.XXXXXXXX")"
trap 'rm -f "$log"' EXIT
"$bin/FolderRules" --ui-test | tee "$log"
if ! grep -q '^PASS ' "$log"; then
    echo "Folder Rules exited without running the UI checks." >&2
    exit 1
fi
