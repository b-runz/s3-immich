import 'package:http/http.dart' as http;
import 'package:openapi/api.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/auth_handler.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/server_handler.dart';
// TODO(unified-model): restored in Task 12
// import 'package:immich_mobile/infrastructure/local_server/handlers/asset_handler.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/album_handler.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/sync_handler.dart';
// TODO(unified-model): restored in Task 12
// import 'package:immich_mobile/infrastructure/local_server/handlers/search_handler.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/partner_handler.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/person_handler.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/memory_handler.dart';
// TODO(unified-model): restored in Task 12
// import 'package:immich_mobile/infrastructure/local_server/handlers/trash_handler.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/activity_handler.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/tag_handler.dart';
import 'package:immich_mobile/infrastructure/local_server/handlers/shared_link_handler.dart';
// TODO(unified-model): restored in Task 12
// import 'package:immich_mobile/infrastructure/local_server/handlers/map_handler.dart';
import 'package:immich_mobile/services/s3/s3_service.dart';

class LocalApiClient extends ApiClient {
  final Drift _db;
  // ignore: unused_field
  final S3Service _s3;

  LocalApiClient(this._db, this._s3) : super(basePath: 'http://localhost');

  @override
  Future<http.Response> invokeAPI(
    String path,
    String method,
    List<QueryParam> queryParams,
    Object? body,
    Map<String, String> headerParams,
    Map<String, String> formParams,
    String? contentType, {
    Future<void>? abortTrigger,
  }) async {
    final route = path.startsWith('/api') ? path.substring(4) : path;

    if (route.startsWith('/auth') || route.startsWith('/users/me')) {
      return AuthHandler().handle(route, method, body);
    }
    if (route.startsWith('/server')) {
      return ServerHandler().handle(route, method);
    }
    if (route.startsWith('/sync')) {
      return SyncHandler().handle(route, method, body);
    }
    if (route.startsWith('/search')) {
      // TODO(unified-model): restored in Task 12 - this handler is rewritten against AssetQueries/AssetWriter.
      // return await SearchHandler(_db).handle(route, method, body);
      throw UnimplementedError('TODO(unified-model): restored in Task 12');
    }
    if (route.startsWith('/assets')) {
      // TODO(unified-model): restored in Task 12 - this handler is rewritten against AssetQueries/AssetWriter.
      // return await AssetHandler(_db, _s3).handle(route, method, body);
      throw UnimplementedError('TODO(unified-model): restored in Task 12');
    }
    if (route.startsWith('/albums')) {
      return await AlbumHandler(_db).handle(route, method, body);
    }
    if (route.startsWith('/partners')) {
      return PartnerHandler().handle(route, method, body);
    }
    if (route.startsWith('/people')) {
      return await PersonHandler(_db).handle(route, method, body);
    }
    if (route.startsWith('/memories')) {
      return MemoryHandler().handle(route, method, body);
    }
    if (route.startsWith('/trash')) {
      // TODO(unified-model): restored in Task 12 - this handler is rewritten against AssetQueries/AssetWriter.
      // return await TrashHandler(_db).handle(route, method, body);
      throw UnimplementedError('TODO(unified-model): restored in Task 12');
    }
    if (route.startsWith('/activities')) {
      return ActivityHandler().handle(route, method, body);
    }
    if (route.startsWith('/tags')) {
      return TagHandler().handle(route, method, body);
    }
    if (route.startsWith('/shared-links')) {
      return SharedLinkHandler().handle(route, method, body);
    }
    if (route.startsWith('/map')) {
      // TODO(unified-model): restored in Task 12 - this handler is rewritten against AssetQueries/AssetWriter.
      // return await MapHandler(_db).handle(route, method, queryParams);
      throw UnimplementedError('TODO(unified-model): restored in Task 12');
    }

    return http.Response('{}', 200);
  }
}
