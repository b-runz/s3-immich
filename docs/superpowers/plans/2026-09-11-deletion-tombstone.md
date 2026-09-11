# Deletion Tombstones Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make a deleted photo stay deleted: every row removal leaves a `deleted_asset` tombstone the pull union honours, the delete runs device → S3 original → row so nothing is half-deleted, and every local mutation marks the synced DB dirty so the removal reaches `.meta/s3immich.db.gz`.

**Architecture:** One new raw SQLite table created in Drift's `beforeOpen`. `AssetWriter.deleteAsset` is the single choke point that writes the tombstone. `GallerySyncService.pull()` filters the four checksum-keyed union statements through the tombstone table and prunes tombstones older than both 30 days and the last successful push. `AssetHandler` deletes the S3 original before the row and stops swallowing that one error. `ActionService` deletes device copies first and spares any asset whose device copy survived.

**Tech Stack:** Flutter/Dart, Drift over SQLite (raw `customStatement`/`customSelect`, no codegen for the new table), `mocktail`, `flutter_test`.

**Spec:** `docs/superpowers/specs/2026-09-11-deletion-tombstone-design.md`

## Global Constraints

- `schemaVersion` stays `1`. No Drift table class, no `build_runner`, no migration step.
- `deleted_asset` is NOT added to `GallerySyncService._unionedTables` and NOT added to the takeout importer.
- No `CASE WHEN` and no conditionally concatenated SQL (rewrite rule 4). A fixed `WHERE` clause is fine.
- No row-count guards anywhere (rewrite rule 6).
- Only a proven absence removes a row: our own successful S3 delete of the original, or a 404/403. A network error, timeout or 5xx never removes a row.
- `lib/presentation/**` is not touched.
- Run tests with `flutter test <file>` from the worktree root. The first run in a session compiles for 2–4 minutes; pass a tool timeout of 600000 ms.
- Commit messages end with `Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>`.
- The worktree already carries uncommitted edits (the 2026-09-10 local-ids fix) to `lib/services/action.service.dart` and an untracked `test/services/action.service_test.dart`, among others. Task 0 commits them so this plan's commits are separable. Never use bare `git stash`.

---

### Task 0: Commit the pre-existing working-tree changes

**Files:**
- Modify: nothing. Commits what is already modified.

- [ ] **Step 1: Confirm the existing tests still pass before touching anything**

Run: `flutter test test/services/action.service_test.dart test/services/gallery_sync_pull_test.dart test/services/gallery_sync_absence_test.dart test/infrastructure/db/asset_writer_test.dart test/infrastructure/local_server/handlers/asset_handler_test.dart`
Expected: `All tests passed!`

- [ ] **Step 2: Commit everything currently modified or untracked as one WIP commit**

```bash
git add -A
git commit -m "wip: backup-readiness gate, remote-sync failure tracker, local-ids trash fix (pre-tombstone work)

Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"
git status --short
```

Expected: `git status --short` prints nothing.

---

### Task 1: `deleted_asset` table and tombstoning `deleteAsset`

**Files:**
- Modify: `lib/infrastructure/repositories/db.repository.dart:75-85` (the `beforeOpen` callback)
- Modify: `lib/infrastructure/db/asset_writer.dart:366-390` (`deleteAsset`)
- Test: `test/infrastructure/db/asset_writer_test.dart` (`deleteAsset` group, around line 251)

**Interfaces:**
- Produces: table `deleted_asset(checksum TEXT PRIMARY KEY NOT NULL, deleted_at_utc_ms INTEGER NOT NULL)`, present on every opened `Drift` database.
- Produces: `Future<Set<String>> AssetWriter.deleteAsset(String checksum, {DateTime? at})` — same return as today; additionally inserts the tombstone in the same transaction. `at` defaults to now and exists only so tests can pin the timestamp (same pattern as `markScanned`).

- [ ] **Step 1: Write the failing tests**

Add inside the existing `group('deleteAsset', () { ... })` in `test/infrastructure/db/asset_writer_test.dart`:

```dart
    Future<List<QueryRow>> tombstones() => db.customSelect('SELECT checksum, deleted_at_utc_ms FROM deleted_asset').get();

    test('leaves a deleted_asset tombstone carrying the checksum and the deletion time', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c-tomb', remoteKey: 'remote-tomb'));
      final at = DateTime.utc(2026, 9, 11, 12, 0, 0);

      await writer.deleteAsset('c-tomb', at: at);

      final rows = await tombstones();
      expect(rows, hasLength(1));
      expect(rows.single.read<String>('checksum'), 'c-tomb');
      expect(rows.single.read<int>('deleted_at_utc_ms'), at.millisecondsSinceEpoch);
    });

    test('deleting the same checksum twice keeps one tombstone, stamped with the later time', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c-twice', remoteKey: 'remote-twice'));
      await writer.deleteAsset('c-twice', at: DateTime.utc(2026, 9, 1));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c-twice', remoteKey: 'remote-twice'));

      await writer.deleteAsset('c-twice', at: DateTime.utc(2026, 9, 11));

      final rows = await tombstones();
      expect(rows, hasLength(1));
      expect(rows.single.read<int>('deleted_at_utc_ms'), DateTime.utc(2026, 9, 11).millisecondsSinceEpoch);
    });

    test('an unknown checksum writes no tombstone', () async {
      await writer.deleteAsset('does-not-exist');

      expect(await tombstones(), isEmpty);
    });
```

`QueryRow` comes from `package:drift/drift.dart`, already imported in that file.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/infrastructure/db/asset_writer_test.dart --name deleted_asset`
Expected: FAIL. The first two fail on `no such table: deleted_asset` (or on the unknown named parameter `at`); the third fails the same way.

- [ ] **Step 3: Create the table in `beforeOpen`**

In `lib/infrastructure/repositories/db.repository.dart`, replace the `beforeOpen` callback body:

```dart
  @override
  MigrationStrategy get migration => MigrationStrategy(
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      await customStatement('PRAGMA synchronous = NORMAL');
      await customStatement('PRAGMA journal_mode = WAL');
      await customStatement('PRAGMA busy_timeout = 30000'); // 30s
      await customStatement('PRAGMA cache_size = -32000'); // 32MB
      await customStatement('PRAGMA temp_store = MEMORY');
      // Deletion tombstones — see
      // docs/superpowers/specs/2026-09-11-deletion-tombstone-design.md §1.
      // Raw SQL rather than a Drift table on purpose: schemaVersion stays 1,
      // no codegen, and an existing install gets the table on its next open.
      // Not unioned by GallerySyncService.pull() and not built by the
      // takeout importer, exactly like import_failure.
      await customStatement(
        'CREATE TABLE IF NOT EXISTS deleted_asset ('
        'checksum TEXT NOT NULL PRIMARY KEY, '
        'deleted_at_utc_ms INTEGER NOT NULL)',
      );
    },
  );
```

- [ ] **Step 4: Tombstone inside `deleteAsset`**

In `lib/infrastructure/db/asset_writer.dart`, replace the `deleteAsset` method (keep its existing doc comment, then append the new paragraph):

```dart
  /// Reads the four S3 key columns off the row before deleting it — children
  /// cascade via FK and the FTS row goes via the Task 3 trigger — and
  /// returns the non-empty keys the caller must delete from S3. An unknown
  /// checksum returns an empty set rather than throwing.
  ///
  /// Also writes the `deleted_asset` tombstone in the same transaction, so
  /// `GallerySyncService.pull()`'s union cannot re-adopt the row from a
  /// remote snapshot that still lists it (spec 2026-09-11 §2). This is the
  /// single choke point every removal goes through — the in-app delete, the
  /// 404 path, and local sync forgetting a vanished never-backed-up file —
  /// so none of them need to know tombstones exist. [at] defaults to now and
  /// is a parameter only so a test can pin it, mirroring [markScanned].
  Future<Set<String>> deleteAsset(String checksum, {DateTime? at}) async {
    final rows = await _db
        .customSelect(
          'SELECT remote_key, thumb_key, live_photo_key, face_sidecar_key FROM gallery_asset WHERE checksum = ?',
          variables: [Variable.withString(checksum)],
        )
        .get();

    if (rows.isEmpty) {
      return {};
    }

    final row = rows.first;
    final keys = <String>{
      row.read<String>('remote_key'),
      row.read<String>('thumb_key'),
      row.read<String>('live_photo_key'),
      row.read<String>('face_sidecar_key'),
    }..removeWhere((key) => key.isEmpty);

    final deletedAtMs = (at ?? DateTime.now()).toUtc().millisecondsSinceEpoch;
    await _db.transaction(() async {
      await _db.customStatement('DELETE FROM gallery_asset WHERE checksum = ?', [checksum]);
      await _db.customStatement(
        'INSERT OR REPLACE INTO deleted_asset (checksum, deleted_at_utc_ms) VALUES (?, ?)',
        [checksum, deletedAtMs],
      );
    });
    _notifyChanged();

    return keys;
  }
```

- [ ] **Step 5: Run the whole writer test file**

Run: `flutter test test/infrastructure/db/asset_writer_test.dart`
Expected: `All tests passed!` (the three new tests plus all existing ones).

- [ ] **Step 6: Run the other suites that open a `Drift` database, to prove `beforeOpen` broke nothing**

Run: `flutter test test/infrastructure/db test/services/gallery_sync_pull_test.dart test/services/gallery_sync_absence_test.dart test/infrastructure/local_server/handlers`
Expected: `All tests passed!`

- [ ] **Step 7: Commit**

```bash
git add lib/infrastructure/repositories/db.repository.dart lib/infrastructure/db/asset_writer.dart test/infrastructure/db/asset_writer_test.dart
git commit -m "feat(db): deleted_asset tombstone written by every AssetWriter.deleteAsset

Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"
```

---

### Task 2: Pull skips tombstoned rows and prunes old tombstones

**Files:**
- Modify: `lib/services/gallery_sync.service.dart:185-200` (`_unionedTables`) and `:208-250` (`_pull`)
- Test: `test/services/gallery_sync_pull_test.dart`

**Interfaces:**
- Consumes: table `deleted_asset` and `AssetWriter.deleteAsset(checksum, {at})` from Task 1.
- Consumes (already exists): `GallerySyncService(db, s3, {required localDbPath, tempDbPath, PushScheduleStore? schedule, DateTime Function() now})`, `InMemoryPushScheduleStore` with settable `lastPushUtcMs`, `_schedule.lastPushUtcMs`, `_now()`.
- Produces: `static const tombstoneRetention = Duration(days: 30)` on `GallerySyncService`.

- [ ] **Step 1: Write the failing tests**

Append to `test/services/gallery_sync_pull_test.dart`, inside `main()` after the last existing test:

```dart
  group('tombstones', () {
    Future<int> tombstoneCount() async =>
        (await localDb.customSelect('SELECT COUNT(*) AS n FROM deleted_asset').getSingle()).read<int>('n');

    test('a remote row whose checksum is tombstoned locally is not adopted, nor are its children', () async {
      final remotePath = await seedRemote((writer) async {
        await writer.upsertAsset(
          const GalleryAssetDraft(checksum: 'gone', remoteKey: 'remote/gone.jpg', albumIds: ['album-1']),
        );
        await writer.setLabels('gone', const [LabelDraft(text: 'dog', confidence: 0.9)]);
      }, albumIds: ['album-1']);
      // Local has the row, deletes it (tombstone), then pulls the stale snapshot.
      await AssetWriter(localDb).upsertAsset(const GalleryAssetDraft(checksum: 'gone', remoteKey: 'remote/gone.jpg'));
      await AssetWriter(localDb).deleteAsset('gone');
      mockDownloadFrom(remotePath);

      final outcome = await service.pull();

      expect(outcome, PullOutcome.unioned);
      expect(await localRow('gone'), isNull);
      final labels = await localDb.customSelect("SELECT 1 FROM gallery_label WHERE checksum = 'gone'").get();
      expect(labels, isEmpty);
      final members = await localDb.customSelect("SELECT 1 FROM gallery_album_asset WHERE checksum = 'gone'").get();
      expect(members, isEmpty);
    });

    test('a non-tombstoned remote row next to a tombstoned one is still adopted', () async {
      final remotePath = await seedRemote((writer) async {
        await writer.upsertAsset(const GalleryAssetDraft(checksum: 'gone', remoteKey: 'remote/gone.jpg'));
        await writer.upsertAsset(const GalleryAssetDraft(checksum: 'kept', remoteKey: 'remote/kept.jpg'));
      });
      await AssetWriter(localDb).upsertAsset(const GalleryAssetDraft(checksum: 'gone', remoteKey: 'remote/gone.jpg'));
      await AssetWriter(localDb).deleteAsset('gone');
      mockDownloadFrom(remotePath);

      await service.pull();

      expect(await localRow('gone'), isNull);
      expect(await localRow('kept'), isNotNull);
    });

    test('a row that exists locally AND is tombstoned survives the pull untouched', () async {
      // A checksum re-discovered on the device after its own deletion: the
      // tombstone only blocks adoption from remote, it never removes a
      // local row (spec §3).
      final remotePath = await seedRemote((writer) async {
        await writer.upsertAsset(const GalleryAssetDraft(checksum: 'back', remoteKey: 'remote/back.jpg'));
      });
      final writer = AssetWriter(localDb);
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'back', remoteKey: 'remote/back.jpg'));
      await writer.deleteAsset('back');
      await writer.upsertLocal('back', '1000012345');
      mockDownloadFrom(remotePath);

      await service.pull();

      final row = await localRow('back');
      expect(row, isNotNull);
      expect(row!.localId, '1000012345');
    });

    test('prunes a tombstone older than both the retention window and the last push', () async {
      final now = DateTime.utc(2026, 10, 15);
      final schedule = InMemoryPushScheduleStore()..lastPushUtcMs = DateTime.utc(2026, 10, 1).millisecondsSinceEpoch;
      service = GallerySyncService(
        localDb,
        s3,
        localDbPath: p.join(tempDir.path, 'unused_local.db'),
        tempDbPath: tempDbPath,
        schedule: schedule,
        now: () => now,
      );
      final writer = AssetWriter(localDb);
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'old', remoteKey: 'remote/old.jpg'));
      await writer.deleteAsset('old', at: DateTime.utc(2026, 9, 1)); // 44 days ago, before the push
      mockDownloadFrom(await seedRemote((_) async {}));

      await service.pull();

      expect(await tombstoneCount(), 0);
    });

    test('keeps a tombstone older than the retention window when no push has happened since it', () async {
      final now = DateTime.utc(2026, 10, 15);
      final schedule = InMemoryPushScheduleStore()..lastPushUtcMs = DateTime.utc(2026, 8, 1).millisecondsSinceEpoch;
      service = GallerySyncService(
        localDb,
        s3,
        localDbPath: p.join(tempDir.path, 'unused_local.db'),
        tempDbPath: tempDbPath,
        schedule: schedule,
        now: () => now,
      );
      final writer = AssetWriter(localDb);
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'unpushed', remoteKey: 'remote/unpushed.jpg'));
      await writer.deleteAsset('unpushed', at: DateTime.utc(2026, 9, 1)); // 44 days ago, but after the last push
      mockDownloadFrom(await seedRemote((_) async {}));

      await service.pull();

      expect(await tombstoneCount(), 1);
    });

    test('keeps a tombstone younger than the retention window even after a push', () async {
      final now = DateTime.utc(2026, 10, 15);
      final schedule = InMemoryPushScheduleStore()..lastPushUtcMs = DateTime.utc(2026, 10, 14).millisecondsSinceEpoch;
      service = GallerySyncService(
        localDb,
        s3,
        localDbPath: p.join(tempDir.path, 'unused_local.db'),
        tempDbPath: tempDbPath,
        schedule: schedule,
        now: () => now,
      );
      final writer = AssetWriter(localDb);
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'fresh', remoteKey: 'remote/fresh.jpg'));
      await writer.deleteAsset('fresh', at: DateTime.utc(2026, 10, 10)); // 5 days ago
      mockDownloadFrom(await seedRemote((_) async {}));

      await service.pull();

      expect(await tombstoneCount(), 1);
    });

    test('never prunes when no push has ever succeeded', () async {
      final now = DateTime.utc(2026, 10, 15);
      service = GallerySyncService(
        localDb,
        s3,
        localDbPath: p.join(tempDir.path, 'unused_local.db'),
        tempDbPath: tempDbPath,
        schedule: InMemoryPushScheduleStore(),
        now: () => now,
      );
      final writer = AssetWriter(localDb);
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'never', remoteKey: 'remote/never.jpg'));
      await writer.deleteAsset('never', at: DateTime.utc(2026, 1, 1));
      mockDownloadFrom(await seedRemote((_) async {}));

      await service.pull();

      expect(await tombstoneCount(), 1);
    });

    test('once its tombstone is pruned, a row still in the remote snapshot is adopted again', () async {
      final now = DateTime.utc(2026, 10, 15);
      final schedule = InMemoryPushScheduleStore()..lastPushUtcMs = DateTime.utc(2026, 10, 1).millisecondsSinceEpoch;
      service = GallerySyncService(
        localDb,
        s3,
        localDbPath: p.join(tempDir.path, 'unused_local.db'),
        tempDbPath: tempDbPath,
        schedule: schedule,
        now: () => now,
      );
      final writer = AssetWriter(localDb);
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'zombie', remoteKey: 'remote/zombie.jpg'));
      await writer.deleteAsset('zombie', at: DateTime.utc(2026, 9, 1));
      final remotePath = await seedRemote((w) async {
        await w.upsertAsset(const GalleryAssetDraft(checksum: 'zombie', remoteKey: 'remote/zombie.jpg'));
      });
      mockDownloadFrom(remotePath);

      await service.pull(); // prunes the tombstone; the union in this same pull already ran with it present
      expect(await localRow('zombie'), isNull);
      await service.pull(); // second pull: no tombstone, row comes back

      expect(await localRow('zombie'), isNotNull);
    });

    test('a failed union prunes nothing', () async {
      final now = DateTime.utc(2026, 10, 15);
      final schedule = InMemoryPushScheduleStore()..lastPushUtcMs = DateTime.utc(2026, 10, 1).millisecondsSinceEpoch;
      service = GallerySyncService(
        localDb,
        s3,
        localDbPath: p.join(tempDir.path, 'unused_local.db'),
        tempDbPath: tempDbPath,
        schedule: schedule,
        now: () => now,
      );
      final writer = AssetWriter(localDb);
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'old', remoteKey: 'remote/old.jpg'));
      await writer.deleteAsset('old', at: DateTime.utc(2026, 9, 1));
      when(() => s3.downloadAndDecompress(_remoteDbKey, any())).thenAnswer((invocation) async {
        await File(invocation.positionalArguments[1] as String).writeAsString('not a database');
      });

      final outcome = await service.pull();

      expect(outcome, PullOutcome.failed);
      expect(await tombstoneCount(), 1);
    });
  });
```

`LabelDraft` (fields `text`, `confidence`) is the type `AssetWriter.setLabels` takes; it lives in `lib/infrastructure/db/asset_writer.dart`, which the test file already imports.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/services/gallery_sync_pull_test.dart --name tombstones`
Expected: FAIL. The adoption tests fail with the tombstoned row present after the pull; the pruning tests fail with count 1 instead of 0 (or vice versa).

- [ ] **Step 3: Filter the union and prune**

In `lib/services/gallery_sync.service.dart`, replace the `_unionedTables` constant and its doc comment:

```dart
  /// Order matters: `gallery_label` and `gallery_face` carry a foreign key to
  /// `gallery_asset(checksum)` (`ON DELETE CASCADE`), so their rows must be
  /// inserted only after the asset rows they reference already exist
  /// locally — which the union guarantees by inserting `gallery_asset`
  /// first. Likewise `gallery_album_asset` carries foreign keys to both
  /// `album(album_id)` and `gallery_asset(checksum)`, so it is listed after
  /// both.
  ///
  /// Each entry says whether the table carries a `checksum` column. Those
  /// that do are unioned with `WHERE checksum NOT IN (SELECT checksum FROM
  /// deleted_asset)` so a row this phone removed is never re-adopted from a
  /// remote snapshot that still lists it (spec 2026-09-11 §3). The children
  /// need the same clause, not just the parent: `INSERT OR IGNORE` ignores a
  /// PK/UNIQUE conflict but not a foreign-key violation, so a label for a
  /// skipped asset would fail the whole pull. `deleted_asset` itself is
  /// deliberately absent — the pull never reads `remote.deleted_asset`.
  static const _unionedTables = <(String, bool)>[
    ('gallery_asset', true),
    ('gallery_label', true),
    ('gallery_face', true),
    ('person', false),
    ('album', false),
    ('gallery_album_asset', true),
    ('label_embedding', false),
  ];

  /// How long a `deleted_asset` tombstone is kept beyond the last successful
  /// [push]. See [_pruneTombstones].
  static const tombstoneRetention = Duration(days: 30);
```

Then in `_pull`, replace the union loop and add the prune call after the union succeeds:

```dart
        for (final (table, hasChecksum) in _unionedTables) {
          final filter = hasChecksum ? ' WHERE checksum NOT IN (SELECT checksum FROM deleted_asset)' : '';
          await _db.customStatement('INSERT OR IGNORE INTO $table SELECT * FROM remote.$table$filter');
        }
        await _pruneTombstones();

        EventStream.shared.emit(const GalleryDataChangedEvent());
```

And add the method next to `handleFetchFailure`:

```dart
  /// Drops tombstones that can no longer be needed. A tombstone is pruned
  /// only when it is older than BOTH [tombstoneRetention] and the last
  /// successful [push]:
  ///
  /// - older than the last push is the guarantee — that push uploaded the
  ///   local file, which lost the row when the tombstone was written, so no
  ///   pull of the current remote snapshot can bring the row back;
  /// - the 30-day floor covers the one case the push time cannot: an older
  ///   `db.gz` hand-published over the bucket. If that happens after a
  ///   tombstone expired, the row comes back once and the 404 path in
  ///   [handleFetchFailure] removes and re-tombstones it.
  ///
  /// With no successful push on record nothing is pruned. Runs at the end of
  /// a successful union only, so a failed pull changes nothing.
  Future<void> _pruneTombstones() async {
    final lastPush = _schedule.lastPushUtcMs;
    if (lastPush == null) {
      return;
    }
    final retentionCutoff = _now().toUtc().subtract(tombstoneRetention).millisecondsSinceEpoch;
    await _db.customStatement(
      'DELETE FROM deleted_asset WHERE deleted_at_utc_ms < ? AND deleted_at_utc_ms < ?',
      [retentionCutoff, lastPush],
    );
  }
```

The `filter` string is one of two fixed literals chosen by a Dart `bool`, never built from data — this is the "Dart switch is fine, SQL `CASE` is not" reading of rule 4 that the user confirmed.

- [ ] **Step 4: Run the pull test file**

Run: `flutter test test/services/gallery_sync_pull_test.dart`
Expected: `All tests passed!`

- [ ] **Step 5: Run the other sync tests**

Run: `flutter test test/services/gallery_sync_push_test.dart test/services/gallery_sync_absence_test.dart`
Expected: `All tests passed!`

- [ ] **Step 6: Commit**

```bash
git add lib/services/gallery_sync.service.dart test/services/gallery_sync_pull_test.dart
git commit -m "feat(sync): pull skips tombstoned checksums and prunes tombstones older than 30d and the last push

Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"
```

---

### Task 3: Every writer mutation marks the synced DB dirty

**Files:**
- Modify: `lib/services/gallery_sync.service.dart:255-261` (`markDirty`)
- Modify: `lib/infrastructure/db/asset_writer.dart` (imports at top; `_notifyChanged` at the bottom, around line 545)
- Test: `test/services/gallery_sync_push_test.dart`
- Test: `test/infrastructure/db/asset_writer_test.dart`

**Interfaces:**
- Consumes (already exists): `static GallerySyncService? instance` on `GallerySyncService`; `PushScheduleStore` interface with `bool get dirty` and `Future<void> setDirty(bool)`.
- Produces: `GallerySyncService.markDirty()` writes only when `_schedule.dirty` is false.
- Produces: `AssetWriter._notifyChanged()` also calls `GallerySyncService.instance?.markDirty()`.

- [ ] **Step 1: Write the failing sync-service test**

Open `test/services/gallery_sync_push_test.dart`, read its `setUp` to see how `GallerySyncService` is constructed there, then append inside `main()`:

```dart
  group('markDirty', () {
    test('writes the flag once when clean and not again while already dirty', () async {
      final schedule = _CountingScheduleStore();
      final counted = GallerySyncService(
        localDb,
        s3,
        localDbPath: p.join(tempDir.path, 'unused_local.db'),
        tempDbPath: p.join(tempDir.path, 'unused_remote.db'),
        schedule: schedule,
      );

      await counted.markDirty();
      await counted.markDirty();
      await counted.markDirty();

      expect(schedule.dirty, isTrue);
      expect(schedule.setDirtyCalls, 1);
    });
  });
```

and add this class at file bottom (outside `main()`):

```dart
class _CountingScheduleStore implements PushScheduleStore {
  @override
  bool dirty = false;
  @override
  int? lastPushUtcMs;
  int setDirtyCalls = 0;

  @override
  Future<void> setDirty(bool value) async {
    setDirtyCalls++;
    dirty = value;
  }

  @override
  Future<void> setLastPushUtcMs(int value) async => lastPushUtcMs = value;
}
```

Use whatever the file's `setUp` names its `Drift`, `S3Service` mock and temp dir (`localDb`, `s3`, `tempDir` are the names in the sibling pull test; adapt to this file's names).

- [ ] **Step 2: Write the failing writer test**

In `test/infrastructure/db/asset_writer_test.dart` add imports:

```dart
import 'package:mocktail/mocktail.dart';
import 'package:immich_mobile/services/gallery_sync.service.dart';
```

add at file bottom, outside `main()`:

```dart
class MockGallerySyncService extends Mock implements GallerySyncService {}
```

and a new group inside `main()`:

```dart
  group('dirty flag', () {
    late MockGallerySyncService sync;

    setUp(() {
      sync = MockGallerySyncService();
      when(() => sync.markDirty()).thenAnswer((_) async {});
      GallerySyncService.instance = sync;
    });

    tearDown(() {
      GallerySyncService.instance = null;
    });

    test('an upsert marks the synced database dirty', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c-dirty-1', remoteKey: 'remote/d1.jpg'));

      verify(() => sync.markDirty()).called(greaterThanOrEqualTo(1));
    });

    test('a delete marks the synced database dirty', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c-dirty-2', remoteKey: 'remote/d2.jpg'));
      clearInteractions(sync);

      await writer.deleteAsset('c-dirty-2');

      verify(() => sync.markDirty()).called(1);
    });

    test('clearing a local_id marks the synced database dirty', () async {
      await writer.upsertLocal('c-dirty-3', '1000000001');
      clearInteractions(sync);

      await writer.upsertLocal('c-dirty-3', '');

      verify(() => sync.markDirty()).called(1);
    });
  });
```

- [ ] **Step 3: Run both test files to verify the new tests fail**

Run: `flutter test test/services/gallery_sync_push_test.dart --name markDirty`
Expected: FAIL with `setDirtyCalls` 3 instead of 1.

Run: `flutter test test/infrastructure/db/asset_writer_test.dart --name "dirty flag"`
Expected: FAIL with `No matching calls` on `markDirty`.

- [ ] **Step 4: Guard `markDirty`**

In `lib/services/gallery_sync.service.dart` replace `markDirty`:

```dart
  /// Records that a mutation happened locally. Idempotent — repeated calls
  /// before the next successful [push] still produce exactly one upload,
  /// which is the whole point of bundling: see [flush]. Persisted through
  /// [_schedule], so a mutation made in one isolate (a foreground upload, an
  /// ML pass) is still remembered by whichever later background cycle is
  /// the one that becomes due.
  ///
  /// Skips the write when the flag is already set: since 2026-09-11 every
  /// `AssetWriter` mutation calls this (spec §6), and a full local sync
  /// writes thousands of rows — that must cost one `Store.put`, not one per
  /// row.
  Future<void> markDirty() async {
    if (_schedule.dirty) {
      return;
    }
    await _schedule.setDirty(true);
  }
```

- [ ] **Step 5: Mark dirty from the writer**

In `lib/infrastructure/db/asset_writer.dart` add the import (alphabetical among the `immich_mobile` imports):

```dart
import 'package:immich_mobile/services/gallery_sync.service.dart';
```

and replace `_notifyChanged`:

```dart
  /// The one signal every `TimelineFactory` query re-fetches on — see
  /// `GalleryDataChangedEvent`'s doc comment for why this exists at all: none of
  /// this class's writes are visible to a Drift `.watch()` stream on their own.
  ///
  /// Also the one place every local mutation, add or delete, marks the synced
  /// database dirty so it rides the next due `GallerySyncService.flush()`
  /// (spec 2026-09-11 §6; rewrite rule 5). `pull()` does not write through
  /// this class, so a pull that changes nothing does not dirty the database.
  /// `instance` is null in unit tests that do not set it, making this a no-op
  /// there; `markDirty` itself is guarded so this is cheap when already dirty.
  void _notifyChanged() {
    EventStream.shared.emit(const GalleryDataChangedEvent());
    unawaited(GallerySyncService.instance?.markDirty());
  }
```

`unawaited` needs `import 'dart:async';` at the top of the file if not already present.

- [ ] **Step 6: Run both test files**

Run: `flutter test test/services/gallery_sync_push_test.dart test/infrastructure/db/asset_writer_test.dart`
Expected: `All tests passed!`

- [ ] **Step 7: Run every test that uses `AssetWriter` to check nothing else set `GallerySyncService.instance` and now sees unexpected calls**

Run: `flutter test test/infrastructure test/services test/domain`
Expected: `All tests passed!`. If a test fails with `No stub was found` on `markDirty`, that test set `GallerySyncService.instance` to a mock without stubbing `markDirty`; add `when(() => mock.markDirty()).thenAnswer((_) async {});` in that test's `setUp`.

- [ ] **Step 8: Commit**

```bash
git add lib/services/gallery_sync.service.dart lib/infrastructure/db/asset_writer.dart test/services/gallery_sync_push_test.dart test/infrastructure/db/asset_writer_test.dart
git commit -m "feat(sync): every AssetWriter mutation marks the synced db dirty; markDirty writes once

Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"
```

---

### Task 4: Asset handler deletes the S3 original before the row and stops swallowing its error

**Files:**
- Modify: `lib/infrastructure/local_server/handlers/asset_handler.dart:126-137` (`_deleteOne`, `_bulkDelete`) and `:203-220` (`_deleteByRemoteKey`)
- Test: `test/infrastructure/local_server/handlers/asset_handler_test.dart` (`DELETE /assets (bulk)` group)

**Interfaces:**
- Consumes: `AssetWriter.deleteAsset(checksum)` from Task 1 (tombstoning).
- Consumes (already exist): `AssetQueries.byRemoteKey(String) → Future<GalleryAssetEntityData?>` with fields `checksum`, `remoteKey`, `thumbKey`, `livePhotoKey`, `faceSidecarKey`; `S3Service.isConfigured`, `S3Service.deleteObject(String)`.
- Produces: `DELETE /assets` and `DELETE /assets/{id}` answer `500` with body `{"message":"..."}` when the original's S3 delete throws; the row for that id is untouched and no tombstone is written. Ids earlier in the same bulk body that already succeeded stay deleted.

- [ ] **Step 1: Write the failing tests**

Add to the `group('DELETE /assets (bulk)', ...)` in `test/infrastructure/local_server/handlers/asset_handler_test.dart`:

```dart
    Future<bool> rowExists(String checksum) async =>
        (await (db.select(db.galleryAssetEntity)..where((t) => t.checksum.equals(checksum))).getSingleOrNull()) != null;

    Future<bool> tombstoned(String checksum) async {
      final rows = await db
          .customSelect('SELECT 1 FROM deleted_asset WHERE checksum = ?', variables: [Variable.withString(checksum)])
          .get();
      return rows.isNotEmpty;
    }

    test('deletes the S3 original while the row still exists, and the row only afterwards', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c-order', remoteKey: 'remote/order.jpg'));
      late bool rowPresentDuringOriginalDelete;
      when(() => s3.deleteObject('remote/order.jpg')).thenAnswer((_) async {
        rowPresentDuringOriginalDelete = await rowExists('c-order');
      });

      await handler.handle('/assets', 'DELETE', AssetBulkDeleteDto(ids: ['remote/order.jpg']));

      expect(rowPresentDuringOriginalDelete, isTrue, reason: 'the row is the proof-of-ownership; S3 goes first');
      expect(await rowExists('c-order'), isFalse);
      expect(await tombstoned('c-order'), isTrue);
    });

    test('a failing original delete keeps the row, writes no tombstone, and answers 500', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'c-fail', remoteKey: 'remote/fail.jpg', thumbKey: 'thumbs/fail.jpg'),
      );
      when(() => s3.deleteObject('remote/fail.jpg')).thenThrow(StateError('network down'));

      final response = await handler.handle('/assets', 'DELETE', AssetBulkDeleteDto(ids: ['remote/fail.jpg']));

      expect(response.statusCode, 500);
      expect(await rowExists('c-fail'), isTrue);
      expect(await tombstoned('c-fail'), isFalse);
      verifyNever(() => s3.deleteObject('thumbs/fail.jpg'));
    });

    test('a failing thumbnail delete is best-effort: the row still goes and is tombstoned', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'c-thumb', remoteKey: 'remote/thumb.jpg', thumbKey: 'thumbs/thumb.jpg'),
      );
      when(() => s3.deleteObject('thumbs/thumb.jpg')).thenThrow(StateError('flaky'));

      final response = await handler.handle('/assets', 'DELETE', AssetBulkDeleteDto(ids: ['remote/thumb.jpg']));

      expect(response.statusCode, 200);
      expect(await rowExists('c-thumb'), isFalse);
      expect(await tombstoned('c-thumb'), isTrue);
    });

    test('in a bulk body, ids before the failing one stay deleted and ids after it are untouched', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c-a', remoteKey: 'remote/a.jpg'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c-b', remoteKey: 'remote/b.jpg'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c-c', remoteKey: 'remote/c.jpg'));
      when(() => s3.deleteObject('remote/b.jpg')).thenThrow(StateError('network down'));

      final response = await handler.handle(
        '/assets',
        'DELETE',
        AssetBulkDeleteDto(ids: ['remote/a.jpg', 'remote/b.jpg', 'remote/c.jpg']),
      );

      expect(response.statusCode, 500);
      expect(await rowExists('c-a'), isFalse);
      expect(await rowExists('c-b'), isTrue);
      expect(await rowExists('c-c'), isTrue);
      verifyNever(() => s3.deleteObject('remote/c.jpg'));
    });

    test('with S3 unconfigured the row is removed and tombstoned without touching S3', () async {
      when(() => s3.isConfigured).thenReturn(false);
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c-nos3', remoteKey: 'remote/nos3.jpg'));

      final response = await handler.handle('/assets', 'DELETE', AssetBulkDeleteDto(ids: ['remote/nos3.jpg']));

      expect(response.statusCode, 200);
      expect(await rowExists('c-nos3'), isFalse);
      expect(await tombstoned('c-nos3'), isTrue);
      verifyNever(() => s3.deleteObject(any()));
    });
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/infrastructure/local_server/handlers/asset_handler_test.dart --name "DELETE /assets \(bulk\)"`
Expected: FAIL. The order test reports the row absent during the original delete; the failing-original test gets 200 and a removed row; the bulk test gets 200.

- [ ] **Step 3: Reorder the handler**

In `lib/infrastructure/local_server/handlers/asset_handler.dart` replace `_deleteOne`, `_bulkDelete` and `_deleteByRemoteKey`:

```dart
  Future<http.Response> _deleteOne(String id) async {
    try {
      await _deleteByRemoteKey(id);
    } catch (e) {
      return _s3Failure(e);
    }
    return http.Response('{}', 200, headers: _jsonHeaders);
  }

  /// Stops at the first id whose original will not delete from S3 — that
  /// id's row stays, later ids are not attempted, and the caller gets a
  /// `500` so the action reports failure and the user can retry. Ids before
  /// it are already gone from both S3 and the database and stay gone.
  Future<http.Response> _bulkDelete(Object? body) async {
    if (body is openapi.AssetBulkDeleteDto) {
      for (final id in body.ids) {
        try {
          await _deleteByRemoteKey(id);
        } catch (e) {
          return _s3Failure(e);
        }
      }
    }
    return http.Response('{}', 200, headers: _jsonHeaders);
  }

  http.Response _s3Failure(Object error) =>
      http.Response(jsonEncode({'message': 'S3 delete failed: $error'}), 500, headers: _jsonHeaders);

  /// Device copy → S3 original → row, the order spec 2026-09-11 §5 fixes so
  /// nothing is ever half-deleted. This handler owns the last two steps:
  ///
  /// 1. Look the row up by `remote_key`; an unknown key is a no-op.
  /// 2. Delete the S3 original. **Its error propagates** — the row is only
  ///    allowed to go when the bucket is proven to lack the picture, and
  ///    S3 `DELETE` is idempotent so an already-missing original succeeds
  ///    and counts as that proof. A failure leaves the row standing with no
  ///    tombstone; the caller turns it into a 500.
  /// 3. Best-effort delete of the thumbnail, live-photo and face-sidecar
  ///    keys. An orphaned thumbnail is bucket hygiene, not correctness.
  /// 4. `AssetWriter.deleteAsset` — row plus `deleted_asset` tombstone.
  ///    Its returned key set is ignored: the keys were read off the row in
  ///    step 1, before anything was deleted.
  ///
  /// With S3 unconfigured there is no bucket to prove anything against, so
  /// steps 2–3 are skipped and the row goes as before.
  Future<void> _deleteByRemoteKey(String remoteKey) async {
    final row = await _queries.byRemoteKey(remoteKey);
    if (row == null) {
      return;
    }
    if (_s3.isConfigured) {
      await _s3.deleteObject(row.remoteKey);
      for (final key in [row.thumbKey, row.livePhotoKey, row.faceSidecarKey]) {
        if (key.isEmpty) {
          continue;
        }
        await _s3.deleteObject(key).catchError((_) {});
      }
    }
    await _writer.deleteAsset(row.checksum);
  }
```

`jsonEncode` is already imported (`dart:convert`) in this file.

- [ ] **Step 4: Run the handler test file**

Run: `flutter test test/infrastructure/local_server/handlers/asset_handler_test.dart`
Expected: `All tests passed!`. The pre-existing test `removes the row and deletes exactly the non-empty S3 keys` still passes: it verifies the same keys, and order is not asserted there.

- [ ] **Step 5: Commit**

```bash
git add lib/infrastructure/local_server/handlers/asset_handler.dart test/infrastructure/local_server/handlers/asset_handler_test.dart
git commit -m "fix(handler): delete the S3 original before the row; a failed original delete keeps the row and answers 500

Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"
```

---

### Task 5: Action service deletes device copies first and spares assets whose copy survived

**Files:**
- Modify: `lib/services/action.service.dart:112-175` (`trash` doc comment through `deleteLocal`) and `:340-385` (`_deleteLocalAssets`)
- Test: `test/services/action.service_test.dart` (`trash` group)

**Interfaces:**
- Consumes (already exist): `AssetMediaRepository.existingIds(List<String>) → Future<List<String>>`, `AssetMediaRepository.deleteAll(List<String>) → Future<List<String>>` (returns the ids actually removed), `AssetApiRepository.delete(List<String> ids, bool force)`, `AssetQueries.byLocalId(String)`, `AssetQueries.byRemoteKey(String)`, `AssetWriter.deleteAsset`, `AssetWriter.upsertLocal(checksum, localId)`.
- Produces: `deleteRemoteAndLocal`, `trash`, `trashRemoteAndDeleteLocal` run device → remote → row bookkeeping. `deleteLocal` keeps its signature and return (count actually removed from the device).

- [ ] **Step 1: Rewrite the ordering test and add the sparing tests**

In `test/services/action.service_test.dart`, inside `group('trash', ...)`, **replace** the test `removes the remote copies before the device copies` with:

```dart
    test('removes the device copies before the remote copies', () async {
      final order = <String>[];
      when(() => assetApiRepository.delete(any(), any())).thenAnswer((_) async => order.add('remote'));
      when(() => assetMediaRepository.deleteAll(any())).thenAnswer((_) async {
        order.add('local');
        return localIds;
      });

      await sut.trash(remoteIds, localIds);

      expect(order, ['local', 'remote']);
    });
```

**replace** the test `a failed device removal surfaces after the remote delete already happened` with:

```dart
    test('a failed device removal surfaces before any remote delete is attempted', () async {
      when(() => assetMediaRepository.deleteAll(any())).thenThrow(StateError('PERMISSION_DENIED'));

      await expectLater(sut.trash(remoteIds, localIds), throwsStateError);

      verifyNever(() => assetApiRepository.delete(any(), any()));
    });
```

and **add**:

```dart
    test('an asset whose device copy was declined is left out of the remote delete', () async {
      // Rows map remote key <-> local id, which is what the sparing relies on.
      final writer = AssetWriter(db);
      await writer.upsertLocal('sum-a', '1000011156');
      await writer.updateFields('sum-a', {'remote_key': '2026/09/10/PXL_a.jpg'});
      await writer.upsertLocal('sum-b', '1000011157');
      await writer.updateFields('sum-b', {'remote_key': '2026/09/10/PXL_b.jpg'});
      // MediaStore removed only the first; the user declined the second.
      when(() => assetMediaRepository.deleteAll(any())).thenAnswer((_) async => ['1000011156']);

      await sut.trash(remoteIds, localIds);

      verify(() => assetApiRepository.delete(['2026/09/10/PXL_a.jpg'], true)).called(1);
      final b = await db
          .customSelect('SELECT local_id FROM gallery_asset WHERE checksum = ?', variables: [Variable.withString('sum-b')])
          .getSingle();
      expect(b.read<String>('local_id'), '1000011157', reason: 'the declined asset keeps its row intact');
    });

    test('skips the remote call entirely when every device copy was declined', () async {
      final writer = AssetWriter(db);
      await writer.upsertLocal('sum-a', '1000011156');
      await writer.updateFields('sum-a', {'remote_key': '2026/09/10/PXL_a.jpg'});
      await writer.upsertLocal('sum-b', '1000011157');
      await writer.updateFields('sum-b', {'remote_key': '2026/09/10/PXL_b.jpg'});
      when(() => assetMediaRepository.deleteAll(any())).thenAnswer((_) async => const []);

      await sut.trash(remoteIds, localIds);

      verifyNever(() => assetApiRepository.delete(any(), any()));
    });

    test('an id MediaStore no longer knows counts as already gone, not as declined', () async {
      final writer = AssetWriter(db);
      await writer.upsertLocal('sum-a', '1000011156');
      await writer.updateFields('sum-a', {'remote_key': '2026/09/10/PXL_a.jpg'});
      when(() => assetMediaRepository.existingIds(any())).thenAnswer((_) async => const []);

      await sut.trash(['2026/09/10/PXL_a.jpg'], ['1000011156']);

      verifyNever(() => assetMediaRepository.deleteAll(any()));
      verify(() => assetApiRepository.delete(['2026/09/10/PXL_a.jpg'], true)).called(1);
    });

    test('a remote-only asset (no device copy) is deleted remotely as before', () async {
      await sut.trash(['2026/09/10/PXL_a.jpg'], const []);

      verifyNever(() => assetMediaRepository.deleteAll(any()));
      verify(() => assetApiRepository.delete(['2026/09/10/PXL_a.jpg'], true)).called(1);
    });
```

`Variable` comes from `package:drift/drift.dart`, already imported. `AssetWriter.updateFields` is already used by the `deleteLocal` tests in this file.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `flutter test test/services/action.service_test.dart --name trash`
Expected: FAIL. Order test sees `['remote', 'local']`; the declined test sees `delete` called with both ids.

- [ ] **Step 3: Reorder the service**

In `lib/services/action.service.dart` replace the block from the `trash` doc comment through `deleteLocal` (currently lines ~112–174) with:

```dart
  /// This fork has no trashcan (design's Non-Goals: soft delete, trash and
  /// restore do not exist). Under the unified model "trash" and "delete" are
  /// the same hard delete, so this delegates to [deleteRemoteAndLocal]; the
  /// method survives under its old name only because trash-labeled
  /// buttons/bottom sheets in the UI still call it by that name.
  ///
  /// [localIds] must be the device copies of the same assets. There is no
  /// tombstone that local discovery honours, so a device copy left behind
  /// would be re-hashed by the next `LocalSyncService.fullSync()` to the same
  /// checksum and re-uploaded — the device copy has to go with the row.
  Future<void> trash(List<String> remoteIds, List<String> localIds) async {
    await deleteRemoteAndLocal(remoteIds, localIds);
  }

  /// No-op beyond the call itself: there is nothing to restore from without
  /// a trashcan. Still forwarded so the shape matches every other action
  /// here — the local server's trash handler is itself a no-op per the
  /// design's Non-Goals.
  Future<void> restoreTrash(List<String> ids) async {
    await _assetApiRepository.restoreTrash(ids);
  }

  Future<int> emptyTrash(String userId) async {
    return _assetApiRepository.emptyTrash();
  }

  Future<int> restoreAllTrash(String userId) async {
    return _assetApiRepository.restoreAllTrash();
  }

  /// Same hard delete as `trash`/`deleteRemoteAndLocal` — this name exists
  /// only because callers ask for "trash the remote copy and also delete the
  /// local one" as a single action.
  Future<void> trashRemoteAndDeleteLocal(List<String> remoteIds, List<String> localIds) async {
    await deleteRemoteAndLocal(remoteIds, localIds);
  }

  /// Device copy → S3 original → row (spec 2026-09-11 §5), so nothing is ever
  /// half-deleted:
  ///
  /// 1. Remove the device copies ([_removeDeviceCopies]). Until 2026-09-11
  ///    this ran last, so a declined system dialog left a DCIM file behind
  ///    whose row and S3 objects were already gone — and the next full local
  ///    sync re-hashed it and re-uploaded it.
  /// 2. Any asset whose device copy is *still on the phone* (declined, or
  ///    `photo_manager` skipped it) is dropped from the remote delete, so it
  ///    stays completely intact — file, row and S3 objects. Matching goes
  ///    through the row: `AssetQueries.byRemoteKey(id).localId`.
  /// 3. `AssetApiRepository.delete` for what remains. The in-process handler
  ///    deletes the S3 original before the row and fails loudly if it
  ///    cannot; that error propagates here and the action reports failure.
  /// 4. Row bookkeeping for the local ids that are gone from the device
  ///    ([_forgetDeviceCopies]) — a no-op for rows step 3 already removed.
  Future<void> deleteRemoteAndLocal(List<String> remoteIds, List<String> localIds) async {
    final removal = await _removeDeviceCopies(localIds);

    final remaining = <String>[];
    for (final remoteId in remoteIds) {
      if (removal.stillOnDevice.isEmpty) {
        remaining.add(remoteId);
        continue;
      }
      final row = await _queries.byRemoteKey(remoteId);
      if (row != null && removal.stillOnDevice.contains(row.localId)) {
        continue;
      }
      remaining.add(remoteId);
    }

    if (remaining.isNotEmpty) {
      await _assetApiRepository.delete(remaining, true);
    }

    await _forgetDeviceCopies(removal.gone);
  }

  Future<int> deleteLocal(List<String> localIds) async {
    final removal = await _removeDeviceCopies(localIds);
    await _forgetDeviceCopies(removal.gone);
    return removal.deleted.length;
  }
```

Then replace `_deleteLocalAssets` (and its doc comment, currently lines ~340–385) with:

```dart
  /// Step 1 of a delete: the device copies. Ids MediaStore no longer knows
  /// are not sent to photo_manager (one unknown id fails its whole batch —
  /// see `AssetMediaRepository.existingIds`) and count as already gone.
  /// `deleteAll` returns the ids it actually removed; anything it was asked
  /// for and did not remove — a declined system dialog when the app lacks
  /// `MANAGE_MEDIA`, or a `photo_manager` skip — is `stillOnDevice`.
  Future<_DeviceRemoval> _removeDeviceCopies(List<String> localIds) async {
    final present = await _assetMediaRepository.existingIds(localIds);
    final alreadyGone = localIds.where((id) => !present.contains(id)).toList(growable: false);
    final deleted = present.isEmpty ? const <String>[] : await _assetMediaRepository.deleteAll(present);
    final stillOnDevice = present.where((id) => !deleted.contains(id)).toSet();
    return _DeviceRemoval(deleted: deleted, alreadyGone: alreadyGone, stillOnDevice: stillOnDevice);
  }

  /// Row bookkeeping for local ids whose file is no longer on the device. No
  /// trashcan and no separate local-asset table under the unified schema: a
  /// never-backed-up row (`remote_key` empty) has no reason to keep its row
  /// and is removed (tombstoned by `AssetWriter.deleteAsset`); a backed-up
  /// one just loses its `local_id` — the same "leave every other column
  /// alone" guarantee `upsertLocal` gives a restore from a fresh install. A
  /// row the remote delete already removed is simply not found and skipped.
  Future<void> _forgetDeviceCopies(Iterable<String> goneLocalIds) async {
    for (final localId in goneLocalIds) {
      final row = await _queries.byLocalId(localId);
      if (row == null) {
        continue;
      }
      if (row.remoteKey.isEmpty) {
        await _writer.deleteAsset(row.checksum);
      } else {
        await _writer.upsertLocal(row.checksum, '');
      }
    }
  }
}

/// Outcome of [ActionService._removeDeviceCopies]. `gone` is every requested
/// id whose file is no longer on the device, whether this call removed it or
/// it had already left.
class _DeviceRemoval {
  final List<String> deleted;
  final List<String> alreadyGone;
  final Set<String> stillOnDevice;

  const _DeviceRemoval({required this.deleted, required this.alreadyGone, required this.stillOnDevice});

  Iterable<String> get gone => [...deleted, ...alreadyGone];
}
```

Note the closing `}` of `ActionService` now sits before `_DeviceRemoval`; make sure the old `_deleteLocalAssets` and the old class-closing brace are removed so the file has exactly one class-closing brace for `ActionService`. `moveToLockFolder` (around line 100) calls `_deleteLocalAssets(localIds)`; change that call to:

```dart
    if (localIds.isNotEmpty) {
      await deleteLocal(localIds);
    }
```

- [ ] **Step 4: Run the action service test file**

Run: `flutter test test/services/action.service_test.dart`
Expected: `All tests passed!`, including the untouched `deleteLocal` group.

- [ ] **Step 5: Analyze**

Run: `flutter analyze lib/services/action.service.dart`
Expected: `No issues found!`

- [ ] **Step 6: Commit**

```bash
git add lib/services/action.service.dart test/services/action.service_test.dart
git commit -m "fix(delete): remove device copies first; spare assets whose device copy was declined

Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"
```

---

### Task 6: Full regression run and spec status

**Files:**
- Modify: `docs/superpowers/specs/2026-09-11-deletion-tombstone-design.md:4` (status line)

- [ ] **Step 1: Run the whole test suite**

Run: `flutter test`
Expected: `All tests passed!`. If a test unrelated to this plan fails, check `git stash list` is untouched and compare against the Task 0 commit with `git diff <task0-sha> -- <failing test path>`; fix only what this plan broke.

- [ ] **Step 2: Analyze the touched files**

Run: `flutter analyze lib/infrastructure/repositories/db.repository.dart lib/infrastructure/db/asset_writer.dart lib/services/gallery_sync.service.dart lib/infrastructure/local_server/handlers/asset_handler.dart lib/services/action.service.dart`
Expected: `No issues found!`

- [ ] **Step 3: Mark the spec implemented**

Change line 4 of `docs/superpowers/specs/2026-09-11-deletion-tombstone-design.md` from
`**Status:** approved design, not yet implemented` to
`**Status:** implemented 2026-09-11 (plan: docs/superpowers/plans/2026-09-11-deletion-tombstone.md)`.

- [ ] **Step 4: Commit**

```bash
git add docs/superpowers/specs/2026-09-11-deletion-tombstone-design.md
git commit -m "docs(spec): deletion tombstones — implemented

Co-Authored-By: Claude Fable 5.1 <noreply@anthropic.com>"
```

---

## Self-review against the spec

| Spec section | Task |
|---|---|
| §1 tombstone table, beforeOpen, not unioned, not in importer | Task 1 (table); Task 2 keeps it out of `_unionedTables` |
| §2 every `deleteAsset` tombstones, single choke point | Task 1 |
| §3 union filtered on parent + three checksum children | Task 2 |
| §4 prune older than 30 days AND last push; nothing without a push; only after a successful union | Task 2 |
| §5 action service device-first, sparing declined; handler original-first, error propagates, best-effort others, unconfigured S3 | Task 5 (service), Task 4 (handler) |
| §6 writer marks dirty, guarded `markDirty` | Task 3 |
| Failure matrix rows | covered by tests in Tasks 2, 4, 5 |
| Open point: commit pre-existing work first | Task 0 |

Type consistency: `deleteAsset(String, {DateTime? at})` (Task 1) is what Tasks 2, 4, 5 call; `_DeviceRemoval.gone`/`stillOnDevice`/`deleted` (Task 5) are used only inside Task 5; `tombstoneRetention` and `_pruneTombstones` (Task 2) are internal to the sync service; `_CountingScheduleStore` implements all four members of `PushScheduleStore`.
