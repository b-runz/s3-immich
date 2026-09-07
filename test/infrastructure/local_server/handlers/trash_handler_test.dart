import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/trash_handler.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

void main() {
  late Drift db;
  late AssetWriter writer;
  late TrashHandler handler;

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    await db.customStatement('PRAGMA foreign_keys = ON');
    writer = AssetWriter(db);
    handler = TrashHandler(db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<int> rowCount() async {
    final rows = await db.select(db.galleryAssetEntity).get();
    return rows.length;
  }

  group('GET /trash', () {
    test('returns an empty list regardless of what is in the database', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c1', remoteKey: 'remote/c1.jpg'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c2', remoteKey: 'remote/c2.jpg'));

      final response = await handler.handle('/trash', 'GET', null);

      expect(response.statusCode, 200);
      final json = jsonDecode(response.body) as Map<String, dynamic>;
      expect(json['items'], isEmpty);
      expect(json['total'], 0);
      expect(json['hasNextPage'], false);
    });
  });

  group('/trash/restore and /trash/restore/assets', () {
    test('returns success and leaves the database untouched', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c3', remoteKey: 'remote/c3.jpg'));

      final before = await rowCount();

      final restoreAll = await handler.handle('/trash/restore', 'POST', null);
      final restoreSome = await handler.handle('/trash/restore/assets', 'POST', {
        'ids': ['remote/c3.jpg'],
      });

      expect(restoreAll.statusCode, 200);
      expect(jsonDecode(restoreAll.body), {'count': 0});
      expect(restoreSome.statusCode, 200);
      expect(jsonDecode(restoreSome.body), {'count': 0});
      expect(await rowCount(), before);
    });
  });

  group('/trash/empty', () {
    test('returns success and does not delete anything', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'c4', remoteKey: 'remote/c4.jpg'));

      final before = await rowCount();
      final response = await handler.handle('/trash/empty', 'POST', null);

      expect(response.statusCode, 200);
      expect(jsonDecode(response.body), {'count': 0});
      expect(await rowCount(), before);
      expect(before, greaterThan(0));
    });
  });
}
