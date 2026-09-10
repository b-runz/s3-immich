import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:minio_new/minio.dart';
import 'package:logging/logging.dart';
import 'package:immich_mobile/services/s3/s3_config.dart';
import 'package:immich_mobile/services/s3/s3_object_meta.dart';

class S3Service {
  S3Service()
      : _client = null,
        _config = null,
        _connectTimeout = defaultConnectTimeout,
        _uploadTimeout = defaultUploadTimeout;

  /// [connectTimeout]/[uploadTimeout] exist so tests can drive the retry paths
  /// without real waiting; production code uses the defaults.
  S3Service.withClient(
    Minio client,
    S3Config config, {
    Duration connectTimeout = defaultConnectTimeout,
    Duration uploadTimeout = defaultUploadTimeout,
  })  : _client = client,
        _config = config,
        _connectTimeout = connectTimeout,
        _uploadTimeout = uploadTimeout;

  Minio? _client;
  S3Config? _config;

  final Duration _connectTimeout;
  final Duration _uploadTimeout;

  static final _log = Logger('S3Service');

  // Bounds how long we wait for a connection to establish (DNS lookup + TCP/
  // TLS handshake) before treating the attempt as failed. Deliberately does
  // NOT bound time spent streaming a response body afterward — large
  // downloads on a slow connection should still be allowed to finish once
  // they've actually started.
  static const defaultConnectTimeout = Duration(seconds: 10);

  // Bounds a whole *upload* instead. minio's putObject future completes only
  // once the entire body has been written to the socket, so bounding it with
  // [defaultConnectTimeout] would cap every upload at 10s of total transfer —
  // which no 12.5 MB db.gz snapshot (nor a 40 MB video) can meet on mobile.
  // That is exactly how .meta/s3immich.db.gz went stale: the push aborted,
  // retried twice, then threw, while the orphaned request often still landed
  // the object server-side. Generous enough for a large snapshot, and 3
  // attempts still fit inside the background worker's ~19 min cycle budget.
  static const defaultUploadTimeout = Duration(minutes: 5);

  static const _maxAttempts = 3;
  static const _retryBaseDelay = Duration(milliseconds: 500);

  /// Retries [connect] on DNS/connection failures (`SocketException`) or a
  /// stalled connection attempt (`TimeoutException`), with linear backoff.
  /// [connect] must build its request fresh on every call — never pass a
  /// closure that reuses an already-consumed `Stream`.
  ///
  /// Application-level errors (auth failures, 404s, malformed responses)
  /// pass straight through unretried, since retrying can't change them.
  ///
  /// [timeout] defaults to the connection budget; upload call sites pass the
  /// larger [defaultUploadTimeout], since their future spans the whole body.
  Future<T> _withRetry<T>(Future<T> Function() connect, {Duration? timeout}) async {
    final limit = timeout ?? _connectTimeout;
    for (var attempt = 1;; attempt++) {
      try {
        return await connect().timeout(limit);
      } on SocketException catch (e) {
        if (attempt >= _maxAttempts) {
          rethrow;
        }
        _log.warning('S3 connection attempt $attempt/$_maxAttempts failed (${e.message}), retrying');
      } on TimeoutException {
        if (attempt >= _maxAttempts) {
          rethrow;
        }
        _log.warning('S3 connection attempt $attempt/$_maxAttempts timed out after $limit, retrying');
      }
      await Future.delayed(_retryBaseDelay * attempt);
    }
  }

  // Global singleton set by main.dart so image loaders can presign without Riverpod.
  static S3Service? _global;
  static S3Service? get global => _global;
  static set global(S3Service s) => _global = s;

  // Short-lived presign cache: key → (url, expiry).
  final _presignGetCache = <String, (String, DateTime)>{};

  bool get isConfigured => _client != null && _config != null;

  S3Config? get currentConfig => _config;

  Future<void> configure(S3Config config) async {
    await config.save();
    _apply(config);
  }

  Future<void> loadFromStorage() async {
    final config = await S3Config.load();
    if (config != null) {
      _apply(config);
    }
  }

  void _apply(S3Config config) {
    _config = config;
    _client = Minio(
      endPoint: config.endpoint,
      accessKey: config.accessKey,
      secretKey: config.secretKey,
      useSSL: config.useSSL,
      region: config.region,
    );
  }

  Minio _requireClient() {
    if (_client == null || _config == null) {
      throw const S3Exception('S3Service is not configured. Call configure() first.');
    }
    return _client!;
  }

  Future<String> presignPut(
    String s3Key, {
    Duration ttl = const Duration(hours: 1),
  }) async {
    final client = _requireClient();
    return client.presignedPutObject(
      _config!.bucket,
      s3Key,
      expires: ttl.inSeconds,
    );
  }

  Future<String> presignGet(
    String s3Key, {
    Duration ttl = const Duration(hours: 1),
  }) async {
    final cached = _presignGetCache[s3Key];
    if (cached != null && cached.$2.isAfter(DateTime.now())) {
      return cached.$1;
    }
    final client = _requireClient();
    final url = await client.presignedGetObject(
      _config!.bucket,
      s3Key,
      expires: ttl.inSeconds,
    );
    // Expire the cache entry 5 min before the signed URL expires.
    _presignGetCache[s3Key] = (url, DateTime.now().add(ttl - const Duration(minutes: 5)));
    return url;
  }

  Future<void> putObject(
    String s3Key,
    List<int> data, {
    String contentType = 'application/octet-stream',
  }) async {
    final client = _requireClient();
    final bytes = data is Uint8List ? data : Uint8List.fromList(data);
    await _withRetry(
      () => client.putObject(
        _config!.bucket,
        s3Key,
        Stream.value(bytes),
        size: bytes.length,
        metadata: {'content-type': contentType},
      ),
      timeout: _uploadTimeout,
    );
  }

  Future<List<int>> getObject(String s3Key) async {
    final client = _requireClient();
    final stream = await _withRetry(() => client.getObject(_config!.bucket, s3Key));
    return stream.fold<List<int>>(
      [],
      (acc, chunk) => acc..addAll(chunk),
    );
  }

  /// [getObject], but reporting a genuinely absent object as null instead of
  /// throwing, so a caller can tell "not there" from "could not be fetched".
  ///
  /// [getObject] throws for both, which is a trap for any caller that has a
  /// safe default for a missing object: applying that default to a network
  /// blip, a 5xx or a timeout treats an unreachable bucket as an empty one.
  /// A missing `.meta/db-status.json` is exactly this kind of case for
  /// whoever reads it — the browser viewer, not this app, which only ever
  /// writes it — where "fresh bucket, nothing to lose" must not be confused
  /// with a transient failure. Only the 404 family returns null; everything
  /// else throws.
  Future<List<int>?> tryGetObject(String s3Key) async {
    try {
      return await getObject(s3Key);
    } on MinioS3Error catch (e) {
      if (_isNotFound(e)) {
        return null;
      }
      rethrow;
    }
  }

  /// Whether [e] means the object (or bucket) simply is not there, as opposed
  /// to a request that failed for any other reason. Shared by [headObject] and
  /// [tryGetObject] so both draw the line in the same place — real buckets
  /// answer a missing key with a bare 404 as often as with a coded NoSuchKey.
  static bool _isNotFound(MinioS3Error e) {
    final status = e.response?.statusCode;
    final code = e.error?.code;
    return status == 404 || code == 'NoSuchKey' || code == 'NoSuchBucket';
  }

  /// Stream an S3 object directly to [destPath], avoiding loading it into RAM.
  Future<void> downloadToFile(String s3Key, String destPath) async {
    final client = _requireClient();
    final stream = await _withRetry(() => client.getObject(_config!.bucket, s3Key));
    final sink = File(destPath).openWrite();
    try {
      await sink.addStream(stream);
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  /// Stream a gzip-compressed S3 object, decompress it, and write to [destPath].
  /// Never loads the full compressed or decompressed content into RAM.
  Future<void> downloadAndDecompress(String s3Key, String destPath) async {
    final client = _requireClient();
    final compressedStream = await _withRetry(() => client.getObject(_config!.bucket, s3Key));
    final decompressedStream = compressedStream.transform(gzip.decoder);
    final sink = File(destPath).openWrite();
    try {
      await sink.addStream(decompressedStream);
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  Future<S3ObjectMeta?> headObject(String s3Key) async {
    final client = _requireClient();
    try {
      final stat = await _withRetry(() => client.statObject(_config!.bucket, s3Key));
      return S3ObjectMeta(
        key: s3Key,
        etag: stat.etag ?? '',
        lastModified: stat.lastModified ?? DateTime.fromMillisecondsSinceEpoch(0),
        size: stat.size ?? 0,
      );
    } on MinioS3Error catch (e) {
      if (_isNotFound(e)) {
        return null;
      }
      throw S3Exception('S3 error on headObject($s3Key): ${e.message}');
    } on FormatException {
      // minio_new parses Last-Modified with a locale-dependent DateFormat, so
      // it throws on non-English devices (e.g. Danish). Return a far-future
      // date so pull() always considers the remote DB newer and proceeds.
      return S3ObjectMeta(
        key: s3Key,
        etag: '',
        lastModified: DateTime.utc(9999),
        size: 0,
      );
    } catch (e) {
      throw S3Exception('Unexpected error on headObject($s3Key): $e');
    }
  }

  Future<void> putFile(
    String s3Key,
    String filePath, {
    String contentType = 'application/octet-stream',
  }) async {
    final bytes = await File(filePath).readAsBytes();
    await putObject(s3Key, bytes, contentType: contentType);
  }

  /// Stream-gzip a local file directly to S3, never holding the full
  /// (uncompressed or compressed) content in memory. Use for files that may
  /// grow large, e.g. the local SQLite DB backup.
  Future<void> uploadFileGzipped(String s3Key, String filePath) async {
    final client = _requireClient();
    // Rebuild the read stream inside the retried closure — a Stream that
    // already failed partway through can't be replayed from the top.
    await _withRetry(
      () {
        final compressedStream = File(filePath).openRead().transform(gzip.encoder).map(Uint8List.fromList);
        return client.putObject(_config!.bucket, s3Key, compressedStream);
      },
      timeout: _uploadTimeout,
    );
  }

  Future<void> deleteObject(String s3Key) async {
    final client = _requireClient();
    await _withRetry(() => client.removeObject(_config!.bucket, s3Key));
  }

  Future<List<S3ObjectMeta>> listPrefix(String prefix) async {
    final client = _requireClient();
    final result = await _withRetry(() => client.listAllObjectsV2(
      _config!.bucket,
      prefix: prefix,
      recursive: true,
    ));
    final metas = <S3ObjectMeta>[];
    for (final obj in result.objects) {
      final key = obj.key;
      if (key == null) {
        continue;
      }
      metas.add(S3ObjectMeta(
        key: key,
        etag: obj.eTag ?? '',
        lastModified: obj.lastModified ?? DateTime.fromMillisecondsSinceEpoch(0),
        size: obj.size ?? 0,
      ));
    }
    return metas;
  }
}
