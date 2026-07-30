# Google Cloud Vision Takeout Labeling Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Google Cloud Vision label detection the default image-classification backend for the takeout importer, replacing local CLIP as the default while keeping CLIP/RAM available as opt-in fallbacks.

**Architecture:** `takeout-importer/label_pipeline.py` becomes the single dispatch point for all label backends (`gcv` default, `clip`, `ram` via lazy import from `ram_label_pipeline.py`, `none`), each implementing `.label(img_path) -> list[tuple[str, float]]`. `TakeoutConfig.label_backend` defaults to `"gcv"`. A new `--limit N` flag on `migrate.py` lets you dry-run a small subset before a full-library rollout.

**Tech Stack:** Python 3.10+, `google-cloud-vision` client library, existing `sqlite3`/`boto3`/`Pillow` stack already used by the importer.

## Global Constraints

- Spec: `docs/superpowers/specs/2026-07-29-gcv-takeout-labeling-design.md` — read it first for full rationale.
- `LABEL_BACKEND` values become `gcv | clip | ram | none`, default `gcv` (was `clip`).
- Reuse the existing `LABEL_THRESHOLD` config value for Google Vision's score filter — no new threshold setting.
- Cap Google Vision results at 10 labels per image — hardcoded, not a config knob.
- Auth via standard `GOOGLE_APPLICATION_CREDENTIALS` env var (documented in `.env.example`, loaded by the existing `python-dotenv` call) — no new `TakeoutConfig` field.
- No retry/backoff wrapper and no request batching for the Vision API calls — rely on `migrate.py`'s existing per-asset `try/except` → `.migrate_errors.json` logging.
- No committed unit test suite (per explicit user decision) — verification below is either an ephemeral mocked smoke-check (not committed) or a real CLI run against a throwaway fixture directory (not committed). Real Google Vision label-quality testing against real photos is the user's own manual step, not part of this plan.
- Do not delete `CLIPLabeler` or `RAMLabeler` — they stay as opt-in fallbacks.
- Face detection and OCR backends are untouched.
- All file paths below are relative to the repo root of the `feature/gcv-labels` worktree (`.worktrees/gcv-labels`).

---

### Task 1: GoogleVisionLabeler + consolidated backend dispatch

**Files:**
- Modify: `takeout-importer/label_pipeline.py`
- Modify: `takeout-importer/ram_label_pipeline.py`

**Interfaces:**
- Consumes: nothing from other tasks.
- Produces: `label_pipeline.load_labeler(backend: str, threshold: float = 0.20)` returning `None | CLIPLabeler | GoogleVisionLabeler | RAMLabeler` (RAM case imports `RAMLabeler` from `ram_label_pipeline`). `GoogleVisionLabeler(threshold: float = 0.20, max_results: int = 10)` with method `.label(img_path: str) -> list[tuple[str, float]]`. Later tasks (2, 3) rely only on `load_labeler`'s existing signature (unchanged) and on `"gcv"` being a valid `backend` value.

- [ ] **Step 1: Add `GoogleVisionLabeler` to `label_pipeline.py`**

Append to `takeout-importer/label_pipeline.py`:

```python
class GoogleVisionLabeler:
    """Label detection via Google Cloud Vision API."""

    def __init__(self, threshold: float = 0.20, max_results: int = 10):
        from google.cloud import vision

        self._client = vision.ImageAnnotatorClient()
        self._vision = vision
        self._threshold = threshold
        self._max_results = max_results

    def label(self, img_path: str) -> list[tuple[str, float]]:
        """Returns list of (label, confidence) pairs above threshold."""
        with open(img_path, "rb") as f:
            content = f.read()

        image = self._vision.Image(content=content)
        response = self._client.label_detection(
            image=image, max_results=self._max_results
        )
        if response.error.message:
            raise RuntimeError(response.error.message)

        return [
            (ann.description, float(ann.score))
            for ann in response.label_annotations
            if float(ann.score) >= self._threshold
        ]
```

- [ ] **Step 2: Update `load_labeler` in `label_pipeline.py`**

Replace the existing `load_labeler` function (currently only handling `"clip"`) with:

```python
def load_labeler(backend: str, threshold: float = 0.20):
    if backend == "gcv":
        return GoogleVisionLabeler(threshold)
    if backend == "clip":
        return CLIPLabeler(threshold)
    if backend == "ram":
        from ram_label_pipeline import RAMLabeler
        return RAMLabeler()
    return None
```

- [ ] **Step 3: Strip the duplicate dispatch out of `ram_label_pipeline.py`**

`ram_label_pipeline.py` currently has its own `load_labeler` (never actually imported by `migrate.py`) that duplicates the `clip`/`ram` branches. Remove that function entirely and update the module docstring so the file only exports `RAMLabeler`. Replace the full contents of `takeout-importer/ram_label_pipeline.py` with:

```python
"""
RAMLabeler — wraps Recognize Anything Model Plus for open-vocabulary tagging.

Selected via label_pipeline.load_labeler("ram", ...); this module only
defines the class, label_pipeline.py owns backend dispatch.
"""

from __future__ import annotations


class RAMLabeler:
    """Open-vocabulary tagger using RAM+ (6400+ categories, no fixed label list)."""

    def __init__(self, image_size: int = 384, device: str = ""):
        import torch
        from ram.models import ram_plus
        from ram import get_transform

        if device:
            self._device = device
        elif torch.cuda.is_available():
            self._device = "cuda"
        elif hasattr(torch.backends, "mps") and torch.backends.mps.is_available():
            self._device = "mps"
        else:
            self._device = "cpu"

        from huggingface_hub import hf_hub_download
        weights_path = hf_hub_download(
            repo_id="xinyu1205/recognize-anything-plus-model",
            filename="ram_plus_swin_large_14m.pth",
        )
        self._transform = get_transform(image_size=image_size)
        model = ram_plus(
            pretrained=weights_path,
            image_size=image_size,
            vit="swin_l",
        )
        model.eval()
        self._model = model.to(self._device)

    def label(self, img_path: str) -> list[tuple[str, float]]:
        """Returns (tag, 1.0) pairs — RAM is binary (present / absent)."""
        from PIL import Image
        import torch
        from ram import inference_ram

        img = self._transform(Image.open(img_path).convert("RGB"))
        img = img.unsqueeze(0).to(self._device)
        with torch.no_grad():
            res = inference_ram(img, self._model)
        tags_str: str = res[0]
        return [(t.strip(), 1.0) for t in tags_str.split("|") if t.strip()]
```

- [ ] **Step 4: Ephemeral mocked smoke-check (not committed)**

This is not a unit test file — it's a throwaway snippet run once to verify the wiring and parsing logic without needing real Google credentials. From `takeout-importer/`:

```bash
[ -d .venv ] || python -m venv .venv
.venv/Scripts/python.exe -m pip install --quiet google-cloud-vision
.venv/Scripts/python.exe -c "
from unittest.mock import patch, MagicMock
import label_pipeline

fake_high = MagicMock(description='dog', score=0.91)
fake_low = MagicMock(description='furniture', score=0.05)
fake_response = MagicMock(label_annotations=[fake_high, fake_low])
fake_response.error.message = ''

with patch('google.cloud.vision.ImageAnnotatorClient') as MockClient:
    MockClient.return_value.label_detection.return_value = fake_response
    labeler = label_pipeline.load_labeler('gcv', threshold=0.20)
    result = labeler.label(__file__)
    assert result == [('dog', 0.91)], result
    print('OK:', result)

assert label_pipeline.load_labeler('none', 0.20) is None
print('OK: none backend returns None')
"
```

Expected output:
```
OK: [('dog', 0.91)]
OK: none backend returns None
```

The mocked client proves: `load_labeler("gcv", ...)` reaches `GoogleVisionLabeler`, `.label()` correctly maps Vision API annotations to `(description, score)` tuples, and the `0.20` threshold correctly drops the `furniture`/`0.05` result while keeping `dog`/`0.91`.

- [ ] **Step 5: Commit**

```bash
git add takeout-importer/label_pipeline.py takeout-importer/ram_label_pipeline.py
git commit -m "feat: add Google Cloud Vision labeler, consolidate backend dispatch"
```

---

### Task 2: Default backend, env, and dependency config

**Files:**
- Modify: `takeout-importer/config.py`
- Modify: `takeout-importer/.env.example`
- Modify: `takeout-importer/requirements.txt`

**Interfaces:**
- Consumes: `label_pipeline.load_labeler(backend, threshold)` from Task 1 (only used indirectly — this task only changes the default string value passed to it, no direct import).
- Produces: `TakeoutConfig.label_backend` defaulting to `"gcv"` — later manual verification (by the user) relies on this default being in place so `LABEL_BACKEND` doesn't need to be set explicitly in `.env`.

- [ ] **Step 1: Change the default in `config.py`**

In `takeout-importer/config.py`, change:

```python
    label_backend: str = "clip"       # clip | none
```

to:

```python
    label_backend: str = "gcv"        # gcv | clip | ram | none
```

And change the corresponding line inside `from_env`:

```python
            label_backend=os.getenv("LABEL_BACKEND", "clip"),
```

to:

```python
            label_backend=os.getenv("LABEL_BACKEND", "gcv"),
```

- [ ] **Step 2: Update `.env.example`**

In `takeout-importer/.env.example`, replace:

```
LABEL_BACKEND=clip            # clip | none
```

with:

```
LABEL_BACKEND=gcv             # gcv | clip | ram | none
# Required if LABEL_BACKEND=gcv — path to a Google Cloud service-account JSON key
# with Cloud Vision API access:
GOOGLE_APPLICATION_CREDENTIALS=/path/to/service-account.json
```

- [ ] **Step 3: Update `requirements.txt`**

In `takeout-importer/requirements.txt`, change the "Image labeling" comment block from:

```
# Image labeling — install ONE of:
# torch>=2.1; torchvision>=0.16; open-clip-torch>=2.24   # CLIP zero-shot (19 labels)
# imageai>=3.0                                            # simpler but older
```

to:

```
# Image labeling — install ONE of:
google-cloud-vision>=3.7                                  # default (LABEL_BACKEND=gcv), no local model
# torch>=2.1; torchvision>=0.16; open-clip-torch>=2.24   # CLIP zero-shot (19 labels), local
# imageai>=3.0                                            # simpler but older
```

(`google-cloud-vision` is uncommented since it's now the default backend; the CLIP/imageai lines stay commented as opt-in alternatives, matching the existing convention for face/OCR backends in this file.)

- [ ] **Step 4: Verify the config default**

From `takeout-importer/`:

```bash
[ -d .venv ] || python -m venv .venv
.venv/Scripts/python.exe -m pip install --quiet python-dotenv
.venv/Scripts/python.exe -c "
import os
os.environ.pop('LABEL_BACKEND', None)
with open('/tmp/gcv_config_test.env', 'w') as f:
    f.write('TAKEOUT_DIR=/tmp\n')
from config import TakeoutConfig
cfg = TakeoutConfig.from_env('/tmp/gcv_config_test.env', require_s3=False)
assert cfg.label_backend == 'gcv', cfg.label_backend
print('OK: default label_backend =', cfg.label_backend)
"
```

Expected output: `OK: default label_backend = gcv`

- [ ] **Step 5: Commit**

```bash
git add takeout-importer/config.py takeout-importer/.env.example takeout-importer/requirements.txt
git commit -m "feat: make Google Cloud Vision the default takeout label backend"
```

---

### Task 3: `--limit N` CLI flag for subset testing

**Files:**
- Modify: `takeout-importer/migrate.py`

**Interfaces:**
- Consumes: nothing from Tasks 1/2 — independent of the labeler backend itself, only truncates the asset list before Phase 3 runs (whichever labeler is configured).
- Produces: `--limit N` CLI argument; no new function signatures relied on elsewhere.

- [ ] **Step 1: Add the `--limit` argument**

In `takeout-importer/migrate.py`, in the `argparse` section, add (near the other flags, after `--skip-labels`):

```python
    parser.add_argument("--limit", type=int, default=None, metavar="N",
                        help="Process only the first N assets (for quick testing "
                             "before a full-library rollout)")
```

- [ ] **Step 2: Apply the truncation**

Immediately before this existing line:

```python
    print(f"Inserted {len(asset_list)} assets, {len(album_map)} albums.")
```

add:

```python
    if args.limit is not None:
        asset_list = asset_list[:args.limit]
```

This applies uniformly whether `asset_list` came from a fresh scan or `--resume`, and runs before Phase 3 (ML) and before any upload phase, so `--limit` bounds the whole rest of the pipeline for that run.

- [ ] **Step 3: Verify against a throwaway fixture (not committed)**

Build a tiny fake Takeout directory and confirm `--limit` actually truncates the asset count. From `takeout-importer/`:

```bash
[ -d .venv ] || python -m venv .venv
.venv/Scripts/python.exe -m pip install --quiet boto3 Pillow python-dotenv

.venv/Scripts/python.exe -c "
import os
from PIL import Image
d = '/tmp/gcv_limit_test/Photos from 2020'
os.makedirs(d, exist_ok=True)
for i in range(3):
    Image.new('RGB', (32, 32), color=(i * 40, 0, 0)).save(f'{d}/img{i}.jpg')
"

cat > /tmp/gcv_limit_test.env <<'EOF'
TAKEOUT_DIR=/tmp/gcv_limit_test
S3_ACCESS_KEY=x
S3_SECRET_KEY=x
S3_ENDPOINT=http://localhost
S3_BUCKET=test
EOF

rm -f /tmp/gcv_limit.db /tmp/gcv_limit_progress.json

.venv/Scripts/python.exe migrate.py --env /tmp/gcv_limit_test.env \
  --limit 2 --skip-faces --skip-ocr --skip-labels --dry-run \
  --db-path /tmp/gcv_limit.db --progress /tmp/gcv_limit_progress.json

sqlite3 /tmp/gcv_limit.db "select count(*) from remote_asset_entity;"
```

Expected: the script prints `Found 3 media files.` then `Inserted 2 assets, 0 albums.` (truncated from 3 by `--limit 2`), and the `sqlite3` count query returns `2`.

Clean up the throwaway fixture afterward:

```bash
rm -rf /tmp/gcv_limit_test /tmp/gcv_limit_test.env /tmp/gcv_limit.db /tmp/gcv_limit_progress.json
```

- [ ] **Step 4: Commit**

```bash
git add takeout-importer/migrate.py
git commit -m "feat: add --limit flag to migrate.py for subset testing"
```

---

## After this plan

Tasks 1–3 make Google Vision the default and give you a fast subset-testing loop, but they do not (and cannot, without your real Google Cloud credentials) validate actual label quality. Once this plan is merged, your own next step — outside this plan — is:

```bash
cd takeout-importer
python migrate.py --limit 20 --skip-faces --skip-ocr --dry-run
sqlite3 .migrate_temp.db "select label, confidence from asset_label_entity order by asset_id"
```

against your real `TAKEOUT_DIR` and real `GOOGLE_APPLICATION_CREDENTIALS`, and only drop `--limit`/`--dry-run` for the full rollout once you're happy with the results.
