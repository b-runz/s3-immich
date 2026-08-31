#!/usr/bin/env python3
"""One-off CLI: embed every label already in asset_label_entity that has no
row in label_embedding_entity yet.

label_embedder.resolve() only ever runs at the moment db_builder.py inserts a
*new* label row (see db_builder.py's insert_label()). It was added on
2026-07-30, well after the original bulk Takeout import populated
asset_label_entity, so every label from that import — and any other label
inserted before this feature existed — was never sent through it. This script
walks the backlog once so "did you mean" (SearchHandler.semanticSuggestions on
mobile) has embeddings to compare against for the full label vocabulary, not
just labels imported after 2026-07-30.

Confirmed via the live device DB and the current cloud snapshot (2026-08-06):
labels themselves are complete everywhere (~2090 distinct labels, including
"cat"), but label_embedding_entity only has 99 rows — this backlog is real and
there is no existing backup anywhere with more embeddings already computed.

How to run this on a fresh machine
-----------------------------------
1. Get the repo and `cd` into this directory:
     git clone <this repo> && cd immich-mobile-with-history/takeout-importer
   (or `git pull` if it's already checked out).

2. Set up the Python environment:
     python -m venv .venv
     .venv\\Scripts\\activate   (Windows)  /  source .venv/bin/activate  (macOS/Linux)
     pip install -r requirements.txt

3. Provide `.env` in this directory (it's gitignored, not in the repo — copy
   it from wherever the project's credentials are kept, or create it from
   `.env.example`). It must contain the S3_* keys (to pull/push the synced DB)
   and GEMINI_API_KEY (to call the embedding API — get this from wherever the
   mobile app's GcvConfig key came from; it's the same key).

4. Pull the current synced DB down from S3 and decompress it:
     python -c "
     import gzip, shutil
     from config import TakeoutConfig
     from s3_uploader import build_s3_client
     cfg = TakeoutConfig.from_env(require_s3=True)
     s3 = build_s3_client(cfg)
     s3.download_file(cfg.bucket, '.meta/s3immich.db.gz', 's3immich.db.gz')
     with gzip.open('s3immich.db.gz', 'rb') as f_in, open('s3immich.db', 'wb') as f_out:
         shutil.copyfileobj(f_in, f_out)
     "

5. Run the backfill:
     python embed_existing_labels.py --db s3immich.db

6. Push the updated DB back to S3 (same key the app's DbSyncService reads —
   see lib/services/db_sync.service.dart's `_remoteKey`) so every device picks
   up the new embeddings on its next pull:
     python -c "
     import gzip, shutil
     from config import TakeoutConfig
     from s3_uploader import build_s3_client
     cfg = TakeoutConfig.from_env(require_s3=True)
     s3 = build_s3_client(cfg)
     with open('s3immich.db', 'rb') as f_in, gzip.open('s3immich.db.gz', 'wb') as f_out:
         shutil.copyfileobj(f_in, f_out)
     s3.upload_file('s3immich.db.gz', cfg.bucket, '.meta/s3immich.db.gz')
     "

7. Republish `.meta/db-status.json`. Do not skip this — step 6 alone does
   nothing for any phone, and loses the embeddings on the next backup cycle.

   The phones gate their download on that file: DbSyncService.pull() only
   re-downloads `.meta/s3immich.db.gz` when the status file's `lastModified`
   is newer than the device's own last sync time. Leave it untouched and no
   device ever fetches the DB step 6 just uploaded, so the first phone to
   push() overwrites it with its own copy — which has no
   label_embedding_entity rows for this backlog.

   `assetCount` in that file is a safety mechanism, not decoration:
   push() refuses to upload a DB holding fewer assets than the published
   count, which is what stops an empty local DB replacing a populated
   remote. So the number has to be read from the DB that was actually
   uploaded, not carried over from an older run:
     python -c "
     import sqlite3
     from config import TakeoutConfig
     from db_builder import status_payload
     from s3_uploader import build_s3_client
     conn = sqlite3.connect('s3immich.db')
     count = conn.execute('SELECT COUNT(*) FROM remote_asset_entity').fetchone()[0]
     conn.close()
     cfg = TakeoutConfig.from_env(require_s3=True)
     s3 = build_s3_client(cfg)
     s3.put_object(Bucket=cfg.bucket, Key='.meta/db-status.json',
                   Body=status_payload(asset_count=count),
                   ContentType='application/json')
     print(f'db-status.json published, assetCount={count}')
     "

   Run it after step 6, never before: a status file pointing at a db.gz that
   has not landed yet tells every phone to merge the old one and then treat
   itself as up to date.

Direct usage (if you already have a local DB file to backfill)
----------------------------------------------------------------
python embed_existing_labels.py --db PATH

Requires GEMINI_API_KEY, either in `.env` or already exported in the shell.
"""

import argparse
import os
import sqlite3
import sys

from dotenv import load_dotenv

import label_embedder


def _parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(
        description="Embed labels already in asset_label_entity that have no row in label_embedding_entity."
    )
    p.add_argument("--db", required=True, metavar="PATH",
                   help="Path to the Immich mobile SQLite DB file.")
    return p.parse_args()


def main() -> None:
    args = _parse_args()

    load_dotenv()  # picks up GEMINI_API_KEY from .env; no-op if already exported

    if not os.getenv("GEMINI_API_KEY"):
        print(
            "ERROR: GEMINI_API_KEY is not set. label_embedder.resolve() silently "
            "no-ops without it, which is exactly the kind of silent gap this "
            "script exists to close — set it in .env or the environment first.",
            file=sys.stderr,
        )
        sys.exit(1)

    conn = sqlite3.connect(args.db)
    conn.execute("PRAGMA journal_mode = WAL")

    # A DB pulled straight from S3 may predate this table (it's created lazily
    # by db_builder.py/DbSyncService) — same defensive pattern as
    # embed_existing_faces.py's has_embedding column backfill.
    conn.execute("""
        CREATE TABLE IF NOT EXISTS label_embedding_entity (
            label TEXT NOT NULL,
            embedding BLOB NOT NULL,
            model TEXT NOT NULL,
            resolved_at INTEGER NOT NULL,
            PRIMARY KEY (label)
        )
    """)

    rows = conn.execute(
        """
        SELECT DISTINCT lower(a.label) AS label
        FROM asset_label_entity a
        LEFT JOIN label_embedding_entity e ON e.label = lower(a.label)
        WHERE e.label IS NULL
        """
    ).fetchall()
    labels = [r[0] for r in rows if r[0]]

    total = len(labels)
    if total == 0:
        print("embed_existing_labels: no un-embedded labels found.")
        conn.close()
        return

    print(f"embed_existing_labels: {total} labels to embed.")

    processed = 0
    skipped = 0
    for i, label in enumerate(labels, start=1):
        label_embedder.resolve(conn, [label])
        if conn.execute(
            "SELECT 1 FROM label_embedding_entity WHERE label = ?", (label,)
        ).fetchone():
            processed += 1
        else:
            skipped += 1
            print(f"  WARN: failed to embed label {label!r}", file=sys.stderr)

        if i % 50 == 0 or i == total:
            conn.commit()
            print(f"  embedded {processed}/{total} labels (skipped {skipped})...")

    conn.close()
    print(f"embed_existing_labels: {processed} labels embedded, {skipped} skipped.")


if __name__ == "__main__":
    main()
