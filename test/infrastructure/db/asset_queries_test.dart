import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

void main() {
  late Drift db;
  late AssetWriter writer;
  late AssetQueries queries;

  setUp(() async {
    db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await ensureFts(db);
    await db.customStatement('PRAGMA foreign_keys = ON');
    writer = AssetWriter(db);
    queries = AssetQueries(db);
  });

  tearDown(() async {
    await db.close();
  });

  List<String> checksums(List<GalleryAssetEntityData> rows) => rows.map((r) => r.checksum).toList();

  group('timeline', () {
    test('orders newest first and honours limit/offset', () async {
      for (final entry in [('t1', 100), ('t2', 200), ('t3', 300), ('t4', 400), ('t5', 500)]) {
        await writer.upsertAsset(GalleryAssetDraft(checksum: entry.$1, sortTimeUtcMs: entry.$2));
      }

      final firstPage = await queries.timeline(limit: 3);
      expect(checksums(firstPage), ['t5', 't4', 't3']);

      final secondPage = await queries.timeline(limit: 2, offset: 3);
      expect(checksums(secondPage), ['t2', 't1']);
    });

    test('excludes an asset whose visibility is not timeline', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'visible', sortTimeUtcMs: 10));
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'archived', sortTimeUtcMs: 20, visibility: AssetVisibility.archive),
      );

      final rows = await queries.timeline(limit: 200);

      expect(checksums(rows), contains('visible'));
      expect(checksums(rows), isNot(contains('archived')));
    });
  });

  group('search', () {
    test('a bare free-text match finds a photo by its ocr_text', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'ocr1', ocrText: 'invoice total forty dollars'));

      final rows = await queries.search(match: buildMatchExpression(freeText: 'invoice'));

      expect(checksums(rows), contains('ocr1'));
    });

    test('a bare free-text match finds a photo by its label_text', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'label1'));
      await writer.setLabels('label1', [const LabelDraft(text: 'mountain', confidence: 0.9)]);

      final rows = await queries.search(match: buildMatchExpression(freeText: 'mountain'));

      expect(checksums(rows), contains('label1'));
    });

    test('excludes an asset whose visibility is not timeline', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'searchable', ocrText: 'findme'));
      await writer.upsertAsset(
        const GalleryAssetDraft(checksum: 'hidden-one', ocrText: 'findme', visibility: AssetVisibility.hidden),
      );

      final rows = await queries.search(match: buildMatchExpression(freeText: 'findme'));

      expect(checksums(rows), contains('searchable'));
      expect(checksums(rows), isNot(contains('hidden-one')));
    });

    test('an albumId-scoped match restricts to members and excludes non-members', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'in-album', albumIds: ['alb1']));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'other-album', albumIds: ['alb2']));

      final rows = await queries.search(match: buildMatchExpression(albumId: 'alb1'));

      expect(checksums(rows), contains('in-album'));
      expect(checksums(rows), isNot(contains('other-album')));
    });
  });

  group('byPerson', () {
    test('returns only the photos linked via gallery_face.person_id', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'p1-photo', sortTimeUtcMs: 10));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'p2-photo', sortTimeUtcMs: 20));
      await db
          .into(db.galleryFaceEntity)
          .insert(
            GalleryFaceEntityCompanion.insert(faceId: 'face-1', checksum: 'p1-photo', personId: const Value('p1')),
          );
      await db
          .into(db.galleryFaceEntity)
          .insert(
            GalleryFaceEntityCompanion.insert(faceId: 'face-2', checksum: 'p2-photo', personId: const Value('p2')),
          );

      final rows = await queries.byPerson('p1');

      expect(checksums(rows), ['p1-photo']);
    });
  });

  group('searchWithPerson', () {
    test('returns only the asset matching both the text and the person', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'both', ocrText: 'beach sunset'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'wrong-person', ocrText: 'beach sunset'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'right-person-wrong-text', ocrText: 'mountains'));

      await db
          .into(db.galleryFaceEntity)
          .insert(
            GalleryFaceEntityCompanion.insert(faceId: 'face-both', checksum: 'both', personId: const Value('px')),
          );
      await db
          .into(db.galleryFaceEntity)
          .insert(
            GalleryFaceEntityCompanion.insert(
              faceId: 'face-wrong-person',
              checksum: 'wrong-person',
              personId: const Value('py'),
            ),
          );
      await db
          .into(db.galleryFaceEntity)
          .insert(
            GalleryFaceEntityCompanion.insert(
              faceId: 'face-right-person',
              checksum: 'right-person-wrong-text',
              personId: const Value('px'),
            ),
          );

      final rows = await queries.searchWithPerson(match: buildMatchExpression(freeText: 'beach'), personId: 'px');

      expect(checksums(rows), ['both']);
    });
  });

  group('byAlbumId', () {
    test('returns only members, newest first, and excludes a non-member', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'a1', sortTimeUtcMs: 10, albumIds: ['alb1']));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'a2', sortTimeUtcMs: 20, albumIds: ['alb1']));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'a3', sortTimeUtcMs: 30, albumIds: ['alb2']));

      final rows = await queries.byAlbumId('alb1');

      expect(checksums(rows), ['a2', 'a1']);
    });

    test('a hyphenated UUID album id matches as a whole token, not a substring', () async {
      // FTS5's unicode61 tokenizer would split a UUID on its hyphens; this plain
      // column match must not — a token-boundary-padded LIKE, not FTS MATCH.
      const albumA = '11111111-1111-1111-1111-111111111111';
      const albumB = '22222222-2222-2222-2222-222222222222';
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'u1', albumIds: [albumA]));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'u2', albumIds: [albumB]));

      final rows = await queries.byAlbumId(albumA);

      expect(checksums(rows), ['u1']);
    });

    test('an id that is a prefix of another id does not falsely match', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 's1', albumIds: ['alb1']));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 's2', albumIds: ['alb10']));

      final rows = await queries.byAlbumId('alb1');

      expect(checksums(rows), ['s1']);
    });

    test('an unknown album id returns an empty list', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'z1', albumIds: ['alb1']));

      final rows = await queries.byAlbumId('does-not-exist');

      expect(rows, isEmpty);
    });
  });

  group('backupQueue', () {
    test('returns only backup_state = 0 rows', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'not-backed-up', sortTimeUtcMs: 10, backupState: 0));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'backed-up', sortTimeUtcMs: 20, backupState: 1));

      final rows = await queries.backupQueue(limit: 200);

      expect(checksums(rows), contains('not-backed-up'));
      expect(checksums(rows), isNot(contains('backed-up')));
    });
  });

  group('scanQueue', () {
    test('excludes an asset already at the failure limit', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'needs-scan'));
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'gave-up'));
      await db.customStatement('UPDATE gallery_asset SET label_failures = 3 WHERE checksum = ?', ['gave-up']);

      final rows = await queries.scanQueue(limit: 200);

      expect(checksums(rows), contains('needs-scan'));
      expect(checksums(rows), isNot(contains('gave-up')));
    });

    test('excludes an asset already scanned', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'already-scanned'));
      await db.customStatement('UPDATE gallery_asset SET label_scanned_at_ms = 1 WHERE checksum = ?', [
        'already-scanned',
      ]);

      final rows = await queries.scanQueue(limit: 200);

      expect(checksums(rows), isNot(contains('already-scanned')));
    });
  });

  group('single-row lookups', () {
    test('byRemoteKey finds the correct row and returns null for an unknown key', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'r1', remoteKey: 'remote-key-1'));

      final found = await queries.byRemoteKey('remote-key-1');
      final missing = await queries.byRemoteKey('does-not-exist');

      expect(found?.checksum, 'r1');
      expect(missing, isNull);
    });

    test('byLocalId finds the correct row and returns null for an unknown key', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'l1', localId: 'local-key-1'));

      final found = await queries.byLocalId('local-key-1');
      final missing = await queries.byLocalId('does-not-exist');

      expect(found?.checksum, 'l1');
      expect(missing, isNull);
    });

    test('byChecksum finds the correct row and returns null for an unknown checksum', () async {
      await writer.upsertAsset(const GalleryAssetDraft(checksum: 'k1'));

      final found = await queries.byChecksum('k1');
      final missing = await queries.byChecksum('does-not-exist');

      expect(found?.checksum, 'k1');
      expect(missing, isNull);
    });
  });

  group('buildMatchExpression', () {
    test('only freeText set folds it and produces one bare clause', () {
      expect(buildMatchExpression(freeText: 'Café Beach'), 'cafe beach');
    });

    test('only albumId set produces an unfolded column-scoped clause', () {
      expect(buildMatchExpression(albumId: 'Album-X'), 'album_tokens : Album-X');
    });

    test('only name set produces a folded name_normalized clause', () {
      expect(buildMatchExpression(name: 'IMG_4821.HEIC'), 'name_normalized : img 4821 heic');
    });

    test('multiple criteria are ANDed together', () {
      expect(
        buildMatchExpression(freeText: 'beach', albumId: 'alb1', name: 'IMG'),
        'beach AND album_tokens : alb1 AND name_normalized : img',
      );
    });

    test('calling with no criteria throws rather than producing an ambiguous match-everything query', () {
      expect(() => buildMatchExpression(), throwsArgumentError);
    });
  });
}
