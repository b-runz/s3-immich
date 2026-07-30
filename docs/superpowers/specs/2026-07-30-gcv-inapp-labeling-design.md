# In-app Google Cloud Vision labeling for new uploads

## Goal

Newly uploaded photos (backed up from the phone itself, not the offline
Takeout import) currently get labeled on-device by Google ML Kit
(`google_mlkit_image_labeling` + `google_mlkit_object_detection`, via
`OnDeviceImageLabeler`). This produces a different, lower-quality label
vocabulary than the Google Cloud Vision labels the historical library now
has (from the offline `takeout-importer` relabel — see
`docs/superpowers/specs/2026-07-29-gcv-takeout-labeling-design.md`, now
merged into `main`). This spec makes Google Cloud Vision the label source
for new uploads too, so the whole library — old and new — is labeled
consistently.

GCV is a **hard requirement** for this path: there is no on-device
fallback. The API key becomes a required field alongside S3 credentials in
the app's existing first-launch setup screen.

## Background

- `MlWorkerService._drain()` (`lib/infrastructure/ml/ml_worker.service.dart`)
  runs face detection, OCR, and image labeling per newly-uploaded asset,
  called from `foreground_upload.service.dart` after each backup and
  re-enqueued for any still-unprocessed asset by
  `local_photo_watcher.service.dart`.
- The labeling step: `if (!await _labelRepo.isLabelsProcessed(assetId)) { final mlLabels = await _imageLabeler.label(imageFile); ... await _labelRepo.replaceLabels(assetId, [...mlLabels, ...docLabels]); }`.
  `_imageLabeler` is an `OnDeviceImageLabeler` (`lib/infrastructure/ml/image_labeler.dart`),
  which wraps ML Kit's `ImageLabeler` (scene labels) and `ObjectDetector`
  (object labels), producing `AssetLabel(source: LabelSource.imageLabeler | objectDetector, ...)`.
  `OnDeviceImageLabeler`/ML Kit is referenced in exactly 3 files:
  `ml_worker.service.dart`, `image_labeler.dart`, and
  `lib/providers/infrastructure/ml_worker.provider.dart` (the Riverpod wiring
  that constructs it).
- The whole labeling try/catch already tolerates failure without crashing
  the pipeline: `catch (e, st) { _log.warning('Image labeling failed for $assetId', e, st); }`.
  On failure, `labels_processed` in `local_asset_entity` is never set to 1
  (`AssetLabelRepository.replaceLabels` is what sets it, and it's never
  reached), so the asset is picked up again next time
  `local_photo_watcher.service.dart` scans for unprocessed assets. This
  existing retry-by-omission is what makes "no fallback" safe: a failed GCV
  call just delays labeling, it doesn't lose it.
- `S3Config` (`lib/services/s3/s3_config.dart`) is the existing pattern for
  storing a device credential: `flutter_secure_storage`
  (`AndroidOptions(encryptedSharedPreferences: true)` /
  `IOSOptions(accessibility: .first_unlock_this_device)`) as primary
  storage, with a Drift `StoreKey`-backed JSON copy for resilience across
  Keystore wipes, `load()`/`save()`/`clear()` static methods.
- `S3SetupPage` (`lib/presentation/pages/s3_setup/s3_setup.page.dart`) is the
  form shown at first launch (`SplashScreenPage` → `S3SetupRoute` when
  `!s3.isConfigured`) and reachable again later via the existing "Sign Out"
  action (`app_bar_dialog.dart:129`, which routes back to `S3SetupRoute`).
- `source` in `asset_label_entity` is **not** a "which backend produced
  this" tag — it's closer to "which replaceable label pass produced this."
  The offline Python tool's `db_builder.py:insert_label` always writes
  `source='imageLabeler'` regardless of CLIP/RAM/GCV backend, and
  `ram_relabel.py` does a blanket `DELETE FROM asset_label_entity WHERE
  source = 'imageLabeler'` before relabeling, treating that value as "the
  current default image-label output, safe to clear and replace." New
  on-device GCV labels will follow this same convention rather than
  introducing a new `LabelSource.gcv` value.

## Architecture

**`GcvConfig`** (new, `lib/services/gcv/gcv_config.dart`) — mirrors
`S3Config`: single `apiKey` field, `flutter_secure_storage` +
`StoreKey`-backed Drift copy, `load()`/`save()`/`clear()`. A new
`StoreKey` entry, `gcvApiKeyJson<String>._(2002)`, is added to
`lib/domain/models/store.model.dart` for the Drift-backed copy — the next
free id after the existing `s3ConfigJson<String>._(2000)` and
`dbLastSyncTime<String>._(2001)`.

**`GcvImageLabeler`** (new, `lib/infrastructure/ml/gcv_image_labeler.dart`)
— same public shape as `OnDeviceImageLabeler`:
`Future<List<AssetLabel>> label(File imageFile)`. Before sending, downscales
the image if it's larger than the target size: decode via
`compute(img.decodeImage, bytes)` (same off-main-isolate pattern
`MlWorkerService._cropFace` already uses for the `image` package, which is
already a dependency — no new package needed), and if the long edge exceeds
1024px, `img.copyResize` down to a 1024px long edge (never upscale smaller
images), re-encoding as JPEG at quality 85 — matching the quality already
used for face-crop thumbnails in the same file. This is purely a
bandwidth/latency optimization: **Cloud Vision pricing is per-image-call,
not per-pixel or per-byte**, so this does not reduce GCV API cost, only
network usage and request time. 1024px is Vision API's own documented
sweet spot for label/object detection — larger images don't improve label
quality for this feature (unlike OCR/text detection, which needs more
resolution to keep small text legible; OCR stays on-device and out of
scope here).

The (possibly downscaled) JPEG bytes are then base64-encoded and POSTed to
`https://vision.googleapis.com/v1/images:annotate?key=<apiKey>` (via the
already-a-dependency `http` package) with a `LABEL_DETECTION` feature
request capped at `maxResults: 10` (matching the offline tool's cap), and
the response's `labelAnnotations` are mapped into `AssetLabel(label:
description, confidence: score, source: LabelSource.imageLabeler)`. Throws
on a non-200 response, a Vision API error payload, or a decode failure —
the caller (`MlWorkerService`) already tolerates this via its existing
try/catch.

**`MlWorkerService`** — `_imageLabeler` field's type changes from
`OnDeviceImageLabeler` to `GcvImageLabeler`; no other change to
`_drain()`'s control flow (the existing try/catch and `labels_processed`
gating already provide the right behavior for a service with no fallback).

**Dead code removal** — `OnDeviceImageLabeler` class body, and the
`google_mlkit_image_labeling`/`google_mlkit_object_detection` entries in
`pubspec.yaml`, are removed (confirmed via grep: no other file references
either package or the class). `AssetLabel` and `LabelSource` stay in
`image_labeler.dart` — both are still used by `GcvImageLabeler` and the rest
of the label pipeline (`LabelSource.objectDetector`/`custom` stay defined
for historical rows and the `DocumentClassifier`'s `custom` labels, even
though nothing produces `objectDetector` going forward).

**`S3SetupPage`** gets one more required field: "Google Cloud Vision API
Key", validated the same way as the existing required fields (non-empty).
On "Connect", `GcvConfig(apiKey: ...).save()` is called alongside the
existing `S3Config` save, before navigating into the app.

**`takeout-importer/migrate.py` fix** (found during this session's
debugging of a stale-search-index bug, folded in here since it's the same
GCV-labeling subsystem): the app's `DbSyncService` reads/writes
`.meta/s3immich.db.gz` (gzip-compressed — `lib/services/db_sync.service.dart:15`),
but `migrate.py:293` still writes the pre-gzip, uncompressed
`.meta/s3immich.db` key. This means any offline relabel/upload via
`migrate.py` silently writes to a key the app never reads. Fix:
gzip-compress the DB bytes before writing, and change the key to
`.meta/s3immich.db.gz`, matching exactly what `S3Service.uploadFileGzipped`
does on the Dart side (standard gzip, no custom framing — verified
interoperable during this session's manual fix). `db-status.json`'s write
(`migrate.py:299`) is unchanged; it was already correct.
This fix is scoped to the tracked `takeout-importer/migrate.py` in this
repo only — the user's separate, untracked WSL working copy
(`google-cloud/migrate.py` under their own local-source checkout) is out of
scope for this plan and will need the same fix applied manually if they
keep using that copy.

## Data flow

1. Photo backed up → `foreground_upload.service.dart` calls
   `_mlWorker.enqueue(assetId, file)` → `MlWorkerService._drain()`.
2. Face detection and OCR run unchanged.
3. Labeling: `GcvImageLabeler.label(imageFile)` — read file bytes, decode
   and downscale to a 1024px long edge if larger (bandwidth/latency only,
   does not affect GCV cost — see Architecture), re-encode as JPEG quality
   85, base64 encode, POST to Vision API, parse `labelAnnotations` (list of
   `{description, score}`) into `AssetLabel`s, no client-side confidence
   threshold (matches the offline tool: Vision's own result set at
   `maxResults: 10` is the limiter, not a separate threshold knob).
4. `_labelRepo.replaceLabels(assetId, [...gcvLabels, ...docLabels])` —
   unchanged; `DocumentClassifier` labels (from OCR text) are still merged
   in as before.
5. On any failure in step 3: caught, logged, `labels_processed` stays 0,
   `local_photo_watcher.service.dart`'s next scan re-enqueues the asset.

## Error handling

No new retry/backoff logic. This matches the Global Constraint already
established for the offline tool (`docs/superpowers/specs/2026-07-29-gcv-takeout-labeling-design.md`):
rely on the existing per-asset try/catch rather than building bespoke retry
machinery. The one difference from the offline tool: there, a failed label
call just means that asset's `.migrate_errors.json` entry and a bounded,
one-shot CLI run. Here, the existing on-device
`local_photo_watcher`/`labels_processed` mechanism already re-tries
indefinitely on every scan until it succeeds — no code change needed to get
retry behavior, it falls out of the existing architecture.

## Testing

No committed unit test suite is added, consistent with the offline tool's
established approach in this project. Verification:

1. **Ephemeral mocked check** (not committed): stub the `http.Client` (or
   use `package:http/testing.dart`'s `MockClient`) to return a canned Vision
   API JSON response, and confirm `GcvImageLabeler.label()` parses it into
   the expected `AssetLabel` list, respecting `maxResults: 10` and not
   applying any extra threshold filtering.
2. **Downscale check** (not committed): feed a real photo larger than
   1024px on its long edge through `GcvImageLabeler`'s resize step directly
   and confirm the output's long edge is exactly 1024px, smaller inputs are
   left untouched, and the resized JPEG still decodes correctly.
3. **Real on-device check**: with a real API key configured via the app's
   setup screen, take or import a photo, confirm the app successfully backs
   it up, and confirm a label with `source='imageLabeler'` and Vision-style
   text (e.g. an object/scene description, not an ML-Kit-specific label)
   appears in `asset_label_entity` for that asset — via the same ADB +
   sqlite3 inspection process used during this session's debugging.

## Out of scope

- Face detection and OCR remain on-device, unchanged.
- No Wi-Fi-only gating for GCV calls on new uploads (explicit decision:
  "any network" — GCV runs regardless of connection type).
- `background_upload.service.dart` (iOS URLSession background uploads)
  does not currently invoke `MlWorkerService` at all — this is a
  pre-existing gap, not something this plan expands.
- The user's untracked WSL `google-cloud/` copy of the Python tooling is
  not modified by this plan.
- No change to the offline `takeout-importer` GCV label backend itself
  (already implemented and merged).
