# Backup readiness gate — refuse to run until the OS lets background backup work

## Problem

Background photo backup and the S3 `db.gz` snapshot push silently stopped
working on the owner's Pixel 8. Two independent causes were found. One was a
code bug (fixed separately). The other is not a bug at all — it is Android
doing exactly what it was configured to do, and the app having no idea.

Measured with `adb shell dumpsys netpolicy` on the affected device:

```
UID=10683 policy=1 (REJECT_METERED_BACKGROUND)
UID=10683 blocked_state={blocked=APP_STANDBY|APP_BACKGROUND|METERED_USER_RESTRICTED,allowed=NONE,effective=...}
```

Android had installed a **per-uid network firewall rule** on the app. The
consequences show up in the app's own logs as two symptoms that look like
unrelated infrastructure flakiness:

- `ConnectivityApiImpl.getCapabilities()` returned an empty list.
  `ConnectivityApiImpl` (`android/app/src/main/kotlin/app/alextran/immich/connectivity/ConnectivityApiImpl.kt`)
  returns `emptyList()` on exactly one condition:
  `connectivityManager.getNetworkCapabilities(connectivityManager.activeNetwork)`
  being null. With the firewall rule active, that is what the app sees — the
  app is told there is no network at all.
- Every S3 call failed instantly with `Failed host lookup: 's3.fr-par.scw.cloud'`.

A control test proved the block was uid-scoped rather than network-wide. At the
same instant:

```
adb shell nc -w 4 s3.fr-par.scw.cloud 443                              # succeeded (shell uid)
adb shell run-as app.alextran.immich.debug nc -w 4 s3.fr-par.scw.cloud 443
# → No address associated with hostname
```

Two aggravating factors were found alongside it: the app's standby bucket had
decayed to 40 (`RARE`), and the app was not on the Doze battery-optimization
allowlist (`adb shell dumpsys deviceidle whitelist` did not list it).

The critical point for this design: **the app's own in-app "backup on cellular"
setting cannot override an OS-level metered-background rejection.**
`backup.useCellularForPhotos` / `useCellularForVideos`
(`lib/domain/models/config/backup_config.dart`) only feed
`requiresUnmeteredNetwork` on the WorkManager constraint
(`lib/domain/services/background_worker.service.dart:56`). A WorkManager job can
be *scheduled* and *run* while the uid firewall still drops its sockets. Worse,
`adb shell cmd jobscheduler run -f` bypasses job constraints but **not** these
firewall rules — which is precisely why forced background cycles during the
investigation failed with misleading DNS errors instead of a clean "no network"
signal.

So the app was running, thinking it had no network, indefinitely, with no way
for the owner to notice short of an adb session.

## Goal

The app must refuse to be used until the OS-level settings that background
backup depends on are in place. Not a warning banner. Not a dismissible card. A
**hard blocking gate** at the front of the navigation stack, with a deep link
or a system dialog to fix each requirement, and no "continue anyway" bypass.

The gate covers exactly four requirements: the three below that background
backup depends on, plus (since 2026-09-10) the Media management permission that
lets a delete remove the device copy without Android's confirmation dialog.
Everything else is out of scope (see Non-goals).

## The requirements

| Requirement | Read via | Unsatisfied when | Fix action |
|---|---|---|---|
| Battery-optimization exemption | `PowerManager.isIgnoringBatteryOptimizations(packageName)` | returns `false` | `Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, "package:$pkg")` — the official one-tap system dialog. Falls back to `Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS` (the app list) if the dialog intent cannot be launched. |
| Unrestricted background / metered data | `ConnectivityManager.getRestrictBackgroundStatus()` | returns `RESTRICT_BACKGROUND_STATUS_ENABLED`. `DISABLED` and `WHITELISTED` both count as satisfied. | `Intent(Settings.ACTION_IGNORE_BACKGROUND_DATA_RESTRICTIONS_SETTINGS, "package:$pkg")`, falling back to `ACTION_APPLICATION_DETAILS_SETTINGS` |
| Full media access | `permission_handler`'s `Permission.photos.status` and `Permission.videos.status` (see the important caveat below) | either status is anything other than `granted` — **including `limited`** | request the permission; if permanently denied, deep-link `ACTION_APPLICATION_DETAILS_SETTINGS` |
| Media management (`MANAGE_MEDIA`, Android 12+) | `MediaStore.canManageMedia(context)` via the existing `ManageMediaPermissionDelegate` | returns `false` on Android 12+. Android ≤ 11 and iOS have no such permission and count as satisfied, gated by `IPermissionRepository.isManageMediaSupported`. | `Intent(Settings.ACTION_REQUEST_MANAGE_MEDIA, "package:$pkg")` — a system settings toggle, there is no in-app request dialog |

### Why Media management is in the gate (added 2026-09-10)

`ActionService.trash` removes the device copy of a merged asset along with its
row and S3 objects — see the 2026-09-10 finding in `project_purge_propagation_gaps`:
without that, `LocalSyncService.fullSync()` re-hashes the surviving DCIM file on
the next launch and resurrects the asset. The removal goes through
`MediaStore.createDeleteRequest`, which Android fronts with its own confirmation
dialog for every batch **unless** the app holds `MANAGE_MEDIA`. It is not a
backup dependency, but it is the same kind of thing as the other three — an
OS-level setting with a deep link and no in-app request path — so it lives on the
same page rather than behind a one-off startup prompt.

### `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` is Play-restricted, and that is fine here

`Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)` requires
`<uses-permission android:name="android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS"/>`
in `AndroidManifest.xml`, which is currently absent. Google Play restricts that
permission to a narrow list of app categories and will reject most apps that
declare it.

This fork is a personal, sideloaded, S3-only build — it has no Play listing and
no intention of getting one. The permission is declared. If this fork ever needs
to ship through Play, the one-tap dialog has to be dropped in favour of the
`ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS` app-list screen, which needs no
permission; the fallback path required by this design already implements exactly
that, so the change would be to delete the permission and the direct-dialog
branch, nothing more.

### The `isLimited` caveat — and a discrepancy in existing code

Android 14's "Select photos" partial access (`READ_MEDIA_VISUAL_USER_SELECTED`
granted, `READ_MEDIA_IMAGES` denied) **silently breaks backup**: the media
scanner sees only the handful of hand-picked photos, so everything else is never
uploaded and nothing anywhere reports a problem. Partial access must therefore
count as *unsatisfied*.

The brief for this design assumed the readiness logic could read
`GalleryPermissionNotifier`'s state and apply a stricter rule than the existing
`hasPermission` getter. **It cannot, and this is important.** Reading
`lib/providers/gallery_permission.provider.dart`:

```dart
get hasPermission => state.isGranted || state.isLimited;
```

is indeed deliberately lenient — but the notifier's *state can never be*
`limited` on Android 33+ in the first place. Both
`getGalleryPermissionStatus()` and `requestGalleryPermission()` collapse it:

```dart
if ((photos.isGranted && videos.isGranted) || (photos.isLimited && videos.isLimited)) {
  status = PermissionStatus.granted;
}
```

Partial access is *rewritten to `granted`* before it ever reaches `state`. A
stricter rule applied on top of `state` would therefore be dead code. (Verified
against `permission_handler_android` 12.1.0:
`PermissionManager.java:555-566` does return `PERMISSION_STATUS_LIMITED` for
`Permission.photos` / `Permission.videos` when only
`READ_MEDIA_VISUAL_USER_SELECTED` is held, so the raw statuses *do* carry the
information — it is the notifier that discards it.)

Consequently:

- `GalleryPermissionNotifier` and its `hasPermission` getter are **not touched**
  — other call sites depend on today's behaviour, and the fix is not to make
  them stricter.
- The readiness path reads the **raw, uncollapsed** `Permission.photos.status`
  and `Permission.videos.status` through a new pair of methods on the existing
  `IPermissionRepository` (`lib/repositories/permission.repository.dart`), and
  applies its own rule in `BackupReadinessService`.
- The Android ≤32 case (`Permission.storage` instead of photos/videos) is
  handled inside the repository implementation, mirroring the existing sdkInt
  branch in the notifier, so the service stays device-agnostic and unit-testable.

One further pre-existing oddity in that provider, noted here only so nobody
"fixes" it as part of this work: `getGalleryPermissionStatus()` tests
`if (state == PermissionStatus.granted && ...)` — the *previous* state, not the
`result` it just computed — and then overwrites `result` wholesale with
`Permission.accessMediaLocation.status`. It is out of scope. The new readiness
path does not go through it and is unaffected.

## Architecture

Four components, each independently testable, in the order they get built.

### 1. Pigeon additions to `pigeon/permission_api.dart`

The existing `PermissionApi` host API is extended rather than a new one added —
the surface is already about OS permission state, the Kotlin side already has
activity binding wired up, and the iOS side already has a
"return the inert answer" stub class to extend.

```dart
enum BackgroundDataStatus { unrestricted, restricted, unknown }

@HostApi()
abstract class PermissionApi {
  // ... existing three methods unchanged ...

  bool isIgnoringBatteryOptimizations();

  @async
  bool requestIgnoreBatteryOptimizations();

  BackgroundDataStatus getBackgroundDataStatus();

  void openBackgroundDataSettings();
}
```

`requestIgnoreBatteryOptimizations()` is `@async` and returns the **post-dialog**
state, read back after the activity result arrives. The system dialog always
returns `RESULT_CANCELED` regardless of the user's choice, so the result code is
ignored and `isIgnoringBatteryOptimizations()` is re-read instead — the same
trick `ManageMediaPermissionDelegate.onActivityResult` already uses for
`ACTION_REQUEST_MANAGE_MEDIA`.

`openBackgroundDataSettings()` is fire-and-forget: there is no activity result to
wait on for that screen, and the page's resume-driven re-check (component 3) is
what notices the change.

Regeneration touches three generated files:
`lib/platform/permission_api.g.dart`,
`android/app/src/main/kotlin/app/alextran/immich/permission/PermissionApi.g.kt`,
`ios/Runner/Permission/PermissionApi.g.swift`.

**Regeneration command.** `pigeon/permission_api.dart` is **not** listed in this
repo's `mise codegen:pigeon` task (`mise.toml`) — that task enumerates seven
inputs and `permission_api.dart` is not one of them, so `mise pigeon` today
would silently *not* regenerate it. The exact command for this file is:

```bash
dart run pigeon --input pigeon/permission_api.dart
dart format lib/platform/permission_api.g.dart
```

and the `codegen:pigeon` task is corrected to include it, so the next person
running `mise pigeon` gets a consistent tree instead of a stale one.

Kotlin implementations go in the existing `PermissionApiImpl.kt`. That class
becomes a `PluginRegistry.ActivityResultListener` in its own right (request code
`1004`), registered alongside the existing `ManageMediaPermissionDelegate`
listener (request code `1003`); each returns `true` only for its own code, so
they coexist. It also caches the `ActivityPluginBinding` it already receives in
`onAttachedToActivity`, which it currently only forwards to the delegate.

iOS implementations report satisfied/inert so the gate never fires there:
`isIgnoringBatteryOptimizations()` → `true`,
`requestIgnoreBatteryOptimizations()` → `true`,
`getBackgroundDataStatus()` → `.unrestricted`,
`openBackgroundDataSettings()` → no-op.

**Known duplication, deliberately left alone.**
`android/.../background/BackgroundWorker.kt:208-211` already has a private
`isIgnoringBatteryOptimizations()` with an identical body, used to decide whether
to promote the worker to a foreground service. It is not extracted into a shared
helper: `BackgroundWorker` runs in the background engine with no activity and no
plugin binding, and coupling it to the permission plugin buys nothing. Two
four-line functions reading the same system service is the cheaper outcome.

### 2. `BackupReadinessService` — `lib/services/backup_readiness.service.dart`

Pure Dart, no UI, no navigation. This is where the unit tests concentrate.

```dart
enum BackupRequirement { batteryOptimization, backgroundData, mediaAccess }

enum RequirementState { satisfied, unsatisfied, permanentlyDenied }

class BackupReadiness {
  final Map<BackupRequirement, RequirementState> states;
  bool get isReady => states.values.every((s) => s == RequirementState.satisfied);
  RequirementState stateOf(BackupRequirement r);
}

class BackupReadinessService {
  Future<BackupReadiness> check();
  Future<void> fixBatteryOptimization();
  Future<void> fixBackgroundData();
  Future<void> fixMediaAccess(RequirementState current);
}
```

`permanentlyDenied` exists only so the media row can deep-link to app settings
instead of firing a request dialog the OS will never show. For readiness
purposes it is just another flavour of unsatisfied.

Dependencies, both injected, both already provider-backed:
`PermissionApi` (`permissionApiProvider`, `lib/providers/infrastructure/platform.provider.dart:20`)
and `IPermissionRepository` (`permissionRepositoryProvider`).

Media rule, stated exactly:

- satisfied iff `photos.isGranted && videos.isGranted`
- `permanentlyDenied` if either status `isPermanentlyDenied`
- unsatisfied otherwise — which is where `limited` lands, since
  `PermissionStatus.limited.isGranted` is `false`

### Error handling: a thrown platform call counts as SATISFIED

If any platform call throws — a Pigeon channel failure, an OEM that does not
implement the intent, a future OS release that changes a return value — that
requirement is recorded as **satisfied**, with a `Logger('BackupReadinessService')`
warning naming the requirement and the error.

This is a deliberate fuse, and it is worth being explicit about why, because it
looks like exactly the kind of leniency a hard gate is supposed to forbid:

- The failure mode it prevents is *bricking the app permanently*. A gate with no
  bypass that cannot read its own precondition would leave the owner with an app
  that cannot be opened and no in-app way out.
- It is not a user-facing bypass. There is no button, no toggle, no "skip". The
  only way to reach it is for the platform layer itself to be broken, and when
  that happens the app logs it to the persisted log DB where the next adb pull
  will find it.
- Anything the APIs actually *report* as restricted still hard-blocks. The fuse
  covers "I could not find out", never "I found out and it was bad".

`BackgroundDataStatus.unknown` is treated the same way — satisfied, warning
logged.

### 3. `BackupReadinessPage` — `lib/presentation/pages/backup_readiness.page.dart`

`@RoutePage()`, `ConsumerStatefulWidget`, one row per requirement: title, a
one-line "why this matters", a status indicator, and a Fix button (hidden once
that row is satisfied).

Row copy — each line names the actual observed failure, not a generic warning:

1. **Battery optimisation exemption** — "Android will not wake the app to
   upload while it is optimising battery, so backups quietly stop."
2. **Unrestricted background data** — "With background data restricted, Android
   blocks this app's network access whenever it is off screen — every upload
   fails with a DNS error."
3. **Full photo & video access** — "'Select photos' partial access hides new
   photos from the backup scanner, so they are never uploaded."
4. **Media management** — "Without it, Android asks you to confirm every time a
   deleted photo's copy is removed from this phone."

**Load-bearing detail: the page must re-check on `AppLifecycleState.resumed`.**
Every Fix action sends the user out to a system Settings screen. When they come
back, the gate has to notice on its own — a user who has just done what they
were told and is then still staring at a red row with no obvious next step will
reasonably conclude the app is broken. The page therefore mixes in
`WidgetsBindingObserver`, following the existing pattern in
`lib/presentation/pages/drift_locked_folder.page.dart:20-42`
(`addObserver` in `initState`, `removeObserver` in `dispose`,
`didChangeAppLifecycleState`), and re-runs `check()` on `resumed`.

Once `check()` returns `isReady`, the page navigates onward automatically with
`context.router.replaceAll([const TabShellRoute()])` — no confirmation tap. The
route is registered with no guards on it (a guard on the gate page would
deadlock), so the page is reachable exactly when the guard pushes it.

### 4. `BackupReadinessGuard` — `lib/routing/backup_readiness_guard.dart`

Copies the shape of `lib/routing/s3_config_guard.dart`: an `AutoRouteGuard`
holding a `Ref`, resolving `true` to let navigation through, or resolving `false`
and pushing the gate page.

```dart
class BackupReadinessGuard extends AutoRouteGuard {
  final Ref _ref;
  bool _satisfied = false;
  BackupReadinessGuard(this._ref);

  @override
  void onNavigation(NavigationResolver resolver, StackRouter router) async { ... }
}
```

Three design decisions in that class:

- **Android-only.** Resolve `true` immediately when
  `!CurrentPlatform.isAndroid` (`lib/extensions/platform_extensions.dart`). The
  iOS stubs would answer "satisfied" anyway; this makes the intent explicit and
  saves three channel round trips per navigation on a platform where the gate is
  meaningless.
- **Latched.** Once a check has come back ready, `_satisfied` is set and every
  later navigation resolves `true` without touching the platform. Without the
  latch the guard would make three Pigeon calls on *every route push* in the
  app. Mid-session revocation is not the guard's problem: the page's resume-driven
  re-check covers the fix flow, and a revocation made after the gate has been
  passed is caught on the next cold start. The latch is per-process, not
  persisted.
- **Async body, sync-feeling transition.** Unlike `S3ConfigGuard`, whose check
  is a synchronous field read, this guard must await platform calls, so
  `onNavigation` is `async`. auto_route blocks the transition until
  `resolver.next(...)` is called, which is correct here — the checks are
  sub-millisecond local system-service reads, not the network round trip that
  `AuthGuard:21-27` explicitly went out of its way to keep off the transition
  path.

**Registration order matters: S3 setup first, then backup readiness.** In
`lib/routing/router.dart`, `_backupReadinessGuard` is declared beside
`_s3ConfigGuard` (line 103), constructed beside it (line 116), and inserted
**immediately after `_s3ConfigGuard`** in every `guards:` list that contains it.
auto_route evaluates guards left to right and stops at the first one that
resolves `false`, so an unconfigured S3 setup still wins: the user configures S3,
then meets the readiness gate, never the other way round. `BackupReadinessRoute`
itself is registered bare, with no guards.

## The unresolved factual question, and how it gets answered first

The middle requirement rests on one assumption that has not been verified on
hardware: **does `ConnectivityManager.getRestrictBackgroundStatus()` report the
per-app `REJECT_METERED_BACKGROUND` policy — the per-app "Background data"
toggle, which is what was actually set on this device — or only the global Data
Saver state?**

If it only reports global Data Saver, the detector as designed would have
returned "unrestricted" on the exact device state that broke backup, and the
whole middle requirement would be decorative.

Reading AOSP, `NetworkPolicyManagerService.getRestrictBackgroundStatusInternal(uid)`
checks the per-uid policy **before** the global flag, returning
`RESTRICT_BACKGROUND_STATUS_ENABLED` for a uid carrying
`POLICY_REJECT_METERED_BACKGROUND` regardless of whether Data Saver is on. That
is the hypothesis. It is not evidence, and this design does not build on it
unverified — **Task 1 of the implementation plan is an empirical probe on the
connected Pixel 8, run before any UI exists.**

### Probe design

Device: Pixel 8, serial `44120DLJH001B1`, debug package
`app.alextran.immich.debug`, uid `10683`. adb lives at
`C:\Users\bru\AppData\Local\Android\Sdk\platform-tools\adb.exe` and is not on
PATH.

Four device states, read `getBackgroundDataStatus()` in each:

| # | Device state | If the API sees the per-app policy | If it sees only Data Saver |
|---|---|---|---|
| A | Baseline: Data Saver off, uid on the restrict-background **whitelist** | unrestricted | unrestricted |
| B | Data Saver **off**, uid on the restrict-background **blacklist** | **restricted** | **unrestricted** |
| C | Data Saver **on**, uid not whitelisted | restricted | restricted |
| D | Data Saver **on**, uid whitelisted | unrestricted | unrestricted |

**State B is the whole experiment.** A and D guard against a detector that is
stuck on "restricted"; C guards against one stuck on "unrestricted". B is the
state the Pixel was actually in when backup broke.

Relevant adb commands:

```bash
# read
adb shell dumpsys netpolicy | grep 'UID=10683'          # shows policy= and blocked_state=
adb shell am get-standby-bucket app.alextran.immich.debug   # 40=RARE, 5=EXEMPTED
adb shell dumpsys deviceidle whitelist | grep immich

# set restricted / unrestricted (per-app)
adb shell cmd netpolicy add restrict-background-blacklist 10683
adb shell cmd netpolicy remove restrict-background-blacklist 10683
adb shell cmd netpolicy add restrict-background-whitelist 10683

# battery allowlist
adb shell dumpsys deviceidle whitelist +app.alextran.immich.debug
adb shell dumpsys deviceidle whitelist -app.alextran.immich.debug
```

The device is **currently in the good state** (`policy=4 ALLOW_METERED_BACKGROUND`,
present on the deviceidle allowlist). The probe must restore that state when it
finishes, and the plan's probe task ends by asserting the restored values.

Caution to carry through the whole exercise: `adb shell cmd jobscheduler run -f`
bypasses job constraints but **not** these firewall rules. A forced background
cycle run while state B is active will fail with DNS errors that look like S3
being down. Do not use forced job runs to evaluate the probe.

### Fallback decision procedure, if state B comes back "unrestricted"

Decided now, in order, so the probe's outcome does not reopen the design:

1. **Do not pursue `NetworkPolicyManager` reflection.** `getUidPolicy` /
   `getUidsWithPolicy` are `@SystemApi`, gated on the signature-level
   `MANAGE_NETWORK_POLICY` permission, and on the hidden-API blocklist since
   Android 9. An app-process call fails on all three counts. This step exists
   only to be crossed off, not investigated further.

2. **Switch the detector to the observed fingerprint.** The failure signature
   already captured in this app's own logs is
   `getNetworkCapabilities(activeNetwork) == null` while the device demonstrably
   has connectivity. Reimplement `getBackgroundDataStatus()` as: if
   `cm.activeNetwork != null && cm.getNetworkCapabilities(cm.activeNetwork) == null`
   → `restricted`; otherwise `unrestricted`. Accepted limitation, to be written
   into the row's copy: this only fires while the rule is *actively* blocking,
   so a device sitting on unmetered Wi-Fi in the foreground reports
   `unrestricted` even when the per-app policy is set. That is a false negative
   the gate tolerates, because the alternative is no detection at all.

3. **If step 2 also cannot distinguish the states**, demote the middle
   requirement from *detected* to *acknowledged*: the row keeps its title and
   its "why this matters" line, keeps its Fix deep link, and gains a one-time
   confirmation the user ticks after visiting the settings screen, persisted in
   `Store` under a new `StoreKey`. It still blocks the gate until acknowledged
   once. It explicitly does **not** hard-block forever on a condition the app
   cannot observe.

Whichever branch is taken, Task 1 records the measured four-state table and the
resulting decision back into this document under a "Probe result" heading, so
the reason the shipped detector looks the way it does stays attached to the
design.

### Probe result (measured 2026-08-28, Pixel 8 / Android 17 (SDK 37), uid 10683)

| # | State | Measured `getBackgroundDataStatus()` |
|---|---|---|
| A | Data Saver off, uid whitelisted | `unrestricted` |
| B | Data Saver off, uid blacklisted | `restricted` |
| C | Data Saver on, uid not whitelisted | `restricted` |
| D | Data Saver on, uid whitelisted | `unrestricted` |

`isIgnoringBatteryOptimizations()` tracked the deviceidle allowlist in both
directions.

**Decision:** `getRestrictBackgroundStatus()` does reflect the per-app
`REJECT_METERED_BACKGROUND` policy — the detector ships as designed. State B is
the decisive row: with global Data Saver *off* and only the per-app "Background
data" toggle turned off (`policy=1 REJECT_METERED_BACKGROUND`), the API reported
`RESTRICT_BACKGROUND_STATUS_ENABLED`. That is precisely the device state that
broke backup in the first place, so the middle requirement is load-bearing
rather than decorative, and none of the fallback branches above were needed.

Read-out note: the probe's `Logger` output reached **logcat** but not the
persisted log DB — the SQLite logger backend is attached later in bootstrap than
the splash screen's first frame, so anything logged that early is console-only.
Worth knowing for any future splash-time investigation.

## Files touched

| File | Change |
|---|---|
| `pigeon/permission_api.dart` | add `BackgroundDataStatus` enum + four methods |
| `lib/platform/permission_api.g.dart` | regenerated |
| `android/app/src/main/kotlin/app/alextran/immich/permission/PermissionApi.g.kt` | regenerated |
| `ios/Runner/Permission/PermissionApi.g.swift` | regenerated |
| `mise.toml` | add `permission_api.dart` to `codegen:pigeon` |
| `android/app/src/main/kotlin/app/alextran/immich/permission/PermissionApiImpl.kt` | implement the four methods; become an `ActivityResultListener` |
| `android/app/src/main/AndroidManifest.xml` | add `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` |
| `ios/Runner/Permission/PermissionApiImpl.swift` | inert stubs |
| `lib/repositories/permission.repository.dart` | add raw media-status read + request to `IPermissionRepository` and its impl |
| `lib/services/backup_readiness.service.dart` | **new** — model + service + provider |
| `lib/presentation/pages/backup_readiness.page.dart` | **new** — the gate UI |
| `lib/routing/backup_readiness_guard.dart` | **new** — the guard |
| `lib/routing/router.dart` | declare/construct the guard; register the route; insert the guard after `_s3ConfigGuard` everywhere |
| `lib/routing/router.gr.dart` | regenerated by `mise codegen` |
| `test/services/backup_readiness_service_test.dart` | **new** — the bulk of the tests |
| `test/presentation/pages/backup_readiness_page_test.dart` | **new** — row rendering + resume re-check |
| `test/routing/backup_readiness_guard_test.dart` | **new** — latch + Android-only |

## Verification

- `BackupReadinessService` is fully unit-testable with `mocktail` mocks of
  `PermissionApi` and `IPermissionRepository`, including every fuse path
  (`thenThrow` on each platform call → satisfied + warning) and the `limited`
  case. This is where confidence in the design lives.
- The page's row rendering, per-row Fix dispatch, and resume-driven re-check are
  widget-testable via `pumpConsumerWidget`
  (`test/widget_tester_extensions.dart`) with the service provider overridden.
  The navigate-on-ready path is not widget-testable without a router harness and
  is verified on device instead.
- The guard's latch and its Android-only short circuit are unit-testable using
  `debugDefaultTargetPlatformOverride`, the same technique
  `test/services/db_sync_service_test.dart:29` already uses.
- On-device: `flutter build apk --debug` then
  `adb install -r build/app/outputs/flutter-apk/app-debug.apk` — the `-r`
  matters, a clean reinstall would wipe the S3 config and the local DB. Then
  walk each requirement from unsatisfied to satisfied using the adb commands
  above and confirm the gate blocks, the Fix buttons land on the right system
  screens, the rows flip on resume without a manual tap, and the app enters
  `TabShellRoute` on its own once all three are green. Finish by restoring the
  device to the good state.

## Non-goals

Explicitly deferred by the owner:

- **Notification permission.** Not a backup dependency; the worker's
  notification is a nicety.
- **Surfacing the standby bucket.** `am get-standby-bucket` showed 40 (`RARE`)
  on the broken device and it is a real aggravating factor, but there is no
  app-facing API to fix it — only `UsageStatsManager.getAppStandbyBucket()` to
  read it. A row the user cannot act on is worse than no row.
- **A settings entry point for re-inspecting readiness.** The gate is the only
  surface for now.

Also out of scope:

- Changing `GalleryPermissionNotifier` or its `hasPermission` getter, including
  the two pre-existing oddities documented above.
- Any change to WorkManager constraints,
  `backup.useCellularForPhotos`/`useCellularForVideos`, or when background
  cycles are scheduled. The gate makes the OS-level preconditions true; it does
  not touch scheduling.
- Persisting the readiness result. Every check is live.
- Extracting a shared Kotlin `isIgnoringBatteryOptimizations()` helper.
