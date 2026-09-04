import 'package:http/http.dart' as http;
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';

// TODO(unified-model): restored in Task 12 — this handler served /people out of
// DriftPeopleRepository, deleted with the old schema. The routing and JSON shaping are at
// `git show 442babfa:lib/infrastructure/local_server/handlers/person_handler.dart`.
const _unimplemented = 'TODO(unified-model): restored in Task 12';

class PersonHandler {
  // ignore: unused_field
  final Drift _db;
  PersonHandler(this._db);

  Future<http.Response> handle(
    String route,
    String method,
    Object? body,
  ) async {
    throw UnimplementedError(_unimplemented);
  }
}
