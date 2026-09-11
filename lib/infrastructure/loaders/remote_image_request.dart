part of 'image_request.dart';

class RemoteImageRequest extends ImageRequest {
  final String uri;

  RemoteImageRequest({required this.uri});

  @override
  Future<ImageInfo?> load(ImageDecoderCallback decode, {double scale = 1.0}) async {
    if (_isCancelled) return null;

    if (uri.startsWith('.thumbs/')) {
      return _loadFromCache(scale);
    }
    return _loadFromS3(scale);
  }

  @override
  Future<ui.Codec?> loadCodec() async {
    if (_isCancelled) return null;

    if (uri.startsWith('.thumbs/')) {
      return _codecFromCache();
    }
    return _codecFromS3();
  }

  @override
  Future<void> _onCancelled() {
    return remoteImageApi.cancelRequest(requestId);
  }

  // --- thumbnail path (disk cache → Dart decoder) ---

  Future<ImageInfo?> _loadFromCache(double scale) async {
    final cache = ThumbnailCacheService.instance;
    if (cache == null) return null;

    final Uint8List bytes;
    try {
      bytes = await cache.getOrFetch(uri);
    } on ThumbnailFetchException catch (e) {
      reportThumbnailFetchFailure(e);
      return null;
    } catch (_) {
      return null;
    }
    if (_isCancelled) return null;

    final frame = await _fromEncodedPlatformBytes(bytes);
    return frame == null ? null : ImageInfo(image: frame.image, scale: scale);
  }

  Future<ui.Codec?> _codecFromCache() async {
    final cache = ThumbnailCacheService.instance;
    if (cache == null) return null;

    final Uint8List bytes;
    try {
      bytes = await cache.getOrFetch(uri);
    } on ThumbnailFetchException catch (e) {
      reportThumbnailFetchFailure(e);
      return null;
    } catch (_) {
      return null;
    }
    if (_isCancelled) return null;

    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    if (_isCancelled) {
      buffer.dispose();
      return null;
    }
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    buffer.dispose();
    if (_isCancelled) {
      descriptor.dispose();
      return null;
    }
    final codec = await descriptor.instantiateCodec();
    if (_isCancelled) {
      descriptor.dispose();
      codec.dispose();
      return null;
    }
    return codec;
  }

  // --- original path (S3 via Dart/Minio, same transport as thumbnails) ---

  Future<ImageInfo?> _loadFromS3(double scale) async {
    final s3 = S3Service.global;
    if (s3 == null || !s3.isConfigured) return null;
    final List<int> bytes;
    try {
      bytes = await s3.getObject(uri);
    } on MinioS3Error catch (e) {
      _reportS3FetchFailure(uri, e);
      return null;
    } catch (_) {
      return null;
    }
    if (_isCancelled) return null;
    final uint8Bytes = bytes is Uint8List ? bytes as Uint8List : Uint8List.fromList(bytes);
    final frame = await _fromEncodedPlatformBytes(uint8Bytes);
    return frame == null ? null : ImageInfo(image: frame.image, scale: scale);
  }

  Future<ui.Codec?> _codecFromS3() async {
    final s3 = S3Service.global;
    if (s3 == null || !s3.isConfigured) return null;
    final List<int> bytes;
    try {
      bytes = await s3.getObject(uri);
    } on MinioS3Error catch (e) {
      _reportS3FetchFailure(uri, e);
      return null;
    } catch (_) {
      return null;
    }
    if (_isCancelled) return null;
    final uint8Bytes = bytes is Uint8List ? bytes as Uint8List : Uint8List.fromList(bytes);
    final buffer = await ui.ImmutableBuffer.fromUint8List(uint8Bytes);
    if (_isCancelled) {
      buffer.dispose();
      return null;
    }
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    buffer.dispose();
    if (_isCancelled) {
      descriptor.dispose();
      return null;
    }
    final codec = await descriptor.instantiateCodec();
    if (_isCancelled) {
      descriptor.dispose();
      codec.dispose();
      return null;
    }
    return codec;
  }

  /// Fire-and-forget: tells [GallerySyncService] about a proven-absent S3
  /// object so it can drop the local row for an asset deleted out-of-band
  /// (e.g. from `s3-web-view`). Never awaited by the caller — reporting the
  /// failure must not add latency to an image load that is already
  /// returning `null`.
  ///
  /// [statusCodeForS3FetchFailure] draws the line on which errors count;
  /// this only calls [GallerySyncService.handleFetchFailure] when it
  /// returns non-null.
  void _reportS3FetchFailure(String remoteKey, MinioS3Error e) {
    final statusCode = statusCodeForS3FetchFailure(e);
    if (statusCode == null) return;
    unawaited(GallerySyncService.instance?.handleFetchFailure(remoteKey, statusCode));
  }

  // --- original path (presign → native remoteImageApi, kept for reference) ---

  Future<ImageInfo?> _loadFromNative(double scale) async {
    final s3 = S3Service.global;
    if (s3 == null || !s3.isConfigured) return null;
    final presignedUrl = await s3.presignGet(uri);
    if (_isCancelled) return null;

    final info = await remoteImageApi.requestImage(presignedUrl, requestId: requestId, preferEncoded: false);
    final frame = switch (info) {
      {'pointer': int pointer, 'length': int length} => await _fromEncodedPlatformImage(pointer, length),
      {'pointer': int pointer, 'width': int width, 'height': int height, 'rowBytes': int rowBytes} =>
        await _fromDecodedPlatformImage(pointer, width, height, rowBytes),
      _ => null,
    };
    return frame == null ? null : ImageInfo(image: frame.image, scale: scale);
  }

  Future<ui.Codec?> _codecFromNative() async {
    final s3 = S3Service.global;
    if (s3 == null || !s3.isConfigured) return null;
    final presignedUrl = await s3.presignGet(uri);
    if (_isCancelled) return null;

    final info = await remoteImageApi.requestImage(presignedUrl, requestId: requestId, preferEncoded: true);
    if (info == null) return null;

    final (codec, _) = await _codecFromEncodedPlatformImage(info['pointer']!, info['length']!) ?? (null, null);
    return codec;
  }

  // --- helper: decode raw Dart bytes to a FrameInfo ---

  Future<ui.FrameInfo?> _fromEncodedPlatformBytes(Uint8List bytes) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    if (_isCancelled) {
      buffer.dispose();
      return null;
    }
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    buffer.dispose();
    if (_isCancelled) {
      descriptor.dispose();
      return null;
    }
    final codec = await descriptor.instantiateCodec();
    if (_isCancelled) {
      descriptor.dispose();
      codec.dispose();
      return null;
    }
    final frame = await codec.getNextFrame();
    descriptor.dispose();
    codec.dispose();
    if (_isCancelled) {
      frame.image.dispose();
      return null;
    }
    return frame;
  }
}

/// Whether [e] is proof S3 no longer has the object it was asked for, and if
/// so, the HTTP status code that proves it — for
/// [GallerySyncService.handleFetchFailure]'s contract, which only accepts a
/// real `404` (2026-09-11: narrowed from `404`/`403` — see
/// [statusCodeForS3FetchFailure]'s own doc comment).
///
/// Extracted as a standalone function (rather than left inline in
/// [RemoteImageRequest]) so the decision of "which error counts, and with
/// what status code" can be unit-tested without instantiating
/// [RemoteImageRequest] itself, which needs Flutter's image-decoding
/// pipeline (`dart:ui`) to construct.
///
/// Mirrors `S3Service._isNotFound`'s status/code extraction
/// (`e.response?.statusCode` / `e.error?.code`), but narrower: `_isNotFound`
/// treats a coded `NoSuchKey`/`NoSuchBucket` as absence proof even without a
/// `404` status, because it only needs a boolean. This function needs an
/// actual status code to hand to [GallerySyncService.handleFetchFailure], so
/// a coded-but-statusless `NoSuchKey` is mapped to `404` (the status that
/// code always accompanies on a real bucket) rather than invented for a
/// status [e.response] never reported. `NoSuchBucket` is deliberately not
/// mapped this way any more — see the doc comment below.
///
/// Only `404` ever comes back — anything else (a `403`, a `5xx`, or a
/// `MinioS3Error` with no recognizable not-found signal at all) returns
/// `null`, and the caller must not report it as a fetch failure.
/// The thumbnail counterpart of `RemoteImageRequest._reportS3FetchFailure`,
/// shared by every thumbnail loader: `RemoteImageRequest`'s cache path and
/// `S3ThumbnailProvider`, which the timeline uses for remote-only rows.
/// Thumbnails are fetched by `ThumbnailCacheService` over a presigned HTTP
/// GET rather than through `S3Service`, so their failures never were
/// `MinioS3Error`s and, until 2026-09-10, were swallowed whole — a row whose
/// thumbnail 404'd stayed as a black tile forever, even though the thumbnail
/// is the fetch that actually happens for every asset in the timeline. Same
/// 404-only line as the original path (rule 7:
/// [GallerySyncService.handleFetchFailure]), and reported under the asset's
/// own key, not the `.thumbs/` one. Fire-and-forget, like the original path.
void reportThumbnailFetchFailure(ThumbnailFetchException e) {
  final statusCode = statusCodeForThumbnailFetchFailure(e);
  final remoteKey = remoteKeyForThumbnailUri(e.s3Key);
  if (statusCode == null || remoteKey == null) return;
  unawaited(GallerySyncService.instance?.handleFetchFailure(remoteKey, statusCode));
}

/// `.thumbs/{remote_key}` -> `{remote_key}`; `null` for anything that is not
/// a thumbnail key (the original path reports under its own key already).
String? remoteKeyForThumbnailUri(String uri) {
  const prefix = '.thumbs/';
  if (!uri.startsWith(prefix) || uri.length == prefix.length) return null;
  return uri.substring(prefix.length);
}

/// Same contract as [statusCodeForS3FetchFailure], for the thumbnail path:
/// only a bare `404` is proof of absence. A `403` describes the credentials
/// used for the presigned GET, not the object, so it — like everything else
/// — is `null` and must not be reported (2026-09-11: reporting it would let
/// [GallerySyncService.handleFetchFailure] write a durable tombstone and
/// mark the database dirty over a permissions problem, turning a rotated
/// key or clock-skewed presign into permanent, propagated metadata loss).
int? statusCodeForThumbnailFetchFailure(ThumbnailFetchException e) {
  final status = e.statusCode;
  return status == 404 ? status : null;
}

/// Only a bare `404` or a coded `NoSuchKey` proves *this object* is absent.
/// `403` and `NoSuchBucket` are no longer proof (2026-09-11): a `403`
/// describes the credentials — a rotated key, a bucket-policy change, a
/// clock-skewed presign — not the object, and `NoSuchBucket` says nothing
/// about any one object, only that the whole bucket cannot be reached right
/// now. Since [GallerySyncService.handleFetchFailure] now writes a durable
/// `deleted_asset` tombstone and marks the database dirty, treating either
/// as absence would turn a credentials or bucket misconfiguration into
/// permanent, propagated data loss as the user scrolls. Matches the line
/// `FaceVectorHydrationService._isObjectAbsent` already draws (spec
/// 2026-09-09).
int? statusCodeForS3FetchFailure(MinioS3Error e) {
  final status = e.response?.statusCode;
  if (status == 404) return status;

  final code = e.error?.code;
  if (code == 'NoSuchKey') return 404;

  return null;
}
