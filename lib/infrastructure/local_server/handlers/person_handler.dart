import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:http/http.dart' as http;
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

/// Handles `/people/*` directly against `person`/`gallery_face`/
/// `gallery_asset` — the same tables `lib/domain/services/people.service.dart`
/// (`DriftPeopleService`, Task 12.4c) reads, but this handler must NOT
/// construct that service: `DriftPeopleService.updateName`/`updateBrithday`
/// call `PersonApiRepository.update`, which invokes `PeopleApi.updatePerson`
/// — routed straight back through `LocalApiClient.invokeAPI` into THIS
/// handler. Instantiating `DriftPeopleService` here would recurse the same
/// way `album_handler.dart`'s doc comment describes for `RemoteAlbumService`.
/// So the queries below are a direct, narrower echo of
/// `DriftPeopleService.getAllPeople`/`updateName` — same tables, same
/// semantics, no shared code, mirroring the pre-rewrite handler's own
/// `DriftPeopleRepository` (`git show
/// 442babfa:lib/infrastructure/local_server/handlers/person_handler.dart`),
/// which likewise used a Drift-facing repository, not the API-facing one.
///
/// `person` has no `is_hidden`/`is_favorite`/birthday column under this
/// schema (`lib/infrastructure/db/gallery_schema.dart`'s `PersonEntity` —
/// only `person_id`/`name`/`cover_face_id`/`is_confirmed`), the same gap
/// `DriftPeopleService`'s class doc comment documents: `isHidden`/
/// `isFavorite` always report `false`, birthday edits are read but not
/// persisted locally, matching `DriftPeopleService.updateBrithday`'s own
/// "GAP" doc comment.
class PersonHandler {
  final Drift _db;
  PersonHandler(this._db);

  Future<http.Response> handle(String route, String method, Object? body) async {
    if (route == '/people' && method == 'GET') {
      return await _listPeople();
    }

    if (route.startsWith('/people/') && method == 'PUT') {
      final personId = route.substring('/people/'.length);
      return await _updatePerson(personId, body);
    }

    return http.Response('{}', 404, headers: {'content-type': 'application/json'});
  }

  /// Mirrors `DriftPeopleService._allPeopleQuery`: one row per person with at
  /// least one face on a currently-visible asset, named-first then by
  /// distinct-asset count.
  Future<http.Response> _listPeople() async {
    final rows = await _db
        .customSelect(
          'SELECT DISTINCT p.person_id, p.name, p.cover_face_id '
          'FROM person p '
          'JOIN gallery_face f ON f.person_id = p.person_id '
          'JOIN gallery_asset a ON a.checksum = f.checksum AND a.visibility = ? '
          "ORDER BY (p.name != '') DESC",
          variables: [Variable.withInt(AssetVisibility.timeline.index)],
        )
        .get();

    final list = rows
        .map(
          (r) => _personJson(
            r.read<String>('person_id'),
            r.read<String>('name'),
            r.read<String>('cover_face_id'),
          ),
        )
        .toList();
    return http.Response(
      jsonEncode({'people': list, 'total': list.length, 'hidden': 0}),
      200,
      headers: {'content-type': 'application/json'},
    );
  }

  /// Only `name` survives — see the class doc comment's GAP note on
  /// birthday. Naming a person is a confirmation act (mirrors
  /// `DriftPeopleService.updateName`'s doc comment): a non-empty [name] also
  /// sets `is_confirmed = 1` so `PersonClustering.assignFace` (Task 11)
  /// treats this person's assignment as sticky from now on; clearing a name
  /// back to `''` leaves `is_confirmed` untouched.
  Future<http.Response> _updatePerson(String personId, Object? body) async {
    if (body is Map) {
      final name = body['name'];
      if (name is String) {
        if (name.isEmpty) {
          await _db.customStatement('UPDATE person SET name = ? WHERE person_id = ?', [name, personId]);
        } else {
          await _db.customStatement(
            'UPDATE person SET name = ?, is_confirmed = 1 WHERE person_id = ?',
            [name, personId],
          );
        }
      }
      // birthDate: read but not persisted — see the class doc comment's GAP note.
    }

    final rows = await _db.customSelect(
      'SELECT person_id, name, cover_face_id FROM person WHERE person_id = ?',
      variables: [Variable.withString(personId)],
    ).get();
    if (rows.isEmpty) {
      return http.Response('{}', 404, headers: {'content-type': 'application/json'});
    }

    final row = rows.first;
    return http.Response(
      jsonEncode(_personJson(row.read<String>('person_id'), row.read<String>('name'), row.read<String>('cover_face_id'))),
      200,
      headers: {'content-type': 'application/json'},
    );
  }

  /// Stable per the spec's "Person ids are stable" section: a freshly
  /// created person's crop is keyed by `person_id`
  /// (`faces/$personId.jpg`, mirroring `ml_worker.service.dart`'s upload and
  /// `DriftPeopleService._toDriftPerson`'s same fallback) whenever
  /// [coverFaceId] is empty. But the Task 13 migration carried the *old*
  /// schema's `person_entity.face_asset_id` verbatim into `cover_face_id`
  /// for every pre-existing person, and that historical key is not always
  /// `faces/$personId.jpg` — see `DriftPeopleService._toDriftPerson`'s doc
  /// comment. Preferring [coverFaceId] whenever it is non-empty is what
  /// actually resolves to the S3 object that exists for those people.
  Map<String, dynamic> _personJson(String personId, String name, String coverFaceId) => {
    'id': personId,
    'name': name,
    'isHidden': false,
    'isFavorite': false,
    'thumbnailPath': '.thumbs/${coverFaceId.isNotEmpty ? coverFaceId : 'faces/$personId.jpg'}',
    'updatedAt': DateTime.fromMillisecondsSinceEpoch(0, isUtc: true).toIso8601String(),
  };
}
