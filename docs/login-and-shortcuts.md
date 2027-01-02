# Launch at login and command search

Verification on 2027-01-02 used disposable headless Tart guests. Each ran a locally ad hoc signed UpkimaDebug.app in /Applications, verified with `codesign --verify --strict --deep`. Neither app was granted Accessibility or Input Monitoring. The debug shortcut is Control–Option–Command–D. The shipping shortcut ends in R.

| Check | macOS 14.8.7 (23J520) | macOS 26.6.2 (25G83) |
| --- | --- | --- |
| Before registration | Off, no matching login item | Off, no matching login item |
| Turn on Launch at login | Enabled and allowed, Login Item Added notification | Enabled and allowed, Login Item Added notification |
| Approval needed | macOS granted immediately | macOS granted immediately |
| Quit, add an offline PDF, shut down cleanly and boot | Started automatically. The watch moved the PDF once with identical bytes | Started automatically. The watch moved the offline PDF once with identical bytes. A separate arrival after login also moved once |
| Disable and inspect the system record | Disabled and allowed | Disabled and allowed. Removing the item in System Settings also cleared the app switch on reactivation |
| Use the global shortcut with Calculator in front | Command search opened | Command search opened |
| Reserve the shortcut in another process before launching Upkima | Settings warned about the conflict. Command-K and menu bar search each worked | Same warning and both fallbacks worked |

## Repeat the checks

1. Use a disposable signed bundle and a synthetic inbox. Record the initial login state in Settings and in the matching bundle record from `sudo sfltool dumpbtm`. Save unrelated settings unchanged.
2. Choose **File invoices** and **Start Auto-Move → New Files Only**. Enable **Launch at login**. If approval is pending, check that Settings explains that automatic startup is still blocked. Choose **Review login permission** and confirm the request to open System Settings. Allow the item, then return to the app and check the switch.
3. Quit from the menu bar, confirm the process exited, write a known `Invoice-Offline.pdf` to the inbox and shut down normally. After login, check for a new process before opening the window. Compare the destination bytes, check one automatic Activity entry and confirm the source is gone. Restore the original login setting and recheck the system record.
4. Open Calculator. Invoke the global shortcut and dismiss search. Quit Upkima, reserve the same combination using a separate process with an exclusive Carbon hotkey, then reopen Upkima. Check Settings, focus the window and press **⌘K**. Dismiss search, then use **Search Commands** from the menu bar. Release the reservation.

## Limits

Both systems allowed registration immediately. The pending explanation and switch behavior were checked by passing the four service states to `CommandsTests`. Neither run displayed an OS approval request. macOS 15, other releases, a Developer ID build and the release key combination were outside this two-guest run. A first abrupt VM stop on macOS 26 left no durable source or receipt, so the offline result above uses a clean shutdown with the source synced first.
