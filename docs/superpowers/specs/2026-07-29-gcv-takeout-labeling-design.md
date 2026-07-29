# Google Cloud Vision labeling for the Takeout importer

## Goal

Replace the takeout-importer's default local image-classification backend
(CLIP, via `open_clip`) with Google Cloud Vision's label detection API, so
labeling a full Google Takeout export no longer requires a local ML model
(weights download, torch/torchvision install, GPU/CPU inference time).

Face detection and OCR are out of scope — they keep their existing local
backends (`mediapipe`/`insightface`, `easyocr`/`pytesseract`). Face detection
in particular is expected to also run on-device in the Flutter app
(`migrate.py --skip-faces` help text already says so), so it was never meant
to depend on this labeling swap.

## Background

`takeout-importer/migrate.py` Phase 3 ("Run ML on N assets") calls, per
image: a face detector, an OCR reader, and a labeler — each pluggable via
`TakeoutConfig` (`face_backend`, `ocr_backend`, `label_backend`). The labeler
interface is:

```python
class SomeLabeler:
    def label(self, img_path: str) -> list[tuple[str, float]]:
        """Returns (label, confidence 0.0-1.0) pairs."""
```

Results are written via `db.insert_label(asset_id, label, confidence)` into
`asset_label_entity` and read back by the Flutter app's search handler.

Today `label_pipeline.py` has `CLIPLabeler` (19 fixed ImageNet-style prompts,
zero-shot via `open_clip`). A separate, not-currently-wired-in file
`ram_label_pipeline.py` has `RAMLabeler` (open-vocabulary, 6400+ tags) —
`migrate.py` imports `load_labeler` from `label_pipeline.py` only, so RAM is
presently dead code from `migrate.py`'s point of view.

Per-asset exceptions in Phase 3 (face/OCR/label) are already caught and
logged to `.migrate_errors.json`, and the loop continues to the next asset —
this existing behavior is what makes network-call failures (transient Vision
API errors) safe to leave unhandled at the labeler level.

## Architecture

**Consolidate into `label_pipeline.py`** as the single owner of all label
backends (mirrors how `face_backend`/`ocr_backend` are each one config knob
with multiple string values):

- `GoogleVisionLabeler` (new) — calls `google-cloud-vision`'s
  `label_detection`, requests up to 10 labels per image, filters by the
  existing `LABEL_THRESHOLD` config value (same knob CLIP already uses — no
  new threshold setting).
- `CLIPLabeler` (existing, unchanged) — stays available as `LABEL_BACKEND=clip`.
- `RAMLabeler` — moved in via a lazy import from `ram_label_pipeline.py`
  (that file keeps the actual model-loading code; `label_pipeline.py` just
  gains a `"ram"` branch in `load_labeler()` that imports and delegates to
  it), available as `LABEL_BACKEND=ram`.
- `load_labeler(backend, threshold)` gains the `"gcv"` branch and becomes the
  dispatch point for all three plus `"none"`.

**Default backend change**: `TakeoutConfig.label_backend` default becomes
`"gcv"` (was `"clip"`). `.env.example`'s `LABEL_BACKEND=` comment line is
updated to `gcv | clip | ram | none` with `gcv` first.

**Auth**: standard Google Cloud application-default-credentials flow. A
`GOOGLE_APPLICATION_CREDENTIALS=/path/to/service-account.json` line is
documented in `.env.example`. No new `TakeoutConfig` field is needed —
`python-dotenv`'s `load_dotenv()` already writes `.env` into `os.environ`,
and the `google-cloud-vision` client reads that same env var itself.

**Dependency**: add `google-cloud-vision>=3.7` to `requirements.txt` as the
default/recommended labeling dependency; the existing CLIP/RAM lines stay as
documented optional alternatives.

**Error handling**: none added at the labeler level. A Vision API call that
raises (network blip, quota, malformed image) propagates up to `migrate.py`'s
existing per-asset `try/except` in Phase 3, which logs to
`.migrate_errors.json` and continues — identical to how CLIP failures are
handled today. No retry/backoff wrapper, no batching (Vision API supports
batching up to 16 images/call, but that's a throughput optimization only
worth revisiting if full-library rollout turns out too slow — not needed for
the initial subset-test workflow below).

## Testing / rollout workflow (no unit tests)

This is validated by running the real tool against real (or a subset of
real) Takeout images, not by an automated test suite:

1. Add a `--limit N` flag to `migrate.py` — caps `asset_list` to the first N
   scanned assets, applied right after Phase 1 (scan). This is the only new
   CLI surface in this change.
2. Iterate in the worktree:
   ```
   python migrate.py --limit 20 --skip-faces --skip-ocr --dry-run
   ```
   Scans a small batch, runs only the Google Vision labeler, writes to the
   local `.migrate_temp.db`, performs no S3 upload (`--dry-run`).
3. Inspect results directly:
   ```
   sqlite3 .migrate_temp.db "select label, confidence from asset_label_entity order by asset_id"
   ```
4. Once label quality looks right on the subset, run the full command
   (drop `--limit`/`--dry-run`) against the real `TAKEOUT_DIR` and real S3
   sink. `migrate.py` already supports `--resume` against
   `.migrate_progress.json` if a long run is interrupted — no new "rollout
   mode" is needed.

**Cost note**: Cloud Vision label detection is priced at roughly $1.50 per
1000 images after the first 1000/month free — worth confirming budget before
pointing the full command at a multi-thousand-photo export.

## Out of scope

- Face detection and OCR backends (unchanged).
- Deleting the CLIP/RAM code paths (kept as opt-in fallbacks).
- Retry/backoff or batching for the Vision API calls (see Error handling).
- Any change to the Flutter app or S3/DB schema — `asset_label_entity`'s
  shape (`asset_id`, `label`, `confidence`, `source`) is unchanged; Vision
  API results map directly onto it.
