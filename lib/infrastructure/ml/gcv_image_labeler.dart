import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:immich_mobile/infrastructure/ml/image_labeler.dart';
import 'package:immich_mobile/services/gcv/gcv_config.dart';

/// Labels images via the Google Cloud Vision REST API. Images larger than
/// [_maxLongEdge] are downscaled first — this reduces upload bandwidth and
/// request latency only. Cloud Vision pricing is per-image-call, not
/// per-pixel or per-byte, so downscaling does not reduce API cost.
class GcvImageLabeler {
  static const _maxLongEdge = 1024;
  static const _maxResults = 10;
  static const _endpoint = 'https://vision.googleapis.com/v1/images:annotate';
  // Larger than any reasonable still photo — bails out before reading a
  // large file (e.g. a video) fully into memory.
  static const _maxInputBytes = 25 * 1024 * 1024;

  final http.Client _httpClient;
  final Future<GcvConfig?> Function() _loadConfig;
  String? _cachedApiKey;

  GcvImageLabeler({http.Client? httpClient, Future<GcvConfig?> Function()? loadConfig})
      : _httpClient = httpClient ?? http.Client(),
        _loadConfig = loadConfig ?? GcvConfig.load;

  /// Resolves the API key from [GcvConfig], caching a non-empty result so
  /// most calls don't re-hit secure storage. Not caching an empty result
  /// means a key entered after this instance was created (or after a
  /// transient load failure) takes effect on the very next call.
  Future<String> _resolveApiKey() async {
    final cached = _cachedApiKey;
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }
    final config = await _loadConfig();
    final key = config?.apiKey ?? '';
    _cachedApiKey = key;
    return key;
  }

  Future<List<AssetLabel>> label(File imageFile) async {
    final length = await imageFile.length();
    if (length > _maxInputBytes) {
      throw UnsupportedError(
        'File too large for GCV labeling ($length bytes): ${imageFile.path}',
      );
    }

    final originalBytes = await imageFile.readAsBytes();
    final content = await _prepareContent(originalBytes, imageFile.path);
    final apiKey = await _resolveApiKey();

    final uri = Uri.parse(_endpoint);
    final response = await _httpClient.post(
      uri,
      headers: {'Content-Type': 'application/json', 'X-Goog-Api-Key': apiKey},
      body: jsonEncode({
        'requests': [
          {
            'image': {'content': base64Encode(content)},
            'features': [
              {'type': 'LABEL_DETECTION', 'maxResults': _maxResults},
            ],
          },
        ],
      }),
    );

    if (response.statusCode != 200) {
      throw http.ClientException(
        'Vision API returned ${response.statusCode}: ${response.body}',
        uri,
      );
    }

    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final responses = decoded['responses'] as List;
    final first = responses.isNotEmpty ? responses[0] as Map<String, dynamic> : <String, dynamic>{};

    if (first.containsKey('error')) {
      final error = first['error'] as Map<String, dynamic>;
      throw Exception('Vision API error: ${error['message']}');
    }

    final annotations = (first['labelAnnotations'] as List?) ?? const [];
    return annotations.map((a) {
      final map = a as Map<String, dynamic>;
      return AssetLabel(
        label: map['description'] as String,
        confidence: (map['score'] as num).toDouble(),
        source: LabelSource.imageLabeler,
      );
    }).toList();
  }

  Future<List<int>> _prepareContent(Uint8List originalBytes, String path) async {
    img.Image? decoded;
    try {
      decoded = await compute(img.decodeImage, originalBytes);
    } catch (_) {
      // The `image` package's format sniffers can throw (e.g. RangeError)
      // on malformed input rather than returning null — normalize any
      // decode failure to a FormatException so callers get one consistent
      // signal instead of silently forwarding undecodable bytes.
      decoded = null;
    }
    if (decoded == null) {
      throw FormatException('Could not decode image for GCV labeling: $path');
    }

    final longEdge = decoded.width >= decoded.height ? decoded.width : decoded.height;
    if (longEdge <= _maxLongEdge) {
      return originalBytes;
    }

    final resized = decoded.width >= decoded.height
        ? img.copyResize(decoded, width: _maxLongEdge)
        : img.copyResize(decoded, height: _maxLongEdge);
    return img.encodeJpg(resized, quality: 85);
  }

  Future<void> close() async {
    _httpClient.close();
  }
}
