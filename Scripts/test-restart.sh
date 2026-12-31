#!/bin/bash
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd -P)"
cd "$here/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/UpkimaRestart.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT

export CLANG_MODULE_CACHE_PATH="$scratch/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
build=(--scratch-path "$scratch/build" --manifest-cache local --disable-sandbox --jobs 2)
swift build "${build[@]}" --target MacFileSystem
swift build "${build[@]}" --target LocalStore
bin="$(swift build "${build[@]}" --show-bin-path)"

# A standalone link keeps the crash harness out of the app and its manifest.
modules="$bin"
objects=()
for module in FileSafety RuleCore RuleApplication MacFileSystem AppUpdates LocalStore; do
    if [[ -f "$bin/$module.o" ]]; then
        files=("$bin/$module.o")
    else
        modules="$bin/Modules"
        files=("$bin/$module.build/"*.o)
    fi
    if [[ ! -f "${files[0]}" ]]; then
        echo "Could not find build objects for $module." >&2
        exit 1
    fi
    objects+=("${files[@]}")
done

package_id="$(printf '%s' "${PWD##*/}" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -c '[:alnum:]_' '_')"
case "$package_id" in
    [0-9]*) package_id="_$package_id" ;;
esac
swiftc -swift-version 6 -package-name "$package_id" -parse-as-library -I "$modules" \
    -module-cache-path "$CLANG_MODULE_CACHE_PATH" "$here/RecoveryProbe.swift" "${objects[@]}" \
    -o "$scratch/recovery-probe"

for scenario in before-rename after-rename manual-batch automatic-resume after-undo; do
    fixture="$scratch/$scenario"
    mkdir "$fixture"
    if "$scratch/recovery-probe" crash "$scenario" "$fixture" 2>"$fixture/crash.log"; then
        cat "$fixture/crash.log" >&2
        echo "Probe unexpectedly completed without process death: $scenario" >&2
        exit 1
    else
        status=$?
    fi
    if [[ $status -ne 137 ]]; then
        cat "$fixture/crash.log" >&2
        echo "Expected SIGKILL for $scenario, got exit status $status" >&2
        exit 1
    fi
    if ! "$scratch/recovery-probe" verify "$scenario" "$fixture" 2>"$fixture/restart.log"; then
        cat "$fixture/restart.log" >&2
        exit 1
    fi
done
