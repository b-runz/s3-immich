import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/models/auth/auxilary_endpoint.model.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';

final authRepositoryProvider = Provider<AuthRepository>(
  (ref) => AuthRepository(ref.watch(driftProvider), ref.watch(settingsProvider)),
);

class AuthRepository {
  // ignore: unused_field
  final Drift _drift;
  final SettingsRepository _settings;

  const AuthRepository(this._drift, this._settings);

  Future<void> clearLocalData() async {
    // TODO(unified-model): restored in Tasks 8-10 - SyncStreamRepository.reset() truncated the asset tables that no longer exist.
    // await SyncStreamRepository(_drift).reset();
    throw UnimplementedError('TODO(unified-model): restored in Tasks 8-10');
  }

  bool getEndpointSwitchingFeature() {
    return _settings.appConfig.network.autoEndpointSwitching;
  }

  String? getPreferredWifiName() {
    return _settings.appConfig.network.preferredWifiName;
  }

  String? getLocalEndpoint() {
    return _settings.appConfig.network.localEndpoint;
  }

  List<AuxilaryEndpoint> getExternalEndpointList() {
    return _settings.appConfig.network.externalEndpointList
        .map((url) => AuxilaryEndpoint(url: url, status: .valid))
        .toList();
  }
}
