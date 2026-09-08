import 'dart:async';

import 'package:drift/drift.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/repositories/person_api.repository.dart';

/// Stand-in for `DriftPerson.createdAt`/`updatedAt` — `person` has no such
/// columns under this schema (`lib/infrastructure/db/gallery_schema.dart`'s
/// `PersonEntity` carries only `personId`/`name`/`coverFaceId`/
/// `isConfirmed`), same reasoning as `RemoteAlbumService`'s own
/// `_unpersistedTimestamp` (`lib/domain/services/remote_album.service.dart`)
/// for a model field with nothing to back it.
final _unpersistedTimestamp = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

/// People are relational under this schema, not tokenised — see the design
/// spec's "People are relational, not tokenised" section
/// (`docs/superpowers/specs/2026-09-03-unified-asset-model-design.md`).
/// "Photos of person X" goes through `AssetQueries.byPerson`/
/// `searchWithPerson`; the reverse direction — every person, or every
/// person on one asset — has no query surface anywhere yet, so this class
/// adds its own raw-SQL joins against `person`/`gallery_face`/
/// `gallery_asset` rather than growing `AssetQueries` (whose own doc
/// comment scopes it to reads that start from `gallery_asset`; these start
/// from `person`).
class DriftPeopleService {
  final Drift _drift;
  final PersonApiRepository _personApiRepository;

  late final $PersonEntityTable _people = $PersonEntityTable(_drift);
  late final $GalleryFaceEntityTable _faces = $GalleryFaceEntityTable(_drift);
  late final $GalleryAssetEntityTable _assets = $GalleryAssetEntityTable(_drift);

  DriftPeopleService(this._drift, this._personApiRepository);

  Future<DriftPerson?> get(String personId) async {
    final row = await (_drift.select(_people)
          ..where((t) => t.personId.equals(personId))
          ..limit(1))
        .getSingleOrNull();
    return row == null ? null : _toDriftPerson(row);
  }

  /// Every distinct person with a face on [remoteAssetId]
  /// (`gallery_asset.remote_key` — what `RemoteAsset.id`/
  /// `LocalAsset.remoteAssetId` actually hold, see `asset_mapper.dart`).
  /// No cover-face bounding box is populated here, matching the pre-Task-0
  /// repository's own `getAssetPeople`, which only ever populated the box
  /// in `getAllPeople`/`watchAllPeople`.
  Future<List<DriftPerson>> getAssetPeople(String remoteAssetId) async {
    final rows = await _drift.customSelect(
      'SELECT DISTINCT p.person_id, p.name, p.cover_face_id, p.is_confirmed '
      'FROM person p '
      'JOIN gallery_face f ON f.person_id = p.person_id '
      'JOIN gallery_asset a ON a.checksum = f.checksum '
      'WHERE a.remote_key = ?',
      variables: [Variable.withString(remoteAssetId)],
      readsFrom: {_people, _faces, _assets},
    ).get();

    return rows.map((row) => _toDriftPerson(_people.map(row.data))).toList();
  }

  Future<List<DriftPerson>> getAllPeople() async {
    final rows = await _allPeopleQuery().get();
    return rows.map(_rowToPersonWithCover).toList();
  }

  Stream<List<DriftPerson>> watchAllPeople() {
    return _allPeopleQuery().watch().map((rows) => rows.map(_rowToPersonWithCover).toList());
  }

  /// One row per person, restricted to people with at least one face on a
  /// currently-visible (`AssetVisibility.timeline`) asset — mirrors the old
  /// `DriftPeopleRepository.getAllPeople`/`watchAllPeople`'s visibility
  /// filter (`git show 442babfa:lib/infrastructure/repositories/people.repository.dart`).
  /// Ordered named-first, then by how many distinct assets they appear in,
  /// same as the old `ORDER BY`. `cover_face_id` is joined back to its own
  /// `gallery_face` row for the bounding box — a real "the person's
  /// designated cover" join now that `PersonEntity.coverFaceId` exists,
  /// unlike the old schema's arbitrary "whichever face the `GROUP BY`
  /// happened to keep."
  ///
  /// Simplification versus the old query: a named person whose faces are
  /// now all on archived/deleted assets (previously kept via `HAVING ... OR
  /// name != ''`) no longer appears here. This fork's hard-delete-only,
  /// no-trash-can model (see the design spec's Non-Goals) makes that a
  /// defensible narrowing rather than behavior worth chasing.
  Selectable<QueryRow> _allPeopleQuery() {
    return _drift.customSelect(
      'SELECT p.person_id, p.name, p.cover_face_id, p.is_confirmed, '
      'cf.bounding_box_x1 AS cover_x1, cf.bounding_box_y1 AS cover_y1, '
      'cf.bounding_box_x2 AS cover_x2, cf.bounding_box_y2 AS cover_y2 '
      'FROM person p '
      'JOIN gallery_face f ON f.person_id = p.person_id '
      'JOIN gallery_asset a ON a.checksum = f.checksum AND a.visibility = ? '
      'LEFT JOIN gallery_face cf ON cf.face_id = p.cover_face_id '
      'GROUP BY p.person_id '
      "ORDER BY (p.name != '') DESC, COUNT(DISTINCT f.checksum) DESC",
      variables: [Variable.withInt(AssetVisibility.timeline.index)],
      readsFrom: {_people, _faces, _assets},
    );
  }

  DriftPerson _rowToPersonWithCover(QueryRow row) => _toDriftPerson(_people.map(row.data), coverRow: row);

  DriftPerson _toDriftPerson(PersonEntityData person, {QueryRow? coverRow}) {
    return DriftPerson(
      id: person.personId,
      createdAt: _unpersistedTimestamp,
      updatedAt: _unpersistedTimestamp,
      ownerId: '',
      name: person.name,
      // `cover_face_id` is empty for every person `ml_worker.service.dart`/
      // `person_clustering.dart` create going forward — those write the crop
      // straight to `faces/$personId.jpg`, so deriving that same key from
      // `person_id` is correct for them. But the Task 13 migration carried
      // the *old* schema's `person_entity.face_asset_id` verbatim into this
      // column for every pre-existing person, and that value is not always
      // `faces/$personId.jpg` — the old app sometimes keyed a person's crop
      // by the id of the face that first created it (or, if cropping failed,
      // by the source photo's own key). Recomputing the key from personId
      // for those rows points at an S3 object that was never uploaded —
      // silently blank avatars for anyone whose historical crop key differs
      // from their person id. Preferring the migrated value whenever it is
      // non-empty is what actually resolves to the object that exists.
      faceAssetId: person.coverFaceId.isNotEmpty ? person.coverFaceId : 'faces/${person.personId}.jpg',
      isFavorite: false,
      isHidden: false,
      color: null,
      // GAP: no `birthday` column on `person` under this schema — see
      // `updateBrithday`'s doc comment below.
      birthDate: null,
      faceBboxX1: coverRow?.readNullable<int>('cover_x1'),
      faceBboxY1: coverRow?.readNullable<int>('cover_y1'),
      faceBboxX2: coverRow?.readNullable<int>('cover_x2'),
      faceBboxY2: coverRow?.readNullable<int>('cover_y2'),
    );
  }

  /// Naming a person is itself a confirmation act, not just a label change
  /// — see the design spec's "Person ids are stable" section: "once the
  /// user has named or confirmed a person" is what
  /// `PersonClustering.assignFace` (Task 11) checks via
  /// `person.is_confirmed` before ever treating a face's assignment as
  /// sticky. Writing `name` without also setting `is_confirmed = 1` here
  /// would silently reopen a freshly-named person to being reassigned by
  /// the next automatic clustering run. Only forces the flag on a
  /// non-empty [name] — clearing a name back to `''` isn't "naming or
  /// confirming" anyone, so that case leaves `is_confirmed` exactly as it
  /// was.
  Future<int> updateName(String personId, String name) async {
    await _personApiRepository.update(personId, name: name);

    if (name.isEmpty) {
      return _drift.customUpdate(
        'UPDATE person SET name = ? WHERE person_id = ?',
        variables: [Variable.withString(name), Variable.withString(personId)],
        updates: {_people},
      );
    }

    return _drift.customUpdate(
      'UPDATE person SET name = ?, is_confirmed = 1 WHERE person_id = ?',
      variables: [Variable.withString(name), Variable.withString(personId)],
      updates: {_people},
    );
  }

  /// GAP (Task 12.4c): `person` has no birthday column under this schema —
  /// only `person_id`, `name`, `cover_face_id`, `is_confirmed`
  /// (`lib/infrastructure/db/gallery_schema.dart`'s `PersonEntity`). Adding
  /// one is a schema change outside this task's scope — it would ripple
  /// into Tasks 1/6/7's already-verified work. Birthday editing is very
  /// much alive in the UI though (`person_edit_birthday_modal.widget.dart`,
  /// `people_details.widget.dart`'s age display, and
  /// `drift_person.page.dart`'s `birthdayExists` all read
  /// `DriftPerson.birthDate`), so this is a real gap to flag, not dead code
  /// to quietly drop.
  ///
  /// Still forwards to the remote API, same as the old behavior, but there
  /// is nowhere local to persist the result: this always returns `0`, so
  /// the edit-birthday dialog's `result != 0` check
  /// (`person_edit_birthday_modal.widget.dart`) never closes it, and every
  /// query in this file will keep reading `DriftPerson.birthDate` back as
  /// `null` until a birthday column exists.
  Future<int> updateBrithday(String personId, DateTime birthday) async {
    await _personApiRepository.update(personId, birthday: birthday);
    return 0;
  }
}
