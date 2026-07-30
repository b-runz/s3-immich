import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:immich_mobile/infrastructure/ml/image_labeler.dart';

/// Labels images via the Google Cloud Vision REST API. Images larger than
/// [_maxLongEdge] are downscaled first — this reduces upload bandwidth and
/// request latency only. Cloud Vision pricing is per-image-call, not
/// per-pixel or per-byte, so downscaling does not reduce API cost.
class GcvImageLabeler {
  static const _maxLongEdge = 1024;
  static const _maxResults = 10;
  static const _endpoint = 'https://vision.googleapis.com/v1/images:annotate';

  final String _apiKey;
  final http.Client _httpClient;

  GcvImageLabeler({required String apiKey, http.Client? httpClient})
      : _apiKey = apiKey,
        _httpClient = httpClient ?? http.Client();

  Future<List<AssetLabel>> label(File imageFile) async {
    final originalBytes = await imageFile.readAsBytes();
    final content = await _prepareContent(originalBytes);

    final uri = Uri.parse('$_endpoint?key=$_apiKey');
    final response = await _httpClient.post(
      uri,
      headers: {'Content-Type': 'application/json'},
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

  Future<List<int>> _prepareContent(Uint8List originalBytes) async {
    final decoded = await compute(img.decodeImage, originalBytes);
    if (decoded == null) {
      // Let the caller's original bytes go through as-is if decoding fails —
      // Vision can often still process formats the `image` package can't
      // fully decode; worst case the API itself rejects it.
      return originalBytes;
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
