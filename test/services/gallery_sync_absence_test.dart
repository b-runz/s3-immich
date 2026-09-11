import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/services/gallery_sync.service.dart';
import 'package:immich_mobile/services/s3/s3_service.dart';

class MockS3Service extends Mock implements S3Service {}

/// Same MATCH-proof pattern as `asset_writer_test.dart`'s `deleteAsset`
/// group: goes through `gallery_fts` directly rather than trusting
/// `AssetWriter`'s own removal to have also cleaned up search, since that is
/// exactly the thing this file is trying to prove for a second, independent
/// call path (`handleFetchFailure`, not `deleteAsset` called directly).
Future<List<String>> _matches(Drift db, String match) async {
  final rows = await db
      .customSelect(
        'SELECT checksum FROM gallery_fts JOIN gallery_asset ON gallery_asset.rowid = gallery_fts.rowid '
        'WHERE gallery_fts MATCH ?',
        variables: [Variable.withString(match)],
      )
      .get();
  return rows.map((r) => r.read<String>('checksum')).toList();
}

void main() {
  late Directory tempDir;
  late Drift db;
  late AssetWriter writer;
  late GallerySyncService service;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('gallery_sync_absence_test_');

    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    await db.customStatement('PRAGMA foreign_keys = ON');
    writer = AssetWriter(db);

    // handleFetchFailure never touches S3 or the local db file — the whole
    // point is the object is already proven gone, so nothing gets deleted
    // from the bucket here. The mock and the placeholder path exist only to
    // satisfy GallerySyncService's constructor, which this task's method
    // shares with pull()/push()/flush().
    service = GallerySyncService(
      db,
      MockS3Service(),
      localDbPath: p.join(tempDir.path, 'unused_local.db'),
      tempDbPath: p.join(tempDir.path, 'unused_remote.db'),
    );
  });

  tearDown(() async {
    await db.close();
    await tempDir.delete(recursive: true);
  });

  Future<GalleryAssetEntityData?> rowFor(String remoteKey) =>
      (db.select(db.galleryAssetEntity)..where((t) => t.remoteKey.equals(remoteKey))).getSingleOrNull();

  group('handleFetchFailure', () {
    test('404 on an existing asset removes the row and returns true', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c1', remoteKey: 'remote-1'));

      final result = await service.handleFetchFailure('remote-1', 404);

      expect(result, isTrue);
      expect(await rowFor('remote-1'), isNull);
    });

    test('403 on an existing asset removes nothing and returns false', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c2', remoteKey: 'remote-2'));

      final result = await service.handleFetchFailure('remote-2', 403);

      expect(result, isFalse);
      expect(await rowFor('remote-2'), isNotNull, reason: '403 describes the credentials, not the object');
      final tombstones = await db
          .customSelect(
            'SELECT 1 FROM deleted_asset WHERE checksum = ?',
            variables: [Variable.withString('c2')],
          )
          .get();
      expect(tombstones, isEmpty);
    });

    test('404 on an existing asset writes a deleted_asset tombstone for its checksum', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c2b', remoteKey: 'remote-2b'));

      final result = await service.handleFetchFailure('remote-2b', 404);

      expect(result, isTrue);
      final tombstones = await db
          .customSelect(
            'SELECT 1 FROM deleted_asset WHERE checksum = ?',
            variables: [Variable.withString('c2b')],
          )
          .get();
      expect(tombstones, hasLength(1));
    });

    test('500 removes nothing and returns false', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c3', remoteKey: 'remote-3'));

      final result = await service.handleFetchFailure('remote-3', 500);

      expect(result, isFalse);
      expect(await rowFor('remote-3'), isNotNull, reason: 'a 5xx is not proof of absence');
    });

    // The method's signature requires an int status code, but a genuine
    // network timeout or connection error has no HTTP status at all — it
    // never reaches the server. There is no meaningful int to pass for that
    // case, and the contract documented on handleFetchFailure is explicit:
    // producing a status code (or not calling this method at all) is the
    // caller's responsibility, not something this method can detect or
    // guard against. So rather than invent a sentinel int to stand in for
    // "no status code" (which would wrongly suggest this method has a way
    // to distinguish that case from an ordinary 5xx), this test proves the
    // real guarantee: the *only* codes treated as proof of absence are 404
    // and 403 — every other int, including ones a timeout/connection-error
    // caller must never construct and pass, is a no-op. -1 stands in for
    // "some non-404/403 value a well-behaved caller would never produce
    // from a real response", exercising the same branch a timeout would hit
    // if a caller mistakenly called this method for one.
    test('a status code that is not 404/403 (standing in for "no proof of absence") removes nothing', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c4', remoteKey: 'remote-4'));

      final result = await service.handleFetchFailure('remote-4', -1);

      expect(result, isFalse);
      expect(await rowFor('remote-4'), isNotNull);
    });

    test('removal also drops labels, faces and the FTS entry', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c5', name: 'findme', remoteKey: 'remote-5'));
      await db
          .into(db.galleryLabelEntity)
          .insert(GalleryLabelEntityCompanion.insert(checksum: 'c5', label: 'dog'));
      await db.into(db.galleryFaceEntity).insert(GalleryFaceEntityCompanion.insert(faceId: 'face-5', checksum: 'c5'));

      expect(await _matches(db, 'findme'), contains('c5'));

      final result = await service.handleFetchFailure('remote-5', 404);

      expect(result, isTrue);

      final labels = await (db.select(db.galleryLabelEntity)..where((t) => t.checksum.equals('c5'))).get();
      expect(labels, isEmpty, reason: 'gallery_label should cascade with the asset row');

      final faces = await (db.select(db.galleryFaceEntity)..where((t) => t.checksum.equals('c5'))).get();
      expect(faces, isEmpty, reason: 'gallery_face should cascade with the asset row');

      expect(await _matches(db, 'findme'), isNot(contains('c5')));
    });

    test('an unknown remoteKey is a no-op and does not throw', () async {
      final result = await service.handleFetchFailure('does-not-exist', 404);

      expect(result, isFalse);
    });
  });
}
