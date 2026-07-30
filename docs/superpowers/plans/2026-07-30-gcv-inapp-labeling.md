# In-app Google Cloud Vision Labeling Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** New photo uploads get labeled by Google Cloud Vision instead of on-device ML Kit, matching the label vocabulary already used for the offline-relabeled historical library.

**Architecture:** A new `GcvConfig` (secure-storage credential, mirrors `S3Config`) and `GcvImageLabeler` (downscales, calls the Vision REST API) replace `OnDeviceImageLabeler` inside `MlWorkerService`. The API key is collected as a second required field on the existing first-launch `S3SetupPage`, loaded once at app bootstrap in `main.dart` (mirroring how `S3Service.global` is bootstrapped), and threaded into `MlWorkerService` via a new Riverpod provider. A companion fix in the offline Python tool (`takeout-importer/migrate.py`) makes it write to the same gzip-compressed S3 key the app actually reads, fixing a mismatch found during this session's debugging.

**Tech Stack:** Flutter/Dart, `flutter_secure_storage`, `http` (REST calls, already a dependency), `image` package (JPEG decode/resize/encode, already a dependency), Riverpod (`hooks_riverpod`), Python 3 stdlib `gzip`.

## Global Constraints

- Spec: `docs/superpowers/specs/2026-07-30-gcv-inapp-labeling-design.md` — read it first for full rationale.
- GCV is a hard requirement for new-upload labeling — **no on-device ML Kit fallback**. `OnDeviceImageLabeler` and the `google_mlkit_image_labeling`/`google_mlkit_object_detection` pubspec dependencies are removed entirely (confirmed via grep: referenced only in `ml_worker.service.dart`, `image_labeler.dart`, `ml_worker.provider.dart`).
- No new retry/backoff logic for GCV calls — rely on `MlWorkerService`'s existing per-asset try/catch and the `labels_processed` flag, which already cause `local_photo_watcher.service.dart` to re-enqueue on the next scan after any failure.
- New labels use `source: LabelSource.imageLabeler` — **not** a new distinct source value — matching the offline tool's convention (`db_builder.py` always writes `source='imageLabeler'`; `ram_relabel.py` does a blanket `DELETE ... WHERE source = 'imageLabeler'` before relabeling, treating that value as "current default image-label output," not "literally ML Kit").
- Downscale to a 1024px long edge before sending to GCV (never upscale smaller images), JPEG quality 85 — bandwidth/latency optimization only. **This does not reduce GCV API cost** (Cloud Vision pricing is per-image-call, not per-pixel/byte) — don't describe it as a cost saving anywhere (docs, comments, commit messages).
- `LABEL_DETECTION` feature, `maxResults: 10`, no client-side confidence threshold (Vision's own result set is the limiter, matching the offline tool).
- No new `TakeoutConfig`-style config file needed for the GCV API key on-device — it's stored via `flutter_secure_storage` + a Drift `StoreKey` backup copy, mirroring `S3Config` exactly.
- New `StoreKey` entry: `gcvApiKeyJson<String>._(2002)` (next free id after `s3ConfigJson<String>._(2000)` and `dbLastSyncTime<String>._(2001)`).
- No committed test suite beyond what's specified per task below (mocked HTTP checks, pure-function checks) — no live network calls in tests, no `.venv`/device-dependent tests committed.
- The `takeout-importer/migrate.py` fix only touches the tracked repo file — the user's separate untracked WSL copy is explicitly out of scope.
- All file paths below are relative to the repo root.

---

### Task 1: `GcvConfig` credential storage

**Files:**
- Create: `lib/services/gcv/gcv_config.dart`
- Create: `lib/services/gcv/gcv_config_provider.dart`
- Modify: `lib/domain/models/store.model.dart`
- Test: `test/services/gcv/gcv_config_test.dart`

**Interfaces:**
- Consumes: nothing from other tasks.
- Produces: `class GcvConfig { final String apiKey; const GcvConfig({required this.apiKey}); Map<String, dynamic> toJson(); factory GcvConfig.fromJson(Map<String, dynamic> json); static Future<GcvConfig?> load(); Future<void> save(); static Future<void> clear(); }`. `final gcvApiKeyProvider = Provider<String>((ref) => throw UnimplementedError(...));` — a stub, overridden in Task 3's `main.dart` change. Later tasks (3, 4) rely on this exact class/provider shape.

- [ ] **Step 1: Write the failing test**

Create `test/services/gcv/gcv_config_test.dart`:

```dart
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
```

- [ ] **Step 2: Run test to verify it fails**

Run: `flutter test test/services/gcv/gcv_config_test.dart`
Expected: FAIL — `Error: Couldn't resolve the package 'immich_mobile'... gcv_config.dart` (file doesn't exist yet).

- [ ] **Step 3: Write `GcvConfig`**

Create `lib/services/gcv/gcv_config.dart`:

```dart
import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';

class GcvConfig {
  final String apiKey;

  const GcvConfig({required this.apiKey});

  Map<String, dynamic> toJson() => {'apiKey': apiKey};

  factory GcvConfig.fromJson(Map<String, dynamic> json) =>
      GcvConfig(apiKey: json['apiKey'] as String);

  static const _storageKey = 'gcv_config_v1';

  // Same rationale as S3Config: encryptedSharedPreferences avoids per-entry
  // Keystore keys some Android OEMs silently invalidate after long
  // inactivity or a lock-screen change.
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  );

  static Future<GcvConfig?> load() async {
    // 1. Primary: durable secure storage.
    try {
      final raw = await _storage.read(key: _storageKey);
      if (raw != null) {
        return GcvConfig.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      }
    } catch (_) {}

    // 2. Secondary: Drift DB copy (survives Keystore wipes; written on every save()).
    try {
      final json = StoreService.I.tryGet(StoreKey.gcvApiKeyJson);
      if (json != null) {
        final config = GcvConfig.fromJson(jsonDecode(json) as Map<String, dynamic>);
        try { await _storage.write(key: _storageKey, value: json); } catch (_) {}
        return config;
      }
    } catch (_) {}

    return null;
  }

  Future<void> save() async {
    final json = jsonEncode(toJson());
    try {
      await _storage.write(key: _storageKey, value: json);
    } catch (_) {}
    try {
      await StoreService.I.put(StoreKey.gcvApiKeyJson, json);
    } catch (_) {}
  }

  static Future<void> clear() async {
    try { await _storage.delete(key: _storageKey); } catch (_) {}
    try { await StoreService.I.delete(StoreKey.gcvApiKeyJson); } catch (_) {}
  }
}
```

Create `lib/services/gcv/gcv_config_provider.dart`:

```dart
import 'package:hooks_riverpod/hooks_riverpod.dart';

final gcvApiKeyProvider = Provider<String>((ref) {
  throw UnimplementedError('gcvApiKeyProvider must be overridden in main.dart');
});
```

Open `lib/domain/models/store.model.dart`, find the line `dbLastSyncTime<String>._(2001),` and add immediately after it:

```dart
  gcvApiKeyJson<String>._(2002),
```

- [ ] **Step 4: Run test to verify it passes**

Run: `flutter test test/services/gcv/gcv_config_test.dart`
Expected: `00:0X +2: All tests passed!`

- [ ] **Step 5: Commit**

```bash
git add lib/services/gcv/gcv_config.dart lib/services/gcv/gcv_config_provider.dart lib/domain/models/store.model.dart test/services/gcv/gcv_config_test.dart
git commit -m "feat: add GcvConfig secure credential storage"
```

---

### Task 2: `GcvImageLabeler` — downscale + Vision API call

**Files:**
- Create: `lib/infrastructure/ml/gcv_image_labeler.dart`
- Test: `test/infrastructure/ml/gcv_image_labeler_test.dart`

**Interfaces:**
- Consumes: `AssetLabel`, `LabelSource` from `lib/infrastructure/ml/image_labeler.dart` (unchanged, existing types — `AssetLabel({required label, required confidence, required source, boundingBox})`, `LabelSource.imageLabeler`).
- Produces: `class GcvImageLabeler { GcvImageLabeler({required String apiKey, http.Client? httpClient}); Future<List<AssetLabel>> label(File imageFile); Future<void> close(); }`. Task 3 constructs this with the real API key and wires it into `MlWorkerService` in place of `OnDeviceImageLabeler`.

- [ ] **Step 1: Write the failing tests**

Create `test/infrastructure/ml/gcv_image_labeler_test.dart`:

```dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:immich_mobile/infrastructure/ml/gcv_image_labeler.dart';
import 'package:immich_mobile/infrastructure/ml/image_labeler.dart';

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
        apiKey: 'test-key',
        httpClient: MockClient((request) async {
          expect(request.url.toString(), contains('key=test-key'));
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
        apiKey: 'bad-key',
        httpClient: MockClient((_) async => http.Response('Forbidden', 403)),
      );

      await expectLater(labeler.label(file), throwsA(anything));
    });

    test('throws on a Vision API error payload', () async {
      final file = File('${tempDir.path}/small.jpg')..writeAsBytesSync(_jpegBytes(200, 100));

      final labeler = GcvImageLabeler(
        apiKey: 'test-key',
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
        apiKey: 'test-key',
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
        apiKey: 'test-key',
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
  });
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `flutter test test/infrastructure/ml/gcv_image_labeler_test.dart`
Expected: FAIL — `gcv_image_labeler.dart` doesn't exist yet.

- [ ] **Step 3: Write `GcvImageLabeler`**

Create `lib/infrastructure/ml/gcv_image_labeler.dart`:

```dart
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
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `flutter test test/infrastructure/ml/gcv_image_labeler_test.dart`
Expected: `00:0X +5: All tests passed!`

- [ ] **Step 5: Commit**

```bash
git add lib/infrastructure/ml/gcv_image_labeler.dart test/infrastructure/ml/gcv_image_labeler_test.dart
git commit -m "feat: add GcvImageLabeler with downscale-before-upload"
```

---

### Task 3: Wire `GcvImageLabeler` into the app, remove ML Kit labeling

**Files:**
- Modify: `lib/infrastructure/ml/image_labeler.dart`
- Modify: `lib/infrastructure/ml/ml_worker.service.dart`
- Modify: `lib/providers/infrastructure/ml_worker.provider.dart`
- Modify: `lib/main.dart`
- Modify: `pubspec.yaml`

**Interfaces:**
- Consumes: `GcvImageLabeler` and its `label()`/`close()` methods (Task 2); `gcvApiKeyProvider` (Task 1); `GcvConfig.load()` (Task 1).
- Produces: `MlWorkerService`'s `_imageLabeler` field is now typed `GcvImageLabeler`. No change to `MlWorkerService`'s public API (`enqueue`, `start`, `stop`, `progress`, `dispose`) — later tasks don't need to know about this change.

- [ ] **Step 1: Remove `OnDeviceImageLabeler` from `image_labeler.dart`**

Open `lib/infrastructure/ml/image_labeler.dart`. Replace the entire file contents with:

```dart
import 'package:flutter/widgets.dart' show Rect;

enum LabelSource { imageLabeler, objectDetector, custom }

class AssetLabel {
  final String label;
  final double confidence;
  final LabelSource source;
  final Rect? boundingBox;

  const AssetLabel({
    required this.label,
    required this.confidence,
    required this.source,
    this.boundingBox,
  });
}
```

(This removes the `OnDeviceImageLabeler` class and its two `google_mlkit_*` imports. `AssetLabel`/`LabelSource` are unchanged — `LabelSource.objectDetector`/`custom` stay defined for historical rows and `DocumentClassifier`'s labels, even though nothing produces `objectDetector` going forward.)

- [ ] **Step 2: Update `MlWorkerService`'s field type**

In `lib/infrastructure/ml/ml_worker.service.dart`:

Replace the import:
```dart
import 'package:immich_mobile/infrastructure/ml/image_labeler.dart';
```
with:
```dart
import 'package:immich_mobile/infrastructure/ml/gcv_image_labeler.dart';
```

Replace the field declaration:
```dart
  final OnDeviceImageLabeler _imageLabeler;
```
with:
```dart
  final GcvImageLabeler _imageLabeler;
```

Replace the constructor parameter type (in the constructor's positional parameter list, currently `this._imageLabeler,` with no explicit type annotation needed — Dart infers it from the field — so no further change is needed there). No other line in this file references `OnDeviceImageLabeler` or the type name directly; the rest of `_drain()` (`_imageLabeler.label(imageFile)`) and `dispose()` (`await _imageLabeler.close();`) already call methods that exist identically on `GcvImageLabeler`.

- [ ] **Step 3: Wire the provider**

Replace the full contents of `lib/providers/infrastructure/ml_worker.provider.dart`:

```dart
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/infrastructure/ml/face_detector.dart';
import 'package:immich_mobile/infrastructure/ml/face_embedder.dart';
import 'package:immich_mobile/infrastructure/ml/gcv_image_labeler.dart';
import 'package:immich_mobile/infrastructure/ml/ml_worker.service.dart';
import 'package:immich_mobile/infrastructure/ml/ocr_ml_schema.dart';
import 'package:immich_mobile/infrastructure/ml/text_recognizer.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_face_ml.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/asset_label.repository.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/services/gcv/gcv_config_provider.dart';
import 'package:immich_mobile/services/s3/s3_service_provider.dart';

final mlWorkerServiceProvider = Provider<MlWorkerService>((ref) {
  final db = ref.watch(driftProvider);
  final s3 = ref.watch(s3ServiceProvider);
  final gcvApiKey = ref.watch(gcvApiKeyProvider);
  final faceRepo = AssetFaceMlRepository(db);
  final labelRepo = AssetLabelRepository(db);
  // ignore: discarded_futures
  OcrMlSchema.ensureSchema(db);
  final embedder = OnDeviceFaceEmbedder();
  // ignore: discarded_futures
  embedder.init();
  final service = MlWorkerService(
    OnDeviceFaceDetector(),
    embedder,
    faceRepo,
    OnDeviceTextRecognizer(),
    GcvImageLabeler(apiKey: gcvApiKey),
    labelRepo,
    db,
    s3,
  );
  ref.onDispose(() => service.dispose());
  return service;
});
```

- [ ] **Step 4: Bootstrap the API key in `main.dart`**

Open `lib/main.dart`. Immediately after this existing block:

```dart
    final s3Service = S3Service();
    await s3Service.loadFromStorage();
    S3Service.global = s3Service;
```

add:

```dart
    final gcvConfig = await GcvConfig.load();
    final gcvApiKey = gcvConfig?.apiKey ?? '';
```

(An empty-string fallback keeps `main.dart` from crashing if this runs before `SplashScreenPage`'s gate — Task 4 — has ever redirected the user to enter one; the gate is what guarantees a real key is present by the time any photo actually reaches `MlWorkerService`.)

Add the import near the other service imports at the top of the file:
```dart
import 'package:immich_mobile/services/gcv/gcv_config.dart';
```
and:
```dart
import 'package:immich_mobile/services/gcv/gcv_config_provider.dart';
```

Then find the `ProviderScope` overrides list:
```dart
    runApp(ProviderScope(
      overrides: [
        driftProvider.overrideWith(driftOverride(drift)),
        s3ServiceProvider.overrideWithValue(s3Service),
      ],
      child: const MainWidget(),
    ));
```
and add one more entry:
```dart
    runApp(ProviderScope(
      overrides: [
        driftProvider.overrideWith(driftOverride(drift)),
        s3ServiceProvider.overrideWithValue(s3Service),
        gcvApiKeyProvider.overrideWithValue(gcvApiKey),
      ],
      child: const MainWidget(),
    ));
```

- [ ] **Step 5: Remove the ML Kit dependencies**

In `pubspec.yaml`, delete these two lines:
```yaml
  google_mlkit_image_labeling: ^0.13.0
  google_mlkit_object_detection: ^0.14.0
```
(`google_mlkit_face_detection` and `google_mlkit_text_recognition` stay — face detection and OCR are unchanged and out of scope.)

Run: `flutter pub get`
Expected: completes without error, `pubspec.lock` updates to drop both packages.

- [ ] **Step 6: Verify the app still analyzes and compiles cleanly**

Run: `flutter analyze lib/infrastructure/ml/ lib/providers/infrastructure/ml_worker.provider.dart lib/main.dart`
Expected: no errors (warnings pre-existing elsewhere in the repo are not this task's concern — only check that no new errors reference `OnDeviceImageLabeler`, `google_mlkit_image_labeling`, or `google_mlkit_object_detection`).

Run: `flutter test test/infrastructure/ml/gcv_image_labeler_test.dart test/services/gcv/gcv_config_test.dart`
Expected: both still pass (this task doesn't change either file, but confirms nothing in the wiring broke compilation of the test targets).

- [ ] **Step 7: Commit**

```bash
git add lib/infrastructure/ml/image_labeler.dart lib/infrastructure/ml/ml_worker.service.dart lib/providers/infrastructure/ml_worker.provider.dart lib/main.dart pubspec.yaml pubspec.lock
git commit -m "feat: replace on-device ML Kit labeling with Google Cloud Vision"
```

---

### Task 4: Require the GCV API key at setup, gate app launch on it

**Files:**
- Modify: `lib/presentation/pages/s3_setup/s3_setup.page.dart`
- Modify: `lib/pages/common/splash_screen.page.dart`

**Interfaces:**
- Consumes: `GcvConfig` (Task 1) — `GcvConfig(apiKey: ...).save()`, `GcvConfig.load()`.
- Produces: nothing new consumed by later tasks — this is the last app-facing task.

- [ ] **Step 1: Add the required field to `S3SetupPage`**

Open `lib/presentation/pages/s3_setup/s3_setup.page.dart`.

Add the import:
```dart
import 'package:immich_mobile/services/gcv/gcv_config.dart';
```

Add a new controller alongside the existing ones:
```dart
  final _gcvApiKeyCtrl = TextEditingController();
```

Add it to the `dispose()` loop's list:
```dart
  void dispose() {
    for (final c in [
      _endpointCtrl,
      _bucketCtrl,
      _regionCtrl,
      _accessKeyCtrl,
      _secretKeyCtrl,
      _prefixCtrl,
      _gcvApiKeyCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }
```

In `_save()`, after the existing `await ref.read(s3ServiceProvider).configure(config);` line, add:
```dart
      await GcvConfig(apiKey: _gcvApiKeyCtrl.text.trim()).save();
```

In `build()`'s field list, add a new required field after the `Prefix (optional)` field:
```dart
            _field('Prefix (optional)', _prefixCtrl),
            _field(
              'Google Cloud Vision API Key',
              _gcvApiKeyCtrl,
              required: true,
              obscure: true,
            ),
```

- [ ] **Step 2: Gate app launch on GCV being configured**

Open `lib/pages/common/splash_screen.page.dart`.

Add the import:
```dart
import 'package:immich_mobile/services/gcv/gcv_config.dart';
```

Replace:
```dart
  void resumeSession() {
    final s3 = ref.read(s3ServiceProvider);
    if (!s3.isConfigured) {
      context.replaceRoute(const S3SetupRoute());
      return;
    }
```
with:
```dart
  void resumeSession() async {
    final s3 = ref.read(s3ServiceProvider);
    if (!s3.isConfigured) {
      context.replaceRoute(const S3SetupRoute());
      return;
    }

    final gcvConfig = await GcvConfig.load();
    if (gcvConfig == null) {
      if (mounted) {
        context.replaceRoute(const S3SetupRoute());
      }
      return;
    }
```

(This covers both fresh installs and any existing install that configured S3 before this change shipped and never entered a GCV key — either way, they're routed back to `S3SetupPage`, which now collects both.)

- [ ] **Step 3: Verify**

Run: `flutter analyze lib/presentation/pages/s3_setup/s3_setup.page.dart lib/pages/common/splash_screen.page.dart`
Expected: no errors.

There is no committed automated test for this step — `S3SetupPage`/`SplashScreenPage` involve real widget navigation and secure storage, consistent with how `S3Config`'s own `load()`/`save()`/`clear()` aren't unit-tested in this codebase (only pure JSON round-trip logic is — see `test/services/s3/s3_config_test.dart`). Verify manually once this task and Task 3 are both merged: run the app (`flutter run`), on first launch fill in both S3 fields and the new GCV API Key field, confirm "Connect" is blocked if the GCV field is left blank, confirm it proceeds once filled in, then back out to the OS and relaunch the app to confirm it does not re-prompt (i.e. `GcvConfig.load()` now finds the saved value).

- [ ] **Step 4: Commit**

```bash
git add lib/presentation/pages/s3_setup/s3_setup.page.dart lib/pages/common/splash_screen.page.dart
git commit -m "feat: require Google Cloud Vision API key at first-launch setup"
```

---

### Task 5: Fix `migrate.py`'s S3 key mismatch

**Files:**
- Modify: `takeout-importer/migrate.py`

**Interfaces:**
- Consumes: nothing from other tasks — pure Python, independent of Tasks 1-4.
- Produces: nothing consumed by other tasks.

- [ ] **Step 1: Add the `gzip` import**

In `takeout-importer/migrate.py`, in the import block at the top of the file (alongside `import argparse`, `import json as _json`, etc.), add:
```python
import gzip
```

- [ ] **Step 2: Compress before writing, fix the key**

Find this block (Phase 7, near the end of `main()`):
```python
    # ── Phase 7: Write DB ──────────────────────────────────────────────────
    db.close()
    print("Writing database …")
    with open(args.db_path, "rb") as f:
        db_bytes = f.read()
    write_all(sink, [(".meta/s3immich.db", db_bytes, "application/octet-stream")])
    print(f"Done. Database → {sink_label}/.meta/s3immich.db")
```

Replace it with:
```python
    # ── Phase 7: Write DB ──────────────────────────────────────────────────
    db.close()
    print("Compressing and writing database …")
    with open(args.db_path, "rb") as f:
        db_bytes = f.read()
    db_gz_bytes = gzip.compress(db_bytes)
    write_all(sink, [(".meta/s3immich.db.gz", db_gz_bytes, "application/octet-stream")])
    print(f"Done. Database → {sink_label}/.meta/s3immich.db.gz")
```

(The app's `DbSyncService` — `lib/services/db_sync.service.dart:15` — only ever reads `.meta/s3immich.db.gz`; standard gzip, no custom framing, verified interoperable with Dart's `gzip.decoder` during this session's manual fix. The following `db-status.json` write is unchanged — it was already correct.)

- [ ] **Step 3: Verify with a throwaway fixture (not committed)**

From `takeout-importer/`:

```bash
[ -d .venv ] || python -m venv .venv
.venv/Scripts/python.exe -m pip install --quiet boto3 Pillow python-dotenv

.venv/Scripts/python.exe -c "
import os
from PIL import Image
d = '/tmp/gcv_gzip_test/Photos from 2020'
os.makedirs(d, exist_ok=True)
for i in range(2):
    Image.new('RGB', (32, 32), color=(i * 40, 0, 0)).save(f'{d}/img{i}.jpg')
"

cat > /tmp/gcv_gzip_test.env <<'EOF'
TAKEOUT_DIR=/tmp/gcv_gzip_test
EOF

rm -f /tmp/gcv_gzip.db /tmp/gcv_gzip_progress.json

.venv/Scripts/python.exe migrate.py --env /tmp/gcv_gzip_test.env \
  --skip-faces --skip-ocr --skip-labels \
  --no-upload /tmp/gcv_gzip_out \
  --db-path /tmp/gcv_gzip.db --progress /tmp/gcv_gzip_progress.json

ls -la /tmp/gcv_gzip_out/.meta/
.venv/Scripts/python.exe -c "
import gzip
with open('/tmp/gcv_gzip_out/.meta/s3immich.db.gz', 'rb') as f:
    data = gzip.decompress(f.read())
print('decompressed bytes:', len(data))
assert data[:16] == open('/tmp/gcv_gzip.db', 'rb').read(16), 'decompressed content does not match source DB'
print('OK: gzip round-trip matches source DB')
"

rm -rf /tmp/gcv_gzip_test /tmp/gcv_gzip_test.env /tmp/gcv_gzip_out /tmp/gcv_gzip.db /tmp/gcv_gzip_progress.json
```

Expected: `ls` shows `s3immich.db.gz` (not `s3immich.db`) and `db-status.json` under `/tmp/gcv_gzip_out/.meta/`; the Python check prints `OK: gzip round-trip matches source DB`.

- [ ] **Step 4: Commit**

```bash
git add takeout-importer/migrate.py
git commit -m "fix: gzip-compress migrate.py's DB upload to match the app's expected S3 key"
```
