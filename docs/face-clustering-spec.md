# Face Clustering Spec

## Goal

Group face detections of the same physical person across photos into a single `person_entity`, enabling the People tab to show one entry per person rather than one entry per detected face. Both the PC takeout-importer pipeline and the on-device mobile pipeline must produce compatible embeddings so persons are correctly merged when the shared SQLite DB is synced.

---

## Current State

| What exists | What is missing |
|---|---|
| `asset_face_entity` with bbox + `face_embedding BLOB` column | Nothing ever writes `face_embedding` |
| `person_entity` created 1:1 with each face detection | No clustering or nearest-neighbour assignment |
| `face_pipeline.py` (InsightFace / MediaPipe detection) | InsightFace embedding is computed but discarded |
| `MlWorkerService` (Google ML Kit detection on-device) | No recognition step after detection |
| DB sync merges `asset_face_entity` + `person_entity` | Person IDs from PC and phone are disjoint |

---

## Model

**MobileFaceNet** converted to TFLite.

| Property | Value |
|---|---|
| Input | 112 × 112 × 3 RGB, float32, normalised to [-1, 1] |
| Output | float32[512] L2-normalised embedding |
| Model file | `assets/models_bundled/mobilefacenet.tflite` (bundled in APK) |
| Package (Dart) | `tflite_flutter` |
| Package (Python) | `tflite-runtime` (same `.tflite` file) |

Same model file on both sides → embeddings are directly comparable via cosine distance.

> **Why not ArcFace?** MobileFaceNet is faster on CPU (<30 ms per crop on mid-range Android), produces a 512-d vector with the same cosine-distance semantics, and has readily available `.tflite` conversions. ArcFace R50/R100 requires a GPU delegate to be fast enough for batch processing. Switch later if accuracy proves insufficient.

---

## Distance Metric

Cosine distance: `d = 1 - dot(a, b)` (both vectors are L2-normalised so `dot = cosine_similarity`).

| Relationship | Expected distance |
|---|---|
| Same person, good crop | 0.0 – 0.35 |
| Same person, difficult (profile, occlusion) | 0.35 – 0.50 |
| Different person | > 0.50 |

**Assignment threshold:** `0.40` (conservative; prefer false-splits over false-merges).  
**Configurable** via `FaceClusterConfig.assignThreshold` so it can be tuned without a code change.

---

## PC Pipeline (takeout-importer)

There are two scenarios with different entry points.

---

### Scenario A: fresh Takeout import (faces not yet detected)

The full pipeline integrated into `db_builder.py`. Runs detect → crop → embed → cluster in one pass.

1. **Detect** — `face_pipeline.py` produces `NormBBox` per face. No change.
2. **Crop** — `crop_face()` produces a 256 × 256 JPEG in memory.
3. **Embed** — resize crop to 112 × 112, run `mobilefacenet.tflite` via `tflite-runtime` → `float32[512]`.
4. **Store face** — write bbox + embedding BLOB into `asset_face_entity`. `person_id = NULL` at this stage.
5. **Cluster** (after all photos processed) — see shared clustering step below.
6. **Write persons** — `INSERT OR REPLACE INTO person_entity` + `UPDATE asset_face_entity SET person_id`.
7. **Push** — DB uploaded to S3 as `.meta/s3immich.db`.

---

### Scenario B: faces already detected, thumbs exist (one-off script)

All 3 000 photos have been imported. `asset_face_entity` rows exist with bboxes and `person_id` set (one person per face), but `face_embedding IS NULL`. Face thumbs are at `.thumbs/faces/{personId}.jpg` in the local S3 copy.

**New script: `takeout-importer/embed_existing_faces.py`**

```
python embed_existing_faces.py --db immich.db --thumbs-root /path/to/local-s3
```

Steps:

1. Query all `asset_face_entity` rows where `face_embedding IS NULL`, joined to `person_entity` for `face_asset_id`.
2. For each row, load `.thumbs/{face_asset_id}` from `--thumbs-root`.
3. Resize 256 × 256 → 112 × 112, run MobileFaceNet → `float32[512]`.
4. Write embedding to `asset_face_entity.face_embedding`.
5. After all embeddings written, run the shared clustering step (below) to merge the existing 1:1 person entries into real persons.
6. Push updated DB to S3.

Faces where the thumb is missing (upload failed at import time) are skipped with a warning; they keep their singleton person entry.

---

### Shared: `embed_pipeline.py` + `face_cluster.py`

Both scenarios use the same two modules.

**`takeout-importer/embed_pipeline.py`**

```python
class MobileFaceNetEmbedder:
    def __init__(self, model_path: str): ...
    def embed(self, face_crop_bytes: bytes) -> np.ndarray: ...  # float32[512], L2-normed
```

**`takeout-importer/face_cluster.py`**

```python
def cluster_faces(db_path: str, threshold: float = 0.40) -> None:
    """
    Read all face embeddings from asset_face_entity.
    DBSCAN-cluster (metric=cosine, eps=threshold, min_samples=1).
    Each cluster → one person_entity; pick the most-central face as thumbnail.
    Noise points (label=-1) → singleton person each.
    INSERT OR REPLACE person_entity, UPDATE asset_face_entity.person_id.
    """
```

Called from `db_builder.py` (Scenario A) and directly from `embed_existing_faces.py` (Scenario B).

---

## Mobile Pipeline (on-device, ongoing)

The phone syncs new photos continuously. By the time a new photo is processed, the phone's DB already contains all PC-established persons with their embeddings (pulled from S3 on launch). The mobile pipeline is therefore incremental nearest-neighbour assignment — no batch clustering needed.

### Steps per new photo

1. **Detect** — `OnDeviceFaceDetector` (Google ML Kit) returns bboxes. No change.
2. **Crop** — `_cropFace()` produces a 256 × 256 JPEG in memory. No change.
3. **Embed** — new `OnDeviceFaceEmbedder` resizes crop to 112 × 112, runs `mobilefacenet.tflite` via `tflite_flutter` → `float32[512]`.
4. **Match against existing persons**:
   - Load all stored `face_embedding` values from `asset_face_entity` (one per person via the person_id FK).
   - Compute cosine distance to each.
   - If nearest distance `< assignThreshold` → assign this face to that person (`person_id = existing`); face thumb uploaded but person thumbnail unchanged.
   - Else → create a new `person_entity` with this face as its thumbnail.
5. **Store face** — write bbox + embedding BLOB to `asset_face_entity`, set `person_id`.
6. **Push DB** — existing `DbSyncService.push()`. No change needed.

The "existing persons" in step 4 include both PC-imported persons (from the Takeout import) and any persons the phone has already created for previous new photos. A new photo of a known person matches the PC person directly.

### New class: `lib/infrastructure/ml/face_embedder.dart`

```dart
class OnDeviceFaceEmbedder {
  Future<void> init();                            // load .tflite model from assets
  Future<Float32List> embed(Uint8List crop112);   // returns L2-normed float32[512]
  Future<void> close();
}
```

### Changes to `MlWorkerService`

- Add `OnDeviceFaceEmbedder _embedder` field.
- After `_cropFace()`, resize the 256 × 256 crop to 112 × 112, call `_embedder.embed()`.
- Replace `createPersonForFace()` with `assignOrCreatePerson()` in `AssetFaceMlRepository`.

### New method: `AssetFaceMlRepository.assignOrCreatePerson()`

```dart
Future<String> assignOrCreatePerson({
  required String faceId,
  required Float32List embedding,
  required String remoteAssetId,
  String? faceThumbnailKey,
  double threshold = 0.40,
}) async {
  // 1. SELECT id, face_embedding FROM asset_face_entity
  //    WHERE face_embedding IS NOT NULL
  //    GROUP BY person_id (one representative per person)
  // 2. Find nearest by cosine distance
  // 3. If distance < threshold: UPDATE asset_face_entity SET person_id = match WHERE id = faceId
  //    Else: INSERT person_entity, UPDATE asset_face_entity SET person_id = newId
}
```

---

## DB Schema Changes

`face_embedding BLOB` already exists (added by `FaceMlSchema.ensureColumns`). No DDL changes required.

Add one index to speed up the nearest-neighbour scan:

```sql
CREATE INDEX IF NOT EXISTS idx_asset_face_embedding_not_null
ON asset_face_entity (person_id)
WHERE face_embedding IS NOT NULL;
```

For libraries with thousands of persons, a full scan of all embeddings is O(n × 512) float comparisons per new face. At 10 000 persons this is ~5 ms on device — acceptable. If it grows beyond ~50 000, switch to approximate NN (e.g. store per-person centroid only, query centroids first).

---

## Sync Behaviour

The intended flow is:

1. PC runs the Takeout import once → DBSCAN produces person entities with embeddings → DB pushed to S3
2. Phone pulls DB on launch → all PC persons (with embeddings) are now in the phone's local DB
3. Phone uploads new photos continuously → `MlWorkerService` embeds each face → nearest-neighbour scan over all stored persons (including PC-generated ones) → assigns to existing person or creates a new one

Because the PC import is the foundation and the phone always operates against the pulled DB, cross-device matching works automatically. A new phone photo of Person A will find the PC's Person A record at distance < 0.40 and assign to it — no special logic needed.

### Startup-order edge case

If the phone uploads and processes a photo **before** pulling the initial PC DB (e.g. the app is used briefly before the Takeout import completes), that face gets `face_processed = 1` with a phone-generated `person_id` and will not be re-evaluated on the next pull. The practical impact is small — it only affects the window between first app launch and first successful DB pull. A future re-cluster pass (reset `face_processed = 0` for singleton persons, re-run assignment) would clean it up if needed.

---

## Configuration

```dart
class FaceClusterConfig {
  static const double assignThreshold = 0.40;
  static const int    cropSizePx       = 112;
  static const int    embeddingDim     = 512;
  static const String modelAssetPath   = 'models_bundled/mobilefacenet.tflite';
}
```

---

## Scalability

| Library size | Embedding scan time (est.) | Strategy |
|---|---|---|
| < 10 000 persons | < 5 ms | Full scan per new face |
| 10 000 – 50 000 | 5 – 25 ms | Full scan; acceptable on upload path |
| > 50 000 | > 25 ms | Store per-person centroid; scan centroids only |

The centroid optimisation is straightforward: add a `centroid_embedding BLOB` column to `person_entity`, updated when a new face is merged in. Defer until needed.

---

## Out of Scope (v1)

- Re-cluster pass for the startup-order edge case (phone photos processed before first PC DB pull)
- Manual merge / split UI (the existing `PersonOptionSheet` can be extended later)
- GPU delegate acceleration
- Re-clustering all existing faces from scratch on the phone
- Face quality scoring (blur, occlusion) to prefer high-quality thumbnails
