import os
import struct
import time

import requests

MODEL = "gemini-embedding-001"

# Labels whose resolution already failed during THIS process run.
#
# Deliberately process-lifetime only — never persisted to a file or the DB, per
# the design's "no persisted failed state" decision. Its only job is to bound a
# persistent failure (bad/restricted key, 429, no network) to ONE blocking
# request per distinct label per run, instead of one per (asset, label) pair,
# which on a large library is a very long stall for zero benefit. A fresh
# process starts with an empty set and retries everything.
_failed_labels: set[str] = set()


def resolve(conn, labels: list[str]) -> None:
    api_key = os.getenv("GEMINI_API_KEY")
    if not api_key:
        return

    for raw in labels:
        label = raw.lower()
        if not label:
            continue
        if label in _failed_labels:
            continue

        # Everything per-label lives inside this try — including the cache-check
        # SELECT — so no failure here (missing table, dead connection, network
        # error, bad payload) can escape into the caller's loop over the rest of
        # this asset's labels.
        try:
            existing = conn.execute(
                "SELECT 1 FROM label_embedding_entity WHERE label = ?", (label,)
            ).fetchone()
            if existing:
                continue

            resp = requests.post(
                f"https://generativelanguage.googleapis.com/v1beta/models/{MODEL}:embedContent?key={api_key}",
                json={
                    "content": {"parts": [{"text": label}]},
                    "outputDimensionality": 768,
                },
                timeout=10,
            )
            resp.raise_for_status()
            values = resp.json()["embedding"]["values"]
            blob = struct.pack(f"<{len(values)}f", *values)
            conn.execute(
                "INSERT OR IGNORE INTO label_embedding_entity (label, embedding, model, resolved_at) VALUES (?, ?, ?, ?)",
                (label, blob, MODEL, int(time.time() * 1000)),
            )
        except Exception:
            _failed_labels.add(label)
            continue
