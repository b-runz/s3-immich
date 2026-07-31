#!/usr/bin/env python3
"""One-off CLI: embed all already-detected face crops and then cluster them.

Usage
-----
python embed_existing_faces.py \\
    --db PATH \\
    --thumbs-root PATH \\
    [--model PATH] \\
    [--threshold 0.40]

The script reads every asset_face_entity row where has_embedding = 0,
loads the face thumbnail from {thumbs_root}/.thumbs/{face_asset_id}, embeds
it with MobileFaceNet, and stores the raw float32 vector in the local,
never-uploaded vector store (face_vectors.db) instead of the synced DB —
flipping the row's has_embedding flag to 1. A gzip'd JSON sidecar
(.faces/{asset_id}.json.gz) is written under --thumbs-root for every touched
asset so other devices can rehydrate the vectors. Any face_embedding BLOB
data left over from a prior run of this same script (before this
sidecar-vector change) is migrated into the vector store first. The script
then runs cluster_faces() at the end.
"""

import argparse
import os
import sqlite3
import sys

from face_sidecar import attach_vector_store, build_sidecar_json, default_vectors_path, store_embedding
from local_writer import LocalWriter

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


def _write_sidecars(conn: sqlite3.Connection, thumbs_root: str, touched_assets: set) -> None:
    """Write a gzip'd JSON sidecar under thumbs_root for every touched asset."""
    if not touched_assets:
        return
    print(f"embed_existing_faces: writing {len(touched_assets)} face sidecar files...")
    sink = LocalWriter(thumbs_root)
    for asset_id in touched_assets:
        gz = build_sidecar_json(conn, asset_id)
        if gz is not None:
            sink.put(f".faces/{asset_id}.json.gz", gz, "application/json")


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

    # Add has_embedding column if the DB pre-dates the sidecar-vector change.
    cols = {r[1] for r in conn.execute("PRAGMA table_info(asset_face_entity)").fetchall()}
    if "has_embedding" not in cols:
        conn.execute(
            "ALTER TABLE asset_face_entity ADD COLUMN has_embedding "
            "INTEGER NOT NULL DEFAULT 0 CHECK (has_embedding IN (0,1))"
        )
        conn.commit()
        print("embed_existing_faces: added has_embedding column to asset_face_entity.")
    attach_vector_store(conn, default_vectors_path(args.db))

    touched_assets: set[str] = set()

    # One-time migration: this DB may already have face_embedding data from a
    # prior run of this same script, before the sidecar-vector change. Move it
    # into the local vector store, flip the flag, then drop the dead column.
    if "face_embedding" in cols:
        legacy_rows = conn.execute(
            "SELECT id, asset_id, face_embedding FROM asset_face_entity WHERE face_embedding IS NOT NULL"
        ).fetchall()
        for legacy_row in legacy_rows:
            store_embedding(conn, legacy_row["id"], legacy_row["face_embedding"])
            touched_assets.add(legacy_row["asset_id"])
        conn.execute("UPDATE asset_face_entity SET face_embedding = NULL")
        try:
            conn.execute("ALTER TABLE asset_face_entity DROP COLUMN face_embedding")
        except sqlite3.OperationalError:
            pass  # bundled sqlite3 predates DROP COLUMN — leaving it NULL is safe.
        conn.commit()
        conn.execute("VACUUM")  # reclaim the freed BLOB page space (must run outside a transaction).
        print(f"embed_existing_faces: migrated {len(legacy_rows)} legacy embeddings "
              "to the local vector store.")

    # Fetch all faces without embeddings, joining person_entity for face_asset_id.
    # face_asset_id in person_entity is stored as "faces/{person_id}.jpg".
    rows = conn.execute(
        """
        SELECT afe.id AS face_id,
               afe.asset_id AS asset_id,
               pe.face_asset_id AS face_asset_id
        FROM   asset_face_entity afe
        JOIN   person_entity pe ON pe.id = afe.person_id
        WHERE  afe.has_embedding = 0
          AND  pe.face_asset_id IS NOT NULL
        """
    ).fetchall()

    total = len(rows)
    if total == 0:
        print("embed_existing_faces: no un-embedded faces found.")
        _write_sidecars(conn, args.thumbs_root, touched_assets)
        conn.close()
        cluster_faces(args.db, threshold=args.threshold)
        return

    print(f"embed_existing_faces: {total} faces to embed.")

    embedder = MobileFaceNetEmbedder(args.model)
    processed = 0
    skipped = 0

    for row in rows:
        face_id       = row["face_id"]
        asset_id      = row["asset_id"]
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
            store_embedding(conn, face_id, embedding.tobytes())
            touched_assets.add(asset_id)
        except Exception as exc:
            print(f"  WARN: failed to embed face {face_id}: {exc}", file=sys.stderr)
            skipped += 1
            continue

        processed += 1
        if processed % 100 == 0 or processed == total - skipped:
            print(f"  embedded {processed}/{total - skipped} faces "
                  f"(skipped {skipped})...")

    conn.commit()

    _write_sidecars(conn, args.thumbs_root, touched_assets)

    conn.close()
    embedder.close()

    print(f"embed_existing_faces: {processed} faces embedded, {skipped} skipped.")
    print("embed_existing_faces: running clustering...")

    cluster_faces(args.db, threshold=args.threshold)


if __name__ == "__main__":
    main()
