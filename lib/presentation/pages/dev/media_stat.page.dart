import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';

// TODO(unified-model): restored in Task 6/7 — this dev diagnostics page counted rows in
// local_asset/local_album/remote_asset/remote_exif/remote_album/memory/stack/person/asset_face
// and listed albums through the deleted local and remote album repositories. Nothing it shows
// survives the schema deletion, so both pages fail loudly rather than reporting zeros: a
// diagnostics page that says "0 assets" would be worse than one that says it is unavailable.
// The full original — _Stat, _Summary, _localStats, _remoteStats and both build() bodies — is at
// `git show 442babfa:lib/presentation/pages/dev/media_stat.page.dart`.
const _unimplemented = 'TODO(unified-model): restored in Task 6/7';

@RoutePage()
class LocalMediaSummaryPage extends StatelessWidget {
  const LocalMediaSummaryPage({super.key});

  @override
  Widget build(BuildContext context) {
    throw UnimplementedError(_unimplemented);
  }
}

@RoutePage()
class RemoteMediaSummaryPage extends StatelessWidget {
  const RemoteMediaSummaryPage({super.key});

  @override
  Widget build(BuildContext context) {
    throw UnimplementedError(_unimplemented);
  }
}
