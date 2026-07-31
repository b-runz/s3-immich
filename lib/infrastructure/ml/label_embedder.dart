import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/services/gcv/gcv_config.dart';

class LabelEmbedder {
  static const _model = 'gemini-embedding-001';

  final Drift _db;
  final http.Client _http;
  final Logger _log = Logger('LabelEmbedder');

  LabelEmbedder(this._db, this._http);

  Future<void> resolve(Iterable<String> labels) async {
    final config = await GcvConfig.load();
    if (config == null) return;

    for (final raw in labels) {
      final label = raw.toLowerCase();
      if (label.isEmpty) continue;

      try {
        final existing = await _db.customSelect(
          'SELECT 1 FROM label_embedding_entity WHERE label = ?',
          variables: [Variable.withString(label)],
        ).get();
        if (existing.isNotEmpty) continue;

        final http.Response resp;
        try {
          resp = await _http.post(
            Uri.parse(
              'https://generativelanguage.googleapis.com/v1beta/models/$_model:embedContent?key=${config.apiKey}',
            ),
            headers: {'content-type': 'application/json'},
            body: jsonEncode({
              'content': {'parts': [{'text': label}]},
              'outputDimensionality': 768,
            }),
          );
        } catch (e, st) {
          // Never log `e` itself here: an http.ClientException's toString()
          // embeds the request URI, which carries `?key=<apiKey>`, and
          // LogService persists error.toString() into a Drift table that syncs
          // to S3. Log the type (and the stack trace, which has no URL) only.
          _log.warning('Embed request failed for label "$label": ${e.runtimeType}', null, st);
          continue;
        }
        if (resp.statusCode != 200) {
          _log.warning('Embed for label "$label" returned HTTP ${resp.statusCode}');
          continue;
        }

        final values = (jsonDecode(resp.body)['embedding']['values'] as List)
            .cast<num>()
            .map((v) => v.toDouble())
            .toList();
        final bytes = Float32List.fromList(values).buffer.asUint8List();

        await _db.customStatement(
          'INSERT OR IGNORE INTO label_embedding_entity (label, embedding, model, resolved_at) VALUES (?, ?, ?, ?)',
          [label, bytes, _model, DateTime.now().millisecondsSinceEpoch],
        );
      } catch (e, st) {
        _log.warning('Failed to resolve embedding for label "$label"', e, st);
      }
    }
  }
}
