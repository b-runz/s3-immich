import os
import struct
import time

import requests


def resolve(conn, labels: list[str]) -> None:
    api_key = os.getenv("GEMINI_API_KEY")
    if not api_key:
        return

    for raw in labels:
        label = raw.lower()
        if not label:
            continue

        existing = conn.execute(
            "SELECT 1 FROM label_embedding_entity WHERE label = ?", (label,)
        ).fetchone()
        if existing:
            continue

        try:
            resp = requests.post(
                f"https://generativelanguage.googleapis.com/v1beta/models/gemini-embedding-001:embedContent?key={api_key}",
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
                (label, blob, "gemini-embedding-001", int(time.time() * 1000)),
            )
        except Exception:
            continue
