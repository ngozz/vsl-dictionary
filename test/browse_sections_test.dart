import 'package:flutter_test/flutter_test.dart';

import 'package:vsl_dictionary/models/browse_sections.dart';
import 'package:vsl_dictionary/models/word.dart';
import 'package:vsl_dictionary/services/dictionary_service.dart';

void main() {
  Word w(String word, [String en = '']) =>
      Word(id: word, word: word, description: '', wordEn: en, type: '0');

  group('sections', () {
    test('vietnamese: Đ has its own section right after D', () {
      final s = DictionaryService()
        ..loadWordsForTest([
          w('đỏ'), w('dê'), w('Đà Nẵng'), w('ăn'), w('an'), w('em'),
          w('dưa'),
        ]);
      final sections = [
        for (final x in s.browse()) BrowseSections.sectionOf(x, english: false),
      ];
      // Collation order already puts every đ word after the d words, so the
      // sections stay contiguous.
      expect(sections, ['A', 'A', 'D', 'D', 'Đ', 'Đ', 'E']);
    });

    test('other diacritic letters join their base letter', () {
      for (final word in ['ă', 'â', 'ấy', 'ơn', 'ưa', 'ê']) {
        expect(BrowseSections.sectionOf(w(word), english: false),
            isNot(contains(RegExp('[ĂÂƠƯÊ]'))));
      }
      expect(BrowseSections.sectionOf(w('ơn'), english: false), 'O');
      expect(BrowseSections.sectionOf(w('ưa'), english: false), 'U');
    });

    test('english stays A–Z, also for untranslated đ words', () {
      expect(BrowseSections.sectionOf(w('đỏ', 'red'), english: true), 'R');
      expect(BrowseSections.sectionOf(w('đũa'), english: true), 'D');
    });

    test('non-letters go to #', () {
      expect(BrowseSections.sectionOf(w('1 (một)'), english: false), '#');
      expect(BrowseSections.sectionOf(w('  '), english: false), '#');
    });
  });

  group('numeric order', () {
    test('natural order, spaces inside numbers, words last', () {
      final order = BrowseSections.numericOrder([
        w('10 (mười)'),
        w('cộng'),
        w('2 (hai)'),
        w('1 000 000 (một triệu)'),
        w('100 (một trăm)'),
        w('trừ'),
        w('0 (số không)'),
      ]);
      expect([for (final x in order) x.word], [
        '0 (số không)',
        '2 (hai)',
        '10 (mười)',
        '100 (một trăm)',
        '1 000 000 (một triệu)',
        'cộng', // no number: keep their given order, after the numbers
        'trừ',
      ]);
    });

    test('equal numbers keep their given order', () {
      final order = BrowseSections.numericOrder([w('5 b'), w('5 a'), w('4')]);
      expect([for (final x in order) x.word], ['4', '5 b', '5 a']);
    });
  });
}
