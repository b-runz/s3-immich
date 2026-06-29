import 'package:immich_mobile/infrastructure/ml/image_labeler.dart';

/// Classifies document types from OCR text using heuristic patterns.
/// Supplements ML labels for document categories that the on-device model
/// doesn't recognise: passport, ID card, driving licence, bank card, receipt.
class DocumentClassifier {
  DocumentClassifier._();

  static List<AssetLabel> classify(String ocrText) {
    if (ocrText.isEmpty) {
      return [];
    }

    final upper = ocrText.toUpperCase();
    final labels = <AssetLabel>[];

    // Passport: cover text or MRZ line prefix "P<COUNTRYNAME"
    if (upper.contains('PASSPORT') || upper.contains('P<')) {
      labels.add(const AssetLabel(label: 'Passport', confidence: 0.92, source: LabelSource.custom));
    }

    // Driver's licence
    if (upper.contains("DRIVER'S LICENSE") ||
        upper.contains("DRIVER'S LICENCE") ||
        upper.contains('DRIVERS LICENSE') ||
        upper.contains('DRIVERS LICENCE') ||
        upper.contains('DRIVING LICENCE') ||
        upper.contains('DRIVING LICENSE')) {
      labels.add(const AssetLabel(label: 'Driving license', confidence: 0.92, source: LabelSource.custom));
    }

    // National identity card
    if (upper.contains('IDENTITY CARD') ||
        upper.contains('NATIONAL ID') ||
        upper.contains('ID CARD') ||
        upper.contains('CARTE NATIONALE')) {
      labels.add(const AssetLabel(label: 'ID card', confidence: 0.90, source: LabelSource.custom));
    }

    // Bank / credit card — 16-digit number in groups of 4
    if (RegExp(r'\b\d{4}[ \-]\d{4}[ \-]\d{4}[ \-]\d{4}\b').hasMatch(ocrText)) {
      labels.add(const AssetLabel(label: 'Bank card', confidence: 0.88, source: LabelSource.custom));
    }

    // Receipt
    if ((upper.contains('TOTAL') || upper.contains('SUBTOTAL')) &&
        (upper.contains('TAX') || upper.contains('RECEIPT') || upper.contains('AMOUNT DUE'))) {
      labels.add(const AssetLabel(label: 'Receipt', confidence: 0.80, source: LabelSource.custom));
    }

    return labels;
  }
}
