import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/services/gcv/gcv_config.dart';

void main() {
  group('GcvConfig', () {
    test('round-trips through JSON preserving the api key', () {
      const config = GcvConfig(apiKey: 'AIzaSyExampleKeyForTests1234567890');
      final restored = GcvConfig.fromJson(config.toJson());
      expect(restored.apiKey, config.apiKey);
    });

    test('toJson produces exactly one field', () {
      const config = GcvConfig(apiKey: 'some-key');
      expect(config.toJson(), {'apiKey': 'some-key'});
    });
  });
}
