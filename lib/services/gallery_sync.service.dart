import 'dart:io';

import 'package:drift/drift.dart';
import 'package:minio_new/minio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:immich_mobile/domain/models/events.model.dart';
import 'package:immich_mobile/domain/utils/event_stream.dart';
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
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

  /// Set by [markDirty], cleared on a successful [push]. Left set when an
  /// upload throws, so a later [flush]/[push] retries.
  bool _dirty = false;

  /// [localDbPath] is the on-disk path of the local database itself — what
  /// [push] gzips and uploads. [tempDbPath] is the file [_s3]'s download is
  /// written to before `ATTACH`. [tempDbPath] is injectable so tests never
  /// touch the platform's real temp directory (`path_provider` requires
  /// plugin bindings tests do not set up); production call sites can omit
  /// it and get a real temp path via `path_provider`.
  GallerySyncService(this._db, this._s3, {required String localDbPath, String? tempDbPath})
    : _localDbPath = localDbPath,
      _tempDbPath = tempDbPath;

  static const _remoteDbKey = '.meta/s3immich.db.gz';

  /// Order matters: `gallery_label` and `gallery_face` carry a foreign key to
  /// `gallery_asset(checksum)` (`ON DELETE CASCADE`), so their rows must be
  /// inserted only after the asset rows they reference already exist
  /// locally — which the union guarantees by inserting `gallery_asset`
  /// first. Likewise `gallery_album_asset` carries foreign keys to both
  /// `album(album_id)` and `gallery_asset(checksum)`, so it is listed after
  /// both.
  static const _unionedTables = [
    'gallery_asset',
    'gallery_label',
    'gallery_face',
    'person',
    'album',
    'gallery_album_asset',
    'label_embedding',
  ];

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

        for (final table in _unionedTables) {
          await _db.customStatement('INSERT OR IGNORE INTO $table SELECT * FROM remote.$table');
        }

        EventStream.shared.emit(const GalleryDataChangedEvent());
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
  /// which is the whole point of bundling: see [flush].
  void markDirty() {
    _dirty = true;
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
  /// On success, clears the dirty flag set by [markDirty]. If the upload
  /// itself throws, the exception propagates and the dirty flag is left
  /// set, so a later [push]/[flush] retries.
  Future<void> push() async {
    final gate = _lastPullOutcome;
    if (gate != PullOutcome.unioned && gate != PullOutcome.noRemote) {
      return;
    }

    await _checkpointQuietly();
    await _s3.uploadFileGzipped(_remoteDbKey, _localDbPath);
    _dirty = false;
  }

  /// Pulls, then uploads if a mutation happened since the last successful
  /// push — this is the "bundled" cadence: many [markDirty] calls between
  /// flushes still produce one upload. [pull] always runs regardless of
  /// dirty state, since it also refreshes the gate [push] checks.
  Future<void> flush() async {
    await pull();
    if (_dirty) {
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
  /// **Contract:** only `404` and `403` count as a proven absence. Every
  /// other value — a 5xx, or any other int — is a no-op that returns
  /// `false` immediately, no lookup performed. A genuine timeout or
  /// connection error has no HTTP status code at all and must never be
  /// translated into one just to call this method; a caller with no real
  /// status code simply must not call [handleFetchFailure]. That is the
  /// caller's responsibility, not something this method can detect, since a
  /// timeout and an int this method has never seen before are
  /// indistinguishable from in here.
  ///
  /// Looks the asset up by [remoteKey] via [AssetQueries.byRemoteKey]; an
  /// unknown key is also a no-op (`false`) — nothing to remove. Otherwise
  /// removes the row through [AssetWriter.deleteAsset], which cascades
  /// `gallery_label`/`gallery_face` and the `gallery_fts` entry, and returns
  /// `true`. [AssetWriter.deleteAsset]'s return value (the S3 keys that
  /// would need deleting) is discarded here on purpose: the object is
  /// already gone from the bucket — that is what the 404/403 proves — so
  /// there is nothing left to delete from S3.
  Future<bool> handleFetchFailure(String remoteKey, int statusCode) async {
    if (statusCode != 404 && statusCode != 403) {
      return false;
    }

    final row = await _queries.byRemoteKey(remoteKey);
    if (row == null) {
      return false;
    }

    await _writer.deleteAsset(row.checksum);
    return true;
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
