import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/services/backup_readiness.service.dart';

const Map<BackupRequirement, String> _titles = {
  BackupRequirement.batteryOptimization: 'Battery optimisation exemption',
  BackupRequirement.backgroundData: 'Unrestricted background data',
  BackupRequirement.mediaAccess: 'Full photo & video access',
  BackupRequirement.mediaManagement: 'Media management',
};

/// One line per row, naming the failure that was actually observed rather than
/// a generic warning — see the spec's problem statement.
const Map<BackupRequirement, String> _whys = {
  BackupRequirement.batteryOptimization:
      'Android will not wake the app to upload while it is optimising battery, so backups quietly stop.',
  BackupRequirement.backgroundData:
      'With background data restricted, Android blocks this app\'s network access whenever it is off '
      'screen — every upload fails with a DNS error.',
  BackupRequirement.mediaAccess:
      '"Select photos" partial access hides new photos from the backup scanner, so they are never uploaded.',
  BackupRequirement.mediaManagement:
      "Without it, Android asks you to confirm every time a deleted photo's copy is removed from this phone.",
};

@RoutePage()
class BackupReadinessPage extends ConsumerStatefulWidget {
  const BackupReadinessPage({super.key});

  @override
  ConsumerState<BackupReadinessPage> createState() => _BackupReadinessPageState();
}

class _BackupReadinessPageState extends ConsumerState<BackupReadinessPage> with WidgetsBindingObserver {
  BackupReadiness? _readiness;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Load-bearing: every Fix action sends the user out to a system Settings
    // screen. The gate has to notice their return on its own — a user who has
    // just done what they were told and is still staring at a red row will
    // reasonably conclude the app is broken.
    if (state == AppLifecycleState.resumed) {
      unawaited(_refresh());
    }
  }

  Future<void> _refresh() async {
    if (_checking) {
      return;
    }
    _checking = true;
    try {
      final readiness = await ref.read(backupReadinessServiceProvider).check();
      if (!mounted) {
        return;
      }
      setState(() => _readiness = readiness);
      if (readiness.isReady) {
        unawaited(context.router.replaceAll([const TabShellRoute()]));
      }
    } finally {
      _checking = false;
    }
  }

  Future<void> _fix(BackupRequirement requirement) async {
    final service = ref.read(backupReadinessServiceProvider);
    switch (requirement) {
      case BackupRequirement.batteryOptimization:
        await service.fixBatteryOptimization();
      case BackupRequirement.backgroundData:
        await service.fixBackgroundData();
      case BackupRequirement.mediaAccess:
        await service.fixMediaAccess(_readiness?.stateOf(requirement) ?? RequirementState.unsatisfied);
      case BackupRequirement.mediaManagement:
        await service.fixMediaManagement();
    }
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final readiness = _readiness;
    return Scaffold(
      appBar: AppBar(title: const Text('Before you can back up')),
      body: readiness == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  'Android has to allow this app to work in the background, or photo backup silently '
                  'stops with nothing to show for it. Everything listed here must be set before the app '
                  'can be used.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 20),
                for (final requirement in BackupRequirement.values)
                  _RequirementTile(
                    title: _titles[requirement]!,
                    why: _whys[requirement]!,
                    state: readiness.stateOf(requirement),
                    onFix: () => unawaited(_fix(requirement)),
                  ),
              ],
            ),
    );
  }
}

class _RequirementTile extends StatelessWidget {
  final String title;
  final String why;
  final RequirementState state;
  final VoidCallback onFix;

  const _RequirementTile({
    required this.title,
    required this.why,
    required this.state,
    required this.onFix,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final satisfied = state == RequirementState.satisfied;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  satisfied ? Icons.check_circle : Icons.error_outline,
                  color: satisfied ? scheme.primary : scheme.error,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(title, style: Theme.of(context).textTheme.titleMedium),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(why, style: Theme.of(context).textTheme.bodySmall),
            if (!satisfied) ...[
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(onPressed: onFix, child: const Text('Fix')),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
