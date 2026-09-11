import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:immich_mobile/services/s3/s3_service.dart';

/// A thumbnail GET that came back non-2xx. Carries the status so the loader
/// can tell a proven absence (404/403 — rule 7, see
/// `GallerySyncService.handleFetchFailure`) from a transient failure, which
/// the bare `ClientException` this used to throw could not. Still a
/// `ClientException` so existing catch-alls keep working.
class ThumbnailFetchException extends http.ClientException {
  final String s3Key;
  final int statusCode;

  ThumbnailFetchException(this.s3Key, this.statusCode) : super('ThumbnailCacheService: HTTP $statusCode for $s3Key');
}

class ThumbnailCacheService {
  static ThumbnailCacheService? instance;

  final Directory _cacheDir;
  final S3Service _s3;
  final http.Client _httpClient;
  final _inflight = <String, Future<Uint8List>>{};

  ThumbnailCacheService({required Directory cacheDir, required S3Service s3, http.Client? httpClient})
    : _cacheDir = cacheDir,
      _s3 = s3,
      _httpClient = httpClient ?? http.Client();

  Future<Uint8List> getOrFetch(String s3Key) async {
    final file = File('${_cacheDir.path}/$s3Key');
    if (await file.exists()) {
      return file.readAsBytes();
    }
    return _inflight.putIfAbsent(s3Key, () => _fetch(s3Key, file)).whenComplete(() => _inflight.remove(s3Key));
  }

  Future<Uint8List> _fetch(String s3Key, File file) async {
    final url = await _s3.presignGet(s3Key);
    final response = await _httpClient.get(Uri.parse(url));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ThumbnailFetchException(s3Key, response.statusCode);
    }
    final bytes = response.bodyBytes;
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
    return bytes;
  }

  void dispose() => _httpClient.close();
}
