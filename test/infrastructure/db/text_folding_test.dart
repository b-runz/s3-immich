import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/db/text_folding.dart';

void main() {
  group('foldForSearch', () {
    test('accented input folds to unaccented', () {
      expect(foldForSearch('Café'), 'cafe');
    });

    test('punctuation becomes separators', () {
      expect(foldForSearch('IMG_4821.HEIC'), 'img 4821 heic');
    });

    test('repeated whitespace collapses to one space', () {
      expect(foldForSearch('hello    world'), 'hello world');
    });

    test('empty string input returns empty string', () {
      expect(foldForSearch(''), '');
    });

    test('already-folded input is unchanged (idempotent)', () {
      const folded = 'img 4821 heic';
      expect(foldForSearch(folded), folded);
      expect(foldForSearch(foldForSearch('Café IMG_4821.HEIC')), foldForSearch('Café IMG_4821.HEIC'));
    });

    test('leading and trailing whitespace is trimmed', () {
      expect(foldForSearch('  hello  '), 'hello');
    });

    test('mixed case is lowercased', () {
      expect(foldForSearch('HeLLo WoRLD'), 'hello world');
    });

    test('numbers are preserved', () {
      expect(foldForSearch('Photo 123'), 'photo 123');
    });

    test('multiple accented characters across a phrase all fold', () {
      expect(foldForSearch('München résumé naïve'), 'munchen resume naive');
    });

    test('a string with only punctuation folds to an empty string after trim', () {
      expect(foldForSearch('...---...'), '');
    });
  });
}
