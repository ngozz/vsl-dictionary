import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';

import 'package:vsl_dictionary/models/word.dart';
import 'package:vsl_dictionary/services/dictionary_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // Minimal stub manifest so AssetManifest isn't needed here.
    const channel = MethodChannel('flutter/assets');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'assetManifest.json') return '{}';
      return null;
    });
  });

  DictionaryService makeService(List<Map<String, dynamic>> entries) {
    final s = DictionaryService();
    // Inject words directly via the public API path: parse + load manually
    // by calling the static parser and assigning through search precompute.
    // We exercise load() via a fake asset instead of private fields.
    final raw = '{"datas": ${_toJson(entries)}}';
    final words = DictionaryService.parseWordsForTest(raw);
    s.loadWordsForTest(words);
    return s;
  }

  List<String> wordsOf(List<SearchResult> rs) =>
      [for (final r in rs) r.word.word];

  test('tier 1: exact match beats prefix of longer compound', () {
    final s = makeService([
      {'_id': '1', 'word': 'do Thái', '_word': 'do thai'},
      {'_id': '2', 'word': 'đỏ', '_word': 'do'},
      {'_id': '3', 'word': 'dò', '_word': 'do'},
      {'_id': '4', 'word': 'tự do', '_word': 'tu do'},
      {'_id': '5', 'word': 'doanh trại', '_word': 'doanh trai'},
      {'_id': '6', 'word': 'dọc', '_word': 'doc'},
    ]);
    final rs = s.search('do');
    // Tier 1 ties are Vietnamese collation: huyền (dò) before hỏi (đỏ).
    expect(wordsOf(rs).take(3), ['dò', 'đỏ', 'do Thái']);
    // Tier 3 later: tự do; tier 4 partial: doanh trại, dọc
    expect(wordsOf(rs).contains('tự do'), isTrue);
    expect(rs.first.rank, 1);
  });

  test('tier 2: prefix whole-syllable before tier 3 later-position', () {
    final s = makeService([
      {'_id': '1', 'word': 'cá đỏ', '_word': 'ca do'},
      {'_id': '2', 'word': 'đỏ au', '_word': 'do au'},
    ]);
    final rs = s.search('do');
    expect(wordsOf(rs).first, 'đỏ au');
  });

  test('multi-word in order: do thai matches do Thái', () {
    final s = makeService([
      {'_id': '1', 'word': 'Thái do', '_word': 'thai do'},
      {'_id': '2', 'word': 'do Thái', '_word': 'do thai'},
    ]);
    final rs = s.search('do thai');
    expect(wordsOf(rs), ['do Thái']);
  });

  test('non-diacritic query finds diacritic word', () {
    final s = makeService([
      {'_id': '1', 'word': 'đỏ', '_word': 'do'},
    ]);
    expect(s.search('do'), isNotEmpty);
    expect(s.search('đỏ'), isNotEmpty);
  });

  test('tier 4 partial prefix before tier 5 later partial', () {
    final s = makeService([
      {'_id': '1', 'word': 'mua doanh nghiệp', '_word': 'mua doanh nghiep'},
      {'_id': '2', 'word': 'dong', '_word': 'dong'},
    ]);
    final rs = s.search('don');
    expect(wordsOf(rs).first, 'dong');
  });

  test('diacritic query folds: "tự do" found by "tu do"', () {
    final s = makeService([
      {'_id': '1', 'word': 'tự do', '_word': 'tu do'},
    ]);
    expect(s.search('tu do'), isNotEmpty);
    expect(s.search('tự do'), isNotEmpty);
  });

  test('partial last syllable: "do tha" finds "do Thái"', () {
    final s = makeService([
      {'_id': '1', 'word': 'do Thái', '_word': 'do thai'},
    ]);
    expect(wordsOf(s.search('do tha')), ['do Thái']);
  });

  test('trailing space finishes the syllable', () {
    final s = makeService([
      {'_id': '1', 'word': 'do Thái', '_word': 'do thai'},
      {'_id': '2', 'word': 'doanh trại', '_word': 'doanh trai'},
    ]);
    expect(wordsOf(s.search('do ')), ['do Thái']);
  });

  test('"da nang" finds "Đà Nẵng" (lowercase before fold)', () {
    final s = makeService([
      {'_id': '1', 'word': 'Đà Nẵng', '_word': 'da nang'},
    ]);
    expect(wordsOf(s.search('da nang')), ['Đà Nẵng']);
  });

  test('typed diacritic ranks exact accent first', () {
    final s = makeService([
      {'_id': '1', 'word': 'do', '_word': 'do'},
      {'_id': '2', 'word': 'đỏ', '_word': 'do'},
    ]);
    expect(wordsOf(s.search('đỏ')).first, 'đỏ');
  });

  test('"doanh do" matches later syllables (tier 3, not tier 4)', () {
    final s = makeService([
      {'_id': '1', 'word': 'mua doanh do', '_word': 'mua doanh do'},
    ]);
    final rs = s.search('doanh do');
    expect(rs, isNotEmpty);
    expect(rs.first.rank, 3);
  });

  test('single letter query still returns', () {
    final s = makeService([
      {'_id': '1', 'word': 'dọc', '_word': 'doc'},
    ]);
    expect(s.search('d'), isNotEmpty);
    expect(s.search('a'), isEmpty); // tier 6 needs 3+ chars
  });

  // Decomposed (NFD) input, as some IMEs type it: base letter + combining
  // marks. Composed before matching, so it behaves like precomposed text.
  group('decomposed input', () {
    test('"ba" + U+0300 finds and accent-ranks "bà"', () {
      final s = makeService([
        {'_id': '1', 'word': 'ba', '_word': 'ba'},
        {'_id': '2', 'word': 'bà', '_word': 'ba'},
        {'_id': '3', 'word': 'bá', '_word': 'ba'},
      ]);
      final rs = s.search('ba\u0300');
      expect(rs, isNotEmpty);
      expect(wordsOf(rs).first, 'bà'); // exact accent first, as typed
      expect(wordsOf(rs), wordsOf(s.search('bà')));
    });

    test('fully decomposed shapes and tones, in any mark order', () {
      final s = makeService([
        {'_id': '1', 'word': 'Việt Nam', '_word': 'viet nam'},
        {'_id': '2', 'word': 'người', '_word': 'nguoi'},
      ]);
      // ệ = e + U+0323 + U+0302 (canonical order: dot below first).
      expect(wordsOf(s.search('Vie\u0323\u0302t')), ['Việt Nam']);
      // ườ = u + U+031B, o + U+031B + U+0300.
      expect(wordsOf(s.search('ngu\u031Bo\u031B\u0300i')), ['người']);
    });

    test('composeVietnamese', () {
      String c(String x) => DictionaryService.composeVietnamese(x);
      expect(c('ba\u0300'), 'bà');
      expect(c('a\u0302\u0301'), 'ấ');
      expect(c('a\u0323\u0302'), 'ậ');
      expect(c('â\u0300'), 'ầ'); // partly composed (Windows IME style)
      expect(c('ạ\u0302'), 'ậ'); // tone first, shape after
      expect(c('o\u031B\u0303'), 'ỡ');
      expect(c('d\u0301'), 'd'); // no such letter: the mark is dropped
      expect(c('xin chào'), 'xin chào'); // already composed: untouched
    });
  });

  // English interface modes: `searchEnglish` pulls the glosses into the
  // Vietnamese tiers; `searchVietnamese: false` is the pure-English mode.
  // Defaults (`searchEnglish: false, searchVietnamese: true`) stay the
  // original Vietnamese-only search.
  group('english / mixed modes', () {
    Word w(String id, String word, String en) => Word(
        id: id, word: word, description: '', wordEn: en, type: '0');

    DictionaryService service(List<Word> words) {
      final s = DictionaryService();
      s.loadWordsForTest(words);
      return s;
    }

    test('mixed: gloss exact match is found, flagged, highlighted at 0', () {
      final s = service([
        w('1', 'con chó', 'dog'),
        w('2', 'chó', 'dog'),
      ]);
      final rs = s.search('dog', searchEnglish: true);
      expect(wordsOf(rs).first, 'chó'); // Vietnamese collation within tier 1
      expect(rs.first.onEnglish, isTrue);
      expect(rs.first.matchStart, 0);
    });

    test('vietnamese-only mode ignores glosses entirely', () {
      final s = service([w('1', 'con chó', 'dog')]);
      expect(s.search('dog'), isEmpty);
      expect(s.search('cho'), isNotEmpty); // Vietnamese still searchable
    });

    test('mixed: vietnamese exact beats english prefix', () {
      final s = service([
        w('1', 'chó', 'dog'),
        w('2', 'đũa', 'chopsticks'),
      ]);
      final rs = s.search('cho', searchEnglish: true);
      expect(wordsOf(rs).first, 'chó');
      expect(rs.first.onEnglish, isFalse);
    });

    test('english substring is tier 7 and vietnamese-only mode misses it',
        () {
      final s = service([w('1', 'đũa', 'chopsticks')]);
      final rs = s.search('ick', searchEnglish: true);
      expect(rs, isNotEmpty);
      expect(rs.single.rank, 7);
      expect(rs.single.onEnglish, isTrue);
      expect(s.search('ick'), isEmpty);
    });

    test('mixed: entries without a gloss still match by headword', () {
      final s = service([w('1', 'mười hai', '')]);
      final rs = s.search('muoi', searchEnglish: true);
      expect(wordsOf(rs), ['mười hai']);
      expect(rs.single.onEnglish, isFalse);
    });

    test('pure english: glosses match, vietnamese headwords do not', () {
      final s = service([
        w('1', 'con chó', 'dog'),
        w('2', 'một', ''),
      ]);
      expect(s.search('dog', searchEnglish: true, searchVietnamese: false),
          isNotEmpty);
      // Diacritic-less Vietnamese no longer matches a translated entry.
      expect(s.search('cho', searchEnglish: true, searchVietnamese: false),
          isEmpty);
      // …but untranslated entries stay findable via their headword.
      final rs = s.search('mot', searchEnglish: true, searchVietnamese: false);
      expect(wordsOf(rs), ['một']);
      expect(rs.single.onEnglish, isFalse);
    });

    test('mixed: accented query keeps accent-exact vietnamese above english',
        () {
      final s = service([
        w('1', 'đũa', 'chopsticks'), // English prefix (tier 2)
        w('2', 'con chó', 'dog'), // accent-exact Vietnamese (tier 3)
        w('3', 'cho', 'give'), // Vietnamese exact, but an accent miss
      ]);
      final rs = s.search('chó', searchEnglish: true);
      expect(wordsOf(rs).first, 'con chó');
      expect(rs.first.onEnglish, isFalse);
      // English hits still show up, after the accent-exact ones.
      expect(wordsOf(rs), contains('đũa'));
      // Unaccented, tiers alone decide (as before): the English prefix
      // outranks the later-syllable Vietnamese match.
      expect(wordsOf(s.search('cho', searchEnglish: true)),
          ['cho', 'đũa', 'con chó']);
    });

    test('mixed: accent-exact headword beats an equal english gloss', () {
      final s = service([
        w('1', 'chó', 'Cho'), // same tier on both lines; the accent decides
        w('2', 'đũa', 'chopsticks'),
      ]);
      final rs = s.search('chó', searchEnglish: true);
      expect(wordsOf(rs).first, 'chó');
      expect(rs.first.onEnglish, isFalse);
      expect(rs.first.rank, 1);
    });

    test('browse: vietnamese collation, or english headword order', () {
      final s = service([
        w('1', 'đỏ', 'red'),
        w('2', 'dê', 'goat'),
        w('3', 'ăn', 'eat'),
        w('4', 'an', ''), // no gloss: sorts by its Vietnamese headword
      ]);
      expect(wordsOf([for (final x in s.browse()) SearchResult(x, -1, 0, 0)]),
          ['an', 'ăn', 'dê', 'đỏ']);
      expect(
          [for (final x in s.browse(english: true)) x.displayWord(english: true)],
          ['an', 'eat', 'goat', 'red']);
    });

    test('both flags disabled finds nothing', () {
      final s = service([w('1', 'chó', 'dog')]);
      expect(
        s.search('cho', searchEnglish: false, searchVietnamese: false),
        isEmpty,
      );
    });
  });
}

String _toJson(List<Map<String, dynamic>> entries) {
  final buf = StringBuffer('[');
  for (var i = 0; i < entries.length; i++) {
    if (i > 0) buf.write(',');
    buf.write(_encode(entries[i]));
  }
  buf.write(']');
  return buf.toString();
}

String _encode(Map<String, dynamic> e) {
  String esc(String s) => s.replaceAll('"', '\\"');
  return '{"_id":"${esc(e['_id'])}","word":"${esc(e['word'])}",'
      '"_word":"${esc(e['_word'])}","description":"","c":1,"type":"0"}';
}
