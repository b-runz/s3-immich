"""Face clustering using DBSCAN on MobileFaceNet cosine embeddings.

Reads asset_face_entity rows with face_embedding set, clusters them, then
writes new person_entity rows (one per cluster) and updates asset_face_entity
to point each face at its new cluster person.  Orphaned person rows are purged.
"""

import sqlite3
import uuid
from datetime import datetime, timezone

import numpy as np

from face_sidecar import attach_vector_store, default_vectors_path


def _now_iso() -> str:
    return datetime.now(tz=timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.000Z')


def cluster_faces(db_path: str, threshold: float = 0.40, vectors_path: str | None = None) -> None:
    """Cluster all faces in the DB and rewrite person_entity / asset_face_entity.

    Parameters
    ----------
    db_path:      path to the SQLite DB file
    threshold:    DBSCAN eps in cosine distance units (0 = identical, 1 = orthogonal)
    vectors_path: path to the local-only face_vectors.db; defaults to a file
                  named face_vectors.db alongside db_path.
    """
    try:
        from sklearn.cluster import DBSCAN
    except ImportError as exc:
        raise ImportError(
            "scikit-learn is not installed. "
            "Install it with: pip install scikit-learn>=1.4"
        ) from exc

    conn = sqlite3.connect(db_path)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    conn.execute("PRAGMA journal_mode = WAL")
    attach_vector_store(conn, vectors_path or default_vectors_path(db_path))

    # ── 1. Load all faces that have embeddings ─────────────────────────────
    rows = conn.execute(
        """
        SELECT f.id AS id, f.person_id AS person_id, v.embedding AS face_embedding
        FROM asset_face_entity f
        JOIN vectors.face_vectors v ON v.face_id = f.id
        """
    ).fetchall()

    if not rows:
        print("cluster_faces: no embedded faces found — nothing to cluster.")
        conn.close()
        return

    face_ids    = [r["id"]           for r in rows]
    person_ids  = [r["person_id"]    for r in rows]
    embeddings  = [
        np.frombuffer(r["face_embedding"], dtype=np.float32)
        for r in rows
    ]

    X = np.stack(embeddings)  # shape [N, 512]

    print(f"cluster_faces: clustering {len(face_ids)} faces (eps={threshold})...")

    # ── 2. DBSCAN with cosine metric ───────────────────────────────────────
    labels = DBSCAN(
        metric="cosine",
        eps=threshold,
        min_samples=1,
        n_jobs=-1,
    ).fit_predict(X)

    unique_labels = sorted(set(labels))
    print(f"cluster_faces: {len(unique_labels)} clusters found.")

    now = _now_iso()

    # ── 3. Build clusters and pick central face ────────────────────────────
    # cluster_label -> list of indices into face_ids / embeddings
    clusters: dict[int, list[int]] = {}
    for idx, lbl in enumerate(labels):
        clusters.setdefault(lbl, []).append(idx)

    # ── 4. Insert new person rows and collect face→new_person mapping ──────
    face_to_new_person: dict[str, str] = {}  # face_id -> new person UUID

    for lbl, indices in clusters.items():
        new_person_id = str(uuid.uuid4())

        if len(indices) == 1:
            central_idx = indices[0]
        else:
            # Pick face with smallest mean cosine distance to all cluster members
            cluster_vecs = X[indices]  # [k, 512]
            # cosine distance = 1 - dot(a, b) for L2-normed vectors
            # dot product matrix [k, k]
            dot = cluster_vecs @ cluster_vecs.T
            # clamp to [0, 2] to avoid numerical noise outside [−1, 1] cosine range
            cos_dist = np.clip(1.0 - dot, 0.0, 2.0)
            mean_dist = cos_dist.mean(axis=1)  # [k]
            central_local = int(np.argmin(mean_dist))
            central_idx = indices[central_local]

        # face_asset_id for person_entity is the old person_id of the central face
        # stored as "faces/{person_id}.jpg"
        central_old_person_id = person_ids[central_idx]
        face_asset_id = (
            f"faces/{central_old_person_id}.jpg"
            if central_old_person_id
            else None
        )

        conn.execute(
            """
            INSERT OR IGNORE INTO person_entity
              (id, created_at, updated_at, owner_id, name,
               face_asset_id, is_favorite, is_hidden)
            VALUES (?, ?, ?, 'local-user', '', ?, 0, 0)
            """,
            (new_person_id, now, now, face_asset_id),
        )

        for idx in indices:
            face_to_new_person[face_ids[idx]] = new_person_id

    # ── 5. Update asset_face_entity with new person assignments ───────────
    # Batch into executemany for performance
    conn.executemany(
        "UPDATE asset_face_entity SET person_id = ? WHERE id = ?",
        [(new_pid, fid) for fid, new_pid in face_to_new_person.items()],
    )

    # ── 6. Delete orphaned person_entity rows ─────────────────────────────
    conn.execute(
        """
        DELETE FROM person_entity
        WHERE id NOT IN (
            SELECT DISTINCT person_id FROM asset_face_entity
            WHERE person_id IS NOT NULL
        )
        """
    )

    conn.commit()
    conn.close()

    print(
        f"cluster_faces: done — {len(face_to_new_person)} faces reassigned "
        f"across {len(unique_labels)} clusters."
    )
