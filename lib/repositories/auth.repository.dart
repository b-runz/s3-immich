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
  final Drift _drift;
  final SettingsRepository _settings;

  const AuthRepository(this._drift, this._settings);

  /// Mirrors the pre-rewrite `SyncStreamRepository.reset()` (`git show
  /// 442babfa:lib/infrastructure/repositories/sync_stream.repository.dart`),
  /// which wiped everything derived from the previous Immich-server
  /// identity — remote assets/exif, faces, people, remote albums, partner
  /// shares, and the auth/user rows themselves — while leaving the
  /// on-device photo catalog alone (the phone rediscovers it by checksum on
  /// the next local sync regardless of which account is logged in).
  ///
  /// Under the unified schema there is one row per photo rather than
  /// separate local/remote tables, so "remote-derived" and "local-known"
  /// no longer separate at the row level: `gallery_asset` (and its
  /// `gallery_label`/`gallery_face` children, which cascade) is cleared in
  /// full, matching the old `remote_asset_entity`/`remote_exif_entity`
  /// wipe. `person` and `album` are this schema's equivalents of
  /// `person_entity` and `remote_album_entity`/`remote_album_asset_entity`.
  /// Tables with no equivalent left (`memory`, `stack`, `asset_edit`,
  /// `remote_asset_cloud_id`) were already deleted with the old schema and
  /// are not reintroduced here.
  Future<void> clearLocalData() async {
    await _drift.transaction(() async {
      await _drift.delete(_drift.galleryAssetEntity).go();
      await _drift.delete(_drift.personEntity).go();
      await _drift.delete(_drift.albumEntity).go();
      await _drift.delete(_drift.partnerEntity).go();
      await _drift.delete(_drift.authUserEntity).go();
      await _drift.delete(_drift.userEntity).go();
      await _drift.delete(_drift.userMetadataEntity).go();
    });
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
