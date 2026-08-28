# Backup Readiness Gate Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the app refuse to be used until the three OS-level Android settings that background photo backup depends on — battery-optimization exemption, unrestricted background data, and full (not partial) media access — are all in place, with a deep link or system dialog to fix each one and no bypass.

**Architecture:** Four layers, built bottom-up. (1) Four new methods plus a `BackgroundDataStatus` enum on the existing `PermissionApi` Pigeon host API, implemented in `PermissionApiImpl.kt` on Android and stubbed "satisfied" on iOS. (2) `BackupReadinessService` in `lib/services/` — pure Dart, reads the platform API and the raw (uncollapsed) `permission_handler` media statuses through `IPermissionRepository`, returns a per-requirement status model; this is where the unit tests concentrate. (3) `BackupReadinessPage` in `lib/presentation/pages/` — one row per requirement with a Fix button, re-checking on `AppLifecycleState.resumed` and navigating onward automatically once ready. (4) `BackupReadinessGuard` in `lib/routing/` — an `AutoRouteGuard` shaped like the existing `S3ConfigGuard`, registered immediately *after* `_s3ConfigGuard` in every guard list so S3 setup still comes first, Android-only, and latched so it makes no platform calls once it has passed.

**Tech Stack:** Dart/Flutter 3.44.1, `pigeon` 26.3.4, Kotlin (Android, minSdk 26), Swift (iOS stubs), `auto_route`, `hooks_riverpod`, `permission_handler` 11.4 / `permission_handler_android` 12.1.0, `package:logging`, `flutter_test` + `mocktail`.

**Spec:** `docs/superpowers/specs/2026-08-28-backup-readiness-gate-design.md`

## Global Constraints

- **Hard blocking gate.** No "continue anyway", no dismiss, no skip, no persisted opt-out. Three requirements only: battery-optimization exemption, unrestricted background/metered data, full media access.
- **A thrown platform call counts as SATISFIED**, with a `Logger('BackupReadinessService')` warning. `BackgroundDataStatus.unknown` likewise. This is a fuse against permanently bricking the app, not a user-facing bypass. Anything the APIs actually *report* as restricted still hard-blocks.
- **`PermissionStatus.isLimited` (Android 14 "Select photos" partial access) counts as UNSATISFIED.**
- **Do not change `GalleryPermissionNotifier` or its `hasPermission` getter** (`lib/providers/gallery_permission.provider.dart`) — other call sites depend on today's behaviour, including its two pre-existing oddities documented in the spec. The readiness path must not go through it; it reads raw statuses instead. (The notifier rewrites `limited` → `granted` before it reaches its state, so a stricter rule layered on that state would be dead code.)
- **The guard runs AFTER the S3 config guard** — S3 setup first, then backup readiness. `_backupReadinessGuard` goes immediately after `_s3ConfigGuard` in every `guards:` list.
- **The guard is Android-only** — resolve `true` immediately when `!CurrentPlatform.isAndroid`.
- **The gate page re-checks on `AppLifecycleState.resumed`.** Every Fix action leaves for a system Settings screen; the gate must notice the return without a manual tap.
- Out of scope, do not add: notification permission, standby-bucket surfacing, a settings entry point for re-inspecting readiness, any change to WorkManager constraints or `backup.useCellularForPhotos`/`useCellularForVideos`, persisting the readiness result, extracting a shared Kotlin `isIgnoringBatteryOptimizations()` helper.
- Lint rules that bite in this repo (`analysis_options.yaml`): `unawaited_futures` (warning — wrap fire-and-forget futures in `unawaited()`), `always_put_control_body_on_new_line` (warning), `require_trailing_commas`, `prefer_const_constructors`, `always_use_package_imports` in `lib/`.
- Every task ends with `flutter analyze <changed files>` showing **no new** issues (the repo already carries some pre-existing infos/warnings) and a commit in the repo's `feat:`/`fix:`/`docs:` style.
- Device facts for the on-device steps: Pixel 8, serial `44120DLJH001B1`, debug package `app.alextran.immich.debug`, uid `10683`. adb is at `C:\Users\bru\AppData\Local\Android\Sdk\platform-tools\adb.exe` and is **not on PATH**. Install with `adb install -r ...` — the `-r` preserves app data, which holds the S3 config and the local DB; a clean reinstall wipes them.
- **Never** use `adb shell cmd jobscheduler run -f` to evaluate any of this. It bypasses job constraints but not the per-uid firewall rules, so a forced cycle fails with DNS errors that look like S3 being down.

---

### Task 1: Pigeon + native platform reads, and the empirical probe that validates the middle requirement

The one unresolved factual question in the design: does `ConnectivityManager.getRestrictBackgroundStatus()` report the **per-app** `REJECT_METERED_BACKGROUND` policy (the per-app "Background data" toggle, which is what was actually set on the broken device), or only global Data Saver state? If it only sees Data Saver, the middle requirement as designed is decorative. This task builds the platform reads and answers that question on hardware **before any UI exists**.

**Files:**
- Modify: `pigeon/permission_api.dart` (add enum + four methods)
- Modify: `lib/platform/permission_api.g.dart` (regenerated — do not hand-edit)
- Modify: `android/app/src/main/kotlin/app/alextran/immich/permission/PermissionApi.g.kt` (regenerated)
- Modify: `ios/Runner/Permission/PermissionApi.g.swift` (regenerated)
- Modify: `mise.toml` (`codegen:pigeon` task — `permission_api.dart` is missing from it today)
- Modify: `android/app/src/main/kotlin/app/alextran/immich/permission/PermissionApiImpl.kt`
- Modify: `android/app/src/main/AndroidManifest.xml`
- Modify: `ios/Runner/Permission/PermissionApiImpl.swift`
- Modify: `docs/superpowers/specs/2026-08-28-backup-readiness-gate-design.md` (record the probe result)
- Test: `test/platform/permission_api_test.dart` (new file, new directory)
- Temporary, reverted before the commit: `lib/pages/common/splash_screen.page.dart` (probe harness)

**Interfaces:**
- Consumes: nothing.
- Produces, for Task 2 onward:
  - `enum BackgroundDataStatus { unrestricted, restricted, unknown }` in `lib/platform/permission_api.g.dart`
  - `Future<bool> PermissionApi.isIgnoringBatteryOptimizations()`
  - `Future<bool> PermissionApi.requestIgnoreBatteryOptimizations()`
  - `Future<BackgroundDataStatus> PermissionApi.getBackgroundDataStatus()`
  - `Future<void> PermissionApi.openBackgroundDataSettings()`

- [ ] **Step 1: Write the failing test**

Create `test/platform/permission_api_test.dart`:

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/platform/permission_api.g.dart';

void main() {
  group('PermissionApi generated surface', () {
    test('BackgroundDataStatus keeps the ordinal order the native codec relies on', () {
      expect(BackgroundDataStatus.values, [
        BackgroundDataStatus.unrestricted,
        BackgroundDataStatus.restricted,
        BackgroundDataStatus.unknown,
      ]);
      expect(BackgroundDataStatus.unrestricted.index, 0);
      expect(BackgroundDataStatus.restricted.index, 1);
      expect(BackgroundDataStatus.unknown.index, 2);
    });

    test('exposes the four backup-readiness methods with the expected signatures', () {
      final api = PermissionApi();
      expect(api.isIgnoringBatteryOptimizations, isA<Future<bool> Function()>());
      expect(api.requestIgnoreBatteryOptimizations, isA<Future<bool> Function()>());
      expect(api.getBackgroundDataStatus, isA<Future<BackgroundDataStatus> Function()>());
      expect(api.openBackgroundDataSettings, isA<Future<void> Function()>());
    });
  });
}
```

This is not a behaviour test — it is a contract lock. The enum's *ordinal order* is what the Pigeon `StandardMessageCodec` puts on the wire, so a later reorder of the enum in `pigeon/permission_api.dart` would silently swap `restricted` and `unrestricted` between Dart and Kotlin. This test makes that a red build.

- [ ] **Step 2: Run the test to verify it fails**

Run: `flutter test test/platform/permission_api_test.dart`
Expected: FAIL at compile time — `Error: Undefined name 'BackgroundDataStatus'` and `The method 'isIgnoringBatteryOptimizations' isn't defined for the class 'PermissionApi'`. The generated file does not contain any of this yet.

- [ ] **Step 3: Add the enum and the four methods to the Pigeon definition**

Replace the whole of `pigeon/permission_api.dart` with:

```dart
import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/platform/permission_api.g.dart',
    swiftOut: 'ios/Runner/Permission/PermissionApi.g.swift',
    swiftOptions: SwiftOptions(),
    kotlinOut: 'android/app/src/main/kotlin/app/alextran/immich/permission/PermissionApi.g.kt',
    kotlinOptions: KotlinOptions(package: 'app.alextran.immich.permission'),
    dartOptions: DartOptions(),
    dartPackageName: 'immich_mobile',
  ),
)
/// Whether the OS currently lets this app use the network while it is in the
/// background / on a metered connection.
///
/// `unknown` is reported when the platform cannot answer (a future OS change,
/// an OEM oddity, a non-Android platform); the Dart side treats it as
/// satisfied — see the error-handling fuse in
/// docs/superpowers/specs/2026-08-28-backup-readiness-gate-design.md.
enum BackgroundDataStatus { unrestricted, restricted, unknown }

@HostApi()
abstract class PermissionApi {
  bool hasManageMediaPermission();

  @async
  bool requestManageMediaPermission();

  @async
  bool manageMediaPermission();

  /// `PowerManager.isIgnoringBatteryOptimizations(packageName)`.
  bool isIgnoringBatteryOptimizations();

  /// Shows the one-tap `ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` system
  /// dialog and returns the state *after* the dialog closes. The dialog always
  /// reports `RESULT_CANCELED`, so the result code is ignored and
  /// `isIgnoringBatteryOptimizations()` is re-read instead.
  @async
  bool requestIgnoreBatteryOptimizations();

  /// `ConnectivityManager.getRestrictBackgroundStatus()`.
  BackgroundDataStatus getBackgroundDataStatus();

  /// Opens `ACTION_IGNORE_BACKGROUND_DATA_RESTRICTIONS_SETTINGS` for this
  /// package. Fire-and-forget: there is no activity result to wait on, and the
  /// gate page's resume-driven re-check is what notices the change.
  void openBackgroundDataSettings();
}
```

- [ ] **Step 4: Regenerate the three generated files**

Run, from the repo root:

```bash
dart run pigeon --input pigeon/permission_api.dart
dart format lib/platform/permission_api.g.dart
```

This is the exact command this repo uses for Pigeon inputs (it is the same form as every line in `mise.toml`'s `codegen:pigeon` task). It rewrites `lib/platform/permission_api.g.dart`, `android/app/src/main/kotlin/app/alextran/immich/permission/PermissionApi.g.kt`, and `ios/Runner/Permission/PermissionApi.g.swift`. Do not hand-edit any of the three.

- [ ] **Step 5: Add `permission_api.dart` to the repo's pigeon codegen task**

`pigeon/permission_api.dart` is missing from `mise.toml`'s `codegen:pigeon` task, so `mise pigeon` today would leave it stale. In `mise.toml`, replace:

```toml
run = [
  "dart run pigeon --input pigeon/native_sync_api.dart",
  "dart run pigeon --input pigeon/local_image_api.dart",
  "dart run pigeon --input pigeon/remote_image_api.dart",
  "dart run pigeon --input pigeon/background_worker_api.dart",
  "dart run pigeon --input pigeon/background_worker_lock_api.dart",
  "dart run pigeon --input pigeon/connectivity_api.dart",
  "dart run pigeon --input pigeon/network_api.dart",
  "dart format lib/platform/native_sync_api.g.dart lib/platform/local_image_api.g.dart lib/platform/remote_image_api.g.dart lib/platform/background_worker_api.g.dart lib/platform/background_worker_lock_api.g.dart lib/platform/connectivity_api.g.dart lib/platform/network_api.g.dart",
]
```

with:

```toml
run = [
  "dart run pigeon --input pigeon/native_sync_api.dart",
  "dart run pigeon --input pigeon/local_image_api.dart",
  "dart run pigeon --input pigeon/remote_image_api.dart",
  "dart run pigeon --input pigeon/background_worker_api.dart",
  "dart run pigeon --input pigeon/background_worker_lock_api.dart",
  "dart run pigeon --input pigeon/connectivity_api.dart",
  "dart run pigeon --input pigeon/network_api.dart",
  "dart run pigeon --input pigeon/permission_api.dart",
  "dart format lib/platform/native_sync_api.g.dart lib/platform/local_image_api.g.dart lib/platform/remote_image_api.g.dart lib/platform/background_worker_api.g.dart lib/platform/background_worker_lock_api.g.dart lib/platform/connectivity_api.g.dart lib/platform/network_api.g.dart lib/platform/permission_api.g.dart",
]
```

- [ ] **Step 6: Run the test to verify it passes**

Run: `flutter test test/platform/permission_api_test.dart`
Expected: PASS — both tests. If the ordinal assertions fail, the enum was declared in the wrong order in Step 3; fix the Pigeon file and re-run Step 4.

- [ ] **Step 7: Implement the four methods in `PermissionApiImpl.kt`**

Replace the whole of `android/app/src/main/kotlin/app/alextran/immich/permission/PermissionApiImpl.kt` with:

```kotlin
package app.alextran.immich.permission

import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.os.PowerManager
import android.provider.Settings
import androidx.core.net.toUri
import app.alextran.immich.core.ImmichPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.PluginRegistry

class PermissionApiImpl(context: Context) :
  ImmichPlugin(), PermissionApi, ActivityAware, PluginRegistry.ActivityResultListener {
  private val ctx = context.applicationContext
  private val manageMediaPermissionDelegate = ManageMediaPermissionDelegate(context)
  private var activityBinding: ActivityPluginBinding? = null
  private var pendingBatteryResult: ((Result<Boolean>) -> Unit)? = null

  override fun hasManageMediaPermission(): Boolean =
    manageMediaPermissionDelegate.hasManageMediaPermission()

  override fun requestManageMediaPermission(callback: (Result<Boolean>) -> Unit) {
    manageMediaPermissionDelegate.requestManageMediaPermission { completeWhenActive(callback, it) }
  }

  override fun manageMediaPermission(callback: (Result<Boolean>) -> Unit) {
    manageMediaPermissionDelegate.manageMediaPermission { completeWhenActive(callback, it) }
  }

  override fun isIgnoringBatteryOptimizations(): Boolean {
    val powerManager = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
    return powerManager.isIgnoringBatteryOptimizations(ctx.packageName)
  }

  override fun requestIgnoreBatteryOptimizations(callback: (Result<Boolean>) -> Unit) {
    if (isIgnoringBatteryOptimizations()) {
      completeWhenActive(callback, Result.success(true))
      return
    }

    val activity = activityBinding?.activity
    if (activity == null) {
      completeWhenActive(
        callback,
        Result.failure(FlutterError("NO_ACTIVITY", "Activity not available", null))
      )
      return
    }

    pendingBatteryResult = callback

    // The official one-tap dialog. Requires REQUEST_IGNORE_BATTERY_OPTIMIZATIONS
    // in the manifest. try/catch rather than resolveActivity(): under Android 11+
    // package visibility, resolveActivity() would need a <queries> entry to see
    // the Settings activity at all.
    val dialog = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
      data = "package:${ctx.packageName}".toUri()
    }
    try {
      activity.startActivityForResult(dialog, BATTERY_REQUEST_CODE)
      return
    } catch (_: Exception) {
      // Dialog intent could not be launched — fall back to the app-list screen.
    }

    try {
      activity.startActivityForResult(
        Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS),
        BATTERY_REQUEST_CODE,
      )
    } catch (e: Exception) {
      pendingBatteryResult = null
      completeWhenActive(
        callback,
        Result.failure(
          FlutterError(
            "ACTIVITY_LAUNCH_FAILED",
            "Failed to launch battery-optimization settings",
            e.toString()
          )
        )
      )
    }
  }

  override fun getBackgroundDataStatus(): BackgroundDataStatus {
    val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    return when (cm.restrictBackgroundStatus) {
      ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED -> BackgroundDataStatus.RESTRICTED
      ConnectivityManager.RESTRICT_BACKGROUND_STATUS_WHITELISTED,
      ConnectivityManager.RESTRICT_BACKGROUND_STATUS_DISABLED -> BackgroundDataStatus.UNRESTRICTED
      else -> BackgroundDataStatus.UNKNOWN
    }
  }

  override fun openBackgroundDataSettings() {
    val activity = activityBinding?.activity
    val target = Intent(Settings.ACTION_IGNORE_BACKGROUND_DATA_RESTRICTIONS_SETTINGS).apply {
      data = "package:${ctx.packageName}".toUri()
      if (activity == null) {
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
      }
    }
    try {
      (activity ?: ctx).startActivity(target)
      return
    } catch (_: Exception) {
      // Fall back to the generic app-details screen.
    }

    val details = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
      data = "package:${ctx.packageName}".toUri()
      addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
    try {
      (activity ?: ctx).startActivity(details)
    } catch (e: Exception) {
      throw FlutterError(
        "ACTIVITY_LAUNCH_FAILED",
        "Failed to open background-data settings",
        e.toString()
      )
    }
  }

  override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
    if (requestCode != BATTERY_REQUEST_CODE) {
      return false
    }
    // ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS always reports RESULT_CANCELED
    // regardless of what the user tapped, so ignore resultCode and re-read the
    // real state — same approach as ManageMediaPermissionDelegate.
    val callback = pendingBatteryResult
    pendingBatteryResult = null
    callback?.invoke(Result.success(isIgnoringBatteryOptimizations()))
    return true
  }

  override fun onAttachedToActivity(binding: ActivityPluginBinding) {
    activityBinding = binding
    binding.addActivityResultListener(this)
    manageMediaPermissionDelegate.onAttachedToActivity(binding)
  }

  override fun onDetachedFromActivityForConfigChanges() {
    detachActivity()
  }

  override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
    onAttachedToActivity(binding)
  }

  override fun onDetachedFromActivity() {
    detachActivity()
  }

  private fun detachActivity() {
    val callback = pendingBatteryResult
    pendingBatteryResult = null
    callback?.invoke(
      Result.failure(
        FlutterError("ACTIVITY_DETACHED", "Activity detached before battery-optimization result", null)
      )
    )
    activityBinding?.removeActivityResultListener(this)
    activityBinding = null
    manageMediaPermissionDelegate.onDetachedFromActivity()
  }

  companion object {
    // 1003 is ManageMediaPermissionDelegate's; each listener returns true only
    // for its own code, so both can be registered on the same binding.
    private const val BATTERY_REQUEST_CODE = 1004
  }
}
```

No `Build.VERSION` guards are needed: `minSdk = 26` (`android/app/build.gradle:41`), while `isIgnoringBatteryOptimizations` is API 23 and both `getRestrictBackgroundStatus()` and `ACTION_IGNORE_BACKGROUND_DATA_RESTRICTIONS_SETTINGS` are API 24.

- [ ] **Step 8: Declare `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` in the manifest**

In `android/app/src/main/AndroidManifest.xml`, replace:

```xml
  <uses-permission android:name="android.permission.USE_BIOMETRIC" />
```

with:

```xml
  <uses-permission android:name="android.permission.USE_BIOMETRIC" />
  <!-- Needed for the one-tap ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS dialog.
       Google Play restricts this permission to a narrow set of app categories;
       this fork is personal and sideloaded, so it is declared here. If this ever
       needs to ship through Play, drop this line and the direct-dialog branch in
       PermissionApiImpl.requestIgnoreBatteryOptimizations() — its
       ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS fallback needs no permission. -->
  <uses-permission android:name="android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS" />
```

- [ ] **Step 9: Add the inert iOS stubs**

Replace the whole of `ios/Runner/Permission/PermissionApiImpl.swift` with:

```swift
import Foundation

class PermissionApiImpl: PermissionApi {
  func hasManageMediaPermission() throws -> Bool {
    return false
  }

  func requestManageMediaPermission(completion: @escaping (Result<Bool, Error>) -> Void) {
    completion(.success(false))
  }

  func manageMediaPermission(completion: @escaping (Result<Bool, Error>) -> Void) {
    completion(.success(false))
  }

  // The backup-readiness gate is Android-only: iOS has no equivalent per-app
  // metered-background firewall or Doze allowlist, so these report "satisfied"
  // and the gate is inert. The Dart-side guard also short-circuits on non-Android
  // before any of this is reached.
  func isIgnoringBatteryOptimizations() throws -> Bool {
    return true
  }

  func requestIgnoreBatteryOptimizations(completion: @escaping (Result<Bool, Error>) -> Void) {
    completion(.success(true))
  }

  func getBackgroundDataStatus() throws -> BackgroundDataStatus {
    return .unrestricted
  }

  func openBackgroundDataSettings() throws {
    // No-op.
  }
}
```

- [ ] **Step 10: Add the temporary probe harness**

This code is **temporary** and is reverted in Step 15 — it is never committed. It exists only to get `getBackgroundDataStatus()` and `isIgnoringBatteryOptimizations()` to run on the device and land in the persisted log DB, which is the same read-out channel the repo's other on-device investigations use.

In `lib/pages/common/splash_screen.page.dart`, add the imports:

```dart
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
```

and inside `SplashScreenPageState.initState()`, immediately after the existing `addPostFrameCallback` line, add:

```dart
    // TEMPORARY backup-readiness probe — remove before committing Task 1.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final probeLog = Logger('BackupReadinessProbe');
      try {
        final api = ref.read(permissionApiProvider);
        final battery = await api.isIgnoringBatteryOptimizations();
        final backgroundData = await api.getBackgroundDataStatus();
        probeLog.info('battery=$battery backgroundData=$backgroundData');
      } catch (e, st) {
        probeLog.severe('probe failed', e, st);
      }
    });
```

`Logger` is already imported in that file (`import 'package:logging/logging.dart';`).

- [ ] **Step 11: Build and install on the device**

```bash
export ADB="C:/Users/bru/AppData/Local/Android/Sdk/platform-tools/adb.exe"
flutter build apk --debug
"$ADB" install -r build/app/outputs/flutter-apk/app-debug.apk
```

The `-r` is required: it preserves app data, which holds the S3 config and the local DB.

- [ ] **Step 12: Record the device's current (good) state so it can be restored**

```bash
export ADB="C:/Users/bru/AppData/Local/Android/Sdk/platform-tools/adb.exe"
"$ADB" shell dumpsys netpolicy | grep 'UID=10683'
"$ADB" shell dumpsys deviceidle whitelist | grep immich
"$ADB" shell am get-standby-bucket app.alextran.immich.debug
```

Expected, before the probe touches anything: `policy=4 ALLOW_METERED_BACKGROUND`, the debug package present on the deviceidle allowlist. Write these three outputs down — Step 14 restores them.

- [ ] **Step 13: Run the four-state probe**

For each state below: set the state, force-stop and relaunch the app so `initState` runs again, then read the newest `BackupReadinessProbe` log row.

Set-state / relaunch / read cycle (`$STATE` is just a label for your notes):

```bash
export ADB="C:/Users/bru/AppData/Local/Android/Sdk/platform-tools/adb.exe"
# --- relaunch ---
"$ADB" shell am force-stop app.alextran.immich.debug
"$ADB" shell monkey -p app.alextran.immich.debug -c android.intent.category.LAUNCHER 1
# --- read (wait a few seconds for the splash to run) ---
"$ADB" exec-out "run-as app.alextran.immich.debug cat /data/data/app.alextran.immich.debug/app_flutter/immich_logs.sqlite" > /tmp/probe.sqlite
sqlite3 /tmp/probe.sqlite "SELECT created_at, level, message FROM logger_messages WHERE logger = 'BackupReadinessProbe' ORDER BY id DESC LIMIT 3;"
```

The four states, in this order:

```bash
# State A — baseline: Data Saver off, uid on the restrict-background whitelist
"$ADB" shell cmd netpolicy remove restrict-background-blacklist 10683
"$ADB" shell cmd netpolicy add restrict-background-whitelist 10683
"$ADB" shell cmd netpolicy set restrict-background false
"$ADB" shell dumpsys netpolicy | grep 'UID=10683'   # confirm before relaunching

# State B — THE DISCRIMINATOR: Data Saver off, uid on the restrict-background blacklist
"$ADB" shell cmd netpolicy remove restrict-background-whitelist 10683
"$ADB" shell cmd netpolicy add restrict-background-blacklist 10683
"$ADB" shell cmd netpolicy set restrict-background false
"$ADB" shell dumpsys netpolicy | grep 'UID=10683'   # expect policy=1 (REJECT_METERED_BACKGROUND)

# State C — Data Saver on, uid not whitelisted
"$ADB" shell cmd netpolicy remove restrict-background-blacklist 10683
"$ADB" shell cmd netpolicy remove restrict-background-whitelist 10683
"$ADB" shell cmd netpolicy set restrict-background true

# State D — Data Saver on, uid whitelisted
"$ADB" shell cmd netpolicy add restrict-background-whitelist 10683
"$ADB" shell cmd netpolicy set restrict-background true
```

Fill in the measured column:

| # | State | Measured `backgroundData=` | Verdict if per-app policy is seen | Verdict if only Data Saver is seen |
|---|---|---|---|---|
| A | Saver off, whitelisted | | unrestricted | unrestricted |
| B | Saver off, **blacklisted** | | **restricted** | **unrestricted** |
| C | Saver on, not whitelisted | | restricted | restricted |
| D | Saver on, whitelisted | | unrestricted | unrestricted |

Also confirm, in any one state, that `battery=true` matches the device being on the deviceidle allowlist, and flip it once to check the other direction:

```bash
"$ADB" shell dumpsys deviceidle whitelist -app.alextran.immich.debug
# relaunch, read → expect battery=false
"$ADB" shell dumpsys deviceidle whitelist +app.alextran.immich.debug
# relaunch, read → expect battery=true
```

**Decision:**
- **State B measured `restricted`** → the detector as designed is correct. Nothing changes; proceed to Step 14.
- **State B measured `unrestricted`** → apply the fallback decision procedure from the spec's "Fallback decision procedure" section, in order: (1) do **not** pursue `NetworkPolicyManager` reflection (`@SystemApi`, signature-level `MANAGE_NETWORK_POLICY`, hidden-API blocklisted since Android 9 — record it as crossed off); (2) reimplement `getBackgroundDataStatus()` in `PermissionApiImpl.kt` as the observed fingerprint — `if (cm.activeNetwork != null && cm.getNetworkCapabilities(cm.activeNetwork) == null) RESTRICTED else UNRESTRICTED` — re-run this step's four-state matrix against it, and if state B now reads `restricted`, keep it and add the accepted-false-negative note to the row copy in Task 4; (3) if that also cannot distinguish B from A, demote the middle requirement to *acknowledged* per the spec's step 3 (row keeps its title, why-line and Fix deep link, gains a one-time `Store`-persisted confirmation, still blocks until acknowledged once) and adjust Task 2's `_checkBackgroundData()` accordingly.

Do **not** use `adb shell cmd jobscheduler run -f` at any point in this step.

- [ ] **Step 14: Restore the device to the good state and verify**

```bash
export ADB="C:/Users/bru/AppData/Local/Android/Sdk/platform-tools/adb.exe"
"$ADB" shell cmd netpolicy set restrict-background false
"$ADB" shell cmd netpolicy remove restrict-background-blacklist 10683
"$ADB" shell cmd netpolicy add restrict-background-whitelist 10683
"$ADB" shell dumpsys deviceidle whitelist +app.alextran.immich.debug

"$ADB" shell dumpsys netpolicy | grep 'UID=10683'
"$ADB" shell dumpsys deviceidle whitelist | grep immich
```

Expected: `policy=4 ALLOW_METERED_BACKGROUND` and the debug package present on the deviceidle allowlist — matching what Step 12 recorded. Do not continue until these match.

- [ ] **Step 15: Revert the temporary probe harness**

Undo Step 10 exactly:

```bash
git checkout -- lib/pages/common/splash_screen.page.dart
git diff --stat lib/pages/common/splash_screen.page.dart   # expect no output
```

- [ ] **Step 16: Record the probe result in the spec**

Append to `docs/superpowers/specs/2026-08-28-backup-readiness-gate-design.md`, immediately before the `## Files touched` heading:

```markdown
### Probe result (measured 2026-08-28, Pixel 8 / Android 14, uid 10683)

| # | State | Measured `getBackgroundDataStatus()` |
|---|---|---|
| A | Data Saver off, uid whitelisted | <fill in> |
| B | Data Saver off, uid blacklisted | <fill in> |
| C | Data Saver on, uid not whitelisted | <fill in> |
| D | Data Saver on, uid whitelisted | <fill in> |

`isIgnoringBatteryOptimizations()` tracked the deviceidle allowlist in both
directions.

**Decision:** <one of: "getRestrictBackgroundStatus() does reflect the per-app
REJECT_METERED_BACKGROUND policy — the detector ships as designed." / the
step-2 fingerprint detector, with its four-state result / the step-3
acknowledged-row demotion, with the reason.>
```

Replace every `<fill in>` / `<one of: ...>` with the measured values — leaving a placeholder in the spec is a task failure.

- [ ] **Step 17: Run the test and static analysis**

```bash
flutter test test/platform/permission_api_test.dart
flutter analyze lib/platform/permission_api.g.dart
```

Expected: tests PASS; no new analyzer issues. (`lib/**/*.g.dart` is excluded in `analysis_options.yaml`, so the analyze run should be quiet — it is here to catch an `exclude` mismatch, not to lint generated code.)

- [ ] **Step 18: Commit**

```bash
git add pigeon/permission_api.dart lib/platform/permission_api.g.dart \
  android/app/src/main/kotlin/app/alextran/immich/permission/PermissionApi.g.kt \
  android/app/src/main/kotlin/app/alextran/immich/permission/PermissionApiImpl.kt \
  android/app/src/main/AndroidManifest.xml \
  ios/Runner/Permission/PermissionApi.g.swift ios/Runner/Permission/PermissionApiImpl.swift \
  mise.toml test/platform/permission_api_test.dart \
  docs/superpowers/specs/2026-08-28-backup-readiness-gate-design.md
git commit -m "feat: expose battery-optimization and background-data state to Dart"
```

Confirm `git status` shows `lib/pages/common/splash_screen.page.dart` unmodified before committing.

---

### Task 2: `BackupReadinessService.check()` — the readiness model and the three detectors

**Files:**
- Modify: `lib/repositories/permission.repository.dart` (add two methods to `IPermissionRepository` and `PermissionRepository`)
- Create: `lib/services/backup_readiness.service.dart`
- Test: `test/services/backup_readiness_service_test.dart`

**Interfaces:**
- Consumes, from Task 1: `PermissionApi.isIgnoringBatteryOptimizations()`, `PermissionApi.getBackgroundDataStatus()`, `BackgroundDataStatus`.
- Produces, for Tasks 3–5:
  - `enum BackupRequirement { batteryOptimization, backgroundData, mediaAccess }`
  - `enum RequirementState { satisfied, unsatisfied, permanentlyDenied }`
  - `class BackupReadiness` with `const BackupReadiness(Map<BackupRequirement, RequirementState> states)`, `RequirementState stateOf(BackupRequirement)`, `bool get isReady`
  - `class BackupReadinessService` with `BackupReadinessService(PermissionApi, IPermissionRepository)` and `Future<BackupReadiness> check()`
  - `final backupReadinessServiceProvider = Provider<BackupReadinessService>(...)`
  - `IPermissionRepository.getMediaPermissionStatus()` and `.requestMediaPermission()`, both returning `Future<({PermissionStatus photos, PermissionStatus videos})>`

- [ ] **Step 1: Write the failing tests**

Create `test/services/backup_readiness_service_test.dart`:

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/platform/permission_api.g.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';
import 'package:immich_mobile/services/backup_readiness.service.dart';
import 'package:logging/logging.dart';
import 'package:mocktail/mocktail.dart';
import 'package:permission_handler/permission_handler.dart';

class MockPermissionApi extends Mock implements PermissionApi {}

class MockPermissionRepository extends Mock implements IPermissionRepository {}

void main() {
  late MockPermissionApi api;
  late MockPermissionRepository permissions;
  late BackupReadinessService sut;

  /// Every requirement satisfied. Individual tests re-stub the one they care
  /// about, so a test only ever states the condition it is actually about.
  void stubAllSatisfied() {
    when(() => api.isIgnoringBatteryOptimizations()).thenAnswer((_) async => true);
    when(() => api.getBackgroundDataStatus()).thenAnswer((_) async => BackgroundDataStatus.unrestricted);
    when(() => permissions.getMediaPermissionStatus()).thenAnswer(
      (_) async => (photos: PermissionStatus.granted, videos: PermissionStatus.granted),
    );
  }

  setUp(() {
    api = MockPermissionApi();
    permissions = MockPermissionRepository();
    sut = BackupReadinessService(api, permissions);
    stubAllSatisfied();
  });

  group('BackupReadinessService.check', () {
    test('reports ready when all three requirements are satisfied', () async {
      final readiness = await sut.check();

      expect(readiness.isReady, isTrue);
      expect(readiness.stateOf(BackupRequirement.batteryOptimization), RequirementState.satisfied);
      expect(readiness.stateOf(BackupRequirement.backgroundData), RequirementState.satisfied);
      expect(readiness.stateOf(BackupRequirement.mediaAccess), RequirementState.satisfied);
    });

    test('blocks when the app is not exempt from battery optimization', () async {
      when(() => api.isIgnoringBatteryOptimizations()).thenAnswer((_) async => false);

      final readiness = await sut.check();

      expect(readiness.isReady, isFalse);
      expect(readiness.stateOf(BackupRequirement.batteryOptimization), RequirementState.unsatisfied);
      expect(readiness.stateOf(BackupRequirement.backgroundData), RequirementState.satisfied);
    });

    test('blocks when background data is restricted', () async {
      when(() => api.getBackgroundDataStatus()).thenAnswer((_) async => BackgroundDataStatus.restricted);

      final readiness = await sut.check();

      expect(readiness.isReady, isFalse);
      expect(readiness.stateOf(BackupRequirement.backgroundData), RequirementState.unsatisfied);
    });

    test('treats an unknown background-data status as satisfied and logs a warning', () async {
      final records = <LogRecord>[];
      final sub = Logger('BackupReadinessService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => api.getBackgroundDataStatus()).thenAnswer((_) async => BackgroundDataStatus.unknown);

      final readiness = await sut.check();

      expect(readiness.stateOf(BackupRequirement.backgroundData), RequirementState.satisfied);
      expect(
        records.where((r) => r.level == Level.WARNING).map((r) => r.message),
        contains('background-data status unknown — treating as satisfied'),
      );
    });

    test('blocks on Android 14 partial "Select photos" access', () async {
      // The load-bearing case: partial access silently breaks backup because the
      // scanner only ever sees the hand-picked photos. PermissionStatus.limited
      // must NOT count as satisfied, unlike GalleryPermissionNotifier.hasPermission.
      when(() => permissions.getMediaPermissionStatus()).thenAnswer(
        (_) async => (photos: PermissionStatus.limited, videos: PermissionStatus.limited),
      );

      final readiness = await sut.check();

      expect(readiness.isReady, isFalse);
      expect(readiness.stateOf(BackupRequirement.mediaAccess), RequirementState.unsatisfied);
    });

    test('blocks when only one of photos/videos is granted', () async {
      when(() => permissions.getMediaPermissionStatus()).thenAnswer(
        (_) async => (photos: PermissionStatus.granted, videos: PermissionStatus.denied),
      );

      final readiness = await sut.check();

      expect(readiness.stateOf(BackupRequirement.mediaAccess), RequirementState.unsatisfied);
    });

    test('reports permanentlyDenied when either media permission is permanently denied', () async {
      when(() => permissions.getMediaPermissionStatus()).thenAnswer(
        (_) async => (photos: PermissionStatus.permanentlyDenied, videos: PermissionStatus.granted),
      );

      final readiness = await sut.check();

      expect(readiness.isReady, isFalse);
      expect(readiness.stateOf(BackupRequirement.mediaAccess), RequirementState.permanentlyDenied);
    });

    test('treats a thrown battery-optimization call as satisfied and logs a warning', () async {
      // The fuse: a broken platform call must not brick the app behind a gate
      // with no bypass. "I could not find out" is satisfied; "I found out and it
      // was bad" is not.
      final records = <LogRecord>[];
      final sub = Logger('BackupReadinessService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => api.isIgnoringBatteryOptimizations()).thenThrow(Exception('channel-error'));

      final readiness = await sut.check();

      expect(readiness.isReady, isTrue);
      expect(readiness.stateOf(BackupRequirement.batteryOptimization), RequirementState.satisfied);
      expect(
        records.where((r) => r.level == Level.WARNING).map((r) => r.message),
        contains('battery-optimization check failed — treating as satisfied'),
      );
    });

    test('treats a thrown background-data call as satisfied and logs a warning', () async {
      final records = <LogRecord>[];
      final sub = Logger('BackupReadinessService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => api.getBackgroundDataStatus()).thenThrow(Exception('channel-error'));

      final readiness = await sut.check();

      expect(readiness.stateOf(BackupRequirement.backgroundData), RequirementState.satisfied);
      expect(
        records.where((r) => r.level == Level.WARNING).map((r) => r.message),
        contains('background-data check failed — treating as satisfied'),
      );
    });

    test('treats a thrown media-status read as satisfied and logs a warning', () async {
      final records = <LogRecord>[];
      final sub = Logger('BackupReadinessService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => permissions.getMediaPermissionStatus()).thenThrow(Exception('plugin missing'));

      final readiness = await sut.check();

      expect(readiness.stateOf(BackupRequirement.mediaAccess), RequirementState.satisfied);
      expect(
        records.where((r) => r.level == Level.WARNING).map((r) => r.message),
        contains('media-access check failed — treating as satisfied'),
      );
    });

    test('one failing requirement does not stop the other two from being read', () async {
      when(() => api.isIgnoringBatteryOptimizations()).thenThrow(Exception('channel-error'));
      when(() => api.getBackgroundDataStatus()).thenAnswer((_) async => BackgroundDataStatus.restricted);

      final readiness = await sut.check();

      expect(readiness.stateOf(BackupRequirement.backgroundData), RequirementState.unsatisfied);
      verify(() => permissions.getMediaPermissionStatus()).called(1);
    });
  });

  group('BackupReadiness', () {
    test('a missing entry defaults to satisfied so a partial map can never block', () {
      const readiness = BackupReadiness({BackupRequirement.mediaAccess: RequirementState.satisfied});

      expect(readiness.stateOf(BackupRequirement.batteryOptimization), RequirementState.satisfied);
      expect(readiness.isReady, isTrue);
    });

    test('is not ready when any single requirement is unsatisfied', () {
      const readiness = BackupReadiness({
        BackupRequirement.batteryOptimization: RequirementState.satisfied,
        BackupRequirement.backgroundData: RequirementState.satisfied,
        BackupRequirement.mediaAccess: RequirementState.permanentlyDenied,
      });

      expect(readiness.isReady, isFalse);
    });
  });
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/services/backup_readiness_service_test.dart`
Expected: FAIL at compile time — `Error: Couldn't resolve the package 'immich_mobile/services/backup_readiness.service.dart'`, plus `The method 'getMediaPermissionStatus' isn't defined for the class 'IPermissionRepository'`. Neither the service file nor the repository methods exist yet.

- [ ] **Step 3: Add the raw media-status methods to the permission repository**

In `lib/repositories/permission.repository.dart`, replace the import block:

```dart
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/platform/permission_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:permission_handler/permission_handler.dart';
```

with:

```dart
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/platform/permission_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:permission_handler/permission_handler.dart';
```

Then, in `PermissionRepository`, add these two overrides immediately after the existing `manageMediaPermission()` override (before the closing brace of the class):

```dart
  @override
  Future<({PermissionStatus photos, PermissionStatus videos})> getMediaPermissionStatus() async {
    if (!Platform.isAndroid) {
      final photos = await Permission.photos.status;
      return (photos: photos, videos: photos);
    }
    if ((await DeviceInfoPlugin().androidInfo).version.sdkInt <= 32) {
      final storage = await Permission.storage.status;
      return (photos: storage, videos: storage);
    }
    return (photos: await Permission.photos.status, videos: await Permission.videos.status);
  }

  @override
  Future<({PermissionStatus photos, PermissionStatus videos})> requestMediaPermission() async {
    if (!Platform.isAndroid) {
      final photos = await Permission.photos.request();
      return (photos: photos, videos: photos);
    }
    if ((await DeviceInfoPlugin().androidInfo).version.sdkInt <= 32) {
      final storage = await Permission.storage.request();
      return (photos: storage, videos: storage);
    }
    return (photos: await Permission.photos.request(), videos: await Permission.videos.request());
  }
```

And add the two declarations to `IPermissionRepository`, immediately after `Future<bool> manageMediaPermission();`:

```dart

  /// The raw, *uncollapsed* media-permission statuses.
  ///
  /// Deliberately not routed through `GalleryPermissionNotifier`: that notifier
  /// rewrites Android 14's partial "Select photos" access
  /// (`PermissionStatus.limited`) to `PermissionStatus.granted` before it
  /// reaches its state, which would make the backup-readiness gate's stricter
  /// rule dead code. See
  /// docs/superpowers/specs/2026-08-28-backup-readiness-gate-design.md.
  ///
  /// On Android <= 32 both fields carry `Permission.storage`'s status, mirroring
  /// the sdkInt branch in `GalleryPermissionNotifier`.
  Future<({PermissionStatus photos, PermissionStatus videos})> getMediaPermissionStatus();

  /// Requests media access and returns the raw resulting statuses. Same
  /// caveats as [getMediaPermissionStatus].
  Future<({PermissionStatus photos, PermissionStatus videos})> requestMediaPermission();
```

- [ ] **Step 4: Create the service with the model and the three detectors**

Create `lib/services/backup_readiness.service.dart`:

```dart
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/platform/permission_api.g.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/repositories/permission.repository.dart';
import 'package:logging/logging.dart';
import 'package:permission_handler/permission_handler.dart';

/// The three OS-level settings background photo backup depends on.
///
/// See docs/superpowers/specs/2026-08-28-backup-readiness-gate-design.md for
/// why each one is here and what breaks when it isn't set.
enum BackupRequirement { batteryOptimization, backgroundData, mediaAccess }

enum RequirementState {
  satisfied,

  /// Not set, but still fixable in-app (a system dialog or a deep link).
  unsatisfied,

  /// The OS will no longer show a request dialog — only app settings can fix
  /// it. For readiness purposes this is just another flavour of unsatisfied.
  permanentlyDenied,
}

class BackupReadiness {
  final Map<BackupRequirement, RequirementState> states;

  const BackupReadiness(this.states);

  /// A requirement with no recorded state defaults to satisfied, so an
  /// incomplete map can never block the app. Same fuse as the try/catch paths
  /// in [BackupReadinessService].
  RequirementState stateOf(BackupRequirement requirement) => states[requirement] ?? RequirementState.satisfied;

  bool get isReady => BackupRequirement.values.every((r) => stateOf(r) == RequirementState.satisfied);
}

final backupReadinessServiceProvider = Provider<BackupReadinessService>(
  (ref) => BackupReadinessService(ref.watch(permissionApiProvider), ref.watch(permissionRepositoryProvider)),
);

class BackupReadinessService {
  final PermissionApi _permissionApi;
  final IPermissionRepository _permissionRepository;
  final Logger _log = Logger('BackupReadinessService');

  BackupReadinessService(this._permissionApi, this._permissionRepository);

  Future<BackupReadiness> check() async {
    return BackupReadiness({
      BackupRequirement.batteryOptimization: await _checkBatteryOptimization(),
      BackupRequirement.backgroundData: await _checkBackgroundData(),
      BackupRequirement.mediaAccess: await _checkMediaAccess(),
    });
  }

  Future<RequirementState> _checkBatteryOptimization() async {
    try {
      final exempt = await _permissionApi.isIgnoringBatteryOptimizations();
      return exempt ? RequirementState.satisfied : RequirementState.unsatisfied;
    } catch (e, st) {
      _log.warning('battery-optimization check failed — treating as satisfied', e, st);
      return RequirementState.satisfied;
    }
  }

  Future<RequirementState> _checkBackgroundData() async {
    try {
      final status = await _permissionApi.getBackgroundDataStatus();
      if (status == BackgroundDataStatus.restricted) {
        return RequirementState.unsatisfied;
      }
      if (status == BackgroundDataStatus.unknown) {
        _log.warning('background-data status unknown — treating as satisfied');
      }
      return RequirementState.satisfied;
    } catch (e, st) {
      _log.warning('background-data check failed — treating as satisfied', e, st);
      return RequirementState.satisfied;
    }
  }

  Future<RequirementState> _checkMediaAccess() async {
    try {
      final status = await _permissionRepository.getMediaPermissionStatus();
      return mediaStateOf(status.photos, status.videos);
    } catch (e, st) {
      _log.warning('media-access check failed — treating as satisfied', e, st);
      return RequirementState.satisfied;
    }
  }

  /// Android 14's partial "Select photos" access reports
  /// `PermissionStatus.limited`, whose `isGranted` is `false` — so it lands in
  /// [RequirementState.unsatisfied], which is the whole point: partial access
  /// silently breaks backup.
  @visibleForTesting
  RequirementState mediaStateOf(PermissionStatus photos, PermissionStatus videos) {
    if (photos.isGranted && videos.isGranted) {
      return RequirementState.satisfied;
    }
    if (photos.isPermanentlyDenied || videos.isPermanentlyDenied) {
      return RequirementState.permanentlyDenied;
    }
    return RequirementState.unsatisfied;
  }
}
```

Add `import 'package:flutter/foundation.dart';` as the first line of the import block so the `@visibleForTesting` annotation resolves. (`meta` is not a direct dependency of this package; `flutter/foundation` re-exports the annotation and is what the rest of this repo imports for it — e.g. `lib/domain/services/local_sync.service.dart:4`, `lib/infrastructure/ml/ml_worker.service.dart:8`.)

- [ ] **Step 5: Run the tests to verify they pass**

Run: `flutter test test/services/backup_readiness_service_test.dart`
Expected: PASS — all 12 tests.

- [ ] **Step 6: Run static analysis**

Run: `flutter analyze lib/services/backup_readiness.service.dart lib/repositories/permission.repository.dart`
Expected: no new issues.

- [ ] **Step 7: Commit**

```bash
git add lib/services/backup_readiness.service.dart lib/repositories/permission.repository.dart \
  test/services/backup_readiness_service_test.dart
git commit -m "feat: add BackupReadinessService with the three OS-level backup preconditions"
```

---

### Task 3: `BackupReadinessService` fix actions

**Files:**
- Modify: `lib/services/backup_readiness.service.dart`
- Test: `test/services/backup_readiness_service_test.dart`

**Interfaces:**
- Consumes: everything from Task 2, plus `PermissionApi.requestIgnoreBatteryOptimizations()` / `.openBackgroundDataSettings()` from Task 1 and `IPermissionRepository.openSettings()` (already present).
- Produces, for Task 4: `Future<void> fixBatteryOptimization()`, `Future<void> fixBackgroundData()`, `Future<void> fixMediaAccess(RequirementState current)`.

- [ ] **Step 1: Write the failing tests**

Add to `test/services/backup_readiness_service_test.dart`, after the `group('BackupReadinessService.check', ...)` block:

```dart
  group('BackupReadinessService fix actions', () {
    test('fixBatteryOptimization shows the system exemption dialog', () async {
      when(() => api.requestIgnoreBatteryOptimizations()).thenAnswer((_) async => true);

      await sut.fixBatteryOptimization();

      verify(() => api.requestIgnoreBatteryOptimizations()).called(1);
    });

    test('fixBatteryOptimization swallows and logs a platform failure', () async {
      final records = <LogRecord>[];
      final sub = Logger('BackupReadinessService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => api.requestIgnoreBatteryOptimizations()).thenThrow(Exception('NO_ACTIVITY'));

      // Must not rethrow: the page calls this from a button handler and then
      // re-checks; an escaping error would take the gate page down with it.
      await sut.fixBatteryOptimization();

      expect(
        records.where((r) => r.level == Level.WARNING).map((r) => r.message),
        contains('battery-optimization request failed'),
      );
    });

    test('fixBackgroundData opens the background-data settings screen', () async {
      when(() => api.openBackgroundDataSettings()).thenAnswer((_) async {});

      await sut.fixBackgroundData();

      verify(() => api.openBackgroundDataSettings()).called(1);
    });

    test('fixBackgroundData swallows and logs a platform failure', () async {
      final records = <LogRecord>[];
      final sub = Logger('BackupReadinessService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => api.openBackgroundDataSettings()).thenThrow(Exception('ACTIVITY_LAUNCH_FAILED'));

      await sut.fixBackgroundData();

      expect(
        records.where((r) => r.level == Level.WARNING).map((r) => r.message),
        contains('opening background-data settings failed'),
      );
    });

    test('fixMediaAccess requests the permission when it is still requestable', () async {
      when(() => permissions.requestMediaPermission()).thenAnswer(
        (_) async => (photos: PermissionStatus.granted, videos: PermissionStatus.granted),
      );
      when(() => permissions.openSettings()).thenAnswer((_) async => true);

      await sut.fixMediaAccess(RequirementState.unsatisfied);

      verify(() => permissions.requestMediaPermission()).called(1);
      verifyNever(() => permissions.openSettings());
    });

    test('fixMediaAccess goes straight to app settings when permanently denied', () async {
      when(() => permissions.openSettings()).thenAnswer((_) async => true);

      await sut.fixMediaAccess(RequirementState.permanentlyDenied);

      verify(() => permissions.openSettings()).called(1);
      verifyNever(() => permissions.requestMediaPermission());
    });

    test('fixMediaAccess falls back to app settings when the request yields only partial access', () async {
      // Tapping "Select photos" in the picker leaves the user still blocked with
      // no obvious next step, so escalate to the settings screen where "Allow
      // all" exists.
      when(() => permissions.requestMediaPermission()).thenAnswer(
        (_) async => (photos: PermissionStatus.limited, videos: PermissionStatus.limited),
      );
      when(() => permissions.openSettings()).thenAnswer((_) async => true);

      await sut.fixMediaAccess(RequirementState.unsatisfied);

      verify(() => permissions.requestMediaPermission()).called(1);
      verify(() => permissions.openSettings()).called(1);
    });

    test('fixMediaAccess swallows and logs a platform failure', () async {
      final records = <LogRecord>[];
      final sub = Logger('BackupReadinessService').onRecord.listen(records.add);
      addTearDown(sub.cancel);

      when(() => permissions.requestMediaPermission()).thenThrow(Exception('plugin missing'));

      await sut.fixMediaAccess(RequirementState.unsatisfied);

      expect(
        records.where((r) => r.level == Level.WARNING).map((r) => r.message),
        contains('media-access request failed'),
      );
    });
  });
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/services/backup_readiness_service_test.dart -n "fix actions"`
Expected: FAIL at compile time — `The method 'fixBatteryOptimization' isn't defined for the class 'BackupReadinessService'` and the same for `fixBackgroundData` / `fixMediaAccess`.

- [ ] **Step 3: Add the three fix methods**

In `lib/services/backup_readiness.service.dart`, add these three methods immediately after `check()` (before `_checkBatteryOptimization()`):

```dart
  /// Shows the one-tap battery-optimization exemption dialog.
  ///
  /// None of the fix methods rethrow: they are called from button handlers on a
  /// page that has no route out, and the caller re-checks afterwards anyway.
  Future<void> fixBatteryOptimization() async {
    try {
      await _permissionApi.requestIgnoreBatteryOptimizations();
    } catch (e, st) {
      _log.warning('battery-optimization request failed', e, st);
    }
  }

  Future<void> fixBackgroundData() async {
    try {
      await _permissionApi.openBackgroundDataSettings();
    } catch (e, st) {
      _log.warning('opening background-data settings failed', e, st);
    }
  }

  Future<void> fixMediaAccess(RequirementState current) async {
    try {
      if (current == RequirementState.permanentlyDenied) {
        await _permissionRepository.openSettings();
        return;
      }
      final result = await _permissionRepository.requestMediaPermission();
      if (mediaStateOf(result.photos, result.videos) != RequirementState.satisfied) {
        // The picker can come back with partial access, or with a denial the OS
        // will not ask about again. Either way the settings screen is the only
        // remaining route to "Allow all".
        await _permissionRepository.openSettings();
      }
    } catch (e, st) {
      _log.warning('media-access request failed', e, st);
    }
  }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `flutter test test/services/backup_readiness_service_test.dart`
Expected: PASS — all 20 tests (12 from Task 2, 8 new).

- [ ] **Step 5: Run static analysis**

Run: `flutter analyze lib/services/backup_readiness.service.dart`
Expected: no new issues.

- [ ] **Step 6: Commit**

```bash
git add lib/services/backup_readiness.service.dart test/services/backup_readiness_service_test.dart
git commit -m "feat: add per-requirement fix actions to BackupReadinessService"
```

---

### Task 4: `BackupReadinessPage` — the gate UI

**Files:**
- Create: `lib/presentation/pages/backup_readiness.page.dart`
- Test: `test/presentation/pages/backup_readiness_page_test.dart` (new file, new directory)

**Interfaces:**
- Consumes: `backupReadinessServiceProvider`, `BackupReadiness`, `BackupRequirement`, `RequirementState`, `BackupReadinessService.check()` / `.fixBatteryOptimization()` / `.fixBackgroundData()` / `.fixMediaAccess(RequirementState)` — all from Tasks 2–3. `TabShellRoute` from `lib/routing/router.dart`.
- Produces, for Task 5: `BackupReadinessPage` carrying `@RoutePage()`, which the auto_route generator turns into `BackupReadinessRoute` once Task 5 imports it from `router.dart`.

Note on ordering: the page is *not* registered as a route in this task. `router.gr.dart` only grows a `BackupReadinessRoute` once `router.dart` imports the page (Task 5, Step 4), and the widget test below needs no route — it pumps the page widget directly.

- [ ] **Step 1: Write the failing tests**

Create `test/presentation/pages/backup_readiness_page_test.dart`:

```dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/presentation/pages/backup_readiness.page.dart';
import 'package:immich_mobile/services/backup_readiness.service.dart';
import 'package:mocktail/mocktail.dart';

import '../../widget_tester_extensions.dart';

class MockBackupReadinessService extends Mock implements BackupReadinessService {}

/// Nothing satisfied. Every test here deliberately stays *not ready*: the
/// navigate-on-ready path needs a real router, so it is verified on device
/// (Task 6) rather than here.
const _allBlocked = BackupReadiness({
  BackupRequirement.batteryOptimization: RequirementState.unsatisfied,
  BackupRequirement.backgroundData: RequirementState.unsatisfied,
  BackupRequirement.mediaAccess: RequirementState.unsatisfied,
});

void main() {
  late MockBackupReadinessService service;

  setUp(() {
    service = MockBackupReadinessService();
    when(() => service.check()).thenAnswer((_) async => _allBlocked);
    when(() => service.fixBatteryOptimization()).thenAnswer((_) async {});
    when(() => service.fixBackgroundData()).thenAnswer((_) async {});
    when(() => service.fixMediaAccess(any())).thenAnswer((_) async {});
  });

  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pumpConsumerWidget(
      const BackupReadinessPage(),
      overrides: [backupReadinessServiceProvider.overrideWithValue(service)],
    );
    await tester.pumpAndSettle();
  }

  group('BackupReadinessPage', () {
    testWidgets('renders one row per requirement, each with its why-line', (tester) async {
      await pumpPage(tester);

      expect(find.text('Battery optimisation exemption'), findsOneWidget);
      expect(find.text('Unrestricted background data'), findsOneWidget);
      expect(find.text('Full photo & video access'), findsOneWidget);
      expect(
        find.textContaining('every upload fails with a DNS error'),
        findsOneWidget,
      );
      expect(find.widgetWithText(FilledButton, 'Fix'), findsNWidgets(3));
    });

    testWidgets('shows no Fix button for a requirement that is already satisfied', (tester) async {
      when(() => service.check()).thenAnswer(
        (_) async => const BackupReadiness({
          BackupRequirement.batteryOptimization: RequirementState.satisfied,
          BackupRequirement.backgroundData: RequirementState.unsatisfied,
          BackupRequirement.mediaAccess: RequirementState.unsatisfied,
        }),
      );

      await pumpPage(tester);

      expect(find.widgetWithText(FilledButton, 'Fix'), findsNWidgets(2));
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      expect(find.byIcon(Icons.error_outline), findsNWidgets(2));
    });

    testWidgets('the background-data Fix button dispatches to fixBackgroundData', (tester) async {
      await pumpPage(tester);

      await tester.tap(find.widgetWithText(FilledButton, 'Fix').at(1));
      await tester.pumpAndSettle();

      verify(() => service.fixBackgroundData()).called(1);
      verifyNever(() => service.fixBatteryOptimization());
    });

    testWidgets('the media Fix button passes the row\'s current state through', (tester) async {
      when(() => service.check()).thenAnswer(
        (_) async => const BackupReadiness({
          BackupRequirement.batteryOptimization: RequirementState.unsatisfied,
          BackupRequirement.backgroundData: RequirementState.unsatisfied,
          BackupRequirement.mediaAccess: RequirementState.permanentlyDenied,
        }),
      );

      await pumpPage(tester);

      await tester.tap(find.widgetWithText(FilledButton, 'Fix').at(2));
      await tester.pumpAndSettle();

      verify(() => service.fixMediaAccess(RequirementState.permanentlyDenied)).called(1);
    });

    testWidgets('re-checks on resume, because every Fix leaves for a Settings screen', (tester) async {
      await pumpPage(tester);
      verify(() => service.check()).called(1);

      // Flutter asserts legal lifecycle transitions, so walk the full documented
      // path out and back rather than jumping straight to resumed. Driving it
      // through the binding also proves the page registered its observer.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      verify(() => service.check()).called(1);
    });
  });
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/presentation/pages/backup_readiness_page_test.dart`
Expected: FAIL at compile time — `Error: Couldn't resolve the package 'immich_mobile/presentation/pages/backup_readiness.page.dart'`.

- [ ] **Step 3: Create the page**

Create `lib/presentation/pages/backup_readiness.page.dart`:

```dart
import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/backup_readiness.service.dart';

const Map<BackupRequirement, String> _titles = {
  BackupRequirement.batteryOptimization: 'Battery optimisation exemption',
  BackupRequirement.backgroundData: 'Unrestricted background data',
  BackupRequirement.mediaAccess: 'Full photo & video access',
};

/// One line per row, naming the failure that was actually observed rather than
/// a generic warning — see the spec's problem statement.
const Map<BackupRequirement, String> _whys = {
  BackupRequirement.batteryOptimization:
      'Android will not wake the app to upload while it is optimising battery, so backups quietly stop.',
  BackupRequirement.backgroundData:
      'With background data restricted, Android blocks this app\'s network access whenever it is off '
      'screen — every upload fails with a DNS error.',
  BackupRequirement.mediaAccess:
      '"Select photos" partial access hides new photos from the backup scanner, so they are never uploaded.',
};

@RoutePage()
class BackupReadinessPage extends ConsumerStatefulWidget {
  const BackupReadinessPage({super.key});

  @override
  ConsumerState<BackupReadinessPage> createState() => _BackupReadinessPageState();
}

class _BackupReadinessPageState extends ConsumerState<BackupReadinessPage> with WidgetsBindingObserver {
  BackupReadiness? _readiness;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Load-bearing: every Fix action sends the user out to a system Settings
    // screen. The gate has to notice their return on its own — a user who has
    // just done what they were told and is still staring at a red row will
    // reasonably conclude the app is broken.
    if (state == AppLifecycleState.resumed) {
      unawaited(_refresh());
    }
  }

  Future<void> _refresh() async {
    if (_checking) {
      return;
    }
    _checking = true;
    try {
      final readiness = await ref.read(backupReadinessServiceProvider).check();
      if (!mounted) {
        return;
      }
      setState(() => _readiness = readiness);
      if (readiness.isReady) {
        unawaited(context.router.replaceAll([const TabShellRoute()]));
      }
    } finally {
      _checking = false;
    }
  }

  Future<void> _fix(BackupRequirement requirement) async {
    final service = ref.read(backupReadinessServiceProvider);
    switch (requirement) {
      case BackupRequirement.batteryOptimization:
        await service.fixBatteryOptimization();
      case BackupRequirement.backgroundData:
        await service.fixBackgroundData();
      case BackupRequirement.mediaAccess:
        await service.fixMediaAccess(_readiness?.stateOf(requirement) ?? RequirementState.unsatisfied);
    }
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final readiness = _readiness;
    return Scaffold(
      appBar: AppBar(title: const Text('Before you can back up')),
      body: readiness == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  'Android has to allow this app to work in the background, or photo backup silently '
                  'stops with nothing to show for it. All three of these must be set before the app '
                  'can be used.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 20),
                for (final requirement in BackupRequirement.values)
                  _RequirementTile(
                    title: _titles[requirement]!,
                    why: _whys[requirement]!,
                    state: readiness.stateOf(requirement),
                    onFix: () => unawaited(_fix(requirement)),
                  ),
              ],
            ),
    );
  }
}

class _RequirementTile extends StatelessWidget {
  final String title;
  final String why;
  final RequirementState state;
  final VoidCallback onFix;

  const _RequirementTile({
    required this.title,
    required this.why,
    required this.state,
    required this.onFix,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final satisfied = state == RequirementState.satisfied;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  satisfied ? Icons.check_circle : Icons.error_outline,
                  color: satisfied ? scheme.primary : scheme.error,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(title, style: Theme.of(context).textTheme.titleMedium),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(why, style: Theme.of(context).textTheme.bodySmall),
            if (!satisfied) ...[
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(onPressed: onFix, child: const Text('Fix')),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `flutter test test/presentation/pages/backup_readiness_page_test.dart`
Expected: PASS — all 5 tests.

- [ ] **Step 5: Run static analysis**

Run: `flutter analyze lib/presentation/pages/backup_readiness.page.dart`
Expected: no new issues.

- [ ] **Step 6: Commit**

```bash
git add lib/presentation/pages/backup_readiness.page.dart test/presentation/pages/backup_readiness_page_test.dart
git commit -m "feat: add BackupReadinessPage with resume-driven re-checking"
```

---

### Task 5: `BackupReadinessGuard` and router registration

**Files:**
- Create: `lib/routing/backup_readiness_guard.dart`
- Modify: `lib/routing/router.dart` (imports; `_backupReadinessGuard` field at ~line 103; construction at ~line 116; `BackupReadinessRoute` registration; insert the guard after `_s3ConfigGuard` in every `guards:` list)
- Modify: `lib/routing/router.gr.dart` (regenerated — do not hand-edit)
- Test: `test/routing/backup_readiness_guard_test.dart` (new file, new directory)

**Interfaces:**
- Consumes: `backupReadinessServiceProvider`, `BackupReadiness`, `BackupReadinessService.check()` (Task 2); `BackupReadinessPage` (Task 4); `CurrentPlatform.isAndroid` (`lib/extensions/platform_extensions.dart`).
- Produces: `BackupReadinessGuard(Ref)` — the last piece of the plan; nothing consumes it but the router.

- [ ] **Step 1: Write the failing tests**

Create `test/routing/backup_readiness_guard_test.dart`:

```dart
import 'package:auto_route/auto_route.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/routing/backup_readiness_guard.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/backup_readiness.service.dart';
import 'package:mocktail/mocktail.dart';

class MockBackupReadinessService extends Mock implements BackupReadinessService {}

class MockNavigationResolver extends Mock implements NavigationResolver {}

class MockStackRouter extends Mock implements StackRouter {}

/// Exposes the container's own [Ref] so the guard can be built exactly as
/// `router.dart` builds it (`BackupReadinessGuard(ref)`).
final _refProvider = Provider<Ref>((ref) => ref);

const _ready = BackupReadiness({
  BackupRequirement.batteryOptimization: RequirementState.satisfied,
  BackupRequirement.backgroundData: RequirementState.satisfied,
  BackupRequirement.mediaAccess: RequirementState.satisfied,
});

const _blocked = BackupReadiness({
  BackupRequirement.batteryOptimization: RequirementState.satisfied,
  BackupRequirement.backgroundData: RequirementState.unsatisfied,
  BackupRequirement.mediaAccess: RequirementState.satisfied,
});

void main() {
  late MockBackupReadinessService service;
  late MockNavigationResolver resolver;
  late MockStackRouter router;
  late ProviderContainer container;
  late BackupReadinessGuard sut;

  setUpAll(() {
    registerFallbackValue(const BackupReadinessRoute());
  });

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    service = MockBackupReadinessService();
    resolver = MockNavigationResolver();
    router = MockStackRouter();
    when(() => resolver.next(any())).thenReturn(null);
    when(() => router.push(any())).thenAnswer((_) async => null);
    container = ProviderContainer(
      overrides: [backupReadinessServiceProvider.overrideWithValue(service)],
    );
    sut = BackupReadinessGuard(container.read(_refProvider));
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    container.dispose();
  });

  group('BackupReadinessGuard', () {
    test('lets navigation through when every requirement is satisfied', () async {
      when(() => service.check()).thenAnswer((_) async => _ready);

      sut.onNavigation(resolver, router);
      await pumpEventQueue();

      verify(() => resolver.next(true)).called(1);
      verifyNever(() => router.push(any()));
    });

    test('blocks navigation and pushes the gate page when a requirement is unsatisfied', () async {
      when(() => service.check()).thenAnswer((_) async => _blocked);

      sut.onNavigation(resolver, router);
      await pumpEventQueue();

      verify(() => resolver.next(false)).called(1);
      verify(() => router.push(any())).called(1);
    });

    test('latches once ready, so later navigations make no platform calls at all', () async {
      when(() => service.check()).thenAnswer((_) async => _ready);

      sut.onNavigation(resolver, router);
      await pumpEventQueue();
      sut.onNavigation(resolver, router);
      await pumpEventQueue();
      sut.onNavigation(resolver, router);
      await pumpEventQueue();

      // Without the latch this guard would re-run three Pigeon round trips on
      // every single route push in the app.
      verify(() => service.check()).called(1);
      verify(() => resolver.next(true)).called(3);
    });

    test('does not latch while still blocked', () async {
      when(() => service.check()).thenAnswer((_) async => _blocked);

      sut.onNavigation(resolver, router);
      await pumpEventQueue();
      sut.onNavigation(resolver, router);
      await pumpEventQueue();

      verify(() => service.check()).called(2);
    });

    test('is inert on iOS — resolves true without touching the service', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

      sut.onNavigation(resolver, router);
      await pumpEventQueue();

      verify(() => resolver.next(true)).called(1);
      verifyNever(() => service.check());
    });
  });
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/routing/backup_readiness_guard_test.dart`
Expected: FAIL at compile time — `Error: Couldn't resolve the package 'immich_mobile/routing/backup_readiness_guard.dart'`, and `Undefined name 'BackupReadinessRoute'` because `router.gr.dart` has not been regenerated with the new route yet.

- [ ] **Step 3: Create the guard**

Create `lib/routing/backup_readiness_guard.dart`:

```dart
import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/backup_readiness.service.dart';

/// Blocks the whole app until the OS-level settings background backup depends on
/// are in place. Same shape as [S3ConfigGuard], and registered immediately after
/// it everywhere, so S3 setup still comes first.
///
/// See docs/superpowers/specs/2026-08-28-backup-readiness-gate-design.md.
class BackupReadinessGuard extends AutoRouteGuard {
  final Ref _ref;

  /// Set once a check has come back ready. Without it, this guard would fire
  /// three Pigeon round trips on every route push in the app. Per-process, never
  /// persisted; the gate page's resume-driven re-check covers the fix flow, and
  /// a revocation made after the gate has been passed is caught on the next cold
  /// start.
  bool _satisfied = false;

  BackupReadinessGuard(this._ref);

  @override
  void onNavigation(NavigationResolver resolver, StackRouter router) async {
    // iOS has no equivalent per-app metered-background firewall or Doze
    // allowlist; the platform stubs would answer "satisfied" anyway, so short
    // circuit rather than paying for three channel round trips.
    if (_satisfied || !CurrentPlatform.isAndroid) {
      resolver.next(true);
      return;
    }

    // Unlike S3ConfigGuard's synchronous field read, this has to await platform
    // calls. auto_route holds the transition until resolver.next(...), which is
    // fine here: these are sub-millisecond local system-service reads, not the
    // network round trip AuthGuard deliberately keeps off the transition path.
    final readiness = await _ref.read(backupReadinessServiceProvider).check();
    if (readiness.isReady) {
      _satisfied = true;
      resolver.next(true);
      return;
    }

    resolver.next(false);
    unawaited(router.push(const BackupReadinessRoute()));
  }
}
```

- [ ] **Step 4: Wire the guard and the route into `router.dart`**

In `lib/routing/router.dart`, add two imports. After the existing `import 'package:immich_mobile/presentation/pages/asset_viewer/...';`-adjacent block, insert alphabetically:

```dart
import 'package:immich_mobile/presentation/pages/backup_readiness.page.dart';
```

and next to the existing guard imports (`import 'package:immich_mobile/routing/s3_config_guard.dart';`), insert:

```dart
import 'package:immich_mobile/routing/backup_readiness_guard.dart';
```

Replace (line 103):

```dart
  late final S3ConfigGuard _s3ConfigGuard;
```

with:

```dart
  late final S3ConfigGuard _s3ConfigGuard;
  late final BackupReadinessGuard _backupReadinessGuard;
```

Replace (line 116):

```dart
    _s3ConfigGuard = S3ConfigGuard(ref);
```

with:

```dart
    _s3ConfigGuard = S3ConfigGuard(ref);
    _backupReadinessGuard = BackupReadinessGuard(ref);
```

Replace:

```dart
    AutoRoute(page: S3SetupRoute.page),
```

with:

```dart
    AutoRoute(page: S3SetupRoute.page),
    // No guards: the gate page is where a blocked navigation lands, so guarding
    // it would deadlock.
    AutoRoute(page: BackupReadinessRoute.page),
```

- [ ] **Step 5: Insert the guard after `_s3ConfigGuard` in every guard list**

Two mechanical substitutions cover all 48 guard lists (45 of the form `[_s3ConfigGuard, ...]`, 3 of the form `[_s3ConfigGuard]`), including the three-guard list on `DriftLockedFolderRoute`. Run from the repo root:

```bash
sed -i 's/guards: \[_s3ConfigGuard, /guards: [_s3ConfigGuard, _backupReadinessGuard, /g' lib/routing/router.dart
sed -i 's/guards: \[_s3ConfigGuard\]/guards: [_s3ConfigGuard, _backupReadinessGuard]/g' lib/routing/router.dart
```

Verify — every `_s3ConfigGuard` occurrence inside a `guards:` list must now be followed by `_backupReadinessGuard`, and none may be doubled:

```bash
# 50 = 48 guard lists + the field declaration + the constructor assignment.
grep -o '_backupReadinessGuard' lib/routing/router.dart | wc -l   # expect 50
grep -o '_s3ConfigGuard' lib/routing/router.dart | wc -l          # expect 50 (unchanged)
grep -n 'guards: \[_s3ConfigGuard\]' lib/routing/router.dart      # expect no output
grep -n '_backupReadinessGuard, _backupReadinessGuard' lib/routing/router.dart  # expect no output
```

- [ ] **Step 6: Regenerate the router**

```bash
dart run build_runner build --delete-conflicting-outputs
dart format lib/routing/router.gr.dart
```

(These are exactly the two commands `mise codegen` runs.) Confirm the new route exists:

```bash
grep -n 'class BackupReadinessRoute' lib/routing/router.gr.dart
```

- [ ] **Step 7: Run the tests to verify they pass**

Run: `flutter test test/routing/backup_readiness_guard_test.dart`
Expected: PASS — all 5 tests.

- [ ] **Step 8: Run the full test suite and static analysis**

```bash
flutter test
flutter analyze lib/routing/backup_readiness_guard.dart lib/routing/router.dart
```

Expected: the whole suite passes (the router change touches every guarded route, so a full run is the cheap way to catch a botched substitution); no new analyzer issues.

- [ ] **Step 9: Commit**

```bash
git add lib/routing/backup_readiness_guard.dart lib/routing/router.dart lib/routing/router.gr.dart \
  test/routing/backup_readiness_guard_test.dart
git commit -m "feat: gate the app behind BackupReadinessGuard after S3 config"
```

---

### Task 6: On-device end-to-end verification

The one thing no test in this plan covers: that the gate actually blocks, that each Fix button lands on the right system screen, that the rows flip on resume without a manual tap, and that the app enters `TabShellRoute` by itself once all three are green.

**Files:**
- Modify: `docs/superpowers/plans/2026-08-28-backup-readiness-gate.md` (record the verification outcome)

**Interfaces:**
- Consumes: everything from Tasks 1–5.
- Produces: nothing — this is the last task.

- [ ] **Step 1: Build and install**

```bash
export ADB="C:/Users/bru/AppData/Local/Android/Sdk/platform-tools/adb.exe"
flutter build apk --debug
"$ADB" install -r build/app/outputs/flutter-apk/app-debug.apk
```

The `-r` preserves app data (S3 config + local DB). Do not use a clean reinstall.

- [ ] **Step 2: Confirm the gate is invisible in the good state**

```bash
export ADB="C:/Users/bru/AppData/Local/Android/Sdk/platform-tools/adb.exe"
"$ADB" shell dumpsys netpolicy | grep 'UID=10683'      # expect policy=4 ALLOW_METERED_BACKGROUND
"$ADB" shell dumpsys deviceidle whitelist | grep immich  # expect the debug package present
"$ADB" shell am force-stop app.alextran.immich.debug
"$ADB" shell monkey -p app.alextran.immich.debug -c android.intent.category.LAUNCHER 1
```

Expected: the app goes straight to the timeline. The gate page must not appear at all.

- [ ] **Step 3: Verify the battery-optimization row blocks and its Fix button works**

```bash
export ADB="C:/Users/bru/AppData/Local/Android/Sdk/platform-tools/adb.exe"
"$ADB" shell dumpsys deviceidle whitelist -app.alextran.immich.debug
"$ADB" shell am force-stop app.alextran.immich.debug
"$ADB" shell monkey -p app.alextran.immich.debug -c android.intent.category.LAUNCHER 1
```

Expected: the app stops on "Before you can back up" with the battery row red and the other two green, and **cannot be dismissed** — back gesture, back button, and every other route are unreachable. Tap **Fix** on that row: the one-tap "Allow *Immich* to ignore battery optimisations?" system dialog appears. Allow it. On return, the row flips to green **without any further tap**, and because all three are now satisfied the app enters the timeline on its own.

Confirm the OS agrees:

```bash
"$ADB" shell dumpsys deviceidle whitelist | grep immich   # expect the debug package back on the list
```

- [ ] **Step 4: Verify the background-data row blocks and its Fix button works**

```bash
export ADB="C:/Users/bru/AppData/Local/Android/Sdk/platform-tools/adb.exe"
"$ADB" shell cmd netpolicy remove restrict-background-whitelist 10683
"$ADB" shell cmd netpolicy add restrict-background-blacklist 10683
"$ADB" shell dumpsys netpolicy | grep 'UID=10683'   # expect policy=1 (REJECT_METERED_BACKGROUND)
"$ADB" shell am force-stop app.alextran.immich.debug
"$ADB" shell monkey -p app.alextran.immich.debug -c android.intent.category.LAUNCHER 1
```

Expected: the gate appears with the background-data row red. This is the exact device state that broke backup in the first place, so this step is the one that proves the feature does its job. Tap **Fix**: the per-app "Data usage / Background data" settings screen for this package opens. Turn Background data back on. On return, the row flips to green with no manual tap and the app enters the timeline.

If instead the gate does **not** appear in this state, the detector is wrong — go back to Task 1, Step 13's fallback decision procedure rather than adjusting anything here.

Confirm:

```bash
"$ADB" shell dumpsys netpolicy | grep 'UID=10683'
```

- [ ] **Step 5: Verify the partial-media-access row blocks**

Revoke full media access and grant only partial, then relaunch:

```bash
export ADB="C:/Users/bru/AppData/Local/Android/Sdk/platform-tools/adb.exe"
"$ADB" shell pm revoke app.alextran.immich.debug android.permission.READ_MEDIA_IMAGES
"$ADB" shell pm revoke app.alextran.immich.debug android.permission.READ_MEDIA_VIDEO
"$ADB" shell pm grant app.alextran.immich.debug android.permission.READ_MEDIA_VISUAL_USER_SELECTED
"$ADB" shell am force-stop app.alextran.immich.debug
"$ADB" shell monkey -p app.alextran.immich.debug -c android.intent.category.LAUNCHER 1
```

Expected: the gate appears with the media row red — **this is the case the old `hasPermission` getter would have called satisfied.** Tap **Fix** and grant full access (via the picker's "Allow all", or via the app-settings screen the fix escalates to). On return the row flips to green with no manual tap and the app enters the timeline.

Confirm:

```bash
"$ADB" shell dumpsys package app.alextran.immich.debug | grep -A1 'READ_MEDIA_IMAGES'
```

- [ ] **Step 6: Confirm the fuse logged nothing unexpected**

```bash
export ADB="C:/Users/bru/AppData/Local/Android/Sdk/platform-tools/adb.exe"
"$ADB" exec-out "run-as app.alextran.immich.debug cat /data/data/app.alextran.immich.debug/app_flutter/immich_logs.sqlite" > /tmp/readiness_verify.sqlite
sqlite3 /tmp/readiness_verify.sqlite "SELECT created_at, level, message FROM logger_messages WHERE logger = 'BackupReadinessService' ORDER BY id;"
```

Expected: **no rows at all** across this whole session. Any `... — treating as satisfied` warning means a platform call is throwing on this device and a requirement is being silently waved through; investigate the attached error before calling this done.

- [ ] **Step 7: Restore the device to the good state and verify**

```bash
export ADB="C:/Users/bru/AppData/Local/Android/Sdk/platform-tools/adb.exe"
"$ADB" shell cmd netpolicy set restrict-background false
"$ADB" shell cmd netpolicy remove restrict-background-blacklist 10683
"$ADB" shell cmd netpolicy add restrict-background-whitelist 10683
"$ADB" shell dumpsys deviceidle whitelist +app.alextran.immich.debug

"$ADB" shell dumpsys netpolicy | grep 'UID=10683'         # expect policy=4 ALLOW_METERED_BACKGROUND
"$ADB" shell dumpsys deviceidle whitelist | grep immich     # expect the debug package present
"$ADB" shell am get-standby-bucket app.alextran.immich.debug
```

The standby bucket is informational only — it is explicitly out of scope for this feature, and a value of 40 (`RARE`) here is not a failure of this work.

- [ ] **Step 8: Record the outcome in this plan**

Append to this file, at the end:

```markdown
## Device verification (2026-08-28, Pixel 8, uid 10683)

| Requirement | Gate blocked when revoked | Fix button landed on | Flipped green on resume without a tap |
|---|---|---|---|
| Battery-optimization exemption | | | |
| Unrestricted background data | | | |
| Full media access | | | |

`BackupReadinessService` warnings logged during verification: <none / list them>.
Device restored to `policy=4 ALLOW_METERED_BACKGROUND` + deviceidle allowlist: <yes/no>.
```

Fill in every cell — a placeholder left here is a task failure.

- [ ] **Step 9: Commit**

```bash
git add docs/superpowers/plans/2026-08-28-backup-readiness-gate.md
git commit -m "docs: record on-device verification of the backup readiness gate"
```

---

## Self-Review Notes

- **Spec coverage.** Spec "The three requirements" table → Task 1 (native reads) + Task 2 (detectors) + Task 3 (fix actions). "`REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` is Play-restricted" → Task 1 Step 8, with the removal instructions in the manifest comment. "The `isLimited` caveat" → Task 2 Step 3 (raw repository methods, `GalleryPermissionNotifier` untouched) and Task 2 Step 1's partial-access test. Architecture component 1 (Pigeon) → Task 1. Component 2 (`BackupReadinessService`) → Tasks 2–3. Component 3 (page, resume re-check, auto-navigate) → Task 4. Component 4 (guard, order, Android-only, latch, registration) → Task 5. "Error handling: a thrown platform call counts as SATISFIED" → Task 2 Step 1's three fuse tests and Task 2 Step 4's three try/catch blocks. "The unresolved factual question" + probe design + fallback decision procedure → Task 1 Steps 10–16. Spec "Verification" → Tasks 2–5 unit/widget tests plus Task 6 on device. Every row of the spec's "Files touched" table appears in some task's **Files** block.
- **Placeholder scan.** The only `<fill in>` markers are inside two report templates the executing steps are explicitly required to complete (Task 1 Step 16, Task 6 Step 8), each with a "leaving a placeholder is a task failure" instruction. No TBD/TODO, no "similar to Task N", no described-but-not-shown code.
- **Type consistency.** `BackgroundDataStatus{unrestricted,restricted,unknown}` is declared in Task 1 and consumed under those exact names in Task 2's `_checkBackgroundData()` and its tests. `BackupRequirement`/`RequirementState`/`BackupReadiness.stateOf`/`isReady` are declared in Task 2 and used unchanged in Tasks 3, 4 and 5. `mediaStateOf(PermissionStatus, PermissionStatus)` is introduced in Task 2 Step 4 and reused (not redeclared) by Task 3's `fixMediaAccess`. `fixMediaAccess(RequirementState current)` takes the same single positional argument in Task 3's implementation, Task 3's tests, and Task 4's `_fix()` dispatch. `getMediaPermissionStatus()`/`requestMediaPermission()` return the same `({PermissionStatus photos, PermissionStatus videos})` record in the interface, the implementation, and every stub in Tasks 2–3.
- **Known cross-task ordering hazard.** Task 4 creates a `@RoutePage()` page that nothing imports yet; `BackupReadinessRoute` only exists after Task 5 Step 6 regenerates `router.gr.dart`. Task 4's widget test pumps the page directly and needs no route, and Task 5's guard test needs `BackupReadinessRoute` — which is why its RED step (Task 5 Step 2) is expected to fail on that undefined name as well as on the missing guard file.

---

## Device verification (2026-08-28, Pixel 8 / Android 17 (SDK 37), uid 10683)

| Requirement | Gate blocked when revoked | Fix button landed on | Flipped green on resume without a tap |
|---|---|---|---|
| Battery-optimization exemption | Yes — battery row red, other two green | `com.android.settings/.fuelgauge.RequestIgnoreBatteryOptimizations` (the one-tap dialog, primary branch) | Yes — and the app entered `TabShellRoute` on its own |
| Unrestricted background data | Yes — at `policy=1 REJECT_METERED_BACKGROUND` with global Data Saver **off**, i.e. the exact state that broke backup | `com.android.settings/.datausage.AppDataUsageActivity` (primary branch, not the app-details fallback) | Yes — and the app entered `TabShellRoute` on its own |
| Full media access | Yes — with only `READ_MEDIA_VISUAL_USER_SELECTED` granted, the case `GalleryPermissionNotifier.hasPermission` would have called satisfied | `permissioncontroller/…GrantPermissionsActivity`, launched twice (photos then videos, matching the repository's sequential requests) | Yes — and the app entered `TabShellRoute` on its own |

Gate is not dismissible: a single back press from the gate exits the app to the
launcher rather than popping the gate to reveal the timeline.

In the fully-satisfied state the gate never appears — the app goes straight to
the timeline (verified before and after the whole sequence).

`BackupReadinessService` warnings logged during verification: **none** — zero
rows in the persisted log DB across the session, and zero in logcat over a full
cold start with the buffer cleared beforehand (logcat was checked as well as the
DB because logging that happens before the SQLite backend attaches is
console-only; see the spec's probe-result note).

Device restored to `policy=4 ALLOW_METERED_BACKGROUND` + deviceidle allowlist:
**yes** — plus Data Saver `disabled` and all three media permissions granted.
Standby bucket 5 (`ACTIVE`), which is out of scope for this feature either way.

### Deviations from the plan as written

- All `adb` commands needed `-s 44120DLJH001B1`: an emulator was also attached,
  so the bare `adb` forms in this plan would have failed with "more than one
  device".
- The probe's read-out channel was **logcat**, not the `logger_messages` table
  the plan expected. Anything logged from `SplashScreenPageState.initState` runs
  before the SQLite logger backend is attached, so it never reaches the DB.
- Two defects in this plan's own test code had to be fixed to get the specified
  tests to pass: Task 4's `when(() => service.fixMediaAccess(any()))` needs
  `registerFallbackValue(RequirementState.unsatisfied)` in a `setUpAll` (mocktail
  cannot use `any()` on a non-nullable enum without one), and Task 4's media-row
  tap needs `await tester.ensureVisible(...)` first because the third card sits
  below the fold of the default 800x600 test viewport.
- Task ordering: Tasks 2–5 were implemented and committed before Task 1's
  probe (Steps 12–16), because the device was physically disconnected at that
  point. Task 1's code was already complete and its commit still records the
  measured probe result; state B measured `restricted`, so no fallback branch
  was taken and nothing in Tasks 2–5 depended on the outcome.
- `dart run build_runner build` also rewrote 30 tracked `*.drift.dart` files with
  zero content changes (line endings only); these were reverted rather than
  committed.
