import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:minio_new/minio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:immich_mobile/domain/models/events.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/domain/utils/event_stream.dart';
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/services/face_vector_hydration.service.dart';
import 'package:immich_mobile/services/s3/s3_service.dart';

/// Outcome of [GallerySyncService.pull].
enum PullOutcome {
  /// The remote database was downloaded and its rows unioned into the local
  /// one. A checksum the local database already has always wins.
  unioned,

  /// `.meta/s3immich.db.gz` does not exist in the bucket — a fresh install
  /// against an empty bucket, or nothing has ever been uploaded. The local
  /// database is left unchanged.
  noRemote,

  /// The download, or the union that follows it, failed for any other
  /// reason: network error, decompression failure, a corrupt or
  /// schema-mismatched remote file. The local database is left unchanged.
  failed,
}

/// The two facts [GallerySyncService]'s push schedule needs to remember
/// across isolate lifetimes: whether a local mutation is still waiting to be
/// uploaded, and when the last successful `.meta/s3immich.db.gz` upload
/// happened. An abstraction rather than a direct `Store` dependency so the
/// service's tests can run without a `StoreService` (see
/// [InMemoryPushScheduleStore]).
abstract interface class PushScheduleStore {
  bool get dirty;
  int? get lastPushUtcMs;
  Future<void> setDirty(bool value);
  Future<void> setLastPushUtcMs(int value);
}

/// Process-local schedule state. Used by tests, and the default when a
/// [GallerySyncService] is constructed without a store. Not suitable for
/// production: the background isolate that uploads the database is torn
/// down after every cycle, so anything remembered here is lost with it.
class InMemoryPushScheduleStore implements PushScheduleStore {
  @override
  bool dirty = false;
  @override
  int? lastPushUtcMs;

  @override
  Future<void> setDirty(bool value) async => dirty = value;

  @override
  Future<void> setLastPushUtcMs(int value) async => lastPushUtcMs = value;
}

/// The production [PushScheduleStore], backed by `Store`
/// (`StoreKey.dbPushDirty` / `StoreKey.dbLastPushUtcMs`), which both the UI
/// isolate and the background isolate initialise via `Bootstrap.initDomain`.
/// This is what lets a photo uploaded from the foreground be remembered as
/// "database not yet pushed" by the background cycle that runs hours later.
class StorePushScheduleStore implements PushScheduleStore {
  const StorePushScheduleStore();

  @override
  bool get dirty => Store.tryGet(StoreKey.dbPushDirty) ?? false;

  @override
  int? get lastPushUtcMs => Store.tryGet(StoreKey.dbLastPushUtcMs);

  @override
  Future<void> setDirty(bool value) => Store.put(StoreKey.dbPushDirty, value);

  @override
  Future<void> setLastPushUtcMs(int value) => Store.put(StoreKey.dbLastPushUtcMs, value);
}

/// The pull half of sync. See
/// `docs/superpowers/specs/2026-09-03-unified-asset-model-design.md`'s
/// "Sync — S3 is authoritative, the collection only grows" section for the
/// policy this implements.
///
/// `pull()` downloads the bucket's `.meta/s3immich.db.gz`, `ATTACH`es it as
/// `remote`, and runs one `INSERT OR IGNORE INTO <table> SELECT * FROM
/// remote.<table>` per table in [_unionedTables]. `INSERT OR IGNORE` is the
/// entire conflict policy: a row whose checksum (or composite key) already
/// exists locally is skipped, so **local always wins** — no per-column
/// comparison, no timestamps, no schema gate beyond both sides sharing the
/// same column layout.
///
/// `import_failure` is deliberately excluded from [_unionedTables]: it is a
/// local diagnostic table describing this device's own discovery failures,
/// never uploaded, so there is nothing on the remote side to union against.
///
/// No manual FTS rebuild step follows the union. Task 3's triggers
/// (`gallery_fts_ai`/`_ad`/`_au`, from `gallery_fts.dart`) are row-level and
/// fire for every row an `INSERT` statement actually inserts — including a
/// multi-row `INSERT ... SELECT`, and including under `INSERT OR IGNORE` for
/// whichever rows are NOT skipped by the conflict. A row skipped because the
/// checksum already exists fires no trigger (correct: it was already
/// indexed), and a genuinely adopted row fires `gallery_fts_ai` exactly as a
/// plain `INSERT` would — verified directly by
/// `test/services/gallery_sync_pull_test.dart`'s "adopted rows are findable
/// by search" case, which passes with no extra code here.
class GallerySyncService {
  /// The app-wide instance, set once in `main.dart` after construction —
  /// mirrors `S3Service.global`/`ThumbnailCacheService.instance`, the
  /// existing precedent in this codebase for reaching a service from
  /// anywhere without full DI plumbing. Dart statics are per-isolate, so any
  /// isolate that needs to sync (e.g. a background worker) must set this
  /// itself rather than relying on the value `main()` set in the UI isolate.
  static GallerySyncService? instance;

  final DatabaseConnectionUser _db;
  final S3Service _s3;
  final String _localDbPath;
  final String? _tempDbPath;

  /// Constructed from the same [_db] this service already holds — following
  /// `AssetQueries`'s and `AssetWriter`'s own house style of taking a bare
  /// `DatabaseConnectionUser` rather than threading a second constructor
  /// parameter through every existing call site of [GallerySyncService].
  late final AssetQueries _queries = AssetQueries(_db);
  late final AssetWriter _writer = AssetWriter(_db);

  /// The outcome of the most recent [pull] call on this instance, or `null`
  /// if [pull] has never run. [push] refuses to upload unless this is
  /// [PullOutcome.unioned] or [PullOutcome.noRemote] — see [push]'s doc
  /// comment. Set at the end of [pull] regardless of outcome (including
  /// [PullOutcome.failed]), so the gate always reflects the truth.
  PullOutcome? _lastPullOutcome;

  /// Where the dirty flag ([markDirty]) and the last successful push time
  /// live — see [PushScheduleStore]. The dirty flag is cleared on a
  /// successful [push] and left set when an upload throws, so a later
  /// [flush]/[push] retries.
  final PushScheduleStore _schedule;

  /// Injectable clock for [flush]'s due check; production uses the wall clock.
  final DateTime Function() _now;

  /// How often [flush] is allowed to upload the database: every six hours,
  /// i.e. four `.meta/s3immich.db.gz` snapshots a day at most. The hourly
  /// background cycle still runs its photo backup and ML pass every time;
  /// only the ~19 MB database upload is rationed, and only when something
  /// actually changed ([markDirty]).
  static const pushInterval = Duration(hours: 6);

  /// [localDbPath] is the on-disk path of the local database itself — what
  /// [push] gzips and uploads. [tempDbPath] is the file [_s3]'s download is
  /// written to before `ATTACH`. [tempDbPath] is injectable so tests never
  /// touch the platform's real temp directory (`path_provider` requires
  /// plugin bindings tests do not set up); production call sites can omit
  /// it and get a real temp path via `path_provider`. [schedule] defaults to
  /// an [InMemoryPushScheduleStore]; production call sites (`main.dart`, the
  /// background entrypoint) must pass a [StorePushScheduleStore] so the
  /// schedule survives isolate teardown.
  GallerySyncService(
    this._db,
    this._s3, {
    required String localDbPath,
    String? tempDbPath,
    PushScheduleStore? schedule,
    DateTime Function() now = DateTime.now,
  }) : _localDbPath = localDbPath,
       _tempDbPath = tempDbPath,
       _schedule = schedule ?? InMemoryPushScheduleStore(),
       _now = now;

  static const _remoteDbKey = '.meta/s3immich.db.gz';

  /// Where [push] publishes its post-upload status. The browser viewer
  /// (`s3-web-view`) reads this to decide whether to re-download
  /// [_remoteDbKey] — this app only ever writes it, never reads it back.
  static const _statusKey = '.meta/db-status.json';

  /// Order matters: `gallery_label` and `gallery_face` carry a foreign key to
  /// `gallery_asset(checksum)` (`ON DELETE CASCADE`), so their rows must be
  /// inserted only after the asset rows they reference already exist
  /// locally — which the union guarantees by inserting `gallery_asset`
  /// first. Likewise `gallery_album_asset` carries foreign keys to both
  /// `album(album_id)` and `gallery_asset(checksum)`, so it is listed after
  /// both.
  ///
  /// `gallery_asset` is unioned with [_tombstoneFilter]: a row this phone
  /// removed is never re-adopted from a remote snapshot that still lists it
  /// (spec 2026-09-11 §3). The three children — `gallery_label`,
  /// `gallery_face`, `gallery_album_asset` — are unioned with
  /// [_parentFilter] instead: "adopt only a row whose parent already exists
  /// locally". This is deliberately the parent's existence, not a repeated
  /// tombstone check, and the difference matters: `INSERT OR IGNORE`
  /// ignores a PK/UNIQUE conflict but not a foreign-key violation, so a
  /// child row for a checksum this pull is about to skip would fail the
  /// whole pull — parent-exists is what makes that impossible by
  /// construction, honouring a tombstone transitively without naming
  /// `deleted_asset` a second time. It also means a tombstoned checksum
  /// re-discovered locally (a second copy, a re-download — `upsertLocal`
  /// after its own `deleteAsset`) DOES adopt its remote labels, faces, and
  /// album rows on the next pull: the parent row is present again by then,
  /// so nothing blocks the children. `person`, `album`, and
  /// `label_embedding` carry neither a tombstoned checksum nor a foreign key
  /// to one, so they are unioned with no clause at all. `deleted_asset`
  /// itself is deliberately absent from this list — the pull never reads
  /// `remote.deleted_asset`.
  static const String _tombstoneFilter = ' WHERE checksum NOT IN (SELECT checksum FROM main.deleted_asset)';
  static const String _parentFilter = ' WHERE checksum IN (SELECT checksum FROM main.gallery_asset)';

  /// Every clause here is qualified `main.` rather than left bare: while
  /// `remote` is attached, it carries its own `deleted_asset` and
  /// `gallery_asset` tables too, and an unqualified reference would resolve
  /// against whichever database SQLite's search path finds first for that
  /// name — `main.` pins both clauses to the local database's tables, which
  /// is the only side already inserted into at this point in the loop.
  static const _unionedTables = <(String, String)>[
    ('gallery_asset', _tombstoneFilter),
    ('gallery_label', _parentFilter),
    ('gallery_face', _parentFilter),
    ('person', ''),
    ('album', ''),
    ('gallery_album_asset', _parentFilter),
    ('label_embedding', ''),
  ];

  /// How long a `deleted_asset` tombstone is kept beyond the last successful
  /// [push]. See [_pruneTombstones].
  static const tombstoneRetention = Duration(days: 30);

  /// Downloads and unions the remote database into the local one. See the
  /// class doc comment for the union policy.
  ///
  /// Always records its outcome in [_lastPullOutcome] before returning —
  /// including [PullOutcome.failed] — so [push]'s gate always reflects the
  /// truth of the most recent pull, never a stale success from an earlier
  /// cycle.
  Future<PullOutcome> pull() async {
    final outcome = await _pull();
    _lastPullOutcome = outcome;
    return outcome;
  }

  Future<PullOutcome> _pull() async {
    final tempPath = await _resolveTempPath();

    try {
      try {
        await _s3.downloadAndDecompress(_remoteDbKey, tempPath);
      } on MinioS3Error catch (e) {
        return _isNotFound(e) ? PullOutcome.noRemote : PullOutcome.failed;
      } catch (_) {
        return PullOutcome.failed;
      }

      var attached = false;
      try {
        await _db.customStatement('ATTACH DATABASE ? AS remote', [tempPath]);
        attached = true;

        for (final (table, filter) in _unionedTables) {
          await _db.customStatement('INSERT OR IGNORE INTO $table SELECT * FROM remote.$table$filter');
        }
        // Best-effort: housekeeping must never turn an already-committed
        // union into PullOutcome.failed — that would also close push()'s
        // gate, refusing to upload a perfectly good local database over a
        // pruning hiccup.
        try {
          await _pruneTombstones();
        } catch (_) {}

        EventStream.shared.emit(const GalleryDataChangedEvent());
        // The union may have adopted `gallery_face` rows flagged embedded
        // whose vectors live only in `.faces/*.json.gz`. Hydration is a
        // separate, paced sweep — non-blocking, idempotent — so pull()'s
        // contract stays "download, union, return". Not kicked on noRemote
        // (nothing to hydrate) or failed.
        FaceVectorHydrationService.instance?.kick();
        return PullOutcome.unioned;
      } catch (_) {
        return PullOutcome.failed;
      } finally {
        if (attached) {
          await _detachQuietly();
        }
      }
    } finally {
      await _deleteQuietly(tempPath);
    }
  }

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

  /// Whether [pushInterval] has elapsed since the last successful [push]. A
  /// store that has never pushed is due immediately.
  bool get _isPushDue {
    final last = _schedule.lastPushUtcMs;
    if (last == null) {
      return true;
    }
    final lastPush = DateTime.fromMillisecondsSinceEpoch(last, isUtc: true);
    return _now().toUtc().difference(lastPush) >= pushInterval;
  }

  /// The gated, immediate upload. Uploads the local database's own file
  /// (via [S3Service.uploadFileGzipped], which streams and gzips it
  /// directly — no separate compression step here) to [_remoteDbKey].
  ///
  /// **The one guard that survives this design:** refuses to upload unless
  /// the most recent [pull] on this instance returned
  /// [PullOutcome.unioned] or [PullOutcome.noRemote]. A `null`
  /// [_lastPullOutcome] (no [pull] has ever run) is exactly as unsafe as
  /// [PullOutcome.failed] and is refused the same way — fail closed by
  /// default. Without this: fresh install → pull fails → local DB is
  /// empty → one photo → push replaces the whole remote library. That is
  /// the 2026-08-31 incident this guard exists to prevent, and it is a
  /// boolean check, never a row-count comparison.
  ///
  /// A refusal is a normal, expected outcome — not an error — so this
  /// returns silently rather than throwing.
  ///
  /// After the database upload, also publishes [_statusKey] — `{"lastModified":
  /// <epoch ms>}` — so the browser viewer knows a new snapshot exists without
  /// polling the (much larger) database object itself.
  ///
  /// On success, clears the dirty flag set by [markDirty] and records the
  /// push time [flush]'s schedule is measured from. If either the database
  /// upload or the status write throws, the exception propagates and both are
  /// left untouched, so a later [push]/[flush] retries.
  Future<void> push() async {
    final gate = _lastPullOutcome;
    if (gate != PullOutcome.unioned && gate != PullOutcome.noRemote) {
      return;
    }

    await _checkpointQuietly();
    await _s3.uploadFileGzipped(_remoteDbKey, _localDbPath);
    final nowMs = _now().toUtc().millisecondsSinceEpoch;
    await _s3.putObject(
      _statusKey,
      utf8.encode(jsonEncode({'lastModified': nowMs})),
      contentType: 'application/json',
    );
    await _schedule.setDirty(false);
    await _schedule.setLastPushUtcMs(nowMs);
  }

  /// Pulls, then uploads if a mutation happened since the last successful
  /// push *and* that push is at least [pushInterval] ago — this is the
  /// "bundled" cadence: many [markDirty] calls between flushes still produce
  /// one upload, and the hourly background cycle produces at most four
  /// database uploads a day. A mutation that arrives inside the interval is
  /// not lost: the dirty flag stays set in [_schedule] until the next due
  /// flush. [pull] always runs regardless, since it also refreshes the gate
  /// [push] checks.
  Future<void> flush() async {
    await pull();
    if (_schedule.dirty && _isPushDue) {
      await push();
    }
  }

  /// Removes the asset identified by [remoteKey], but only when [statusCode]
  /// is itself proof S3 no longer has the object — see the spec's "Removal
  /// is always justified by S3" section. This is the only path (besides an
  /// in-app delete, which already knows it removed the objects) allowed to
  /// remove a `gallery_asset` row: it is what picks up deletions made
  /// out-of-band in `s3-web-view`.
  ///
  /// **Contract:** only a bare `404` counts as a proven absence. Every
  /// other value — a `403`, a 5xx, or any other int — is a no-op that
  /// returns `false` immediately, no lookup performed. A genuine timeout or
  /// connection error has no HTTP status code at all and must never be
  /// translated into one just to call this method; a caller with no real
  /// status code simply must not call [handleFetchFailure]. That is the
  /// caller's responsibility, not something this method can detect, since a
  /// timeout and an int this method has never seen before are
  /// indistinguishable from in here.
  ///
  /// **Narrowed 2026-09-11: `403` is no longer proof.** A `403` describes
  /// the credentials presenting the request — a rotated key, a
  /// bucket-policy change, a presign clock skew — not the object itself.
  /// Since removal now writes a durable `deleted_asset` tombstone and marks
  /// the database dirty (spec 2026-09-11 §2, §6), treating a `403` as
  /// absence would turn a credentials problem into permanent, propagated
  /// data loss as the user scrolls through the timeline. A caller that
  /// receives a coded `NoSuchKey` maps it to `404` before calling this
  /// method (see [statusCodeForS3FetchFailure]/`statusCodeForThumbnailFetchFailure`
  /// in `remote_image_request.dart`), so that case still reaches here as a
  /// plain `404`.
  ///
  /// Looks the asset up by [remoteKey] via [AssetQueries.byRemoteKey]; an
  /// unknown key is also a no-op (`false`) — nothing to remove. Otherwise
  /// removes the row through [AssetWriter.deleteAsset], which cascades
  /// `gallery_label`/`gallery_face` and the `gallery_fts` entry, and returns
  /// `true`. [AssetWriter.deleteAsset]'s return value (the S3 keys that
  /// would need deleting) is discarded here on purpose: the object is
  /// already gone from the bucket — that is what the 404 proves — so
  /// there is nothing left to delete from S3.
  Future<bool> handleFetchFailure(String remoteKey, int statusCode) async {
    if (statusCode != 404) {
      return false;
    }

    final row = await _queries.byRemoteKey(remoteKey);
    if (row == null) {
      return false;
    }

    await _writer.deleteAsset(row.checksum);
    return true;
  }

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
    // Qualified main. for the same reason as _unionedTables' clauses:
    // `remote` also carries a `deleted_asset` table while attached, and this
    // runs before DETACH.
    await _db.customStatement(
      'DELETE FROM main.deleted_asset WHERE deleted_at_utc_ms < ? AND deleted_at_utc_ms < ?',
      [retentionCutoff, lastPush],
    );
  }

  /// Best-effort: a recently committed row can still sit only in the `-wal`
  /// file under `PRAGMA journal_mode = WAL` (set at open, see
  /// `db.repository.dart`), so [push] must fold it back into the main
  /// database file before uploading that file directly — otherwise the
  /// upload would silently omit it. If the checkpoint reports `busy`
  /// (blocked by a concurrent reader/writer), proceed with the upload
  /// anyway rather than blocking or failing [push] over it: there is no
  /// row-count guard left downstream that would use the checkpoint result,
  /// and refusing to upload over a transient WAL lock would be worse than
  /// uploading a file that is very slightly behind the WAL.
  Future<void> _checkpointQuietly() async {
    try {
      await _db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    } catch (_) {
      // See doc comment: proceed with the upload regardless.
    }
  }

  Future<String> _resolveTempPath() async {
    final injected = _tempDbPath;
    if (injected != null) {
      return injected;
    }
    final dir = await getTemporaryDirectory();
    return p.join(dir.path, 'gallery_sync_remote.db');
  }

  /// Best-effort: any error here would already have surfaced from whichever
  /// statement failed inside the union's try block, so this must never throw
  /// past `pull()` itself.
  Future<void> _detachQuietly() async {
    try {
      await _db.customStatement('DETACH DATABASE remote');
    } catch (_) {
      // Nothing more useful to do — pull() is already reporting failed.
    }
  }

  Future<void> _deleteQuietly(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // A leftover temp file is not worth failing pull() over.
    }
  }

  /// Mirrors `S3Service`'s own (private) `_isNotFound`: a real bucket
  /// answers a missing key with a bare 404 as often as with a coded
  /// `NoSuchKey`/`NoSuchBucket`, and `downloadAndDecompress` — unlike
  /// `tryGetObject` — does not draw this distinction itself, so `pull()`
  /// draws it here.
  static bool _isNotFound(MinioS3Error e) {
    final status = e.response?.statusCode;
    final code = e.error?.code;
    return status == 404 || code == 'NoSuchKey' || code == 'NoSuchBucket';
  }
}
