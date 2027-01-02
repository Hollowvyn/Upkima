#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

mode="${1:---vm}"
if [[ $# -gt 1 || ( "$mode" != --vm && "$mode" != --desktop ) ]]; then
    echo "Usage: ./test-ui.sh [--vm | --desktop]" >&2
    exit 2
fi

if [[ "${TEST_GUEST_SLEEP:-0}" == 1 && "${TEST_WAKE_ACCESS_ONLY:-0}" != 1 ]]; then
    echo "The native sleep check requires TEST_WAKE_ACCESS_ONLY=1." >&2
    exit 2
fi

if [[ "$mode" == --vm ]]; then
    tart="$(command -v tart || true)"
    tart="${tart:-$HOME/Applications/tart.app/Contents/MacOS/tart}"
    if [[ ! -x "$tart" ]]; then
        tart=/Applications/tart.app/Contents/MacOS/tart
    fi
    if [[ ! -x "$tart" ]]; then
        echo "Install Tart and create the upkima-ui VM before running the keyboard suite. See README.md." >&2
        exit 1
    fi
    vm=upkima-ui
    state="$("$tart" get "$vm" --format json | plutil -extract State raw -o - -)"
    if [[ "$state" != stopped ]]; then
        echo "The $vm guest is already in use. Stop it before running the keyboard suite." >&2
        exit 1
    fi
fi

swift build -c debug --product Upkima --jobs 2
bin="$(swift build -c debug --show-bin-path)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/UpkimaUI.XXXXXXXX")"
vm_pid=
vm_ready=false
guest_dir=

cleanup() {
    if [[ -n "$vm_pid" ]] && kill -0 "$vm_pid" 2>/dev/null; then
        if [[ "$vm_ready" == true ]]; then
            if [[ -n "$guest_dir" ]]; then
                "$tart" exec "$vm" /bin/rm -rf "$guest_dir" >/dev/null 2>&1 || true
            fi
            "$tart" stop "$vm" --timeout 20 >/dev/null 2>&1 || kill "$vm_pid" 2>/dev/null || true
        else
            kill "$vm_pid" 2>/dev/null || true
        fi
        wait "$vm_pid" 2>/dev/null || true
    fi
    rm -rf "$scratch"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ "$mode" == --desktop ]]; then
    "$bin/Upkima" --ui-test | tee "$scratch/test.log"
else
    vm_args=(--no-graphics --no-audio --no-clipboard)
    if [[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 26 ]]; then
        vm_args+=(--net-host)
    fi

    echo "Starting the $vm test VM..."
    "$tart" run "$vm" "${vm_args[@]}" >"$scratch/vm.log" 2>&1 &
    vm_pid=$!
    deadline=$((SECONDS + 120))
    # The agent can answer before the graphical login finishes and disconnect mid-copy.
    until "$tart" exec "$vm" /bin/sh -c '/usr/bin/pgrep -x -u "$(id -u)" Dock' >/dev/null 2>&1; do
        if ! kill -0 "$vm_pid" 2>/dev/null || (( SECONDS >= deadline )); then
            cat "$scratch/vm.log" >&2
            echo "The $vm guest did not become ready." >&2
            exit 1
        fi
        sleep 1
    done
    vm_ready=true
    guest_dir="$("$tart" exec "$vm" /usr/bin/mktemp -d /tmp/UpkimaUI.XXXXXXXX)"
    "$tart" exec -i "$vm" /bin/sh -ec 'cat > "$1"; chmod 700 "$1"' sh "$guest_dir/Upkima" <"$bin/Upkima"

    guest_env=("TEST_WAKE_ACCESS_ONLY=${TEST_WAKE_ACCESS_ONLY:-0}" "TEST_INVOICE_FIELDS_ONLY=${TEST_INVOICE_FIELDS_ONLY:-0}" "TEST_TEXT_MATCH_ONLY=${TEST_TEXT_MATCH_ONLY:-0}" "TEST_ACTIONS_ONLY=${TEST_ACTIONS_ONLY:-0}" "TEST_NESTED_ONLY=${TEST_NESTED_ONLY:-0}" "TEST_RESTORE_CONFIG_ONLY=${TEST_RESTORE_CONFIG_ONLY:-0}" "TEST_FOLDER_ALERTS_ONLY=${TEST_FOLDER_ALERTS_ONLY:-0}" "TEST_FOLDER_RULES_ONLY=${TEST_FOLDER_RULES_ONLY:-0}" "TEST_WATCH_HEALTH_ONLY=${TEST_WATCH_HEALTH_ONLY:-0}" "TEST_VOLUME_ONLY=${TEST_VOLUME_ONLY:-0}" "TEST_RETRIES_ONLY=${TEST_RETRIES_ONLY:-0}" "TEST_TRANSFERS_ONLY=${TEST_TRANSFERS_ONLY:-0}" "TEST_CONFLICTS_ONLY=${TEST_CONFLICTS_ONLY:-0}" "TEST_DATE_FOLDERS_ONLY=${TEST_DATE_FOLDERS_ONLY:-0}" "TEST_RENAME_ONLY=${TEST_RENAME_ONLY:-0}" "TEST_PATTERNS_ONLY=${TEST_PATTERNS_ONLY:-0}" "TEST_DATE_LOGIC_ONLY=${TEST_DATE_LOGIC_ONLY:-0}" "TEST_DECISIONS_ONLY=${TEST_DECISIONS_ONLY:-0}" "TEST_GROUP_LOGIC_ONLY=${TEST_GROUP_LOGIC_ONLY:-0}" "TEST_CONDITIONS_ONLY=${TEST_CONDITIONS_ONLY:-0}" "TEST_ORGANIZATION_ONLY=${TEST_ORGANIZATION_ONLY:-0}" "TEST_LIFECYCLE_ONLY=${TEST_LIFECYCLE_ONLY:-0}" "TEST_LARGE_FOLDER=${TEST_LARGE_FOLDER:-0}" "TEST_CLEANUP_ONLY=${TEST_CLEANUP_ONLY:-0}"
               "TEST_CLEANER_ONLY=${TEST_CLEANER_ONLY:-0}" "TEST_COMPONENTS_ONLY=${TEST_COMPONENTS_ONLY:-0}" "TEST_DUPLICATES_ONLY=${TEST_DUPLICATES_ONLY:-0}" "TEST_ARCHIVES_ONLY=${TEST_ARCHIVES_ONLY:-0}" "TEST_HEALTH_ONLY=${TEST_HEALTH_ONLY:-0}" "TEST_CLEANER_LIST_ONLY=${TEST_CLEANER_LIST_ONLY:-0}")
    if [[ -n "${TEST_SNAPSHOTS:-}" ]]; then
        "$tart" exec "$vm" /bin/mkdir "$guest_dir/snapshots"
        guest_env+=("TEST_SNAPSHOTS=$guest_dir/snapshots")
    fi
    test_status=0
    guest_command=("$guest_dir/Upkima" --ui-test)
    if [[ "${TEST_GUEST_SLEEP:-0}" == 1 ]]; then
        guest_env+=("TEST_GUEST_SLEEP=1")
        guest_command=(/bin/sh -ec 'cd "$1" && exec ./Upkima --ui-test' sh "$guest_dir")
        echo "Waiting for operator-controlled sleep when $guest_dir/pending-arrivals appears in $vm."
    fi
    "$tart" exec "$vm" /usr/bin/env "${guest_env[@]}" "${guest_command[@]}" \
        | tee "$scratch/test.log" || test_status=$?
    if [[ -n "${TEST_SNAPSHOTS:-}" ]]; then
        "$tart" exec "$vm" /usr/bin/tar -cf - -C "$guest_dir/snapshots" . \
            | tar -xf - -C "$TEST_SNAPSHOTS"
    fi
    if (( test_status != 0 )); then
        exit "$test_status"
    fi
fi

if [[ "${TEST_GUEST_SLEEP:-0}" == 1 ]] && ! grep -q '^Observed macOS sleep and wake lasting ' "$scratch/test.log"; then
    echo "The run did not verify a native sleep and wake." >&2
    exit 1
fi

if ! grep -q '^PASS ' "$scratch/test.log"; then
    echo "Upkima exited without running the UI checks." >&2
    exit 1
fi
