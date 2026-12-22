#!/bin/bash
set -euo pipefail

if [[ $# -gt 1 || ($# -eq 1 && $1 != --idle) ]]; then
    echo "Usage: $0 [--idle]" >&2
    exit 2
fi

here="$(cd "$(dirname "$0")" && pwd -P)"
cd "$here/../../../.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/FolderRulesPerf.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT

# Keep the probe outside the app and its test targets. Build once for all trials.
swiftc -swift-version 6 -O -whole-module-optimization Sources/RuleCore/*.swift \
    "$here/Measure.swift" -o "$scratch/measure"
cd "$scratch"
./measure "$@"
