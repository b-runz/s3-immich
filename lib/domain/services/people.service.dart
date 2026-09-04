import 'dart:async';

import 'package:immich_mobile/domain/models/person.model.dart';
import 'package:immich_mobile/repositories/person_api.repository.dart';

// TODO(unified-model): restored in Task 6/7 — DriftPeopleRepository went with the old schema.
const _unimplemented = 'TODO(unified-model): restored in Task 6/7';

class DriftPeopleService {
  // final DriftPeopleRepository _repository;
  final PersonApiRepository _personApiRepository;

  // const DriftPeopleService(this._repository, this._personApiRepository);
  const DriftPeopleService(this._personApiRepository);

  Future<DriftPerson?> get(String personId) {
    // return _repository.get(personId);
    throw UnimplementedError(_unimplemented);
  }

  Future<List<DriftPerson>> getAssetPeople(String assetId) {
    // return _repository.getAssetPeople(assetId);
    throw UnimplementedError(_unimplemented);
  }

  Future<List<DriftPerson>> getAllPeople() {
    // return _repository.getAllPeople();
    throw UnimplementedError(_unimplemented);
  }

  Stream<List<DriftPerson>> watchAllPeople() {
    // return _repository.watchAllPeople();
    throw UnimplementedError(_unimplemented);
  }

  Future<int> updateName(String personId, String name) async {
    await _personApiRepository.update(personId, name: name);
    // return _repository.updateName(personId, name);
    throw UnimplementedError(_unimplemented);
  }

  Future<int> updateBrithday(String personId, DateTime birthday) async {
    await _personApiRepository.update(personId, birthday: birthday);
    // return _repository.updateBirthday(personId, birthday);
    throw UnimplementedError(_unimplemented);
  }
}
