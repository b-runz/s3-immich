import 'dart:convert';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/asset_handler.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/services/s3/s3_service.dart';
import 'package:openapi/api.dart';

class MockS3Service extends Mock implements S3Service {}

void main() {
  late Drift db;
  late AssetWriter writer;
  late MockS3Service s3;
  late AssetHandler handler;

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    await db.customStatement('PRAGMA foreign_keys = ON');
    writer = AssetWriter(db);

    s3 = MockS3Service();
    when(() => s3.isConfigured).thenReturn(true);
    when(() => s3.deleteObject(any())).thenAnswer((_) async {});

    handler = AssetHandler(db, s3);
  });

  tearDown(() async {
    await db.close();
  });

  group('GET /assets/{id}', () {
    test('returns the asset JSON shape for an existing remote_key', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(
          checksum: 'c1',
          name: 'IMG_0001.JPG',
          remoteKey: 'photos/2024/01/img0001.jpg',
          width: 100,
          height: 200,
          isFavorite: true,
        ),
      );

      final response = await handler.handle('/assets/photos/2024/01/img0001.jpg', 'GET', null);

      expect(response.statusCode, 200);
      final json = jsonDecode(response.body) as Map<String, dynamic>;
      expect(json['id'], 'photos/2024/01/img0001.jpg');
      expect(json['checksum'], 'c1');
      expect(json['originalFileName'], 'IMG_0001.JPG');
      expect(json['isFavorite'], true);
      expect(json['width'], 100);
      expect(json['height'], 200);
      expect(json['isArchived'], false);
      expect(json['isTrashed'], false);
      expect(json['type'], 'OTHER');
      expect(json['visibility'], 'timeline');
    });

    test('returns a 404-equivalent for an unknown id', () async {
      final response = await handler.handle('/assets/does-not-exist', 'GET', null);

      expect(response.statusCode, 404);
    });
  });

  group('DELETE /assets (bulk)', () {
    test('removes the row and deletes exactly the non-empty S3 keys', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(
          checksum: 'c2',
          remoteKey: 'remote/c2.jpg',
          thumbKey: 'thumbs/c2.jpg',
          livePhotoKey: '',
          faceSidecarKey: '',
        ),
      );

      final response = await handler.handle('/assets', 'DELETE', AssetBulkDeleteDto(ids: ['remote/c2.jpg']));

      expect(response.statusCode, 200);

      final row = await (db.select(db.galleryAssetEntity)..where((t) => t.checksum.equals('c2'))).getSingleOrNull();
      expect(row, isNull);

      verify(() => s3.deleteObject('remote/c2.jpg')).called(1);
      verify(() => s3.deleteObject('thumbs/c2.jpg')).called(1);
      verifyNever(() => s3.deleteObject(''));
    });

    test('does not attempt to delete empty-string keys when live-photo/face-sidecar are unset', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'c3', remoteKey: 'remote/c3.jpg', thumbKey: 'thumbs/c3.jpg'),
      );

      await handler.handle('/assets', 'DELETE', AssetBulkDeleteDto(ids: ['remote/c3.jpg']));

      final captured = verify(() => s3.deleteObject(captureAny())).captured;
      expect(captured.toSet(), {'remote/c3.jpg', 'thumbs/c3.jpg'});
      expect(captured, isNot(contains('')));
    });

    test('an unknown id in the bulk-delete list is a no-op, not an error', () async {
      final response = await handler.handle('/assets', 'DELETE', AssetBulkDeleteDto(ids: ['does-not-exist']));

      expect(response.statusCode, 200);
      verifyNever(() => s3.deleteObject(any()));
    });

    test('a body that is not the expected DTO is a no-op rather than a crash', () async {
      final response = await handler.handle('/assets', 'DELETE', null);

      expect(response.statusCode, 200);
      verifyNever(() => s3.deleteObject(any()));
    });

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
  });

  group('DELETE /assets/{id} (single)', () {
    test('deletes the row and its S3 keys the same way the bulk route does', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'c4', remoteKey: 'remote/c4.jpg', thumbKey: 'thumbs/c4.jpg'),
      );

      final response = await handler.handle('/assets/remote/c4.jpg', 'DELETE', null);

      expect(response.statusCode, 200);
      final row = await (db.select(db.galleryAssetEntity)..where((t) => t.checksum.equals('c4'))).getSingleOrNull();
      expect(row, isNull);
      verify(() => s3.deleteObject('remote/c4.jpg')).called(1);
      verify(() => s3.deleteObject('thumbs/c4.jpg')).called(1);
    });
  });

  group('subresource routes with no real caller', () {
    test('GET /assets/{id}/thumbnail does not touch the row', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c5', remoteKey: 'remote/c5.jpg'));

      final response = await handler.handle('/assets/remote/c5.jpg/thumbnail', 'GET', null);

      expect(response.statusCode, 200);
      final row = await (db.select(db.galleryAssetEntity)..where((t) => t.checksum.equals('c5'))).getSingleOrNull();
      expect(row, isNotNull);
    });

    test('DELETE /assets/{id}/edits does not delete the asset', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c6', remoteKey: 'remote/c6.jpg'));

      final response = await handler.handle('/assets/remote/c6.jpg/edits', 'DELETE', null);

      expect(response.statusCode, 200);
      final row = await (db.select(db.galleryAssetEntity)..where((t) => t.checksum.equals('c6'))).getSingleOrNull();
      expect(row, isNotNull);
      verifyNever(() => s3.deleteObject(any()));
    });
  });

  group('PUT /assets (bulk update)', () {
    Future<GalleryAssetEntityData> rowFor(String checksum) =>
        (db.select(db.galleryAssetEntity)..where((t) => t.checksum.equals(checksum))).getSingle();

    test('applies isFavorite to the matching row', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c7', remoteKey: 'remote/c7.jpg'));

      final response = await handler.handle(
        '/assets',
        'PUT',
        AssetBulkUpdateDto(ids: ['remote/c7.jpg'], isFavorite: true),
      );

      expect(response.statusCode, 200);
      final row = await rowFor('c7');
      expect(row.isFavorite, true);
    });

    test('applies visibility (archive) to the matching row', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c8', remoteKey: 'remote/c8.jpg'));

      await handler.handle(
        '/assets',
        'PUT',
        AssetBulkUpdateDto(ids: ['remote/c8.jpg'], visibility: AssetVisibility.archive),
      );

      final row = await rowFor('c8');
      // 2 is the domain AssetVisibility enum's `archive` index (timeline=0,
      // hidden=1, archive=2, locked=3) — see asset_handler.dart's
      // `_visibilityIndexFromApi`.
      expect(row.visibility.index, 2);
    });

    test('is a partial update: a field not present in the request is left unchanged', () async {
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'c9', remoteKey: 'remote/c9.jpg', isFavorite: true, width: 640),
      );

      await handler.handle('/assets', 'PUT', AssetBulkUpdateDto(ids: ['remote/c9.jpg'], isFavorite: false));

      final row = await rowFor('c9');
      expect(row.isFavorite, false, reason: 'the field actually sent was applied');
      expect(row.width, 640, reason: 'a column absent from the request must not be touched');
    });

    test('applies latitude/longitude together and sets has_location', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c10', remoteKey: 'remote/c10.jpg'));

      await handler.handle(
        '/assets',
        'PUT',
        AssetBulkUpdateDto(ids: ['remote/c10.jpg'], latitude: 12.5, longitude: -45.25),
      );

      final row = await rowFor('c10');
      expect(row.latitude, 12.5);
      expect(row.longitude, -45.25);
      expect(row.hasLocation, true);
    });

    test('a dateTimeOriginal edit rewrites month_day alongside sort_time_utc_ms', () async {
      await writer.upsertAsset(
        GalleryAssetDraft(
          checksum: 'c11',
          remoteKey: 'remote/c11.jpg',
          sortTimeUtcMs: DateTime(2024, 3, 15, 12).toUtc().millisecondsSinceEpoch,
        ),
      );

      final edited = DateTime(2021, 7, 4, 9, 30);
      await handler.handle(
        '/assets',
        'PUT',
        AssetBulkUpdateDto(ids: ['remote/c11.jpg'], dateTimeOriginal: edited.toIso8601String()),
      );

      final row = await rowFor('c11');
      expect(row.sortTimeUtcMs, edited.toUtc().millisecondsSinceEpoch);
      expect(row.monthDay, '07-04', reason: 'month_day must follow the edited date, not stay at the old 03-15');
    });

    test('an unknown id in the update list is a no-op, not an error', () async {
      final response = await handler.handle(
        '/assets',
        'PUT',
        AssetBulkUpdateDto(ids: ['does-not-exist'], isFavorite: true),
      );

      expect(response.statusCode, 200);
    });

    test('a body that is not the expected DTO returns an empty JSON array without writing', () async {
      final response = await handler.handle('/assets', 'PUT', {'ids': [], 'isFavorite': true});

      expect(response.statusCode, 200);
      expect(jsonDecode(response.body), []);
    });
  });
}
