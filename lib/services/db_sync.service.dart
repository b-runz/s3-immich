import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/ml/face_ml_schema.dart';
import 'package:immich_mobile/services/s3/s3_service.dart';

/// What [DbSyncService.pull] actually did, so [DbSyncService.push] can decide
/// whether the local DB is safe to publish over the remote one.
///
/// The distinction exists because a pull can complete successfully without
/// having merged anything, which is exactly how an empty DB once replaced a
/// 7,075-asset remote: the old schema-version gate refused by returning, not
/// throwing, so `push()` could not tell the difference.
enum PullOutcome {
  /// The remote DB was downloaded and merged into the local DB.
  merged,

  /// The remote was not newer than the last local sync, so nothing was
  /// downloaded. The local DB already contains everything the remote had.
  upToDate,

  /// Another pull was already running; this call did nothing and the local
  /// DB's completeness is unknown to this caller.
  alreadyInProgress,

  /// This service has no local Drift DB attached, so there was nothing to merge
  /// into and nothing was inspected. Does not authorise a push — the local DB's
  /// completeness relative to the remote is unknown. Only reachable in tests —
  /// [DbSyncService.register] always supplies a DB.
  noLocalDb,
}

/// The outcome of a [DbSyncService.pull], plus what the remote status file
/// claimed, so a caller can compare without a second network round trip.
class PullResult {
  final PullOutcome outcome;

  /// `assetCount` from `.meta/db-status.json`, or null when the status file was
  /// missing, unparseable, or written by a tool that predates the field.
  final int? remoteAssetCount;

  /// Whether the remote may hold a status file. Distinguishes "the remote has
  /// no status file yet" (a fresh bucket) from "the status file exists but
  /// carries no assetCount" (an older writer).
  ///
  /// False means *proven* absent — a 404 answer, nothing weaker. Every kind of
  /// uncertainty (a fetch that failed, a body that would not parse, a pull that
  /// never looked) must report true, because false is the one value that lets
  /// [DbSyncService.push] bootstrap a bucket from an empty local DB. Deliberately
  /// `required` and not defaulted for the same reason: in a class whose whole
  /// job is failing closed, a defaultable field would default open, and a
  /// future `PullResult(PullOutcome.merged)` would silently reopen the
  /// 2026-08-31 wipe.
  final bool remoteStatusFound;

  const PullResult(
    this.outcome, {
    this.remoteAssetCount,
    required this.remoteStatusFound,
  });

  /// True when this pull established that the local DB holds everything the
  /// remote holds. False when the pull did not run to a conclusion — including
  /// [PullOutcome.noLocalDb], where nothing was downloaded or inspected, so
  /// nothing was proven.
  bool get provesLocalIsCurrent =>
      outcome == PullOutcome.merged || outcome == PullOutcome.upToDate;
}

class DbSyncService {
  final S3Service _s3Service;
  final String _dbPath;
  final DatabaseConnectionUser? _db;

  static const _remoteKey = '.meta/s3immich.db.gz';
  static const _statusKey = '.meta/db-status.json';

  static DbSyncService? instance;

  bool _isPulling = false;
  final Logger _log = Logger('DbSyncService');

  DbSyncService({
    required S3Service s3Service,
    required String dbPath,
    DatabaseConnectionUser? db,
  })  : _s3Service = s3Service,
        _dbPath = dbPath,
        _db = db;

  /// Builds a [DbSyncService] for the calling isolate and publishes it as
  /// [instance].
  ///
  /// Dart statics are per-isolate, so *every* isolate that backs up assets has
  /// to call this: the UI isolate from `main()`, and the Android background
  /// worker from `backgroundSyncNativeEntrypoint()` — which runs in its own
  /// FlutterEngine and therefore never executes `main()`. Skipping it there is
  /// what left `.meta/s3immich.db.gz` five days stale in Aug 2026: originals
  /// and thumbnails uploaded fine (their S3Service comes from the worker's own
  /// ProviderContainer), while `DbSyncService.instance?.push()` short-circuited
  /// on a null instance every single background cycle.
  static DbSyncService register({
    required DatabaseConnectionUser drift,
    required S3Service s3Service,
    required String documentsPath,
  }) {
    final service = DbSyncService(
      s3Service: s3Service,
      dbPath: p.join(documentsPath, 'immich.sqlite'),
      db: drift,
    );
    instance = service;
    return service;
  }

  /// [push]es through [instance], warning when the calling isolate never
  /// registered one instead of silently doing nothing. Call sites should prefer
  /// this over `DbSyncService.instance?.push()`: the silent `?.` is precisely
  /// what made the stale-snapshot bug above invisible in the logs.
  static Future<void> pushFromInstance() async {
    final service = instance;
    if (service == null) {
      Logger('DbSyncService').warning('push skipped — no DbSyncService registered in this isolate');
      return;
    }
    await service.push();
  }

  /// Row count of the local `remote_asset_entity`.
  ///
  /// Null means the count could not be established, from either of two
  /// origins: the `SELECT COUNT(*)` failed (logged, not rethrown) — the only
  /// one reachable in production — or this service has no Drift DB attached,
  /// which `push()` already returns before reaching, since a db-less service
  /// makes `pull()` report `noLocalDb` and that does not prove local is
  /// current. Callers must treat null as "cannot compare", never as zero.
  Future<int?> _localAssetCount() async {
    final db = _db;
    if (db == null) {
      return null;
    }
    try {
      final rows = await db.customSelect('SELECT COUNT(*) AS c FROM remote_asset_entity').get();
      return rows.isEmpty ? 0 : (rows.first.data['c'] as int? ?? 0);
    } catch (e, st) {
      _log.warning('could not count local remote_asset_entity rows', e, st);
      return null;
    }
  }

  /// Folds the write-ahead log into the main DB file, and reports whether that
  /// completed. Must run before [push] uploads, and before it trusts a count.
  ///
  /// The DB is opened `journal_mode = WAL` (db.repository.dart's `beforeOpen`)
  /// while `uploadFileGzipped` streams `File(_dbPath).openRead()` — the main
  /// file alone, never the `-wal` beside it. So every committed row still
  /// sitting in the WAL is absent from the published `db.gz` even though a
  /// count taken through this Drift connection sees it. The rows most likely to
  /// be WAL-resident are the ones a backup cycle just inserted, which is
  /// precisely when push() runs.
  ///
  /// False means the checkpoint was blocked (`busy`, e.g. another connection
  /// holding a read open past `busy_timeout`) or the PRAGMA itself failed. The
  /// uploaded bytes may then hold fewer rows than the DB does, so no asset
  /// count may be published — see push().
  Future<bool> _checkpointWal() async {
    final db = _db;
    if (db == null) {
      return false;
    }
    try {
      final rows = await db.customSelect('PRAGMA wal_checkpoint(TRUNCATE)').get();
      if (rows.isEmpty) {
        _log.warning('PRAGMA wal_checkpoint(TRUNCATE) returned no row; treating it as blocked');
        return false;
      }
      // Columns are (busy, log, checkpointed). busy != 0 means a TRUNCATE
      // checkpoint could not run to completion. A DB not in WAL mode answers
      // busy=0 with -1 page counts, which is a success: there is no WAL to
      // leave behind. Anything unrecognised counts as blocked — this value
      // decides whether a number gets published, so guessing is not allowed.
      final data = rows.first.data;
      final busy = data.containsKey('busy')
          ? data['busy']
          : (data.isEmpty ? null : data.values.first);
      if (busy is! int) {
        _log.warning('PRAGMA wal_checkpoint(TRUNCATE) reported busy=$busy, which is not an int; '
            'treating it as blocked');
        return false;
      }
      if (busy != 0) {
        _log.warning('WAL checkpoint blocked (busy=$busy) — the uploaded db.gz may lag the local DB');
        return false;
      }
      return true;
    } catch (e, st) {
      _log.warning('WAL checkpoint failed', e, st);
      return false;
    }
  }

  /// Clears the stored last-sync time so the next [pull] re-downloads and
  /// re-merges the remote DB instead of short-circuiting on "up to date".
  ///
  /// The recovery half of the shrink guard. S3 is the source of truth and the
  /// merge is additive, so a local DB holding fewer assets than the remote
  /// publishes is the stale side, and one full re-pull should restore
  /// local >= remote. Without this the refusal is permanent: `dbLastSyncTime`
  /// is already at or past the remote's `lastModified`, so every later pull()
  /// reports `upToDate`, nothing is ever re-downloaded, and the device refuses
  /// every push forever — escapable only by hand-editing S3 or re-running the
  /// PC importer.
  Future<void> _clearSyncTimeForRepull() async {
    try {
      await Store.delete(StoreKey.dbLastSyncTime);
    } catch (e, st) {
      _log.warning('could not clear dbLastSyncTime; the next pull() may still short-circuit', e, st);
    }
  }

  Future<void> push() async {
    _log.info('push() started');
    // Pull first so the local DB is a superset of the remote, then refuse to
    // upload if that did not actually happen. The refusal is the point: a pull
    // that throws leaves the local DB an unknown subset, and uploading it
    // anyway is how an empty DB replaced 7,075 assets on 2026-08-31.
    final PullResult pullResult;
    try {
      pullResult = await pull();
    } catch (e, st) {
      _log.severe('push() aborted — pull-before-push failed, refusing to upload', e, st);
      return;
    }
    if (!pullResult.provesLocalIsCurrent) {
      _log.severe('push() aborted — pull-before-push did not complete '
          '(${pullResult.outcome.name}), refusing to upload');
      return;
    }
    // Refuse to publish a DB smaller than what is already on S3. A successful
    // pull-before-push merges every remote row and the merge is additive, so
    // local >= remote is an invariant here; a violation means the merge did not
    // do what it claimed. No percentage threshold — the invariant is exact.
    //
    // Fails closed, matching the pull guard above: the check refuses unless it
    // can prove local >= remote, so a count that could not be established is
    // grounds to refuse rather than to skip the comparison. A null count here
    // can only mean a count query failed — a service with no Drift DB makes
    // pull() report noLocalDb, which the guard above has already returned on.
    //
    // Counted either side of the WAL checkpoint, publishing the smaller of the
    // two, because the number this method publishes has to describe the bytes
    // it uploads and those bytes are the main DB file alone (see
    // _checkpointWal). Counting before the checkpoint means a row committed in
    // that window is folded into the file the upload then reads: under-reported
    // at worst, never over. Counting again after covers the opposite direction,
    // a DELETE in that window, which the checkpoint would otherwise apply to
    // the file after it had been counted. For any single commit landing in the
    // window, min() cannot exceed what the uploaded file holds — and
    // under-reporting is the harmless direction, while an over-report makes a
    // rebuilt device compute local < remote and refuse.
    final countBeforeCheckpoint = await _localAssetCount();
    final checkpointed = await _checkpointWal();
    final countAfterCheckpoint = await _localAssetCount();
    final int? localCount = (countBeforeCheckpoint == null || countAfterCheckpoint == null)
        ? null
        : (countBeforeCheckpoint < countAfterCheckpoint ? countBeforeCheckpoint : countAfterCheckpoint);
    final remoteCount = pullResult.remoteAssetCount;
    if (remoteCount != null) {
      if (localCount == null) {
        // No re-pull forced here, unlike the shortfall below: the count query
        // is what failed, and re-downloading the remote DB on every cycle
        // would not fix that. Bandwidth with no path to recovery.
        _log.severe('push() aborted — could not establish the local asset count to compare '
            'against the remote assetCount $remoteCount; refusing to overwrite $_remoteKey');
        return;
      }
      if (localCount < remoteCount) {
        // S3 is the source of truth, so a local DB below the published count is
        // the stale side. Clear the sync time so the next pull() re-downloads
        // and re-merges instead of reporting upToDate forever.
        await _clearSyncTimeForRepull();
        _log.severe('push() aborted — local remote_asset_entity count $localCount is below '
            'the remote assetCount $remoteCount; refusing to shrink $_remoteKey. '
            'Cleared dbLastSyncTime so the next pull() re-downloads from S3');
        return;
      }
    } else if (pullResult.remoteStatusFound && (localCount == null || localCount == 0)) {
      // No assetCount to compare against (status file written by a tool that
      // predates the field), but a status file exists, so a remote DB probably
      // does too: refuse when the local side is empty or unknown. A bucket with
      // no status file at all is being bootstrapped and has nothing to lose.
      if (localCount == 0) {
        // Same shortfall as above, just without a number: a provably empty
        // local DB against a remote that exists. Same remedy, so force the
        // re-pull. Not done when the count is merely unknown — that is the
        // no-path-to-recovery case above.
        await _clearSyncTimeForRepull();
        _log.severe('push() aborted — the remote status file carries no assetCount and the local '
            'count is 0; refusing to overwrite $_remoteKey. '
            'Cleared dbLastSyncTime so the next pull() re-downloads from S3');
        return;
      }
      _log.severe('push() aborted — the remote status file carries no assetCount and the local '
          'count is unknown; refusing to overwrite $_remoteKey');
      return;
    }
    try {
      await _s3Service.uploadFileGzipped(_remoteKey, _dbPath);
    } catch (e, st) {
      _log.severe('push() failed to upload db.gz', e, st);
      return;
    }
    final now = DateTime.now().toUtc();
    await Store.put(StoreKey.dbLastSyncTime, now.toIso8601String());
    // Write locale-independent status file so pull() on any locale can compare
    // timestamps without relying on the minio Last-Modified DateFormat parser.
    try {
      final ms = now.millisecondsSinceEpoch;
      // assetCount lets another device's push() compare without downloading the
      // DB, so it must describe the db.gz just uploaded — not merely the local
      // DB. Published only when the WAL checkpoint completed; a blocked
      // checkpoint leaves rows in the -wal that the uploaded main file lacks,
      // and there is no number to stand behind.
      //
      // Omitted rather than guessed in that case, and whenever the count is
      // unavailable: readers already treat a missing field as unknown and
      // degrade to refusing an empty push, whereas an over-report makes a
      // rebuilt device compute local < remote and refuse a push it should
      // have made. A wrong number is strictly worse than no number here.
      final publishedCount = checkpointed ? localCount : null;
      if (localCount != null && !checkpointed) {
        _log.warning('publishing $_statusKey without an assetCount — the WAL checkpoint did not '
            'complete, so the uploaded db.gz may hold fewer than $localCount assets');
      }
      final statusJson = utf8.encode(jsonEncode({
        'lastModified': ms,
        if (publishedCount != null) 'assetCount': publishedCount,
      }));
      await _s3Service.putObject(
        _statusKey,
        Uint8List.fromList(statusJson),
        contentType: 'application/json',
      );
    } catch (e, st) {
      _log.warning('push() status file write failed (db.gz itself uploaded OK)', e, st);
    }
    _log.info('push() completed, dbLastSyncTime=$now');
  }

  Future<PullResult> pull() async {
    if (_isPulling) {
      _log.info('pull() skipped — already in progress');
      // Nothing was fetched, so nothing is known about the remote status file.
      // true is the fail-closed reading of "unknown"; push() refuses on the
      // outcome alone anyway, but the field must never lie in the open
      // direction.
      return const PullResult(PullOutcome.alreadyInProgress, remoteStatusFound: true);
    }
    _isPulling = true;
    _log.info('pull() started, configured=${_s3Service.isConfigured}');
    try {
      final lastSyncStr = Store.tryGet(StoreKey.dbLastSyncTime);
      final lastSyncTime = lastSyncStr != null ? DateTime.parse(lastSyncStr) : null;

      DateTime? remoteModified;
      int? remoteAssetCount;
      // Starts at the fail-closed value and is cleared only by a *proven*
      // absence, because false is the value that authorises push() to
      // bootstrap a bucket from an empty local DB. Every other ending —
      // fetched-and-parsed, fetched-but-corrupt, could-not-fetch — leaves it
      // true. See PullResult.remoteStatusFound.
      bool remoteStatusFound = true;
      try {
        final statusBytes = await _s3Service.tryGetObject(_statusKey);
        if (statusBytes == null) {
          // 404/NoSuchKey/NoSuchBucket, told apart from a failed request by
          // tryGetObject: the bucket genuinely has no status file, so there is
          // no remote DB to shrink and nothing for the guard to protect.
          remoteStatusFound = false;
          _log.info('no remote status file at $_statusKey — treating the bucket as fresh');
        } else {
          // Everything below runs with remoteStatusFound left true, so a status
          // file that exists but is corrupt (a truncated write, a partial
          // upload) still shows a remote DB is probably there. push()'s shrink
          // guard must read that as "status present, assetCount unknown" and
          // refuse an empty local DB, not as a fresh bucket with nothing to
          // lose — which would let a corrupt status file reopen the 2026-08-31
          // wipe.
          final statusJson = utf8.decode(statusBytes is Uint8List
              ? statusBytes
              : Uint8List.fromList(statusBytes));
          final decoded = jsonDecode(statusJson) as Map<String, dynamic>;
          final ms = decoded['lastModified'];
          if (ms is int) {
            remoteModified = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
          }
          final count = decoded['assetCount'];
          // num, not int: a writer that JSON-encoded the count as 7075.0 still
          // carries a usable number. A non-numeric value is genuinely
          // malformed, and "unknown" is the right reading of it.
          if (count is num) {
            remoteAssetCount = count.toInt();
          }
          _log.info('remote lastModified=$remoteModified assetCount=$remoteAssetCount '
              'lastSyncTime=$lastSyncTime');
        }
      } catch (e) {
        // A failed request (network blip, 5xx, timeout) or an unparseable body
        // — never a 404, which tryGetObject reports as null above. Nothing was
        // learned about the bucket, so the fail-closed reading stands.
        _log.warning('status fetch failed — assuming a remote status file exists', e);
      }

      if (remoteModified != null &&
          lastSyncTime != null &&
          !remoteModified.isAfter(lastSyncTime)) {
        _log.info('already up-to-date, skipping download');
        // A prior pull()/push() may have advanced dbLastSyncTime even though
        // the face-vector rehydration failed transiently (e.g. a network
        // blip) — retry it independently of the download gate, since it's a
        // cheap, purely-local-DB-driven check with no remote DB involved.
        await _rehydrateMissingFaceVectors();
        return PullResult(
          PullOutcome.upToDate,
          remoteAssetCount: remoteAssetCount,
          remoteStatusFound: remoteStatusFound,
        );
      }

      bool merged = false;
      _log.info('downloading $_remoteKey …');
      if (_db != null) {
        final tempPath = '$_dbPath.remote_tmp';
        await _s3Service.downloadAndDecompress(_remoteKey, tempPath);
        _log.info('download complete, merging …');
        await _mergeRemoteDb(tempPath);
        await File(tempPath).delete();
        _log.info('merge complete');
        merged = true;
      }
      final newSyncTime = remoteModified ?? DateTime.now().toUtc();
      await Store.put(StoreKey.dbLastSyncTime, newSyncTime.toIso8601String());
      return PullResult(
        merged ? PullOutcome.merged : PullOutcome.noLocalDb,
        remoteAssetCount: remoteAssetCount,
        remoteStatusFound: remoteStatusFound,
      );
    } catch (e, st) {
      _log.severe('pull() FAILED', e, st);
      rethrow;
    } finally {
      _isPulling = false;
      _log.info('pull() finished');
    }
  }

  Future<void> _mergeRemoteDb(String remotePath) async {
    final db = _db;
    if (db == null) return;

    // Self-healing: the local `has_embedding` column (and the local
    // `vectors` attachment used below) may not exist yet if this merge runs
    // before AssetFaceMlRepository has been constructed (e.g. main.dart's
    // startup pull() fires before runApp()). ensureColumns is idempotent, so
    // it's safe to call unconditionally on every merge.
    await FaceMlSchema.ensureColumns(db);

    // FK enforcement would cascade-delete asset_face_entity rows when
    // INSERT OR REPLACE on remote_asset_entity replaces a parent row.
    await db.customStatement('PRAGMA foreign_keys = OFF');
    await db.customStatement("ATTACH DATABASE '$remotePath' AS remote");
    try {
      // Both sides write ISO-8601 text for every date column as of this
      // merge's coordinated cutover (PC importer: Task 1 of the
      // scan-tracking-simplification plan) — plain column-to-column copies,
      // no per-column format coercion needed.
      await db.customStatement('''
        INSERT OR REPLACE INTO remote_asset_entity
          (id, name, type, created_at, updated_at, width, height, duration_ms,
           checksum, is_favorite, owner_id, local_date_time, thumb_hash,
           deleted_at, uploaded_at, live_photo_video_id, visibility,
           stack_id, library_id, is_edited, source_device_id)
        SELECT
          id, name, type, created_at, updated_at,
          width, height, duration_ms, checksum, is_favorite, owner_id,
          local_date_time, thumb_hash, deleted_at, uploaded_at,
          live_photo_video_id, visibility, stack_id, library_id, is_edited, source_device_id
        FROM remote.remote_asset_entity
      ''');
      await db.customStatement('''
        INSERT OR REPLACE INTO remote_exif_entity
          (asset_id, city, state, country, date_time_original, description,
           height, width, exposure_time, f_number, file_size, focal_length,
           latitude, longitude, iso, make, model, lens, orientation,
           time_zone, rating, projection_type)
        SELECT
          asset_id, city, state, country, date_time_original,
          description, height, width, exposure_time, f_number, file_size,
          focal_length, latitude, longitude, iso, make, model, lens,
          orientation, time_zone, rating, projection_type
        FROM remote.remote_exif_entity
      ''');
      try {
        await db.customStatement('''
          INSERT OR REPLACE INTO remote_album_entity
            (id, name, description, created_at, updated_at,
             thumbnail_asset_id, is_activity_enabled, "order")
          SELECT
            id, name, description, created_at, updated_at,
            thumbnail_asset_id, is_activity_enabled, "order"
          FROM remote.remote_album_entity
        ''');
        await db.customStatement(
          'INSERT OR IGNORE INTO remote_album_asset_entity SELECT * FROM remote.remote_album_asset_entity',
        );
        await db.customStatement(
          'INSERT OR REPLACE INTO remote_album_user_entity SELECT * FROM remote.remote_album_user_entity',
        );
      } catch (_) {}
      // Restore s3 credentials if the local DB has none (e.g. after a Keystore wipe).
      try {
        await db.customStatement(
          'INSERT OR IGNORE INTO store_entity SELECT * FROM remote.store_entity WHERE id = ${StoreKey.s3ConfigJson.id}',
        );
      } catch (_) {}

      // Merge ML search index — ensure local tables exist first, then sync from remote.
      await db.customStatement('''
        CREATE VIRTUAL TABLE IF NOT EXISTS asset_fts USING fts5(
          asset_id UNINDEXED,
          ocr_text,
          labels,
          tokenize = 'unicode61'
        )
      ''');
      await db.customStatement('''
        CREATE TABLE IF NOT EXISTS asset_label_entity (
          id         INTEGER PRIMARY KEY AUTOINCREMENT,
          asset_id   TEXT NOT NULL,
          label      TEXT NOT NULL,
          source     TEXT NOT NULL,
          confidence REAL NOT NULL,
          bbox_x     REAL,
          bbox_y     REAL,
          bbox_w     REAL,
          bbox_h     REAL
        )
      ''');
      // One-time cleanup: earlier versions of this merge had no uniqueness
      // constraint on asset_label_entity, so every repeat merge (e.g. from an
      // app restart re-syncing an unchanged remote DB) silently duplicated
      // every label row. Dedupe before adding the index — SQLite refuses to
      // create a UNIQUE index over data that already violates it.
      final hasDedupIndex = await db.customSelect(
        "SELECT 1 FROM sqlite_master WHERE type='index' AND name='idx_asset_label_dedup'",
      ).get();
      if (hasDedupIndex.isEmpty) {
        await db.customStatement('''
          DELETE FROM asset_label_entity
          WHERE id NOT IN (
            SELECT MIN(id) FROM asset_label_entity
            GROUP BY asset_id, label, source, confidence
          )
        ''');
        await db.customStatement(
          'CREATE UNIQUE INDEX IF NOT EXISTS idx_asset_label_dedup '
          'ON asset_label_entity(asset_id, label, source, confidence)',
        );
      }
      // FTS: delete+insert so updated OCR/labels replace stale entries.
      try {
        await db.customStatement(
          'DELETE FROM asset_fts WHERE asset_id IN (SELECT asset_id FROM remote.asset_fts)',
        );
        await db.customStatement(
          'INSERT INTO asset_fts(asset_id, ocr_text, labels) '
          'SELECT asset_id, ocr_text, labels FROM remote.asset_fts',
        );
      } catch (_) {}
      try {
        await db.customStatement(
          'INSERT OR IGNORE INTO asset_label_entity'
          '(asset_id, label, source, confidence, bbox_x, bbox_y, bbox_w, bbox_h) '
          'SELECT asset_id, label, source, confidence, bbox_x, bbox_y, bbox_w, bbox_h '
          'FROM remote.asset_label_entity',
        );
      } catch (e, st) {
        _log.warning('label merge block failed', e, st);
      }
      try {
        await db.customStatement('''
          CREATE TABLE IF NOT EXISTS label_embedding_entity (
            label       TEXT PRIMARY KEY,
            embedding   BLOB NOT NULL,
            model       TEXT NOT NULL,
            resolved_at INTEGER NOT NULL
          )
        ''');
        await db.customStatement(
          'INSERT OR IGNORE INTO label_embedding_entity SELECT * FROM remote.label_embedding_entity',
        );
      } catch (e, st) {
        _log.warning('label embedding merge block failed', e, st);
      }
      // Sync face/person data from remote DB so the People tab is populated.
      // person_entity first because asset_face_entity references it.
      try {
        await db.customStatement('''
          INSERT OR REPLACE INTO person_entity
            (id, created_at, updated_at, owner_id, name,
             face_asset_id, is_favorite, is_hidden, color, birth_date)
          SELECT id, created_at, updated_at, owner_id, name,
             face_asset_id, is_favorite, is_hidden, color, birth_date
          FROM remote.person_entity
        ''');
        await db.customStatement('''
          INSERT OR REPLACE INTO asset_face_entity
            (id, asset_id, person_id, image_width, image_height,
             bounding_box_x1, bounding_box_y1, bounding_box_x2, bounding_box_y2,
             source_type, is_visible, deleted_at, has_embedding)
          SELECT f.id, f.asset_id, f.person_id, f.image_width, f.image_height,
             f.bounding_box_x1, f.bounding_box_y1, f.bounding_box_x2, f.bounding_box_y2,
             f.source_type, f.is_visible, f.deleted_at, f.has_embedding
          FROM remote.asset_face_entity f
          WHERE f.asset_id IN (SELECT id FROM remote_asset_entity)
        ''');
      } catch (e, st) {
        _log.warning('face merge block failed', e, st);
      }
      // Presence table: merge asset_scan_entity so "a scan of this kind was
      // attempted" (kind = 'face' | 'ocr' | 'label') propagates even for
      // assets where nothing was found — one shared table replaces the old
      // per-kind asset_face_scan_entity/asset_ocr_scan_entity/
      // asset_label_scan_entity tables.
      try {
        await FaceMlSchema.ensureScanEntity(db);
        await db.customStatement(
          'INSERT OR IGNORE INTO asset_scan_entity SELECT * FROM remote.asset_scan_entity',
        );
      } catch (e, st) {
        _log.warning('scan-presence merge block failed', e, st);
      }
      // Rehydrate face vectors: any face pulled from another device with
      // has_embedding=1 but no local vector yet needs its sidecar fetched.
      await _rehydrateMissingFaceVectors();
    } finally {
      await db.customStatement('DETACH DATABASE remote');
      await db.customStatement('PRAGMA foreign_keys = ON');
    }
  }

  /// Fetches sidecars for any asset with a face row where has_embedding=1
  /// but no matching row in the local-only vectors.face_vectors store.
  ///
  /// This only reads/writes the local DB and the local-only vector store —
  /// it never touches the `remote` attachment — so it's safe and cheap to
  /// call from pull() even when the remote DB download itself is skipped
  /// (e.g. a prior attempt set dbLastSyncTime before every sidecar had been
  /// fetched, because of a transient network failure mid-rehydration).
  Future<void> _rehydrateMissingFaceVectors() async {
    final db = _db;
    if (db == null) return;
    try {
      await FaceMlSchema.ensureVectorsAttached(db);
      final missing = await db.customSelect('''
        SELECT DISTINCT f.asset_id AS asset_id
        FROM asset_face_entity f
        LEFT JOIN vectors.face_vectors v ON v.face_id = f.id
        WHERE f.has_embedding = 1 AND v.face_id IS NULL
      ''').get();
      for (final row in missing) {
        final assetId = row.data['asset_id'] as String;
        try {
          final gzBytes = await _s3Service.getObject('.faces/$assetId.json.gz');
          final jsonBytes = gzip.decode(gzBytes is Uint8List ? gzBytes : Uint8List.fromList(gzBytes));
          final faces = jsonDecode(utf8.decode(jsonBytes)) as List<dynamic>;
          for (final face in faces) {
            final map = face as Map<String, dynamic>;
            final faceId = map['faceId'] as String;
            final values = (map['embedding'] as List<dynamic>).cast<num>();
            final floats = Float32List.fromList(values.map((n) => n.toDouble()).toList());
            await db.customStatement(
              'INSERT OR IGNORE INTO vectors.face_vectors (face_id, embedding) VALUES (?, ?)',
              [faceId, floats.buffer.asUint8List()],
            );
          }
        } catch (e) {
          _log.warning('face sidecar rehydration failed for $assetId', e);
        }
      }
    } catch (e, st) {
      _log.warning('face vector rehydration failed', e, st);
    }
  }
}
