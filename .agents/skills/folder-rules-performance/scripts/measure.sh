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

# Link the same optimized modules as the app without adding a product.
build=(--jobs 2 -c release --scratch-path "$scratch/build" --manifest-cache local)
export CLANG_MODULE_CACHE_PATH="$scratch/module-cache"
swift build "${build[@]}" --target MacFileSystem >&2
bin="$(swift build "${build[@]}" --show-bin-path)"

# Swift Build places wrapped objects beside the modules. The native build
# system used by earlier toolchains keeps the objects in each build folder.
modules="$bin"
objects=()
for module in FileSafety RuleCore RuleApplication MacFileSystem; do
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
swiftc -swift-version 6 -package-name "$package_id" -O -parse-as-library \
    -module-cache-path "$scratch/module-cache" -I "$modules" \
    "$here/Measure.swift" "${objects[@]}" -o "$scratch/measure"
cd "$scratch"
./measure "$@"
