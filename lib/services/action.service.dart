import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/asset_edit.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/tag.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/db/asset_mapper.dart';
import 'package:immich_mobile/infrastructure/db/asset_queries.dart';
import 'package:immich_mobile/infrastructure/db/asset_writer.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/repositories/asset_api.repository.dart';
import 'package:immich_mobile/repositories/asset_media.repository.dart';
import 'package:immich_mobile/repositories/download.repository.dart';
import 'package:immich_mobile/repositories/drift_album_api_repository.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/utils/timezone.dart';
import 'package:immich_mobile/widgets/common/date_time_picker.dart';
import 'package:immich_mobile/widgets/common/location_picker.dart';
import 'package:immich_mobile/widgets/common/tag_picker.dart';
import 'package:maplibre_gl/maplibre_gl.dart' as maplibre;

final actionServiceProvider = Provider<ActionService>(
  (ref) => ActionService(
    ref.watch(assetApiRepositoryProvider),
    ref.watch(driftAlbumApiRepositoryProvider),
    ref.watch(assetMediaRepositoryProvider),
    ref.watch(downloadRepositoryProvider),
    ref.watch(tagServiceProvider),
    ref.watch(driftProvider),
  ),
);

/// The deleted `RemoteAssetRepository`/`DriftLocalAssetRepository`/
/// `DriftRemoteAlbumRepository`/`DriftTrashedLocalAssetRepository` all went
/// with the old schema and have no direct replacement here: every action
/// below that used to pair an `_assetApiRepository`/`_albumApiRepository`
/// call with a second, local write now performs *only* the API half. That
/// still reaches `gallery_asset` — this fork's "API" is
/// `LocalApiClient.invokeAPI`, which dispatches in-process straight to the
/// local server's own handlers (`asset_handler.dart`, `album_handler.dart`;
/// see `lib/infrastructure/local_server/`), themselves built on
/// `AssetWriter`. Adding a second write here would just race the same row.
///
/// The handful of *reads* this file needs purely for local UI prefill
/// (never round-tripped through the fake API) go through `AssetQueries`/
/// `asset_mapper.dart` directly, same as `removeFromAlbum`'s membership
/// write, which touches only `gallery_asset.album_tokens` (no join table
/// exists for album membership under this schema) and is therefore in
/// scope here — unlike `setAlbumCover`, which needs the separate `Album`
/// entity's own fields and is deferred to Task 12.4.
class ActionService {
  final AssetApiRepository _assetApiRepository;
  final DriftAlbumApiRepository _albumApiRepository;
  final AssetMediaRepository _assetMediaRepository;
  final DownloadRepository _downloadRepository;
  final TagService _tagService;

  /// See `AssetQueries`/`AssetWriter`'s own house style (and
  /// `ForegroundUploadService`'s precedent): built lazily from the same
  /// `Drift` connection this service holds, rather than threading two more
  /// constructor parameters through every call site.
  final Drift _drift;
  late final AssetQueries _queries = AssetQueries(_drift);
  late final AssetWriter _writer = AssetWriter(_drift);

  ActionService(
    this._assetApiRepository,
    this._albumApiRepository,
    this._assetMediaRepository,
    this._downloadRepository,
    this._tagService,
    this._drift,
  );

  Future<void> shareLink(List<String> remoteIds, BuildContext context) async {
    unawaited(context.pushRoute(SharedLinkEditRoute(assetsList: remoteIds)));
  }

  Future<void> favorite(List<String> remoteIds) async {
    await _assetApiRepository.updateFavorite(remoteIds, true);
  }

  Future<void> unFavorite(List<String> remoteIds) async {
    await _assetApiRepository.updateFavorite(remoteIds, false);
  }

  Future<void> archive(List<String> remoteIds) async {
    await _assetApiRepository.updateVisibility(remoteIds, AssetVisibilityEnum.archive);
  }

  Future<void> unArchive(List<String> remoteIds) async {
    await _assetApiRepository.updateVisibility(remoteIds, AssetVisibilityEnum.timeline);
  }

  Future<void> moveToLockFolder(List<String> remoteIds, List<String> localIds) async {
    await _assetApiRepository.updateVisibility(remoteIds, AssetVisibilityEnum.locked);

    // Ask user if they want to delete local copies
    if (localIds.isNotEmpty) {
      await deleteLocal(localIds);
    }
  }

  Future<void> removeFromLockFolder(List<String> remoteIds) async {
    await _assetApiRepository.updateVisibility(remoteIds, AssetVisibilityEnum.timeline);
  }

  /// This fork has no trashcan (design's Non-Goals: soft delete, trash and
  /// restore do not exist). Under the unified model "trash" and "delete" are
  /// the same hard delete, so this delegates to [deleteRemoteAndLocal]; the
  /// method survives under its old name only because trash-labeled
  /// buttons/bottom sheets in the UI still call it by that name.
  ///
  /// [localIds] must be the device copies of the same assets. There is no
  /// tombstone that local discovery honours, so a device copy left behind
  /// would be re-hashed by the next `LocalSyncService.fullSync()` to the same
  /// checksum and re-uploaded — the device copy has to go with the row.
  ///
  /// Returns the number of [remoteIds] spared — see
  /// [deleteRemoteAndLocal]'s doc comment.
  Future<int> trash(List<String> remoteIds, List<String> localIds) {
    return deleteRemoteAndLocal(remoteIds, localIds);
  }

  /// No-op beyond the call itself: there is nothing to restore from without
  /// a trashcan. Still forwarded so the shape matches every other action
  /// here — the local server's trash handler is itself a no-op per the
  /// design's Non-Goals.
  Future<void> restoreTrash(List<String> ids) async {
    await _assetApiRepository.restoreTrash(ids);
  }

  Future<int> emptyTrash(String userId) async {
    return _assetApiRepository.emptyTrash();
  }

  Future<int> restoreAllTrash(String userId) async {
    return _assetApiRepository.restoreAllTrash();
  }

  /// Same hard delete as `trash`/`deleteRemoteAndLocal` — this name exists
  /// only because callers ask for "trash the remote copy and also delete the
  /// local one" as a single action.
  ///
  /// Returns the number of [remoteIds] spared — see
  /// [deleteRemoteAndLocal]'s doc comment.
  Future<int> trashRemoteAndDeleteLocal(List<String> remoteIds, List<String> localIds) {
    return deleteRemoteAndLocal(remoteIds, localIds);
  }

  /// Device copy → S3 original → row (spec 2026-09-11 §5), so nothing is ever
  /// half-deleted:
  ///
  /// 1. Remove the device copies ([_removeDeviceCopies]). Until 2026-09-11
  ///    this ran last, so a declined system dialog left a DCIM file behind
  ///    whose row and S3 objects were already gone — and the next full local
  ///    sync re-hashed it and re-uploaded it.
  /// 2. Any asset whose device copy is *still on the phone* (declined, or
  ///    `photo_manager` skipped it) is dropped from the remote delete, so it
  ///    stays completely intact — file, row and S3 objects. Matching goes
  ///    through the row: `AssetQueries.byRemoteKey(id).localId`.
  /// 3. `AssetApiRepository.delete` for what remains. The in-process handler
  ///    deletes the S3 original before the row and fails loudly if it
  ///    cannot; that error propagates here and the action reports failure.
  /// 4. Row bookkeeping for the local ids that are gone from the device
  ///    ([_forgetDeviceCopies]) — a no-op for rows step 3 already removed.
  ///    Runs even when step 3 throws (`finally`): the device file is gone
  ///    either way by this point, and this step only records that fact
  ///    against the row — it does not depend on the remote delete having
  ///    succeeded. Skipping it on a thrown remote delete would leave a
  ///    backed-up row with a stale `local_id` pointing at a file that no
  ///    longer exists, and would leave a never-backed-up row in a mixed
  ///    selection standing entirely, still claiming a device copy it no
  ///    longer has.
  ///
  /// Returns the number of [remoteIds] spared at step 2 because their
  /// device copy is still on the phone — a caller must not report those as
  /// deleted along with the ones that actually were.
  Future<int> deleteRemoteAndLocal(List<String> remoteIds, List<String> localIds) async {
    final removal = await _removeDeviceCopies(localIds);

    final remaining = <String>[];
    for (final remoteId in remoteIds) {
      if (removal.stillOnDevice.isEmpty) {
        remaining.add(remoteId);
        continue;
      }
      final row = await _queries.byRemoteKey(remoteId);
      if (row != null && removal.stillOnDevice.contains(row.localId)) {
        continue;
      }
      remaining.add(remoteId);
    }

    try {
      if (remaining.isNotEmpty) {
        await _assetApiRepository.delete(remaining, true);
      }
    } finally {
      await _forgetDeviceCopies(removal.gone);
    }

    return remoteIds.length - remaining.length;
  }

  Future<int> deleteLocal(List<String> localIds) async {
    final removal = await _removeDeviceCopies(localIds);
    await _forgetDeviceCopies(removal.gone);
    return removal.deleted.length;
  }

  Future<bool> editLocation(List<String> remoteIds, BuildContext context) async {
    maplibre.LatLng? initialLatLng;
    if (remoteIds.length == 1) {
      final row = await _queries.byRemoteKey(remoteIds[0]);
      final exif = row == null ? null : toDomainWithExif(row).exifInfo;

      if (exif?.latitude != null && exif?.longitude != null) {
        initialLatLng = maplibre.LatLng(exif!.latitude!, exif.longitude!);
      }
    }

    final location = await showLocationPicker(context: context, initialLatLng: initialLatLng);

    if (location == null) {
      return false;
    }

    await _assetApiRepository.updateLocation(remoteIds, location);

    return true;
  }

  Future<bool> editDateTime(List<String> remoteIds, BuildContext context) async {
    DateTime? initialDate;
    String? timeZone;
    Duration? offset;

    if (remoteIds.length == 1) {
      final assetId = remoteIds.first;
      final row = await _queries.byRemoteKey(assetId);
      if (row == null) {
        return false;
      }

      final asset = toDomain(row);
      final exifData = toDomainWithExif(row).exifInfo;

      // Use EXIF timezone information if available (matching web app and display behavior)
      DateTime dt = asset.createdAt.toLocal();
      offset = dt.timeZoneOffset;

      if (exifData.dateTimeOriginal != null) {
        timeZone = exifData.timeZone;
        (dt, offset) = applyTimezoneOffset(dateTime: exifData.dateTimeOriginal!, timeZone: exifData.timeZone);
      }

      initialDate = dt;
    }

    final dateTime = await showDateTimePicker(
      context: context,
      initialDateTime: initialDate,
      initialTZ: timeZone,
      initialTZOffset: offset,
    );

    if (dateTime == null) {
      return false;
    }

    // convert dateTime to DateTime object
    final parsedDateTime = DateTime.parse(dateTime);

    await _assetApiRepository.updateDateTime(remoteIds, parsedDateTime);

    return true;
  }

  /// Album membership has no join table under this schema — it is the
  /// `album_tokens` column on the asset's own row (see the design spec).
  /// Removing an asset from an album is therefore a narrow write against
  /// that one row, not the bigger `Album`-entity read/write `setAlbumCover`
  /// needs, so it is resolved here via `AssetWriter.removeAlbumId` rather
  /// than deferred.
  Future<int> removeFromAlbum(List<String> remoteIds, String albumId) async {
    final result = await _albumApiRepository.removeAssets(albumId, remoteIds);
    for (final remoteId in result.removed) {
      final row = await _queries.byRemoteKey(remoteId);
      if (row != null) {
        await _writer.removeAlbumId(row.checksum, albumId);
      }
    }
    return result.removed.length;
  }

  Future<bool> updateDescription(String assetId, String description) async {
    await _assetApiRepository.updateDescription(assetId, description);

    return true;
  }

  Future<bool> updateRating(String assetId, int rating) async {
    await _assetApiRepository.updateRating(assetId, rating);

    return true;
  }

  Future<int?> tagAssets(List<String> remoteIds, BuildContext context) async {
    final tagResults = await showTagPickerModal(context: context);
    if (tagResults == null) {
      // user cancelled
      return null;
    }

    final selectedTagIds = Set<String>.from(tagResults.$1);
    final selectedNewTagValues = tagResults.$2;

    if (selectedNewTagValues.isNotEmpty) {
      final upsertedTags = await _tagService.upsertTags(selectedNewTagValues.toList());
      selectedTagIds.addAll(upsertedTags.map((t) => t.id));
    }
    if (selectedTagIds.isEmpty) {
      return 0;
    }
    return _tagService.bulkTagAssets(remoteIds, selectedTagIds.toList());
  }

  Future<void> stack(String userId, List<String> remoteIds) async {
    await _assetApiRepository.stack(remoteIds);
  }

  Future<void> unStack(List<String> stackIds) async {
    await _assetApiRepository.unStack(stackIds);
  }

  Future<int> shareAssets(
    List<BaseAsset> assets,
    BuildContext context, {
    Completer<void>? cancelCompleter,
    void Function(double progress)? onAssetDownloadProgress,
  }) {
    return _assetMediaRepository.shareAssets(
      assets,
      context,
      cancelCompleter: cancelCompleter,
      onAssetDownloadProgress: onAssetDownloadProgress,
    );
  }

  Future<List<bool>> downloadAll(List<RemoteAsset> assets) {
    return _downloadRepository.downloadAllAssets(assets);
  }

  /// The pre-rewrite `_remoteAlbumRepository.getOwner(albumId)` read the album's owner from the
  /// deleted `DriftRemoteAlbumRepository`. This fork is single-user (see `kLocalUserId`,
  /// `asset_mapper.dart`), so the owner is always the current user — the same
  /// `Store.tryGet(StoreKey.currentUser)` read `drift_backup.page.dart`/`sync_linked_album.dart`
  /// already use elsewhere, rather than anything to do with local album membership. Per the
  /// class doc comment, only the API half of the old two-write pattern survives:
  /// `_albumApiRepository.updateAlbum` dispatches to `LocalApiClient`'s in-process album handler
  /// (`album_handler.dart`, Task 12.5), which performs the actual write — a second local write
  /// here would just race the same row, the same reasoning `removeFromAlbum` already follows.
  Future<bool> setAlbumCover(String albumId, String assetId) async {
    final owner = Store.tryGet(StoreKey.currentUser);
    if (owner == null) {
      return false;
    }

    await _albumApiRepository.updateAlbum(albumId, owner, thumbnailAssetId: assetId);
    return true;
  }

  Future<void> applyEdits(String remoteId, List<AssetEdit> edits) async {
    if (edits.isEmpty) {
      await _assetApiRepository.removeEdits(remoteId);
    } else {
      await _assetApiRepository.editAsset(remoteId, edits);
    }
  }

  /// Step 1 of a delete: the device copies. Ids MediaStore no longer knows
  /// are not sent to photo_manager (one unknown id fails its whole batch —
  /// see `AssetMediaRepository.existingIds`) and count as already gone.
  /// `deleteAll` returns the ids it actually removed; anything it was asked
  /// for and did not remove — a declined system dialog when the app lacks
  /// `MANAGE_MEDIA`, or a `photo_manager` skip — is `stillOnDevice`.
  Future<_DeviceRemoval> _removeDeviceCopies(List<String> localIds) async {
    final present = await _assetMediaRepository.existingIds(localIds);
    final alreadyGone = localIds.where((id) => !present.contains(id)).toList(growable: false);
    final deleted = present.isEmpty ? const <String>[] : await _assetMediaRepository.deleteAll(present);
    final stillOnDevice = present.where((id) => !deleted.contains(id)).toSet();
    return _DeviceRemoval(deleted: deleted, alreadyGone: alreadyGone, stillOnDevice: stillOnDevice);
  }

  /// Row bookkeeping for local ids whose file is no longer on the device. No
  /// trashcan and no separate local-asset table under the unified schema: a
  /// never-backed-up row (`remote_key` empty) has no reason to keep its row
  /// and is removed (tombstoned by `AssetWriter.deleteAsset`); a backed-up
  /// one just loses its `local_id` — the same "leave every other column
  /// alone" guarantee `upsertLocal` gives a restore from a fresh install. A
  /// row the remote delete already removed is simply not found and skipped.
  Future<void> _forgetDeviceCopies(Iterable<String> goneLocalIds) async {
    for (final localId in goneLocalIds) {
      final row = await _queries.byLocalId(localId);
      if (row == null) {
        continue;
      }
      if (row.remoteKey.isEmpty) {
        await _writer.deleteAsset(row.checksum);
      } else {
        await _writer.upsertLocal(row.checksum, '');
      }
    }
  }
}

/// Outcome of [ActionService._removeDeviceCopies]. `gone` is every requested
/// id whose file is no longer on the device, whether this call removed it or
/// it had already left.
class _DeviceRemoval {
  final List<String> deleted;
  final List<String> alreadyGone;
  final Set<String> stillOnDevice;

  const _DeviceRemoval({required this.deleted, required this.alreadyGone, required this.stillOnDevice});

  Iterable<String> get gone => [...deleted, ...alreadyGone];
}
