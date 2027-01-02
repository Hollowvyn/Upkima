# Folder lifecycle verification

Run with synthetic files in two independent folders on the same volume. Record the system version, filesystem and signing context on every run. A wake callback by itself does not establish that macOS slept.

## Results on 2027-01-02

| Environment | Scenario | Expected behavior | Result |
| --- | --- | --- | --- |
| macOS 27.0 (26A428), APFS, SwiftPM debug tests | Reconcile during quiet time and after another write | Keep both files pending, wait for the last chunk, deliver each name once | Passed in `TransferWaitTests` |
| macOS 27.0 (26A428), APFS, locally linked Swift probe | Terminate the process before and after rename, mid-batch, during automatic work and after Undo | Restore verified receipts or retire safe work without replay | All five cases passed in `bash Scripts/test-restart.sh` |
| macOS 26.6.2 (25G83), APFS, ad hoc debug executable in Tart | Sleep with a pending arrival and an unfinished transfer | Real macOS sleep and wake, then two complete files exactly once | Untested. With recording on and off, the guest rejected `pmset sleepnow` with `0xe00002e2` and exit 71. No wake event was observed. |
| Same guest | Reconcile with two pending files, finish the second write | Keep both pending, preserve both byte sequences and record each move once | Passed by calling the wake reconciliation directly |
| Same guest | Revoke directory access with POSIX mode 000, then restore the original mode | Only that folder pauses. The other watch files its PDF. A new PDF moves after restarting the first watch. | Passed. Four expected receipts in total and no unexpected prompt observed. |
| macOS 14.8.7 (23J520), APFS, ad hoc debug app in Tart | Reconcile the pending PDF and transfer, deny and restore POSIX access, then resume | File four complete PDFs once and keep the unrelated watch active | Passed. A separate request for native sleep failed with the same exit 71 as macOS 26.6.2. |
| macOS 14.8.7 and 26.6.2, APFS, ad hoc debug app in Tart | Revoke and restore a Files & Folders privacy grant | Pause only the affected source and resume after the grant is restored | Untested. Neither guest listed an Upkima grant to revoke after a synthetic Documents watch. |
| macOS 26.6.2 (25G83), APFS, ad hoc debug executable in Tart | Request sleep while two files are pending with the native check enabled | Reject a run without a verified sleep interval | Passed the negative control. The guest denied sleep and the test exited 1. Two separate attempts at VM suspension failed while saving the VM. Real sleep remains unverified. |

## Native sleep check

Use a dedicated test Mac with a signed debug build. Start `TEST_WAKE_ACCESS_ONLY=1 TEST_GUEST_SLEEP=1 ./test-ui.sh --desktop` on that Mac only. This opens a window and runs the test in a temporary store. The test never requests sleep or changes power settings. For a headless guest, omit `--desktop` and use the guest path printed by the script.

When the test creates `pending-arrivals` in the working directory, both PDFs are pending. Have the test operator put that system to sleep immediately and wake it after at least ten seconds. The first file has a five-second quiet interval. A late request invalidates the check. Check the system power log as well.

A passing native run requires the macOS sleep notification followed by wake and at least eight seconds of sleep measured by the difference between the continuous and suspending clocks. Both source files must still be pending on wake. The test appends the final chunk, checks the extended eight-second quiet period and verifies bytes and receipts. A missing wake, a short interval or an early move fails the test. The ordinary reconciliation run below cannot satisfy this check.

## Reproduce

1. Run `TEST_WAKE_ACCESS_ONLY=1 ./test-ui.sh` for the headless reconciliation and folder access regression. This test uses a temporary store, changes only its own temporary folder permissions and restores them. It never requests sleep.
2. For a real sleep check, use a dedicated test Mac. Enable new-file watches on two temporary folders with a PDF rule targeting `Filed`. Add a complete PDF and start a second PDF in two chunks. Check that Preview holds both files. Sleep while they are pending, wait longer than the quiet interval, then wake. Append the last chunk immediately. Verify the sleep and wake in the power log. Confirm the second file stays pending until the quiet period following its last write. Compare the final bytes and confirm one Activity row per file.
3. Deny the first folder read access, leave the other folder writable and trigger a scan. The affected watch must pause without moving anything. Add a PDF to the other folder and verify delivery. Restore the original access, resume the paused watch and verify one new PDF moves once. Check for unexpected prompts throughout.
4. If macOS blocks a folder, review **System Settings → Privacy & Security → Files & Folders**. Restore access to the selected location, return to Upkima and verify the path and rules. Use **Preview** to review files that arrived while paused. **New Files Only** starts with a fresh baseline. Use **Existing & New** only if the whole backlog should run. A replaced folder needs fresh selection.

The POSIX test and a macOS privacy grant exercise different permission systems. Record them separately.
