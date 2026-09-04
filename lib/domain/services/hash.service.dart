import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:logging/logging.dart';

// TODO(unified-model): restored in Task 6/7 — hashing reads its work list from
// DriftLocalAlbumRepository / DriftTrashedLocalAssetRepository and writes the results back
// through DriftLocalAssetRepository, all deleted with the old schema. The batching and the
// native hash call are unchanged in git at
// `git show 442babfa:lib/domain/services/hash.service.dart`.
const _unimplemented = 'TODO(unified-model): restored in Task 6/7';

// const String _kHashCancelledCode = "HASH_CANCELLED";

class HashService {
  // ignore: unused_field
  final int _batchSize;
  // final DriftLocalAlbumRepository _localAlbumRepository;
  // final DriftLocalAssetRepository _localAssetRepository;
  // final DriftTrashedLocalAssetRepository _trashedLocalAssetRepository;
  // ignore: unused_field
  final NativeSyncApi _nativeSyncApi;
  final bool Function()? _cancelChecker;
  // ignore: unused_field
  final _log = Logger('HashService');

  HashService({
    // required this._localAlbumRepository,
    // required this._localAssetRepository,
    // required this._trashedLocalAssetRepository,
    required this._nativeSyncApi,
    this._cancelChecker,
    int? batchSize,
  }) : _batchSize = batchSize ?? kBatchHashFileLimit;

  bool get isCancelled => _cancelChecker?.call() ?? false;

  Future<void> hashAssets() async {
    throw UnimplementedError(_unimplemented);
  }
}
