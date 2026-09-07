import 'package:drift/drift.dart';
import 'package:flutter/services.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:logging/logging.dart';

const String _kHashCancelledCode = "HASH_CANCELLED";

/// Retries hashing the photos recorded in `import_failure` — the diagnostic
/// table `AssetWriter.recordImportFailure` writes to when a photo cannot be
/// hashed at discovery time (permission denied, corrupt file, an iCloud
/// placeholder not present locally; see the design spec's Identity section).
///
/// **This class does a structurally different job than it did before the
/// rewrite, not a renamed version of the same job.** `git show
/// 442babfa:lib/domain/services/hash.service.dart` reads its work list from
/// `DriftLocalAlbumRepository.getAssetsToHash(albumId)` /
/// `DriftTrashedLocalAssetRepository.getAssetsToHash(...)` — rows that
/// *already existed* in `local_asset_entity` with a null checksum, written
/// by `LocalSyncService` at discovery time and left for this class to fill
/// in on a later pass (`_localAssetRepository.updateHashes(hashed)`, an
/// `UPDATE ... WHERE id = ?` against an existing row). That "insert now,
/// backfill the hash later" shape cannot survive `gallery_asset.checksum`
/// becoming the primary key: there is no row to backfill, because
/// `LocalSyncService.sync`/`fullSync` now hash inline and never write a row
/// until the hash is known (see that file). So this class no longer has an
/// "unhashed row" worklist to drain at all — its only remaining job is
/// retrying the photos that failed outright, which is a completely
/// different query shape (`import_failure`, keyed by `local_id` with an
/// attempt count) than an unhashed-`gallery_asset`-row scan.
///
/// `import_failure` deliberately has no `AssetQueries` accessor — it is
/// explicitly not part of the asset model (see the design spec) — so this
/// reads and clears it directly off the injected [DatabaseConnectionUser]
/// rather than going through `asset_queries.dart`, which is outside this
/// task's file list.
class HashService {
  final NativeSyncApi _nativeSyncApi;
  final DatabaseConnectionUser _db;
  final AssetWriter _writer;
  final bool Function()? _cancelChecker;
  final _log = Logger('HashService');

  /// A local id with at least this many recorded attempts is left alone —
  /// a permanently corrupt file, or a permission the user will never grant,
  /// should not be retried forever. Mirrors `AssetQueries.scanQueue`'s
  /// `label_failures < 3` cap.
  static const _maxAttempts = 3;

  HashService({required this._nativeSyncApi, required DatabaseConnectionUser drift, bool Function()? cancelChecker})
    : _db = drift,
      _writer = AssetWriter(drift),
      _cancelChecker = cancelChecker;

  bool get isCancelled => _cancelChecker?.call() ?? false;

  Future<void> hashAssets() async {
    _log.info("Starting retry sweep of failed local imports");
    final stopwatch = Stopwatch()..start();
    try {
      final rows = await _db
          .customSelect(
            'SELECT local_id FROM import_failure WHERE attempts < ?',
            variables: [Variable.withInt(_maxAttempts)],
          )
          .get();

      if (rows.isEmpty) {
        _log.fine("No failed local imports to retry");
        return;
      }

      final ids = rows.map((row) => row.read<String>('local_id')).toList();
      if (isCancelled) {
        _log.warning("Hashing cancelled before the retry batch started.");
        return;
      }

      final results = await _nativeSyncApi.hashAssets(ids, allowNetworkAccess: true);
      for (final result in results) {
        if (isCancelled) {
          _log.warning("Hashing cancelled. Stopped processing retry batch.");
          return;
        }

        if (result.hash != null) {
          await _writer.upsertLocal(result.hash!, result.assetId);
          await _db.customStatement('DELETE FROM import_failure WHERE local_id = ?', [result.assetId]);
        } else {
          _log.warning("Retry hash failed for local asset ${result.assetId}: ${result.error ?? "unknown"}");
          await _writer.recordImportFailure(result.assetId, result.error ?? "unknown");
        }
      }
    } on PlatformException catch (e) {
      if (e.code == _kHashCancelledCode) {
        _log.warning("Hashing cancelled by platform");
        return;
      }
    } catch (e, s) {
      _log.severe("Error during hash retry sweep", e, s);
    }

    stopwatch.stop();
    _log.info("Hash retry sweep took - ${stopwatch.elapsedMilliseconds}ms");
  }
}
