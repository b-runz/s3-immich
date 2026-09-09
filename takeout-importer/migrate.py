#!/usr/bin/env python3
"""
Google Takeout -> S3/SQLite migration tool for server-free Immich fork.

Usage:
    python migrate.py [options]

Options:
    --env FILE          .env file path (default: .env)
    --skip-faces        Skip face detection, embedding and clustering
    --face-threshold X  DBSCAN eps for face clustering (default: FACE_CLUSTER_THRESHOLD or 0.40)
    --skip-ocr          Skip OCR text extraction
    --skip-labels       Skip image labeling
    --include-trashed   Include photos marked as trashed in Takeout
    --include-archived  Include archived photos (default: True)
    --include-videos    Include video files (default: True)
    --dry-run           Scan and compute checksums but do not write output
    --no-upload DIR     Write all output to DIR (mirrors S3 layout) instead of uploading
    --db-path FILE      Local SQLite output path (default: .migrate_temp.db)
    --progress FILE     Progress file path (default: .migrate_progress.json)
    --clean             Delete existing DB, progress, and errors files before starting.
"""

import argparse
import gzip
import json as _json
import os
import sys
import time
import uuid
from datetime import datetime, timezone

from checksum import sha1_base64
from config import TakeoutConfig
from db_builder import DbBuilder, album_id_for, status_payload
from face_cluster import cluster_faces
from face_pipeline import crop_face, load_face_detector
from face_sidecar import (attach_vector_store, build_sidecar_json,
                          default_vectors_path, store_embedding)
from label_pipeline import load_labeler
from local_writer import LocalWriter
from ocr_pipeline import load_ocr
from progress import ProgressTracker
from s3_uploader import (build_s3_client, content_type_for,
                          write_all, write_file)
from scanner import scan_takeout
from thumbnail import generate_thumbnail, generate_video_thumbnail

_MOBILEFACENET_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "mobilefacenet.tflite")


def s3_key_for(filename: str, taken_at: datetime, prefix: str = "") -> str:
    name = os.path.basename(filename)
    path = f"{taken_at.year:04d}/{taken_at.month:02d}/{taken_at.day:02d}/{name}"
    return f"{prefix}/{path}" if prefix else path


def log_error(path: str, asset_id: str, error: str,
              errors_file: str = ".migrate_errors.json"):
    errors = []
    if os.path.exists(errors_file):
        with open(errors_file) as f:
            errors = _json.load(f)
    errors.append({"asset_id": asset_id, "path": path, "error": str(error)})
    with open(errors_file, "w") as f:
        _json.dump(errors, f, indent=2)


def main():
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("--env", default=".env")
    parser.add_argument("--skip-faces", action="store_true")
    parser.add_argument("--skip-ocr", action="store_true")
    parser.add_argument("--skip-labels", action="store_true")
    parser.add_argument("--face-threshold", type=float, default=None, metavar="X",
                        help="DBSCAN eps (cosine distance) for merging faces into one "
                             "person; overrides FACE_CLUSTER_THRESHOLD")
    parser.add_argument("--limit", type=int, default=None, metavar="N",
                        help="Process only the first N assets (for quick testing "
                             "before a full-library rollout)")
    parser.add_argument("--include-trashed", action="store_true")
    parser.add_argument("--include-archived", action="store_true", default=True)
    parser.add_argument("--include-videos", action="store_true", default=True)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--resume", action="store_true",
                        help="Skip scan+checksums; load asset list from progress file "
                             "and open existing DB as-is. Use with --skip-ingestion "
                             "and/or --skip-faces etc. to retry only the failing phase.")
    parser.add_argument("--skip-ingestion", action="store_true",
                        help="Skip writing originals/thumbnails/face crops (phases 4-6); "
                             "only scan, build DB, and write the DB")
    parser.add_argument("--no-upload", metavar="DIR",
                        help="Write output to local DIR instead of uploading to S3")
    parser.add_argument("--db-path", default=".migrate_temp.db")
    parser.add_argument("--progress", default=".migrate_progress.json")
    parser.add_argument("--clean", action="store_true",
                        help="Delete existing DB, progress, and errors files before starting.")
    args = parser.parse_args()

    if args.clean:
        for f in (args.db_path, args.progress, ".migrate_errors.json",
                  default_vectors_path(args.db_path)):
            if os.path.exists(f):
                os.remove(f)
                print(f"Removed {f}")

    if args.limit is not None and not args.dry_run and args.no_upload is None:
        raise SystemExit(
            "--limit is set without --dry-run or --no-upload DIR: this would upload "
            "a truncated DB and overwrite the authoritative remote database. "
            "Add --dry-run or --no-upload DIR when using --limit."
        )

    no_upload = args.no_upload
    cfg = TakeoutConfig.from_env(args.env, require_s3=(no_upload is None))
    progress = ProgressTracker(args.progress)

    if args.resume:
        # ── Resume: load asset list from progress file, keep existing DB ──────
        from scanner import TakeoutPhoto, VIDEO_EXTS
        if not os.path.exists(args.progress):
            raise SystemExit(f"--resume requires an existing progress file: {args.progress}")
        if not os.path.exists(args.db_path):
            raise SystemExit(f"--resume requires an existing DB: {args.db_path}")
        db = DbBuilder(args.db_path, create=False)
        asset_list = []
        for local_path, info in progress._data["files"].items():
            remote_key = info["asset_id"]   # the progress file's on-disk field name
            checksum = info.get("checksum") or ""
            ext = local_path.rsplit(".", 1)[-1].lower() if "." in local_path else ""
            stub = TakeoutPhoto(
                local_path=local_path,
                filename=os.path.basename(local_path),
                extension=ext,
                is_video=ext in VIDEO_EXTS,
                sidecar=None,
                album_names=[],
            )
            asset_list.append((remote_key, checksum, stub))
        if args.limit is not None:
            asset_list = asset_list[:args.limit]
        album_map: dict[str, str] = {}
        print(f"Resumed: {len(asset_list)} assets from progress file.")
    else:
        # ── Phase 1: Scan ──────────────────────────────────────────────────
        print(f"Scanning {cfg.takeout_dir} ...")
        photos = scan_takeout(cfg.takeout_dir)
        if not args.include_trashed:
            photos = [p for p in photos if not (p.sidecar and p.sidecar.trashed)]
        if not args.include_videos:
            photos = [p for p in photos if not p.is_video]
        print(f"Found {len(photos)} media files.")
        if args.limit is not None:
            photos = photos[:args.limit]

        # ── Phase 2: Assign keys + checksums ──────────────────────────────
        db = DbBuilder(args.db_path)

        asset_list: list[tuple[str, str, object]] = []
        album_map: dict[str, str] = {}
        now_ms = int(time.time() * 1000)

        print("Computing checksums ...")
        for photo in photos:
            cached_key = progress.get_asset_id(photo.local_path)
            cached_sum = progress.get_checksum(photo.local_path)
            if cached_key and cached_sum:
                asset_list.append((cached_key, cached_sum, photo))
                continue

            try:
                checksum = sha1_base64(photo.local_path)
            except OSError as e:
                print(f"  SKIP (unreadable): {photo.filename} - {e}")
                continue

            existing_key = db.remote_key_for(checksum)
            if existing_key is not None:
                print(f"  SKIP (duplicate): {photo.filename}")
                asset_list.append((existing_key, checksum, photo))
                continue

            taken_at = (photo.sidecar.photo_taken_at if photo.sidecar
                        else datetime.now(tz=timezone.utc))
            remote_key = s3_key_for(photo.filename, taken_at, cfg.prefix)
            progress.register_file(photo.local_path, remote_key, checksum)
            db.insert_asset(remote_key, checksum, photo, now_ms)
            asset_list.append((remote_key, checksum, photo))

        for _remote_key, checksum, photo in asset_list:
            for album_name in photo.album_names:
                if album_name not in album_map:
                    aid = album_id_for(album_name)
                    album_map[album_name] = aid
                    db.insert_album(aid, album_name)
                db.link_asset_album(checksum, album_map[album_name])
        db.commit()
    print(f"Inserted {len({c for _, c, _ in asset_list})} assets, {len(album_map)} albums.")

    # ── Phase 3: ML ────────────────────────────────────────────────────────
    face_crops: dict[str, bytes] = {}          # person_id -> crop JPEG
    sidecar_items: list[tuple[str, bytes, str]] = []
    if not (args.skip_faces and args.skip_ocr and args.skip_labels):
        face_det = None if args.skip_faces else load_face_detector(cfg.face_backend)
        ocr = None if args.skip_ocr else load_ocr(cfg.ocr_backend, cfg.ocr_languages)
        labeler = None if args.skip_labels else load_labeler(cfg.label_backend,
                                                              cfg.label_threshold)

        embedder = None
        if face_det is not None:
            attach_vector_store(db.conn(), default_vectors_path(args.db_path))
            if os.path.isfile(_MOBILEFACENET_PATH):
                from embed_pipeline import MobileFaceNetEmbedder
                embedder = MobileFaceNetEmbedder(_MOBILEFACENET_PATH)
            else:
                print(f"WARNING: {_MOBILEFACENET_PATH} not found - faces will be detected and "
                      "cropped but not embedded or clustered (one person per face).")

        embedded_assets: dict[str, str] = {}   # checksum -> remote_key, for sidecars

        print(f"Running ML on {len(asset_list)} assets ...")
        for i, (remote_key, checksum, photo) in enumerate(asset_list):
            if photo.is_video:
                continue
            img_path = photo.local_path
            now_ms = int(time.time() * 1000)

            if face_det is not None:
                try:
                    for bbox in face_det.detect(img_path):
                        person_id = str(uuid.uuid4())
                        face_id = str(uuid.uuid4())
                        crop_bytes = crop_face(img_path, bbox.left, bbox.top,
                                               bbox.right, bbox.bottom)
                        db.insert_person(person_id)
                        db.insert_face(face_id, checksum, person_id, bbox)
                        if crop_bytes:
                            face_crops[person_id] = crop_bytes
                            if embedder is not None:
                                vec = embedder.embed(crop_bytes)
                                store_embedding(db.conn(), face_id, vec.astype("float32").tobytes())
                                embedded_assets[checksum] = remote_key
                    # Stamp the attempt even with zero faces: to the phone a
                    # zero timestamp means "never scanned".
                    db.mark_scanned(checksum, "face", now_ms)
                except Exception as e:
                    log_error(img_path, remote_key, f"face: {e}")

            if ocr is not None:
                try:
                    text = ocr.read(img_path)
                    if text.strip():
                        db.set_ocr(checksum, text)
                    db.mark_scanned(checksum, "ocr", now_ms)
                except Exception as e:
                    log_error(img_path, remote_key, f"ocr: {e}")

            if labeler is not None:
                try:
                    db.set_labels(checksum, list(labeler.label(img_path)))
                    db.mark_scanned(checksum, "label", now_ms)
                except Exception as e:
                    log_error(img_path, remote_key, f"label: {e}")

            if (i + 1) % 50 == 0:
                db.commit()
                print(f"  ML: {i + 1}/{len(asset_list)}")

        db.commit()

        if embedder is not None and embedded_assets:
            threshold = args.face_threshold if args.face_threshold is not None else cfg.face_cluster_threshold
            surviving = cluster_faces(db.conn(), threshold=threshold)
            # Exactly one crop per surviving person; nothing orphaned in .thumbs/faces/.
            face_crops = {pid: crop for pid, crop in face_crops.items() if pid in surviving}

            for checksum, remote_key in embedded_assets.items():
                gz = build_sidecar_json(db.conn(), checksum)
                if gz is None:
                    continue
                sidecar_key = f".faces/{remote_key}.json.gz"
                sidecar_items.append((sidecar_key, gz, "application/json"))
                db.set_face_sidecar_key(checksum, sidecar_key)
            db.commit()
            embedder.close()

    if args.dry_run:
        print("Dry run — skipping output.")
        db.close()
        return

    # ── Build sink ─────────────────────────────────────────────────────────
    if no_upload:
        sink = LocalWriter(no_upload)
        sink_label = f"local:{no_upload}"
    else:
        s3_client = build_s3_client(cfg)
        sink = (s3_client, cfg.bucket)
        sink_label = f"s3://{cfg.bucket}"

    if args.skip_ingestion:
        print("Skipping file ingestion (--skip-ingestion).")
    else:
        # ── Phase 4: Write originals ───────────────────────────────────────
        print(f"\nWriting originals -> {sink_label} (workers={cfg.upload_workers}) ...")
        for remote_key, _checksum, photo in asset_list:
            if progress.is_original_done(remote_key):
                continue
            ct = content_type_for(photo.extension)
            try:
                write_file(sink, remote_key, photo.local_path, ct)
                progress.mark_original_done(remote_key)
            except Exception as e:
                log_error(photo.local_path, remote_key, f"upload: {e}")
        print("Originals done.")

        # ── Phase 5: Write thumbnails ──────────────────────────────────────
        print("Generating and writing thumbnails ...")
        thumb_items = []
        for remote_key, _checksum, photo in asset_list:
            if progress.is_thumb_done(remote_key):
                continue
            thumb = (generate_video_thumbnail(photo.local_path)
                     if photo.is_video
                     else generate_thumbnail(photo.local_path))
            if thumb:
                thumb_key = f".thumbs/{remote_key}"
                thumb_items.append((thumb_key, thumb, "image/jpeg"))

        def _mark_thumb(key):
            progress.mark_thumb_done(key.removeprefix(".thumbs/"))

        write_all(sink, thumb_items, cfg.upload_workers, _mark_thumb)
        print(f"Thumbnails done ({len(thumb_items)} written).")

        # ── Phase 6: Write face crops and sidecars ─────────────────────────
        face_items = [(f".thumbs/faces/{pid}.jpg", crop, "image/jpeg") for pid, crop in face_crops.items()]
        if face_items or sidecar_items:
            print(f"Writing {len(face_items)} face crops and {len(sidecar_items)} face sidecars ...")
            write_all(sink, face_items + sidecar_items, cfg.upload_workers)
            print("Faces done.")

    # ── Phase 7: Write DB ──────────────────────────────────────────────────
    db.close()
    print("Compressing and writing database ...")
    with open(args.db_path, "rb") as f:
        db_bytes = f.read()
    db_gz_bytes = gzip.compress(db_bytes)
    write_all(sink, [(".meta/s3immich.db.gz", db_gz_bytes, "application/octet-stream")])
    print(f"Done. Database -> {sink_label}/.meta/s3immich.db.gz")

    # Status file: the rewritten app no longer reads it (see status_payload's
    # docstring), but it is cheap and other tooling may.
    asset_count = len({c for _, c, _ in asset_list})
    status = status_payload(asset_count=asset_count)
    write_all(sink, [(".meta/db-status.json", status, "application/json")])
    print(f"Status file written: {sink_label}/.meta/db-status.json")
    print(f"Total assets: {asset_count}")


if __name__ == "__main__":
    main()
