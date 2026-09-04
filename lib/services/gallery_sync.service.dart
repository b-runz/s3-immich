import 'dart:io';

import 'package:drift/drift.dart';
import 'package:minio_new/minio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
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
  final DatabaseConnectionUser _db;
  final S3Service _s3;
  final String? _tempDbPath;

  /// [tempDbPath] is the file [_s3]'s download is written to before
  /// `ATTACH`. Injectable so tests never touch the platform's real temp
  /// directory (`path_provider` requires plugin bindings tests do not set
  /// up); production call sites can omit it and get a real temp path via
  /// `path_provider`.
  GallerySyncService(this._db, this._s3, {String? tempDbPath}) : _tempDbPath = tempDbPath;

  static const _remoteDbKey = '.meta/s3immich.db.gz';

  /// Order matters: `gallery_label` and `gallery_face` carry a foreign key to
  /// `gallery_asset(checksum)` (`ON DELETE CASCADE`), so their rows must be
  /// inserted only after the asset rows they reference already exist
  /// locally — which the union guarantees by inserting `gallery_asset`
  /// first.
  static const _unionedTables = [
    'gallery_asset',
    'gallery_label',
    'gallery_face',
    'person',
    'album',
    'label_embedding',
  ];

  Future<PullOutcome> pull() async {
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
