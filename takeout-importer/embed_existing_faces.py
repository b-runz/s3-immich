#!/usr/bin/env python3
"""One-off CLI: embed all already-detected face crops and then cluster them.

Usage
-----
python embed_existing_faces.py \\
    --db PATH \\
    --thumbs-root PATH \\
    [--model PATH] \\
    [--threshold 0.40]

The script reads every asset_face_entity row where face_embedding IS NULL,
loads the face thumbnail from {thumbs_root}/.thumbs/{face_asset_id},
embeds it with MobileFaceNet, stores the raw float32 bytes back into the DB,
then runs cluster_faces() at the end.
"""

import argparse
import os
import sqlite3
import sys

_DEFAULT_MODEL = os.path.join(os.path.dirname(__file__), "mobilefacenet.tflite")


def _parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(
        description="Embed face crops stored in a local S3 mirror and cluster them."
    )
    p.add_argument("--db", required=True, metavar="PATH",
                   help="Path to the Immich mobile SQLite DB file.")
    p.add_argument("--thumbs-root", required=True, metavar="PATH",
                   help="Root directory of the local S3 mirror "
                        "(faces are at <thumbs-root>/.thumbs/faces/<person_id>.jpg).")
    p.add_argument("--model", default=_DEFAULT_MODEL, metavar="PATH",
                   help=f"Path to mobilefacenet.tflite. Default: {_DEFAULT_MODEL}")
    p.add_argument("--threshold", type=float, default=0.40, metavar="FLOAT",
                   help="DBSCAN cosine-distance eps for clustering (default: 0.40).")
    return p.parse_args()


def main() -> None:
    args = _parse_args()

    # Validate model path early so the error is clear.
    if not os.path.isfile(args.model):
        print(
            f"ERROR: MobileFaceNet model not found: {args.model}\n"
            "Download mobilefacenet.tflite and place it in the takeout-importer/ directory,\n"
            "or pass --model PATH to specify its location.",
            file=sys.stderr,
        )
        sys.exit(1)

    # Import after path check so missing tflite-runtime gives a clean error too.
    from embed_pipeline import MobileFaceNetEmbedder
    from face_cluster import cluster_faces

    conn = sqlite3.connect(args.db)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode = WAL")

    # Add face_embedding column if the DB pre-dates the schema change.
    cols = {r[1] for r in conn.execute("PRAGMA table_info(asset_face_entity)").fetchall()}
    if "face_embedding" not in cols:
        conn.execute("ALTER TABLE asset_face_entity ADD COLUMN face_embedding BLOB")
        conn.commit()
        print("embed_existing_faces: added face_embedding column to asset_face_entity.")

    # Fetch all faces without embeddings, joining person_entity for face_asset_id.
    # face_asset_id in person_entity is stored as "faces/{person_id}.jpg".
    rows = conn.execute(
        """
        SELECT afe.id AS face_id,
               pe.face_asset_id AS face_asset_id
        FROM   asset_face_entity afe
        JOIN   person_entity pe ON pe.id = afe.person_id
        WHERE  afe.face_embedding IS NULL
          AND  pe.face_asset_id IS NOT NULL
        """
    ).fetchall()

    total = len(rows)
    if total == 0:
        print("embed_existing_faces: no un-embedded faces found.")
        conn.close()
        cluster_faces(args.db, threshold=args.threshold)
        return

    print(f"embed_existing_faces: {total} faces to embed.")

    embedder = MobileFaceNetEmbedder(args.model)
    processed = 0
    skipped = 0

    for row in rows:
        face_id      = row["face_id"]
        face_asset_id = row["face_asset_id"]  # e.g. "faces/<uuid>.jpg"

        thumb_path = os.path.join(args.thumbs_root, ".thumbs", face_asset_id)

        if not os.path.isfile(thumb_path):
            print(f"  WARN: thumb not found, skipping: {thumb_path}", file=sys.stderr)
            skipped += 1
            continue

        try:
            with open(thumb_path, "rb") as fh:
                jpeg_bytes = fh.read()
            embedding = embedder.embed(jpeg_bytes)
            conn.execute(
                "UPDATE asset_face_entity SET face_embedding = ? WHERE id = ?",
                (embedding.tobytes(), face_id),
            )
        except Exception as exc:
            print(f"  WARN: failed to embed face {face_id}: {exc}", file=sys.stderr)
            skipped += 1
            continue

        processed += 1
        if processed % 100 == 0 or processed == total - skipped:
            print(f"  embedded {processed}/{total - skipped} faces "
                  f"(skipped {skipped})...")

    conn.commit()
    conn.close()
    embedder.close()

    print(f"embed_existing_faces: {processed} faces embedded, {skipped} skipped.")
    print("embed_existing_faces: running clustering...")

    cluster_faces(args.db, threshold=args.threshold)


if __name__ == "__main__":
    main()
