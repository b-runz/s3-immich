import 'package:immich_mobile/domain/utils/event_stream.dart';

// Timeline Events
class TimelineReloadEvent extends Event {
  const TimelineReloadEvent();
}

/// Fired by `AssetWriter` after any write to `gallery_asset`/its children, and by
/// `GallerySyncService.pull()` after a successful union — the one signal every
/// `TimelineFactory` query re-fetches on, since none of those writes go through a
/// Drift-trackable `customUpdate`/`customInsert` (see `asset.service.dart`'s
/// `watchAsset` doc comment) and so never reach a `.watch()` stream on their own.
class GalleryDataChangedEvent extends Event {
  const GalleryDataChangedEvent();
}

class ScrollToTopEvent extends Event {
  const ScrollToTopEvent();
}

class ScrollToDateEvent extends Event {
  final DateTime date;

  const ScrollToDateEvent(this.date);
}

// Asset Viewer Events
class ViewerShowDetailsEvent extends Event {
  const ViewerShowDetailsEvent();
}

class ViewerReloadAssetEvent extends Event {
  const ViewerReloadAssetEvent();
}

// Multi-Select Events
class MultiSelectToggleEvent extends Event {
  final bool isEnabled;
  const MultiSelectToggleEvent(this.isEnabled);
}

// Map Events
class MapMarkerReloadEvent extends Event {
  const MapMarkerReloadEvent();
}
