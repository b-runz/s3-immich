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

void main() {
  group('statusCodeForS3FetchFailure', () {
    test('returns 404 for a bare 404 response', () {
      final response = MinioResponse.bytes(Uint8List(0), 404);
      final error = MinioS3Error('Not Found', null, response);

      expect(statusCodeForS3FetchFailure(error), 404);
    });

    test('returns 403 for a bare 403 response', () {
      final response = MinioResponse.bytes(Uint8List(0), 403);
      final error = MinioS3Error('Forbidden', null, response);

      expect(statusCodeForS3FetchFailure(error), 403);
    });

    test('maps a coded NoSuchKey error with no status to 404', () {
      final error = MinioS3Error('NoSuchKey')
        ..error = (minio_models.Error('NoSuchKey', null, null, null)..code = 'NoSuchKey');

      expect(statusCodeForS3FetchFailure(error), 404);
    });

    test('maps a coded NoSuchBucket error with no status to 404', () {
      final error = MinioS3Error('NoSuchBucket')
        ..error = (minio_models.Error('NoSuchBucket', null, null, null)..code = 'NoSuchBucket');

      expect(statusCodeForS3FetchFailure(error), 404);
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
