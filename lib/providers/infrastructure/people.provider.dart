import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/domain/services/people.service.dart';
import 'package:immich_mobile/repositories/person_api.repository.dart';

// TODO(unified-model): restored in Task 6/7 — DriftPeopleRepository went with the old schema.
// final driftPeopleRepositoryProvider = Provider<DriftPeopleRepository>(
//   (ref) => DriftPeopleRepository(ref.watch(driftProvider)),
// );

final driftPeopleServiceProvider = Provider<DriftPeopleService>(
  // TODO(unified-model): restored in Task 6/7 — DriftPeopleService no longer holds a repository.
  // (ref) => DriftPeopleService(ref.watch(driftPeopleRepositoryProvider), ref.watch(personApiRepositoryProvider)),
  (ref) => DriftPeopleService(ref.watch(personApiRepositoryProvider)),
);

final driftPeopleAssetProvider = FutureProvider.family<List<DriftPerson>, String>((ref, assetId) async {
  final service = ref.watch(driftPeopleServiceProvider);
  return service.getAssetPeople(assetId);
});

final driftGetAllPeopleProvider = StreamProvider<List<DriftPerson>>((ref) {
  final service = ref.watch(driftPeopleServiceProvider);
  return service.watchAllPeople();
});
