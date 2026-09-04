import 'package:hooks_riverpod/hooks_riverpod.dart';

typedef TrashedAssetsCount = ({int total, int hashed});

/// This fork has no trashcan (design's Non-Goals: soft delete, trash and
/// restore do not exist) and the `trashed_local_asset` table this stream
/// used to watch was deleted with the old schema and has no replacement —
/// nothing is ever "trashed" under the unified model, so this is a constant
/// empty count rather than a live query. Still a `StreamProvider` so
/// `sync_status_and_actions.dart`'s "To be removed once the experimental
/// feature is stable" trash tile keeps compiling against the same shape.
final trashedAssetsCountProvider = StreamProvider<TrashedAssetsCount>((ref) {
  return Stream.value((total: 0, hashed: 0));
});
