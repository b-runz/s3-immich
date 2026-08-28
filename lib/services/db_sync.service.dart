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

class DbSyncService {
  final S3Service _s3Service;
  final String _dbPath;
  final DatabaseConnectionUser? _db;

  static const _remoteKey = '.meta/s3immich.db.gz';
  static const _statusKey = '.meta/db-status.json';

  /// Minimum PRAGMA user_version a remote DB (built by the PC importer's
  /// db_builder.py / DbBuilder.set_schema_version) must report for this app
  /// version to merge it. Bumped 29 -> 30 for the scan-tracking-
  /// simplification redesign: a breaking, coordinated format change (dates
  /// epoch-ms -> ISO-8601; presence tracking's three per-kind tables -> one
  /// asset_scan_entity table). Without this gate, an old-format remote DB
  /// would merge its epoch-ms dates straight into this app's ISO-8601 TEXT
  /// columns (SQLite's TEXT affinity accepts this silently) and only fail
  /// later, confusingly, wherever that value is DateTime.parse()'d.
  static const int _minRemoteSchemaVersion = 30;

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

  Future<void> push() async {
    _log.info('push() started');
    // Always merge remote rows first so we never overwrite S3 with a subset.
    try {
      await pull();
    } catch (e, st) {
      _log.warning('pull-before-push failed', e, st);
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
      final statusJson = utf8.encode('{"lastModified":$ms}');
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

  Future<void> pull() async {
    if (_isPulling) {
      _log.info('pull() skipped — already in progress');
      return;
    }
    _isPulling = true;
    _log.info('pull() started, configured=${_s3Service.isConfigured}');
    try {
      final lastSyncStr = Store.tryGet(StoreKey.dbLastSyncTime);
      final lastSyncTime = lastSyncStr != null ? DateTime.parse(lastSyncStr) : null;

      DateTime? remoteModified;
      try {
        final statusBytes = await _s3Service.getObject(_statusKey);
        final statusJson = utf8.decode(statusBytes is Uint8List
            ? statusBytes
            : Uint8List.fromList(statusBytes));
        final decoded = jsonDecode(statusJson) as Map<String, dynamic>;
        final ms = decoded['lastModified'];
        if (ms is int) {
          remoteModified = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
        }
        _log.info('remote lastModified=$remoteModified lastSyncTime=$lastSyncTime');
      } catch (e) {
        _log.warning('status fetch failed', e);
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
        return;
      }

      _log.info('downloading $_remoteKey …');
      if (_db != null) {
        final tempPath = '$_dbPath.remote_tmp';
        await _s3Service.downloadAndDecompress(_remoteKey, tempPath);
        _log.info('download complete, merging …');
        await _mergeRemoteDb(tempPath);
        await File(tempPath).delete();
        _log.info('merge complete');
      }
      final newSyncTime = remoteModified ?? DateTime.now().toUtc();
      await Store.put(StoreKey.dbLastSyncTime, newSyncTime.toIso8601String());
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
      // Refuse to merge a stale, pre-redesign remote DB: this is a version
      // gate/refusal, not dual-format support — it detects the old format
      // and declines to touch it, it never tries to handle it. See
      // _minRemoteSchemaVersion's doc comment for why this matters.
      int remoteSchemaVersion = 0;
      try {
        final versionRows = await db.customSelect('PRAGMA remote.user_version').get();
        remoteSchemaVersion = versionRows.isEmpty ? 0 : (versionRows.first.data['user_version'] as int? ?? 0);
      } catch (e, st) {
        _log.warning('failed to read remote DB schema version, skipping merge', e, st);
        return;
      }
      if (remoteSchemaVersion < _minRemoteSchemaVersion) {
        _log.info(
          'remote DB schema version $remoteSchemaVersion is older than the minimum '
          'required $_minRemoteSchemaVersion (pre scan-tracking-simplification format) — '
          'skipping merge',
        );
        return;
      }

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
