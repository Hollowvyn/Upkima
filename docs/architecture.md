# Upkima architecture

The menu bar app watches folders, checks for updates, and supports explicit application cleanup. Folder and application operations have independent execution slots. The separate UpkimaUpdater executable only updates Upkima itself.

## Who owns what?

The table lists every direct dependency between production targets in the Swift package.

| Target | Owns | Imports |
| --- | --- | --- |
| FileSafety | Shared protected-path classification and source repository metadata checks | None |
| RuleCore | Rule validation, matching, ranking, immutable plans, receipts, file identities and time predicates | FileSafety |
| RuleApplication | Rule service, repository contracts, folder repository, edit holds, file coordinator and automation runtime | RuleCore |
| MacFileSystem | FSEvents, stable file inventory, folder access, live plan construction, move and Undo effects | RuleApplication, RuleCore, FileSafety |
| AppUpdates | Offers, scan cadence, approved batches, executor, outcomes and restart policy | None |
| InstalledApps | Local application discovery, evidence-based protection, Cleaner service, component and duplicate copy inventory, scoped SmartDelete monitoring, application health diagnostics and recovery, existing application archive recovery, application-operation reservation and recovery journal | HomebrewUpdate, FileSafety |
| MacAppUpdates | Update classification, version inspection and catalog access | AppUpdates, HomebrewUpdate, InstalledApps |
| HomebrewUpdate | Cask verification, commands and app launch lock | None |
| LocalStore | SwiftData, the legacy SQLite importer, encryption, Keychain and store ownership | RuleApplication, RuleCore, AppUpdates |
| SharedUI | Reusable visual controls and styles | None |
| FolderFeatures | Folder screens, editor draft, preview choices, activity filter and import review | SharedUI, RuleCore |
| AppUpdatesFeature | Updates screen, offer selections, running-app sheet and settings controls | SharedUI, AppUpdates |
| AppCleanerFeature | Applications list, Drop Zone, Leftovers, Widgets & Plug-ins, Duplicates, App Health, conditional existing Archives, cleanup selection, confirmation, preferences and application Activity | SharedUI, InstalledApps |
| Upkima | Composition, AppKit window, menu, routing, keyboard input, settings and adapter wiring | All feature and adapter libraries |
| UpkimaExecutable | Entry point shared by the SwiftPM executable and the native Xcode app | Upkima |
| UpkimaUpdater | Wait for exit, upgrade Upkima, verify and reopen | HomebrewUpdate |

The feature targets cannot call each other. Only the shell constructs live dependencies. The package manifest and `Scripts/check-architecture.py` enforce target dependencies, flag unused dependencies and check for common shortcuts such as invoking processes directly from a screen.

`Upkima.xcodeproj` builds the local debug bundle with the `UpkimaApp` library product and the shared entry point. Release packaging builds the `Upkima` and `UpkimaUpdater` executable products with SwiftPM.

## Follow a user action

```mermaid
flowchart LR
    View -->|Action| VM[Observable screen model]
    VM -->|Display state| View
    VM -->|Command| Service[Service or runtime]
    Event[Clock or file event] --> Service
    Service -->|Read or commit| Repo[Repository]
    Repo --> Store[(Encrypted SwiftData)]
    Service -->|Authorized effect| Adapter[macOS adapter]
    Adapter -->|Observed outcome| Service
    Service -->|Verified result| VM
```

For an Android developer, the screen models play the role of a ViewModel. The service is a use case. The repository owns the rules for reading and committing durable state. SwiftData provides storage behind that repository. Observation refreshes views when the properties they read change. The direction of data flow comes from the actions and ownership rules in the code.

- **Save a rule.** `RuleEditorViewModel.send(.save)` submits the parsed draft through the screen's injected command. The shell checks the editor identity. `RuleService` checks the folder revision, rule validity, automatic Trash approval and route safety. `FolderRepository` compares the previous configuration and commits the revised configuration and watch state together. A failed save leaves the draft and hold in place.
- **Select an update.** A row sends the installed copy and its offer. `AppUpdatesViewModel` checks that the offer is still current, then derives the selected count. Replacing an offer invalidates the earlier choice. A scan can suggest choices. Only an install command starts a batch. The runtime checks each copy again and binds quit consent to one prompt ID.
- **Move selected files.** `PreviewSelection` accepts changes only for the matching plan. The shell validates the current review and confirms Trash when applicable. The runtime reserves the next safe file boundary, protects the unstarted tail under an active watch and invokes the coordinator for each plan. Activity is refreshed from committed history.
- **Retry after a storage failure.** The app detaches failed folder automation, opens the store again, checks any outstanding operation and starts watches from the verified state. Update operations require a successful progress write before the next install.

Focus, disclosure and draft samples have view lifetimes. The shell keeps the current preview selection, Activity filter and update review when the window releases its views. Settings and command search use shell methods. An action that depends on a live platform capability is wired in the app or an adapter.

## Navigation and lifetime

`WorkspaceRouter` tracks Welcome, a folder ID with Rules, Preview or Activity, App Updates, App Cleaner, and Settings with a return location. The app session keeps the current editor or import payload separate from the route. A stale sheet dismissal cannot release a later editing session. A pending App Updates notification can wait for startup or an open sheet. A background result can update counts or rows without opening a window, changing the selected folder or moving keyboard focus.

- Closing the window releases its hosting view. AppDelegate retains one AppSession, the background runtimes and the Cleaner review.
- A rule editor holds only its folder. An already reserved move finishes first. Other folders and update checks keep running. Save releases work against the new rules. Cancel releases it against the saved rules. A new watch starts only after saving and a successful activation.
- Quit freezes new file execution at a safe boundary and saves clean-quit checkpoints. A failed checkpoint cancels a self-update. Cancelling an ordinary quit resumes execution. An independent worker after Quit remains out of scope.

## Installed applications and protected data

The app session owns a single `InstalledAppsService` and `ApplicationOperationRegistry`. App Updates reads local copy facts from the service and applies its own catalog and version rules. An installed copy has a canonical path and filesystem identity in addition to its bundle identifier and version. Missing or unreadable inventory locations are represented explicitly. A new inventory can be requested without fetching the Homebrew catalog, and simultaneous refreshes share the same filesystem enumeration.

An application update reserves the application operation slot before quitting or installing, re-reads the on-disk copy after quit, and checks the Homebrew receipt, target version and active helpers before invoking the exact cask operation. Old saved update offers without a filesystem identity require a new scan before installation. The folder runtime has a separate execution slot and continues processing ordinary files during application operations.

App Cleaner uses the same copy facts without consulting the release catalog. When the user authorizes related Library paths, the policy attaches exact file and parent identities, ownership and usage evidence, and recommended selections. A managed uninstall receives a separately reviewed Homebrew plan. For an ordinary removal the service reserves the application-operation slot, writes an authenticated cleanup intent, moves the reviewed bundle to the same volume’s Trash, and verifies its identity before any selected support-file move. Every remaining candidate is reassessed immediately before its own effect. The updater invalidates offers when the local inventory changes.

SmartDelete is an opt-in, session-owned observer. Filesystem events from application roots and separately approved volume Trash locations wake a debounced inventory reconciliation. The tracker requires the exact previously installed identity and two complete, consistent observations, and suppresses ambiguous, related, managed and Upkima-originated removals. The observer reads only matched bundle metadata and emits proposals without opening a window. A user-initiated leftovers review uses the same cleanup service with fresh proof, root approval and Library authorization. Revoking a monitoring approval or restoring a copy invalidates the active review.

Component discovery uses the shared host inventory to read protected embedded extension metadata. Standalone enumeration is restricted to explicitly approved known component directories, and an exact component review verifies local package/managed ownership and host state. Verified user-owned legacy widgets and preference panes use the same application-operation reservation, durable journal and exclusive Trash rename, with a distinct component target and candidate category. Component receipts can be restored only after the original root, identity, current protection and destination vacancy are verified.

Duplicate-copy review groups corroborated bundle, signing, executable, family and installation evidence, then classifies copy locations and editions. Additional directories require a durable exact-root approval and descriptor-pinned bounded enumeration; a stale or legacy path-only grant makes the inventory incomplete. Logical package-size estimates are explicit, cancellable metadata traversals of a reviewed exact copy. Duplicate removal requires a target and a distinct verified retained installation in the same compatible group, checked again at the journal effect boundary. Its candidate list is limited to the removable bundle.

The authenticated archive catalog retains compatibility with previously saved 2.7.0 manifests, archive integrity and root identities. Existing archives can be verified, restored into a vacant authorized original location, or explicitly moved with their manifests to Trash. Restoration extracts verified bytes into private staging on the destination volume, rechecks the staged tree, destination vacancy, ownership, running state and approvals, and publishes without replacement. Interrupted legacy archive operations use observation-only reconciliation of exact recorded endpoints. Current and former recorded archive roots remain protected across folder rules and application cleanup, and older-format rule exports retain that protection. The Archives view appears only when an active archive or pending archive operation exists.

App Health uses separate session-only configured-Library and exact Trash approvals. It inspects the selected application, known direct support paths, targeted open-file results, relevant authenticated Activity and explicitly selected items. Direct process evidence can identify a unique missing standard bundle-identifier destination for user confirmation; authenticated prior moves can establish a recorded original location. Recovery binds the confirmed destination and source identities in a durable plan, checks active processes and the selected item's one-shot open-file evidence, and performs an exclusive same-volume rename of the complete reviewed support directory or an exact preferences file. A bounded metadata fingerprint and exact receipt verify the outcome. Interrupted effects are observed without replay. Health shares the application-operation reservation and authenticated pending-operation protection with Cleaner, updates and existing archive recovery.

The application cleanup journal uses a separate encrypted local record with a durable pending operation and completed Activity. An interrupted rename is reconciled by observing the two endpoints. A managed command whose outcome cannot be verified remains uncertain. An explicit close preserves that outcome in history without replaying any effects. Folder move recovery and its retention limit stay independent.

Folder rules and application management share the protected-path policy. The planner explains protected application bundles, data and user-designated directories, and the filesystem adapter enforces path protection again before a move or reversal. A saved change to the custom protection list cannot commit while a folder mutation intent is in progress. This protects existing and imported rules too. Application-data cleanup has additional ownership and use checks against a fresh inventory, so a surviving copy, unclear ownership, inaccessible location or changed identity prevents unsafe selection.

## What can run after interruption?

| Situation | Decision on reopen |
| --- | --- |
| New Files Only, clean quit | Compare the current root and protected identities against the one-use checkpoint. Commit catch-up candidates and checkpoint consumption together. On overflow, use Preview for unknown arrivals. |
| New Files Only, crash | Protect existing entries and recheck committed candidate snapshots. A replacement cannot inherit the old job. A busy candidate must become readable and settle first. |
| Existing & New | Re-evaluate the selected root under the current rules and protections. A restored file stays protected across in-place edits. |
| Automatic move interrupted before rename | Reconcile the source and destination. Only a verified automatic candidate can be planned again. |
| Move or Undo interrupted after rename | Inspect the endpoints and commit the verified outcome once. Ambiguity pauses that folder for review. |
| Manual Apply or Undo | Keep completed results, reconcile the single in-flight file and await a fresh user command for remaining steps. |
| Interrupted app installation | Inspect the marked copy at the next successful scan. Further installs require user action. A failed completion write stops the remaining batch. |

FSEvents provides hints. The watcher waits for stable metadata, checks retained peers for ranked rules and uses a shared alarm for timed rules and missed events. New work is bounded to 10,000 pending identities per folder. The coordinator writes an intent before directory creation and a prepared receipt before rename. The final save includes the outcome, protections, queue changes and removal of the intent. There is one durable file slot for all folders. Update work has a separate progress marker.

## Local data and upgrades

`LocalStore` owns a versioned SwiftData schema with CloudKit disabled. A private serial queue owns the context, verified snapshot and explicit saves. This preserves synchronous transactions for callers. Store values cross the boundary by value. Opening and journaled file effects run outside the UI actor. Configuration and admission commits still wait for the writer, so measure slow disks when changing these paths.

The existing login Keychain entry protects AES-GCM records. The store authenticates the generation, record name and ordinal and verifies a manifest when it opens. Record kinds, queue addresses, ordering, approximate sizes and the generation identifier remain visible. Activity retains at most 500 attempts globally. Filtering uses the in-memory snapshot. Pending jobs are written in encrypted pages of up to 128 candidates per folder. Commits update only changed pages and publish the manifest with the other transaction records.

The importer reads schema versions 1 through 3, including the optional App Updates record. It stages a separate store, reopens it and compares the decrypted values before switching the original database path to a version 4 marker. A missing key, missing active store or failed verification stops opening. Never repair a missing store by creating a fresh key. A verified later process can remove the encrypted safety copy. Clearing Activity also removes that copy.

**Downgrade warning.** Earlier builds cannot use the new store. Before trying a packaged upgrade, quit and back up the entire support directory and the matching login Keychain together. Test migration on a disposable Mac account. Restoring only the old database can reintroduce outdated watch permissions.

## How to verify a change

`RuleCoreTests` depends only on the domain. `MacFileSystemTests` exercises the file engine and real watcher events in temporary folders. `RuleApplicationTests` covers moves, Undo and recovery through the coordinator and encrypted test store. `LocalStoreTests` owns storage and legacy migration fixtures.

Run from the checkout on a Mac with the Swift 6 toolchain.

```sh
python3 Scripts/check-architecture.py
swift test
Scripts/test-restart.sh
swift build -c release
./run.sh --package
TEST_JOURNALED_BURST=1 swift test -c release --filter AutomationIntegrationTests.journaledBurst
TEST_LARGE_FOLDER=1 ./test-ui.sh
```

The restart probe uses a temporary support directory and test-only key. It kills only its own child processes. The keyboard harness takes focus inside the local test VM. The package command signs and verifies a staged bundle without opening it.

Before distributing a build, exercise a real 1.4 upgrade and attempted downgrade in a disposable account on the minimum supported macOS and a current Mac. Verify Keychain denial and recovery, Login Items, notifications, Trash, Homebrew handoff, cold start and long-running idle behavior. The local test suite deliberately substitutes dependencies for several of those operations.
