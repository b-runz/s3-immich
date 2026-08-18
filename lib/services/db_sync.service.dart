import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart';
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

  static DbSyncService? instance;

  bool _isPulling = false;

  DbSyncService({
    required S3Service s3Service,
    required String dbPath,
    DatabaseConnectionUser? db,
  })  : _s3Service = s3Service,
        _dbPath = dbPath,
        _db = db;

  Future<void> push() async {
    // Always merge remote rows first so we never overwrite S3 with a subset.
    try {
      await pull();
    } catch (_) {}
    await _s3Service.uploadFileGzipped(_remoteKey, _dbPath);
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
    } catch (_) {}
  }

  Future<void> pull() async {
    if (_isPulling) { print('[DbSync] pull() skipped — already in progress'); return; }
    _isPulling = true;
    print('[DbSync] pull() started, configured=${_s3Service.isConfigured}');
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
        print('[DbSync] remote lastModified=$remoteModified lastSyncTime=$lastSyncTime');
      } catch (e) {
        print('[DbSync] status fetch failed: $e');
      }

      if (remoteModified != null &&
          lastSyncTime != null &&
          !remoteModified.isAfter(lastSyncTime)) {
        print('[DbSync] already up-to-date, skipping download');
        // A prior pull()/push() may have advanced dbLastSyncTime even though
        // some sidecar fetches failed transiently (e.g. a network blip) —
        // retry those independently of the download gate, since it's a
        // cheap, purely-local-DB-driven check with no remote DB involved.
        await backfillProcessedFlags();
        await _rehydrateMissingFaceVectors();
        return;
      }

      print('[DbSync] downloading $_remoteKey …');
      if (_db != null) {
        final tempPath = '$_dbPath.remote_tmp';
        await _s3Service.downloadAndDecompress(_remoteKey, tempPath);
        print('[DbSync] download complete, merging …');
        await _mergeRemoteDb(tempPath);
        await File(tempPath).delete();
        print('[DbSync] merge complete');
      }
      final newSyncTime = remoteModified ?? DateTime.now().toUtc();
      await Store.put(StoreKey.dbLastSyncTime, newSyncTime.toIso8601String());
    } catch (e, st) {
      print('[DbSync] pull() FAILED: $e\n$st');
      rethrow;
    } finally {
      _isPulling = false;
      print('[DbSync] pull() finished');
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
      // Explicit column list + typeof()-based conversion handles two remote DB
      // formats: migration tool (INTEGER epoch-ms) and phone-pushed (TEXT ISO-8601).
      await db.customStatement('''
        INSERT OR REPLACE INTO remote_asset_entity
          (id, name, type, created_at, updated_at, width, height, duration_ms,
           checksum, is_favorite, owner_id, local_date_time, thumb_hash,
           deleted_at, uploaded_at, live_photo_video_id, visibility,
           stack_id, library_id, is_edited, source_device_id)
        SELECT
          id, name, type,
          CASE WHEN typeof(created_at) = 'integer'
               THEN strftime('%Y-%m-%dT%H:%M:%S.000Z', created_at/1000, 'unixepoch')
               ELSE created_at END,
          CASE WHEN typeof(updated_at) = 'integer'
               THEN strftime('%Y-%m-%dT%H:%M:%S.000Z', updated_at/1000, 'unixepoch')
               ELSE updated_at END,
          width, height, duration_ms, checksum, is_favorite, owner_id,
          CASE WHEN local_date_time IS NULL THEN NULL
               WHEN typeof(local_date_time) = 'integer'
               THEN strftime('%Y-%m-%dT%H:%M:%S.000Z', local_date_time/1000, 'unixepoch')
               ELSE local_date_time END,
          thumb_hash,
          CASE WHEN deleted_at IS NULL THEN NULL
               WHEN typeof(deleted_at) = 'integer'
               THEN strftime('%Y-%m-%dT%H:%M:%S.000Z', deleted_at/1000, 'unixepoch')
               ELSE deleted_at END,
          CASE WHEN uploaded_at IS NULL THEN NULL
               WHEN typeof(uploaded_at) = 'integer'
               THEN strftime('%Y-%m-%dT%H:%M:%S.000Z', uploaded_at/1000, 'unixepoch')
               ELSE uploaded_at END,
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
          asset_id, city, state, country,
          CASE WHEN date_time_original IS NULL THEN NULL
               WHEN typeof(date_time_original) = 'integer'
               THEN strftime('%Y-%m-%dT%H:%M:%S.000Z', date_time_original/1000, 'unixepoch')
               ELSE date_time_original END,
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
            id, name, description,
            CASE WHEN typeof(created_at) = 'integer'
                 THEN strftime('%Y-%m-%dT%H:%M:%S.000Z', created_at/1000, 'unixepoch')
                 ELSE created_at END,
            CASE WHEN typeof(updated_at) = 'integer'
                 THEN strftime('%Y-%m-%dT%H:%M:%S.000Z', updated_at/1000, 'unixepoch')
                 ELSE updated_at END,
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
        // Presence table: merge it too so "a label scan was attempted"
        // (asset_label_scan_entity) propagates even for assets where nothing
        // was found — same self-contained CREATE TABLE IF NOT EXISTS +
        // INSERT OR IGNORE pattern used for asset_label_entity above.
        await db.customStatement('''
          CREATE TABLE IF NOT EXISTS asset_label_scan_entity (
            asset_id TEXT PRIMARY KEY
          )
        ''');
        await db.customStatement(
          'INSERT OR IGNORE INTO asset_label_scan_entity SELECT * FROM remote.asset_label_scan_entity',
        );
      } catch (e, st) {
        print('[DbSync] label merge block failed: $e\n$st');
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
        print('[DbSync] label embedding merge block failed: $e\n$st');
      }
      // OCR presence/backfill: mirrors the label block above. "Detected"
      // means the just-merged local asset_fts row for that asset has
      // non-empty ocr_text — the FTS merge block above runs first, so
      // asset_fts is already up to date by this point.
      try {
        await db.customStatement('''
          CREATE TABLE IF NOT EXISTS asset_ocr_scan_entity (
            asset_id TEXT PRIMARY KEY
          )
        ''');
        await db.customStatement(
          'INSERT OR IGNORE INTO asset_ocr_scan_entity SELECT * FROM remote.asset_ocr_scan_entity',
        );
      } catch (e, st) {
        print('[DbSync] ocr merge block failed: $e\n$st');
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
        // Presence table: merge it too so "a face scan was attempted"
        // (asset_face_scan_entity) propagates even for assets where no face
        // was found.
        await db.customStatement('''
          CREATE TABLE IF NOT EXISTS asset_face_scan_entity (
            asset_id TEXT PRIMARY KEY
          )
        ''');
        await db.customStatement(
          'INSERT OR IGNORE INTO asset_face_scan_entity SELECT * FROM remote.asset_face_scan_entity',
        );
      } catch (e, st) {
        print('[DbSync] face merge block failed: $e\n$st');
      }
      // Backfill labels_processed/ocr_processed/face_processed now that this
      // merge's remote data is in place. Also called independently after
      // HashService.hashAssets() — see backfillProcessedFlags() doc comment.
      await backfillProcessedFlags();
      // Rehydrate face vectors: any face pulled from another device with
      // has_embedding=1 but no local vector yet needs its sidecar fetched.
      await _rehydrateMissingFaceVectors();
    } finally {
      await db.customStatement('DETACH DATABASE remote');
      await db.customStatement('PRAGMA foreign_keys = ON');
    }
  }

  /// Re-applies the checksum-based "already scanned remotely" backfill for
  /// labels_processed/ocr_processed/face_processed against whatever remote
  /// data is already merged locally. Only reads/writes local tables — no
  /// ATTACHed remote db required — so it's safe and cheap to call any time
  /// local checksums change.
  ///
  /// This exists as its own method (not inlined in _mergeRemoteDb) because
  /// the normal sync order is syncLocal → syncRemote (this backfill runs as
  /// part of that, inside _mergeRemoteDb) → hashAssets. A freshly
  /// downloaded local asset has no checksum yet at merge time, so the
  /// checksum join below matches nothing for it even though the matching
  /// remote-scanned data (asset_label_entity/asset_label_scan_entity etc.)
  /// was already merged in — it would stay stuck at labels_processed=0
  /// forever, since nothing else re-runs this backfill once hashing
  /// computes the checksum afterward. HashService.hashAssets() calls this
  /// again once it finishes, so newly-hashed assets still get backfilled
  /// instead of being silently re-scanned on-device (wasting real GCV API
  /// calls on photos that already have labels from the PC importer).
  ///
  /// Each gate below also matches on the real data table directly (not
  /// just the *_scan_entity presence table), because plenty of
  /// PC-importer runs predate presence-table tracking (added 2026-08-06)
  /// and never wrote a presence row at all — but a real label/ocr/face row
  /// existing is itself proof a scan happened and found something, so it's
  /// sufficient on its own without the presence row. The presence table is
  /// only load-bearing for the "scanned, found nothing" case, which
  /// produces zero rows and would otherwise be indistinguishable from
  /// "never scanned".
  Future<void> backfillProcessedFlags() async {
    final db = _db;
    if (db == null) return;

    try {
      await db.customStatement('''
        UPDATE local_asset_entity SET labels_processed = (
          CASE WHEN EXISTS (
            SELECT 1 FROM remote_asset_entity r2
            JOIN asset_label_entity a ON a.asset_id = r2.id
            WHERE r2.checksum = local_asset_entity.checksum
          ) THEN 2 ELSE 1 END
        )
        WHERE labels_processed = 0
          AND id IN (
            SELECT l.id FROM local_asset_entity l
            JOIN remote_asset_entity r ON r.checksum = l.checksum
            WHERE EXISTS (
              SELECT 1 FROM asset_label_scan_entity s WHERE s.asset_id = r.id
            ) OR EXISTS (
              SELECT 1 FROM asset_label_entity a WHERE a.asset_id = r.id
            )
          )
      ''');
    } catch (e, st) {
      print('[DbSync] label backfill failed: $e\n$st');
    }

    try {
      await db.customStatement('''
        UPDATE local_asset_entity SET ocr_processed = (
          CASE WHEN EXISTS (
            SELECT 1 FROM remote_asset_entity r2
            JOIN asset_fts ft ON ft.asset_id = r2.id
            WHERE r2.checksum = local_asset_entity.checksum
              AND ft.ocr_text IS NOT NULL AND ft.ocr_text != ''
          ) THEN 2 ELSE 1 END
        )
        WHERE ocr_processed = 0
          AND id IN (
            SELECT l.id FROM local_asset_entity l
            JOIN remote_asset_entity r ON r.checksum = l.checksum
            WHERE EXISTS (
              SELECT 1 FROM asset_ocr_scan_entity s WHERE s.asset_id = r.id
            ) OR EXISTS (
              SELECT 1 FROM asset_fts ft WHERE ft.asset_id = r.id
                AND ft.ocr_text IS NOT NULL AND ft.ocr_text != ''
            )
          )
      ''');
    } catch (e, st) {
      print('[DbSync] ocr backfill failed: $e\n$st');
    }

    try {
      await db.customStatement('''
        UPDATE local_asset_entity SET face_processed = (
          CASE WHEN EXISTS (
            SELECT 1 FROM remote_asset_entity r2
            JOIN asset_face_entity f ON f.asset_id = r2.id
            WHERE r2.checksum = local_asset_entity.checksum
          ) THEN 2 ELSE 1 END
        )
        WHERE face_processed = 0
          AND id IN (
            SELECT l.id FROM local_asset_entity l
            JOIN remote_asset_entity r ON r.checksum = l.checksum
            WHERE EXISTS (
              SELECT 1 FROM asset_face_scan_entity s WHERE s.asset_id = r.id
            ) OR EXISTS (
              SELECT 1 FROM asset_face_entity f WHERE f.asset_id = r.id
            )
          )
      ''');
    } catch (e, st) {
      print('[DbSync] face backfill failed: $e\n$st');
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
          print('[DbSync] face sidecar rehydration failed for $assetId: $e');
        }
      }
    } catch (e, st) {
      print('[DbSync] face vector rehydration failed: $e\n$st');
    }
  }
}
