import 'package:flutter/widgets.dart' show Rect;

enum LabelSource { imageLabeler, objectDetector, custom }

class AssetLabel {
  final String label;
  final double confidence;
  final LabelSource source;
  final Rect? boundingBox;

  const AssetLabel({
    required this.label,
    required this.confidence,
    required this.source,
    this.boundingBox,
  });
}
