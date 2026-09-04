import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/memory.model.dart';
import 'package:immich_mobile/domain/services/memory.service.dart';
import 'package:immich_mobile/providers/user.provider.dart';

// TODO(unified-model): restored in Task 6/7 — DriftMemoryRepository went with the old schema.
// final driftMemoryRepositoryProvider = Provider<DriftMemoryRepository>(
//   (ref) => DriftMemoryRepository(ref.watch(driftProvider)),
// );

final driftMemoryServiceProvider = Provider<DriftMemoryService>(
  // TODO(unified-model): restored in Task 6/7 — DriftMemoryService no longer holds a repository.
  // (ref) => DriftMemoryService(ref.watch(driftMemoryRepositoryProvider)),
  (ref) => DriftMemoryService(),
);

final driftMemoryFutureProvider = FutureProvider.autoDispose<List<DriftMemory>>((ref) {
  final (userId, enabled) = ref.watch(currentUserProvider.select((user) => (user?.id, user?.memoryEnabled ?? true)));
  if (userId == null || !enabled) {
    return const [];
  }

  final service = ref.watch(driftMemoryServiceProvider);
  return service.getMemoryLane(userId);
});
