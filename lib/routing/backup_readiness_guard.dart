import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/backup_readiness.service.dart';

/// Blocks the whole app until the OS-level settings background backup depends on
/// are in place. Same shape as [S3ConfigGuard], and registered immediately after
/// it everywhere, so S3 setup still comes first.
///
/// See docs/superpowers/specs/2026-08-28-backup-readiness-gate-design.md.
class BackupReadinessGuard extends AutoRouteGuard {
  final Ref _ref;

  /// Set once a check has come back ready. Without it, this guard would fire
  /// three Pigeon round trips on every route push in the app. Per-process, never
  /// persisted; the gate page's resume-driven re-check covers the fix flow, and
  /// a revocation made after the gate has been passed is caught on the next cold
  /// start.
  bool _satisfied = false;

  BackupReadinessGuard(this._ref);

  @override
  void onNavigation(NavigationResolver resolver, StackRouter router) async {
    // iOS has no equivalent per-app metered-background firewall or Doze
    // allowlist; the platform stubs would answer "satisfied" anyway, so short
    // circuit rather than paying for three channel round trips.
    if (_satisfied || !CurrentPlatform.isAndroid) {
      resolver.next(true);
      return;
    }

    // Unlike S3ConfigGuard's synchronous field read, this has to await platform
    // calls. auto_route holds the transition until resolver.next(...), which is
    // fine here: these are sub-millisecond local system-service reads, not the
    // network round trip AuthGuard deliberately keeps off the transition path.
    final readiness = await _ref.read(backupReadinessServiceProvider).check();
    if (readiness.isReady) {
      _satisfied = true;
      resolver.next(true);
      return;
    }

    resolver.next(false);
    unawaited(router.push(const BackupReadinessRoute()));
  }
}
