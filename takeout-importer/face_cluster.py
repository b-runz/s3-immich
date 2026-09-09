"""Face clustering with stable person ids.

Runs once per import over every embedded face (DBSCAN, cosine distance,
min_samples=1 so every face lands in some cluster). The one rule that
matters: a cluster is named by the *existing* person_id of its central face
— the member with the smallest mean cosine distance to the others — never
by a freshly minted UUID. The pipeline has already queued that face's crop
at .thumbs/faces/{person_id}.jpg, so the survivor's cover exists without
renaming anything, and the ids the phone later sees never churn. See the
unified-asset-model spec's "Person ids are stable" section.
"""

from __future__ import annotations

import sqlite3
import uuid

import numpy as np


def _surviving_person_ids(conn: sqlite3.Connection) -> set[str]:
    rows = conn.execute("SELECT DISTINCT person_id FROM gallery_face WHERE person_id != ''").fetchall()
    return {r[0] for r in rows}


def cluster_faces(conn: sqlite3.Connection, threshold: float = 0.40) -> set[str]:
    """Cluster every face that has a vector in the attached `vectors` store,
    re-point faces at their cluster's person, delete person rows nothing
    references any more, and return the set of person ids still in use.

    `conn` must already have the vector store ATTACHed as `vectors`
    (face_sidecar.attach_vector_store). `threshold` is DBSCAN eps in cosine
    distance (0 = identical, 1 = orthogonal).
    """
    try:
        from sklearn.cluster import DBSCAN
    except ImportError as exc:
        raise ImportError("scikit-learn is not installed. Install it with: pip install scikit-learn>=1.4") from exc

    rows = conn.execute(
        """
        SELECT f.face_id AS face_id, f.person_id AS person_id, v.embedding AS embedding
        FROM gallery_face f
        JOIN vectors.face_vectors v ON v.face_id = f.face_id
        ORDER BY f.face_id
        """
    ).fetchall()

    if not rows:
        print("cluster_faces: no embedded faces found - nothing to cluster.")
        return _surviving_person_ids(conn)

    face_ids = [r["face_id"] for r in rows]
    person_ids = [r["person_id"] for r in rows]
    X = np.stack([np.frombuffer(r["embedding"], dtype=np.float32) for r in rows])

    print(f"cluster_faces: clustering {len(face_ids)} faces (eps={threshold})...")
    labels = DBSCAN(metric="cosine", eps=threshold, min_samples=1, n_jobs=-1).fit_predict(X)

    clusters: dict[int, list[int]] = {}
    for idx, lbl in enumerate(labels):
        clusters.setdefault(int(lbl), []).append(idx)

    face_to_person: dict[str, str] = {}
    for indices in clusters.values():
        if len(indices) == 1:
            central_idx = indices[0]
        else:
            vecs = X[indices]
            cos_dist = np.clip(1.0 - vecs @ vecs.T, 0.0, 2.0)
            central_idx = indices[int(np.argmin(cos_dist.mean(axis=1)))]

        cluster_person = person_ids[central_idx]
        if not cluster_person:
            # A face inserted without a person (not the pipeline's doing, but
            # cheap to be safe about): mint once, here, and keep it.
            cluster_person = str(uuid.uuid4())
            conn.execute(
                "INSERT OR IGNORE INTO person (person_id, name, cover_face_id, is_confirmed) VALUES (?, '', '', 0)",
                (cluster_person,),
            )
        for idx in indices:
            face_to_person[face_ids[idx]] = cluster_person

    conn.executemany(
        "UPDATE gallery_face SET person_id = ? WHERE face_id = ?",
        [(pid, fid) for fid, pid in face_to_person.items()],
    )
    conn.execute(
        "DELETE FROM person WHERE person_id NOT IN (SELECT DISTINCT person_id FROM gallery_face)"
    )
    conn.commit()

    surviving = _surviving_person_ids(conn)
    print(f"cluster_faces: done - {len(face_to_person)} faces across {len(clusters)} clusters, "
          f"{len(surviving)} people remain.")
    return surviving
