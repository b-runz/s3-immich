import 'package:immich_mobile/domain/models/memory.model.dart';
import 'package:logging/logging.dart';

// TODO(unified-model): restored in Task 6/7 — DriftMemoryRepository went with the old schema.
const _unimplemented = 'TODO(unified-model): restored in Task 6/7';

class DriftMemoryService {
  final log = Logger("DriftMemoryService");

  // final DriftMemoryRepository _repository;

  // DriftMemoryService(this._repository);
  DriftMemoryService();

  Future<List<DriftMemory>> getMemoryLane(String ownerId) {
    // return _repository.getAll(ownerId);
    throw UnimplementedError(_unimplemented);
  }

  Future<DriftMemory?> get(String memoryId) {
    // return _repository.get(memoryId);
    throw UnimplementedError(_unimplemented);
  }

  Future<int> getCount() {
    // return _repository.getCount();
    throw UnimplementedError(_unimplemented);
  }
}
