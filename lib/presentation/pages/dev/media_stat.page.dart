import 'package:auto_route/auto_route.dart';
import 'package:drift/drift.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/infrastructure/db/gallery_schema.drift.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';

/// This dev diagnostics page counted rows straight off `Drift`'s generated
/// table managers before the schema rewrite too — it never went through a
/// repository (`git show 442babfa:lib/presentation/pages/dev/media_stat.page.dart`)
/// — so there is nothing to route through `AssetQueries` here either; every
/// stat below is a plain aggregate query against `gallery_asset` or one of
/// its child tables.
///
/// `local_asset`/`local_album`/`remote_asset`/`remote_exif`/`remote_album`/
/// `memory`/`stack` are all gone with no direct successor (Task 0). Their
/// closest equivalents on the unified schema:
/// - "Local Assets" -> rows with a non-empty `local_id`.
/// - "Local Albums" + its per-album listing -> dropped. Album membership is
///   `gallery_asset.album_tokens` (a space-joined id list, no join table —
///   see the design spec), which has no per-album "how many assets" count
///   worth a raw `LIKE`/FTS scan on a diagnostics page; a real per-album
///   browser is Task 12.4's `album.provider.dart`/`remote_album.service.dart`.
/// - "Remote Assets" -> rows with a non-empty `remote_key`.
/// - "Exif Entities" -> gone; EXIF is flattened onto `gallery_asset` itself,
///   so there is no separate count any more (every remote asset already
///   carries its own EXIF columns).
/// - "Remote Albums" + its per-album listing -> same as local albums, above.
/// - "Memories"/"Memories Assets" -> gone; `memory`/`memory_asset` were
///   deleted in Task 0 and nothing has recreated the concept yet — that is
///   Task 12.4's `memory.service.dart`.
/// - "Stacks" -> gone outright, not deferred: `gallery_asset` has no
///   `stack_id` column (see `asset_mapper.dart`), and `stack.provider.dart`
///   was already deleted as dead code in Task 12.3a.
/// - "People"/"AssetFaces" -> `person`/`gallery_face` row counts, unchanged
///   in spirit.
/// - New: "Favorites", "Archived" (state this schema tracks that the old
///   page didn't break out), and "Import Failures" (`import_failure` row
///   count — a diagnostic that's actually specific to the new local-discovery
///   path, replacing the old local-albums listing as this device's "media
///   health" signal).
class _Stat {
  const _Stat({required this.name, required this.load});

  final String name;
  final Future<int> Function(Drift db) load;
}

class _Summary extends StatelessWidget {
  final String name;
  final Future<int> countFuture;

  const _Summary({required this.name, required this.countFuture});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<int>(
      future: countFuture,
      builder: (ctx, snapshot) {
        final Widget subtitle;

        if (snapshot.connectionState == ConnectionState.waiting) {
          subtitle = const CircularProgressIndicator();
        } else if (snapshot.hasError) {
          subtitle = const Icon(Icons.error_rounded);
        } else {
          subtitle = Text('${snapshot.data ?? 0}', style: ctx.textTheme.bodyLarge);
        }
        return ListTile(title: Text(name), trailing: subtitle);
      },
    );
  }
}

Future<int> _count(Drift db, Expression<bool> Function($GalleryAssetEntityTable) where) {
  final assets = $GalleryAssetEntityTable(db);
  final countExp = assets.checksum.count();
  final query = db.selectOnly(assets)
    ..addColumns([countExp])
    ..where(where(assets));
  return query.getSingle().then((row) => row.read(countExp) ?? 0);
}

final _localStats = [
  _Stat(name: 'Local Assets', load: (db) => _count(db, (t) => t.localId.equals('').not())),
  _Stat(name: 'Import Failures', load: (db) => db.managers.importFailureEntity.count()),
];

@RoutePage()
class LocalMediaSummaryPage extends StatelessWidget {
  const LocalMediaSummaryPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('local_media_summary'.tr())),
      body: Consumer(
        builder: (ctx, ref, __) {
          final db = ref.watch(driftProvider);

          return ListView.builder(
            itemBuilder: (_, index) {
              final stat = _localStats[index];
              return _Summary(name: stat.name, countFuture: stat.load(db));
            },
            itemCount: _localStats.length,
          );
        },
      ),
    );
  }
}

final _remoteStats = [
  _Stat(name: 'Remote Assets', load: (db) => _count(db, (t) => t.remoteKey.equals('').not())),
  _Stat(name: 'Favorites', load: (db) => _count(db, (t) => t.isFavorite.equals(true))),
  _Stat(name: 'Archived', load: (db) => _count(db, (t) => t.visibility.equalsValue(AssetVisibility.archive))),
  _Stat(name: 'Labels', load: (db) => db.managers.galleryLabelEntity.count()),
  _Stat(name: 'People', load: (db) => db.managers.personEntity.count()),
  _Stat(name: 'AssetFaces', load: (db) => db.managers.galleryFaceEntity.count()),
  _Stat(name: 'Albums', load: (db) => db.managers.albumEntity.count()),
];

@RoutePage()
class RemoteMediaSummaryPage extends StatelessWidget {
  const RemoteMediaSummaryPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('remote_media_summary'.tr())),
      body: Consumer(
        builder: (ctx, ref, __) {
          final db = ref.watch(driftProvider);

          return ListView.builder(
            itemBuilder: (_, index) {
              final stat = _remoteStats[index];
              return _Summary(name: stat.name, countFuture: stat.load(db));
            },
            itemCount: _remoteStats.length,
          );
        },
      ),
    );
  }
}
