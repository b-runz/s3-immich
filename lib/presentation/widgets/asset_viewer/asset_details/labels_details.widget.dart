import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/theme_extensions.dart';
import 'package:immich_mobile/extensions/translate_extensions.dart';
import 'package:immich_mobile/presentation/widgets/asset_viewer/sheet_tile.widget.dart';
import 'package:immich_mobile/providers/infrastructure/asset_label.provider.dart';

class LabelsDetails extends ConsumerWidget {
  final BaseAsset asset;

  const LabelsDetails({super.key, required this.asset});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (localId, remoteId) = switch (asset) {
      LocalAsset(:final id, :final remoteAssetId) => (id, remoteAssetId),
      RemoteAsset(:final id, :final localAssetId) => (localAssetId, id),
    };

    final labelsFuture = ref.watch(driftAssetLabelsProvider((localId, remoteId)));

    return labelsFuture.when(
      data: (labels) {
        if (labels.isEmpty) {
          return const SizedBox.shrink();
        }

        return Padding(
          padding: const EdgeInsets.only(top: 16.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [
              SheetTile(
                title: 'labels'.t(context: context),
                titleStyle: context.textTheme.labelLarge?.copyWith(color: context.colorScheme.onSurfaceSecondary),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [for (final label in labels) Chip(label: Text(label.label))],
                ),
              ),
            ],
          ),
        );
      },
      loading: () => const SizedBox.shrink(),
      error: (error, stack) => Text('error_loading_labels'.t(context: context), style: context.textTheme.bodyMedium),
    );
  }
}
