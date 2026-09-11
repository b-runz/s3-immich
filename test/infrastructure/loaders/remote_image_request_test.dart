// Covers `statusCodeForS3FetchFailure`, the helper extracted from
// `RemoteImageRequest._loadFromS3`/`_codecFromS3` so the "which error counts,
// and with what status code" decision can be verified without instantiating
// `RemoteImageRequest` itself — that class needs Flutter's `dart:ui`
// image-decoding pipeline, which isn't available in a plain unit test.
//
// The status code this function returns feeds straight into
// `GallerySyncService.handleFetchFailure`, whose own contract (see
// `lib/services/gallery_sync.service.dart`) only ever acts on a real `404`
// or `403` — every case here is chosen to prove this function draws exactly
// that line, never inventing a status for something that isn't one.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:minio_new/minio.dart';
import 'package:minio_new/models.dart' as minio_models;
import 'package:minio_new/src/minio_client.dart';

import 'package:immich_mobile/infrastructure/loaders/image_request.dart';
import 'package:immich_mobile/services/gallery_sync.service.dart';
import 'package:immich_mobile/services/thumbnail_cache.service.dart';
import 'package:mocktail/mocktail.dart';

class MockGallerySyncService extends Mock implements GallerySyncService {}

void main() {
  group('reportThumbnailFetchFailure', () {
    late MockGallerySyncService sync;

    setUp(() {
      sync = MockGallerySyncService();
      when(() => sync.handleFetchFailure(any(), any())).thenAnswer((_) async => true);
      GallerySyncService.instance = sync;
    });

    tearDown(() => GallerySyncService.instance = null);

    test('a 404 on a thumbnail is reported under the asset key, not the .thumbs/ key', () async {
      // Both thumbnail loaders (RemoteImageRequest's cache path and
      // S3ThumbnailProvider, which the timeline uses for remote-only rows) go
      // through this one function — on 2026-09-10 the latter let the 404
      // propagate unreported, so ghost rows stayed as black tiles.
      reportThumbnailFetchFailure(ThumbnailFetchException('.thumbs/2026/09/10/PXL_gone.jpg', 404));
      await Future<void>.delayed(Duration.zero);

      verify(() => sync.handleFetchFailure('2026/09/10/PXL_gone.jpg', 404)).called(1);
    });

    test('anything but 404 is not reported', () async {
      reportThumbnailFetchFailure(ThumbnailFetchException('.thumbs/2026/09/10/PXL_gone.jpg', 500));
      await Future<void>.delayed(Duration.zero);

      verifyNever(() => sync.handleFetchFailure(any(), any()));
    });

    test('a 403 on a thumbnail is not reported — it describes the credentials, not the object', () async {
      reportThumbnailFetchFailure(ThumbnailFetchException('.thumbs/2026/09/10/PXL_gone.jpg', 403));
      await Future<void>.delayed(Duration.zero);

      verifyNever(() => sync.handleFetchFailure(any(), any()));
    });

    test('is a no-op when no sync service instance is set', () async {
      GallerySyncService.instance = null;

      expect(() => reportThumbnailFetchFailure(ThumbnailFetchException('.thumbs/k', 404)), returnsNormally);
    });
  });

  group('thumbnail fetch failures feed the same rule-7 hook as originals', () {
    test('remoteKeyForThumbnailUri strips the .thumbs/ prefix to recover the asset key', () {
      expect(remoteKeyForThumbnailUri('.thumbs/2026/09/10/PXL_gone.jpg'), '2026/09/10/PXL_gone.jpg');
    });

    test('remoteKeyForThumbnailUri returns null for anything that is not a thumbnail key', () {
      expect(remoteKeyForThumbnailUri('2026/09/10/PXL_gone.jpg'), isNull);
      expect(remoteKeyForThumbnailUri('.thumbs/'), isNull);
    });

    test('statusCodeForThumbnailFetchFailure passes a bare 404 through', () {
      expect(statusCodeForThumbnailFetchFailure(ThumbnailFetchException('.thumbs/k', 404)), 404);
    });

    test('statusCodeForThumbnailFetchFailure returns null for 403 and anything else', () {
      expect(
        statusCodeForThumbnailFetchFailure(ThumbnailFetchException('.thumbs/k', 403)),
        isNull,
        reason: '403 describes the credentials, not the object',
      );
      expect(statusCodeForThumbnailFetchFailure(ThumbnailFetchException('.thumbs/k', 500)), isNull);
      expect(statusCodeForThumbnailFetchFailure(ThumbnailFetchException('.thumbs/k', 429)), isNull);
    });
  });

  group('statusCodeForS3FetchFailure', () {
    test('returns 404 for a bare 404 response', () {
      final response = MinioResponse.bytes(Uint8List(0), 404);
      final error = MinioS3Error('Not Found', null, response);

      expect(statusCodeForS3FetchFailure(error), 404);
    });

    test('returns null for a bare 403 response — credentials, not the object', () {
      final response = MinioResponse.bytes(Uint8List(0), 403);
      final error = MinioS3Error('Forbidden', null, response);

      expect(statusCodeForS3FetchFailure(error), isNull);
    });

    test('maps a coded NoSuchKey error with no status to 404', () {
      final error = MinioS3Error('NoSuchKey')
        ..error = (minio_models.Error('NoSuchKey', null, null, null)..code = 'NoSuchKey');

      expect(statusCodeForS3FetchFailure(error), 404);
    });

    test('returns null for a coded NoSuchBucket error — a missing bucket says nothing about one object', () {
      final error = MinioS3Error('NoSuchBucket')
        ..error = (minio_models.Error('NoSuchBucket', null, null, null)..code = 'NoSuchBucket');

      expect(statusCodeForS3FetchFailure(error), isNull);
    });

    test('returns null for a 5xx response', () {
      final response = MinioResponse.bytes(Uint8List(0), 503);
      final error = MinioS3Error('Service Unavailable', null, response);

      expect(statusCodeForS3FetchFailure(error), isNull);
    });

    test('returns null for an unrelated coded error (e.g. AccessDenied without a 403 status)', () {
      final error = MinioS3Error('AccessDenied')
        ..error = (minio_models.Error('AccessDenied', null, null, null)..code = 'AccessDenied');

      expect(statusCodeForS3FetchFailure(error), isNull);
    });

    test('returns null when the error carries neither a response nor a code', () {
      final error = MinioS3Error('unknown');

      expect(statusCodeForS3FetchFailure(error), isNull);
    });
  });
}
