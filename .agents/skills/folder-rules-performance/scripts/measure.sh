#!/bin/bash
set -euo pipefail

if [[ $# -gt 1 || ($# -eq 1 && $1 != --idle && $1 != --arrival) ]]; then
    echo "Usage: $0 [--idle|--arrival]" >&2
    exit 2
fi

here="$(cd "$(dirname "$0")" && pwd -P)"
cd "$here/../../../.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/FolderRulesPerf.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT

# Keep the probe outside the app and its test targets. Build once for all trials.
swiftc -swift-version 6 -package-name FolderRules -O -whole-module-optimization Sources/RuleCore/*.swift \
    "$here/Measure.swift" -o "$scratch/measure"
cd "$scratch"
./measure "$@"
