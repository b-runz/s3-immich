import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:immich_mobile/infrastructure/ml/gcv_image_labeler.dart';
import 'package:immich_mobile/infrastructure/ml/image_labeler.dart';
import 'package:immich_mobile/services/gcv/gcv_config.dart';

Uint8List _jpegBytes(int width, int height) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(120, 60, 200));
  return Uint8List.fromList(img.encodeJpg(image, quality: 85));
}

void main() {
  group('GcvImageLabeler', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('gcv_labeler_test_');
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    test('parses labelAnnotations into AssetLabel with source imageLabeler', () async {
      final file = File('${tempDir.path}/small.jpg')..writeAsBytesSync(_jpegBytes(200, 100));

      final labeler = GcvImageLabeler(
        loadConfig: () async => const GcvConfig(apiKey: 'test-key'),
        httpClient: MockClient((request) async {
          expect(request.headers['X-Goog-Api-Key'], 'test-key');
          expect(request.url.toString(), contains('images:annotate'));
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final requests = body['requests'] as List;
          final features = (requests[0] as Map<String, dynamic>)['features'] as List;
          expect((features[0] as Map<String, dynamic>)['type'], 'LABEL_DETECTION');
          expect((features[0] as Map<String, dynamic>)['maxResults'], 10);

          return http.Response(
            jsonEncode({
              'responses': [
                {
                  'labelAnnotations': [
                    {'description': 'Dog', 'score': 0.91},
                    {'description': 'Pet', 'score': 0.55},
                  ],
                },
              ],
            }),
            200,
          );
        }),
      );

      final labels = await labeler.label(file);

      expect(labels.length, 2);
      expect(labels[0].label, 'Dog');
      expect(labels[0].confidence, closeTo(0.91, 0.0001));
      expect(labels[0].source, LabelSource.imageLabeler);
      expect(labels[1].label, 'Pet');
    });

    test('throws on a non-200 response', () async {
      final file = File('${tempDir.path}/small.jpg')..writeAsBytesSync(_jpegBytes(200, 100));

      final labeler = GcvImageLabeler(
        loadConfig: () async => const GcvConfig(apiKey: 'bad-key'),
        httpClient: MockClient((_) async => http.Response('Forbidden', 403)),
      );

      await expectLater(labeler.label(file), throwsA(anything));
    });

    test('throws on a Vision API error payload', () async {
      final file = File('${tempDir.path}/small.jpg')..writeAsBytesSync(_jpegBytes(200, 100));

      final labeler = GcvImageLabeler(
        loadConfig: () async => const GcvConfig(apiKey: 'test-key'),
        httpClient: MockClient((_) async => http.Response(
              jsonEncode({
                'responses': [
                  {
                    'error': {'code': 3, 'message': 'Bad image data.'},
                  },
                ],
              }),
              200,
            )),
      );

      await expectLater(labeler.label(file), throwsA(anything));
    });

    test('downscales an image larger than 1024px on its long edge', () async {
      final file = File('${tempDir.path}/large.jpg')..writeAsBytesSync(_jpegBytes(2048, 1024));
      Uint8List? sentContentBytes;

      final labeler = GcvImageLabeler(
        loadConfig: () async => const GcvConfig(apiKey: 'test-key'),
        httpClient: MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final requests = body['requests'] as List;
          final content = (requests[0] as Map<String, dynamic>)['image']['content'] as String;
          sentContentBytes = base64Decode(content);
          return http.Response(jsonEncode({'responses': [{'labelAnnotations': []}]}), 200);
        }),
      );

      await labeler.label(file);

      final decoded = img.decodeImage(sentContentBytes!)!;
      expect(decoded.width, 1024);
      expect(decoded.height, 512);
    });

    test('does not upscale an image already at or below 1024px', () async {
      final file = File('${tempDir.path}/small.jpg')..writeAsBytesSync(_jpegBytes(200, 100));
      Uint8List? sentContentBytes;

      final labeler = GcvImageLabeler(
        loadConfig: () async => const GcvConfig(apiKey: 'test-key'),
        httpClient: MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final requests = body['requests'] as List;
          final content = (requests[0] as Map<String, dynamic>)['image']['content'] as String;
          sentContentBytes = base64Decode(content);
          return http.Response(jsonEncode({'responses': [{'labelAnnotations': []}]}), 200);
        }),
      );

      await labeler.label(file);

      final decoded = img.decodeImage(sentContentBytes!)!;
      expect(decoded.width, 200);
      expect(decoded.height, 100);
    });

    test('caches the resolved API key across multiple label() calls', () async {
      final file = File('${tempDir.path}/small.jpg')..writeAsBytesSync(_jpegBytes(200, 100));
      int loadCalls = 0;

      final labeler = GcvImageLabeler(
        loadConfig: () async {
          loadCalls++;
          return const GcvConfig(apiKey: 'cached-key');
        },
        httpClient: MockClient((request) async {
          expect(request.headers['X-Goog-Api-Key'], 'cached-key');
          return http.Response(jsonEncode({'responses': [{'labelAnnotations': []}]}), 200);
        }),
      );

      await labeler.label(file);
      await labeler.label(file);

      expect(loadCalls, 1);
    });

    test('throws without reading the file when it exceeds the size ceiling', () async {
      final file = File('${tempDir.path}/huge.bin');
      // 26 MB of zeros — larger than the 25 MB ceiling, cheap to write in a test.
      file.writeAsBytesSync(Uint8List(26 * 1024 * 1024));
      bool networkHit = false;

      final labeler = GcvImageLabeler(
        loadConfig: () async => const GcvConfig(apiKey: 'test-key'),
        httpClient: MockClient((_) async {
          networkHit = true;
          return http.Response(jsonEncode({'responses': [{'labelAnnotations': []}]}), 200);
        }),
      );

      await expectLater(labeler.label(file), throwsA(isA<UnsupportedError>()));
      expect(networkHit, isFalse);
    });

    test('throws on undecodable content instead of forwarding raw bytes', () async {
      final file = File('${tempDir.path}/not_an_image.bin')
        ..writeAsBytesSync(Uint8List.fromList([1, 2, 3, 4, 5]));

      final labeler = GcvImageLabeler(
        loadConfig: () async => const GcvConfig(apiKey: 'test-key'),
        httpClient: MockClient((_) async => throw Exception('should not hit network')),
      );

      await expectLater(labeler.label(file), throwsA(isA<FormatException>()));
    });
  });
}
