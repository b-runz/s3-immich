import 'package:drift/drift.dart';

/// Creates the `gallery_fts` virtual table and the three triggers that keep
/// it in sync with `gallery_asset`. Drift cannot model FTS5, so this is raw
/// SQL executed at database open. Safe to call more than once — every
/// statement is `IF NOT EXISTS`.
///
/// See `docs/superpowers/specs/2026-09-03-unified-asset-model-design.md`,
/// sections *`gallery_fts` — one column per searchable field* and *FTS5
/// stays in sync by trigger, not by discipline*, for the SQL this mirrors
/// verbatim.
Future<void> ensureFts(DatabaseConnectionUser db) async {
  await db.customStatement('''
    CREATE VIRTUAL TABLE IF NOT EXISTS gallery_fts USING fts5(
        name_normalized, label_text, ocr_text, camera_text, album_tokens,
        content = 'gallery_asset', content_rowid = 'rowid',
        tokenize = 'unicode61', prefix = '2 3'
    );
  ''');

  await db.customStatement('''
    CREATE TRIGGER IF NOT EXISTS gallery_fts_ai AFTER INSERT ON gallery_asset BEGIN
      INSERT INTO gallery_fts(rowid, name_normalized, label_text, ocr_text, camera_text, album_tokens)
      VALUES (new.rowid, new.name_normalized, new.label_text, new.ocr_text, new.camera_text, new.album_tokens);
    END;
  ''');

  await db.customStatement('''
    CREATE TRIGGER IF NOT EXISTS gallery_fts_ad AFTER DELETE ON gallery_asset BEGIN
      INSERT INTO gallery_fts(gallery_fts, rowid, name_normalized, label_text, ocr_text, camera_text, album_tokens)
      VALUES ('delete', old.rowid, old.name_normalized, old.label_text, old.ocr_text, old.camera_text, old.album_tokens);
    END;
  ''');

  await db.customStatement('''
    CREATE TRIGGER IF NOT EXISTS gallery_fts_au AFTER UPDATE ON gallery_asset BEGIN
      INSERT INTO gallery_fts(gallery_fts, rowid, name_normalized, label_text, ocr_text, camera_text, album_tokens)
      VALUES ('delete', old.rowid, old.name_normalized, old.label_text, old.ocr_text, old.camera_text, old.album_tokens);
      INSERT INTO gallery_fts(rowid, name_normalized, label_text, ocr_text, camera_text, album_tokens)
      VALUES (new.rowid, new.name_normalized, new.label_text, new.ocr_text, new.camera_text, new.album_tokens);
    END;
  ''');
}
